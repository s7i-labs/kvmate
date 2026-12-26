import AMTKit
import SwiftUI
import UniformTypeIdentifiers

/// Shows the text before it is typed: a line break in the wrong place can run a command
struct TypeTextSheet: View {
  static let hides = "hidesTextToType"

  @State private var text: String
  /// Nil for the text console, which takes any character
  private let model: ComputerModel?
  private let isReady: () -> Bool
  private let type: (String) -> Void
  @AppStorage private var isHidden: Bool
  @Environment(\.dismiss) private var dismiss

  init(
    model: ComputerModel, screen: ScreenModel, text: String, settings: UserDefaults = .standard
  ) {
    _text = State(initialValue: text)
    _isHidden = AppStorage(wrappedValue: false, Self.hides, store: settings)
    self.model = model
    isReady = { screen.acceptsInput }
    type = { screen.type($0, as: model.layout) }
  }

  init(console: ConsoleModel, text: String) {
    _text = State(initialValue: text)
    _isHidden = AppStorage(wrappedValue: false, Self.hides)
    model = nil
    isReady = { console.phase == .live }
    type = console.type
  }

  private func canType(_ character: Character) -> Bool {
    model.map { $0.layout.strokes(for: character) != nil } ?? true
  }

  /// Each one once, in the order they appear
  private var skipped: [Character] {
    var seen: Set<Character> = []
    return text.filter { !canType($0) && seen.insert($0).inserted }
  }

  private var warning: String {
    if isHidden { return "Some characters can't be typed and will be left out." }
    let some = skipped.prefix(10).map(String.init).joined(separator: " ")
    return "Can't be typed and will be left out: \(some)" + (skipped.count > 10 ? " …" : "")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Type on the remote computer").font(.headline)
      field.frame(width: 440)
      Toggle("Hide text", isOn: $isHidden)
      if let model {
        Picker(
          "Its keyboard layout",
          selection: Binding(get: { model.layout }, set: { model.layout = $0 })
        ) {
          ForEach(KeyboardLayout.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .fixedSize()
        .help("The layout chosen in the remote computer's system. BIOS setup often uses US.")
      }
      Text("Each line break presses Enter.").font(.callout)
      if !skipped.isEmpty {
        WarningLabel(warning, systemImage: "exclamationmark.triangle.fill", color: .orange)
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

  @ViewBuilder private var field: some View {
    if !isHidden {
      TextEditor(text: $text)
        .font(.system(.body, design: .monospaced))
        .frame(height: 160)
        .border(.separator)
        .accessibilityLabel("Text to type")
    } else if text.contains(where: \.isNewline) {
      // A password field has one line only
      Text(
        "\(text.count) characters on \(text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count) lines"
      )
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, minHeight: 160)
      .border(.separator)
    } else {
      SecureField("Text to type", text: $text).labelsHidden()
    }
  }
}

/// While a long text or sequence is on its way
struct TypingBar: View {
  let typing: ScreenModel.Typing
  let stop: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Text("Typing…").bold()
      ProgressView(value: Double(typing.done), total: Double(typing.total)).frame(width: 160)
        .accessibilityLabel("Typing")
      Button("Stop", action: stop).help("Stop typing (Esc)")
    }
    .padding(12)
    .floating(cornerRadius: 12)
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
