#!/usr/bin/env python3
"""Summarize benchmark CSVs produced by sample_host.sh and sim_footprint.sh.

- Values "NA" or empty are missing: excluded from statistics and counted, never treated as 0.
- Cumulative counters (*_total) are converted to per-second rates using the monotonic column
  `mono_s`; a counter decrease (reset) or missing neighbour yields a missing rate.
- Reports median, p90, peak, sample count, missing count, and sampling-interval quality.

Usage: summarize.py host.csv [sim.csv ...]
Python 3.9+, standard library only.
"""
import csv
import statistics
import sys

RATE_COLUMNS = ("swapins_total", "swapouts_total", "pageins_total", "pageouts_total")
SKIP = {"ts_utc", "mono_s", "status", "failed", "pressure", "udid", "attribution", "confidence", "root_pid"}


def num(v):
    if v is None or v == "" or v == "NA":
        return None
    try:
        return float(v)
    except ValueError:
        return None


def pct(values, p):
    v = sorted(values)
    k = (len(v) - 1) * p
    f = int(k)
    c = min(f + 1, len(v) - 1)
    return v[f] + (v[c] - v[f]) * (k - f)


def rates(rows, col):
    out, bad = [], 0
    for prev, cur in zip(rows, rows[1:]):
        a, b = num(prev.get(col)), num(cur.get(col))
        ta, tb = num(prev.get("mono_s")), num(cur.get("mono_s"))
        if None in (a, b, ta, tb) or tb <= ta or b < a:
            bad += 1
            continue
        out.append((b - a) / (tb - ta))
    return out, bad


def describe(name, values, missing, unit=""):
    if not values:
        return f"{name}: no valid samples (missing={missing})"
    return (f"{name}: median={statistics.median(values):.2f}{unit} p90={pct(values, .9):.2f}{unit} "
            f"peak={max(values):.2f}{unit} n={len(values)} missing={missing}")


def summarize(path):
    with open(path, newline="") as fh:
        rows = list(csv.DictReader(fh))
    lines = [f"# {path}: {len(rows)} rows"]
    if not rows:
        return lines
    cols = rows[0].keys()
    if "status" in cols:
        partial = sum(1 for r in rows if r.get("status") != "ok")
        lines.append(f"rows_with_failed_measurements={partial}")
    if "pressure" in cols:
        dist = {}
        for r in rows:
            dist[r.get("pressure", "NA")] = dist.get(r.get("pressure", "NA"), 0) + 1
        lines.append("pressure_distribution=" + ",".join(f"{k}:{v}" for k, v in sorted(dist.items())))
    if "confidence" in cols:
        dist = {}
        for r in rows:
            dist[r.get("confidence", "NA")] = dist.get(r.get("confidence", "NA"), 0) + 1
        lines.append("attribution_confidence=" + ",".join(f"{k}:{v}" for k, v in sorted(dist.items())))
    if "mono_s" in cols:
        ts = [num(r["mono_s"]) for r in rows]
        gaps = [b - a for a, b in zip(ts, ts[1:]) if a is not None and b is not None]
        if gaps:
            lines.append(describe("actual_sample_interval", gaps, len(rows) - 1 - len(gaps), "s"))
    for col in cols:
        if col in SKIP:
            continue
        if col in RATE_COLUMNS:
            vals, bad = rates(rows, col)
            lines.append(describe(col.replace("_total", "_per_s"), vals, bad))
            continue
        vals = [num(r.get(col)) for r in rows]
        present = [v for v in vals if v is not None]
        if present or any(r.get(col) == "NA" for r in rows):
            lines.append(describe(col, present, len(vals) - len(present)))
    return lines


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    for p in sys.argv[1:]:
        print("\n".join(summarize(p)))
