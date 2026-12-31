---
name: tigerstyle-blood
description: Apply TigerBeetle's TigerStyle engineering discipline (adapted via Go TigerStyle) to Blood 0.0.28, including deterministic simulation testing (DST). Use when writing, reviewing, or architecting Blood code for safety-critical systems, state machines, storage/networking engines, or building a VOPR-style DST harness in Blood.
tags: [blood, tigerstyle, safety, performance, dst, simulation]
---

# TigerStyle for Blood (HEMA)

Apply TigerBeetle's **TigerStyle** standard — **Safety > Performance > Developer Experience** — to Blood 0.0.28. This repo targets the installed `blood 0.0.28` toolchain (`anomalyco/blood`), whose syntax and runtime differ from older Blood research compilers.

Co-located references:
- `references/go-vs-blood-mapping.md` — TigerStyle (Zig) / Go TigerStyle / Blood 0.0.28 comparison and language-specific traps.
- `references/dst-engine-design.md` — HEMA VOPR-class DST engine architecture (v1 already underway, v2 planned).

---

## Blood 0.0.28 Cheat Sheet

- Files belong to a package and declare `namespace pkg.path`. No imports: use full paths (`std.text.join`, `hema.core.assert_true`) or `@prelude` names (`Vec`, `Option`, `Result`, `Map`, `Set`, `Eq`).
- `.` paths, never `::`. No `;` required. `//` and `///` comments only (`/* */` is invalid).
- `let` locals are mutable (no `let mut`). Params are read borrows unless marked `mut` or `move`; repeat at call sites (`sim.send(mut rng, mut events, ...)`); dot receiver `mut` is automatic.
- No inherent `impl` blocks: write methods as `pub fn Type.name(x: Type, ...)`. `impl Trait for Type` is only for traits. Do not derive/impl structural traits (`Clone`, `Copy`, `Discard`) manually.
- `@derive(Copy, Eq, Show, Ord, std.Json)` for value types. Copy types are cheap and can be passed by value.
- Failures are typed: `fn f() -> T fails { E }`, `fail E { .. }`, `?`, `??`, `try { } catch { }`. `Option`/`Result` are prelude. Tests infer `fails` and may use `?`.
- Host services: `fn f() needs { std.sys.Fs }`; roots (`main`, tests) `provide { std.sys.Host }` or test layers (`std.sys.MemFs`, `std.sys.Clock.Test`, `std.sys.Poll.Test`, `std.sys.Random.Fixed`, `std.sys.Stdio.Capture`). Avoid `Clock.Fixed` in deadline loops (`now()` stays `0` and hangs timeouts). Package `caps` limits host capabilities.
- Checked arithmetic traps by default (`integer_overflow`, `division_by_zero`, `bounds_check`), while `.to_u64()`/`.to_i64()`/`.to_u32()` **silently wrap/truncate** — range-check before narrowing or changing sign. Use `@overflow(wrap)` only where wrapping is intended.
- Contracts & budgets: `requires`/`ensures` check pre/postconditions (`requires_violation`/`ensures_violation`). Put `@budget(max_steps:, max_heap_allocs:, max_buffer_copies:)` on a private test wrapper, not a hot leaf (it blocks inlining).
- `linear` values must be consumed once (`defer`/`errdefer` for cleanup), but `linear` only proves consumption, not protocol teardown; traps skip `defer`.
- Tests live in sibling `*_tests.blood` or inline `test "name" { ... }`; `test "f" (seed: u64) { ... }` runs seeds 0–7; `std.Tape` and `pkg/verify` (`verify.property`, `verify.ReachTracker`, `verify.Model`) support seeded draws, shrinking, and model checking. CLI: `blood test --seeds START:COUNT`, `--fuzz N`, `--replay TOKEN`, `--trace`, `--seed N`.
- Gates: `blood check` (0 diagnostics), `blood lint` (`ok: 0 lint findings` — note advice-only runs exit `0`), and a purity check on host-free core modules (e.g. `scripts/check_purity.sh` in HEMA).

---

## Operating Rules for HEMA/Blood

### 1. Control Flow & Function Shape
- **No recursion** in state machines, storage, networking, or simulator code. Use bounded loops and explicit stacks so work is provably bounded.
- Target ~70 lines per function and ~100 columns for branching/stateful logic, watching nesting depth; flat CLI dispatch tables and straight-line numeric/crypto kernels are acceptable exceptions. Blood has no formatter yet — prioritize decomposition over manual wrapping.
- **Push branches up, loops down:** keep branching and state mutation in one coordinator function; leaf helpers stay pure.
- Split compound conditions and state invariants positively (`if index < count { ... } else { ... }`).
- Keep protocol and state-machine decisions non-blocking: pure `step(state, input) -> action` functions or an `Outbox` with `on_packet`/`on_tick` callbacks. Synchronous client libraries and CLIs may block only in thin outer I/O adapters using one non-resetting absolute deadline.
- Never do unbounded work directly on an external event; enqueue into a bounded buffer and process in batches.
- Declarations (`struct`, `enum`, `effect`-like service types, constants) live at file/module scope.

### 2. Bound Everything
- Bound every loop, queue, slab, packet, event, retry, and buffer: use a named `MAX` constant (`EVENT_QUEUE_MAX`, `PACKET_POOL_MAX`, `PACKET_BYTES_MAX`, `LINK_INFLIGHT_MAX`, `OUTBOX_MAX`) **or**, for network/CLI waits, a non-resetting absolute deadline / cancellation token plus guaranteed progress per iteration.
- Distinguish `index` (0-based), `count` (1-based), and `size` (bytes). Never mix them casually.
- Use fixed-width integers (`u8..u64`, `i8..i64`); avoid `usize` in state, wire formats, and arithmetic. Explicitly convert with `.to_u64()` etc. (no `as`), and **range-check before narrowing or changing sign** because conversions wrap silently.
- Validate untrusted sizes/lengths from peers or CLI flags *before* arithmetic or allocation; use subtraction-based capacity checks (`remaining >= need`, never `pos + need <= len` when `need` is untrusted).
- Make division intent explicit: `div_exact`, `div_floor`, `div_ceil` (e.g. `hema.core`). Remember arithmetic traps on overflow; use `@overflow(wrap)` only where wrapping is the contract (e.g. PRNGs, hashes) — never substitute `saturating_mul` where wrapping math is required.

### 3. Ownership, Views & Fixed Slabs
- Pre-allocate simulator and fixed-pool storage at init (`Vec.with_capacity<T>(MAX)`, `u32` slot index + explicit free-list, assert `len < MAX`, zero hot-path growth). For client libraries handling dynamic peer/caller payloads (`u64` lengths/sequences), enforce named size caps validated before allocation and prefer streaming APIs.
- Prefer borrowing views (`v.get_view(i)`, `v[i]`, `s[a..b]`) over clones; use `move` only to transfer ownership. `Vec.get(i)` and `Map.get(k)` clone on a hit; use `get_view`/`get_view_str` when a borrow suffices.
- Address pool elements by stable `u32` slot index rather than long-lived element references/views.
- Never silence `unmarked_copy` by adding `@derive(Copy)` to stateful POD structs (generators, sequence counters, PRNGs): copying duplicates state. Use `linear struct` or list the type under `"affine"` in `blood-lint.json`.
- Remember `linear` only proves consumption, not remote/protocol cleanup: give local-only teardowns explicit names (`release_local`) and require the owner/connection on normal `close`/`unsubscribe`.
- Zero unused buffer padding before hashing/serializing to keep hashes deterministic; wipe key/seed material with `std.mem.volatile_zero`.
- Treat FFI (`extern service`, `std.os.Libc`, `std.Unsafe`, `@export`) as a strict trust boundary isolated in adapter packages/modules (e.g. `src/prod/` or a companion `*.awslc` package).

### 4. Assertions vs. Operational Failures
- Keep `assert` in production. A violated internal invariant is a programmer error and must trap immediately (`assertion_failed`). Use `requires`/`ensures` for simple parameter/return contracts. Do not guard programmer invariants with `Result`.
- **Never `assert` on untrusted wire, peer, JSON, or CLI input** (remote crash DoS). Validate external input into `fails { E }` / `Result` first, then `assert` internal invariants and postconditions after validation.
- Assert aggressively at internal transitions (postconditions, state invariants, paired checks before write / after read) and both positive and negative space (`assert min < max`; test invalid inputs too). Split compound asserts into separate statements.
- `verify_static_invariants()` runs at startup/tests/simulator init to check constant relationships (no compile-time assertion yet).
- Operational failures are values: return `Result<T, E>` or declare `fails { E }`; handle every branch and fail closed.
  - Ban bare `??` and silent catch-alls on parse, I/O progress, and identity/crypto paths. Allow `??` only for optional defaults (e.g. optional CLI flags) and explicitly commented best-effort teardown (`Poll.close(mut poll) ?? ()`).
  - Remove/commit pending tracking state *before* fallible reply parsing so a bad reply cannot leak a slot permanently.
  - Never classify peer/API errors by substring matching on message text; carry structured error codes. With `std.Json`, decode error envelopes (or use `Option` fields) before required success fields because missing fields and `null` fail decoding.

### 5. Services, I/O & Boundary Discipline
- Default for pure core/simulator boundaries: concrete `&mut` structs (`StepContext`, `Outbox`, `EventQueue`, `PacketSimulator`) passed explicitly. 100% inside Blood's ownership model, no runtime service lookup.
- Keep protocol codecs and state-machine logic host-free; isolate host capabilities (`std.sys.Fs`, `Net`, `Poll`, `Clock`, `Random`, `Stdio`) in outer adapters (`src/prod/` in HEMA, or outer client/CLI API modules in libraries). Bind implementations once at the root with `provide { ... }`.
- **Purity boundary:** host-free core modules must not reference `std.sys.*`, `std.os.*`, `std.Unsafe`, `@unsafe`, `LibcIO`, or `pthread_*` (enforced by `scripts/check_purity.sh` in HEMA).
- **Level-triggered `std.sys.Poll` discipline:** `std.sys.Poll` is level-triggered unless `.with(.Edge)` is set. Never leave `.Writable` armed while waiting to read (an idle socket is always writable and busy-spins at 100% CPU); arm `.Writable` only after `WouldBlock` on send. When `Poll.wait` returns `0`, check `poller.was_interrupted()` before treating it as a timeout.
- **Two-tier testing:** default unit/protocol tests run deterministically with in-memory layers (`std.sys.MemFs`, `Clock.Test`, `Poll.Test`, `Random.Fixed`, `Stdio.Capture`, scripted `std.sys.Net`, `pkg/verify`). Keep real-I/O interop tests (e.g. live server tests) as a second `@tag("live")` tier with process cleanup that survives traps (since traps skip `defer`).

### 6. Determinism & Concurrency
- **Single-threaded, tick-driven event loop:** deterministic ordering by `(deliver_tick, seq_id)`. Avoid Blood's task pools in core simulation (parallel tests/workers belong outside the deterministic loop).
- All randomness goes through the seeded `hema.sim.Prng` (SplitMix64) in core/simulation; never call `std.sys.Random` or `std.rand` in simulation logic.
- No floating point in scheduling, fault probabilities, or state hashing: use integer ticks (`u64`) and rational `chance(num: u32, den: u32)`.
- Canonical output/state hashing must not depend on map iteration order; iterate fixed-order arrays/slabs or sort keys explicitly.
- `std.Map` and `std.OrderedMap` are unseeded: use `std.SecureMap<K, V>` for untrusted/peer-controlled keys, and never let state hashes depend on incidental map order (use fixed-order arrays indexed by `u32` for consensus/state-machine state).

### 7. Naming, Layout & Compiler Hygiene
- `snake_case` for functions/variables/files; `PascalCase` for types; `SCREAMING_SNAKE_CASE` for constants. Method names are `fn Type.verb(...)`; predicates read positively (`is_empty`, `has_quorum`).
- Units/qualifiers last: `latency_ticks_max`, `sector_bytes_max`, `node_count`. Pair names with equal length (`source`/`target`, `read_sector`/`read_sector_done`); callbacks last.
- Top-down files: purpose comment → constants → types → constructors/invariants → public operations → private helpers → tests (or sibling `*_tests.blood`).
- Comments explain **why**; use `///` for public docs.
- `blood check` must report **0 diagnostics** and `blood lint` must report **`ok: 0 lint findings`** on every module (parse output; advice-only runs exit `0`).
- Keep packages/capability boundaries explicit and pin `toolchain: "0.0.28"` in `package.blood`; check `std` before hand-rolling (especially `std.crypto.*`) and avoid unnecessary external dependencies.

---

## Review Checklist

Before calling any Blood module done:

- [ ] No recursion; every loop, queue, slab, and retry has a named `MAX` guard (or non-resetting deadline + guaranteed progress for network/CLI waits).
- [ ] Simulator/fixed pools pre-allocated at init; client buffers capped and validated before arithmetic or allocation.
- [ ] Assertions active on internal invariants/postconditions (never on untrusted peer/CLI input); positive + negative spaces tested.
- [ ] Operational failures handled exhaustively via `Result`/`fails`; no silent `??`/catch-alls on parse, I/O progress, or identity paths; pending state cleaned before fallible parsing.
- [ ] Fixed-width integer math; narrowing/sign conversions range-checked; `@overflow(wrap)` used where wrapping is intended; subtraction-based capacity checks.
- [ ] Pure codec/state-machine modules are host-free; FFI/unsafe isolated in adapters; level-triggered `Poll` never leaves `.Writable` armed during reads and checks `was_interrupted()`.
- [ ] Deterministic tests use `MemFs`/`Clock.Test`/`Poll.Test`/`Random.Fixed` (and `pkg/verify` / seeded `Prng`); live interop tests tagged and leak-safe across traps.
- [ ] No `unmarked_copy` traps on stateful PODs (`Nuid`, PRNGs); `linear` teardowns clean up remote/protocol state; `std` primitives used before hand-rolling (`std.crypto.*`, `std.SecureMap`).
- [ ] Clean decomposition (~70-line heuristic for branching logic, ~100 cols), big-endian units-last naming, comments explain *why*.
- [ ] `blood check` (0 diagnostics), `blood lint` (`ok: 0 lint findings`), purity check, and `blood test` all pass.
- [ ] Toolchain pinned (`toolchain: "0.0.28"` in every `package.blood`).
