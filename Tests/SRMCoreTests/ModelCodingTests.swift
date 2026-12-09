import Foundation
import XCTest
@testable import SRMCore

final class ModelCodingTests: XCTestCase {
    private func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try SRMJSON.encoder().encode(value)
        let back = try SRMJSON.decoder().decode(T.self, from: data)
        XCTAssertEqual(back, value, file: file, line: line)
    }

    private let ts = FixedClock().now()

    func testDeviceStatePreservesUnrecognizedValues() throws {
        XCTAssertEqual(DeviceState(rawValue: "Booted"), .booted)
        XCTAssertEqual(DeviceState(rawValue: "Shutting Down"), .shuttingDown)
        let odd = DeviceState(rawValue: "Hibernating")
        XCTAssertEqual(odd, .unrecognized("Hibernating"))
        XCTAssertFalse(odd.isRecognized)
        try roundTrip(odd)
        try roundTrip(DeviceState.creating)
    }

    func testAvailabilityRoundTrip() throws {
        try roundTrip(AvailabilityState.available)
        try roundTrip(AvailabilityState.unavailable(reason: "runtime profile not found"))
        try roundTrip(AvailabilityState.unavailable(reason: nil))
        try roundTrip(AvailabilityState.unknown)
    }

    func testPressureMappingNeverDefaultsToNormal() throws {
        XCTAssertEqual(MemoryPressureState(rawLevel: 1), .normal)
        XCTAssertEqual(MemoryPressureState(rawLevel: 2), .warning)
        XCTAssertEqual(MemoryPressureState(rawLevel: 4), .critical)
        XCTAssertEqual(MemoryPressureState(rawLevel: 0), .unknown(rawLevel: 0))
        XCTAssertEqual(MemoryPressureState(rawLevel: 3), .unknown(rawLevel: 3))
        XCTAssertEqual(MemoryPressureState(rawLevel: nil), .unknown(rawLevel: nil))
        XCTAssertFalse(MemoryPressureState(rawLevel: nil).isKnown)
        for s in [MemoryPressureState.normal, .warning, .critical, .unknown(rawLevel: 7), .unknown(rawLevel: nil)] {
            try roundTrip(s)
        }
    }

    func testMeasuredMissingCarriesNoValue() throws {
        let m = Measured<Int>(value: 5, unit: "level", source: "x", validity: .permissionDenied)
        XCTAssertNil(m.value)
        XCTAssertEqual(m.validity, .permissionDenied)
        let n = Measured<Int>(value: nil, unit: "level", source: "x", validity: .valid)
        XCTAssertEqual(n.validity, .unavailable, "a nil value can never be reported as valid")
        try roundTrip(m)
        try roundTrip(Measured.valid(UInt64(17_179_869_184), unit: "bytes", source: "sysctl hw.memsize"))
        try roundTrip(Measured<Int>.missing(unit: "x", source: "y", validity: .unrecognized("future_state")))
    }

    func testDiagnosticCodesRoundTripIncludingUnknown() throws {
        for c in DiagnosticCode.allKnown { try roundTrip(c); XCTAssertEqual(DiagnosticCode(rawValue: c.rawValue), c) }
        try roundTrip(DiagnosticCode.unrecognized("new_code"))
        try roundTrip(DiagnosticError(code: .commandTimedOut, message: "m", context: ["timeout_ms": "200"]))
    }

    func testAttributionConfidenceRoundTrip() throws {
        for c in [AttributionConfidence.matchedHigh, .matchedPartial, .notFound, .ambiguous, .error, .unrecognized("x")] {
            try roundTrip(c)
        }
        XCTAssertEqual(AttributionConfidence.matchedHigh.rawValue, "matched/high")
    }

    func testInventoryAndSnapshotRoundTrip() throws {
        let device = SimulatorDevice(udid: "FA4E0000-0000-4000-8000-000000000001", name: "iPhone 17",
                                     state: .unrecognized("Future"), availability: .available,
                                     runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
                                     deviceTypeIdentifier: nil, lastUsedAt: nil, reportedDataSizeBytes: 123)
        let runtime = SimulatorRuntime(identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2", name: "iOS 27.2",
                                       platform: "iOS", version: "27.2", buildVersion: "24C1",
                                       availability: .unavailable(reason: "r"), isInternal: false)
        let inv = SimulatorInventory(runtimes: [runtime], deviceTypes: [], devices: [device],
                                     issues: [InventoryIssue(code: .partialData, message: "m")], isPartial: true,
                                     source: "test", collectedAt: ts)
        try roundTrip(inv)

        let missingInt = Measured<Int>.missing(unit: "cores", source: "s", validity: .unsupported)
        let cpu = CPUConfiguration(logicalCores: .valid(10, unit: "cores", source: "s"), physicalCores: missingInt,
                                   performanceCores: missingInt, efficiencyCores: missingInt)
        let snapshot = ResourceSnapshot(
            memory: MemorySnapshot(
                physicalBytes: .valid(1, unit: "bytes", source: "s"),
                pressure: MemoryPressureReading(level: .missing(unit: "level", source: "s", validity: .permissionDenied)),
                swap: .valid(SwapUsage(totalBytes: 2, usedBytes: 1, availableBytes: 1, encrypted: true), unit: "bytes", source: "s"),
                vmCounters: .missing(unit: "pages", source: "s", validity: .unavailable),
                compressorOccupiedBytes: .missing(unit: "bytes", source: "s", validity: .unavailable),
                wiredBytes: .valid(3, unit: "bytes", source: "s", derivation: .derived)),
            cpu: cpu,
            volume: VolumeCapacity(pathLabel: "~", totalBytes: .valid(9, unit: "bytes", source: "s"),
                                   availableBytes: .missing(unit: "bytes", source: "s", validity: .unavailable),
                                   availableForImportantUsageBytes: .valid(4, unit: "bytes", source: "s")),
            notes: ["n"], collectedAt: ts)
        try roundTrip(snapshot)
        XCTAssertEqual(snapshot.memory.pressure.state, .unknown(rawLevel: nil))
    }

    func testTimestampsCarryWallAndMonotonicClocks() throws {
        let a = SystemClock().now()
        let b = SystemClock().now()
        XCTAssertGreaterThanOrEqual(b.monotonicNanoseconds, a.monotonicNanoseconds)
        try roundTrip(FixedClock(wallClockSeconds: 1_800_000_000, monotonicNanoseconds: 42).now())
    }

    func testEncodingIsDeterministic() throws {
        let e = DiagnosticError(code: .usage, message: "m", context: ["b": "2", "a": "1", "c": "3"])
        let one = try SRMJSON.encoder().encode(e)
        let two = try SRMJSON.encoder().encode(e)
        XCTAssertEqual(one, two)
        XCTAssertTrue(String(decoding: one, as: UTF8.self).contains("\"a\" : \"1\",\n    \"b\""))
    }
}
