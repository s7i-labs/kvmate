import AMTKit
import Foundation

struct AdministrationError: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

/// Changing AMT itself. Assistants must never get any of this.
extension ComputerModel {
  /// What the Danger menu opens
  enum Danger: CaseIterable, Identifiable {
    case accounts, network, wifi, consent, features
    var id: Self { self }
  }

  /// Asks AMT something that only the Danger menu shows
  func read<T: Sendable>(_ body: (any Management) async throws -> T) async throws -> T {
    guard let client else { throw CancellationError() }
    return try await body(client)
  }

  /// Unlike `change`, the caller shows what went wrong
  func administer(_ body: (any Management) async throws -> Void) async throws {
    guard let client, !isWorking else { throw CancellationError() }
    isWorking = true
    let result: Result<Void, any Error>
    do { result = .success(try await body(client)) } catch { result = .failure(error) }
    isWorking = false
    await refresh(isOwnDoing: true)
    try result.get()
  }

  /// Whether the app itself is signed in with it
  func isOwn(_ account: AMTAccount) -> Bool {
    account.name != nil && account.name == credentials?.username
  }

  func setFeature(_ feature: RemoteFeature, isOn: Bool) async throws {
    try await administer { try await $0.setFeature(feature, isOn: isOn) }
    guard !isOn else { return }
    if feature == .screen || feature == .port { screen.stop() }
    if feature == .console || feature == .port { console.stop() }
  }

  func setPassword(_ new: String, of account: AMTAccount) async throws {
    guard isOwn(account), !computer.isDemo else {
      return try await administer { try await $0.setPassword(new, of: account) }
    }
    guard let client, !isWorking else { throw CancellationError() }
    isWorking = true
    defer { isWorking = false }
    var isConfirmed = true
    do {
      try await client.setPassword(new, of: account)
    } catch AMTError.unreachable {
      // AMT may have changed it and lost only the reply
      isConfirmed = false
    }
    let credentials = Credentials(username: username, password: new)
    let next = try makeClient(credentials, security)
    do {
      _ = try await next.status()
    } catch AMTError.wrongPassword {
      throw AdministrationError(
        isConfirmed
          ? "AMT said the password was changed, but it doesn't accept the new one. The old one may "
            + "still work." : "The connection was lost, and the password wasn't changed.")
    } catch {
      // AMT's word is enough to keep the new password
      if !isConfirmed {
        throw AdministrationError(
          "AMT stopped answering, so it isn't known whether the password was changed. Keep both "
            + "passwords, and try the new one first.")
      }
    }
    // Disconnected meanwhile, but the new password must still be saved
    if client === self.client {
      self.client = next
      self.credentials = credentials
    }
    guard remembersPassword else { return }
    do { try passwords.save(new, host: host, username: username) } catch {
      throw AdministrationError(
        "The password was changed, but it couldn't be saved in the Keychain: "
          + error.localizedDescription)
    }
  }

  /// AMT may be somewhere else afterwards. The app then disconnects and says where to look.
  func setAddressing(_ new: Addressing, from old: Addressing) async throws {
    guard let client, !isWorking else { throw CancellationError() }
    isWorking = true
    defer { isWorking = false }
    try await client.setAddressing(new)
    if computer.isDemo { return }
    let after = try? await client.addressing()
    guard client === self.client else { return }
    if let after, !after.isSameSetting(as: new) {
      throw AMTError.notApplied("its address settings are the same as before")
    }
    if new.mode == .manual, host == old.address, new.address != old.address {
      move(to: new.address)
      problem =
        "AMT was told to use \(new.address) instead of \(old.address). Connect to it there. This "
        + "can take a minute."
    } else if after == nil {
      disconnect()
      problem =
        "AMT stopped answering at \(host), so its address may have changed. Look for it with Find "
        + "Computers in the File menu."
    }
  }

  /// The same computer at another address, so what was trusted and saved goes with it
  private func move(to address: String) {
    if remembersPassword, let saved = passwords.password(host: host, username: username) {
      try? passwords.save(saved, host: address, username: username)
    }
    disconnect()
    host = address
    save { $0.host = address }
  }
}
