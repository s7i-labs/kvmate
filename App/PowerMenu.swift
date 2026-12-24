import AMTKit
import SwiftUI

/// Every power action. Choosing one only asks: use it with `powerConfirmation`.
struct PowerMenu: View {
  let model: AppModel
  @Binding var asking: PowerAction?

  private var actions: [PowerAction] {
    let setup = model.status.canBootToSetup == true
    return switch model.status.power {
    case .on: [.restart] + (setup ? [.restartIntoSetup] : []) + [.off]
    case .off, .hibernating: [.on] + (setup ? [.onIntoSetup] : [])
    default: [.on, .restart, .off]
    }
  }

  var body: some View {
    Menu("Power", systemImage: "power") {
      ForEach(actions, id: \.self) { action in
        Button("\(action.title)…") { asking = action }
      }
    }
    .disabled(model.isWorking || model.phase != .connected)
  }
}

extension View {
  func powerConfirmation(_ model: AppModel, asking: Binding<PowerAction?>) -> some View {
    modifier(PowerConfirmation(model: model, asking: asking))
  }
}

private struct PowerConfirmation: ViewModifier {
  let model: AppModel
  @Binding var asking: PowerAction?
  @Environment(\.openWindow) private var openWindow

  func body(content: Content) -> some View {
    content.alert(
      asking.map { "\($0.title)?" } ?? "",
      isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
      presenting: asking
    ) { action in
      Button(action.title, role: action.interrupts ? .destructive : nil) {
        Task {
          await model.perform(action)
          // Setup is no use without seeing it
          if action.opensSetup, model.problem == nil, model.status.screenReady {
            openWindow(id: AMTRemoteApp.screenWindow)
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { action in
      Text(action.warning)
    }
  }
}

extension PowerAction {
  var title: String {
    switch self {
    case .on: "Power On"
    case .off: "Power Off"
    case .restart: "Restart"
    case .onIntoSetup: "Power On into BIOS Setup"
    case .restartIntoSetup: "Restart into BIOS Setup"
    }
  }

  var opensSetup: Bool { self == .onIntoSetup || self == .restartIntoSetup }
  var interrupts: Bool { self != .on && self != .onIntoSetup }

  var warning: String {
    let stops =
      "The computer stops at once, without shutting down first. Everything running on it is cut "
      + "off, and unsaved data is lost."
    let waits = "It then waits in BIOS setup, and nothing else runs on it until you leave it."
    return switch self {
    case .on: "This is like pressing the power button."
    case .off: "This is like holding the power button. \(stops) It stays off until you turn it on."
    case .restart: "This is like pressing a reset button. \(stops)"
    case .onIntoSetup: "This is like pressing the power button. \(waits)"
    case .restartIntoSetup: "This is like pressing a reset button. \(stops) \(waits)"
    }
  }
}
