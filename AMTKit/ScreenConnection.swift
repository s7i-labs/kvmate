import Foundation
import Network
import os

/// One remote screen session over TCP (redirection port 16995 with TLS, or 16994 without).
/// Everything runs on `queue`, and so do the calls to `onEvent`.
public final class ScreenConnection: RemoteScreen, @unchecked Sendable {
  public static let redirectionPort = 16994
  public static let secureRedirectionPort = 16995

  public enum Event: Sendable {
    case connected
    case frame(Framebuffer)
    /// Part of the picture couldn't be read and was left out. Sent once.
    case damaged(String)
    /// The last event
    case closed(AMTError)
  }

  private static let log = Logger(subsystem: "dev.s7i.amt-remote", category: "screen")
  private static let handshakeTimeout = 15.0
  private static let keepAliveInterval = 30.0

  private let queue = DispatchQueue(label: "amt-screen")
  private let connection: NWConnection
  private let trust: TrustCheck
  private let onEvent: @Sendable (Event) -> Void
  private var handshake: RedirectionHandshake?
  private var session: ScreenSession
  private var isReady = false
  private var isClosed = false
  private var reportedDamage = false
  private var timer: DispatchSourceTimer?
  private var pointer: (x: Int, y: Int, buttons: UInt8)?
  private var sentButtons: UInt8 = 0

  public init(
    host: String, port: Int? = nil, credentials: Credentials,
    security: ConnectionSecurity = .plain,
    controlsCompression: Bool = false,
    onEvent: @escaping @Sendable (Event) -> Void
  ) {
    let options = NWProtocolTCP.Options()
    options.noDelay = true
    options.connectionTimeout = 8
    // Notices when the other end is gone without a word
    options.enableKeepalive = true
    options.keepaliveIdle = 5
    options.keepaliveInterval = 3
    options.keepaliveCount = 3
    trust = TrustCheck(security)
    let port = port ?? (security.isEncrypted ? Self.secureRedirectionPort : Self.redirectionPort)
    connection = NWConnection(
      host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port))!,
      using: .amt(options, tls: security.isEncrypted ? trust : nil, queue: queue))
    handshake = RedirectionHandshake(credentials: credentials)
    session = ScreenSession(controlsCompression: controlsCompression)
    self.onEvent = onEvent
  }

  public func start() {
    queue.async { [self] in
      connection.stateUpdateHandler = { [weak self] state in
        guard let self else { return }
        switch state {
        case .ready:
          send(RedirectionHandshake.start)
          receive()
        case .waiting(let error), .failed(let error):
          if let fingerprint = trust.rejected {
            close(.untrusted(fingerprint))
          } else {
            close(.unreachable(error.localizedDescription))
          }
        default: break
        }
      }
      setTimer(after: Self.handshakeTimeout) { [weak self] in
        self?.close(.connectionLost("AMT stopped answering."))
      }
      connection.start(queue: queue)
    }
  }

  /// Ends the session without an event
  public func stop() {
    queue.async { [self] in finish() }
  }

  public func send(key: UInt32, down: Bool) {
    queue.async { [self] in
      if isReady { send(ScreenSession.key(key, down: down)) }
    }
  }

  /// Presses keys together, and lets go in reverse order
  public func press(_ keys: [UInt32]) {
    queue.async { [self] in
      guard isReady else { return }
      send(
        keys.flatMap { ScreenSession.key($0, down: true) }
          + keys.reversed().flatMap { ScreenSession.key($0, down: false) })
    }
  }

  /// Presses keys one after another, slowly enough for AMT. Stops when the session does.
  public func type(_ keys: [UInt32]) {
    queue.async { [self] in typeNext(keys[...]) }
  }

  private func typeNext(_ keys: ArraySlice<UInt32>) {
    guard isReady, let key = keys.first else { return }
    send(ScreenSession.key(key, down: true) + ScreenSession.key(key, down: false))
    queue.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
      self?.typeNext(keys.dropFirst())
    }
  }

  /// Buttons: 1 left, 2 middle, 4 right, 8 and 16 the wheel. Clicks go out at once, and
  /// plain movement at most 50 times a second, since AMT is slow.
  public func movePointer(x: Int, y: Int, buttons: UInt8) {
    queue.async { [self] in
      guard isReady else { return }
      let isScheduled = pointer != nil
      pointer = (x, y, buttons)
      if buttons != sentButtons {
        flushPointer()
      } else if !isScheduled {
        queue.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
          self?.flushPointer()
        }
      }
    }
  }

  private func flushPointer() {
    guard let pointer, !isClosed else { return }
    self.pointer = nil
    sentButtons = pointer.buttons
    send(ScreenSession.pointer(x: pointer.x, y: pointer.y, buttons: pointer.buttons))
  }

  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) {
      [weak self] data, _, isComplete, error in
      guard let self, !isClosed else { return }
      do {
        if let data { try handle([UInt8](data)) }
      } catch {
        return close(error as? AMTError ?? .invalidReply)
      }
      if let error { return close(.connectionLost(error.localizedDescription)) }
      if isComplete { return close(.connectionLost("AMT closed it.")) }
      receive()
    }
  }

  private func handle(_ bytes: [UInt8]) throws {
    var bytes = bytes
    if handshake != nil {
      var rest: [UInt8]?
      for step in try handshake!.receive(bytes) {
        switch step {
        case .send(let message): send(message)
        case .finished(let remaining): rest = remaining
        }
      }
      guard let rest else { return }
      handshake = nil
      bytes = rest
    }
    let output = try session.receive(bytes)
    if !output.send.isEmpty { send(output.send) }
    if output.ready {
      isReady = true
      setTimer(after: Self.keepAliveInterval, repeating: true) { [weak self] in
        guard let self, session.hasDataChannel else { return }
        send(ScreenSession.keepAlive)
      }
      onEvent(.connected)
    }
    if let damage = session.damage, !reportedDamage {
      reportedDamage = true
      onEvent(.damaged(damage))
    }
    if output.updated { onEvent(.frame(session.framebuffer)) }
  }

  private func send(_ bytes: [UInt8]) {
    connection.send(content: Data(bytes), completion: .idempotent)
  }

  private func setTimer(
    after seconds: Double, repeating: Bool = false, _ action: @escaping () -> Void
  ) {
    timer?.cancel()
    let new = DispatchSource.makeTimerSource(queue: queue)
    new.schedule(deadline: .now() + seconds, repeating: repeating ? seconds : .infinity)
    new.setEventHandler(handler: action)
    new.resume()
    timer = new
  }

  private func close(_ error: AMTError) {
    if isClosed { return }
    finish()
    onEvent(.closed(error))
  }

  /// Counts only, never what the tiles show
  private func logCounts() {
    let counts = session.counts
    Self.log.notice(
      """
      tiles: \(counts.plain) plain, \(counts.compressed) compressed \
      (\(counts.received) bytes for \(counts.inflated)), \
      damage: \(self.session.damage ?? "none", privacy: .public)
      """)
  }

  private func finish() {
    if isReady { logCounts() }
    isClosed = true
    isReady = false
    timer?.cancel()
    timer = nil
    connection.stateUpdateHandler = nil
    connection.cancel()
  }
}
