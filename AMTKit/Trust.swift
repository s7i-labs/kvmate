import CryptoKit
import Foundation
import Network
import Security

/// How to talk to AMT. From firmware 16.1 on, it only accepts encrypted connections.
public enum ConnectionSecurity: Equatable, Sendable {
  case plain
  /// With a fingerprint, only that certificate is accepted. Without one, only a certificate
  /// that this Mac already trusts is, which AMT's own never are.
  case tls(trusting: CertificateFingerprint?)

  public var isEncrypted: Bool { self != .plain }
}

/// SHA-256 of a certificate, as in "0A:1B:…"
public struct CertificateFingerprint: Hashable, Sendable, CustomStringConvertible {
  public let description: String

  public init(_ text: String) { description = text }

  init(certificate: Data) {
    description = SHA256.hash(data: certificate).map { String(format: "%02X", $0) }
      .joined(separator: ":")
  }
}

/// Decides about the certificate of one connection, and remembers one it turned down
final class TrustCheck: @unchecked Sendable {
  private let trusted: CertificateFingerprint?
  private let lock = NSLock()
  private var turnedDown: CertificateFingerprint?

  init(_ security: ConnectionSecurity) {
    if case .tls(let trusted) = security { self.trusted = trusted } else { trusted = nil }
  }

  var rejected: CertificateFingerprint? { lock.withLock { turnedDown } }

  func accepts(_ trust: SecTrust) -> Bool {
    guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
      let certificate = chain.first
    else { return false }
    let fingerprint = CertificateFingerprint(
      certificate: SecCertificateCopyData(certificate) as Data)
    let isFine: Bool
    if let trusted {
      isFine = fingerprint == trusted
    } else {
      SecTrustSetNetworkFetchAllowed(trust, false)
      isFine = SecTrustEvaluateWithError(trust, nil)
    }
    if !isFine { lock.withLock { turnedDown = fingerprint } }
    return isFine
  }
}

extension NWParameters {
  static func amt(_ tcp: NWProtocolTCP.Options, tls check: TrustCheck?, queue: DispatchQueue)
    -> NWParameters
  {
    guard let check else { return NWParameters(tls: nil, tcp: tcp) }
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    // The system's own list has old and new ciphers. Adding a group replaces it, and breaks some.
    sec_protocol_options_set_verify_block(
      options,
      { _, trust, complete in
        complete(check.accepts(sec_trust_copy_ref(trust).takeRetainedValue()))
      }, queue)
    return NWParameters(tls: tls, tcp: tcp)
  }
}

/// Whether anything listens on a port. Sends nothing.
public enum PortCheck {
  public enum Answer: Equatable, Sendable {
    case open
    case closed(String)
  }

  public static func answer(host: String, port: Int, within seconds: Double = 5) async -> Answer {
    let queue = DispatchQueue(label: "amt-port-check")
    let connection = NWConnection(
      host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port))!,
      using: .tcp)
    let (answers, continuation) = AsyncStream.makeStream(of: Answer.self)
    let last = LastReason()
    connection.stateUpdateHandler = { state in
      switch state {
      case .ready: continuation.yield(.open)
      case .waiting(let error), .failed(let error):
        last.text = error.localizedDescription
        // Anything else may still change, such as when macOS asks about the local network
        if error == .posix(.ECONNREFUSED) { continuation.yield(.closed(last.text)) }
      default: break
      }
    }
    connection.start(queue: queue)
    queue.asyncAfter(deadline: .now() + seconds) { continuation.yield(.closed(last.text)) }
    defer { connection.cancel() }
    for await answer in answers { return answer }
    return .closed(last.text)
  }

  /// Used on the check's queue, and read after it
  private final class LastReason: @unchecked Sendable {
    private let lock = NSLock()
    private var value = "It didn't answer."
    var text: String {
      get { lock.withLock { value } }
      set { lock.withLock { value = newValue } }
    }
  }
}
