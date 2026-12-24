import SwiftUI

@main
struct AMTRemoteApp: App {
  static let screenWindow = "screen"

  @State private var model = AppModel()

  var body: some Scene {
    Window("AMT Remote", id: "main") {
      MainView(model: model)
    }
    .windowResizability(.contentSize)
    .commands {
      CommandGroup(replacing: .help) { AcknowledgementsButton() }
    }

    Window("Remote Screen", id: Self.screenWindow) {
      ScreenWindow(model: model, screen: model.screen)
    }
    .defaultSize(width: 1100, height: 720)
    .restorationBehavior(.disabled)
    .defaultLaunchBehavior(.suppressed)

    Window("Acknowledgements", id: AcknowledgementsView.window) { AcknowledgementsView() }
      .defaultSize(width: 620, height: 520)
      .restorationBehavior(.disabled)
      .defaultLaunchBehavior(.suppressed)
  }
}
