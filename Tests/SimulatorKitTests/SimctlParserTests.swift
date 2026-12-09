import Foundation
import SRMCore
@testable import SimulatorKit
import XCTest

final class SimctlParserTests: XCTestCase {
    private let parser = SimctlParser()
    private let ts = FixedClock().now()

    private func parse(_ name: String) throws -> SimulatorInventory {
        try parser.parse(try Fixture.data(name), collectedAt: ts)
    }

    func testNormalInventory() throws {
        let inv = try parse("normal")
        XCTAssertFalse(inv.isPartial)
        XCTAssertEqual(inv.issues, [])
        XCTAssertEqual(inv.runtimes.map(\.version), ["26.5", "27.2"], "runtimes sorted by platform then numeric version")
        XCTAssertEqual(inv.deviceTypes.map(\.identifier), [
            "com.apple.CoreSimulator.SimDeviceType.iPad-A16", "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
        ])
        XCTAssertEqual(inv.devices.count, 3)
        // sorted by runtime identifier, name, udid
        XCTAssertEqual(inv.devices.map(\.udid), [
            "BBBBBBBB-0000-4000-8000-000000000001",
            "AAAAAAAA-0000-4000-8000-000000000001",
            "AAAAAAAA-0000-4000-8000-000000000002",
        ])
        let booted = inv.devices(in: .booted)
        XCTAssertEqual(booted.count, 1)
        XCTAssertEqual(booted.first?.udid, "AAAAAAAA-0000-4000-8000-000000000002", "UDIDs are canonicalised to upper case")
        XCTAssertEqual(booted.first?.reportedDataSizeBytes, 1_048_576)
        XCTAssertEqual(booted.first?.lastUsedAt, "2026-12-01T10:00:00Z")
        XCTAssertEqual(booted.first?.runtimeIdentifier, "com.apple.CoreSimulator.SimRuntime.iOS-27-2")
        XCTAssertEqual(inv.runtimes.first?.buildVersion, "23F77")
        XCTAssertEqual(inv.deviceTypes.last?.minRuntimeVersion, "26.0.0")
        XCTAssertEqual(inv.collectedAt, ts)
    }

    func testRecordedHostInventory() throws {
        let inv = try parse("recorded-simctl-list")
        XCTAssertFalse(inv.isPartial)
        XCTAssertEqual(inv.issues, [])
        XCTAssertEqual(inv.runtimes.map(\.identifier), [
            "com.apple.CoreSimulator.SimRuntime.iOS-26-5", "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
        ])
        XCTAssertEqual(inv.runtimes.map(\.buildVersion), ["23F77", "24B8117"])
        XCTAssertEqual(inv.deviceTypes.count, 133)
        XCTAssertEqual(inv.devices.count, 20)
        XCTAssertEqual(Set(inv.devices.map(\.state)), [.shutdown])
        XCTAssertTrue(inv.devices.allSatisfy { $0.availability == .available })
        XCTAssertTrue(inv.devices.allSatisfy { $0.udid.hasPrefix("FA4E0000-") }, "fixture must stay sanitized")
        XCTAssertTrue(inv.devices.allSatisfy { $0.reportedDataSizeBytes != nil })
        XCTAssertEqual(Dictionary(grouping: inv.devices, by: \.runtimeIdentifier).mapValues(\.count), [
            "com.apple.CoreSimulator.SimRuntime.iOS-26-5": 9, "com.apple.CoreSimulator.SimRuntime.iOS-27-2": 11,
        ])
    }

    func testRecordedFixtureContainsNoPersonalPaths() throws {
        let text = String(decoding: try Fixture.data("recorded-simctl-list"), as: UTF8.self)
            .replacingOccurrences(of: "\\/", with: "/")
        var rest = Substring(text)
        while let r = rest.range(of: "/Users/") {
            XCTAssertTrue(rest[r.upperBound...].hasPrefix("USER"), "unsanitized user path in fixture")
            rest = rest[r.upperBound...]
        }
    }

    func testMixedAndUnknownStatesArePreserved() throws {
        let inv = try parse("mixed")
        XCTAssertTrue(inv.isPartial, "a runtime without identifier makes the inventory partial")
        let byName = Dictionary(uniqueKeysWithValues: inv.devices.map { ($0.name, $0) })
        XCTAssertEqual(byName["Sleepy"]?.state, .unrecognized("Hibernating"))
        XCTAssertEqual(byName["Minimal"]?.state, .booting)
        XCTAssertEqual(byName["Minimal"]?.availability, .unknown, "missing isAvailable is unknown, not available")
        XCTAssertNil(byName["Minimal"]?.deviceTypeIdentifier)
        XCTAssertEqual(byName["Going"]?.state, .shuttingDown)
        XCTAssertEqual(byName["New"]?.state, .creating)
        XCTAssertEqual(byName["Old Phone"]?.availability, .unavailable(reason: "runtime profile not found"))
        let old = inv.runtimes.first { $0.identifier.hasSuffix("iOS-25-0") }
        XCTAssertEqual(old?.availability, .unavailable(reason: "runtime profile not found"))
        let watch = inv.runtimes.first { $0.identifier.hasSuffix("watchOS-12-0") }
        XCTAssertEqual(watch?.availability, .unknown)
        XCTAssertNil(watch?.name)
        XCTAssertTrue(inv.issues.contains { $0.code == .unrecognized("unrecognized_state") && $0.subject == "CCCCCCCC-0000-4000-8000-000000000002" })
        XCTAssertEqual(inv.deviceTypes.first?.name, nil)
    }

    func testInvalidIdentifiersAndEntriesAreSkippedAndReported() throws {
        let inv = try parse("invalid-ids")
        XCTAssertTrue(inv.isPartial)
        XCTAssertEqual(inv.devices.map(\.name), ["Good"])
        XCTAssertEqual(inv.issues.filter { $0.code == .invalidIdentifier }.count, 2)
        XCTAssertEqual(inv.issues.filter { $0.code == .partialData }.count, 4)
        XCTAssertTrue(inv.issues.contains { $0.subject == "com.apple.CoreSimulator.SimRuntime.broken" })
        XCTAssertFalse(inv.issues.contains { $0.message.contains("not-a-udid") }, "raw invalid values are not echoed")
    }

    func testDuplicatesKeepFirstInDeterministicOrder() throws {
        let inv = try parse("duplicates")
        XCTAssertEqual(inv.devices.count, 1)
        XCTAssertEqual(inv.devices.first?.runtimeIdentifier, "r.one")
        XCTAssertEqual(inv.runtimes.count, 1)
        XCTAssertEqual(inv.deviceTypes.count, 1)
        XCTAssertEqual(inv.issues.filter { $0.code == .duplicateIdentifier }.count, 3)
    }

    func testMalformedJSONIsInvalidOutput() throws {
        XCTAssertThrowsError(try parse("malformed")) { e in
            XCTAssertEqual((e as? DiagnosticError)?.code, .invalidOutput)
        }
        XCTAssertThrowsError(try parser.parse(Data("[1,2]".utf8), collectedAt: ts)) { e in
            XCTAssertEqual((e as? DiagnosticError)?.code, .invalidOutput)
        }
        XCTAssertThrowsError(try parser.parse(Data("not json".utf8), collectedAt: ts)) { e in
            XCTAssertEqual((e as? DiagnosticError)?.code, .invalidOutput)
        }
    }

    func testEmptyOutputIsDistinctFromEmptyInventory() throws {
        XCTAssertThrowsError(try parser.parse(Data(), collectedAt: ts)) { e in
            XCTAssertEqual((e as? DiagnosticError)?.code, .emptyOutput)
        }
        XCTAssertThrowsError(try parser.parse(Data(" \n".utf8), collectedAt: ts)) { e in
            XCTAssertEqual((e as? DiagnosticError)?.code, .emptyOutput)
        }
        let inv = try parse("empty-inventory")
        XCTAssertEqual(inv.devices, [])
        XCTAssertEqual(inv.runtimes, [])
        XCTAssertFalse(inv.isPartial)
    }

    func testMissingSectionsArePartial() throws {
        let inv = try parse("missing-sections")
        XCTAssertTrue(inv.isPartial)
        XCTAssertEqual(inv.issues.filter { $0.code == .partialData }.count, 2)
    }

    func testOrderingIsIndependentOfInputOrder() throws {
        let original = try parse("normal")
        var obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: try Fixture.data("normal")) as? [String: Any])
        obj["runtimes"] = (obj["runtimes"] as? [Any]).map { Array($0.reversed()) }
        obj["devicetypes"] = (obj["devicetypes"] as? [Any]).map { Array($0.reversed()) }
        if var devices = obj["devices"] as? [String: Any] {
            for (k, v) in devices { devices[k] = (v as? [Any]).map { Array($0.reversed()) } }
            obj["devices"] = devices
        }
        let shuffled = try parser.parse(try JSONSerialization.data(withJSONObject: obj), collectedAt: ts)
        XCTAssertEqual(shuffled, original)
    }

    func testUDIDValidation() {
        XCTAssertEqual(SimulatorUDID.canonical("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"), "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        XCTAssertNil(SimulatorUDID.canonical("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEE"))
        XCTAssertNil(SimulatorUDID.canonical("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEEE"))
        XCTAssertNil(SimulatorUDID.canonical("AAAAAAAABBBBCCCCDDDDEEEEEEEEEEEE"))
        XCTAssertNil(SimulatorUDID.canonical("ZZZZZZZZ-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
        XCTAssertNil(SimulatorUDID.canonical(""))
        XCTAssertNil(SimulatorUDID.canonical("ＡAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"), "full-width digits are rejected")
    }
}
