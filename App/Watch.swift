import AMTKit
import Foundation

/// What a person may want to hear about while they do something else
enum News: Equatable {
  case power(PowerState)
  case stoppedAnswering, answersAgain
  case event(HardwareEvent)
}

/// Compares each answer from a computer with the ones before, and says what is news
struct Watch {
  /// One lost answer is nothing to interrupt anybody for
  private static let missesToTell = 3

  private var power: PowerState?
  /// How often in a row AMT didn't answer
  private var misses = 0
  private var newestEvent: Date?

  init(power: PowerState? = nil) { self.power = power }

  /// - Parameter isOwnDoing: right after a change made in the app, which is no news
  mutating func answered(_ new: PowerState?, isOwnDoing: Bool = false) -> [News] {
    var news: [News] = misses >= Self.missesToTell ? [.answersAgain] : []
    misses = 0
    if let new {
      if let power, new != power, !isOwnDoing { news.append(.power(new)) }
      power = new
    }
    return news
  }

  mutating func missed() -> [News] {
    misses += 1
    return misses == Self.missesToTell ? [.stoppedAnswering] : []
  }

  /// Warnings that came since the last time. The first time only notes where the log is.
  mutating func read(_ events: [HardwareEvent]) -> [News] {
    let newest = events.map(\.date).max() ?? .distantPast
    defer { newestEvent = max(newest, newestEvent ?? .distantPast) }
    guard let newestEvent else { return [] }
    // The same event can seem to move a little, since AMT's clock is only read to the second
    return events.filter {
      $0.severity != .information && $0.date.timeIntervalSince(newestEvent) > 5
    }
    .sorted { $0.date < $1.date }.suffix(3).map(News.event)
  }
}
