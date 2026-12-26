import Foundation

/// The computer's side of a drive that the app offers over the redirection port: sends it SCSI
/// commands as AMT does, and waits for the answers. Written apart from the app's own code, so that
/// a mistake there shows.
public final class FakeDrive: @unchecked Sendable {
  public struct Answer: Equatable, Sendable {
    public var data: [UInt8] = []
    /// 0x50 is good, and 0x51 a refusal
    public var status: UInt8 = 0
    /// Why it was refused
    public var sense: UInt8 = 0
  }

  public static let pieceSize = 4096

  private let send: ([UInt8]) -> Void
  private let changed = NSCondition()
  /// One command at a time
  private let turn = NSLock()
  private var sent: UInt32 = 0
  private var received: UInt32 = 0
  private var partial = Answer()
  private var answer: Answer?
  private var isClosed = false
  private var pingCount = 0
  private var resetCount = 0
  /// Data that came in a message larger than AMT takes, or out of order
  private var mistakes: [String] = []

  init(send: @escaping ([UInt8]) -> Void) { self.send = send }

  public var pings: Int { changed.withLock { pingCount } }
  public var resetsAnswered: Int { changed.withLock { resetCount } }
  public var problems: [String] { changed.withLock { mistakes } }

  func closed() {
    changed.withLock {
      isClosed = true
      changed.broadcast()
    }
  }

  // MARK: What the computer does

  /// Nil when the drive went away, or didn't answer
  public func command(_ command: [UInt8], floppy: Bool = false) -> Answer? {
    turn.withLock {
      changed.withLock {
        guard !isClosed else { return nil }
        partial = Answer()
        answer = nil
        let padded = command + [UInt8](repeating: 0, count: 12 - command.count)
        message(0x50, [0, 0, 0, 0, 0, 0, floppy ? 0 : 0x10, 0] + padded)
        let end = Date() + 20
        while answer == nil, !isClosed { if !changed.wait(until: end) { return nil } }
        return answer
      }
    }
  }

  /// In bytes
  public func size() -> Int? {
    guard let data = command([0x25])?.data, data.count == 8 else { return nil }
    let numbers = [0, 4].map { start in data[start..<start + 4].reduce(0) { $0 << 8 | Int($1) } }
    return (numbers[0] + 1) * numbers[1]
  }

  /// Any part, although a disc has blocks of 2048
  public func read(at offset: Int, count: Int) -> [UInt8]? {
    let first = offset / 2048
    let end = (offset + count + 2047) / 2048
    var all: [UInt8] = []
    for block in stride(from: first, to: end, by: 32) {
      let blocks = min(32, end - block)
      let place = [24, 16, 8, 0].map { UInt8(block >> $0 & 255) }
      guard let data = command([0x28, 0] + place + [0, 0, UInt8(blocks), 0])?.data,
        data.count == blocks * 2048
      else { return nil }
      all += data
    }
    let start = offset - first * 2048
    return Array(all[start..<start + count])
  }

  /// The computer restarted
  public func reset() { changed.withLock { message(0x46, [1]) } }

  // MARK: Messages

  private func message(_ kind: UInt8, _ body: [UInt8]) {
    let number = [0, 8, 16, 24].map { UInt8(sent >> $0 & 255) }
    sent += 1
    send([kind, 0, 0, 0] + number + body)
  }

  /// Handles one message and returns its size, or nil until all of it is here
  func receive(_ buffer: [UInt8]) -> Int? {
    guard buffer.count >= 8 else { return 0 }
    func pair(_ place: Int) -> Int { Int(buffer[place]) | Int(buffer[place + 1]) << 8 }
    var size = 8
    switch buffer[0] {
    case 0x40: size = 18
    case 0x44, 0x45, 0x47: break
    case 0x48: size = 13
    case 0x51: size = 31
    case 0x54:
      guard buffer.count >= 34 else { return 0 }
      size = 34 + pair(9)
    default: return nil
    }
    guard buffer.count >= size else { return 0 }
    changed.withLock {
      if pair(4) | pair(6) << 16 != received { mistakes.append("Message \(received) is missing") }
      received += 1
      switch buffer[0] {
      case 0x40:
        let piece = [UInt8(Self.pieceSize & 255), UInt8(Self.pieceSize >> 8)]
        message(
          0x41,
          [1, 0, 16, 1, 0, 0, 0, 0] + piece + piece + [0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 7, 7])
      case 0x44:
        pingCount += 1
        message(0x45, [])
      case 0x47: resetCount += 1
      case 0x48: message(0x49, [buffer[8], 1, 0, 0, 0])
      case 0x51:
        partial.status = buffer[27]
        partial.sense = buffer[28]
        finish()
      case 0x54:
        let data = buffer[34..<size]
        if data.count > Self.pieceSize { mistakes.append("A piece of \(data.count)") }
        partial.data += data
        if buffer[3] & 2 != 0 {
          partial.status = buffer[27]
          finish()
        }
      default: break
      }
    }
    return size
  }

  private func finish() {
    if answer != nil { mistakes.append("Two answers") }
    answer = partial
    changed.broadcast()
  }
}
