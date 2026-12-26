import SwiftUI

/// The menu bar's own menu: how the computers are, and the shortest way to them
struct MenuBarItems: View {
  let library: Library
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    ForEach(library.computers.filter { $0.computer.isSaved || $0.computer.isDemo }) { model in
      Menu("\(model.title) – \(model.stateText ?? "Not connected")") {
        Button("Open Remote Screen") { open(ScreenWindow.id, model) }
          .disabled(
            model.phase == .connected ? !model.status.screenReady : !model.canConnectUnattended)
        PowerMenu(
          model: model,
          asking: Binding(
            get: { nil },
            set: { action in
              // The main window asks
              show(model)
              model.asking = action
            }))
        Divider()
        if model.phase == .connected {
          Button("Disconnect") { model.disconnect() }.disabled(!model.canDisconnect)
        } else {
          Button("Connect") {
            if !model.canConnectUnattended { show(model) }
            model.connect()
          }
          .disabled(model.phase == .connecting || model.doNotDisturb)
        }
        Button("Show Computer") { show(model) }
      }
    }
    Divider()
    Button("Open KVMate") {
      openWindow(id: MainView.window)
      NSApp.activate()
    }
    Button("Quit KVMate") { NSApp.terminate(nil) }
  }

  private func show(_ model: ComputerModel) {
    library.selection = model.id
    openWindow(id: MainView.window)
    NSApp.activate()
  }

  private func open(_ window: String, _ model: ComputerModel) {
    openWindow(id: window, value: model.id)
    NSApp.activate()
  }
}
