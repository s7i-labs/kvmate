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
  /// The computer counts as on, but its system saves power and shows nothing
  public var isAsleep = false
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
  /// The address of whoever has it open, when AMT says
  public var screenUser: String?
  public var serialOverLAN: Bool?
  public var storageRedirection: Bool?
  public var canBootToSetup: Bool?
  /// BIOS setup can also be shown as text, on the text console
  public var canBootToTextSetup = false
  /// What it can start from once, instead of its usual choice
  public var bootDevices: [BootDevice] = []
  /// Whether AMT can ask the system to shut down or restart, instead of cutting it off
  public var canShutDown = false
  public var canRestart = false
  /// Minutes without input after which AMT closes the remote screen
  public var screenTimeout: Int?
  /// The numbers of the connected displays, from 0
  public var displays: [Int]?
  /// The one that the remote screen shows
  public var shownDisplay: Int?

  public init() {}

  public var activeDisplays: Int? { displays?.count }
  public var majorVersion: Int? { version?.split(separator: ".").first.flatMap { Int($0) } }
  public var screenReady: Bool { redirectionPort == true && remoteScreen == true }
  public var consoleReady: Bool { redirectionPort == true && serialOverLAN == true }
}

public enum BootDevice: CaseIterable, Sendable {
  case network, disk, disc
  /// Windows' own repair tools, on the computer's disk
  case recovery
  /// On this Mac. A `DriveConnection` has to be open.
  case image

  /// What AMT_BootCapabilities calls it
  var capability: String {
    switch self {
    case .network: "ForcePXEBoot"
    case .disk: "ForceHardDriveBoot"
    case .disc: "ForceCDorDVDBoot"
    case .recovery: "ForceWinREBoot"
    case .image: "IDER"
    }
  }

  /// The InstanceID of its CIM_BootSourceSetting. Nil when each computer has its own, or it's
  /// chosen in another way.
  var source: String? {
    switch self {
    case .network: "Intel(r) AMT: Force PXE Boot"
    case .disk: "Intel(r) AMT: Force Hard-drive Boot"
    case .disc: "Intel(r) AMT: Force CD/DVD Boot"
    case .recovery, .image: nil
    }
  }
}

public enum PowerAction: Hashable, Sendable {
  case on, shutDown, restart, forceOff, forceRestart, onIntoSetup, restartIntoSetup
  /// On the text console instead of the remote screen
  case onIntoTextSetup, restartIntoTextSetup
  case onFrom(BootDevice)
  case restartFrom(BootDevice)

  var turnsOff: Bool { self == .forceOff || self == .shutDown }
  var intoSetup: Bool { self == .onIntoSetup || self == .restartIntoSetup || asText }
  var asText: Bool { self == .onIntoTextSetup || self == .restartIntoTextSetup }

  public var device: BootDevice? {
    switch self {
    case .onFrom(let device), .restartFrom(let device): device
    default: nil
    }
  }

  /// CIM_PowerManagementService.RequestPowerStateChange
  var requestedState: Int {
    switch self {
    case .on, .onIntoSetup, .onIntoTextSetup, .onFrom: 2
    case .forceOff: 8
    case .forceRestart, .restartIntoSetup, .restartIntoTextSetup, .restartFrom: 10
    case .shutDown: 12
    case .restart: 14
    }
  }
}
