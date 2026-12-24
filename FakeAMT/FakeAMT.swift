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
    "AMT_BootCapabilities": [("BIOSSetup", "true")],
    "AMT_BootSettingData": [
      ("BIOSLastStatus", "2"), ("BIOSSetup", "false"), ("BootMediaIndex", "0"),
      ("ElementName", "Intel(r) AMT Boot Configuration Settings"), ("UseIDER", "true"),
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
        guard let object = state.objects[name] else { return nil }
        // The first page is empty, since AMT may split a list
        if message.contains("context-1") {
          return "<n:PullResponse><n:EnumerationContext>context-2</n:EnumerationContext>"
            + "<n:Items/></n:PullResponse>"
        }
        return "<n:PullResponse><n:Items>\(xml(object))</n:Items><n:EndOfSequence/>"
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
        var result = 0
        switch action {
        case "StartOptIn": set("OptInState", "2")
        case "CancelOptIn": set("OptInState", "0")
        case "SendOptInCode":
          let isRight = message.contains("OptInCode>\(Self.consentCode)<")
          // A wrong code takes the old one away
          set("OptInState", isRight ? "3" : "0")
          result = isRight ? 0 : 2066
        default: break
        }
        if name == "CIM_KVMRedirectionSAP" { set("EnabledState", "6") }
        if let power = message.firstMatch(of: /PowerState>(\d+)</)?.1 {
          state.calls.append("power \(power)")
          state.objects["CIM_ServiceAvailableToElement"] = Self.powered(
            ["8", "12"].contains(power) ? "8" : "2")
          state.screenOpensAt = Date() + 6
          queue.asyncAfter(deadline: .now() + 0.5) { self.dropScreens() }
        }
        return "<g:\(action)_OUTPUT xmlns:g=\"\(uri)\"><g:ReturnValue>\(result)</g:ReturnValue>"
          + "</g:\(action)_OUTPUT>"
      }
    }
  }
}
