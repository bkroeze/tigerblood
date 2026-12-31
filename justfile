# HEMA common commands.
# Uses the Blood 0.0.28 toolchain pinned in workspace.blood.

set shell := ["bash", "-euo", "pipefail", "-c"]

# List available recipes.
default:
    @just --list

# Typecheck the workspace (must report zero diagnostics).
check:
    blood check --json

# Run all lints (must report zero findings).
lint:
    blood lint

# Run the workspace test suite.
test:
    blood test

# Build the toy_rsm demo CLI.
build:
    mkdir -p .blood
    blood build hema_sim.sim.main -o .blood/hema-sim

# Enforce host-free core and zero-diagnostic/zero-lint gates.
purity:
    ./scripts/check_purity.sh

# Run regression seeds and sweep COUNT seeds from START.
sweep count="1000" start="0":
    ./scripts/sweep_seeds.sh {{count}} {{start}}

# Build and run a single seed for up to TICKS ticks.
run seed="1" ticks="120": build
    .blood/hema-sim --seed {{seed}} --ticks-max {{ticks}}

# Replay a single seed with determinism verification.
replay seed ticks="120": build
    .blood/hema-sim --seed {{seed}} --ticks-max {{ticks}} --verify-determinism

# Run all verification gates and a 1000-seed sweep.
verify: check lint test build purity
    SKIP_BUILD=1 ./scripts/sweep_seeds.sh 1000 0

# Remove generated build artifacts.
clean:
    rm -rf .blood
