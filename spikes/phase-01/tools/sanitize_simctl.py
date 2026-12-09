#!/usr/bin/env python3
"""Sanitize a raw `simctl list -j` capture for use as a committed test fixture.

- every UDID is replaced by a deterministic fake UDID (order of first appearance)
- /Users/<name> is replaced by /Users/USER
- everything else (Apple device type/runtime names, states, sizes) is kept
Usage: sanitize_simctl.py RAW.json OUT.json
"""
import json, re, sys

UDID = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
USERS = re.compile(r"/Users/[^/\"]+")

raw = json.load(open(sys.argv[1], encoding="utf-8"))
mapping = {}
def fake(m):
    k = m.group(0).upper()
    if k not in mapping:
        mapping[k] = "FA4E0000-0000-4000-8000-%012d" % (len(mapping) + 1)
    return mapping[k]
def clean(v):
    if isinstance(v, str):
        return USERS.sub("/Users/USER", UDID.sub(fake, v))
    if isinstance(v, list):
        return [clean(x) for x in v]
    if isinstance(v, dict):
        return {clean(k): clean(x) for k, x in v.items()}
    return v
out = clean(raw)
# simctl escapes forward slashes; keep that shape so the parser is exercised on it
text = json.dumps(out, indent=2, ensure_ascii=False).replace("/", "\\/")
json.loads(text)
with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write(text + "\n")
print("udids_replaced=%d" % len(mapping))
