import Darwin
import Foundation
@testable import StorageKit
import XCTest

/// M7-B.2 (Low): bounded descriptor reads and private-from-creation writes, in a disposable directory.
final class PrivateFileTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("m7b2-private-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir, dir.path.contains("/m7b2-private-") { try? FileManager.default.removeItem(at: dir) }
    }

    func mode(_ url: URL) -> mode_t {
        var st = stat()
        return lstat(url.path, &st) == 0 ? st.st_mode & 0o777 : 0
    }

    func testReadsAreBoundedOnTheDescriptor() throws {
        let f = dir.appendingPathComponent("f.json")
        try Data(repeating: 65, count: 100).write(to: f)
        XCTAssertEqual(PrivateFile.read(f, maxBytes: 100)?.count, 100)
        XCTAssertNil(PrivateFile.read(f, maxBytes: 99), "over the limit: ignored, not truncated")
        let link = dir.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f)
        XCTAssertNil(PrivateFile.read(link, maxBytes: 1_000), "no symbolic link")
        XCTAssertNil(PrivateFile.read(dir, maxBytes: 1_000), "regular files only")

        let records = dir.appendingPathComponent("cleanup", isDirectory: true)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        let id = "clr_" + String(repeating: "a", count: 32)
        try Data(repeating: 32, count: FileCleanupJournal.maxFileBytes + 1).write(to: records.appendingPathComponent(id + ".json"))
        let journal = FileCleanupJournal(directory: records)
        XCTAssertNil(journal.load(id), "an oversized record is not parsed")
        XCTAssertEqual(journal.all().unreadable, 1, "and not hidden")
    }

    func testWritesArePrivateFromCreationAndReplaceAtomically() throws {
        let f = dir.appendingPathComponent("sub/cleanup-history.json")
        try PrivateFile.write(Data("a".utf8), to: f)
        XCTAssertEqual(mode(f), 0o600)
        // An existing world-readable file is replaced by a new private one, never chmod-ed after the fact.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.path)
        try PrivateFile.write(Data("b".utf8), to: f)
        XCTAssertEqual(mode(f), 0o600)
        XCTAssertEqual(PrivateFile.read(f, maxBytes: 10), Data("b".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.deletingLastPathComponent().path),
                       ["cleanup-history.json"], "no temporary file left behind")
    }
}
