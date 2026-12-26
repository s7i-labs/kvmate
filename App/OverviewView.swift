import AMTKit
import SwiftUI

/// What the remote screen showed last. It's never opened just for this.
struct LastPicture: View {
  let model: ComputerModel

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ZStack {
        RoundedRectangle(cornerRadius: 8).fill(.black)
        if let seen = model.screen.seen {
          Image(decorative: seen.image, scale: 1).resizable().scaledToFit()
        } else {
          Image(systemName: "display").font(.system(size: 40)).foregroundStyle(.white)
        }
      }
      .clipShape(.rect(cornerRadius: 8))
      .frame(width: 208, height: 130)
      .accessibilityElement()
      .accessibilityLabel(
        model.screen.seen == nil ? "No picture of the screen yet" : "The last picture of the screen"
      )
      if let seen = model.screen.seen {
        Text("Seen \(seen.date.formatted(date: .omitted, time: .shortened))")
          .font(.callout).foregroundStyle(.secondary)
      }
    }
  }
}

struct OverviewView: View {
  let model: ComputerModel
  @Environment(\.openWindow) private var openWindow
  @State private var turningOn: SessionPurpose?

  private var status: AMTStatus { model.status }

  var body: some View {
    Form {
      Section {
        HStack(alignment: .top, spacing: 16) {
          LastPicture(model: model)
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Circle().fill(status.power == .on ? .green : .secondary).frame(width: 9)
              Text("Power: \(status.powerText)").font(.headline)
              if model.isWorking { ProgressView().controlSize(.small) }
            }
            if !model.computer.isDemo {
              Text(model.host).textSelection(.enabled)
              EncryptionLabel(isEncrypted: model.security.isEncrypted)
            }
            Button("Open Remote Screen") { openWindow(id: ScreenWindow.id, value: model.id) }
              .keyboardShortcut(.defaultAction)
              .controlSize(.large)
              .disabled(!status.screenReady)
            if status.consoleReady {
              Button("Open Text Console") { openWindow(id: ConsoleWindow.id, value: model.id) }
                .help(ConsoleWindow.explanation)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if model.drive.isInUse || model.drive.problem != nil {
        Section("Disk image") { DriveBar(model: model) }
      }
      Section("Checkup") {
        ForEach(model.findings) { finding in
          HStack {
            Label {
              Text(finding.title)
              Text(finding.advice)
            } icon: {
              Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Spacer()
            if finding.canTurnOnScreen {
              Button("Turn On…") { turningOn = .screen }.disabled(model.isWorking)
            }
            if finding.canWake {
              Button("Wake") { Task { await model.wake() } }.disabled(model.isWorking)
            }
          }
        }
        if model.findings.isEmpty {
          WarningLabel(
            "Nothing found that would stop the remote screen",
            systemImage: "checkmark.circle.fill", color: .green)
        }
      }
      Section {
        DoNotDisturbToggle(model: model)
        LabeledContent("Connected") {
          Button("Disconnect", action: model.disconnect).disabled(!model.canDisconnect)
        }
      }
    }
    .formStyle(.grouped)
    .turnOnAlert(model, $turningOn)
  }
}

/// What AMT is and does on this computer, and everything that changes it
struct AMTView: View {
  let model: ComputerModel
  @State private var turningOn: SessionPurpose?

  private var status: AMTStatus { model.status }

  var body: some View {
    Form {
      Section("Intel AMT") {
        LabeledContent("Version", value: status.version ?? "Unknown")
        LabeledContent("Control mode", value: status.controlMode.text)
        LabeledContent(
          "Consent at the computer",
          value: status.consentRequired.text(yes: "Required", no: "Not required"))
      }
      Section("Remote features") {
        LabeledContent("Remote screen (KVM)", value: status.remoteScreen.onOff)
        LabeledContent("Text console (Serial over LAN)") {
          HStack {
            Text(status.serialOverLAN.onOff)
            // Nil when this AMT has none
            if !status.consoleReady, status.serialOverLAN != nil {
              Button("Turn On…") { turningOn = .console }.disabled(model.isWorking)
                .help(ConsoleWindow.explanation)
            }
          }
        }
        LabeledContent("Storage redirection", value: status.storageRedirection.onOff)
        LabeledContent("Redirection port", value: status.redirectionPort.onOff)
      }
      if let minutes = status.screenTimeout { ScreenTimeoutSection(model: model, minutes: minutes) }
      Section {
        ForEach(ComputerModel.Danger.allCases) { danger in
          LabeledContent(danger.title) {
            Button("Change…") { model.danger = danger }
              .disabled(model.isWorking)
              .accessibilityLabel("Change \(danger.title)")
          }
        }
      } header: {
        Label("Danger", systemImage: "exclamationmark.triangle")
      } footer: {
        Text("A mistake here can lock you out of AMT. Each change asks you first.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .formStyle(.grouped)
    .turnOnAlert(model, $turningOn)
  }
}

private struct ScreenTimeoutSection: View {
  let model: ComputerModel
  let minutes: Int

  /// With the one it's set to, which can be any
  private var choices: [Int] { Set([3, 10, 30, minutes]).subtracting([0]).sorted() }

  var body: some View {
    Section {
      Picker(
        "Close an unused remote screen",
        selection: Binding(
          get: { minutes }, set: { new in Task { await model.setScreenTimeout(minutes: new) } })
      ) {
        ForEach(choices, id: \.self) {
          Text("After \($0) \($0 == 1 ? "minute" : "minutes")").tag($0)
        }
        Divider()
        Text("Never").tag(0)
      }
      .disabled(model.isWorking)
    } footer: {
      Text(
        "AMT shows the remote screen in one place at a time, so one left open keeps others out. "
          + "This applies to everyone who uses it."
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

extension View {
  fileprivate func turnOnAlert(_ model: ComputerModel, _ turningOn: Binding<SessionPurpose?>)
    -> some View
  {
    alert(
      "Turn on the \(turningOn.wrappedValue == .console ? "text console" : "remote screen") of "
        + "“\(model.title)”?",
      isPresented: Binding(
        get: { turningOn.wrappedValue != nil }, set: { if !$0 { turningOn.wrappedValue = nil } }),
      presenting: turningOn.wrappedValue
    ) { purpose in
      Button("Turn On") {
        Task {
          purpose == .screen ? await model.enableRemoteScreen() : await model.enableConsole()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { purpose in
      Text(
        "This changes AMT's settings on the computer: the redirection port and "
          + (purpose == .screen ? "the remote screen (KVM)" : "Serial over LAN")
          + " are turned on, and stay on. Anyone with the AMT password can then use them.")
    }
  }
}
