import AMTKit
import AppKit
import FakeAMT
import SwiftUI
import XCTest

private struct NoPasswords: PasswordStore {
  func password(host: String, username: String) -> String? { nil }
  func save(_ password: String, host: String, username: String) {}
  func remove(host: String, username: String) {}
}

private final class NoConsole: RemoteConsole {
  func start() {}
  func stop() {}
  func send(_ bytes: [UInt8]) {}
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
      SignInView(model: model, showDemo: {}, find: {}).frame(width: 500, height: 420), "1-sign-in")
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
    try await draw(OverviewView(model: model).frame(width: 540, height: 460), "3-overview")
    try await draw(AMTView(model: model).frame(width: 540, height: 640), "3b-amt")
    try await drawWindow(library, "3c-window", width: 760)
    let image = try DiskImage(contentsOf: try makeImage(name: "rescue-system-13.2-amd64.iso"))
    await model.perform(.restartFrom(.image), from: image)
    try await wait { model.drive.phase == .inserted }
    try await draw(OverviewView(model: model).frame(width: 540, height: 460), "3e-disk-image")
    // Without the wait after a restart
    amt.disconnectScreens()
    try await draw(
      ScreenWindow(model: model, screen: model.screen).frame(width: 760, height: 480),
      "3f-screen-with-disk-image"
    ) { model.screen.phase == .live && model.screen.image != nil }
    model.drive.eject()
    model.tab = .logs
    model.log = .security
    await model.loadDetails()
    try await drawWindow(library, "3d-small-window", width: 700)
    try await draw(LogsView(model: model).frame(width: 600, height: 340), "17-security-log")
    model.log = .events
    await model.loadDetails()
    try await draw(LogsView(model: model).frame(width: 540, height: 340), "11-events")
    model.tab = .hardware
    await model.loadDetails()
    try await draw(HardwareView(model: model).frame(width: 540, height: 640), "10-hardware")
    for (danger, name) in zip(
      ComputerModel.Danger.allCases, ["accounts", "network", "wifi", "consent", "features"])
    {
      try await draw(DangerSheet(model: model, danger: danger), "18-danger-\(name)")
    }
    try await draw(
      PasswordForm(account: nil, isOwn: false, isShown: .constant(true)) { _, _, _ in }
        .frame(width: 500).environment(DangerousChanges()), "19-new-account")
    try await draw(
      FindView(
        library: library, addresses: { ["127.0.0.1"] },
        search: { _ in
          AsyncStream {
            for address in ["192.168.1.20", "127.0.0.1"] { $0.yield(address) }
            $0.finish()
          }
        }), "12-find")
    try await draw(
      FindView(
        library: library, addresses: { ["192.168.1.9"] },
        search: { _ in AsyncStream { $0.finish() } }),
      "13-find-nothing")
    // The windows connect by themselves when they appear
    try await draw(
      ConsoleWindow(model: model, console: model.console).frame(width: 700, height: 420),
      "14-console"
    ) { model.console.phase == .live && !model.console.isSilent }
    amt.withState { $0.consoleIsSilent = true }
    try await draw(
      ConsoleWindow(model: model, console: model.console).frame(width: 681, height: 396),
      "16-silent-console"
    ) { model.console.phase == .live }
    try await draw(
      ScreenWindow(model: model, screen: model.screen).frame(width: 900, height: 520), "4-screen"
    ) { model.screen.phase == .live && model.screen.image != nil }
    amt.withState { $0.minute = 0.5 }
    model.screen.minute = .seconds(0.5)
    model.openScreen()
    try await draw(
      ScreenWindow(model: model, screen: model.screen).environment(library)
        .frame(width: 900, height: 520), "24-closed-unused"
    ) { model.screen.phase == .closedUnused(minutes: 3) }
    model.tab = .overview
    try await drawWindow(library, "20-seen", width: 760)
    model.disconnect()
    try await drawWindow(library, "21-saved", width: 760)
    try await draw(
      ScreenWindow(model: model, screen: model.screen).environment(library)
        .frame(width: 900, height: 520), "22-not-connected")

    try await drawConsole(model)
    try await draw(TypeTextSheet(model: model, screen: model.screen, text: "ls -l\ncafé"), "5-type")
    settings.set(true, forKey: TypeTextSheet.hides)
    model.layout = .german
    try await draw(
      TypeTextSheet(model: model, screen: model.screen, text: "secret", settings: settings),
      "5-type-hidden")
    try await draw(OwnKeysSheet(keys: library.ownKeys), "26-no-own-keys")
    library.ownKeys.all = [
      KeySequence(name: "Open BIOS setup", steps: [.init(key: "f10", times: 20, pause: 0.5)]),
      KeySequence(steps: [.init(key: "f2", control: true, alt: true)]),
    ]
    try await draw(OwnKeysSheet(keys: library.ownKeys), "25-own-keys")
    try await draw(
      TypingBar(typing: .init(done: 340, total: 1000, isLong: true), stop: {}).padding(),
      "27-typing")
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
    demo.openScreen()
    try await wait { demo.screen.image != nil }
    try await draw(
      StillText(screen: demo.screen, picture: try XCTUnwrap(demo.screen.image))
        .frame(width: 900, height: 560), "23-select-text")
  }

  /// With its toolbar, to see that everything fits
  private func drawWindow(_ library: Library, _ name: String, width: CGFloat)
    async throws
  {
    let controller = NSHostingController(rootView: MainView(library: library))
    controller.sceneBridgingOptions = .all
    let window = NSWindow(contentViewController: controller)
    window.isReleasedWhenClosed = false
    window.styleMask.insert(.resizable)
    window.setContentSize(CGSize(width: width, height: 620))
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(500))
    let frame = try XCTUnwrap(window.contentView?.superview)
    let bitmap = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    frame.cacheDisplay(in: frame.bounds, to: bitmap)
    let picture = XCTAttachment(
      data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
      uniformTypeIdentifier: "public.png")
    picture.name = "\(name).png"
    picture.lifetime = .keepAlways
    add(picture)
    window.close()
  }

  private func drawConsole(_ model: ComputerModel) async throws {
    let colors = (0..<16).map { "\u{1B}[\($0 < 8 ? 30 + $0 : 82 + $0)mcolour \($0) " }
    let text =
      "\u{1B}[1;32madmin@server\u{1B}[0m:\u{1B}[1;34m~\u{1B}[0m$ systemctl status\r\n"
      + colors[..<8].joined() + "\r\n" + colors[8...].joined()
      + "\r\n\u{1B}[0;30;47m inverse bar \u{1B}[0m\r\n┌──────┐\r\n│ BIOS │\r\n└──────┘\r\n$ "
    let console = ConsoleModel()
    console.start { onEvent in
      onEvent(.connected)
      onEvent(.text(Array(text.utf8)))
      return NoConsole()
    }
    try await draw(
      ConsoleView(console: console, textSize: 13).frame(width: 680, height: 400), "15-colours"
    ) { console.phase == .live }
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
