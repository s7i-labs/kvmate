import AMTKit
import Foundation
import Observation

/// AMT's ports are fixed. Tests use others.
struct AMTPorts {
  var management = AMTClient.httpPort
  var secureManagement = AMTClient.httpsPort
  var screen = ScreenConnection.redirectionPort
  var secureScreen = ScreenConnection.secureRedirectionPort
}

@MainActor @Observable
final class AppModel {
  enum Phase: Equatable { case signedOut, connecting, connected }

  /// What only the person can decide before the password is used
  enum Question: Equatable {
    case newCertificate(CertificateFingerprint)
    case changedCertificate(CertificateFingerprint)
    case notEncrypted
    /// It was encrypted before
    case noLongerEncrypted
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
  var question: Question?
  private(set) var security = ConnectionSecurity.plain

  let screen: ScreenModel
  private let settings: UserDefaults
  private let passwords: any PasswordStore
  private let ports: AMTPorts
  /// The password came from the Keychain, for the address and name shown
  private var passwordIsSaved = false
  private var client: AMTClient?
  private var credentials: Credentials?
  private var connecting: Task<Void, Never>?

  init(
    settings: UserDefaults = .standard, passwords: any PasswordStore = Keychain(),
    ports: AMTPorts = AMTPorts()
  ) {
    self.settings = settings
    self.passwords = passwords
    self.ports = ports
    screen = ScreenModel(ports: ports)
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
    question = nil
    phase = .connecting
    connecting = Task {
      do {
        guard let security = try await chooseSecurity() else {
          phase = .signedOut
          return
        }
        let client = try AMTClient(
          host: host, port: security.isEncrypted ? ports.secureManagement : ports.management,
          credentials: credentials, security: security)
        let status = try await client.status()
        try Task.checkCancellation()
        self.security = security
        if security == .tls(trusting: nil) { remember("system") }
        self.client = client
        self.credentials = credentials
        self.status = status
        isStale = false
        phase = .connected
        rememberSignIn()
      } catch AMTError.untrusted(let fingerprint) {
        phase = .signedOut
        question =
          [nil, "plain"].contains(remembered)
          ? .newCertificate(fingerprint) : .changedCertificate(fingerprint)
      } catch {
        phase = .signedOut
        if !(error is CancellationError) { problem = error.localizedDescription }
      }
    }
  }

  // MARK: Encryption

  /// What was settled for each address: a fingerprint, "system" for a certificate that the Mac
  /// trusts by itself, or "plain" for no encryption
  private var remembered: String? {
    (settings.dictionary(forKey: "security") as? [String: String])?[host.lowercased()]
  }

  private func remember(_ choice: String) {
    var all = settings.dictionary(forKey: "security") as? [String: String] ?? [:]
    all[host.lowercased()] = choice
    settings.set(all, forKey: "security")
  }

  /// Encrypted whenever the computer offers it. Nil when the person has to agree first.
  private func chooseSecurity() async throws -> ConnectionSecurity? {
    let (host, ports) = (host, ports)
    async let secure = PortCheck.answer(host: host, port: ports.secureManagement)
    async let plain = PortCheck.answer(host: host, port: ports.management)
    if await secure == .open {
      return .tls(
        trusting: remembered.flatMap {
          ["plain", "system"].contains($0) ? nil : CertificateFingerprint($0)
        })
    }
    if case .closed(let reason) = await plain { throw AMTError.unreachable(reason) }
    try Task.checkCancellation()
    if remembered == "plain" { return .plain }
    question = remembered == nil ? .notEncrypted : .noLongerEncrypted
    return nil
  }

  /// The person agrees to what was asked, and connecting goes on
  func accept(_ question: Question) {
    switch question {
    case .newCertificate(let fingerprint), .changedCertificate(let fingerprint):
      remember(fingerprint.description)
    case .notEncrypted, .noLongerEncrypted: remember("plain")
    }
    connect()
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
      host: host, credentials: credentials, security: security,
      hasSeveralDisplays: (status.activeDisplays ?? 0) > 1,
      controlsCompression: (status.majorVersion ?? 0) >= 16)
  }
}
