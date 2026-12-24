import SwiftUI

/// The license and notice of the code this app is based on. The license asks for both to be
/// included with every copy.
struct AcknowledgementsView: View {
  static let window = "acknowledgements"

  static let text = "\(read("Notice"))\n\n\(read("Apache-2.0"))"

  private static func read(_ name: String) -> String {
    guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
      let text = try? String(contentsOf: url, encoding: .utf8)
    else { return "\(name) is missing." }
    return text
  }

  var body: some View {
    ScrollView {
      Text(Self.text)
        .font(.system(.body, design: .monospaced))
        .textSelection(.enabled)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct AcknowledgementsButton: View {
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Button("Acknowledgements") { openWindow(id: AcknowledgementsView.window) }
  }
}
