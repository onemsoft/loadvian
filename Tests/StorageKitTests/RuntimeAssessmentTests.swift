import SRMCore
@testable import StorageKit
import XCTest

/// M21-A/E3: one judgement for the runtime card and the guarded removal.
final class RuntimeAssessmentTests: XCTestCase {
    static let prefix = "com.apple.CoreSimulator.SimRuntime."

    static func image(_ name: String, build: String, id: String? = nil, deletable: Bool? = true) -> RuntimeImage {
        RuntimeImage(imageID: id ?? "IMG-" + name, runtimeIdentifier: prefix + name, version: nil, build: build, platformIdentifier: nil, state: "Ready", kind: "Disk Image",
                     reportedBytes: .valid(8_000_000_000, unit: "bytes", source: "t"), deletable: deletable, mounted: true, lastUsedAt: nil)
    }

    static func inventory(_ runtimes: [(String, String)], devices: [(String, DeviceState)] = [], partial: Bool = false) throws -> SimulatorInventory {
        SimulatorInventory(runtimes: runtimes.map { SimulatorRuntime(identifier: prefix + $0.0, name: $0.0, platform: nil, version: nil, buildVersion: $0.1, availability: .available, isInternal: nil) },
                           deviceTypes: [],
                           devices: devices.enumerated().map { n, d in
                               SimulatorDevice(udid: UUID().uuidString, name: "Device \(n)", state: d.1, availability: .available, runtimeIdentifier: prefix + d.0, deviceTypeIdentifier: nil, lastUsedAt: nil, reportedDataSizeBytes: nil)
                           }, issues: [], isPartial: partial, source: "t", collectedAt: SystemClock().now())
    }

    func assess(_ i: SimulatorInventory?, _ images: [RuntimeImage]?, required: Set<String> = []) -> [String: RuntimeAssessment] {
        Dictionary(uniqueKeysWithValues: RuntimeAssessor.assess(inventory: i, images: images, requiredBuilds: required).map { (String($0.runtimeIdentifier.dropFirst(Self.prefix.count)), $0) })
    }

    func testTheFiveStates() throws {
        let i = try Self.inventory([("iOS-26-5", "A"), ("iOS-27-2", "B"), ("watchOS-27-2", "C")], devices: [("iOS-27-2", .shutdown)])
        let images = [Self.image("iOS-26-5", build: "A"), Self.image("iOS-27-2", build: "B"), Self.image("watchOS-27-2", build: "C")]
        let r = assess(i, images)
        XCTAssertEqual(r["iOS-26-5"]?.use, .unused)
        XCTAssertEqual(r["iOS-26-5"]?.blockers, [])
        XCTAssertEqual(r["iOS-26-5"]?.image, .init(imageID: "IMG-iOS-26-5", runtimeIdentifier: Self.prefix + "iOS-26-5", build: "A"))
        XCTAssertEqual(r["iOS-27-2"]?.use, .inUse)
        XCTAssertEqual(r["iOS-27-2"]?.devices.count, 1)
        XCTAssertEqual(r["watchOS-27-2"]?.use, .protected)
        XCTAssertEqual(r["watchOS-27-2"]?.blockers, [.lastOfPlatform])
        XCTAssertEqual(assess(i, images, required: ["A"])["iOS-26-5"]?.blockers, [.requiredByLoadvian])
    }

    func testAnythingIncompleteOrContradictoryIsNoUnusedRuntime() throws {
        let full = try Self.inventory([("iOS-26-5", "A"), ("iOS-27-2", "B")])
        let images = [Self.image("iOS-26-5", build: "A"), Self.image("iOS-27-2", build: "B")]
        func a(_ i: SimulatorInventory?, _ m: [RuntimeImage]?) -> RuntimeAssessment? { assess(i, m)["iOS-26-5"] }
        XCTAssertEqual(a(nil, images)?.use, .unknown)
        XCTAssertEqual(a(full, nil)?.use, .unknown)
        XCTAssertEqual(a(try Self.inventory([("iOS-26-5", "A"), ("iOS-27-2", "B")], partial: true), images)?.use, .unknown)
        XCTAssertEqual(a(full, images + [Self.image("iOS-18-0", build: "Z")])?.blockers.contains(.contradictory), true, "an image without a runtime")
        XCTAssertEqual(a(full, images + [Self.image("iOS-26-5", build: "A", id: "2")])?.blockers, [.imageUnclear], "two images")
        XCTAssertEqual(a(full, [Self.image("iOS-26-5", build: "OTHER"), images[1]])?.image, nil)
        XCTAssertEqual(a(full, [Self.image("iOS-26-5", build: "A", deletable: nil), images[1]])?.use, .protected)
        let running = try Self.inventory([("iOS-26-5", "A"), ("iOS-27-2", "B")], devices: [("iOS-27-2", .booted)])
        XCTAssertEqual(a(running, images)?.blockers, [.simulatorBooted], "any running simulator speaks against a removal")
    }
}
