# Next: Loom Desktop handoff

Rewritten on 2026-12-30. It describes `main` with #50 merged. It replaces the
2026-11-23 edition, which was about the inbox and the native pass and is in
this file's history.

Loom Desktop is the native SwiftUI client of `loomd` (the Gleam daemon in
`Roasbeef/loom`). It speaks the daemon's protocol, and anything that needs the
daemon to change goes through a Loom pull request. Loom's `docs/next.md` holds
the order of work across both repositories. Where this file disagrees with the
code, measure before believing it.

## Where the tree is

Since the last edition the app was rebuilt around projects and then around one
list of work.

| Area | What is on `main` | PRs |
| --- | --- | --- |
| Native pass | Slices 1 to 5: split view, menus and thread windows, native controls, notifications. | #3, #7 to #10 |
| Projects | The sidebar leads with projects. Create, settings, edit, archive and restore, session membership. | #12, #38, #40 |
| Now | One list of every agent's work, what waits first, with one composer that reaches every project. It replaced the Inbox, Mission Control, the Agent feed page and the Projects gallery. | #41 |
| Project page | The router's conversation, threads beside it, shared files, documents and comments, a viewer over the window, emoji reactions. | #42, #47 to #49 |
| Router | Updates and questions, held replies and thread starts to send or discard, proposed settings, reminders with Cancel. | #44, #50 |
| Remote | Paste the line `loomd pair` prints into Connect a Daemon; `/machine` to work on a second machine. | #45, #46 |
| Test harness | The UI suite runs in a macOS VM and takes no focus. | #39, #43 |

Every decision is meant to be a value in `LoomCore` with a simulation behind
it. `CLAUDE.md` states the rule and `docs/core.md` lists each value and its
known gaps.

## What to do next

In order.

### 1. See the unseen on screen

These compile and pass their tests, and nobody has watched them work:

- Held replies, held thread starts and proposed settings (#50). They need a
  router with a real model behind it, so no scenario covers them and `PJ-26`
  stays `code`.
- Pairing over real Tailscale between two machines (#45), and `/machine` (#46).
- A worker's approval over the project's composer (`PJ-20`). No scenario makes
  a worker wait on an approval.
- The router's updates and questions against a live router (#44).
- Reaction buttons appearing on hover, and VoiceOver on them (#47).
- Pictures opened from a transcript, and the viewer beside a plain session chat
  (#49).

Then use the app against a daemon on current Loom `main`, with a new project,
and record what feels wrong. The owner's plan is to judge it by use.

### 2. Move a project between daemons

The owner wants the laptop and a remote box to be interchangeable. Today a
project lives on the daemon that made it, and the app can only create it again
elsewhere. This starts in Loom.

A related bug: a project's id comes from its folder path, so the same path on
two machines makes one id, and the app takes the first daemon that holds it. A
message can go to the wrong machine (`docs/core.md`, "Known gaps").

### 3. Gaps against the daemon and the web view

- The router's recommended answer is not drawn on its question card.
- Reacting to a worker's messages inside a thread.
- Setting a reminder. The web view can't either.
- `PJ-06`, a log of what the router decided. The daemon serves no such read.
- GitHub: the app has the publish setting and a pull request link, and cannot
  turn on the GitHub source. Loom's handoff has the wider plan, which is not
  approved.

### 4. Move the last decisions out of the shell

`TicketReader`, `ProjectSettingsView` and `NewProjectSheet` still decide in the
shell, so the simulation sees none of them. Start with the ticket pane. Each
needs the whole list in `CLAUDE.md`: core value, model, recall patches, host
test and UI scenario.

The other items under "Known gaps" in `docs/core.md` are smaller: an archived
project can reappear until the next poll, "Stop It" on a queued message stops
the earlier turn, and images in flight are dropped on inherit.

### 5. Settle the test debt

- **Run the whole UI suite.** The last full run was on #47: 164 passed, 4
  failed, 3 not run because Insights was off. #48 to #50 ran only their own
  project scenarios.
- **Retake the Now baselines.** `appearance_and_size_matrix` fails because the
  Now page differs from them.
- **Flaky:** `evolution_tab_reads_the_board_and_core` and
  `generation_speed_is_timed_from_the_stream` pass when rerun. Never loosen an
  assertion to get past them.
- `frames_hold_while_streaming` sits near its 5% limit of late frames. Judge it
  on a real screen, not in the VM.
- `make parity` calls `tests/ui/parity_check.py`, and the directory is
  `Tests/ui`. It works on macOS and fails on a case-sensitive filesystem.
- `docs/testing-architecture.md` counts 165 UI scenarios and 75 recall patches.
  The tree has 172 and 122.
- `docs/parity.md` has 270 `yes` rows, 49 `code`, 18 `partial` and 25 `no`.

### Waiting on the owner

- #22, a draft that draws the streaming reply in its own region. It could not
  reproduce the transcript going blank, so it does not show that it fixes it.
- Issue 25: should the old screen-test commands refuse to run on the real
  screen, and should a pull request that touches the views have to pass a VM
  run?

## Rulings already made

Do not reopen these without new evidence.

- The app changes nothing in the daemon.
- Projects in Claude are the model for how the app looks and behaves.
- The pure core with a simulation is how features are written.
- No raw JSON in the UI. Model, tokens, speed, cost and context sit in the
  composer bar.
- Normal is grey, amber means a decision is waiting, red means failed, teal
  marks a working agent, and green appears only in diffs. Buttons and links are
  indigo. Diffs are red removed, green added.
- Agent-written text is labelled untrusted where it is drawn.
- No notification, row or toolbar button decides an approval. An approval is
  decided beside its evidence.
- An answer form holds after every send until the re-read lands.
- A ruling whose reply was lost is never sent again by itself.
- Keep Tailscale as the assumption for a remote daemon. SSH is not required.
- UI scenarios never take the owner's screen. Use `make uitest-vm` for the ones
  that need one.
- Commits are authored by the repository owner, with no AI attribution lines.
  Branch and worktree names never include "claude".

## Hazards

Each of these has cost real time.

- **SwiftUI fills its accessibility tree only after the app has been active
  once.** A copy launched behind another app looks healthy until the first
  scenario that reads text.
- **The UI daemon needs a code-mode seed** (`LOOM_CODEMODE_SEED`, or
  `build/codemode-seed` beside `LOOMD_BIN`).
- **Never let the daemon under test change mid-run.** Use a frozen Loom
  worktree built with `make binaries server-shipment codemode-seed`.
- **A test cluster holds no saved Insights,** so the flag-on Insights scenarios
  report `Unproven` there.
- **`Menu` has no accessible name on macOS 26.** Use a button with a popover.
- **Selection works only within one `Text`.**
- **Large label closures fail to type-check.** Extract subviews.

## Where to look

- `docs/core.md`, `docs/testing-architecture.md`, `docs/testing.md`.
- `docs/architecture.md`, `docs/design.md`, `docs/parity.md`.
- `docs/native-pass.md`: the native pass and what it left for later.
