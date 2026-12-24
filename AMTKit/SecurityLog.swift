import Foundation

/// Something that was done to AMT or through it, and by whom
public struct SecurityEvent: Equatable, Identifiable, Sendable {
  /// Its place in the log
  public let id: Int
  public let date: Date
  public let text: String
  /// Who did it
  public let account: String
  /// Where they were
  public let address: String?

  public init(id: Int, date: Date, text: String, account: String, address: String?) {
    (self.id, self.date, self.text) = (id, date, text)
    (self.account, self.address) = (account, address)
  }

  /// Layout and texts follow amt-0.2.0.js in MeshCentral (see NOTICE). Nil when it's cut short.
  init?(record: [UInt8], id: Int, clockIsBehind: Int) {
    var reader = ByteReader(record)
    do {
      let (group, event) = (try reader.u16(), try reader.u16())
      switch try reader.u8() {
      case 0: account = try reader.shortString()
      case 1:
        try reader.skip(4)
        try reader.skip(Int(try reader.u8()))
        account = "A domain account"
      case 2: account = "This computer"
      default: account = "Unknown"
      }
      date = Date(timeIntervalSince1970: Double(Int(try reader.u32()) + clockIsBehind))
      try reader.skip(1)
      let address = try reader.shortString()
      self.address = address.isEmpty ? nil : address
      text = Self.texts[group * 100 + event] ?? "Event \(event) of group \(group)"
      self.id = id
    } catch { return nil }
  }

  private static let texts = [
    1600: "Setting up AMT started", 1601: "Setting up AMT finished",
    1602: "An account was added", 1603: "An account was changed",
    1604: "An account was removed", 1605: "A sign-in failed",
    1606: "An account was turned on or off", 1607: "Encryption settings changed",
    1608: "The certificate was set", 1609: "The certificate was removed",
    1610: "A trusted certificate was added", 1611: "A trusted certificate was removed",
    1612: "An encryption key was set", 1613: "Domain sign-in settings changed",
    1614: "The domain sign-in key changed", 1615: "Memory wear counters were reset",
    1616: "The power policy changed", 1617: "Sign-in rules changed",
    1618: "AMT moved to Admin Control Mode", 1619: "Removing AMT's setup started",
    1700: "Turned on", 1701: "Turned off", 1702: "Turned off and on", 1703: "Restarted",
    1704: "Start options were set",
    1800: "Storage redirection opened", 1801: "Storage redirection closed",
    1802: "Storage redirection was turned on", 1803: "Storage redirection was turned off",
    1804: "Text console opened", 1805: "Text console closed",
    1806: "Text console was turned on", 1807: "Text console was turned off",
    1808: "Remote screen opened", 1809: "Remote screen closed",
    1810: "Remote screen was turned on", 1811: "Remote screen was turned off",
    1812: "Three wrong remote screen passwords",
    1900: "Firmware was updated", 1901: "A firmware update failed",
    2000: "This log was cleared", 2001: "The rules of this log changed",
    2002: "This log was turned off", 2003: "This log was turned on",
    2004: "This log was exported", 2005: "This log was recovered",
    2100: "AMT's clock was set",
    2200: "The network address was set", 2201: "The host name was set",
    2202: "The domain name was set", 2203: "The VLAN was set",
    2204: "Network link rules were set", 2205: "IPv6 settings were set",
    2300: "Storage settings changed", 2301: "Storage permissions changed",
    2302: "Storage permissions changed", 2303: "AMT's storage was written to",
    2400: "Alerts were set up", 2401: "Alerts were removed",
    2402: "The event log was cleared", 2403: "The event log was stopped",
    2500: "A firewall filter was added", 2501: "A firewall filter was removed",
    2502: "A firewall policy was added", 2503: "A firewall policy was removed",
    2504: "The usual firewall policy was set", 2505: "Firewall detection was set",
    2506: "Firewall detection was cleared",
    2600: "A software watchdog was added", 2601: "A software watchdog was removed",
    2602: "A software watchdog's action was set",
    2700: "A Wi-Fi network was added", 2701: "A Wi-Fi network was removed",
    2702: "A Wi-Fi network was changed",
    2900: "Consent was turned on", 2901: "Consent was turned off",
    2902: "The remote screen password changed", 2903: "Consent was given",
    2904: "Consent failed",
    3000: "The consent rule changed", 3001: "A consent code was entered",
    3002: "Asking for consent was blocked",
  ]
}

extension AMTClient {
  /// The newest first. AMT keeps this log only where its setup turned it on.
  public func securityLog() async throws -> [SecurityEvent] {
    let behind = try await secondsBehind()
    var events: [SecurityEvent] = []
    var read = 0
    for _ in 0..<200 {
      let page = try await invoke(
        "ReadRecords", on: "AMT_AuditLog", "<r:StartIndex>\(read + 1)</r:StartIndex>")
      let records = page.values("EventRecords")
      for record in records {
        read += 1
        guard let data = Data(base64Encoded: record) else { continue }
        if let event = SecurityEvent(record: Array(data), id: read, clockIsBehind: behind) {
          events.append(event)
        }
      }
      if records.isEmpty || read >= page.int("TotalRecordCount") ?? 0 { break }
    }
    return events.reversed()
  }
}
