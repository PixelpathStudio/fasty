#!/bin/bash
# Tests from real use (docs/THIRD_RUN_PLAN.md section 4): your own conversation episodes, taken
# from Fasty's session traces, given back burst by burst with their original timing to a real
# Fasty session on the real desktop, and judged on the result.
#
#   scripts/real-set.sh extract                 # cases from the session traces (free, local)
#   scripts/real-set.sh list                    # ids, kinds, shapes, what each cannot cover; never the words
#   scripts/real-set.sh show ID                 # one case with its words
#   scripts/real-set.sh part ID --bursts 5-8 # some of a case's bursts as a case of their own
#   scripts/real-set.sh set ID --kind whiteboard --done-test "…" [--unattended yes]
#   scripts/real-set.sh run [--ids ID,ID] [--unattended] [--max-dollars 6] [--whiteboard-url URL]
#   scripts/real-set.sh run --made              # the made cases: a follow-up, a correction, two tasks, a
#                                               # status question, on the run's own pages; not real use
#   scripts/real-set.sh run --dry-run           # check this Mac and list what would run; starts nothing
#
# `run` controls the pointer and the keyboard and calls the model, so it starts only when:
#   - no key or pointer input for 120 s, the screen on and unlocked, no system prompt on screen
#   - no swift build or test running, and Fasty.app not running (it never quits Fasty)
#   - the signed release fasty-bench is built and not older than the sources
#     (scripts/build-app.sh release; the debug one is signed ad hoc and hangs on a Keychain prompt)
#   - Accessibility and Screen Recording for the terminal app that runs this
#   - OPENAI_API_KEY, or the key Fasty saved in the Keychain. The key is never printed.
#
# What a run does, all of it visible: it starts a browser of its own (a second process of a
# Chromium-family browser, with a new empty profile in the temporary folder, where nobody is
# signed in) and opens every page the case asks for there, never among yours; in your own
# browser it acts in no window. With you there that browser is left open for you to look at;
# with --unattended, and after a made case, the process is ended. It closes no window. A
# document case needs your account, so it does not run with --unattended.
# The session has your own settings (read, never written) and a copy of Fasty's memory. With
# them Fasty asks nobody, so the run's hands keep from the Mac every step that sends, posts,
# pays, deletes, uploads, closes or confirms, whatever the model does; one that reaches others
# or deletes fails the case. A case passes only when its result was judged and found right.
# The made cases use words and pages written for them. They need no account and can run with
# nobody there; the one with two tasks also starts FastyFixture and ends that process after
# the run. They are counted apart and are no tests from real use.
# Spending is checked after every model call and the run stops at --max-dollars (default 6). With --unattended only cases you marked `--unattended yes` run. Cases and the
# runs' traces stay under ~/Library/Application Support/Fasty/RealSet; the result file under
# bench/results holds no speech. It stops only what it started.
set -u

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1
bench="$root/build/fasty-bench"
idle_needed=120

sub="${1:-}"
case "$sub" in
    extract|list|show|part|set|run) shift ;;
    *) echo "usage: scripts/real-set.sh extract|list|show|set|run … (see the top of this file)" >&2; exit 2 ;;
esac

if [ ! -x "$bench" ]; then
    echo "STOP  not built: build/fasty-bench (run: scripts/build-app.sh release)"
    exit 1
fi

# Everything but `run` only reads and writes files of yours on this Mac.
if [ "$sub" != "run" ]; then
    exec "$bench" real-set "$sub" "$@"
fi

dry=0
args=()
for a in "$@"; do
    if [ "$a" = "--dry-run" ]; then dry=1; else args+=("$a"); fi
done

ok=1
pass() { echo "ok    $1"; }
stop() { echo "STOP  $1"; ok=0; }

if pgrep -f 'swift-(build|test)|swift (build|test)|swiftpm-testing-helper|xctest' >/dev/null 2>&1; then stop "a swift build or test is running"
else pass "no swift build or test is running"; fi

newer=$(find Sources Package.swift -newer "$bench" -type f 2>/dev/null | head -1)
if [ -n "$newer" ]; then stop "the build is older than the sources ($newer): run scripts/build-app.sh release"
else pass "fasty-bench is built from the sources as they are"; fi

# The key is only looked for here, never read out: the Keychain item's attributes, not its data.
if [ -n "${OPENAI_API_KEY:-}" ]; then pass "an API key is in the environment"
elif security find-generic-password -s dev.fasty.Fasty -a openai-api-key >/dev/null 2>&1; then pass "an API key is in the Keychain"
else stop "no API key: set OPENAI_API_KEY or save one in Fasty's onboarding"; fi

# Idle time, the screen, system prompts, Fasty.app, this terminal's permissions: asked of the
# bench itself, which checks them again when the run starts.
"$bench" real-set run --preflight --no-key || ok=0

case " ${args[*]-} " in *" --made "*)
    if [ -x "$root/build/FastyFixture.app/Contents/MacOS/FastyFixture" ]; then pass "FastyFixture is built"
    else stop "not built: build/FastyFixture.app (run: scripts/build-app.sh release)"; fi ;;
esac

if [ $dry -eq 1 ]; then
    echo
    echo "The cases (the run takes the ones named with --ids, or all; with --unattended only those marked so):"
    "$bench" real-set list
    echo
    if [ $ok -eq 1 ]; then echo "Dry run: this Mac is ready."; exit 0; fi
    echo "Dry run: this Mac is not ready (see STOP above; it must be left alone for ${idle_needed} s)."
    exit 1
fi
if [ $ok -eq 0 ]; then
    echo "Not started."
    exit 1
fi

bench_pid=""
cleanup() {
    trap - INT TERM EXIT
    # The run itself lets go of every key, closes its trace and ends its own browser.
    if [ -n "$bench_pid" ] && kill -0 "$bench_pid" 2>/dev/null; then
        kill -INT "$bench_pid" 2>/dev/null
        for _ in $(seq 1 20); do kill -0 "$bench_pid" 2>/dev/null || break; sleep 0.5; done
        kill -0 "$bench_pid" 2>/dev/null && kill -KILL "$bench_pid" 2>/dev/null
    fi
    wait 2>/dev/null
}
interrupted() { echo; echo "Interrupted: stopping the run."; cleanup; exit 130; }
trap interrupted INT TERM
trap cleanup EXIT

echo
echo "Starting the real-set run: hands off the Mac until it ends. Ctrl-C stops it."
"$bench" real-set run ${args[@]+"${args[@]}"} &
bench_pid=$!
wait "$bench_pid"
code=$?
bench_pid=""
echo
if [ $code -eq 0 ]; then echo "REAL SET: every case that ran passed. Made cases are counted apart above."; exit 0; fi
echo "REAL SET: not clean (exit $code). See the lines above; the result file is under bench/results."
exit 1
