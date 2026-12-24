import AMTKit
import SwiftUI

struct MainView: View {
  @Bindable var model: AppModel

  var body: some View {
    Group {
      if model.phase == .connected {
        StatusView(model: model)
      } else {
        SignInView(model: model)
      }
    }
    .frame(width: 460)
    .fixedSize()
  }
}

/// Said wherever a connection is open
struct EncryptionLabel: View {
  let isEncrypted: Bool

  var body: some View {
    if isEncrypted {
      WarningLabel("Encrypted", systemImage: "lock.fill", color: .green)
        .help("The screen, what you type and your sign-in can't be read on the network.")
    } else {
      notEncrypted
    }
  }

  private var notEncrypted: some View {
    // Only the symbol has a colour: orange text is too faint to read
    WarningLabel("Not encrypted", systemImage: "lock.open.fill", color: .orange)
      .help(
        "Anyone on the network in between can see the screen and what you type. "
          + "Your AMT password itself isn't sent.")
  }
}

/// Text in the normal colour, with a coloured symbol
struct WarningLabel: View {
  let text: String
  let systemImage: String
  let color: Color

  init(_ text: String, systemImage: String, color: Color) {
    self.text = text
    self.systemImage = systemImage
    self.color = color
  }

  var body: some View {
    Label {
      Text(text).foregroundStyle(Color.primary)
    } icon: {
      Image(systemName: systemImage).foregroundStyle(color)
    }
  }
}

struct SignInView: View {
  @Bindable var model: AppModel

  private var isConnecting: Bool { model.phase == .connecting }

  var body: some View {
    Form {
      Section {
        TextField("Address", text: $model.host, prompt: Text("Name or IP address"))
        TextField("User name", text: $model.username)
          .textContentType(.username)
        SecureField("Password", text: $model.password)
          .textContentType(.password)
          .onSubmit(model.connect)
        Toggle("Remember password in Keychain", isOn: $model.remembersPassword)
      } footer: {
        Text("The connection is encrypted if the computer can. If it can't, you're asked first.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .disabled(isConnecting)

      if let problem = model.problem {
        WarningLabel(problem, systemImage: "exclamationmark.triangle.fill", color: .red)
      }
      HStack {
        Spacer()
        if isConnecting {
          ProgressView().controlSize(.small)
          Button("Cancel", action: model.cancelConnecting).keyboardShortcut(.cancelAction)
        }
        Button("Connect", action: model.connect)
          .keyboardShortcut(.defaultAction)
          .disabled(
            isConnecting || model.host.isEmpty || model.username.isEmpty || model.password.isEmpty)
      }
    }
    .formStyle(.grouped)
    .alert(
      model.question?.title ?? "",
      isPresented: Binding(
        get: { model.question != nil }, set: { if !$0 { model.question = nil } }),
      presenting: model.question
    ) { question in
      Button(question.agree, role: question.isAlarming ? .destructive : nil) {
        model.accept(question)
      }
      Button("Cancel", role: .cancel) {}
    } message: { question in
      Text(question.explanation)
    }
  }
}

extension AppModel.Question {
  var title: String {
    switch self {
    case .newCertificate: "Trust this computer?"
    case .changedCertificate: "The certificate has changed"
    case .notEncrypted: "This computer doesn't offer encryption"
    case .noLongerEncrypted: "Encryption is gone"
    }
  }

  var agree: String {
    switch self {
    case .newCertificate: "Trust"
    case .changedCertificate: "Trust the New One"
    case .notEncrypted, .noLongerEncrypted: "Connect Without Encryption"
    }
  }

  var isAlarming: Bool {
    switch self {
    case .newCertificate, .notEncrypted: false
    case .changedCertificate, .noLongerEncrypted: true
    }
  }

  var explanation: String {
    let exposed = "Others on the network could see the screen and what you type."
    return switch self {
    case .newCertificate(let fingerprint):
      "AMT usually makes its own certificate, which a Mac can't check. That's normal the first "
        + "time. This one is remembered, and you're warned if it changes.\n\n"
        + "SHA-256 fingerprint:\n\(fingerprint)"
    case .changedCertificate(let fingerprint):
      "It isn't the one you trusted before. That's normal after AMT was reset or set up again. "
        + "If it wasn't, something else may be answering in its place: don't go on. Your password "
        + "hasn't been used.\n\nNew SHA-256 fingerprint:\n\(fingerprint)"
    case .notEncrypted:
      "\(exposed) Your password itself isn't sent. Go on only if you trust the network."
    case .noLongerEncrypted:
      "The last connection to this computer was encrypted, and now it offers none. Something else "
        + "may be answering in its place. \(exposed)"
    }
  }
}

struct StatusView: View {
  @Bindable var model: AppModel
  @Environment(\.openWindow) private var openWindow
  @State private var asking: PowerAction?
  @State private var asksToEnable = false

  private var status: AMTStatus { model.status }

  var body: some View {
    Form {
      Section(status.hostName.flatMap { $0.isEmpty ? nil : $0 } ?? model.host) {
        LabeledContent("Power") {
          HStack {
            Circle().fill(status.power == .on ? .green : .secondary).frame(width: 8)
            Text(status.power.text)
            PowerMenu(model: model, asking: $asking).fixedSize()
          }
        }
        LabeledContent("Address", value: model.host)
        LabeledContent("Connection") {
          EncryptionLabel(isEncrypted: model.security.isEncrypted)
        }
        if model.isStale {
          WarningLabel(
            "AMT isn't answering. This may be out of date.", systemImage: "wifi.exclamationmark",
            color: .orange)
        }
      }
      Section("Intel AMT") {
        LabeledContent("Version", value: status.version ?? "Unknown")
        LabeledContent("Control mode", value: status.controlMode.text)
        LabeledContent(
          "Consent at the computer",
          value: status.consentRequired.text(yes: "Required", no: "Not required"))
      }
      Section("Remote features") {
        LabeledContent("Remote screen (KVM)", value: status.remoteScreen.onOff)
        LabeledContent("Redirection port", value: status.redirectionPort.onOff)
        LabeledContent("Serial over LAN", value: status.serialOverLAN.onOff)
        LabeledContent("Storage redirection", value: status.storageRedirection.onOff)
      }
      HStack {
        Button("Disconnect", action: model.disconnect)
        Spacer()
        if model.isWorking { ProgressView().controlSize(.small) }
        if status.screenReady {
          Button("Open Remote Screen") { openWindow(id: ScreenWindow.id) }
            .keyboardShortcut(.defaultAction)
        } else {
          Button("Turn On Remote Screen…") { asksToEnable = true }.disabled(model.isWorking)
        }
      }
    }
    .formStyle(.grouped)
    .alert("Turn on the remote screen?", isPresented: $asksToEnable) {
      Button("Turn On") { Task { await model.enableRemoteScreen() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "This changes AMT's settings on the computer: the redirection port and the remote screen "
          + "(KVM) are turned on, and stay on. Anyone with the AMT password can then use them.")
    }
    .scrollDisabled(true)
    .powerConfirmation(model, asking: $asking)
    // The remote screen's window shows problems while it's open
    .problemAlert(model, isActive: model.screen.phase == .idle)
    .task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(10))
        await model.refresh()
      }
    }
  }
}

extension View {
  func problemAlert(_ model: AppModel, isActive: Bool = true) -> some View {
    alert(
      "That didn't work",
      isPresented: Binding(
        get: { isActive && model.problem != nil }, set: { if !$0 { model.problem = nil } })
    ) {
    } message: {
      Text(model.problem ?? "")
    }
  }
}

extension Bool? {
  func text(yes: String, no: String) -> String { map { $0 ? yes : no } ?? "Unknown" }
  var onOff: String { text(yes: "On", no: "Off") }
}

extension PowerState? {
  var text: String {
    switch self {
    case .on: "On"
    case .off: "Off"
    case .sleeping: "Sleeping"
    case .hibernating: "Hibernating"
    case .other(let code): "Other (\(code))"
    case nil: "Unknown"
    }
  }
}

extension ControlMode? {
  var text: String {
    switch self {
    case .admin: "Admin Control Mode"
    case .client: "Client Control Mode"
    case .notSetUp: "Not set up"
    case .other(let code): "Other (\(code))"
    case nil: "Unknown"
    }
  }
}
