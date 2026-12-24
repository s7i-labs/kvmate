import Foundation

/// Reads and changes AMT over WS-Management (HTTPS on port 16993, or HTTP on 16992).
///
/// The order of the calls for boot settings and features follows MeshCommander (see NOTICE).
public actor AMTClient: Management {
  public static let httpPort = 16992
  public static let httpsPort = 16993

  private let url: URL
  private let credentials: Credentials
  private let session: URLSession
  private let trust: TrustCheck
  private(set) var challenge: DigestChallenge?
  let isEncrypted: Bool
  private var count = 0
  private var nextID = 1
  private var version: String?

  public init(
    host: String, port: Int? = nil, credentials: Credentials,
    security: ConnectionSecurity = .plain
  ) throws {
    var components = URLComponents()
    components.scheme = security.isEncrypted ? "https" : "http"
    components.host = host.contains(":") ? "[\(host)]" : host
    components.port = port ?? (security.isEncrypted ? Self.httpsPort : Self.httpPort)
    components.path = WSMan.path
    guard !host.isEmpty, let url = components.url else {
      throw AMTError.unreachable("“\(host)” isn't a valid address.")
    }
    self.url = url
    isEncrypted = security.isEncrypted
    self.credentials = credentials
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    configuration.httpMaximumConnectionsPerHost = 2
    configuration.urlCredentialStorage = nil
    configuration.connectionProxyDictionary = [:]
    configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
    trust = TrustCheck(security)
    session = URLSession(
      configuration: configuration, delegate: SessionDelegate(trust: trust), delegateQueue: nil)
  }

  deinit { session.invalidateAndCancel() }

  // MARK: Status

  public func status() async throws -> AMTStatus {
    var status = AMTStatus()
    let service = try await enumerate("CIM_ServiceAvailableToElement").first
    status.power = service?.int("PowerState").map(PowerState.init(cim:))
    let offered = service?.values("AvailableRequestedPowerStates") ?? []
    status.canShutDown = offered.contains("\(PowerAction.shutDown.requestedState)")
    status.canRestart = offered.contains("\(PowerAction.restart.requestedState)")
    status.version = version
    status.hostName = try await optional("AMT_GeneralSettings")?["HostName"]
    status.controlMode = try await optional("IPS_HostBasedSetupService")?
      .int("CurrentControlMode").map(ControlMode.init(ips:))
    let consent = try await optional("IPS_OptInService")?.int("OptInRequired")
    status.consentRequired = consent.map { $0 != 0 }
    status.consentRequiredForAll = consent == Int(UInt32.max)
    if let redirection = try await optional("AMT_RedirectionService") {
      status.redirectionPort = redirection.bool("ListenerEnabled")
      let state = redirection.int("EnabledState")
      status.storageRedirection = state.map { $0 & 1 != 0 }
      status.serialOverLAN = state.map { $0 & 2 != 0 }
    }
    if let screen = try await optional("CIM_KVMRedirectionSAP") {
      status.remoteScreen = Self.screenEnabled(screen)
      status.screenInUse = screen.int("EnabledState") == 2
    }
    status.screenTimeout = try await optional("IPS_KVMRedirectionSettingData")?
      .int("SessionTimeout")
    let boot = try await optional("AMT_BootCapabilities")
    status.canBootToSetup = boot?.bool("BIOSSetup")
    status.bootDevices = BootDevice.allCases.filter { boot?.bool($0.capability) == true }
    status.activeDisplays = try await activeDisplays()
    return status
  }

  public func power() async throws -> PowerState? {
    try await enumerate("CIM_ServiceAvailableToElement").first?
      .int("PowerState").map(PowerState.init(cim:))
  }

  /// The wired port comes first
  public func network() async throws -> NetworkLink {
    NetworkLink(
      isUp: try await optionalList("AMT_EthernetPortSettings").first?.bool("LinkIsUp"),
      bitsPerSecond: try await optionalList("CIM_EthernetPort").first?.int("Speed"))
  }

  /// With more than one, AMT asks which to show when the remote screen connects
  public func activeDisplays() async throws -> Int? {
    try await optional("IPS_ScreenSettingData")
      .map { $0.values("IsActive").count { $0.lowercased() == "true" } }
  }

  static func screenEnabled(_ service: WSMan.Instance) -> Bool {
    // 2 is enabled, and 6 is enabled with no session
    [2, 6].contains(service.int("EnabledState"))
  }

  // MARK: Changes

  public func perform(_ action: PowerAction) async throws {
    if !action.turnsOff {
      try await prepareBoot(intoSetup: action.intoSetup, from: action.device)
    }
    do {
      try await invoke(
        "RequestPowerStateChange", on: "CIM_PowerManagementService",
        "<r:PowerState>\(action.requestedState)</r:PowerState>"
          + WSMan.reference(
            "ManagedElement", to: "CIM_ComputerSystem",
            ["CreationClassName": "CIM_ComputerSystem", "Name": "ManagedSystem"]))
    } catch {
      // It must not start from there some other day
      if action.device != nil { _ = try? await setBootOrder(nil) }
      throw error
    }
  }

  private func setBootOrder(_ device: BootDevice?) async throws {
    let source = device.map {
      WSMan.reference("Source", to: "CIM_BootSourceSetting", ["InstanceID": $0.source])
    }
    try await invoke("ChangeBootOrder", on: "CIM_BootConfigSetting", source ?? "")
  }

  /// Sets what the next start does. A plain start changes nothing, unless an earlier
  /// request to open BIOS setup was left behind.
  private func prepareBoot(intoSetup: Bool, from device: BootDevice?) async throws {
    let current = try await get("AMT_BootSettingData")
    if !intoSetup && device == nil && current.bool("BIOSSetup") != true { return }

    // AMT rejects a Put with the properties it only reports
    var settings = current
    let readOnly = [
      "WinREBootEnabled", "UEFILocalPBABootEnabled", "UEFIHTTPSBootEnabled",
      "SecureBootControlEnabled", "BootguardStatus", "OptionsCleared", "BIOSLastStatus",
      "UefiBootParametersArray", "RPEEnabled",
    ]
    for name in readOnly { settings[name] = nil }
    // Everything else one-time is off, so nothing but setup can happen. Never add
    // properties that AMT didn't list.
    let off = [
      "BIOSPause", "ConfigurationDataReset", "EnforceSecureBoot", "ForcedProgressEvents",
      "LockKeyboard", "LockPowerButton", "LockResetButton", "LockSleepButton", "PlatformErase",
      "ReflashBIOS", "SecureErase", "UseIDER", "UseSOL", "UseSafeMode", "UserPasswordBypass",
    ]
    for name in off where settings[name] != nil { settings[name] = "false" }
    for name in ["BootMediaIndex", "FirmwareVerbosity", "IDERBootDevice"]
    where settings[name] != nil {
      settings[name] = "0"
    }
    settings["BIOSSetup"] = intoSetup ? "true" : "false"

    try await setBootOrder(nil)
    _ = try await send(.put(settings), to: "AMT_BootSettingData")
    if intoSetup || device != nil {
      try await invoke(
        "SetBootConfigRole", on: "CIM_BootService",
        WSMan.reference(
          "BootConfigSetting", to: "CIM_BootConfigSetting",
          ["InstanceID": "Intel(r) AMT: Boot Configuration 0"]) + "<r:Role>1</r:Role>")
    }
    if let device { try await setBootOrder(device) }
  }

  /// Turns on the redirection port and the remote screen, and leaves other features as they are
  public func enableRemoteScreen() async throws {
    if !Self.screenEnabled(try await get("CIM_KVMRedirectionSAP")) {
      try await invoke(
        "RequestStateChange", on: "CIM_KVMRedirectionSAP",
        "<r:RequestedState>2</r:RequestedState>")
    }
    var redirection = try await get("AMT_RedirectionService")
    if redirection.bool("ListenerEnabled") != true {
      redirection["ListenerEnabled"] = "true"
      _ = try await send(.put(redirection), to: "AMT_RedirectionService")
    }
    guard try await get("AMT_RedirectionService").bool("ListenerEnabled") == true else {
      throw AMTError.notApplied("the redirection port is still off")
    }
    guard Self.screenEnabled(try await get("CIM_KVMRedirectionSAP")) else {
      throw AMTError.notApplied("the remote screen is still off")
    }
  }

  /// Turns on the redirection port and Serial over LAN, and leaves other features as they are
  public func enableConsole() async throws {
    let before = try await get("AMT_RedirectionService")
    guard let state = before.int("EnabledState") else { throw AMTError.invalidReply }
    if state & 2 == 0 {
      try await invoke(
        "RequestStateChange", on: "AMT_RedirectionService",
        "<r:RequestedState>\(32768 | state & 1 | 2)</r:RequestedState>")
    }
    var redirection = try await get("AMT_RedirectionService")
    if redirection.bool("ListenerEnabled") != true {
      redirection["ListenerEnabled"] = "true"
      _ = try await send(.put(redirection), to: "AMT_RedirectionService")
      redirection = try await get("AMT_RedirectionService")
    }
    guard redirection.bool("ListenerEnabled") == true,
      redirection.int("EnabledState").map({ $0 & 2 != 0 }) == true
    else { throw AMTError.notApplied("Serial over LAN is still off") }
  }

  // MARK: Consent

  public func requestConsent() async throws -> Bool {
    switch try await get("IPS_OptInService").int("OptInState") {
    case 3, 4: return false  // Given, or in use
    case 2: return true  // The code is already on the display
    default:
      try await invoke("StartOptIn", on: "IPS_OptInService", "")
      return true
    }
  }

  public func giveConsent(code: String) async throws -> Bool {
    do {
      try await invoke(
        "SendOptInCode", on: "IPS_OptInService", "<r:OptInCode>\(xmlEscaped(code))</r:OptInCode>")
      return true
    } catch AMTError.methodFailed { return false }
  }

  public func cancelConsent() async throws {
    try await invoke("CancelOptIn", on: "IPS_OptInService", "")
  }

  // MARK: Messages

  func get(_ className: String) async throws -> WSMan.Instance {
    guard let node = try await send(.get, to: className).children.first else {
      throw AMTError.invalidReply
    }
    return WSMan.Instance(node)
  }

  /// Nil when this AMT doesn't have the class
  func optional(_ className: String) async throws -> WSMan.Instance? {
    do {
      return try await get(className)
    } catch AMTError.refused, AMTError.http, AMTError.invalidReply {
      return nil
    }
  }

  func optionalList(_ className: String) async throws -> [WSMan.Instance] {
    do {
      return try await enumerate(className)
    } catch AMTError.refused, AMTError.http, AMTError.invalidReply {
      return []
    }
  }

  func enumerate(_ className: String) async throws -> [WSMan.Instance] {
    var context = try await send(.enumerate, to: className)["EnumerateResponse"]?[
      "EnumerationContext"]?.text
    var items: [WSMan.Instance] = []
    for _ in 0..<50 {
      guard let next = context else { throw AMTError.invalidReply }
      guard let page = try await send(.pull(context: next), to: className)["PullResponse"] else {
        throw AMTError.invalidReply
      }
      items += page["Items"]?.children.map(WSMan.Instance.init) ?? []
      if page["EndOfSequence"] != nil { return items }
      context = page["EnumerationContext"]?.text
    }
    throw AMTError.invalidReply
  }

  @discardableResult
  func invoke(_ method: String, on className: String, _ arguments: String) async throws
    -> WSMan.Instance
  {
    let body = try await send(.invoke(method: method, arguments: arguments), to: className)
    guard let output = body["\(method)_OUTPUT"].map(WSMan.Instance.init),
      let value = output.int("ReturnValue")
    else { throw AMTError.invalidReply }
    if value != 0 { throw AMTError.methodFailed(method, code: value) }
    return output
  }

  @discardableResult
  func send(
    _ operation: WSMan.Operation, to className: String, selectors: [String: String] = [:]
  ) async throws -> XMLNode {
    let message = WSMan.request(operation, on: className, selectors: selectors, id: nextID)
    nextID += 1
    let hadChallenge = challenge != nil
    var (data, response) = try await post(message)
    if response.statusCode == 401 {
      guard let header = response.value(forHTTPHeaderField: "WWW-Authenticate"),
        let new = DigestChallenge(header: header)
      else { throw AMTError.invalidReply }
      challenge = new
      count = 0
      (data, response) = try await post(message)
      if response.statusCode == 401 {
        challenge = nil
        throw AMTError.wrongPassword
      }
    } else if !hadChallenge {
      // Signing in is what checks the password, so never accept an AMT that skips it
      throw AMTError.invalidReply
    }
    if let server = response.value(forHTTPHeaderField: "Server"),
      let match = server.firstMatch(of: /Active Management Technology ([\d.]+)/)
    {
      version = String(match.1)
    }
    if response.statusCode != 200 {
      // Prefer the reason in the reply over the bare status
      do { _ = try WSMan.body(of: data) } catch AMTError.refused(let reason) {
        throw AMTError.refused(reason)
      } catch {}
      throw AMTError.http(response.statusCode)
    }
    return try WSMan.body(of: data)
  }

  private func post(_ message: String) async throws -> (Data, HTTPURLResponse) {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = Data(message.utf8)
    request.setValue("application/soap+xml;charset=UTF-8", forHTTPHeaderField: "Content-Type")
    if let challenge {
      count += 1
      request.setValue(
        challenge.authorization(credentials, method: "POST", uri: WSMan.path, count: count),
        forHTTPHeaderField: "Authorization")
    }
    do {
      let (data, response) = try await session.data(for: request)
      guard let response = response as? HTTPURLResponse else { throw AMTError.invalidReply }
      return (data, response)
    } catch let error as URLError {
      if let fingerprint = trust.rejected { throw AMTError.untrusted(fingerprint) }
      if error.code == .cancelled { throw CancellationError() }
      throw AMTError.unreachable(error.localizedDescription)
    }
  }
}

private final class SessionDelegate: NSObject, URLSessionTaskDelegate {
  private let trust: TrustCheck

  init(trust: TrustCheck) { self.trust = trust }

  func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
    -> (URLSession.AuthChallengeDisposition, URLCredential?)
  {
    guard let server = challenge.protectionSpace.serverTrust else {
      return (.performDefaultHandling, nil)
    }
    return trust.accepts(server)
      ? (.useCredential, URLCredential(trust: server)) : (.cancelAuthenticationChallenge, nil)
  }

  /// AMT never redirects, so a reply that does isn't followed
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
  ) async -> URLRequest? { nil }
}
