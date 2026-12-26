import XCTest

@testable import AMTKit

/// A disc of numbered blocks, on this Mac's disk for as long as a test runs
func makeImage(
  blocks: Int = 40, extra: Int = 0, starts: Bool = true, name: String = "test.iso"
) throws -> URL {
  var bytes = [UInt8](repeating: 0, count: blocks * 2048 + extra)
  for block in 0..<blocks { bytes[block * 2048] = UInt8(truncatingIfNeeded: block) }
  if extra > 0 { bytes[bytes.count - 1] = 0xEE }
  bytes.replaceSubrange(16 * 2048..<16 * 2048 + 6, with: [1] + Array("CD001".utf8))
  if starts {
    bytes.replaceSubrange(
      17 * 2048..<17 * 2048 + 30,
      with: [0] + Array("CD001".utf8) + [1] + Array("EL TORITO SPECIFICATION".utf8))
  }
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let url = folder.appending(path: name)
  try Data(bytes).write(to: url)
  return url
}

final class DriveSessionTests: XCTestCase {
  func testImages() throws {
    let whole = try DiskImage(contentsOf: try makeImage(name: "a.iso"))
    XCTAssertEqual(whole.name, "a.iso")
    XCTAssertTrue(whole.startsComputers)
    XCTAssertEqual(whole.blocks, 40)
    XCTAssertFalse(try DiskImage(contentsOf: try makeImage(starts: false)).startsComputers)

    // The last block isn't whole, and zeros fill it up
    let odd = try DiskImage(contentsOf: try makeImage(extra: 10))
    XCTAssertEqual(odd.blocks, 41)
    let last = try odd.read(at: 40 * 2048, count: 2048)
    XCTAssertEqual(last.count, 2048)
    XCTAssertEqual(last[9], 0xEE)
    XCTAssertEqual(last[10...].count { $0 != 0 }, 0)
  }

  func testOtherFilesAreRefused() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for size in [0, 100, 60_000] {
      let url = folder.appending(path: "\(size).iso")
      try Data(count: size).write(to: url)
      XCTAssertThrowsError(try DiskImage(contentsOf: url)) {
        XCTAssertEqual($0 as? DiskImage.Problem, .notADisc)
      }
    }
    XCTAssertThrowsError(try DiskImage(contentsOf: folder.appending(path: "missing.iso")))
    XCTAssertThrowsError(try DiskImage(contentsOf: folder))
  }

  /// Beyond 4 GB, where a number of 32 bits is too small. The file has a hole, so it takes no room.
  func testLargeImage() throws {
    let url = try makeImage()
    let file = try FileHandle(forWritingTo: url)
    let place = 5 << 30
    try file.seek(toOffset: UInt64(place))
    try file.write(contentsOf: Data([1, 2, 3]))
    try file.close()
    let image = try DiskImage(contentsOf: url)
    XCTAssertEqual(try image.read(at: place, count: 4), [1, 2, 3, 0])

    var session = try open(image)
    let block = place / 2048
    try session.receive(
      command(
        2, [0x28, 0] + [24, 16, 8, 0].map { UInt8(block >> $0 & 255) } + [0, 0, 1, 0, 0, 0]))
    XCTAssertEqual(Array(try XCTUnwrap(try session.next())[34..<38]), [1, 2, 3, 0])
  }

  private func message(_ kind: UInt8, _ number: UInt8, _ body: [UInt8] = []) -> [UInt8] {
    [kind, 0, 0, 0, number, 0, 0, 0] + body
  }

  private func command(_ number: UInt8, _ command: [UInt8]) -> [UInt8] {
    message(0x50, number, [0, 0, 0, 0, 0, 0, 0x10, 0] + command)
  }

  private let settings: [UInt8] =
    [1, 0, 16, 1, 0, 0, 0, 0, 0, 0x10, 0, 0x10] + [UInt8](repeating: 0, count: 10)

  private func open(_ image: DiskImage) throws -> DriveSession {
    var session = DriveSession(image: image)
    XCTAssertEqual(
      session.start(),
      [0x40, 0, 0, 0, 0, 0, 0, 0, 0x30, 0x75, 0, 0, 0x20, 0x4E, 1, 0, 0, 0])
    XCTAssertNil(session.keepAlive(), "AMT hasn't answered yet")
    try session.receive(message(0x41, 0, settings))
    XCTAssertEqual(try session.next(), [0x48, 0, 0, 0, 1, 0, 0, 0, 3, 0x19, 0, 0, 0])
    XCTAssertFalse(session.isConnected)
    try session.receive(message(0x49, 1, [3, 1, 0, 0, 0]))
    XCTAssertNil(try session.next())
    XCTAssertTrue(session.isConnected)
    return session
  }

  func testAReadComesInPieces() throws {
    var session = try open(try DiskImage(contentsOf: try makeImage()))
    // Five blocks, and in the middle AMT says that the computer restarted
    try session.receive(command(2, [0x28, 0, 0, 0, 0, 7, 0, 0, 5, 0, 0, 0]))
    let first = try XCTUnwrap(try session.next())
    try session.receive(message(0x46, 3, [1]))
    let second = try XCTUnwrap(try session.next())
    let third = try XCTUnwrap(try session.next())
    XCTAssertEqual([first, second, third].map(\.count), [4096 + 34, 4096 + 34, 2048 + 34])
    XCTAssertEqual([first, second, third].map { $0[3] }, [0, 0, 2], "Which one is the last")
    XCTAssertEqual([first[34], first[34 + 2048], second[34], third[34]], [7, 8, 9, 11])
    XCTAssertEqual(try session.next()?.first, 0x47, "The restart is confirmed after the read")
    XCTAssertEqual(session.bytesRead, 5 * 2048)
  }

  func testRefusesWhatIsWrong() throws {
    let image = try DiskImage(contentsOf: try makeImage())
    var refused = DriveSession(image: image)
    _ = refused.start()
    try refused.receive(message(0x41, 0, settings))
    _ = try refused.next()
    try refused.receive(message(0x49, 1, [3, 0, 0, 0, 0]))
    XCTAssertThrowsError(try refused.next()) { XCTAssertEqual($0 as? AMTError, .driveRefused(0)) }

    var early = DriveSession(image: image)
    try early.receive(command(0, [UInt8](repeating: 0, count: 12)))
    XCTAssertThrowsError(try early.next())

    var disordered = try open(image)
    try disordered.receive(message(0x44, 9))
    XCTAssertThrowsError(try disordered.next())

    var closed = try open(image)
    try closed.receive(message(0x43, 2))
    XCTAssertThrowsError(try closed.next())
  }
}
