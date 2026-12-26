import CryptoKit
import Foundation
import Network
import Security

/// A small stand-in for a computer with AMT: the management service over HTTP, and the
/// redirection port with a remote screen. For tests, and for trying the app without a server.
public final class FakeAMT: @unchecked Sendable {
  public static let username = "admin"
  /// What the fake shows on its display when it wants consent
  public static let consentCode = "123456"
  /// Not a real password. This only opens the fake.
  public static let password = "fake-Passw0rd"  // scan:allow opens only the fake
  static let realm = "Digest:00000000000000000000000000000000"

  public struct State: Sendable {
    public var objects = FakeAMT.defaultObjects
    /// Classes with several objects
    public var lists = FakeAMT.defaultLists
    /// The records of the event log, a page at a time
    public var eventPages = FakeAMT.defaultEvents
    /// Added to the time that AMT's clock shows
    public var clockOffset = 0
    /// Nothing uses the serial port
    public var consoleIsSilent = false
    /// What was typed on the text console
    public var consoleInput: [UInt8] = []
    /// Methods that fail, and how
    public var failures: [String: Int] = [:]
    /// The methods called and objects changed, in order
    public var calls: [String] = []
    /// Key and pointer messages from the remote screen
    public var input: [[UInt8]] = []
    public var screenIsBusy = false
    /// How many times a drive is refused, as when AMT hasn't noticed that the last one ended
    public var driveIsBusy = 0
    /// The one that the app offers, while it's connected
    public internal(set) var drive: FakeDrive?
    /// A change arrives as AMT announces it, while the screen is open
    public var screenSize = (width: 1280, height: 720)
    /// Closes the screen, as AMT does, when a picture takes more bytes
    public var pictureLimit = Int.max
    /// Seconds in a minute of `SessionTimeout`, after which an unused screen closes
    public var minute = 60.0
    /// The bytes for each pixel of every whole picture that was sent
    public var pictures: [Int] = []
    public var version = "16.1.25.1932"
    /// Counted down as sign-ins are asked to start over with a new nonce
    public var staleNonces = 0
    /// The accounts besides the main one, by handle
    public var accounts: [Int: [(String, String)]] = [
      1: [("DigestUsername", "helper"), ("AccessPermission", "1")]
        + [2, 4, 5, 13, 19].map { ("Realms", "\($0)") },
      2: [("DigestUsername", "$$uns"), ("AccessPermission", "0"), ("Realms", "3")],
    ]
    public var disabledAccounts: Set<Int> = []
    /// What the main account's password is kept as
    var mainDigest = FakeAMT.digest(FakeAMT.username, FakeAMT.password)
    /// The records of the security log
    public var securityRecords = FakeAMT.defaultSecurityRecords
    /// Changes what is sent, to see what the app makes of it
    public var damage: (@Sendable (String) -> String)?
    /// A computer that is really there, in place of colour bars
    public var machine: (any Machine)?
    /// What the next start is from
    var bootSource: String?
    var nonces: [String] = []
    var screenOpensAt = Date.distantPast
  }

  public private(set) var httpPort = 0
  public private(set) var redirectionPort = 0

  let queue = DispatchQueue(label: "fake-amt")
  private let lock = NSLock()
  private var state = State()
  private var listeners: [NWListener] = []
  private var screens: [FakeScreen] = []
  private let identity: SecIdentity?

  /// Port 0 picks a free one. With an identity, both ports are encrypted.
  public init(httpPort: Int = 0, redirectionPort: Int = 0, identity: SecIdentity? = nil) throws {
    self.identity = identity
    self.httpPort = try listen(on: httpPort) { [unowned self] in
      FakeHTTP(connection: $0, amt: self).receive()
    }
    self.redirectionPort = try listen(on: redirectionPort) { [unowned self] connection in
      if withState({ $0.screenOpensAt }) > Date() { return connection.cancel() }
      let screen = FakeScreen(connection: connection, amt: self)
      screens.append(screen)
      screen.receive()
    }
  }

  public func withState<T>(_ body: (inout State) -> T) -> T {
    lock.withLock { body(&state) }
  }

  public func stop() {
    queue.sync {
      for listener in listeners { listener.cancel() }
      dropScreens(everything: true)
    }
  }

  /// What happens to a remote screen when the computer restarts. Abruptly is without a goodbye.
  public func disconnectScreens(for seconds: Double = 0, abruptly: Bool = false) {
    withState { $0.screenOpensAt = Date() + seconds }
    queue.async { self.dropScreens(abruptly: abruptly) }
  }

  /// AMT closes the drive that the app offers
  public func dropDrive() { queue.async { self.dropScreens(everything: true) } }

  /// The machine turned on or off
  public func powerChanged(isOn: Bool) {
    withState {
      for name in Self.powerClasses { $0.objects[name] = Self.powered(isOn ? "2" : "8") }
    }
    queue.async { self.dropScreens() }
  }

  /// From the machine's serial port
  public func sendToConsoles(_ text: [UInt8]) {
    queue.async { for screen in self.screens { screen.show(text) } }
  }

  private static let powerClasses = [
    "CIM_ServiceAvailableToElement", "CIM_AssociatedPowerManagementService",
  ]

  /// Turns what AMT was asked for into what the machine does, and forgets what was for one start
  private static func change(_ power: String, _ state: inout State) -> MachinePower? {
    let settings = state.objects["AMT_BootSettingData"] ?? []
    func isOn(_ name: String) -> Bool { settings.contains { $0 == (name, "true") } }
    let start: MachinePower.Start =
      isOn("BIOSSetup")
      ? (isOn("UseSOL") ? .textSetup : .setup)
      : isOn("UseIDER") && settings.contains { $0 == ("IDERBootDevice", "1") }
        ? .image
        : state.bootSource?.contains("PXE") == true ? .network : .usual
    switch power {
    case "8": return .off
    case "12": return .shutDown
    case "14": return .restartProperly
    default: break
    }
    state.bootSource = nil
    state.objects["AMT_BootSettingData"] = settings.map {
      ["BIOSSetup", "UseSOL", "UseIDER"].contains($0.0) ? ($0.0, "false") : $0
    }
    return power == "2" ? .on(start) : .restart(start)
  }

  private func dropScreens(abruptly: Bool = false, everything: Bool = false) {
    for screen in screens where everything || !screen.staysOpen {
      abruptly ? screen.reset() : screen.close()
    }
    screens.removeAll { everything || !$0.staysOpen }
  }

  private func listen(on port: Int, _ accept: @escaping @Sendable (NWConnection) -> Void) throws
    -> Int
  {
    let parameters: NWParameters
    if let identity {
      let tls = NWProtocolTLS.Options()
      sec_protocol_options_set_local_identity(
        tls.securityProtocolOptions, sec_identity_create(identity)!)
      parameters = NWParameters(tls: tls)
    } else {
      parameters = .tcp
    }
    parameters.allowLocalEndpointReuse = true
    parameters.requiredLocalEndpoint = .hostPort(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!)
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [queue] connection in
      connection.start(queue: queue)
      accept(connection)
    }
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { state in
      switch state {
      case .ready, .failed, .waiting: ready.signal()
      default: break
      }
    }
    listener.start(queue: queue)
    ready.wait()
    guard listener.state == .ready, let port = listener.port else {
      throw CocoaError(.fileNoSuchFile, userInfo: [NSDebugDescriptionErrorKey: "Port in use"])
    }
    listeners.append(listener)
    return Int(port.rawValue)
  }

  // MARK: Sign-in

  /// The answer that the right password gives. Written apart from the app's own code, so
  /// that a mistake there shows.
  func expectedResponse(
    nonce: String, count: String, cnonce: String, method: String = "POST", uri: String
  ) -> String {
    let user = withState { $0.mainDigest }
    let hash = Self.hash
    return hash("\(user):\(nonce):\(count):\(cnonce):auth:\(hash("\(method):\(uri)"))")
  }

  private static func hash(_ text: String) -> String {
    Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static func digest(_ username: String, _ password: String) -> String {
    hash("\(username):\(realm):\(password)")
  }

  // MARK: Management

  private static func powered(_ state: String) -> [(String, String)] {
    [("PowerState", state)]
      + ["8", "10", "12", "14"].map { ("AvailableRequestedPowerStates", $0) }
  }

  static let defaultObjects: [String: [(String, String)]] = [
    "CIM_ServiceAvailableToElement": powered("2"),
    // Only QuMesh reads these two, and the AMT version in CIM_SoftwareIdentity
    "CIM_AssociatedPowerManagementService": powered("2"),
    "CIM_ComputerSystem": [("ElementName", "Managed System"), ("Name", "Intel(r) AMT")],
    "AMT_GeneralSettings": [("HostName", "fake-server"), ("DigestRealm", realm)],
    "IPS_HostBasedSetupService": [("CurrentControlMode", "2")],
    // Only MeshCommander reads these two, and it stops halfway without the first
    "AMT_SetupAndConfigurationService": [
      ("CreationClassName", "AMT_SetupAndConfigurationService"), ("ProvisioningMode", "1"),
      ("ProvisioningState", "2"),
    ],
    "CIM_BootService": [
      ("ElementName", "Intel(r) AMT Boot Service"), ("EnabledState", "32769"),
    ],
    "IPS_OptInService": [("OptInRequired", "0"), ("OptInState", "0")],
    "AMT_RedirectionService": [
      ("ElementName", "Intel(r) AMT Redirection Service"), ("EnabledState", "32771"),
      ("ListenerEnabled", "true"),
    ],
    "CIM_KVMRedirectionSAP": [("EnabledState", "6"), ("RequestedState", "2")],
    "IPS_KVMRedirectionSettingData": [("DefaultScreen", "0"), ("SessionTimeout", "3")],
    "IPS_PowerManagementService": [
      ("Name", "Intel(r) AMT Power Management Service"), ("OSPowerSavingState", "2"),
    ],
    "IPS_ScreenSettingData": [("IsActive", "true"), ("IsActive", "true"), ("IsActive", "false")],
    "AMT_EthernetPortSettings": [
      ("DHCPEnabled", "true"), ("DefaultGateway", "192.168.1.1"),
      ("InstanceID", "Intel(r) AMT Ethernet Port Settings 0"), ("IPAddress", "192.168.1.20"),
      ("IpSyncEnabled", "true"), ("LinkIsUp", "true"), ("LinkPolicy", "1"),
      ("LinkPolicy", "14"), ("MACAddress", "02-00-00-00-00-01"),
      ("PrimaryDNS", "192.168.1.1"),
      ("SharedStaticIp", "false"), ("SubnetMask", "255.255.255.0"),
    ],
    "CIM_WiFiPort": [("EnabledState", "3")],
    "CIM_EthernetPort": [("Speed", "2500000000")],
    "AMT_BootCapabilities": [
      ("BIOSSetup", "true"), ("ForcePXEBoot", "true"), ("ForceHardDriveBoot", "true"),
      ("ForceCDorDVDBoot", "false"), ("ForceWinREBoot", "true"), ("SOL", "true"),
      ("IDER", "true"),
    ],
    "CIM_Chassis": [
      ("Manufacturer", "Fake Computers"), ("Model", "Fake 800 G9"), ("SerialNumber", "FAKE0001"),
    ],
    "CIM_ComputerSystemPackage": [("PlatformGUID", "46414B45000000000000000000000001")],
    "CIM_Card": [("Manufacturer", "Fake Computers"), ("Model", "8AB8")],
    "CIM_BIOSElement": [
      ("Version", "U21 Ver. 02.17"),
      ("ReleaseDate", "<c:Datetime>2026-03-05T00:00:00Z</c:Datetime>"),
    ],
    "AMT_BootSettingData": [
      ("BIOSLastStatus", "2"), ("BIOSSetup", "false"), ("BootMediaIndex", "0"),
      ("ElementName", "Intel(r) AMT Boot Configuration Settings"), ("UseIDER", "true"),
      ("UefiBootNumberOfParams", "0"), ("UefiBootParametersArray", ""),
    ],
  ]

  public static let recoveryPath = "\\EFI\\Microsoft\\Boot\\bootmgfw.efi"

  /// Says which power scheme is in use, as a reference to it
  public static func powerScheme(_ id: String, _ isCurrent: String) -> [(String, String)] {
    [
      ("IsCurrent", isCurrent),
      (
        "SettingData",
        "<b:Address>default</b:Address><b:ReferenceParameters><c:ResourceURI>"
          + "http://intel.com/wbem/wscim/1/amt-schema/1/AMT_SystemPowerScheme</c:ResourceURI>"
          + "<c:SelectorSet><c:Selector Name=\"InstanceID\">Intel(r) AMT: Power Scheme"
          + "</c:Selector><c:Selector Name=\"SchemeGUID\">\(id)</c:Selector></c:SelectorSet>"
          + "</b:ReferenceParameters>"
      ),
    ]
  }

  static let defaultLists: [String: [[(String, String)]]] = [
    "CIM_WiFiEndpointSettings": [
      [
        ("AuthenticationMethod", "1"), ("ElementName", "Endpoint User Settings"),
        ("InstanceID", "Intel(r) AMT:WiFi Endpoint User Settings"), ("Priority", "0"),
      ],
      [
        ("AuthenticationMethod", "6"), ("ElementName", "Office"),
        ("InstanceID", "Intel(r) AMT:WiFi Endpoint Settings Office"), ("Priority", "1"),
        ("SSID", "Office"),
      ],
    ],
    "AMT_SystemPowerScheme": [
      [("Description", "Desktop: ON in S0"), ("SchemeGUID", "scheme-1")],
      [("Description", "Desktop: ON in S0, ME Wake in S3, S4-5"), ("SchemeGUID", "scheme-2")],
    ],
    "CIM_ElementSettingData": [powerScheme("scheme-1", "2"), powerScheme("scheme-2", "1")],
    "CIM_BootSourceSetting": [
      [("InstanceID", "Intel(r) AMT: Force PXE Boot")],
      [
        ("BIOSBootString", "WinRe"), ("BootString", recoveryPath),
        ("InstanceID", "Intel(r) AMT: Force OCR UEFI Boot Option 1"),
      ],
    ],
    "CIM_SystemPackaging": [[("PlatformGUID", "46414B45000000000000000000000001")]],
    "CIM_Processor": [[("DeviceID", "CPU 0")]],
    "CIM_Chip": [
      [("Manufacturer", "Intel(R) Corporation"), ("Version", "Intel(R)  Core(TM) i7-12700")],
      [("Manufacturer", "Fake Memory")],
    ],
    "CIM_PhysicalMemory": ["DIMM1", "DIMM2"].map {
      [
        ("BankLabel", $0), ("Capacity", "17179869184"), ("Manufacturer", "Fake Memory"),
        ("MemoryType", "34"), ("PartNumber", "FM-16G      "),
      ]
    },
    "CIM_MediaAccessDevice": [[("MaxMediaSize", "512110190")]],
    "CIM_PhysicalPackage": [
      [("Model", "Fake 800 G9")], [("Model", "Fake SSD 512GB"), ("SerialNumber", "SSD0001")],
    ],
  ]

  /// A record of the event log
  public static func event(
    _ time: Int, sensor: UInt8, offset: UInt8 = 0, severity: UInt8 = 4, entity: UInt8 = 34,
    data: [UInt8] = []
  ) -> [UInt8] {
    [0, 8, 16, 24].map { UInt8(time >> $0 & 255) }
      + [255, sensor, 111, offset, 104, severity, 255, entity, 0]
      + data + [UInt8](repeating: 0, count: 8 - data.count)
  }

  /// A record of the security log
  public static func securityRecord(
    _ code: Int, by account: String?, at time: Int, from address: String = ""
  ) -> [UInt8] {
    func pair(_ number: Int) -> [UInt8] { [UInt8(number >> 8 & 255), UInt8(number & 255)] }
    func text(_ text: String) -> [UInt8] { [UInt8(text.utf8.count)] + Array(text.utf8) }
    let start: [UInt8] = pair(code / 100) + pair(code % 100)
    let who: [UInt8] = account.map { [0] + text($0) } ?? [2]
    let when: [UInt8] = pair(time >> 16) + pair(time & 0xFFFF)
    return start + who + when + [0] + text(address) + [0]
  }

  static let defaultSecurityRecords = [
    securityRecord(1601, by: nil, at: 1_797_000_000),
    securityRecord(1605, by: "admin", at: 1_797_100_000, from: "192.168.1.9"),
    securityRecord(1703, by: "admin", at: 1_797_200_000, from: "192.168.1.9"),
  ]

  static let defaultEvents: [[[UInt8]]] = [
    [
      event(1_798_000_000, sensor: 15, offset: 2, data: [64, 19]),
      event(1_798_000_100, sensor: 5, severity: 16, entity: 23),
    ],
    [
      [UInt8](repeating: 0, count: 21),
      event(1_798_000_200, sensor: 30, severity: 8, entity: 0),
      event(1_798_000_300, sensor: 6, entity: 38, data: [255, 3, 0]),
    ],
  ]

  /// The body of a reply, or nil for an error. The envelope says what the prefix g is.
  func answer(_ message: String) -> String? {
    guard let uri = message.firstMatch(of: /ResourceURI>([^<]+)</)?.1,
      let action = message.firstMatch(of: /Action>([^<]+)</)?.1.split(separator: "/").last
    else { return nil }
    let name = String(uri.split(separator: "/").last ?? "")
    return withState { state in
      func xml(_ properties: [(String, String)]) -> String {
        "<g:\(name)>"
          + properties.map { "<g:\($0.0)>\($0.1)</g:\($0.0)>" }.joined() + "</g:\(name)>"
      }
      func set(_ property: String, _ value: String) {
        state.objects[name]?.removeAll { $0.0 == property }
        state.objects[name]?.append((property, value))
      }
      switch action {
      case "Get":
        return state.objects[name].map(xml)
      case "Enumerate":
        return "<n:EnumerateResponse><n:EnumerationContext>context-1</n:EnumerationContext>"
          + "</n:EnumerateResponse>"
      case "Pull":
        if name == "CIM_SoftwareIdentity" {
          state.lists[name] = [[("InstanceID", "AMT"), ("VersionString", state.version)]]
        }
        guard let objects = state.lists[name] ?? state.objects[name].map({ [$0] }) else {
          return nil
        }
        // The first page is empty, since AMT may split a list
        if message.contains("context-1") {
          return "<n:PullResponse><n:EnumerationContext>context-2</n:EnumerationContext>"
            + "<n:Items/></n:PullResponse>"
        }
        return "<n:PullResponse><n:Items>\(objects.map(xml).joined())</n:Items><n:EndOfSequence/>"
          + "</n:PullResponse>"
      case "Put":
        let properties = message.matches(of: /<r:(\w+)>([^<]*)<\/r:/).map {
          (String($0.1), String($0.2))
        }
        // It has several, so the one that's meant must be named
        if name == "AMT_EthernetPortSettings",
          !message.contains(
            "Selector Name=\"InstanceID\">Intel(r) AMT Ethernet Port Settings 0<")
        {
          return nil
        }
        // As AMT does
        if properties.contains(where: { $0.0 == "BIOSLastStatus" }) { return nil }
        state.objects[name] = properties
        state.calls.append("Put \(name)")
        return xml(properties)
      case "Delete":
        guard let id = message.firstMatch(of: /Selector Name="InstanceID">([^<]*)</)?.1,
          let index = state.lists[name]?.firstIndex(where: { object in
            object.contains { $0 == ("InstanceID", String(id)) }
          })
        else { return nil }
        state.lists[name]?.remove(at: index)
        state.calls.append("Delete \(name)")
        return ""
      default:
        state.calls.append("\(action) \(name)")
        var result = state.failures[String(action)] ?? 0
        var output = ""
        switch action {
        case "RequestOSPowerSavingStateChange":
          let new = message.firstMatch(of: /OSPowerSavingState>(\d)</)?.1 ?? "?"
          state.calls.append("saving \(new)")
          set("OSPowerSavingState", String(new))
        case "StartOptIn": set("OptInState", "2")
        case "CancelOptIn": set("OptInState", "0")
        case "SendOptInCode":
          let isRight = message.contains("OptInCode>\(Self.consentCode)<")
          // A wrong code takes the old one away
          set("OptInState", isRight ? "3" : "0")
          result = isRight ? 0 : 2066
        case "GetLowAccuracyTimeSynch":
          let now = Int(Date().timeIntervalSince1970) + state.clockOffset
          output = "<g:Ta0>\(now)</g:Ta0>"
        case "PositionToFirstRecord":
          output = "<g:IterationIdentifier>0</g:IterationIdentifier>"
        case "GetRecords":
          let page =
            message.firstMatch(of: /IterationIdentifier>(\d+)</).flatMap { Int($0.1) } ?? 0
          guard state.eventPages.indices.contains(page) else {
            result = 2
            break
          }
          let isLast = page == state.eventPages.count - 1
          output =
            "<g:IterationIdentifier>\(page + 1)</g:IterationIdentifier>"
            + "<g:NoMoreRecords>\(isLast)</g:NoMoreRecords>"
            + state.eventPages[page].map {
              "<g:RecordArray>\(Data($0).base64EncodedString())</g:RecordArray>"
            }.joined()
        case "ChangeBootOrder":
          let source = message.firstMatch(of: /Selector Name="InstanceID">([^<]*)</)?.1
          state.calls.append("boot from \(source ?? "usual")")
          state.bootSource = source.map(String.init)
        case let method where result == 0 && Self.accountMethods.contains(String(method)):
          (result, output) = Self.changeAccounts(String(method), message, &state)
        case "ReadRecords":
          // One at a time, since AMT splits a long log
          let start = message.firstMatch(of: /StartIndex>(\d+)</).flatMap { Int($0.1) } ?? 1
          output = "<g:TotalRecordCount>\(state.securityRecords.count)</g:TotalRecordCount>"
          if state.securityRecords.indices.contains(start - 1) {
            let record = Data(state.securityRecords[start - 1]).base64EncodedString()
            output +=
              "<g:RecordsReturned>1</g:RecordsReturned><g:EventRecords>\(record)</g:EventRecords>"
          }
        case "AddWiFiSettings":
          let input = message.matches(of: /<q:(\w+)>([^<]*)<\/q:/).map {
            (String($0.1), String($0.2))
          }
          state.lists["CIM_WiFiEndpointSettings"]?.append(input)
        case "RequestStateChange" where name == "CIM_WiFiPort":
          if let new = message.firstMatch(of: /RequestedState>(\d+)</)?.1 {
            set("EnabledState", String(new))
          }
        case "RequestStateChange" where name == "AMT_RedirectionService":
          if let new = message.firstMatch(of: /RequestedState>(\d+)</)?.1 {
            set("EnabledState", String(new))
          }
        default: break
        }
        if name == "CIM_KVMRedirectionSAP" {
          set("EnabledState", message.contains("RequestedState>3<") ? "3" : "6")
        }
        if result == 0, let power = message.firstMatch(of: /PowerState>(\d+)</)?.1 {
          state.calls.append("power \(power)")
          if let machine = state.machine {
            if let change = Self.change(String(power), &state) { machine.perform(change) }
          } else {
            for name in Self.powerClasses {
              state.objects[name] = Self.powered(["8", "12"].contains(power) ? "8" : "2")
            }
            state.screenOpensAt = Date() + 6
            queue.asyncAfter(deadline: .now() + 0.5) { self.dropScreens() }
          }
        }
        return
          "<g:\(action)_OUTPUT>\(output)<g:ReturnValue>\(result)</g:ReturnValue>"
          + "</g:\(action)_OUTPUT>"
      }
    }
  }

  // MARK: Accounts

  private static let accountMethods: Set<String> = [
    "GetAdminAclEntry", "SetAdminAclEntryEx", "EnumerateUserAclEntries", "GetUserAclEntryEx",
    "GetAclEnabledState", "SetAclEnabledState", "AddUserAclEntryEx", "UpdateUserAclEntryEx",
    "RemoveUserAclEntry",
  ]

  /// What a method returns, and the rest of its reply
  private static func changeAccounts(_ method: String, _ message: String, _ state: inout State)
    -> (Int, String)
  {
    let input = message.matches(of: /<r:(\w+)>([^<]*)<\/r:/).map {
      (String($0.1), String($0.2))
    }
    func value(_ name: String) -> String? { input.first { $0.0 == name }?.1 }
    let entry = input.filter { $0.0 != "Handle" }
    switch method {
    case "GetAdminAclEntry": return (0, "<g:Username>\(username)</g:Username>")
    case "SetAdminAclEntryEx":
      guard value("Username") == username,
        let digest = value("DigestPassword").flatMap({ Data(base64Encoded: $0) }),
        digest.count == 16
      else { return (1, "") }
      state.mainDigest = digest.map { String(format: "%02x", $0) }.joined()
      return (0, "")
    case "EnumerateUserAclEntries":
      let handles = state.accounts.keys.sorted().map { "<g:Handles>\($0)</g:Handles>" }
      return (0, "<g:TotalCount>\(handles.count)</g:TotalCount>" + handles.joined())
    case "AddUserAclEntryEx":
      state.accounts[1 + (state.accounts.keys.max() ?? 0)] = entry
      return (0, "")
    default: break
    }
    // The others are about one account
    guard let handle = value("Handle").flatMap({ Int($0) }), let account = state.accounts[handle]
    else { return (1, "") }
    switch method {
    case "GetUserAclEntryEx":
      let shown = account.filter { $0.0 != "DigestPassword" }
      return (0, shown.map { "<g:\($0.0)>\($0.1)</g:\($0.0)>" }.joined())
    case "GetAclEnabledState":
      return (0, "<g:Enabled>\(!state.disabledAccounts.contains(handle))</g:Enabled>")
    case "SetAclEnabledState":
      if value("Enabled") == "true" {
        state.disabledAccounts.remove(handle)
      } else {
        state.disabledAccounts.insert(handle)
      }
    case "UpdateUserAclEntryEx": state.accounts[handle] = entry
    default: state.accounts[handle] = nil
    }
    return (0, "")
  }
}
