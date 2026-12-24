import Foundation
import Security

/// The password's only home. The entry is called "AMT Remote" in Keychain Access.
enum Keychain {
  private static func query(host: String, username: String) -> [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: "com.shirhatti.amt-remote",
      kSecAttrAccount: "\(username)@\(host)",
    ]
  }

  static func password(host: String, username: String) -> String? {
    guard !host.isEmpty else { return nil }
    var query = query(host: host, username: username)
    query[kSecReturnData] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func save(_ password: String, host: String, username: String) throws {
    let query = query(host: host, username: username)
    let value: [CFString: Any] = [
      kSecValueData: Data(password.utf8), kSecAttrLabel: "AMT Remote",
    ]
    var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(value) { $1 } as CFDictionary, nil)
    }
    try check(status)
  }

  static func remove(host: String, username: String) throws {
    let status = SecItemDelete(query(host: host, username: username) as CFDictionary)
    if status != errSecItemNotFound { try check(status) }
  }

  private static func check(_ status: OSStatus) throws {
    if status != errSecSuccess {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
  }
}
