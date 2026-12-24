import FakeAMT
import XCTest

@testable import AMTKit

/// Sleep, displays, who else is connected, and what AMT does while the computer is off
final class ComputerStateTests: XCTestCase {
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT() }
  override func tearDown() { amt.stop() }

  private func client() throws -> AMTClient {
    try AMTClient(
      host: "127.0.0.1", port: amt.httpPort,
      credentials: Credentials(username: FakeAMT.username, password: FakeAMT.password))
  }

  private var calls: [String] { amt.withState { $0.calls } }

  private func set(_ name: String, _ property: String, _ value: String?) {
    amt.withState {
      $0.objects[name]?.removeAll { $0.0 == property }
      if let value { $0.objects[name]?.append((property, value)) }
    }
  }

  func testWakesAComputerThatSleeps() async throws {
    set("IPS_PowerManagementService", "OSPowerSavingState", "3")
    let client = try client()
    var isAsleep = try await client.status().isAsleep
    XCTAssertTrue(isAsleep)
    XCTAssertEqual(calls, [])
    try await client.wake()
    XCTAssertEqual(
      calls, ["RequestOSPowerSavingStateChange IPS_PowerManagementService", "saving 2"])
    isAsleep = try await client.status().isAsleep
    XCTAssertFalse(isAsleep)
  }

  func testAComputerThatIsOffIsNotAsleep() async throws {
    set("IPS_PowerManagementService", "OSPowerSavingState", "3")
    set("CIM_ServiceAvailableToElement", "PowerState", "8")
    let isAsleep = try await client().status().isAsleep
    XCTAssertFalse(isAsleep)
  }

  func testChoosesTheDisplay() async throws {
    amt.withState {
      $0.objects["IPS_ScreenSettingData"] = [
        ("IsActive", "true"), ("IsActive", "false"), ("IsActive", "true"),
      ]
    }
    let client = try client()
    var status = try await client.status()
    XCTAssertEqual(status.displays, [0, 2])
    XCTAssertEqual(status.shownDisplay, 0)
    try await client.showDisplay(2)
    XCTAssertEqual(calls, ["Put IPS_KVMRedirectionSettingData"])
    status = try await client.status()
    XCTAssertEqual(status.shownDisplay, 2)
    XCTAssertEqual(status.screenTimeout, 3, "Changed something else")
  }

  func testSaysWhoHasTheScreenOpen() async throws {
    set("CIM_KVMRedirectionSAP", "EnabledState", "2")
    var user = try await client().status().screenUser
    XCTAssertNil(user)
    amt.withState {
      $0.lists["IPS_KvmSessionUsingPort"] = [
        [("SourceAddress", "Call this number"), ("SourcePort", "1")],
        [("SourceAddress", "192.168.1.9"), ("SourcePort", "50000")],
      ]
    }
    user = try await client().status().screenUser
    XCTAssertEqual(user, "192.168.1.9", "Only an address is shown")
  }

  func testWhetherAMTAnswersWhenOff() async throws {
    let client = try client()
    var answer = try await client.answersWhenOff()
    XCTAssertEqual(answer, true)
    amt.withState {
      $0.lists["CIM_ElementSettingData"] = [
        FakeAMT.powerScheme("scheme-1", "1"), FakeAMT.powerScheme("scheme-2", "2"),
      ]
    }
    answer = try await client.answersWhenOff()
    XCTAssertEqual(answer, false, "The scheme in use is only for a computer that's on")
    amt.withState { $0.lists["CIM_ElementSettingData"] = nil }
    answer = try await client.answersWhenOff()
    XCTAssertEqual(answer, true, "The network link stays up")
    set("AMT_EthernetPortSettings", "LinkPolicy", "1")
    answer = try await client.answersWhenOff()
    XCTAssertEqual(answer, false)
    set("AMT_EthernetPortSettings", "LinkPolicy", nil)
    answer = try await client.answersWhenOff()
    XCTAssertNil(answer, "It didn't say")
    XCTAssertEqual(calls, [])
  }

  func testStartsWindowsRecovery() async throws {
    try await client().perform(.restartFrom(.recovery))
    XCTAssertEqual(
      calls,
      [
        "ChangeBootOrder CIM_BootConfigSetting", "boot from usual", "Put AMT_BootSettingData",
        "SetBootConfigRole CIM_BootService", "ChangeBootOrder CIM_BootConfigSetting",
        "boot from Intel(r) AMT: Force OCR UEFI Boot Option 1",
        "RequestPowerStateChange CIM_PowerManagementService", "power 10",
      ])
    let settings = amt.withState { $0.objects["AMT_BootSettingData"] ?? [] }
    func value(_ name: String) -> String? { settings.first { $0.0 == name }?.1 }
    XCTAssertEqual(value("UefiBootNumberOfParams"), "2")
    let path = Array(FakeAMT.recoveryPath.utf8)
    let size = UInt8(path.count)
    XCTAssertEqual(
      Data(base64Encoded: value("UefiBootParametersArray") ?? "").map(Array.init),
      [0x86, 0x80, 2, 0, size, 0, 0, 0] + path + [0x86, 0x80, 3, 0, 2, 0, 0, 0, size, 0])

    // The next plain start clears it
    try await client().perform(.on)
    XCTAssertTrue(calls.contains("Put AMT_BootSettingData"))
    let after = amt.withState { $0.objects["AMT_BootSettingData"] ?? [] }
    XCTAssertEqual(after.first { $0.0 == "UefiBootNumberOfParams" }?.1, "0")
  }

  func testWithoutWindowsRecoveryNothingHappens() async throws {
    amt.withState { $0.lists["CIM_BootSourceSetting"] = [] }
    do {
      try await client().perform(.restartFrom(.recovery))
      XCTFail("Went on")
    } catch { XCTAssertEqual(error as? AMTError, .noRecovery) }
    XCTAssertEqual(calls, [])
  }

  func testSetupAsText() async throws {
    amt.withState { $0.objects["AMT_BootSettingData"]?.append(("UseSOL", "false")) }
    let canDoIt = try await client().status().canBootToTextSetup
    XCTAssertTrue(canDoIt)
    try await client().perform(.onIntoTextSetup)
    XCTAssertEqual(calls.last, "power 2")
    let settings = amt.withState { $0.objects["AMT_BootSettingData"] ?? [] }
    for name in ["BIOSSetup", "UseSOL"] {
      XCTAssertEqual(settings.first { $0.0 == name }?.1, "true")
    }
  }
}
