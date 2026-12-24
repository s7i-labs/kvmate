import zlib

/// Raw deflate, with one history shared by every tile of a session
final class Inflater {
  private var stream = z_stream()
  private static let limit = 1 << 20
  private var isFirst = true

  init() {
    let size = Int32(MemoryLayout<z_stream>.size)
    precondition(inflateInit2_(&stream, -15, ZLIB_VERSION, size) == Z_OK)
  }

  deinit { inflateEnd(&stream) }

  func inflate(_ input: [UInt8]) throws -> [UInt8] {
    var input = input
    // RFB's streams start with a zlib header. AMT's may not.
    if isFirst, input.count > 2, input[0] == 0x78, (0x7800 + Int(input[1])) % 31 == 0 {
      input.removeFirst(2)
    }
    isFirst = false
    var output: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 16384)
    try input.withUnsafeMutableBufferPointer { source in
      stream.next_in = source.baseAddress
      stream.avail_in = UInt32(source.count)
      defer {
        stream.next_in = nil
        stream.avail_in = 0
      }
      var result = Z_OK
      repeat {
        let count = chunk.withUnsafeMutableBufferPointer { target in
          stream.next_out = target.baseAddress
          stream.avail_out = UInt32(target.count)
          result = zlib.inflate(&stream, Z_SYNC_FLUSH)
          return target.count - Int(stream.avail_out)
        }
        output += chunk[..<count]
        // Z_BUF_ERROR only says that there was nothing left to do
        guard [Z_OK, Z_STREAM_END, Z_BUF_ERROR].contains(result), output.count < Self.limit
        else { throw AMTError.unreadable("compressed data, zlib \(result)") }
      } while result == Z_OK && stream.avail_out == 0
    }
    return output
  }
}
