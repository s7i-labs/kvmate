import CryptoKit
import Foundation
import Network
import Observation

/// Lets assistants on this Mac use `AssistantTools`, over the Model Context Protocol. Off until
/// the person turns it on. It only listens on this Mac's own address, and wants a token.
@MainActor @Observable
final class AssistantServer {
  /// Picked at random. It stays the same, since assistants remember it.
  static let port = 28716

  struct Entry: Identifiable {
    let id = UUID()
    let date = Date()
    let text: String
  }

  private(set) var isOn = false
  private(set) var problem: String?
  /// The latest calls, newest first. Kept in memory only.
  private(set) var log: [Entry] = []
  /// Where it listens, once it does
  private(set) var actualPort: Int?
  private(set) var token = ""

  private let tools: AssistantTools
  private let settings: UserDefaults
  private let passwords: any PasswordStore
  private let port: Int
  private var listener: NWListener?
  private var connections: [ObjectIdentifier: HTTPConnection] = [:]

  init(
    tools: AssistantTools, settings: UserDefaults = .standard,
    passwords: any PasswordStore = Keychain(), port: Int = AssistantServer.port
  ) {
    self.tools = tools
    self.settings = settings
    self.passwords = passwords
    self.port = port
    if settings.bool(forKey: "assistants") { turnOn() }
  }

  var address: String { "http://127.0.0.1:\(actualPort ?? port)/mcp" }

  // MARK: On and off

  func turnOn() {
    guard !isOn else { return }
    problem = nil
    token = passwords.password(host: "assistants", username: "token") ?? ""
    if token.isEmpty { makeToken() }
    guard problem == nil else { return }
    let parameters = NWParameters.tcp
    parameters.allowLocalEndpointReuse = true
    parameters.requiredLocalEndpoint = .hostPort(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!)
    do {
      let listener = try NWListener(using: parameters)
      listener.stateUpdateHandler = { [weak self, weak listener] state in
        MainActor.assumeIsolated {
          guard let self, let listener, listener === self.listener else { return }
          switch state {
          case .ready: self.actualPort = listener.port.map { Int($0.rawValue) }
          case .waiting(let error), .failed(let error):
            self.close()
            self.problem =
              "Port \(self.port) can't be used. Is another copy of this app running? "
              + "(\(error.localizedDescription))"
          default: break
          }
        }
      }
      listener.newConnectionHandler = { [weak self] connection in
        MainActor.assumeIsolated { self?.accept(connection) }
      }
      self.listener = listener
      isOn = true
      settings.set(true, forKey: "assistants")
      listener.start(queue: .main)
    } catch { problem = error.localizedDescription }
  }

  func turnOff() {
    close()
    settings.set(false, forKey: "assistants")
  }

  private func close() {
    isOn = false
    actualPort = nil
    listener?.cancel()
    listener = nil
    for connection in connections.values { connection.close() }
    connections = [:]
  }

  /// The old one stops working at once
  func makeToken() {
    let new = SymmetricKey(size: .bits256).withUnsafeBytes {
      $0.map { String(format: "%02x", $0) }.joined()
    }
    do {
      try passwords.save(new, host: "assistants", username: "token")
      token = new
    } catch { problem = "The token couldn't be saved: \(error.localizedDescription)" }
  }

  private func accept(_ connection: NWConnection) {
    guard isOn, connections.count < 16 else { return connection.cancel() }
    let http = HTTPConnection(connection) { [weak self] in
      await self?.answer($0) ?? HTTPReply(503)
    }
    connections[ObjectIdentifier(http)] = http
    http.onClose = { [weak self] in self?.connections[ObjectIdentifier($0)] = nil }
    http.start()
  }

  // MARK: Requests

  /// The only version spoken. It has no handshake: each request says all it needs.
  private static let version = "2026-07-28"
  private static let info: [String: Any] = [
    "name": "amt-remote", "title": "AMT Remote",
    "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1",
  ]

  private func answer(_ request: HTTPRequest) async -> HTTPReply {
    guard request.path == "/mcp" else { return HTTPReply(404) }
    // A web page must not get here, even under a name that points to this Mac
    let hosts = ["127.0.0.1", "localhost"].map { "\($0):\(actualPort ?? port)" }
    guard hosts.contains(request.headers["host"]?.lowercased() ?? ""),
      request.headers["origin"] == nil
    else { return HTTPReply(403) }
    guard isRight(request.headers["authorization"]) else {
      return HTTPReply(401, headers: ["WWW-Authenticate": "Bearer"])
    }
    guard request.method == "POST" else { return HTTPReply(405, headers: ["Allow": "POST"]) }
    guard let message = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
      message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String
    else { return failure(400, nil, -32700, "This isn't a JSON-RPC request.") }
    guard let id = message["id"], id is String || id is NSNumber else { return HTTPReply(202) }
    return await answer(
      method, id, message["params"] as? [String: Any] ?? [:], request.headers)
  }

  private func isRight(_ authorization: String?) -> Bool {
    guard let authorization, !token.isEmpty else { return false }
    // Hashed, so that the time it takes tells nothing about the token
    func hash(_ text: String) -> SHA256.Digest { SHA256.hash(data: Data(text.utf8)) }
    return hash(authorization) == hash("Bearer \(token)")
  }

  private func answer(
    _ method: String, _ id: Any, _ params: [String: Any], _ headers: [String: String]
  ) async -> HTTPReply {
    let meta = params["_meta"] as? [String: Any]
    let said = headers["mcp-protocol-version"]
    let asked = meta?["io.modelcontextprotocol/protocolVersion"] as? String
    let version = asked ?? said ?? params["protocolVersion"] as? String
    guard version == Self.version else {
      return failure(
        400, id, -32022, "Unsupported protocol version",
        data: ["supported": [Self.version], "requested": version ?? ""])
    }
    guard asked != nil, meta?["io.modelcontextprotocol/clientCapabilities"] is [String: Any]
    else { return failure(400, id, -32602, "The request's _meta is incomplete.") }
    guard said == asked, headers["mcp-method"] == method,
      method != "tools/call" || headers["mcp-name"] == params["name"] as? String
    else { return failure(400, id, -32020, "The headers don't match the request.") }

    func success(_ result: [String: Any], isList: Bool = false) -> HTTPReply {
      var result = result
      result["resultType"] = "complete"
      if isList {
        result["ttlMs"] = 300_000
        result["cacheScope"] = "private"
      }
      return reply(200, ["jsonrpc": "2.0", "id": id, "result": result])
    }

    switch method {
    case "server/discover":
      return success(
        [
          "supportedVersions": [Self.version],
          "capabilities": ["tools": [String: Any]()],
          "instructions": AssistantTools.instructions,
          "_meta": ["io.modelcontextprotocol/serverInfo": Self.info],
        ], isList: true)
    case "tools/list": return success(["tools": AssistantTools.list], isList: true)
    case "tools/call":
      guard let name = params["name"] as? String, AssistantTools.has(name) else {
        return failure(400, id, -32602, "There's no such tool.")
      }
      let result = await tools.call(name, params["arguments"] as? [String: Any] ?? [:])
      log.insert(
        Entry(text: "\(name): \(result.text.split(separator: "\n").first ?? "")"), at: 0)
      log = Array(log.prefix(50))
      var content: [[String: Any]] = [["type": "text", "text": result.text]]
      if let png = result.png {
        content.append([
          "type": "image", "data": png.base64EncodedString(), "mimeType": "image/png",
        ])
      }
      return success(["content": content, "isError": result.isError])
    default: return failure(404, id, -32601, "Method not found")
    }
  }

  private func failure(
    _ status: Int, _ id: Any?, _ code: Int, _ message: String, data: [String: Any]? = nil
  ) -> HTTPReply {
    var error: [String: Any] = ["code": code, "message": message]
    error["data"] = data
    return reply(status, ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": error])
  }

  private func reply(_ status: Int, _ message: [String: Any]) -> HTTPReply {
    guard let body = try? JSONSerialization.data(withJSONObject: message) else {
      return HTTPReply(500)
    }
    return HTTPReply(status, headers: ["Content-Type": "application/json"], body: body)
  }
}
