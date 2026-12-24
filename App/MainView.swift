import AMTKit
import SwiftUI

struct MainView: View {
  static let window = "main"

  @Bindable var library: Library

  var body: some View {
    NavigationSplitView {
      List(library.computers, selection: $library.selection) { model in
        ComputerRow(model: model).contextMenu { RowItems(library: library, model: model) }
      }
      .onDeleteCommand { library.removing = library[library.selection] }
      .navigationSplitViewColumnWidth(min: 170, ideal: 210, max: 320)
      .toolbar {
        Menu("Add", systemImage: "plus") {
          Button("New Computer") { library.add() }
          Button("Find Computers…") { library.isFinding = true }
        }
        // With its arrow it doesn't fit above the sidebar
        .menuIndicator(.hidden)
        .help("Add a computer")
      }
    } detail: {
      if let model = library[library.selection] {
        ComputerView(library: library, model: model).id(model.id)
      } else {
        ContentUnavailableView("Choose a computer", systemImage: "desktopcomputer")
      }
    }
    .frame(minWidth: 640, minHeight: 440)
    .sheet(isPresented: $library.isFinding) { FindView(library: library) }
    .alert(
      "Remove “\(library.removing?.title ?? "")”?",
      isPresented: Binding(
        get: { library.removing != nil }, set: { if !$0 { library.removing = nil } }),
      presenting: library.removing
    ) { model in
      Button("Remove", role: .destructive) { library.remove(model) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("This Mac forgets its address, password and certificate. The computer isn't changed.")
    }
  }
}

private struct ComputerRow: View {
  let model: ComputerModel

  var body: some View {
    Label {
      VStack(alignment: .leading) {
        Text(model.title).lineLimit(1)
        if let state = model.stateText {
          Text(state).font(.callout).foregroundStyle(.secondary)
        }
      }
    } icon: {
      Image(systemName: "desktopcomputer")
    }
  }
}

private struct RowItems: View {
  let library: Library
  let model: ComputerModel
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    if model.phase == .connected {
      Button("Open Remote Screen") { openWindow(id: ScreenWindow.id, value: model.id) }
        .disabled(!model.status.screenReady)
      Button("Open Text Console") { openWindow(id: ConsoleWindow.id, value: model.id) }
        .disabled(!model.status.consoleReady)
      Button("Disconnect") { model.disconnect() }
    } else {
      Button("Connect") {
        library.selection = model.id
        model.connect()
      }
      .disabled(!model.canConnect)
    }
    DoNotDisturbToggle(model: model)
    Divider()
    Button("Remove…") { library.removing = model }
  }
}

struct DoNotDisturbToggle: View {
  @Bindable var model: ComputerModel

  var body: some View {
    Toggle("Do Not Disturb", systemImage: "moon", isOn: $model.doNotDisturb)
      .help("The app doesn't contact this computer, such as during a BIOS update")
      .disabled(model.computer.host.isEmpty)
  }
}

extension ComputerModel {
  /// Nil when there is nothing to say
  var stateText: String? {
    if doNotDisturb { return "Do Not Disturb" }
    if assistantIsLooking { return "An assistant is looking" }
    return switch phase {
    case .signedOut: nil
    case .connecting: "Connecting…"
    case .connected: isStale ? "Not answering" : "Power: \(status.power.text)"
    }
  }
}

/// The chosen computer: signing in, or its status
struct ComputerView: View {
  let library: Library
  @Bindable var model: ComputerModel
  @State private var asking: PowerAction?

  private var showDemo: (() -> Void)? {
    library.hasSavedComputers ? nil : { library.showDemo() }
  }

  var body: some View {
    Group {
      if model.phase == .connected {
        ConnectedView(model: model)
          .toolbar {
            PowerMenu(model: model, asking: $asking)
            DangerMenu(model: model)
          }
      } else {
        SignInView(
          model: model, showDemo: showDemo,
          find: library.hasSavedComputers ? nil : { library.isFinding = true })
      }
    }
    .navigationTitle(model.title)
    .powerConfirmation(model, asking: $asking)
    .sheet(item: $model.danger) { DangerSheet(model: model, danger: $0) }
    .focusedSceneValue(\.computer, model)
    .focusedSceneValue(\.asking, $asking)
  }
}

private struct ConnectedView: View {
  @Bindable var model: ComputerModel

  var body: some View {
    VStack(spacing: 0) {
      // In the toolbar it would push the menus out of a small window
      Picker("Show", selection: $model.tab) {
        ForEach(ComputerModel.Tab.allCases, id: \.self) { Text($0.title) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
      .padding(.vertical, 10)
      switch model.tab {
      case .status: StatusView(model: model)
      case .hardware: HardwareView(model: model)
      case .events: EventsView(model: model)
      case .securityLog: SecurityLogView(model: model)
      }
    }
    .toolbar {
      if model.tab == .events || model.tab == .securityLog {
        ToolbarItem {
          Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.loadDetails() } }
            .help("Read the list again")
        }
      }
    }
    .task(id: model.tab) { await model.loadDetails() }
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
  @Bindable var model: ComputerModel
  /// Offered until there is a computer
  var showDemo: (() -> Void)?
  var find: (() -> Void)?

  private var isConnecting: Bool { model.phase == .connecting }

  var body: some View {
    Form {
      if model.computer.isDemo {
        Text("The demo is a pretend computer inside this app. It doesn't use the network.")
      } else {
        fields
      }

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
        WarningLabel(problem, systemImage: "exclamationmark.triangle.fill", color: .red)
      }
      HStack {
        if let showDemo, !model.computer.isDemo {
          Button("Try the Demo", action: showDemo).disabled(isConnecting)
        }
        if let find, !model.computer.isDemo {
          Button("Find Computers…", action: find).disabled(isConnecting)
        }
        Spacer()
        if isConnecting {
          ProgressView().controlSize(.small)
          Button("Cancel", action: model.cancelConnecting).keyboardShortcut(.cancelAction)
        }
        Button("Connect", action: model.connect)
          .keyboardShortcut(.defaultAction)
          .disabled(!model.canConnect)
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

  private var fields: some View {
    Section {
      TextField("Name", text: $model.name, prompt: Text("Optional"))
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
  }
}

extension ComputerModel.Question {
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
  @Bindable var model: ComputerModel
  @Environment(\.openWindow) private var openWindow
  @State private var asksToEnable = false
  @State private var asksToEnableConsole = false

  private var status: AMTStatus { model.status }

  var body: some View {
    Form {
      Section(status.hostName.flatMap { $0.isEmpty ? nil : $0 } ?? model.host) {
        LabeledContent("Power") {
          HStack {
            Circle().fill(status.power == .on ? .green : .secondary).frame(width: 8)
            Text(status.power.text)
          }
        }
        if !model.computer.isDemo {
          LabeledContent("Address", value: model.host)
          LabeledContent("Connection") {
            EncryptionLabel(isEncrypted: model.security.isEncrypted)
          }
        }
        if model.isStale {
          WarningLabel(
            "AMT isn't answering. This may be out of date.", systemImage: "wifi.exclamationmark",
            color: .orange)
        }
        DoNotDisturbToggle(model: model)
        HStack {
          Button("Disconnect", action: model.disconnect)
          Spacer()
          if model.isWorking { ProgressView().controlSize(.small) }
          if status.consoleReady {
            Button("Open Text Console") { openWindow(id: ConsoleWindow.id, value: model.id) }
              .help(ConsoleWindow.explanation)
          }
          if status.screenReady {
            Button("Open Remote Screen") { openWindow(id: ScreenWindow.id, value: model.id) }
              .keyboardShortcut(.defaultAction)
          } else {
            Button("Turn On Remote Screen…") { asksToEnable = true }.disabled(model.isWorking)
          }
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
        LabeledContent("Text console (Serial over LAN)") {
          HStack {
            Text(status.serialOverLAN.onOff)
            // Nil when this AMT has none
            if !status.consoleReady, status.serialOverLAN != nil {
              Button("Turn On…") { asksToEnableConsole = true }.disabled(model.isWorking)
                .help(ConsoleWindow.explanation)
            }
          }
        }
        LabeledContent("Storage redirection", value: status.storageRedirection.onOff)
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
    .alert("Turn on the text console?", isPresented: $asksToEnableConsole) {
      Button("Turn On") { Task { await model.enableConsole() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "This changes AMT's settings on the computer: the redirection port and Serial over LAN are "
          + "turned on, and stay on. Anyone with the AMT password can then use them.")
    }
    // The other windows show problems while they're open
    .problemAlert(
      model, isActive: model.screen.phase == .idle && model.console.phase == .idle)
  }
}

extension View {
  func problemAlert(_ model: ComputerModel, isActive: Bool = true) -> some View {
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
