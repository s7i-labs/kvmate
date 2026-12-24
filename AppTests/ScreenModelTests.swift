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
    func type(_ keys: [UInt32]) {}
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
}
