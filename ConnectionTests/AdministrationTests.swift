import AMTKit
import FakeAMT
import XCTest

/// What the Danger menu does, over an encrypted connection
final class AdministrationTests: XCTestCase {
  private static let newPassword = "New-fake-1"  // scan:allow opens only the fake
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT(identity: try FakeIdentity.make()) }
  override func tearDown() { amt.stop() }

  private func client(_ password: String = FakeAMT.password) async throws -> AMTClient {
    func make(_ trusted: CertificateFingerprint?) throws -> AMTClient {
      try AMTClient(
        host: "127.0.0.1", port: amt.httpPort,
        credentials: Credentials(username: FakeAMT.username, password: password),
        security: .tls(trusting: trusted))
    }
    do {
      _ = try await make(nil).power()
      throw AMTError.invalidReply
    } catch AMTError.untrusted(let fingerprint) { return try make(fingerprint) }
  }

  private var calls: [String] { amt.withState { $0.calls } }

  private func assertThrows(_ expected: AMTError, _ body: () async throws -> Void) async {
    do {
      try await body()
      XCTFail("Went on")
    } catch { XCTAssertEqual(error as? AMTError, expected) }
  }

  func testAccounts() async throws {
    amt.withState { $0.disabledAccounts = [1] }
    let accounts = try await client().accounts()
    XCTAssertEqual(accounts.map(\.name), ["admin", "helper"], "AMT's own accounts are hidden")
    XCTAssertEqual(accounts.map(\.isMain), [true, false])
    XCTAssertEqual(accounts.map(\.access), [.full, .remoteControl])
    XCTAssertEqual(accounts.map(\.isOn), [true, false])
  }

  func testNewMainPassword() async throws {
    let client = try await client()
    let main = try await client.accounts()[0]
    try await client.setPassword(Self.newPassword, of: main)
    let power = try await self.client(Self.newPassword).power()
    XCTAssertEqual(power, .on)
    await assertThrows(.wrongPassword) { _ = try await self.client().power() }
  }

  func testNewPasswordOfAnotherAccountKeepsItsRights() async throws {
    let client = try await client()
    let before = try await client.accounts()
    try await client.setPassword(Self.newPassword, of: before[1])
    let after = try await client.accounts()
    XCTAssertEqual(after, before)
    XCTAssertTrue(
      amt.withState { $0.accounts[1]!.contains { $0.0 == "DigestPassword" } })
  }

  func testAddTurnOffAndRemove() async throws {
    let client = try await client()
    try await client.addAccount("second", password: Self.newPassword, access: .full)
    var second = try await client.accounts()[2]
    XCTAssertEqual(second.name, "second")
    XCTAssertEqual(second.access, .full)
    try await client.setAccount(second, isOn: false)
    second = try await client.accounts()[2]
    XCTAssertFalse(second.isOn)
    try await client.removeAccount(second)
    let names = try await client.accounts().map(\.name)
    XCTAssertEqual(names, ["admin", "helper"])
  }

  func testTheMainAccountStays() async throws {
    let client = try await client()
    let main = try await client.accounts()[0]
    amt.withState { $0.calls = [] }
    await assertThrows(.refused("it's the main account")) { try await client.removeAccount(main) }
    await assertThrows(.refused("it's the main account")) {
      try await client.setAccount(main, isOn: false)
    }
    XCTAssertEqual(calls, [])
  }

  func testNoPasswordIsSentWithoutEncryption() async throws {
    let plain = try FakeAMT()
    defer { plain.stop() }
    let client = try AMTClient(
      host: "127.0.0.1", port: plain.httpPort,
      credentials: Credentials(username: FakeAMT.username, password: FakeAMT.password))
    let main = try await client.accounts()[0]
    plain.withState { $0.calls = [] }
    await assertThrows(.needsEncryption) {
      try await client.setPassword(Self.newPassword, of: main)
    }
    await assertThrows(.needsEncryption) {
      try await client.addAccount("second", password: Self.newPassword, access: .full)
    }
    await assertThrows(.needsEncryption) {
      try await client.addNetwork(WiFi.Network(ssid: "Home"), password: "fake-wifi")
    }
    XCTAssertEqual(plain.withState { $0.calls }, [])
  }

  func testNoPasswordChangeWhenTheRealmIsAnother() async throws {
    let client = try await client()
    let main = try await client.accounts()[0]
    amt.withState {
      $0.objects["AMT_GeneralSettings"] = [("DigestRealm", "Digest:1")]
      $0.calls = []
    }
    await assertThrows(.invalidReply) { try await client.setPassword(Self.newPassword, of: main) }
    XCTAssertEqual(calls, [])
  }

  func testAddress() async throws {
    let client = try await client()
    let before = try await client.addressing()
    XCTAssertEqual(before?.mode, .automatic)
    XCTAssertEqual(before?.address, "192.168.1.20")
    var new = try XCTUnwrap(before)
    new.mode = .manual
    new.address = "192.168.1.30"
    try await client.setAddressing(new)
    let after = try await client.addressing()
    XCTAssertEqual(after, new)
    let sent = amt.withState { $0.objects["AMT_EthernetPortSettings"]! }
    XCTAssertTrue(sent.contains { $0 == ("IpSyncEnabled", "false") })

    new.mode = .automatic
    try await client.setAddressing(new)
    XCTAssertFalse(
      amt.withState { $0.objects["AMT_EthernetPortSettings"]!.contains { $0.0 == "IPAddress" } })
  }

  func testAWrongAddressIsNotSent() async throws {
    let client = try await client()
    let new = Addressing(mode: .manual, address: "192.168.1.300", subnetMask: "255.255.255.0")
    await assertThrows(.refused("The address isn't valid.")) { try await client.setAddressing(new) }
    XCTAssertEqual(calls, [])
  }

  func testWiFi() async throws {
    let client = try await client()
    var wifi = try await client.wifi()
    XCTAssertEqual(wifi?.use, .off)
    XCTAssertEqual(wifi?.networks.map(\.ssid), ["Office"], "The system's own isn't AMT's")
    try await client.addNetwork(WiFi.Network(ssid: "Home & <Co>"), password: "fake-wifi")
    XCTAssertTrue(
      amt.withState {
        $0.lists["CIM_WiFiEndpointSettings"]!.last!.contains { $0 == ("Priority", "2") }
      })
    wifi = try await client.wifi()
    XCTAssertEqual(wifi?.networks.map(\.ssid), ["Office", "Home & <Co>"])
    try await client.removeNetwork(try XCTUnwrap(wifi?.networks.first))
    try await client.setWiFi(.whileOn)
    wifi = try await client.wifi()
    XCTAssertEqual(wifi?.networks.map(\.ssid), ["Home & <Co>"])
    XCTAssertEqual(wifi?.use, .whileOn)
  }

  func testNoWiFi() async throws {
    amt.withState { $0.objects["CIM_WiFiPort"] = nil }
    let wifi = try await client().wifi()
    XCTAssertNil(wifi)
  }

  func testConsent() async throws {
    let client = try await client()
    for policy in ConsentPolicy.allCases.reversed() {
      try await client.setConsent(policy)
      let status = try await client.status()
      XCTAssertEqual(status.consentRequired, policy != .never)
      XCTAssertEqual(status.consentRequiredForAll, policy == .everything)
    }
  }

  func testScreenTimeout() async throws {
    let client = try await client()
    for minutes in [30, 0] {
      try await client.setScreenTimeout(minutes: minutes)
      let status = try await client.status()
      XCTAssertEqual(status.screenTimeout, minutes)
      XCTAssertEqual(status.shownDisplay, 0, "Changed something else")
    }
  }

  func testFeaturesChangeOneAtATime() async throws {
    let client = try await client()
    func features() async throws -> [Bool?] {
      let status = try await client.status()
      return [
        status.remoteScreen, status.serialOverLAN, status.storageRedirection,
        status.redirectionPort,
      ]
    }
    for (index, feature) in [RemoteFeature.screen, .console, .storage, .port].enumerated() {
      try await client.setFeature(feature, isOn: false)
      var expected: [Bool?] = [true, true, true, true]
      expected[index] = false
      var now = try await features()
      XCTAssertEqual(now, expected)
      try await client.setFeature(feature, isOn: true)
      now = try await features()
      XCTAssertEqual(now, [true, true, true, true])
    }
  }

  func testSecurityLog() async throws {
    let events = try await client().securityLog()
    XCTAssertEqual(
      events.map(\.text), ["Restarted", "A sign-in failed", "Setting up AMT finished"])
    XCTAssertEqual(events.map(\.account), ["admin", "admin", "This computer"])
    XCTAssertEqual(events.map(\.address), ["192.168.1.9", "192.168.1.9", nil])
    XCTAssertEqual(events[0].date, Date(timeIntervalSince1970: 1_797_200_000))
  }

  func testDamagedSecurityLog() async throws {
    amt.withState { $0.securityRecords = [[0, 16], [], $0.securityRecords[0]] }
    let events = try await client().securityLog()
    XCTAssertEqual(events.count, 1)
  }
}
