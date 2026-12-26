/// A CD drive that AMT connects to the computer, with an image on this Mac in it. AMT passes on
/// what the computer asks of the drive, which is SCSI. AMT calls this storage redirection: IDE-R,
/// and USB-R since version 11.
///
/// Ported from amt-ider-ws-0.0.1.js in MeshCommander. What differs from it follows OpenLAMT's
/// measurements of a real AMT 16: internal/ider in OpenLAMT, by Michael Mayer (see NOTICE).
struct DriveSession {
  /// AMT also shows a floppy drive, which stays empty here
  private enum Device: UInt8 {
    case floppy = 0xA0
    case disc = 0xB0
  }

  private struct Read {
    var offset: Int
    var left: Int
    let direct: Bool
  }

  private static let mostWaiting = 1 << 20

  private let image: DiskImage
  private var buffer: [UInt8] = []
  private var received: UInt32 = 0
  private var sent: UInt32 = 0
  /// The most data in one message. 0 until AMT has said.
  private var pieceSize = 0
  private var reading: Read?
  /// The computer has the drive from now on
  private(set) var isConnected = false
  /// How much of the image was sent, counting what was read again
  private(set) var bytesRead = 0

  init(image: DiskImage) { self.image = image }

  /// The first message
  mutating func start() -> [UInt8] {
    var body: [UInt8] = []
    // Times in milliseconds: to receive, to send, and between heartbeats
    for value in [30_000, 0, 20_000] { body.append(u16le: value) }
    body.append(u32le: 1)
    return message(0x40, body)
  }

  /// AMT takes the drive away after about a minute in which the computer didn't use it, unless it
  /// hears something
  mutating func keepAlive() -> [UInt8]? { pieceSize > 0 ? message(0x44) : nil }

  mutating func receive(_ bytes: [UInt8]) throws {
    buffer += bytes
    guard buffer.count < Self.mostWaiting else { throw AMTError.unreadable("too much at once") }
  }

  /// The next message to send, or nil until more arrives. A long read is many messages, so they
  /// are made one at a time.
  mutating func next() throws -> [UInt8]? {
    if reading != nil { return try piece() }
    while !buffer.isEmpty {
      var reader = ByteReader(buffer)
      let answer: [UInt8]?
      do { answer = try step(&reader) } catch is ByteReader.NeedsMore { return nil }
      buffer.removeFirst(reader.position)
      if let answer { return answer }
      if reading != nil { return try piece() }
    }
    return nil
  }

  // MARK: Messages

  private mutating func message(
    _ kind: UInt8, _ body: [UInt8] = [], isLast: Bool = false, direct: Bool = false
  ) -> [UInt8] {
    var message: [UInt8] = [kind, 0, 0, (isLast ? 2 : 0) | (direct ? 1 : 0)]
    message.append(u32le: sent)
    sent &+= 1
    return message + body
  }

  private mutating func step(_ reader: inout ByteReader) throws -> [UInt8]? {
    let kind = try reader.u8()
    try reader.skip(3)
    let number = try reader.u32le()
    let body: [UInt8]
    switch kind {
    case 0x41:
      let start = try reader.read(21)
      body = start + (try reader.read(Int(try reader.u8())))
    case 0x43, 0x44, 0x45, 0x4B: body = []
    case 0x46: body = try reader.read(1)
    case 0x49: body = try reader.read(5)
    case 0x4A: body = try reader.read(3)
    case 0x50: body = try reader.read(20)
    case 0x53:
      let start = try reader.read(6)
      try reader.skip(Int(start[1]) | Int(start[2]) << 8)
      body = start
    default: throw AMTError.unreadable("drive message \(kind)")
    }
    guard number == received else { throw AMTError.unreadable("drive messages out of order") }
    received &+= 1
    if pieceSize == 0, [0x46, 0x50, 0x53].contains(kind) {
      throw AMTError.unreadable("drive message \(kind) too early")
    }

    switch kind {
    case 0x41:  // The session is open
      let size = Int(body[8]) | Int(body[9]) << 8
      guard body[13] == 0, (1...8192).contains(size) else {
        throw AMTError.unreadable("drive settings")
      }
      pieceSize = size
      return connect()
    case 0x43: throw AMTError.connectionLost("AMT closed the drive.")
    case 0x44: return message(0x45)
    // The computer restarted, and AMT waits for this. No read is under way here.
    case 0x46: return message(0x47)
    case 0x49:
      if body[0] == 1, body[1] & 1 != 0 { return connect() }
      if body[0] == 3, !isConnected {
        guard body[1...] == [1, 0, 0, 0] else { throw AMTError.driveRefused(Int(body[1])) }
        isConnected = true
      }
      return nil
    case 0x50:
      return command(
        Array(body[8...]), to: body[6] & 0x10 != 0 ? .disc : .floppy, flags: body[6],
        direct: body[1] & 1 != 0)
    // Data to write, which was never asked for
    case 0x53: return refuse(.floppy, 7, 0x27)
    default: return nil
    }
  }

  /// Shows the drive to the computer now, rather than at its next start
  private mutating func connect() -> [UInt8] {
    var body: [UInt8] = [3]
    body.append(u32le: 0x19)
    return message(0x48, body)
  }

  private mutating func accept(_ device: Device) -> [UInt8] {
    message(
      0x51,
      [UInt8](repeating: 0, count: 12) + [0xC5, 0, 3, 0, 0, 0, device.rawValue, 0x50, 0, 0, 0],
      isLast: true)
  }

  private mutating func refuse(_ device: Device, _ sense: UInt8, _ reason: UInt8) -> [UInt8] {
    message(
      0x51,
      [UInt8](repeating: 0, count: 12)
        + [0x87, sense << 4, 3, 0, 0, 0, device.rawValue, 0x51, sense, reason, 0], isLast: true)
  }

  private mutating func data(
    _ data: [UInt8], from device: UInt8, direct: Bool, isLast: Bool = true
  ) -> [UInt8] {
    var body: [UInt8] = [0]
    body.append(u16le: data.count)
    body += [0, direct ? 0xB4 : 0xB5, 0, 2, 0]
    body.append(u16le: direct ? 0 : data.count)
    body += [device, 0x58]
    body +=
      isLast
      ? [0x85, 0, 3, 0, 0, 0, device, 0x50, 0, 0, 0, 0, 0, 0] : [UInt8](repeating: 0, count: 14)
    return message(0x54, body + data, isLast: isLast, direct: direct)
  }

  // MARK: The image

  private mutating func piece() throws -> [UInt8]? {
    guard var read = reading else { return nil }
    let count = min(read.left, pieceSize)
    let bytes = try image.read(at: read.offset, count: count)
    read.offset += count
    read.left -= count
    bytesRead += count
    reading = read.left > 0 ? read : nil
    return data(
      bytes, from: Device.disc.rawValue, direct: read.direct, isLast: read.left == 0)
  }

  private mutating func read(_ device: Device, _ block: UInt32, _ count: Int, direct: Bool)
    -> [UInt8]?
  {
    guard device == .disc, count > 0, Int(block) + count <= image.blocks else {
      return accept(device)
    }
    reading = Read(
      offset: Int(block) * DiskImage.blockSize, left: count * DiskImage.blockSize, direct: direct)
    return nil
  }

  // MARK: Commands

  /// Answers one SCSI command. Nil when a read was started.
  ///
  /// Refusing a command that wants data makes the computer reset the drive and ask again, over and
  /// over. So those get an answer, even where a real drive would refuse, such as with no disc.
  private mutating func command(
    _ command: [UInt8], to device: Device, flags: UInt8, direct: Bool
  ) -> [UInt8]? {
    func u16(_ place: Int) -> Int { Int(command[place]) << 8 | Int(command[place + 1]) }
    func u32(_ place: Int) -> UInt32 { UInt32(u16(place)) << 16 | UInt32(u16(place + 2)) }
    let id = device.rawValue
    let hasDisc = device == .disc
    /// The most that the computer has room for. 0 is no limit here.
    func fit(_ data: [UInt8]) -> [UInt8] { u16(7) > 0 ? Array(data.prefix(u16(7))) : data }

    switch command[0] {
    // Are you ready, write, start or stop, lock the door, and choose settings
    case 0x00, 0x0A, 0x1B, 0x1E, 0x55: return accept(device)
    case 0x08:
      let block = UInt32(command[1] & 0x1F) << 16 | UInt32(u16(2))
      return read(device, block, command[4] == 0 ? 256 : Int(command[4]), direct: direct)
    case 0x28: return read(device, u32(2), u16(7), direct: direct)
    case 0xA8: return read(device, u32(2), Int(u32(6)), direct: direct)
    case 0x1A:
      guard hasDisc, command[2] == 0x3F, command[3] == 0 else { return accept(device) }
      return data([0, 5, 0x80, 0], from: id, direct: direct)
    case 0x23:
      return data(
        hasDisc
          ? [0, 0, 0, 8, 0, 0, 0x0B, 0x40, 2, 0, 2, 0]
          : fit([0, 0, 0, 8, 0, 0, 0, 0, 3, 0, 2, 0]), from: id, direct: direct)
    case 0x25:  // How large is it?
      guard hasDisc else { return data([0, 0, 0, 0, 0, 0, 2, 0], from: id, direct: direct) }
      var size: [UInt8] = []
      size.append(u32: UInt32(image.blocks - 1))
      size.append(u32: UInt32(DiskImage.blockSize))
      return data(size, from: flags, direct: direct)
    case 0x2A, 0x2E: return refuse(device, 7, 0x27)  // Write protected
    case 0x43: return contents(command, device, direct: direct)
    case 0x46:
      return data(
        Self.features(from: u16(2), only: command[1] == 2, room: u16(7)), from: id, direct: direct)
    case 0x4A:
      guard command[1] == 1 || command[4] == 0x10 else { return accept(device) }
      return data([0, hasDisc ? 2 : 0, 0x80, 0], from: id, direct: direct)
    case 0x51 where hasDisc:
      // A finished disc with one session and one track
      return data(
        fit([0, 0x20, 0x0E, 1, 1, 1, 1] + [UInt8](repeating: 0, count: 27)), from: id,
        direct: direct)
    case 0x52 where hasDisc:
      var track: [UInt8] = [0, 0x22, 1, 1, 0, 4, 1] + [UInt8](repeating: 0, count: 17)
      track.append(u32: UInt32(image.blocks))
      track.append(u32: UInt32(image.blocks - 1))
      return data(fit(track + [0, 0, 0, 0]), from: id, direct: direct)
    case 0x5A:
      if u16(7) == 0 { return data([0, 0, 0, 0x3C, 0, 0, 0, 8], from: id, direct: direct) }
      guard let page = (hasDisc ? Self.discPages : Self.floppyPages)[command[2] & 0x3F] else {
        return refuse(device, 5, 0x20)
      }
      return data(page, from: id, direct: direct)
    case 0xAC: return data([0, 0, 0, 4, 2, 0, 0, 0], from: id, direct: direct)
    default: return refuse(device, 5, 0x20)  // Unknown
    }
  }

  /// The table of contents: one track of data
  private mutating func contents(_ command: [UInt8], _ device: Device, direct: Bool) -> [UInt8] {
    guard device == .disc else { return accept(device) }
    let format = command[2] & 7 == 0 ? command[9] >> 6 : command[2] & 7
    let inMinutes = command[1] & 2 != 0
    let table: [UInt8]
    switch format {
    case 0:
      table =
        [0, 0x12, 1, 1, 0, 0x14, 1, 0, 0, 0, inMinutes ? 2 : 0, 0, 0, 0x14, 0xAA, 0, 0, 0]
        + (inMinutes ? [0x34, 0x13] : [0, 0])
    case 1: table = [0, 0x0A, 1, 1, 0, 0x14, 1, 0, 0, 0, 0, 0]
    default: return refuse(device, 5, 0x24)
    }
    return data(table, from: device.rawValue, direct: direct)
  }

  /// What the drive can do
  private static func features(from first: Int, only: Bool, room: Int) -> [UInt8] {
    if room == 0 { return [0, 0, 0, 0x3C, 0, 0, 0, 8] }
    let all: [(Int, [UInt8])] = [
      (0, [0, 0, 3, 4, 0, 8, 1, 0]), (1, [0, 1, 3, 4, 0, 0, 0, 2]), (2, [0, 2, 3, 4, 0, 0, 0, 0]),
      (3, [0, 3, 3, 4, 0x29, 0, 0, 2]), (0x10, [0, 0x10, 1, 8, 0, 0, 8, 0, 0, 1, 0, 0]),
      (0x1E, [0, 0x1E, 3, 0]), (0x100, [1, 0, 3, 0]), (0x105, [1, 5, 3, 0]),
    ]
    let chosen = all.filter { $0.0 == first || !only && $0.0 > first }.flatMap(\.1)
    var result: [UInt8] = []
    result.append(u32: UInt32(4 + chosen.count))
    return Array((result + [0, 0, 0, 8] + chosen).prefix(room))
  }

  /// The drive's settings, by page
  private static let discPages: [UInt8: [UInt8]] = {
    func page(_ body: [UInt8]) -> [UInt8] {
      [0, UInt8(body.count + 6), 1, 0x80, 0, 0, 0, 0] + body
    }
    func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }
    let errors: [UInt8] = [1, 6, 0, 0xFF, 0, 0, 0, 0]
    return [
      0x01: page(errors), 0x1A: page([0x1A, 0x0A] + zeros(10)),
      0x1D: page([0x1D, 0x0A] + zeros(10)),
      0x2A: page([0x2A, 0x18, 0, 0, 0, 0, 0x20] + zeros(6) + [0x80] + zeros(12)),
      0x3F: page(errors + [0x2A, 0x18, 0, 0, 0, 0, 2] + zeros(6) + [0x80] + zeros(12)),
    ]
  }()

  private static let floppyPages: [UInt8: [UInt8]] = {
    let start: [UInt8] = [0x24, 0x80, 0, 0, 0, 0]
    let errors: [UInt8] = [1, 0x0A, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0]
    let shape: [UInt8] =
      [5, 0x1E, 4, 0xB0, 2, 0x12, 2, 0, 0, 0x50] + [UInt8](repeating: 0, count: 10)
      + [0x28, 0, 0, 0, 0, 0, 0, 0, 2, 0xD0, 0, 0]
    let removable: [UInt8] = [
      3, 0x16, 0, 0xA0, 0, 0, 0, 0, 0, 0x12, 2, 0, 0, 0, 0, 0, 0, 0, 0xA0, 0, 0, 0,
    ]
    let rest: [UInt8] =
      [8, 0x0A] + [UInt8](repeating: 0, count: 10) + [0x0B, 6, 0, 0, 0, 0x11, 0x24, 0x31]
    return [
      0x01: [0, 0x12] + start + errors, 0x05: [0, 0x26] + start + shape,
      0x3F: [0, 0x5C] + start + errors + removable + shape + rest,
    ]
  }()
}
