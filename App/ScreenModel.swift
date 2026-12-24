import AMTKit
import CoreGraphics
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
  /// AMT may be asking which display to show
  var showsDisplayHint = false
  var isViewOnly = false
  /// What couldn't be read, when part of the picture is missing
  var damage: String?

  private let ports: AMTPorts
  private var connection: ScreenConnection?
  private var host = ""
  private var credentials: Credentials?
  private var security = ConnectionSecurity.plain
  private var hasSeveralDisplays = false
  private var controlsCompression = false
  private var attempt = 0
  private var retry: Task<Void, Never>?
  /// Tells the events of the current connection from those of earlier ones
  private var generation = 0

  init(ports: AMTPorts = AMTPorts()) { self.ports = ports }

  var acceptsInput: Bool { phase == .live && !isViewOnly }

  func start(
    host: String, credentials: Credentials, security: ConnectionSecurity,
    hasSeveralDisplays: Bool, controlsCompression: Bool
  ) {
    stop()
    self.host = host
    self.credentials = credentials
    self.security = security
    self.hasSeveralDisplays = hasSeveralDisplays
    self.controlsCompression = controlsCompression
    phase = .connecting
    open()
  }

  func stop() {
    retry?.cancel()
    connection?.stop()
    connection = nil
    credentials = nil
    generation += 1
    attempt = 0
    image = nil
    showsDisplayHint = false
    damage = nil
    phase = .idle
  }

  private func open() {
    guard let credentials else { return }
    generation += 1
    let generation = generation
    let new = ScreenConnection(
      host: host, port: security.isEncrypted ? ports.secureScreen : ports.screen,
      credentials: credentials, security: security,
      controlsCompression: controlsCompression
    ) { [weak self] event in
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

  func movePointer(x: Int, y: Int, buttons: UInt8) {
    guard phase == .live else { return }
    connection?.movePointer(x: x, y: y, buttons: buttons)
  }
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
