import AMTKit
import SwiftUI

/// What the menus act on: the computer in the front window
extension FocusedValues {
  @Entry var computer: ComputerModel?
  @Entry var asking: Binding<PowerAction?>?
  /// Only where a remote screen is in front
  @Entry var screen: ScreenModel?
}

struct AppCommands: Commands {
  let library: Library

  var body: some Commands {
    CommandGroup(replacing: .newItem) { FileItems(library: library) }
    SidebarCommands()
    // Find, for the text console
    TextEditingCommands()
    CommandGroup(before: .toolbar) { ViewItems() }
    CommandMenu("Computer") { ComputerItems(library: library) }
    CommandGroup(replacing: .help) { HelpItems() }
  }
}

private struct FileItems: View {
  let library: Library
  @FocusedValue(\.screen) private var screen
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Button("New Computer", systemImage: "plus") {
      openWindow(id: MainView.window)
      library.add()
    }
    .keyboardShortcut("n")
    Button("Find Computers…", systemImage: "network") {
      openWindow(id: MainView.window)
      library.isFinding = true
    }
    Button("Import from MeshCommander…", systemImage: "square.and.arrow.down") {
      openWindow(id: MainView.window)
      library.isImporting = true
    }
    Button("Open Demo", systemImage: "play.desktopcomputer") {
      openWindow(id: MainView.window)
      library.showDemo()
    }
    Divider()
    Button("Save Screenshot…", systemImage: "camera") { screen?.savePicture() }
      .keyboardShortcut("s")
      .disabled(screen?.image == nil)
  }
}

private struct ViewItems: View {
  @FocusedValue(\.screen) private var screen
  @FocusedValue(\.computer) private var model

  var body: some View {
    Picker(
      "Show",
      selection: Binding(
        get: { screen == nil && model?.phase == .connected ? model?.tab : nil },
        set: { if let new = $0 { model?.tab = new } })
    ) {
      ForEach(ComputerModel.Tab.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
    }
    .pickerStyle(.inline)
    .disabled(screen != nil || model?.phase != .connected)
    Button("Refresh", systemImage: "arrow.clockwise") {
      Task {
        await model?.refresh()
        await model?.loadDetails()
      }
    }
    .keyboardShortcut("r")
    .disabled(model?.phase != .connected)
    Divider()
    Button("Actual Size", systemImage: "1.magnifyingglass") { screen?.showActualSize() }
      .keyboardShortcut("1")
      .disabled(screen?.image == nil)
    if let model, screen != nil { DisplayMenu(model: model) }
    Divider()
  }
}

private struct ComputerItems: View {
  let library: Library
  @FocusedValue(\.computer) private var model
  @FocusedValue(\.asking) private var asking
  @FocusedValue(\.screen) private var screen
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    if let model, model.phase == .connected {
      Button("Disconnect", systemImage: "xmark.circle") { model.disconnect() }
        .keyboardShortcut("k")
        .disabled(!model.canDisconnect)
    } else {
      Button("Connect", systemImage: "bolt.horizontal") { model?.connect() }
        .keyboardShortcut("k")
        .disabled(model?.canConnect != true)
    }
    Button("Open Remote Screen", systemImage: "display") {
      if let model { openWindow(id: ScreenWindow.id, value: model.id) }
    }
    .keyboardShortcut("o")
    .disabled(model?.phase != .connected || model?.status.screenReady != true)
    Button("Open Text Console", systemImage: "terminal") {
      if let model { openWindow(id: ConsoleWindow.id, value: model.id) }
    }
    .keyboardShortcut("o", modifiers: [.command, .shift])
    .disabled(model?.phase != .connected || model?.status.consoleReady != true)
    Divider()
    if let screen {
      ViewOnlyToggle(screen: screen).keyboardShortcut("l")
      SelectTextToggle(screen: screen).keyboardShortcut("t")
      Menu("Send Keys", systemImage: "keyboard") {
        if let model { KeyItems(model: model, screen: screen, ownKeys: library.ownKeys) }
      }
      .disabled(!screen.acceptsInput)
    } else {
      Menu("Send Keys", systemImage: "keyboard") {}.disabled(true)
    }
    if let model, let asking {
      PowerMenu(model: model, asking: asking)
    } else {
      Menu("Power", systemImage: "power") {}.disabled(true)
    }
    DangerMenu(model: model) { model in
      openWindow(id: MainView.window)
      library.selection = model.id
    }
    if let model {
      DoNotDisturbToggle(model: model)
    } else {
      Toggle("Do Not Disturb", systemImage: "moon", isOn: .constant(false)).disabled(true)
    }
    Divider()
    Button("Remove…", systemImage: "trash") {
      openWindow(id: MainView.window)
      library.removing = model
    }
    .disabled(model == nil)
  }
}

struct ViewOnlyToggle: View {
  @Bindable var screen: ScreenModel

  var body: some View { Toggle("View Only", systemImage: "eye", isOn: $screen.isViewOnly) }
}

/// Which of the computer's displays the remote screen shows, when there are several
struct DisplayMenu: View {
  let model: ComputerModel

  var body: some View {
    if let displays = model.status.displays, displays.count > 1 {
      Menu("Display", systemImage: "display.2") {
        Picker(
          "Display",
          selection: Binding(
            get: { model.status.shownDisplay },
            set: { new in if let new { Task { await model.showDisplay(new) } } })
        ) {
          ForEach(displays, id: \.self) { Text("Display \($0 + 1)").tag(Optional($0)) }
        }
        .pickerStyle(.inline)
      }
      .help("Choose which of the computer's displays to see")
      .disabled(model.isWorking)
    }
  }
}

struct SelectTextToggle: View {
  let screen: ScreenModel

  var body: some View {
    Toggle(
      "Select Text", systemImage: "text.viewfinder",
      isOn: Binding(
        get: { screen.still != nil }, set: { screen.still = $0 ? screen.image : nil })
    )
    .help("Pause the picture, and copy text from it")
    .disabled(screen.image == nil)
  }
}

/// Keys that a Mac keyboard lacks, or that the Mac uses itself
struct KeyItems: View {
  let model: ComputerModel
  let screen: ScreenModel
  let ownKeys: OwnKeys?

  var body: some View {
    Button("Type Text…") { screen.textToType = "" }
    Divider()
    Button("Ctrl-Alt-Del") { screen.press(Key.control, Key.alt, Key.delete) }
    Divider()
    Button("Esc") { screen.press(Key.escape) }
    Button("Enter") { screen.press(Key.enter) }
    Button("Delete") { screen.press(Key.delete) }
    Button("Insert") { screen.press(Key.insert) }
    Button("Print Screen") { screen.press(Key.printScreen) }
    Divider()
    Menu("Function Keys") {
      ForEach(1...12, id: \.self) { number in
        Button("F\(number)") { screen.press(Key.function(number)) }
      }
    }
    Menu("Windows") {
      Button("Windows Key") { screen.press(Key.windows) }
      Button("Windows-L (Lock)") { screen.press(Key.windows, UInt32(UInt8(ascii: "l"))) }
      Button("Windows-R (Run)") { screen.press(Key.windows, UInt32(UInt8(ascii: "r"))) }
      Button("Alt-Tab") { screen.press(Key.alt, Key.tab) }
      Button("Alt-F4") { screen.press(Key.alt, Key.function(4)) }
    }
    if let ownKeys {
      Divider()
      ForEach(ownKeys.all) { sequence in
        Button(sequence.title) { screen.type(sequence.strokes(model.layout)) }
      }
      Button(ownKeys.all.isEmpty ? "Add Your Own Keys…" : "Edit Your Own Keys…") {
        screen.isEditingKeys = true
      }
    }
  }
}

private struct HelpItems: View {
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Button("KVMate Help", systemImage: "questionmark.circle") {
      openWindow(id: HelpView.window)
    }
    .keyboardShortcut("?")
    Link("How to Set Up Intel AMT", destination: URL(string: "https://kvmate.s7i.dev/setup")!)
    Link("Privacy Policy", destination: URL(string: "https://kvmate.s7i.dev/privacy")!)
    Button("Acknowledgements") { openWindow(id: AcknowledgementsView.window) }
  }
}
