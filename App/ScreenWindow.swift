import AMTKit
import SwiftUI

struct ScreenWindow: View {
  static let id = "screen"

  let model: AppModel
  @Bindable var screen: ScreenModel
  @State private var asking: PowerAction?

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
          .background(.regularMaterial, in: .rect(cornerRadius: 10))
          .padding()
        }
      }
      .frame(minWidth: 480, minHeight: 300)
      .background(.black)
      .toolbar { toolbar }
      .windowToolbarFullScreenVisibility(.onHover)
      .navigationSubtitle(subtitle)
      .powerConfirmation(model, asking: $asking)
      .problemAlert(model)
      .onAppear { model.openScreen() }
      // The window may have stayed open since an earlier connection
      .onChange(of: model.phase) {
        if model.phase == .connected, screen.phase == .idle { model.openScreen() }
      }
      .onDisappear { screen.stop() }
  }

  private var subtitle: String {
    screen.phase == .idle ? "Not connected" : model.host
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    ToolbarItem {
      EncryptionLabel(isEncrypted: model.security.isEncrypted)
        .labelStyle(.titleAndIcon).padding(.horizontal, 8)
    }
    ToolbarItemGroup {
      Toggle("View Only", systemImage: "eye", isOn: $screen.isViewOnly)
        .help("Watch without sending the keyboard or the mouse")
      Button("Ctrl-Alt-Del", systemImage: "keyboard.badge.ellipsis") {
        screen.press(Key.control, Key.alt, Key.delete)
      }
      .help("Send Ctrl-Alt-Del. Many systems restart when they get this.")
      .disabled(!screen.acceptsInput)
      Menu("Keys", systemImage: "keyboard") {
        Button("Esc") { screen.press(Key.escape) }
        Button("Enter") { screen.press(Key.enter) }
        Button("Delete") { screen.press(Key.delete) }
        Button("Insert") { screen.press(Key.insert) }
        Divider()
        ForEach(1...12, id: \.self) { number in
          Button("F\(number)") { screen.press(Key.function(number)) }
        }
      }
      .help("Send a key that a Mac keyboard lacks or uses itself")
      .disabled(!screen.acceptsInput)
      PowerMenu(model: model, asking: $asking)
    }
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
    .background(.regularMaterial, in: .rect(cornerRadius: 12))
  }

  @ViewBuilder private var overlay: some View {
    switch screen.phase {
    case .live: EmptyView()
    case .idle:
      message("Not connected", "Connect in the main window first.")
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
      if let detail { Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center) }
      action()
    }
    .padding(24)
    .frame(maxWidth: 420)
    .background(.regularMaterial, in: .rect(cornerRadius: 16))
  }
}
