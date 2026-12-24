import AMTKit
import AppIntents

// What Shortcuts, Spotlight and Siri can do. Power always asks first, and nothing here forces a
// computer off or changes AMT itself.

struct ComputerEntity: AppEntity {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Computer")
  static let defaultQuery = ComputerQuery()

  let id: UUID
  let name: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  @MainActor init(_ model: ComputerModel) {
    id = model.id
    name = model.title
  }
}

struct ComputerQuery: EntityQuery {
  @Dependency private var library: Library

  @MainActor func entities(for ids: [UUID]) async throws -> [ComputerEntity] {
    try await suggestedEntities().filter { ids.contains($0.id) }
  }

  @MainActor func suggestedEntities() async throws -> [ComputerEntity] {
    library.computers.filter(\.computer.isSaved).map { ComputerEntity($0) }
  }
}

extension Library {
  /// Connects if needed, and leaves things as they were afterwards
  func withComputer<T>(_ id: UUID, _ body: (ComputerModel) async throws -> T) async throws -> T {
    guard let model = self[id] else {
      throw AdministrationError("This computer was removed from KVMate.")
    }
    let wasSignedOut = model.phase == .signedOut
    try await model.connectUnattended()
    defer { if wasSignedOut, !model.isOnScreen { model.disconnect() } }
    return try await body(model)
  }

  func power(_ id: UUID, _ action: PowerAction) async throws {
    try await withComputer(id) { model in
      if action == .shutDown, !model.status.canShutDown {
        throw AdministrationError("AMT can't ask the system on \(model.title) to shut down now.")
      }
      let wakes = action == .on && model.status.power == .on && model.status.isAsleep
      do {
        try await model.administer { try await wakes ? $0.wake() : $0.perform(action) }
      } catch is CancellationError {
        throw AdministrationError("KVMate was busy with \(model.title). Try again.")
      }
    }
  }
}

struct CheckComputer: AppIntent {
  static let title: LocalizedStringResource = "Check Computer"
  static let description = IntentDescription("Says whether a computer is on.")

  @Parameter(title: "Computer") var computer: ComputerEntity
  @Dependency private var library: Library

  static var parameterSummary: some ParameterSummary { Summary("Check \(\.$computer)") }

  @MainActor func perform() async throws -> some ReturnsValue<String> & ProvidesDialog {
    let power = try await library.withComputer(computer.id) { model in
      await model.refresh()
      return model.status.powerText
    }
    return .result(value: power, dialog: "\(computer.name): \(power)")
  }
}

struct TurnOnComputer: AppIntent {
  static let title: LocalizedStringResource = "Turn On Computer"
  static let description = IntentDescription("Turns on a computer, after asking you.")

  @Parameter(title: "Computer") var computer: ComputerEntity
  @Dependency private var library: Library

  static var parameterSummary: some ParameterSummary { Summary("Turn on \(\.$computer)") }

  @MainActor func perform() async throws -> some ProvidesDialog {
    try await requestConfirmation(actionName: .turnOn, dialog: "Turn on \(computer.name)?")
    try await library.power(computer.id, .on)
    return .result(dialog: "\(computer.name) is turning on.")
  }
}

struct ShutDownComputer: AppIntent {
  static let title: LocalizedStringResource = "Shut Down Computer"
  static let description = IntentDescription(
    "Asks a computer's system to shut down properly, after asking you.")

  @Parameter(title: "Computer") var computer: ComputerEntity
  @Dependency private var library: Library

  static var parameterSummary: some ParameterSummary { Summary("Shut down \(\.$computer)") }

  @MainActor func perform() async throws -> some ProvidesDialog {
    try await requestConfirmation(
      actionName: .turnOff, dialog: "Shut down \(computer.name)? People may be using it.")
    try await library.power(computer.id, .shutDown)
    return .result(dialog: "\(computer.name) was asked to shut down.")
  }
}

struct OpenComputerScreen: AppIntent {
  static let title: LocalizedStringResource = "Open Remote Screen"
  static let description = IntentDescription("Opens a computer's remote screen in KVMate.")
  static let openAppWhenRun = true

  @Parameter(title: "Computer") var computer: ComputerEntity
  @Dependency private var library: Library

  static var parameterSummary: some ParameterSummary {
    Summary("Open the remote screen of \(\.$computer)")
  }

  @MainActor func perform() async throws -> some IntentResult {
    // Its first window may still be on its way
    for _ in 0..<50 where library.openWindow == nil {
      try await Task.sleep(for: .milliseconds(100))
    }
    library.selection = computer.id
    library.openWindow?(ScreenWindow.id, computer.id)
    return .result()
  }
}

struct KVMateShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: TurnOnComputer(),
      phrases: ["Turn on \(\.$computer) with \(.applicationName)"],
      shortTitle: "Turn On Computer", systemImageName: "power")
    AppShortcut(
      intent: CheckComputer(),
      phrases: ["Check \(\.$computer) with \(.applicationName)"],
      shortTitle: "Check Computer", systemImageName: "desktopcomputer")
    AppShortcut(
      intent: OpenComputerScreen(),
      phrases: ["Open the screen of \(\.$computer) with \(.applicationName)"],
      shortTitle: "Open Remote Screen", systemImageName: "display")
  }
}
