import Foundation
import Network

/// One connection to the redirection port. Shows colour bars and a square that follows the
/// pointer.
final class FakeScreen: @unchecked Sendable {
  private enum Stage { case start, query, name, answer, open, version, security, share, running }

  private static let width = 1280
  private static let height = 720

  private let connection: NWConnection
  private let amt: FakeAMT
  private var stage = Stage.start
  private var buffer: [UInt8] = []
  private var nonce = "screen-nonce"
  private var square = (x: 0, y: 0)

  init(connection: NWConnection, amt: FakeAMT) {
    self.connection = connection
    self.amt = amt
  }

  func close() { connection.cancel() }

  func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, end, error in
      self.buffer += data ?? Data()
      while let size = self.step(), size > 0 { self.buffer.removeFirst(size) }
      if end || error != nil { self.close() } else { self.receive() }
    }
  }

  /// Handles one message and returns its size, or nil until all of it is here
  private func step() -> Int? {
    if buffer.isEmpty { return nil }
    switch stage {
    case .start:
      guard buffer.count >= 8 else { return nil }
      let isBusy = amt.withState { $0.screenIsBusy }
      send([0x11, isBusy ? 2 : 0, 0, 0] + [0, 0, 0, 0, 0, 0, 0, 0, 2, 9, 9])
      stage = .query
      return 8
    case .query:
      guard buffer.count >= 9 else { return nil }
      send([0x14, 0, 0, 0, 0, 2, 0, 0, 0, 3, 4])
      stage = .name
      return 9
    case .name, .answer:
      guard buffer.count >= 9 else { return nil }
      let size = 9 + Int(buffer[5]) + Int(buffer[6]) << 8
      guard buffer.count >= size else { return nil }
      if stage == .answer, isSignedIn(Array(buffer[9..<size])) {
        send([0x14, 0, 0, 0, 4, 0, 0, 0, 0])
        stage = .open
      } else {
        let data = [FakeAMT.realm, nonce, "auth"].flatMap {
          [UInt8($0.utf8.count)] + Array($0.utf8)
        }
        send([0x14, 1, 0, 0, 4, UInt8(data.count), 0, 0, 0] + data)
        stage = .answer
      }
      return size
    case .open:
      guard buffer.count >= 8 else { return nil }
      send([0x41, 0, 0, 0, 0, 0, 0, 0] + Array("RFB 004.000\n".utf8))
      stage = .version
      return 8
    case .version:
      guard buffer.count >= 12 else { return nil }
      send([1, 1])
      stage = .security
      return 12
    case .security:
      send([0, 0, 0, 0])
      stage = .share
      return 1
    case .share:
      send(
        be16(Self.width) + be16(Self.height) + [16, 16, 0, 1, 0, 31, 0, 63, 0, 31, 11, 5, 0]
          + [0, 0, 0] + [0, 0, 0, 4] + Array("fake".utf8))
      send([3, 0, 0, 0, 0, 0, 0, 16] + Array("\0KvmDataChannel\0".utf8))
      stage = .running
      return 1
    case .running:
      return message()
    }
  }

  private func message() -> Int? {
    let size: Int
    switch buffer.first {
    case 2:
      guard buffer.count >= 4 else { return nil }
      size = 4 + 4 * Int(buffer[3])
    case 3: size = 10
    case 4: size = 8
    case 5: size = 6
    case 6:
      guard buffer.count >= 8 else { return nil }
      size = 8 + Int(buffer[7])
    default:
      close()
      return nil
    }
    guard buffer.count >= size else { return nil }
    let message = Array(buffer[..<size])
    switch message[0] {
    case 3:
      if message[1] == 0 { return draw(bars(), size) }
      // A server only answers when something has changed. This one always has news.
      amt.queue.asyncAfter(deadline: .now() + 0.05) { _ = self.draw(self.pointerSquare(), 0) }
    case 4, 5:
      amt.withState { $0.input.append(message) }
      if message[0] == 5 {
        square = (Int(message[2]) << 8 + Int(message[3]), Int(message[4]) << 8 + Int(message[5]))
      }
    default: break
    }
    return size
  }

  private func draw(_ tiles: [[UInt8]], _ size: Int) -> Int {
    send([0, 0] + be16(tiles.count) + tiles.joined())
    return size
  }

  private func bars() -> [[UInt8]] {
    let colors = [0xFFFF, 0xFFE0, 0x07FF, 0x07E0, 0xF81F, 0xF800, 0x001F, 0x0000]
    return stride(from: 0, to: Self.height, by: 64).flatMap { y in
      stride(from: 0, to: Self.width, by: 64).map { x in
        solid(x, y, min(64, Self.height - y), color: colors[x * 8 / Self.width])
      }
    }
  }

  private func pointerSquare() -> [[UInt8]] {
    let x = min(square.x, Self.width - 64)
    let y = min(square.y, Self.height - 64)
    return [solid(x, y, 64, color: 0x8410)]
  }

  private func solid(_ x: Int, _ y: Int, _ height: Int, color: Int) -> [UInt8] {
    let data = [1, UInt8(color & 255), UInt8(color >> 8)]
    return be16(x) + be16(y) + be16(64) + be16(height) + [0, 0, 0, 16, 0, 0, 0, 8]
      + [0, 3, 0, 252, 255] + data
  }

  private func isSignedIn(_ data: [UInt8]) -> Bool {
    var fields: [String] = []
    var position = 0
    while position < data.count {
      let end = position + 1 + Int(data[position])
      guard end <= data.count else { return false }
      fields.append(String(decoding: data[position + 1..<end], as: UTF8.self))
      position = end
    }
    guard fields.count == 8 else { return false }
    return fields[0] == FakeAMT.username && fields[2] == nonce
      && fields[6]
        == FakeAMT.expectedResponse(
          username: fields[0], nonce: nonce, count: fields[5], cnonce: fields[4], uri: fields[3])
  }

  private func be16(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 255)] }

  private func send(_ bytes: [UInt8]) {
    connection.send(content: Data(bytes), completion: .idempotent)
  }
}
