import AMTKit
import SwiftUI

struct ScreenWindow: View {
  static let id = "screen"

  let model: ComputerModel
  @Bindable var screen: ScreenModel
  @State private var asking: PowerAction?
  @Environment(\.dismiss) private var dismiss
  @Environment(Library.self) private var library: Library?

  var body: some View {
    ScreenView(screen: screen)
      .overlay {
        SessionOverlay(
          model: model, phase: screen.phase, purpose: .screen, open: model.openScreen)
      }
      .overlay(alignment: .top) {
        if screen.showsDisplayHint {
          displayHint.padding()
        } else if screen.showsBlackHint, model.status.power == .on, screen.still == nil {
          blackHint.padding()
        }
      }
      .overlay { if let still = screen.still { StillText(screen: screen, picture: still) } }
      .overlay(alignment: .bottom) {
        if let typing = screen.typing, typing.isLong {
          TypingBar(typing: typing, stop: screen.stopTyping).padding()
        } else if let damage = screen.damage {
          HStack {
            Text("Part of the picture is missing: \(damage)").textSelection(.enabled)
            Button("Close", systemImage: "xmark") { screen.damage = nil }
              .labelStyle(.iconOnly).buttonStyle(.borderless)
          }
          .padding(10)
          .floating(cornerRadius: 10)
          .padding()
        }
      }
      .frame(minWidth: 480, minHeight: 300)
      .background(.black)
      .driveBar(model)
      .toolbar { toolbar }
      .windowToolbarFullScreenVisibility(.onHover)
      .navigationTitle(model.title)
      .navigationSubtitle(subtitle)
      .focusedSceneValue(\.computer, model)
      .focusedSceneValue(\.asking, $asking)
      .focusedSceneValue(\.screen, screen)
      .sheet(isPresented: isSet($screen.textToType)) {
        TypeTextSheet(model: model, screen: screen, text: screen.textToType ?? "")
      }
      .sheet(isPresented: $screen.isEditingKeys) {
        if let library { OwnKeysSheet(keys: library.ownKeys) }
      }
      .consentSheet(model, for: .screen) { dismiss() }
      .fileExporter(
        isPresented: isSet($screen.pictureToSave), document: screen.pictureToSave,
        contentType: .png, defaultFilename: "\(model.title) screenshot"
      ) { result in
        if case .failure(let error) = result { model.problem = error.localizedDescription }
      }
      .powerConfirmation(model, asking: $asking)
      .problemAlert(model, isActive: model.phase == .connected)
      .onAppear { model.windowOpened(.screen) }
      // The window may have stayed open since an earlier connection
      .onChange(of: model.phase) {
        if model.phase == .connected { model.windowOpened(.screen) }
      }
      .onDisappear { model.windowClosed(.screen) }
  }

  private func isSet<T>(_ value: Binding<T?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
  }

  private var subtitle: String {
    if screen.phase == .idle { return "Not connected" }
    if model.assistantIsLooking { return "An assistant is looking too" }
    return model.computer.isDemo ? "A pretend computer" : model.host
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    EncryptionItem(model: model)
    ToolbarItemGroup {
      ViewOnlyToggle(screen: screen)
        .help("Watch without sending the keyboard or the mouse")
      Menu("Keys", systemImage: "keyboard") {
        KeyItems(model: model, screen: screen, ownKeys: library?.ownKeys)
      }
      .help("Send a key that a Mac keyboard lacks or uses itself, or type text")
      .disabled(!screen.acceptsInput)
      SelectTextToggle(screen: screen)
      DisplayMenu(model: model)
      Button("Save Screenshot", systemImage: "camera") { screen.savePicture() }
        .help("Save a picture of the remote screen")
        .disabled(screen.image == nil)
      PowerMenu(model: model, asking: $asking)
    }
  }

  private var blackHint: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading) {
        Text("The picture is all black").bold()
        Text(Finding.noDisplay.advice).fixedSize(horizontal: false, vertical: true)
      }
      Button("Close", systemImage: "xmark") { screen.showsBlackHint = false }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .padding(12)
    .frame(maxWidth: 520)
    .floating(cornerRadius: 12)
  }

  private var displayHint: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading) {
        Text("More than one display is connected").bold()
        Text(
          screen.isViewOnly
            ? "If AMT asks which to show, turn off View Only to answer."
            : "If AMT asks which to show, F1 switches and Enter accepts.")
      }
      Button("Switch (F1)") { screen.press(Key.function(1)) }.disabled(!screen.acceptsInput)
      Button("Use This (Enter)") { screen.press(Key.enter) }.disabled(!screen.acceptsInput)
      Button("Close", systemImage: "xmark") { screen.showsDisplayHint = false }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .padding(12)
    .floating(cornerRadius: 12)
  }
}
