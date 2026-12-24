import AMTKit
import FakeAMT
import XCTest

final class SearchTests: XCTestCase {
  func testFindsOnlyWhatListensAndSendsNothing() async throws {
    let amt = try FakeAMT()
    defer { amt.stop() }
    // Nothing listens on the second address, and more are asked than fit at once
    let addresses = ["127.0.0.1"] + [String](repeating: "127.0.0.2", count: 60)
    var found: [String] = []
    for await address in NetworkSearch.search(addresses, ports: [amt.httpPort, 1]) {
      found.append(address)
    }
    XCTAssertEqual(found, ["127.0.0.1"])
    XCTAssertEqual(amt.withState { $0.calls }, [])
  }
}
