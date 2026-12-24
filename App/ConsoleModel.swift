import AMTKit
import Foundation
import Observation

/// The text console: one connection at a time, opened again when it drops
@MainActor @Observable
final class ConsoleModel {
  private(set) var phase = SessionPhase.idle
  private(set) var terminal = Terminal()
  /// Nothing has arrived yet. Most systems send nothing until they're set up to.
  private(set) var isSilent = true
  /// Text waiting for the person to agree that it's sent
  var textToType: String?

  typealias Connect = (@escaping @Sendable (ConsoleConnection.Event) -> Void) -> any RemoteConsole
  private var connect: Connect?
  private var connection: (any RemoteConsole)?
  private var needsConsent = false
  private var attempt = 0
  private var retry: Task<Void, Never>?
  /// Tells the events of the current connection from those of earlier ones
  private var generation = 0

  /// - Parameter needsConsent: every session needs a new code from the computer
  func start(needsConsent: Bool = false, connect: @escaping Connect) {
    stop()
    self.needsConsent = needsConsent
    terminal = Terminal()
    isSilent = true
    self.connect = connect
    phase = .connecting
    open()
  }

  /// The text stays, to be read and copied
  func stop() {
    retry?.cancel()
    connection?.stop()
    connection = nil
    connect = nil
    textToType = nil
    generation += 1
    attempt = 0
    phase = .idle
  }

  func send(_ bytes: [UInt8]) {
    if phase == .live { connection?.send(bytes) }
  }

  func type(_ text: String) {
    send(
      Array(text.replacing("\r\n", with: "\r").replacing("\n", with: "\r").utf8))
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

  private func handle(_ event: ConsoleConnection.Event) {
    switch event {
    case .connected:
      attempt = 0
      phase = .live
    case .text(let bytes):
      isSilent = false
      let answer = terminal.receive(bytes)
      if !answer.isEmpty { send(answer) }
    case .closed(let error):
      connection = nil
      guard error.isWorthRetrying else {
        phase = .failed(error.localizedDescription)
        return
      }
      if needsConsent {
        phase = .failed(SessionPhase.newCode)
        return
      }
      attempt += 1
      phase = .reconnecting(reason: error.localizedDescription, attempt: attempt)
      retry = Task {
        try? await Task.sleep(for: .seconds(min(1 + attempt, 5)))
        if !Task.isCancelled { open() }
      }
    }
  }
}
