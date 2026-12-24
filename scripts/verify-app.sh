#!/bin/sh
# Proves a change in the real Versailles app on a bench Mac: copies the packaged
# app to the host (only when it changed), runs one typed command in agent test
# mode (VERSAILLES_AGENT_TEST=1), brings the report back and prints a summary.
#
# Usage:
#   scripts/verify-app.sh <host> "<comando>" [--provider <roteiro.json>] [--app <Versailles.app>]
#                         [--launcher auto|testhost|open] [--timeout <segundos>] [--keys]
#
#   <host>        ssh alias of the bench (for example bench-mac).
#   --provider    scripted decision/planner file (VERSAILLES_AGENT_TEST_PROVIDER); no paid call.
#   --app         local bundle; default ~/.versailles-build/app-local/Versailles.app
#                 (the output of scripts/package-app.sh without --install).
#   --launcher    testhost: runs under versailles-testhost (its TCC grants, Aqua session);
#                 open: LaunchServices via `open --env` (the app needs its own grants);
#                 auto (default): testhost when it answers in Aqua, else open.
#   --timeout     ceiling for the run inside the app (default 60 s, max 600).
#   --keys        forwards --agent-test-keys (loads ~/.config/versailles/keys.env in memory, max 3 paid calls).
#
# Report: ~/versailles-data/verify/<YYYYmmdd-HHMMSS>-<slug>/ on this machine, with
# before.png, after.png, result.json and log.txt. Exit status: 0 succeeded,
# 3 stopped asking for confirmation, 1 any other outcome, 2 usage, 4 bench busy.
#
# One verification per bench at a time: a lock directory on the host refuses a
# second run. Never touches TCC, the Keychain or the installed ~/Applications copy.
set -eu

usage() {
    sed -n '5,14p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

[ $# -ge 2 ] || usage
HOST=$1
COMMAND=$2
shift 2
PROVIDER=""
APP="${HOME}/.versailles-build/app-local/Versailles.app"
LAUNCHER=auto
TIMEOUT=60
KEYS=0
while [ $# -gt 0 ]; do
    case "$1" in
        --provider) [ $# -ge 2 ] || usage; PROVIDER=$2; shift 2 ;;
        --app) [ $# -ge 2 ] || usage; APP=$2; shift 2 ;;
        --launcher) [ $# -ge 2 ] || usage; LAUNCHER=$2; shift 2 ;;
        --timeout) [ $# -ge 2 ] || usage; TIMEOUT=$2; shift 2 ;;
        --keys) KEYS=1; shift ;;
        -h|--help) usage ;;
        *) echo "verify-app: argumento desconhecido: $1" >&2; usage ;;
    esac
done
case "$LAUNCHER" in auto|testhost|open) ;; *) usage ;; esac
case "$TIMEOUT" in ''|*[!0-9]*) usage ;; esac
[ "$TIMEOUT" -ge 1 ] && [ "$TIMEOUT" -le 600 ] || usage
[ -n "$(printf %s "$COMMAND" | tr -d '[:space:]')" ] || { echo "verify-app: comando vazio" >&2; exit 2; }
APP=${APP%/}
EXECUTABLE=$(plutil -extract CFBundleExecutable raw -o - "$APP/Contents/Info.plist" 2>/dev/null || echo VersaillesApp)
BINARY="$APP/Contents/MacOS/$EXECUTABLE"
[ -x "$BINARY" ] || { echo "verify-app: app não encontrado em $APP (rode zsh scripts/package-app.sh)" >&2; exit 2; }
# Without its weights the app still runs, and hears the name only when it is written: nobody would notice.
[ -s "$APP/Contents/Resources/versailles.f16" ] || {
    echo "verify-app: falta o som do nome em $APP (Contents/Resources/versailles.f16); empacote de novo" >&2
    exit 2
}
if [ -n "$PROVIDER" ]; then
    [ -f "$PROVIDER" ] || { echo "verify-app: roteiro não encontrado: $PROVIDER" >&2; exit 2; }
fi

# Quote one argument for the remote POSIX shell.
q() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }
remote() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$HOST" "$1"; }

STAMP=$(date +%Y%m%d-%H%M%S)
SLUG=$(printf %s "$COMMAND" | iconv -f UTF-8 -t ASCII//TRANSLIT 2>/dev/null | tr '[:upper:]' '[:lower:]' \
    | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-40)
[ -n "$SLUG" ] || SLUG=comando
RUN_ID="$STAMP-$SLUG-$$"
LOCAL_DIR="${HOME}/versailles-data/verify/$STAMP-$SLUG"
[ -e "$LOCAL_DIR" ] && LOCAL_DIR="$LOCAL_DIR-$$"

# Remote layout. Always use absolute paths under $HOME on the bench so nothing is
# ever written into a synced repository directory regardless of the ssh cwd.
# The app lives under $HOME/.versailles-build/ because the TestHost only runs
# executables from its allowlist; the installed ~/Applications copy is left alone.
case "${HOME:-}" in
    /*) ;;
    *) echo "verify-app: HOME inválido ou ausente" >&2; exit 1 ;;
esac
HOME_R=$(remote 'printf %s "$HOME"')
case "${HOME_R:-}" in
    /*) ;;
    *) echo "verify-app: HOME remoto inválido ou ausente em $HOST" >&2; exit 1 ;;
esac
R_BASE="$HOME_R/.versailles-build/verify"
R_APP="$R_BASE/Versailles.app"
R_LOCK="$R_BASE/lock"
R_RUN="$R_BASE/runs/$RUN_ID"

# 1. Lock: mkdir is atomic. A lock older than 20 minutes is stale (crashed caller).
remote "mkdir -p $(q "$R_BASE/runs")" >/dev/null
OWNER="$(id -un)@$(hostname -s) pid $$ $(date -u +%Y-%m-%dT%H:%M:%SZ)"
if ! remote "mkdir $(q "$R_LOCK") 2>/dev/null && printf %s $(q "$OWNER") > $(q "$R_LOCK/owner")"; then
    if remote "find $(q "$R_LOCK") -maxdepth 0 -mmin +20 | grep -q ."; then
        echo "verify-app: lock antigo em $HOST ($(remote "cat $(q "$R_LOCK/owner") 2>/dev/null" || true)); assumindo." >&2
        remote "rm -rf $(q "$R_LOCK") && mkdir $(q "$R_LOCK") && printf %s $(q "$OWNER") > $(q "$R_LOCK/owner")"
    else
        echo "verify-app: a bancada $HOST está ocupada por outra verificação ($(remote "cat $(q "$R_LOCK/owner") 2>/dev/null" || echo '?'))." >&2
        echo "verify-app: espere ela terminar e rode de novo. Uma verificação por vez em cada bancada." >&2
        exit 4
    fi
fi
REPORT_R=""
cleanup() {
    # A run that outlived its ceiling must not keep the bench busy behind a released lock.
    [ -n "${OPEN_PID:-}" ] && kill "$OPEN_PID" >/dev/null 2>&1 || true
    [ -n "$REPORT_R" ] && remote "pkill -f -- $(q "$REPORT_R")" >/dev/null 2>&1 || true
    remote "rm -rf $(q "$R_LOCK") $(q "$R_RUN")" >/dev/null 2>&1 || true
    if [ -n "${ZIP:-}" ]; then rm -f "$ZIP"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# 2. Copy the app only when its executable or bundle metadata changed.
# Hash every file of the bundle (resources and signature included), not just the executable.
LOCAL_SUM=$(cd "$APP" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1)
REMOTE_SUM=$(remote "cat $(q "$R_BASE/app.sha256") 2>/dev/null" || true)
if [ "$LOCAL_SUM" != "$REMOTE_SUM" ] || ! remote "test -x $(q "$R_APP/Contents/MacOS/$EXECUTABLE")"; then
    echo "verify-app: copiando o app para $HOST..."
    ZIP=$(mktemp -t versailles-verify).zip
    ditto -c -k --keepParent "$APP" "$ZIP"
    scp -q -o BatchMode=yes "$ZIP" "$HOST:$R_BASE/Versailles.zip"
    remote "cd $(q "$R_BASE") && rm -rf Versailles.app && ditto -x -k Versailles.zip . && rm -f Versailles.zip \
        && codesign --verify --deep --strict Versailles.app && printf %s $LOCAL_SUM > app.sha256" \
        || { echo "verify-app: a cópia ou o codesign --verify falhou em $HOST" >&2; exit 1; }
else
    remote "codesign --verify --deep --strict $(q "$R_APP")" \
        || { echo "verify-app: codesign --verify falhou em $HOST" >&2; exit 1; }
fi

# 3. Run directory, script and launch.
remote "mkdir -p $(q "$R_RUN/report")"
REPORT_R="$R_RUN/report"
PROVIDER_R=""
if [ -n "$PROVIDER" ]; then
    scp -q -o BatchMode=yes "$PROVIDER" "$HOST:$R_RUN/provider.json"
    PROVIDER_R="$R_RUN/provider.json"
fi

if [ "$LAUNCHER" = auto ]; then
    if remote "$(q "$HOME_R/.local/bin/versailles-testhost") status 2>/dev/null" | grep -q 'launchctl manager: *Aqua'; then
        LAUNCHER=testhost
    else
        LAUNCHER=open
    fi
fi
echo "verify-app: rodando \"$COMMAND\" em $HOST via $LAUNCHER..."

APP_R="$R_APP"
KEYS_ARG=""
[ "$KEYS" -eq 1 ] && KEYS_ARG=" --agent-test-keys"
GRACE=$((TIMEOUT + 45))
set +e
if [ "$LAUNCHER" = testhost ]; then
    # The TestHost forwards no environment, so a small launcher sets it and execs the app;
    # exec keeps the app a direct child of the TestHost, which keeps its TCC grants.
    LAUNCH="$R_RUN/launch.sh"
    {
        echo '#!/bin/sh'
        echo 'export VERSAILLES_AGENT_TEST=1'
        echo "export VERSAILLES_AGENT_TEST_TIMEOUT=$TIMEOUT"
        [ -n "$PROVIDER_R" ] && echo "export VERSAILLES_AGENT_TEST_PROVIDER=$(q "$PROVIDER_R")"
        echo "exec $(q "$APP_R/Contents/MacOS/$EXECUTABLE") --agent-test-command $(q "$COMMAND") --agent-test-report $(q "$REPORT_R")$KEYS_ARG"
    } | remote "cat > $(q "$LAUNCH") && chmod 700 $(q "$LAUNCH")"
    remote "$(q "$HOME_R/.local/bin/versailles-testhost") run --timeout $GRACE -- $(q "$LAUNCH")" >/dev/null 2>&1
    STATUS=$?
    # exec keeps the app's argv (with the report path) for the pkill in cleanup if the TestHost gave up.
else
    ENVS="--env VERSAILLES_AGENT_TEST=1 --env VERSAILLES_AGENT_TEST_TIMEOUT=$TIMEOUT"
    [ -n "$PROVIDER_R" ] && ENVS="$ENVS --env $(q "VERSAILLES_AGENT_TEST_PROVIDER=$PROVIDER_R")"
    remote "open -n -W $ENVS $(q "$APP_R") --args --agent-test-command $(q "$COMMAND") --agent-test-report $(q "$REPORT_R")$KEYS_ARG" >/dev/null 2>&1 &
    OPEN_PID=$!
    WAITED=0
    while kill -0 "$OPEN_PID" 2>/dev/null && [ "$WAITED" -lt "$GRACE" ]; do sleep 1; WAITED=$((WAITED + 1)); done
    if kill -0 "$OPEN_PID" 2>/dev/null; then
        remote "pkill -f -- $(q "$REPORT_R")" >/dev/null 2>&1 || true
        kill "$OPEN_PID" 2>/dev/null
    fi
    wait "$OPEN_PID" 2>/dev/null
    STATUS=$?
fi
set -e

# 4. Bring the report back.
mkdir -p "$LOCAL_DIR"
scp -q -r -o BatchMode=yes "$HOST:$R_RUN/report/." "$LOCAL_DIR/" 2>/dev/null || true
rm -f "$LOCAL_DIR/.log.raw"
RESULT="$LOCAL_DIR/result.json"
if [ ! -s "$RESULT" ]; then
    echo "Versailles verify · $HOST · \"$COMMAND\""
    echo "Resultado: sem result.json (o app não terminou; saída do lançador $STATUS, via $LAUNCHER)"
    echo "Ações: —"
    echo "Estados: —"
    echo "Relatório: $LOCAL_DIR"
    exit 1
fi

/usr/bin/python3 -I - "$RESULT" "$HOST" "$LAUNCHER" "$LOCAL_DIR" <<'PY'
import json, sys
path, host, launcher, folder = sys.argv[1:5]
r = json.load(open(path))
acts = "; ".join(f'{a["line"]} → {a["outcome"]}' for a in r.get("actions", [])) or "nenhuma"
states = " → ".join(s["state"] for s in r.get("states", [])) or "—"
extra = ""
if "providerConfigSource" in r:
    extra += f' · config: {r["providerConfigSource"]}'
if "paidCalls" in r:
    extra += f' · chamadas pagas: {r["paidCalls"]}'
if r.get("confirmation"):
    extra += f' · confirmação pedida e não aprovada: {r["confirmation"]["summary"]}'
if r.get("error"):
    extra += f' · erro: {r["error"][:160]}'
caps = r.get("captures", {})
files = ", ".join(x for x in [caps.get("before"), caps.get("after"), "result.json", "log.txt"] if x)
print(f'Versailles verify · {host} · "{r["command"]}"')
print(f'Resultado: {r["outcome"]} (provedor {r["provider"]}, {r["durationMs"] / 1000:.1f} s, via {launcher}){extra}')
if r.get("answer"):
    print(f'Resposta: {r["answer"]}')
print(f"Ações: {acts}")
print(f"Estados: {states}")
print(f"Relatório: {folder} ({files})")
PY

OUTCOME=$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["outcome"])' "$RESULT")
case "$OUTCOME" in
    succeeded) exit 0 ;;
    awaitingConfirmation) exit 3 ;;
    *) exit 1 ;;
esac
