import XCTest

@testable import AMTKit

final class SerialSessionTests: XCTestCase {
  private let text: [UInt8] = [0x2A, 0, 0, 0, 1, 0, 0, 0, 2, 0, 104, 105]
  private let others: [UInt8] =
    [0x29, 0, 0, 0, 0, 0, 0, 0, 0, 0] + [0x2B, 0, 0, 0, 0, 0, 0, 0]

  func testReadsTextBetweenOtherMessages() throws {
    var session = SerialSession()
    XCTAssertEqual(try session.receive(others + text + others + text), Array("hihi".utf8))
  }

  func testOneByteAtATime() throws {
    var session = SerialSession()
    XCTAssertEqual(
      try (text + others + text).flatMap { try session.receive([$0]) }, Array("hihi".utf8))
  }

  func testUnknownMessage() {
    var session = SerialSession()
    XCTAssertThrowsError(try session.receive([0x99]))
  }

  func testMessagesAreNumbered() {
    var session = SerialSession()
    XCTAssertEqual(
      session.messages(for: [65, 66]), [[0x28, 0, 0, 0, 3, 0, 0, 0, 2, 0, 65, 66]])
    XCTAssertEqual(session.keepAlive(), [0x2B, 0, 0, 0, 4, 0, 0, 0])
    XCTAssertEqual(session.messages(for: []), [])
  }
}
