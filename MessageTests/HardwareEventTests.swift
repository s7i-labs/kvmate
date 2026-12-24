import XCTest

@testable import AMTKit

final class HardwareEventTests: XCTestCase {
  private func text(_ sensor: UInt8, _ kind: UInt8, _ offset: UInt8) -> String? {
    let record: [UInt8] =
      [1, 0, 0, 107, 255, sensor, kind, offset, 104, 16, 255, 3, 0]
      + [UInt8](repeating: 0, count: 8)
    return HardwareEvent(record: record, id: 0, clockIsBehind: 0)?.text
  }

  func testReadings() {
    XCTAssertEqual(text(1, 1, 9), "Too hot")
    XCTAssertEqual(text(1, 1, 2), "Too cold")
    XCTAssertEqual(text(1, 1, 8), "The temperature is getting back to normal")
    XCTAssertEqual(text(1, 1, 0x89), "The temperature is getting back to normal")
    XCTAssertEqual(text(1, 7, 2), "A temperature sensor reported something")
    XCTAssertEqual(text(4, 1, 2), "A fan is too slow or stopped")
    XCTAssertEqual(text(2, 1, 7), "A voltage is too high")
  }

  func testFaults() {
    XCTAssertEqual(text(7, 111, 1), "The processor got too hot and stopped")
    XCTAssertEqual(text(13, 111, 2), "A disk may fail soon")
    XCTAssertEqual(text(13, 111, 0x82), "Over: A disk may fail soon")
    XCTAssertEqual(text(13, 111, 0), "A disk reported something")
    XCTAssertEqual(text(8, 3, 1), "The power supply reported something", "Not this kind of event")
    XCTAssertEqual(text(99, 111, 0), "Event of type 99")
  }
}
