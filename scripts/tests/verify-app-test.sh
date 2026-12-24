#!/bin/sh
# Self-contained stub tests for scripts/verify-app.sh (no network, no real bench).
# Tests:
#   - quotes (single/double) and ';' in the command arrive intact as a single argument
#   - codesign --verify runs before open
#   - lock and run directory are released on error, normal exit, and SIGINT
#   - pkill runs at the end (and on error / SIGINT)
#   - exit codes 0, 1, 2, 3, and 4; an app packaged without the sound of the name goes nowhere
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
VERIFY_SCRIPT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)/verify-app.sh
[ -f "$VERIFY_SCRIPT" ] || { echo "FAIL: verify-app.sh not found at $VERIFY_SCRIPT" >&2; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/versailles-verify-test.XXXXXX")
cleanup_work() {
    rm -rf "$WORK"
}
trap cleanup_work EXIT

PASS=0
FAIL=0

assert_eq() {
    label=$1 expected=$2 actual=$3
    if [ "$expected" = "$actual" ]; then
        echo "  PASS: $label"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $label (expected '$expected', got '$actual')" >&2
        FAIL=$((FAIL + 1))
    fi
}

assert_true() {
    label=$1
    shift
    if "$@"; then
        echo "  PASS: $label"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $label" >&2
        FAIL=$((FAIL + 1))
    fi
}

# Build a minimal valid fake app bundle.
FAKE_APP="$WORK/Versailles.app"
mkdir -p "$FAKE_APP/Contents/MacOS" "$FAKE_APP/Contents/Resources"
printf 'weights' > "$FAKE_APP/Contents/Resources/versailles.f16"
cat > "$FAKE_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>VersaillesApp</string>
  <key>CFBundleIdentifier</key><string>local.versailles.test</string>
</dict></plist>
PLIST
cat > "$FAKE_APP/Contents/MacOS/VersaillesApp" <<'BIN'
#!/bin/sh
exit 0
BIN
chmod +x "$FAKE_APP/Contents/MacOS/VersaillesApp"
printf 'v1' > "$FAKE_APP/Contents/Resources/data.txt"

# Stubs directory.
STUBS="$WORK/bin"
mkdir -p "$STUBS"

cat > "$STUBS/ssh" <<'EOF'
#!/bin/sh
set -u
while [ $# -gt 0 ]; do
    case "$1" in
        -o) shift 2 ;;
        *) break ;;
    esac
done
HOST=$1
shift
CMD=$*
printf 'ssh: %s\n' "$CMD" >> "$STUB_TRACE"
mkdir -p "$STUB_REMOTE_HOME"
cd "${STUB_SSH_CWD:-$STUB_REMOTE_HOME}"
env HOME="$STUB_REMOTE_HOME" PATH="$STUB_BIN:$PATH" sh -c "$CMD"
EOF

cat > "$STUBS/scp" <<'EOF'
#!/bin/sh
set -u
while [ $# -gt 0 ]; do
    case "$1" in
        -q|-r) shift ;;
        -o) shift 2 ;;
        *) break ;;
    esac
done
SRC=$1
DST=$2
printf 'scp: %s -> %s\n' "$SRC" "$DST" >> "$STUB_TRACE"
resolve_remote() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        *) printf '%s/%s' "${STUB_SSH_CWD:-$STUB_REMOTE_HOME}" "$1" ;;
    esac
}
case "$SRC" in
    *:*)
        RPATH=$(resolve_remote "${SRC#*:}")
        RPATH=${RPATH%/.}
        if [ -d "$RPATH" ]; then
            cp -R "$RPATH/." "$DST"
        fi
        ;;
    *)
        RPATH=$(resolve_remote "${DST#*:}")
        mkdir -p "$(dirname "$RPATH")"
        cp -R "$SRC" "$RPATH"
        ;;
esac
EOF

cat > "$STUBS/codesign" <<'EOF'
#!/bin/sh
printf 'codesign: %s\n' "$*" >> "$STUB_TRACE"
if [ "${STUB_CODESIGN_FAIL:-0}" = "1" ]; then
    echo "stub codesign failed" >&2
    exit 1
fi
exit 0
EOF

cat > "$STUBS/pkill" <<'EOF'
#!/bin/sh
printf 'pkill: %s\n' "$*" >> "$STUB_TRACE"
exit 0
EOF

cat > "$STUBS/open" <<'EOF'
#!/bin/sh
set -u
printf 'open: %s\n' "$*" >> "$STUB_TRACE"
COMMAND=""
REPORT=""
PREV=""
for arg in "$@"; do
    case "$PREV" in
        --agent-test-command) COMMAND=$arg ;;
        --agent-test-report) REPORT=$arg ;;
    esac
    PREV=$arg
done
# Record the exact decoded command argument with a sentinel wrapper so we can prove intact quoting.
if [ -n "${STUB_ARGS_FILE:-}" ]; then
    printf '%s' "$COMMAND" > "$STUB_ARGS_FILE"
fi
if [ -n "${STUB_OPEN_MARKER:-}" ]; then
    : > "$STUB_OPEN_MARKER"
fi
if [ -n "${STUB_OPEN_SLEEP:-}" ]; then
    sleep "$STUB_OPEN_SLEEP"
    exit 0
fi
if [ -n "$REPORT" ] && [ "${STUB_OUTCOME:-}" != "NONE" ]; then
    mkdir -p "$REPORT"
    OUTCOME=${STUB_OUTCOME:-succeeded}
    /usr/bin/python3 -I - "$REPORT/result.json" "$COMMAND" "$OUTCOME" <<'PY'
import json, sys
path, command, outcome = sys.argv[1:4]
report = {
    "schemaVersion": 1,
    "command": command,
    "provider": "configured",
    "outcome": outcome,
    "startedAt": "2026-12-19T00:00:00Z",
    "durationMs": 120,
    "states": [{"state": "thinking", "atMs": 10}, {"state": "idle", "atMs": 120}],
    "stages": [],
    "actions": [],
    "interruptions": [],
    "captures": {},
}
with open(path, "w") as f:
    json.dump(report, f)
PY
fi
exit 0
EOF

chmod +x "$STUBS/ssh" "$STUBS/scp" "$STUBS/codesign" "$STUBS/pkill" "$STUBS/open"

# Fresh sandbox per test case.
setup_case() {
    CASE_DIR="$WORK/$1"
    mkdir -p "$CASE_DIR/local_home" "$CASE_DIR/remote_home"
    TRACE="$CASE_DIR/trace.log"
    ARGS_FILE="$CASE_DIR/command_arg.txt"
    : > "$TRACE"
    : > "$ARGS_FILE"
    export STUB_BIN="$STUBS"
    export STUB_TRACE="$TRACE"
    export STUB_REMOTE_HOME="$CASE_DIR/remote_home"
    export STUB_ARGS_FILE="$ARGS_FILE"
    unset STUB_CODESIGN_FAIL STUB_OUTCOME STUB_OPEN_SLEEP STUB_OPEN_MARKER STUB_SSH_CWD
}

run_verify() {
    HOME="$CASE_DIR/local_home" PATH="$STUBS:$PATH" sh "$VERIFY_SCRIPT" "$@"
}

# --- Test 1: exit code 2 (usage errors) ---
echo "Test 1: usage errors -> exit 2"
setup_case usage
for bad in \
    "" \
    "bench-mac" \
    "bench-mac '   '" \
    "bench-mac 'abre' --launcher bogus" \
    "bench-mac 'abre' --timeout 0" \
    "bench-mac 'abre' --timeout 601" \
    "bench-mac 'abre' --unknown"
do
    set +e
    # shellcheck disable=SC2086
    eval "run_verify $bad" >/dev/null 2>&1
    RC=$?
    set -e
    assert_eq "usage ($bad)" "2" "$RC"
done

cp -R "$FAKE_APP" "$WORK/NoSound.app"
rm "$WORK/NoSound.app/Contents/Resources/versailles.f16"
set +e
run_verify bench-mac "abre o Notas" --app "$WORK/NoSound.app" --launcher open >/dev/null 2>&1
RC=$?
set -e
assert_eq "an app without the sound of the name" "2" "$RC"
assert_true "nothing was opened" sh -c '! grep -q "^open: " "$1"' _ "$TRACE"

# --- Test 2: exit code 0 + quotes & ';' + codesign before open + pkill + lock released ---
echo "Test 2: succeeded, quoting, codesign order, pkill, lock cleanup"
setup_case ok_quote
INJECT="$CASE_DIR/should-not-exist"
SPECIAL_CMD="abre 'Safari' e \"Notas\"; touch $INJECT"
set +e
run_verify bench-mac "$SPECIAL_CMD" --app "$FAKE_APP" --launcher open >/dev/null 2>&1
RC=$?
set -e
assert_eq "exit code" "0" "$RC"
ACTUAL_CMD=$(cat "$ARGS_FILE")
assert_eq "command arrived intact" "$SPECIAL_CMD" "$ACTUAL_CMD"
assert_true "semicolon command was not executed" test ! -e "$INJECT"
CODESIGN_LINE=$(grep -n '^codesign: --verify --deep --strict' "$TRACE" | head -n1 | cut -d: -f1)
OPEN_LINE=$(grep -n '^open: ' "$TRACE" | head -n1 | cut -d: -f1)
assert_true "codesign ran before open" test -n "$CODESIGN_LINE" -a -n "$OPEN_LINE" -a "$CODESIGN_LINE" -lt "$OPEN_LINE"
assert_true "pkill ran at end" grep -q '^pkill: -f -- ' "$TRACE"
assert_true "lock removed" test ! -e "$STUB_REMOTE_HOME/.versailles-build/verify/lock"
assert_eq "runs dir empty" "0" "$(find "$STUB_REMOTE_HOME/.versailles-build/verify/runs" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')"

# --- Test 3: exit code 3 (awaitingConfirmation) ---
echo "Test 3: awaitingConfirmation -> exit 3"
setup_case confirm
export STUB_OUTCOME=awaitingConfirmation
set +e
run_verify bench-mac "fecha janela" --app "$FAKE_APP" --launcher open >/dev/null 2>&1
RC=$?
set -e
assert_eq "exit code" "3" "$RC"
assert_true "lock removed" test ! -e "$STUB_REMOTE_HOME/.versailles-build/verify/lock"
assert_true "pkill ran" grep -q '^pkill: -f -- ' "$TRACE"

# --- Test 4: exit code 1 (timedOut, missing result.json, codesign failure) ---
echo "Test 4: other outcome / missing result / codesign fail -> exit 1"
setup_case timedout
export STUB_OUTCOME=timedOut
set +e
run_verify bench-mac "espera" --app "$FAKE_APP" --launcher open >/dev/null 2>&1
RC=$?
set -e
assert_eq "timedOut exit code" "1" "$RC"
assert_true "lock removed on timedOut" test ! -e "$STUB_REMOTE_HOME/.versailles-build/verify/lock"
assert_true "pkill ran on timedOut" grep -q '^pkill: -f -- ' "$TRACE"

setup_case missing_result
export STUB_OUTCOME=NONE
set +e
run_verify bench-mac "sem relatorio" --app "$FAKE_APP" --launcher open >/dev/null 2>&1
RC=$?
set -e
assert_eq "missing result exit code" "1" "$RC"
assert_true "lock removed on missing result" test ! -e "$STUB_REMOTE_HOME/.versailles-build/verify/lock"
assert_true "pkill ran on missing result" grep -q '^pkill: -f -- ' "$TRACE"

setup_case codesign_fail
export STUB_CODESIGN_FAIL=1
set +e
run_verify bench-mac "assinatura ruim" --app "$FAKE_APP" --launcher open >/dev/null 2>&1
RC=$?
set -e
assert_eq "codesign fail exit code" "1" "$RC"
assert_true "open did not run after codesign fail" sh -c "! grep -q '^open: ' '$TRACE'"
assert_true "lock removed on codesign fail" test ! -e "$STUB_REMOTE_HOME/.versailles-build/verify/lock"

# --- Test 5: exit code 4 (bench busy) ---
echo "Test 5: bench busy -> exit 4"
setup_case busy
mkdir -p "$STUB_REMOTE_HOME/.versailles-build/verify/lock"
printf 'other@host pid 999' > "$STUB_REMOTE_HOME/.versailles-build/verify/lock/owner"
set +e
run_verify bench-mac "abre" --app "$FAKE_APP" --launcher open >/dev/null 2>&1
RC=$?
set -e
assert_eq "busy exit code" "4" "$RC"
assert_true "existing lock preserved" test -d "$STUB_REMOTE_HOME/.versailles-build/verify/lock"
assert_true "open did not run when busy" sh -c "! grep -q '^open: ' '$TRACE'"

# --- Test 6: SIGINT releases lock, removes run dir, and runs pkill ---
echo "Test 6: SIGINT cleanup"
setup_case sigint
MARKER="$CASE_DIR/open-started"
export STUB_OPEN_MARKER="$MARKER"
export STUB_OPEN_SLEEP=30
set +e
RC=$(/usr/bin/python3 -I - "$VERIFY_SCRIPT" "$FAKE_APP" "$MARKER" "$CASE_DIR/local_home" "$STUBS:$PATH" <<'PY'
import os, signal, subprocess, sys, time
script, app, marker, home, path = sys.argv[1:6]
env = os.environ.copy()
env["HOME"] = home
env["PATH"] = path
# Start in a fresh session with default SIGINT handling (POSIX `&` in sh ignores SIGINT).
proc = subprocess.Popen(["sh", script, "bench-mac", "demorado", "--app", app, "--launcher", "open"],
                        env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                        preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
deadline = time.monotonic() + 5.0
while not os.path.exists(marker) and time.monotonic() < deadline:
    time.sleep(0.05)
if not os.path.exists(marker):
    proc.kill()
    proc.wait()
    print(999)
    sys.exit(0)
proc.send_signal(signal.SIGINT)
rc = proc.wait(timeout=10)
print(rc)
PY
)
set -e
assert_true "open stub started before SIGINT" test -e "$MARKER"
assert_eq "SIGINT exit code" "130" "$RC"
assert_true "lock removed on SIGINT" test ! -e "$STUB_REMOTE_HOME/.versailles-build/verify/lock"
assert_eq "runs dir empty on SIGINT" "0" "$(find "$STUB_REMOTE_HOME/.versailles-build/verify/runs" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')"
assert_true "pkill ran on SIGINT" grep -q '^pkill: -f -- ' "$TRACE"

# --- Test 7: nothing is ever written inside the repository cwd (remote or local) ---
echo "Test 7: no writes inside repository working directory"
setup_case no_repo_writes
FAKE_REPO="$CASE_DIR/fake_repo"
mkdir -p "$FAKE_REPO"
export STUB_SSH_CWD="$FAKE_REPO"
set +e
(cd "$FAKE_REPO" && run_verify bench-mac "abre" --app "$FAKE_APP" --launcher open >/dev/null 2>&1)
RC=$?
set -e
assert_eq "repo isolation exit code" "0" "$RC"
assert_eq "no files created inside repo dir" "0" "$(find "$FAKE_REPO" -mindepth 1 | wc -l | tr -d ' ')"
assert_true "remote state created under \$HOME/.versailles-build/verify" test -d "$STUB_REMOTE_HOME/.versailles-build/verify/Versailles.app"
assert_true "ssh trace uses absolute \$HOME/.versailles-build/verify path" grep -q "$STUB_REMOTE_HOME/.versailles-build/verify/lock" "$TRACE"

# --- Test 8: --keys forwards --agent-test-keys; without --keys it does not ---
echo "Test 8: --keys flag forwarding"
setup_case no_keys
set +e
run_verify bench-mac "abre" --app "$FAKE_APP" --launcher open >/dev/null 2>&1
RC=$?
set -e
assert_eq "no-keys exit code" "0" "$RC"
assert_true "without --keys, --agent-test-keys is omitted" sh -c "! grep -q -- '--agent-test-keys' '$TRACE'"

setup_case with_keys
set +e
run_verify bench-mac "abre" --app "$FAKE_APP" --launcher open --keys >/dev/null 2>&1
RC=$?
set -e
assert_eq "with-keys exit code" "0" "$RC"
assert_true "with --keys, --agent-test-keys is forwarded" grep -q -- '--agent-test-keys' "$TRACE"

# --- Test 9: cached app (no copy, ZIP unset) still exits 0 ---
echo "Test 9: cached app exit code stays 0"
setup_case cached_app
set +e
run_verify bench-mac "primeira" --app "$FAKE_APP" --launcher open >/dev/null 2>&1
RC1=$?
run_verify bench-mac "segunda" --app "$FAKE_APP" --launcher open --keys >/dev/null 2>&1
RC2=$?
set -e
assert_eq "first run (copies app) exits 0" "0" "$RC1"
assert_eq "second run (cached app, ZIP unset) exits 0" "0" "$RC2"

echo ""
echo "Summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
