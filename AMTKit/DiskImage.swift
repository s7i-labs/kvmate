import Foundation

/// A CD or DVD image on this Mac. It's only ever read.
public final class DiskImage: Sendable {
  static let blockSize = 2048

  public enum Problem: Error, Equatable, LocalizedError {
    case notADisc
    case unreadable(String)

    public var errorDescription: String? {
      switch self {
      case .notADisc:
        "This file isn't a CD or DVD image. Choose one that ends in .iso. An image for a USB stick, "
          + "often .img, doesn't work here."
      case .unreadable(let reason): "The disk image can't be read: \(reason)"
      }
    }
  }

  public let name: String
  /// In bytes
  public let size: Int
  /// It says that it can start a computer. That doesn't mean every computer.
  public let startsComputers: Bool
  private let file: Int32

  /// Keeps the file open, so it can be read after the sandbox's permission for its place ended
  public init(contentsOf url: URL) throws {
    let isScoped = url.startAccessingSecurityScopedResource()
    defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
    let file = open(url.path, O_RDONLY | O_CLOEXEC)
    guard file >= 0 else { throw Self.lastProblem() }
    var info = stat()
    guard fstat(file, &info) == 0 else {
      defer { close(file) }
      throw Self.lastProblem()
    }
    // Block 16 starts the list of what is on a disc. BEA01 is a disc with UDF only.
    let start = try? Self.read(file, at: 16 * Self.blockSize, count: 6)
    let size = Int(info.st_size)
    guard info.st_mode & S_IFMT == S_IFREG, let start, size / Self.blockSize < Int(UInt32.max),
      [Array("CD001".utf8), Array("BEA01".utf8)].contains(Array(start.dropFirst()))
    else {
      close(file)
      throw Problem.notADisc
    }
    let record = try? Self.read(file, at: 17 * Self.blockSize, count: 30)
    startsComputers =
      record.map { $0[0] == 0 && Array($0[7...]) == Array("EL TORITO SPECIFICATION".utf8) } ?? false
    name = url.lastPathComponent
    self.size = size
    self.file = file
  }

  deinit { close(file) }

  var blocks: Int { (size + Self.blockSize - 1) / Self.blockSize }

  /// Zeros follow the end, since the last block may not be whole
  func read(at offset: Int, count: Int) throws -> [UInt8] {
    let inside = max(0, min(count, size - offset))
    return try Self.read(file, at: offset, count: inside)
      + [UInt8](repeating: 0, count: count - inside)
  }

  private static func read(_ file: Int32, at offset: Int, count: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: count)
    var done = 0
    while done < count {
      let result = bytes.withUnsafeMutableBytes {
        pread(file, $0.baseAddress! + done, count - done, off_t(offset + done))
      }
      if result < 0, errno == EINTR { continue }
      if result < 0 { throw lastProblem() }
      if result == 0 { throw Problem.unreadable("it's shorter than before.") }
      done += result
    }
    return bytes
  }

  private static func lastProblem() -> Problem { .unreadable(String(cString: strerror(errno))) }
}
