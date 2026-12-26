import AMTKit
import XCTest

@MainActor
final class WatchTests: XCTestCase {
  func testTellsWhenPowerChanges() {
    var watch = Watch(power: .on)
    XCTAssertEqual(watch.answered(.on), [])
    XCTAssertEqual(watch.answered(nil), [], "Unknown is no news")
    XCTAssertEqual(watch.answered(.off), [.power(.off)])
    XCTAssertEqual(watch.answered(.on, isOwnDoing: true), [])
    XCTAssertEqual(watch.answered(.on), [])
  }

  func testOneLostAnswerIsNoNews() {
    var watch = Watch(power: .on)
    XCTAssertEqual(watch.missed() + watch.missed() + watch.answered(.on), [])
    XCTAssertEqual(watch.missed() + watch.missed() + watch.missed(), [.stoppedAnswering])
    XCTAssertEqual(watch.missed(), [], "Only once")
    XCTAssertEqual(watch.answered(.off), [.answersAgain, .power(.off)])
  }

  func testTellsOnlyOfNewWarnings() {
    func event(_ seconds: Double, _ severity: HardwareEvent.Severity) -> HardwareEvent {
      HardwareEvent(
        id: 0, date: Date(timeIntervalSince1970: seconds), text: "Fan", part: nil,
        severity: severity)
    }
    var watch = Watch()
    let old = event(1000, .critical)
    XCTAssertEqual(watch.read([old]), [], "It was there before")
    XCTAssertEqual(watch.read([event(1001, .critical)]), [], "The same one, a second off")
    let new = event(2000, .warning)
    XCTAssertEqual(watch.read([new, event(1900, .information), old]), [.event(new)])
    XCTAssertEqual(watch.read([new, old]), [])
  }

  func testAnEmptyLogThatGetsItsFirstEvent() {
    var watch = Watch()
    XCTAssertEqual(watch.read([]), [])
    let first = HardwareEvent(
      id: 0, date: .now, text: "Too hot", part: nil, severity: .critical)
    XCTAssertEqual(watch.read([first]), [.event(first)])
  }

  func testCheckup() {
    var status = AMTStatus()
    status.power = .on
    status.redirectionPort = true
    status.remoteScreen = true
    status.controlMode = .admin
    status.displays = [0]
    func titles(isStale: Bool = false, black: Bool? = nil) -> [String] {
      Finding.check(status, isStale: isStale, lastPictureWasBlack: black).map(\.title)
    }
    XCTAssertEqual(titles(black: false), [])
    XCTAssertEqual(titles(black: true), [Finding.noDisplay.title])
    XCTAssertEqual(titles(isStale: true, black: true), ["AMT isn't answering"])
    status.displays = []
    XCTAssertEqual(titles(), [Finding.noDisplay.title])
    XCTAssertEqual(titles(black: false), [], "AMT doesn't count virtual displays")
    status.isAsleep = true
    XCTAssertEqual(titles(black: true), ["The computer is asleep"])
    XCTAssertEqual(status.powerText, "Asleep")
    let more = Finding.check(
      status, isStale: false, lastPictureWasBlack: nil, answersWhenOff: false, screenIsTaken: true)
    XCTAssertEqual(more.count, 3)
    status.power = .off
    XCTAssertEqual(titles(black: true), [], "It's black because it's off")
    status.remoteScreen = false
    status.consentRequired = true
    XCTAssertEqual(titles(), ["The remote screen is off", "Someone has to be at the computer"])
  }

  func testPowerQuestionsNameTheComputer() {
    let actions: [PowerAction] = [
      .on, .shutDown, .restart, .forceOff, .forceRestart, .onIntoSetup, .restartIntoSetup,
      .onIntoTextSetup, .restartIntoTextSetup, .onFrom(.disk), .restartFrom(.network),
      .restartFrom(.recovery), .restartFrom(.image),
    ]
    for action in actions { XCTAssertTrue(action.question(about: "“nas”").contains("“nas”")) }
  }
}
