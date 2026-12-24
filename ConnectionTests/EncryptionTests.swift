import AMTKit
import FakeAMT
import XCTest

final class EncryptionTests: XCTestCase {
  private var amt: FakeAMT!

  override func setUpWithError() throws { amt = try FakeAMT(identity: try FakeIdentity.make()) }
  override func tearDown() { amt.stop() }

  private let credentials = Credentials(username: FakeAMT.username, password: FakeAMT.password)

  private func client(_ trusted: CertificateFingerprint?) throws -> AMTClient {
    try AMTClient(
      host: "127.0.0.1", port: amt.httpPort, credentials: credentials,
      security: .tls(trusting: trusted))
  }

  private func fingerprint(_ client: AMTClient) async throws -> CertificateFingerprint? {
    do {
      _ = try await client.power()
      return nil
    } catch AMTError.untrusted(let fingerprint) { return fingerprint }
  }

  private func firstEvent(_ trusted: CertificateFingerprint?) async -> ScreenConnection.Event? {
    let (events, continuation) = AsyncStream.makeStream(of: ScreenConnection.Event.self)
    let connection = ScreenConnection(
      host: "127.0.0.1", port: amt.redirectionPort, credentials: credentials,
      security: .tls(trusting: trusted)
    ) { continuation.yield($0) }
    connection.start()
    defer { connection.stop() }
    for await event in events { return event }
    return nil
  }

  func testOnlyTheTrustedCertificateIsAccepted() async throws {
    let asked = try await fingerprint(client(nil))
    let trusted = try XCTUnwrap(asked, "Accepted a certificate nobody vouched for")
    XCTAssertEqual(trusted.description.count, 95)
    let power = try await client(trusted).power()
    XCTAssertEqual(power, .on)
    let other = try await fingerprint(client(CertificateFingerprint("00")))
    XCTAssertEqual(other, trusted)
  }

  func testTheScreenChecksTheCertificateToo() async throws {
    let asked = try await fingerprint(client(nil))
    let trusted = try XCTUnwrap(asked)
    guard case .connected = await firstEvent(trusted) else { return XCTFail("Not connected") }
    for wrong in [nil, CertificateFingerprint("00")] {
      guard case .closed(.untrusted(trusted)) = await firstEvent(wrong) else {
        return XCTFail("Went on with the wrong certificate")
      }
    }
  }

  /// Firmware may offer only old ciphers, without forward secrecy, or only new ones. Reaching the
  /// certificate means that one was agreed on.
  func testOldAndNewCiphers() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func openssl(_ arguments: String) throws -> Process {
      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/openssl")
      process.arguments = arguments.split(separator: " ").map(String.init)
      process.currentDirectoryURL = folder
      process.standardInput = Pipe()
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      return process
    }
    try openssl("req -x509 -newkey rsa:2048 -nodes -subj /CN=old -keyout k -out c").waitUntilExit()
    for (index, cipher) in ["AES128-SHA", "AES256-GCM-SHA384", "ECDHE-RSA-AES256-GCM-SHA384"]
      .enumerated()
    {
      let port = 47_310 + index
      let server = try openssl(
        "s_server -accept \(port) -key k -cert c -tls1_2 -cipher \(cipher) -quiet")
      defer { server.terminate() }
      for _ in 0..<50
      where await PortCheck.answer(host: "127.0.0.1", port: port, within: 1) != .open {
        try await Task.sleep(for: .milliseconds(50))
      }
      let client = try AMTClient(
        host: "127.0.0.1", port: port, credentials: credentials, security: .tls(trusting: nil))
      let fromClient = try await fingerprint(client)
      XCTAssertNotNil(fromClient, "Management, \(cipher)")
      let (events, continuation) = AsyncStream.makeStream(of: ScreenConnection.Event.self)
      let screen = ScreenConnection(
        host: "127.0.0.1", port: port, credentials: credentials, security: .tls(trusting: nil)
      ) { continuation.yield($0) }
      screen.start()
      var iterator = events.makeAsyncIterator()
      guard case .closed(.untrusted) = await iterator.next() else {
        XCTFail("Screen, \(cipher)")
        continue
      }
    }
  }

  func testPortCheck() async {
    let port = amt.httpPort
    let open = await PortCheck.answer(host: "127.0.0.1", port: port)
    XCTAssertEqual(open, .open)
    guard case .closed = await PortCheck.answer(host: "127.0.0.1", port: 1) else {
      return XCTFail("Nothing listens on port 1")
    }
  }
}
