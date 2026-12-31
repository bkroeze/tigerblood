<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/hema-tigerblood.svg">
    <source media="(prefers-color-scheme: light)" srcset="images/hema-tigerblood-light.svg">
    <img src="images/hema-tigerblood-light.svg" alt="HEMA — Tigerblood" width="100%">
  </picture>
</p>

# <img src="images/tigerblood.svg" alt="Tigerblood icon" width="32"> HEMA — Deterministic Simulation Testing in Blood

HEMA is a TigerBeetle-inspired deterministic simulation testing (DST) engine written in
[Blood](https://github.com/anomalyco/blood) 0.0.28. It provides a host-free pure simulation
library (`hema`) and a small replicated-register demo/CLI (`hema-sim`) that exercises
seeded fault injection, crash/restart recovery, storage faults, clock skew, and swarm-style
regime exploration.

## Credit & Upstream Idea

HEMA borrows its engineering discipline and VOPR-style deterministic simulation approach
from **TigerBeetle**. The upstream style guide is
[TigerBeetle's `TIGER_STYLE.md`](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md).

The core ideas — assertion-dense code, bounded resource use, deterministic testing,
crash-consistency, and simulation-first validation — come from that work. HEMA is an
independent Blood implementation and is not affiliated with TigerBeetle.

## Blood vs. Go: Design Decisions

Blood 0.0.28 is not Go, so several TigerStyle implementation choices are adapted to the
language instead of copied literally:

- **Explicit ownership, not garbage-collected references.** Values move by default and
  copy only with `@derive(Copy)`. Mutable operations take explicit `mut` at the call site
  and parameters. Fixed-capacity slabs and `u32` slot indices replace Go slices/maps in
  hot paths; allocation and growth stay outside the deterministic core.
- **No recursion, no unbounded loops.** Blood totality requirements mean every retry,
  queue, and slab has a named `MAX` constant and a bounded loop. Checked arithmetic traps
  by default; there are no `as` casts, and division uses explicit `div_floor`/`div_ceil`
  helpers. `@overflow(wrap)` is used only where wrapping is intentional.
- **No floats in deterministic logic.** PRNG (`SplitMix64`), scheduling, storage, and
  fault probabilities are integer-only (`u64` ticks, rational `chance(num, den)`).
- **Single-threaded, tick-driven state machines.** Blood pure code has no goroutines or
  implicit async runtime. State machines take a `StepContext` and emit bounded actions
  into an `Outbox`; completions arrive through explicit callbacks. Deterministic ordering
  removes goroutine scheduling and map-iteration nondeterminism.
- **Static service effects instead of Go interfaces/goroutines.** Host capabilities are
  isolated behind `needs { std.sys.* }` and `provide { ... }` at executable roots and test
  layers. The `hema` library has runtime `caps: []`; `hema/src/core` and `hema/src/sim`
  are enforced host-free by `scripts/check_purity.sh`.
- **Errors are typed effects.** APIs use `fails { E }` with `?` propagation rather than
  Go's `error` returns and panics. Invariants use `assert` traps and startup
  `verify_static_invariants()`.
- **No `region {}` / algebraic-effect wrappers.** Blood 0.0.28 removed `region { .. }`
  (lexical `provide { std.mem.Arena }` is not runtime crash isolation) and exposes static
  service layers rather than algebraic-effect handlers. HEMA therefore keeps the explicit
  `&mut Env` / concrete-struct simulator boundary; see
  [`docs/SPIKE_REGION_EFFECTS.md`](docs/SPIKE_REGION_EFFECTS.md).
- **Test tooling uses Blood's runtime.** Deterministic tests use `blood test --seeds`,
  `--replay`, `--fuzz`, `std.Tape`, and the optional `pkg/verify` package, combined with
  HEMA's `ByteStreamSim`/`ByteStreamPoll`/`ByteStreamNet` and `Clock.Test` layers.

## Documentation

- [`docs/DST_PLAN.md`](docs/DST_PLAN.md) — architecture, DST v1/v2 waves, fault model,
  acceptance criteria, and verification policy.
- [`docs/TOOLCHAIN.md`](docs/TOOLCHAIN.md) — Blood 0.0.28 pin, purity boundary, and
  direct build/test commands.
- [`docs/INTEGRATION.md`](docs/INTEGRATION.md) — consuming `hema` from another Blood
  workspace, `.Path` dependency requirements, deterministic test layers, and `pkg/verify`
  composition.
- [`docs/SPIKE_REGION_EFFECTS.md`](docs/SPIKE_REGION_EFFECTS.md) — decision record for
  keeping explicit `&mut Env` over removed `region {}`/effect-wrapper approaches.

## Repository Layout

```text
tigerblood/
├── workspace.blood          # members: hema, hema-sim; toolchain pin 0.0.28
├── justfile                 # common check/test/build/sweep commands
├── hema/                    # pure library package (caps: [])
│   └── src/
│       ├── core/            # invariants, StepContext, Outbox, SimEvent
│       ├── sim/             # PRNG, u64 I/O, EventQueue, PacketSimulator,
│       │                    # ByteStreamSim, SimStorage, SimClock, SimConfig
│       └── net/             # ByteStreamPoll / ByteStreamNet test layers
├── hema-sim/                # executable toy_rsm demo (depends on hema)
│   └── src/
│       ├── core/            # toy replicated state machine
│       └── sim/             # cluster, workload, oracle, runner, main CLI
├── scripts/
│   ├── check_purity.sh      # host-free core + check/lint gate
│   └── sweep_seeds.sh       # regression seeds + multi-core seed sweep
├── tests/regression_seeds.txt
└── docs/
```

## Quick Start

Prerequisites: Blood `0.0.28` (pinned in `workspace.blood`). [`just`](https://just.systems/)
is optional; every recipe wraps a direct command you can run yourself.

```sh
just verify          # check + lint + test + build + purity + 1000-seed sweep
just check           # blood check --json
just lint            # blood lint
just test            # blood test
just build           # build .blood/hema-sim
just purity          # host-free core + zero-diagnostic/zero-lint gate
just sweep 1000 0    # sweep 1000 seeds starting at 0
just run 7 120       # build and run seed 7 for up to 120 ticks
just replay 7 120    # same with --verify-determinism
```

Direct equivalents when not using `just`:

```sh
blood check --json
blood lint
blood test
blood build hema_sim.sim.main -o .blood/hema-sim
./scripts/check_purity.sh
./scripts/sweep_seeds.sh 1000 0
```

The demo CLI supports `--seed <u64>`, `--ticks-max <u64>`, and
`--verify-determinism`. Failures print
`FAIL seed=<u64> tick=<u64> violation=<...> config=<SimConfig {...}>` and exit non-zero;
the derived swarm configuration is included so a failing seed can be reproduced directly.

## Using HEMA in Other Blood Projects

`hema` is a pure library package (`caps: []`) with deterministic simulator primitives and
optional test layers. A consumer workspace can depend on it with a `.Path` dependency when
both packages are members of one common workspace root; see
[`docs/INTEGRATION.md`](docs/INTEGRATION.md) for the manifest, capability grant
(`test_caps: [.Clock, .Net]`), layer wiring, and `pkg/verify` examples. The library is
consumed this way by sibling Blood projects such as `blood-gnats`.

## Verification Status

The workspace is expected to stay green under all of:

- `blood check --json`: 0 diagnostics
- `blood lint`: `ok: 0 lint findings`
- `blood test`: 69/69 tests passing
- `./scripts/check_purity.sh`: 0 forbidden core references, 0 diagnostics, 0 lint findings
- `./scripts/sweep_seeds.sh 1000 0`: 1000 seeds, 0 failures

## License

MIT License — Copyright (c) 2026 Bruce Kroeze <bkroeze@gmail.com>. See [`LICENSE`](LICENSE).
