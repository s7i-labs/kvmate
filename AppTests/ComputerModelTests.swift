import AMTKit
import FakeAMT
import XCTest

/// Holds passwords in memory, so that tests never touch the Mac's Keychain
final class FakePasswords: PasswordStore {
  var saved: [String: String] = [:]
  func password(host: String, username: String) -> String? { saved["\(username)@\(host)"] }
  func save(_ password: String, host: String, username: String) {
    saved["\(username)@\(host)"] = password
  }
  func remove(host: String, username: String) { saved["\(username)@\(host)"] = nil }
}

@MainActor
final class ComputerModelTests: XCTestCase {
  private var amt: FakeAMT!
  private var settings: UserDefaults!
  private let passwords = FakePasswords()
  private let suite = "ComputerModelTests-\(UUID().uuidString)"

  override func setUp() async throws {
    amt = try FakeAMT()
    settings = UserDefaults(suiteName: suite)
  }

  override func tearDown() async throws {
    amt.stop()
    settings.removePersistentDomain(forName: suite)
  }

  /// Plain, since that's what most of these tests need. The others point at a second fake.
  private lazy var ports = AMTPorts(
    management: amt.httpPort, secureManagement: 1, screen: amt.redirectionPort, secureScreen: 1)

  /// The computer that the app shows first, as after opening it again
  private func model() -> ComputerModel { library().computers[0] }

  private var libraries: [Library] = []
  private func library() -> Library {
    // Kept, since a computer needs its library to be saved
    libraries.append(Library(settings: settings, passwords: passwords, ports: ports))
    return libraries.last!
  }

  private func wait(_ what: String, until isTrue: () -> Bool) async throws {
    for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isTrue(), "Waited for: \(what)")
  }

  private func connected() async throws -> ComputerModel {
    let model = model()
    model.host = " 127.0.0.1 "
    model.password = FakeAMT.password
    model.connect()
    try await wait("the question") { model.question != nil }
    XCTAssertEqual(model.question, .notEncrypted)
    model.accept(.notEncrypted)
    try await wait("a connection") { model.phase == .connected }
    return model
  }

  func testRemembersTheSignIn() async throws {
    _ = try await connected()
    let next = model()
    XCTAssertEqual(next.host, "127.0.0.1")
    XCTAssertEqual(next.password, FakeAMT.password)
  }

  func testSavedPasswordIsBackAfterDisconnecting() async throws {
    let model = try await connected()
    XCTAssertEqual(model.password, "", "Kept in memory for no reason")
    model.disconnect()
    XCTAssertEqual(model.password, FakeAMT.password)
  }

  func testForgetsAPasswordThatIsNotToBeSaved() async throws {
    let model = model()
    model.host = "127.0.0.1"
    model.password = FakeAMT.password
    model.remembersPassword = false
    model.connect()
    try await wait("the question") { model.question != nil }
    model.accept(.notEncrypted)
    try await wait("a connection") { model.phase == .connected }
    model.disconnect()
    XCTAssertEqual(model.password, "")
    XCTAssertEqual(passwords.saved, [:])
  }

  func testSavedPasswordStaysWithItsComputer() {
    passwords.save("one", host: "first", username: "admin")
    passwords.save("two", host: "second", username: "admin")
    let model = model()
    model.host = "first"
    XCTAssertEqual(model.password, "one")
    model.host = "firs"
    XCTAssertEqual(model.password, "", "Would be tried on another computer")
    model.host = "second"
    XCTAssertEqual(model.password, "two")
    model.username = "someone"
    XCTAssertEqual(model.password, "")
  }

  func testTypedPasswordStaysWhenTheAddressIsCorrected() {
    let model = model()
    model.host = "frist"
    model.password = "typed"
    model.host = "first"
    XCTAssertEqual(model.password, "typed")
  }

  func testWrongPasswordIsExplainedAndNotSaved() async throws {
    let model = model()
    model.host = "127.0.0.1"
    model.password = "wrong"
    model.connect()
    try await wait("the question") { model.question != nil }
    model.accept(.notEncrypted)
    try await wait("the refusal") { model.phase == .signedOut }
    XCTAssertEqual(model.problem, AMTError.wrongPassword.localizedDescription)
    XCTAssertEqual(passwords.saved, [:])
  }

  // MARK: Encryption

  private func secureFake() throws -> FakeAMT {
    let fake = try FakeAMT(identity: try FakeIdentity.make())
    ports.secureManagement = fake.httpPort
    ports.secureScreen = fake.redirectionPort
    return fake
  }

  private func fingerprintAsked(by model: ComputerModel) async throws -> CertificateFingerprint {
    model.host = "127.0.0.1"
    model.password = FakeAMT.password
    model.connect()
    try await wait("the question") { model.question != nil }
    guard case .newCertificate(let fingerprint) = model.question else {
      throw Unexpected(what: "Asked \(String(describing: model.question))")
    }
    return fingerprint
  }

  func testEncryptedConnection() async throws {
    let fake = try secureFake()
    defer { fake.stop() }
    let model = model()
    let fingerprint = try await fingerprintAsked(by: model)
    XCTAssertEqual(model.phase, .signedOut)
    model.accept(.newCertificate(fingerprint))
    try await wait("a connection") { model.phase == .connected }
    XCTAssertEqual(model.security, .tls(trusting: fingerprint))
    model.openScreen()
    try await wait("the picture") { model.screen.image != nil }

    // Not asked again
    model.disconnect()
    model.connect()
    try await wait("a connection") { model.phase == .connected }
  }

  // MARK: Changing AMT itself

  private func encrypted(_ fake: FakeAMT) async throws -> ComputerModel {
    let model = model()
    model.accept(.newCertificate(try await fingerprintAsked(by: model)))
    try await wait("a connection") { model.phase == .connected }
    return model
  }

  func testANewPasswordIsUsedAndSaved() async throws {
    let fake = try secureFake()
    defer { fake.stop() }
    let model = try await encrypted(fake)
    let accounts = try await model.read { try await $0.accounts() }
    XCTAssertEqual(accounts.map(model.isOwn), [true, false])
    let new = "New-fake-1"  // scan:allow opens only the fake
    try await model.setPassword(new, of: accounts[0])
    XCTAssertEqual(passwords.saved, ["admin@127.0.0.1": new])
    await model.refresh()
    XCTAssertFalse(model.isStale)
    model.openScreen()
    try await wait("the picture") { model.screen.image != nil }
    model.disconnect()
    model.connect()
    try await wait("a connection") { model.phase == .connected }
  }

  func testARefusedPasswordKeepsTheOldOne() async throws {
    let fake = try secureFake()
    defer { fake.stop() }
    let model = try await encrypted(fake)
    let accounts = try await model.read { try await $0.accounts() }
    fake.withState { $0.failures["SetAdminAclEntryEx"] = 1 }
    do {
      try await model.setPassword("New-fake-1", of: accounts[0])  // scan:allow opens only the fake
      XCTFail("Went on")
    } catch {}
    XCTAssertEqual(passwords.saved, ["admin@127.0.0.1": FakeAMT.password])
    XCTAssertFalse(model.isWorking)
    await model.refresh()
    XCTAssertFalse(model.isStale)
  }

  func testAnotherAddressTakesThePasswordAndTheTrustAlong() async throws {
    let fake = try secureFake()
    defer { fake.stop() }
    let model = try await encrypted(fake)
    let trust = model.computer.trust
    let old = Addressing(mode: .manual, address: "127.0.0.1", subnetMask: "255.255.255.0")
    var new = old
    new.address = "192.0.2.30"
    try await model.setAddressing(new, from: old)
    XCTAssertEqual(model.phase, .signedOut)
    XCTAssertEqual(model.computer.host, "192.0.2.30")
    XCTAssertEqual(model.host, "192.0.2.30")
    XCTAssertEqual(model.computer.trust, trust)
    XCTAssertEqual(passwords.saved, ["admin@192.0.2.30": FakeAMT.password])
    XCTAssertTrue(model.problem?.contains("192.0.2.30") == true)
  }

  func testTurningTheScreenOffClosesIt() async throws {
    let model = try await connected()
    model.openScreen()
    try await wait("the picture") { model.screen.image != nil }
    try await model.setFeature(.screen, isOn: false)
    XCTAssertEqual(model.screen.phase, .idle)
    XCTAssertEqual(model.status.remoteScreen, false)
  }

  func testChangedCertificateStopsTheSignIn() async throws {
    let first = try secureFake()
    let model = model()
    model.accept(.newCertificate(try await fingerprintAsked(by: model)))
    try await wait("a connection") { model.phase == .connected }
    model.disconnect()
    first.stop()

    let other = try secureFake()
    defer { other.stop() }
    let next = self.model()
    next.connect()
    try await wait("the question") { next.question != nil }
    guard case .changedCertificate = next.question else {
      return XCTFail("Asked \(String(describing: next.question))")
    }
    XCTAssertEqual(next.phase, .signedOut)
  }

  func testNeverFallsBackToPlainByItself() async throws {
    let fake = try secureFake()
    let model = model()
    model.accept(.newCertificate(try await fingerprintAsked(by: model)))
    try await wait("a connection") { model.phase == .connected }
    model.disconnect()
    fake.stop()
    // The system takes a moment to close the port
    while await PortCheck.answer(host: "127.0.0.1", port: ports.secureManagement) == .open {}
    model.connect()
    try await wait("the question") { model.question != nil }
    XCTAssertEqual(model.question, .noLongerEncrypted)
    XCTAssertEqual(model.phase, .signedOut)
  }

  /// As after a firmware update that closes the old ports
  func testMovesToEncryptionWhenItAppears() async throws {
    let model = try await connected()
    model.disconnect()
    let fake = try secureFake()
    defer { fake.stop() }
    let next = self.model()
    next.connect()
    try await wait("the question") { next.question != nil }
    guard case .newCertificate = next.question else {
      return XCTFail("Asked \(String(describing: next.question))")
    }
  }

  func testPowerActionUpdatesTheStatus() async throws {
    let model = try await connected()
    await model.perform(.forceOff)
    XCTAssertEqual(model.status.power, .off)
    XCTAssertNil(model.problem)
  }

  // MARK: Disk images

  func testStartsFromADiskImage() async throws {
    let model = try await connected()
    amt.withState {
      $0.objects["AMT_RedirectionService"] = [
        ("EnabledState", "32770"), ("ListenerEnabled", "true"),
      ]
      // AMT hasn't noticed yet that the last drive ended
      $0.driveIsBusy = 2
    }
    await model.refresh()
    XCTAssertEqual(model.status.storageRedirection, false)
    model.drive.pause = .milliseconds(10)
    let image = try DiskImage(contentsOf: try makeImage(name: "rescue.iso"))
    await model.perform(.restartFrom(.image), from: image)
    XCTAssertNil(model.problem)
    XCTAssertEqual(model.drive.phase, .inserted)
    XCTAssertEqual(model.drive.name, "rescue.iso")
    XCTAssertEqual(model.status.storageRedirection, true)
    XCTAssertEqual(model.status.serialOverLAN, true, "Changed another feature")
    XCTAssertEqual(amt.withState { $0.calls.last }, "power 10")
    XCTAssertFalse(model.canDisconnect)

    let drive = try XCTUnwrap(amt.withState { $0.drive })
    let size = await Task.detached { drive.size() }.value
    XCTAssertEqual(size, 40 * 2048)
    let block = await Task.detached { drive.read(at: 5 * 2048, count: 1) }.value
    XCTAssertEqual(block, [5])
    try await wait("the progress") { model.drive.bytesRead == 2048 }

    model.drive.eject()
    XCTAssertTrue(model.canDisconnect)
    let after = await Task.detached { drive.command([0]) }.value
    XCTAssertNil(after, "The computer still has it")
  }

  func testADriveThatAMTCloses() async throws {
    let model = try await connected()
    await model.perform(
      .restartFrom(.image), from: try DiskImage(contentsOf: try makeImage()))
    XCTAssertEqual(model.drive.phase, .inserted)
    amt.dropDrive()
    try await wait("the reason") { model.drive.problem != nil }
    XCTAssertEqual(model.drive.phase, .empty)
    model.disconnect()
    XCTAssertNil(model.drive.problem)
  }

  func testNothingRestartsWithoutTheDrive() async throws {
    let model = try await connected()
    amt.withState { $0.driveIsBusy = 100 }
    model.drive.pause = .milliseconds(1)
    let image = try DiskImage(contentsOf: try makeImage())
    await model.perform(.restartFrom(.image), from: image)
    XCTAssertNotNil(model.problem)
    XCTAssertEqual(model.drive.phase, .empty)
    XCTAssertFalse(amt.withState { $0.calls }.contains { $0.hasPrefix("power") })
  }

  func testARefusedRestartEjects() async throws {
    let model = try await connected()
    amt.withState { $0.failures["RequestPowerStateChange"] = 1 }
    let image = try DiskImage(contentsOf: try makeImage())
    await model.perform(.restartFrom(.image), from: image)
    XCTAssertNotNil(model.problem)
    XCTAssertEqual(model.drive.phase, .empty)
  }

  func testCancelWhileItConnects() async throws {
    let model = try await connected()
    amt.withState { $0.driveIsBusy = 100 }
    model.drive.pause = .milliseconds(200)
    let image = try DiskImage(contentsOf: try makeImage())
    let start = Task { await model.perform(.restartFrom(.image), from: image) }
    try await wait("the start") { model.drive.phase == .inserting }
    model.drive.eject()
    await start.value
    XCTAssertNil(model.problem)
    XCTAssertEqual(model.drive.phase, .empty)
    XCTAssertFalse(amt.withState { $0.calls }.contains { $0.hasPrefix("power") })
  }

  func testScreenOpensAgainAfterReconnecting() async throws {
    let model = try await connected()
    model.openScreen()
    try await wait("the picture") { model.screen.image != nil }
    XCTAssertEqual(model.screen.phase, .live)

    model.disconnect()
    XCTAssertEqual(model.screen.phase, .idle)
    XCTAssertNil(model.screen.image)

    model.connect()
    try await wait("a connection") { model.phase == .connected }
    model.openScreen()
    try await wait("the picture") { model.screen.image != nil }
  }

  func testScreenReconnectsWhenTheComputerRestarts() async throws {
    let model = try await connected()
    model.openScreen()
    try await wait("the picture") { model.screen.phase == .live }
    amt.disconnectScreens()
    try await wait("the drop") { model.screen.phase != .live }
    try await wait("the picture again") { model.screen.phase == .live }
  }

  func testAnUnusedScreenStaysClosed() async throws {
    amt.withState { $0.minute = 1 }
    let model = try await connected()
    model.screen.minute = .seconds(1)
    model.openScreen()
    try await wait("the picture") { model.screen.image != nil }
    try await Task.sleep(for: .seconds(1.5))
    model.screen.press(Key.enter)
    try await Task.sleep(for: .seconds(2))
    XCTAssertEqual(model.screen.phase, .live, "A key counts as use")
    try await wait("AMT to close it") { model.screen.phase == .closedUnused(minutes: 3) }
    XCTAssertNotNil(model.screen.image, "The last picture stays")
    try await Task.sleep(for: .seconds(1.5))
    XCTAssertEqual(model.screen.phase, .closedUnused(minutes: 3))

    await model.setScreenTimeout(minutes: 0)
    XCTAssertEqual(model.status.screenTimeout, 0)
    model.openScreen()
    try await wait("the picture") { model.screen.phase == .live }
    try await Task.sleep(for: .seconds(3.6))
    XCTAssertEqual(model.screen.phase, .live, "Never")
  }

  func testViewOnlySendsNothing() async throws {
    let model = try await connected()
    model.openScreen()
    try await wait("the picture") { model.screen.phase == .live }
    model.screen.isViewOnly = true
    XCTAssertFalse(model.screen.acceptsInput)
    model.screen.press(Key.control, Key.alt, Key.delete)
    model.screen.isViewOnly = false
    model.screen.press(Key.escape)
    try await wait("the key") { amt.withState { $0.input.count } == 2 }
    XCTAssertEqual(amt.withState { $0.input.map(\.last) }, [0x1B, 0x1B])
  }

  // MARK: Consent and typing

  func testAsksForTheCodeBeforeTheScreen() async throws {
    amt.withState {
      $0.objects["IPS_OptInService"] = [("OptInRequired", "1"), ("OptInState", "0")]
    }
    let model = try await connected()
    model.openScreen()
    try await wait("the code") { model.consent == .needsCode }
    XCTAssertEqual(model.screen.phase, .idle)
    model.giveConsent(code: "000000")
    try await wait("the refusal") { model.consent == .wrongCode }
    XCTAssertEqual(model.screen.phase, .idle)
    model.giveConsent(code: FakeAMT.consentCode)
    try await wait("the picture") { model.screen.image != nil }
    XCTAssertNil(model.consent)
  }

  func testCancelledConsentOpensNothing() async throws {
    amt.withState {
      $0.objects["IPS_OptInService"] = [("OptInRequired", "1"), ("OptInState", "0")]
    }
    let model = try await connected()
    model.openScreen()
    model.windowClosed(.screen)
    try await wait("the end of the request") {
      amt.withState { $0.calls.contains("CancelOptIn IPS_OptInService") }
    }
    XCTAssertNil(model.consent)
    XCTAssertEqual(model.screen.phase, .idle)
  }

  func testConsoleTakesTextAndReconnects() async throws {
    let model = try await connected()
    model.openConsole()
    func first() -> String { String(model.console.terminal.screen[0].map(\.character)) }
    XCTAssertTrue(model.console.isSilent)
    try await wait("the greeting") { first().hasPrefix("fake login: ") }
    XCTAssertFalse(model.console.isSilent)
    model.console.type("me\n")
    try await wait("the echo") { first().hasPrefix("fake login: me") }
    XCTAssertEqual(amt.withState { $0.consoleInput }, Array("me\r".utf8))
    XCTAssertEqual(model.screen.phase, .idle)

    amt.disconnectScreens()
    try await wait("reconnecting") { model.console.phase != .live }
    try await wait("the console again") { model.console.phase == .live }
    model.windowClosed(.console)
    XCTAssertEqual(model.console.phase, .idle)
  }

  func testConsoleAsksForConsentOnlyWhenEverythingNeedsIt() async throws {
    amt.withState {
      $0.objects["IPS_OptInService"] = [("OptInRequired", "1"), ("OptInState", "0")]
    }
    let model = try await connected()
    model.openConsole()
    XCTAssertNil(model.consent)
    model.windowClosed(.console)
    amt.withState {
      $0.objects["IPS_OptInService"] = [("OptInRequired", "4294967295"), ("OptInState", "0")]
    }
    await model.refresh()
    model.openConsole()
    try await wait("the code") { model.consent == .needsCode }
    XCTAssertEqual(model.console.phase, .idle)
    model.giveConsent(code: FakeAMT.consentCode)
    try await wait("the console") { model.console.phase == .live }
    XCTAssertEqual(model.screen.phase, .idle)
  }

  func testReadsDetailsWhenTheirTabOpens() async throws {
    let model = try await connected()
    XCTAssertNil(model.hardware)
    model.tab = .hardware
    await model.loadDetails()
    XCTAssertEqual(model.hardware?.maker, "Fake Computers")
    model.tab = .logs
    await model.loadDetails()
    XCTAssertEqual(model.events?.count, 4)
    model.disconnect()
    XCTAssertNil(model.hardware)
    XCTAssertNil(model.events)
    XCTAssertEqual(model.tab, .overview)
  }

  func testAWindowConnectsByItself() async throws {
    try await connected().disconnect()
    let model = model()
    model.windowOpened(.screen)
    try await wait("a connection") { model.phase == .connected }
    // As the window does when that changes
    model.windowOpened(.screen)
    try await wait("the screen") { model.screen.phase == .live && model.screen.image != nil }
    model.disconnect()
    XCTAssertNotNil(model.screen.seen, "The last picture stays")
    model.password = FakeAMT.password
    model.host = "localhost"
    model.connect()
    XCTAssertNil(model.screen.seen, "But not for another address")
    model.disconnect()
  }

  func testAWindowNeverAnswersForThePerson() async throws {
    try await connected().disconnect()
    let model = model()
    model.doNotDisturb = true
    model.windowOpened(.screen)
    XCTAssertEqual(model.phase, .signedOut)
    model.doNotDisturb = false
    passwords.saved = [:]
    model.password = ""
    model.windowOpened(.screen)
    XCTAssertEqual(model.phase, .signedOut)
  }

  func testShortcutsConnectAndLeaveThingsAsTheyWere() async throws {
    try await connected().disconnect()
    let library = library()
    let model = library.computers[0]
    let power = try await library.withComputer(model.id) { $0.status.power }
    XCTAssertEqual(power, .on)
    XCTAssertEqual(model.phase, .signedOut)
    try await library.power(model.id, .forceOff)
    let after = try await library.withComputer(model.id) { $0.status.power }
    XCTAssertEqual(after, .off)
    model.doNotDisturb = true
    do {
      try await library.power(model.id, .on)
      XCTFail("It must be left alone")
    } catch { XCTAssertTrue(error.localizedDescription.contains("Do Not Disturb")) }
  }

  func testTypesText() async throws {
    let model = try await connected()
    model.openScreen()
    try await wait("the picture") { model.screen.phase == .live }
    model.screen.type("aB\né", as: .us)
    try await wait("the keys") { amt.withState { $0.input.count } == 6 }
    // Each is pressed and let go, and é is left out
    XCTAssertEqual(
      amt.withState { $0.input.map { UInt32($0[6]) << 8 | UInt32($0[7]) } },
      [0x61, 0x61, 0x42, 0x42, Key.enter, Key.enter])
  }
}

private struct Unexpected: Error {
  let what: String
}
