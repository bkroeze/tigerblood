# Designing HEMA: A VOPR-Class DST Engine in Blood

This document specifies the architecture, effect boundaries, fault models, checkers, and compiler prerequisites needed to build **HEMA**, a TigerBeetle VOPR-style Deterministic Simulation Testing (DST) engine in Blood (repo: `tigerblood`).

---

## 1. Core Architectural Principle

Run the **exact production state machine** inside a single-threaded, seed-driven discrete-event simulator using **TigerBeetle's completion-based, tick-driven model**:
- State machines never block or suspend — they emit outbound actions (packets, disk ops) into bounded queues and receive completions via explicit callbacks (`on_packet`, `on_disk_complete`, `on_tick`).
- The simulator loop advances logical `tick: u64`, delivers due events from a deterministic min-heap, and checks safety & liveness invariants continuously.

### Boundary Choice: `&mut Env` First, Effects Opt-In

Blood's 103K-line self-hosted compiler uses **0 algebraic effects, 0 `linear` types, and 0 `region {}` blocks**. Using explicit `&mut Env` / outbox structs as the primary boundary keeps the DST engine **100% inside Blood's battle-tested compiler subset** and avoids `GAP-15` (8-byte `resume` limit) and `GAP-17` (untracked built-in I/O).

```blood
// Compiler-safe primary boundary: pure state machine takes explicit &mut Outbox / &mut Env.
// Zero effect-handler overhead, zero 8-byte return limit, 100% inside selfhost subset.
struct StepContext {
    now_ticks: u64,
    node_id: u32,
}

// State machine produces bounded outbound commands into a pre-allocated Outbox slab,
// or calls concrete methods on &mut SimEnv / &mut ProdEnv.
fn node_on_tick(node: &mut NodeState, ctx: &StepContext, out: &mut Outbox) {
    // Pure, deterministic, directly testable in unit tests AND DST.
}
```

**Optional effect wrapper (only if validated on small multi-file tests first):** if you later wrap `Clock`/`Random`/`Network`/`Storage`/`Trace` as Blood `effect`s, keep every `op` return `<= 8` bytes (`()`, `bool`, `u32`, `u64` — `GAP-15`), use tail-resumptive single-shot handlers only, and always construct handlers with `{}` (`GAP-13`).

### Purity Enforcement (`GAP-17` Guard)
Because Blood does not yet track `println_*` / `LibcIO` as `/ {IO}`, enforce a hard repository rule with `scripts/check_purity.sh`:
- Zero calls to `print*`, `LibcIO`, `pthread_*`, or `@unsafe` inside `src/core/`.
- Only `src/prod/` and `src/sim/main.blood` may touch OS I/O or stdout.

---

## 2. Staged Engine Plan: DST v1 (Build First) vs. DST v2 (Defer)

Build **DST v1** first — it is small, compiler-safe, and catches ~80% of distributed state-machine bugs. Add **DST v2** faults only once a real storage or consensus protocol is running cleanly on v1.

### DST v1 — Lean Core (Build First)

1. **Deterministic PRNG (`src/sim/prng.blood`):**
   - SplitMix64 or xoshiro256** in pure Blood (`u64` state, zero floats).
   - Primitives: `next_u64() -> u64`, `range_u64(min, max) -> u64` (rejection sampling), `chance(num: u32, den: u32) -> bool`.
2. **Virtual Clock & Event Queue (`src/sim/events.blood`):**
   - Global monotonic `tick: u64` up to `TICKS_MAX`.
   - Fixed-capacity binary min-heap (`EVENT_QUEUE_MAX`) ordered by `(deliver_tick: u64, seq_id: u64)` so ties always break identically.
   - Events: `PacketDeliver`, `NodeCrash`, `NodeRestart`, `PartitionUpdate`, `ClientRequest`.
3. **Faulty Network (`src/sim/network.blood`):**
   - Pre-allocated packet slab (`PACKET_POOL_MAX` × `PACKET_BYTES_MAX`) addressed by `u32` slot index + free-list (avoids `GAP-19` `&vec[i]` copy hazard).
   - Core faults: **drop, duplicate, reorder, variable latency, and symmetric partitions** (`link_open[NODES_MAX][NODES_MAX]`), bounded per-link in-flight queue.
4. **Cluster, Crash/Restart & Workload (`src/sim/cluster.blood`, `src/sim/workload.blood`):**
   - Fixed array of `NODES_MAX` nodes (initialized in-place via `&mut NodeState`).
   - Clean crash (wipes RAM state, preserves durable state) + restart.
   - PRNG workload generator covering positive space (valid, boundary, retries) and negative space (invalid, duplicates, crashed targets).
5. **Online Oracle & Liveness Phase (`src/sim/checker.blood`):**
   - Reference state-machine oracle verifying every committed operation and client reply immediately.
   - Replica convergence check (canonical zero-padded hash equality across caught-up nodes).
   - Post-chaos **heal phase** (`HEAL_TICKS_MAX`): disable faults, heal partitions, restart nodes, assert all pending valid ops complete, replicas converge, and zero slab slots leaked.
6. **Seed Replay & Determinism Gate (`src/sim/main.blood`):**
   - CLI: `--seed <u64>`, `--ticks-max <u64>`, `--verify-determinism` (pure-Blood `u64` parse/format — avoid unlinked `print_u64` in `GAP-12`).
   - `--verify-determinism` runs the same seed twice and asserts byte-identical final state hash + event count.
   - Multi-core fuzzing via a thin external runner sweeping seeds across processes (since Blood panics abort with no `catch_panic`); pin every failing seed in `tests/regression_seeds.txt`.

### DST v2 — Full VOPR Faults (Defer Until Real Protocol Runs on v1)

Add these incrementally when your protocol actually exercises storage durability, leases, or wide fault spaces:
- **Crash-consistent `SimStorage`:** separate durable (`fsync`d) sectors from a pending dirty-write buffer; on power-loss crash, persist a random PRNG subset of dirty writes + inject **torn writes** (half-new/half-old sector), **EIO**, **misdirected writes**, and **silent bitrot**.
- **Asymmetric network partitions** (one-way A→B without B→A) and **wire bit-flips**.
- **Per-node clock skew, drift, and step jumps** (for lease/heartbeat protocols).
- **Swarm testing (`SimConfig`):** derive randomized per-seed fault probability regimes from the root seed.
- **Region-per-node crash isolation (opt-in):** once Blood's `region {}` is validated at scale, place per-node ephemeral state in a node-owned region destroyed on crash so generational checks catch dangling cross-node refs.

---

## 3. Recommended Repository Layout for HEMA (`tigerblood`)

```text
tigerblood/
├── src/
│   ├── core/               # Production state machine(s), pure + &mut Env / Outbox
│   │   ├── invariants.blood
│   │   ├── env.blood       # StepContext, Outbox, Env types (effects opt-in later)
│   │   └── ...
│   ├── prod/               # Real OS adapters (FFI bridges, real clock/net/disk)
│   └── sim/                # VOPR-style DST engine
│       ├── prng.blood      # SplitMix64 / xoshiro256**, integer probabilities
│       ├── events.blood    # Fixed-capacity deterministic min-heap event queue
│       ├── network.blood   # PacketSimulator (pool, partitions, drops, dup, reorder)
│       ├── storage.blood   # [DST v2] SimStorage (dirty writes, torn writes, bitrot)
│       ├── cluster.blood   # Node lifecycle, crash/restart
│       ├── workload.blood  # Positive + negative space client generator
│       ├── checker.blood   # Reference oracle, convergence hash, liveness phase
│       └── main.blood      # CLI entry point, seed replay, determinism self-test
├── scripts/
│   └── check_purity.sh     # Static gate: no print*/LibcIO/@unsafe in src/core/, zero warnings
└── tests/
    └── regression_seeds.txt # Pinned seeds from every bug ever discovered
```

---

## 4. Blood Prerequisites & Early Milestones

Build and verify these vertical slices in order:

1. **Toolchain pin & build check:** pin a known-good `jkindrix/blood` selfhost compiler commit (`first_gen` / `blood` binary + LLVM 18). Verify `blood check` with zero warnings across multi-file modules (`GAP-16`).
2. **Pure-Blood `u64` CLI/format utilities:** minimal `parse_u64(&str) -> Result<u64, ...>` and `format_u64(val: u64, out: &mut ...)` so `--seed <u64>` works without hitting `GAP-12` (`print_u64` unlinked).
3. **DST v1 — Deterministic Skeleton:** `Prng` + `EventQueue` + `&mut StepContext` + `--verify-determinism` double-run proving identical output across runs.
4. **DST v1 — Faulty Network + Toy State Machine:** 3-node replicated log/counter over `PacketSimulator` (drops/reorders/symmetric partitions/clean crash-restart) + `StateChecker` + liveness heal phase.
5. **DST v1 — Multi-Seed Runner & Regression Suite:** sweep seeds across cores, pin failing seeds in `tests/regression_seeds.txt`, gate commits on regression replay + determinism self-test.
6. **DST v2 (once real protocol runs on v1):** add crash-consistent `SimStorage` (dirty writes, torn writes, bitrot), asymmetric partitions, clock skew, and swarm config.
