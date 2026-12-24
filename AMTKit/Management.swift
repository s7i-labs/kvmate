/// What the app asks of a computer. `AMTClient` does it for real, and the demo pretends to.
public protocol Management: AnyObject, Sendable {
  func status() async throws -> AMTStatus
  func perform(_ action: PowerAction) async throws
  func enableRemoteScreen() async throws
  /// Shows a code on the computer's own display. False when consent was already given.
  func requestConsent() async throws -> Bool
  /// False when the code was wrong
  func giveConsent(code: String) async throws -> Bool
  func cancelConsent() async throws
}

/// A connection to a remote screen. `ScreenConnection` is the real one.
public protocol RemoteScreen: AnyObject, Sendable {
  func start()
  func stop()
  func send(key: UInt32, down: Bool)
  func press(_ keys: [UInt32])
  func type(_ keys: [UInt32])
  func movePointer(x: Int, y: Int, buttons: UInt8)
}
