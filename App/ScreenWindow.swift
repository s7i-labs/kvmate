import AMTKit
import SwiftUI

struct ScreenWindow: View {
  static let id = "screen"

  let model: ComputerModel
  @Bindable var screen: ScreenModel
  @State private var asking: PowerAction?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    ScreenView(screen: screen)
      .overlay { overlay }
      .overlay(alignment: .top) {
        if screen.showsDisplayHint { displayHint.padding() }
      }
      .overlay(alignment: .bottom) {
        if let damage = screen.damage {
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
      .toolbar { toolbar }
      .windowToolbarFullScreenVisibility(.onHover)
      .navigationTitle(model.title)
      .navigationSubtitle(subtitle)
      .focusedSceneValue(\.computer, model)
      .focusedSceneValue(\.asking, $asking)
      .focusedSceneValue(\.screen, screen)
      .sheet(isPresented: isSet($screen.textToType)) {
        TypeTextSheet(screen: screen, text: screen.textToType ?? "")
      }
      .sheet(isPresented: Binding(get: { model.consent != nil }, set: { _ in })) {
        ConsentSheet(model: model) {
          model.cancelConsent()
          dismiss()
        }
      }
      .fileExporter(
        isPresented: isSet($screen.pictureToSave), document: screen.pictureToSave,
        contentType: .png, defaultFilename: "\(model.title) screenshot"
      ) { result in
        if case .failure(let error) = result { model.problem = error.localizedDescription }
      }
      .powerConfirmation(model, asking: $asking)
      .problemAlert(model)
      .onAppear { model.windowOpened() }
      // The window may have stayed open since an earlier connection
      .onChange(of: model.phase) {
        if model.phase == .connected { model.windowOpened() }
      }
      .onDisappear { model.windowClosed() }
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
    if !model.computer.isDemo {
      // Glass behind it would make it look like a button
      if #available(macOS 26, *) {
        ToolbarItem { encryption }.sharedBackgroundVisibility(.hidden)
      } else {
        ToolbarItem { encryption }
      }
    }
    ToolbarItemGroup {
      ViewOnlyToggle(screen: screen)
        .help("Watch without sending the keyboard or the mouse")
      Menu("Keys", systemImage: "keyboard") {
        KeyItems(screen: screen)
      }
      .help("Send a key that a Mac keyboard lacks or uses itself, or type text")
      .disabled(!screen.acceptsInput)
      Button("Save Screenshot", systemImage: "camera") { screen.savePicture() }
        .help("Save a picture of the remote screen")
        .disabled(screen.image == nil)
      PowerMenu(model: model, asking: $asking)
    }
  }

  private var encryption: some View {
    EncryptionLabel(isEncrypted: model.security.isEncrypted)
      .labelStyle(.titleAndIcon).padding(.horizontal, 8)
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

  @ViewBuilder private var overlay: some View {
    switch screen.phase {
    case .live: EmptyView()
    case .idle:
      if model.phase != .connected {
        message("Not connected", "Connect in the main window first.")
      } else if model.consent == nil {
        message("The remote screen is closed", nil) {
          Button("Open") { model.openScreen() }
        }
      }
    case .connecting:
      message("Connecting…", nil, isBusy: true)
    case .reconnecting(let reason, let attempt):
      message(
        "Reconnecting…",
        "\(reason)\nThis is normal while the computer restarts. Attempt \(attempt).", isBusy: true)
    case .failed(let reason):
      message("The remote screen isn't available", reason) {
        Button("Try Again") { model.openScreen() }
      }
    }
  }

  private func message(
    _ title: String, _ detail: String?, isBusy: Bool = false,
    @ViewBuilder action: () -> some View = { EmptyView() }
  ) -> some View {
    VStack(spacing: 10) {
      if isBusy { ProgressView() }
      Text(title).font(.headline)
      if let detail { Text(detail).multilineTextAlignment(.center) }
      action()
    }
    .padding(24)
    .frame(maxWidth: 420)
    .floating(cornerRadius: 16)
  }
}

extension View {
  /// For messages that float over the remote screen, which is mostly dark
  @ViewBuilder fileprivate func floating(cornerRadius: CGFloat) -> some View {
    if #available(macOS 26, *) {
      glassEffect(in: .rect(cornerRadius: cornerRadius)).environment(\.colorScheme, .dark)
    } else {
      background(.regularMaterial, in: .rect(cornerRadius: cornerRadius))
        .environment(\.colorScheme, .dark)
    }
  }
}
