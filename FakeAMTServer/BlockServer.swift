import Foundation

/// Gives QEMU a read-only disc whose blocks come from somewhere else, over NBD on a socket in this
/// Mac's own files
final class BlockServer: @unchecked Sendable {
  private let listener: Int32
  private let size: Int
  private let read: @Sendable (Int, Int) -> [UInt8]?

  init(path: String, size: Int, read: @escaping @Sendable (Int, Int) -> [UInt8]?) throws {
    (self.size, self.read) = (size, read)
    unlink(path)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    guard path.utf8.count < 104 else { throw CocoaError(.fileNoSuchFile) }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    listener = socket(AF_UNIX, SOCK_STREAM, 0)
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0, listen(listener, 4) == 0 else {
      close(listener)
      throw CocoaError(.fileNoSuchFile)
    }
    Thread { [self] in
      while case let client = accept(listener, nil, nil), client >= 0 {
        Thread { [self] in
          serve(client)
          close(client)
        }.start()
      }
    }.start()
  }

  func stop() {
    shutdown(listener, SHUT_RDWR)
    close(listener)
  }

  private func serve(_ client: Int32) {
    var on: Int32 = 1
    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
    // The greeting of the first version: the size, and that it's read-only
    let hello = Array("NBDMAGIC".utf8) + big(0x0000_4202_8186_1253, 8) + big(size, 8) + big(3, 4)
    guard write(client, hello + [UInt8](repeating: 0, count: 124)) else { return }
    while let request = receive(client, 28) {
      func number(_ range: Range<Int>) -> Int { request[range].reduce(0) { $0 << 8 | Int($1) } }
      let (kind, offset, count) = (number(4..<8), number(16..<24), number(24..<28))
      if kind == 2 { return }
      let data = kind == 0 && offset + count <= size ? read(offset, count) : nil
      let isWrong = data == nil && kind != 3
      let header = big(0x6744_6698, 4) + big(isWrong ? 5 : 0, 4) + Array(request[8..<16])
      guard write(client, header + (data ?? [])) else { return }
    }
  }

  private func big(_ value: Int, _ count: Int) -> [UInt8] {
    (0..<count).reversed().map { UInt8(value >> (8 * $0) & 255) }
  }

  private func write(_ client: Int32, _ bytes: [UInt8]) -> Bool {
    var done = 0
    while done < bytes.count {
      let result = bytes.withUnsafeBytes {
        Darwin.write(client, $0.baseAddress! + done, bytes.count - done)
      }
      if result <= 0 { return false }
      done += result
    }
    return true
  }

  private func receive(_ client: Int32, _ count: Int) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: count)
    var done = 0
    while done < count {
      let result = bytes.withUnsafeMutableBytes {
        Darwin.read(client, $0.baseAddress! + done, count - done)
      }
      if result <= 0 { return nil }
      done += result
    }
    return bytes
  }
}
