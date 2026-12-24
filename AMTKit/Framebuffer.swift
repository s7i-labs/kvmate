/// The remote screen's pixels, as 0xFFRRGGBB
public struct Framebuffer: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public private(set) var pixels: [UInt32]

  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
    pixels = Array(repeating: 0xFF00_0000, count: width * height)
  }

  /// Nil unless there is one value for each pixel
  public init?(width: Int, height: Int, pixels: [UInt32]) {
    guard pixels.count == width * height else { return nil }
    self.width = width
    self.height = height
    self.pixels = pixels
  }

  public subscript(x: Int, y: Int) -> UInt32 { pixels[y * width + x] }

  /// Copies a tile in, leaving out what falls outside the screen
  mutating func draw(_ tile: [UInt32], x: Int, y: Int, width tileWidth: Int, height tileHeight: Int)
  {
    let columns = min(tileWidth, width - x)
    guard columns > 0 else { return }
    for row in 0..<max(0, min(tileHeight, height - y)) {
      let source = row * tileWidth
      let target = (y + row) * width + x
      pixels.replaceSubrange(
        target..<target + columns, with: tile[source..<source + columns])
    }
  }

  /// RGB565, spread over the full range so that white is white
  static func color(_ value: UInt16) -> UInt32 {
    let red = UInt32(value >> 11)
    let green = UInt32(value >> 5) & 63
    let blue = UInt32(value) & 31
    return 0xFF00_0000 | (red << 3 | red >> 2) << 16 | (green << 2 | green >> 4) << 8
      | (blue << 3 | blue >> 2)
  }
}
