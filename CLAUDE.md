# loom-desktop

A native macOS client of Loom's daemon, `loomd`. It speaks the same protocol as
the terminal and web clients and changes nothing on the daemon side.

## The rule: decisions are values, the shell only acts

Every decision the app makes is written as a pure value in `Sources/LoomCore`
(or, for the control socket, `Sources/LoomKit/ControlLane.swift`), and the
shell around it only carries events in and effects out. This is not a
preference. It is what lets the deterministic simulation test the app, and a
decision written anywhere else is a decision the simulation, the host tests and
blind recall never see.

A decision is anything that chooses: what to send and when, how many at once,
what an answer or a refusal means, what to keep when a read fails, when to
retry or re-read, what a person is shown and when, a deadline or a periodic
refresh. If you find yourself writing one of those in an `@Observable` class,
a SwiftUI view, an `async` function or a `Task`, stop and put it in a core
value instead.

A core value:

- is a `struct`, `Equatable`, with `step(event, now) -> [Effect]` and a
  `nextDue` naming the one instant it next needs a clock tick;
- has no `async`, no clock, no timer, no `Task`, no socket and no OS call.
  `scripts/core-purity.sh` fails `make test` if anything under `LoomCore`
  names one;
- takes the time as an argument, so the simulation can move it.

The shell (`Sources/LoomShell`, `App/Sources`) forwards frames and user
intents as events, performs the effects in order, and arms one timer for
`nextDue`. A view reads what the shell holds and sends intents. Neither
decides.

`docs/core.md` is the reference: the seam table lists every core value and
its host, and the existing values (`Readers`, `Dispatch`, `InsightsFeed`) are
the shapes to copy.

## What a new feature brings with it

A feature that adds or changes a decision is not done until it has every
layer below. `docs/testing-architecture.md` says what each layer proves and
cannot see.

1. **The core value** in `Sources/LoomCore`, as above.
2. **A simulation model** in `Tests/LoomCoreTests/<Name>ModelTests.swift` on
   `Sim.swift`: the production value against a fake daemon (`FakeDaemon`,
   `FakeControl`) that is strict where the real one is, with one fault bit per
   failure the real daemon can produce, named rules checked after every step,
   liveness in the heal phase, and every seed run twice with equal snapshots.
   Add it to `CrossProcessTests` and `SimBenchTests`.
3. **Blind-recall patches** in `scripts/recall/` that put back real bugs in the
   new value, each shown caught by `make recall`. A patch the swarm misses is a
   gap in the model, so fix the model, not the patch.
4. **A host test** for the shell over `FakeControlSocket` and a virtual clock,
   as `ReadHostTests` and `InsightsHostTests` do.
5. **A contract case** in `Tests/LoomCoreTests/*ContractTests.swift` when the
   feature uses a daemon command the app has not used before, run with
   `make contract LOOMD_BIN=<loomd>`.
6. **UI scenarios** in `Tests/ui/` for what a person sees, through the debug
   driver's snapshot, headless unless they truly need the screen. Then the
   feature's row in `docs/parity.md` moves from `code` to `yes`.
7. **Docs**: the seam row, models and faults tables and rules in
   `docs/core.md`, and the counts in `docs/testing-architecture.md`.

Pure functions that only map inputs to outputs (parsing, projection, a
card's text) may live in `LoomKit` or `MissionKit` with plain unit tests in
`Tests/LoomKitTests`. Unit tests alone are not enough for anything that
orders, waits, retries or merges.

## Gates

- `make test`: the unit, simulation, host and core-purity checks. It needs
  no screen and no daemon, and it gates every pull request.
- `make sim SIM_RUNS=<n>`: the simulation run longer.
- `make recall WT=<scratch worktree>`: blind recall.
- `make contract LOOMD_BIN=<loomd>`: the real sockets against a real daemon.
- `make uitest`: the UI scenarios, for a pull request that touches
  `App/Sources` or the views.

Several suites check timing, so a heavily loaded machine can fail them. Rerun
on a quiet machine before believing a timing failure, and never loosen an
assertion to get past one.

## Further reading

`docs/architecture.md` (the parts and how they connect), `docs/core.md`,
`docs/testing-architecture.md`, `docs/testing.md` (running and writing UI
scenarios), `docs/parity.md` (what the app has against the web UI).

`AGENTS.md` is a byte-identical copy of this file, made with `cp`. Edit this
file and copy it, never the other way round.
