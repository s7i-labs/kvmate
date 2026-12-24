import XCTest

final class ImportTests: XCTestCase {
  private func read(_ text: String) throws -> [Computer] {
    try ComputerImport.read(Data(text.utf8))
  }

  func testReadsAMeshCommanderList() throws {
    let computers = try read(
      """
      \u{FEFF}{"webappversion":"0.9.5","computers":[
      {"name":"Server","host":"192.168.1.5","user":"admin","pass":"not-taken","tls":1,"tags":"a"},
      {"name":"nas.home","host":"nas.home","user":"me"},
      {"name":"Again","host":"NAS.home"},
      {"name":"Bad","host":"http://x/?y"},{"name":"None"}]}
      """)
    XCTAssertEqual(computers.map(\.host), ["192.168.1.5", "nas.home"])
    XCTAssertEqual(computers.map(\.name), ["Server", ""])
    XCTAssertEqual(computers.map(\.username), ["admin", "me"])
    let saved = String(decoding: try JSONEncoder().encode(computers), as: UTF8.self)
    XCTAssertFalse(saved.contains("not-taken"))
  }

  func testReadsASpreadsheet() throws {
    let computers = try read(
      "\"Intel AMT Version\",\"Intel AMT FQDN\",\"Intel AMT IPv4\"\r\n"
        + "\"16.1, new\",\"one.home\",\"192.168.1.5\"\r\n12.0,two.home,\r\n")
    XCTAssertEqual(computers.map(\.host), ["192.168.1.5", "two.home"])
    XCTAssertEqual(computers.map(\.name), ["one.home", ""])
  }

  func testExplainsWhatItCannotRead() {
    for (text, word) in [
      ("{\"magic\":\"x\",\"data\":\"y\"}", "encrypted"), ("{oops", "isn't a list"),
      ("a,b\n1,2", "no computers"), ("", "no computers"), ("{\"computers\":[]}", "no computers"),
    ] {
      XCTAssertThrowsError(try read(text)) {
        XCTAssertTrue($0.localizedDescription.contains(word), "\($0.localizedDescription)")
      }
    }
  }
}
