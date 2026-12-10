import XCTest
@testable import SRMMCP

/// M4-C: the app's integration view reads the same tool table the server lists.
final class CapabilitiesTests: XCTestCase {
    func testCapabilitiesMirrorTheToolTable() {
        let tools = MCPCapabilities.tools
        XCTAssertEqual(tools.map(\.name), Toolbox.all.map(\.name))
        XCTAssertEqual(Set(tools.map(\.name)).count, tools.count)
        XCTAssertTrue(tools.filter(\.coordination).allSatisfy { !$0.readOnly })
        XCTAssertTrue(tools.filter { !$0.coordination }.allSatisfy(\.readOnly))
        XCTAssertEqual(MCPCapabilities.configClients, ["claude-code", "codex", "cursor"])
    }
}
