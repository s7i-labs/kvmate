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
      let nonce = amt.withState { state in
        state.nonce = "nonce-\(UInt32.random(in: 0...UInt32.max))"
        return state.nonce
      }
      return reply(
        "401 Unauthorized", "",
        "WWW-Authenticate: Digest realm=\"\(FakeAMT.realm)\", nonce=\"\(nonce)\","
          + "stale=\"false\",qop=\"auth\"\r\n")
    }
    let envelope = { (body: String) in
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        + "<s:Envelope xmlns:s=\"http://www.w3.org/2003/05/soap-envelope\" "
        + "xmlns:n=\"http://schemas.xmlsoap.org/ws/2004/09/enumeration\">"
        + "<s:Header/><s:Body>\(body)</s:Body></s:Envelope>"
    }
    if let body = amt.answer(message) {
      let whole = envelope(body)
      reply("200 OK", amt.withState { $0.damage }?(whole) ?? whole)
    } else {
      reply(
        "400 Bad Request",
        envelope(
          "<s:Fault><s:Code/><s:Reason><s:Text>Not possible here</s:Text></s:Reason></s:Fault>"))
    }
  }

  private func isSignedIn(_ head: String) -> Bool {
    guard let line = head.firstMatch(of: /(?i)authorization: (digest .+)/)?.1 else { return false }
    func field(_ name: String) -> String {
      let pattern = try! Regex("(?:^|[ ,])\(name)=\"?([^\",\r]*)", as: (Substring, Substring).self)
      return line.firstMatch(of: pattern).map { String($0.1) } ?? ""
    }
    let nonce = amt.withState { state -> String in
      if state.staleNonces > 0 {
        state.staleNonces -= 1
        return "expired"
      }
      return state.nonce
    }
    return field("nonce") == nonce
      && field("response")
        == amt.expectedResponse(
          nonce: nonce, count: field("nc"), cnonce: field("cnonce"),
          uri: "/wsman")
  }

  private func reply(_ status: String, _ body: String, _ headers: String = "") {
    let text =
      "HTTP/1.1 \(status)\r\n\(headers)Content-Type: application/soap+xml\r\n"
      + "Server: Intel(R) Active Management Technology \(amt.withState { $0.version })\r\n"
      + "Content-Length: \(body.utf8.count)\r\n\r\n\(body)"
    connection.send(content: Data(text.utf8), completion: .idempotent)
  }
}
