#!/bin/sh
# Fails when a tracked (or, with --staged, a staged) file contains something that looks like a
# secret: OpenAI keys (sk-..., sk-proj-...), bearer tokens, private key blocks and a few common
# cloud tokens. Plan 17: keys never belong in the repository, traces or logs.
#
#   scripts/check-secrets.sh            scan every tracked file (CI)
#   scripts/check-secrets.sh --staged   scan what is about to be committed (pre-commit hook)
#
# A line that must contain such a string on purpose (a test fixture, say) can carry the marker
# "secret-scan: allow". Keep that rare and explain why next to it.
set -eu

cd "$(git rev-parse --show-toplevel)"

mode=""
if [ "${1:-}" = "--staged" ]; then
    mode="--cached"
fi

pattern='sk-(proj-|svcacct-|admin-)?[A-Za-z0-9_-]{20,}'
pattern="$pattern"'|[Bb]earer[[:space:]]+[A-Za-z0-9._~+/-]{20,}=*'
pattern="$pattern"'|-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY( BLOCK)?-----'
pattern="$pattern"'|AKIA[0-9A-Z]{16}'
pattern="$pattern"'|gh[pousr]_[A-Za-z0-9]{36,}'
pattern="$pattern"'|github_pat_[A-Za-z0-9_]{20,}'
pattern="$pattern"'|AIza[A-Za-z0-9_-]{35}'
pattern="$pattern"'|xox[abprs]-[A-Za-z0-9-]{10,}'

# -I skips binary files. The scanner itself is excluded: its patterns would match themselves.
# shellcheck disable=SC2086
hits=$(git grep $mode -n -I -E "$pattern" -- . ':(exclude)scripts/check-secrets.sh' | grep -v 'secret-scan: allow' || true)

if [ -n "$hits" ]; then
    echo "check-secrets: possible secrets found (values hidden):" >&2
    # Print file and line only, never the matched value.
    echo "$hits" | cut -d: -f1,2 | sed 's/^/  /' >&2
    echo "Remove them (and rotate any real key). See SECURITY.md." >&2
    exit 1
fi
echo "check-secrets: no secrets found"
