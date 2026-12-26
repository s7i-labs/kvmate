/// A disk image on this Mac, as a CD drive of the computer, for as long as this is connected
public final class DriveConnection: RemoteDrive, @unchecked Sendable {
  public enum Event: Sendable {
    /// The computer has the drive
    case connected
    /// How many bytes it has read so far. Comes every two seconds, also when it's the same.
    case read(Int)
    /// The last event
    case closed(any Error)
  }

  private static let keepAliveInterval = 2.0
  /// Handed to the network and not taken yet. More would only wait there.
  private static let mostUnsent = 1 << 18

  private let link: RedirectionLink
  private let image: DiskImage
  private let onEvent: @Sendable (Event) -> Void
  private var session: DriveSession?
  private var unsent = 0
  private var wasConnected = false
  private var silences = 0
  private static let mostSilences = 5

  public init(
    image: DiskImage, host: String, port: Int? = nil, credentials: Credentials,
    security: ConnectionSecurity = .plain, onEvent: @escaping @Sendable (Event) -> Void
  ) {
    link = RedirectionLink(
      .drive, host: host, port: port, credentials: credentials, security: security)
    self.image = image
    self.onEvent = onEvent
  }

  public func start() {
    link.queue.async { [self] in
      link.onData = { [weak self] in try self?.handle($0) }
      link.onClose = { [weak self] in self?.closed($0) }
      link.start()
    }
  }

  /// Takes the drive away without an event
  public func stop() {
    link.queue.async { [self] in
      session = nil
      link.stop()
    }
  }

  private func closed(_ error: any Error) {
    session = nil
    if case AMTError.redirectionRefused(let code) = error {
      onEvent(.closed(AMTError.driveRefused(code)))
    } else {
      onEvent(.closed(error))
    }
  }

  private func handle(_ bytes: [UInt8]) throws {
    if session == nil {
      session = DriveSession(image: image)
      link.setTimer(after: Self.keepAliveInterval, repeating: true) { [weak self] in
        guard let self, let session else { return }
        if session.isConnected {
          onEvent(.read(session.bytesRead))
        } else {
          silences += 1
          if silences > Self.mostSilences {
            return link.close(.connectionLost("AMT didn't connect the drive."))
          }
        }
        if let message = self.session?.keepAlive() { link.send(message) }
      }
      if let first = session?.start() { link.send(first) }
    }
    try session?.receive(bytes)
    sendMore()
  }

  private func sendMore() {
    do {
      while unsent < Self.mostUnsent, let message = try session?.next() {
        unsent += message.count
        link.send(message) { [weak self] in
          self?.unsent -= message.count
          self?.sendMore()
        }
      }
    } catch {
      // Such as when the disk that has the image was unplugged
      link.stop()
      return closed(error)
    }
    if !wasConnected, session?.isConnected == true {
      wasConnected = true
      onEvent(.connected)
    }
  }
}
