import CryptoKit
import Foundation

/// The digest sign-in that AMT uses for both HTTP and redirection (RFC 2617, MD5, qop=auth).
/// The password itself is never sent.
struct DigestChallenge: Equatable, Sendable {
  var realm: String
  var nonce: String
  var qop: String?
  var opaque: String?

  init(realm: String, nonce: String, qop: String?, opaque: String? = nil) {
    self.realm = realm
    self.nonce = nonce
    self.qop = qop
    self.opaque = opaque
  }

  /// Reads a `WWW-Authenticate` header
  init?(header: String) {
    guard header.lowercased().hasPrefix("digest ") else { return nil }
    var fields: [String: String] = [:]
    let field = /(\w+)\s*=\s*(?:"([^"]*)"|([^\s,]+))/
    for match in header.dropFirst(7).matches(of: field) {
      fields[match.1.lowercased()] = String(match.2 ?? match.3 ?? "")
    }
    guard let realm = fields["realm"], let nonce = fields["nonce"] else { return nil }
    let offered = fields["qop"]?.split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    if let offered, !offered.contains("auth") { return nil }
    self.init(
      realm: realm, nonce: nonce, qop: offered == nil ? nil : "auth", opaque: fields["opaque"])
  }

  func response(
    _ credentials: Credentials, method: String, uri: String, count: String, cnonce: String
  ) -> String {
    let user = md5("\(credentials.username):\(realm):\(credentials.password)")
    let request = md5("\(method):\(uri)")
    guard let qop else { return md5("\(user):\(nonce):\(request)") }
    return md5("\(user):\(nonce):\(count):\(cnonce):\(qop):\(request)")
  }

  /// The `Authorization` header that answers this challenge
  func authorization(
    _ credentials: Credentials, method: String, uri: String, count: Int,
    cnonce: String = randomHex()
  ) -> String {
    let count = String(format: "%08x", count)
    let response = response(
      credentials, method: method, uri: uri, count: count, cnonce: cnonce)
    let name = credentials.username
      .replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
      .filter { !$0.isNewline }
    var header =
      "Digest username=\"\(name)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\", "
      + "response=\"\(response)\""
    if let qop { header += ", qop=\(qop), nc=\(count), cnonce=\"\(cnonce)\"" }
    if let opaque { header += ", opaque=\"\(opaque)\"" }
    return header
  }
}

func md5(_ text: String) -> String {
  md5Data(text).map { String(format: "%02x", $0) }.joined()
}

func md5Data(_ text: String) -> Data { Data(Insecure.MD5.hash(data: Data(text.utf8))) }

func randomHex() -> String {
  (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
}
