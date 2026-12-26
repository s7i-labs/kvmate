import SwiftUI

/// The disk image in the computer's drive: how much was read, and taking it out
struct DriveBar: View {
  let model: ComputerModel
  @State private var isAsking = false

  private var drive: DriveModel { model.drive }

  var body: some View {
    HStack(spacing: 10) {
      if let problem = drive.problem {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          .accessibilityHidden(true)
        VStack(alignment: .leading) {
          Text("The computer lost “\(drive.name)”").bold()
          Text(problem)
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button("Close") { drive.problem = nil }
      } else {
        Image(systemName: "opticaldisc").accessibilityHidden(true)
        VStack(alignment: .leading) {
          Text(drive.name).bold().lineLimit(1).truncationMode(.middle)
          Text(progress).monospacedDigit()
        }
        Spacer()
        Button(drive.phase == .inserting ? "Cancel" : "Eject…") {
          if drive.phase == .inserting { drive.eject() } else { isAsking = true }
        }
      }
    }
    .alert("Eject “\(drive.name)”?", isPresented: $isAsking) {
      Button("Eject", role: .destructive) { drive.eject() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "“\(model.title)” loses it at once. If it's still being read, such as during an "
          + "installation, that fails.")
    }
  }

  private var progress: String {
    if drive.phase == .inserting { return "Connecting it to the computer…" }
    if drive.bytesRead == 0 { return "Nothing read yet" }
    let read = Int64(drive.bytesRead).formatted(.byteCount(style: .file))
    if drive.speed < 1 { return "\(read) read" }
    return "\(read) read, \(Int64(drive.speed).formatted(.byteCount(style: .file))) a second"
  }
}

extension View {
  /// Below a remote screen or console, so that it covers nothing
  func driveBar(_ model: ComputerModel) -> some View {
    safeAreaInset(edge: .bottom, spacing: 0) {
      if model.drive.isInUse || model.drive.problem != nil {
        DriveBar(model: model)
          .padding(.horizontal, 14)
          .padding(.vertical, 8)
          .background(.bar)
      }
    }
  }
}
