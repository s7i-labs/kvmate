import AMTKit
import Foundation
import Observation

@MainActor @Observable
final class AppModel {
  enum Phase: Equatable { case signedOut, connecting, connected }

  var host = UserDefaults.standard.string(forKey: "host") ?? ""
  var username = UserDefaults.standard.string(forKey: "username") ?? "admin"
  var password = ""
  var remembersPassword = UserDefaults.standard.object(forKey: "remembersPassword") as? Bool ?? true

  private(set) var phase = Phase.signedOut
  private(set) var status = AMTStatus()
  /// A change is on its way to AMT
  private(set) var isWorking = false
  private(set) var isStale = false
  var problem: String?

  let screen = ScreenModel()
  private var client: AMTClient?
  private var credentials: Credentials?
  private var connecting: Task<Void, Never>?

  init() { loadPassword() }

  /// Fills in the saved password, if there is one for this address and name
  func loadPassword() {
    if let saved = Keychain.password(host: host, username: username) { password = saved }
  }

  func connect() {
    guard phase == .signedOut else { return }
    host = host.trimmingCharacters(in: .whitespaces)
    let credentials = Credentials(username: username, password: password)
    problem = nil
    phase = .connecting
    connecting = Task {
      do {
        let client = try AMTClient(host: host, credentials: credentials)
        let status = try await client.status()
        try Task.checkCancellation()
        self.client = client
        self.credentials = credentials
        self.status = status
        isStale = false
        phase = .connected
        rememberSignIn()
      } catch {
        phase = .signedOut
        if !(error is CancellationError) { problem = error.localizedDescription }
      }
    }
  }

  func cancelConnecting() { connecting?.cancel() }

  func disconnect() {
    screen.stop()
    client = nil
    credentials = nil
    phase = .signedOut
    problem = nil
    if !remembersPassword { password = "" }
  }

  private func rememberSignIn() {
    UserDefaults.standard.set(host, forKey: "host")
    UserDefaults.standard.set(username, forKey: "username")
    UserDefaults.standard.set(remembersPassword, forKey: "remembersPassword")
    do {
      if remembersPassword {
        try Keychain.save(password, host: host, username: username)
        password = ""
      } else {
        try Keychain.remove(host: host, username: username)
      }
    } catch {
      problem = "The password couldn't be saved in the Keychain: \(error.localizedDescription)"
    }
  }

  func refresh() async {
    guard let client, !isWorking else { return }
    do {
      let status = try await client.status()
      guard client === self.client else { return }
      self.status = status
      isStale = false
    } catch {
      if client === self.client, !(error is CancellationError) { isStale = true }
    }
  }

  func perform(_ action: PowerAction) async {
    await change { try await $0.perform(action) }
  }

  func enableRemoteScreen() async {
    await change { try await $0.enableRemoteScreen() }
  }

  private func change(_ body: (AMTClient) async throws -> Void) async {
    guard let client, !isWorking else { return }
    isWorking = true
    do {
      try await body(client)
    } catch {
      problem = error.localizedDescription
    }
    isWorking = false
    await refresh()
  }

  func openScreen() {
    guard let credentials else { return }
    screen.start(
      host: host, credentials: credentials, hasSeveralDisplays: (status.activeDisplays ?? 0) > 1,
      controlsCompression: (status.majorVersion ?? 0) >= 16)
  }
}
