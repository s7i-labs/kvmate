import AMTKit
import AppKit
import Foundation
import Observation

/// The remote screen: one connection at a time, opened again when it drops
@MainActor @Observable
final class ScreenModel {
  private(set) var phase = SessionPhase.idle
  /// The last picture stays while reconnecting
  private(set) var image: CGImage?
  private(set) var frame: Framebuffer?
  /// AMT may be asking which display to show
  var showsDisplayHint = false
  var isViewOnly = false { didSet { if isViewOnly { stopTyping() } } }
  /// What couldn't be read, when part of the picture is missing
  var damage: String?
  /// The last picture, kept in memory only, to show in the main window
  private(set) var seen: Seen?
  /// Nothing but black for a while, which often means that no display is connected
  var showsBlackHint = false
  /// Stands still so that its text can be selected. Nothing is sent meanwhile.
  var still: CGImage? { didSet { if still != nil { stopTyping() } } }

  struct Seen {
    let image: CGImage
    let date: Date
    let isBlack: Bool
  }

  /// Keys on their way, one after another
  struct Typing: Equatable {
    var done = 0
    let total: Int
    /// Short ones are over before anyone could stop them
    let isLong: Bool
  }

  private(set) var typing: Typing?
  private var typist: Task<Void, Never>?

  /// Text waiting for the person to agree that it's typed
  var textToType: String?
  /// The person's own key sequences are being edited
  var isEditingKeys = false
  /// A picture waiting for a place to be saved
  var pictureToSave: Picture?
  /// Where the screen is drawn
  @ObservationIgnored weak var view: NSView?

  typealias Connect = (@escaping @Sendable (ScreenConnection.Event) -> Void) -> any RemoteScreen
  /// Makes a new connection, also after one was lost
  private var connect: Connect?
  private var connection: (any RemoteScreen)?
  private var hasSeveralDisplays = false
  private var needsConsent = false
  /// After how long without use AMT closes the screen, in minutes. 0 is never.
  @ObservationIgnored var minutesUnused: () -> Int? = { nil }
  /// The last key or movement, or when the connection opened
  private var lastUse = ContinuousClock.now
  @ObservationIgnored var minute = Duration.seconds(60)
  private var attempt = 0
  /// Connections in a row that ended before a picture came
  private var pictureless = 0
  private static let mostPictureless = 8
  @ObservationIgnored var pause: (_ attempt: Int) -> Duration = { .seconds(min(1 + $0, 5)) }
  private var retry: Task<Void, Never>?
  /// Tells the events of the current connection from those of earlier ones
  private var generation = 0
  private var isBlack = false
  private var staysBlack: Task<Void, Never>?

  /// The person's own keys wait while others are being typed, so that they don't get mixed
  var acceptsInput: Bool { phase == .live && !isViewOnly && still == nil && typing == nil }

  /// - Parameter needsConsent: every session needs a new code from the computer
  func start(
    hasSeveralDisplays: Bool, needsConsent: Bool = false, connect: @escaping Connect
  ) {
    stop()
    self.needsConsent = needsConsent
    self.hasSeveralDisplays = hasSeveralDisplays
    self.connect = connect
    phase = .connecting
    open()
  }

  func stop() {
    remember()
    stopTyping()
    noticeBlack(false)
    still = nil
    retry?.cancel()
    connection?.stop()
    connection = nil
    connect = nil
    textToType = nil
    generation += 1
    attempt = 0
    pictureless = 0
    image = nil
    frame = nil
    showsDisplayHint = false
    damage = nil
    phase = .idle
  }

  /// Another computer answers at this address from now on
  func forget() { seen = nil }

  private func remember() {
    if let image { seen = Seen(image: image, date: .now, isBlack: isBlack) }
  }

  private func noticeBlack(_ new: Bool) {
    guard new != isBlack else { return }
    isBlack = new
    staysBlack?.cancel()
    showsBlackHint = false
    guard new else { return }
    staysBlack = Task {
      // Screens are black for a moment as a computer starts
      do { try await Task.sleep(for: .seconds(5)) } catch { return }
      showsBlackHint = true
    }
  }

  private func open() {
    guard let connect else { return }
    generation += 1
    let generation = generation
    let new = connect { [weak self] event in
      // The main queue keeps the events in order, which tasks don't promise
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          if let self, self.generation == generation { self.handle(event) }
        }
      }
    }
    connection = new
    new.start()
  }

  private func handle(_ event: ScreenConnection.Event) {
    switch event {
    case .connected:
      pictureless += 1
      phase = .live
      lastUse = .now
      showsDisplayHint = hasSeveralDisplays
    case .frame(let frame):
      (attempt, pictureless) = (0, 0)
      self.frame = frame
      image = frame.image
      noticeBlack(frame.isBlack)
      if seen.map({ $0.date.timeIntervalSinceNow < -1 }) ?? true { remember() }
    case .damaged(let what):
      damage = what
    case .closed(let error):
      let wasLive = phase == .live
      stopTyping()
      connection = nil
      showsDisplayHint = false
      noticeBlack(false)
      guard error.isWorthRetrying else {
        phase = .failed(error.localizedDescription)
        return
      }
      if wasLive, case .connectionLost = error, let minutes = minutesUnusedNow {
        phase = .closedUnused(minutes: minutes)
        return
      }
      guard pictureless < Self.mostPictureless else {
        phase = .failed(AMTError.noPicture.localizedDescription)
        return
      }
      if needsConsent {
        phase = .failed(SessionPhase.newCode)
        return
      }
      attempt += 1
      phase = .reconnecting(reason: error.localizedDescription, attempt: attempt)
      retry = Task {
        try? await Task.sleep(for: pause(attempt))
        if !Task.isCancelled { open() }
      }
    }
  }

  /// AMT closes an unused screen without saying why, but it does so on time. Opening it again
  /// each time would work around a limit that someone may have set on purpose.
  private var minutesUnusedNow: Int? {
    guard let minutes = minutesUnused(), minutes > 0 else { return nil }
    let unused = (.now - lastUse) / minute
    let limit = Double(minutes)
    return (limit - 0.25...limit + 1).contains(unused) ? minutes : nil
  }

  // MARK: Input

  func press(_ keys: UInt32...) {
    guard acceptsInput else { return }
    if keys == [Key.enter] { showsDisplayHint = false }
    lastUse = .now
    connection?.press(keys)
  }

  func send(key: UInt32, down: Bool) {
    guard phase == .live else { return }
    if key == Key.enter { showsDisplayHint = false }
    lastUse = .now
    connection?.send(key: key, down: down)
  }

  /// Leaves out what the keyboard can't type
  func type(_ text: String, as layout: KeyboardLayout) {
    type(text.compactMap(layout.strokes).flatMap(\.self))
  }

  /// Presses one after another. It ends early when stopped or when the connection closes, and
  /// doesn't go on after that: the rest could land anywhere.
  func type(_ strokes: [Stroke]) {
    guard acceptsInput, !strokes.isEmpty else { return }
    let length = strokes.reduce(.zero) { $0 + $1.pause }
    typing = Typing(total: strokes.count, isLong: length > .seconds(1))
    typist = Task {
      for stroke in strokes {
        lastUse = .now
        connection?.press(stroke.keys)
        try? await Task.sleep(for: stroke.pause)
        // Stopping can come just after the pause ran out, when the pause itself doesn't notice
        if Task.isCancelled { return }
        typing?.done += 1
      }
      typing = nil
    }
  }

  func stopTyping() {
    typist?.cancel()
    typist = nil
    typing = nil
  }

  func movePointer(x: Int, y: Int, buttons: UInt8) {
    guard phase == .live else { return }
    lastUse = .now
    connection?.movePointer(x: x, y: y, buttons: buttons)
  }
}

// MARK: Pictures and size

extension ScreenModel {
  var pngPicture: Data? { image?.png }

  func savePicture() { pictureToSave = pngPicture.map(Picture.init(data:)) }

  /// Makes the window fit the picture, one point for each remote pixel, or as near as this
  /// Mac's display allows
  func showActualSize() {
    guard let image, let view, let window = view.window, let display = window.screen,
      !window.styleMask.contains(.fullScreen)
    else { return }
    let around = CGSize(
      width: window.frame.width - view.bounds.width,
      height: window.frame.height - view.bounds.height)
    let room = display.visibleFrame
    let scale = min(
      1, (room.width - around.width) / CGFloat(image.width),
      (room.height - around.height) / CGFloat(image.height))
    var frame = window.frame
    let top = frame.maxY
    frame.size = CGSize(
      width: (CGFloat(image.width) * scale + around.width).rounded(),
      height: (CGFloat(image.height) * scale + around.height).rounded())
    frame.origin.x = max(room.minX, min(frame.minX, room.maxX - frame.width))
    frame.origin.y = max(room.minY, min(top, room.maxY) - frame.height)
    window.setFrame(frame, display: true, animate: true)
  }
}

extension CGImage {
  var png: Data? { NSBitmapImageRep(cgImage: self).representation(using: .png, properties: [:]) }
}

extension Framebuffer {
  /// Any text or pointer makes it false
  var isBlack: Bool { pixels.allSatisfy { $0 & 0x00F0_F0F0 == 0 } }

  var image: CGImage? {
    let data = pixels.withUnsafeBytes { Data($0) }
    guard let provider = CGDataProvider(data: data as CFData) else { return nil }
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
      shouldInterpolate: true, intent: .defaultIntent)
  }
}
