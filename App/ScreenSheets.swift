import AMTKit
import SwiftUI
import UniformTypeIdentifiers

/// Shows the text before it is typed: a line break in the wrong place can run a command
struct TypeTextSheet: View {
  @State var text: String
  private let canType: (Character) -> Bool
  private let isReady: () -> Bool
  private let type: (String) -> Void
  private let note: String
  @Environment(\.dismiss) private var dismiss

  init(screen: ScreenModel, text: String) {
    _text = State(initialValue: text)
    canType = { Key.typing($0) != nil }
    isReady = { screen.acceptsInput }
    type = screen.type
    note = "It's typed as on a US keyboard. Each line break presses Enter."
  }

  init(console: ConsoleModel, text: String) {
    _text = State(initialValue: text)
    canType = { _ in true }
    isReady = { console.phase == .live }
    type = console.type
    note = "Each line break presses Enter."
  }

  private var skipped: Int { text.count { !canType($0) } }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Type on the remote computer").font(.headline)
      TextEditor(text: $text)
        .font(.system(.body, design: .monospaced))
        .frame(width: 440, height: 160)
        .border(.separator)
        .accessibilityLabel("Text to type")
      Text(note).font(.callout)
      if skipped > 0 {
        WarningLabel(
          skipped == 1
            ? "1 character can't be typed and will be left out."
            : "\(skipped) characters can't be typed and will be left out.",
          systemImage: "exclamationmark.triangle.fill", color: .orange)
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Type") {
          type(text)
          dismiss()
        }
        .keyboardShortcut(.return, modifiers: .command)
        .buttonStyle(.borderedProminent)
        .disabled(!text.contains(where: canType) || !isReady())
      }
    }
    .padding(20)
  }
}

/// The computer shows a code on its own display, and AMT wants it before it shares the screen
struct ConsentSheet: View {
  let model: ComputerModel
  let onCancel: () -> Void
  @State private var code = ""

  private var isBusy: Bool { model.consent == .requesting }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Enter the code from \(model.title)").font(.headline)
      Text("The computer shows a six-digit code on its own display. Ask someone there to read it.")
        .fixedSize(horizontal: false, vertical: true)
      TextField("Code", text: $code)
        .font(.title2.monospacedDigit())
        .frame(width: 140)
        .onChange(of: code) { code = String(code.filter(\.isNumber).prefix(6)) }
      if model.consent == .wrongCode {
        WarningLabel(
          "That code wasn't right. Check the display, which may show a new one.",
          systemImage: "exclamationmark.triangle.fill", color: .red)
      }
      HStack {
        if isBusy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
        Button("Continue") {
          model.giveConsent(code: code)
          code = ""
        }
        .keyboardShortcut(.defaultAction)
        .disabled(code.count != 6 || isBusy)
      }
    }
    .padding(20)
    .frame(width: 400)
    .interactiveDismissDisabled()
  }
}

struct Picture: FileDocument {
  static let readableContentTypes = [UTType.png]
  let data: Data

  init(data: Data) { self.data = data }

  init(configuration: ReadConfiguration) throws {
    data = configuration.file.regularFileContents ?? Data()
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
