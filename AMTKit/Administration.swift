import Foundation

/// Someone who can sign in to AMT
public struct AMTAccount: Equatable, Identifiable, Sendable {
  public enum Access: Equatable, Sendable {
    /// Everything, including these accounts
    case full
    /// The remote screen, power, and reading about the computer
    case remoteControl
    /// Set up elsewhere, with other rights
    case other

    /// The rights AMT calls realms: 2 redirection, 3 administration, 4 hardware, 5 power,
    /// 13 general information, 19 the event log
    var realms: [Int] {
      switch self {
      case .full: [3]
      case .remoteControl: [2, 4, 5, 13, 19]
      case .other: []
      }
    }

    init(realms: Set<Int>) {
      if realms.contains(3) {
        self = .full
      } else {
        self = realms == Set(Self.remoteControl.realms) ? .remoteControl : .other
      }
    }
  }

  /// AMT's number for it. Nil for the main account, which can't be removed or turned off.
  public let handle: Int?
  /// Nil for an account of a Windows domain, or one that AMT couldn't read
  public let name: String?
  public let access: Access
  public let isOn: Bool
  /// As AMT gave them, so that a new password changes nothing else
  let realms: [String]
  let permission: Int

  public var id: Int { handle ?? -1 }
  public var isMain: Bool { handle == nil }

  public init(
    handle: Int?, name: String?, access: Access, isOn: Bool, realms: [String] = [],
    permission: Int = 2
  ) {
    (self.handle, self.name, self.access, self.isOn) = (handle, name, access, isOn)
    (self.realms, self.permission) = (realms, permission)
  }

  /// What AMT wants from a password, or nil when it's fine
  public static func problem(withPassword password: String) -> String? {
    let ascii = password.unicodeScalars
    guard (8...32).contains(ascii.count) else { return "Use 8 to 32 characters." }
    guard ascii.allSatisfy({ (33...126).contains($0.value) }) else {
      return "Use only English letters, digits and symbols, without spaces."
    }
    if password.contains(where: { "\":,".contains($0) }) {
      return "AMT doesn't allow quotation marks, colons or commas."
    }
    let has = { (isKind: (Character) -> Bool) in password.contains(where: isKind) }
    // AMT counts an underscore as a letter
    guard has(\.isUppercase), has(\.isLowercase), has(\.isNumber),
      has({ !$0.isLetter && !$0.isNumber && $0 != "_" })
    else { return "Use a capital letter, a small letter, a digit and a symbol such as ! or #." }
    return nil
  }

  public static func problem(withName name: String) -> String? {
    guard (1...16).contains(name.utf8.count) else { return "Use 1 to 16 characters." }
    guard name.utf8.allSatisfy({ (33...126).contains($0) }), !name.hasPrefix("$$"),
      !name.contains(where: { "\":,&<>".contains($0) })
    else { return "Use only English letters, digits and simple symbols, without spaces." }
    return nil
  }
}

/// How AMT's wired port gets its address
public struct Addressing: Equatable, Sendable {
  public enum Mode: Equatable, Sendable {
    /// From the network's router (DHCP)
    case automatic
    /// The fixed address that the computer's own system uses
    case sameAsSystem
    case manual
  }

  public var mode: Mode
  /// What AMT uses now, also when it isn't manual
  public var address: String
  public var subnetMask: String
  public var gateway: String
  public var dns: String
  public var secondDNS: String

  public init(
    mode: Mode, address: String = "", subnetMask: String = "", gateway: String = "",
    dns: String = "", secondDNS: String = ""
  ) {
    (self.mode, self.address, self.subnetMask) = (mode, address, subnetMask)
    (self.gateway, self.dns, self.secondDNS) = (gateway, dns, secondDNS)
  }

  /// Only the parts that are set: automatic addresses come and go
  public func isSameSetting(as other: Addressing) -> Bool {
    mode == other.mode && (mode != .manual || self == other)
  }

  /// Why AMT would be out of reach with this, or nil when it looks right
  public var problem: String? {
    guard mode == .manual else { return nil }
    guard let address = Self.number(address) else { return "The address isn't valid." }
    guard let mask = Self.number(subnetMask), mask != 0, ~mask & (~mask &+ 1) == 0,
      (~mask) >= 3
    else { return "The subnet mask isn't valid. It's often 255.255.255.0." }
    let first = address >> 24
    guard address & ~mask != 0, address & ~mask != ~mask, first != 0, first != 127, first < 224
    else { return "No computer can use this address." }
    if !gateway.isEmpty {
      guard let gateway = Self.number(gateway) else { return "The router's address isn't valid." }
      guard gateway & mask == address & mask else {
        return "The router isn't on the same network as the address."
      }
      if gateway == address { return "The router already uses this address." }
    }
    for server in [dns, secondDNS] where !server.isEmpty && Self.number(server) == nil {
      return "A DNS server's address isn't valid."
    }
    return nil
  }

  private static func number(_ text: String) -> UInt32? {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var number: UInt32 = 0
    for part in parts {
      // UInt8 alone would take "+1", and some read "010" as eight
      guard part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber), let byte = UInt8(part),
        part.count == 1 || part.first != "0"
      else { return nil }
      number = number << 8 | UInt32(byte)
    }
    return number
  }
}

/// AMT's own use of Wi-Fi, apart from the system's
public struct WiFi: Equatable, Sendable {
  public enum Use: Int, CaseIterable, Sendable {
    case off = 3
    case whileOn = 32768
    case alsoAsleep = 32769
  }

  public struct Network: Equatable, Identifiable, Sendable {
    /// AMT's own label for it
    public let name: String
    /// What the network is called
    public let ssid: String
    public let security: String
    let instanceID: String

    public var id: String { instanceID }

    public init(ssid: String) {
      (name, self.ssid, security) = (ssid, ssid, "WPA2")
      instanceID = "Intel(r) AMT:WiFi Endpoint Settings \(ssid)"
    }

    init(name: String, ssid: String, security: String, instanceID: String) {
      (self.name, self.ssid, self.security) = (name, ssid, security)
      self.instanceID = instanceID
    }
  }

  /// Nil when AMT says something else
  public var use: Use?
  public var networks: [Network]

  public init(use: Use?, networks: [Network]) { (self.use, self.networks) = (use, networks) }

  public static func problem(withSSID ssid: String) -> String? {
    (1...32).contains(ssid.utf8.count) ? nil : "Enter the network's name, up to 32 characters."
  }

  public static func problem(withPassword password: String) -> String? {
    guard (8...63).contains(password.utf8.count),
      password.utf8.allSatisfy({ (32...126).contains($0) })
    else { return "A Wi-Fi password has 8 to 63 English letters, digits and symbols." }
    return nil
  }

  static func security(_ code: Int?) -> String {
    switch code {
    case 2: "None"
    case 3: "WEP"
    case 4, 5: "WPA"
    case 6, 7: "WPA2"
    case 32768, 32769: "WPA3"
    default: "Unknown"
    }
  }
}

/// When someone at the computer has to agree
public enum ConsentPolicy: Int, CaseIterable, Sendable {
  case never = 0
  case screen = 1
  case everything = 0xFFFF_FFFF
}

public enum RemoteFeature: CaseIterable, Sendable {
  case screen, console, storage
  /// Every one of the others needs it
  case port
}

extension AMTClient {
  // MARK: Accounts

  public func accounts() async throws -> [AMTAccount] {
    var accounts: [AMTAccount] = []
    // Only an account with full access may ask for the main one
    if let main = try await answer({
      try await invoke("GetAdminAclEntry", on: "AMT_AuthorizationService", "")
    })?["Username"] {
      accounts.append(AMTAccount(handle: nil, name: main, access: .full, isOn: true))
    }
    var handles: [Int] = []
    for _ in 0..<20 {
      let page = try await invoke(
        "EnumerateUserAclEntries", on: "AMT_AuthorizationService",
        "<r:StartIndex>\(handles.count + 1)</r:StartIndex>")
      let new = page.values("Handles").compactMap { Int($0) }
      handles += new
      if new.isEmpty || handles.count >= page.int("TotalCount") ?? 0 { break }
    }
    for handle in handles {
      let argument = "<r:Handle>\(handle)</r:Handle>"
      // Some versions fail for some accounts, which mustn't hide the others
      let entry = try await answer {
        try await invoke("GetUserAclEntryEx", on: "AMT_AuthorizationService", argument)
      }
      let isOn = try await answer {
        try await invoke("GetAclEnabledState", on: "AMT_AuthorizationService", argument)
      }?.bool("Enabled")
      let name = entry?["DigestUsername"].flatMap { $0.isEmpty ? nil : $0 }
      // These are AMT's own
      if name?.hasPrefix("$$") == true { continue }
      let realms = entry?.values("Realms") ?? []
      accounts.append(
        AMTAccount(
          handle: handle, name: name, access: .init(realms: Set(realms.compactMap { Int($0) })),
          isOn: isOn ?? true, realms: realms, permission: entry?.int("AccessPermission") ?? 2))
    }
    return accounts
  }

  /// Nil when AMT refuses this one question
  private func answer(_ question: () async throws -> WSMan.Instance) async throws
    -> WSMan.Instance?
  {
    do {
      return try await question()
    } catch AMTError.refused, AMTError.http, AMTError.invalidReply, AMTError.methodFailed {
      return nil
    }
  }

  public func setPassword(_ password: String, of account: AMTAccount) async throws {
    guard let name = account.name, AMTAccount.problem(withPassword: password) == nil else {
      throw AMTError.refused("the password isn't allowed")
    }
    let digest = try await digest(name, password)
    if let handle = account.handle {
      try await invoke(
        "UpdateUserAclEntryEx", on: "AMT_AuthorizationService",
        "<r:Handle>\(handle)</r:Handle>"
          + entry(name, digest, permission: account.permission, realms: account.realms))
    } else {
      try await invoke(
        "SetAdminAclEntryEx", on: "AMT_AuthorizationService",
        "<r:Username>\(xmlEscaped(name))</r:Username><r:DigestPassword>\(digest)</r:DigestPassword>"
      )
    }
  }

  public func addAccount(_ name: String, password: String, access: AMTAccount.Access) async throws {
    guard AMTAccount.problem(withName: name) == nil,
      AMTAccount.problem(withPassword: password) == nil, access != .other
    else { throw AMTError.refused("the name or password isn't allowed") }
    let digest = try await digest(name, password)
    // 1 is over the network only
    try await invoke(
      "AddUserAclEntryEx", on: "AMT_AuthorizationService",
      entry(name, digest, permission: 1, realms: access.realms.map(String.init)))
  }

  private func entry(_ name: String, _ digest: String, permission: Int, realms: [String]) -> String
  {
    "<r:DigestUsername>\(xmlEscaped(name))</r:DigestUsername>"
      + "<r:DigestPassword>\(digest)</r:DigestPassword>"
      + "<r:AccessPermission>\(permission)</r:AccessPermission>"
      + realms.map { "<r:Realms>\(xmlEscaped($0))</r:Realms>" }.joined()
  }

  /// What AMT keeps instead of the password. It's as good as the password to whoever reads it,
  /// so it's only ever sent encrypted.
  private func digest(_ name: String, _ password: String) async throws -> String {
    guard isEncrypted else { throw AMTError.needsEncryption }
    let realm = try await get("AMT_GeneralSettings")["DigestRealm"]
    // With another realm the new password wouldn't work, and nobody could sign in
    guard let realm, !realm.isEmpty, realm == challenge?.realm else {
      throw AMTError.invalidReply
    }
    return md5Data("\(name):\(realm):\(password)").base64EncodedString()
  }

  public func setAccount(_ account: AMTAccount, isOn: Bool) async throws {
    guard let handle = account.handle else { throw AMTError.refused("it's the main account") }
    try await invoke(
      "SetAclEnabledState", on: "AMT_AuthorizationService",
      "<r:Handle>\(handle)</r:Handle><r:Enabled>\(isOn)</r:Enabled>")
  }

  public func removeAccount(_ account: AMTAccount) async throws {
    guard let handle = account.handle else { throw AMTError.refused("it's the main account") }
    try await invoke(
      "RemoveUserAclEntry", on: "AMT_AuthorizationService", "<r:Handle>\(handle)</r:Handle>")
  }

  // MARK: Network

  private static let wiredPort = "Intel(r) AMT Ethernet Port Settings 0"

  private func wiredPort() async throws -> WSMan.Instance? {
    try await optionalList("AMT_EthernetPortSettings").first {
      $0["InstanceID"] == Self.wiredPort
    }
  }

  public func addressing() async throws -> Addressing? {
    guard let port = try await wiredPort(), let isAutomatic = port.bool("DHCPEnabled") else {
      return nil
    }
    let isShared = port.bool("IpSyncEnabled") == true
    return Addressing(
      mode: isAutomatic ? .automatic : isShared ? .sameAsSystem : .manual,
      address: port["IPAddress"] ?? "", subnetMask: port["SubnetMask"] ?? "",
      gateway: port["DefaultGateway"] ?? "", dns: port["PrimaryDNS"] ?? "",
      secondDNS: port["SecondaryDNS"] ?? "")
  }

  public func setAddressing(_ new: Addressing) async throws {
    if let problem = new.problem { throw AMTError.refused(problem) }
    guard var port = try await wiredPort() else { throw AMTError.invalidReply }
    let addresses = ["IPAddress", "SubnetMask", "DefaultGateway", "PrimaryDNS", "SecondaryDNS"]
    for name in addresses { port[name] = nil }
    port["DHCPEnabled"] = "\(new.mode == .automatic)"
    port["IpSyncEnabled"] = "\(new.mode != .manual)"
    if port["SharedStaticIp"] != nil { port["SharedStaticIp"] = "\(new.mode == .sameAsSystem)" }
    if new.mode == .manual {
      let values = [new.address, new.subnetMask, new.gateway, new.dns, new.secondDNS]
      for (name, value) in zip(addresses, values) where !value.isEmpty { port[name] = value }
    }
    do {
      try await send(
        .put(port), to: "AMT_EthernetPortSettings", selectors: ["InstanceID": Self.wiredPort])
    } catch AMTError.unreachable {
      // It may have moved before it could answer
    }
  }

  // MARK: Wi-Fi

  public func wifi() async throws -> WiFi? {
    guard let port = try await optionalList("CIM_WiFiPort").first else { return nil }
    let networks = try await optionalList("CIM_WiFiEndpointSettings")
    return WiFi(
      use: port.int("EnabledState").flatMap(WiFi.Use.init),
      networks: networks.compactMap {
        // 1 is what the system uses, which isn't AMT's
        guard let id = $0["InstanceID"], $0.int("AuthenticationMethod") != 1 else { return nil }
        return WiFi.Network(
          name: $0["ElementName"] ?? "", ssid: $0["SSID"] ?? "",
          security: WiFi.security($0.int("AuthenticationMethod")), instanceID: id)
      })
  }

  public func setWiFi(_ use: WiFi.Use) async throws {
    try await invoke(
      "RequestStateChange", on: "CIM_WiFiPort",
      "<r:RequestedState>\(use.rawValue)</r:RequestedState>")
    guard try await wifi()?.use == use else { throw AMTError.notApplied("Wi-Fi didn't change") }
  }

  public func addNetwork(_ network: WiFi.Network, password: String) async throws {
    guard isEncrypted else { throw AMTError.needsEncryption }
    guard WiFi.problem(withSSID: network.ssid) == nil,
      WiFi.problem(withPassword: password) == nil
    else { throw AMTError.refused("the name or password isn't allowed") }
    // Each network needs its own place in the order
    let taken = try await optionalList("CIM_WiFiEndpointSettings").compactMap {
      $0.int("Priority")
    }
    guard let priority = (1...255).first(where: { !taken.contains($0) }) else {
      throw AMTError.refused("AMT has no room for another network")
    }
    let settings = [
      ("ElementName", network.name), ("InstanceID", network.instanceID),
      ("AuthenticationMethod", "6"), ("EncryptionMethod", "4"), ("SSID", network.ssid),
      ("Priority", "\(priority)"), ("PSKPassPhrase", password),
    ].map { "<q:\($0.0)>\(xmlEscaped($0.1))</q:\($0.0)>" }.joined()
    try await invoke(
      "AddWiFiSettings", on: "AMT_WiFiPortConfigurationService",
      WSMan.reference("WiFiEndpoint", to: "CIM_WiFiEndpoint", ["Name": "WiFi Endpoint 0"])
        + "<r:WiFiEndpointSettingsInput xmlns:q=\"\(WSMan.uri("CIM_WiFiEndpointSettings"))\">"
        + settings + "</r:WiFiEndpointSettingsInput>")
  }

  public func removeNetwork(_ network: WiFi.Network) async throws {
    try await send(
      .delete, to: "CIM_WiFiEndpointSettings", selectors: ["InstanceID": network.instanceID])
  }

  // MARK: Consent and features

  public func setConsent(_ policy: ConsentPolicy) async throws {
    var service = try await get("IPS_OptInService")
    service["OptInRequired"] = "\(policy.rawValue)"
    try await send(.put(service), to: "IPS_OptInService")
    guard try await get("IPS_OptInService").int("OptInRequired") == policy.rawValue else {
      throw AMTError.notApplied("consent works as before. Its BIOS may not allow the change")
    }
  }

  public func setScreenTimeout(minutes: Int) async throws {
    let name = "IPS_KVMRedirectionSettingData"
    var settings = try await get(name)
    settings["SessionTimeout"] = "\(minutes)"
    try await send(.put(settings), to: name)
    guard try await get(name).int("SessionTimeout") == minutes else {
      throw AMTError.notApplied("an unused remote screen closes after the same time as before")
    }
  }

  public func setFeature(_ feature: RemoteFeature, isOn: Bool) async throws {
    switch feature {
    case .screen:
      try await invoke(
        "RequestStateChange", on: "CIM_KVMRedirectionSAP",
        "<r:RequestedState>\(isOn ? 2 : 3)</r:RequestedState>")
    case .port:
      var service = try await get("AMT_RedirectionService")
      service["ListenerEnabled"] = "\(isOn)"
      try await send(.put(service), to: "AMT_RedirectionService")
    case .console, .storage:
      let bit = feature == .storage ? 1 : 2
      guard let state = try await get("AMT_RedirectionService").int("EnabledState") else {
        throw AMTError.invalidReply
      }
      let new = isOn ? state & 3 | bit : state & 3 & ~bit
      try await invoke(
        "RequestStateChange", on: "AMT_RedirectionService",
        "<r:RequestedState>\(32768 | new)</r:RequestedState>")
    }
    guard try await isFeatureOn(feature) == isOn else {
      throw AMTError.notApplied("it's still \(isOn ? "off" : "on")")
    }
  }

  private func isFeatureOn(_ feature: RemoteFeature) async throws -> Bool? {
    if feature == .screen { return Self.screenEnabled(try await get("CIM_KVMRedirectionSAP")) }
    let service = try await get("AMT_RedirectionService")
    if feature == .port { return service.bool("ListenerEnabled") }
    return service.int("EnabledState").map { $0 & (feature == .storage ? 1 : 2) != 0 }
  }
}
