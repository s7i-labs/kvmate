import AMTKit
import SwiftUI

struct MainView: View {
  static let window = "main"

  @Bindable var library: Library
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    NavigationSplitView {
      List(library.computers, selection: $library.selection) { ComputerRow(model: $0) }
        .contextMenu(forSelectionType: Computer.ID.self) { chosen in
          if let model = library[chosen.first] { RowItems(library: library, model: model) }
        } primaryAction: { chosen in
          if let model = library[chosen.first] { open(model) }
        }
        .onDeleteCommand { library.removing = library[library.selection] }
        .navigationSplitViewColumnWidth(min: 170, ideal: 210, max: 230)
        .toolbar {
          Menu("Add", systemImage: "plus") {
            Button("New Computer") { library.add() }
            Button("Find Computers…") { library.isFinding = true }
            Button("Import from MeshCommander…") { library.isImporting = true }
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
    // macOS 26 puts the tabs in the toolbar. Narrower, they push the Power menu out.
    .frame(minWidth: 700, minHeight: 440)
    .onAppear {
      library.openWindow = { [openWindow] window, computer in
        if let computer {
          openWindow(id: window, value: computer)
        } else {
          openWindow(id: window)
        }
      }
    }
    .sheet(isPresented: $library.isFinding) { FindView(library: library) }
    .fileImporter(
      isPresented: $library.isImporting, allowedContentTypes: [.json, .commaSeparatedText]
    ) { library.importList($0) }
    .alert(
      "Import from MeshCommander",
      isPresented: Binding(
        get: { library.importNote != nil }, set: { if !$0 { library.importNote = nil } }),
      presenting: library.importNote
    ) { _ in
      Button("OK") {}
    } message: {
      Text($0)
    }
    .alert(
      "Remove “\(library.removing?.title ?? "")”?",
      isPresented: Binding(
        get: { library.removing != nil }, set: { if !$0 { library.removing = nil } }),
      presenting: library.removing
    ) { model in
      Button("Remove", role: .destructive) { library.remove(model) }
      Button("Cancel", role: .cancel) {}
    } message: { model in
      Text(
        "This Mac forgets its address, password and certificate. The computer isn't changed."
          + (model.canDisconnect ? "" : " It loses “\(model.drive.name)” at once."))
    }
  }

  /// Straight to the remote screen, unless something has to be settled first
  private func open(_ model: ComputerModel) {
    library.selection = model.id
    if model.phase == .connected ? model.status.screenReady : model.canConnectUnattended {
      openWindow(id: ScreenWindow.id, value: model.id)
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
      Button("Disconnect") { model.disconnect() }.disabled(!model.canDisconnect)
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
      .disabled(model.computer.host.isEmpty || !model.canDisconnect)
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
    case .connected: isStale ? "Not answering" : "Power: \(status.powerText)"
    }
  }
}

/// The chosen computer: signing in, or its pages
struct ComputerView: View {
  let library: Library
  @Bindable var model: ComputerModel
  @State private var isEditing = false

  var body: some View {
    Group {
      if model.phase == .connected {
        ConnectedView(model: model)
      } else if model.isKnown, !isEditing {
        SavedView(library: library, model: model, isEditing: $isEditing)
      } else {
        SignInView(
          model: model, showDemo: library.hasSavedComputers ? nil : { library.showDemo() },
          find: library.hasSavedComputers ? nil : { library.isFinding = true })
      }
    }
    .navigationTitle(model.title)
    .questionAlert(model)
    .powerConfirmation(model, asking: $model.asking)
    .sheet(item: $model.danger) { DangerSheet(model: model, danger: $0) }
    // The other windows show problems while they're open, and signing in shows its own
    .problemAlert(
      model,
      isActive: model.phase == .connected && model.screen.phase == .idle
        && model.console.phase == .idle
    )
    .onChange(of: model.phase) { if model.phase == .connected { isEditing = false } }
    .focusedSceneValue(\.computer, model)
    .focusedSceneValue(\.asking, $model.asking)
  }
}

private struct ConnectedView: View {
  @Bindable var model: ComputerModel
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    TabView(selection: $model.tab) {
      ForEach(ComputerModel.Tab.allCases, id: \.self) { tab in
        page(tab).tabItem { Text(tab.title) }.tag(tab)
      }
    }
    .padding(.top, 8)
    .toolbar {
      ToolbarItemGroup {
        Button("Remote Screen", systemImage: "display") {
          openWindow(id: ScreenWindow.id, value: model.id)
        }
        .help("Open the remote screen")
        .disabled(!model.status.screenReady)
        PowerMenu(model: model, asking: $model.asking)
      }
    }
    .task(id: [AnyHashable(model.tab), AnyHashable(model.log)]) { await model.loadDetails() }
  }

  @ViewBuilder private func page(_ tab: ComputerModel.Tab) -> some View {
    switch tab {
    case .overview: OverviewView(model: model)
    case .hardware: HardwareView(model: model)
    case .logs: LogsView(model: model)
    case .amt: AMTView(model: model)
    }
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
      if showDemo != nil {
        Section {
          VStack(alignment: .leading, spacing: 6) {
            Text("See and control a computer that has Intel AMT").font(.headline)
            Text(
              "AMT works even when the computer's system doesn't. It has to be set up once first.")
            Link(
              "How to Set Up Intel AMT", destination: URL(string: "https://kvmate.s7i.dev/setup")!)
          }
        }
      }
      fields

      SignInProblems(model: model)
      HStack {
        if let find { Button("Find Computers…", action: find).disabled(isConnecting) }
        if let showDemo { Button("Try the Demo", action: showDemo).disabled(isConnecting) }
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
  }

  private var fields: some View {
    Section {
      TextField("Name", text: $model.name, prompt: Text("Optional"))
      TextField("Address", text: $model.host, prompt: Text("Name or IP address"))
      TextField("AMT user name", text: $model.username)
        .textContentType(.username)
      SecureField("AMT password", text: $model.password)
        .textContentType(.password)
        .onSubmit(model.connect)
      Toggle("Remember password in Keychain", isOn: $model.remembersPassword)
    } footer: {
      Text(
        "This is the password from AMT's own setup, not the one for the system on the computer."
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .disabled(isConnecting)
  }
}

extension View {
  func questionAlert(_ model: ComputerModel) -> some View {
    alert(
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

extension View {
  func problemAlert(_ model: ComputerModel, isActive: Bool = true) -> some View {
    alert(
      "There's a problem with “\(model.title)”",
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

extension AMTStatus {
  /// AMT calls a sleeping system on when it uses the newer kind of sleep
  var powerText: String { power == .on && isAsleep ? "Asleep" : power.text }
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
