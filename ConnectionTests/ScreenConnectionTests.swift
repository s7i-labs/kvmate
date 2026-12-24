import AMTKit
import FakeAMT
import XCTest

final class ScreenConnectionTests: XCTestCase {
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT() }
  override func tearDown() { amt.stop() }

  private func connect(password: String = FakeAMT.password) -> (
    ScreenConnection, AsyncStream<ScreenConnection.Event>.Iterator
  ) {
    let (events, continuation) = AsyncStream.makeStream(of: ScreenConnection.Event.self)
    let connection = ScreenConnection(
      host: "127.0.0.1", port: amt.redirectionPort,
      credentials: Credentials(username: FakeAMT.username, password: password)
    ) { continuation.yield($0) }
    connection.start()
    return (connection, events.makeAsyncIterator())
  }

  func testShowsTheScreenAndSendsInput() async throws {
    var (connection, events) = connect()
    guard case .connected = await events.next() else { return XCTFail("Not connected") }
    guard case .frame(let frame) = await events.next() else { return XCTFail("No picture") }
    XCTAssertEqual(frame.width, 1280)
    XCTAssertEqual(frame.height, 720)
    XCTAssertEqual(frame[0, 0], 0xFFFF_FFFF)
    XCTAssertEqual(frame[1279, 719], 0xFF00_0000)

    connection.press([Key.control, Key.alt, Key.delete])
    connection.movePointer(x: 5, y: 6, buttons: 0)
    connection.movePointer(x: 7, y: 8, buttons: 1)
    let expected: [[UInt8]] = [
      [4, 1, 0, 0, 0, 0, 255, 227], [4, 1, 0, 0, 0, 0, 255, 233], [4, 1, 0, 0, 0, 0, 255, 255],
      [4, 0, 0, 0, 0, 0, 255, 255], [4, 0, 0, 0, 0, 0, 255, 233], [4, 0, 0, 0, 0, 0, 255, 227],
      [5, 1, 0, 7, 0, 8],
    ]
    for _ in 0..<100 where amt.withState({ $0.input.count }) < expected.count {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(amt.withState { $0.input }, expected)
    connection.stop()
  }

  private func closing(_ events: inout AsyncStream<ScreenConnection.Event>.Iterator) async
    -> AMTError?
  {
    while let event = await events.next() {
      if case .closed(let error) = event { return error }
    }
    return nil
  }

  func testWrongPassword() async {
    var (connection, events) = connect(password: "wrong")
    let error = await closing(&events)
    XCTAssertEqual(error, .wrongPassword)
    connection.stop()
  }

  func testBusy() async {
    amt.withState { $0.screenIsBusy = true }
    var (connection, events) = connect()
    let error = await closing(&events)
    XCTAssertEqual(error, .busy)
    connection.stop()
  }

  func testRestartClosesTheSession() async {
    var (connection, events) = connect()
    _ = await events.next()
    amt.disconnectScreens()
    guard case .connectionLost = await closing(&events) else { return XCTFail("Still open") }
    connection.stop()
  }
}
