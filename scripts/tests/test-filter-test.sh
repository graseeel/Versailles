#!/bin/sh
# Self-contained tests for the target scripts/test.sh picks from --filter. A stub stands in for `swift`: nothing is built.
# The tree is invented too, so renaming a real test does not touch this.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/versailles-test-filter.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bin" "$WORK/scripts" "$WORK/Tests/AppleTests/Deep" "$WORK/Tests/PearTests" "$WORK/Tests/PlumTests" "$WORK/Tests/Fixtures"
cp "$ROOT/scripts/test.sh" "$WORK/scripts/"
printf '#!/bin/sh\n' > "$WORK/scripts/where-tests-stop.sh"
printf '#!/bin/sh\nfor argument; do printf "<%%s>" "$argument"; done\n' > "$WORK/bin/swift"
printf '#!/bin/sh\necho "${SYSTEM:-Darwin}"\n' > "$WORK/bin/uname"
chmod +x "$WORK/bin/swift" "$WORK/bin/uname" "$WORK/scripts/where-tests-stop.sh"
echo 'struct SeedTests { @Test func sprouts() {} }; struct SharedTests {}' > "$WORK/Tests/AppleTests/Deep/Seeds.swift"
echo 'struct StemTests { @Test func bends() {} }; struct SharedTests {}' > "$WORK/Tests/PearTests/Stem.swift"
echo '// Like AppleTests, but green.
struct GreenPearTests { @Test func ripens() {} }' > "$WORK/Tests/PlumTests/Green.swift"

FAIL=0
# picks <target or "all"> <arguments for test.sh...>
picks() {
    expected=$1
    shift
    output=$(PATH="$WORK/bin:$PATH" "$WORK/scripts/test.sh" "$@" 2>/dev/null)
    actual=$(printf %s "$output" | sed -n 's/.*<--test-product><\([^>]*\)>.*/\1/p')
    given=$(for argument; do printf '<%s>' "$argument"; done)
    case "$output" in *"$given") ;; *) actual="${actual:-all}, but the arguments were lost" ;; esac
    if [ "${actual:-all}" = "$expected" ]; then
        echo "  PASS: $* -> $expected"
    else
        echo "  FAIL: $* -> ${actual:-all}, expected $expected" >&2
        FAIL=1
    fi
}

picks all
picks all --skip-build
# One target can match: by its name, a type, a function, a file, or part of one.
picks AppleTests --filter AppleTests
picks AppleTests --filter 'AppleTests\.'
picks AppleTests --filter '^AppleTests.SharedTests/'
picks AppleTests --filter SeedTests
picks AppleTests --filter=SeedTests
picks PearTests --filter 'StemTests/bends()'
picks PearTests --filter 'StemTests/bends\(\)$'
picks PearTests --filter 'Stem.*bends'
picks AppleTests --filter Seeds.swift
picks AppleTests --skip-build --filter 'SeedTests|sprouts' --parallel
# More than one can, or it is not known: everything is built.
# The name of a target may also be part of a type of another one.
picks all --filter PearTests
picks all --filter 'PearTests.ripens|bends'
picks PearTests --filter PearTests.StemTests
picks all --filter SharedTests
picks all --filter 'SeedTests|StemTests'
picks all --filter SeedTests --filter StemTests
picks all --filter 'SeedTests|'
picks all --filter ''
picks all --filter '.*'
picks all --filter 'Se+dTests'
picks all --filter '[S]eedTests'
picks all --filter '(Seed|Stem)Tests'
picks all --filter NothingLikeThis
picks all --filter OtherTests.SeedTests
picks all --filter
picks all --filter SeedTests --build-system native
# The other package has tests of its own, which are not in this tree.
picks all --package-path ../other --filter SeedTests
picks all --filter SeedTests --package-path=../other
# Linux has no way yet to build the runner of a single target.
SYSTEM=Linux picks all --filter SeedTests

# A filtered run leaves the other targets as they were, so --skip-build says that they may be old.
for arguments in '--skip-build' '--skip-build --filter SeedTests'; do
    # shellcheck disable=SC2086 # two words on purpose
    message=$(PATH="$WORK/bin:$PATH" "$WORK/scripts/test.sh" $arguments 2>&1 >/dev/null)
    case "$message" in
        *building*) echo "  FAIL: $arguments says that it builds" >&2; FAIL=1 ;;
        *'last built'*) echo "  PASS: $arguments warns" ;;
        *) echo "  FAIL: $arguments does not warn" >&2; FAIL=1 ;;
    esac
done

[ "$FAIL" -eq 0 ] || exit 1
echo 'test filter tests passed'
