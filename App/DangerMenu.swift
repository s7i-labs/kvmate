import AMTKit
import SwiftUI

/// Everything that changes AMT itself. Each item opens a `DangerSheet`, which asks again.
struct DangerMenu: View {
  let model: ComputerModel?
  /// The sheet is part of the main window, which may be closed or show another computer
  let showMainWindow: (ComputerModel) -> Void

  var body: some View {
    Menu("Danger", systemImage: "exclamationmark.triangle") {
      Section("Mistakes here can lock you out of AMT") {
        ForEach(ComputerModel.Danger.allCases) { danger in
          Button("\(danger.title)…") {
            guard let model else { return }
            showMainWindow(model)
            model.danger = danger
          }
        }
      }
    }
    .disabled(model?.phase != .connected || model?.isWorking == true)
  }
}

extension ComputerModel.Danger {
  var title: String {
    switch self {
    case .accounts: "Accounts and Passwords"
    case .network: "Network Address"
    case .wifi: "Wi-Fi"
    case .consent: "Consent at the Computer"
    case .features: "Remote Features"
    }
  }

  fileprivate func heading(_ name: String) -> String {
    switch self {
    case .accounts: "Accounts on “\(name)”"
    case .network: "Network Address of “\(name)”"
    case .wifi: "Wi-Fi on “\(name)”"
    case .consent: "Consent at “\(name)”"
    case .features: "Remote Features of “\(name)”"
    }
  }
}

/// What happens after the person agrees
struct DangerousChange {
  let title: String
  let message: String
  let button: String
  /// Red, for what takes something away or can lock someone out
  var isAlarming = true
  let action: () async throws -> Void
}

/// The change that a sheet is asking about or making
@MainActor @Observable
final class DangerousChanges {
  var asking: DangerousChange?
  private(set) var problem: String?
  private(set) var isBusy = false
  /// A new number reads everything again
  private(set) var reading = 0

  func ask(_ change: DangerousChange) {
    problem = nil
    asking = change
  }

  func run(_ change: DangerousChange) {
    isBusy = true
    Task {
      do {
        try await change.action()
        reading += 1
      } catch is CancellationError {
        problem = "The app was busy, and nothing was changed. Try again."
      } catch {
        problem = error.localizedDescription
      }
      isBusy = false
    }
  }
}

struct DangerSheet: View {
  let model: ComputerModel
  let danger: ComputerModel.Danger
  @State private var changes = DangerousChanges()

  var body: some View {
    VStack(spacing: 0) {
      Text(danger.heading(model.title))
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .padding(.top, 16)
      Group {
        switch danger {
        case .accounts: AccountsView(model: model, ask: changes.ask)
        case .network: AddressView(model: model, ask: changes.ask)
        case .wifi: WiFiView(model: model, ask: changes.ask)
        case .consent: ConsentPolicyView(model: model, ask: changes.ask)
        case .features: FeaturesView(model: model, ask: changes.ask)
        }
      }
      .id(changes.reading)
    }
    .frame(width: 500)
    .environment(changes)
    .interactiveDismissDisabled(changes.isBusy)
    .alert(
      changes.asking?.title ?? "",
      isPresented: Binding(
        get: { changes.asking != nil }, set: { if !$0 { changes.asking = nil } }),
      presenting: changes.asking
    ) { change in
      Button(change.button, role: change.isAlarming ? .destructive : nil) { changes.run(change) }
      Button("Cancel", role: .cancel) {}
    } message: { change in
      Text(change.message)
    }
  }
}

/// A sheet's content, with its buttons in one row below
struct DangerPage<Content: View, Buttons: View>: View {
  @ViewBuilder let content: Content
  @ViewBuilder let buttons: Buttons
  @Environment(DangerousChanges.self) private var changes

  var body: some View {
    VStack(spacing: 0) {
      content.fixedSize(horizontal: false, vertical: true)
      if let problem = changes.problem {
        WarningLabel(problem, systemImage: "exclamationmark.triangle.fill", color: .red)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 20)
      }
      HStack {
        if changes.isBusy {
          ProgressView().controlSize(.small)
          Text("Waiting for AMT…")
        }
        buttons
      }
      .padding(20)
    }
    .disabled(changes.isBusy)
  }
}

/// Closes the sheet. It says Cancel while something was filled in but not changed.
struct CloseButton: View {
  var hasChanges = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Button(hasChanges ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
  }
}

/// Reads something from AMT, and then shows it
struct FromAMT<Value: Sendable, Content: View>: View {
  let model: ComputerModel
  let read: (any Management) async throws -> Value
  @ViewBuilder let content: (Value) -> Content
  @State private var value: Value?
  @State private var problem: String?

  var body: some View {
    Group {
      if let value {
        content(value)
      } else if let problem {
        NothingToChange(
          title: "It couldn't be read", systemImage: "exclamationmark.triangle", text: problem)
      } else {
        DangerPage {
          ProgressView("Reading…").frame(maxWidth: .infinity, minHeight: 160)
        } buttons: {
          Spacer()
          CloseButton()
        }
      }
    }
    .task {
      do { value = try await model.read(read) } catch {
        if !(error is CancellationError) { problem = error.localizedDescription }
      }
    }
  }
}

struct NothingToChange: View {
  let title: String
  let systemImage: String
  var text = ""

  var body: some View {
    DangerPage {
      ContentUnavailableView(title, systemImage: systemImage, description: Text(text))
    } buttons: {
      Spacer()
      CloseButton()
    }
  }
}
