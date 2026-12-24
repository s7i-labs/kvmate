import Foundation
import Observation

/// The saved computers, and which one is shown
@MainActor @Observable
final class Library {
  private(set) var computers: [ComputerModel] = []
  var selection: Computer.ID?
  /// Waiting for the person to agree
  var removing: ComputerModel?
  /// The search for computers is on screen
  var isFinding = false

  private let settings: UserDefaults
  private let passwords: any PasswordStore
  private let ports: AMTPorts

  init(
    settings: UserDefaults = .standard, passwords: any PasswordStore = Keychain(),
    ports: AMTPorts = AMTPorts()
  ) {
    self.settings = settings
    self.passwords = passwords
    self.ports = ports
    let saved = settings.data(forKey: "computers")
      .flatMap { try? JSONDecoder().decode([Computer].self, from: $0) }
    for computer in saved ?? [] { append(computer) }
    if computers.isEmpty { add() }
    selection = computers.first?.id
  }

  var hasSavedComputers: Bool {
    computers.contains { !$0.computer.host.isEmpty && !$0.computer.isDemo }
  }

  subscript(id: Computer.ID?) -> ComputerModel? { computers.first { $0.id == id } }

  @discardableResult
  private func append(_ computer: Computer) -> ComputerModel {
    let model = ComputerModel(computer: computer, passwords: passwords, ports: ports) {
      [weak self] old in self?.changed(from: old)
    }
    computers.append(model)
    return model
  }

  /// Shows an empty computer to fill in, the one that is already there if there is one
  func add() {
    let empty = computers.first { $0.computer.host.isEmpty && !$0.computer.isDemo }
    selection = (empty ?? append(Computer())).id
  }

  /// The saved computer with this address
  func computer(at address: String) -> ComputerModel? {
    computers.first { $0.computer.host == address && !$0.computer.isDemo }
  }

  /// Shows the computer with this address, or an empty one with the address filled in
  func add(_ address: String) {
    if let model = computer(at: address) {
      selection = model.id
    } else {
      add()
      self[selection]?.host = address
    }
  }

  func showDemo() {
    let demo =
      self[Computer.demoID] ?? append(Computer(id: Computer.demoID, name: "Demo", host: "demo"))
    selection = demo.id
    demo.connect()
  }

  func remove(_ model: ComputerModel) {
    model.disconnect()
    let index = computers.firstIndex { $0 === model }
    computers.removeAll { $0 === model }
    changed(from: model.computer)
    if computers.isEmpty { add() }
    if selection == model.id, let index {
      selection = computers[min(index, computers.count - 1)].id
    }
  }

  private func changed(from old: Computer) {
    let all = computers.map(\.computer).filter { !$0.host.isEmpty && !$0.isDemo }
    settings.set(try? JSONEncoder().encode(all), forKey: "computers")
    // Nothing else knows about a password that no computer uses
    if !old.host.isEmpty, !old.isDemo, !all.contains(where: { $0.hasSameSignIn(as: old) }) {
      try? passwords.remove(host: old.host, username: old.username)
    }
  }
}
