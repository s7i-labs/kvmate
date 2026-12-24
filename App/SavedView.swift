import SwiftUI

/// A computer that was connected before: one click opens it again
struct SavedView: View {
  let library: Library
  @Bindable var model: ComputerModel
  @Binding var isEditing: Bool

  private var isConnecting: Bool { model.phase == .connecting }

  var body: some View {
    Form {
      Section {
        HStack(alignment: .top, spacing: 16) {
          LastPicture(model: model)
          VStack(alignment: .leading, spacing: 8) {
            Text(model.title).font(.title2.bold()).lineLimit(2)
            if model.computer.isDemo {
              Text("A pretend computer inside this app. It doesn't use the network.")
            } else if model.host != model.title {
              Text(model.host).textSelection(.enabled)
            }
            if isConnecting {
              HStack {
                ProgressView().controlSize(.small)
                Text("Connecting…")
                Button("Cancel", action: model.cancelConnecting).keyboardShortcut(.cancelAction)
              }
            } else {
              HStack {
                Button("Connect", action: model.connect)
                  .keyboardShortcut(.defaultAction)
                  .disabled(!model.canConnect)
                if !model.computer.isDemo { Button("Edit…") { isEditing = true } }
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if model.needsPassword {
        Section {
          SecureField("AMT password", text: $model.password)
            .textContentType(.password)
            .onSubmit(model.connect)
          Toggle("Remember password in Keychain", isOn: $model.remembersPassword)
        }
        .disabled(isConnecting)
      }
      SignInProblems(model: model, find: { library.isFinding = true })
    }
    .formStyle(.grouped)
  }
}

/// Why connecting doesn't work, and what to look at
struct SignInProblems: View {
  let model: ComputerModel
  var find: (() -> Void)?

  var body: some View {
    if model.doNotDisturb {
      Section {
        DoNotDisturbToggle(model: model)
      } footer: {
        Text("The app leaves this computer alone until you turn this off.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    if let problem = model.problem {
      Section {
        WarningLabel(problem, systemImage: "exclamationmark.triangle.fill", color: .red)
        if model.isUnreachable {
          Text("AMT answers even when the computer is off, so check its power and network cable.")
          Text("In System Settings, Privacy & Security, Local Network has to be on for KVMate.")
          HStack {
            Text("Its address may have changed.")
            Spacer()
            if let find { Button("Find Computers…", action: find) }
          }
        }
      }
    }
  }
}
