import AMTKit
import AppKit

/// A computer that exists only inside the app, to try it without one. It never uses the network.
final class DemoComputer: Management, @unchecked Sendable {
  enum Showing { case nothing, console, setup }

  private let lock = NSLock()
  private var power = PowerState.on
  private var showing = Showing.console
  private var screens: [DemoScreen] = []

  var current: Showing { lock.withLock { power == .on ? showing : .nothing } }

  func attach(_ screen: DemoScreen) { lock.withLock { screens.append(screen) } }
  func detach(_ screen: DemoScreen) { lock.withLock { screens.removeAll { $0 === screen } } }

  func status() async throws -> AMTStatus {
    var status = AMTStatus()
    status.power = lock.withLock { power }
    status.version = "16.1.0"
    status.controlMode = .admin
    status.hostName = "demo"
    status.consentRequired = false
    status.redirectionPort = true
    status.remoteScreen = true
    status.screenInUse = lock.withLock { !screens.isEmpty }
    status.serialOverLAN = false
    status.storageRedirection = false
    status.canBootToSetup = true
    status.canShutDown = true
    status.canRestart = true
    status.activeDisplays = 1
    return status
  }

  func network() async throws -> NetworkLink {
    NetworkLink(isUp: true, bitsPerSecond: 1_000_000_000)
  }

  func perform(_ action: PowerAction) async throws {
    let open = lock.withLock {
      power = action == .forceOff || action == .shutDown ? .off : .on
      showing = action == .onIntoSetup || action == .restartIntoSetup ? .setup : .console
      return screens
    }
    for screen in open { screen.drop() }
  }

  func enableRemoteScreen() async throws {}
  func requestConsent() async throws -> Bool { false }
  func giveConsent(code: String) async throws -> Bool { true }
  func cancelConsent() async throws {}
}

/// A console that shows what is typed, or a setup page
final class DemoScreen: RemoteScreen, @unchecked Sendable {
  private static let width = 1024
  private static let height = 640

  private let computer: DemoComputer
  private let onEvent: @Sendable (ScreenConnection.Event) -> Void
  /// Everything below is used on it
  private let queue = DispatchQueue(label: "demo-screen")
  private var lines = [
    "Welcome to the demo. This computer isn't real.", "",
    "Type something, or try the Keys and Power menus.", "",
  ]
  private var typed = ""
  private var isOpen = false

  init(computer: DemoComputer, onEvent: @escaping @Sendable (ScreenConnection.Event) -> Void) {
    self.computer = computer
    self.onEvent = onEvent
  }

  func start() {
    queue.asyncAfter(deadline: .now() + 0.3) { [self] in
      guard computer.current != .nothing else {
        return onEvent(.closed(.connectionLost("The computer is off.")))
      }
      computer.attach(self)
      isOpen = true
      onEvent(.connected)
      draw()
    }
  }

  func stop() {
    queue.async { [self] in
      isOpen = false
      computer.detach(self)
    }
  }

  /// The computer turned off or restarted
  func drop() {
    queue.async { [self] in
      guard isOpen else { return }
      isOpen = false
      computer.detach(self)
      onEvent(.closed(.connectionLost("The computer closed it.")))
    }
  }

  func send(key: UInt32, down: Bool) {
    queue.async { [self] in
      guard isOpen, down, computer.current == .console else { return }
      switch key {
      case Key.enter:
        lines.append("demo> \(typed)")
        typed = ""
      case Key.backspace: _ = typed.popLast()
      case 0x20...0x7E: typed.unicodeScalars.append(Unicode.Scalar(UInt8(key)))
      case Key.shift, Key.rightShift: return
      default: lines.append("[key \(String(key, radix: 16))]")
      }
      draw()
    }
  }

  func press(_ keys: [UInt32]) { for key in keys { send(key: key, down: true) } }
  func type(_ keys: [UInt32]) { press(keys) }
  func movePointer(x: Int, y: Int, buttons: UInt8) {}

  private func draw() {
    let isSetup = computer.current == .setup
    let text =
      isSetup
      ? "BIOS Setup (demo)\n\n> Boot order\n  Security\n  Power\n\nUse the Power menu to restart."
      : (lines.suffix(24) + ["demo> \(typed)_"]).joined(separator: "\n")
    guard let picture = Self.picture(of: text, on: isSetup ? .systemIndigo : .black) else { return }
    onEvent(.frame(picture))
  }

  private static func picture(of text: String, on background: NSColor) -> Framebuffer? {
    var pixels = [UInt32](repeating: 0, count: width * height)
    let isDrawn = pixels.withUnsafeMutableBytes { bytes in
      guard
        let context = CGContext(
          data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)
      else { return false }
      let graphics = NSGraphicsContext(cgContext: context, flipped: false)
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      NSGraphicsContext.current = graphics
      background.setFill()
      let all = CGRect(x: 0, y: 0, width: width, height: height)
      all.fill()
      (text as NSString).draw(
        in: all.insetBy(dx: 24, dy: 24),
        withAttributes: [
          .font: NSFont.monospacedSystemFont(ofSize: 18, weight: .regular),
          .foregroundColor: NSColor.white,
        ])
      return true
    }
    return isDrawn ? Framebuffer(width: width, height: height, pixels: pixels) : nil
  }
}
