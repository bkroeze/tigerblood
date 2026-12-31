# TigerStyle Mapping: Original (Zig) → Go → Blood

This reference maps TigerBeetle's original `TIGER_STYLE.md` (Zig) and its Go adaptations (Predixus `Go-Tiger-Style`, Qompass `Tiger Style for Go`) onto **Blood** (`jkindrix/blood`), explicitly accounting for language differences and current Blood compiler limitations (as of `KNOWN_LIMITATIONS.md`, 2026-12).

---

## Side-by-Side Comparison

| Dimension | Original TigerStyle (Zig) | Go TigerStyle (Predixus / Qompass) | Blood TigerStyle (`tigerblood`) |
|---|---|---|---|
| **Priority Order** | Safety > Performance > DX | Safety > Performance > DX | Safety > Performance > DX (matches Blood's `Correctness > Safety > Predictability > Performance > Ergonomics`) |
| **Memory Model** | Manual; **all memory statically allocated at startup**, zero alloc/free after init | Tracing GC; pre-size `make([]T, 0, cap)` / `make(map, cap)`, fixed `sync.Pool`, watch subslice backing-array retention | No GC; **generational references + scoped `region {}`**. Pre-allocate fixed slabs/buffers at startup; use `region {}` only for deterministic phase-scoped scratch |
| **Assertions** | **Always ON in production** (`Debug`/`ReleaseSafe`); ≥2/fn; paired; `comptime assert` | No built-in `assert`; Predixus uses `//go:build debug` (stripped in prod!), Qompass uses `panic` for contract bugs | **Always ON in production** via `assert!`/`panic` (no `catch_panic`). Startup `verify_static_invariants()` substitutes for missing `comptime assert` |
| **Error Handling** | Zig error unions `!T`, handle all errors | `(value, error)` + `%w` + `errors.Is`/`As`; handle `Close` errors; watch typed-nil `error` | `Result<T, E>` for local fallible ops; typed `effect Error<E>` at handler boundaries; exhaustive `match` |
| **Resource Lifetime** | Explicit `init`/`deinit`, `defer` grouped by newlines | `defer` after error check; never `defer` in loops; `os.Exit` skips `defer` | Explicit pool slot release / `init`+`reset` (battle-tested); **`linear` types & `region {}` opt-in** (untested at 100K-line scale in selfhost) |
| **Dependency Injection / Abstraction** | `comptime` type parameters (`Storage`, `Time`, `MessageBus`); minimal abstractions | Narrow consumer-side interfaces; options structs | **Explicit `&mut Env` / `Outbox` structs first** (100% selfhost-safe, no `GAP-15`); algebraic effects opt-in once validated |
| **Concurrency** | **Single-threaded event loop**, io_uring completion callbacks, zero locks | Bounded goroutine worker pools, `context.Context` first, sender closes channel once, `go test -race` | **Single-threaded tick-driven event loop** (Blood has no mutexes, channels, atomics, or M:N scheduler — a natural fit for TigerBeetle's model) |
| **Suspension / Atomicity** | Run-to-completion without suspending so preconditions stay valid | Goroutines can preempt anywhere; protect shared state with mutex/confinement | Single-shot `setjmp`/`longjmp` handlers do **not** suspend stacks — enforces run-to-completion automatically |
| **Indexing & Aliasing** | Explicit slices/pointers; >16B by `*const`; in-place init via `*LargeStruct` | Slices alias backing arrays; document ownership across channels | **Never rely on `&vec[i]` aliasing (`GAP-19` copies element)!** Address pool items by `u32` index; in-place init via `&mut Target` |
| **Integers & Overflow** | Explicit `u8`..`u128`, avoid `usize`; explicit `@divExact`/`@divFloor` | Avoid assuming 64-bit `int`; check overflow before `make`/casts; `time.Duration` | Explicit `u8`..`u64`/`i8`..`i64`; avoid `usize` in state/wire formats; check `remaining >= need`; explicit `div_exact`/`div_floor`/`div_ceil` |
| **Determinism** | Zero wall-clock/OS-RNG in core; zeroed padding; deterministic state hashes | Sort map keys; inject clock/RNG; sequence numbers instead of goroutine order | Isolate `Clock`/`Random`/`Storage`/`Network` as effects; never depend on `HashMap` iteration order; zero padding; no floats in state/sim |
| **Naming & Formatting** | `snake_case`, units last (`latency_ms_max`), 4 spaces, ≤100 cols, ≤70 lines, `zig fmt` | `MixedCaps`, units last (`payloadSizeBytes`), `gofmt` tabs, ≤~70 lines | `snake_case`, units last (`latency_ms_max`), `.` separator (not `::`), 4 spaces, ≤100 cols, ≤70 lines (manual — no `blood fmt` yet) |
| **Trust Boundaries** | `@ptrCast`, syscalls, alignment | `unsafe`, cgo, reflection, `exec`, `os.OpenRoot` | `@unsafe`, C FFI `bridge` blocks (untracked by generation registry) |
| **Testing Strategy** | Unit + VOPR deterministic simulation + fuzzing | Table tests + `testing.F` property fuzzing + `-race` | Unit tests + **VOPR-style DST engine** (seed replay + fault injection + online checkers + determinism double-run) |

---

## Where Go TigerStyle Diverges (and Why Blood Follows Original TigerStyle Instead)

1. **Production assertions:** Predixus `Go-Tiger-Style` strips assertions in release via `//go:build debug`. Original TigerBeetle explicitly forbids stripping assertions (`ReleaseFast` is unsupported) because silent state corruption is worse than crashing. **Blood follows original TigerStyle: keep assertions ON in production.**
2. **Goroutines vs. Single-Threaded Loop:** Most of Qompass Go TigerStyle's complexity (worker pools, channel ownership, context cancellation, mutex protocols, `-race`) exists to tame Go's preemptive goroutine runtime. Blood has no goroutine runtime — adopting TigerBeetle's single-threaded event loop eliminates the entire class of concurrency bugs and makes DST trivial to keep 100% deterministic.
3. **Interfaces vs. Explicit `&mut Env` (and Opt-In Effects):** Go threads `Clock`/`RNG`/I/O interfaces manually. Blood offers algebraic effects (`/ {Clock, Random, Storage, Network}`), which are compelling on paper, but Blood's self-hosted compiler uses 0 effects today and `GAP-15` caps effect returns at 8 bytes. Default to concrete `&mut Env` / `Outbox` structs for core/DST code, and opt into effects only after small-scale validation.

---

## Current Blood Compiler Constraints You Must Account For

From `jkindrix/blood/docs/KNOWN_LIMITATIONS.md` (2026-12):

| Gap | Actual Compiler Behavior | Blood TigerStyle Rule / Workaround |
|---|---|---|
| **GAP-15** | Effect op results and `with ... handle` results > 8 bytes fail codegen (`E0806`) | All effect ops return scalars (`()`, `bool`, `u32`, `u64`, `i64`); pass larger values via `&mut` out-params or `u32` pool indices |
| **Single-shot handlers** | Effects compile to `setjmp`/`longjmp`, not captured continuations | Tail-resumptive ops only for I/O/state; non-resumptive for abort/error; never design around async/generator suspension |
| **GAP-13** | Bare `with Handler handle { ... }` emits invalid LLVM IR | Always write `with Handler {} handle { ... }` |
| **GAP-17** | Built-in `println_*` / `print_*` are NOT tracked as `/ {IO}` | Forbid built-in I/O in domain/sim modules; route through `effect Trace`; enforce via static grep check |
| **GAP-16** | Type errors in imported modules print as **warnings**, not errors | Run `blood check` on every module directly and fail CI on any warning |
| **GAP-19** | `&vec[i]` takes a reference to a *copy* of the element | Never alias into a `Vec` via `&v[i]`; use `u32` indices into pre-allocated arrays/slabs |
| **GAP-20** | Returning `&local` aborts without source location on `build`/`run` | Use `&mut Target` out-parameters for in-place initialization |
| **GAP-12** | 17 builtins (`print_f64`, `print_u64`, `print_bool`, `print_char`, `file_open/close/size`, `read_int`) fail at link time | Write pure-Blood formatting helpers (`u64` decimal/hex) and use verified FFI bridges for real OS I/O |
| **GAP-18** | Free-function overloading rejected (`E0214`); no runtime multiple dispatch | Use explicit distinct names (`assert_eq_u32`, `assert_eq_u64`) or compile-time `impl` methods |
| **GAP-11** | Content hashes (`use hash(...)`) unstable when referencing other definitions | Use normal module imports; do not depend on `use hash(...)` |
| **No local decls** | `struct`/`enum`/`const`/`effect`/`handler` rejected inside functions | Place all type/const/effect/handler definitions at module scope |
| **Generic `impl<T>` hazard** | Instantiating the same `impl<T>` method for two different `T`s in one scope can collide on `body_tv` | Use monomorphic concrete containers (`SlabU32`, `RingQueueU64`) in core code |
| **No stdlib File/Net/Sync** | Only raw `LibcIO` / `pthread` FFI bridges exist | Build thin, explicit `src/prod/` adapter handlers over FFI; never leak FFI into core state machines |
