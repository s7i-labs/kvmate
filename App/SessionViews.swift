import AMTKit
import SwiftUI

/// Where a remote screen or a text console stands
enum SessionPhase: Equatable {
  case idle
  case connecting
  case live
  case reconnecting(reason: String, attempt: Int)
  case failed(String)
  /// AMT closed the remote screen, since nobody had used it for its time limit
  case closedUnused(minutes: Int)

  /// Trying by itself would put codes on the computer's display while nobody expects them
  static let newCode =
    "The connection closed. Opening it again needs a new code from the computer's display."
}

/// The two things that open in a window of their own
enum SessionPurpose { case screen, console }

extension AMTError {
  var isWorthRetrying: Bool {
    switch self {
    case .wrongPassword, .redirectionRefused, .invalidReply, .unreadable, .untrusted,
      .screenTooLarge:
      false
    default: true
    }
  }
}

/// Says why there is nothing to see yet
struct SessionOverlay: View {
  let model: ComputerModel
  let phase: SessionPhase
  let purpose: SessionPurpose
  let open: () -> Void
  @Environment(Library.self) private var library: Library?
  @Environment(\.openWindow) private var openWindow

  private var isReady: Bool {
    purpose == .screen ? model.status.screenReady : model.status.consoleReady
  }

  private var name: String { purpose == .screen ? "remote screen" : "text console" }

  var body: some View {
    switch phase {
    case .live: EmptyView()
    case .idle:
      if model.phase == .connecting {
        message("Connecting…", nil, isBusy: true)
      } else if model.phase != .connected {
        message("Not connected", whyNot) {
          HStack {
            if model.canConnectUnattended, model.question == nil {
              Button("Connect") { model.windowOpened(purpose) }
            }
            showComputer
          }
        }
      } else if !isReady {
        message("The \(name) is off", "AMT has it turned off on this computer.") { showComputer }
      } else if model.consent == nil {
        message("The \(name) is closed", nil) { Button("Open", action: open) }
      }
    case .connecting:
      message("Connecting…", nil, isBusy: true)
    case .reconnecting(let reason, let attempt):
      message(
        "Reconnecting…",
        "\(reason)\(whoElse(reason))\nThis is normal while the computer restarts. Attempt \(attempt).",
        isBusy: true)
    case .failed(let reason):
      message("The \(name) isn't available", reason) { Button("Try Again", action: open) }
    case .closedUnused(let minutes):
      message(
        "The \(name) closed",
        "AMT closes it after \(minutes) \(minutes == 1 ? "minute" : "minutes") without use."
      ) {
        HStack {
          Button("Reconnect", action: open)
          if let library {
            Button("Change the Limit") {
              model.tab = .amt
              library.selection = model.id
              openWindow(id: MainView.window)
            }
          }
        }
      }
    }
  }

  private func whoElse(_ reason: String) -> String {
    guard purpose == .screen, reason == AMTError.busy.localizedDescription,
      let user = model.status.screenUser
    else { return "" }
    return " It's open at \(user)."
  }

  private var whyNot: String? {
    if model.doNotDisturb { return "Do Not Disturb is on for this computer." }
    if model.question != nil { return "It needs an answer from you first, in the main window." }
    return model.problem
  }

  @ViewBuilder private var showComputer: some View {
    if let library {
      Button("Show Computer") {
        library.selection = model.id
        openWindow(id: MainView.window)
      }
    }
  }

  private func message(
    _ title: String, _ detail: String?, isBusy: Bool = false,
    @ViewBuilder action: () -> some View = { EmptyView() }
  ) -> some View {
    VStack(spacing: 10) {
      if isBusy { ProgressView() }
      Text(title).font(.headline)
      if let detail { Text(detail).multilineTextAlignment(.center) }
      action()
    }
    .padding(24)
    .frame(maxWidth: 420)
    .floating(cornerRadius: 16)
  }
}

/// Black on white. The system's own buttons follow the window's look, not the dark panel's.
private struct FloatingButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(.black)
      .padding(.horizontal, 12)
      .padding(.vertical, 5)
      .background(.white.opacity(configuration.isPressed ? 0.7 : 1), in: .capsule)
      .opacity(isEnabled ? 1 : 0.5)
  }
}

struct EncryptionItem: ToolbarContent {
  let model: ComputerModel

  var body: some ToolbarContent {
    if !model.computer.isDemo {
      // Glass behind it would make it look like a button
      if #available(macOS 26, *) {
        ToolbarItem { label }.sharedBackgroundVisibility(.hidden)
      } else {
        ToolbarItem { label }
      }
    }
  }

  private var label: some View {
    EncryptionLabel(isEncrypted: model.security.isEncrypted)
      .labelStyle(.titleAndIcon).padding(.horizontal, 8)
  }
}

extension View {
  /// For messages that float over a remote screen or console: white on dark, whatever is behind
  @ViewBuilder func floating(cornerRadius: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius)
    let panel = buttonStyle(FloatingButtonStyle()).foregroundStyle(.white).background(
      .black.opacity(0.7), in: shape)
    if #available(macOS 26, *) {
      panel.glassEffect(in: shape).environment(\.colorScheme, .dark)
    } else {
      panel.environment(\.colorScheme, .dark)
    }
  }

  /// Asks for the code in the window that needs it
  func consentSheet(
    _ model: ComputerModel, for purpose: SessionPurpose, onCancel: @escaping () -> Void
  ) -> some View {
    sheet(
      isPresented: Binding(
        get: { model.consent != nil && model.consentPurpose == purpose }, set: { _ in })
    ) {
      ConsentSheet(model: model) {
        model.cancelConsent()
        onCancel()
      }
    }
  }
}
