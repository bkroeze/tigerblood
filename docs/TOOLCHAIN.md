# HEMA Toolchain Pin

HEMA is a Blood workspace built against the installed toolchain, pinned in
`workspace.blood`.

| Property | Value |
|---|---|
| Compiler | `blood 0.0.28` (`#de7e0ab5`, store vintage `#b6a0044a`) |
| Pinned version | `toolchain: "0.0.28"` in `workspace.blood` |
| Library package | `hema` (`hema/`, pure library, `caps: []`) |
| Demo package | `hema_sim` (`hema-sim/`, executable `hema_sim.sim.main`) |
| Install location | `~/.blood/bin/blood` (default toolchain) |

## Commands

```sh
blood check         # typecheck, ownership, effects across workspace members (must be zero diagnostics)
blood lint          # soundness/style lints across workspace members (must be zero findings)
blood test          # run unit and seeded tests across workspace members
blood build hema_sim.sim.main -o .blood/hema-sim   # build the toy_rsm demo CLI
```

## Purity boundary

`hema/src/core/` and `hema/src/sim/` form the host-free `hema` library. They must
not reference host services or unsafe escape hatches:

- `std.sys.*` (host Fs/Stdio/Env/Process/Clock/Random)
- `std.os.*` (Libc and OS calls)
- `std.Unsafe` / `@unsafe`
- `LibcIO`, `pthread_*`

`scripts/check_purity.sh` enforces this boundary and the zero-warning gate.
`.check_purity.conf` maps the workspace paths (`core=hema/src/core hema/src/sim`,
`sources=hema/src hema-sim/src`); pass repeatable `--core <path>` flags and/or
`--skip-per-module` when running the gate against another workspace.

Host adapters stay outside `hema`: the demo keeps host I/O in
`hema-sim/src/sim/main.blood`, while reusable simulation primitives live in
`hema/src/sim/`. External dependency wiring, test-layer usage, and `pkg/verify`
composition are covered in `docs/INTEGRATION.md`.
