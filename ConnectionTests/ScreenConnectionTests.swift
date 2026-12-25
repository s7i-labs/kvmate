import AMTKit
import FakeAMT
import XCTest

final class ScreenConnectionTests: XCTestCase {
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT() }
  override func tearDown() { amt.stop() }

  private func connect(
    password: String = FakeAMT.password, pictureLimit: Int = PictureLimit.small
  ) -> (
    ScreenConnection, AsyncStream<ScreenConnection.Event>.Iterator
  ) {
    let (events, continuation) = AsyncStream.makeStream(of: ScreenConnection.Event.self)
    let connection = ScreenConnection(
      host: "127.0.0.1", port: amt.redirectionPort,
      credentials: Credentials(username: FakeAMT.username, password: password),
      pictureLimit: pictureLimit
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

  /// The first picture of this size
  private func picture(
    _ width: Int, _ events: inout AsyncStream<ScreenConnection.Event>.Iterator
  ) async -> Framebuffer? {
    var isNew = false
    while let event = await events.next() {
      // The first one of a new size comes before anything is drawn
      if case .frame(let frame) = event, frame.width == width {
        if frame[0, 0] == 0xFFFF_FFFF { return frame }
        XCTAssertFalse(isNew, "Drawn twice, and still black")
        isNew = true
      }
    }
    return nil
  }

  func testFourKOnEveryVersion() async {
    for (limit, bytes) in [(PictureLimit.small, 1), (PictureLimit.large, 2)] {
      amt.withState {
        $0.screenSize = (3840, 2160)
        $0.pictureLimit = limit
        $0.pictures = []
      }
      var (connection, events) = connect(pictureLimit: limit)
      let frame = await picture(3840, &events)
      XCTAssertEqual(frame?.height, 2160)
      XCTAssertEqual(frame?[1000, 2159], 0xFF00_FFFF, "The same color either way")
      XCTAssertEqual(frame?[3839, 2159], 0xFF00_0000)
      XCTAssertEqual(amt.withState { $0.pictures }, [bytes])
      connection.stop()
    }
  }

  func testGrowsToFourKAndBack() async {
    amt.withState { $0.pictureLimit = PictureLimit.small }
    var (connection, events) = connect()
    for (width, height) in [(1280, 720), (3840, 2160), (1920, 1080)] {
      amt.withState { $0.screenSize = (width, height) }
      let frame = await picture(width, &events)
      XCTAssertEqual(frame?.height, height)
    }
    XCTAssertEqual(amt.withState { $0.pictures }, [2, 1, 2])
    connection.stop()
  }

  func testSaysWhenAScreenIsTooLarge() async {
    amt.withState {
      $0.screenSize = (5120, 2880)
      $0.pictureLimit = PictureLimit.small
    }
    var (connection, events) = connect()
    let error = await closing(&events)
    XCTAssertEqual(error, .screenTooLarge(width: 5120, height: 2880))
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

  /// However it ends, an open session was lost. "Unreachable" is for one that never opened. macOS
  /// says it in different ways, more so while something is being sent, so this tries many times.
  func testRestartClosesTheSession() async {
    for abruptly in [false, true] {
      for _ in 0..<100 {
        var (connection, events) = connect()
        _ = await events.next()
        amt.disconnectScreens(abruptly: abruptly)
        for _ in 0..<40 { connection.press([Key.control, Key.alt, Key.delete]) }
        let error = await closing(&events)
        guard case .connectionLost = error else {
          return XCTFail("\(String(describing: error)), abruptly: \(abruptly)")
        }
        connection.stop()
      }
    }
  }
}
