import AMTKit
import FakeAMT
import XCTest

final class AMTClientTests: XCTestCase {
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT() }
  override func tearDown() { amt.stop() }

  private func client(password: String = FakeAMT.password) throws -> AMTClient {
    try AMTClient(
      host: "127.0.0.1", port: amt.httpPort,
      credentials: Credentials(username: FakeAMT.username, password: password))
  }

  private var calls: [String] { amt.withState { $0.calls } }

  func testStatus() async throws {
    let status = try await client().status()
    var expected = AMTStatus()
    expected.power = .on
    expected.version = "16.1.25.1932"
    expected.controlMode = .admin
    expected.hostName = "fake-server"
    expected.consentRequired = false
    expected.redirectionPort = true
    expected.remoteScreen = true
    expected.screenInUse = false
    expected.serialOverLAN = true
    expected.storageRedirection = true
    expected.canBootToSetup = true
    expected.canBootToTextSetup = true
    expected.bootDevices = [.network, .disk, .recovery, .image]
    expected.canShutDown = true
    expected.canRestart = true
    expected.screenTimeout = 3
    expected.displays = [0, 1]
    expected.shownDisplay = 0
    XCTAssertEqual(status, expected)
    XCTAssertEqual(calls, [], "Reading the status must change nothing")
  }

  func testStatusWithoutOptionalClasses() async throws {
    amt.withState { $0.objects = ["CIM_ServiceAvailableToElement": [("PowerState", "8")]] }
    let status = try await client().status()
    XCTAssertEqual(status.power, .off)
    XCTAssertNil(status.controlMode)
    XCTAssertFalse(status.canShutDown, "Offered what AMT didn't list")
    XCTAssertNil(status.remoteScreen)
    XCTAssertFalse(status.screenReady)
  }

  func testWrongPassword() async throws {
    let client = try client(password: "wrong")
    do {
      _ = try await client.status()
      XCTFail("Signed in with the wrong password")
    } catch { XCTAssertEqual(error as? AMTError, .wrongPassword) }
  }

  func testSeveralSignInsAtOnce() async throws {
    let clients = try (0..<8).map { _ in try client() }
    try await withThrowingTaskGroup(of: Void.self) { group in
      for client in clients { group.addTask { _ = try await client.power() } }
      try await group.waitForAll()
    }
  }

  func testSignsInAgainWhenTheNonceExpires() async throws {
    let client = try client()
    _ = try await client.power()
    amt.withState { $0.staleNonces = 1 }
    let power = try await client.power()
    XCTAssertEqual(power, .on)
  }

  /// AMT closes the connection as it asks for a new sign-in
  func testAChangeIsSentOnceWhenTheNonceExpires() async throws {
    let client = try client()
    _ = try await client.power()
    for _ in 0..<20 {
      amt.withState {
        $0.staleNonces = 1
        $0.calls = []
      }
      try await client.perform(.forceRestart)
      XCTAssertEqual(calls, ["RequestPowerStateChange CIM_PowerManagementService", "power 10"])
    }
  }

  func testUnreachable() async throws {
    let client = try client()
    amt.stop()
    do {
      _ = try await client.power()
      XCTFail("Reached a stopped AMT")
    } catch AMTError.unreachable {}
  }

  func testPowerActions() async throws {
    for (action, state) in [
      (PowerAction.on, 2), (.forceOff, 8), (.forceRestart, 10), (.shutDown, 12), (.restart, 14),
    ] {
      amt.withState { $0.calls = [] }
      try await client().perform(action)
      XCTAssertEqual(
        calls, ["RequestPowerStateChange CIM_PowerManagementService", "power \(state)"])
    }
  }

  func testNetwork() async throws {
    var link = try await client().network()
    XCTAssertEqual(link, NetworkLink(isUp: true, bitsPerSecond: 2_500_000_000))
    amt.withState { $0.objects = [:] }
    link = try await client().network()
    XCTAssertEqual(link, NetworkLink())
  }

  func testConsent() async throws {
    let client = try client()
    var needsCode = try await client.requestConsent()
    XCTAssertTrue(needsCode)
    needsCode = try await client.requestConsent()
    XCTAssertTrue(needsCode)
    XCTAssertEqual(calls, ["StartOptIn IPS_OptInService"], "Asked for a second code")

    var isGiven = try await client.giveConsent(code: "000000")
    XCTAssertFalse(isGiven)
    isGiven = try await client.giveConsent(code: FakeAMT.consentCode)
    XCTAssertTrue(isGiven)
    needsCode = try await client.requestConsent()
    XCTAssertFalse(needsCode)

    try await client.cancelConsent()
    needsCode = try await client.requestConsent()
    XCTAssertTrue(needsCode)
  }

  func testRestartIntoSetup() async throws {
    try await client().perform(.restartIntoSetup)
    XCTAssertEqual(
      calls,
      [
        "ChangeBootOrder CIM_BootConfigSetting", "boot from usual", "Put AMT_BootSettingData",
        "SetBootConfigRole CIM_BootService", "RequestPowerStateChange CIM_PowerManagementService",
        "power 10",
      ])
    let settings = amt.withState { $0.objects["AMT_BootSettingData"]! }
    XCTAssertTrue(settings.contains { $0 == ("BIOSSetup", "true") })
    XCTAssertTrue(settings.contains { $0 == ("UseIDER", "false") })
    XCTAssertFalse(settings.contains { $0.0 == "SecureErase" }, "Added a setting AMT lacks")
  }

  func testPlainRestartClearsALeftoverSetupRequest() async throws {
    amt.withState { $0.objects["AMT_BootSettingData"] = [("BIOSSetup", "true")] }
    try await client().perform(.forceRestart)
    let settings = amt.withState { $0.objects["AMT_BootSettingData"]! }
    XCTAssertTrue(settings.contains { $0 == ("BIOSSetup", "false") })
    XCTAssertEqual(calls.last, "power 10")
  }

  func testNoRestartWhenTheBootSettingsAreRefused() async throws {
    amt.withState { $0.objects["AMT_BootSettingData"] = nil }
    do {
      try await client().perform(.restartIntoSetup)
      XCTFail("Restarted without the boot settings")
    } catch AMTError.refused {}
    XCTAssertEqual(calls, [])
  }

  func testEnableRemoteScreen() async throws {
    amt.withState {
      $0.objects["CIM_KVMRedirectionSAP"] = [("EnabledState", "3")]
      $0.objects["AMT_RedirectionService"] = [
        ("EnabledState", "32769"), ("ListenerEnabled", "false"),
      ]
    }
    let client = try client()
    let before = try await client.status()
    XCTAssertFalse(before.screenReady)
    try await client.enableRemoteScreen()
    let after = try await client.status()
    XCTAssertTrue(after.screenReady)
    XCTAssertEqual(after.serialOverLAN, false, "Changed another feature")
    XCTAssertEqual(
      calls, ["RequestStateChange CIM_KVMRedirectionSAP", "Put AMT_RedirectionService"])
  }

  func testEnableChangesNothingWhenItIsOn() async throws {
    try await client().enableRemoteScreen()
    XCTAssertEqual(calls, [])
  }
}
