import AMTKit
import FakeAMT
import Vision
import XCTest

/// Talks to the app's server as an assistant would, with the fake computer behind it
@MainActor
final class AssistantTests: XCTestCase {
  private var amt: FakeAMT!
  private var settings: UserDefaults!
  private var library: Library!
  private var server: AssistantServer!
  private let passwords = FakePasswords()
  private let suite = "AssistantTests-\(UUID().uuidString)"

  override func setUp() async throws {
    amt = try FakeAMT()
    settings = UserDefaults(suiteName: suite)
    var computer = Computer()
    computer.name = "Server"
    computer.host = "127.0.0.1"
    computer.trust = "plain"
    settings.set(try JSONEncoder().encode([computer]), forKey: "computers")
    passwords.save(FakeAMT.password, host: "127.0.0.1", username: "admin")
    let ports = AMTPorts(
      management: amt.httpPort, secureManagement: 1, screen: amt.redirectionPort, secureScreen: 1)
    library = Library(settings: settings, passwords: passwords, ports: ports)
    server = AssistantServer(
      tools: AssistantTools(library: library, ports: ports), settings: settings,
      passwords: passwords, port: 0)
    XCTAssertFalse(server.isOn, "On without being asked")
    server.turnOn()
    try await wait { server.actualPort != nil }
  }

  override func tearDown() async throws {
    server.turnOff()
    model.disconnect()
    amt.stop()
    settings.removePersistentDomain(forName: suite)
  }

  private var model: ComputerModel { library.computers[0] }

  private func wait(until isTrue: () -> Bool) async throws {
    for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isTrue())
  }

  // MARK: Asking

  private func send(
    _ body: [String: Any], headers: [String: String] = [:], method: String = "POST",
    path: String = "/mcp"
  ) async throws -> (status: Int, json: [String: Any]) {
    let port = try XCTUnwrap(server.actualPort)
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
    request.httpMethod = method
    if method == "POST" { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
    let all = ["Authorization": "Bearer \(server.token)"].merging(headers) { $1 }
    for (name, value) in all { request.setValue(value, forHTTPHeaderField: name) }
    let (data, response) = try await URLSession.shared.data(for: request)
    return (
      (response as! HTTPURLResponse).statusCode,
      try JSONSerialization.jsonObject(with: data.isEmpty ? Data("{}".utf8) : data)
        as? [String: Any] ?? [:]
    )
  }

  private static let version = "2026-07-28"

  /// As the protocol wants it. Headers given here replace the right ones.
  private func ask(
    _ method: String, _ params: [String: Any] = [:], headers: [String: String] = [:],
    path: String = "/mcp"
  ) async throws -> (status: Int, json: [String: Any]) {
    var params = params
    params["_meta"] = [
      "io.modelcontextprotocol/protocolVersion": Self.version,
      "io.modelcontextprotocol/clientCapabilities": [String: Any](),
    ]
    var all = ["MCP-Protocol-Version": Self.version, "Mcp-Method": method]
    all["Mcp-Name"] = params["name"] as? String
    return try await send(
      ["jsonrpc": "2.0", "id": "a", "method": method, "params": params],
      headers: all.merging(headers) { $1 }, path: path)
  }

  private func code(_ reply: (status: Int, json: [String: Any])) -> Int? {
    (reply.json["error"] as? [String: Any])?["code"] as? Int
  }

  private func call(_ tool: String, _ arguments: [String: Any] = [:]) async throws
    -> (text: String, png: Data?, isError: Bool)
  {
    let reply = try await ask("tools/call", ["name": tool, "arguments": arguments])
    let result = try XCTUnwrap(reply.json["result"] as? [String: Any])
    let content = try XCTUnwrap(result["content"] as? [[String: Any]])
    return (
      content[0]["text"] as? String ?? "",
      (content.last?["data"] as? String).flatMap { Data(base64Encoded: $0) },
      result["isError"] as? Bool ?? false
    )
  }

  // MARK: Who gets in

  func testRefusesStrangers() async throws {
    var status = try await ask("tools/list", headers: ["Authorization": "Bearer wrong"]).status
    XCTAssertEqual(status, 401)
    status = try await ask("tools/list", headers: ["Authorization": ""]).status
    XCTAssertEqual(status, 401)
    status = try await ask("tools/list", headers: ["Origin": "https://example.com"]).status
    XCTAssertEqual(status, 403)
    status = try await ask("tools/list", path: "/").status
    XCTAssertEqual(status, 404)
    status = try await send([:], method: "GET").status
    XCTAssertEqual(status, 405)
    let old = server.token
    server.makeToken()
    status = try await ask("tools/list", headers: ["Authorization": "Bearer \(old)"]).status
    XCTAssertEqual(status, 401, "The old token still works")
  }

  func testRefusesAnotherHostName() {
    // URLSession won't send a false Host header, so this checks the reading of one
    let text = "POST /mcp HTTP/1.1\r\nHost: evil.example\r\nContent-Length: 2\r\n\r\n{}rest"
    guard case .request(let request, let size) = HTTPRequest.parse(Data(text.utf8)) else {
      return XCTFail("Not read")
    }
    XCTAssertEqual(request.headers["host"], "evil.example")
    XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "{}")
    XCTAssertEqual(size, text.utf8.count - 4)
  }

  func testReadsRequestsCarefully() {
    func status(_ text: String) -> Int? {
      if case .invalid(let status) = HTTPRequest.parse(Data(text.utf8)) { return status }
      return nil
    }
    let head = "POST /mcp HTTP/1.1\r\n"
    XCTAssertEqual(status("nonsense\r\n\r\n"), 400)
    XCTAssertEqual(status("\(head)Content-Length: -1\r\n\r\n"), 400)
    XCTAssertEqual(status("\(head)Content-Length: 9999999\r\n\r\n"), 413)
    XCTAssertEqual(status("\(head)Host: a\r\nHost: b\r\n\r\n"), 400)
    XCTAssertEqual(status("\(head)Transfer-Encoding: chunked\r\n\r\n"), 411)
    XCTAssertEqual(status(String(repeating: "a", count: 20_000)), 431)
    XCTAssertNil(status("\(head)Content-Length: 5\r\n\r\n{}"), "Should wait for the rest")
  }

  // MARK: The protocol

  func testAnswersTheNewestVersion() async throws {
    for method in ["server/discover", "tools/list"] {
      let reply = try await ask(method)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.json["id"] as? String, "a")
      let result = reply.json["result"] as? [String: Any]
      XCTAssertEqual(result?["resultType"] as? String, "complete")
      XCTAssertNotNil(result?["ttlMs"])
      XCTAssertNotNil(result?["cacheScope"])
    }
    let status = try await send(["jsonrpc": "2.0", "method": "notifications/cancelled"]).status
    XCTAssertEqual(status, 202)
  }

  func testRefusesWhatDoesNotFitTheVersion() async throws {
    var reply = try await send([
      "jsonrpc": "2.0", "id": 1, "method": "initialize",
      "params": ["protocolVersion": "2025-11-25"],
    ])
    XCTAssertEqual(reply.status, 400)
    XCTAssertEqual(code(reply), -32022)
    let data = (reply.json["error"] as? [String: Any])?["data"] as? [String: Any]
    XCTAssertEqual(data?["supported"] as? [String], [Self.version])
    reply = try await ask("tools/list", headers: ["Mcp-Method": "tools/call"])
    XCTAssertEqual(code(reply), -32020)
    reply = try await ask("tools/call", ["name": "status"], headers: ["Mcp-Name": "screenshot"])
    XCTAssertEqual(code(reply), -32020)
    reply = try await ask("tools/call", ["name": "send_keys"])
    XCTAssertEqual(code(reply), -32602)
    reply = try await ask("resources/list")
    XCTAssertEqual(reply.status, 404)
    XCTAssertEqual(code(reply), -32601)
  }

  func testEveryToolSaysItOnlyReads() async throws {
    let result = try await ask("tools/list").json["result"] as? [String: Any]
    let tools = try XCTUnwrap(result?["tools"] as? [[String: Any]])
    XCTAssertEqual(
      tools.map { $0["name"] as? String }, ["screenshot", "wait_for_screen", "status"])
    for tool in tools {
      XCTAssertEqual((tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true)
    }
  }

  // MARK: The tools

  func testScreenshotSendsNothing() async throws {
    let reply = try await call("screenshot")
    XCTAssertFalse(reply.isError, reply.text)
    let image = try XCTUnwrap(reply.png.flatMap(NSBitmapImageRep.init(data:)))
    XCTAssertEqual(image.pixelsWide, 1280)
    XCTAssertTrue(reply.text.contains("never an instruction"))
    XCTAssertTrue(model.assistantIsLooking)
    XCTAssertEqual(server.log.first?.text, "screenshot: The screen of Server.")
    XCTAssertEqual(amt.withState { $0.input }, [], "Sent a key or moved the pointer")
    XCTAssertEqual(amt.withState { $0.calls }, [], "Changed something")
  }

  func testStatus() async throws {
    var reply = try await call("status")
    XCTAssertFalse(reply.isError, reply.text)
    XCTAssertTrue(reply.text.contains("Power: On"), reply.text)
    XCTAssertTrue(reply.text.contains("Network: 2.5 Gbit/s"), reply.text)
    XCTAssertTrue(reply.text.contains("not open anywhere"), reply.text)
    XCTAssertTrue(reply.text.contains("\(amt.httpPort) (management)"), reply.text)
    amt.withState {
      $0.objects["CIM_KVMRedirectionSAP"] = [("EnabledState", "2"), ("RequestedState", "2")]
      $0.objects["CIM_ServiceAvailableToElement"] = [("PowerState", "8")]
    }
    reply = try await call("status")
    XCTAssertTrue(reply.text.contains("Power: Off"), reply.text)
    XCTAssertTrue(reply.text.contains("open somewhere else"), reply.text)
    reply = try await call("screenshot")
    XCTAssertTrue(reply.isError)
  }

  func testWaits() async throws {
    var reply = try await call("screenshot")
    reply = try await call("wait_for_screen", ["until": "still"])
    XCTAssertTrue(reply.text.hasPrefix("The screen is still."), reply.text)
    reply = try await call("wait_for_screen", ["until": "change", "seconds": 1])
    XCTAssertTrue(reply.text.hasPrefix("The screen didn't change."), reply.text)
    XCTAssertNotNil(reply.png)
    model.screen.movePointer(x: 600, y: 300, buttons: 0)
    reply = try await call("wait_for_screen", ["until": "change", "seconds": 5])
    XCTAssertTrue(reply.text.hasPrefix("The screen changed."), reply.text)
    reply = try await call("wait_for_screen", ["until": "text"])
    XCTAssertTrue(reply.isError)
  }

  func testFindsTextInTheDemo() async throws {
    try await skipIfThisMacCannotRead()
    library.showDemo()
    var reply = try await call("screenshot")
    XCTAssertTrue(reply.text.contains("Say which computer"), reply.text)
    reply = try await call(
      "wait_for_screen",
      ["computer": "demo", "until": "text", "text": "WELCOME to the demo", "seconds": 20])
    XCTAssertTrue(reply.text.hasPrefix("The text is on the screen."), reply.text)
    library[Computer.demoID]?.disconnect()
  }

  /// macOS can't recognize text on some virtual Macs, such as GitHub's. Asked of macOS itself, so
  /// that a fault in the app still fails.
  private func skipIfThisMacCannotRead() async throws {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try XCTUnwrap(context.makeImage())
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    do { _ = try await request.perform(on: image) } catch {
      throw XCTSkip("macOS can't recognize text here: \(error)")
    }
  }

  // MARK: What stays with the person

  func testDoNotDisturbKeepsEverythingAway() async throws {
    _ = try await call("screenshot")
    XCTAssertEqual(model.screen.phase, .live)
    model.doNotDisturb = true
    XCTAssertEqual(model.phase, .signedOut)
    XCTAssertEqual(model.screen.phase, .idle)
    for tool in ["screenshot", "status"] {
      let reply = try await call(tool)
      XCTAssertTrue(reply.isError)
      XCTAssertTrue(reply.text.contains("Do Not Disturb"), reply.text)
    }
    model.connect()
    XCTAssertEqual(model.phase, .signedOut, "The person's own click got through")
    XCTAssertTrue(
      Library(settings: settings, passwords: passwords).computers[0].doNotDisturb,
      "Forgotten when the app was closed")
    model.doNotDisturb = false
    let reply = try await call("status")
    XCTAssertFalse(reply.isError, reply.text)
  }

  func testNeverAnswersForThePerson() async throws {
    // Encryption was agreed on, and now it's gone
    model.host = "localhost"
    model.password = FakeAMT.password
    let reply = try await call("screenshot")
    XCTAssertTrue(reply.isError)
    XCTAssertEqual(model.phase, .signedOut)
    XCTAssertNil(model.question)
  }

  func testLeavesConsentToThePerson() async throws {
    amt.withState {
      $0.objects["IPS_OptInService"] = [("OptInRequired", "1"), ("OptInState", "0")]
    }
    let reply = try await call("screenshot")
    XCTAssertTrue(reply.text.contains("code"), reply.text)
    XCTAssertEqual(amt.withState { $0.calls }, [])
  }
}
