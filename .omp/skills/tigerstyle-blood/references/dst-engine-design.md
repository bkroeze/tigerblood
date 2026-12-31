# Designing HEMA: A VOPR-Class DST Engine in Blood 0.0.28

HEMA is a TigerBeetle VOPR-style Deterministic Simulation Testing (DST) engine written in Blood 0.0.28 (`anomalyco/blood`) against the pinned toolchain in `package.blood` (`toolchain: "0.0.28"`). See `docs/DST_PLAN.md` for delivery waves and current status.

---

## 1. Core Architectural Principle

Run the **exact production state machine** inside a single-threaded, seed-driven discrete-event simulator using TigerBeetle's completion-based, tick-driven model:
- State machines never block or suspend. They read a `StepContext` and emit bounded outbound actions into an `Outbox`; completions arrive through explicit callbacks (`on_packet`, `on_tick`).
- A single simulator loop advances logical `tick: u64`, pops due events from a deterministic min-heap ordered by `(deliver_tick, seq_id)`, and runs safety/liveness checks continuously.
- Determinism comes from: seeded `Prng` (SplitMix64, integer-only), integer ticks and rational probabilities (no floats), fixed slab ordering, canonical zero-padded state hashing, and strict `(tick, seq)` event ordering.

### Boundary Choice: `&mut` Structs First, Host Services Only at Roots

Blood 0.0.28 has no effect handlers to thread; it uses ownership with explicit `mut`/`move` and optional host services (`needs { std.sys.* }` + `provide { ... }`). Default for core/simulator boundaries:
- `StepContext`, `Outbox`, `EventQueue`, `PacketSimulator` are concrete structs passed explicitly (`&mut` via Blood's `mut` params). Cheap, direct, testable in unit tests.
- Host capabilities (`std.sys.Fs`, `Clock`, `Net`, `Poll`, `Random`, `Stdio`) appear only in `src/prod/` adapters or CLI entry points via `needs`/`provide`. Tests bind deterministic layers (`MemFs`, `Clock.Test`, `Poll.Test`, `Random.Fixed`, `Stdio.Capture` — avoid `Clock.Fixed` in deadline loops since `now()` stays `0`).
- `src/core/` stays host-free. `scripts/check_purity.sh` enforces zero references to `std.sys.*`, `std.os.*`, `std.Unsafe`, `@unsafe`, `LibcIO`, `pthread_*`.

### Relationship to Blood's Built-in Testing

Blood 0.0.28 already provides deterministic test infrastructure: `test "name" (seed: u64, mut t: std.Tape)` with `--seeds START:COUNT`, `--fuzz`, `--replay TOKEN`, `--trace`, plus the optional `verify` package (`verify.property`, `verify.Model`, `verify.simulate`). HEMA complements this:
- Use `blood test --seeds/--fuzz/--replay` for unit-level determinism, shrinking, and property checks of `Prng`, `EventQueue`, and `PacketSimulator`.
- Use HEMA's tick-driven simulator for multi-node distributed fault injection (network partitions, drops/reordering, crashes, storage faults, liveness heal phases) that the single-process test tape does not model.
- Wave 3 can adopt `verify`-style model/oracle patterns; no external dependency is required for DST v1.

---

## 2. Staged Engine Plan: DST v1 (Current) vs. DST v2 (Deferred)

Build **DST v1** first — small, compiler-safe, catches ~80% of distributed state-machine bugs. Add **DST v2** faults only once a real storage or consensus protocol runs cleanly on v1.

### DST v1 — Lean Core

1. **Deterministic PRNG (`src/sim/prng.blood`) — delivered:** SplitMix64 (`u64` state, `@derive(Copy)`), `next_u64`, rejection-sampled `range_u64(min, max)`, integer `chance(num: u32, den: u32)`.
2. **Virtual Clock & Event Queue (`src/sim/events.blood`) — delivered:** monotonic `tick: u64`, fixed-capacity binary min-heap (`EVENT_QUEUE_MAX`) ordered by `(deliver_tick, seq_id)`; events `PacketDeliver`, `NodeCrash`, `NodeRestart`, `PartitionUpdate`, `ClientRequest` (`hema.core.SimEvent`).
3. **Faulty Network (`src/sim/network.blood`) — Wave 2:** pre-allocated packet slab (`PACKET_POOL_MAX` × `PACKET_BYTES_MAX`) addressed by `u32` slot + free-list; core faults: drop, duplicate, reorder/variable delay, symmetric partitions; bounded per-link in-flight queue.
4. **Cluster, Crash/Restart & Workload (`src/sim/cluster.blood`, `src/sim/workload.blood`, `src/core/toy_rsm.blood`) — Wave 2:** fixed `NODES_MAX` slots, in-place `NodeState`, clean crash (wipes RAM/volatile state, keeps durable state) + restart; PRNG workload covering positive space (valid, boundary, retries) and negative space (invalid, duplicates, crashed targets); toy 3-node replicated register/log state machine.
5. **Online Oracle & Liveness Phase (`src/sim/checker.blood`) — Wave 3:** reference state-machine oracle checked on every commit/reply; canonical zero-padded hash equality across caught-up replicas; post-chaos heal phase (`HEAL_TICKS_MAX`) asserting pending valid ops complete, replicas converge, and zero slab slots leaked.
6. **Seed Replay & Determinism Gate (`src/sim/main.blood`, `scripts/sweep_seeds.sh`, `tests/regression_seeds.txt`) — Wave 3:** CLI `--seed <u64>`, `--ticks-max <u64>`, `--verify-determinism` (double-run identical final hash/event count); pure-Blood `format_u64` for `FAIL seed=<u64> tick=<u64>`; multi-process seed sweeper across cores; pinned failing seeds replayed in CI.

### DST v2 — Full VOPR Faults (Deferred)

Add incrementally when a real protocol exercising durability/leases runs on v1:
- **Crash-consistent `SimStorage` (`src/sim/storage.blood`):** per-node fixed sector image separating `fsync`d durable sectors from bounded `DIRTY_WRITES_MAX` buffer; power-loss crash persists PRNG-selected dirty subset + optional half-sector torn writes; out-of-order completions, EIO, misdirected writes, silent bitrot.
- **Asymmetric partitions, wire bit-flips, and per-node clock skew (`src/sim/clock.blood`):** directed open/closed links, corruption via flags/checksums, clock offset/drift/step jumps.
- **VOPR swarm testing (`SimConfig`):** derive randomized per-seed fault probability regimes within named `MIN`/`MAX` bounds; print the derived config on failure.
- **Optional spike:** evaluate `std.mem.Arena` per-node allocation in a `provide { std.mem.Arena }` block for crash isolation, and `linear` transaction/pool tokens for must-release resources. Adopt only if multi-file `blood check` (0 diagnostics), `blood lint` (0 findings), and a 1,000-seed sweep pass with no regressions.

---

## 3. Recommended Repository Layout for HEMA (`tigerblood`)

```text
tigerblood/
├── package.blood               # name "hema", toolchain "0.0.28"
├── docs/
│   ├── DST_PLAN.md             # Wave plan + status
│   └── TOOLCHAIN.md            # Pinned compiler + purity boundary
├── src/
│   ├── core/                   # Host-free deterministic state machines
│   │   ├── invariants.blood    # assert_true, div helpers, verify_static_invariants
│   │   ├── env.blood           # StepContext, Outbox, SimEvent, EventKind
│   │   └── toy_rsm.blood       # Toy 3-node replicated state machine (Wave 2)
│   ├── prod/                   # Real OS adapters (FFI/services; outside DST core)
│   └── sim/                    # DST engine
│       ├── u64_io.blood        # parse_u64 / format_u64
│       ├── prng.blood          # SplitMix64, integer probabilities
│       ├── events.blood        # Fixed-capacity min-heap EventQueue
│       ├── network.blood       # PacketSimulator (Wave 2)
│       ├── cluster.blood       # Cluster crash/restart lifecycle (Wave 2)
│       ├── workload.blood      # Positive/negative client workload (Wave 2)
│       ├── storage.blood       # [v2] SimStorage
│       ├── clock.blood         # [v2] Clock skew/jumps
│       ├── checker.blood       # [v3] Oracle, convergence hash, heal phase
│       └── main.blood          # [v3] CLI: --seed, --ticks-max, --verify-determinism
├── scripts/
│   ├── check_purity.sh         # Host-free core + 0 diagnostics + 0 lint findings
│   └── sweep_seeds.sh          # Multi-process seed sweeper (Wave 3)
└── tests/
    └── regression_seeds.txt    # Pinned failing seeds (Wave 3)
```

---

## 4. Blood 0.0.28 Prerequisites & Milestones

1. **Toolchain pin & gates — delivered (Wave 1.1):** `toolchain: "0.0.28"` in `package.blood`, `docs/TOOLCHAIN.md`, `scripts/check_purity.sh`, `src/core/invariants.blood`.
2. **Pure-Blood I/O + PRNG — delivered (Wave 1.2):** `parse_u64`/`format_u64` (no host stdio), SplitMix64 with published reference vectors and integer probabilities.
3. **EventQueue + boundary — delivered (Wave 1.3):** `(deliver_tick, seq_id)` deterministic min-heap, `StepContext`/`Outbox`/`SimEvent`.
4. **Faulty Network + Toy RSM — delivered (Wave 2):** `PacketSimulator` (slab, free-list, drops/dups/reorder/symmetric partitions), `Cluster` clean crash/restart, `Workload`, `toy_rsm`.
5. **Oracle + Liveness + Replay — delivered (Wave 3):** `checker.blood` oracle/convergence/heal, `runner.blood` chaos+heal loop, `main.blood` CLI + `--verify-determinism`, `sweep_seeds.sh`, `tests/regression_seeds.txt`.
6. **DST v2 — later:** `SimStorage`, asymmetric partitions/bit-flips, clock skew, swarm `SimConfig`, optional arena/linear spike.
