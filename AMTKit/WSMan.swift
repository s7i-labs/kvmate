import Foundation

/// Builds and reads the WS-Management messages AMT understands.
///
/// Message layout follows amt-wsman.js in MeshCentral (see NOTICE).
enum WSMan {
  /// The properties of one AMT object
  struct Instance: Sendable {
    var name: String
    var properties: [(name: String, value: String)]

    init(_ node: XMLNode) {
      name = node.name
      properties = node.children.filter { !$0.isNil }.map {
        // Dates are one level further down
        ($0.name, $0.children.count == 1 ? $0.children[0].text : $0.text)
      }
    }

    subscript(name: String) -> String? {
      get { properties.first { $0.name == name }?.value }
      set {
        let index = properties.firstIndex { $0.name == name }
        if let newValue {
          if let index {
            properties[index].value = newValue
          } else {
            properties.append((name, newValue))
          }
        } else {
          properties.removeAll { $0.name == name }
        }
      }
    }

    func values(_ name: String) -> [String] {
      properties.filter { $0.name == name }.map(\.value)
    }

    func int(_ name: String) -> Int? { self[name].flatMap { Int($0) } }
    func bool(_ name: String) -> Bool? { self[name].map { $0.lowercased() == "true" } }
  }

  enum Operation: Sendable {
    case get
    case put(Instance)
    case delete
    case enumerate
    case pull(context: String)
    /// `arguments` is XML, with the prefix `r` for the class
    case invoke(method: String, arguments: String)
  }

  static let path = "/wsman"
  static let anonymous = "http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous"
  static let transfer = "http://schemas.xmlsoap.org/ws/2004/09/transfer"
  static let enumeration = "http://schemas.xmlsoap.org/ws/2004/09/enumeration"

  static func uri(_ className: String) -> String {
    switch className.prefix(4) {
    case "AMT_": "http://intel.com/wbem/wscim/1/amt-schema/1/\(className)"
    case "IPS_": "http://intel.com/wbem/wscim/1/ips-schema/1/\(className)"
    default: "http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/\(className)"
    }
  }

  /// `selectors` say which object is meant, for a class that has several
  static func request(
    _ operation: Operation, on className: String, selectors: [String: String] = [:], id: Int
  ) -> String {
    let uri = uri(className)
    let action: String
    let body: String
    switch operation {
    case .get:
      action = "\(transfer)/Get"
      body = ""
    case .put(let instance):
      action = "\(transfer)/Put"
      let properties = instance.properties.map {
        "<r:\($0.name)>\(xmlEscaped($0.value))</r:\($0.name)>"
      }
      body = "<r:\(className) xmlns:r=\"\(uri)\">\(properties.joined())</r:\(className)>"
    case .delete:
      action = "\(transfer)/Delete"
      body = ""
    case .enumerate:
      action = "\(enumeration)/Enumerate"
      body = "<Enumerate xmlns=\"\(enumeration)\" />"
    case .pull(let context):
      action = "\(enumeration)/Pull"
      body =
        "<Pull xmlns=\"\(enumeration)\"><EnumerationContext>\(xmlEscaped(context))"
        + "</EnumerationContext><MaxElements>999</MaxElements>"
        + "<MaxCharacters>99999</MaxCharacters></Pull>"
    case .invoke(let method, let arguments):
      action = "\(uri)/\(method)"
      body = "<r:\(method)_INPUT xmlns:r=\"\(uri)\">\(arguments)</r:\(method)_INPUT>"
    }
    let chosen = selectors.sorted { $0.key < $1.key }
      .map { "<w:Selector Name=\"\($0.key)\">\(xmlEscaped($0.value))</w:Selector>" }.joined()
    let selectorSet = chosen.isEmpty ? "" : "<w:SelectorSet>\(chosen)</w:SelectorSet>"
    return """
      <?xml version="1.0" encoding="utf-8"?>\
      <Envelope xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" \
      xmlns:xsd="http://www.w3.org/2001/XMLSchema" \
      xmlns:a="http://schemas.xmlsoap.org/ws/2004/08/addressing" \
      xmlns:w="http://schemas.dmtf.org/wbem/wsman/1/wsman.xsd" \
      xmlns="http://www.w3.org/2003/05/soap-envelope">\
      <Header><a:Action>\(action)</a:Action><a:To>\(path)</a:To>\
      <w:ResourceURI>\(uri)</w:ResourceURI><a:MessageID>\(id)</a:MessageID>\
      <a:ReplyTo><a:Address>\(anonymous)</a:Address></a:ReplyTo>\
      <w:OperationTimeout>PT60S</w:OperationTimeout>\(selectorSet)</Header>\
      <Body>\(body)</Body></Envelope>
      """
  }

  /// A reference to another object, as a method argument
  static func reference(
    _ argument: String, to className: String, _ selectors: KeyValuePairs<String, String>
  ) -> String {
    let addressing = "http://schemas.xmlsoap.org/ws/2004/08/addressing"
    let wsman = "http://schemas.dmtf.org/wbem/wsman/1/wsman.xsd"
    let selectors = selectors.map { "<Selector Name=\"\($0.key)\">\($0.value)</Selector>" }
    return """
      <r:\(argument)><Address xmlns="\(addressing)">\(addressing)</Address>\
      <ReferenceParameters xmlns="\(addressing)">\
      <ResourceURI xmlns="\(wsman)">\(uri(className))</ResourceURI>\
      <SelectorSet xmlns="\(wsman)">\(selectors.joined())</SelectorSet>\
      </ReferenceParameters></r:\(argument)>
      """
  }

  /// The contents of the reply's body, or the error it reports
  static func body(of data: Data) throws -> XMLNode {
    guard let body = XMLNode.parse(data)?["Body"] else { throw AMTError.invalidReply }
    if let fault = body["Fault"] {
      throw AMTError.refused(fault["Reason", "Text"]?.text ?? "unknown error")
    }
    return body
  }
}
