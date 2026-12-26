import AMTKit
import SwiftUI
import UniformTypeIdentifiers

/// Every power action. Choosing one only asks: use it with `powerConfirmation`.
struct PowerMenu: View {
  let model: ComputerModel
  @Binding var asking: PowerAction?
  /// Offers BIOS setup as text
  var inConsole = false

  /// The gentle ones first, and only when AMT offers them
  private var gentle: [PowerAction] {
    guard model.status.power == .on else { return [] }
    return (model.status.canShutDown ? [.shutDown] : [])
      + (model.status.canRestart ? [.restart] : [])
  }

  private var actions: [PowerAction] {
    let setup = inConsole ? model.status.canBootToTextSetup : model.status.canBootToSetup == true
    return switch model.status.power {
    case .on:
      [.forceRestart] + (setup ? [inConsole ? .restartIntoTextSetup : .restartIntoSetup] : []) + [
        .forceOff
      ]
    case .off, .hibernating: [.on] + (setup ? [inConsole ? .onIntoTextSetup : .onIntoSetup] : [])
    default: [.on, .forceRestart, .forceOff]
    }
  }

  /// Starting from something else, just once
  private var once: [PowerAction] {
    switch model.status.power {
    case .on: model.status.bootDevices.map(PowerAction.restartFrom)
    case .off, .hibernating: model.status.bootDevices.map(PowerAction.onFrom)
    default: []
    }
  }

  var body: some View {
    Menu("Power", systemImage: "power") {
      if model.status.power == .on, model.status.isAsleep {
        // Nothing is lost, so it doesn't ask
        Button("Wake") { Task { await model.wake() } }
        Divider()
      }
      ForEach(gentle, id: \.self, content: button)
      if !gentle.isEmpty { Divider() }
      ForEach(actions, id: \.self, content: button)
      if !once.isEmpty {
        Divider()
        Menu("Start Once From") {
          ForEach(once, id: \.self) { action in
            Button("\(action.device?.title ?? "")…") { asking = action }
          }
        }
      }
    }
    .disabled(model.isWorking || model.phase != .connected)
  }

  private func button(_ action: PowerAction) -> some View {
    Button("\(action.title)…") { asking = action }
  }
}

extension View {
  func powerConfirmation(_ model: ComputerModel, asking: Binding<PowerAction?>) -> some View {
    modifier(PowerConfirmation(model: model, asking: asking))
  }
}

private struct PowerConfirmation: ViewModifier {
  let model: ComputerModel
  @Binding var asking: PowerAction?
  @Environment(\.openWindow) private var openWindow
  /// The one that waits for a disk image
  @State private var choosing: PowerAction?
  @State private var isChoosing = false
  @State private var image: DiskImage?

  func body(content: Content) -> some View {
    content.alert(
      asking?.question(about: "“\(model.title)”") ?? "",
      isPresented: Binding(
        get: { asking != nil && (asking?.device != .image || image != nil) },
        set: { if !$0 { asking = nil } }),
      presenting: asking
    ) { [image] action in
      Button(action.title, role: action.interrupts ? .destructive : nil) {
        Task {
          if let image, action.device == .image {
            await model.perform(action, from: image)
          } else {
            await model.perform(action)
          }
          if action.wantsScreen, model.problem == nil, model.status.screenReady {
            openWindow(id: ScreenWindow.id, value: model.id)
          }
          if action.wantsConsole, model.problem == nil, model.status.consoleReady {
            openWindow(id: ConsoleWindow.id, value: model.id)
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { action in
      Text(action.warning + (action.device == .image ? imageNote : ""))
    }
    .onChange(of: asking) {
      guard asking?.device == .image, image == nil else {
        if asking == nil { image = nil }
        return
      }
      // First the image, and then the question
      choosing = asking
      asking = nil
      isChoosing = true
    }
    .fileImporter(
      isPresented: $isChoosing, allowedContentTypes: [UTType("public.iso-image") ?? .diskImage]
    ) { result in
      guard let action = choosing, case .success(let url) = result else { return }
      choosing = nil
      Task {
        do {
          // Opening it may take a moment, such as from a server
          image = try await Task.detached { try DiskImage(contentsOf: url) }.value
          asking = action
        } catch {
          model.problem = error.localizedDescription
        }
      }
    }
  }

  private var imageNote: String {
    guard let image else { return "" }
    var notes = [
      "It reads “\(image.name)” over the network while it runs, so keep KVMate open and this Mac "
        + "awake until it's done. AMT reads slowly, about 25 MB a minute on one computer we tried, so "
        + "a large system may take a long time to start."
    ]
    if !image.startsComputers {
      notes.append("This image doesn't say that it can start a computer, so it may not work.")
    }
    if model.status.storageRedirection != true || model.status.redirectionPort != true {
      notes.append(
        "AMT's storage redirection is off. This turns it on, and it stays on. Anyone with the AMT "
          + "password can then use it.")
    }
    return "\n\n" + notes.joined(separator: "\n\n")
  }
}

extension PowerAction {
  var title: String {
    switch self {
    case .on: "Power On"
    case .shutDown: "Shut Down"
    case .restart: "Restart"
    case .forceOff: "Force Off"
    case .forceRestart: "Force Restart"
    case .onIntoSetup: "Power On into BIOS Setup"
    case .restartIntoSetup: "Restart into BIOS Setup"
    case .onIntoTextSetup: "Power On into BIOS Setup as Text"
    case .restartIntoTextSetup: "Restart into BIOS Setup as Text"
    case .onFrom(let device): "Power On from \(device.phrase)"
    case .restartFrom(let device): "Force Restart from \(device.phrase)"
    }
  }

  func question(about name: String) -> String {
    switch self {
    case .on: "Turn on \(name)?"
    case .shutDown: "Shut down \(name)?"
    case .restart: "Restart \(name)?"
    case .forceOff: "Force off \(name)?"
    case .forceRestart: "Force \(name) to restart?"
    case .onIntoSetup, .onIntoTextSetup: "Turn on \(name) into BIOS setup?"
    case .restartIntoSetup, .restartIntoTextSetup: "Force \(name) to restart into BIOS setup?"
    case .onFrom(let device): "Turn on \(name) from \(device.name)?"
    case .restartFrom(let device): "Force \(name) to restart from \(device.name)?"
    }
  }

  /// Setup is no use without seeing it, and other systems ask what to do as they start
  var wantsScreen: Bool {
    switch self {
    case .onIntoSetup, .restartIntoSetup: true
    default: device.map { $0 != .disk } ?? false
    }
  }

  var wantsConsole: Bool { self == .onIntoTextSetup || self == .restartIntoTextSetup }

  var interrupts: Bool {
    switch self {
    case .on, .onIntoSetup, .onIntoTextSetup, .onFrom: false
    default: true
    }
  }

  var warning: String {
    let stops =
      "The computer stops at once, without shutting down first. Everything running on it is cut "
      + "off, and unsaved data is lost."
    let waits = "It then waits in BIOS setup, and nothing else runs on it until you leave it."
    let asText =
      "Its BIOS is asked to show setup on the text console. Some can't, and then show it only on "
      + "the computer's display."
    let asks =
      "AMT asks the system to do this properly, so it can save its work first. It may take a few "
      + "minutes, and a system that is stuck may not answer."
    let once = { (device: BootDevice) in
      "It starts from \(device.name) this once, and as usual after that. "
        + device.caution
    }
    return switch self {
    case .shutDown, .restart: asks
    case .on: "This is like pressing the power button."
    case .forceOff:
      "This is like holding the power button. \(stops) It stays off until you turn it on."
    case .forceRestart: "This is like pressing a reset button. \(stops)"
    case .onIntoSetup: "This is like pressing the power button. \(waits)"
    case .restartIntoSetup: "This is like pressing a reset button. \(stops) \(waits)"
    case .onIntoTextSetup: "This is like pressing the power button. \(waits) \(asText)"
    case .restartIntoTextSetup:
      "This is like pressing a reset button. \(stops) \(waits)\n\n\(asText)"
    case .onFrom(let device): "This is like pressing the power button. \(once(device))"
    case .restartFrom(let device):
      "This is like pressing a reset button. \(stops)\n\n\(once(device))"
    }
  }
}

extension BootDevice {
  var title: String {
    switch self {
    case .network: "Network"
    case .disk: "Its Own Disk"
    case .disc: "CD or DVD"
    case .recovery: "Windows Recovery"
    case .image: "Disk Image on This Mac"
    }
  }

  fileprivate var phrase: String {
    switch self {
    case .network: "the Network"
    case .disk: "Its Own Disk"
    case .disc: "a CD or DVD"
    case .recovery: "Windows Recovery"
    case .image: "a Disk Image"
    }
  }

  fileprivate var name: String {
    switch self {
    case .network: "the network"
    case .disk: "its own disk"
    case .disc: "a CD or DVD"
    case .recovery: "Windows Recovery"
    case .image: "a disk image on this Mac"
    }
  }

  fileprivate var caution: String {
    switch self {
    case .network:
      "Something on the network has to offer a system to start, and that system may change the "
        + "computer, such as by installing itself."
    case .disk: "Its BIOS picks which disk, if there are several."
    case .disc: "The disc has to be in the computer's own drive."
    case .recovery:
      "These are the repair tools of the Windows on it. If its disk is encrypted, they ask for the "
        + "BitLocker recovery key."
    case .image:
      "What it starts may change the computer, such as by installing itself. If Secure Boot is on, "
        + "it may refuse the image."
    }
  }
}
