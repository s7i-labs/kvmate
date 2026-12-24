import XCTest

@testable import AMTKit

final class WSManTests: XCTestCase {
  func testGetMessage() throws {
    let message = WSMan.request(.get, on: "AMT_RedirectionService", id: 7)
    let header = try XCTUnwrap(XMLNode.parse(Data(message.utf8))?["Header"])
    XCTAssertEqual(
      header["Action"]?.text, "http://schemas.xmlsoap.org/ws/2004/09/transfer/Get")
    XCTAssertEqual(
      header["ResourceURI"]?.text,
      "http://intel.com/wbem/wscim/1/amt-schema/1/AMT_RedirectionService")
    XCTAssertEqual(header["MessageID"]?.text, "7")
  }

  func testClassNamespaces() {
    XCTAssertEqual(
      WSMan.uri("IPS_OptInService"),
      "http://intel.com/wbem/wscim/1/ips-schema/1/IPS_OptInService")
    XCTAssertEqual(
      WSMan.uri("CIM_BootService"),
      "http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/CIM_BootService")
  }

  func testPutKeepsOrderEscapesAndLeavesOutNil() throws {
    let node = try XCTUnwrap(
      XMLNode.parse(
        Data(
          """
          <g:AMT_X xmlns:g="g" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
            <g:B>1 &amp; 2</g:B><g:Gone xsi:nil="true"/><g:A>x</g:A><g:A>y</g:A>
          </g:AMT_X>
          """.utf8)))
    let instance = WSMan.Instance(node)
    XCTAssertEqual(instance.values("A"), ["x", "y"])
    let message = WSMan.request(.put(instance), on: "AMT_X", id: 1)
    XCTAssertTrue(message.contains("<r:B>1 &amp; 2</r:B><r:A>x</r:A><r:A>y</r:A>"), message)
    XCTAssertFalse(message.contains("Gone"))
  }

  func testInvokeMessageIsWellFormed() throws {
    let message = WSMan.request(
      .invoke(
        method: "RequestPowerStateChange",
        arguments: "<r:PowerState>2</r:PowerState>"
          + WSMan.reference("ManagedElement", to: "CIM_ComputerSystem", ["Name": "ManagedSystem"])),
      on: "CIM_PowerManagementService", id: 1)
    let input = try XCTUnwrap(
      XMLNode.parse(Data(message.utf8))?["Body", "RequestPowerStateChange_INPUT"])
    XCTAssertEqual(input["PowerState"]?.text, "2")
    XCTAssertEqual(
      input["ManagedElement", "ReferenceParameters", "SelectorSet", "Selector"]?.text,
      "ManagedSystem")
  }

  func testFaultAndNonsense() {
    let fault = """
      <a:Envelope xmlns:a="a"><a:Body><a:Fault><a:Reason><a:Text>No</a:Text></a:Reason></a:Fault>\
      </a:Body></a:Envelope>
      """
    XCTAssertThrowsError(try WSMan.body(of: Data(fault.utf8))) {
      XCTAssertEqual($0 as? AMTError, .refused("No"))
    }
    XCTAssertThrowsError(try WSMan.body(of: Data("<a><b></a>".utf8)))
    XCTAssertThrowsError(try WSMan.body(of: Data()))
  }
}
