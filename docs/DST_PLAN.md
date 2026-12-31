# HEMA — DST Plan (v1 & v2)

Architecture and wave delivery plan for **HEMA**, a TigerBeetle VOPR-style Deterministic Simulation Testing (DST) engine written in **Blood 0.0.28** (`anomalyco/blood`), following `.omp/skills/tigerstyle-blood/SKILL.md`.

> Toolchain: `blood 0.0.28` (`#de7e0ab5`, store vintage `#b6a0044a`), pinned via `toolchain: "0.0.28"` in `workspace.blood` (see `docs/TOOLCHAIN.md`). Earlier notes referencing `jkindrix/blood` GAP-* items are superseded.

---

## 1. Guiding Constraints

1. **Compiler/model fit:** Blood 0.0.28 uses ownership with origins (no lifetime syntax), explicit `mut`/`move` params, `@derive(Copy)` value types, `fails { E }`/`?` errors, and host services via `needs { std.sys.* }` + `provide { ... }`. Core/simulator code uses concrete `&mut` structs, stays single-threaded, and remains host-free.
2. **Single-threaded, tick-driven completion model:** State machines never block or suspend. They take a `StepContext` and emit bounded actions into an `Outbox`; completions arrive through explicit callbacks.
3. **TigerStyle core discipline:**
   - No recursion in `hema/src/` or `hema-sim/src/`; every loop, queue, slab, and retry has a named `MAX` constant.
   - Pre-allocated fixed-capacity slabs/buffers addressed by `u32` slot index; assert `len < MAX`; zero hot-path growth.
   - `assert` remains active (traps on invariant violation); startup `verify_static_invariants()` substitutes for compile-time asserts.
   - Checked arithmetic traps by default; `@overflow(wrap)` only where wrapping is intended; explicit `div_exact`/`div_floor`/`div_ceil`; no `as` casts.
   - Zero floats in PRNG, scheduling, or fault probabilities (integer ticks `u64`, rational `chance(num, den)`).
   - Purity gate: `hema/src/core/` and `hema/src/sim/` have zero `std.sys.*`, `std.os.*`, `std.Unsafe`, `@unsafe`, `LibcIO`, `pthread_*`; `scripts/check_purity.sh` also enforces 0 `blood check` diagnostics and 0 `blood lint` findings across the workspace.
4. **Built-in test tooling:** Blood's `blood test --seeds`, `--fuzz`, `--replay`, `--trace` and `std.Tape` cover unit-level determinism/shrinking; HEMA adds the distributed simulator layer. Optional `verify` package may be added as a test-only dependency later if model-checking helpers help.

---

## 2. Repository Layout

```text
tigerblood/
├── workspace.blood             # members: hema, hema-sim; toolchain "0.0.28"
├── .check_purity.conf          # purity core paths + workspace source roots
├── docs/
│   ├── DST_PLAN.md             # This plan
│   ├── INTEGRATION.md          # Consumer dependency/wiring/verify guide
│   └── TOOLCHAIN.md            # Toolchain pin + purity boundary
├── hema/                       # Pure library package (no main, caps: [])
│   ├── package.blood
│   └── src/
│       ├── core/               # Host-free deterministic state machines
│       │   ├── invariants.blood    # assert_true, div helpers, verify_static_invariants
│       │   └── env.blood           # StepContext, Outbox, SimEvent, EventKind
│       ├── sim/                # VOPR-style DST primitives
│       │   ├── u64_io.blood        # parse_u64 / format_u64
│       │   ├── prng.blood          # SplitMix64, integer probabilities, [v2] SwarmConfig
│       │   ├── events.blood        # Fixed-capacity min-heap EventQueue
│       │   ├── network.blood       # PacketSimulator (u32 slab, drops/dup/reorder/partitions)
│       │   ├── byte_stream.blood   # Deterministic TCP-like byte-stream fault simulator
│       │   ├── storage.blood       # [v2] Crash-consistent SimStorage
│       │   └── clock.blood         # [v2] Per-node clock skew/jumps
│       └── net/               # Non-pure std.sys.Net/Poll test layers
│           ├── byte_stream_net.blood
│           └── byte_stream_poll.blood
├── hema-sim/                   # Executable toy_rsm demo (depends on hema via .Path)
│   ├── package.blood
│   └── src/
│       ├── core/
│       │   └── toy_rsm.blood       # Toy 3-node replicated state machine (Wave 2)
│       └── sim/
│           ├── cluster.blood       # Node lifecycle, clean crash/restart
│           ├── workload.blood      # Positive/negative space client generator
│           ├── checker.blood       # [v3] Online oracle, convergence hash, liveness heal
│           ├── runner.blood        # [v3] Chaos + heal loop
│           └── main.blood          # [v3] CLI: --seed, --ticks-max, --verify-determinism
├── scripts/
│   ├── check_purity.sh         # Host-free core + 0 diagnostics + 0 lint findings
│   └── sweep_seeds.sh          # [v3] Multi-process seed sweeper
└── tests/
    └── regression_seeds.txt    # [v3] Pinned failing seeds
```

---

## 3. DST v1 — Lean Deterministic Simulation Core

**Goal:** Deterministic, compiler-safe simulation engine catching ~80% of distributed state-machine bugs (reordering, drops, duplicates, partitions, clean crash/restart, livelock) before adding storage/clock complexity.

### Wave 1 — Foundation & Toolchain Gate (DONE)
| Slice | Deliverable | Acceptance Criteria | Status |
|---|---|---|---|
| **W1.1 Toolchain & Gates** | Pin Blood 0.0.28; scaffold dirs; `scripts/check_purity.sh`; `hema/src/core/invariants.blood`. | 0 diagnostics, 0 lint findings, purity gate rejects host/unsafe references in core; div helpers and startup invariants tested. | Done (`24d3716f1b`) |
| **W1.2 `u64` I/O & PRNG** | `hema/src/sim/u64_io.blood`; `hema/src/sim/prng.blood` (SplitMix64, `range_u64`, `chance(num, den)`). | Round-trip 0/1/u64.MAX; reject empty/non-digit/overflow; PRNG matches reference vectors; zero floats. | Done (`db428f5a3a`) |
| **W1.3 EventQueue & Env Boundary** | `hema/src/sim/events.blood` min-heap keyed on `(deliver_tick, seq_id)`; `hema/src/core/env.blood` (`StepContext`, `Outbox`, `SimEvent`, `EventKind`). | Same-tick events pop in exact `seq_id` order; capacity overflow traps; zero growth after init. | Done (`a76d7e8056`) |

### Wave 2 — Faulty Network, Cluster & Validation Target (DONE)
| Slice | Deliverable | Acceptance Criteria |
|---|---|---|
| **W2.1 `PacketSimulator`** | `hema/src/sim/network.blood`: pre-allocated `PACKET_POOL_MAX × PACKET_BYTES_MAX` byte slab + `u32` free-list; bounded per-link in-flight cap; drop, duplicate, reorder/variable delay, symmetric partition matrix; PRNG-driven `send`, `complete_delivery`, link open/close. | 0 leaked slots after drain; unit tests prove drop, duplicate, reorder, and symmetric partition isolation/heal; deterministic replay. |
| **W2.2 Cluster, Workload & Toy RSM** | `hema-sim/src/sim/cluster.blood` (`NODES_MAX` slots, clean crash/restart); `hema-sim/src/core/toy_rsm.blood` (3-node replicated register/log); `hema-sim/src/sim/workload.blood` (positive + negative space ops). | Crash wipes node RAM/volatile state while preserving durable state; restart recovers; workload emits valid/boundary/retry and invalid/duplicate/crashed-target ops; `hema/src/` passes purity gate. |

### Wave 3 — Oracle, Liveness, Determinism Gate & Sweeper (DONE)
| Slice | Deliverable | Acceptance Criteria | Status |
|---|---|---|---|
| **W3.1 Online Oracle & Liveness Phase** | `hema-sim/src/sim/checker.blood`: reference oracle checked on every commit/reply; canonical zero-padded state hash; post-chaos heal phase (`HEAL_TICKS_MAX`); `hema-sim/src/sim/runner.blood` wires chaos + heal loop. | Catches injected safety bug (stale/divergent reply) and injected liveness bug (stuck op after heal); asserts 0 leaked slab slots. | Done |
| **W3.2 Replay CLI, Determinism & Sweeper** | `hema-sim/src/sim/main.blood` (`--seed`, `--ticks-max`, `--verify-determinism`), `scripts/sweep_seeds.sh`, `tests/regression_seeds.txt`. | `--verify-determinism` double-run has identical final hash/event count; sweeper runs 1,000+ seeds across cores with 0 failures and prints `FAIL seed=<u64> tick=<u64>` on forced bug. | Done |

**DST v1 status: complete.** CLI binary: `.blood/hema-sim` (`blood build hema_sim.sim.main -o .blood/hema-sim`).

---

## 4. DST v2 — Full VOPR Fault Injection

**Entry gate:** Do not start until DST v1 is green and at least one real protocol/storage state machine runs on v1.

### Wave 4 — Crash-Consistent Storage & Advanced Network/Clock Faults
| Slice | Deliverable | Acceptance Criteria |
|---|---|---|
| **W4.1 Crash-Consistent `SimStorage`** | `hema/src/sim/storage.blood`: per-node fixed sector image separating `fsync`d durable sectors from bounded `DIRTY_WRITES_MAX` buffer; power-loss persists PRNG subset of dirty writes + optional torn writes; out-of-order completions, EIO, misdirected writes, silent bitrot. | Paired checksum asserts before write and after read; tests prove un-fsynced writes can vanish/tear across crash while fsynced writes survive (unless fault injected). |
| **W4.2 Asymmetric Partitions, Bit-Flips & Clock Skew** | Directed `link_open[from][to]` partitioning + wire bit-flips in `hema/src/sim/network.blood`; `hema/src/sim/clock.blood` with per-node offset, drift, step jumps. | Tests prove one-way A→B isolation, wire corruption detection, lease/timeout resilience under clock jumps. |

### Wave 5 — Swarm Testing & Opt-In Hardening
| Slice | Deliverable | Acceptance Criteria |
|---|---|---|
| **W5.1 Swarm Testing (`SimConfig`)** | Derive per-seed fault probability regimes, partition styles, latency shapes, crash rates, cluster size from root `seed: u64` within named `MIN`/`MAX` bounds. | Every seed prints derived `SimConfig` on failure; same seed yields byte-identical `SimConfig` and final hash. |
| **W5.2 Spike: Arena/Linear Hardening** | Evaluate `std.mem.Arena` per-node crash isolation in a `provide` block and `linear` tokens for pool leases/transactions. | Written decision note: adopt only if multi-file `blood check` (0 diagnostics), `blood lint` (0 findings), and 1,000-seed sweep pass with no regressions; otherwise keep explicit `u32` slots. **Decision: not adopted — `region {}` was removed in Blood 0.0.28 and no algebraic effect wrapper syntax exists; see `docs/SPIKE_REGION_EFFECTS.md`.** |

---

## 5. Verification Policy

Every wave closes only when:
1. `blood check` reports 0 diagnostics and `blood lint` reports 0 findings.
2. `scripts/check_purity.sh` passes (host-free core + gates).
3. `blood test` passes all unit tests for the wave.
4. From Wave 3 onward: `--verify-determinism` passes and all seeds in `tests/regression_seeds.txt` replay green.
