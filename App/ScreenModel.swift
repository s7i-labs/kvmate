import AMTKit
import AppKit
import Foundation
import Observation

/// The remote screen: one connection at a time, opened again when it drops
@MainActor @Observable
final class ScreenModel {
  enum Phase: Equatable {
    case idle
    case connecting
    case live
    case reconnecting(reason: String, attempt: Int)
    case failed(String)
  }

  private(set) var phase = Phase.idle
  /// The last picture stays while reconnecting
  private(set) var image: CGImage?
  private(set) var frame: Framebuffer?
  /// AMT may be asking which display to show
  var showsDisplayHint = false
  var isViewOnly = false
  /// What couldn't be read, when part of the picture is missing
  var damage: String?

  /// Text waiting for the person to agree that it's typed
  var textToType: String?
  /// A picture waiting for a place to be saved
  var pictureToSave: Picture?
  /// Where the screen is drawn
  @ObservationIgnored weak var view: NSView?

  typealias Connect = (@escaping @Sendable (ScreenConnection.Event) -> Void) -> any RemoteScreen
  /// Makes a new connection, also after one was lost
  private var connect: Connect?
  private var connection: (any RemoteScreen)?
  private var hasSeveralDisplays = false
  private var attempt = 0
  private var retry: Task<Void, Never>?
  /// Tells the events of the current connection from those of earlier ones
  private var generation = 0

  var acceptsInput: Bool { phase == .live && !isViewOnly }

  func start(hasSeveralDisplays: Bool, connect: @escaping Connect) {
    stop()
    self.hasSeveralDisplays = hasSeveralDisplays
    self.connect = connect
    phase = .connecting
    open()
  }

  func stop() {
    retry?.cancel()
    connection?.stop()
    connection = nil
    connect = nil
    textToType = nil
    generation += 1
    attempt = 0
    image = nil
    frame = nil
    showsDisplayHint = false
    damage = nil
    phase = .idle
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
      attempt = 0
      phase = .live
      showsDisplayHint = hasSeveralDisplays
    case .frame(let frame):
      self.frame = frame
      image = frame.image
    case .damaged(let what):
      damage = what
    case .closed(let error):
      connection = nil
      showsDisplayHint = false
      switch error {
      case .wrongPassword, .redirectionRefused, .invalidReply, .unreadable, .untrusted:
        // Trying again wouldn't help
        phase = .failed(error.localizedDescription)
      default:
        attempt += 1
        phase = .reconnecting(reason: error.localizedDescription, attempt: attempt)
        retry = Task {
          try? await Task.sleep(for: .seconds(min(1 + attempt, 5)))
          if !Task.isCancelled { open() }
        }
      }
    }
  }

  // MARK: Input

  func press(_ keys: UInt32...) {
    guard acceptsInput else { return }
    if keys == [Key.enter] { showsDisplayHint = false }
    connection?.press(keys)
  }

  func send(key: UInt32, down: Bool) {
    guard phase == .live else { return }
    if key == Key.enter { showsDisplayHint = false }
    connection?.send(key: key, down: down)
  }

  func type(_ text: String) {
    guard acceptsInput else { return }
    connection?.type(text.compactMap(Key.typing))
  }

  func movePointer(x: Int, y: Int, buttons: UInt8) {
    guard phase == .live else { return }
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
