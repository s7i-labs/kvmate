import Darwin

/// Looks for computers with AMT on the Mac's own network, by asking which addresses listen on
/// AMT's ports. Nothing else is sent, and nobody is signed in.
public enum NetworkSearch {
  /// One network this Mac is on. Addresses are numbers here, with the first part highest.
  struct Interface: Equatable {
    var name: String
    var address: UInt32
    var mask: UInt32
  }

  private static let atOnce = 48
  private static let patience = 1.5

  /// What to ask, without this Mac itself. Empty when it isn't on a home or office network.
  public static func addresses() -> [String] { addresses(on: interfaces()) }

  /// At most the 254 neighbours that share the first three parts, however large the network is
  static func addresses(on interfaces: [Interface]) -> [String] {
    var numbers: [UInt32] = []
    for interface in interfaces where isLocal(interface) {
      let mask = interface.mask | 0xFFFF_FF00
      let first = interface.address & mask
      let last = first | ~mask
      guard last - first > 1 else { continue }
      numbers += (first + 1..<last).filter { $0 != interface.address && !numbers.contains($0) }
    }
    return numbers.map(text)
  }

  /// Real network ports are called en. A VPN such as Tailscale has another name, and is left out.
  /// So are public addresses, whose neighbours are strangers.
  private static func isLocal(_ interface: Interface) -> Bool {
    let address = interface.address
    return interface.name.hasPrefix("en")
      && (address >> 24 == 10 || address >> 20 == 0xAC1 || address >> 16 == 0xC0A8)
  }

  private static func text(_ address: UInt32) -> String {
    [24, 16, 8, 0].map { "\(address >> $0 & 255)" }.joined(separator: ".")
  }

  private static func interfaces() -> [Interface] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    return sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { item in
      guard let item = item?.pointee, let address = item.ifa_addr, let mask = item.ifa_netmask,
        address.pointee.sa_family == UInt8(AF_INET),
        item.ifa_flags & UInt32(IFF_UP) != 0, item.ifa_flags & UInt32(IFF_POINTOPOINT) == 0
      else { return nil }
      return Interface(
        name: String(cString: item.ifa_name), address: number(address), mask: number(mask))
    }
  }

  private static func number(_ address: UnsafeMutablePointer<sockaddr>) -> UInt32 {
    address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
      UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
    }
  }

  /// Gives each address where AMT listens, as soon as it answers
  public static func search(
    _ addresses: [String], ports: [Int] = [AMTClient.httpsPort, AMTClient.httpPort]
  ) -> AsyncStream<String> {
    AsyncStream { continuation in
      let task = Task {
        await withTaskGroup(of: Void.self) { group in
          for (index, address) in addresses.enumerated() {
            if index >= atOnce { await group.next() }
            if Task.isCancelled { break }
            group.addTask {
              if await listens(address, ports) { continuation.yield(address) }
            }
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private static func listens(_ address: String, _ ports: [Int]) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      for port in ports {
        group.addTask {
          await PortCheck.answer(host: address, port: port, within: patience) == .open
        }
      }
      for await isOpen in group where isOpen {
        group.cancelAll()
        return true
      }
      return false
    }
  }
}
