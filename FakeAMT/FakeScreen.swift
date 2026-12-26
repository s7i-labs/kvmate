import Foundation
import Network

/// One connection to the redirection port. The remote screen shows colour bars and a square that
/// follows the pointer. The text console sends back what is typed.
final class FakeScreen: @unchecked Sendable {
  private enum Stage {
    case start, query, name, answer, open, version, security, share, running
    case consoleSettings, consoleStart, console
    case drive
  }

  private let connection: NWConnection
  private let amt: FakeAMT
  private var stage = Stage.start
  private var buffer: [UInt8] = []
  private var nonce = "screen-nonce"
  private var square = (x: 0, y: 0)
  private var isConsole = false
  private var isDrive = false
  private var drive: FakeDrive?
  private var size = (width: 0, height: 0)
  private var bytesPerPixel = 2
  /// A new size, so everything counts as changed, whatever the viewer asks for
  private var isNew = true
  private var tiler = Tiler()
  private var requests = 0
  private var uses = 0
  private var machine: (any Machine)? { amt.withState { $0.machine } }

  init(connection: NWConnection, amt: FakeAMT) {
    self.connection = connection
    self.amt = amt
  }

  func close() {
    drive?.closed()
    connection.cancel()
  }
  func reset() {
    drive?.closed()
    connection.forceCancel()
  }
  /// A drive stays when the computer restarts
  var staysOpen: Bool { drive != nil }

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
      isConsole = Array(buffer[4..<8]) == Array("SOL ".utf8)
      isDrive = Array(buffer[4..<8]) == Array("IDER".utf8)
      let isBusy = amt.withState {
        guard isDrive else { return $0.screenIsBusy }
        $0.driveIsBusy -= 1
        return $0.driveIsBusy >= 0
      }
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
        stage = isConsole ? .consoleSettings : isDrive ? .drive : .open
        if isDrive {
          let drive = FakeDrive { [weak self] in self?.send($0) }
          self.drive = drive
          amt.withState { $0.drive = drive }
        }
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
      size = currentSize
      send(
        be16(size.width) + be16(size.height) + [16, 16, 0, 1, 0, 31, 0, 63, 0, 31, 11, 5, 0]
          + [0, 0, 0] + [0, 0, 0, 4] + Array("fake".utf8))
      send([3, 0, 0, 0, 0, 0, 0, 16] + Array("\0KvmDataChannel\0".utf8))
      stage = .running
      noticeUse()
      return 1
    case .running:
      return message()
    case .consoleSettings:
      guard buffer.count >= 24 else { return nil }
      guard buffer[0] == 0x20 else { return fail() }
      send([0x21, 0, 0, 0] + [UInt8](repeating: 0, count: 19))
      stage = .consoleStart
      return 24
    case .consoleStart:
      guard buffer.count >= 14 else { return nil }
      guard buffer[0] == 0x27 else { return fail() }
      stage = .console
      send([0x29] + [UInt8](repeating: 0, count: 9))
      if machine == nil, !amt.withState({ $0.consoleIsSilent }) {
        sendText(Array("\u{1B}[32mfake\u{1B}[0m login: ".utf8))
      }
      return 14
    case .drive: return drive?.receive(buffer) ?? fail()
    case .console:
      guard buffer.count >= 8 else { return nil }
      if buffer[0] == 0x2B { return 8 }
      guard buffer[0] == 0x28 else { return fail() }
      guard buffer.count >= 10 else { return nil }
      let size = 10 + Int(buffer[8]) + Int(buffer[9]) << 8
      guard buffer.count >= size else { return nil }
      let text = Array(buffer[10..<size])
      amt.withState { $0.consoleInput += text }
      if let machine {
        machine.write(text)
      } else {
        sendText(text.flatMap { $0 == 13 ? [13, 10] : [$0] })
      }
      return size
    }
  }

  /// The computer's own text, when this is a console
  func show(_ text: [UInt8]) {
    guard stage == .console else { return }
    for start in stride(from: 0, to: text.count, by: 1000) {
      sendText(Array(text[start..<min(start + 1000, text.count)]))
    }
  }

  private var currentSize: (width: Int, height: Int) {
    guard let machine else { return amt.withState { $0.screenSize } }
    // The last size, or a usual one, while it's off
    return machine.picture.map { ($0.width, $0.height) }
      ?? (size.width > 0 ? size : (1280, 800))
  }

  /// Answers once something has changed, as AMT does
  private func answer(from machine: any Machine, everything: Bool) {
    let picture =
      machine.picture ?? MachinePicture(width: size.width, height: size.height)
    if (picture.width, picture.height) != size {
      size = (picture.width, picture.height)
      isNew = true
      return send(
        [0, 0, 0, 1, 0, 0, 0, 0] + be16(size.width) + be16(size.height) + [255, 255, 255, 33])
    }
    if size.width * size.height * bytesPerPixel > amt.withState({ $0.pictureLimit }) {
      return close()
    }
    let tiles = tiler.changes(
      to: picture, everything: everything || isNew, bytesPerPixel: bytesPerPixel)
    isNew = false
    if tiles.isEmpty {
      amt.queue.asyncAfter(deadline: .now() + 0.04) { [weak self, requests] in
        // A newer request has its own answer
        guard let self, requests == self.requests, connection.state == .ready else { return }
        answer(from: machine, everything: false)
      }
    } else {
      draw(tiles)
    }
  }

  private func fail() -> Int? {
    close()
    return nil
  }

  private func sendText(_ text: [UInt8]) {
    let length = [UInt8(text.count & 255), UInt8(text.count >> 8)]
    send([0x2A, 0, 0, 0, 0, 0, 0, 0] + length + text)
  }

  /// Only keys and the pointer count. A real AMT 16.1 closes the screen even when it gets the
  /// data channel's keep-alive messages.
  private func noticeUse() {
    let (minute, settings) = amt.withState {
      ($0.minute, $0.objects["IPS_KVMRedirectionSettingData"])
    }
    let minutes = settings?.first { $0.0 == "SessionTimeout" }.flatMap { Double($0.1) } ?? 0
    uses += 1
    guard minutes > 0 else { return }
    amt.queue.asyncAfter(deadline: .now() + minutes * minute) { [weak self, uses] in
      if let self, uses == self.uses { close() }
    }
  }

  private func message() -> Int? {
    let length: Int
    switch buffer.first {
    case 0: length = 20
    case 2:
      guard buffer.count >= 4 else { return nil }
      length = 4 + 4 * Int(buffer[3])
    case 3: length = 10
    case 4: length = 8
    case 5: length = 6
    case 6:
      guard buffer.count >= 8 else { return nil }
      length = 8 + Int(buffer[7])
    default:
      close()
      return nil
    }
    guard buffer.count >= length else { return nil }
    let message = Array(buffer[..<length])
    switch message[0] {
    case 0: bytesPerPixel = Int(message[4]) / 8
    case 3:
      if let machine {
        requests += 1
        answer(from: machine, everything: message[1] == 0)
        return length
      }
      let (limit, new) = amt.withState { ($0.pictureLimit, $0.screenSize) }
      if new != size {
        size = new
        isNew = true
        send([0, 0, 0, 1, 0, 0, 0, 0] + be16(new.width) + be16(new.height) + [255, 255, 255, 33])
        return length
      }
      if size.width * size.height * bytesPerPixel > limit { return fail() }
      if message[1] == 0 || isNew {
        isNew = false
        amt.withState { $0.pictures.append(bytesPerPixel) }
        draw(bars())
        return length
      }
      // A server only answers when something has changed. This one always has news.
      amt.queue.asyncAfter(deadline: .now() + 0.05) { self.draw(self.pointerSquare()) }
    case 4, 5:
      noticeUse()
      amt.withState { $0.input.append(message) }
      if message[0] == 5 {
        square = (Int(message[2]) << 8 + Int(message[3]), Int(message[4]) << 8 + Int(message[5]))
        machine?.movePointer(x: square.x, y: square.y, buttons: message[1])
      } else {
        machine?.send(key: message[4...].reduce(0) { $0 << 8 | UInt32($1) }, down: message[1] == 1)
      }
    default: break
    }
    return length
  }

  private func draw(_ tiles: [[UInt8]]) {
    send([0, 0] + be16(tiles.count) + tiles.joined())
  }

  private func bars() -> [[UInt8]] {
    let colors = [0xFFFF, 0xFFE0, 0x07FF, 0x07E0, 0xF81F, 0xF800, 0x001F, 0x0000]
    return stride(from: 0, to: size.height, by: 64).flatMap { y in
      stride(from: 0, to: size.width, by: 64).map { x in
        solid(x, y, min(64, size.height - y), color: colors[x * 8 / size.width])
      }
    }
  }

  private func pointerSquare() -> [[UInt8]] {
    let x = min(square.x, size.width - 64)
    let y = min(square.y, size.height - 64)
    return [solid(x, y, 64, color: 0x8410)]
  }

  private func solid(_ x: Int, _ y: Int, _ height: Int, color: Int) -> [UInt8] {
    let small = (color >> 13) << 5 | (color >> 8 & 7) << 2 | (color >> 3 & 3)
    let data =
      [1] + (bytesPerPixel == 2 ? [UInt8(color & 255), UInt8(color >> 8)] : [UInt8(small)])
    let count = UInt8(data.count)
    return be16(x) + be16(y) + be16(64) + be16(height) + [0, 0, 0, 16, 0, 0, 0, count + 5]
      + [0, count, 0, ~count, 255] + data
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
        == amt.expectedResponse(
          nonce: nonce, count: fields[5], cnonce: fields[4], uri: fields[3])
  }

  private func be16(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 255)] }

  private func send(_ bytes: [UInt8]) {
    connection.send(content: Data(bytes), completion: .idempotent)
  }
}
