import AMTKit
import FakeAMT
import XCTest

/// The app's connections against real firmware. Needs `just computer --plain` in another window,
/// and only runs in `just computer-check`.
final class RealComputerTests: XCTestCase {
  /// What arrived so far
  private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: Framebuffer?
    private var text: [UInt8] = []
    private var closed = false
    func add(_ event: ScreenConnection.Event) {
      lock.withLock {
        if case .frame(let new) = event { frame = new }
        if case .closed = event { closed = true }
      }
    }
    func add(_ event: ConsoleConnection.Event) {
      if case .text(let bytes) = event { lock.withLock { text += bytes } }
    }
    var picture: Framebuffer? { lock.withLock { frame } }
    var words: String { String(decoding: lock.withLock { text }, as: UTF8.self) }
    var isClosed: Bool { lock.withLock { closed } }
    /// How many pixels aren't black
    var lit: Int { picture?.pixels.count { $0 & 0xFFFFFF != 0 } ?? 0 }
  }

  private let credentials = Credentials(username: FakeAMT.username, password: FakeAMT.password)

  override func setUp() async throws {
    try XCTSkipIf(ProcessInfo.processInfo.environment["REAL_COMPUTER"] == nil)
  }

  private func client() throws -> AMTClient {
    try AMTClient(host: "127.0.0.1", port: AMTClient.httpPort, credentials: credentials)
  }

  private func wait(_ what: String, for seconds: Int = 20, until isTrue: () async throws -> Bool)
    async throws
  {
    for _ in 0..<(seconds * 20) {
      if try await isTrue() { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTFail("Waited for: \(what)")
    throw CancellationError()
  }

  private func openScreen(_ pictureLimit: Int = PictureLimit.large) -> (ScreenConnection, Seen) {
    let seen = Seen()
    let screen = ScreenConnection(
      host: "127.0.0.1", credentials: credentials, pictureLimit: pictureLimit
    ) { seen.add($0) }
    screen.start()
    return (screen, seen)
  }

  private func keep(_ seen: Seen, _ name: String) {
    guard let image = seen.picture?.image, let png = image.png else { return }
    let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testPowerScreenKeyboardAndSerialPort() async throws {
    let client = try client()
    try await client.perform(.forceOff)
    try await wait("off") { try await client.status().power == .off }

    try await client.perform(.onIntoSetup)
    try await wait("on") { try await client.status().power == .on }
    let (screen, seen) = openScreen()
    defer { screen.stop() }
    try await wait("setup") { seen.lit > 20_000 }
    try await Task.sleep(for: .seconds(4))
    keep(seen, "setup")
    let before = try XCTUnwrap(seen.picture?.pixels)
    screen.press([0xFF54])  // Down
    try await wait("the menu to move") { seen.picture?.pixels != before }
    try await Task.sleep(for: .milliseconds(500))
    keep(seen, "setup-moved")
    let afterKey = try XCTUnwrap(seen.picture?.pixels)
    screen.movePointer(x: 400, y: 300, buttons: 0)
    try await Task.sleep(for: .milliseconds(500))
    print("The pointer changed the picture: \(seen.picture?.pixels != afterKey)")

    let (reduced, fewer) = openScreen(1_100_000)
    try await wait("8-bit colours") { fewer.lit > 20_000 }
    keep(fewer, "setup-fewer-colours")
    reduced.stop()

    let text = Seen()
    let console = ConsoleConnection(host: "127.0.0.1", credentials: credentials) { text.add($0) }
    console.start()
    defer { console.stop() }
    try await Task.sleep(for: .seconds(1))
    console.send([0x1B, 0x5B, 0x41])  // Up
    try await wait("text from the serial port") { !text.words.isEmpty }

    try await client.perform(.restart)
    try await client.perform(.forceRestart)
    try await wait("the screen to close") { seen.isClosed }
    let (next, after) = openScreen()
    defer { next.stop() }
    try await wait("the picture after a restart") { after.lit > 1000 }
    try await Task.sleep(for: .seconds(4))
    keep(after, "restarted")
  }

  func testSetupAsText() async throws {
    let client = try client()
    try await client.perform(.forceRestart)
    try await client.perform(.restartIntoTextSetup)
    try await Task.sleep(for: .seconds(1))
    let text = Seen()
    let console = ConsoleConnection(host: "127.0.0.1", credentials: credentials) { text.add($0) }
    console.start()
    defer { console.stop() }
    try await wait("setup as text") { text.words.contains("Boot Manager") }
  }

  /// From a disk image, which says something on the serial port once it runs
  func testStartsFromADiskImage() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let path = environment["REAL_IMAGE"], let words = environment["REAL_IMAGE_TEXT"] else {
      throw XCTSkip("Needs an image")
    }
    let client = try client()
    try await client.perform(.forceOff)
    try await wait("off") { try await client.status().power == .off }
    let (events, continuation) = AsyncStream.makeStream(of: DriveConnection.Event.self)
    let drive = DriveConnection(
      image: try DiskImage(contentsOf: URL(filePath: path)), host: "127.0.0.1",
      credentials: credentials
    ) { continuation.yield($0) }
    drive.start()
    defer { drive.stop() }
    var iterator = events.makeAsyncIterator()
    guard case .connected = await iterator.next() else { return XCTFail("No drive") }
    let text = Seen()
    let console = ConsoleConnection(host: "127.0.0.1", credentials: credentials) { text.add($0) }
    console.start()
    defer { console.stop() }
    try await client.perform(.onFrom(.image))
    try await Task.sleep(for: .seconds(1))
    // Turning on closed the console
    let second = ConsoleConnection(host: "127.0.0.1", credentials: credentials) { text.add($0) }
    second.start()
    defer { second.stop() }
    try await wait("the image to run", for: 40) { text.words.contains(words) }
    let (screen, seen) = openScreen()
    defer { screen.stop() }
    try await wait("a picture") { seen.lit > 100 }
    keep(seen, "from-image")
    if case .read(let bytes) = await iterator.next() { print("Read \(bytes) bytes") }
  }

  /// With OpenWrt on its disk: a login on the serial port, the same system on the screen, and
  /// turning itself off
  func testOpenWrt() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["REAL_COMPUTER"] == "openwrt")
    let client = try client()
    try await client.perform(.forceRestart)
    try await Task.sleep(for: .seconds(1))
    let text = Seen()
    let console = ConsoleConnection(host: "127.0.0.1", credentials: credentials) { text.add($0) }
    console.start()
    defer { console.stop() }
    let (screen, seen) = openScreen()
    defer { screen.stop() }
    defer {
      let log = XCTAttachment(string: text.words)
      log.name = "serial"
      log.lifetime = .keepAlways
      add(log)
    }
    try await wait("the system on the serial port", for: 40) {
      text.words.contains("press Enter to activate")
    }
    console.send([13])
    try await wait("a prompt") { text.words.contains("root@") }
    // The shell sets up the port just then, and input is lost meanwhile, as on real ones. The
    // network's messages are over by then too.
    try await Task.sleep(for: .seconds(4))
    console.send(Array("echo $((6*7))-$(uname -m)\r".utf8))
    try await wait("an answer") { text.words.contains("42-aarch64") }

    // A long paste arrives whole
    let words = (100..<150).map { "word\($0)" }.joined(separator: " ")
    console.send(Array("echo \(words) | wc -w -c\r".utf8))
    try await wait("all of the paste") {
      text.words.contains(/50 +400/)
    }

    // The keyboard goes to the screen's own login
    screen.press([Key.enter])
    try await Task.sleep(for: .seconds(2))
    for character in "uname -a; echo \"Typed_OK\" > /tmp/from-screen\n" {
      for stroke in try XCTUnwrap(KeyboardLayout.us.strokes(for: character)) {
        screen.press(stroke.keys)
        try await Task.sleep(for: stroke.pause)
      }
    }
    try await Task.sleep(for: .seconds(2))
    keep(seen, "openwrt")
    console.send(Array("cat /tmp/from-screen\r".utf8))
    try await wait("what was typed on the screen") { text.words.contains("Typed_OK") }

    // This image does nothing when the power button is pressed, so its own command turns it off
    console.send(Array("poweroff\r".utf8))
    try await wait("the computer to turn off", for: 30) {
      try await client.status().power == .off
    }
  }
}
