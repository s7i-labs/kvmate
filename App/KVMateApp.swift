import AppIntents
import SwiftUI

@main
struct KVMateApp: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  @State private var library: Library
  @State private var server: AssistantServer
  @AppStorage(SettingsView.menuBar) private var showsInMenuBar = false
  private let notifier: Notifier

  init() {
    let library = Library()
    _library = State(initialValue: library)
    notifier = Notifier(library: library)
    AppDependencyManager.shared.add(dependency: library)
    KVMateShortcuts.updateAppShortcutParameters()
    if UserDefaults.standard.bool(forKey: SettingsView.connectsAtLaunch) { library.connectAll() }
    _server = State(initialValue: AssistantServer(tools: AssistantTools(library: library)))
  }

  var body: some Scene {
    Window("KVMate", id: MainView.window) { MainView(library: library) }
      .defaultSize(width: 760, height: 620)
      .commands { AppCommands(library: library) }

    MenuBarExtra("KVMate", systemImage: "display", isInserted: $showsInMenuBar) {
      MenuBarItems(library: library)
    }

    // One window for each computer. Opening it again brings it to the front.
    WindowGroup("Remote Screen", id: ScreenWindow.id, for: Computer.ID.self) { $id in
      if let model = library[id] {
        ScreenWindow(model: model, screen: model.screen).environment(library)
      } else {
        ContentUnavailableView("This computer was removed", systemImage: "desktopcomputer")
      }
    }
    .defaultSize(width: 1100, height: 720)
    .restorationBehavior(.disabled)
    .defaultLaunchBehavior(.suppressed)

    WindowGroup("Text Console", id: ConsoleWindow.id, for: Computer.ID.self) { $id in
      if let model = library[id] {
        ConsoleWindow(model: model, console: model.console).environment(library)
      } else {
        ContentUnavailableView("This computer was removed", systemImage: "terminal")
      }
    }
    .defaultSize(ConsoleView.size(for: 13))
    .windowResizability(.contentMinSize)
    .restorationBehavior(.disabled)
    .defaultLaunchBehavior(.suppressed)

    Settings { SettingsView(server: server) }

    Window("KVMate Help", id: HelpView.window) { HelpView() }
      .defaultSize(width: 560, height: 640)
      .restorationBehavior(.disabled)
      .defaultLaunchBehavior(.suppressed)

    Window("Acknowledgements", id: AcknowledgementsView.window) { AcknowledgementsView() }
      .defaultSize(width: 620, height: 520)
      .restorationBehavior(.disabled)
      .defaultLaunchBehavior(.suppressed)
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  /// A remote screen stays open when the list of computers is closed
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
