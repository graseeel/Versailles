#!/bin/sh
# Runs the test targets two at a time instead of one after the other, once `swift build --build-tests` is done.
#   scripts/test-together.sh <command that runs tests, such as `./scripts/test.sh`>
# The target with most tests has a lane of its own, and the others follow each other in the second one.
# It fails when a target fails, and also when one runs no test at all: `swift test` calls that a success.
set -u
[ $# -gt 0 ] || { echo "usage: test-together.sh <command>" >&2; exit 2; }

logs=$(mktemp -d) || exit 1
trap 'rm -rf "$logs"' EXIT
# The job ran out of time: show how far each target got.
trap 'tail -n 100 "$logs"/*; exit 1' INT TERM

# The targets come from what was built, so a new one is never forgotten here.
swift test list --skip-build >"$logs/list" || { echo "::error::Could not list the tests."; exit 1; }
targets=$(sed -n 's/^\([A-Za-z0-9_]*\)\..*/\1/p' "$logs/list" | sort | uniq -c | sort -rn | awk '{ print $2 }')
[ -n "$targets" ] || { echo "::error::No test was built."; exit 1; }
biggest=$(echo "$targets" | head -n 1)

run() {
    target=$1
    shift
    # --ignore-lock: nothing is built here, so the lanes may share the build folder.
    "$@" --skip-build --ignore-lock --test-product "$target" >"$logs/$target" 2>&1
    echo $? >"$logs/$target.status"
    echo "$target is done."
}
run "$biggest" "$@" &
for target in $targets; do
    [ "$target" = "$biggest" ] || run "$target" "$@"
done &
wait

failed=0
for target in $targets; do
    status=$(cat "$logs/$target.status" 2>/dev/null || echo 1)
    # "Test run with 4914 tests in 512 suites passed after 261.989 seconds."
    ran=$(sed -n 's/.*Test run with \([0-9][0-9]*\) tests\{0,1\} .*/\1/p' "$logs/$target" | tail -n 1)
    echo "::group::$target: ${ran:-0} tests, exit status $status"
    cat "$logs/$target"
    echo "::endgroup::"
    grep 'Test run with' "$logs/$target"
    if [ "$status" -ne 0 ]; then
        grep -E '✘|error:' "$logs/$target" | head -n 40
        echo "::error::$target failed (exit status $status)."
        failed=1
    elif [ "${ran:-0}" -eq 0 ]; then
        echo "::error::$target ran no test."
        failed=1
    fi
done
exit "$failed"
