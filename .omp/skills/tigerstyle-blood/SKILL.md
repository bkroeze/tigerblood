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
- Host services: `fn f() needs { std.sys.Fs }`; roots (`main`, tests) `provide { std.sys.Host }` or specific test layers (`std.sys.MemFs`, `std.sys.Clock.Fixed`, `std.sys.Random.Fixed`, `std.sys.Stdio.Capture`). Package `caps` limits host capabilities.
- Checked arithmetic traps by default (`integer_overflow`, `division_by_zero`, `bounds_check`). Use `@overflow(wrap)` only where wrapping is intended; use `@budget(max_steps:, max_heap_allocs:, max_buffer_copies:)` on tests for hot paths.
- `linear` values must be consumed once (`defer`/`errdefer` for cleanup).
- Tests live in sibling `*_tests.blood` or inline `test "name" { ... }`; `test "f" (seed: u64) { ... }` runs seeds 0–7; `std.Tape` supports seeded draws. CLI: `blood test --seeds START:COUNT`, `--fuzz N`, `--replay TOKEN`, `--trace`, `--seed N`.
- Gates: `blood check` (0 diagnostics), `blood lint` (0 findings), `scripts/check_purity.sh`.

---

## Operating Rules for HEMA/Blood

### 1. Control Flow & Function Shape
- **No recursion** in state machines, storage, networking, or simulator code. Use bounded loops and explicit stacks so work is provably bounded.
- Target ~70 lines per function and ~100 columns; Blood has no formatter yet — prioritize decomposition over manual wrapping.
- **Push branches up, loops down:** keep branching and state mutation in one coordinator function; leaf helpers stay pure.
- Split compound conditions and state invariants positively (`if index < count { ... } else { ... }`).
- Never block/suspend state machines: emit bounded actions into an `Outbox` and receive completions via explicit `on_packet` / `on_tick` callbacks.
- Never do unbounded work directly on an external event; enqueue into a bounded buffer and process in batches.
- Declarations (`struct`, `enum`, `effect`-like service types, constants) live at file/module scope.

### 2. Bound Everything
- Name a `MAX` constant for every loop, queue, slab, packet, event, retry, and buffer (`EVENT_QUEUE_MAX`, `PACKET_POOL_MAX`, `PACKET_BYTES_MAX`, `LINK_INFLIGHT_MAX`, `OUTBOX_MAX`).
- Distinguish `index` (0-based), `count` (1-based), and `size` (bytes). Never mix them casually.
- Use fixed-width integers (`u8..u64`, `i8..i64`); avoid `usize` in state, wire formats, and arithmetic. Explicitly convert with `.to_u64()` etc. (no `as`).
- Make division intent explicit: `div_exact`, `div_floor`, `div_ceil` (`src/core/invariants.blood`). Choose rounding deliberately and use subtraction-based capacity checks (`remaining >= need`).
- Remember arithmetic traps on overflow; use `@overflow(wrap)` only where wrapping is the contract.

### 3. Ownership, Views & Fixed Slabs
- Pre-allocate hot-path/simulator storage at init: `Vec.with_capacity<T>(MAX)`, fixed slabs addressed by `u32` slot index + explicit free-list. Assert `len < MAX` before push; zero growth after startup.
- Prefer borrowing views (`v.get_view(i)`, `v[i]`, `s[a..b]`) over clones; use `move` only to transfer ownership. `Vec.get(i)` clones on a hit; use `get_view` when a borrow suffices.
- Address pool elements by stable `u32` slot index rather than long-lived element references/views.
- Build large values in place or return them by value only when cheap; avoid copying big buffers unnecessarily.
- Zero unused buffer padding before hashing/serializing to keep hashes deterministic.
- Treat FFI (`extern service`, `std.os.Libc`, `std.Unsafe`, `@export`) as a strict trust boundary in `src/prod/` only.

### 4. Assertions vs. Operational Failures
- Keep `assert` in production. A violated invariant is a programmer error and must trap immediately (`assertion_failed`). Do not guard programmer invariants with `Result`.
- Assert aggressively at boundaries and transitions (arguments, postconditions, state invariants, paired checks before write / after read). Do not pad trivial getters.
- Assert both positive and negative space (`assert min < max`; test invalid inputs too).
- Split compound asserts into separate `assert` statements.
- `verify_static_invariants()` runs at startup/tests/simulator init to check constant relationships (no compile-time assertion yet).
- Operational failures are values: return `Result<T, E>` or declare `fails { E }`; handle every branch. Never swallow errors with bare `??` or catch-alls in core; fail closed.

### 5. Services & Boundary Discipline
- Default for core/simulator boundaries: concrete `&mut` structs (`StepContext`, `Outbox`, `EventQueue`, `PacketSimulator`) passed explicitly. 100% inside Blood's ownership model, no runtime service lookup.
- Declare host capabilities as services only at adapters (`src/prod/`): `needs { std.sys.Fs }`, `std.sys.Clock`, `std.sys.Random`, `std.sys.Stdio`. Bind implementations once at the root with `provide { ... }`.
- Tests use in-memory layers (`provide { std.sys.MemFs }`, `Clock.Fixed`, `Random.Fixed`, `Stdio.Capture`) instead of real I/O.
- **Purity boundary (`GAP-17` successor):** `src/core/` must be host-free — `scripts/check_purity.sh` rejects `std.sys.*`, `std.os.*`, `std.Unsafe`, `@unsafe`, `LibcIO`, `pthread_*`. Only `src/prod/` and `src/sim/main.blood` may touch hosts.
- If services are needed in simulator code, keep them thin; state machines themselves stay pure functions over value types.

### 6. Determinism & Concurrency
- **Single-threaded, tick-driven event loop:** deterministic ordering by `(deliver_tick, seq_id)`. Avoid Blood's task pools in core simulation (parallel tests/workers belong outside the deterministic loop).
- All randomness goes through the seeded `hema.sim.Prng` (SplitMix64) in core/simulation; never call `std.sys.Random` or `std.rand` in simulation logic.
- No floating point in scheduling, fault probabilities, or state hashing: use integer ticks (`u64`) and rational `chance(num: u32, den: u32)`.
- Canonical output/state hashing must not depend on map iteration order; iterate fixed-order arrays/slabs or sort keys explicitly.
- `std.Map` preserves insertion order until remove, but do not let state hashes depend on incidental map order; use arrays indexed by `u32` for consensus/state-machine state.

### 7. Naming, Layout & Compiler Hygiene
- `snake_case` for functions/variables/files; `PascalCase` for types; `SCREAMING_SNAKE_CASE` for constants. Method names are `fn Type.verb(...)`; predicates read positively (`is_empty`, `has_quorum`).
- Units/qualifiers last: `latency_ticks_max`, `sector_bytes_max`, `node_count`. Pair names with equal length (`source`/`target`, `read_sector`/`read_sector_done`); callbacks last.
- Top-down files: purpose comment → constants → types → constructors/invariants → public operations → private helpers → tests (or sibling `*_tests.blood`).
- Comments explain **why**; use `///` for public docs.
- `blood check` must report **0 diagnostics** and `blood lint` **0 findings** on every module.
- Keep packages/capability boundaries explicit in `package.blood`; avoid adding dependencies (zero external deps for HEMA core).

---

## Review Checklist

Before calling any Blood module done:

- [ ] No recursion; every loop, queue, slab, and retry has a named `MAX` guard.
- [ ] Hot-path/simulator pools pre-allocated at init; bounded by assertions; zero unbounded growth.
- [ ] Assertions remain active; pre/postconditions, positive + negative spaces, and paired I/O invariants checked.
- [ ] Operational failures handled exhaustively via `Result`/`fails`; no silent `??`/catch-all fallbacks in core.
- [ ] Fixed-width integer math; explicit conversion/division intent; overflow semantics deliberate.
- [ ] No host services/OS/FFI/unsafe in `src/core/`; tests use `MemFs`/`Clock.Fixed`/`Random.Fixed` layers.
- [ ] Deterministic: seeded `Prng` only, no floats in scheduling/state, stable state ordering/hashing.
- [ ] Clean decomposition (~70-line target), big-endian units-last naming, comments explain *why*.
- [ ] `blood check` (0 diagnostics), `blood lint` (0 findings), `scripts/check_purity.sh`, and `blood test` all pass.
- [ ] Toolchain pinned (`toolchain: "0.0.28"` in `package.blood`).
