#!/usr/bin/env bash
# Strict headless test runner for Colony Core.
# Fails on non-zero exit, any "SCRIPT ERROR" in output, or missing "RESULT: PASS".
# Usage: bash tools/run_tests.sh [godot-binary] [-- --suite=m1|m2|m3] [--filter=name]
set -u
GODOT_BIN=""
if [ $# -ge 1 ] && [ "$1" != "--" ] && [[ "$1" != -* ]]; then
	GODOT_BIN="$1"
	shift
elif [ -n "${GODOT:-}" ]; then
	GODOT_BIN="$GODOT"
elif command -v godot >/dev/null 2>&1; then
	GODOT_BIN="$(command -v godot)"
elif [ -x /home/box/bin/godot ]; then
	GODOT_BIN="/home/box/bin/godot"
else
	echo "runner: godot binary not found (pass path as $1 or set GODOT)"
	exit 1
fi

cd "$(dirname "$0")/.."
LOG="$(mktemp)"
"$GODOT_BIN" --headless --path . --script res://tests/run_tests.gd "$@" >"$LOG" 2>&1
CODE=$?
cat "$LOG" > tests/last_run.txt
STATUS=0
if [ $CODE -ne 0 ]; then
	echo "runner: godot exit code $CODE"
	STATUS=1
fi
if grep -q "SCRIPT ERROR" "$LOG"; then
	echo "runner: SCRIPT ERROR in output:"
	grep -A2 "SCRIPT ERROR" "$LOG" | head -20
	STATUS=1
fi
if ! grep -q "^RESULT: PASS" "$LOG"; then
	echo "runner: no 'RESULT: PASS' line (failure, crash or early exit)"
	STATUS=1
fi
grep -E "^RESULT:|== |FAIL " "$LOG" | head -30
rm -f "$LOG"
exit $STATUS
