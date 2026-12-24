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

    Window("Remote Screen", id: Self.screenWindow) {
      ScreenWindow(model: model, screen: model.screen)
    }
    .defaultSize(width: 1100, height: 720)
    .restorationBehavior(.disabled)
    .defaultLaunchBehavior(.suppressed)
  }
}
