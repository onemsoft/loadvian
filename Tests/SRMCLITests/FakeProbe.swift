import Foundation
import ResourceKit
import SRMCore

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

