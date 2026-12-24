import Foundation
import UserNotifications

/// Shows news as notifications on this Mac. Each kind is off until the person turns it on.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  nonisolated static let power = "notifiesPower"
  nonisolated static let events = "notifiesEvents"

  private let library: Library
  private let settings: UserDefaults

  init(library: Library, settings: UserDefaults = .standard) {
    self.library = library
    self.settings = settings
    super.init()
    library.watchesEvents = { settings.bool(forKey: Self.events) }
    library.onNews = { [weak self] model, news in self?.tell(news, about: model) }
    UNUserNotificationCenter.current().delegate = self
  }

  /// False when macOS doesn't let the app notify
  static func askPermission() async -> Bool {
    (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]))
      ?? false
  }

  private func tell(_ news: News, about model: ComputerModel) {
    guard !model.computer.isDemo, settings.bool(forKey: news.setting) else { return }
    let content = UNMutableNotificationContent()
    content.title = model.title
    content.body = news.text
    content.sound = .default
    content.userInfo = ["computer": model.id.uuidString]
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
  }

  /// Shows the computer that a notification was about
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let id = (response.notification.request.content.userInfo["computer"] as? String)
      .flatMap(UUID.init)
    await MainActor.run {
      if let model = library[id] { library.selection = model.id }
      library.openWindow?(MainView.window, nil)
    }
  }
}

extension News {
  var setting: String {
    if case .event = self { return Notifier.events }
    return Notifier.power
  }

  var text: String {
    switch self {
    case .power(.on): "It's on."
    case .power(.off): "It's off."
    case .power(let state): "Power: \(Optional(state).text)"
    case .stoppedAnswering: "AMT stopped answering."
    case .answersAgain: "AMT answers again."
    case .event(let event): [event.text, event.part].compactMap(\.self).joined(separator: " – ")
    }
  }
}
