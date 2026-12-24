import AMTKit
import AppKit
import SwiftUI
import XCTest

/// Photographs real windows with the demo in them, for the App Store and the website. The windows
/// show up for a few seconds, so it only runs for `just store-pictures`.
@MainActor
final class StorePictureTests: XCTestCase {
  /// Looks active without taking the keyboard from anyone
  private final class ShownWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    // What AppKit asks itself before it draws a window as active
    @objc(_hasActiveAppearance) func hasActiveLook() -> Bool { true }
    @objc(_hasKeyAppearance) func hasKeyLook() -> Bool { true }
    @objc(_hasMainAppearance) func hasMainLook() -> Bool { true }
    @objc(hasKeyAppearance) func hasOldKeyLook() -> Bool { true }
    @objc(hasMainAppearance) func hasOldMainLook() -> Bool { true }
  }

  private struct NoPasswords: PasswordStore {
    func password(host: String, username: String) -> String? { nil }
    func save(_ password: String, host: String, username: String) {}
    func remove(host: String, username: String) {}
  }

  func testStorePictures() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["STORE_PICTURES"] == "1")
    let suite = "StorePictureTests-\(UUID().uuidString)"
    let settings = UserDefaults(suiteName: suite)!
    defer { settings.removePersistentDomain(forName: suite) }
    let invented = [
      Computer(name: "Office Server", host: "server.example"),
      Computer(name: "Workshop PC", host: "workshop.example", doNotDisturb: true),
    ]
    settings.set(try JSONEncoder().encode(invented), forKey: "computers")
    let library = Library(settings: settings, passwords: NoPasswords())
    library.showDemo()
    let demo = try XCTUnwrap(library[Computer.demoID])
    try await wait { demo.phase == .connected && demo.status.power == .on }

    for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let status = try await photograph(
        MainView(library: library), CGSize(width: 760, height: 620), appearance)
      attach(status, "status-\(look)")

      let screen = demo.screen
      let console = try await photograph(
        ScreenWindow(model: demo, screen: screen), CGSize(width: 1024, height: 692), appearance
      ) {
        try await self.wait { screen.phase == .live && screen.image != nil }
      }
      attach(console, "screen-\(look)")

      await demo.perform(.restartIntoSetup)
      try await Task.sleep(for: .seconds(1))
      let setup = try await photograph(
        ScreenWindow(model: demo, screen: screen), CGSize(width: 1024, height: 692), appearance
      ) {
        try await self.wait { screen.phase == .live && screen.image != nil }
      }
      attach(setup, "setup-\(look)")
      await demo.perform(.forceRestart)
      try await Task.sleep(for: .seconds(1))

      let server = AssistantServer(
        tools: AssistantTools(library: library), settings: settings, passwords: NoPasswords(),
        port: 0)
      let switches = try await photograph(
        SettingsView(server: server), CGSize(width: 500, height: 240), appearance)
      attach(switches, "settings-\(look)")

      guard look == "light" else { continue }
      try page("See the screen, even before the system starts", console, "1-screen")
      try page("Change BIOS settings from your Mac", setup, "2-setup")
      try page("Check the power, turn it on, or restart it", status, "3-status")
      try page("Let an AI assistant look, only if you want", switches, "4-assistants")
    }
  }

  private func wait(until isTrue: () -> Bool) async throws {
    for _ in 0..<800 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isTrue())
  }

  private func photograph(
    _ view: some View, _ size: CGSize, _ appearance: NSAppearance.Name,
    ready: () async throws -> Void = {}
  ) async throws -> CGImage {
    let controller = NSHostingController(rootView: view)
    controller.sceneBridgingOptions = .all
    let window = ShownWindow(
      contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance)
    window.contentViewController = controller
    window.setContentSize(size)
    window.orderFrontRegardless()
    try await ready()
    try await Task.sleep(for: .seconds(1.5))
    defer { window.close() }
    // A process may photograph its own windows. The SDK hides this older call, which is the one
    // that needs no permission to see the rest of the screen.
    typealias Photograph =
      @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    let symbol = try XCTUnwrap(
      dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
    let take = unsafeBitCast(symbol, to: Photograph.self)
    // This window only (8), without its shadow (1), at full sharpness (8)
    return try XCTUnwrap(
      take(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue())
  }

  private func attach(_ image: CGImage, _ name: String) {
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    add(XCTAttachment(data: data, uniformTypeIdentifier: "public.png"), name + ".png")
  }

  /// 2880 × 1800, one of the sizes Apple takes for Macs
  private func page(_ caption: String, _ window: CGImage, _ name: String) throws {
    let view = VStack(spacing: 44) {
      Text(caption).font(.system(size: 46, weight: .semibold)).foregroundStyle(.white)
      Image(decorative: window, scale: 2)
        .resizable().scaledToFit()
        .frame(maxWidth: min(1100, CGFloat(window.width) * 0.75), maxHeight: 700)
        .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
    }
    .frame(width: 1440, height: 900)
    .background(Color(red: 0x16 / 255, green: 0x32 / 255, blue: 0x4F / 255))
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage)
    // JPEG, since Apple refuses see-through pictures
    let data = NSBitmapImageRep(cgImage: image)
      .representation(using: .jpeg, properties: [.compressionFactor: 0.92])!
    add(XCTAttachment(data: data, uniformTypeIdentifier: "public.jpeg"), name + ".jpg")
  }

  private func add(_ attachment: XCTAttachment, _ name: String) {
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
