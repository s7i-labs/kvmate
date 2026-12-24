/// A text console over Serial over LAN: what the computer sends to its serial port, and back
public final class ConsoleConnection: RemoteConsole, @unchecked Sendable {
  public enum Event: Sendable {
    case connected
    case text([UInt8])
    /// The last event
    case closed(AMTError)
  }

  private static let keepAliveInterval = 2.0

  private let link: RedirectionLink
  private let onEvent: @Sendable (Event) -> Void
  private var session: SerialSession?

  public init(
    host: String, port: Int? = nil, credentials: Credentials,
    security: ConnectionSecurity = .plain, onEvent: @escaping @Sendable (Event) -> Void
  ) {
    link = RedirectionLink(
      .serial, host: host, port: port, credentials: credentials, security: security)
    self.onEvent = onEvent
  }

  public func start() {
    link.queue.async { [self] in
      link.onData = { [weak self] in try self?.handle($0) }
      link.onClose = { [weak self] in
        self?.session = nil
        self?.onEvent(.closed($0))
      }
      link.start()
    }
  }

  /// Ends the session without an event
  public func stop() {
    link.queue.async { [self] in
      session = nil
      link.stop()
    }
  }

  public func send(_ bytes: [UInt8]) {
    link.queue.async { [self] in
      for message in session?.messages(for: bytes) ?? [] { link.send(message) }
    }
  }

  private func handle(_ bytes: [UInt8]) throws {
    if session == nil {
      session = SerialSession()
      link.setTimer(after: Self.keepAliveInterval, repeating: true) { [weak self] in
        guard let self, let message = session?.keepAlive() else { return }
        link.send(message)
      }
      onEvent(.connected)
    }
    let text = try session?.receive(bytes) ?? []
    if !text.isEmpty { onEvent(.text(text)) }
  }
}
