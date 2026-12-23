#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
WITH_KEYS="$ROOT/scripts/with-keys.sh"
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/versailles-with-keys-test.XXXXXX")
trap 'rm -rf "$TEST_ROOT"' EXIT HUP INT TERM

fail() {
    printf 'with-keys test: %s\n' "$1" >&2
    exit 1
}

assert_no_fake_values() {
    for file in "$@"; do
        for value in fake-typesafe fake-gemini 'fake openrouter' fake-quebragalho fake-opencode must-not-survive legacy-typesafe legacy-gemini legacy-openrouter legacy-quebragalho legacy-opencode; do
            if grep -F -q "$value" "$file"; then
                fail "a fake key value was printed"
            fi
        done
    done
}

TEST_HOME="$TEST_ROOT/home"
KEYS_DIR="$TEST_HOME/.config/versailles"
KEYS_FILE="$KEYS_DIR/keys.env"
mkdir -p "$KEYS_DIR"

if HOME="$TEST_HOME" /bin/sh "$WITH_KEYS" /bin/true >"$TEST_ROOT/output" 2>"$TEST_ROOT/error"; then
    fail "accepted a missing keys file"
fi
grep -F -q 'keys file not found' "$TEST_ROOT/error" || fail "missing-file error was not clear"
assert_no_fake_values "$TEST_ROOT/output" "$TEST_ROOT/error"

cat >"$KEYS_FILE" <<'EOF'
VERSAILLES_TYPESAFE_API_KEY=fake-typesafe
export VERSAILLES_GEMINI_API_KEY=fake-gemini
VERSAILLES_OPENROUTER_API_KEY="fake openrouter"
export VERSAILLES_QUEBRAGALHO_API_KEY='fake-quebragalho'
VERSAILLES_OPENCODE_API_KEY=fake-opencode
GEMINI_API_KEY=must-not-survive
EOF
chmod 644 "$KEYS_FILE"

if HOME="$TEST_HOME" /bin/sh "$WITH_KEYS" /bin/true >"$TEST_ROOT/output" 2>"$TEST_ROOT/error"; then
    fail "accepted a keys file without permission 600"
fi
grep -F -q 'permission 600' "$TEST_ROOT/error" || fail "permission error was not clear"
assert_no_fake_values "$TEST_ROOT/output" "$TEST_ROOT/error"
chmod 600 "$KEYS_FILE"

cat >"$TEST_ROOT/child.sh" <<'EOF'
#!/bin/sh
set -eu
[ "$#" -eq 2 ]
[ "$1" = 'argument with spaces' ]
[ "$2" = 'second argument' ]
[ "$VERSAILLES_TYPESAFE_API_KEY" = 'fake-typesafe' ]
[ "$VERSAILLES_GEMINI_API_KEY" = 'fake-gemini' ]
[ "$VERSAILLES_OPENROUTER_API_KEY" = 'fake openrouter' ]
[ "$VERSAILLES_QUEBRAGALHO_API_KEY" = 'fake-quebragalho' ]
[ "$VERSAILLES_OPENCODE_API_KEY" = 'fake-opencode' ]
[ -z "${TYPESAFE_API_KEY+x}" ]
[ -z "${GEMINI_API_KEY+x}" ]
[ -z "${OPENROUTER_API_KEY+x}" ]
[ -z "${QUEBRAGALHO_API_KEY+x}" ]
[ -z "${OPENCODE_API_KEY+x}" ]
printf '%s\n' 'child-ok'
EOF

unset VERSAILLES_TYPESAFE_API_KEY VERSAILLES_GEMINI_API_KEY
unset VERSAILLES_OPENROUTER_API_KEY VERSAILLES_QUEBRAGALHO_API_KEY VERSAILLES_OPENCODE_API_KEY
unset TYPESAFE_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY QUEBRAGALHO_API_KEY OPENCODE_API_KEY

HOME="$TEST_HOME" TYPESAFE_API_KEY=legacy-typesafe GEMINI_API_KEY=legacy-gemini \
    OPENROUTER_API_KEY=legacy-openrouter QUEBRAGALHO_API_KEY=legacy-quebragalho OPENCODE_API_KEY=legacy-opencode \
    /bin/sh "$WITH_KEYS" /bin/sh "$TEST_ROOT/child.sh" \
    'argument with spaces' 'second argument' \
    >"$TEST_ROOT/output" 2>"$TEST_ROOT/error"
grep -F -x -q 'child-ok' "$TEST_ROOT/output" || fail "child did not receive the expected environment and arguments"
[ ! -s "$TEST_ROOT/error" ] || fail "successful command wrote to stderr"
assert_no_fake_values "$TEST_ROOT/output" "$TEST_ROOT/error"

[ -z "${VERSAILLES_TYPESAFE_API_KEY+x}" ] || fail "typesafe key leaked to the parent environment"
[ -z "${VERSAILLES_GEMINI_API_KEY+x}" ] || fail "gemini key leaked to the parent environment"
[ -z "${VERSAILLES_OPENROUTER_API_KEY+x}" ] || fail "openrouter key leaked to the parent environment"
[ -z "${VERSAILLES_QUEBRAGALHO_API_KEY+x}" ] || fail "quebragalho key leaked to the parent environment"
[ -z "${VERSAILLES_OPENCODE_API_KEY+x}" ] || fail "opencode key leaked to the parent environment"

set +e
HOME="$TEST_HOME" /bin/sh "$WITH_KEYS" /bin/sh -c 'exit 37' >"$TEST_ROOT/output" 2>"$TEST_ROOT/error"
status=$?
set -e
[ "$status" -eq 37 ] || fail "command exit status was not preserved"
assert_no_fake_values "$TEST_ROOT/output" "$TEST_ROOT/error"

printf '%s\n' 'with-keys tests passed'
