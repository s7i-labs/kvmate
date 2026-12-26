/// The text screen that a serial console draws on. It understands what Linux, boot menus and
/// BIOS screens send: the common part of VT100 and xterm.
struct Terminal: Sendable {
  enum Color: Hashable, Sendable {
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
  }

  struct Style: Hashable, Sendable {
    var foreground: Color?
    var background: Color?
    var isBold = false
    var isUnderlined = false
    var isInverse = false
  }

  struct Cell: Equatable, Sendable {
    var character: Character = " "
    var style = Style()
  }

  /// What a serial line is taken to be, since it can't say otherwise
  static let columns = 80
  static let rows = 24
  /// PC screens have one more. BIOS menus use it, and Linux on a serial line never does, so it's
  /// there from when something is put on it until the screen is cleared.
  static let mostRows = 25
  static let historyLimit = 2000

  private(set) var screen = Self.blankScreen
  /// Lines that scrolled off the top
  private(set) var history: [[Cell]] = []
  /// Counts all of them, also those that `history` no longer has
  private(set) var scrolledLines = 0
  private(set) var row = 0
  private(set) var column = 0
  private(set) var showsCursor = true
  /// Arrow keys are sent differently while an app asks for it
  private(set) var usesApplicationKeys = false

  private var style = Style()
  private var top = 0
  private var bottom = rows - 1
  private var wraps = true
  /// The last column was written, and the next character goes on a new line
  private var isPastEdge = false
  private var saved = (row: 0, column: 0, style: Style(), drawsLines: false)
  /// The normal screen, while an app such as an editor uses its own
  private var normalScreen: [[Cell]]?
  private var drawsLines = false
  private var state = State.text
  /// The bytes of a character that isn't complete yet
  private var partial: [UInt8] = []
  /// Something that isn't UTF-8 arrived. The PC's characters for a box's side and corner make a
  /// valid pair in UTF-8, so pairs aren't believed until longer UTF-8 shows up.
  private var usesPCCharacters = false

  private enum State {
    case text, escape
    case charset(isFirst: Bool)
    case hash
    case control([UInt8])
    /// A title or another string, which is skipped
    case string, stringEscape
  }

  private static let blankLine = [Cell](repeating: Cell(), count: columns)
  private static let blankScreen = [[Cell]](repeating: blankLine, count: rows)

  /// Draws what arrived. Returns what the computer asked for, such as where the cursor is.
  mutating func receive(_ bytes: [UInt8]) -> [UInt8] {
    var answer: [UInt8] = []
    for byte in bytes { receive(byte, &answer) }
    return answer
  }

  private mutating func receive(_ byte: UInt8, _ answer: inout [UInt8]) {
    switch state {
    case .string:
      if byte == 0x07 { state = .text } else if byte == 0x1B { state = .stringEscape }
      return
    case .stringEscape:
      state = .text
      if byte != UInt8(ascii: "\\") {
        state = .escape
        receive(byte, &answer)
      }
      return
    default: break
    }
    // These work anywhere, even inside a sequence
    if byte < 0x20 || byte == 0x7F { return control(byte) }
    switch state {
    case .text: text(byte)
    case .escape: escape(byte, &answer)
    case .charset(let isFirst):
      if isFirst { drawsLines = byte == UInt8(ascii: "0") }
      state = .text
    case .hash: state = .text
    case .control(var sequence):
      sequence.append(byte)
      if (0x40...0x7E).contains(byte) {
        state = .text
        run(sequence, &answer)
      } else {
        state = sequence.count < 64 ? .control(sequence) : .text
      }
    case .string, .stringEscape: break
    }
  }

  private mutating func control(_ byte: UInt8) {
    flushPartial()
    switch byte {
    case 0x08:
      column = max(0, column - 1)
      isPastEdge = false
    case 0x09:
      column = min(Self.columns - 1, (column / 8 + 1) * 8)
      isPastEdge = false
    case 0x0A...0x0C: lineFeed()
    case 0x0D:
      column = 0
      isPastEdge = false
    case 0x18, 0x1A: state = .text
    case 0x1B: state = .escape
    default: break
    }
  }

  // MARK: Characters

  /// UTF-8. Anything that isn't is taken for the PC's old characters, which some BIOSes send.
  private mutating func text(_ byte: UInt8) {
    if byte < 0x80 {
      flushPartial()
      let isLine = drawsLines && (0x60...0x7E).contains(byte)
      return draw(isLine ? Self.lines[Int(byte) - 0x60] : Character(Unicode.Scalar(byte)))
    }
    let isContinuation = byte & 0xC0 == 0x80
    if !isContinuation || partial.isEmpty { flushPartial() }
    partial.append(byte)
    let length =
      switch partial[0] {
      case 0xC2...0xDF: 2
      case 0xE0...0xEF: 3
      case 0xF0...0xF4: 4
      default: 1
      }
    if partial.count < length { return }
    if length > 1, let text = String(validating: partial, as: UTF8.self) {
      if length > 2 { usesPCCharacters = false }
      if usesPCCharacters { return flushPartial() }
      partial = []
      for character in text { draw(character) }
    } else {
      flushPartial()
    }
  }

  private mutating func flushPartial() {
    if partial.isEmpty { return }
    let bytes = partial
    partial = []
    usesPCCharacters = true
    for byte in bytes { draw(Self.pcCharacters[Int(byte) - 0x80]) }
  }

  private static let lines = Array("◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·")
  private static let pcCharacters = Array(
    "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀"
      + "αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{A0}")

  private mutating func draw(_ character: Character) {
    if let mark = character.unicodeScalars.first, mark.properties.generalCategory == .nonspacingMark
    {
      // An accent belongs to the character before it
      let place = isPastEdge ? column : column - 1
      if place >= 0 {
        let joined = Character("\(screen[row][place].character)\(character)".prefix(1).description)
        screen[row][place].character = joined
      }
      return
    }
    if isPastEdge {
      column = 0
      isPastEdge = false
      lineFeed()
    }
    screen[row][column] = Cell(character: character, style: style)
    if column < Self.columns - 1 { column += 1 } else { isPastEdge = wraps }
  }

  // MARK: Moving

  private mutating func addLastRow() {
    if screen.count == Self.mostRows { return }
    if bottom == screen.count - 1 { bottom += 1 }
    screen.append(Self.blankLine)
  }

  private mutating func removeLastRow() {
    if screen.count == Self.rows { return }
    screen.removeLast()
    bottom = min(bottom, screen.count - 1)
    if top >= bottom { top = 0 }
    row = min(row, screen.count - 1)
  }

  private mutating func lineFeed() {
    if row == bottom {
      scrollUp(1, from: top)
    } else {
      row = min(row + 1, screen.count - 1)
    }
  }

  private var emptyCell: Cell { Cell(style: Style(background: style.background)) }
  private var emptyLine: [Cell] { [Cell](repeating: emptyCell, count: Self.columns) }

  /// Lines go off the top of the part that scrolls, and are kept when that is the whole screen
  private mutating func scrollUp(_ count: Int, from first: Int) {
    guard first <= bottom else { return }
    let count = min(count, bottom - first + 1)
    if first == 0, top == 0, normalScreen == nil {
      history += screen[0..<count]
      scrolledLines += count
      if history.count > Self.historyLimit {
        history.removeFirst(history.count - Self.historyLimit)
      }
    }
    screen.removeSubrange(first..<first + count)
    screen.insert(
      contentsOf: repeatElement(emptyLine, count: count), at: bottom - count + 1)
  }

  private mutating func scrollDown(_ count: Int, from first: Int) {
    guard first <= bottom else { return }
    let count = min(count, bottom - first + 1)
    screen.removeSubrange(bottom - count + 1...bottom)
    screen.insert(contentsOf: repeatElement(emptyLine, count: count), at: first)
  }

  private mutating func move(row: Int, column: Int) {
    self.row = max(0, min(row, screen.count - 1))
    self.column = max(0, min(column, Self.columns - 1))
    isPastEdge = false
  }

  // MARK: Sequences

  private mutating func escape(_ byte: UInt8, _ answer: inout [UInt8]) {
    state = .text
    switch byte {
    case UInt8(ascii: "["): state = .control([])
    case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"),
      UInt8(ascii: "_"):
      state = .string
    case UInt8(ascii: "("): state = .charset(isFirst: true)
    case UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"): state = .charset(isFirst: false)
    case UInt8(ascii: "#"), UInt8(ascii: "%"), UInt8(ascii: " "): state = .hash
    case UInt8(ascii: "7"): save()
    case UInt8(ascii: "8"): restore()
    case UInt8(ascii: "D"): lineFeed()
    case UInt8(ascii: "E"):
      column = 0
      isPastEdge = false
      lineFeed()
    case UInt8(ascii: "M"):
      if row == top { scrollDown(1, from: top) } else { move(row: row - 1, column: column) }
    case UInt8(ascii: "c"):
      let (history, scrolledLines) = (history, scrolledLines)
      self = Terminal()
      (self.history, self.scrolledLines) = (history, scrolledLines)
    default: break
    }
  }

  private mutating func save() { saved = (row, column, style, drawsLines) }

  private mutating func restore() {
    move(row: saved.row, column: saved.column)
    (style, drawsLines) = (saved.style, saved.drawsLines)
  }

  private mutating func run(_ sequence: [UInt8], _ answer: inout [UInt8]) {
    let command = sequence.last!
    var body = sequence.dropLast()
    let isPrivate = body.first == UInt8(ascii: "?")
    if let first = body.first, (0x3C...0x3F).contains(first) { body.removeFirst() }
    // Numbers this large mean nothing on a screen, and must not overflow
    let numbers = body.split(omittingEmptySubsequences: false) {
      $0 == UInt8(ascii: ";") || $0 == UInt8(ascii: ":")
    }.map { min(Int(String(decoding: $0, as: UTF8.self)) ?? 0, 9999) }
    if sequence.first != command, !isPrivate, (0x3C...0x3E).contains(sequence[0]) { return }
    let count = max(1, numbers.first ?? 1)

    if isPrivate {
      let isOn = command == UInt8(ascii: "h")
      if isOn || command == UInt8(ascii: "l") { for mode in numbers { set(mode, isOn) } }
      return
    }
    switch command {
    case UInt8(ascii: "A"): move(row: max(row - count, row >= top ? top : 0), column: column)
    case UInt8(ascii: "B"), UInt8(ascii: "e"):
      move(row: min(row + count, row <= bottom ? bottom : screen.count - 1), column: column)
    case UInt8(ascii: "C"), UInt8(ascii: "a"): move(row: row, column: column + count)
    case UInt8(ascii: "D"): move(row: row, column: column - count)
    case UInt8(ascii: "E"): move(row: row + count, column: 0)
    case UInt8(ascii: "F"): move(row: row - count, column: 0)
    case UInt8(ascii: "G"), UInt8(ascii: "`"): move(row: row, column: count - 1)
    case UInt8(ascii: "d"):
      if count == Self.mostRows { addLastRow() }
      move(row: count - 1, column: column)
    case UInt8(ascii: "H"), UInt8(ascii: "f"):
      // Exactly this one: programs ask for row 999 to find out how many there are
      if count == Self.mostRows { addLastRow() }
      move(row: count - 1, column: max(1, numbers.dropFirst().first ?? 1) - 1)
    case UInt8(ascii: "J"): eraseScreen(numbers.first ?? 0)
    case UInt8(ascii: "K"): eraseLine(numbers.first ?? 0)
    case UInt8(ascii: "L"): if (top...bottom).contains(row) { scrollDown(count, from: row) }
    case UInt8(ascii: "M"): if (top...bottom).contains(row) { deleteLines(count) }
    case UInt8(ascii: "S"): scrollUp(count, from: top)
    case UInt8(ascii: "T"): scrollDown(count, from: top)
    case UInt8(ascii: "P"):
      let count = min(count, Self.columns - column)
      screen[row].removeSubrange(column..<column + count)
      screen[row] += repeatElement(emptyCell, count: count)
    case UInt8(ascii: "@"):
      let count = min(count, Self.columns - column)
      screen[row].insert(contentsOf: repeatElement(emptyCell, count: count), at: column)
      screen[row].removeLast(count)
    case UInt8(ascii: "X"): erase(row, column..<min(column + count, Self.columns))
    case UInt8(ascii: "m"): setStyle(numbers)
    case UInt8(ascii: "r"):
      if numbers.dropFirst().first == Self.mostRows { addLastRow() }
      let first = count - 1
      let last = min(
        numbers.dropFirst().first.flatMap { $0 == 0 ? nil : $0 } ?? screen.count, screen.count)
      guard first < last - 1 else { return }
      (top, bottom) = (first, last - 1)
      move(row: 0, column: 0)
    case UInt8(ascii: "s"): save()
    case UInt8(ascii: "u"): restore()
    case UInt8(ascii: "c"): answer += Array("\u{1B}[?1;2c".utf8)
    case UInt8(ascii: "n"):
      if numbers.first == 6 { answer += Array("\u{1B}[\(row + 1);\(column + 1)R".utf8) }
      if numbers.first == 5 { answer += Array("\u{1B}[0n".utf8) }
    default: break
    }
  }

  private mutating func set(_ mode: Int, _ isOn: Bool) {
    switch mode {
    case 1: usesApplicationKeys = isOn
    case 7: wraps = isOn
    case 25: showsCursor = isOn
    case 47, 1047, 1049:
      if isOn, normalScreen == nil {
        save()
        normalScreen = screen
        screen = Self.blankScreen
      } else if !isOn, let normalScreen {
        screen = normalScreen
        self.normalScreen = nil
        (top, bottom) = (0, screen.count - 1)
        restore()
      }
    default: break
    }
  }

  /// Unlike scrolling, this never adds to the history
  private mutating func deleteLines(_ count: Int) {
    let count = min(count, bottom - row + 1)
    screen.removeSubrange(row..<row + count)
    screen.insert(contentsOf: repeatElement(emptyLine, count: count), at: bottom - count + 1)
  }

  private mutating func erase(_ row: Int, _ columns: Range<Int>) {
    for column in columns { screen[row][column] = emptyCell }
  }

  private mutating func eraseLine(_ what: Int) {
    switch what {
    case 0: erase(row, column..<Self.columns)
    case 1: erase(row, 0..<column + 1)
    case 2: erase(row, 0..<Self.columns)
    default: break
    }
  }

  private mutating func eraseScreen(_ what: Int) {
    if what == 2 || (what == 0 && row == 0 && column == 0) { removeLastRow() }
    let rows: Range<Int>
    switch what {
    case 0: rows = row + 1..<screen.count
    case 1: rows = 0..<row
    case 2: rows = 0..<screen.count
    default: return
    }
    if what < 2 { eraseLine(what) }
    for row in rows { screen[row] = emptyLine }
  }

  private mutating func setStyle(_ numbers: [Int]) {
    var rest = (numbers.isEmpty ? [0] : numbers)[...]
    while let number = rest.popFirst() {
      switch number {
      case 0: style = Style()
      case 1: style.isBold = true
      case 4: style.isUnderlined = true
      case 7: style.isInverse = true
      case 22: style.isBold = false
      case 24: style.isUnderlined = false
      case 27: style.isInverse = false
      case 30...37: style.foreground = .indexed(UInt8(number - 30))
      case 38: style.foreground = Self.color(&rest) ?? style.foreground
      case 39: style.foreground = nil
      case 40...47: style.background = .indexed(UInt8(number - 40))
      case 48: style.background = Self.color(&rest) ?? style.background
      case 49: style.background = nil
      case 90...97: style.foreground = .indexed(UInt8(number - 82))
      case 100...107: style.background = .indexed(UInt8(number - 92))
      default: break
      }
    }
  }

  private static func color(_ rest: inout ArraySlice<Int>) -> Color? {
    switch rest.popFirst() {
    case 5: return rest.popFirst().map { .indexed(UInt8(clamping: $0)) }
    case 2:
      let parts = rest.prefix(3).map { UInt8(clamping: $0) }
      rest = rest.dropFirst(3)
      return parts.count == 3 ? .rgb(parts[0], parts[1], parts[2]) : nil
    default: return nil
    }
  }
}
