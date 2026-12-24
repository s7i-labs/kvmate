import SwiftUI

struct SettingsView: View {
  static let menuBar = "showsInMenuBar"
  static let connectsAtLaunch = "connectsAtLaunch"

  let server: AssistantServer
  @AppStorage(SettingsView.menuBar) private var showsInMenuBar = false
  @AppStorage(SettingsView.connectsAtLaunch) private var connectsAtLaunch = false
  @AppStorage(Notifier.power) private var notifiesPower = false
  @AppStorage(Notifier.events) private var notifiesEvents = false
  @State private var mayNotify = true
  @State private var wasCopied = false

  private var command: String {
    "claude mcp add --scope user --transport http kvmate \(server.address) "
      + "--header \"Authorization: Bearer \(server.token)\""
  }

  var body: some View {
    Form {
      Section("General") {
        Toggle("Show KVMate in the menu bar", isOn: $showsInMenuBar)
        Toggle("Connect to saved computers when KVMate opens", isOn: $connectsAtLaunch)
      }
      Section {
        Toggle("A computer turns on or off, or stops answering", isOn: $notifiesPower)
        Toggle("Its hardware records a warning", isOn: $notifiesEvents)
        if !mayNotify, notifiesPower || notifiesEvents {
          WarningLabel(
            "macOS doesn't let KVMate notify you. Allow it in System Settings, Notifications.",
            systemImage: "exclamationmark.triangle.fill", color: .orange)
        }
      } header: {
        Text("Notify me when")
      } footer: {
        Text("For connected computers, while KVMate is open and this Mac is awake.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .onChange(of: [notifiesPower, notifiesEvents]) { _, new in
        if new.contains(true) { Task { mayNotify = await Notifier.askPermission() } }
      }
      Section {
        Toggle(
          "Let assistants on this Mac see your computers",
          isOn: Binding(
            get: { server.isOn }, set: { $0 ? server.turnOn() : server.turnOff() }))
        if let problem = server.problem {
          WarningLabel(problem, systemImage: "exclamationmark.triangle.fill", color: .red)
        }
      } header: {
        Text("Assistants")
      } footer: {
        Text(
          "They can see the screen and status of every computer that you connected to and whose "
            + "password is saved. They can't type, change power or see a password. What they see "
            + "goes to the assistant's maker. Do Not Disturb keeps them away from a computer."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if server.isOn {
        Section("Connect an assistant") {
          LabeledContent("Address", value: server.address)
          LabeledContent("For Claude Code") {
            Button(wasCopied ? "Copied" : "Copy Command") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(command, forType: .string)
              wasCopied = true
            }
          }
          LabeledContent("The command holds a secret token") {
            Button("New Token") {
              server.makeToken()
              wasCopied = false
            }
            .help("The old one stops working at once")
          }
        }
        Section("Latest requests") {
          if server.log.isEmpty { Text("None yet").foregroundStyle(.secondary) }
          ForEach(server.log.prefix(8)) { entry in
            LabeledContent(entry.text) { Text(entry.date, style: .time) }
          }
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 500)
    .fixedSize(horizontal: false, vertical: true)
  }
}
