import Foundation

/// A saved computer. The password isn't in here: see `Keychain`.
struct Computer: Codable, Equatable, Identifiable {
  static let demoID = UUID(uuidString: "00000000-0000-0000-0000-0000000000DE")!

  var id = UUID()
  var name = ""
  var host = ""
  var username = "admin"
  var remembersPassword = true
  /// What was settled about encryption: a certificate's fingerprint, "system" for one that the
  /// Mac trusts by itself, or "plain" for none
  var trust: String?
  /// The app leaves the computer alone. Optional, since earlier versions didn't save it.
  var doNotDisturb: Bool?
  /// A `KeyboardLayout`, as text so that an unknown one doesn't make the list unreadable
  var layout: String?

  var isSaved: Bool { !host.isEmpty && !isDemo }
  var isDemo: Bool { id == Self.demoID }

  func hasSameSignIn(as other: Computer) -> Bool {
    host == other.host && username == other.username
  }
}
