import Foundation
@testable import ResourceKit
import SRMCore
import XCTest

struct FakeProbe: HostProbe {
    var integers: [String: Result<Int64, ProbeFailure>] = [:]
    var strings: [String: Result<String, ProbeFailure>] = [:]
    var swap: Result<SwapUsage, ProbeFailure> = .failure(ProbeFailure(validity: .unavailable, detail: "unset"))
    var vm: Result<VMCounters, ProbeFailure> = .failure(ProbeFailure(validity: .unavailable, detail: "unset"))
    var volume: Result<(total: Int64?, available: Int64?, important: Int64?), ProbeFailure> =
        .failure(ProbeFailure(validity: .unavailable, detail: "unset"))

    func sysctlInteger(_ name: String) -> Result<Int64, ProbeFailure> {
        integers[name] ?? .failure(.errno(ENOENT, name))
    }
    func sysctlString(_ name: String) -> Result<String, ProbeFailure> {
        strings[name] ?? .failure(.errno(ENOENT, name))
    }
    func swapUsage() -> Result<SwapUsage, ProbeFailure> { swap }
    func vmCounters() -> Result<VMCounters, ProbeFailure> { vm }
    func volumeCapacity(path: String) -> Result<(total: Int64?, available: Int64?, important: Int64?), ProbeFailure> { volume }
}

/// Values recorded on the reference host (spikes/phase-01, S-05/S-07).
func referenceProbe(pressure: Int64 = 2) -> FakeProbe {
    var p = FakeProbe()
    p.integers = [
        "kern.memorystatus_vm_pressure_level": .success(pressure),
        "hw.memsize": .success(17_179_869_184),
        "hw.logicalcpu": .success(10), "hw.physicalcpu": .success(10),
        "hw.perflevel0.physicalcpu": .success(4), "hw.perflevel1.physicalcpu": .success(6),
    ]
    p.strings = ["hw.machine": .success("arm64"), "hw.model": .success("Mac16,1"),
                 "kern.osproductversion": .success("27.2.1"), "kern.osversion": .success("26B131")]
    p.swap = .success(SwapUsage(totalBytes: 17_179_869_184, usedBytes: 15_838_019_584, availableBytes: 1_341_849_600, encrypted: true))
    p.vm = .success(VMCounters(pageSizeBytes: 16_384, freePages: 7_149, activePages: 163_270, inactivePages: 159_849,
                               speculativePages: 1_059, wiredPages: 268_193, purgeablePages: 97, compressorPages: 409_640,
                               internalPages: 223_717, externalPages: 111_612, cumulativeSwapins: 259_448_575,
                               cumulativeSwapouts: 289_508_643, cumulativeCompressions: 12_714_420_555,
                               cumulativeDecompressions: 11_734_286_982, cumulativePageins: 1_660_438_060,
                               cumulativePageouts: 7_194_922))
    p.volume = .success((494_384_795_648, 83_013_517_312, 90_000_000_000))
    return p
}

final class HostCollectorTests: XCTestCase {
    func testReferenceHostSnapshot() {
        let c = HostCollector(probe: referenceProbe(), clock: FixedClock())
        let s = c.resourceSnapshot()
        XCTAssertEqual(s.memory.pressure.state, .warning)
        XCTAssertEqual(s.memory.pressure.level.value, 2)
        XCTAssertEqual(s.memory.physicalBytes.value, 17_179_869_184)
        XCTAssertEqual(s.memory.compressorOccupiedBytes.value, 409_640 * 16_384)
        XCTAssertEqual(s.memory.compressorOccupiedBytes.derivation, .derived)
        XCTAssertEqual(s.memory.wiredBytes.value, 268_193 * 16_384)
        XCTAssertEqual(s.memory.vmCounters.derivation, .raw)
        XCTAssertEqual(s.cpu.performanceCores.value, 4)
        XCTAssertEqual(s.cpu.efficiencyCores.value, 6)
        XCTAssertEqual(s.volume.pathLabel, "~")
        XCTAssertEqual(s.volume.availableBytes.value, 83_013_517_312)
        XCTAssertEqual(s.notes, HostCollector.snapshotNotes)
    }

    func testPressureMapping() {
        for (raw, expected) in [(Int64(1), MemoryPressureState.normal), (2, .warning), (4, .critical), (3, .unknown(rawLevel: 3)), (0, .unknown(rawLevel: 0))] {
            let s = HostCollector(probe: referenceProbe(pressure: raw), clock: FixedClock()).resourceSnapshot()
            XCTAssertEqual(s.memory.pressure.state, expected, "raw \(raw)")
        }
    }

    func testUnreadablePressureIsUnknownNeverNormalOrZero() {
        var p = referenceProbe()
        p.integers["kern.memorystatus_vm_pressure_level"] = .failure(.errno(EPERM, "kern.memorystatus_vm_pressure_level"))
        let s = HostCollector(probe: p, clock: FixedClock()).resourceSnapshot()
        XCTAssertEqual(s.memory.pressure.state, .unknown(rawLevel: nil))
        XCTAssertNil(s.memory.pressure.level.value)
        XCTAssertEqual(s.memory.pressure.level.validity, .permissionDenied)
    }

    func testMissingMeasurementsAreExplicit() {
        let s = HostCollector(probe: FakeProbe(), clock: FixedClock()).resourceSnapshot()
        XCTAssertNil(s.memory.swap.value)
        XCTAssertEqual(s.memory.swap.validity, .unavailable)
        XCTAssertNil(s.memory.vmCounters.value)
        XCTAssertNil(s.memory.compressorOccupiedBytes.value)
        XCTAssertNil(s.memory.physicalBytes.value)
        XCTAssertEqual(s.memory.physicalBytes.validity, .unsupported)
        XCTAssertNil(s.volume.totalBytes.value)
        XCTAssertNil(s.cpu.logicalCores.value)
    }

    func testNonPositiveValuesAreInvalidNotZero() {
        var p = referenceProbe()
        p.integers["hw.memsize"] = .success(0)
        p.integers["hw.logicalcpu"] = .success(-1)
        let c = HostCollector(probe: p, clock: FixedClock())
        XCTAssertEqual(c.resourceSnapshot().memory.physicalBytes.validity, .invalidOutput)
        XCTAssertEqual(c.hostEnvironment().cpu.logicalCores.validity, .invalidOutput)
    }

    func testOverflowIsReportedNotWrapped() {
        let m = HostCollector.pagesToBytes(UInt64.max, 16_384, source: "s")
        XCTAssertNil(m.value)
        XCTAssertEqual(m.validity, .invalidOutput)
    }

    func testHostEnvironment() {
        var p = referenceProbe()
        p.integers["sysctl.proc_translated"] = .success(0)
        let h = HostCollector(probe: p, clock: FixedClock()).hostEnvironment()
        XCTAssertEqual(h.architecture.value, "arm64")
        XCTAssertEqual(h.isAppleSilicon, true)
        XCTAssertEqual(h.modelIdentifier.value, "Mac16,1")
        XCTAssertEqual(h.osProductVersion.value, "27.2.1")
        XCTAssertEqual(h.osBuildVersion.value, "26B131")
        XCTAssertEqual(h.runningTranslated.value, false)
        // ENOENT for sysctl.proc_translated means native.
        let native = HostCollector(probe: referenceProbe(), clock: FixedClock()).hostEnvironment()
        XCTAssertEqual(native.runningTranslated.value, false)
    }

    func testErrnoClassification() {
        XCTAssertEqual(ProbeFailure.errno(EPERM, "x").validity, .permissionDenied)
        XCTAssertEqual(ProbeFailure.errno(EACCES, "x").validity, .permissionDenied)
        XCTAssertEqual(ProbeFailure.errno(ENOENT, "x").validity, .unsupported)
        XCTAssertEqual(ProbeFailure.errno(EIO, "x").validity, .unavailable)
    }
}

/// Read-only smoke test against the real host (sysctl / host_statistics64 / URL resource values only).
final class DarwinHostProbeTests: XCTestCase {
    func testLiveReadOnlyProbe() throws {
        let p = DarwinHostProbe()
        XCTAssertGreaterThan(try p.sysctlInteger("hw.memsize").get(), 0)
        XCTAssertFalse(try p.sysctlString("hw.model").get().isEmpty)
        XCTAssertGreaterThan(try p.vmCounters().get().pageSizeBytes, 0)
        let level = try p.sysctlInteger("kern.memorystatus_vm_pressure_level").get()
        XCTAssertTrue([1, 2, 4].contains(level), "unexpected pressure level \(level)")
        _ = try p.swapUsage().get()
        guard case .failure(let f) = p.sysctlInteger("srm.definitely.not.a.sysctl") else { return XCTFail("expected failure") }
        XCTAssertEqual(f.validity, .unsupported)
        let snapshot = HostCollector().resourceSnapshot()
        XCTAssertTrue(snapshot.memory.pressure.state.isKnown)
    }
}
