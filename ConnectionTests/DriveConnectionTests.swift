import AMTKit
import FakeAMT
import XCTest

final class DriveConnectionTests: XCTestCase {
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT() }
  override func tearDown() { amt.stop() }

  private func connect(_ url: URL, password: String = FakeAMT.password) throws -> (
    DriveConnection, AsyncStream<DriveConnection.Event>.Iterator
  ) {
    let (events, continuation) = AsyncStream.makeStream(of: DriveConnection.Event.self)
    let connection = DriveConnection(
      image: try DiskImage(contentsOf: url), host: "127.0.0.1", port: amt.redirectionPort,
      credentials: Credentials(username: FakeAMT.username, password: password)
    ) { continuation.yield($0) }
    connection.start()
    return (connection, events.makeAsyncIterator())
  }

  private func drive() throws -> FakeDrive { try XCTUnwrap(amt.withState { $0.drive }) }

  func testTheComputerReadsAllOfIt() async throws {
    let url = try makeImage(blocks: 900, extra: 100)
    var (connection, events) = try connect(url)
    guard case .connected = await events.next() else { return XCTFail("Not connected") }
    let drive = try drive()
    let file = try [UInt8](Data(contentsOf: url))
    XCTAssertEqual(drive.size(), 901 * 2048)
    let all = try XCTUnwrap(drive.read(at: 0, count: 901 * 2048))
    XCTAssertTrue(Array(all.prefix(file.count)) == file, "The copy is different")
    XCTAssertEqual(all[file.count...].count { $0 != 0 }, 0)
    guard case .read(let bytes) = await events.next() else { return XCTFail("No progress") }
    XCTAssertEqual(bytes, 901 * 2048)
    drive.reset()
    XCTAssertNotNil(drive.command([0x00]), "Nothing after a restart")
    XCTAssertEqual(drive.resetsAnswered, 1)
    // AMT takes a drive away that it hears nothing from
    XCTAssertGreaterThan(drive.pings, 0)
    XCTAssertEqual(drive.problems, [])
    connection.stop()
  }

  func testEveryCommandGetsOneAnswer() async throws {
    var (connection, events) = try connect(try makeImage())
    guard case .connected = await events.next() else { return XCTFail("Not connected") }
    let drive = try drive()
    for code in UInt8.min...UInt8.max {
      for floppy in [false, true] {
        for room in [UInt8(0), 8, 255] {
          let command = [code, 0, 0, 0, 0, 0, 0, 0, room, 0, 0, 0]
          let answer = try XCTUnwrap(
            drive.command(command, floppy: floppy), "No answer to \(command)")
          XCTAssertTrue([0x50, 0x51].contains(answer.status), "\(command)")
        }
      }
    }
    for page in UInt8(0)...63 {
      XCTAssertNotNil(drive.command([0x5A, 0, page, 0, 0, 0, 0, 0, 255, 0]))
    }
    XCTAssertEqual(drive.problems, [])
    // Nothing writes to the image, and nothing is read after its end
    XCTAssertEqual(drive.command([0x2A, 0, 0, 0, 0, 0, 0, 0, 1, 0])?.sense, 7)
    XCTAssertEqual(drive.command([0x28, 0, 0, 0, 0, 40, 0, 0, 1, 0])?.data, [])
    XCTAssertEqual(drive.command([0x28, 0, 255, 255, 255, 255, 0, 255, 255, 0])?.data, [])
    // Asking for the size with no disc is no refusal, or the computer resets the drive
    XCTAssertEqual(drive.command([0x25], floppy: true)?.data, [0, 0, 0, 0, 0, 0, 2, 0])
    connection.stop()
  }

  func testWrongPassword() async throws {
    var (connection, events) = try connect(try makeImage(), password: "wrong")
    guard case .closed(let error) = await events.next() else { return XCTFail("Connected") }
    XCTAssertEqual(error as? AMTError, .wrongPassword)
    connection.stop()
  }

  func testAnImageThatGoesAwayClosesTheDrive() async throws {
    let url = try makeImage(blocks: 100)
    var (connection, events) = try connect(url)
    guard case .connected = await events.next() else { return XCTFail("Not connected") }
    XCTAssertEqual(truncate(url.path, 50 * 2048), 0)
    let drive = try drive()
    XCTAssertNotNil(drive.command([0x28, 0, 0, 0, 0, 49, 0, 0, 1, 0]))
    XCTAssertNil(drive.command([0x28, 0, 0, 0, 0, 60, 0, 0, 1, 0]), "Made something up")
    while let event = await events.next() {
      guard case .closed(let error) = event else { continue }
      XCTAssertTrue(error is DiskImage.Problem, "\(error)")
      return connection.stop()
    }
  }

  // MARK: Starting from it

  private func client() throws -> AMTClient {
    try AMTClient(
      host: "127.0.0.1", port: amt.httpPort,
      credentials: Credentials(username: FakeAMT.username, password: FakeAMT.password))
  }

  private func setting(_ name: String) -> String? {
    amt.withState { $0.objects["AMT_BootSettingData"]!.first { $0.0 == name }?.1 }
  }

  func testStartsFromTheImage() async throws {
    try await client().perform(.restartFrom(.image))
    XCTAssertEqual(setting("UseIDER"), "true")
    XCTAssertEqual(setting("IDERBootDevice"), "1")
    XCTAssertEqual(setting("BIOSSetup"), "false")
    XCTAssertEqual(
      amt.withState { $0.calls },
      [
        "ChangeBootOrder CIM_BootConfigSetting", "boot from usual", "Put AMT_BootSettingData",
        "SetBootConfigRole CIM_BootService", "RequestPowerStateChange CIM_PowerManagementService",
        "power 10",
      ])
    // It was for one start
    try await client().perform(.forceRestart)
    XCTAssertEqual(setting("UseIDER"), "false")
  }

  func testARefusedRestartLeavesNothingBehind() async throws {
    amt.withState { $0.failures["RequestPowerStateChange"] = 1 }
    do {
      try await client().perform(.restartFrom(.image))
      XCTFail("Restarted")
    } catch AMTError.methodFailed {}
    XCTAssertEqual(setting("UseIDER"), "false")
  }
}
