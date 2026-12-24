import Foundation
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

  private static let log = Logger(subsystem: "dev.s7i.kvmate", category: "screen")
  private static let keepAliveInterval = 30.0

  private let link: RedirectionLink
  private let onEvent: @Sendable (Event) -> Void
  private var queue: DispatchQueue { link.queue }
  private var session: ScreenSession
  private var isReady = false
  private var reportedDamage = false
  private var pointer: (x: Int, y: Int, buttons: UInt8)?
  private var sentButtons: UInt8 = 0

  public init(
    host: String, port: Int? = nil, credentials: Credentials,
    security: ConnectionSecurity = .plain,
    controlsCompression: Bool = false,
    pictureLimit: Int = PictureLimit.small,
    onEvent: @escaping @Sendable (Event) -> Void
  ) {
    link = RedirectionLink(
      .screen, host: host, port: port, credentials: credentials, security: security)
    session = ScreenSession(
      controlsCompression: controlsCompression, pictureLimit: pictureLimit)
    self.onEvent = onEvent
  }

  public func start() {
    queue.async { [self] in
      link.onData = { [weak self] in try self?.handle($0) }
      link.onClose = { [weak self] in
        guard let self else { return }
        let wasReady = isReady
        ended()
        if wasReady, case .connectionLost = $0, let reason = session.tooLarge {
          onEvent(.closed(reason))
        } else {
          onEvent(.closed($0))
        }
      }
      link.start()
    }
  }

  /// Ends the session without an event
  public func stop() {
    queue.async { [self] in
      ended()
      link.stop()
    }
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
    guard let pointer, isReady else { return }
    self.pointer = nil
    sentButtons = pointer.buttons
    send(ScreenSession.pointer(x: pointer.x, y: pointer.y, buttons: pointer.buttons))
  }

  private func handle(_ bytes: [UInt8]) throws {
    let output = try session.receive(bytes)
    if !output.send.isEmpty { send(output.send) }
    if output.ready {
      isReady = true
      link.setTimer(after: Self.keepAliveInterval, repeating: true) { [weak self] in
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

  private func send(_ bytes: [UInt8]) { link.send(bytes) }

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

  private func ended() {
    if isReady { logCounts() }
    isReady = false
  }
}
