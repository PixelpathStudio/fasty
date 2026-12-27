#!/bin/bash
# Runs the built tests in parts side by side (build first: swift build --build-tests).
#   scripts/test-groups.sh [groups|matrix] [LOG FOLDER]
# groups: every test but the whole matrix. The Core group has timing-sensitive tests, so it runs
# alone; the others follow together. matrix: the whole invariant matrix in four shards, which
# mostly wait. Each part ends after 400 s at the latest. Exit 0 only when every part passed.
set -u
cd "$(dirname "$0")/.."
what=${1:-groups}; logs=${2:-$(mktemp -d)}; mkdir -p "$logs"
x=$(xcode-select -p)
# The system's perl drops DYLD_ variables it is started with, so it sets them itself.
export TB_F=$x/Platforms/MacOSX.platform/Developer/Library/Frameworks TB_L=$x/Platforms/MacOSX.platform/Developer/usr/lib
part() {
    local name=$1 s=$SECONDS; shift
    perl -e '$ENV{DYLD_FRAMEWORK_PATH}=$ENV{TB_F}; $ENV{DYLD_LIBRARY_PATH}=$ENV{TB_L}; alarm 400; exec @ARGV' \
        "$x/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper" \
        --test-bundle-path .build/debug/FastyPackageTests.xctest/Contents/MacOS/FastyPackageTests \
        --testing-library swift-testing "$@" > "$logs/$name.log" 2>&1
    local code=$?
    echo "$name: exit $code, $((SECONDS - s)) s, $(grep -E 'Test run with' "$logs/$name.log" | tail -1)"
    grep "recorded an issue" "$logs/$name.log" | cut -c1-420
    [ $code -eq 0 ] || touch "$logs/failed"
}
rm -f "$logs/failed"
if [ "$what" = matrix ]; then
    for i in 1 2 3 4; do FASTY_FULL_MATRIX=$i/4 part "matrix$i" --filter "TaskAppInvariantMatrixTests/whole" & done; wait
else
    slow='FastyEarTests\.(Speaker|ProfileModel)'; longest='(installedModelSeparatesVoices|sameVoiceIsCloserThanOtherVoices)'; audio='FastyEarTests\.(EarAudio|EarPartial)'
    part core --filter '^FastyCoreTests\.'
    # It measures the voice model's speed, so nothing runs beside it.
    part ear-speed --filter 'embedderIsFast'
    part openai --filter '^FastyOpenAITests\.' &
    part ui --filter '^FastyUITests\.' &
    part ear-voices-1 --filter 'installedModelSeparatesVoices' &
    part ear-voices-2 --filter 'sameVoiceIsCloserThanOtherVoices' &
    part ear-speaker --filter "^$slow" --skip "$longest" --skip embedderIsFast &
    part ear-audio --filter "^$audio" &
    part ear-rest --filter '^FastyEarTests\.' --skip "^$slow" --skip "^$audio" &
    wait
fi
echo "logs: $logs"
[ ! -e "$logs/failed" ]
