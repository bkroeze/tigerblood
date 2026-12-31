# TigerStyle Mapping: Original (Zig) → Go → Blood 0.0.28

This reference maps TigerBeetle's original `TIGER_STYLE.md` (Zig) and Go adaptations ([Predixus Go-Tiger-Style](https://github.com/Predixus/Go-Tiger-Style), [Qompass Go Tiger Style](https://qompass.ai/standards/go)) onto **Blood 0.0.28** (`anomalyco/blood`), the installed toolchain this repo targets.

> Earlier project notes referenced `jkindrix/blood` and its `GAP-*` list. Those details do not describe the installed Blood 0.0.28 compiler and have been superseded by the rows below.

---

## Side-by-Side Comparison

| Dimension | Original TigerStyle (Zig) | Go TigerStyle (Predixus / Qompass) | Blood 0.0.28 TigerStyle (HEMA) |
|---|---|---|---|
| **Priority Order** | Safety > Performance > DX | Safety > Performance > DX | Safety > Performance > DX |
| **Memory Model** | Manual; all memory statically allocated at startup | Tracing GC; pre-size slices/maps, fixed pools, watch backing-array aliasing | Ownership with origins (no lifetime syntax, no GC, no hidden RC). Params borrow; `mut`/`move` explicit at call sites; views vs owners; `linear` types + `defer`/`errdefer`; `std.mem.Arena` in `provide` blocks. Pre-allocate fixed slabs with `Vec.with_capacity` for hot paths/simulators |
| **Assertions** | Always ON in production (`Debug`/`ReleaseSafe`); ≥2/fn; paired; `comptime assert` | No built-in `assert`; Predixus strips via `//go:build debug`; Qompass uses `panic` for contract bugs | `assert` traps in production (`assertion_failed`); no release stripping; startup `verify_static_invariants()` substitutes for compile-time asserts; `@budget` traps bound hot paths |
| **Error Handling** | Zig error unions `!T`; handle all errors | `(value, error)` + `%w` + `errors.Is`/`As` | Typed `fails { E }` rows, `fail`, `?`, `??`, `try { } catch { }`, `Option`/`Result` prelude; exhaustively handle every branch; never swallow catch-alls |
| **Resource Lifetime** | Explicit `init`/`deinit`; `defer` | `defer` after error check; never in loops; `os.Exit` skips defer | `linear` values consumed once (`linear_not_consumed`), `defer`/`errdefer` unwind reverse; `std.mem.Arena` scoped by `provide`; `TempDir` linear in tests |
| **Abstraction / DI** | `comptime` params for `Storage`, `Time`, `MessageBus` | Narrow consumer interfaces; options structs | Concrete `&mut` structs for core/sim (`StepContext`, `Outbox`, `EventQueue`); host capabilities as `needs { std.sys.* }` services bound by `provide { ... }` at roots; `layer` composition for wrapping |
| **Concurrency** | Single-threaded event loop, completion callbacks, zero locks | Bounded goroutine pools, `context.Context`, channels, `-race` | `std.tasks`/`PoolTasks`/channels/Mutex/atomics exist, but HEMA simulation stays **single-threaded, tick-driven** (deterministic, zero locks) |
| **Testing / Fuzzing** | Unit + VOPR deterministic simulation + fuzzing | Table tests + `testing.F` + `-race` | `test` blocks, sibling `*_tests.blood`, `test (seed: u64, mut t: std.Tape)`, `blood test --seeds/--fuzz/--replay/--trace`, `provide { std.sys.MemFs }`, `Clock.Fixed`, `Random.Fixed`, `Stdio.Capture`; optional `verify` package (`verify.property`, `verify.Model`, `verify.simulate`) for model/property checks. HEMA builds the distributed simulator on top |
| **Indexing & Aliasing** | Explicit slices/pointers; >16B by `*const`; in-place init | Slices alias backing arrays; document ownership | Views borrow; `v[i]`/`get_view` borrow, `Vec.get` clones on hit. Fixed slabs addressed by `u32` slot index; no long-lived element views into growable `Vec`s |
| **Integers & Overflow** | Explicit `u8..u128`, avoid `usize`; `@divExact`/`@divFloor` | Avoid assuming 64-bit `int`; check overflow | Fixed-width `u8..u64`/`i8..i64`; checked arithmetic traps by default (`integer_overflow`, `division_by_zero`, `bounds_check`); `@overflow(wrap)` explicit wrapping; no `as` — use `.to_u64()` etc.; explicit division helpers |
| **Determinism** | No wall-clock/OS-RNG in core; zeroed padding; deterministic hashes | Sort map keys; inject clock/RNG | Only seeded `hema.sim.Prng` in core/sim; no floats in scheduling/fault probabilities; ordered event queue by `(deliver_tick, seq_id)`; canonical hashing over fixed-order arrays; zeroed padding |
| **Naming & Formatting** | `snake_case`, units last, 4 spaces, ≤100 cols, ≤70 lines, `zig fmt` | `MixedCaps`, units last, `gofmt`, ~70 lines | `snake_case`, `PascalCase` types, units last (`latency_ticks_max`), `.` paths (no `::`), ~70 lines/~100 cols; no formatter yet — `blood check`/`blood lint` gates |
| **Trust Boundaries** | `@ptrCast`, syscalls, alignment | `unsafe`, cgo, reflection, `exec`, `os.OpenRoot` | `std.Unsafe`, raw pointers/FFI (`extern service`, `std.os.Libc`, `@export`) isolated in `src/prod/`; `caps` in `package.blood` limits host access |
| **Dependencies** | Zero dependencies apart from Zig | Minimal deps | Zero external deps for HEMA core; stdlib only; optional `verify` test dep if later needed |

---

## Key Blood 0.0.28 Language Traps

| Trap | Rule / Fix |
|---|---|
| `let mut` | Removed. `let` locals are mutable; params need `mut` at decl and call site |
| Inherent `impl Type { ... }` | Not allowed. Write methods as `pub fn Type.name(x: Type, ...)`. `impl` is only `impl Trait for Type` |
| `self` keyword | Cannot be a parameter name; name the receiver (`prng`, `node`, `queue`) |
| Structural traits | Never derive/impl `Clone`, `Copy`, `Discard`; `@derive(Copy, Eq, Show, Ord)` writes impls |
| `::` paths | Use `.` paths and `namespace`; no imports — full paths or `@prelude` |
| `as` casts | No `as`; use `.to_u64()` / `.to_u32()` etc. |
| `/* */` comments | Use `//` / `///` only |
| `str` ownership | Plain `str` owns (24B, ≤23 inline); `view str` borrows. `s.clone()` duplicates; `s.to_owned()` owns a view |
| Cloning by accident | `Vec.get`, `Map.get` clone; prefer `get_view`, `v[i]`, `get_view_str` |
| Runtime traps | Arithmetic overflow/divide-by-zero/bounds/assertion trap; `@overflow(wrap)` for intentional wrapping; `@budget` limits steps/allocs/copies |
| `blood check` outside a package | Needs `package.blood` / `workspace.blood`; use `blood check --json` for diagnostics |
| Test `provide`/`?` | Allowed in sibling `*_tests.blood` and inline `test` blocks; roots wire `provide { std.sys.Host }` or test layers |
| Lint advice | `blood lint` exits 1 on warnings and advice-level findings such as `unmarked_copy`, `conditional_assert`; treat 0 findings as a gate |

---

## Why Blood Keeps Original TigerStyle's Assertions

Predixus `Go-Tiger-Style` strips assertions in release via `//go:build debug`. Original TigerBeetle explicitly rejects builds that disable assertions because silent state corruption is worse than crashing. Blood 0.0.28 has no debug-only assertion mode and traps on `assert` in all builds — aligned with TigerBeetle's rule. Keep invariants as assertions and keep the purity gate (`scripts/check_purity.sh`) on `src/core/`.
