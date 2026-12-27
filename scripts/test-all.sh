#!/bin/sh
# Runs every test target, and the whole task's-app invariant matrix when the code it guards
# changed (docs/REVIEW_FIXES_VERIFIED_9.md R3). The default `swift test` runs only a
# representative subset of the matrix; run this before committing a change to the session.
#
#   scripts/test-all.sh            # all targets; the whole matrix if the session code changed
#   scripts/test-all.sh --full     # all targets and the whole matrix
#   BASE=<ref> scripts/test-all.sh # compare with <ref> instead of main
set -eu

root=$(git rev-parse --show-toplevel)
cd "$root"
base=${BASE:-main}

# The code the matrix guards: who acts in which app, when, and with what input.
guarded='Sources/FastyCore/Orchestrator/Session.swift
Sources/FastyCore/Orchestrator/Leases.swift
Sources/FastyCore/Observation/ObservationBuilder.swift
Sources/FastyMac/Input/Actuator.swift
Sources/FastyMac/Input/InputArbiter.swift
Tests/FastyCoreTests/TaskAppInvariantMatrixTests.swift'

full=0
[ "${1:-}" = "--full" ] && full=1
if [ $full -eq 0 ]; then
    changed=$( { git diff --name-only "$(git merge-base HEAD "$base")" -- ; git diff --name-only HEAD -- ; } | sort -u)
    for f in $guarded; do
        if printf '%s\n' "$changed" | grep -qx "$f"; then full=1; echo "changed: $f"; fi
    done
fi

swift build --build-tests
# One target at a time: run together, the timing tests (half-second budgets) starve each other.
for target in FastyCoreTests FastyOpenAITests FastyUITests FastyEarTests; do
    swift test --skip-build --filter "$target"
done
if [ $full -eq 1 ]; then
    echo "running the whole invariant matrix"
    FASTY_FULL_MATRIX=1 swift test --skip-build --filter "TaskAppInvariantMatrixTests/whole"
fi
