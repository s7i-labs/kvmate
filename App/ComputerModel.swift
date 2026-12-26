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
  enum Tab: CaseIterable { case overview, hardware, logs, amt }
  enum Log: CaseIterable { case events, security }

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
  var isWorking = false
  private(set) var isStale = false
  private(set) var security = ConnectionSecurity.plain
  /// Whether AMT stays reachable while the computer is off. Nil when it's not known.
  private(set) var answersWhenOff: Bool?
  /// How often in a row the screen was open, but not here. AMT takes a moment to notice that this
  /// app closed it.
  private var timesTaken = 0
  var screenIsTaken: Bool { timesTaken > 1 }
  private(set) var consent: Consent?
  /// What opens once consent is given
  private(set) var consentPurpose = SessionPurpose.screen
  /// Read when their tab is opened
  private(set) var hardware: Hardware?
  private(set) var events: [HardwareEvent]?
  private(set) var securityLog: [SecurityEvent]?
  private(set) var detailsProblem: String?
  var danger: Danger?
  var tab = Tab.overview
  var log = Log.events
  /// A power action that the main window asks about
  var asking: PowerAction?
  var problem: String?
  var question: Question?
  /// The last try got no answer at all
  private(set) var isUnreachable = false

  let screen = ScreenModel()
  let console = ConsoleModel()
  let drive = DriveModel()
  let passwords: any PasswordStore
  private let ports: AMTPorts
  /// Called with the computer as it was, after it changed
  private let onChange: (Computer) -> Void
  /// The password came from the Keychain, for the address and name shown
  private var passwordIsSaved = false
  var client: (any Management)?
  var credentials: Credentials?
  private var connecting: Task<Void, Never>?
  private var refreshing: Task<Void, Never>?
  private var openWindows: Set<SessionPurpose> = []
  private var watch = Watch()
  private var refreshes = 0
  @ObservationIgnored var onNews: (News) -> Void = { _ in }
  @ObservationIgnored var watchesEvents: () -> Bool = { false }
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

  /// It was connected before, so there is no need for the whole form
  var isKnown: Bool { computer.isDemo || computer.trust != nil && !computer.host.isEmpty }

  /// Only a password is missing
  var needsPassword: Bool { !computer.isDemo && !passwordIsSaved }

  /// Not while the computer reads from a disk image here, which would be gone at once
  var canDisconnect: Bool { !drive.isInUse }

  // MARK: Do Not Disturb

  /// While it's on, the app doesn't contact the computer at all, such as during a BIOS update
  var doNotDisturb: Bool {
    get { computer.doNotDisturb == true }
    set {
      save { $0.doNotDisturb = newValue }
      if newValue { disconnect() }
    }
  }

  /// The keyboard that the computer thinks it has
  var layout: KeyboardLayout {
    get { computer.layout.flatMap(KeyboardLayout.init) ?? .us }
    set { save { $0.layout = newValue.rawValue } }
  }

  // MARK: What is saved

  private var address: String { host.trimmingCharacters(in: .whitespaces) }

  func save(_ body: (inout Computer) -> Void) {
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
    if computer.host.lowercased() != host.lowercased() { screen.forget() }
    save {
      // A certificate is trusted for one address
      if $0.host.lowercased() != host.lowercased() { $0.trust = nil }
      $0.host = host
      $0.username = username
      $0.remembersPassword = remembersPassword
    }
    problem = nil
    question = nil
    isUnreachable = false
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
        (watch, refreshes) = (Watch(power: status.power), 0)
        phase = .connected
        savePassword()
        keepRefreshing()
        lookAtPowerSettings(of: client)
      } catch AMTError.untrusted(let fingerprint) {
        phase = .signedOut
        question =
          [nil, "plain"].contains(computer.trust)
          ? .newCertificate(fingerprint) : .changedCertificate(fingerprint)
      } catch {
        phase = .signedOut
        if !(error is CancellationError) { problem = error.localizedDescription }
        if case AMTError.unreachable = error { isUnreachable = true }
      }
    }
  }

  /// For Shortcuts, which can't answer questions about certificates or passwords
  func connectUnattended() async throws {
    if phase == .signedOut {
      guard canConnectUnattended else {
        throw AdministrationError(
          doNotDisturb
            ? "Do Not Disturb is on for \(title)."
            : "Connect to \(title) in KVMate once first, and let it remember the password.")
      }
      connect()
    }
    await connecting?.value
    guard phase == .connected else {
      throw AdministrationError(
        question == nil
          ? problem ?? "KVMate couldn't connect to \(title)."
          : "\(title) needs an answer from you first. Open KVMate.")
    }
  }

  func makeClient(_ credentials: Credentials, _ security: ConnectionSecurity) throws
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
    drive.eject()
    drive.problem = nil
    consent = nil
    answersWhenOff = nil
    timesTaken = 0
    hardware = nil
    events = nil
    securityLog = nil
    danger = nil
    detailsProblem = nil
    tab = .overview
    asking = nil
    isUnreachable = false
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
        // Every five minutes, since the log takes a few requests
        if refreshes % 30 == 0, watchesEvents() { await lookForNewEvents() }
        refreshes += 1
      }
    }
  }

  /// - Parameter isOwnDoing: right after a change made here, which is no news
  func refresh(isOwnDoing: Bool = false) async {
    guard let client, !isWorking else { return }
    do {
      let status = try await client.status()
      guard client === self.client else { return }
      self.status = status
      isStale = false
      timesTaken = status.screenInUse == true && screen.phase == .idle ? timesTaken + 1 : 0
      watch.answered(status.power, isOwnDoing: isOwnDoing).forEach(onNews)
    } catch {
      guard client === self.client, !(error is CancellationError) else { return }
      isStale = true
      watch.missed().forEach(onNews)
    }
  }

  private func lookForNewEvents() async {
    guard let client, !isWorking, let events = try? await client.events(), client === self.client
    else { return }
    watch.read(events).forEach(onNews)
  }

  func network() async -> NetworkLink? { try? await client?.network() }

  /// It takes a few requests and rarely changes, so once for each connection
  private func lookAtPowerSettings(of client: any Management) {
    Task {
      let answer = try? await client.answersWhenOff()
      if client === self.client { answersWhenOff = answer }
    }
  }

  func wake() async { await change { try await $0.wake() } }

  func showDisplay(_ number: Int) async {
    await change { try await $0.showDisplay(number) }
  }

  func setScreenTimeout(minutes: Int) async {
    await change { try await $0.setScreenTimeout(minutes: minutes) }
  }

  func perform(_ action: PowerAction) async {
    await change { try await $0.perform(action) }
  }

  /// Starts it from a disk image, once the computer has it as a drive
  func perform(_ action: PowerAction, from image: DiskImage) async {
    guard let credentials else { return }
    let (host, security, ports, isDemo) = (host, security, ports, computer.isDemo)
    if status.consentRequiredForAll, screen.phase != .live {
      problem =
        "This computer wants a code from its own display first. Open its remote screen and enter "
        + "the code, then start from the disk image."
      return
    }
    await change { [status, drive] client in
      if status.redirectionPort != true { try await client.setFeature(.port, isOn: true) }
      if status.storageRedirection != true { try await client.setFeature(.storage, isOn: true) }
      do {
        try await drive.insert(image) { onEvent in
          if isDemo { return DemoDrive(image: image, onEvent: onEvent) }
          return DriveConnection(
            image: image, host: host,
            port: security.isEncrypted ? ports.secureScreen : ports.screen,
            credentials: credentials, security: security, onEvent: onEvent)
        }
      } catch is CancellationError { return }
      // Ejected as soon as it was there
      guard drive.isInUse else { return }
      do { try await client.perform(action) } catch {
        drive.eject()
        throw error
      }
    }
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
      case .overview, .amt: break
      case .hardware:
        let new = try await client.hardware()
        if client === self.client { hardware = new }
      case .logs where log == .events:
        let new = try await client.events()
        if client === self.client { events = new }
      case .logs:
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
    await refresh(isOwnDoing: true)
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
    let pictureLimit = PictureLimit.of(version: status.version)
    screen.minutesUnused = { [weak self] in self?.status.screenTimeout }
    screen.start(
      hasSeveralDisplays: (status.activeDisplays ?? 0) > 1,
      needsConsent: status.consentRequired == true
    ) { onEvent in
      if let demo { return DemoScreen(computer: demo, onEvent: onEvent) }
      return ScreenConnection(
        host: host, port: security.isEncrypted ? ports.secureScreen : ports.screen,
        credentials: credentials, security: security, controlsCompression: controlsCompression,
        pictureLimit: pictureLimit,
        onEvent: onEvent)
    }
  }

  private func startConsole() {
    guard let credentials, let client else { return }
    let demo = client as? DemoComputer
    let (host, security, ports) = (host, security, ports)
    console.start(needsConsent: status.consentRequiredForAll) { onEvent in
      if let demo { return DemoConsole(computer: demo, onEvent: onEvent) }
      return ConsoleConnection(
        host: host, port: security.isEncrypted ? ports.secureScreen : ports.screen,
        credentials: credentials, security: security, onEvent: onEvent)
    }
  }

  /// Also connects first, when that takes nothing from the person
  func windowOpened(_ purpose: SessionPurpose) {
    openWindows.insert(purpose)
    guard phase == .connected else {
      if canConnectUnattended, question == nil { connect() }
      return
    }
    switch purpose {
    case .screen: if screen.phase == .idle, status.screenReady { openScreen() }
    case .console: if console.phase == .idle, status.consoleReady { openConsole() }
    }
  }

  var isOnScreen: Bool { !openWindows.isEmpty || assistantIsLooking || drive.isInUse }

  func windowClosed(_ purpose: SessionPurpose) {
    openWindows.remove(purpose)
    if consent != nil, consentPurpose == purpose { cancelConsent() }
    switch purpose {
    case .screen:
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
      if !openWindows.contains(.screen) { screen.stop() }
    }
  }
}
