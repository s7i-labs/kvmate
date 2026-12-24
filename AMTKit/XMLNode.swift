import Foundation

/// A parsed XML element. Names have no namespace prefix.
struct XMLNode: Sendable {
  let name: String
  var attributes: [String: String] = [:]
  var text = ""
  var children: [XMLNode] = []

  /// Follows child names from here
  subscript(path: String...) -> XMLNode? {
    var node = self
    for name in path {
      guard let child = node.children.first(where: { $0.name == name }) else { return nil }
      node = child
    }
    return node
  }

  var isNil: Bool {
    attributes.contains { $0.key.split(separator: ":").last == "nil" && $0.value == "true" }
  }

  static func parse(_ data: Data) -> XMLNode? {
    let builder = Builder()
    let parser = XMLParser(data: data)
    parser.shouldProcessNamespaces = true
    parser.delegate = builder
    return parser.parse() ? builder.root : nil
  }

  private final class Builder: NSObject, XMLParserDelegate {
    var root: XMLNode?
    private var open: [XMLNode] = []

    func parser(
      _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
      qualifiedName: String?, attributes: [String: String]
    ) {
      if open.count > 64 { return parser.abortParsing() }
      open.append(XMLNode(name: name, attributes: attributes))
    }

    func parser(_ parser: XMLParser, foundCharacters text: String) {
      open[open.count - 1].text += text
    }

    func parser(
      _ parser: XMLParser, didEndElement: String, namespaceURI: String?, qualifiedName: String?
    ) {
      var node = open.removeLast()
      node.text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if open.isEmpty { root = node } else { open[open.count - 1].children.append(node) }
    }
  }
}

func xmlEscaped(_ text: String) -> String {
  text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    .replacing("\"", with: "&quot;")
}
