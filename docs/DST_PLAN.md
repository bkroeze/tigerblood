# HEMA — DST Plan (v1 & v2)

Architecture and wave-by-wave delivery plan for **HEMA**, a TigerBeetle VOPR-style Deterministic Simulation Testing (DST) engine in Blood (`jkindrix/blood`), following `.omp/skills/tigerstyle-blood/SKILL.md`.

---

## 1. Guiding Constraints

1. **Compiler-safe subset first:** Blood's 103K-line self-hosted compiler uses **0 algebraic effects, 0 `linear` types, and 0 `region {}` blocks**. DST v1 stays 100% inside the battle-tested subset (`struct`, `enum`, `fn`, `impl`, `match`, `Vec`, closures, explicit `&mut` structs). Effects and per-node `region {}` crash isolation are deferred to an isolated v2 spike.
2. **Single-threaded, tick-driven completion model:** State machines never block or suspend. They take `&StepContext` and write outbound actions to a bounded `&mut Outbox`, receiving completions via `on_packet` / `on_disk_complete` / `on_tick`.
3. **TigerStyle core discipline:**
   - No recursion in `src/core/` or `src/sim/`; every loop, queue, slab, and retry has a named `MAX` constant.
   - Pre-allocated fixed-capacity slabs addressed by `u32` slot index (zero hot-path growth; avoids `GAP-19` `&vec[i]` copy semantics).
   - Assertions stay **ON** in production/simulation builds; startup `verify_static_invariants()` substitutes for `comptime assert`.
   - Zero floats in PRNG, scheduling, or fault probabilities (use integer ticks `u64` and rational `chance(num, den)`).
   - Zero raw `print*` / `LibcIO` / `pthread_*` / `@unsafe` in `src/core/` (`GAP-17` purity gate).
   - Zero warnings from `blood check` on every module individually (`GAP-16`).

---

## 2. Repository Layout

```text
tigerblood/
├── docs/
│   └── DST_PLAN.md              # This plan
├── src/
│   ├── core/                    # Pure, deterministic state machines (no OS I/O)
│   │   ├── invariants.blood     # assert_true, div_exact/floor/ceil, verify_static_invariants
│   │   ├── env.blood            # StepContext, Outbox, completion/event types
│   │   └── toy_rsm.blood        # v1 validation target: 3-node replicated log/counter
│   ├── prod/                    # Real OS adapters (FFI bridges; outside DST core)
│   └── sim/                     # VOPR-style DST engine
│       ├── u64_io.blood         # Pure-Blood parse_u64 / format_u64 (avoids GAP-12 print_u64)
│       ├── prng.blood           # SplitMix64/xoshiro256**, integer probabilities, [v2] SwarmConfig
│       ├── events.blood         # Fixed-capacity min-heap keyed on (deliver_tick, seq_id)
│       ├── network.blood        # PacketSimulator (u32 slab, drops/dup/reorder/partitions)
│       ├── storage.blood        # [v2] SimStorage (durable vs dirty writes, torn writes, bitrot)
│       ├── clock.blood          # [v2] Per-node clock skew, drift, and step jumps
│       ├── cluster.blood        # Node slots, in-place init, crash/restart lifecycle
│       ├── workload.blood       # Positive-space + negative-space client generator
│       ├── checker.blood        # Online reference oracle, convergence hash, liveness heal phase
│       └── main.blood           # CLI: --seed, --ticks-max, --verify-determinism
├── scripts/
│   ├── check_purity.sh          # Static gate: no print*/LibcIO/@unsafe in src/core/, 0 warnings
│   └── sweep_seeds.sh           # Multi-process seed sweeper across CPU cores
└── tests/
    └── regression_seeds.txt     # Pinned failing seeds replayed on every commit
```

---

## 3. DST v1 — Lean Deterministic Simulation Core

**Goal:** Ship a fast, 100% deterministic, compiler-safe simulation engine that catches ~80% of distributed state-machine bugs (reordering, drops, duplicates, partitions, clean crash/restart, livelock) and proves end-to-end determinism before adding storage/clock complexity.

### Wave 1 — Foundation & Toolchain Gate
| Slice | Deliverable | Acceptance Criteria |
|---|---|---|
| **W1.1 Toolchain & Gates** | Pin `jkindrix/blood` selfhost commit + LLVM 18; scaffold directories; `scripts/check_purity.sh`; `src/core/invariants.blood`. | `blood check` passes with **0 warnings** per module (`GAP-16`); purity script rejects `print*`/`LibcIO`/`@unsafe` in `src/core/` (`GAP-17`); `verify_static_invariants()` and integer division helpers pass unit tests. |
| **W1.2 `u64` I/O & PRNG** | `src/sim/u64_io.blood` (`parse_u64`/`format_u64`); `src/sim/prng.blood` (SplitMix64/xoshiro256**, `range_u64`, `chance(num, den)`). | Parses/formats `0`, `1`, `u64::MAX`, rejects overflow/non-digits; PRNG matches known test vectors; zero floats; compiles without unlinked `GAP-12` builtins. |
| **W1.3 Event Queue & Env Boundary** | `src/sim/events.blood` (fixed min-heap `EVENT_QUEUE_MAX` keyed on `(deliver_tick, seq_id)`); `src/core/env.blood` (`StepContext`, `Outbox`, event enum). | Deterministic tie-breaking via `seq_id`; panics cleanly on capacity overflow; zero dynamic growth after `init`. |

### Wave 2 — Faulty Network, Cluster & Validation Target
| Slice | Deliverable | Acceptance Criteria |
|---|---|---|
| **W2.1 `PacketSimulator`** | `src/sim/network.blood`: pre-allocated `PACKET_POOL_MAX × PACKET_BYTES_MAX` slab indexed by `u32` + free-list; per-link in-flight cap; drop, duplicate, reorder, variable delay, symmetric partition matrix. | Zero `&vec[i]` aliasing (`GAP-19`); zero slot leaks when drained; unit tests prove drops, duplicates, reordering, and partition isolation/healing. |
| **W2.2 Cluster, Workload & Toy RSM** | `src/sim/cluster.blood` (`NODES_MAX` in-place init, clean crash/restart), `src/sim/workload.blood` (positive + negative space ops), `src/core/toy_rsm.blood` (3-node replicated log/counter). | Crash wipes node RAM and cancels in-flight RAM state; restart recovers durable state; workload emits valid, boundary, retry, and malformed requests. |

### Wave 3 — Oracle, Liveness, Determinism Gate & Sweeper
| Slice | Deliverable | Acceptance Criteria |
|---|---|---|
| **W3.1 Online Oracle & Liveness Phase** | `src/sim/checker.blood`: reference state-machine oracle checked on every commit/reply; canonical zero-padded state hash; post-chaos heal phase (`HEAL_TICKS_MAX`). | Catches injected safety bug (stale/divergent reply) and injected liveness bug (stuck op after heal); asserts 0 leaked slab slots at end of run. |
| **W3.2 Replay CLI, Determinism & Sweeper** | `src/sim/main.blood` (`--seed`, `--ticks-max`, `--verify-determinism`), `scripts/sweep_seeds.sh`, `tests/regression_seeds.txt`. | `--verify-determinism` runs same seed twice and asserts identical final hash & event count; sweeper runs 1,000+ seeds across cores with 0 failures and prints `FAIL seed=<u64> tick=<u64>` on forced bug. |

---

## 4. DST v2 — Full VOPR Fault Injection

**Entry Gate:** Do not start v2 until DST v1 is green and at least one real protocol/storage state machine is running on v1.

### Wave 4 — Crash-Consistent Storage & Advanced Network/Clock Faults
| Slice | Deliverable | Acceptance Criteria |
|---|---|---|
| **W4.1 Crash-Consistent `SimStorage`** | `src/sim/storage.blood`: per-node fixed sector image separating `fsync`d durable sectors from bounded `DIRTY_WRITES_MAX` buffer; power-loss persists PRNG subset of dirty writes + optional half-sector torn writes; out-of-order completions, EIO, misdirected writes, silent bitrot. | Paired checksum assertions before write and after read; tests prove un-fsynced writes can vanish or tear across crash while fsynced writes survive (unless bitrot/EIO injected). |
| **W4.2 Asymmetric Partitions, Bit-Flips & Clock Skew** | Directed `link_open[from][to]` partition faults + optional wire bit-flips in `network.blood`; `src/sim/clock.blood` with per-node offset, drift, and step jumps. | Tests prove one-way A→B isolation without blocking B→A, wire corruption detection, and lease/timeout resilience under forward/backward clock jumps. |

### Wave 5 — Swarm Testing & Opt-In Blood Pillar Hardening
| Slice | Deliverable | Acceptance Criteria |
|---|---|---|
| **W5.1 Swarm Testing (`SimConfig`)** | Derive per-seed fault probability regimes, partition styles, latency shapes, crash rates, and cluster sizes from root `seed: u64` within named `MIN`/`MAX` bounds. | Every seed prints its derived `SimConfig` on failure; two runs with the same seed produce identical `SimConfig` and final hash. |
| **W5.2 Spike: Region Crash Isolation & Effect Wrappers** | Isolated evaluation of per-node `region {}` destruction on crash (generational dangling-ref detection) and optional `GAP-15`-safe algebraic effect wrappers. | Written decision record: adopt only if multi-file `blood check` (0 warnings), `blood build`, and 1,000-seed sweep pass with zero compiler/runtime regressions; otherwise keep `&mut Env` as permanent design. |

---

## 5. Verification Policy

Every wave closes only when:
1. `scripts/check_purity.sh` passes (0 warnings across all modules, 0 forbidden I/O/`@unsafe` in `src/core/`).
2. Unit tests for the new module(s) pass.
3. From Wave 3 onward: `--verify-determinism` passes and all seeds in `tests/regression_seeds.txt` replay green.
