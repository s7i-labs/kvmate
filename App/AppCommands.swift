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
    CommandGroup(before: .toolbar) { SizeItem() }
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

private struct SizeItem: View {
  @FocusedValue(\.screen) private var screen

  var body: some View {
    Button("Actual Size", systemImage: "1.magnifyingglass") { screen?.showActualSize() }
      .keyboardShortcut("1")
      .disabled(screen?.image == nil)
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
      Button("Disconnect", systemImage: "xmark.circle") { model.disconnect() }.keyboardShortcut("k")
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
      Menu("Send Keys", systemImage: "keyboard") { KeyItems(screen: screen) }.disabled(
        !screen.acceptsInput)
    } else {
      Menu("Send Keys", systemImage: "keyboard") {}.disabled(true)
    }
    if let model, let asking {
      PowerMenu(model: model, asking: asking)
    } else {
      Menu("Power", systemImage: "power") {}.disabled(true)
    }
    if let model {
      DangerMenu(model: model)
      DoNotDisturbToggle(model: model)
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

/// Keys that a Mac keyboard lacks, or that the Mac uses itself
struct KeyItems: View {
  let screen: ScreenModel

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
