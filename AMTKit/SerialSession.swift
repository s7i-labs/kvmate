/// The messages of an open Serial over LAN session.
///
/// Ported from amt-redir-ws-0.1.0.js in MeshCentral (see NOTICE).
struct SerialSession {
  /// AMT was told to expect at most 10,000 bytes at a time
  private static let largestMessage = 1000

  private var buffer: [UInt8] = []
  /// The sign-in used 1 and 2
  private var sequence: UInt32 = 3

  /// The text in what arrived. Part of a message waits for the rest.
  mutating func receive(_ bytes: [UInt8]) throws -> [UInt8] {
    buffer += bytes
    var text: [UInt8] = []
    var read = 0
    while read < buffer.count {
      var reader = ByteReader(buffer, from: read)
      do {
        let kind = try reader.u8()
        switch kind {
        case 0x29: try reader.skip(9)  // The state of the serial port's lines
        case 0x2A:
          try reader.skip(7)
          text += try reader.read(Int(try reader.u16le()))
        case 0x2B: try reader.skip(7)  // Keep-alive
        default: throw AMTError.unreadable("console message \(kind)")
        }
      } catch is ByteReader.NeedsMore {
        break
      }
      read = reader.position
    }
    buffer.removeFirst(read)
    return text
  }

  mutating func messages(for text: [UInt8]) -> [[UInt8]] {
    stride(from: 0, to: text.count, by: Self.largestMessage).map { start in
      let part = text[start..<min(start + Self.largestMessage, text.count)]
      var message = header(0x28)
      message.append(u16le: part.count)
      return message + part
    }
  }

  mutating func keepAlive() -> [UInt8] { header(0x2B) }

  private mutating func header(_ kind: UInt8) -> [UInt8] {
    var message: [UInt8] = [kind, 0, 0, 0]
    message.append(u32le: sequence)
    sequence &+= 1
    return message
  }
}
