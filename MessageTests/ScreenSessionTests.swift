import XCTest
import zlib

@testable import AMTKit

final class ScreenSessionTests: XCTestCase {
  private let red: [UInt8] = [0x00, 0xF8]
  private let blue: [UInt8] = [0x1F, 0x00]
  private let r: UInt32 = 0xFFFF_0000
  private let b: UInt32 = 0xFF00_00FF

  private let greeting: [UInt8] =
    Array("RFB 004.000\n".utf8) + [1, 1] + [0, 0, 0, 0]

  private func serverInit(_ width: UInt8, _ height: UInt8) -> [UInt8] {
    start(width, height, format: PixelFormat.full.message.dropFirst(4))
  }

  private func start(_ width: UInt8, _ height: UInt8, format: some Collection<UInt8>) -> [UInt8] {
    [0, width, 0, height] + format + [0, 0, 0, 2, 0x41, 0x42]
  }

  private func openSession(_ width: UInt8 = 4, _ height: UInt8 = 2) throws -> ScreenSession {
    var session = ScreenSession()
    XCTAssertTrue(try session.receive(greeting + serverInit(width, height)).ready)
    return session
  }

  private func update(
    _ width: UInt8, _ height: UInt8, x: UInt8 = 0, y: UInt8 = 0, encoding: [UInt8],
    _ data: [UInt8]
  ) -> [UInt8] {
    [0, 0, 0, 1, 0, x, 0, y, 0, width, 0, height] + encoding + data
  }

  /// A tile in AMT's run-length encoding, inside a stored deflate block
  private func tile(_ data: [UInt8], _ width: UInt8 = 4, _ height: UInt8 = 2) -> [UInt8] {
    let size = UInt8(data.count)
    return update(
      width, height, encoding: [0, 0, 0, 16],
      [0, 0, 0, size + 5, 0, size, 0, ~size, 255] + data)
  }

  private func pixels(_ data: [UInt8], _ width: UInt8 = 4, _ height: UInt8 = 2) throws -> [UInt32] {
    var session = try openSession(width, height)
    XCTAssertTrue(try session.receive(tile(data, width, height)).updated)
    return session.framebuffer.pixels
  }

  func testOpening() throws {
    var session = ScreenSession()
    XCTAssertEqual(
      try session.receive(greeting).send, Array("RFB 003.008\n".utf8) + [1, 1])
    let output = try session.receive(serverInit(4, 2))
    XCTAssertEqual(
      output.send,
      [2, 0, 0, 4, 0, 0, 0, 16, 0, 0, 0, 0, 0, 0, 4, 68, 255, 255, 255, 33]
        + [3, 0, 0, 0, 0, 0, 0, 4, 0, 2])
    XCTAssertTrue(output.ready)
    XCTAssertEqual(session.framebuffer.width, 4)
  }

  func testAsksForColorsOnlyWhenAMTStartsWithOthers() throws {
    let request: [UInt8] = [3, 0, 0, 0, 0, 0, 0, 4, 0, 2]
    let strange = [UInt8](repeating: 0, count: 16)
    let fewer = Array(PixelFormat.reduced.message.dropFirst(4))
    for (limit, format, asked) in [
      (100, fewer, PixelFormat.full.message), (100, strange, PixelFormat.full.message),
      (10, strange, PixelFormat.reduced.message), (10, fewer, []),
    ] {
      var session = ScreenSession(pictureLimit: limit)
      let sent = try session.receive(greeting + start(4, 2, format: format)).send
      // After the greeting and the encodings
      XCTAssertEqual(Array(sent.dropFirst(14 + 20)), asked + request)
    }
  }

  func testRawTileAndNextRequest() throws {
    var session = try openSession()
    let output = try session.receive(
      update(2, 1, x: 1, y: 1, encoding: [0, 0, 0, 0], red + blue))
    XCTAssertTrue(output.updated)
    XCTAssertEqual(output.send, [3, 1, 0, 0, 0, 0, 0, 4, 0, 2])
    XCTAssertEqual(session.framebuffer[1, 1], r)
    XCTAssertEqual(session.framebuffer[2, 1], b)
    XCTAssertEqual(session.framebuffer[0, 0], 0xFF00_0000)
  }

  func testColorsUseTheFullRange() {
    XCTAssertEqual(Framebuffer.color(UInt16(0xFFFF)), 0xFFFF_FFFF)
    XCTAssertEqual(Framebuffer.color(UInt16(0x07E0)), 0xFF00_FF00)
    XCTAssertEqual(Framebuffer.color(UInt16(0)), 0xFF00_0000)
  }

  func testRunLengthKinds() throws {
    let mixed = [r, b, b, b, b, b, b, r]
    let raw = red + Array(repeating: blue, count: 6).joined() + red
    XCTAssertEqual(try pixels([0] + raw), mixed, "raw")
    XCTAssertEqual(try pixels([1] + red), Array(repeating: r, count: 8), "one color")
    XCTAssertEqual(
      try pixels([2] + red + blue + [0b0111_0000, 0b1110_0000]), mixed, "palette, padded rows")
    XCTAssertEqual(
      try pixels([2] + red + blue + [0b0111_1110]), mixed, "palette, rows run on")
    XCTAssertEqual(
      try pixels([3] + red + blue + red + [0b0001_0101, 0b0101_0110]), mixed, "2-bit palette")
    XCTAssertEqual(try pixels([128] + red + [0] + blue + [5] + red + [0]), mixed, "runs")
    XCTAssertEqual(
      try pixels([130] + red + blue + [0, 129, 5, 0]), mixed, "runs from a palette")
  }

  func testLongRun() throws {
    // 1 + 255 + 255 + 1 = 512
    XCTAssertEqual(
      try pixels([128] + red + [255, 255, 1], 32, 16), Array(repeating: r, count: 512))
  }

  func testCompressedTilesShareTheirHistory() throws {
    // With AMT's bare deflate, and with the zlib header that RFB asks for
    for windowBits in [-15, 15] as [Int32] {
      var stream = z_stream()
      XCTAssertEqual(
        deflateInit2_(
          &stream, 9, Z_DEFLATED, windowBits, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
          Int32(MemoryLayout<z_stream>.size)), Z_OK)
      defer { deflateEnd(&stream) }
      var session = try openSession(16, 8)
      let first = (0..<128).flatMap { [UInt8($0), UInt8($0 * 7 % 251)] }
      for (index, data) in [first, first.reversed(), first].enumerated() {
        var input = [0] + data
        var output = [UInt8](repeating: 0, count: 1024)
        // Level 0 stores the second tile, which the third may still refer to
        deflateParams(&stream, index == 1 ? 0 : 9, Z_DEFAULT_STRATEGY)
        var size = input.withUnsafeMutableBufferPointer { source in
          output.withUnsafeMutableBufferPointer { target in
            stream.next_in = source.baseAddress
            stream.avail_in = UInt32(source.count)
            stream.next_out = target.baseAddress
            stream.avail_out = UInt32(target.count)
            XCTAssertEqual(deflate(&stream, Z_SYNC_FLUSH), Z_OK)
            return target.count - Int(stream.avail_out)
          }
        }
        // Drop the empty block after a stored tile, which leaves the form AMT sends
        if index == 1, output[0] == 0, Int(output[1]) | Int(output[2]) << 8 == size - 10 {
          size -= 5
        }
        _ = try session.receive(
          update(
            16, 8, encoding: [0, 0, 0, 16],
            [0, 0, UInt8(size >> 8), UInt8(size & 255)] + output[..<size]))
        let expected = stride(from: 0, to: 256, by: 2).map {
          Framebuffer.color(UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8)
        }
        XCTAssertNil(session.damage)
        XCTAssertEqual(session.framebuffer.pixels, expected)
      }
    }
  }

  func testOneByteAtATime() throws {
    var session = ScreenSession()
    let bytes = greeting + serverInit(4, 2) + tile([128] + red + [0] + blue + [6])
    let updates = try bytes.map { try session.receive([$0]) }.filter(\.updated)
    XCTAssertEqual(updates.count, 1)
    XCTAssertEqual(session.framebuffer.pixels, [r, b, b, b, b, b, b, b])
  }

  func testNewSizeAsksForEverything() throws {
    var session = try openSession()
    let output = try session.receive(update(6, 3, encoding: [255, 255, 255, 33], []))
    XCTAssertEqual(session.framebuffer.width, 6)
    XCTAssertEqual(session.framebuffer.height, 3)
    XCTAssertEqual(output.send, [3, 0, 0, 0, 0, 0, 0, 6, 0, 3])
  }

  /// 4 × 2 pixels take 16 bytes in full colour, and 8 with fewer colours
  func testFewerColorsWhenTheScreenIsTooLarge() throws {
    let fewer: [UInt8] = [0, 0, 0, 0, 8, 8, 0, 1, 0, 7, 0, 7, 0, 3, 5, 2, 0, 0, 0, 0]
    var session = ScreenSession(pictureLimit: 15)
    let sent = try session.receive(greeting + serverInit(4, 2)).send
    XCTAssertEqual(Array(sent.suffix(30)), fewer + [3, 0, 0, 0, 0, 0, 0, 4, 0, 2])
    XCTAssertNil(session.tooLarge)

    let (red, blue): (UInt8, UInt8) = (0b111_000_00, 0b000_000_11)
    let mixed = [r, b, b, b, b, b, b, r]
    let runs: [UInt8] = [128, red, 0, blue, 5, red, 0]
    for data in [
      [0, red] + Array(repeating: blue, count: 6) + [red], [2, red, blue, 0b0111_1110], runs,
      [130, red, blue, 0, 129, 5, 0],
    ] {
      _ = try session.receive(tile(data))
      XCTAssertEqual(session.framebuffer.pixels, mixed)
    }
    _ = try session.receive(update(2, 1, encoding: [0, 0, 0, 0], [blue, red]))
    XCTAssertEqual(session.framebuffer.pixels, [b, r] + mixed.dropFirst(2))
    XCTAssertNil(session.damage)
  }

  func testColorsFollowTheSize() throws {
    var session = ScreenSession(pictureLimit: 16)
    _ = try session.receive(greeting + serverInit(4, 2))
    let size: [UInt8] = [255, 255, 255, 33]
    // Still full colour in the message that brings the new size
    let both: [UInt8] =
      [0, 0, 0, 2, 0, 0, 0, 0, 0, 5, 0, 2] + size + [0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0] + red
    XCTAssertEqual(
      try session.receive(both).send, PixelFormat.reduced.message + [3, 0, 0, 0, 0, 0, 0, 5, 0, 2])
    XCTAssertEqual(session.framebuffer[0, 0], r)
    XCTAssertEqual(
      try session.receive(update(6, 2, encoding: size, [])).send, [3, 0, 0, 0, 0, 0, 0, 6, 0, 2])
    XCTAssertEqual(
      try session.receive(update(4, 2, encoding: size, [])).send,
      PixelFormat.full.message + [3, 0, 0, 0, 0, 0, 0, 4, 0, 2])
    _ = try session.receive(tile([1] + blue))
    XCTAssertEqual(session.framebuffer.pixels, Array(repeating: b, count: 8))
  }

  func testTooLargeOnlyWithoutAPicture() throws {
    var session = ScreenSession(pictureLimit: 7)
    _ = try session.receive(greeting + serverInit(4, 2))
    XCTAssertEqual(session.tooLarge, .screenTooLarge(width: 4, height: 2))
    _ = try session.receive(tile([1, 255]))
    XCTAssertEqual(session.framebuffer.pixels, Array(repeating: 0xFFFF_FFFF, count: 8))
    XCTAssertNil(session.tooLarge, "AMT can, whatever its limit is said to be")
  }

  func testPictureLimits() {
    for version in ["16.1.42.1234", "18.0.5", "19.0"] {
      XCTAssertEqual(PictureLimit.of(version: version), PictureLimit.large, version)
    }
    for version in ["11.8.50", "15.0", "16.0.15", "17.0", "", nil] {
      XCTAssertEqual(PictureLimit.of(version: version), PictureLimit.small, version ?? "none")
    }
    // 4K in full colour, and then only with fewer
    XCTAssertLessThan(3840 * 2160 * 2, PictureLimit.large)
    XCTAssertLessThan(3840 * 2160, PictureLimit.small)
    XCTAssertLessThan(2560 * 1600 * 2, PictureLimit.small)
  }

  func testManyNewSizesAreRefused() throws {
    var session = try openSession()
    let size: [UInt8] = [0, 0, 0, 0, 16, 0, 16, 0, 0xFF, 0xFF, 0xFF, 0x21]
    let sizes: [UInt8] = [0, 0, 0, 200] + Array(repeating: size, count: 200).joined()
    XCTAssertThrowsError(try session.receive(sizes))
    session = try openSession()
    XCTAssertThrowsError(
      try session.receive([0, 0, 0, 1, 0, 0, 0, 0, 32, 0, 32, 0, 0xFF, 0xFF, 0xFF, 0x21]),
      "Too large")
  }

  func testEmptyUpdateAndOtherMessages() throws {
    var session = try openSession()
    XCTAssertFalse(session.hasDataChannel)
    let channel: [UInt8] = [3, 0, 0, 0, 0, 0, 0, 16] + Array("\0KvmDataChannel\0".utf8)
    XCTAssertFalse(try session.receive([2] + channel).updated)
    XCTAssertTrue(session.hasDataChannel)
    XCTAssertTrue(try session.receive([0, 0, 0, 0]).updated)
    XCTAssertTrue(try session.receive(tile([1] + red)).updated)
  }

  func testTileOverTheEdgeIsCut() throws {
    var session = try openSession()
    _ = try session.receive(
      update(2, 2, x: 3, y: 1, encoding: [0, 0, 0, 0], red + red + red + red))
    XCTAssertEqual(session.framebuffer[3, 1], r)
    XCTAssertEqual(session.framebuffer.pixels.count { $0 == r }, 1)
  }

  func testDamagedTileIsLeftOut() throws {
    let damaged = [
      tile([128] + red),  // Ends inside a run
      tile([130] + red + blue + [5]),  // Color 5 of 2
      tile([17] + red),  // Unused kind
      update(4, 2, encoding: [0, 0, 0, 16], [0, 0, 0, 3, 255, 255, 255]),  // Not deflate
    ]
    for bytes in damaged {
      var session = try openSession()
      XCTAssertTrue(try session.receive(bytes).updated)
      XCTAssertNotNil(session.damage)
      _ = try session.receive(tile([1] + red))
      XCTAssertEqual(session.framebuffer.pixels, Array(repeating: r, count: 8))
    }
  }

  func testLostPlaceIsAnError() throws {
    let lost = [
      update(65, 1, encoding: [0, 0, 0, 0], []),  // Too large
      update(1, 1, encoding: [0, 0, 0, 5], []),  // Unknown encoding
      update(1, 1, encoding: [0, 0, 0, 16], [255, 255, 255, 255]),  // Endless
      update(0, 0, encoding: [255, 255, 255, 33], []),  // No size
      [99],
    ]
    for bytes in lost {
      var session = try openSession()
      XCTAssertThrowsError(try session.receive(bytes)) {
        guard case AMTError.unreadable = $0 else { return XCTFail("\($0)") }
      }
    }
  }

  func testTurnsCompressionOn() throws {
    var session = ScreenSession(controlsCompression: true)
    let sent = try session.receive(greeting + serverInit(4, 2)).send
    let command: [UInt8] =
      [6, 0, 0, 0, 0, 0, 0, 13] + Array("\0KvmExtCmd\0".utf8) + [4, 1]
    XCTAssertEqual(Array(sent.suffix(10 + command.count).prefix(command.count)), command)
  }

  func testInputMessages() {
    XCTAssertEqual(ScreenSession.key(Key.function(10), down: true), [4, 1, 0, 0, 0, 0, 255, 199])
    XCTAssertEqual(ScreenSession.pointer(x: 300, y: 2, buttons: 4), [5, 4, 1, 44, 0, 2])
    XCTAssertEqual(ScreenSession.keepAlive.count, 24)
  }

  func testMacKeys() {
    XCTAssertEqual(Key.from(macKeyCode: 0, shift: false), 0x61)
    XCTAssertEqual(Key.from(macKeyCode: 0, shift: true), 0x41)
    XCTAssertEqual(Key.from(macKeyCode: 18, shift: true), 0x31)
    XCTAssertEqual(Key.from(macKeyCode: 53, shift: false), 0xFF1B)
    XCTAssertEqual(Key.from(macKeyCode: 109, shift: false), 0xFFC7)
    // The key beside the left Shift, which has another code on a Mac's European keyboard
    XCTAssertEqual(Key.from(macKeyCode: 10, shift: false), Key.european)
    XCTAssertEqual(Key.from(macKeyCode: 50, shift: true, isEuropean: true), Key.european)
    XCTAssertEqual(Key.from(macKeyCode: 10, shift: false, isEuropean: true), 0x60)
    XCTAssertEqual(Key.from(macKeyCode: 50, shift: false), 0x60)
    XCTAssertNil(Key.from(macKeyCode: 55, shift: false), "Command stays with the Mac")
  }
}
