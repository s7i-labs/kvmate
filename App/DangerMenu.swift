import AMTKit
import SwiftUI

/// Everything that changes AMT itself. Each item opens a `DangerSheet`, which asks again.
struct DangerMenu: View {
  let model: ComputerModel

  var body: some View {
    Menu("Danger", systemImage: "exclamationmark.triangle") {
      Section("Mistakes here can lock you out of AMT") {
        ForEach(ComputerModel.Danger.allCases) { danger in
          Button("\(danger.title)…") { model.danger = danger }
        }
      }
    }
    .help("Change AMT's own settings")
    .disabled(model.isWorking || model.phase != .connected)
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
}

/// What happens after the person agrees
struct DangerousChange {
  let title: String
  let message: String
  let button: String
  let action: () async throws -> Void
}

struct DangerSheet: View {
  let model: ComputerModel
  let danger: ComputerModel.Danger
  @State private var asking: DangerousChange?
  @State private var problem: String?
  @State private var isBusy = false
  /// A new number reads everything again
  @State private var reading = 0
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      Text(danger.title)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .padding(.top, 16)
      Group {
        switch danger {
        case .accounts: AccountsView(model: model, ask: ask)
        case .network: AddressView(model: model, ask: ask)
        case .wifi: WiFiView(model: model, ask: ask)
        case .consent: ConsentPolicyView(model: model, ask: ask)
        case .features: FeaturesView(model: model, ask: ask)
        }
      }
      .id(reading)
      .disabled(isBusy)
      if let problem {
        WarningLabel(problem, systemImage: "exclamationmark.triangle.fill", color: .red)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 20)
      }
      HStack {
        if isBusy {
          ProgressView().controlSize(.small)
          Text("Waiting for AMT…")
        }
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isBusy)
      }
      .padding(20)
    }
    .frame(width: 500, height: 480)
    .interactiveDismissDisabled(isBusy)
    .alert(
      asking?.title ?? "",
      isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
      presenting: asking
    ) { change in
      Button(change.button, role: .destructive) { run(change) }
      Button("Cancel", role: .cancel) {}
    } message: { change in
      Text(change.message)
    }
  }

  private func ask(_ change: DangerousChange) {
    problem = nil
    asking = change
  }

  private func run(_ change: DangerousChange) {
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
        ContentUnavailableView(
          "It couldn't be read", systemImage: "exclamationmark.triangle",
          description: Text(problem))
      } else {
        ProgressView("Reading…").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task {
      do { value = try await model.read(read) } catch {
        if !(error is CancellationError) { problem = error.localizedDescription }
      }
    }
  }
}
