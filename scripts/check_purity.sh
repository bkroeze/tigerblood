#!/usr/bin/env bash
# Purity and zero-warning gate for HEMA's deterministic core.
#
# Usage: scripts/check_purity.sh [options] [repo-root]
#
# Options:
#   --core <path>       Host-free core path to scan (repeatable; default: src/core)
#   --skip-per-module   Skip the per-module `blood check <file>` pass
#   --config <file>     Repo config file (default: <repo-root>/.check_purity.conf)
#   -h, --help          Show this message
#
# Repo config file (key=value, `#` comments):
#   core=hema/src/core hema/src/sim      # paths scanned for forbidden host/unsafe refs
#   sources=hema/src hema-sim/src        # roots for the per-module check pass
#   skip_per_module=true                 # optional
#
# With no flags or config this preserves the original single-package behavior:
# scan src/core for forbidden host/unsafe references, check every non-test
# module under src, and run workspace/package-wide `blood check --json` and
# `blood lint`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

usage() {
    sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
}

root=""
config_path=""
skip_per_module_flag=0
skip_per_module_set=0
core_cli_set=0
core_cli=()
config_core=()
config_sources=()
sources_set=0
config_skip=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --core)
            if [ "$#" -lt 2 ]; then
                echo "--core requires a path" >&2
                exit 2
            fi
            core_cli+=("$2")
            core_cli_set=1
            shift 2
            ;;
        --core=*)
            core_cli+=("${1#--core=}")
            core_cli_set=1
            shift
            ;;
        --skip-per-module)
            skip_per_module_flag=1
            skip_per_module_set=1
            shift
            ;;
        --config)
            if [ "$#" -lt 2 ]; then
                echo "--config requires a file" >&2
                exit 2
            fi
            config_path="$2"
            shift 2
            ;;
        --config=*)
            config_path="${1#--config=}"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            while [ "$#" -gt 0 ]; do
                if [ -n "$root" ]; then
                    echo "unexpected argument: $1" >&2
                    exit 2
                fi
                root="$1"
                shift
            done
            ;;
        -*)
            echo "unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            if [ -n "$root" ]; then
                echo "unexpected argument: $1" >&2
                exit 2
            fi
            root="$1"
            shift
            ;;
    esac
done

ROOT="${root:-$DEFAULT_ROOT}"
if [ ! -d "$ROOT" ]; then
    echo "repo root not found: $ROOT" >&2
    exit 2
fi
cd "$ROOT"

if [ -z "$config_path" ]; then
    if [ -f "$ROOT/.check_purity.conf" ]; then
        config_path="$ROOT/.check_purity.conf"
    fi
elif [ ! -f "$config_path" ]; then
    echo "config file not found: $config_path" >&2
    exit 2
fi

if [ -n "$config_path" ]; then
    while IFS= read -r raw || [ -n "$raw" ]; do
        line="${raw%%#*}"
        line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [ -z "$line" ] && continue
        if [ "${line#*=}" = "$line" ]; then
            echo "config: ignoring malformed line: $line" >&2
            continue
        fi
        key="$(printf '%s' "${line%%=*}" | sed -e 's/[[:space:]]*$//')"
        value="$(printf '%s' "${line#*=}" | sed -e 's/^[[:space:]]*//')"
        case "$key" in
            core)
                vals=()
                read -r -a vals <<< "$value"
                if [ "${#vals[@]}" -gt 0 ]; then
                    config_core+=("${vals[@]}")
                fi
                ;;
            sources)
                vals=()
                read -r -a vals <<< "$value"
                if [ "${#vals[@]}" -gt 0 ]; then
                    config_sources+=("${vals[@]}")
                fi
                sources_set=1
                ;;
            skip_per_module)
                case "$value" in
                    true|1|yes) config_skip=1 ;;
                    false|0|no) config_skip=0 ;;
                    *)
                        echo "config: invalid skip_per_module value: $value" >&2
                        exit 2
                        ;;
                esac
                ;;
            *)
                echo "config: unknown key: $key" >&2
                exit 2
                ;;
        esac
    done < "$config_path"
fi

core_paths=()
if [ "$core_cli_set" -eq 1 ]; then
    core_paths=("${core_cli[@]}")
elif [ "${#config_core[@]}" -gt 0 ]; then
    core_paths=("${config_core[@]}")
else
    core_paths=("src/core")
fi

source_roots=()
if [ "$sources_set" -eq 1 ]; then
    source_roots=("${config_sources[@]}")
else
    source_roots=("src")
fi

skip_per_module=0
if [ "$skip_per_module_set" -eq 1 ]; then
    skip_per_module="$skip_per_module_flag"
elif [ -n "$config_skip" ]; then
    skip_per_module="$config_skip"
fi

FORBIDDEN='std\.sys\.|std\.os\.|std\.Unsafe|@unsafe|LibcIO|pthread_'
status=0

scan_file() {
    local file="$1"
    local matches
    if matches=$(grep -nE "$FORBIDDEN" "$file" || true); then
        if [ -n "$matches" ]; then
            echo "purity violation in $file:" >&2
            echo "$matches" >&2
            status=1
        fi
    fi
}

# 1. Host-free core: no host services, OS calls, FFI/unsafe, or stdio.
for core_path in "${core_paths[@]}"; do
    if [ -d "$core_path" ]; then
        while IFS= read -r -d '' file; do
            scan_file "$file"
        done < <(find "$core_path" -type f -name '*.blood' -print0 | sort -z)
    elif [ -f "$core_path" ]; then
        scan_file "$core_path"
    else
        echo "purity core path not found: $core_path" >&2
        status=1
    fi
done

# 2. Zero diagnostics across the package/workspace.
check_rc=0
report=$(blood check --json) || check_rc=$?
if command -v jq >/dev/null 2>&1; then
    if printf '%s' "$report" | jq -e '.ok == true and ((.diagnostics // []) | length) == 0' >/dev/null 2>&1; then
        if [ "$check_rc" -ne 0 ]; then
            echo "blood check exited $check_rc despite a clean JSON report" >&2
            status=1
        fi
    else
        echo "blood check reported diagnostics (exit $check_rc):" >&2
        printf '%s\n' "$report" | jq '.diagnostics' >&2 2>/dev/null || printf '%s\n' "$report" >&2
        status=1
    fi
else
    if [ "$check_rc" -ne 0 ]; then
        echo "blood check failed (exit $check_rc)" >&2
        status=1
    fi
    if [ -n "$report" ] && ! printf '%s' "$report" | grep -q '"ok": *true'; then
        echo "blood check did not report ok: $report" >&2
        status=1
    fi
fi

if [ "$skip_per_module" -eq 0 ]; then
    for source_root in "${source_roots[@]}"; do
        if [ ! -d "$source_root" ]; then
            if [ "$sources_set" -eq 1 ]; then
                echo "source root not found: $source_root" >&2
                status=1
            fi
            continue
        fi
        while IFS= read -r -d '' file; do
            if ! blood check "$file" >/dev/null; then
                echo "per-module blood check failed: $file" >&2
                status=1
            fi
        done < <(find "$source_root" -type f -name '*.blood' ! -name '*_tests.blood' -print0 | sort -z)
    done
fi

# 3. Zero lint findings (including advice-level items; advice-only runs exit 0).
lint_rc=0
lint_out=$(blood lint 2>&1) || lint_rc=$?
printf '%s\n' "$lint_out"
if [ "$lint_rc" -ne 0 ] || ! printf '%s\n' "$lint_out" | grep -q '^ok: 0 lint findings$'; then
    echo "blood lint gate failed (exit $lint_rc): expected 'ok: 0 lint findings'" >&2
    status=1
fi

if [ "$status" -eq 0 ]; then
    echo "purity gate ok: 0 forbidden core references, 0 diagnostics, 0 lint findings"
fi
exit "$status"
