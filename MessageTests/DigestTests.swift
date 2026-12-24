import XCTest

@testable import AMTKit

final class DigestTests: XCTestCase {
  /// The example in RFC 2617, section 3.5
  func testRFCExample() throws {
    let challenge = try XCTUnwrap(
      DigestChallenge(
        header: "Digest realm=\"testrealm@host.com\", "  // scan:allow the RFC's
          + "qop=\"auth,auth-int\", "
          + "nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\", "
          + "opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""))
    XCTAssertEqual(challenge.qop, "auth")
    let header = challenge.authorization(
      Credentials(username: "Mufasa", password: "Circle Of Life"), method: "GET",
      uri: "/dir/index.html", count: 1, cnonce: "0a4f113b")
    XCTAssertTrue(header.contains("response=\"6629fae49393a05397450978507c4ef1\""), header)
    XCTAssertTrue(header.contains("nc=00000001"), header)
    XCTAssertTrue(header.contains("opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""), header)
  }

  func testReadsTheHeaderAMTSends() {
    XCTAssertEqual(
      DigestChallenge(
        header: "Digest realm=\"Digest:2D4E\", nonce=\"abc\",stale=\"false\",qop=\"auth\""),
      DigestChallenge(realm: "Digest:2D4E", nonce: "abc", qop: "auth"))
  }

  func testRejectsOtherKinds() {
    XCTAssertNil(DigestChallenge(header: "Basic realm=\"x\""))
    XCTAssertNil(DigestChallenge(header: "Digest realm=\"x\""))
    XCTAssertNil(DigestChallenge(header: "Digest realm=\"x\", nonce=\"y\", qop=\"auth-int\""))
  }

  func testCredentialsNeverPrintThePassword() {
    let credentials = Credentials(username: "admin", password: "hidden")
    var dumped = ""
    dump(credentials, to: &dumped)
    for text in ["\(credentials)", String(reflecting: credentials), dumped] {
      XCTAssertFalse(text.contains("hidden"))
    }
  }
}
