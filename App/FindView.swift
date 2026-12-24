import AMTKit
import SwiftUI

/// Lists the computers on this network that have AMT, to add one without knowing its address
struct FindView: View {
  let library: Library
  var addresses: () -> [String] = { NetworkSearch.addresses() }
  var search: ([String]) -> AsyncStream<String> = { NetworkSearch.search($0) }

  @State private var found: [String] = []
  @State private var selection: String?
  @State private var isLooking = true
  @State private var hasNetwork = true
  @State private var attempt = 0
  @Environment(\.dismiss) private var dismiss

  /// Looking contacts every address, so also a computer that must be left alone
  private var isDisturbing: Bool { library.computers.contains { $0.doNotDisturb } }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Find Computers").font(.headline)
      Text("Computers on this network that answer the way Intel AMT does. No password is sent.")
      List(found, id: \.self, selection: $selection) { address in
        HStack {
          Label(address, systemImage: "desktopcomputer")
          Spacer()
          if let model = library.computer(at: address) {
            Text(model.title == address ? "Already added" : "Already added: \(model.title)")
              .foregroundStyle(.secondary)
          }
        }
      }
      .contextMenu(forSelectionType: String.self) { _ in
      } primaryAction: { chosen in
        if let address = chosen.first { choose(address) }
      }
      .frame(height: 200)
      .overlay { if found.isEmpty { emptyMessage.padding() } }
      HStack {
        if isLooking {
          ProgressView().controlSize(.small)
          Text("Looking…")
        } else {
          Button("Look Again") { attempt += 1 }.disabled(isDisturbing)
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(selection.flatMap(library.computer) == nil ? "Add" : "Show") {
          if let selection { choose(selection) }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(selection == nil)
      }
    }
    .frame(width: 460)
    .padding(20)
    .task(id: "\(attempt) \(isDisturbing)") { await look() }
  }

  @ViewBuilder private var emptyMessage: some View {
    if isDisturbing {
      message(
        "Do Not Disturb is on for a computer. Looking would contact every address on the network, "
          + "so turn it off first.")
    } else if !hasNetwork {
      message("This Mac isn't on a home or office network. VPNs aren't searched.")
    } else if !isLooking {
      message(
        "Nothing answered. AMT has to be set up on a computer first, and Local Network has to be "
          + "allowed for this app in System Settings, Privacy & Security.")
    }
  }

  private func message(_ text: String) -> some View {
    Text(text).multilineTextAlignment(.center)
  }

  private func look() async {
    found = []
    selection = nil
    let addresses = isDisturbing ? [] : addresses()
    hasNetwork = !addresses.isEmpty
    isLooking = hasNetwork
    guard hasNetwork else { return }
    for await address in search(addresses) {
      found.append(address)
      found.sort { $0.compare($1, options: .numeric) == .orderedAscending }
      if selection == nil { selection = address }
    }
    if !Task.isCancelled { isLooking = false }
  }

  private func choose(_ address: String) {
    library.add(address)
    dismiss()
  }
}
