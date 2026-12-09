import XCTest
@testable import SRMCore

final class SanitizerTests: XCTestCase {
    func testReplacesHomeAndOtherUserPaths() {
        let s = DiagnosticSanitizer(homeDirectory: "/Users/alice")
        XCTAssertEqual(s.sanitize("open /Users/alice/Library/x failed"), "open ~/Library/x failed")
        XCTAssertEqual(s.sanitize("see /Users/bob/Projects/secret"), "see /Users/USER/Projects/secret")
        XCTAssertEqual(s.sanitize("/Users/Shared/x"), "/Users/Shared/x")
        XCTAssertEqual(s.sanitize("'/Users/carol' and \"/Users/dave/a\""), "'/Users/USER' and \"/Users/USER/a\"")
    }

    func testRemovesControlAndAnsiCharacters() {
        let s = DiagnosticSanitizer(homeDirectory: nil)
        let out = s.sanitize("\u{1B}[31mred\u{1B}[0m\u{07}\nnext\tline")
        XCTAssertFalse(out.contains("\u{1B}"))
        XCTAssertFalse(out.contains("\u{07}"))
        XCTAssertTrue(out.contains("\nnext\tline"))
    }

    func testBoundsLength() {
        let s = DiagnosticSanitizer(homeDirectory: nil, maxCharacters: 20)
        let out = s.sanitize(String(repeating: "x", count: 500))
        XCTAssertTrue(out.hasPrefix(String(repeating: "x", count: 20)))
        XCTAssertTrue(out.hasSuffix("[truncated]"))
        XCTAssertLessThan(out.count, 40)
    }
}
