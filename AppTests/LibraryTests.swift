import AMTKit
import XCTest

@MainActor
final class LibraryTests: XCTestCase {
  private var settings: UserDefaults!
  private let passwords = FakePasswords()
  private let suite = "LibraryTests-\(UUID().uuidString)"

  override func setUp() async throws { settings = UserDefaults(suiteName: suite) }
  override func tearDown() async throws { settings.removePersistentDomain(forName: suite) }

  /// Nothing answers on port 1
  private func library() -> Library {
    Library(
      settings: settings, passwords: passwords,
      ports: AMTPorts(management: 1, secureManagement: 1, screen: 1, secureScreen: 1))
  }

  private func save(_ computers: [Computer]) throws {
    settings.set(try JSONEncoder().encode(computers), forKey: "computers")
  }

  private func computer(_ host: String, trust: String? = nil) -> Computer {
    var computer = Computer()
    computer.host = host
    computer.trust = trust
    return computer
  }

  private func wait(until isTrue: () -> Bool) async throws {
    for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isTrue())
  }

  func testStartsWithAnEmptyComputer() {
    let library = library()
    XCTAssertEqual(library.computers.count, 1)
    XCTAssertEqual(library.selection, library.computers[0].id)
    XCTAssertFalse(library.hasSavedComputers)
    library.add()
    XCTAssertEqual(library.computers.count, 1, "Added a second empty one")
  }

  func testTakesOverTheComputerOfTheFirstVersion() {
    settings.set("Server", forKey: "host")
    settings.set("someone", forKey: "username")
    settings.set(["server": "AA:BB"], forKey: "security")
    passwords.save("secret", host: "Server", username: "someone")
    let model = library().computers[0]
    XCTAssertEqual(model.computer.host, "Server")
    XCTAssertEqual(model.computer.trust, "AA:BB")
    XCTAssertEqual(model.password, "secret")
  }

  func testKeepsSeveralComputersApart() throws {
    try save([computer("one", trust: "AA"), computer("two", trust: "BB")])
    passwords.save("1", host: "one", username: "admin")
    passwords.save("2", host: "two", username: "admin")
    let first = library()
    XCTAssertEqual(first.computers.map(\.password), ["1", "2"])
    first.computers[1].name = "Second"
    let next = library()
    XCTAssertEqual(next.computers.map(\.title), ["one", "Second"])
    XCTAssertEqual(next.computers.map(\.computer.trust), ["AA", "BB"])
  }

  func testRemovingForgetsThePassword() throws {
    try save([computer("one"), computer("two")])
    passwords.save("1", host: "one", username: "admin")
    passwords.save("2", host: "two", username: "admin")
    let library = library()
    library.remove(library.computers[0])
    XCTAssertEqual(passwords.saved, ["admin@two": "2"])
    XCTAssertEqual(library.selection, library.computers[0].id)
    XCTAssertEqual(self.library().computers.map(\.title), ["two"])
    library.remove(library.computers[0])
    XCTAssertEqual(library.computers.map(\.title), ["New Computer"])
    XCTAssertEqual(self.library().computers.map(\.title), ["New Computer"])
  }

  func testRemovingKeepsAPasswordThatAnotherEntryUses() throws {
    try save([computer("one"), computer("one")])
    passwords.save("1", host: "one", username: "admin")
    let library = library()
    library.remove(library.computers[0])
    XCTAssertEqual(passwords.saved, ["admin@one": "1"])
  }

  /// A certificate is trusted for one address, not for whatever is typed there next
  func testNewAddressForgetsTheTrust() async throws {
    try save([computer("127.0.0.1", trust: "AA")])
    let model = library().computers[0]
    model.host = "localhost"
    model.password = "secret"
    model.connect()
    try await wait { model.phase == .signedOut }
    XCTAssertEqual(model.computer.host, "localhost")
    XCTAssertNil(model.computer.trust)
  }

  func testDemoWorksAndIsNotSaved() async throws {
    let library = library()
    library.showDemo()
    let demo = try XCTUnwrap(library[Computer.demoID])
    try await wait { demo.phase == .connected }
    demo.openScreen()
    try await wait { demo.screen.image != nil }
    demo.screen.type("hello\n")

    await demo.perform(.shutDown)
    XCTAssertEqual(demo.status.power, .off)
    try await wait { demo.screen.phase != .live }
    await demo.perform(.on)
    try await wait { demo.screen.phase == .live }

    demo.disconnect()
    XCTAssertEqual(passwords.saved, [:])
    XCTAssertFalse(library.hasSavedComputers)
    XCTAssertNil(self.library()[Computer.demoID])
  }
}
