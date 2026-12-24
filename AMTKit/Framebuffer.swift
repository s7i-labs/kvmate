import Foundation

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

  /// Whether more changed than a blinking text cursor would
  public func differs(from other: Framebuffer) -> Bool {
    guard width == other.width, height == other.height else { return true }
    return pixels.withUnsafeBufferPointer { mine in
      other.pixels.withUnsafeBufferPointer { theirs in
        guard let mine = mine.baseAddress, let theirs = theirs.baseAddress else { return false }
        if mine == theirs { return false }
        var (top, left, right) = (Int?.none, width, 0)
        for y in 0..<height {
          let (a, b) = (mine + y * width, theirs + y * width)
          if memcmp(a, b, width * 4) == 0 { continue }
          top = top ?? y
          if y - top! >= 32 { return true }
          for x in 0..<width where a[x] != b[x] {
            left = min(left, x)
            right = max(right, x)
          }
          if right - left >= 16 { return true }
        }
        return false
      }
    }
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

  /// RGB332, spread over the full range
  static func color(_ value: UInt8) -> UInt32 {
    let red = UInt32(value >> 5)
    let green = UInt32(value >> 2) & 7
    let blue = UInt32(value) & 3
    return 0xFF00_0000 | (red << 5 | red << 2 | red >> 1) << 16
      | (green << 5 | green << 2 | green >> 1) << 8 | blue * 85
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
