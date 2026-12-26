import Foundation

/// Keys that go down together, and how long to wait before the next ones
public struct Stroke: Equatable, Sendable {
  public var keys: [UInt32]
  public var pause: Duration

  /// AMT loses keys that come faster than this
  public static let shortestPause = Duration.milliseconds(20)

  public init(_ keys: [UInt32], pause: Duration = shortestPause) {
    self.keys = keys
    self.pause = pause
  }
}

/// Which keyboard the remote computer thinks it has. AMT takes keys by their position on a US
/// keyboard, and the system there decides what each one types.
public enum KeyboardLayout: String, CaseIterable, Sendable {
  case us, british, french, german, italian, spanish

  public var title: String {
    switch self {
    case .us: "US"
    case .british: "British"
    case .french: "French"
    case .german: "German"
    case .italian: "Italian"
    case .spanish: "Spanish"
    }
  }

  /// The strokes that type a character, or nil when this keyboard has none for it, or when
  /// Windows and Linux disagree about them
  public func strokes(for character: Character) -> [Stroke]? {
    switch character {
    case "\n", "\r\n", "\r": return [Stroke([Key.enter])]
    case "\t": return [Stroke([Key.tab])]
    case " ": return [Self.space]
    default: break
    }
    let map = Self.maps[self]!
    if let keys = map.keys[character] {
      // An accent waits for a letter, and a space makes it stand alone
      return map.accents.values.contains(character) ? [Stroke(keys), Self.space] : [Stroke(keys)]
    }
    // Such as é where only ´ and e have keys
    let parts = Array(String(character).decomposedStringWithCanonicalMapping.unicodeScalars)
    guard parts.count == 2, "aeiouAEIOU".unicodeScalars.contains(parts[0]),
      let accent = map.accents[parts[1]].flatMap({ map.keys[$0] }),
      let letter = map.keys[Character(parts[0])]
    else { return nil }
    return [Stroke(accent), Stroke(letter)]
  }

  private static let space = Stroke([UInt32(UInt8(ascii: " "))])

  private struct Map {
    var keys: [Character: [UInt32]] = [:]
    /// The combining character, and the key that types it before a letter
    var accents: [Unicode.Scalar: Character] = [:]
  }

  private static let maps = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.map) })

  // The keys of a US keyboard, row by row, alone and with Shift
  private static let rows = #"`1234567890-=qwertyuiop[]\asdfghjkl;'zxcvbnm,./"#
  private static let shiftedRows = #"~!@#$%^&*()_+QWERTYUIOP{}|ASDFGHJKL:"ZXCVBNM<>?"#
  /// The right Alt key, which these keyboards call AltGr
  private static let altGr: UInt32 = 0xFFEA

  private var map: Map {
    switch self {
    case .us: Self.map(Self.rows, Self.shiftedRows)
    // In the rows, a space is a key that is left out
    case .british:
      Self.map(
        #"`1234567890-=qwertyuiop[]#asdfghjkl;'zxcvbnm,./\"#,
        #"¬!"£$%^&*()_+QWERTYUIOP{}~ASDFGHJKL:@ZXCVBNM<>?|"#,
        altGr: ["€": "4"])
    case .french:
      Self.map(
        #"²&é"'(-è_çà)=azertyuiop $*qsdfghjklmùwxcvbn,;:!<"#,
        #" 1234567890°+AZERTYUIOP £µQSDFGHJKLM%WXCVBN?./§>"#,
        altGr: [
          "#": "3", "{": "4", "[": "5", "|": "6", "\\": "8", "^": "9", "@": "0", "]": "-",
          "}": "=", "€": "e",
        ])
    case .german:
      Self.map(
        #"^1234567890ß´qwertzuiopü+#asdfghjklöäyxcvbnm,.-<"#,
        #"°!"§$%&/()=?`QWERTZUIOPÜ*'ASDFGHJKLÖÄYXCVBNM;:_>"#,
        altGr: [
          "²": "2", "³": "3", "{": "7", "[": "8", "]": "9", "}": "0", "\\": "-", "@": "q",
          "€": "e", "~": "]", "µ": "m",
        ],
        european: "|", accents: ["\u{301}": "´", "\u{300}": "`", "\u{302}": "^"])
    case .italian:
      Self.map(
        #"\1234567890'ìqwertyuiopè+ùasdfghjklòàzxcvbnm,.-<"#,
        #"|!"£$%&/()=?^QWERTYUIOPé*§ASDFGHJKLç°ZXCVBNM;:_>"#,
        altGr: ["@": ";", "#": "'", "[": "[", "]": "]", "€": "e"],
        shiftAltGr: ["{": "[", "}": "]"])
    case .spanish:
      Self.map(
        #"º1234567890'¡qwertyuiop`+çasdfghjklñ´zxcvbnm,.-<"#,
        #"ª!"·$%&/()=?¿QWERTYUIOP^*ÇASDFGHJKLÑ¨ZXCVBNM;:_>"#,
        altGr: [
          "\\": "`", "|": "1", "@": "2", "#": "3", "¬": "6", "€": "e", "[": "[", "]": "]",
          "{": "'", "}": "\\",
        ],
        accents: ["\u{301}": "´", "\u{300}": "`", "\u{302}": "^", "\u{308}": "¨"])
    }
  }

  /// - Parameter plain: what the keys in `rows` type, then the one beside the left Shift
  /// - Parameter altGr: characters, and the US key to press with AltGr
  /// - Parameter european: what AltGr and the key beside the left Shift type
  private static func map(
    _ plain: String, _ shifted: String, altGr: [Character: Character] = [:],
    shiftAltGr: [Character: Character] = [:], european: Character? = nil,
    accents: [Unicode.Scalar: Character] = [:]
  ) -> Map {
    func code(_ key: Character) -> UInt32 { UInt32(key.asciiValue!) }
    var map = Map(accents: accents)
    for (character, key) in altGr { map.keys[character] = [self.altGr, code(key)] }
    for (character, key) in shiftAltGr {
      map.keys[character] = [Key.shift, self.altGr, code(key)]
    }
    if let european { map.keys[european] = [self.altGr, Key.european] }
    // AMT presses Shift itself for a US character that needs it, but not for the extra key
    if plain.count > rows.count { map.keys[plain.last!] = [Key.european] }
    if shifted.count > rows.count { map.keys[shifted.last!] = [Key.shift, Key.european] }
    for (character, key) in zip(shifted, shiftedRows) where character != " " {
      map.keys[character] = [code(key)]
    }
    for (character, key) in zip(plain, rows) where character != " " {
      map.keys[character] = [code(key)]
    }
    return map
  }
}
