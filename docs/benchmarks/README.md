# Benchmarks

Loadvian publishes only measurements it has actually taken, with their conditions and limits. Current evidence: [m5-c-overhead.md](m5-c-overhead.md) (v1.0.0 release candidate, 2026-12-10). Newer development measurements, not of a release build: [m20-performance.md](m20-performance.md) (2026-12-24).

## Summary (verified, single run per state)

| State | Background service | App | Combined |
|---|---|---|---|
| Service only | 5.4 MiB · 0.87 % of one core | — | 5.4 MiB |
| App window visible | 6.4 MiB · 0.94 % | 116.9 MiB · 2.19 % | ≈ 123 MiB · ≈ 3.1 % |
| Menu bar only | 6.3 MiB · 0.82–0.84 % | 67–120 MiB · 0.48–0.63 % | ≈ 74–126 MiB · ≈ 1.3–1.5 % |

Memory is physical footprint (`phys_footprint`, what Activity Monitor shows as Memory). CPU is the average percentage of **one** core over a 60-second window. No logical disk writes occurred during any window. Release artifact: `Loadvian-1.0.0.dmg`, 10,428,677 bytes; installed app about 28 MiB.

## Conditions

- MacBook Pro, Apple M4 (10 cores), 16 GiB, macOS 27.2.1, Xcode 27.2.
- Memory pressure WARN throughout; swap 3.0 of 4.0 GiB in use; browsers, editors and AI agents running (uncontrolled normal workload).
- Release build, default settings (2-second sampling interval), active management off, no workloads, no leases, no booted simulators.
- Sampler: `benchmarks/scripts/loadvian-rusage.swift` (`proc_pid_rusage`, read-only).

## What these numbers do not show

- They are single runs on one machine. No variance, no averages across Macs.
- They do not show RAM savings, faster builds, lower energy use or longer SSD life. Loadvian makes none of these claims.
- Energy impact and wake-ups were not measured (they need root tools).
- Behaviour under normal memory pressure and with many simulators was not measured.

## Reproducing

The method, sampling windows and commands are described in [m5-c-overhead.md](m5-c-overhead.md). Benchmark helper scripts live in [`benchmarks/`](../../benchmarks/README.md). Please include your hardware, macOS version and memory pressure when you share results.
