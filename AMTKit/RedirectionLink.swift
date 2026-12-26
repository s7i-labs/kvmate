import Foundation
import Network

/// One connection to AMT's redirection port (16995 with TLS, or 16994 without), signed in and
/// opened for a service. What follows belongs to that service. Everything runs on `queue`.
final class RedirectionLink: @unchecked Sendable {
  private static let handshakeTimeout = 15.0

  let queue: DispatchQueue
  private let service: RedirectionHandshake.Service
  private let connection: NWConnection
  private let trust: TrustCheck
  private var handshake: RedirectionHandshake?
  private(set) var isClosed = false
  private var wasReached = false
  private var timer: DispatchSourceTimer?

  /// Gets what arrives once the service is open. The first call says that it is, and may be empty.
  var onData: (([UInt8]) throws -> Void)?
  /// Called once, unless it was stopped from here
  var onClose: ((AMTError) -> Void)?

  init(
    _ service: RedirectionHandshake.Service, host: String, port: Int?, credentials: Credentials,
    security: ConnectionSecurity
  ) {
    let options = NWProtocolTCP.Options()
    options.noDelay = true
    options.connectionTimeout = 8
    // Notices when the other end is gone without a word
    options.enableKeepalive = true
    options.keepaliveIdle = 5
    options.keepaliveInterval = 3
    options.keepaliveCount = 3
    self.service = service
    queue = DispatchQueue(label: "amt-redirection")
    trust = TrustCheck(security)
    let port =
      port
      ?? (security.isEncrypted
        ? ScreenConnection.secureRedirectionPort : ScreenConnection.redirectionPort)
    connection = NWConnection(
      host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port))!,
      using: .amt(options, tls: security.isEncrypted ? trust : nil, queue: queue))
    handshake = RedirectionHandshake(service, credentials: credentials)
  }

  func start() {
    connection.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        wasReached = true
        send(service.start)
        receive()
      case .waiting(let error), .failed(let error):
        if let fingerprint = trust.rejected {
          close(.untrusted(fingerprint))
        } else if wasReached {
          // Usually `receive` hears of it first
          close(.connectionLost(error.localizedDescription))
        } else {
          close(.unreachable(error.localizedDescription))
        }
      default: break
      }
    }
    // The service sets its own timer once it's running, which ends this one
    setTimer(after: Self.handshakeTimeout) { [weak self] in
      self?.close(.connectionLost("AMT stopped answering."))
    }
    connection.start(queue: queue)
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
    guard handshake != nil else { return try onData?(bytes) ?? () }
    for step in try handshake!.receive(bytes) {
      switch step {
      case .send(let message): send(message)
      case .finished(let rest):
        handshake = nil
        return try onData?(rest) ?? ()
      }
    }
  }

  func send(_ bytes: [UInt8]) {
    connection.send(content: Data(bytes), completion: .idempotent)
  }

  /// Calls back once the network has taken it, unless the connection ended
  func send(_ bytes: [UInt8], then: @escaping @Sendable () -> Void) {
    connection.send(
      content: Data(bytes),
      completion: .contentProcessed { [weak self] error in
        if error == nil, self?.isClosed == false { then() }
      })
  }

  /// Replaces the one before it
  func setTimer(
    after seconds: Double, repeating: Bool = false, _ action: @escaping () -> Void
  ) {
    timer?.cancel()
    let new = DispatchSource.makeTimerSource(queue: queue)
    new.schedule(deadline: .now() + seconds, repeating: repeating ? seconds : .infinity)
    new.setEventHandler(handler: action)
    new.resume()
    timer = new
  }

  func close(_ error: AMTError) {
    if isClosed { return }
    let onClose = onClose
    stop()
    onClose?(error)
  }

  func stop() {
    isClosed = true
    timer?.cancel()
    timer = nil
    connection.stateUpdateHandler = nil
    connection.cancel()
  }
}
