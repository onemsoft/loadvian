#!/bin/sh
# Self-test of the pre-push guard with real pushes between temporary repositories. Touches nothing else.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
git init -q --bare "$tmp/remote"; git init -q -b main "$tmp/work"; cd "$tmp/work"; git remote add origin "$tmp/remote"
mkdir -p scripts/guardrails; cp "$here/pre_push.py" "$here/pre-push" "$here/install.sh" scripts/guardrails/
commit() { git add -A -f; git commit -q -m "$1"; git rev-parse HEAD; }
accept() { sh scripts/guardrails/install.sh "$1" > /dev/null; }
n=0
expect() { # expect pass|block <text> <git push args...>
  want=$1; text=$2; shift 2; n=$((n + 1))
  if git push -q "$@" > "$tmp/out" 2>&1; then got=pass; else got=block; fi
  if [ $got != "$want" ] || ! grep -q -- "$text" "$tmp/out"; then echo "FAIL $n: wanted $want '$text'"; cat "$tmp/out"; exit 1; fi
}
base=$(commit base); accept "$base"
expect pass "1 new commits" origin main
echo a > a; next=$(commit next)
expect block "not part of the accepted commit" origin main
accept "$next"; expect pass "" origin main
expect block "must not be deleted" origin :main
git checkout -q --detach "$base"; expect block "must not be rewritten" -f origin HEAD:main; git checkout -q main
# A secret stays blocked when a later commit removes it, and its value is not printed.
token="ghp_$(printf 'a%.0s' $(seq 36))"
echo "$token" > s; commit s > /dev/null; git rm -q s; accept "$(commit removed)"
expect block "GitHub token" origin main
grep -q "$token" "$tmp/out" && { echo "FAIL: value printed"; exit 1; }
git reset -q --hard "$next"
for f in private/n.md build/x.dmg k.p8 .env authority.sqlite3; do
  mkdir -p "$(dirname "$f")"; echo x > "$f"; accept "$(commit "$f")"
  expect block ":$f:" origin main; git reset -q --hard "$next"
done
mkdir -p Tests/S/Fixtures; echo x > Tests/S/Fixtures/a.sqlite3; echo x > .env.example; fixture=$(commit fixture); accept "$fixture"
expect pass "" origin main
# A stale or invented tracking ref hides nothing: the remote never had this commit (M-02).
git checkout -q -b leak; echo "$token" > s; leaked=$(commit leak); git rm -q s; accept "$(commit cleaned)"
git update-ref refs/remotes/origin/ghost "$leaked"
expect block "GitHub token" origin leak:new
git update-ref -d refs/remotes/origin/ghost
expect block "GitHub token" origin leak:new
# The same with the tracking ref of an existing branch that is ahead of the real one.
git update-ref refs/remotes/origin/main "$leaked"
expect block "GitHub token" origin leak:new
expect block "GitHub token" origin leak:main
git update-ref refs/remotes/origin/main "$fixture"; git checkout -q main; accept "$fixture"
# A new ref on clean history passes after a scan of all of it; what the remote reports is not scanned again.
expect pass "3 new commits" origin main:refs/heads/copy
git clone -q --depth 1 "file://$tmp/work" "$tmp/shallow"
(cd "$tmp/shallow" && ! printf 'refs/heads/main %s refs/heads/x %040d\n' "$fixture" 0 \
  | /usr/bin/python3 -I "$here/pre_push.py" . "$fixture" 2> "$tmp/out") || { echo "FAIL: shallow clone"; exit 1; }
# A guard relaxed in the working tree or in an unaccepted commit is not used.
echo 'import sys; sys.exit(0)' > scripts/guardrails/pre_push.py; commit relaxed > /dev/null
expect block "not part of the accepted commit" origin main
git config --unset loadvian.acceptedCommit; expect block "no accepted commit" origin main
echo "guard self-test passed ($n pushes)"
