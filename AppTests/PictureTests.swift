import AppKit
import FakeAMT
import SwiftUI
import XCTest

private struct NoPasswords: PasswordStore {
  func password(host: String, username: String) -> String? { nil }
  func save(_ password: String, host: String, username: String) {}
  func remove(host: String, username: String) {}
}

/// Draws the windows in light and dark, connected to the fake. The pictures are attached to the
/// test's result, to look at: `just pictures` puts them in build/pictures.
@MainActor
final class PictureTests: XCTestCase {
  func testPictures() async throws {
    let amt = try FakeAMT(identity: try FakeIdentity.make())
    let suite = "PictureTests-\(UUID().uuidString)"
    let settings = UserDefaults(suiteName: suite)!
    defer {
      amt.stop()
      settings.removePersistentDomain(forName: suite)
    }
    let library = Library(
      settings: settings, passwords: NoPasswords(),
      ports: AMTPorts(
        management: 1, secureManagement: amt.httpPort, screen: 1, secureScreen: amt.redirectionPort)
    )
    let model = library.computers[0]
    model.host = "127.0.0.1"
    try await draw(
      SignInView(model: model, showDemo: {}).frame(width: 500, height: 420), "1-sign-in")
    model.password = "wrong"
    model.connect()
    try await wait { model.question != nil }
    let question = try XCTUnwrap(model.question)
    model.accept(question)
    try await wait { model.problem != nil }
    try await draw(SignInView(model: model).frame(width: 500, height: 420), "2-wrong-password")

    model.password = FakeAMT.password
    model.connect()
    try await wait { model.phase == .connected }
    try await draw(StatusView(model: model).frame(width: 500, height: 560), "3-status")
    // The window connects by itself when it appears
    try await draw(
      ScreenWindow(model: model, screen: model.screen).frame(width: 900, height: 520), "4-screen"
    ) { model.screen.phase == .live && model.screen.image != nil }
    model.disconnect()

    try await draw(TypeTextSheet(screen: model.screen, text: "ls -l\ncafé"), "5-type")
    try await draw(ConsentSheet(model: model) {}, "6-consent")
    try await draw(HelpView().frame(width: 560, height: 700), "7-help")
    let server = AssistantServer(
      tools: AssistantTools(library: library), settings: settings, passwords: NoPasswords(),
      port: 0)
    server.turnOn()
    try await draw(SettingsView(server: server), "9-settings")
    server.turnOff()
    library.showDemo()
    let demo = try XCTUnwrap(library[Computer.demoID])
    try await wait { demo.phase == .connected }
    try await draw(
      ScreenWindow(model: demo, screen: demo.screen).frame(width: 900, height: 560), "8-demo"
    ) { demo.screen.phase == .live && demo.screen.image != nil }
  }

  private func wait(until isTrue: () -> Bool) async throws {
    for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isTrue())
  }

  private func draw(_ view: some View, _ name: String, when isReady: () -> Bool = { true })
    async throws
  {
    for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: appearance)
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      try await wait(until: isReady)
      // One more turn for SwiftUI to show it
      try await Task.sleep(for: .milliseconds(200))
      host.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let picture = XCTAttachment(
        data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
        uniformTypeIdentifier: "public.png")
      picture.name = "\(name)-\(look).png"
      picture.lifetime = .keepAlways
      add(picture)
      // The remote screen's window disconnects when it closes, which must not hit the next one
      window.contentView = nil
      window.close()
      try await Task.sleep(for: .milliseconds(100))
    }
  }
}
