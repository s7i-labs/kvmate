import FakeAMT
import XCTest

@testable import AMTKit

/// Damaged and random data for everything that reads from the network. Nothing may crash, hang
/// or take much memory, and errors are fine. The same seeds give the same data every time.
/// `just fuzz` goes on for longer.
final class FuzzTests: XCTestCase {
  /// SplitMix64
  struct Seeded: RandomNumberGenerator, Sendable {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(seed) }
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
      return z ^ z >> 31
    }
  }

  private static let environment = ProcessInfo.processInfo.environment
  private static let rounds = environment["FUZZ_ROUNDS"].flatMap { Int($0) } ?? 1

  /// Calls it with many seeds, and wants every call to be quick
  private func fuzz(_ count: Int, _ body: (inout Seeded) throws -> Void) {
    let clock = ContinuousClock()
    for seed in 0..<count * Self.rounds {
      var random = Seeded(seed)
      let time = clock.measure { try? body(&random) }
      if time > .seconds(2) { XCTFail("Seed \(seed) took \(time)") }
    }
  }

  /// Usually nearly right, since plain noise is refused at once
  private static func damaged(_ good: [UInt8], _ random: inout Seeded) -> [UInt8] {
    var bytes = good
    for _ in 0..<Int.random(in: 0...6, using: &random) where !bytes.isEmpty {
      let place = Int.random(in: 0..<bytes.count, using: &random)
      let end = min(bytes.count, place + Int.random(in: 1...16, using: &random))
      switch Int.random(in: 0..<6, using: &random) {
      case 0: bytes[place] ^= 1 << UInt8.random(in: 0..<8, using: &random)
      case 1: bytes[place] = [0, 1, 127, 128, 254, 255].randomElement(using: &random)!
      case 2: bytes[place] = UInt8.random(in: 0...255, using: &random)
      case 3: bytes.removeSubrange(place..<end)
      case 4: bytes.insert(contentsOf: bytes[place..<end], at: place)
      default: bytes.removeSubrange(place...)
      }
    }
    return bytes
  }

  /// In pieces, as from a network
  private func pieces(_ bytes: [UInt8], _ random: inout Seeded) -> [[UInt8]] {
    var pieces: [[UInt8]] = []
    var rest = bytes[...]
    while !rest.isEmpty {
      let size = Int.random(in: 1...400, using: &random)
      pieces.append(Array(rest.prefix(size)))
      rest = rest.dropFirst(size)
    }
    return pieces
  }

  private func noise(_ count: ClosedRange<Int>, _ random: inout Seeded) -> [UInt8] {
    (0..<Int.random(in: count, using: &random)).map { _ in
      UInt8.random(in: 0...255, using: &random)
    }
  }

  // MARK: The remote screen

  /// An update of a few tiles, with every kind of tile
  private func update(_ random: inout Seeded) -> [UInt8] {
    let count = UInt8.random(in: 1...4, using: &random)
    var message: [UInt8] = [0, 0, 0, count]
    for _ in 0..<count {
      let (width, height) = (
        Int.random(in: 1...64, using: &random), Int.random(in: 1...64, using: &random)
      )
      message.append(u16: Int.random(in: 0...70, using: &random))
      message.append(u16: Int.random(in: 0...70, using: &random))
      message.append(u16: width)
      message.append(u16: height)
      switch Int.random(in: 0..<8, using: &random) {
      case 0: message.append(u32: UInt32(bitPattern: -223))
      case 1:
        message.append(u32: 0)
        message += noise(width * height * 2...width * height * 2, &random)
      default:
        let kind = [0, 1, 2, 3, 5, 16, 128, 130, 140, 255].randomElement(using: &random)!
        let data = [UInt8(kind)] + noise(0...900, &random)
        message.append(u32: 16)
        // A stored block, or something that claims to be compressed
        let isStored = Int.random(in: 0..<4, using: &random) > 0
        message.append(u32: UInt32(data.count + (isStored ? 5 : 0)))
        if isStored {
          message.append(0)
          message.append(u16le: data.count)
          message.append(u16le: ~data.count)
        }
        message += data
      }
    }
    return message
  }

  func testScreen() {
    let start: [UInt8] =
      Array("RFB 004.000\n".utf8) + [1, 1, 0, 0, 0, 0, 0, 64, 0, 64]
      + [UInt8](repeating: 0, count: 16) + [0, 0, 0, 2, 0x41, 0x42]
    fuzz(1500) { random in
      // 64 × 64 fits this only with fewer colours, and smaller ones may fit in full
      var session = ScreenSession(
        controlsCompression: true,
        pictureLimit: Bool.random(using: &random) ? 6000 : PictureLimit.small)
      // Mostly past the start, where there is more to go wrong
      let isStartDamaged = Int.random(in: 0..<8, using: &random) == 0
      _ = try session.receive(isStartDamaged ? Self.damaged(start, &random) : start)
      for _ in 0..<4 {
        for piece in pieces(Self.damaged(update(&random), &random), &random) {
          _ = try session.receive(piece)
          let screen = session.framebuffer
          XCTAssertEqual(screen.pixels.count, screen.width * screen.height)
        }
      }
    }
  }

  func testCompressedData() {
    fuzz(3000) { random in
      let inflater = Inflater()
      for _ in 0..<4 {
        let output = try inflater.inflate(noise(0...300, &random))
        XCTAssertLessThan(output.count, 1 << 21)
      }
    }
  }

  // MARK: The start of a session, and the text console

  func testSignIn() {
    let good: [UInt8] =
      [0x11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 9, 9, 0x14, 0, 0, 0, 0, 2, 0, 0, 0, 3, 4]
      + [0x14, 1, 0, 0, 4, 13, 0, 0, 0, 1] + Array("r".utf8) + [5] + Array("nonce".utf8) + [4]
      + Array("auth".utf8) + [0x14, 0, 0, 0, 4, 0, 0, 0, 0, 0x41, 0, 0, 0, 0, 0, 0, 0]
    fuzz(3000) { random in
      let service: RedirectionHandshake.Service =
        [.screen, .serial, .drive].randomElement(using: &random)!
      var handshake = RedirectionHandshake(
        service, credentials: Credentials(username: "admin", password: "x"))
      for piece in pieces(Self.damaged(good, &random), &random) { _ = try handshake.receive(piece) }
    }
  }

  func testTextConsole() {
    let likely = Array("\u{1B}[];?0123456789ABCDHJKLMPSTXhlmr@\r\n\u{7}".utf8)
    fuzz(300) { random in
      var session = SerialSession()
      var terminal = Terminal()
      for _ in 0..<4 {
        let text = (0..<300).map { _ in
          Bool.random(using: &random)
            ? likely.randomElement(using: &random)! : UInt8.random(in: 0...255, using: &random)
        }
        var message: [UInt8] = [0x2A, 0, 0, 0, 1, 0, 0, 0]
        message.append(u16le: text.count)
        for piece in pieces(Self.damaged(message + text, &random), &random) {
          _ = terminal.receive(try session.receive(piece))
        }
        // Also when the session gave up
        _ = terminal.receive(text)
        XCTAssertEqual(terminal.screen.count, Terminal.rows)
        XCTAssertTrue(terminal.screen.allSatisfy { $0.count == Terminal.columns })
      }
    }
  }

  func testDrive() throws {
    let image = try DiskImage(contentsOf: try makeImage())
    let start: [UInt8] =
      [0x41, 0, 0, 0, 0, 0, 0, 0, 1, 0, 16, 1, 0, 0, 0, 0, 0, 0x10, 0, 0x10]
      + [UInt8](repeating: 0, count: 10) + [0x49, 0, 0, 0, 1, 0, 0, 0, 3, 1, 0, 0, 0]
    let codes: [UInt8] = [
      0x00, 0x08, 0x1A, 0x23, 0x25, 0x28, 0x43, 0x46, 0x4A, 0x51, 0x52, 0x5A, 0xA8, 0xAC,
    ]
    fuzz(5000) { random in
      var session = DriveSession(image: image)
      _ = session.start()
      var stream = start
      for number in 2..<UInt8(8) {
        stream += [0x50, 0, 0, 0, number, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0x10, 0]
        stream += [codes.randomElement(using: &random)!]
        // Small numbers, which are often inside the image
        stream += (0..<11).map { _ in
          Bool.random(using: &random) ? 0 : UInt8.random(in: 0...255, using: &random)
        }
      }
      let bytes = Bool.random(using: &random) ? stream : Self.damaged(stream, &random)
      for piece in pieces(bytes, &random) {
        try session.receive(piece)
        // At most one whole image for each command
        for count in 0... {
          guard let message = try session.next() else { break }
          XCTAssertLessThan(message.count, 8192 + 64)
          if count > 100_000 { return XCTFail("It never ends") }
        }
      }
    }
  }

  // MARK: Records and messages

  func testRecords() {
    fuzz(10_000) { random in
      let security = FakeAMT.securityRecord(1605, by: "admin", at: 1_797_100_000, from: "::1")
      _ = SecurityEvent(
        record: Self.damaged(security, &random), id: 0, clockIsBehind: .random(in: -9...9))
      _ = SecurityEvent(record: noise(0...60, &random), id: 0, clockIsBehind: 0)
      let event = FakeAMT.event(1_798_000_000, sensor: .random(in: 0...50, using: &random))
      _ = HardwareEvent(record: Self.damaged(event, &random), id: 0, clockIsBehind: 0)
      _ = HardwareEvent(record: noise(0...30, &random), id: 0, clockIsBehind: 0)
    }
  }

  func testHeadersAndRequests() {
    let header = "Digest realm=\"Digest:0\", nonce=\"n\",stale=\"false\",qop=\"auth\""
    let request =
      "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 12\r\n\r\n{\"id\": 12345}"
    fuzz(5000) { random in
      _ = DigestChallenge(
        header: String(decoding: Self.damaged(Array(header.utf8), &random), as: UTF8.self))
      let bytes = Data(Self.damaged(Array(request.utf8), &random))
      if case .request(_, let size) = HTTPRequest.parse(bytes) {
        XCTAssertLessThanOrEqual(size, bytes.count)
      }
    }
  }

  /// Everything the app reads from AMT, with replies that are nearly right
  func testReplies() async throws {
    let amt = try FakeAMT()
    defer { amt.stop() }
    let client = try AMTClient(
      host: "127.0.0.1", port: amt.httpPort,
      credentials: Credentials(username: FakeAMT.username, password: FakeAMT.password))
    let numbers = ["-1", "0", "9223372036854775807", "-9223372036854775808", "4294967296", "", "x"]
    for seed in 0..<60 * Self.rounds {
      let shared = LockedRandom(seed)
      amt.withState {
        $0.damage = { reply in
          shared.with { random in
            if Int.random(in: 0..<3, using: &random) > 0 { return reply }
            if Bool.random(using: &random) {
              return reply.replacing(/>\d+</) { match in
                Bool.random(using: &random)
                  ? String(match.0) : ">\(numbers.randomElement(using: &random)!)<"
              }
            }
            return String(
              decoding: Self.damaged(Array(reply.utf8), &random), as: UTF8.self)
          }
        }
      }
      let start = ContinuousClock.now
      _ = try? await client.status()
      _ = try? await client.network()
      _ = try? await client.hardware()
      _ = try? await client.events()
      _ = try? await client.securityLog()
      _ = try? await client.accounts()
      _ = try? await client.addressing()
      _ = try? await client.wifi()
      let time = ContinuousClock.now - start
      if time > .seconds(20) { XCTFail("Seed \(seed) took \(time)") }
    }
  }

  private final class LockedRandom: @unchecked Sendable {
    private let lock = NSLock()
    private var random: Seeded
    init(_ seed: Int) { random = Seeded(seed) }
    func with(_ body: (inout Seeded) -> String) -> String { lock.withLock { body(&random) } }
  }
}
