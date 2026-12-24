/// What the app asks of a computer. `AMTClient` does it for real, and the demo pretends to.
public protocol Management: AnyObject, Sendable {
  func status() async throws -> AMTStatus
  func network() async throws -> NetworkLink
  func perform(_ action: PowerAction) async throws
  func enableRemoteScreen() async throws
  func enableConsole() async throws
  func hardware() async throws -> Hardware
  func events() async throws -> [HardwareEvent]
  /// Shows a code on the computer's own display. False when consent was already given.
  func requestConsent() async throws -> Bool
  /// False when the code was wrong
  func giveConsent(code: String) async throws -> Bool
  func cancelConsent() async throws
}

/// The network port that AMT uses. A property is nil when AMT didn't say.
public struct NetworkLink: Equatable, Sendable {
  public var isUp: Bool?
  public var bitsPerSecond: Int?

  public init(isUp: Bool? = nil, bitsPerSecond: Int? = nil) {
    self.isUp = isUp
    self.bitsPerSecond = bitsPerSecond
  }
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

/// A connection to a text console. `ConsoleConnection` is the real one.
public protocol RemoteConsole: AnyObject, Sendable {
  func start()
  func stop()
  func send(_ bytes: [UInt8])
}
