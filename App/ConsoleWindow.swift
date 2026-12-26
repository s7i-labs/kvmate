import AMTKit
import SwiftUI

struct ConsoleWindow: View {
  static let id = "console"
  static let explanation =
    "Shows text from the computer's serial port, such as a Linux login. The computer's system has "
    + "to be set up for it first: see KVMate Help."
  static let textSizes = 10.0...28.0

  let model: ComputerModel
  @Bindable var console: ConsoleModel
  @State private var asking: PowerAction?
  @AppStorage("consoleTextSize") private var textSize = 13.0
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    let size = ConsoleView.size(for: textSize)
    ConsoleView(console: console, textSize: textSize)
      .frame(
        minWidth: min(size.width, 700), idealWidth: size.width, minHeight: min(size.height, 400),
        idealHeight: size.height
      )
      .overlay {
        SessionOverlay(
          model: model, phase: console.phase, purpose: .console,
          open: model.openConsole)
      }
      .overlay { if console.phase == .live, console.isSilent { silence } }
      .driveBar(model)
      .toolbar { toolbar }
      .navigationTitle("\(model.title) – Text Console")
      .navigationSubtitle(subtitle)
      .focusedSceneValue(\.computer, model)
      .focusedSceneValue(\.asking, $asking)
      .sheet(
        isPresented: Binding(
          get: { console.textToType != nil }, set: { if !$0 { console.textToType = nil } })
      ) {
        TypeTextSheet(console: console, text: console.textToType ?? "")
      }
      .consentSheet(model, for: .console) { dismiss() }
      .powerConfirmation(model, asking: $asking)
      .problemAlert(model, isActive: model.phase == .connected)
      .onAppear { model.windowOpened(.console) }
      .onChange(of: model.phase) {
        if model.phase == .connected { model.windowOpened(.console) }
      }
      .onDisappear { model.windowClosed(.console) }
  }

  private var silence: some View {
    VStack(spacing: 10) {
      Text("Connected, but the computer hasn't sent any text").font(.headline)
      Text(
        "Press Return to see if something answers. If nothing does, its system has to be set to "
          + "use the serial port first. Help has the steps for Linux.")
      Button("Open Help") { openWindow(id: HelpView.window) }
    }
    .multilineTextAlignment(.center)
    .padding(24)
    .frame(maxWidth: 420)
    .floating(cornerRadius: 16)
  }

  private var subtitle: String {
    if console.phase == .idle { return "Not connected" }
    return model.computer.isDemo ? "A pretend computer" : model.host
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    EncryptionItem(model: model)
    ToolbarItemGroup {
      Button("Smaller Text", systemImage: "textformat.size.smaller") { textSize -= 1 }
        .keyboardShortcut("-")
        .disabled(textSize <= Self.textSizes.lowerBound)
        .help("Smaller text")
      Button("Bigger Text", systemImage: "textformat.size.larger") { textSize += 1 }
        .keyboardShortcut("+")
        .disabled(textSize >= Self.textSizes.upperBound)
        .help("Bigger text")
      PowerMenu(model: model, asking: $asking, inConsole: true)
    }
  }
}
