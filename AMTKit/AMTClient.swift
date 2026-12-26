import Foundation
import Network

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
    if status.power == .on, (status.majorVersion ?? 0) >= 10 {
      status.isAsleep =
        try await optional("IPS_PowerManagementService")?.int("OSPowerSavingState") == 3
    }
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
    if status.screenInUse == true {
      status.screenUser = try await optionalList("IPS_KvmSessionUsingPort")
        .compactMap { $0["SourceAddress"] }.first(where: isAddress)
    }
    let screenSettings = try await optional("IPS_KVMRedirectionSettingData")
    status.screenTimeout = screenSettings?.int("SessionTimeout")
    status.shownDisplay = screenSettings?.int("DefaultScreen")
    let boot = try await optional("AMT_BootCapabilities")
    status.canBootToSetup = boot?.bool("BIOSSetup")
    status.canBootToTextSetup = status.canBootToSetup == true && boot?.bool("SOL") == true
    status.bootDevices = BootDevice.allCases.filter { boot?.bool($0.capability) == true }
    status.displays = try await displays()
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

  /// With more than one, AMT may ask which to show when the remote screen connects
  private func displays() async throws -> [Int]? {
    try await optional("IPS_ScreenSettingData").map {
      $0.values("IsActive").enumerated().filter { $0.element.lowercased() == "true" }.map(\.offset)
    }
  }

  /// Whether AMT stays reachable while the computer is off. Nil when it doesn't say.
  public func answersWhenOff() async throws -> Bool? {
    // 14 is a network link while asleep or off, with the power cable in
    let link = try await optionalList("AMT_EthernetPortSettings").first?.values("LinkPolicy") ?? []
    if !link.isEmpty, !link.contains("14") { return false }
    guard let scheme = try await powerScheme() else { return link.isEmpty ? nil : true }
    // Such as "Desktop: ON in S0, ME Wake in S3, S4-5"
    return scheme.contains("S4") || scheme.contains("S5")
  }

  /// What AMT calls the power policy it uses
  private func powerScheme() async throws -> String? {
    let schemes = try await optionalList("AMT_SystemPowerScheme")
    guard !schemes.isEmpty else { return nil }
    let settings: [XMLNode]
    do { settings = try await enumerateNodes("CIM_ElementSettingData") } catch AMTError.refused,
      AMTError.http, AMTError.invalidReply
    { return nil }
    for setting in settings where setting["IsCurrent"]?.text == "1" {
      let reference = setting["SettingData", "ReferenceParameters"]
      guard reference?["ResourceURI"]?.text.hasSuffix("/AMT_SystemPowerScheme") == true else {
        continue
      }
      let selectors = reference?["SelectorSet"]?.children.map(\.text) ?? []
      return schemes.first { $0["SchemeGUID"].map(selectors.contains) == true }?["Description"]
    }
    return nil
  }

  static func screenEnabled(_ service: WSMan.Instance) -> Bool {
    // 2 is enabled, and 6 is enabled with no session
    [2, 6].contains(service.int("EnabledState"))
  }

  // MARK: Changes

  /// Wakes a system that saves power, which changes nothing else
  public func wake() async throws {
    try await invoke(
      "RequestOSPowerSavingStateChange", on: "IPS_PowerManagementService",
      "<r:OSPowerSavingState>2</r:OSPowerSavingState>" + Self.managedSystem)
  }

  /// Shows another display. AMT keeps the choice.
  public func showDisplay(_ number: Int) async throws {
    var settings = try await get("IPS_KVMRedirectionSettingData")
    settings["DefaultScreen"] = "\(number)"
    _ = try await send(.put(settings), to: "IPS_KVMRedirectionSettingData")
  }

  private static let managedSystem = WSMan.reference(
    "ManagedElement", to: "CIM_ComputerSystem",
    ["CreationClassName": "CIM_ComputerSystem", "Name": "ManagedSystem"])

  public func perform(_ action: PowerAction) async throws {
    if !action.turnsOff { try await prepareBoot(for: action) }
    do {
      try await invoke(
        "RequestPowerStateChange", on: "CIM_PowerManagementService",
        "<r:PowerState>\(action.requestedState)</r:PowerState>" + Self.managedSystem)
    } catch {
      // It must not start from there some other day
      if action.device != nil { _ = try? await setBootOrder(nil) }
      if action.device == .image { _ = try? await prepareBoot(for: .on) }
      throw error
    }
  }

  private func setBootOrder(_ source: String?) async throws {
    let source = source.map {
      WSMan.reference("Source", to: "CIM_BootSourceSetting", ["InstanceID": xmlEscaped($0)])
    }
    try await invoke("ChangeBootOrder", on: "CIM_BootConfigSetting", source ?? "")
  }

  /// What the BIOS registered for Windows' repair tools
  private func recoverySource() async throws -> (id: String, path: String) {
    for source in try await optionalList("CIM_BootSourceSetting") {
      if let id = source["InstanceID"], id.hasPrefix("Intel(r) AMT: Force OCR UEFI Boot Option"),
        source["BIOSBootString"]?.lowercased().contains("winre") == true,
        let path = source["BootString"], !path.isEmpty
      {
        return (id, path)
      }
    }
    throw AMTError.noRecovery
  }

  /// The place to start from, as AMT_BootSettingData wants it: a list of maker, kind, length and
  /// value, with the smallest byte first. Kind 2 is the path and 3 is its length.
  static func bootParameters(path: String) -> String {
    func little(_ value: Int, _ count: Int) -> [UInt8] {
      (0..<count).map { UInt8(value >> (8 * $0) & 255) }
    }
    let path = Array(path.utf8)
    let entries = [(2, path), (3, little(path.count, 2))]
    return Data(
      entries.flatMap { little(0x8086, 2) + little($0.0, 2) + little($0.1.count, 4) + $0.1 }
    ).base64EncodedString()
  }

  /// Sets what the next start does. A plain start changes nothing, unless an earlier
  /// request was left behind.
  private func prepareBoot(for action: PowerAction) async throws {
    let current = try await get("AMT_BootSettingData")
    let isLeftover =
      current.bool("BIOSSetup") == true || current.bool("UseSOL") == true
      || (current.int("UefiBootNumberOfParams") ?? 0) > 0
      || current.bool("UseIDER") == true && current.int("IDERBootDevice") == 1
    if !action.intoSetup && action.device == nil && !isLeftover { return }
    let recovery = action.device == .recovery ? try await recoverySource() : nil

    // AMT rejects a Put with the properties it only reports
    var settings = current
    let readOnly = [
      "WinREBootEnabled", "UEFILocalPBABootEnabled", "UEFIHTTPSBootEnabled",
      "SecureBootControlEnabled", "BootguardStatus", "OptionsCleared", "BIOSLastStatus",
      "UefiBootParametersArray", "RPEEnabled",
    ]
    // The place to start from goes where AMT listed it
    for name in readOnly where recovery == nil || name != "UefiBootParametersArray" {
      settings[name] = nil
    }
    // Everything else one-time is off, so nothing but setup can happen. Never add
    // properties that AMT didn't list.
    let off = [
      "BIOSPause", "ConfigurationDataReset", "EnforceSecureBoot", "ForcedProgressEvents",
      "LockKeyboard", "LockPowerButton", "LockResetButton", "LockSleepButton", "PlatformErase",
      "ReflashBIOS", "SecureErase", "UseIDER", "UseSOL", "UseSafeMode", "UserPasswordBypass",
    ]
    for name in off where settings[name] != nil { settings[name] = "false" }
    for name in [
      "BootMediaIndex", "FirmwareVerbosity", "IDERBootDevice", "UefiBootNumberOfParams",
    ]
    where settings[name] != nil {
      settings[name] = "0"
    }
    settings["BIOSSetup"] = action.intoSetup ? "true" : "false"
    if action.asText { settings["UseSOL"] = "true" }
    if action.device == .image {
      settings["UseIDER"] = "true"
      // The CD drive. 0 is the floppy drive.
      settings["IDERBootDevice"] = "1"
    }
    if let recovery {
      settings["UefiBootParametersArray"] = Self.bootParameters(path: recovery.path)
      settings["UefiBootNumberOfParams"] = "2"
    }

    try await setBootOrder(nil)
    _ = try await send(.put(settings), to: "AMT_BootSettingData")
    if action.intoSetup || action.device != nil {
      try await invoke(
        "SetBootConfigRole", on: "CIM_BootService",
        WSMan.reference(
          "BootConfigSetting", to: "CIM_BootConfigSetting",
          ["InstanceID": "Intel(r) AMT: Boot Configuration 0"]) + "<r:Role>1</r:Role>")
    }
    if let source = recovery?.id ?? action.device?.source { try await setBootOrder(source) }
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
    try await enumerateNodes(className).map(WSMan.Instance.init)
  }

  private func enumerateNodes(_ className: String) async throws -> [XMLNode] {
    var context = try await send(.enumerate, to: className)["EnumerateResponse"]?[
      "EnumerationContext"]?.text
    var items: [XMLNode] = []
    for _ in 0..<50 {
      guard let next = context else { throw AMTError.invalidReply }
      guard let page = try await send(.pull(context: next), to: className)["PullResponse"] else {
        throw AMTError.invalidReply
      }
      items += page["Items"]?.children ?? []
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
      // The count belongs to one nonce, and AMT may give the same one again
      if new.nonce != challenge?.nonce { count = 0 }
      challenge = new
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
      if error.code == .secureConnectionFailed {
        throw AMTError.unreachable(
          "The encrypted connection failed. Its AMT may only have encryption that's too old: this "
            + "app needs TLS 1.2.")
      }
      throw AMTError.unreachable(error.localizedDescription)
    }
  }
}

/// Shown to the person, so nothing else gets through
private func isAddress(_ text: String) -> Bool {
  IPv4Address(text) != nil || IPv6Address(text) != nil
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
