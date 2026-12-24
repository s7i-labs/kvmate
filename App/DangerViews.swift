import AMTKit
import SwiftUI

typealias Ask = (DangerousChange) -> Void

private struct Footnote: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct NeedsEncryption: View {
  var body: some View {
    WarningLabel(
      "This connection isn't encrypted, so passwords can't be sent.",
      systemImage: "lock.open.fill", color: .orange)
  }
}

// MARK: Accounts

struct AccountsView: View {
  private enum Editing: Equatable {
    case none, new
    case password(AMTAccount)
  }

  let model: ComputerModel
  let ask: Ask
  @State private var editing = Editing.none

  private var isEditing: Binding<Bool> {
    Binding(get: { editing != .none }, set: { if !$0 { editing = .none } })
  }

  private var canSendPasswords: Bool { model.security.isEncrypted }

  private static func read(_ amt: any Management) async throws -> [AMTAccount] {
    try await amt.accounts()
  }

  var body: some View {
    switch editing {
    case .none:
      FromAMT(model: model, read: Self.read) { accounts in
        DangerPage {
          Form {
            Section {
              ForEach(accounts, content: row)
            } footer: {
              Footnote("These accounts belong to AMT, and not to the system on the computer.")
            }
            if !canSendPasswords { NeedsEncryption() }
          }
          .formStyle(.grouped)
        } buttons: {
          Button("Add Account…") { editing = .new }.disabled(!canSendPasswords)
          Spacer()
          CloseButton()
        }
      }
    case .new:
      PasswordForm(account: nil, isOwn: false, isShown: isEditing) { name, new, access in
        ask(
          DangerousChange(
            title: "Add “\(name)” to “\(model.title)”?",
            message: access == .full
              ? "It can do everything with AMT, including locking you out."
              : "It can see and control this computer, and turn it off.",
            button: "Add", isAlarming: false
          ) {
            try await model.administer {
              try await $0.addAccount(name, password: new, access: access)
            }
          })
      }
    case .password(let account):
      let isOwn = model.isOwn(account)
      PasswordForm(account: account, isOwn: isOwn, isShown: isEditing) { name, new, _ in
        ask(
          DangerousChange(
            title: "Change the password of “\(name)” on “\(model.title)”?",
            message: "Save the new password somewhere safe first. If it's lost, AMT has to be "
              + "reset at the computer itself."
              + (isOwn ? " This app then uses the new one." : ""),
            button: "Change Password"
          ) { try await model.setPassword(new, of: account) })
      }
    }
  }

  private func row(_ account: AMTAccount) -> some View {
    let isOwn = model.isOwn(account)
    let name = account.name ?? "Domain account"
    return LabeledContent {
      Menu("Change") {
        if account.name != nil {
          Button("Change Password…") { editing = .password(account) }.disabled(!canSendPasswords)
        }
        if !account.isMain, !isOwn {
          Button(account.isOn ? "Turn Off…" : "Turn On…") { toggle(account, name) }
          Divider()
          Button("Remove…", role: .destructive) { remove(account, name) }
        }
      }
      .fixedSize()
      .accessibilityLabel("Change \(name)")
    } label: {
      Text(name)
      Text(
        account.access.title + (isOwn ? ", used by this app" : "") + (account.isOn ? "" : ", off"))
    }
  }

  private func toggle(_ account: AMTAccount, _ name: String) {
    ask(
      DangerousChange(
        title: "Turn \(account.isOn ? "off" : "on") “\(name)” on “\(model.title)”?",
        message: account.isOn
          ? "Whoever or whatever uses it can't sign in to AMT until it's on again."
          : "It can sign in to AMT again with its old password.",
        button: account.isOn ? "Turn Off" : "Turn On", isAlarming: account.isOn
      ) {
        try await model.administer { try await $0.setAccount(account, isOn: !account.isOn) }
      })
  }

  private func remove(_ account: AMTAccount, _ name: String) {
    ask(
      DangerousChange(
        title: "Remove “\(name)” from “\(model.title)”?",
        message: "Whoever or whatever uses it can't sign in to AMT any more. This can't be undone.",
        button: "Remove"
      ) { try await model.administer { try await $0.removeAccount(account) } })
  }
}

extension AMTAccount.Access {
  var title: String {
    switch self {
    case .full: "Full access"
    case .remoteControl: "Remote control"
    case .other: "Other access"
    }
  }
}

/// A new password, and a name and access when there is no account yet
struct PasswordForm: View {
  let account: AMTAccount?
  let isOwn: Bool
  @Binding var isShown: Bool
  let save: (_ name: String, _ password: String, _ access: AMTAccount.Access) -> Void
  @State private var name = ""
  @State private var access = AMTAccount.Access.remoteControl
  @State private var password = ""
  @State private var again = ""

  private var problem: String? {
    if account == nil, let problem = AMTAccount.problem(withName: name) {
      return "Name: \(problem)"
    }
    if let problem = AMTAccount.problem(withPassword: password) { return problem }
    return password == again ? nil : "The two passwords differ."
  }

  var body: some View {
    DangerPage {
      Form {
        Section {
          if let account {
            LabeledContent("Account", value: account.name ?? "")
          } else {
            TextField("Name", text: $name)
            Picker("Access", selection: $access) {
              ForEach([AMTAccount.Access.remoteControl, .full], id: \.self) { Text($0.title) }
            }
          }
          SecureField("New password", text: $password).textContentType(.newPassword)
          SecureField("Again", text: $again).textContentType(.newPassword)
        } footer: {
          Footnote(
            password.isEmpty || problem == nil
              ? "8 to 32 characters, with a capital letter, a small letter, a digit and a symbol."
              : problem ?? "")
        }
      }
      .formStyle(.grouped)
    } buttons: {
      Spacer()
      Button("Cancel") { isShown = false }.keyboardShortcut(.cancelAction)
      Button(account == nil ? "Add…" : "Change…") {
        save(account?.name ?? name, password, access)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(problem != nil)
    }
  }
}

// MARK: Network

struct AddressView: View {
  let model: ComputerModel
  let ask: Ask

  private static func read(_ amt: any Management) async throws -> Addressing? {
    try await amt.addressing()
  }

  var body: some View {
    FromAMT(model: model, read: Self.read) { current in
      if let current {
        AddressForm(current: current) { new in
          ask(
            DangerousChange(
              title: "Change the network address of “\(model.title)”?",
              message: warning(new, from: current),
              button: "Change Address"
            ) { try await model.setAddressing(new, from: current) })
        }
      } else {
        NothingToChange(title: "AMT has no wired network here", systemImage: "network.slash")
      }
    }
  }

  private func warning(_ new: Addressing, from old: Addressing) -> String {
    let change =
      switch new.mode {
      case .automatic: "The network's router gives AMT its address, which may be a different one."
      case .sameAsSystem: "AMT uses the address of the computer's own system."
      case .manual:
        new.address == old.address
          ? "AMT keeps \(new.address)." : "AMT moves from \(old.address) to \(new.address)."
      }
    return change
      + " If this is wrong, AMT can't be reached any more, and has to be fixed at the computer "
      + "itself."
  }
}

private struct AddressForm: View {
  let current: Addressing
  let save: (Addressing) -> Void
  @State private var new: Addressing

  init(current: Addressing, save: @escaping (Addressing) -> Void) {
    self.current = current
    self.save = save
    _new = State(initialValue: current)
  }

  var body: some View {
    DangerPage {
      Form {
        Section {
          LabeledContent("Address", value: current.address)
          Picker("How it's set", selection: $new.mode) {
            Text("Automatic (DHCP)").tag(Addressing.Mode.automatic)
            // Needs Intel's software in that system, so it's only offered where it's in use
            if current.mode == .sameAsSystem {
              Text("Same as the system's").tag(Addressing.Mode.sameAsSystem)
            }
            Text("Manual").tag(Addressing.Mode.manual)
          }
          if new.mode == .manual {
            TextField("IP address", text: $new.address)
            TextField("Subnet mask", text: $new.subnetMask)
            TextField("Router", text: $new.gateway)
            TextField("DNS server", text: $new.dns, prompt: Text("Optional"))
            TextField("Second DNS server", text: $new.secondDNS, prompt: Text("Optional"))
          }
        } footer: {
          Footnote(
            new.problem
              ?? (new.mode == .manual
                ? "Pick an address that nothing else uses. The computer's system needs its own."
                : "This is AMT's own wired connection."))
        }
      }
      .formStyle(.grouped)
    } buttons: {
      Spacer()
      CloseButton(hasChanges: !new.isSameSetting(as: current))
      Button("Change…") { save(new) }
        .keyboardShortcut(.defaultAction)
        .disabled(new.problem != nil || new.isSameSetting(as: current))
    }
  }
}

// MARK: Wi-Fi

struct WiFiView: View {
  let model: ComputerModel
  let ask: Ask

  private static func read(_ amt: any Management) async throws -> WiFi? { try await amt.wifi() }

  var body: some View {
    FromAMT(model: model, read: Self.read) { wifi in
      if let wifi {
        WiFiForm(wifi: wifi, canSendPasswords: model.security.isEncrypted, model: model, ask: ask)
      } else {
        NothingToChange(title: "AMT has no Wi-Fi here", systemImage: "wifi.slash")
      }
    }
  }
}

private struct WiFiForm: View {
  let wifi: WiFi
  let canSendPasswords: Bool
  let model: ComputerModel
  let ask: Ask
  @State private var ssid = ""
  @State private var password = ""

  private var problem: String? {
    if wifi.networks.contains(where: { $0.name == ssid }) { return "AMT already knows it." }
    return WiFi.problem(withSSID: ssid) ?? WiFi.problem(withPassword: password)
  }

  var body: some View {
    DangerPage {
      Form {
        Section {
          Picker(
            "AMT uses Wi-Fi",
            selection: Binding(get: { wifi.use }, set: { new in if let new { set(new) } })
          ) {
            if wifi.use == nil { Text("Unknown").tag(WiFi.Use?.none) }
            ForEach(WiFi.Use.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
          }
        }
        Section("Networks") {
          if wifi.networks.isEmpty { Text("None").foregroundStyle(.secondary) }
          ForEach(wifi.networks) { network in
            LabeledContent {
              Button("Remove…") { remove(network) }.accessibilityLabel("Remove \(network.ssid)")
            } label: {
              Text(network.ssid)
              Text(network.security)
            }
          }
        }
        if canSendPasswords {
          Section {
            TextField("Network name", text: $ssid)
            SecureField("Password", text: $password)
            HStack {
              Spacer()
              Button("Add…", action: add).disabled(problem != nil)
            }
          } header: {
            Text("Add a network")
          } footer: {
            Footnote(ssid.isEmpty ? "For networks with a WPA2 password." : problem ?? "")
          }
        } else {
          NeedsEncryption()
        }
      }
      .formStyle(.grouped)
    } buttons: {
      Spacer()
      CloseButton(hasChanges: !ssid.isEmpty)
    }
  }

  private func set(_ use: WiFi.Use) {
    guard use != wifi.use else { return }
    ask(
      DangerousChange(
        title: "Change when AMT uses Wi-Fi on “\(model.title)”?",
        message: use == .off
          ? "AMT then answers only over a cable. If this computer has none, you lose the "
            + "connection."
          : "AMT can then be reached through the networks in this list.",
        button: "Change"
      ) { try await model.administer { try await $0.setWiFi(use) } })
  }

  private func add() {
    let network = WiFi.Network(ssid: ssid)
    ask(
      DangerousChange(
        title: "Add “\(ssid)” to “\(model.title)”?",
        message: "AMT keeps the password and connects to this network by itself.", button: "Add",
        isAlarming: false
      ) {
        try await model.administer { try await $0.addNetwork(network, password: password) }
      })
  }

  private func remove(_ network: WiFi.Network) {
    ask(
      DangerousChange(
        title: "Remove “\(network.ssid)” from “\(model.title)”?",
        message: "AMT no longer connects to it. If you reach AMT through it now, you lose the "
          + "connection.",
        button: "Remove"
      ) { try await model.administer { try await $0.removeNetwork(network) } })
  }
}

extension WiFi.Use {
  fileprivate var title: String {
    switch self {
    case .off: "Never"
    case .whileOn: "While the computer is on"
    case .alsoAsleep: "Also while it's asleep or off"
    }
  }
}

// MARK: Consent

struct ConsentPolicyView: View {
  let model: ComputerModel
  let ask: Ask
  @State private var choice: ConsentPolicy?

  private var current: ConsentPolicy? {
    model.status.consentRequired.map {
      $0 ? (model.status.consentRequiredForAll ? .everything : .screen) : .never
    }
  }

  var body: some View {
    DangerPage {
      Form {
        Section {
          Picker(
            "Someone at the computer has to agree",
            selection: Binding(get: { choice ?? current }, set: { choice = $0 })
          ) {
            ForEach(ConsentPolicy.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
          }
          .pickerStyle(.radioGroup)
        } footer: {
          Footnote("They agree by reading you a code from the computer's own display.")
        }
      }
      .formStyle(.grouped)
    } buttons: {
      Spacer()
      CloseButton(hasChanges: choice != nil && choice != current)
      Button("Change…") { if let choice { change(to: choice) } }
        .keyboardShortcut(.defaultAction)
        .disabled(choice == nil || choice == current)
    }
  }

  private func change(to policy: ConsentPolicy) {
    ask(
      DangerousChange(
        title: "Change who has to agree on “\(model.title)”?",
        message: policy == .never
          ? "Anyone with the AMT password can then see and control this computer without anybody "
            + "there knowing."
          : "You then need someone at the computer, also to fix it when it doesn't start.",
        button: "Change"
      ) { try await model.administer { try await $0.setConsent(policy) } })
  }
}

extension ConsentPolicy {
  fileprivate var title: String {
    switch self {
    case .never: "Never"
    case .screen: "For the remote screen"
    case .everything: "For everything remote, also starting from another disk"
    }
  }
}

// MARK: Features

struct FeaturesView: View {
  let model: ComputerModel
  let ask: Ask

  var body: some View {
    DangerPage {
      Form {
        Section {
          row(.screen, "Remote screen (KVM)", model.status.remoteScreen)
          row(.console, "Text console (Serial over LAN)", model.status.serialOverLAN)
          row(.storage, "Storage redirection", model.status.storageRedirection)
          row(.port, "Redirection port", model.status.redirectionPort)
        } footer: {
          Footnote("The first three work only while the redirection port is on.")
        }
      }
      .formStyle(.grouped)
    } buttons: {
      Spacer()
      CloseButton()
    }
  }

  @ViewBuilder private func row(_ feature: RemoteFeature, _ title: String, _ isOn: Bool?)
    -> some View
  {
    LabeledContent(title) {
      HStack {
        Text(isOn.onOff)
        if let isOn {
          Button(isOn ? "Turn Off…" : "Turn On…") { toggle(feature, title, isOn) }
            .accessibilityLabel("Turn \(isOn ? "off" : "on") \(title)")
        }
      }
    }
  }

  private func toggle(_ feature: RemoteFeature, _ title: String, _ isOn: Bool) {
    let off =
      switch feature {
      case .screen: "The remote screen closes, for everyone who uses it."
      case .console: "The text console closes, for everyone who uses it."
      case .storage: "Starting the computer from a remote disk no longer works."
      case .port: "The remote screen and the text console stop working for everyone."
      }
    ask(
      DangerousChange(
        title: "\(title): turn it \(isOn ? "off" : "on") for “\(model.title)”?",
        message: isOn ? off : "Anyone with the AMT password can then use it.",
        button: isOn ? "Turn Off" : "Turn On", isAlarming: isOn
      ) { try await model.setFeature(feature, isOn: !isOn) })
  }
}
