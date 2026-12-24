import SRMCore
@testable import StorageKit
import XCTest

final class FreeSpaceReaderTests: XCTestCase {
    func testAFillingDiskShowsAtOnceAndUnknownStaysUnknown() {
        let free = Box<Int64?>(100), all = Box<Int64?>(150), asked = Box(0)
        var r = FreeSpaceReader(path: "/", free: { _ in free.value }, full: { _ in asked.update { $0 += 1 }; return all.value })
        XCTAssertEqual(r.available(at: 0), 150)
        free.update { $0 = 20 }
        XCTAssertEqual(r.available(at: 5_000_000_000), 70, "20 free and 50 that macOS can free")
        XCTAssertEqual(asked.value, 1)
        all.update { $0 = 30 }
        XCTAssertEqual(r.available(at: FreeSpaceReader.interval), 30)
        free.update { $0 = nil }
        all.update { $0 = nil }
        XCTAssertNil(r.available(at: FreeSpaceReader.interval + 1))
        free.update { $0 = 10 }
        XCTAssertNil(r.available(at: FreeSpaceReader.interval + 2))
    }

    func testReadsTheRealVolume() throws {
        var r = FreeSpaceReader(path: "/")
        let a = try XCTUnwrap(r.available(at: 0)), b = try XCTUnwrap(r.available(at: 1))
        XCTAssertGreaterThan(a, 0)
        XCTAssertLessThan(abs(a - b), 5_000_000_000)
    }
}
