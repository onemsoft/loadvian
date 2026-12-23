#!/usr/bin/env python3
"""Screenshots of the real app windows with synthetic data (development builds only, M13).

Usage: scripts/showcase.py <output folder> <shot file> [app binary]
Each line of the shot file is `<name> key=value ...`; the keys are read by `ShowcaseDriver` (Sources/SRMApp/Showcase.swift).
The app runs without loops, daemon, subprocesses or scans of this Mac, on its own preferences domain (unbundled binary).
"""
import os, subprocess, sys, tempfile

out, shots = sys.argv[1], [l.split() for l in open(sys.argv[2]) if l.strip() and not l.startswith("#")]
app = sys.argv[3] if len(sys.argv) > 3 else ".build/debug/SRMApp"
os.makedirs(out, exist_ok=True)
with tempfile.TemporaryDirectory(prefix="loadvian-showcase-") as folder:
    folder = os.path.realpath(folder)
    p = subprocess.Popen([app], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1,
                         env={**os.environ, "LOADVIAN_SHOWCASE": folder})
    try:
        for name, *keys in shots:
            p.stdin.write(" ".join(keys) + "\n")
            line = ""
            while not line.startswith("window "):
                line = p.stdout.readline()
                if not line:
                    sys.exit(f"the app ended before {name}")
            file = os.path.join(out, name + ".png")
            subprocess.run(["/usr/sbin/screencapture", "-x", "-o", "-l", line.split()[1], file], check=True)
            print(file)
    finally:
        p.stdin.close()
        try:
            p.wait(timeout=10)
        except subprocess.TimeoutExpired:
            p.terminate()
