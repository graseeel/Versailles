#!/bin/sh
# Evaluates `runs-on` of the macOS job in .github/workflows/ci.yml for each kind of run (no network).
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
WORKFLOW=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)/.github/workflows/ci.yml
[ -f "$WORKFLOW" ] || { echo "FAIL: ci.yml not found at $WORKFLOW" >&2; exit 1; }

python3 -I - "$WORKFLOW" <<'PY'
import re
import sys

job = open(sys.argv[1], encoding="utf-8").read().split("\n  macos:\n", 1)[1].split("\n  linux-portable:\n", 1)[0]
expression = re.search(r"^    runs-on: \$\{\{ (.+) \}\}$", job, re.M).group(1)
# In GitHub expressions `&&` and `||` give back an operand, with the precedence of `and` and `or` here.
translated = expression.replace("&&", " and ").replace("||", " or ")
translated = re.sub(r"\b(?:github|vars)\.[\w.]+", lambda name: f"context({name.group(0)!r})", translated)

# name, event, repository the pull request comes from, MACOS_RUNNER, expected runner.
# A context property that is not there is null: a push has no pull request, a deleted fork no repository.
CASES = [
    ("push to main", "push", None, "own-mac", "own-mac"),
    ("pull request of this repository", "pull_request", "owner/app", "own-mac", "own-mac"),
    ("pull request from a fork", "pull_request", "someone/app", "own-mac", "xcode-27"),
    ("pull request from a deleted fork", "pull_request", None, "own-mac", "xcode-27"),
    ("push without the variable", "push", None, None, "xcode-27"),
    ("pull request of this repository without the variable", "pull_request", "owner/app", None, "xcode-27"),
    ("pull request from a fork without the variable", "pull_request", "someone/app", None, "xcode-27"),
]

failed = 0
for name, event, head, variable, expected in CASES:
    values = {
        "github.event_name": event,
        "github.repository": "owner/app",
        "github.event.pull_request.head.repo.full_name": head,
        "vars.MACOS_RUNNER": variable,
    }
    got = eval(translated, {"__builtins__": {}, "context": values.__getitem__})
    failed += got != expected
    print(f"  {'PASS' if got == expected else 'FAIL'}: {name}: {got}")

print(f"{len(CASES) - failed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
