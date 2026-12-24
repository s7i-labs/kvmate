import Foundation

/// The remote screen protocol: RFB 3.8 as AMT speaks it. No networking.
///
/// Ported from amt-desktop-0.0.2.js in MeshCentral (see NOTICE).
struct ScreenSession {
  struct Output {
    var send: [UInt8] = []
    /// The first screen size has arrived
    var ready = false
    /// A whole update has been drawn
    var updated = false
  }

  struct Counts {
    var plain = 0
    var compressed = 0
    /// Bytes received for the compressed ones, and what they became
    var received = 0
    var inflated = 0
  }

  private enum State {
    case version, securityTypes, securityResult, serverInit, message
    case tiles(left: Int)
  }

  private static let desktopSize = UInt32(bitPattern: -223)
  private static let dataChannel = Array("\0KvmDataChannel".utf8)
  private static let largestMessage = 1 << 20

  private(set) var framebuffer = Framebuffer(width: 1, height: 1)
  /// AMT accepts messages on its data channel, which keep an idle session open
  private(set) var hasDataChannel = false
  /// The first tile that couldn't be read, if there was one
  private(set) var damage: String?
  private let controlsCompression: Bool
  private let pictureLimit: Int
  private var format = PixelFormat.full
  /// Something was drawn since the screen got its size
  private var hasPicture = false
  /// How the tiles came, to see whether compression helps
  private(set) var counts = Counts()
  private var state = State.version
  private var buffer: [UInt8] = []
  private var resized = false
  /// Each one takes new memory, so nothing may ask for many at once
  private var newSizes = 0
  private let inflater = Inflater()

  /// - Parameter controlsCompression: AMT 16 and later can be asked to compress tiles
  /// - Parameter pictureLimit: the bytes that AMT can hold, which decides the colours
  init(controlsCompression: Bool = false, pictureLimit: Int = PictureLimit.small) {
    self.controlsCompression = controlsCompression
    self.pictureLimit = pictureLimit
  }

  /// Why AMT may have closed the session: it does so without a word. Nil once it has sent some of
  /// the picture, since then it can.
  var tooLarge: AMTError? {
    let (width, height) = (framebuffer.width, framebuffer.height)
    guard !hasPicture, width * height * format.bytes > pictureLimit else { return nil }
    return .screenTooLarge(width: width, height: height)
  }

  mutating func receive(_ bytes: [UInt8]) throws -> Output {
    buffer += bytes
    newSizes = 0
    var output = Output()
    var consumed = 0
    while consumed < buffer.count {
      var reader = ByteReader(buffer, from: consumed)
      do {
        try step(&reader, &output)
      } catch is ByteReader.NeedsMore {
        break
      }
      consumed = reader.position
    }
    buffer.removeFirst(consumed)
    return output
  }

  private mutating func step(_ reader: inout ByteReader, _ output: inout Output) throws {
    switch state {
    case .version:
      guard try reader.read(12).starts(with: Array("RFB ".utf8)) else {
        throw AMTError.unreadable("no RFB greeting")
      }
      output.send += Array("RFB 003.008\n".utf8)
      state = .securityTypes
    case .securityTypes:
      let types = try reader.read(Int(try reader.u8()))
      // None, since the redirection port has already checked the password
      guard types.contains(1) else { throw AMTError.redirectionRefused(0) }
      output.send.append(1)
      state = .securityResult
    case .securityResult:
      guard try reader.u32() == 0 else { throw AMTError.redirectionRefused(1) }
      output.send.append(1)  // Share the screen
      state = .serverInit
    case .serverInit:
      let width = try reader.u16()
      let height = try reader.u16()
      let announced = PixelFormat(announced: try reader.read(16))
      try reader.skip(try length(&reader))
      try resize(width, height)
      resized = false
      // AMT needs raw (0) in the list. 16 is its run-length encoding.
      output.send += [2, 0, 0, 4]
      for encoding in [16, 0, 1092, Self.desktopSize] { output.send.append(u32: encoding) }
      if controlsCompression { output.send += Self.compressionOn }
      output.send += chooseFormat(from: announced) + refresh(everything: true)
      output.ready = true
      state = .message
    case .message:
      try message(&reader, &output)
    case .tiles(let left):
      try tile(&reader)
      finishTile(left: left - 1, &output)
    }
  }

  private mutating func message(_ reader: inout ByteReader, _ output: inout Output) throws {
    let kind = try reader.u8()
    switch kind {
    case 0:  // FramebufferUpdate
      try reader.skip(1)
      finishTile(left: try reader.u16(), &output)
    case 1:  // SetColourMapEntries, unused with these colours
      try reader.skip(3)
      try reader.skip(6 * (try reader.u16()))
    case 2:  // Bell
      break
    case 3:  // ServerCutText, which carries AMT's data channel
      try reader.skip(3)
      let text = try reader.read(try length(&reader))
      if text.starts(with: Self.dataChannel) { hasDataChannel = true }
    default:
      throw AMTError.unreadable("screen message \(kind)")
    }
  }

  private mutating func finishTile(left: Int, _ output: inout Output) {
    if left > 0 {
      state = .tiles(left: left)
      return
    }
    output.updated = true
    // AMT only answers requests, so nothing in the old format is still on its way
    if resized { output.send += chooseFormat(from: format) }
    output.send += refresh(everything: resized)
    resized = false
    state = .message
  }

  private func length(_ reader: inout ByteReader) throws -> Int {
    let length = Int(try reader.u32())
    guard length <= Self.largestMessage else {
      throw AMTError.unreadable("a message of \(length) bytes")
    }
    return length
  }

  private mutating func resize(_ width: Int, _ height: Int) throws {
    newSizes += 1
    guard (1...8192).contains(width), (1...8192).contains(height), width * height <= 1 << 24,
      newSizes <= 4
    else {
      throw AMTError.unreadable("a screen of \(width)x\(height)")
    }
    framebuffer = Framebuffer(width: width, height: height)
    resized = true
    hasPicture = false
  }

  /// Takes the best colours that AMT can hold at this size. The message is only for a change,
  /// since some versions of AMT don't take it well when nothing changes.
  private mutating func chooseFormat(from current: PixelFormat?) -> [UInt8] {
    format =
      framebuffer.width * framebuffer.height * PixelFormat.full.bytes <= pictureLimit
      ? PixelFormat.full : .reduced
    return format == current ? [] : format.message
  }

  // MARK: Tiles

  private mutating func tile(_ reader: inout ByteReader) throws {
    let x = try reader.u16()
    let y = try reader.u16()
    let width = try reader.u16()
    let height = try reader.u16()
    let encoding = try reader.u32()
    if encoding == Self.desktopSize { return try resize(width, height) }
    let name = "\(width)x\(height) tile at \(x),\(y), encoding \(encoding)"
    guard (1...64).contains(width), (1...64).contains(height) else {
      throw AMTError.unreadable(name)
    }

    var pixels: [UInt32]
    switch encoding {
    case 0:
      try reader.require(width * height * format.bytes)
      pixels = try raw(&reader, count: width * height)
    case 16:
      let length = try length(&reader)
      try reader.require(length)
      let tile = try reader.read(length)
      do {
        pixels = try decode(tile, width: width, height: height)
      } catch {
        // The next tile's place is known, so one bad tile doesn't end the session
        let start = tile.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ")
        let reason = (error as? Damaged)?.reason ?? "\(error)"
        damage = damage ?? "\(name), \(length) bytes (\(start)): \(reason)"
        return
      }
    default:
      throw AMTError.unreadable(name)
    }
    hasPicture = true
    framebuffer.draw(pixels, x: x, y: y, width: width, height: height)
  }

  private struct Damaged: Error {
    let reason: String
  }

  private mutating func decode(_ tile: [UInt8], width: Int, height: Int) throws -> [UInt32] {
    var data = ByteReader(tile)
    // Usually one stored deflate block. Otherwise AMT has compressed the tile.
    if tile.count > 5, tile[0] == 0, Int(tile[1]) | Int(tile[2]) << 8 == tile.count - 5 {
      // Later compressed tiles may refer back to this one
      if tile[1] == ~tile[3], tile[2] == ~tile[4] { _ = try? inflater.inflate(tile) }
      try data.skip(5)
      counts.plain += 1
    } else {
      data = ByteReader(try inflater.inflate(tile))
      counts.compressed += 1
      counts.received += tile.count
      counts.inflated += data.remaining
    }
    return try runLength(&data, width: width, height: height)
  }

  private func raw(_ reader: inout ByteReader, count: Int) throws -> [UInt32] {
    var pixels: [UInt32] = []
    pixels.reserveCapacity(count)
    for _ in 0..<count { pixels.append(try format.read(&reader)) }
    return pixels
  }

  private func runLength(_ reader: inout ByteReader, width: Int, height: Int) throws
    -> [UInt32]
  {
    let count = width * height
    let kind = Int(try reader.u8())
    func palette(_ size: Int) throws -> [UInt32] { try raw(&reader, count: size) }
    func run() throws -> Int {
      var length = 1
      var more: UInt8
      repeat {
        more = try reader.u8()
        length += Int(more)
      } while more == 255
      return length
    }

    var pixels: [UInt32] = []
    pixels.reserveCapacity(count)
    switch kind {
    case 0:
      return try raw(&reader, count: count)
    case 1:
      return Array(repeating: try palette(1)[0], count: count)
    case 2...16:
      let colors = try palette(kind)
      let bits = kind == 2 ? 1 : kind <= 4 ? 2 : 4
      // RFB starts every row on a new byte. MeshCommander doesn't, so go by the size.
      let padded = reader.remaining >= (width * bits + 7) / 8 * height
      var byte: UInt8 = 0
      var bitsLeft = 0
      for index in 0..<count {
        if bitsLeft == 0 || (padded && index % width == 0) {
          byte = try reader.u8()
          bitsLeft = 8
        }
        bitsLeft -= bits
        let color = Int(byte >> UInt8(bitsLeft)) & (1 << bits - 1)
        guard color < colors.count else { throw Damaged(reason: "color \(color) of \(kind)") }
        pixels.append(colors[color])
      }
    case 128:
      while pixels.count < count {
        let color = try format.read(&reader)
        let length = min(try run(), count - pixels.count)
        pixels.append(contentsOf: repeatElement(color, count: length))
      }
    case 130...255:
      let colors = try palette(kind - 128)
      while pixels.count < count {
        let index = Int(try reader.u8())
        guard index & 127 < colors.count else {
          throw Damaged(reason: "color \(index & 127) of \(kind - 128)")
        }
        let length = index > 127 ? min(try run(), count - pixels.count) : 1
        pixels.append(contentsOf: repeatElement(colors[index & 127], count: length))
      }
    default:
      throw Damaged(reason: "kind \(kind)")
    }
    return pixels
  }

  // MARK: Messages to AMT

  private func refresh(everything: Bool) -> [UInt8] {
    var message: [UInt8] = [3, everything ? 0 : 1, 0, 0, 0, 0]
    message.append(u16: framebuffer.width)
    message.append(u16: framebuffer.height)
    return message
  }

  static func key(_ key: UInt32, down: Bool) -> [UInt8] {
    var message: [UInt8] = [4, down ? 1 : 0, 0, 0]
    message.append(u32: key)
    return message
  }

  static func pointer(x: Int, y: Int, buttons: UInt8) -> [UInt8] {
    var message: [UInt8] = [5, buttons]
    message.append(u16: x)
    message.append(u16: y)
    return message
  }

  static let compressionOn: [UInt8] =
    [6, 0, 0, 0, 0, 0, 0, 13] + Array("\0KvmExtCmd\0".utf8) + [4, 1]

  static let keepAlive: [UInt8] = [6, 0, 0, 0, 0, 0, 0, 16] + dataChannel + [0]
}
