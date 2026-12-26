import AMTKit
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Draws the remote screen, scaled to fit, and sends it the keyboard and the mouse
struct ScreenView: NSViewRepresentable {
  let screen: ScreenModel

  func makeNSView(context: Context) -> RemoteScreenView { RemoteScreenView(screen: screen) }

  func updateNSView(_ view: RemoteScreenView, context: Context) {
    view.show(screen.image)
    if !screen.acceptsInput { view.releaseEverything() }
  }
}

extension NSEvent {
  /// An ISO keyboard, which has a key between the left Shift and Z
  fileprivate var isFromEuropeanKeyboard: Bool {
    let kind = cgEvent?.getIntegerValueField(.keyboardEventKeyboardType) ?? 0
    return Int(KBGetLayoutType(Int16(truncatingIfNeeded: kind))) == kKeyboardISO
  }
}

final class RemoteScreenView: NSView, NSMenuItemValidation {
  private let screen: ScreenModel
  private var imageSize = CGSize.zero
  /// What was sent for each key that is down, so that letting go matches
  private var keysDown: [UInt16: UInt32] = [:]
  private var buttons: UInt8 = 0
  private var scrolled = 0.0

  init(screen: ScreenModel) {
    self.screen = screen
    super.init(frame: .zero)
    wantsLayer = true
    layer?.contentsGravity = .resizeAspect
    layer?.backgroundColor = .black
    screen.view = self
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel("Remote screen")
  }

  required init?(coder: NSCoder) { nil }

  func show(_ image: CGImage?) {
    imageSize = image.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.contents = image
    CATransaction.commit()
  }

  // MARK: Focus

  override var acceptsFirstResponder: Bool { true }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(self)
    guard let window else { return }
    window.makeFirstResponder(self)
    NotificationCenter.default.addObserver(
      self, selector: #selector(releaseEverything), name: NSWindow.didResignKeyNotification,
      object: window)
  }

  override func resignFirstResponder() -> Bool {
    releaseEverything()
    return super.resignFirstResponder()
  }

  /// Otherwise a key held while switching away would stay down on the server
  @objc func releaseEverything() {
    for key in keysDown.values { screen.send(key: key, down: false) }
    keysDown = [:]
    if buttons != 0 {
      buttons = 0
      sendPointer(at: lastPoint)
    }
  }

  // MARK: Keyboard

  override func keyDown(with event: NSEvent) {
    // Command stays with the Mac
    guard !event.modifierFlags.contains(.command) else { return super.keyDown(with: event) }
    if screen.typing != nil {
      if Key.from(macKeyCode: event.keyCode, shift: false) == Key.escape { screen.stopTyping() }
      return
    }
    guard screen.acceptsInput,
      let key = keysDown[event.keyCode]
        ?? Key.from(
          macKeyCode: event.keyCode, shift: event.modifierFlags.contains(.shift),
          isEuropean: event.isFromEuropeanKeyboard)
    else { return }
    keysDown[event.keyCode] = key
    screen.send(key: key, down: true)
  }

  override func keyUp(with event: NSEvent) {
    guard let key = keysDown.removeValue(forKey: event.keyCode) else { return }
    screen.send(key: key, down: false)
  }

  /// Keeps Control and function keys from being taken as menu shortcuts
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, window?.firstResponder === self, screen.acceptsInput,
      !event.modifierFlags.contains(.command)
    else { return super.performKeyEquivalent(with: event) }
    keyDown(with: event)
    return true
  }

  /// The left and right modifier keys, from IOLLEvent.h
  private static let modifiers: [UInt16: UInt] = [
    59: 0x1, 56: 0x2, 60: 0x4, 58: 0x20, 61: 0x40, 62: 0x2000,
  ]

  override func flagsChanged(with event: NSEvent) {
    guard screen.acceptsInput, let key = Key.from(macKeyCode: event.keyCode, shift: false) else {
      return
    }
    if key == Key.capsLock { return screen.press(key) }
    guard let mask = Self.modifiers[event.keyCode] else { return }
    if event.modifierFlags.rawValue & mask != 0 {
      keysDown[event.keyCode] = key
      screen.send(key: key, down: true)
    } else if keysDown.removeValue(forKey: event.keyCode) != nil {
      screen.send(key: key, down: false)
    }
  }

  // MARK: The Edit menu

  @objc func copy(_ sender: Any?) {
    guard let picture = screen.pngPicture else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setData(picture, forType: .png)
  }

  @objc func paste(_ sender: Any?) {
    screen.textToType = NSPasteboard.general.string(forType: .string)
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(copy(_:)): screen.image != nil
    case #selector(paste(_:)):
      screen.acceptsInput && NSPasteboard.general.availableType(from: [.string]) != nil
    default: true
    }
  }

  // MARK: Mouse

  private var lastPoint = CGPoint.zero

  private func sendPointer(at point: CGPoint, extra: UInt8 = 0) {
    guard imageSize.width > 0, bounds.width > 0, bounds.height > 0 else { return }
    lastPoint = point
    let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
    let left = (bounds.width - imageSize.width * scale) / 2
    let bottom = (bounds.height - imageSize.height * scale) / 2
    let x = (point.x - left) / scale
    let y = imageSize.height - (point.y - bottom) / scale
    screen.movePointer(
      x: Int(min(max(x, 0), imageSize.width - 1)), y: Int(min(max(y, 0), imageSize.height - 1)),
      buttons: buttons | extra)
  }

  private func pointer(_ event: NSEvent, down: UInt8 = 0, up: UInt8 = 0) {
    guard screen.acceptsInput else { return }
    buttons = (buttons | down) & ~up
    sendPointer(at: convert(event.locationInWindow, from: nil))
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
  }

  override func mouseMoved(with event: NSEvent) { pointer(event) }
  override func mouseDragged(with event: NSEvent) { pointer(event) }
  override func rightMouseDragged(with event: NSEvent) { pointer(event) }
  override func otherMouseDragged(with event: NSEvent) { pointer(event) }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    pointer(event, down: 1)
  }
  override func mouseUp(with event: NSEvent) { pointer(event, up: 1) }
  override func rightMouseDown(with event: NSEvent) { pointer(event, down: 4) }
  override func rightMouseUp(with event: NSEvent) { pointer(event, up: 4) }
  override func otherMouseDown(with event: NSEvent) { pointer(event, down: 2) }
  override func otherMouseUp(with event: NSEvent) { pointer(event, up: 2) }

  override func scrollWheel(with event: NSEvent) {
    guard screen.acceptsInput else { return }
    // A wheel turn is a button press in RFB. A trackpad sends many small steps.
    scrolled += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 20 : event.scrollingDeltaY
    let point = convert(event.locationInWindow, from: nil)
    while abs(scrolled) >= 1 {
      sendPointer(at: point, extra: scrolled > 0 ? 8 : 16)
      sendPointer(at: point)
      scrolled -= scrolled > 0 ? 1 : -1
    }
  }
}
