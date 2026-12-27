#!/bin/bash
# The real run (docs/SECOND_RUN_PLAN.md 3.G, decision D9): one short Fasty session on the real
# desktop, with typed requests, and the health report of its trace.
#
#   scripts/real-run.sh            # run it (about three minutes; Ctrl-C stops it)
#   scripts/real-run.sh --dry-run  # check this Mac and print what would happen; starts nothing
#
# It controls the pointer and the keyboard, so it starts only when nobody is using the Mac:
#   - no key or pointer input for 120 s, the screen on and unlocked
#   - no system prompt (a password or permission dialog) on screen
#   - no swift build or test running, and Fasty.app not running (it never quits Fasty)
#   - a built fasty-bench and FastyFixture that are not older than the sources
#   - Accessibility and Screen Recording for the terminal app that runs this
#   - OPENAI_API_KEY, or the key Fasty saved in the Keychain. The key is never printed.
#
# What it does, all of it visible: opens Calculator; opens four pages served from this Mac
# (127.0.0.1) in the default browser and reads three of them in tabs; clicks and types in
# FastyFixture. Nothing is sent, paid, deleted, signed in to or downloaded, and no document of
# yours is touched. The tabs it read stay open in the browser: Fasty closes nothing there.
# It stops only what it started (FastyFixture, the page server, the run), each by its pid.
# Cost: about 30 to 45 calls of the hands' model and 3 to 6 of the planner's, under one dollar;
# the last line of the run gives the real figures.
set -u

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1
# The signed release tools (scripts/build-app.sh release). The debug ones are signed ad hoc, a new
# identity at every build, so the Keychain asks about the key each time and the run hangs on that prompt.
bench="$root/build/fasty-bench"
fixture="$root/build/FastyFixture.app/Contents/MacOS/FastyFixture"
idle_needed=120
limit=200 # seconds; the requests' own limits add up to 180

dry=0
case "${1:-}" in
    "") ;;
    --dry-run) dry=1 ;;
    *) echo "usage: scripts/real-run.sh [--dry-run]" >&2; exit 2 ;;
esac

ok=1
pass() { echo "ok    $1"; }
stop() { echo "STOP  $1"; ok=0; }

idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }')
if [ "${idle:-0}" -ge "$idle_needed" ]; then pass "nobody has used the Mac for ${idle} s"
else stop "the Mac was used ${idle:-0} s ago: it must be left alone for ${idle_needed} s"; fi

if pgrep -f 'swift-(build|test)|swift (build|test)|swiftpm-testing-helper|xctest' >/dev/null 2>&1; then stop "a swift build or test is running"
else pass "no swift build or test is running"; fi

built=1
for exe in "$bench" "$fixture"; do
    if [ ! -x "$exe" ]; then stop "not built: ${exe#"$root"/} (run: scripts/build-app.sh release)"; built=0; fi
done
if [ $built -eq 1 ]; then
    newer=$(find Sources Package.swift -newer "$bench" -type f 2>/dev/null | head -1)
    if [ -n "$newer" ]; then stop "the build is older than the sources ($newer): run scripts/build-app.sh release"; built=0
    else pass "fasty-bench and FastyFixture are built from the sources as they are"; fi
fi

# The key is only looked for here, never read out: the Keychain item's attributes, not its data.
if [ -n "${OPENAI_API_KEY:-}" ]; then pass "an API key is in the environment"
elif security find-generic-password -s dev.fasty.Fasty -a openai-api-key >/dev/null 2>&1; then pass "an API key is in the Keychain"
else stop "no API key: set OPENAI_API_KEY or save one in Fasty's onboarding"; fi

# The screen, system prompts, Fasty.app, this terminal's permissions: asked of the bench itself.
if [ $built -eq 1 ]; then
    "$bench" real-run --preflight --no-key || ok=0
else
    if pgrep -x Fasty >/dev/null 2>&1; then stop "Fasty.app is running: the real run never quits it, so it does not start"
    else pass "Fasty.app is not running"; fi
    echo "      (the screen, system prompts and permissions are checked once fasty-bench is built)"
fi

if [ $dry -eq 1 ]; then
    echo
    echo "The run would start FastyFixture and a page server on 127.0.0.1 (four pages made for it),"
    echo "then make these requests one after another, and stop within ${limit} s:"
    echo
    if [ $built -eq 1 ]; then "$bench" real-run --list; else echo "  (build first to list them)"; fi
    echo
    echo "Then: fasty-bench health on its trace (bench/results/real-run-*.jsonl)."
    if [ $ok -eq 1 ]; then echo "Dry run: this Mac is ready."; exit 0; fi
    echo "Dry run: this Mac is not ready (see STOP above)."
    exit 1
fi
if [ $ok -eq 0 ]; then
    echo "Not started."
    exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/fasty-real-run.XXXXXX")
out="$work/run.out"
server_pid=""; fixture_pid=""; bench_pid=""; watch_pid=""; tail_pid=""

cleanup() {
    trap - INT TERM EXIT
    # The run first, so it lets go of every key and closes its trace.
    if [ -n "$bench_pid" ] && kill -0 "$bench_pid" 2>/dev/null; then
        kill -INT "$bench_pid" 2>/dev/null
        for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$bench_pid" 2>/dev/null || break; sleep 0.5; done
        kill -0 "$bench_pid" 2>/dev/null && kill -KILL "$bench_pid" 2>/dev/null
    fi
    for p in "$watch_pid" "$tail_pid" "$fixture_pid" "$server_pid"; do
        [ -n "$p" ] && kill "$p" 2>/dev/null
    done
    wait 2>/dev/null
    rm -rf "$work"
}
interrupted() { echo; echo "Interrupted: stopping what this script started."; cleanup; exit 130; }
trap interrupted INT TERM
trap cleanup EXIT

# Four pages made for this run, served from this Mac only.
mkdir "$work/pages"
page() { # file, title, body
    printf '<!doctype html><html><head><meta charset="utf-8"><title>%s</title></head><body style="font: 17px/1.5 sans-serif; max-width: 40em; margin: 2em auto">%s</body></html>\n' "$2" "$3" > "$work/pages/$1"
}
page index.html "Harbour Notes" '<h1>Harbour Notes</h1><p>Three short articles about a small harbour town.</p><ul><li><a href="tides.html">How the tide table is made</a></li><li><a href="lighthouse.html">The lighthouse and its keeper</a></li><li><a href="ferry.html">The ferry timetable in winter</a></li></ul>'
page tides.html "How the tide table is made" '<h1>How the tide table is made</h1><p>The harbour office measures the water level every ten minutes with a gauge fixed to the east pier. A year of readings is fitted to the movements of the moon and the sun, and the table for the next year is printed each November.</p><p>The table is exact to about a quarter of an hour in calm weather. A strong wind from the north-west can hold the water back and make high tide forty minutes late.</p>'
page lighthouse.html "The lighthouse and its keeper" '<h1>The lighthouse and its keeper</h1><p>The lighthouse on the north head was lit for the first time in 1871 and stands 31 metres high. Its lamp turns once every twelve seconds and can be seen from nineteen sea miles away.</p><p>The last keeper left in 1988, when the lamp was made automatic. The keeper’s house is now a small museum, open on weekend afternoons from April to October.</p>'
page ferry.html "The ferry timetable in winter" '<h1>The ferry timetable in winter</h1><p>From November to March the ferry to the island sails four times a day, not nine. The first boat leaves the town at 7:10 and the last one comes back at 18:40.</p><p>In a gale of force eight or more the ferry does not sail. The harbour office puts a red board at the pier gate when that happens, and tickets stay good for the next day.</p>'

port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])') || { echo "STOP  no free port for the page server"; exit 1; }
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$work/pages" >/dev/null 2>&1 &
server_pid=$!

FASTY_FIXTURE_LOG="$work/fixture.jsonl" "$fixture" >/dev/null 2>&1 &
fixture_pid=$!
sleep 2
kill -0 "$server_pid" 2>/dev/null || { echo "STOP  the page server did not start"; exit 1; }
kill -0 "$fixture_pid" 2>/dev/null || { echo "STOP  FastyFixture did not start"; exit 1; }

echo
echo "Starting the real run: hands off the Mac for about three minutes. Ctrl-C stops it."
"$bench" real-run --pages "http://127.0.0.1:$port/index.html" --fixture-pid "$fixture_pid" --fixture-log "$work/fixture.jsonl" > "$out" 2>&1 &
bench_pid=$!
( sleep "$limit"; echo "The time limit (${limit} s) was reached: stopping the run." >> "$out"; kill -INT "$bench_pid" 2>/dev/null ) &
watch_pid=$!
tail -f "$out" 2>/dev/null &
tail_pid=$!
wait "$bench_pid"
run_code=$?
kill "$tail_pid" "$watch_pid" 2>/dev/null
watch_pid=""; tail_pid=""

trace=$(awk '/^trace: / { t = substr($0, 8) } END { print t }' "$out")
health_code=1
echo
if [ -n "$trace" ] && [ -f "$trace" ]; then
    echo "== Health of $trace"
    "$bench" health "$trace"
    health_code=$?
else
    echo "No trace was written."
fi
echo
echo "The pages it read are still open as tabs in the browser; close them when you like."
if [ $run_code -eq 0 ] && [ $health_code -eq 0 ]; then echo "REAL RUN: passed, and the trace is healthy."; exit 0; fi
echo "REAL RUN: not clean (requests: exit $run_code, health: exit $health_code). Trace: ${trace:-none}"
exit 1
