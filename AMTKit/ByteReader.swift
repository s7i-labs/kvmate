/// Reads integers from received bytes. Throws instead of reading past the end.
struct ByteReader {
  struct NeedsMore: Error {}

  let bytes: [UInt8]
  private(set) var position: Int
  let end: Int

  init(_ bytes: [UInt8], from position: Int = 0, to end: Int? = nil) {
    self.bytes = bytes
    self.position = position
    self.end = end ?? bytes.count
  }

  var remaining: Int { end - position }

  func require(_ count: Int) throws {
    if count > remaining { throw NeedsMore() }
  }

  mutating func skip(_ count: Int) throws {
    try require(count)
    position += count
  }

  mutating func u8() throws -> UInt8 {
    try require(1)
    defer { position += 1 }
    return bytes[position]
  }

  /// Big-endian, as in RFB
  mutating func u16() throws -> Int { Int(try u8()) << 8 | Int(try u8()) }
  mutating func u32() throws -> UInt32 { UInt32(try u16()) << 16 | UInt32(try u16()) }

  /// Little-endian, as in AMT's own messages and its pixels
  mutating func u16le() throws -> UInt16 { UInt16(try u8()) | UInt16(try u8()) << 8 }
  mutating func u32le() throws -> UInt32 { UInt32(try u16le()) | UInt32(try u16le()) << 16 }

  mutating func read(_ count: Int) throws -> [UInt8] {
    try require(count)
    defer { position += count }
    return Array(bytes[position..<position + count])
  }

  /// Text with its length in one byte in front
  mutating func shortString() throws -> String {
    String(decoding: try read(Int(try u8())), as: UTF8.self)
  }
}

extension [UInt8] {
  mutating func append(u16 value: Int) {
    append(UInt8(truncatingIfNeeded: value >> 8))
    append(UInt8(truncatingIfNeeded: value))
  }

  mutating func append(u32 value: UInt32) {
    append(u16: Int(value >> 16))
    append(u16: Int(value & 0xFFFF))
  }

  mutating func append(u16le value: Int) {
    append(UInt8(truncatingIfNeeded: value))
    append(UInt8(truncatingIfNeeded: value >> 8))
  }

  mutating func append(u32le value: UInt32) {
    for shift in stride(from: UInt32(0), to: 32, by: 8) {
      append(UInt8(truncatingIfNeeded: value >> shift))
    }
  }

  mutating func append(shortString text: String) {
    append(UInt8(clamping: text.utf8.count))
    append(contentsOf: text.utf8.prefix(255))
  }
}
