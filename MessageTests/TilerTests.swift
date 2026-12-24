import XCTest

@testable import AMTKit
@testable import FakeAMT

/// The tiles that the pretend computer makes, read by the app
final class TilerTests: XCTestCase {
  func testTilesArriveAsDrawn() throws {
    var picture = MachinePicture(width: 150, height: 70)
    for index in picture.pixels.indices where index % 7 == 0 || index > 6000 {
      picture.pixels[index] = UInt16(truncatingIfNeeded: index * 2654)
    }
    for (format, limit) in [(PixelFormat.full, 100_000), (.reduced, 11_000)] {
      var session = ScreenSession(pictureLimit: limit)
      _ = try session.receive(
        Array("RFB 004.000\n".utf8) + [1, 1, 0, 0, 0, 0, 0, 150, 0, 70]
          + PixelFormat.full.message.dropFirst(4) + [0, 0, 0, 0])
      var tiler = Tiler()
      func draw(_ tiles: [[UInt8]]) throws {
        _ = try session.receive([0, 0, 0, UInt8(tiles.count)] + tiles.joined())
      }
      try draw(tiler.changes(to: picture, everything: true, bytesPerPixel: format.bytes))
      XCTAssertNil(session.damage)
      func expected() -> [UInt32] {
        picture.pixels.map {
          format == .full
            ? Framebuffer.color($0)
            : Framebuffer.color(UInt8(($0 >> 13) << 5 | ($0 >> 8 & 7) << 2 | ($0 >> 3 & 3)))
        }
      }
      XCTAssertEqual(session.framebuffer.pixels, expected())

      XCTAssertEqual(
        tiler.changes(to: picture, everything: false, bytesPerPixel: format.bytes), [])
      picture.pixels[149] = ~picture.pixels[149]
      let changed = tiler.changes(to: picture, everything: false, bytesPerPixel: format.bytes)
      XCTAssertEqual(changed.count, 1, "Only the tile that changed")
      try draw(changed)
      XCTAssertEqual(session.framebuffer.pixels, expected())
    }
  }
}
