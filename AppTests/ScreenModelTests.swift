import AMTKit
import XCTest

/// What happens when the remote screen closes, without a network
@MainActor
final class ScreenModelTests: XCTestCase {
  /// Says that it's connected, maybe shows a picture, and closes
  private final class Brief: RemoteScreen {
    let picture: Framebuffer?
    let onEvent: @Sendable (ScreenConnection.Event) -> Void
    init(_ picture: Framebuffer?, _ onEvent: @escaping @Sendable (ScreenConnection.Event) -> Void) {
      (self.picture, self.onEvent) = (picture, onEvent)
    }
    func start() {
      onEvent(.connected)
      if let picture { onEvent(.frame(picture)) }
      onEvent(.closed(.connectionLost("Closed")))
    }
    func stop() {}
    func send(key: UInt32, down: Bool) {}
    func press(_ keys: [UInt32]) {}
    func movePointer(x: Int, y: Int, buttons: UInt8) {}
  }

  private var opened = 0

  private func screen(_ picture: Framebuffer?, needsConsent: Bool = false) -> ScreenModel {
    let screen = ScreenModel()
    screen.pause = { _ in .milliseconds(1) }
    screen.start(hasSeveralDisplays: false, needsConsent: needsConsent) { [self] onEvent in
      opened += 1
      return Brief(picture, onEvent)
    }
    return screen
  }

  private func wait(until isTrue: () -> Bool) async throws {
    for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isTrue())
  }

  func testGivesUpWhenNoPictureEverComes() async throws {
    let screen = screen(nil)
    try await wait { screen.phase == .failed(AMTError.noPicture.localizedDescription) }
    XCTAssertEqual(opened, 8)
  }

  func testKeepsTryingAfterAPicture() async throws {
    let screen = screen(Framebuffer(width: 1, height: 1))
    try await wait { opened > 20 }
    screen.stop()
    XCTAssertEqual(screen.phase, .idle)
  }

  func testDoesNotReopenWithoutConsent() async throws {
    let screen = screen(Framebuffer(width: 1, height: 1), needsConsent: true)
    try await wait { screen.phase == .failed(SessionPhase.newCode) }
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(opened, 1)
  }

  // MARK: Typing

  /// Stays open, and remembers which keys it got
  private final class Keys: RemoteScreen, @unchecked Sendable {
    let onEvent: @Sendable (ScreenConnection.Event) -> Void
    @MainActor var pressed: [[UInt32]] = []
    init(_ onEvent: @escaping @Sendable (ScreenConnection.Event) -> Void) { self.onEvent = onEvent }
    func start() { onEvent(.connected) }
    func stop() {}
    func send(key: UInt32, down: Bool) {}
    func press(_ keys: [UInt32]) { MainActor.assumeIsolated { pressed.append(keys) } }
    func movePointer(x: Int, y: Int, buttons: UInt8) {}
  }

  private func typing() async throws -> (ScreenModel, Keys) {
    let screen = ScreenModel()
    var keys: Keys?
    screen.pause = { _ in .milliseconds(1) }
    screen.start(hasSeveralDisplays: false) { onEvent in
      let new = Keys(onEvent)
      keys = keys ?? new
      return new
    }
    try await wait { screen.phase == .live }
    screen.type(String(repeating: "a", count: 500), as: .us)
    XCTAssertEqual(screen.typing?.isLong, true)
    return (screen, try XCTUnwrap(keys))
  }

  func testStopsTyping() async throws {
    let (screen, keys) = try await typing()
    try await wait { keys.pressed.count > 3 }
    XCTAssertFalse(screen.acceptsInput, "The person's keys would get mixed in")
    screen.press(Key.enter)
    XCTAssertFalse(keys.pressed.contains([Key.enter]))
    screen.stopTyping()
    let count = keys.pressed.count
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(keys.pressed.count, count)
    XCTAssertTrue(screen.acceptsInput)
  }

  func testNoKeyFollowsAStop() async throws {
    let (screen, keys) = try await typing()
    try await wait { keys.pressed.count > 3 }
    // The pause runs out while the main thread is busy, so the next key is due when it's stopped
    usleep(100_000)
    let count = keys.pressed.count
    screen.stopTyping()
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(keys.pressed.count, count)
  }

  func testEscStopsTyping() async throws {
    let (screen, keys) = try await typing()
    let view = RemoteScreenView(screen: screen)
    func press(_ code: UInt16) throws {
      view.keyDown(
        with: try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
            keyCode: code)))
    }
    try press(0)
    XCTAssertNotNil(screen.typing, "Other keys do nothing")
    try press(53)
    XCTAssertNil(screen.typing)
    XCTAssertFalse(keys.pressed.contains([Key.escape]), "Esc isn't sent as well")
  }

  func testOtherThingsStopTypingToo() async throws {
    let (viewOnly, _) = try await typing()
    viewOnly.isViewOnly = true
    XCTAssertNil(viewOnly.typing)
    let (closed, keys) = try await typing()
    keys.onEvent(.closed(.connectionLost("Closed")))
    try await wait { closed.typing == nil }
    try await wait { closed.phase == .live }
    XCTAssertNil(closed.typing, "It doesn't go on after a new connection")
  }

  func testTypesOwnKeys() async throws {
    let screen = ScreenModel()
    var keys: Keys?
    screen.start(hasSeveralDisplays: false) { onEvent in
      let new = Keys(onEvent)
      keys = new
      return new
    }
    try await wait { screen.phase == .live }
    let sequence = KeySequence(steps: [
      .init(key: "f10", times: 3, pause: 0), .init(key: "z", control: true, pause: 0),
    ])
    XCTAssertEqual(sequence.title, "F10 × 3, Ctrl-Z")
    screen.type(sequence.strokes(.german))
    try await wait { screen.typing == nil }
    let f10 = [Key.function(10)]
    XCTAssertEqual(keys?.pressed, [f10, f10, f10, [Key.control, 0x79]])
  }

  func testKeepsOwnKeys() throws {
    let suite = "own-keys-\(UUID())"
    let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { settings.removePersistentDomain(forName: suite) }
    let keys = OwnKeys(settings: settings)
    keys.all = [KeySequence(name: "Setup")]
    XCTAssertEqual(OwnKeys(settings: settings).all, keys.all)
  }
}
