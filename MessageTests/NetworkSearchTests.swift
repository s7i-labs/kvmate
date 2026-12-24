import XCTest

@testable import AMTKit

final class NetworkSearchTests: XCTestCase {
  private func addresses(_ name: String, _ address: UInt32, _ mask: UInt32) -> [String] {
    NetworkSearch.addresses(on: [.init(name: name, address: address, mask: mask)])
  }

  func testAsksTheNeighboursButNotThisMac() {
    let all = addresses("en0", 0xC0A8_0114, 0xFFFF_FF00)
    XCTAssertEqual(all.count, 253)
    XCTAssertEqual(all.first, "192.168.1.1")
    XCTAssertEqual(all.last, "192.168.1.254")
    XCTAssertFalse(all.contains("192.168.1.20"))
  }

  func testStaysNearInALargeNetwork() {
    let all = addresses("en0", 0x0A01_0203, 0xFF00_0000)
    XCTAssertEqual(all.count, 253)
    XCTAssertTrue(all.allSatisfy { $0.hasPrefix("10.1.2.") })
  }

  func testSmallNetwork() {
    XCTAssertEqual(addresses("en0", 0xAC10_0001, 0xFFFF_FFFC), ["172.16.0.2"])
    XCTAssertEqual(addresses("en0", 0xAC10_0001, 0xFFFF_FFFF), [])
  }

  func testLeavesOutVPNsAndPublicNetworks() {
    XCTAssertEqual(addresses("utun4", 0x0A01_0203, 0xFFFF_FF00), [])
    XCTAssertEqual(addresses("en0", 0x6440_0001, 0xFFFF_FF00), [], "Tailscale's range")
    XCTAssertEqual(addresses("en0", 0x0808_0808, 0xFFFF_FF00), [])
    XCTAssertEqual(addresses("en5", 0xA9FE_0102, 0xFFFF_0000), [])
  }

  func testAsksEachAddressOnce() {
    let network = NetworkSearch.Interface(
      name: "en0", address: 0xC0A8_0114, mask: 0xFFFF_FF00)
    let other = NetworkSearch.Interface(name: "en1", address: 0xC0A8_0115, mask: 0xFFFF_FF00)
    let all = NetworkSearch.addresses(on: [network, other])
    XCTAssertEqual(all.count, Set(all).count)
  }
}
