#!/usr/bin/env bash
# Purity and zero-warning gate for HEMA's deterministic core.
# Usage: scripts/check_purity.sh [repo-root]
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$ROOT"

FORBIDDEN='std\.sys\.|std\.os\.|std\.Unsafe|@unsafe|LibcIO|pthread_'
status=0

# 1. Host-free core: no host services, OS calls, FFI/unsafe, or stdio.
while IFS= read -r -d '' file; do
    if matches=$(grep -nE "$FORBIDDEN" "$file" || true) && [ -n "$matches" ]; then
        echo "purity violation in $file:" >&2
        echo "$matches" >&2
        status=1
    fi
done < <(find src/core -type f -name '*.blood' -print0 | sort -z)

# 2. Zero diagnostics across the package, plus per-module checks.
if command -v jq >/dev/null 2>&1; then
    report=$(blood check --json)
    if ! printf '%s' "$report" | jq -e '.ok == true and ((.diagnostics // []) | length) == 0' >/dev/null; then
        echo "blood check reported diagnostics:" >&2
        printf '%s\n' "$report" | jq '.diagnostics' >&2
        status=1
    fi
else
    if ! blood check; then
        status=1
    fi
fi

while IFS= read -r file; do
    if ! blood check "$file" >/dev/null; then
        echo "per-module blood check failed: $file" >&2
        status=1
    fi
done < <(find src -type f -name '*.blood' ! -name '*_tests.blood' | sort)

# 3. Zero lint findings (including advice-level items).
lint_out=$(blood lint 2>&1) || status=1
printf '%s\n' "$lint_out"
if ! printf '%s\n' "$lint_out" | grep -q '^ok: 0 lint findings$'; then
    status=1
fi

if [ "$status" -eq 0 ]; then
    echo "purity gate ok: 0 forbidden core references, 0 diagnostics, 0 lint findings"
fi
exit "$status"
