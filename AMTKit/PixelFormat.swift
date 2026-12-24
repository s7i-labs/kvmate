/// How AMT sends colours
enum PixelFormat {
  /// 16 bits for each pixel, RGB565
  case full
  /// 8 bits for each pixel, RGB332, for screens that are too large for AMT otherwise
  case reduced

  var bytes: Int { self == .full ? 2 : 1 }

  func read(_ reader: inout ByteReader) throws -> UInt32 {
    self == .full ? Framebuffer.color(try reader.u16le()) : Framebuffer.color(try reader.u8())
  }

  /// The one that AMT announces as a session starts, or nil when it's neither
  init?(announced bytes: [UInt8]) {
    // The second byte is the depth, which viewers and servers count differently. The last three
    // are padding.
    func layout(_ bytes: [UInt8]) -> ArraySlice<UInt8> {
      bytes.prefix(1) + bytes.dropFirst(2).prefix(11)
    }
    let known = [Self.full, .reduced].first {
      layout(Array($0.message.dropFirst(4))) == layout(bytes)
    }
    guard let known else { return nil }
    self = known
  }

  /// SetPixelFormat
  var message: [UInt8] {
    switch self {
    case .full: [0, 0, 0, 0, 16, 16, 0, 1, 0, 31, 0, 63, 0, 31, 11, 5, 0, 0, 0, 0]
    case .reduced: [0, 0, 0, 0, 8, 8, 0, 1, 0, 7, 0, 7, 0, 3, 5, 2, 0, 0, 0, 0]
    }
  }
}

/// How large a picture AMT can hold, in bytes. Intel lists 8.8 million for AMT 11 and 12, 9.2 for
/// 15 and 16, and 35.4 for 16.1 and 18 (support article 000095086). It says pixels, but bytes is
/// what other viewers found, and it's the safe reading.
public enum PictureLimit {
  public static let small = 8_800_000
  public static let large = 35_389_440

  /// - Parameter version: such as 16.1.25.1932
  public static func of(version: String?) -> Int {
    let parts = (version ?? "").split(separator: ".").prefix(2).compactMap { Int($0) }
    guard let major = parts.first else { return small }
    let minor = parts.count > 1 ? parts[1] : 0
    return major >= 18 || (major == 16 && minor >= 1) ? large : small
  }
}
