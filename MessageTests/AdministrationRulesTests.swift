import AMTKit
import XCTest

final class AdministrationRulesTests: XCTestCase {
  func testPasswords() {
    let isFine = { AMTAccount.problem(withPassword: $0) == nil }
    XCTAssertTrue(isFine("Abcdef1!"))
    for wrong in [
      "Abcde1!", "abcdef1!", "ABCDEF1!", "Abcdefg!", "Abcdefg1", "Abcdef1_", "Abcdef1:!",
      "Abcdef1 !", "Äbcdef1!", "Aa1!" + String(repeating: "a", count: 29),
    ] { XCTAssertFalse(isFine(wrong), wrong) }
  }

  func testNames() {
    XCTAssertNil(AMTAccount.problem(withName: "helper"))
    for wrong in ["", "$$own", "a b", "a:b", "seventeen-letters"] {
      XCTAssertNotNil(AMTAccount.problem(withName: wrong), wrong)
    }
  }

  func testAddresses() {
    func isFine(_ address: String, _ mask: String = "255.255.255.0", _ router: String = "") -> Bool
    {
      Addressing(mode: .manual, address: address, subnetMask: mask, gateway: router).problem == nil
    }
    XCTAssertTrue(isFine("192.168.1.30", "255.255.255.0", "192.168.1.1"))
    XCTAssertTrue(isFine("10.0.0.255", "255.0.0.0"))
    XCTAssertFalse(isFine("192.168.1.0"), "The network itself")
    XCTAssertFalse(isFine("192.168.1.255"), "Everyone")
    XCTAssertFalse(isFine("127.0.0.1"))
    XCTAssertFalse(isFine("192.168.1"))
    XCTAssertFalse(isFine("192.168.1.010"))
    XCTAssertFalse(isFine("192.168.1.30", "255.0.255.0"))
    XCTAssertFalse(isFine("192.168.1.30", "255.255.255.255"))
    XCTAssertFalse(isFine("192.168.1.30", "255.255.255.0", "192.168.2.1"), "Router out of reach")
    XCTAssertFalse(isFine("192.168.1.30", "255.255.255.0", "192.168.1.30"))
    XCTAssertNil(Addressing(mode: .automatic).problem)
  }
}
