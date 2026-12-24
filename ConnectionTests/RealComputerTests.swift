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
}
