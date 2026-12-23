#!/bin/sh
# Installs the pre-push hook from an accepted commit. Run by the Product Owner, once per clone:
#   scripts/guardrails/install.sh <full accepted SHA>
# The same command records a later acceptance.
set -eu
cd "$(git rev-parse --show-toplevel)"
sha=${1:-}
[ ${#sha} -eq 40 ] && [ "$(git rev-parse --verify "$sha^{commit}")" = "$sha" ] || { echo "usage: $0 <full accepted SHA>" >&2; exit 64; }
hook=$(git rev-parse --path-format=absolute --git-path hooks)/pre-push
git cat-file -e "$sha:scripts/guardrails/pre_push.py"
if [ -e "$hook" ] && ! grep -q 'Loadvian pre-push hook' "$hook"; then
  echo "another pre-push hook exists; it is not replaced: $hook" >&2; exit 1
fi
mkdir -p "$(dirname "$hook")"
git cat-file blob "$sha:scripts/guardrails/pre-push" > "$hook.new"
chmod 755 "$hook.new"
mv -f "$hook.new" "$hook"
git config --local loadvian.acceptedCommit "$sha"
echo "pre-push guard installed; accepted commit: $sha"
