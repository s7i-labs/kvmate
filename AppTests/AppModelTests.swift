import AMTKit
import FakeAMT
import XCTest

/// Holds passwords in memory, so that tests never touch the Mac's Keychain
private final class FakePasswords: PasswordStore {
  var saved: [String: String] = [:]
  func password(host: String, username: String) -> String? { saved["\(username)@\(host)"] }
  func save(_ password: String, host: String, username: String) {
    saved["\(username)@\(host)"] = password
  }
  func remove(host: String, username: String) { saved["\(username)@\(host)"] = nil }
}

@MainActor
final class AppModelTests: XCTestCase {
  private var amt: FakeAMT!
  private var settings: UserDefaults!
  private let passwords = FakePasswords()
  private let suite = "AppModelTests-\(UUID().uuidString)"

  override func setUp() async throws {
    amt = try FakeAMT()
    settings = UserDefaults(suiteName: suite)
  }

  override func tearDown() async throws {
    amt.stop()
    settings.removePersistentDomain(forName: suite)
  }

  private func model() -> AppModel {
    AppModel(
      settings: settings, passwords: passwords,
      ports: .init(management: amt.httpPort, screen: amt.redirectionPort))
  }

  private func wait(_ what: String, until isTrue: () -> Bool) async throws {
    for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isTrue(), "Waited for: \(what)")
  }

  private func connected() async throws -> AppModel {
    let model = model()
    model.host = " 127.0.0.1 "
    model.password = FakeAMT.password
    model.connect()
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
    try await wait("the refusal") { model.phase == .signedOut }
    XCTAssertEqual(model.problem, AMTError.wrongPassword.localizedDescription)
    XCTAssertEqual(passwords.saved, [:])
  }

  func testPowerActionUpdatesTheStatus() async throws {
    let model = try await connected()
    await model.perform(.off)
    XCTAssertEqual(model.status.power, .off)
    XCTAssertNil(model.problem)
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
}
