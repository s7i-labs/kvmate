import AppKit
import SwiftUI

/// Shows the terminal as real text, so that selecting, copying, finding and VoiceOver all work
struct ConsoleView: NSViewRepresentable {
  let console: ConsoleModel
  let textSize: Double

  func makeNSView(context: Context) -> NSScrollView {
    let text = ConsoleTextView(frame: .zero)
    text.isEditable = false
    text.isRichText = false
    text.usesFindBar = true
    text.backgroundColor = Palette.background
    text.textContainerInset = NSSize(width: 6, height: 6)
    text.isVerticallyResizable = true
    text.isHorizontallyResizable = true
    text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    text.textContainer?.widthTracksTextView = false
    text.textContainer?.size = text.maxSize
    text.setAccessibilityLabel("Text console")
    let scroll = NSScrollView()
    scroll.documentView = text
    scroll.hasVerticalScroller = true
    scroll.backgroundColor = Palette.background
    // It's dark in both looks, and so is its scroller
    scroll.appearance = NSAppearance(named: .darkAqua)
    text.console = console
    DispatchQueue.main.async { text.window?.makeFirstResponder(text) }
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let text = scroll.documentView as? ConsoleTextView else { return }
    text.console = console
    text.show(console.terminal, size: textSize, isLive: console.phase == .live)
  }

  /// Room for the whole screen
  static func size(for textSize: Double) -> CGSize {
    let font = ConsoleTextView.font(textSize, isBold: false)
    let width = ("0" as NSString).size(withAttributes: [.font: font]).width
    return CGSize(
      width: (width * CGFloat(Terminal.columns)).rounded(.up) + 38,
      height: ConsoleTextView.lineHeight(textSize) * CGFloat(Terminal.mostRows) + 12)
  }
}

final class ConsoleTextView: NSTextView {
  weak var console: ConsoleModel?
  /// What is in the text now
  private var shownHistory = 0
  private var shownLines = 0
  private var shownSize = 0.0
  /// Where the part that changes starts
  private var screenStart = 0

  static func font(_ size: Double, isBold: Bool) -> NSFont {
    .monospacedSystemFont(ofSize: size, weight: isBold ? .bold : .regular)
  }

  static func lineHeight(_ size: Double) -> CGFloat {
    let font = font(size, isBold: false)
    return (font.ascender - font.descender + font.leading).rounded(.up)
  }

  func show(_ terminal: Terminal, size: Double, isLive: Bool) {
    guard let storage = textStorage else { return }
    let wasAtEnd = visibleRect.maxY >= bounds.maxY - 4
    storage.beginEditing()
    let new = terminal.scrolledLines - shownHistory
    if size != shownSize || new < 0 || new > terminal.history.count {
      storage.setAttributedString(NSAttributedString())
      screenStart = 0
      shownLines = 0
      add(terminal.history[...], to: storage, size)
    } else if new > 0 {
      storage.deleteCharacters(
        in: NSRange(location: screenStart, length: storage.length - screenStart))
      add(terminal.history.suffix(new), to: storage, size)
    }
    shownHistory = terminal.scrolledLines
    shownSize = size
    // Those that the terminal no longer keeps
    while shownLines > terminal.history.count {
      let line = (storage.string as NSString).lineRange(for: NSRange(location: 0, length: 0))
      storage.deleteCharacters(in: line)
      screenStart -= line.length
      shownLines -= 1
    }
    let screen = NSMutableAttributedString()
    for (row, cells) in terminal.screen.enumerated() {
      let hasCursor = row == terminal.row && terminal.showsCursor && isLive
      screen.append(Self.line(cells, cursor: hasCursor ? terminal.column : nil, size))
      if row < terminal.screen.count - 1 { screen.append(Self.end(size)) }
    }
    let old = NSRange(location: screenStart, length: storage.length - screenStart)
    // Replacing text takes away what is selected in it
    if storage.attributedSubstring(from: old) != screen {
      storage.replaceCharacters(in: old, with: screen)
    }
    storage.endEditing()
    if wasAtEnd { scrollToEndOfDocument(nil) }
  }

  private func add(_ lines: ArraySlice<[Terminal.Cell]>, to storage: NSTextStorage, _ size: Double)
  {
    let text = NSMutableAttributedString()
    for line in lines {
      text.append(Self.line(line, cursor: nil, size))
      text.append(Self.end(size))
    }
    storage.append(text)
    screenStart = storage.length
    shownLines += lines.count
  }

  private static func end(_ size: Double) -> NSAttributedString {
    NSAttributedString(string: "\n", attributes: attributes(Terminal.Style(), size))
  }

  /// Runs of the same style, without the empty end of the line
  private static func line(_ cells: [Terminal.Cell], cursor: Int?, _ size: Double)
    -> NSAttributedString
  {
    let used = (cells.lastIndex { $0 != Terminal.Cell() } ?? -1) + 1
    let line = NSMutableAttributedString()
    var text = ""
    var style = Terminal.Style()
    func flush() {
      if !text.isEmpty {
        line.append(NSAttributedString(string: text, attributes: attributes(style, size)))
      }
      text = ""
    }
    for index in 0..<max(used, cursor.map { $0 + 1 } ?? 0) {
      var next = cells[index].style
      if index == cursor { next.isInverse.toggle() }
      if next != style {
        flush()
        style = next
      }
      text.append(cells[index].character)
    }
    flush()
    return line
  }

  private static func attributes(_ style: Terminal.Style, _ size: Double)
    -> [NSAttributedString.Key: Any]
  {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight(size)
    paragraph.maximumLineHeight = lineHeight(size)
    paragraph.lineBreakMode = .byClipping
    var front = style.foreground.map(Palette.color)
    // Bold makes the first eight colours brighter, as terminals have always done
    if style.isBold, case .indexed(let index)? = style.foreground, index < 8 {
      front = Palette.color(.indexed(index + 8))
    }
    // Black on no background would be black on black
    if style.foreground == .indexed(0), style.background == nil {
      front = Palette.color(.indexed(8))
    }
    let back = style.background.map(Palette.color)
    var attributes: [NSAttributedString.Key: Any] = [
      .font: font(size, isBold: style.isBold), .paragraphStyle: paragraph,
      .foregroundColor: style.isInverse
        ? back ?? Palette.background : front ?? Palette.text,
    ]
    attributes[.backgroundColor] = style.isInverse ? front ?? Palette.text : back
    if style.isUnderlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
    return attributes
  }

  // MARK: Input

  override var acceptsFirstResponder: Bool { true }

  override func keyDown(with event: NSEvent) {
    guard let console,
      let bytes = Self.bytes(
        for: event, usesApplicationKeys: console.terminal.usesApplicationKeys)
    else { return super.keyDown(with: event) }
    NSCursor.setHiddenUntilMouseMoves(true)
    scrollToEndOfDocument(nil)
    console.send(bytes)
  }

  /// Text is shown before it's sent, since a line break can run a command
  override func paste(_ sender: Any?) {
    guard console?.phase == .live else { return }
    console?.textToType = NSPasteboard.general.string(forType: .string)
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(paste(_:)) {
      return console?.phase == .live && NSPasteboard.general.string(forType: .string) != nil
    }
    return super.validateUserInterfaceItem(item)
  }

  static func bytes(for event: NSEvent, usesApplicationKeys: Bool) -> [UInt8]? {
    guard !event.modifierFlags.contains(.command), let text = event.characters else { return nil }
    // Control with a letter gives the same codes as some keys: Ctrl-C is the keypad's Enter
    if event.modifierFlags.contains(.control), let code = text.utf8.first, code < 0x20 {
      return Array(text.utf8)
    }
    let arrows = usesApplicationKeys ? "\u{1B}O" : "\u{1B}["
    let sent: String
    switch event.specialKey {
    case .upArrow: sent = arrows + "A"
    case .downArrow: sent = arrows + "B"
    case .rightArrow: sent = arrows + "C"
    case .leftArrow: sent = arrows + "D"
    case .home: sent = arrows + "H"
    case .end: sent = arrows + "F"
    case .pageUp: sent = "\u{1B}[5~"
    case .pageDown: sent = "\u{1B}[6~"
    case .deleteForward: sent = "\u{1B}[3~"
    case .backTab: sent = "\u{1B}[Z"
    case .carriageReturn, .enter, .newline: sent = "\r"
    case .delete, .backspace: sent = "\u{7F}"
    case let key? where Self.functionKeys[key] != nil: sent = "\u{1B}" + Self.functionKeys[key]!
    default:
      // The Mac's own codes for keys that a terminal doesn't have
      if text.unicodeScalars.contains(where: { (0xF700...0xF8FF).contains($0.value) }) {
        return nil
      }
      sent = text
    }
    return sent.isEmpty ? nil : Array(sent.utf8)
  }

  static let functionKeys: [NSEvent.SpecialKey: String] = [
    .f1: "OP", .f2: "OQ", .f3: "OR", .f4: "OS", .f5: "[15~", .f6: "[17~", .f7: "[18~",
    .f8: "[19~", .f9: "[20~", .f10: "[21~", .f11: "[23~", .f12: "[24~",
  ]
}

/// Readable on the dark background, also the blue that terminals are known for getting wrong
private enum Palette {
  static let background = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 1)
  static let text = NSColor(srgbRed: 0.90, green: 0.91, blue: 0.93, alpha: 1)

  private static let basic: [UInt32] = [
    0x1C1F26, 0xF0716B, 0x7BC275, 0xD9B45B, 0x6FA8F5, 0xD18BE0, 0x5CC5CC, 0xCBD0D8,
    0x7E8694, 0xFF9A94, 0xA3E09C, 0xF3D57F, 0x9CC6FF, 0xE8B0F3, 0x8BE3E9, 0xFFFFFF,
  ]

  static func color(_ color: Terminal.Color) -> NSColor {
    switch color {
    case .rgb(let red, let green, let blue): return make(Int(red), Int(green), Int(blue))
    case .indexed(let index) where index < 16:
      let value = Int(basic[Int(index)])
      return make(value >> 16, value >> 8 & 255, value & 255)
    case .indexed(let index) where index < 232:
      let index = Int(index) - 16
      let part = { (value: Int) in value == 0 ? 0 : 55 + 40 * value }
      return make(part(index / 36), part(index / 6 % 6), part(index % 6))
    case .indexed(let index):
      let gray = 8 + 10 * (Int(index) - 232)
      return make(gray, gray, gray)
    }
  }

  private static func make(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
    NSColor(
      srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
  }
}
