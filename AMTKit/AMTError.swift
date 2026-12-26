import Foundation

public enum AMTError: Error, Equatable, LocalizedError {
  case unreachable(String)
  case wrongPassword
  case invalidReply
  /// Something on the remote screen's connection, with what it was. Never holds secrets.
  case unreadable(String)
  case refused(String)
  case http(Int)
  case methodFailed(String, code: Int)
  case notApplied(String)
  /// A new password would be readable on the network
  case needsEncryption
  /// Someone else has the remote screen open, or AMT hasn't closed the last session yet
  case busy
  case redirectionRefused(Int)
  case driveRefused(Int)
  case connectionLost(String)
  /// AMT closed the session before it sent a picture of this size
  case screenTooLarge(width: Int, height: Int)
  /// AMT opens the screen and closes it again, over and over
  case noPicture
  /// The BIOS has no Windows Recovery to start
  case noRecovery
  /// The certificate isn't the expected one, or is new. Nothing was sent.
  case untrusted(CertificateFingerprint)

  public var errorDescription: String? {
    switch self {
    case .unreachable(let reason): "Can't reach AMT: \(reason)"
    case .wrongPassword: "AMT didn't accept the username or password."
    case .invalidReply: "AMT sent a reply that this app doesn't understand."
    case .unreadable(let what): "AMT sent something that this app doesn't understand: \(what)."
    case .refused(let reason): "AMT refused the request: \(reason)"
    case .http(let status): "AMT answered with HTTP error \(status)."
    case .methodFailed(let method, let code): "AMT refused \(method) (code \(code))."
    case .notApplied(let what): "AMT accepted the change, but \(what)."
    case .needsEncryption:
      "This sends a password, so it needs an encrypted connection. This one isn't encrypted, and "
        + "nothing was sent."
    case .busy: "AMT is busy with another remote session."
    case .redirectionRefused(let code): "AMT refused the remote screen (code \(code))."
    case .driveRefused(let code):
      "AMT didn't connect the disk image as a drive (code \(code))."
    case .connectionLost(let reason): "The connection was lost: \(reason)"
    case .screenTooLarge(let width, let height):
      "The computer's screen is \(width) × \(height), which seems to be too large for its version "
        + "of AMT. Choose a lower resolution on that computer, such as 1920 × 1080."
    case .noPicture:
      "AMT opens the remote screen, but closes it before it sends a picture. It may not be able to "
        + "read what this computer shows. A lower resolution, or another display output, may help."
    case .noRecovery:
      "This computer's BIOS hasn't told AMT where Windows Recovery is, so nothing was changed."
    case .untrusted: "The computer's certificate isn't the one you trusted."
    }
  }
}
