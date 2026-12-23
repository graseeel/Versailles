#!/bin/sh
# Says where the tests stopped. A test that blocks a thread of the Swift pool while the one that would free it
# needs another can freeze the whole run on a machine with few cores: nothing finishes, and the CI job dies at
# its time limit without a word. scripts/test.sh starts this beside `swift test`, giving it that process
# number. When the test process stops using the CPU, this prints its stacks and ends it.
set -u

runner=$1
quiet_limit=90 # seconds with less than 1 s of CPU time

# CPU seconds used so far by process $1; ps prints it as [[h:]m:]s.
cpu_seconds() {
    ps -o time= -p "$1" 2>/dev/null | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; printf "%d", s }'
}

tests=
ticks=0
while kill -0 "$runner" 2>/dev/null; do
    # A short sleep, so this is gone about a second after `swift test`: CI waits for the output to close.
    sleep 1 >/dev/null 2>&1
    ticks=$((ticks + 1))
    [ $((ticks % 10)) -eq 0 ] || continue

    # Only a child of this run, never a name alone: other test runs may share the machine.
    # While compiling there is no such child, and nothing is counted.
    found=$(pgrep -P "$runner" -f '/(swiftpm-testing-helper|xctest)( |$)' | head -n 1)
    if [ -z "$found" ]; then
        tests=
        continue
    fi
    used=$(cpu_seconds "$found")
    now=$(date +%s)
    if [ "$found" != "$tests" ] || [ $((used - mark)) -ge 1 ]; then
        tests=$found mark=$used since=$now
        continue
    fi
    [ $((now - since)) -ge "$quiet_limit" ] || continue

    echo "::error::Tests stopped: less than 1 s of CPU in $((now - since)) s. The stacks of the test process follow."
    report=$(mktemp -t where-tests-stop) || report=/dev/null
    sample "$tests" 1 -mayDie -file "$report" >/dev/null 2>&1
    awk '/^Total number in stack/ { exit } /^Call graph:/ { on = 1 } on' "$report"
    [ "$report" = /dev/null ] || rm -f "$report"
    kill -9 "$tests" 2>/dev/null
    exit 0
done
