# TigerStyle Mapping: Original (Zig) → Go → Blood 0.0.28

This reference maps TigerBeetle's original `TIGER_STYLE.md` (Zig) and Go adaptations ([Predixus Go-Tiger-Style](https://github.com/Predixus/Go-Tiger-Style), [Qompass Go Tiger Style](https://qompass.ai/standards/go)) onto **Blood 0.0.28** (`anomalyco/blood`), the installed toolchain this repo targets.

> Earlier project notes referenced `jkindrix/blood` and its `GAP-*` list. Those details do not describe the installed Blood 0.0.28 compiler and have been superseded by the rows below.

---

## Side-by-Side Comparison

| Dimension | Original TigerStyle (Zig) | Go TigerStyle (Predixus / Qompass) | Blood 0.0.28 TigerStyle (HEMA) |
|---|---|---|---|
| **Priority Order** | Safety > Performance > DX | Safety > Performance > DX | Safety > Performance > DX |
| **Memory Model** | Manual; all memory statically allocated at startup | Tracing GC; pre-size slices/maps, fixed pools, watch backing-array aliasing | Ownership with origins (no lifetime syntax, no GC, no hidden RC). Params borrow; `mut`/`move` explicit at call sites; views vs owners; `linear` types + `defer`/`errdefer`; `std.mem.Arena` in `provide` blocks. Pre-allocate fixed slabs with `Vec.with_capacity` for hot paths/simulators |
| **Assertions** | Always ON in production (`Debug`/`ReleaseSafe`); ≥2/fn; paired; `comptime assert` | No built-in `assert`; Predixus strips via `//go:build debug`; Qompass uses `panic` for contract bugs | `assert` + `requires`/`ensures` trap in production (`assertion_failed`, `requires_violation`); no release stripping; startup `verify_static_invariants()` substitutes for compile-time asserts; `@budget` on test wrappers bounds hot paths. Never `assert` on untrusted peer/CLI input |
| **Error Handling** | Zig error unions `!T`; handle all errors | `(value, error)` + `%w` + `errors.Is`/`As` | Typed `fails { E }` rows, `fail`, `?`, `??`, `try { } catch { }`, `Option`/`Result` prelude; exhaustively handle every branch; never swallow catch-alls |
| **Resource Lifetime** | Explicit `init`/`deinit`; `defer` | `defer` after error check; never in loops; `os.Exit` skips defer | `linear` values consumed once (`linear_not_consumed`), `defer`/`errdefer` unwind reverse; `std.mem.Arena` scoped by `provide`; `TempDir` linear in tests |
| **Abstraction / DI** | `comptime` params for `Storage`, `Time`, `MessageBus` | Narrow consumer interfaces; options structs | Concrete `&mut` structs for core/sim (`StepContext`, `Outbox`, `EventQueue`); host capabilities as `needs { std.sys.* }` services bound by `provide { ... }` at roots; `layer` composition for wrapping |
| **Concurrency** | Single-threaded event loop, completion callbacks, zero locks | Bounded goroutine pools, `context.Context`, channels, `-race` | `std.tasks`/`PoolTasks`/channels/Mutex/atomics exist, but HEMA simulation stays **single-threaded, tick-driven** (deterministic, zero locks) |
| **Testing / Fuzzing** | Unit + VOPR deterministic simulation + fuzzing | Table tests + `testing.F` + `-race` | `test` blocks, sibling `*_tests.blood`, `test (seed: u64, mut t: std.Tape)`, `blood test --seeds/--fuzz/--replay/--trace`, `provide { std.sys.MemFs }`, `Clock.Test`, `Poll.Test`, `Random.Fixed`, `Stdio.Capture`; `pkg/verify` (`verify.property`, `verify.ReachTracker`, `verify.Model`, `verify.simulate`) for property/model checks; `@tag("live")` for real-I/O interop; HEMA adds multi-node distributed fault injection |
| **Indexing & Aliasing** | Explicit slices/pointers; >16B by `*const`; in-place init | Slices alias backing arrays; document ownership | Views borrow; `v[i]`/`get_view` borrow, `Vec.get` clones on hit. Fixed slabs addressed by `u32` slot index; no long-lived element views into growable `Vec`s |
| **Integers & Overflow** | Explicit `u8..u128`, avoid `usize`; `@divExact`/`@divFloor` | Avoid assuming 64-bit `int`; check overflow | Fixed-width `u8..u64`/`i8..i64`; checked arithmetic traps by default (`integer_overflow`, `division_by_zero`, `bounds_check`), **but `.to_*()` conversions silently wrap/truncate** (range-check first); `@overflow(wrap)` for intentional wrapping; no `as`; explicit division helpers |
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
| `as` casts & wrapping `.to_*()` | No `as`; use `.to_u64()` / `.to_i64()` etc., **and range-check first** — narrowing and sign conversions silently wrap (`(-4i64).to_u64() == u64.MAX - 3`) |
| `/* */` comments | Use `//` / `///` only |
| `str` ownership & slicing | Plain `str` owns (24B, ≤23 inline); `view str` borrows. `s[a..b]` traps (`utf8_boundary`) on non-UTF-8 boundaries |
| Cloning by accident | `Vec.get`, `Map.get` clone; prefer `get_view`, `v[i]`, `get_view_str` |
| `unmarked_copy` on stateful PODs | Never add `@derive(Copy)` to stateful generators/counters (`Nuid`, PRNGs); use `linear struct` or `"affine"` in `blood-lint.json` |
| Runtime traps & `defer` | Arithmetic overflow/divide-by-zero/bounds/assertion/`requires` trap and **skip `defer`**; `@overflow(wrap)` for intentional wrapping; put `@budget` on a private test wrapper, not a hot leaf |
| `Clock.Fixed` vs `Clock.Test` | `Clock.Fixed` always returns `0` and hangs deadline loops; use `Clock.Test` for timeouts |
| Level-triggered `std.sys.Poll` | Default without `.Edge` is level-triggered: never leave `.Writable` armed during read waits (100% CPU busy-spin); check `poller.was_interrupted()` when `wait` returns `0` |
| Unseeded `Map` / `std.Json` | Use `std.SecureMap<K, V>` for untrusted keys; `std.Json` rejects missing required fields and `null` on non-`Option` fields (decode error envelopes first) |
| `blood check` outside a package | Needs `package.blood` / `workspace.blood`; use `blood check --json` for diagnostics |
| Test `provide`/`?` | Allowed in sibling `*_tests.blood` and inline `test` blocks; roots wire `provide { std.sys.Host }` or test layers |
| Lint advice exit code | `blood lint` exits 1 on warnings/errors, but **exits 0 on advice-only findings** (`unmarked_copy`, `needless_clone`); a 0-findings gate must check `ok: 0 lint findings` in output |

---

## Why Blood Keeps Original TigerStyle's Assertions

Predixus `Go-Tiger-Style` strips assertions in release via `//go:build debug`. Original TigerBeetle explicitly rejects builds that disable assertions because silent state corruption is worse than crashing. Blood 0.0.28 has no debug-only assertion mode and traps on `assert` in all builds — aligned with TigerBeetle's rule. Keep invariants as assertions and keep the purity gate (`scripts/check_purity.sh`) on `src/core/`.
