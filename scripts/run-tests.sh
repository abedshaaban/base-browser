#!/bin/sh
# Runs the unit tests and prints the failures.
#
#   scripts/run-tests.sh <log file> <xcodebuild command...>
#
# After a failed expectation the test host can spend many minutes working out the failure's call
# stack before it exits, long after the result is known. So once the verdict is in the log the run
# is stopped: a red test fails in seconds instead of looking like a hang.
LOG="$1"
shift

"$@" > "$LOG" 2>&1 &
runner=$!

while kill -0 "$runner" 2>/dev/null; do
    if grep -q "^✘ Test run with .* failed" "$LOG"; then
        sleep 2
        # The test host is the app itself, started with arguments the everyday app never gets.
        pkill -f "Base.app/Contents/MacOS/Base -NSTreatUnknownArgumentsAsOpen" 2>/dev/null
        kill "$runner" 2>/dev/null
        break
    fi
    sleep 1
done
wait "$runner" 2>/dev/null

grep -E "^(✘|✔ Test run|\*\* TEST)|\.swift:[0-9]+:[0-9]+: error:" "$LOG"

if grep -q "^✔ Test run with .* passed" "$LOG" && ! grep -q "TEST FAILED" "$LOG"; then
    exit 0
fi
echo "Tests failed. Full log: $LOG"
exit 1
