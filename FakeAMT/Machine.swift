/// A computer behind the pretend AMT, in place of colour bars. AMT's part stays pretend.
public protocol Machine: AnyObject, Sendable {
  /// What its display shows, or nil while it's off or starting
  var picture: MachinePicture? { get }
  func send(key: UInt32, down: Bool)
  func movePointer(x: Int, y: Int, buttons: UInt8)
  /// To its serial port
  func write(_ bytes: [UInt8])
  func perform(_ change: MachinePower)
}

/// Pixels as AMT sends them, RGB565
public struct MachinePicture: Sendable {
  public var width: Int
  public var height: Int
  public var pixels: [UInt16]

  public init(width: Int, height: Int) {
    (self.width, self.height) = (width, height)
    pixels = [UInt16](repeating: 0, count: width * height)
  }
}

public enum MachinePower: Equatable, Sendable {
  public enum Start: Equatable, Sendable { case usual, setup, textSetup, network, image }
  case on(Start)
  case restart(Start)
  case off
  /// The system is asked to do it properly
  case shutDown, restartProperly
}

/// Turns pictures into the tiles that AMT sends
struct Tiler {
  static let size = 64
  private var sent: MachinePicture?

  /// What changed since the last call, at most 64 pixels square each
  mutating func changes(to new: MachinePicture, everything: Bool, bytesPerPixel: Int) -> [[UInt8]] {
    let old = everything || sent?.width != new.width || sent?.height != new.height ? nil : sent
    sent = new
    var tiles: [[UInt8]] = []
    for y in stride(from: 0, to: new.height, by: Self.size) {
      for x in stride(from: 0, to: new.width, by: Self.size) {
        let (width, height) = (min(Self.size, new.width - x), min(Self.size, new.height - y))
        let rows = (y..<y + height).map { $0 * new.width + x..<$0 * new.width + x + width }
        if let old, rows.allSatisfy({ old.pixels[$0] == new.pixels[$0] }) { continue }
        let pixels = rows.flatMap { new.pixels[$0] }
        tiles.append(
          Self.tile(x, y, width, height, Self.encoded(pixels, bytesPerPixel: bytesPerPixel)))
      }
    }
    return tiles
  }

  /// One colour, runs or plain pixels, whichever is smallest
  static func encoded(_ pixels: [UInt16], bytesPerPixel: Int) -> [UInt8] {
    func color(_ value: UInt16) -> [UInt8] {
      bytesPerPixel == 2
        ? [UInt8(value & 255), UInt8(value >> 8)]
        : [UInt8((value >> 13) << 5 | (value >> 8 & 7) << 2 | (value >> 3 & 3))]
    }
    guard let first = pixels.first else { return [] }
    if pixels.allSatisfy({ $0 == first }) { return [1] + color(first) }
    var runs: [UInt8] = [128]
    var index = 0
    while index < pixels.count, runs.count <= pixels.count * bytesPerPixel {
      let end = pixels[index...].firstIndex { $0 != pixels[index] } ?? pixels.count
      let more = end - index - 1
      runs += color(pixels[index])
      runs += [UInt8](repeating: 255, count: more / 255) + [UInt8(more % 255)]
      index = end
    }
    let plain = 1 + pixels.count * bytesPerPixel
    return index == pixels.count && runs.count < plain ? runs : [0] + pixels.flatMap(color)
  }

  /// The run-length encoding, in a stored deflate block
  static func tile(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ data: [UInt8]) -> [UInt8] {
    func pair(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 255)] }
    let (low, high) = (UInt8(data.count & 255), UInt8(data.count >> 8))
    return pair(x) + pair(y) + pair(width) + pair(height) + [0, 0, 0, 16]
      + pair(0) + pair(data.count + 5) + [0, low, high, ~low, ~high] + data
  }
}
