import AMTKit
import FakeAMT
import XCTest

/// Hardware, events, what it starts from, and turning on the console
final class DetailsTests: XCTestCase {
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT() }
  override func tearDown() { amt.stop() }

  private func client() throws -> AMTClient {
    try AMTClient(
      host: "127.0.0.1", port: amt.httpPort,
      credentials: Credentials(username: FakeAMT.username, password: FakeAMT.password))
  }

  private var calls: [String] { amt.withState { $0.calls } }

  func testHardware() async throws {
    let hardware = try await client().hardware()
    var expected = Hardware()
    expected.maker = "Fake Computers"
    expected.model = "Fake 800 G9"
    expected.serialNumber = "FAKE0001"
    expected.board = "8AB8"
    expected.biosVersion = "U21 Ver. 02.17"
    expected.biosDate = try Date("2026-03-05T00:00:00Z", strategy: .iso8601)
    expected.processors = ["Intel(R) Core(TM) i7-12700"]
    expected.memory = ["DIMM1", "DIMM2"].map {
      Hardware.Memory(
        slot: $0, bytes: 17_179_869_184, kind: "DDR5", maker: "Fake Memory", partNumber: "FM-16G")
    }
    expected.disks = [
      Hardware.Disk(model: "Fake SSD 512GB", serialNumber: "SSD0001", bytes: 512_110_190_000)
    ]
    XCTAssertEqual(hardware, expected)
    XCTAssertEqual(calls, [], "Reading must change nothing")
  }

  func testHardwareThatSaysLittle() async throws {
    amt.withState {
      $0.objects = ["CIM_Chassis": [("Model", "To be filled by O.E.M."), ("SerialNumber", "")]]
      $0.lists = ["CIM_MediaAccessDevice": [[("MaxMediaSize", "\(Int.max)")]]]
    }
    let hardware = try await client().hardware()
    var expected = Hardware()
    expected.disks = [Hardware.Disk()]
    XCTAssertEqual(hardware, expected)
  }

  func testEvents() async throws {
    let events = try await client().events()
    XCTAssertEqual(
      events.map(\.text),
      ["Failed sign-ins: 3", "Nothing to start from", "The case was opened", "Starting the system"])
    XCTAssertEqual(events.map(\.part), ["Intel ME", nil, "Case", "BIOS"])
    XCTAssertEqual(events.map(\.severity), [.information, .warning, .critical, .information])
    XCTAssertEqual(events.last?.date, Date(timeIntervalSince1970: 1_798_000_000))
  }

  func testEventTimesFollowTheMacWhenTheClockIsWrong() async throws {
    amt.withState { $0.clockOffset = -7200 }
    let date = try await client().events().last?.date.timeIntervalSince1970
    XCTAssertEqual(try XCTUnwrap(date), 1_798_007_200, accuracy: 5)
  }

  func testNoEvents() async throws {
    amt.withState { $0.eventPages = [] }
    let events = try await client().events()
    XCTAssertEqual(events, [])
  }

  func testStartsOnceFromTheNetwork() async throws {
    let status = try await client().status()
    XCTAssertEqual(
      status.bootDevices, [.network, .disk, .recovery, .image], "Offers what AMT can't do")
    amt.withState { $0.objects["AMT_BootSettingData"]?.append(("UseSOL", "true")) }
    try await client().perform(.restartFrom(.network))
    XCTAssertEqual(
      calls,
      [
        "ChangeBootOrder CIM_BootConfigSetting", "boot from usual", "Put AMT_BootSettingData",
        "SetBootConfigRole CIM_BootService", "ChangeBootOrder CIM_BootConfigSetting",
        "boot from Intel(r) AMT: Force PXE Boot",
        "RequestPowerStateChange CIM_PowerManagementService", "power 10",
      ])
    let settings = amt.withState { $0.objects["AMT_BootSettingData"] ?? [] }
    for name in ["BIOSSetup", "UseIDER", "UseSOL"] {
      XCTAssertEqual(settings.first { $0.0 == name }?.1, "false")
    }
  }

  func testAFailedStartLeavesNoChoiceBehind() async throws {
    amt.withState { $0.failures["RequestPowerStateChange"] = 1 }
    do {
      try await client().perform(.onFrom(.disk))
      XCTFail("Went on")
    } catch AMTError.methodFailed {}
    XCTAssertEqual(calls.last { $0.hasPrefix("boot from") }, "boot from usual")
  }

  func testTurnsOnTheConsoleAndNothingElse() async throws {
    amt.withState {
      $0.objects["AMT_RedirectionService"] = [
        ("EnabledState", "32769"), ("ListenerEnabled", "false"),
      ]
    }
    try await client().enableConsole()
    let status = try await client().status()
    XCTAssertTrue(status.consoleReady)
    XCTAssertEqual(status.storageRedirection, true)
    amt.withState {
      $0.objects["AMT_RedirectionService"] = [
        ("EnabledState", "32768"), ("ListenerEnabled", "true"),
      ]
    }
    try await client().enableConsole()
    let next = try await client().status()
    XCTAssertTrue(next.consoleReady)
    XCTAssertEqual(next.storageRedirection, false)
  }
}
