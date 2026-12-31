# Spike Decision: Region Crash Isolation & Algebraic Effect Wrappers

**Card:** `k3wn` (Wave 5.2)  
**Toolchain:** `blood 0.0.28` (`#de7e0ab5`, store vintage `#b6a0044a`)  
**Decision:** **Do not adopt.** Keep the explicit `&mut Env` boundary (concrete
`StepContext`, `Outbox`, `Cluster`, `SimStorage`, `PacketSimulator`, `SimClock`)
as the permanent simulator boundary.

## What was evaluated

1. **Per-node `region {}` destruction on crash** to catch dangling cross-node
   references through Blood's generational checks.
2. **GAP-15-safe algebraic effect wrappers** (`<= 8` byte return, single-shot,
   braced `{}`) over `Clock` / `Network` / `Storage`.

## Evidence

### `region {}` is removed in Blood 0.0.28

A probe package with `region { ... }` is rejected before type checking:

```text
[load] rejected old_syntax: `region { .. }` was removed; write `provide { std.mem.Arena } { .. }` instead
```

`blood guide traps` likewise records `region`/`recur`/`test` as keywords (use
`r#region` for an identifier) and documents `provide { std.mem.Arena }` as the
replacement. `blood guide ownership` describes that replacement as a lexical
borrow region (`region_escape_return` rejects views that outlive the block).
It is compile-time memory confinement, not a runtime per-node destruction hook
that can be triggered by a simulated crash, and it provides no runtime
generational cross-node reference validator.

### Algebraic effect wrappers are not a Blood 0.0.28 language feature

`blood guide effects` defines effects as:

- `needs { ... }` static service requirements,
- `fails { ... }` typed failures, and
- `provide { ... }` root service-layer composition.

Layers (`layer L: S needs { S } { ... }`) are static providers wired at the
root; there is no algebraic effect/handler syntax or single-shot GAP-15
wrapper form to evaluate. Clock, network, and storage fault simulation already
uses the idiomatic explicit forms:

- `SimClock` (pure per-node offset/drift/step-jump values),
- `PacketSimulator` / `ByteStreamSim` (fixed-slab `&mut` structs with seeded
  `Prng`), and
- `SimStorage` (fixed-sector durable image + bounded dirty slab).

Wrapping these in provider layers would only add static indirection without
changing that boundary, and no `region {}` runtime isolation exists to pair
with it.

## Regression gate

Not adopting changes no production code; the existing multi-file workspace
continues to pass:

- `blood check --json`: `ok: true`, 0 diagnostics
- `blood lint`: `ok: 0 lint findings`
- `blood test`: 69/69 passed
- `./scripts/check_purity.sh`: passed
- `./scripts/sweep_seeds.sh 1000 0`: passed (1000 seeds, 0 failures)

## Permanent boundary

Keep the explicit `&mut Env` / concrete-struct boundary:

- State machines and simulators take concrete `mut` structs explicitly.
- Host capabilities remain confined to root adapters and test layers
  (`provide`), with purity enforced on `hema/src/core` and `hema/src/sim`.
- Crash isolation is modeled by value/state replacement in `Cluster` and
  `SimStorage.crash` (fixed slabs, deterministic replay), not by language-level
  region destruction.
