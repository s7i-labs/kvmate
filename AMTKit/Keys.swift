/// The keys AMT understands (X11 keysyms), and which key on a Mac keyboard is which.
/// Keys go by position on a US keyboard, as AMT expects.
public enum Key {
  public static let escape: UInt32 = 0xFF1B
  public static let enter: UInt32 = 0xFF0D
  public static let delete: UInt32 = 0xFFFF
  public static let printScreen: UInt32 = 0xFF61
  public static let insert: UInt32 = 0xFF63
  public static let control: UInt32 = 0xFFE3
  public static let alt: UInt32 = 0xFFE9
  public static let capsLock: UInt32 = 0xFFE5
  public static let shift: UInt32 = 0xFFE1
  public static let rightShift: UInt32 = 0xFFE2
  public static let tab: UInt32 = 0xFF09
  public static let backspace: UInt32 = 0xFF08
  /// The Windows key. AMT knows it as Meta, as in MeshCommander.
  public static let windows: UInt32 = 0xFFE7

  /// AMT's own code for the key that European keyboards have beside the left Shift
  static let european: UInt32 = 0x1717_0056

  public static func function(_ number: Int) -> UInt32 { 0xFFBD + UInt32(number) }

  /// The key that types a character, or nil when a US keyboard has none. AMT presses Shift
  /// itself.
  public static func typing(_ character: Character) -> UInt32? {
    switch character {
    case "\n", "\r\n", "\r": return enter
    case "\t": return tab
    default:
      guard let value = character.asciiValue, (0x20...0x7E).contains(value) else { return nil }
      return UInt32(value)
    }
  }

  /// The key for a Mac virtual key code, or nil when there's no such key on a PC
  /// - Parameter isEuropean: an ISO keyboard, where the Mac swaps the codes of two keys
  public static func from(macKeyCode code: UInt16, shift: Bool, isEuropean: Bool = false)
    -> UInt32?
  {
    // 10 is above Tab on an ISO keyboard, and 50 beside the left Shift
    if code == 10 || (isEuropean && code == 50) {
      return isEuropean && code == 10 ? UInt32(UInt8(ascii: "`")) : european
    }
    if let character = characters[code] {
      let isLetter = ("a"..."z").contains(character)
      return character.unicodeScalars.first!.value - (isLetter && shift ? 32 : 0)
    }
    return special[code]
  }

  private static let characters: [UInt16: Character] = [
    0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b",
    12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4",
    22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o",
    32: "u", 33: "[", 34: "i", 35: "p", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\",
    43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 49: " ", 50: "`",
    // Number pad
    65: ".", 67: "*", 69: "+", 75: "/", 78: "-", 82: "0", 83: "1", 84: "2", 85: "3", 86: "4",
    87: "5", 88: "6", 89: "7", 91: "8", 92: "9",
  ]

  private static let special: [UInt16: UInt32] = [
    36: enter, 76: enter, 48: tab, 51: backspace, 53: escape, 117: delete, 114: insert,
    115: 0xFF50, 119: 0xFF57, 116: 0xFF55, 121: 0xFF56,  // Home, End, Page Up, Page Down
    123: 0xFF51, 126: 0xFF52, 124: 0xFF53, 125: 0xFF54,  // Left, Up, Right, Down
    122: function(1), 120: function(2), 99: function(3), 118: function(4), 96: function(5),
    97: function(6), 98: function(7), 100: function(8), 101: function(9), 109: function(10),
    103: function(11), 111: function(12),
    56: shift, 60: rightShift, 59: control, 62: 0xFFE4, 58: alt, 61: 0xFFEA, 57: capsLock,
    // On Japanese keyboards: Yen, underscore, and the two beside the space bar
    93: 0x1717_007D, 94: 0x1717_0073, 102: 0x1717_007B, 104: 0x1717_0079,
  ]
}
