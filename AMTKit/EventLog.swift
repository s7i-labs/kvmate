import Foundation

/// Something the computer's hardware or BIOS reported, kept by AMT
public struct HardwareEvent: Equatable, Sendable, Identifiable {
  public enum Severity: Equatable, Sendable { case information, warning, critical }

  /// Its place in the log
  public let id: Int
  public let date: Date
  public let text: String
  /// The part it's about, such as "Memory module"
  public let part: String?
  public let severity: Severity

  public init(id: Int, date: Date, text: String, part: String?, severity: Severity) {
    (self.id, self.date, self.text, self.part, self.severity) = (id, date, text, part, severity)
  }

  /// Layout and texts follow amt-0.2.0.js in MeshCentral (see NOTICE). Nil for an empty record.
  init?(record: [UInt8], id: Int, clockIsBehind: Int) {
    guard record.count >= 21 else { return nil }
    var reader = ByteReader(record)
    guard let time = try? reader.u32le(), time > 0, time < .max else { return nil }
    self.id = id
    date = Date(timeIntervalSince1970: Double(Int(time) + clockIsBehind))
    let (sensor, kind, offset) = (record[5], record[6], record[7])
    let (level, entity) = (record[9], Int(record[11]))
    let data = Array(record[13..<21])
    severity =
      switch level {
      case 16, 32: .critical
      case 8: .warning
      default: .information
      }
    part = entity > 2 && entity < Self.parts.count ? Self.parts[entity] : nil
    text =
      Self.reading(sensor: sensor, kind: kind, offset: offset)
      ?? Self.fault(sensor: sensor, kind: kind, offset: offset)
      ?? Self.text(sensor: sensor, offset: offset, data: data)
  }

  /// Sensors that measure something. The numbers here and in `fault` are IPMI's, which AMT's
  /// records use. An offset above 127 means that the event is over.
  private static func reading(sensor: UInt8, kind: UInt8, offset: UInt8) -> String? {
    let texts: (high: String, low: String, over: String, other: String)
    switch sensor {
    case 1:
      texts = (
        "Too hot", "Too cold", "The temperature is getting back to normal",
        "A temperature sensor reported something"
      )
    case 2:
      texts = (
        "A voltage is too high", "A voltage is too low", "A voltage is getting back to normal",
        "A voltage sensor reported something"
      )
    case 4:
      texts = (
        "A fan is too fast", "A fan is too slow or stopped", "A fan is getting back to normal",
        "A fan reported something"
      )
    default: return nil
    }
    if offset > 127 { return texts.over }
    // Only this kind of event says which limit was passed, and in which direction
    guard kind == 1 else { return texts.other }
    return switch offset {
    case 0, 2, 4: texts.low
    case 7, 9, 11: texts.high
    case 1, 3, 5, 6, 8, 10: texts.over
    default: texts.other
    }
  }

  /// Parts that report what is wrong with them
  private static func fault(sensor: UInt8, kind: UInt8, offset: UInt8) -> String? {
    let part: String
    let faults: [UInt8: String]
    switch sensor {
    case 7:
      part = "The processor"
      faults = [
        0: "The processor had an internal error", 1: "The processor got too hot and stopped",
        10: "The processor slowed down to stay cool",
      ]
    case 8:
      part = "The power supply"
      faults = [
        1: "The power supply failed", 2: "The power supply may fail soon",
        3: "The power supply lost its power",
      ]
    case 12:
      part = "The memory"
      faults = [
        0: "The memory had an error and corrected it",
        1: "The memory had an error it couldn't correct",
      ]
    case 13:
      part = "A disk"
      faults = [1: "A disk failed", 2: "A disk may fail soon"]
    case 41:
      part = "The battery"
      faults = [0: "The battery is low", 1: "The battery failed"]
    default: return nil
    }
    // 111 means that the offset belongs to this type of sensor
    let known = kind == 111 ? faults[offset & 15] : nil
    if offset > 127 { return known.map { "Over: \($0)" } ?? "\(part) reported something" }
    return known ?? "\(part) reported something"
  }

  private static func text(sensor: UInt8, offset: UInt8, data: [UInt8]) -> String {
    switch sensor {
    case 5 where offset == 0: return "The case was opened"
    case 6: return "Failed sign-ins: \(Int(data[1]) | Int(data[2]) << 8)"
    case 15:
      if data[0] == 235 { return "The BIOS sent something unreadable" }
      let texts = offset == 0 ? errors : progress
      return data[1] < texts.count ? texts[Int(data[1])] : "BIOS event \(data[1])"
    case 18 where data[0] == 170: return "A watchdog changed its state"
    case 30: return "Nothing to start from"
    case 32: return "The system stopped answering, or the power failed"
    case 35: return data[0] == 64 ? "The BIOS didn't finish starting" : "The system didn't start"
    case 37: return "The BIOS started"
    default: return "Event of type \(sensor)"
    }
  }

  private static let errors = [
    "The BIOS reported an error", "No memory is installed", "No memory works",
    "A disk failed", "The system board failed", "The floppy drive failed",
    "A disk controller failed", "The keyboard failed", "No removable disk to start from",
    "The graphics failed", "No graphics found", "The BIOS is damaged",
    "The processors need different voltages", "The processors' speeds don't match",
  ]

  private static let progress = [
    "The BIOS is starting", "Preparing memory", "Preparing disks", "Preparing other processors",
    "Asking for a password", "BIOS setup was opened", "Preparing USB", "Preparing PCI",
    "Preparing add-in cards", "Preparing graphics", "Preparing the cache",
    "Preparing the system bus", "Preparing the keyboard", "Preparing the management controller",
    "Connecting to a dock", "Turning on the dock", "Leaving the dock", "Turning off the dock",
    "Waking the system", "Starting the system", "Preparing the system board", "BIOS event 21",
    "Preparing the floppy drive", "Testing the keyboard", "Testing the mouse",
    "Preparing the main processor",
  ]

  private static let parts = [
    "Unspecified", "Other", "Unknown", "Processor", "Disk", "Peripheral",
    "Management module", "System board", "Memory module", "Processor module",
    "Power supply", "Add-in card", "Front panel", "Back panel", "Power board",
    "Drive backplane", "Expansion board", "System board", "Processor board", "Power unit",
    "Power module", "Power management board", "Back panel", "Case", "Case", "Case board",
    "Disk bay", "Peripheral bay", "Device bay", "Fan", "Cooling", "Cable", "Memory",
    "Management software", "BIOS", "Intel ME", "System bus", "Group", "Intel ME",
    "Surroundings", "Battery",
  ]
}

extension AMTClient {
  /// The newest event first
  public func events() async throws -> [HardwareEvent] {
    let clockIsBehind = try await secondsBehind()
    var events: [HardwareEvent] = []
    do {
      var page = try await invoke("PositionToFirstRecord", on: "AMT_MessageLog", "")
      // AMT keeps 390 of them. The limit is for one that never says it's done.
      for _ in 0..<50 {
        guard let place = page["IterationIdentifier"] else { throw AMTError.invalidReply }
        page = try await invoke(
          "GetRecords", on: "AMT_MessageLog",
          "<r:IterationIdentifier>\(xmlEscaped(place))</r:IterationIdentifier>"
            + "<r:MaxReadRecords>390</r:MaxReadRecords>")
        for record in page.values("RecordArray") {
          guard let bytes = Data(base64Encoded: record) else { continue }
          if let event = HardwareEvent(
            record: [UInt8](bytes), id: events.count, clockIsBehind: clockIsBehind)
          {
            events.append(event)
          }
        }
        if page.bool("NoMoreRecords") != false { break }
      }
    } catch AMTError.methodFailed(_, code: 2), AMTError.methodFailed(_, code: 3) {
      // The log is empty
    }
    return events.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
  }

  /// AMT's clock may be wrong, or run on local time. Comparing it with this Mac's settles both.
  private func secondsBehind() async throws -> Int {
    do {
      let reply = try await invoke(
        "GetLowAccuracyTimeSynch", on: "AMT_TimeSynchronizationService", "")
      guard let clock = reply.int("Ta0"), clock > 0, clock <= UInt32.max else { return 0 }
      let behind = Int(Date().timeIntervalSince1970) - clock
      return abs(behind) < 60 ? 0 : behind
    } catch AMTError.refused, AMTError.http, AMTError.invalidReply, AMTError.methodFailed {
      return 0
    }
  }
}
