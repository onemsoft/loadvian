import Foundation
@testable import StorageKit
import XCTest

/// The real Next.js against the real checks, in a throwaway project that somebody made for this (TD-4022). Not run by default:
/// `LOADVIAN_NEXT_TRIAL=<project>` names the folder, which must hold the marker file `.loadvian-next-trial`.
final class NextTrialTests: XCTestCase {
    var project = ""
    var node = ""

    override func setUpWithError() throws {
        let e = ProcessInfo.processInfo.environment
        guard let p = e["LOADVIAN_NEXT_TRIAL"], let n = e["LOADVIAN_NODE"] else { throw XCTSkip("needs a trial project") }
        guard FileManager.default.fileExists(atPath: p + "/.loadvian-next-trial"), let r = realpath(p, nil) else { throw XCTSkip("not a trial project") }
        (project, node) = (String(cString: r), n)
        free(r)
    }

    func next(_ command: String, from folder: String? = nil) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: node)
        p.arguments = [project + "/node_modules/next/dist/bin/next", command] + (folder == nil ? [] : [project]) + (command == "build" ? [] : ["-p", "39417"])
        p.currentDirectoryURL = URL(fileURLWithPath: folder ?? project)
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "NEXT_TELEMETRY_DISABLED": "1"]
        (p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try p.run()
        return p
    }

    func build() throws {
        let p = try next("build")
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    var target: ArtifactTarget { .init(provider: .nextJS, project: project, container: project, name: ".next") }

    /// The live checks; only the hour of rest is skipped.
    var guardian: ArtifactGuard {
        let later = Date().addingTimeInterval(7_200)
        return ArtifactGuard(busy: { _ in nil }, now: { later })
    }

    func testRunningServersAreFound() throws {
        try build()
        XCTAssertEqual(guardian.review(target).blockers, [])
        for (command, folder) in [("dev", nil), ("dev", "/"), ("start", nil), ("start", "/")] as [(String, String?)] {
            let p = try next(command, from: folder)
            sleep(4)
            let b = guardian.review(target).blockers
            p.terminate()
            p.waitUntilExit()
            print("TRIAL \(command) from \(folder ?? "the project"): \(b.map(\.rawValue))")
            XCTAssertTrue(b.contains(.toolRunning), "\(command)")
            sleep(1)
        }
    }

    /// A build that begins at some moment of the removal, one moment after the other.
    func testABuildAtAnyMomentLosesNothing() throws {
        let sources = try ["package.json", "app/page.js", "app/layout.js"].map { try Data(contentsOf: URL(fileURLWithPath: project + "/" + $0)) }
        // The review takes about 1.2 s; the move and the deletion follow in a few milliseconds.
        let first = ProcessInfo.processInfo.environment["LOADVIAN_NEXT_FIRST"].flatMap { Int($0) } ?? 840
        var results: [String: Int] = [:]
        for n in 0..<14 {
            try build()
            let g = guardian
            guard let id = g.review(target).identity else { return XCTFail("\(g.review(target).blockers)") }
            let began = Date()
            let ms = first + n * 50
            let (t, delay) = (self, UInt32(ms) * 1_000)
            nonisolated(unsafe) var running: Process?
            let started = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                usleep(delay)
                running = try? t.next("build")
                started.signal()
            }
            let r = ArtifactRemover(g).remove(id, token: "cln_\(n)", saveManifest: { _ in true }, commit: { true })
            let took = Date().timeIntervalSince(began)
            started.wait()
            running?.waitUntilExit()
            let ok = running?.terminationStatus == 0
            let name = switch r {
            case .removed: "removed"
            case .refused(let c): "refused \(c)"
            case .restored(let c): "restored \(c)"
            case .preserved(let c, _): "preserved \(c)"
            default: "\(r)"
            }
            results["\(name), build \(ok ? "passed" : "failed")", default: 0] += 1
            print("TRIAL build after \(ms) ms, removal took \(Int(took * 1_000)) ms: \(name), build \(ok ? "passed" : "failed")")
            // Never a half deleted folder under a build: whatever stays is a whole one.
            if case .partial = r { XCTFail("\(r)") }
            if case .uncertain = r { XCTFail("\(r)") }
            if case .preserved = r { try FileManager.default.removeItem(atPath: project + "/" + StagingArea.name) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: project + "/" + StagingArea.name))
        }
        XCTAssertEqual(try ["package.json", "app/page.js", "app/layout.js"].map { try Data(contentsOf: URL(fileURLWithPath: project + "/" + $0)) }, sources)
        try build()
        print("TRIAL \(results)")
    }
}
