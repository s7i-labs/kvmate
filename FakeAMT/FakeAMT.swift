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
    public var version = "16.1.25.1932"
    /// Counted down as sign-ins are asked to start over with a new nonce
    public var staleNonces = 0
    var nonce = "nonce-0"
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
      dropScreens()
    }
  }

  /// What happens to a remote screen when the computer restarts
  public func disconnectScreens(for seconds: Double = 0) {
    withState { $0.screenOpensAt = Date() + seconds }
    queue.async { self.dropScreens() }
  }

  private func dropScreens() {
    for screen in screens { screen.close() }
    screens = []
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
  static func expectedResponse(
    username: String, nonce: String, count: String, cnonce: String, method: String = "POST",
    uri: String
  ) -> String {
    func hash(_ text: String) -> String {
      Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    let user = hash("\(username):\(realm):\(password)")
    return hash("\(user):\(nonce):\(count):\(cnonce):auth:\(hash("\(method):\(uri)"))")
  }

  // MARK: Management

  private static func powered(_ state: String) -> [(String, String)] {
    [("PowerState", state)]
      + ["8", "10", "12", "14"].map { ("AvailableRequestedPowerStates", $0) }
  }

  static let defaultObjects: [String: [(String, String)]] = [
    "CIM_ServiceAvailableToElement": powered("2"),
    "AMT_GeneralSettings": [("HostName", "fake-server")],
    "IPS_HostBasedSetupService": [("CurrentControlMode", "2")],
    "IPS_OptInService": [("OptInRequired", "0"), ("OptInState", "0")],
    "AMT_RedirectionService": [
      ("ElementName", "Intel(r) AMT Redirection Service"), ("EnabledState", "32771"),
      ("ListenerEnabled", "true"),
    ],
    "CIM_KVMRedirectionSAP": [("EnabledState", "6"), ("RequestedState", "2")],
    "IPS_KVMRedirectionSettingData": [("SessionTimeout", "3")],
    "IPS_ScreenSettingData": [("IsActive", "true"), ("IsActive", "true"), ("IsActive", "false")],
    "AMT_EthernetPortSettings": [("LinkIsUp", "true")],
    "CIM_EthernetPort": [("Speed", "2500000000")],
    "AMT_BootCapabilities": [
      ("BIOSSetup", "true"), ("ForcePXEBoot", "true"), ("ForceHardDriveBoot", "true"),
      ("ForceCDorDVDBoot", "false"),
    ],
    "CIM_Chassis": [
      ("Manufacturer", "Fake Computers"), ("Model", "Fake 800 G9"), ("SerialNumber", "FAKE0001"),
    ],
    "CIM_Card": [("Manufacturer", "Fake Computers"), ("Model", "8AB8")],
    "CIM_BIOSElement": [
      ("Version", "U21 Ver. 02.17"),
      ("ReleaseDate", "<c:Datetime xmlns:c=\"common\">2026-03-05T00:00:00Z</c:Datetime>"),
    ],
    "AMT_BootSettingData": [
      ("BIOSLastStatus", "2"), ("BIOSSetup", "false"), ("BootMediaIndex", "0"),
      ("ElementName", "Intel(r) AMT Boot Configuration Settings"), ("UseIDER", "true"),
    ],
  ]

  static let defaultLists: [String: [[(String, String)]]] = [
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

  /// The body of a reply, or nil for an error
  func answer(_ message: String) -> String? {
    guard let uri = message.firstMatch(of: /ResourceURI>([^<]+)</)?.1,
      let action = message.firstMatch(of: /Action>([^<]+)</)?.1.split(separator: "/").last
    else { return nil }
    let name = String(uri.split(separator: "/").last ?? "")
    return withState { state in
      func xml(_ properties: [(String, String)]) -> String {
        "<g:\(name) xmlns:g=\"\(uri)\">"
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
        // As AMT does
        if properties.contains(where: { $0.0 == "BIOSLastStatus" }) { return nil }
        state.objects[name] = properties
        state.calls.append("Put \(name)")
        return xml(properties)
      default:
        state.calls.append("\(action) \(name)")
        var result = state.failures[String(action)] ?? 0
        var output = ""
        switch action {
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
        case "RequestStateChange" where name == "AMT_RedirectionService":
          if let new = message.firstMatch(of: /RequestedState>(\d+)</)?.1 {
            set("EnabledState", String(new))
          }
        default: break
        }
        if name == "CIM_KVMRedirectionSAP" { set("EnabledState", "6") }
        if result == 0, let power = message.firstMatch(of: /PowerState>(\d+)</)?.1 {
          state.calls.append("power \(power)")
          state.objects["CIM_ServiceAvailableToElement"] = Self.powered(
            ["8", "12"].contains(power) ? "8" : "2")
          state.screenOpensAt = Date() + 6
          queue.asyncAfter(deadline: .now() + 0.5) { self.dropScreens() }
        }
        return
          "<g:\(action)_OUTPUT xmlns:g=\"\(uri)\">\(output)<g:ReturnValue>\(result)</g:ReturnValue>"
          + "</g:\(action)_OUTPUT>"
      }
    }
  }
}
