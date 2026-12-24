import Foundation

/// What the BIOS told AMT about the computer when it last started. Nil where it didn't say.
public struct Hardware: Equatable, Sendable {
  public struct Memory: Equatable, Sendable {
    public var slot: String?
    public var bytes: Int?
    public var kind: String?
    public var maker: String?
    public var partNumber: String?

    public init(
      slot: String? = nil, bytes: Int? = nil, kind: String? = nil, maker: String? = nil,
      partNumber: String? = nil
    ) {
      (self.slot, self.bytes, self.kind) = (slot, bytes, kind)
      (self.maker, self.partNumber) = (maker, partNumber)
    }
  }

  public struct Disk: Equatable, Sendable {
    public var model: String?
    public var serialNumber: String?
    public var bytes: Int?

    public init(model: String? = nil, serialNumber: String? = nil, bytes: Int? = nil) {
      (self.model, self.serialNumber, self.bytes) = (model, serialNumber, bytes)
    }
  }

  public var maker: String?
  public var model: String?
  public var serialNumber: String?
  public var board: String?
  public var biosVersion: String?
  public var biosDate: Date?
  public var processors: [String] = []
  public var memory: [Memory] = []
  public var disks: [Disk] = []

  public init() {}

  /// SMBIOS memory device types
  static func memoryKind(_ code: Int) -> String? {
    [
      18: "DDR", 19: "DDR2", 24: "DDR3", 26: "DDR4", 27: "LPDDR", 28: "LPDDR2", 29: "LPDDR3",
      30: "LPDDR4", 34: "DDR5", 35: "LPDDR5",
    ][code]
  }
}

extension WSMan.Instance {
  /// Without what makers leave behind when they fill nothing in
  func words(_ name: String) -> String? {
    guard let text = self[name]?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    else { return nil }
    let empty = [
      "", "none", "unknown", "not specified", "not available", "default string", "n/a",
      "to be filled by o.e.m.", "system serial number", "system product name",
    ]
    return empty.contains(text.lowercased()) ? nil : text
  }
}

extension AMTClient {
  /// The classes, and pairing processors with chips and disks with packages by their order, are
  /// MeshCommander's (see NOTICE)
  public func hardware() async throws -> Hardware {
    var hardware = Hardware()
    let chassis = try await optional("CIM_Chassis")
    hardware.maker = chassis?.words("Manufacturer")
    hardware.model = chassis?.words("Model")
    hardware.serialNumber = chassis?.words("SerialNumber")
    hardware.board = try await optional("CIM_Card")?.words("Model")
    let bios = try await optional("CIM_BIOSElement")
    hardware.biosVersion = bios?.words("Version") ?? bios?.words("SoftwareElementID")
    hardware.biosDate = bios?["ReleaseDate"].flatMap { try? Date($0, strategy: .iso8601) }

    let processors = try await optionalList("CIM_Processor").count
    hardware.processors = try await optionalList("CIM_Chip").prefix(processors)
      .compactMap { $0.words("Version") }
    hardware.memory = try await optionalList("CIM_PhysicalMemory").map {
      Hardware.Memory(
        slot: $0.words("BankLabel"), bytes: $0.int("Capacity"),
        kind: $0.int("MemoryType").flatMap(Hardware.memoryKind),
        maker: $0.words("Manufacturer"), partNumber: $0.words("PartNumber"))
    }
    let disks = try await optionalList("CIM_MediaAccessDevice")
    // The first package is the computer
    let packages = try await optionalList("CIM_PhysicalPackage").dropFirst()
    hardware.disks = disks.enumerated().map { index, disk in
      let package = packages.dropFirst(index).first
      return Hardware.Disk(
        model: package?.words("Model"), serialNumber: package?.words("SerialNumber"),
        // In thousands of bytes
        bytes: disk.int("MaxMediaSize").flatMap {
          let (bytes, tooLarge) = $0.multipliedReportingOverflow(by: 1000)
          return tooLarge ? nil : bytes
        })
    }
    return hardware
  }
}
