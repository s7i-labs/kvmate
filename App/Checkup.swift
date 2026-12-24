import AMTKit

/// Something that keeps the remote screen from working, in plain words
struct Finding: Equatable, Identifiable {
  let title: String
  let advice: String
  /// The app can put it right, after asking
  var canTurnOnScreen = false
  var canWake = false
  var id: String { title }
}

extension Finding {
  /// - Parameter lastPictureWasBlack: nil when no picture was seen yet
  /// - Parameter answersWhenOff: nil when AMT didn't say
  /// - Parameter screenIsTaken: someone else has it open
  static func check(
    _ status: AMTStatus, isStale: Bool, lastPictureWasBlack: Bool?, answersWhenOff: Bool? = nil,
    screenIsTaken: Bool = false
  ) -> [Finding] {
    if isStale {
      return [
        Finding(
          title: "AMT isn't answering",
          advice: "What you see may be out of date. The computer may be restarting, or its power "
            + "or network cable may be out.")
      ]
    }
    var findings: [Finding] = []
    if status.controlMode == .notSetUp {
      findings.append(
        Finding(
          title: "AMT isn't set up yet",
          advice: "Finish its setup at the computer. Help has the steps."))
    }
    if !status.screenReady {
      findings.append(
        Finding(
          title: "The remote screen is off", advice: "AMT has it, but it's turned off there.",
          canTurnOnScreen: true))
    }
    if status.consentRequired == true {
      findings.append(
        Finding(
          title: "Someone has to be at the computer",
          advice: "It shows a code on its own display before it shares its screen."
            + (status.controlMode == .client
              ? " AMT always asks for that in Client Control Mode." : "")))
    }
    if screenIsTaken {
      findings.append(
        Finding(
          title: "The remote screen is open somewhere else",
          advice: (status.screenUser.map { "It's open at \($0). " } ?? "")
            + "AMT shows it in one place at a time."))
    }
    if status.power == .on, status.isAsleep {
      findings.append(
        Finding(
          title: "The computer is asleep",
          advice: "Its remote screen may be black until it wakes.", canWake: true))
    } else if status.power == .on, lastPictureWasBlack ?? (status.activeDisplays == 0) {
      // A picture says more than AMT's count, which leaves out virtual displays
      findings.append(.noDisplay)
    }
    if answersWhenOff == false {
      findings.append(
        Finding(
          title: "AMT may not answer while the computer is off",
          advice:
            "You then couldn't turn it on from here. In AMT's own menu at the computer (MEBx), "
            + "choose the line with S4-5 under Power Control."))
    }
    return findings
  }

  static let noDisplay = Finding(
    title: "The remote screen may be black",
    advice: "Many computers draw nothing when no display is connected. Connect one, or a small "
      + "plug that acts as one. If the display is only asleep, press a key.")
}

extension ComputerModel {
  var findings: [Finding] {
    Finding.check(
      status, isStale: isStale, lastPictureWasBlack: screen.seen?.isBlack,
      answersWhenOff: answersWhenOff, screenIsTaken: screenIsTaken)
  }
}
