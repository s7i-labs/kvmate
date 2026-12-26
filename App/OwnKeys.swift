import AMTKit
import Foundation
import Observation

/// Keys that the person saved under a name, such as F10 pressed 20 times to open BIOS setup
struct KeySequence: Codable, Equatable, Identifiable {
  struct Step: Codable, Equatable, Identifiable {
    static let mostTimes = 60

    var id = UUID()
    /// The ID of a `NamedKey`
    var key: String
    var control = false
    var alt = false
    var shift = false
    var windows = false
    var times = 1
    /// Seconds after each press
    var pause = 0.1

    var title: String {
      let names = [
        control ? "Ctrl" : nil, alt ? "Alt" : nil, shift ? "Shift" : nil,
        windows ? "Windows" : nil, NamedKey[key]?.title ?? key,
      ]
      return names.compactMap(\.self).joined(separator: "-") + (times > 1 ? " × \(times)" : "")
    }

    func strokes(_ layout: KeyboardLayout) -> [Stroke] {
      guard let key = NamedKey[key]?.code(on: layout) else { return [] }
      let held = [
        control ? Key.control : nil, alt ? Key.alt : nil, shift ? Key.shift : nil,
        windows ? Key.windows : nil,
      ]
      let stroke = Stroke(
        held.compactMap(\.self) + [key],
        pause: max(.seconds(min(max(pause, 0), 10)), Stroke.shortestPause))
      return Array(repeating: stroke, count: min(max(times, 1), Self.mostTimes))
    }
  }

  var id = UUID()
  var name = ""
  var steps = [Step(key: "f10")]

  var title: String {
    let name = name.trimmingCharacters(in: .whitespaces)
    return name.isEmpty ? steps.map(\.title).joined(separator: ", ") : name
  }

  func strokes(_ layout: KeyboardLayout) -> [Stroke] { steps.flatMap { $0.strokes(layout) } }
}

/// A key that can be part of a sequence
struct NamedKey: Identifiable {
  let id: String
  let title: String
  private let code: UInt32

  static let groups: [[NamedKey]] = [
    (1...12).map { NamedKey(id: "f\($0)", title: "F\($0)", code: Key.function($0)) },
    [
      NamedKey(id: "escape", title: "Esc", code: Key.escape),
      NamedKey(id: "enter", title: "Enter", code: Key.enter),
      NamedKey(id: "tab", title: "Tab", code: Key.tab),
      NamedKey(id: "space", title: "Space", code: 0x20),
      NamedKey(id: "backspace", title: "Backspace", code: Key.backspace),
      NamedKey(id: "delete", title: "Delete", code: Key.delete),
      NamedKey(id: "insert", title: "Insert", code: Key.insert),
      NamedKey(id: "printscreen", title: "Print Screen", code: Key.printScreen),
    ],
    [
      NamedKey(id: "up", title: "Up", code: 0xFF52),
      NamedKey(id: "down", title: "Down", code: 0xFF54),
      NamedKey(id: "left", title: "Left", code: 0xFF51),
      NamedKey(id: "right", title: "Right", code: 0xFF53),
      NamedKey(id: "home", title: "Home", code: 0xFF50),
      NamedKey(id: "end", title: "End", code: 0xFF57),
      NamedKey(id: "pageup", title: "Page Up", code: 0xFF55),
      NamedKey(id: "pagedown", title: "Page Down", code: 0xFF56),
    ],
    "abcdefghijklmnopqrstuvwxyz0123456789".map {
      NamedKey(id: String($0), title: $0.uppercased(), code: UInt32($0.asciiValue!))
    },
  ]
  private static let all = Dictionary(
    uniqueKeysWithValues: groups.joined().map { ($0.id, $0) })

  static subscript(id: String) -> NamedKey? { all[id] }

  /// Letters move with the layout. The number keys stay where they are.
  func code(on layout: KeyboardLayout) -> UInt32 {
    guard id.count == 1, let letter = id.first, letter.isLetter else { return code }
    return layout.strokes(for: letter)?.first?.keys.last ?? code
  }
}

/// The saved sequences, for every computer
@MainActor @Observable
final class OwnKeys {
  private static let setting = "ownKeys"

  var all: [KeySequence] {
    didSet { settings.set(try? JSONEncoder().encode(all), forKey: Self.setting) }
  }
  private let settings: UserDefaults

  init(settings: UserDefaults = .standard) {
    self.settings = settings
    all =
      settings.data(forKey: Self.setting)
      .flatMap { try? JSONDecoder().decode([KeySequence].self, from: $0) } ?? []
  }
}
