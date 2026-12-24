import Foundation

/// Reads the computer lists that MeshCommander saves. Only names, addresses and user names are
/// taken, never passwords.
enum ComputerImport {
  static let largestFile = 5_000_000
  private static let mostComputers = 1000

  struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
  }

  static func read(_ data: Data) throws -> [Computer] {
    guard data.count <= largestFile, let text = String(data: data, encoding: .utf8) else {
      throw Problem("This isn't a list of computers from MeshCommander.")
    }
    let content = text.trimmingCharacters(
      in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
    let found = content.hasPrefix("{") ? try json(content) : csv(content)
    var seen: Set<String> = []
    let computers = found.filter {
      isAddress($0.host) && seen.insert($0.host.lowercased()).inserted
    }
    guard !computers.isEmpty else { throw Problem("There are no computers in this file.") }
    return Array(computers.prefix(mostComputers))
  }

  /// A name or an IP address, and nothing that belongs in a web address
  private static func isAddress(_ host: String) -> Bool {
    !host.isEmpty && host.count <= 253
      && host.allSatisfy { $0.isLetter || $0.isNumber || ".-_:".contains($0) }
  }

  private static func json(_ text: String) throws -> [Computer] {
    struct List: Decodable {
      struct Entry: Decodable {
        let name: String?
        let host: String?
        let user: String?
      }
      let computers: [Entry]?
      /// Marks a file that MeshCommander encrypted
      let magic: String?
    }
    guard let list = try? JSONDecoder().decode(List.self, from: Data(text.utf8)) else {
      throw Problem("This isn't a list of computers from MeshCommander.")
    }
    guard list.magic == nil else {
      throw Problem("This list is encrypted. Save it from MeshCommander again without a password.")
    }
    return (list.computers ?? []).map { computer($0.host, name: $0.name, user: $0.user) }
  }

  private static func csv(_ text: String) -> [Computer] {
    let lines = text.split(whereSeparator: \.isNewline).map(fields)
    guard let titles = lines.first else { return [] }
    let (name, address) = (
      titles.firstIndex(of: "Intel AMT FQDN"), titles.firstIndex(of: "Intel AMT IPv4")
    )
    return lines.dropFirst().map { line in
      func value(_ index: Int?) -> String? {
        index.flatMap { line.indices.contains($0) && !line[$0].isEmpty ? line[$0] : nil }
      }
      return computer(value(address) ?? value(name), name: value(name), user: nil)
    }
  }

  /// Commas inside quotes belong to the text
  private static func fields(_ line: Substring) -> [String] {
    var fields = [""]
    var isQuoted = false
    for character in line {
      switch character {
      case "\"": isQuoted.toggle()
      case "," where !isQuoted: fields.append("")
      default: fields[fields.count - 1].append(character)
      }
    }
    return fields.map { $0.trimmingCharacters(in: .whitespaces) }
  }

  private static func computer(_ host: String?, name: String?, user: String?) -> Computer {
    var computer = Computer()
    computer.host = host?.trimmingCharacters(in: .whitespaces) ?? ""
    let name = name?.trimmingCharacters(in: .whitespaces) ?? ""
    computer.name = name == computer.host ? "" : String(name.prefix(100))
    if let user, !user.isEmpty { computer.username = user }
    return computer
  }
}
