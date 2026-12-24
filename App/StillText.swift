import SwiftUI
import VisionKit

/// A still picture of the remote screen whose text can be selected and copied, read on this Mac
struct StillText: View {
  let screen: ScreenModel
  let picture: CGImage
  @State private var text: String?
  @State private var problem: String?

  var body: some View {
    StillPicture(picture: picture) { result in
      switch result {
      case .success(let found): text = found
      case .failure(let error): problem = error.localizedDescription
      }
    }
    .overlay(alignment: .bottom) {
      HStack(spacing: 12) {
        if text == nil, problem == nil { ProgressView().controlSize(.small) }
        Text(message).fixedSize(horizontal: false, vertical: true)
        Button("Copy All") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text ?? "", forType: .string)
        }
        .disabled(text?.isEmpty != false)
        Button("Done") { screen.still = nil }.keyboardShortcut(.cancelAction)
      }
      .padding(12)
      .floating(cornerRadius: 12)
      .padding()
    }
  }

  private var message: String {
    if let problem { return problem }
    return switch text {
    case nil: "Looking for text…"
    case "": "No text was found."
    default: "The picture is paused. Drag over text to copy it."
    }
  }
}

private struct StillPicture: NSViewRepresentable {
  let picture: CGImage
  let onResult: (Result<String, any Error>) -> Void

  func makeNSView(context: Context) -> NSImageView {
    let view = NSImageView(
      image: NSImage(cgImage: picture, size: CGSize(width: picture.width, height: picture.height)))
    view.imageScaling = .scaleProportionallyUpOrDown
    view.wantsLayer = true
    view.layer?.backgroundColor = .black
    // The window decides its size, not the picture
    for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
      view.setContentCompressionResistancePriority(.defaultLow, for: axis)
      view.setContentHuggingPriority(.defaultLow, for: axis)
    }
    let overlay = ImageAnalysisOverlayView(frame: view.bounds)
    overlay.autoresizingMask = [.width, .height]
    overlay.trackingImageView = view
    overlay.preferredInteractionTypes = .textSelection
    overlay.isSupplementaryInterfaceHidden = true
    view.addSubview(overlay)
    Task {
      do {
        let analysis = try await ImageAnalyzer().analyze(
          picture, orientation: .up, configuration: ImageAnalyzer.Configuration([.text]))
        overlay.analysis = analysis
        onResult(.success(analysis.transcript))
      } catch {
        onResult(.failure(error))
      }
    }
    return view
  }

  func updateNSView(_ view: NSImageView, context: Context) {}
}
