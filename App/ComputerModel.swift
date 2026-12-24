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

struct AdministrationError: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

/// One computer: signing in, its status, and what can be done with it
@MainActor @Observable
final class ComputerModel: Identifiable {
  enum Phase: Equatable { case signedOut, connecting, connected }

  /// What only the person can decide before the password is used
  enum Question: Equatable {
    case newCertificate(CertificateFingerprint)
    case changedCertificate(CertificateFingerprint)
    case notEncrypted
    /// It was encrypted before
    case noLongerEncrypted
  }

  /// What the main window shows of a connected computer
  enum Tab: CaseIterable { case status, hardware, events, securityLog }

  /// What the Danger menu opens
  enum Danger: CaseIterable, Identifiable {
    case accounts, network, wifi, consent, features
    var id: Self { self }
  }

  /// The computer shows a code, and wants it before it shows its screen
  enum Consent: Equatable { case requesting, needsCode, wrongCode }

  let id: Computer.ID
  /// As saved. The fields below are what's being typed.
  private(set) var computer: Computer
  var name: String { didSet { if name != oldValue { rename() } } }
  var host: String { didSet { if host != oldValue { signInChanged() } } }
  var username: String { didSet { if username != oldValue { signInChanged() } } }
  var password = "" { didSet { passwordIsSaved = false } }
  var remembersPassword: Bool

  private(set) var phase = Phase.signedOut
  private(set) var status = AMTStatus()
  /// A change is on its way to AMT
  private(set) var isWorking = false
  private(set) var isStale = false
  private(set) var security = ConnectionSecurity.plain
  private(set) var consent: Consent?
  /// What opens once consent is given
  private(set) var consentPurpose = SessionPurpose.screen
  /// Read when their tab is opened
  private(set) var hardware: Hardware?
  private(set) var events: [HardwareEvent]?
  private(set) var securityLog: [SecurityEvent]?
  private(set) var detailsProblem: String?
  var danger: Danger?
  var tab = Tab.status
  var problem: String?
  var question: Question?

  let screen = ScreenModel()
  let console = ConsoleModel()
  private let passwords: any PasswordStore
  private let ports: AMTPorts
  /// Called with the computer as it was, after it changed
  private let onChange: (Computer) -> Void
  /// The password came from the Keychain, for the address and name shown
  private var passwordIsSaved = false
  private var client: (any Management)?
  private var credentials: Credentials?
  private var connecting: Task<Void, Never>?
  private var refreshing: Task<Void, Never>?
  private var windowIsOpen = false
  /// An assistant looked at the screen in the last minute
  private(set) var assistantIsLooking = false
  private var looking: Task<Void, Never>?

  init(
    computer: Computer, passwords: any PasswordStore, ports: AMTPorts = AMTPorts(),
    onChange: @escaping (Computer) -> Void
  ) {
    id = computer.id
    self.computer = computer
    self.passwords = passwords
    self.ports = ports
    self.onChange = onChange
    name = computer.name
    host = computer.host
    username = computer.username
    remembersPassword = computer.remembersPassword
    loadPassword()
  }

  var title: String {
    if !name.isEmpty { return name }
    return computer.host.isEmpty ? "New Computer" : computer.host
  }

  var canConnect: Bool {
    phase == .signedOut && !doNotDisturb
      && (computer.isDemo || !address.isEmpty && !username.isEmpty && !password.isEmpty)
  }

  /// Everything that takes a person is settled: the password is saved and the certificate trusted
  var canConnectUnattended: Bool {
    guard canConnect else { return false }
    return computer.isDemo
      || computer.trust != nil && passwordIsSaved && host == computer.host
        && username == computer.username
  }

  // MARK: Do Not Disturb

  /// While it's on, the app doesn't contact the computer at all, such as during a BIOS update
  var doNotDisturb: Bool {
    get { computer.doNotDisturb == true }
    set {
      save { $0.doNotDisturb = newValue }
      if newValue { disconnect() }
    }
  }

  // MARK: What is saved

  private var address: String { host.trimmingCharacters(in: .whitespaces) }

  private func save(_ body: (inout Computer) -> Void) {
    let old = computer
    body(&computer)
    if computer != old { onChange(old) }
  }

  private func rename() { save { $0.name = name.trimmingCharacters(in: .whitespaces) } }

  /// Fills in the saved password, if there is one for this address and name
  private func loadPassword() {
    guard !computer.isDemo,
      let saved = passwords.password(host: address, username: username)
    else { return }
    password = saved
    passwordIsSaved = true
  }

  /// A saved password belongs to one computer, and must never be tried on another
  private func signInChanged() {
    guard phase == .signedOut else { return }
    if passwordIsSaved { password = "" }
    if password.isEmpty { loadPassword() }
  }

  // MARK: Connecting

  func connect() {
    guard canConnect else { return }
    host = address
    let credentials = Credentials(username: username, password: password)
    save {
      // A certificate is trusted for one address
      if $0.host.lowercased() != host.lowercased() { $0.trust = nil }
      $0.host = host
      $0.username = username
      $0.remembersPassword = remembersPassword
    }
    problem = nil
    question = nil
    phase = .connecting
    connecting = Task {
      do {
        guard let security = try await chooseSecurity() else {
          phase = .signedOut
          return
        }
        let client = try makeClient(credentials, security)
        let status = try await client.status()
        try Task.checkCancellation()
        self.security = security
        if security == .tls(trusting: nil) { save { $0.trust = "system" } }
        self.client = client
        self.credentials = credentials
        self.status = status
        isStale = false
        phase = .connected
        savePassword()
        keepRefreshing()
      } catch AMTError.untrusted(let fingerprint) {
        phase = .signedOut
        question =
          [nil, "plain"].contains(computer.trust)
          ? .newCertificate(fingerprint) : .changedCertificate(fingerprint)
      } catch {
        phase = .signedOut
        if !(error is CancellationError) { problem = error.localizedDescription }
      }
    }
  }

  private func makeClient(_ credentials: Credentials, _ security: ConnectionSecurity) throws
    -> any Management
  {
    if computer.isDemo { return DemoComputer() }
    return try AMTClient(
      host: host, port: security.isEncrypted ? ports.secureManagement : ports.management,
      credentials: credentials, security: security)
  }

  /// Encrypted whenever the computer offers it. Nil when the person has to agree first.
  private func chooseSecurity() async throws -> ConnectionSecurity? {
    if computer.isDemo { return .tls(trusting: CertificateFingerprint("Demo")) }
    let (host, ports) = (host, ports)
    async let secure = PortCheck.answer(host: host, port: ports.secureManagement)
    async let plain = PortCheck.answer(host: host, port: ports.management)
    if await secure == .open {
      return .tls(
        trusting: computer.trust.flatMap {
          ["plain", "system"].contains($0) ? nil : CertificateFingerprint($0)
        })
    }
    if case .closed(let reason) = await plain { throw AMTError.unreachable(reason) }
    try Task.checkCancellation()
    if computer.trust == "plain" { return .plain }
    question = computer.trust == nil ? .notEncrypted : .noLongerEncrypted
    return nil
  }

  /// The person agrees to what was asked, and connecting goes on
  func accept(_ question: Question) {
    save {
      switch question {
      case .newCertificate(let fingerprint), .changedCertificate(let fingerprint):
        $0.trust = fingerprint.description
      case .notEncrypted, .noLongerEncrypted: $0.trust = "plain"
      }
    }
    connect()
  }

  func cancelConnecting() { connecting?.cancel() }

  func disconnect() {
    connecting?.cancel()
    refreshing?.cancel()
    looking?.cancel()
    assistantIsLooking = false
    screen.stop()
    console.stop()
    consent = nil
    hardware = nil
    events = nil
    securityLog = nil
    danger = nil
    detailsProblem = nil
    tab = .status
    client = nil
    credentials = nil
    phase = .signedOut
    problem = nil
    password = ""
    if remembersPassword { loadPassword() }
  }

  private func savePassword() {
    guard !computer.isDemo else { return }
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

  // MARK: Status and changes

  private func keepRefreshing() {
    refreshing?.cancel()
    refreshing = Task { [weak self] in
      while true {
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        guard let self else { return }
        await refresh()
      }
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

  func network() async -> NetworkLink? { try? await client?.network() }

  func perform(_ action: PowerAction) async {
    await change { try await $0.perform(action) }
  }

  func enableRemoteScreen() async {
    await change { try await $0.enableRemoteScreen() }
  }

  func enableConsole() async {
    await change { try await $0.enableConsole() }
  }

  /// Reads what the tab shows
  func loadDetails() async {
    guard let client else { return }
    detailsProblem = nil
    do {
      switch tab {
      case .status: break
      case .hardware:
        let new = try await client.hardware()
        if client === self.client { hardware = new }
      case .events:
        let new = try await client.events()
        if client === self.client { events = new }
      case .securityLog:
        let new = try await client.securityLog()
        if client === self.client { securityLog = new }
      }
    } catch {
      if client === self.client, !(error is CancellationError) {
        detailsProblem = error.localizedDescription
      }
    }
  }

  private func change(_ body: (any Management) async throws -> Void) async {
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

  // MARK: Changing AMT itself. Assistants must never get any of this.

  /// Asks AMT something that only the Danger menu shows
  func read<T: Sendable>(_ body: (any Management) async throws -> T) async throws -> T {
    guard let client else { throw CancellationError() }
    return try await body(client)
  }

  /// Unlike `change`, the caller shows what went wrong
  func administer(_ body: (any Management) async throws -> Void) async throws {
    guard let client, !isWorking else { throw CancellationError() }
    isWorking = true
    let result: Result<Void, any Error>
    do { result = .success(try await body(client)) } catch { result = .failure(error) }
    isWorking = false
    await refresh()
    try result.get()
  }

  /// Whether the app itself is signed in with it
  func isOwn(_ account: AMTAccount) -> Bool {
    account.name != nil && account.name == credentials?.username
  }

  func setFeature(_ feature: RemoteFeature, isOn: Bool) async throws {
    try await administer { try await $0.setFeature(feature, isOn: isOn) }
    guard !isOn else { return }
    if feature == .screen || feature == .port { screen.stop() }
    if feature == .console || feature == .port { console.stop() }
  }

  func setPassword(_ new: String, of account: AMTAccount) async throws {
    guard isOwn(account), !computer.isDemo else {
      return try await administer { try await $0.setPassword(new, of: account) }
    }
    guard let client, !isWorking else { throw CancellationError() }
    isWorking = true
    defer { isWorking = false }
    var isConfirmed = true
    do {
      try await client.setPassword(new, of: account)
    } catch AMTError.unreachable {
      // AMT may have changed it and lost only the reply
      isConfirmed = false
    }
    let credentials = Credentials(username: username, password: new)
    let next = try makeClient(credentials, security)
    do {
      _ = try await next.status()
    } catch AMTError.wrongPassword {
      throw AdministrationError(
        isConfirmed
          ? "AMT said the password was changed, but it doesn't accept the new one. The old one may "
            + "still work." : "The connection was lost, and the password wasn't changed.")
    } catch {
      // AMT's word is enough to keep the new password
      if !isConfirmed {
        throw AdministrationError(
          "AMT stopped answering, so it isn't known whether the password was changed. Keep both "
            + "passwords, and try the new one first.")
      }
    }
    // Disconnected meanwhile, but the new password must still be saved
    if client === self.client {
      self.client = next
      self.credentials = credentials
    }
    guard remembersPassword else { return }
    do { try passwords.save(new, host: host, username: username) } catch {
      throw AdministrationError(
        "The password was changed, but it couldn't be saved in the Keychain: "
          + error.localizedDescription)
    }
  }

  /// AMT may be somewhere else afterwards. The app then disconnects and says where to look.
  func setAddressing(_ new: Addressing, from old: Addressing) async throws {
    guard let client, !isWorking else { throw CancellationError() }
    isWorking = true
    defer { isWorking = false }
    try await client.setAddressing(new)
    if computer.isDemo { return }
    let after = try? await client.addressing()
    guard client === self.client else { return }
    if let after, !after.isSameSetting(as: new) {
      throw AMTError.notApplied("its address settings are the same as before")
    }
    if new.mode == .manual, host == old.address, new.address != old.address {
      move(to: new.address)
      problem =
        "AMT was told to use \(new.address) instead of \(old.address). Connect to it there. This "
        + "can take a minute."
    } else if after == nil {
      disconnect()
      problem =
        "AMT stopped answering at \(host), so its address may have changed. Look for it with Find "
        + "Computers in the File menu."
    }
  }

  /// The same computer at another address, so what was trusted and saved goes with it
  private func move(to address: String) {
    if remembersPassword, let saved = passwords.password(host: host, username: username) {
      try? passwords.save(saved, host: address, username: username)
    }
    disconnect()
    host = address
    save { $0.host = address }
  }

  // MARK: The remote screen and the text console

  func openScreen() {
    guard phase == .connected, consent == nil else { return }
    status.consentRequired == true ? askForConsent(.screen) : startScreen()
  }

  func openConsole() {
    guard phase == .connected, consent == nil else { return }
    status.consentRequiredForAll ? askForConsent(.console) : startConsole()
  }

  private func askForConsent(_ purpose: SessionPurpose) {
    consent = .requesting
    consentPurpose = purpose
    withConsent { client in
      if try await client.requestConsent() { return .needsCode }
      return nil
    }
  }

  func giveConsent(code: String) {
    consent = .requesting
    withConsent { client in
      if try await client.giveConsent(code: code) { return nil }
      // A wrong code may have taken the old one away
      return try await client.requestConsent() ? .wrongCode : nil
    }
  }

  func cancelConsent() {
    consent = nil
    guard let client else { return }
    Task { try? await client.cancelConsent() }
  }

  /// Opens what it's for once nothing more is needed
  private func withConsent(_ step: @escaping (any Management) async throws -> Consent?) {
    guard let client else { return }
    Task {
      do {
        let next = try await step(client)
        guard client === self.client, consent != nil else { return }
        consent = next
        guard next == nil else { return }
        consentPurpose == .screen ? startScreen() : startConsole()
      } catch {
        guard client === self.client else { return }
        consent = nil
        problem = error.localizedDescription
      }
    }
  }

  private func startScreen() {
    guard let credentials, let client else { return }
    let demo = client as? DemoComputer
    let (host, security, ports) = (host, security, ports)
    let controlsCompression = (status.majorVersion ?? 0) >= 16
    screen.start(hasSeveralDisplays: (status.activeDisplays ?? 0) > 1) { onEvent in
      if let demo { return DemoScreen(computer: demo, onEvent: onEvent) }
      return ScreenConnection(
        host: host, port: security.isEncrypted ? ports.secureScreen : ports.screen,
        credentials: credentials, security: security, controlsCompression: controlsCompression,
        onEvent: onEvent)
    }
  }

  private func startConsole() {
    guard let credentials, let client else { return }
    let demo = client as? DemoComputer
    let (host, security, ports) = (host, security, ports)
    console.start { onEvent in
      if let demo { return DemoConsole(computer: demo, onEvent: onEvent) }
      return ConsoleConnection(
        host: host, port: security.isEncrypted ? ports.secureScreen : ports.screen,
        credentials: credentials, security: security, onEvent: onEvent)
    }
  }

  func windowOpened(_ purpose: SessionPurpose) {
    switch purpose {
    case .screen:
      windowIsOpen = true
      if screen.phase == .idle { openScreen() }
    case .console: if console.phase == .idle { openConsole() }
    }
  }

  func windowClosed(_ purpose: SessionPurpose) {
    if consent != nil, consentPurpose == purpose { cancelConsent() }
    switch purpose {
    case .screen:
      windowIsOpen = false
      if !assistantIsLooking { screen.stop() }
    case .console: console.stop()
    }
  }

  /// Keeps the screen open for a minute, and then closes it unless a window shows it
  func assistantLooks() {
    guard phase == .connected else { return }
    assistantIsLooking = true
    looking?.cancel()
    looking = Task {
      do { try await Task.sleep(for: .seconds(60)) } catch { return }
      assistantIsLooking = false
      if !windowIsOpen { screen.stop() }
    }
  }
}
