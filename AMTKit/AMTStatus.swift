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
  /// Consent is wanted for more than the remote screen
  public var consentRequiredForAll = false
  public var redirectionPort: Bool?
  public var remoteScreen: Bool?
  /// Whether anyone has the remote screen open, this app included
  public var screenInUse: Bool?
  public var serialOverLAN: Bool?
  public var storageRedirection: Bool?
  public var canBootToSetup: Bool?
  /// What it can start from once, instead of its usual choice
  public var bootDevices: [BootDevice] = []
  /// Whether AMT can ask the system to shut down or restart, instead of cutting it off
  public var canShutDown = false
  public var canRestart = false
  /// Minutes without input after which AMT closes the remote screen
  public var screenTimeout: Int?
  public var activeDisplays: Int?

  public init() {}

  public var majorVersion: Int? { version?.split(separator: ".").first.flatMap { Int($0) } }
  public var screenReady: Bool { redirectionPort == true && remoteScreen == true }
  public var consoleReady: Bool { redirectionPort == true && serialOverLAN == true }
}

public enum BootDevice: CaseIterable, Sendable {
  case network, disk, disc

  /// What AMT_BootCapabilities calls it
  var capability: String {
    switch self {
    case .network: "ForcePXEBoot"
    case .disk: "ForceHardDriveBoot"
    case .disc: "ForceCDorDVDBoot"
    }
  }

  /// The InstanceID of its CIM_BootSourceSetting
  var source: String {
    switch self {
    case .network: "Intel(r) AMT: Force PXE Boot"
    case .disk: "Intel(r) AMT: Force Hard-drive Boot"
    case .disc: "Intel(r) AMT: Force CD/DVD Boot"
    }
  }
}

public enum PowerAction: Hashable, Sendable {
  case on, shutDown, restart, forceOff, forceRestart, onIntoSetup, restartIntoSetup
  case onFrom(BootDevice)
  case restartFrom(BootDevice)

  var turnsOff: Bool { self == .forceOff || self == .shutDown }
  var intoSetup: Bool { self == .onIntoSetup || self == .restartIntoSetup }

  public var device: BootDevice? {
    switch self {
    case .onFrom(let device), .restartFrom(let device): device
    default: nil
    }
  }

  /// CIM_PowerManagementService.RequestPowerStateChange
  var requestedState: Int {
    switch self {
    case .on, .onIntoSetup, .onFrom: 2
    case .forceOff: 8
    case .forceRestart, .restartIntoSetup, .restartFrom: 10
    case .shutDown: 12
    case .restart: 14
    }
  }
}
