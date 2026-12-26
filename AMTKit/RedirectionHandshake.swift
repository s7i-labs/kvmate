/// Opens a session on AMT's redirection port (16994): picks the service, signs in with digest,
/// and then hands the connection over to the service's own protocol.
///
/// Ported from amt-redir-ws-0.1.0.js in MeshCentral (see NOTICE).
struct RedirectionHandshake {
  enum Service {
    case screen, serial, drive

    var start: [UInt8] {
      switch self {
      case .screen: [0x10, 0x01, 0x00, 0x00] + Array("KVMR".utf8)
      case .serial: [0x10, 0x00, 0x00, 0x00] + Array("SOL ".utf8)
      case .drive: [0x10, 0x00, 0x00, 0x00] + Array("IDER".utf8)
      }
    }
  }

  enum Step: Equatable {
    case send([UInt8])
    /// Signed in. `rest` already belongs to the service.
    case finished(rest: [UInt8])
  }

  private static let path = "/RedirectionService"
  private static let digest: UInt8 = 4

  private let service: Service
  private let credentials: Credentials
  private let cnonce: String
  private var buffer: [UInt8] = []
  private var answered = false

  init(_ service: Service, credentials: Credentials, cnonce: String = randomHex()) {
    self.service = service
    self.credentials = credentials
    self.cnonce = cnonce
  }

  mutating func receive(_ bytes: [UInt8]) throws -> [Step] {
    buffer += bytes
    var steps: [Step] = []
    while !buffer.isEmpty {
      var reader = ByteReader(buffer)
      do {
        steps.append(contentsOf: try next(&reader))
      } catch is ByteReader.NeedsMore {
        break
      }
      buffer.removeFirst(reader.position)
      if case .finished = steps.last {
        steps[steps.count - 1] = .finished(rest: buffer)
        buffer = []
      }
    }
    return steps
  }

  private mutating func next(_ reader: inout ByteReader) throws -> [Step] {
    let kind = try reader.u8()
    switch kind {
    case 0x11:  // StartRedirectionSessionReply
      let status = Int(try reader.u8())
      try reader.skip(2)
      switch status {
      case 0: break
      case 2: throw AMTError.busy
      default: throw AMTError.redirectionRefused(status)
      }
      try reader.skip(8)
      try reader.skip(Int(try reader.u8()))
      // Ask which kinds of sign-in there are
      return [.send([0x13, 0, 0, 0, 0, 0, 0, 0, 0])]
    case 0x14:  // AuthenticateSessionReply
      let status = try reader.u8()
      try reader.skip(2)
      let kind = try reader.u8()
      let length = Int(try reader.u32le())
      guard length < 4096 else { throw AMTError.unreadable("sign-in data of \(length) bytes") }
      let data = try reader.read(length)
      return try authenticate(status: status, kind: kind, data: data)
    case 0x21:  // The serial settings are accepted
      try reader.skip(22)
      return [
        .send([0x27, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0x1B, 0, 0, 0]), .finished(rest: []),
      ]
    case 0x41:  // KVM is open
      try reader.skip(7)
      return [.finished(rest: [])]
    case 0xF0:  // The session is being recorded
      return []
    default:
      throw AMTError.unreadable("sign-in message \(kind)")
    }
  }

  private mutating func authenticate(status: UInt8, kind: UInt8, data: [UInt8]) throws -> [Step] {
    if kind == 0 {
      guard data.contains(Self.digest) else { throw AMTError.redirectionRefused(Int(status)) }
      var body: [UInt8] = []
      body.append(shortString: credentials.username)
      body += [0, 0]
      body.append(shortString: Self.path)
      body += [0, 0, 0, 0]
      return [.send(message(body))]
    }
    if status == 0 {
      switch service {
      case .screen: return [.send([0x40, 0, 0, 0, 0, 0, 0, 0])]
      case .serial: return [.send(Self.serialSettings)]
      case .drive: return [.finished(rest: [])]
      }
    }
    // A second challenge means that the answer to the first was wrong
    guard status == 1, kind == Self.digest, !answered else { throw AMTError.wrongPassword }
    answered = true

    var reader = ByteReader(data)
    let challenge: DigestChallenge
    do {
      challenge = DigestChallenge(
        realm: try reader.shortString(), nonce: try reader.shortString(),
        qop: try reader.shortString())
    } catch { throw AMTError.unreadable("sign-in challenge") }
    let count = "00000002"
    let response = challenge.response(
      credentials, method: "POST", uri: Self.path, count: count, cnonce: cnonce)
    var body: [UInt8] = []
    for field in [
      credentials.username, challenge.realm, challenge.nonce, Self.path, cnonce, count, response,
      challenge.qop ?? "",
    ] {
      body.append(shortString: field)
    }
    return [.send(message(body))]
  }

  private static var serialSettings: [UInt8] {
    var message: [UInt8] = [0x20, 0, 0, 0]
    message.append(u32le: 1)
    // The largest message, then times in milliseconds: to send, on overflow, to receive, to
    // flush, and between heartbeats
    for value in [10_000, 100, 0, 10_000, 100, 0] { message.append(u16le: value) }
    return message + [0, 0, 0, 0]
  }

  private func message(_ body: [UInt8]) -> [UInt8] {
    var message: [UInt8] = [0x13, 0, 0, 0, Self.digest]
    message.append(u32le: UInt32(body.count))
    return message + body
  }
}
