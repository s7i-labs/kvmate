import AMTKit
import Foundation
import Observation

/// A disk image on this Mac that a computer uses as its CD drive
@MainActor @Observable
final class DriveModel {
  enum Phase { case empty, inserting, inserted }

  private(set) var phase = Phase.empty
  private(set) var name = ""
  private(set) var bytesRead = 0
  /// In bytes for each second, over the last few seconds
  private(set) var speed = 0.0
  /// Why it isn't there any more, when nobody ejected it
  var problem: String?

  var isInUse: Bool { phase != .empty }

  typealias Connect = (@escaping @Sendable (DriveConnection.Event) -> Void) -> any RemoteDrive
  /// AMT allows one, and takes a moment to notice that the last one ended
  @ObservationIgnored var pause = Duration.seconds(1)
  private static let mostTries = 6
  private var drive: (any RemoteDrive)?
  private var events: AsyncStream<DriveConnection.Event>.Continuation?
  private var watching: Task<Void, Never>?
  /// Keeps this Mac awake, since the computer reads from it
  private var activity: (any NSObjectProtocol)?
  private var last: (bytes: Int, time: ContinuousClock.Instant)?

  /// Returns once the computer has the drive
  func insert(_ image: DiskImage, connect: @escaping Connect) async throws {
    eject()
    problem = nil
    (phase, name, bytesRead, speed, last) = (.inserting, image.name, 0, 0, nil)
    activity = ProcessInfo.processInfo.beginActivity(
      options: .userInitiated, reason: "A computer uses a disk image on this Mac")
    for attempt in 1... {
      let (stream, events) = AsyncStream.makeStream(of: DriveConnection.Event.self)
      self.events = events
      let drive = connect { events.yield($0) }
      self.drive = drive
      drive.start()
      var iterator = stream.makeAsyncIterator()
      switch await iterator.next() {
      case .connected:
        phase = .inserted
        watching = Task { [weak self] in
          for await event in stream { self?.handle(event) }
        }
        return
      case .closed(AMTError.busy) where attempt < Self.mostTries:
        try? await Task.sleep(for: pause)
        // Ejected meanwhile
        guard self.drive === drive else { throw CancellationError() }
      case .closed(let error):
        if self.drive === drive { eject() }
        throw error
      // It was ejected before the computer had it
      case .read, nil: throw CancellationError()
      }
    }
  }

  func eject() {
    watching?.cancel()
    watching = nil
    events?.finish()
    events = nil
    drive?.stop()
    drive = nil
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = nil
    phase = .empty
  }

  private func handle(_ event: DriveConnection.Event) {
    guard phase == .inserted else { return }
    switch event {
    case .connected: break
    case .read(let bytes):
      let now = ContinuousClock.now
      if let last {
        let seconds = (now - last.time) / .seconds(1)
        if seconds > 0 { speed = Double(bytes - last.bytes) / seconds }
      }
      last = (bytes, now)
      bytesRead = bytes
    case .closed(let error):
      eject()
      problem = error.localizedDescription
    }
  }
}
