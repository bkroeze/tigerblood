#!/usr/bin/env bash
# Multi-core seed sweeper for HEMA DST v1.
# Usage: scripts/sweep_seeds.sh [COUNT=1000] [START=0]
# Env: TICKS (default 120), JOBS (default nproc), SKIP_BUILD=1
set -euo pipefail

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$ROOT"

COUNT="${1:-1000}"
START="${2:-0}"
TICKS="${TICKS:-120}"
JOBS="${JOBS:-$(nproc)}"
BIN="${BIN:-$ROOT/.blood/hema-sim}"
REGRESSION="$ROOT/tests/regression_seeds.txt"
export TICKS

if [ "${SKIP_BUILD:-0}" != "1" ] || [ ! -x "$BIN" ]; then
    mkdir -p "$(dirname "$BIN")"
    blood build hema_sim.sim.main -o "$BIN" >/dev/null
fi

if [ -f "$REGRESSION" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
        seed="${line%%#*}"
        seed="$(printf '%s' "$seed" | tr -d '[:space:]')"
        [ -z "$seed" ] && continue
        if ! "$BIN" --seed "$seed" --ticks-max "$TICKS" --verify-determinism >/dev/null 2>&1; then
            echo "regression seed failed: $seed" >&2
            "$BIN" --seed "$seed" --ticks-max "$TICKS" --verify-determinism >&2 || true
            exit 1
        fi
    done < "$REGRESSION"
fi

if [ "$COUNT" -gt 0 ]; then
    LAST=$((START + COUNT - 1))
    if ! seq "$START" "$LAST" | xargs -P "$JOBS" -n 1 bash -c '
        seed="$1"
        bin="$0"
        out=$("$bin" --seed "$seed" --ticks-max "$TICKS" 2>&1)
        rc=$?
        if [ "$rc" -ne 0 ]; then
            printf "%s\n" "$out" >&2
            echo "SWEEP FAIL seed=$seed exit=$rc" >&2
            exit 1
        fi
    ' "$BIN"; then
        echo "sweep failed (range $START..$LAST)" >&2
        exit 1
    fi
fi

echo "sweep ok: $COUNT seeds from $START (ticks=$TICKS, jobs=$JOBS, bin=$BIN)"
