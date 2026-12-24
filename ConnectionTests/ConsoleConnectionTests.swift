import AMTKit
import FakeAMT
import XCTest

final class ConsoleConnectionTests: XCTestCase {
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT() }
  override func tearDown() { amt.stop() }

  private func connect(password: String = FakeAMT.password) -> (
    ConsoleConnection, AsyncStream<ConsoleConnection.Event>.Iterator
  ) {
    let (events, continuation) = AsyncStream.makeStream(of: ConsoleConnection.Event.self)
    let connection = ConsoleConnection(
      host: "127.0.0.1", port: amt.redirectionPort,
      credentials: Credentials(username: FakeAMT.username, password: password)
    ) { continuation.yield($0) }
    connection.start()
    return (connection, events.makeAsyncIterator())
  }

  private func text(
    _ count: Int, from events: inout AsyncStream<ConsoleConnection.Event>.Iterator
  ) async -> [UInt8] {
    var all: [UInt8] = []
    while all.count < count, let event = await events.next() {
      if case .text(let bytes) = event { all += bytes }
    }
    return all
  }

  func testShowsTextAndSendsIt() async {
    var (connection, events) = connect()
    guard case .connected = await events.next() else { return XCTFail("Not connected") }
    let greeting = Array("\u{1B}[32mfake\u{1B}[0m login: ".utf8)
    let first = await text(greeting.count, from: &events)
    XCTAssertEqual(first, greeting)

    // More than fits in one message
    let long = [UInt8](repeating: UInt8(ascii: "x"), count: 2500)
    connection.send(long)
    let echo = await text(long.count, from: &events)
    XCTAssertEqual(echo, long)
    XCTAssertEqual(amt.withState { $0.consoleInput }, long)
    connection.stop()
  }

  func testWrongPassword() async {
    var (connection, events) = connect(password: "wrong")
    guard case .closed(let error) = await events.next() else { return XCTFail("Connected") }
    XCTAssertEqual(error, .wrongPassword)
    connection.stop()
  }

  func testRestartClosesTheSession() async {
    var (connection, events) = connect()
    _ = await events.next()
    amt.disconnectScreens()
    while let event = await events.next() {
      if case .closed(let error) = event {
        guard case .connectionLost = error else { return XCTFail("\(error)") }
        return connection.stop()
      }
    }
  }
}
