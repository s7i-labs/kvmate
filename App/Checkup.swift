import AMTKit

/// Something that keeps the remote screen from working, in plain words
struct Finding: Equatable, Identifiable {
  let title: String
  let advice: String
  /// The app can put it right, after asking
  var canTurnOnScreen = false
  var id: String { title }
}

extension Finding {
  /// - Parameter lastPictureWasBlack: nil when no picture was seen yet
  static func check(_ status: AMTStatus, isStale: Bool, lastPictureWasBlack: Bool?) -> [Finding] {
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
    if status.power == .on, status.activeDisplays == 0 || lastPictureWasBlack == true {
      findings.append(.noDisplay)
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
    Finding.check(status, isStale: isStale, lastPictureWasBlack: screen.seen?.isBlack)
  }
}
