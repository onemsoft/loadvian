@testable import SRMCLI
import StorageKit
import XCTest

/// R-016 / D-045: every reason code has an English fallback, produced only in the presentation layer.
final class StorageReasonTextTests: XCTestCase {
    func testEveryReasonCodeHasEnglishFallbackText() {
        for code in StorageReasonCode.allCases {
            let text = StorageReasonText.english(code)
            XCTAssertFalse(text.isEmpty, code.rawValue)
            XCTAssertNotEqual(text, code.rawValue, "\(code.rawValue) needs real text, not the identifier")
        }
        for category in StorageCategory.allCases {
            XCTAssertFalse(StorageReasonText.categoryBaseline(category).isEmpty, category.rawValue)
        }
    }

    func testArgumentsAreRenderedNotTranslated() {
        XCTAssertEqual(StorageReasonText.english(StorageReason(.topLevelEntries, ["count": "7"])), "7 top-level entries")
        XCTAssertTrue(StorageReasonText.english(StorageReason(.categoryBaseline, ["category": "simulator-logs"]))
            .contains("logs"))
    }
}
