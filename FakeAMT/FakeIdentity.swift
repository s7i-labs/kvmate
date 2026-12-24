import Foundation
import Security

/// A certificate that signs itself, as AMT's does. Made anew each time, so no key is in the
/// repository, and held in memory, so none is in the Keychain.
public enum FakeIdentity {
  public static func make() throws -> SecIdentity {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "fake-amt-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let (key, certificate, both) = ("key.pem", "certificate.pem", "both.p12")
    try openssl(
      ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=fake-amt"]
        + ["-keyout", key, "-out", certificate], in: folder)
    try openssl(
      ["pkcs12", "-export", "-passout", "pass:fake", "-inkey", key, "-in", certificate]
        + ["-out", both], in: folder)
    var items: CFArray?
    let options: [CFString: Any] = [
      kSecImportExportPassphrase: "fake", kSecImportToMemoryOnly: true,
    ]
    let status = SecPKCS12Import(
      try Data(contentsOf: folder.appending(path: both)) as CFData, options as CFDictionary, &items)
    guard status == errSecSuccess, let first = (items as? [[CFString: Any]])?.first,
      let identity = first[kSecImportItemIdentity]
    else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    return identity as! SecIdentity
  }

  private static func openssl(_ arguments: [String], in folder: URL) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/openssl")
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.standardError = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 { throw CocoaError(.executableRuntimeMismatch) }
  }
}
