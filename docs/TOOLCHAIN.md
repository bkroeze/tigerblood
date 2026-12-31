# HEMA Toolchain Pin

HEMA is built against the installed Blood toolchain, pinned in `package.blood`.

| Property | Value |
|---|---|
| Compiler | `blood 0.0.28` (`#de7e0ab5`, store vintage `#b6a0044a`) |
| Pinned version | `toolchain: "0.0.28"` in `package.blood` |
| Package name | `hema` |
| Install location | `~/.blood/bin/blood` (default toolchain) |

## Commands

```sh
blood check         # typecheck, ownership, effects (must be zero diagnostics)
blood lint          # soundness/style lints (must be zero findings)
blood test          # run unit and seeded tests
```

## Purity boundary

`src/core/` is the deterministic, host-free core. It must not reference host
services or unsafe escape hatches:

- `std.sys.*` (host Fs/Stdio/Env/Process/Clock/Random)
- `std.os.*` (Libc and OS calls)
- `std.Unsafe` / `@unsafe`
- `LibcIO`, `pthread_*`

`scripts/check_purity.sh` enforces this boundary and the zero-warning gate.
Host adapters belong in `src/prod/`; simulation harnesses belong in `src/sim/`.
