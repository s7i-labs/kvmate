import AMTKit
import XCTest

final class KeyboardLayoutTests: XCTestCase {
  private func keys(_ character: Character, _ layout: KeyboardLayout) -> [[UInt32]]? {
    layout.strokes(for: character)?.map(\.keys)
  }

  private func code(_ character: Character) -> UInt32 { UInt32(character.asciiValue!) }

  func testUSTypesAllOfASCII() {
    for value in UInt8(0x20)...0x7E {
      let character = Character(Unicode.Scalar(value))
      XCTAssertEqual(keys(character, .us), [[UInt32(value)]])
    }
    XCTAssertEqual(keys("\r\n", .us), [[Key.enter]])
    XCTAssertEqual(keys("\t", .us), [[Key.tab]])
    XCTAssertNil(keys("é", .us))
  }

  func testLettersAndDigitsWorkEverywhere() {
    for layout in KeyboardLayout.allCases {
      for character in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,-/:_" {
        XCTAssertNotNil(keys(character, layout), "\(character) on \(layout)")
      }
    }
  }

  /// Windows and Linux type these two differently there
  func testOnlyTheseCannotBeTyped() {
    let ascii = (0x20...0x7E).map { Character(Unicode.Scalar(UInt8($0))) }
    let missing = KeyboardLayout.allCases.map { layout in
      String(ascii.filter { keys($0, layout) == nil })
    }
    XCTAssertEqual(missing, ["", "", "`~", "", "`~", "~"])
  }

  func testGerman() {
    XCTAssertEqual(keys("z", .german), [[code("y")]])
    XCTAssertEqual(keys("Z", .german), [[code("Y")]])
    XCTAssertEqual(keys("/", .german), [[code("&")]])
    XCTAssertEqual(keys("@", .german), [[0xFFEA, code("q")]])
    XCTAssertEqual(keys("|", .german), [[0xFFEA, 0x1717_0056]])
    XCTAssertEqual(keys(">", .german), [[Key.shift, 0x1717_0056]])
    XCTAssertEqual(keys("^", .german), [[code("`")], [code(" ")]])
    XCTAssertEqual(keys("é", .german), [[code("=")], [code("e")]])
    XCTAssertNil(keys("ñ", .german))
  }

  func testOthers() {
    XCTAssertEqual(keys("a", .french), [[code("q")]])
    XCTAssertEqual(keys("1", .french), [[code("!")]])
    XCTAssertEqual(keys("é", .french), [[code("2")]])
    XCTAssertEqual(keys("\"", .british), [[code("@")]])
    XCTAssertEqual(keys("\\", .british), [[0x1717_0056]])
    XCTAssertEqual(keys("{", .italian), [[Key.shift, 0xFFEA, code("[")]])
    XCTAssertEqual(keys("ñ", .spanish), [[code(";")]])
    XCTAssertEqual(keys("ü", .spanish), [[code("\"")], [code("u")]])
  }
}
