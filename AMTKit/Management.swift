/// What the app asks of a computer. `AMTClient` does it for real, and the demo pretends to.
public protocol Management: AnyObject, Sendable {
  func status() async throws -> AMTStatus
  func network() async throws -> NetworkLink
  func perform(_ action: PowerAction) async throws
  func wake() async throws
  func answersWhenOff() async throws -> Bool?
  /// Which display the remote screen shows. AMT keeps it.
  func showDisplay(_ number: Int) async throws
  func enableRemoteScreen() async throws
  func enableConsole() async throws
  func hardware() async throws -> Hardware
  func events() async throws -> [HardwareEvent]
  func securityLog() async throws -> [SecurityEvent]
  /// Shows a code on the computer's own display. False when consent was already given.
  func requestConsent() async throws -> Bool
  /// False when the code was wrong
  func giveConsent(code: String) async throws -> Bool
  func cancelConsent() async throws

  // What changes AMT itself. Assistants must never get any of these.

  func accounts() async throws -> [AMTAccount]
  func setPassword(_ password: String, of account: AMTAccount) async throws
  func addAccount(_ name: String, password: String, access: AMTAccount.Access) async throws
  func setAccount(_ account: AMTAccount, isOn: Bool) async throws
  func removeAccount(_ account: AMTAccount) async throws
  func addressing() async throws -> Addressing?
  /// Returns even when the connection was lost, since AMT may move before it answers
  func setAddressing(_ addressing: Addressing) async throws
  func wifi() async throws -> WiFi?
  func setWiFi(_ use: WiFi.Use) async throws
  func addNetwork(_ network: WiFi.Network, password: String) async throws
  func removeNetwork(_ network: WiFi.Network) async throws
  func setConsent(_ policy: ConsentPolicy) async throws
  func setFeature(_ feature: RemoteFeature, isOn: Bool) async throws
  /// After how many minutes without use AMT closes the remote screen. 0 is never.
  func setScreenTimeout(minutes: Int) async throws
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
  func movePointer(x: Int, y: Int, buttons: UInt8)
}

/// A disk image as a drive of the computer. `DriveConnection` is the real one.
public protocol RemoteDrive: AnyObject, Sendable {
  func start()
  func stop()
}

/// A connection to a text console. `ConsoleConnection` is the real one.
public protocol RemoteConsole: AnyObject, Sendable {
  func start()
  func stop()
  func send(_ bytes: [UInt8])
}
