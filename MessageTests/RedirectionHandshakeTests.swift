import XCTest

@testable import AMTKit

final class RedirectionHandshakeTests: XCTestCase {
  private let accepted: [UInt8] = [0x11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 9, 9]
  private let kinds: [UInt8] = [0x14, 0, 0, 0, 0, 2, 0, 0, 0, 3, 4]
  private let challenge: [UInt8] =
    [0x14, 1, 0, 0, 4, 13, 0, 0, 0, 1] + Array("r".utf8) + [5] + Array("nonce".utf8) + [4]
    + Array("auth".utf8)

  private func handshake(_ service: RedirectionHandshake.Service = .screen)
    -> RedirectionHandshake
  {
    RedirectionHandshake(
      service, credentials: Credentials(username: "admin", password: "secret"), cnonce: "cn")
  }

  func testMessages() throws {
    var handshake = handshake()
    XCTAssertEqual(
      RedirectionHandshake.Service.screen.start, [0x10, 1, 0, 0, 0x4B, 0x56, 0x4D, 0x52])
    XCTAssertEqual(
      try handshake.receive(accepted), [.send([0x13, 0, 0, 0, 0, 0, 0, 0, 0])])
    XCTAssertEqual(
      try handshake.receive(kinds),
      [
        .send(
          [0x13, 0, 0, 0, 4, 32, 0, 0, 0, 5] + Array("admin".utf8) + [0, 0, 19]
            + Array("/RedirectionService".utf8) + [0, 0, 0, 0])
      ])

    guard case .send(let answer) = try handshake.receive(challenge).first else {
      return XCTFail("No answer")
    }
    XCTAssertFalse(String(decoding: answer, as: UTF8.self).contains("secret"))
    var reader = ByteReader(answer, from: 5)
    XCTAssertEqual(Int(try reader.u32le()), answer.count - 9)
    let fields = try (0..<8).map { _ in try reader.shortString() }
    let user = md5("admin:r:secret")
    let request = md5("POST:/RedirectionService")
    XCTAssertEqual(
      fields,
      [
        "admin", "r", "nonce", "/RedirectionService", "cn", "00000002",
        md5("\(user):nonce:00000002:cn:auth:\(request)"), "auth",
      ])
    XCTAssertEqual(reader.remaining, 0)

    XCTAssertEqual(
      try handshake.receive([0x14, 0, 0, 0, 4, 0, 0, 0, 0]),
      [.send([0x40, 0, 0, 0, 0, 0, 0, 0])])
    XCTAssertEqual(
      try handshake.receive([0x41, 0, 0, 0, 0, 0, 0, 0, 7, 8]), [.finished(rest: [7, 8])])
  }

  func testSerialSettings() throws {
    XCTAssertEqual(
      RedirectionHandshake.Service.serial.start, [0x10, 0, 0, 0, 0x53, 0x4F, 0x4C, 0x20])
    var handshake = handshake(.serial)
    _ = try handshake.receive(accepted + kinds + challenge)
    XCTAssertEqual(
      try handshake.receive([0x14, 0, 0, 0, 4, 0, 0, 0, 0]),
      [
        .send([
          0x20, 0, 0, 0, 1, 0, 0, 0, 0x10, 0x27, 100, 0, 0, 0, 0x10, 0x27, 100, 0, 0, 0, 0, 0, 0, 0,
        ])
      ])
    XCTAssertEqual(
      try handshake.receive([0x21] + [UInt8](repeating: 0, count: 22) + [0x2A, 1]),
      [
        .send([0x27, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0x1B, 0, 0, 0]), .finished(rest: [0x2A, 1]),
      ])
  }

  func testOneByteAtATime() throws {
    var handshake = handshake()
    let steps = try (accepted + kinds + challenge).flatMap { try handshake.receive([$0]) }
    XCTAssertEqual(steps.count, 3)
  }

  func testSecondChallengeMeansWrongPassword() throws {
    var handshake = handshake()
    _ = try handshake.receive(accepted + kinds + challenge)
    XCTAssertThrowsError(try handshake.receive(challenge)) {
      XCTAssertEqual($0 as? AMTError, .wrongPassword)
    }
  }

  func testRefusals() {
    var busy = handshake()
    XCTAssertThrowsError(try busy.receive([0x11, 2, 0, 0])) {
      XCTAssertEqual($0 as? AMTError, .busy)
    }
    var refused = handshake()
    XCTAssertThrowsError(try refused.receive([0x11, 1, 0, 0])) {
      XCTAssertEqual($0 as? AMTError, .redirectionRefused(1))
    }
    var nonsense = handshake()
    XCTAssertThrowsError(try nonsense.receive(Array("HTTP/1.1".utf8)))
  }
}
