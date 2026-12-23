"""Loadvian pre-push guard (docs/engineering-standard.md).

Called by the installed hook:  pre_push.py <repo root> <accepted SHA>   (git's ref lines on stdin)

This repository is public: a push publishes. A push passes only if
  - every pushed ref is the commit the Product Owner accepted (git config loadvian.acceptedCommit) or its ancestor;
  - no remote ref is deleted, moved backwards or rewritten;
  - no commit that would be published (not only the last one) holds a secret, signing material, private notes, a
    production database or a build product.
What the remote already has is taken only from the object names git just read from it (stdin). Remote-tracking refs can
be stale or edited, so they exclude nothing: a push that creates a ref scans its whole history (M9-R1, D-226).
Files over 1 MB and home folder paths are listed, not blocked. Matched values are never printed.
Exit: 0 passed, 1 blocked or could not be checked (fail closed).
"""

import os
import re
import subprocess
import sys

ZERO = re.compile(r"^0+$")
LARGE = 1024 * 1024
FORBIDDEN = [
    (re.compile(r"(^|/)\.env(\.(?!example$)[^/]+)?$"), "environment file"),
    (re.compile(r"\.(p8|p12|pem|key|cer|mobileprovision|provisionprofile|keychain(-db)?)$"), "key, certificate or profile"),
    (re.compile(r"^private/|(^|/)secrets/"), "private folder"),
    (re.compile(r"^(?!Tests/.*/Fixtures/).*\.(sqlite3?|db)(-wal|-shm)?$"), "database outside test fixtures"),
    (re.compile(r"^(build|\.build)/|(^|/)DerivedData/|\.(xcresult|xcarchive|app)/|\.(dmg|ipa|pkg)$"), "build product"),
]
CONTENT = [
    (re.compile(r"-----BEGIN ([A-Z]+ )?PRIVATE KEY-----"), "private key"),
    (re.compile(r"\b(AKIA|ASIA)[0-9A-Z]{16}\b"), "AWS access key"),
    (re.compile(r"\bgh[pousr]_[A-Za-z0-9]{36}|\bgithub_pat_[A-Za-z0-9_]{40,}"), "GitHub token"),
    (re.compile(r"\bsk-[A-Za-z0-9_-]{32,}"), "API key"),
    (re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}"), "Slack token"),
    (re.compile(r"\b[a-z]{4}-[a-z]{4}-[a-z]{4}-[a-z]{4}\b(?=.*(notary|password|apple))", re.I), "Apple app-specific password"),
]
HOME = re.compile(r"/Users/(?!(someone|x|me|you|user|name|example|test|Shared)\b)[A-Za-z0-9._-]+/")


# Replacement objects and grafts would show another history than the one that is sent.
ENV = {**os.environ, "GIT_NO_REPLACE_OBJECTS": "1", "GIT_GRAFT_FILE": os.devnull}


def git(root, *args, stdin=None):
    return subprocess.run(["git", "-C", root, *args], check=True, capture_output=True, input=stdin, env=ENV).stdout


def succeeds(root, *args):
    return subprocess.run(["git", "-C", root, *args], capture_output=True, env=ENV).returncode == 0


def new_files(root, commits):
    """(commit, path, blob) of files added or changed by each commit, merges included."""
    for commit in commits:
        raw = git(root, "diff-tree", "-r", "-m", "--root", "--no-commit-id", "--no-renames", "--diff-filter=d", "-z", commit)
        parts = raw.decode("utf-8", "surrogateescape").split("\0")
        for meta, path in zip(parts[0::2], parts[1::2]):
            _, mode, _, blob = meta.split()[:4]
            if mode != "160000":
                yield commit, path, blob


def read_blobs(root, shas):
    out = git(root, "cat-file", "--batch", stdin=("\n".join(shas) + "\n").encode()) if shas else b""
    blobs, offset = {}, 0
    for sha in shas:
        end = out.index(b"\n", offset)
        header = out[offset:end].split(b" ")
        if len(header) != 3 or header[1] != b"blob":
            raise ValueError("unexpected object")
        size = int(header[2])
        blobs[sha] = out[end + 1:end + 1 + size]
        offset = end + size + 2
    return blobs


def scan(root, commits):
    first = {}
    for commit, path, blob in new_files(root, commits):
        first.setdefault((path, blob), commit)
    blobs = read_blobs(root, sorted({blob for _, blob in first}))
    problems, notes, home = [], [], set()
    for (path, blob), commit in sorted(first.items()):
        label, data = f"{commit[:7]}:{path}", blobs[blob]
        problems += [f"{label}: {kind}" for pattern, kind in FORBIDDEN if pattern.search(path)]
        if len(data) > LARGE:
            notes.append(f"{label}: {len(data) // 1024} KB")
        # Binary files are searched too: a key inside one is still published.
        text = data.decode("utf-8", "replace")
        for number, line in enumerate(text.split("\n"), 1):
            problems += [f"{label}:{number}: {kind}" for pattern, kind in CONTENT if pattern.search(line)]
        if HOME.search(text):
            home.add(path)
    if home:
        notes.append("home folder paths in: " + ", ".join(sorted(home)))
    notes.insert(0, f"{len(commits)} new commits, {len(first)} file versions checked")
    return problems, notes


def check(root, accepted, lines):
    problems, tips, sent = [], [], []
    if git(root, "rev-parse", "--is-shallow-repository").strip() != b"false":
        raise ValueError("a shallow clone hides commits")
    accepted = git(root, "rev-parse", "--verify", f"{accepted}^{{commit}}").decode().strip()
    for line in lines:
        _, local, remote_ref, old = line.split()
        if ZERO.match(local):
            problems.append(f"{remote_ref}: a remote ref must not be deleted")
            continue
        commit = git(root, "rev-parse", "--verify", f"{local}^{{commit}}").decode().strip()
        if ZERO.match(old):
            pass  # a new ref: nothing is known to be there already
        elif not succeeds(root, "cat-file", "-e", old):
            problems.append(f"{remote_ref}: the remote has commits that are not here; fetch and review them first")
        elif remote_ref.startswith("refs/tags/") or not succeeds(root, "merge-base", "--is-ancestor", old, commit):
            problems.append(f"{remote_ref}: remote history must not be rewritten")
        else:
            sent.append(old)
        if not succeeds(root, "merge-base", "--is-ancestor", commit, accepted):
            problems.append(f"{remote_ref}: {commit[:7]} is not part of the accepted commit {accepted[:7]}")
        tips.append(local)
        tips.append(commit)
    if not tips:
        return problems, []
    commits = git(root, "rev-list", *tips, "--not", *sent).decode().split()
    found, notes = scan(root, commits)
    return problems + found, notes


def main():
    root, accepted = sys.argv[1:3]
    try:
        problems, notes = check(root, accepted, [line for line in sys.stdin.read().splitlines() if line.strip()])
    except Exception as error:  # noqa: BLE001 - details may hold a secret; an unchecked push does not pass
        print(f"pre-push guard could not finish ({type(error).__name__}); push stopped", file=sys.stderr)
        return 1
    for note in notes:
        print(f"note: {note}", file=sys.stderr)
    if problems:
        print("PUSH BLOCKED:", file=sys.stderr)
        for problem in dict.fromkeys(problems):
            print(f"  - {problem}", file=sys.stderr)
        print("Only the Product Owner records an acceptance: git config loadvian.acceptedCommit <full SHA>", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
