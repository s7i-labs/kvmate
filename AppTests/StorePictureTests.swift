import AMTKit
import AppKit
import FakeAMT
import SwiftUI
import XCTest

/// Photographs the app's real windows for the App Store and the website, with the owner's own server
/// in them: `metadata/real/screen.png` is its startup screen, taken from its video output, and the
/// status is what it reported on 23 December 2026. Its name stands where its address was. The
/// windows show up for a few seconds, so it only runs for `just store-pictures`.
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

  /// Shows one picture, and takes no input
  private final class Still: RemoteScreen, @unchecked Sendable {
    let frame: Framebuffer
    let onEvent: @Sendable (ScreenConnection.Event) -> Void
    init(_ frame: Framebuffer, _ onEvent: @escaping @Sendable (ScreenConnection.Event) -> Void) {
      (self.frame, self.onEvent) = (frame, onEvent)
    }
    func start() {
      onEvent(.connected)
      onEvent(.frame(frame))
    }
    func stop() {}
    func send(key: UInt32, down: Bool) {}
    func press(_ keys: [UInt32]) {}
    func type(_ keys: [UInt32]) {}
    func movePointer(x: Int, y: Int, buttons: UInt8) {}
  }

  func testStorePictures() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["STORE_PICTURES"] == "1")
    let real = try realScreen()
    let amt = try FakeAMT(identity: try FakeIdentity.make())
    amt.withState {
      $0.version = "16.1.42.2872"
      $0.objects["AMT_GeneralSettings"] = [("HostName", "")]
      $0.objects["IPS_ScreenSettingData"] = [("IsActive", "true")]
    }
    let suite = "StorePictureTests-\(UUID().uuidString)"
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
    try await connect(model, "Homelab", isOn: true, amt)
    // The owner has one. The others are examples, to show what a list of several looks like.
    for (name, isOn) in [("Media Server", true), ("Office PC", false), ("Workshop", true)] {
      library.add()
      try await connect(try XCTUnwrap(library.computers.last), name, isOn: isOn, amt)
    }
    amt.powerChanged(isOn: true)
    library.selection = model.id

    for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      model.host = "127.0.0.1"
      let screen = model.screen
      let console = try await photograph(
        ScreenWindow(model: model, screen: screen), CGSize(width: 1060, height: 648), appearance
      ) {
        try await self.wait { screen.phase == .live }
        screen.start(hasSeveralDisplays: false) { Still(real, $0) }
        model.host = "homelab"
        try await self.wait { screen.image?.width == real.width }
      }
      attach(console, "screen-\(look)")

      // After the screen, so that it has a picture of it
      let status = try await photograph(
        MainView(library: library), CGSize(width: 760, height: 440), appearance)
      attach(status, "status-\(look)")

      let server = AssistantServer(
        tools: AssistantTools(library: library), settings: settings, passwords: NoPasswords(),
        port: 0)
      let switches = try await photograph(
        SettingsView(server: server), CGSize(width: 500, height: 240), appearance)
      attach(switches, "settings-\(look)")

      guard look == "light" else { continue }
      try page("See and control the screen from your Mac", console, "1-screen")
      try page("Check the power, turn it on, or restart it", status, "2-status")
      try page("Let an AI assistant look, only if you want", switches, "3-assistants")
    }
  }

  private func connect(_ model: ComputerModel, _ name: String, isOn: Bool, _ amt: FakeAMT)
    async throws
  {
    amt.powerChanged(isOn: isOn)
    model.name = name
    model.host = "127.0.0.1"
    model.password = FakeAMT.password
    model.connect()
    try await wait { model.question != nil || model.phase == .connected }
    if let question = model.question { model.accept(question) }
    try await wait { model.phase == .connected && (model.status.power == .on) == isOn }
    model.host = name.lowercased().replacingOccurrences(of: " ", with: "-")
  }

  private func realScreen() throws -> Framebuffer {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "metadata/real/screen.png")
    let image = try XCTUnwrap(
      NSBitmapImageRep(data: Data(contentsOf: file))?.cgImage)
    var pixels = [UInt32](repeating: 0, count: image.width * image.height)
    pixels.withUnsafeMutableBytes { bytes in
      CGContext(
        data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue)?
        .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return try XCTUnwrap(
      Framebuffer(width: image.width, height: image.height, pixels: pixels.map { $0 | 0xFF00_0000 })
    )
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
      Text(caption).font(.system(size: 46, weight: .semibold))
        .foregroundStyle(Color(red: 0x1D / 255, green: 0x1D / 255, blue: 0x1F / 255))
      Image(decorative: window, scale: 2)
        .resizable().scaledToFit()
        .frame(maxWidth: min(1100, CGFloat(window.width) * 0.75), maxHeight: 700)
        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
    }
    .frame(width: 1440, height: 900)
    .background(Color(red: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255))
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
