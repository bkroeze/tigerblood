---
name: tigerstyle-blood
description: Apply TigerBeetle's TigerStyle engineering discipline (adapted via Go TigerStyle) to the Blood programming language, including deterministic simulation testing (DST). Use when writing, reviewing, or architecting Blood code for safety-critical systems, state machines, storage/networking engines, or building a VOPR-style DST harness in Blood.
tags: [blood, tigerstyle, safety, performance, dst, simulation]
---

# TigerStyle for Blood

Apply TigerBeetle's **TigerStyle** engineering standard — **Safety > Performance > Developer Experience** — adapted to Blood (`jkindrix/blood`) while accounting for both Blood's unique pillars (algebraic effects, generational references, regions, linear types) and the current self-hosted compiler's actual constraints.

Read the co-located references on demand when you need the deeper rationale or blueprints:
- `references/go-vs-blood-mapping.md` — side-by-side mapping from original TigerStyle (Zig) and Go TigerStyle to Blood, plus current Blood compiler gaps (`GAP-11`..`GAP-20`).
- `references/dst-engine-design.md` — architecture blueprint for building a VOPR-class Deterministic Simulation Testing (DST) engine in Blood.

---

## Core Hierarchy & Non-Negotiables

1. **Safety first.** Preserve invariants, resource bounds, determinism, and trust boundaries.
2. **Performance second.** Sketch network, disk, memory, and CPU costs upfront; eliminate hidden allocations and batch work.
3. **Developer experience third.** Clear mental models, big-endian names, short functions, comments that explain *why*.
4. **Zero technical debt, zero external dependencies.** Fix showstoppers in design or implementation; do not import external packages.

---

## Operating Rules for Blood

### 1. Control Flow & Function Shape
- **No recursion** in state-machine or simulator code. Use explicit bounded loops and explicit stacks so worst-case execution is provably bounded.
- **Guidelines (not mechanical busywork):** aim for ~70 lines per function, ~100 columns, 4-space indentation. Blood has no formatter or linter yet — prioritize clear decomposition over manual line-wrapping churn.
- **Push `if`s up and `for`s down:** centralize branching and state mutation in a parent coordinator; keep leaf helpers pure.
- **Split compound conditions** into nested `if`/`else` blocks and **state invariants positively** (`if index < count { ... } else { ... }`).
- **Run to completion without suspending:** model async I/O via explicit tick/completion callbacks so state invariants hold throughout every function.
- **Run at your own pace:** never perform unbounded work directly inside an external event; enqueue into a bounded buffer and process in batches.
- **Module-scope declarations only:** Blood rejects `struct`, `enum`, `const`, `effect`, and `handler` declarations inside function bodies.

### 2. Bound Everything
- Put a named `MAX` constant on every loop, queue, buffer, message, retry count, and pool (e.g. `PACKET_POOL_MAX`, `RETRIES_MAX`, `BATCH_ITEMS_MAX`).
- Distinguish **0-based `index`**, **1-based `count`**, and **`size` (`count * unit_bytes`)**. Never mix them casually.
- Use explicitly-sized integers (`u8`, `u16`, `u32`, `u64`, `i32`, `i64`); avoid `usize` in wire formats, state structs, and arithmetic.
- Make integer division rounding explicit (`div_exact`, `div_floor`, `div_ceil` helpers) and check arithmetic against remaining capacity (`remaining >= need`) rather than risking overflow (`used + need <= cap`).

### 3. Memory, Slabs & Generational Safety
- **Pre-allocate in the hot path / simulator core:** allocate fixed-capacity `Vec`s, arrays, slabs, and byte buffers at `init` so state machines and simulation pools never grow unexpectedly. Normal allocation in CLI/tooling/test drivers is fine.
- **Never take `&vec[i]` expecting an alias (`GAP-19`):** in current Blood, `&v[i]` refers to a *copy* of the element. Address pool/slab elements by explicit `u32` index instead of references into a `Vec`.
- **Initialize large structs in-place** via `&mut Target` out-parameters (also avoids `GAP-20` local-reference return aborts and stack copies). Pass read-only structs > 16 bytes as `&T`.
- **Zero unused buffer padding** before hashing or serializing to prevent buffer bleeds and non-determinism.
- **Treat `@unsafe` and C FFI `bridge` blocks as strict trust boundaries:** Blood's generation registry treats stack (`gen=0`), field refs, and FFI pointers as untracked ("valid"). Keep `@unsafe` isolated in dedicated adapter modules.

### 4. Assertions vs. Operational Errors
- **Keep assertions ON in production.** Unlike Go's `//go:build debug` pattern, never strip assertions in release builds. Programmer errors must crash immediately (`panic(...)` / `assert!`). Blood has no `catch_panic`; a failed assertion cleanly terminates the process or simulation.
- **Assert aggressively at boundaries and invariants** (aim for ~2 per non-trivial function; don't pad trivial getters): check arguments, return values, pre/postconditions, and state transitions.
- **Assert positive AND negative space**, and **pair assertions** across boundaries (e.g., assert checksum/validity before writing to storage AND immediately after reading back).
- **Split compound assertions:** `assert_true(a); assert_true(b);` instead of `assert_true(a && b);`.
- **Startup invariant check:** Blood has no `comptime assert` yet; call a `verify_static_invariants()` function at the top of `main()` and every test/DST entry point to check constant relationships and bounds.
- **Operational errors are values:** return `Result<T, E>` (handled exhaustively via `match`); never silently fall back.

### 5. Compiler-Safe Boundaries: `&mut Env` First, Effects/Linear/Regions Opt-In
Blood's 103K-line self-hosted compiler compiles itself using **0 effects, 0 `linear` types, and 0 `region {}` blocks** — those features are validated only by golden tests, not large multi-module programs.

- **Default for core & DST boundaries — explicit `&mut Env` / `&mut Bus` injection:** pass a concrete mutable environment struct (`Clock`, `Prng`, `Network`, `Storage`, `Trace`) into state machines. Stays 100% inside Blood's battle-tested selfhost subset and avoids `GAP-15`.
- **Forbid raw built-in I/O in domain/simulation code (`GAP-17`):** `println_str` / `println_int` are not tracked as `/ {IO}` by the compiler. Route logging through `Env`/`Trace` and verify with grep/CI that no `print*` or `LibcIO` calls exist in `src/core/`.
- **If opting into algebraic effects, `linear`, or `region {}`:** validate in a small isolated test first, and obey these hard guardrails:
  - **8-byte `resume` limit (`GAP-15`):** effect op returns and `with ... handle` results must be ≤ 8 bytes (`()`, `bool`, `u32`, `u64`, `i64`); pass larger payloads via `&mut` out-params or `u32` slab indices.
  - **Single-shot `setjmp`/`longjmp` only:** tail-resumptive ops or aborting handlers only; never design around suspended continuations.
  - **Braced handler constructors (`GAP-13`):** always write `with MyHandler {} handle { ... }`, never bare `with MyHandler handle { ... }`.

### 6. Determinism & Concurrency
- **Single-threaded, tick-driven event loop:** Blood has no mutexes, channels, atomics, or M:N scheduler. Follow TigerBeetle's own single-threaded architecture — zero locks, zero data races, 100% deterministic execution.
- **Never iterate a `HashMap` for canonical output or state hashing:** sort keys or store state in fixed-order arrays indexed by `u32`.
- **No floating-point in consensus, scheduling, or fault probabilities:** use integer rational fractions (`num / den`) and integer ticks (`u64`).
- **Avoid multi-instantiated generic `impl<T>` methods in hot paths:** prefer monomorphic concrete types (e.g., `SlabU32`, `RingQueueU64`) to avoid Blood's latent `impl<T>` `body_tv` monomorphization hazard and maximize predictability.

### 7. Naming, Layout & Compiler Hygiene
- Use `snake_case` for functions, variables, and files; `PascalCase` for types/effects/handlers; `SCREAMING_SNAKE_CASE` for constants. Use `.` (not `::`) for enum variants and paths.
- **Big-endian names (units/qualifiers last):** `latency_ms_max`, `latency_ms_min`, `sector_bytes_max`, `node_count`.
- **Equal-length paired names:** `source` / `target`, `read_sector` / `read_sector_complete`. Callbacks go last.
- **Top-down file order:** module purpose comment → constants → types/effects → constructors/invariants → public operations → private helpers → tests.
- **Comments explain *why*** in full sentences.
- **Zero-warning gate (`GAP-16`):** type errors in imported modules are currently emitted as *warnings*. Run `blood check` on every module individually as well as the entry point, and treat any warning as a build failure.
- **Avoid unlinked builtins (`GAP-12`):** `print_f64`, `print_u64`, `print_bool`, `print_char`, `file_open`, `file_close`, `file_size`, `read_int` fail at link time. Write small pure-Blood formatters or use verified FFI bridges.

---

## Review Checklist

Before calling any Blood module done, verify every item:

- [ ] No recursion; every loop, queue, retry, and buffer has a named `MAX` constant.
- [ ] Hot-path / simulator pools pre-allocated at `init` with fixed capacities (no unbounded growth).
- [ ] Assertions active in release builds; pre/postconditions, positive + negative spaces, and paired I/O invariants checked.
- [ ] Operational failures handled exhaustively via `Result<T, E>`; zero swallowed errors.
- [ ] If using effects: op & handle-block returns ≤ 8 bytes (`GAP-15`), braced constructors `{}` (`GAP-13`), single-shot only.
- [ ] Zero `&vec[i]` aliasing assumptions (`GAP-19`); large structs initialized in-place via `&mut`.
- [ ] Zero raw `print*` / `LibcIO` / wall-clock / OS-RNG calls inside domain or simulation modules (`GAP-17`).
- [ ] Single-threaded, deterministic: no `HashMap` iteration order dependencies, no floats in state/scheduling, zeroed padding before hashing.
- [ ] Clean decomposition (~70-line target, ~100-col target, 4-space indent), big-endian units-last naming, comments explain *why*.
- [ ] `blood check` passes with **zero warnings** on every module (`GAP-16`) and tests/DST seed replay pass deterministically.
