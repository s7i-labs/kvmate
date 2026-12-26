import AppKit
import XCTest

final class TerminalTests: XCTestCase {
  private var terminal = Terminal()

  @discardableResult
  private func receive(_ text: String) -> String {
    String(decoding: terminal.receive(Array(text.utf8)), as: UTF8.self)
  }

  private func line(_ row: Int) -> String {
    var text = String(terminal.screen[row].map(\.character))
    while text.last == " " { text.removeLast() }
    return text
  }

  func testLinesAndMoving() {
    receive("one\r\ntwo\u{1B}[1;2HX\u{1B}[5;3Hfive\u{8}\u{8}!")
    XCTAssertEqual(line(0), "oXe")
    XCTAssertEqual(line(1), "two")
    XCTAssertEqual(line(4), "  fi!e")
    XCTAssertEqual(terminal.row, 4)
    XCTAssertEqual(terminal.column, 5)
  }

  func testWrapsOnlyWhenMoreComes() {
    receive(String(repeating: "x", count: 80))
    XCTAssertEqual(terminal.row, 0)
    receive("\r\n")
    XCTAssertEqual(terminal.row, 1, "An empty line after a full one")
    receive(String(repeating: "y", count: 81))
    XCTAssertEqual(line(2), "y")
  }

  func testScrollsIntoTheHistory() {
    receive((1...30).map { "line \($0)" }.joined(separator: "\r\n"))
    XCTAssertEqual(line(23), "line 30")
    XCTAssertEqual(terminal.history.count, 6)
    XCTAssertEqual(terminal.scrolledLines, 6)
    receive(String(repeating: "\n", count: 3000))
    XCTAssertEqual(terminal.history.count, Terminal.historyLimit)
    XCTAssertEqual(terminal.scrolledLines, 3006)
  }

  func testScrollRegion() {
    receive("top\u{1B}[24;1Hbottom\u{1B}[2;4r\u{1B}[2;1Ha\r\nb\r\nc\r\nd")
    XCTAssertEqual((0..<4).map(line), ["top", "b", "c", "d"])
    XCTAssertEqual(line(23), "bottom")
    receive("\u{1B}[2;1H\u{1B}M")
    XCTAssertEqual((0..<4).map(line), ["top", "", "b", "c"])
    XCTAssertEqual(terminal.history, [], "Only part of the screen moved")
  }

  /// A BIOS menu draws a frame around all 25 rows of a PC screen
  func testABIOSScreenHasOneMoreRow() {
    receive("\u{1B}[2J\u{1B}[24;1Hkeys\u{1B}[25;1Hframe\u{1B}[1;1Htitle")
    XCTAssertEqual([0, 23, 24].map(line), ["title", "keys", "frame"])
    XCTAssertEqual(terminal.history, [], "Nothing was pushed off the top")
    receive("\u{1B}[25;1H\n")
    XCTAssertEqual(line(23), "frame", "All of it scrolls")

    // What starts next gets the usual screen back
    receive("\u{1B}[2J")
    XCTAssertEqual(terminal.screen.count, 24)
    receive("\u{1B}[24;1Hprompt\n")
    XCTAssertEqual(line(22), "prompt")
    receive("\u{1B}[25;1Hframe\u{1B}[H\u{1B}[J")
    XCTAssertEqual(terminal.screen.count, 24)
  }

  func testOtherProgramsFindTwentyFourRows() {
    XCTAssertEqual(receive("\u{1B}[999;999H\u{1B}[6n"), "\u{1B}[24;80R")
    XCTAssertEqual(terminal.screen.count, 24)
  }

  func testInsertsAndDeletes() {
    receive("abcdef\u{1B}[3G\u{1B}[2P")
    XCTAssertEqual(line(0), "abef")
    receive("\u{1B}[2@")
    XCTAssertEqual(line(0), "ab  ef")
    receive("\u{1B}[1X\u{1B}[H\u{1B}[L")
    XCTAssertEqual((0..<2).map(line), ["", "ab  ef"])
    receive("\u{1B}[M")
    XCTAssertEqual(line(0), "ab  ef")
  }

  func testErases() {
    receive("one\r\ntwo\r\nthree\u{1B}[2;2H\u{1B}[K")
    XCTAssertEqual((0..<3).map(line), ["one", "t", "three"])
    receive("\u{1B}[J")
    XCTAssertEqual((0..<3).map(line), ["one", "t", ""])
    receive("\u{1B}[1J")
    XCTAssertEqual((0..<3).map(line), ["", "", ""])
  }

  func testStyles() {
    receive("\u{1B}[1;31;44mA\u{1B}[0;38;5;200mB\u{1B}[38;2;1;2;3mC\u{1B}[97;7mD\u{1B}[mE")
    let styles = terminal.screen[0].prefix(5).map(\.style)
    XCTAssertEqual(
      styles[0], .init(foreground: .indexed(1), background: .indexed(4), isBold: true))
    XCTAssertEqual(styles[1], .init(foreground: .indexed(200)))
    XCTAssertEqual(styles[2], .init(foreground: .rgb(1, 2, 3)))
    XCTAssertEqual(styles[3], .init(foreground: .indexed(15), isInverse: true))
    XCTAssertEqual(styles[4], .init())
  }

  func testCharacters() {
    // A character may arrive in parts
    let bytes = Array("é─".utf8)
    for byte in bytes { _ = terminal.receive([byte]) }
    XCTAssertEqual(line(0), "é─")
    // The PC's old line characters, and the ones that VT100 draws
    _ = terminal.receive([13, 10, 0xC9, 0xCD, 0xBB])
    XCTAssertEqual(line(1), "╔═╗")
    _ = terminal.receive([0xC4, 0xBF])
    XCTAssertEqual(line(1), "╔═╗─┐")
    receive("─é")
    XCTAssertEqual(line(1), "╔═╗─┐─é", "UTF-8 again")
    receive("\r\n\u{1B}(0lqk\u{1B}(Bq")
    XCTAssertEqual(line(2), "┌─┐q")
    receive("\r\ne\u{301}x")
    XCTAssertEqual(line(3), "e\u{301}x")
  }

  func testAnEditorGivesTheScreenBack() {
    receive("shell\u{1B}[?1049h\u{1B}[Heditor\u{1B}[?1h\u{1B}[?25l")
    XCTAssertEqual(line(0), "editor")
    XCTAssertTrue(terminal.usesApplicationKeys)
    XCTAssertFalse(terminal.showsCursor)
    receive("\u{1B}[?1049l")
    XCTAssertEqual(line(0), "shell")
    XCTAssertEqual(terminal.column, 5)
  }

  func testAnswers() {
    XCTAssertEqual(receive("ab\u{1B}[6n"), "\u{1B}[1;3R")
    XCTAssertEqual(receive("\u{1B}[c"), "\u{1B}[?1;2c")
    XCTAssertEqual(receive("\u{1B}[>c"), "")
  }

  func testSkipsTitlesAndUnknownSequences() {
    receive("\u{1B}]0;title\u{7}a\u{1B}]0;title\u{1B}\\b\u{1B}[>4;1mc\u{1B}[?2004hd")
    XCTAssertEqual(line(0), "abcd")
    XCTAssertEqual(terminal.screen[0][3].style, .init())
  }

  /// Whatever arrives, it must not stop the app
  func testSurvivesNonsense() {
    var random = SystemRandomNumberGenerator()
    let likely = Array("\u{1B}[];?0123456789ABCDHJKLMPSTXhlmr@\r\n\u{7}".utf8)
    for _ in 0..<200 {
      let bytes = (0..<2000).map { _ in
        Bool.random(using: &random)
          ? likely.randomElement(using: &random)! : UInt8.random(in: 0...255, using: &random)
      }
      _ = terminal.receive(bytes)
      XCTAssertEqual(terminal.screen.count, Terminal.rows)
      XCTAssertTrue(terminal.screen.allSatisfy { $0.count == Terminal.columns })
    }
    receive("\u{1B}[99999999999999999999A\u{1B}[9999;9999H\u{1B}[9999T\u{1B}[9999P")
  }

  @MainActor func testKeys() throws {
    func bytes(
      _ text: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = [], app: Bool = false
    )
      throws -> String?
    {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
          keyCode: code))
      return ConsoleTextView.bytes(for: event, usesApplicationKeys: app).map {
        String(decoding: $0, as: UTF8.self)
      }
    }
    XCTAssertEqual(try bytes("é"), "é")
    XCTAssertEqual(try bytes("\u{3}", 8, .control), "\u{3}")
    XCTAssertEqual(try bytes("\u{19}", 16, .control), "\u{19}")
    XCTAssertEqual(try bytes("\u{3}", 76), "\r", "The keypad's Enter")
    XCTAssertEqual(try bytes("\r", 36), "\r")
    XCTAssertEqual(try bytes("\u{7F}", 51), "\u{7F}")
    XCTAssertEqual(try bytes("\u{F700}", 126, .function), "\u{1B}[A")
    XCTAssertEqual(try bytes("\u{F700}", 126, .function, app: true), "\u{1B}OA")
    XCTAssertEqual(try bytes("\u{F704}", 122, .function), "\u{1B}OP")
    XCTAssertEqual(try bytes("\u{F70D}", 109, .function), "\u{1B}[21~")
    XCTAssertNil(try bytes("c", 8, .command))
  }

  /// The text view must show the same as the terminal, however it got there
  @MainActor func testTextViewFollowsTheTerminal() {
    let view = ConsoleTextView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
    func check(_ line: UInt = #line) {
      view.show(terminal, size: 13, isLive: false)
      let expected = (terminal.history + terminal.screen).map { cells in
        let used = (cells.lastIndex { $0 != Terminal.Cell() } ?? -1) + 1
        return String(cells.prefix(used).map(\.character))
      }.joined(separator: "\n")
      XCTAssertEqual(view.string == expected, true, "Differs", line: line)
    }
    check()
    receive("hello 🙂\r\n")
    check()
    for part in 0..<30 {
      receive((0..<part * 9).map { "part \(part) line \($0) é🙂" }.joined(separator: "\r\n"))
      check()
    }
    receive(String(repeating: "\n", count: 5000))
    check()
    terminal = Terminal()
    receive("new")
    check()
  }
}
