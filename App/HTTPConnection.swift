import Foundation
import Network

struct HTTPRequest {
  let method: String
  let path: String
  /// Names in lower case
  let headers: [String: String]
  let body: Data

  enum Parsed {
    case incomplete
    case invalid(Int)
    case request(HTTPRequest, size: Int)
  }

  static let largestHead = 16_384
  static let largestBody = 262_144

  /// Reads one request from the start of what has arrived
  static func parse(_ data: Data) -> Parsed {
    guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else {
      return data.count > largestHead ? .invalid(431) : .incomplete
    }
    var lines = String(decoding: data[..<end.lowerBound], as: UTF8.self)
      .components(separatedBy: "\r\n")
    let first = lines.removeFirst().split(separator: " ")
    guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .invalid(400) }
    var headers: [String: String] = [:]
    for line in lines {
      guard let colon = line.firstIndex(of: ":") else { return .invalid(400) }
      let name = line[..<colon].lowercased()
      // Twice the same header could mean two things to two readers
      guard headers[name] == nil || name == "accept" else { return .invalid(400) }
      headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    guard headers["transfer-encoding"] == nil else { return .invalid(411) }
    guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else {
      return .invalid(400)
    }
    guard length <= largestBody else { return .invalid(413) }
    guard data.endIndex - end.upperBound >= length else { return .incomplete }
    let bodyEnd = end.upperBound + length
    return .request(
      HTTPRequest(
        method: String(first[0]), path: String(first[1]), headers: headers,
        body: Data(data[end.upperBound..<bodyEnd])),
      size: bodyEnd - data.startIndex)
  }
}

struct HTTPReply {
  let status: Int
  let headers: [String: String]
  let body: Data

  init(_ status: Int, headers: [String: String] = [:], body: Data = Data()) {
    self.status = status
    self.headers = headers
    self.body = body
  }

  var data: Data {
    let reasons = [200: "OK", 202: "Accepted", 401: "Unauthorized", 403: "Forbidden"]
    var head = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\n"
    for (name, value) in headers { head += "\(name): \(value)\r\n" }
    return Data("\(head)Content-Length: \(body.count)\r\n\r\n".utf8) + body
  }
}

/// One connection from an assistant. Everything happens on the main queue.
@MainActor
final class HTTPConnection {
  var onClose: ((HTTPConnection) -> Void)?
  private let connection: NWConnection
  private let answer: (HTTPRequest) async -> HTTPReply
  private var buffer = Data()
  private var working: Task<Void, Never>?

  init(_ connection: NWConnection, answer: @escaping (HTTPRequest) async -> HTTPReply) {
    self.connection = connection
    self.answer = answer
  }

  func start() {
    connection.start(queue: .main)
    receive()
  }

  /// Also stops the work on a request, since nobody waits for the reply any more
  func close() {
    working?.cancel()
    connection.cancel()
    onClose?(self)
    onClose = nil
  }

  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, end, error in
      MainActor.assumeIsolated {
        self.buffer += data ?? Data()
        if end || error != nil || self.buffer.count > 2 * HTTPRequest.largestBody {
          return self.close()
        }
        self.next()
        self.receive()
      }
    }
  }

  /// One request at a time
  private func next() {
    guard working == nil else { return }
    switch HTTPRequest.parse(buffer) {
    case .incomplete: return
    case .invalid(let status):
      connection.send(
        content: HTTPReply(status).data,
        completion: .contentProcessed { _ in MainActor.assumeIsolated { self.close() } })
    case .request(let request, let size):
      buffer = Data(buffer.dropFirst(size))
      working = Task {
        let reply = await answer(request)
        guard !Task.isCancelled else { return }
        connection.send(content: reply.data, completion: .idempotent)
        working = nil
        next()
      }
    }
  }
}
