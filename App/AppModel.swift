import AMTKit
import Foundation
import Observation

@MainActor @Observable
final class AppModel {
  enum Phase: Equatable { case signedOut, connecting, connected }

  /// AMT's ports are fixed. Tests use others.
  struct Ports {
    var management = AMTClient.httpPort
    var screen = ScreenConnection.redirectionPort
  }

  var host: String { didSet { if host != oldValue { signInChanged() } } }
  var username: String { didSet { if username != oldValue { signInChanged() } } }
  var password = "" { didSet { passwordIsSaved = false } }
  var remembersPassword: Bool

  private(set) var phase = Phase.signedOut
  private(set) var status = AMTStatus()
  /// A change is on its way to AMT
  private(set) var isWorking = false
  private(set) var isStale = false
  var problem: String?

  let screen: ScreenModel
  private let settings: UserDefaults
  private let passwords: any PasswordStore
  private let ports: Ports
  /// The password came from the Keychain, for the address and name shown
  private var passwordIsSaved = false
  private var client: AMTClient?
  private var credentials: Credentials?
  private var connecting: Task<Void, Never>?

  init(
    settings: UserDefaults = .standard, passwords: any PasswordStore = Keychain(),
    ports: Ports = Ports()
  ) {
    self.settings = settings
    self.passwords = passwords
    self.ports = ports
    screen = ScreenModel(port: ports.screen)
    host = settings.string(forKey: "host") ?? ""
    username = settings.string(forKey: "username") ?? "admin"
    remembersPassword = settings.object(forKey: "remembersPassword") as? Bool ?? true
    loadPassword()
  }

  private var address: String { host.trimmingCharacters(in: .whitespaces) }

  /// Fills in the saved password, if there is one for this address and name
  private func loadPassword() {
    guard let saved = passwords.password(host: address, username: username) else { return }
    password = saved
    passwordIsSaved = true
  }

  /// A saved password belongs to one computer, and must never be tried on another
  private func signInChanged() {
    guard phase == .signedOut else { return }
    if passwordIsSaved { password = "" }
    if password.isEmpty { loadPassword() }
  }

  func connect() {
    guard phase == .signedOut else { return }
    host = address
    let credentials = Credentials(username: username, password: password)
    problem = nil
    phase = .connecting
    connecting = Task {
      do {
        let client = try AMTClient(
          host: host, port: ports.management, credentials: credentials)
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
    password = ""
    if remembersPassword { loadPassword() }
  }

  private func rememberSignIn() {
    settings.set(host, forKey: "host")
    settings.set(username, forKey: "username")
    settings.set(remembersPassword, forKey: "remembersPassword")
    do {
      if remembersPassword {
        try passwords.save(password, host: host, username: username)
        password = ""
      } else {
        try passwords.remove(host: host, username: username)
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
      if client === self.client { problem = error.localizedDescription }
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
