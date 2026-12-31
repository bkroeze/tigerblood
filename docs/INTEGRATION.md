# Consumer Integration Guide

How external Blood packages depend on `hema`, wire the deterministic
`ByteStreamSim` test layers, compose with `pkg/verify`, and run the workspace
purity gate.

## 1. Depend on `hema`

`hema` is the pure library package (`hema/package.blood`, runtime `caps: []`).
Its test layers live under `hema/src/net/` and use `std.sys.Clock` and
`std.sys.Net`; its own tests declare `test_caps: [.Clock, .Net]`.

For a workspace consumer, add `hema` as a test dependency. A `.Path` dependency
must resolve to a member of the same workspace, so declare both packages under
one common workspace root (for example a parent workspace containing the
consumer package and `tigerblood/hema`), or add `hema` as a workspace member
and omit the `source`:

```blood
Package {
    name: "my_pkg"
    version: "0.1.0"
    test_caps: [.Clock, .Net]
    test_deps: [
        Dep {
            name: "hema"
            source: .Path { path: "../tigerblood/hema" }
            caps: [.Clock, .Net]
        }
    ]
}
```

`test_caps: [.Clock, .Net]` lets the consumer's tests provide the simulated
layers. Grant the same capabilities on the test dependency (`Dep.caps`), as
`hema`'s test support declares them.

## 2. Wire `ByteStreamSim` + `Poll.Test` + `Clock.Test`

Create the simulator state once, share it between the Net and Poll layers, and
provide the service stack in the test root:

```blood
let cfg = hema.sim.ByteStreamConfig {
    ring_bytes_max: 16u32,
    chunk_bytes_max: 1u32,      // 1-byte TCP-style splits
    partial_num: 1u32,
    partial_den: 5u32,          // random WouldBlock on send
    interrupt_num: 1u32,
    interrupt_den: 7u32,        // Net ops raise EINTR occasionally
    poll_interrupt_num: 1u32,
    poll_interrupt_den: 5u32,   // Poll.wait reports was_interrupted() == true
    latency_ns_min: 1u64,
    latency_ns_max: 4u64,
}
let state = std.sync.Shared.new_mutex<hema.sim.ByteStreamSim>(
    hema.sim.ByteStreamSim.new(seed, cfg),
)
defer std.sync.Shared.release_mutex<hema.sim.ByteStreamSim>(move state)

provide {
    std.sys.Clock.Test,
    std.sys.Poll.Test,               // base mock poller
    hema.net.ByteStreamPoll(state),  // wrapper: level-triggered readiness + EINTR
    hema.net.ByteStreamNet(state),   // std.sys.Net replacement
} {
    let poll = std.sys.Poll.open()?
    defer std.sys.Poll.close(mut poll) ?? ()

    // std.sys.Net.listen / connect / accept_nonblocking / send / send_from /
    // recv_upto / readable / shutdown_write / close all hit ByteStreamSim.
}
```

### Layer semantics

- `hema.net.ByteStreamNet` implements `std.sys.Net` over the bounded in-memory
  `hema.sim.ByteStreamSim` (fixed fd/connection/ring slabs, seeded `Prng`).
- `hema.net.ByteStreamPoll` wraps the provided `std.sys.Poll` (normally
  `std.sys.Poll.Test`). Before each wait it re-asserts readiness from the
  current simulator state, preserving level-triggered semantics: an idle
  connection stays writable until its send buffer is full, and queued reads
  stay readable until drained.
- `Poll.wait` returning `0` is not automatically a timeout. Check
  `poller.was_interrupted()`; `ByteStreamPoll` injects `EINTR -> 0` by setting
  that flag after the inner wait. If not interrupted and latency is configured,
  advance `std.sys.Clock.Test.advance(std.time.nanos(1u64))` or wait for a
  timeout as your driver requires.
- Arm `Writable` only while a send has pending bytes (typically after
  `send_from` returned `WouldBlock`). Leaving `Writable` armed while waiting to
  read busy-spins on level-triggered readiness and is caught by bounded test
  loops.
- `std.sys.Net.send_from` returns the partial byte count; `recv_upto` returns
  the bytes appended. Retry `std.sys.IoKind.WouldBlock` and
  `std.sys.IoError.is_interrupted(e)`.

### Controlling faults and checking leaks

Fault probabilities and bounds come from `ByteStreamConfig`. Tests can also
mutate deterministic connection state through the shared handle, for example:

```blood
let stalled = std.sync.Shared.with_mutex<
    hema.sim.ByteStreamSim,
    Result<(), hema.sim.ByteStreamError>,
>(state, |mut sim: hema.sim.ByteStreamSim| {
    let raw = std.os.BorrowedFd.raw_fd(fd.borrow())
    sim.set_read_stall(raw, true)
})
```

Related controls: `set_write_stall(fd, on)`, `reset_fd(raw)` (mid-frame RST),
`shutdown_write` via `std.sys.Net` (mid-frame EOF), `set_nonblocking`, and
`poll_interrupted` (used by `ByteStreamPoll`). After closing all sockets,
assert:

```blood
let fds = std.sync.Shared.with_mutex<
    hema.sim.ByteStreamSim,
    u64,
>(state, |mut sim: hema.sim.ByteStreamSim| sim.open_fds())
let conns = std.sync.Shared.with_mutex<
    hema.sim.ByteStreamSim,
    u64,
>(state, |mut sim: hema.sim.ByteStreamSim| sim.active_connections())
let bytes = std.sync.Shared.with_mutex<
    hema.sim.ByteStreamSim,
    u64,
>(state, |mut sim: hema.sim.ByteStreamSim| sim.buffered_bytes())
assert fds == 0u64
assert conns == 0u64
assert bytes == 0u64
```

## 3. Compose with `pkg/verify`

Add `verify` as a test dependency (`blood pkg add verify --test`, commit the
resulting `package.lock`), then compose it with `hema` without duplicating
verification infrastructure:

```blood
test "hema fault property" (seed: u64) {
    verify.property(seed: seed, trials: 32u64, name: "hema_byte_stream_property") { mut t =>
        let run_seed = t.draw<u64>()
        let ring = 4u32 + t.pick(13u64).to_u32()
        // Build a ByteStreamConfig from tape draws, run ByteStreamSim twice,
        // and require byte-identical replay plus zero leaked fds/connections/bytes.
        // See hema/src/net/byte_stream_verify_tests.blood for the complete helper.
        ...
    }
}

test "hema fault reachability" {
    let reach = verify.ReachTracker.new()
    let proof = verify.simulate_with(
        "hema_byte_stream_faults",
        verify.CampaignOptions { seed: 2026u64, trials: 64u64, shrink_replays: 64u64 },
        mut reach,
        |mut t: std.Tape, mut rt: verify.ReachTracker| -> verify.Check {
            rt.expect(.Always, "cleanup")
            rt.expect(.Sometimes, "would_block")
            rt.expect(.Sometimes, "interrupted")
            // draw a seed/config, run ByteStreamSim, record rt.always / rt.sometimes
            verify.Check.Pass
        },
    )
    proof.assert_ok()
    reach.assert_all()
}
```

The committed example in `hema/src/net/byte_stream_verify_tests.blood` runs
both patterns end to end: `verify.property` draws `ByteStreamConfig` values
from `std.Tape`, checks byte-identical replay of two `ByteStreamSim` runs and
zero leaks, while `verify.simulate_with` + `ReachTracker` enforces that the
fault regime actually reaches `would_block` and `interrupted` and that cleanup
is always leak-free. Caller code lives in `hema.net` tests alongside the
ByteStream layers.

Run the example with deterministic seed sweeps:

```sh
blood test -k "verify.property composes" --seeds 0:8
blood test -k "verify ReachTracker tracks hema byte stream fault coverage"
```

## 4. Run the purity gate

From `tigerblood`, run the gate against this workspace (configuration comes
from `.check_purity.conf`):

```sh
./scripts/check_purity.sh
```

For a consumer workspace, pass the pure core paths explicitly (repeatable
`--core`) and the target root:

```sh
./scripts/check_purity.sh \
    --core path/to/pure/module.blood \
    --core path/to/other/pure/dir \
    --skip-per-module \
    /path/to/consumer
```

Or add `/path/to/consumer/.check_purity.conf`:

```text
core=path/to/pure/core path/to/other/pure/dir
sources=path/to/src
# skip_per_module=true
```

The gate scans only the configured `core` paths for host/unsafe references
(`std.sys.*`, `std.os.*`, `std.Unsafe`, `@unsafe`, `LibcIO`, `pthread_*`) and
runs `blood check --json` plus `blood lint` across the target package/workspace.
It exits `0` only for zero diagnostics and exactly `ok: 0 lint findings`;
pre-existing lint findings in a consumer workspace are reported unchanged.
