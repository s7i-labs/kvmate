import Foundation
import Network

/// One HTTP connection to the management service
final class FakeHTTP: @unchecked Sendable {
  private let connection: NWConnection
  private let amt: FakeAMT
  private var buffer = Data()

  init(connection: NWConnection, amt: FakeAMT) {
    self.connection = connection
    self.amt = amt
  }

  func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, end, error in
      self.buffer += data ?? Data()
      self.handleRequests()
      if end || error != nil { self.connection.cancel() } else { self.receive() }
    }
  }

  private func handleRequests() {
    while let split = buffer.firstRange(of: Data("\r\n\r\n".utf8)) {
      let head = String(decoding: buffer[..<split.lowerBound], as: UTF8.self)
      let length = head.firstMatch(of: /(?i)content-length: *(\d+)/).flatMap { Int($0.1) } ?? 0
      guard buffer.count - (split.upperBound - buffer.startIndex) >= length else { return }
      let body = buffer[split.upperBound..<split.upperBound + length]
      let message = String(decoding: body, as: UTF8.self)
      buffer = Data(buffer[(split.upperBound + length)...])
      answer(head: head, message: message)
    }
  }

  private func answer(head: String, message: String) {
    guard isSignedIn(head) else {
      // Earlier ones stay good, since QuMesh asks for several things at once
      let nonce = "nonce-\(UInt32.random(in: 0...UInt32.max))"
      amt.withState { $0.nonces = $0.nonces.suffix(99) + [nonce] }
      return reply(
        "401 Unauthorized", "",
        "WWW-Authenticate: Digest realm=\"\(FakeAMT.realm)\", nonce=\"\(nonce)\","
          + "stale=\"false\",qop=\"auth\"\r\nConnection: close\r\n", closes: true)
    }
    // With AMT's own prefixes and header, which other viewers look for
    let uri = message.firstMatch(of: /ResourceURI>([^<]+)</)?.1 ?? ""
    let action = message.firstMatch(of: /Action>([^<]+)</)?.1 ?? ""
    let id = message.firstMatch(of: /MessageID>([^<]+)</)?.1 ?? "0"
    let envelope = { (body: String) in
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        + "<a:Envelope xmlns:a=\"http://www.w3.org/2003/05/soap-envelope\" "
        + "xmlns:b=\"http://schemas.xmlsoap.org/ws/2004/08/addressing\" "
        + "xmlns:c=\"http://schemas.dmtf.org/wbem/wsman/1/wsman.xsd\" "
        + "xmlns:n=\"http://schemas.xmlsoap.org/ws/2004/09/enumeration\" "
        + "xmlns:g=\"\(uri)\"><a:Header>"
        + "<b:To>http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous</b:To>"
        + "<b:RelatesTo>\(id)</b:RelatesTo><b:Action>\(action)Response</b:Action>"
        + "<c:ResourceURI>\(uri)</c:ResourceURI></a:Header><a:Body>\(body)</a:Body></a:Envelope>"
    }
    if let body = amt.answer(message) {
      let whole = envelope(body)
      reply("200 OK", amt.withState { $0.damage }?(whole) ?? whole)
    } else {
      reply(
        "400 Bad Request",
        envelope(
          "<a:Fault><a:Code/><a:Reason><a:Text>Not possible here</a:Text></a:Reason></a:Fault>"))
    }
  }

  private func isSignedIn(_ head: String) -> Bool {
    guard let line = head.firstMatch(of: /(?i)authorization: (digest .+)/)?.1 else { return false }
    func field(_ name: String) -> String {
      let pattern = try! Regex("(?:^|[ ,])\(name)=\"?([^\",\r]*)", as: (Substring, Substring).self)
      return line.firstMatch(of: pattern).map { String($0.1) } ?? ""
    }
    let nonce = field("nonce")
    let isKnown = amt.withState { state in
      if state.staleNonces > 0 {
        state.staleNonces -= 1
        return false
      }
      return state.nonces.contains(nonce)
    }
    return isKnown
      && field("response")
        == amt.expectedResponse(
          nonce: nonce, count: field("nc"), cnonce: field("cnonce"),
          uri: "/wsman")
  }

  private func reply(
    _ status: String, _ body: String, _ headers: String = "", closes: Bool = false
  ) {
    let text =
      "HTTP/1.1 \(status)\r\n\(headers)Content-Type: application/soap+xml\r\n"
      + "Server: Intel(R) Active Management Technology \(amt.withState { $0.version })\r\n"
      + "Content-Length: \(body.utf8.count)\r\n\r\n\(body)"
    // As AMT does after it asks for a password. MeshCommander waits for it.
    connection.send(
      content: Data(text.utf8), contentContext: closes ? .finalMessage : .defaultMessage,
      completion: .idempotent)
  }
}
