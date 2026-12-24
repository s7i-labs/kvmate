public enum PowerState: Equatable, Sendable {
  case on, sleeping, hibernating, off
  case other(Int)

  /// CIM_AssociatedPowerManagementService.PowerState
  init(cim: Int) {
    switch cim {
    case 2: self = .on
    case 3, 4: self = .sleeping
    case 7: self = .hibernating
    case 6, 8, 9: self = .off
    default: self = .other(cim)
    }
  }
}

public enum ControlMode: Equatable, Sendable {
  case notSetUp, client, admin
  case other(Int)

  init(ips: Int) {
    switch ips {
    case 0: self = .notSetUp
    case 1: self = .client
    case 2: self = .admin
    default: self = .other(ips)
    }
  }
}

/// What AMT reports. A property is nil when AMT didn't say.
public struct AMTStatus: Equatable, Sendable {
  public var power: PowerState?
  public var version: String?
  public var controlMode: ControlMode?
  public var hostName: String?
  public var consentRequired: Bool?
  public var redirectionPort: Bool?
  public var remoteScreen: Bool?
  /// Whether anyone has the remote screen open, this app included
  public var screenInUse: Bool?
  public var serialOverLAN: Bool?
  public var storageRedirection: Bool?
  public var canBootToSetup: Bool?
  /// Whether AMT can ask the system to shut down or restart, instead of cutting it off
  public var canShutDown = false
  public var canRestart = false
  /// Minutes without input after which AMT closes the remote screen
  public var screenTimeout: Int?
  public var activeDisplays: Int?

  public init() {}

  public var majorVersion: Int? { version?.split(separator: ".").first.flatMap { Int($0) } }
  public var screenReady: Bool { redirectionPort == true && remoteScreen == true }
}

public enum PowerAction: CaseIterable, Sendable {
  case on, shutDown, restart, forceOff, forceRestart, onIntoSetup, restartIntoSetup

  var turnsOff: Bool { self == .forceOff || self == .shutDown }
  var intoSetup: Bool { self == .onIntoSetup || self == .restartIntoSetup }

  /// CIM_PowerManagementService.RequestPowerStateChange
  var requestedState: Int {
    switch self {
    case .on, .onIntoSetup: 2
    case .forceOff: 8
    case .forceRestart, .restartIntoSetup: 10
    case .shutDown: 12
    case .restart: 14
    }
  }
}
