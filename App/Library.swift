import Foundation
import Observation

/// The saved computers, and which one is shown
@MainActor @Observable
final class Library {
  private(set) var computers: [ComputerModel] = []
  var selection: Computer.ID? {
    didSet { settings.set(selection?.uuidString, forKey: "selection") }
  }
  /// Waiting for the person to agree
  var removing: ComputerModel?
  /// The search for computers is on screen
  var isFinding = false
  /// The choice of a file is on screen
  var isImporting = false
  /// What came of an import
  var importNote: String?

  /// Opens a window, for what isn't a view: a window's ID, and which computer it shows
  @ObservationIgnored var openWindow: ((String, Computer.ID?) -> Void)?
  @ObservationIgnored var onNews: (ComputerModel, News) -> Void = { _, _ in }
  @ObservationIgnored var watchesEvents: () -> Bool = { false }

  let ownKeys: OwnKeys

  private let settings: UserDefaults
  private let passwords: any PasswordStore
  private let ports: AMTPorts

  init(
    settings: UserDefaults = .standard, passwords: any PasswordStore = Keychain(),
    ports: AMTPorts = AMTPorts()
  ) {
    self.settings = settings
    ownKeys = OwnKeys(settings: settings)
    self.passwords = passwords
    self.ports = ports
    let saved = settings.data(forKey: "computers")
      .flatMap { try? JSONDecoder().decode([Computer].self, from: $0) }
    for computer in saved ?? [] { append(computer) }
    if computers.isEmpty { add() }
    let last = settings.string(forKey: "selection").flatMap(UUID.init)
    selection = (self[last] ?? computers.first)?.id
  }

  func connectAll() {
    for model in computers where model.canConnectUnattended && !model.computer.isDemo {
      model.connect()
    }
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
    model.onNews = { [weak self, weak model] news in if let model { self?.onNews(model, news) } }
    model.watchesEvents = { [weak self] in self?.watchesEvents() ?? false }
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

  func importList(_ file: Result<URL, any Error>) {
    do {
      let url = try file.get()
      let isScoped = url.startAccessingSecurityScopedResource()
      defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
      let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= ComputerImport.largestFile else {
        throw ComputerImport.Problem("This file is too large to be a list of computers.")
      }
      let all = try ComputerImport.read(try Data(contentsOf: url))
      let new = all.filter { computer(at: $0.host) == nil }
      add(new)
      importNote =
        new.isEmpty
        ? "All of its computers are already here."
        : "Added \(new.count == 1 ? "1 computer" : "\(new.count) computers"). Passwords aren't "
          + "imported: enter each one when you connect."
    } catch {
      importNote = error.localizedDescription
    }
  }

  func add(_ new: [Computer]) {
    guard let first = new.first else { return }
    computers.removeAll { $0.computer.host.isEmpty && $0.host.isEmpty && $0.password.isEmpty }
    for computer in new { append(computer) }
    changed(from: first)
    selection = first.id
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
