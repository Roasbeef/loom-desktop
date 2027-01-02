# The pure core and its simulation

`Sources/LoomCore` holds the decisions of the app as values that decide and never act. A host
feeds a value an event and a clock reading, and performs the effects the value returns. The
simulation in `Tests/LoomCoreTests` runs those same values against a simulated world, from a
seed, and checks rules after every step. Loom's own pure state machines are the model:
`session_view/session_channel.gleam`, `step.gleam`, `stream_identity.gleam` and
`project/engine.gleam`. [testing-architecture.md](testing-architecture.md) places this document among the other test layers and explains how they relate to Loom.

## The seam

| Value | File | Decides | Host |
| --- | --- | --- | --- |
| `Lane` | `LoomCore/Lane.swift` | one session socket: stop-and-wait credit, transfers, deadlines, the idle refresh, what a lost reply means | `Session` |
| `Session` | `LoomCore/Session.swift` | a lane plus its conversation, the sent drafts, the stream flush; what a view is shown when | `SessionController` |
| `ControlLane` | `LoomKit/ControlLane.swift` | the control socket: `hello`, one command at a time, owner commands before background reads | `ControlClient` |
| `Daemon` | `LoomCore/Daemon.swift` | the poll saga, the catalogue, epochs, which sessions need a lane, the periodic reads, the reconnect | `LoomShell/DaemonHost`, beneath `DaemonConnection` and the app's `ControlClient` |
| `Dispatch` | `LoomCore/Dispatch.swift` | create, open, attach, first prompt | `DaemonConnection.dispatch` |
| `AppCore` | `LoomCore/AppCore.swift` | the board, the open thread, the project selection, notices, what is persisted, the moment a daemon last answered (`lastKnown`); it holds `WorkBoard` and `Visits` and hands them each event | `AppModel` |
| `WorkBoard` | `LoomCore/WorkBoard.swift` | Now: which rows are drawn (from `MissionKit.WorkRule`), the filter and the search, which bands are folded, what is open, what opens after a decision and what is only offered as next | `AppCore`; `NowView` draws `core.work` |
| `VisitLine`, `Visits` | `LoomCore/VisitLine.swift` | when a visit ended, so what is new since the person left: one line for the app and one for each project | `AppCore`; the shell reports only whether the app is in front and the screen awake |
| `Courier` | `LoomCore/Courier.swift` | Now's composer: where each part of a draft goes (from `MissionKit.AddressRule` until the person picks), when it is sent and under which id, what its receipt says, and a stop | `LoomShell/CourierHost`; `NowComposer` draws |
| `InsightsFeed` | `LoomCore/InsightsFeed.swift` | what a page of Insights reads from each daemon (heads, then cards, 400 ms apart, one read out per daemon), when it reads again (open, refresh, a minute after the last, a catch-up), what the page keeps of a read that ends early, whether a mark is saved, that the flag being off is not an error, and when a card's records (`insights.source`) are read: once for each opening, behind the page's own reads, in the same one place and gap | `LoomShell/InsightsHost`; Now, the inbox panes and the session panel draw `host.feed` |
| `InspectorTab.Offer(phase)` | `LoomCore/SessionInsightsOffer.swift` | whether the session panel offers its Insights tab: absent only when the feed's phase is `off`, present once it has read, unknown before | `SessionInsightsPane` hosts one `InsightsHost` per panel; `InspectorTab.shown` makes the tab list |
| `InsightsTurnOn`, `InsightsReaders`, `SessionInsightsContent`, `SessionInsightsControls` | `LoomCore/InsightsTurnOn.swift`, `SessionInsightsPaneRule.swift` | the owner's consent flow for turning a session's Insights on (a probe that reads the route's recipient, then an approval of exactly that recipient, asked again when the route changes), which of its states the panel is in, which controls only the owner gets, and when the shared inbox host opens (the first reader) and closes (the last) | `LoomShell/InsightsTurnOnHost` sends the two presses; `SessionInsightsPane` draws. It has unit, host and contract tests and no sim model: its state is seven phases with one press out at a time, and a unit test per transition covers them, where a swarm would add no schedules a person can make |
| `Readers` | `LoomCore/Readers.swift` | which background reads are due, within the daemon's budgets | `LoomShell/ReadHost`; the thread pane, the update cards, the rail, an ask's record, the jobs tab and the side question hold surfaces there |
| `DispatchForm` | `LoomCore/DispatchForm.swift` | the new-session form's rules and its idempotency key | `DispatchSheet`; a project's page, inside its `ProjectDesk` |
| `ProjectDesk` | `LoomCore/ProjectDesk.swift` | a project page's composer: when a request is posted and under which id, what is said of it, what stays typed, whether a session it started takes the window, which answer of a question goes out and which question's card is put away, that a declined message is queued once, and whether a press on an emoji adds the person's mark or takes it back, one press at a time | `LoomShell/ProjectDeskHost`, one desk per project |
| `ProjectCabinet`, with a `ProjectProfile` for each project | `LoomCore/ProjectCabinet.swift`, `ProjectProfile.swift` | what a person does to a daemon's projects: what a save of a project's words sends and at which revision, what a conflict or a lost reply means, what stays typed when someone else writes, archive and restore, which project a session is in, when a read already out is made again, and when a restored project takes the window | `LoomShell/ProjectCabinetHost`, one cabinet per daemon |
| `ProjectTalk` | `LoomCore/ProjectTalk.swift` | the conversation with a project's router: which pages are read, when everything held is read again, what a failed read keeps, and what an older daemon means | `LoomShell/ProjectTalkHost`, one for each project |
| `ProjectShelf` | `LoomCore/ProjectShelf.swift` | a project's shared files: when the list is read and what a failed read keeps, the turn of each file that is added, what was asked of a file and what went wrong, which text the open document shows, and which versions its history does | `LoomShell/ProjectShelfHost`, one for each project; the contents go through `LoomKit/ProjectFileRoutes` |
| `ProjectRemarks` | `LoomCore/ProjectRemarks.swift` | the comments on a project's documents: which passage a comment quotes, what stays typed, where it goes, and what became of it | `LoomShell/ProjectRemarksHost`, one for each project, through the composer's `CourierHost.Door`; `DocumentReader` draws it |
| `ProjectRulings` | `LoomCore/ProjectRulings.swift` | what the owner decides about what a project's router holds for them: a held reply or thread start, a proposed setting, a reminder; which ruling is out, when its row is hidden, and what it says when the ruling did not take | `LoomShell/ProjectRulingsHost`, one for each project |
| `ReminderWalk` | `LoomCore/ReminderWalk.swift` | how a project's reminders are read a page at a time: which page is asked for next, when the reading is over, and whether it replaces what was shown | `LoomShell/ReminderRead`, on each read of the projects |
| `ProjectWindow` | `LoomCore/ProjectWindow.swift` | what a project's page shows and where: the open thread, whether it is beside the conversation or in its place, its changes, the pane's tab and the search | `AppCore` holds it, `AppModel.arrange` sends it events, `ProjectPage` draws it |
| `ProjectViewer` | `LoomCore/ProjectViewer.swift` | the file, document or picture that is read over the window: which it is, the chat docked beside it, how close a picture is, and what closes it | `AppCore` holds it, `AppModel.look` sends it events, `ViewerOverlay` draws it |

A core value has no `async`, no clock, no timer and no OS call. `scripts/core-purity.sh` fails
`make test` if anything under `Sources/LoomCore` (and `LoomKit/ControlLane.swift`) names one, as
Loom's lint R6 does for its portable packages. Every type is `Equatable`, so a snapshot compares
with `==`. Sockets, timers, the keychain, preferences and the file system live in the shell, which
only forwards frames as events and carries effects out in order, with one timer armed for the
core's `nextDue`.

Timing follows Loom's lane, not the earlier Swift one: a command has 10 s and a capture 30 s
(`session_channel` and client protocol section 4.3), and the idle refresh is 250 ms until the
daemon has pushed a frame to the lane and 5 s after (section 8, "Timeouts").

### A project's id

A daemon makes a project's id from the path of its folder, so two daemons can hold one id for two
projects. `ProjectScope` (LoomKit) names a remote daemon's project `<connection>/<id>`. `DaemonHost`
applies it to each reply and takes it off each command, `Daemon` applies it to the sessions it
lists, and `ProjectFileRoutes` takes it off the path of a file. An id of another connection is
refused before a frame is written. Every value in the core reads a project's id as an opaque word,
and no value may put one together or take one apart. The daemon on this machine has no prefix, so
what was stored under its ids still counts.

## What runs for real and what is simulated

| Component | In a simulation |
| --- | --- |
| `Lane`, `Session`, `Conversation`, `TransferAssembler`, `DraftLedger`, `ControlLane`, `Daemon`, `Dispatch`, `AppCore`, `WorkBoard`, `Visits`, `Courier`, `Readers`, `InsightsFeed`, `DispatchForm`, `ProjectDesk`, `ProjectCabinet`, `ProjectTalk`, `ProjectShelf`, `ProjectRemarks`, `ProjectRulings`, `ReminderWalk`, `ProjectWindow`, `ProjectViewer`, `ProjectPlaces`, `InboxRule`, `WorkRule`, `AddressRule`, `Notices` | production, unchanged |
| a socket | a FIFO of frames with faults at both ends |
| the daemon | `FakeDaemon` (session half), `FakeControl` (control half), strict where the real one is |
| the clock | virtual: moves only on a generated tick or a jump to `nextDue` |
| the shell | the harness's `Host`, which performs effects as the app does and keeps what a view would observe |
| the disk, the keychain, preferences | judgements and stores the schedule controls |

## Seeds, phases and faults

A seed is a mode byte, a 16-bit fault mask and ops. `op % 16` selects a kind and `op / 16` is its
argument. An op whose fault class is off performs an honest action, so every seed makes progress.
The order seed, which breaks ties, is a hash of the op bytes. A run has four phases:

1. **Setup.** The production values are built, the daemon holds its start state.
2. **Scripted.** One op per step; the invariants run after each.
3. **Heal.** Faults off, the world finishes its work, time moves by `nextDue`. The heal never
   reconnects or resets anything production would not reconnect or reset for itself: the session
   host reattaches by the app's own rule, three seconds after the lane ends.
4. **Settle and snapshot.** Quiescence is checked and the final state is snapshotted.

Every corpus seed runs twice and the snapshots are compared. A failing seed is shrunk by deleting ops
and clearing fault bits while the same rule keeps failing.

| Model | Faults (one bit each) |
| --- | --- |
| `LaneModel` | refuse, stale reply, garbage, disconnect, close, old notice |
| `SessionModel` | lost reply after apply, duplicate push, reordered pushes, disconnect (inside a transfer too), a lost request, attaching as an observer |
| `DaemonModel` | lost reply, socket closed mid-poll, daemon restart (new epoch), a lane ending, a refused poll, the daemon down, a replaced controller reporting its end late |
| `DispatchModel` | create reply lost, create refused, open fails, first prompt refused or lost, worktree ignored |
| `AppCoreModel` | session vanishes, feed row gone, app restart from persisted digests, reply changes |
| `WorkBoardModel` | a decision the next read does not show yet, someone else decides, a session vanishes, its feed is not read, a decision raises another approval on the same session |
| `VisitLineModel` | the clock is set back, the app is quit, the app ends with no word of it |
| `ReadersModel` | read fails, slow read |
| `InsightsFeedModel` | the next read refused, the next read fails, a mark stored and its reply lost, a caught-up press stored and its reply lost, the flag turned off, the daemon restarts (new epoch), a rebuilt copy carries `mark_reset: "rewind"`, a caught-up mark skipped as `unavailable`, a card's records refused as `not_resident` |
| `SessionInsightsModel` | the flag turned off or on, a rebuilt copy that rewinds the reader's mark, a rebuilt copy with a card newer than the brief (`mark_to` does not reach it); the swarm presses "Mark caught up" through the page's own request |
| `DispatchFormModel` | create reply lost, worktree ignored, first prompt lost, create refused |
| `ProjectDeskModel` | post reply lost, post lost before it arrives, post refused, no daemon connected, first prompt lost; what is posted becomes tickets that the page and its card are built from |
| `ProjectReactionModel` | the reply to a press lost after it was applied, the press lost before it arrives, refused, no daemon connected; the router leaves and takes back the same emoji |
| `CourierModel` | the reply lost after the message arrived, the message lost, refused, no daemon connected, a ticket gone between two keystrokes, a stop that fails |
| `ProjectCabinetModel` | reply lost after apply, command lost, refused, no daemon connected, another writer, `unavailable` of an archive or a save that then finishes, a failed read; an answer may pass another's, and `FakeProjects` replies in the wire's JSON |
| `ProjectTalkModel` | a failed read, a daemon replaced by one that does not know the command, a board line that no page reaches; the ledger grows, decides old requests, opens and closes questions of the router's, and forgets entries while a page is on its way |
| `ProjectShelfModel` | a failed read, an answer lost after the daemon did what was asked, a request that never arrives, a daemon replaced by one that keeps no files; `FakeShelf` replies in the wire's JSON, and threads save over the files that are listed and open |
| `ProjectRemarksModel` | refused, the reply lost after the comment arrived, the comment lost, no daemon connected |
| `ProjectRulingsModel` | refused, the reply lost after the ruling was taken, the ruling lost before it arrives, no daemon connected; boards arrive late and out of step with the rulings |
| `ReminderWalkModel` | a failed read, a daemon that does not know the command; reminders are set and cancelled between pages, the one named as the cursor among them |
| `ProjectWindowModel` | a ticket leaves its board, a project is gone, a board does not read, the app is quit and started again from what it stored |
| `ProjectViewerModel` | a ticket leaves its board, a project is gone, a session is gone, a board does not read, no daemon has said what it holds |

## Rules

The lane's tags are Loom's own, from `session_channel_property_test.gleam`: I1 to I8, L1 to L5 and N1.
The rest are this app's:

- T1 to T7: the transcript only grows, a stream is handed to its reserved entry, a token changes nothing a
  view reads, one stream write per flush window, an identical cut changes nothing, and the held stream equals
  what the daemon streamed when no fault lost a fragment (T7).
- X1 to X4: a block appears once, nothing is still drawn as live once every turn has settled (X2), an approval
  appears once and only if the daemon raised it (X3), and none stays drawn as pending after it was decided (X4).
- O1 to O5: a sent message is in exactly one place, one write per message, an answer to an approval carries
  the sequence of a record the session held when it was given (O3), one key names one request, an observer
  sends no mutation (O5).
- B1 to B8: the Dock label equals the board's (B1), the board equals the rule over the facts (B2), the open
  thread (B3), the place shown is a listed session or the core moved it and said why (B4), the project
  selection names a project the core holds, and a project's page that lost its project goes back to Now (B5),
  lanes per epoch (B6), unseen marks (B7), and while no daemon answers the list says since when (B8). F1: a resident session
  goes at most three polls with no attention read covering it.
- N2 (a notice once), P1 and P2 (persisted values decode; nothing but reply digests is persisted), H2 and H6
  (first prompt, owner before background), R0 to R3, R5 and R6 (reads; a surface that becomes shown is read at
  once unless it settles first, and never before its settle time), and liveness after the heal.

- W1 to W8 (`WorkBoardModelTests`): everything that waits on a person is a row that is drawn, or is counted
  while a filter or a search hides it (W1); an approval opens only by a person's own act (W2); a refresh never
  moves what is open while it is listed (W3); nothing opens by itself while a person types (W4); a piece of work
  has one row, and a ticket and its worker's session are one piece (W5); what waits is first, in the order of what
  it stops and then of the longest wait (W6); what is offered next is waiting, and is not what is open (W7);
  what is open is drawn while it is listed, in a folded band too (W8).
- V1 to V5 (`VisitLineModelTests`): what happened while a person was gone for ten minutes or longer is after the
  line when they are back (V1); a shorter absence does not move it (V2); it is never in the future, whatever the
  clock did (V3); it does not move while the person is here (V4); a line stored and read back is the same (V5).
- D1 to D7 (`CourierModelTests`): a part is sent once for each time the person meant it, and only where the
  composer said (D1); a recipient changes only when the person types or picks, and a read may only take one away
  (D2); nothing is sent while a part has no recipient (D3); what was typed is in the field or on a receipt until
  the daemon holds it (D4); a receipt says what is true, or that nobody knows (D5); an id names one text and one
  recipient (D6); a turn is stopped only by the person, and once for each press (D7).
- J1 to J7 (`ProjectDeskModelTests`): a request id names one text (J1), a request is posted once for each time
  the person meant it (J2), what is typed stays until the daemon holds it (J3), one request, dispatch and
  requeue of a message are out at a time (J4), what the page says of a request is true of the daemon (J5), a new
  session takes the window only from the page it was started on (J6), and the page lists every ticket once with a
  card that counts them (J7).
- J8 to J11 (`ProjectReactionModelTests`): one press per line and emoji is out at a time (J8), a press asks for the
  opposite of what the page shows of the person's own mark (J9), the page says why exactly when a press did not
  certainly take and reads again after one that may have (J10), and once everything is answered and read the page
  holds what the daemon holds (J11).
- K1 to K7 (`ProjectCabinetModelTests`): what is typed about a project stays until the daemon holds it (K1), a
  save replaces someone else's change only after the form has said so (K2), what the form says of a save is true
  of the daemon (K3), one of each read, save, act and move is out at a time (K4), the archive and the forms end
  up as the daemon is (K5), a restored project takes the window only from a person who is still there (K6), and
  an act that failed is said (K7).
- Q1 to Q5 (`ProjectTalkModelTests`): a conversation's entries are in the ledger's order and none is shown twice
  (Q1), one read is out at a time and none begins while the page is hidden (Q2), a failed read takes nothing away
  and is said until a read succeeds (Q3), the page ends up holding what the daemon holds, outcomes included, with
  no gap (Q4), and going up reaches the start (Q5).
- F1 to F7 (`ProjectShelfModelTests`): one read of the list is out at a time and none begins while the page is
  hidden (F1), a failed read takes nothing away (F2), the page holds one whole list, with what this app changed
  (F3), an added file goes up in its turn and once for each time it was asked (F4), an open document's text is the
  text of the version it names and in the end of the current one (F5), an act goes out once and its failure is
  said against its file (F6), and the versions shown end up the daemon's (F7).
- W1 to W5 (`ProjectRulingsModelTests`): one ruling about a row is out at a time (W1), sent once for each press
  (W2), a row is hidden once the person hears the daemon took it and only then (W3), a row says why its last
  ruling did not take (W4), and nothing is kept about a row that is gone (W5).
- M1 to M5 (`ReminderWalkModelTests`): a reminder is held once (M1), each page is asked for after the last row of
  the one before (M2), a reading ends (M3), a failed read leaves what was shown (M4), and a reading finds every
  reminder that stayed on the list (M5).
- N1 to N5 (`ProjectRemarksModelTests`): a comment goes once for each press, to the reader the press named, with
  its passage (N1), what was typed is kept until the daemon has it (N2), an id names one text and one reader (N3),
  what is said of a comment is true (N4), and one document's draft never becomes another's (N5).
- E1 to E4 (`ProjectWindowModelTests`): an open thread is drawn once, in the pane or in the middle, until the
  person leaves it, looks at the context or closes the pane (E1), what a daemon reports never opens, closes or
  turns the pane (E2), what is over the page belongs to
  the open thread and ends with it (E3), and a search stays with its project (E4).
- V1 to V5 (`ProjectViewerModelTests`): what is read over the window is what the person opened last, until they
  close it, go elsewhere or its project or session is gone (V1), the chat beside it is the one it was opened
  from or the one they turned to since (V2), a chat they closed stays closed as they turn from one file to the
  next (V3), a zoom is one picture's own (V4), and Escape closes the comment box open on what is read before it
  closes the view (V5).
- S1 to S3 (`InsightsFeedModelTests`): a card's records are read once for each time it is opened, never while the
  page is closed and never for a card nobody opened (S1); a read of records shares the daemon's one place in
  flight and its spacing with the page's reads, which G1 holds (S2); a refusal of the records is words in the
  card and is never the page's error, and the flag being off is not drawn as one (S3).
- G1 to G15 (`InsightsFeedModelTests`; G rather than F, which `DaemonModel` already uses): never two reads
  out to one daemon (G1); a refused or failed read never removes a head or a row the page was showing, which
  is the web view's bug (G2); a mark is reported saved only after the daemon stored it (G3); a catch-up sends
  batches of at most 24 distinct sessions and then exactly one re-read (G4); no read is sent while the page is
  closed (G5); the flag being off is never drawn as an error or a note (G6); no read is refused for the
  daemon's allowance of 12 in 4,000 ms (G7); every list is within the daemon's bound of 24, 8 and 24 (G8); a
  quiet read comes a minute after the last read ended (G9); every mark press gets exactly one result (G10);
  after the heal every daemon that is up with the flag on is shown whole and equal to what it holds, marks and
  rewinds included, and one with it off is said to be off (G11); no command is sent to a daemon that is
  down (G13); once a daemon is up and no read is out the page is never drawn as waiting or reading, and when
  every connected daemon holds no session it says so (G14); the page's "a catch-up is under way" holds exactly while some daemon is still sending batches (G15). The model has modes in which a daemon holds no
  session, and an operation that gives such a daemon its first.

Each is a named check in the model's file, with the reason it holds.

One excuse is counted and not failed: a stream replaced by a newer generation on its strand before its
entry is held. Loom replaces it too, so this is a policy question, tracked in the PR that introduced it.

## The fake daemon streams what the real one does

`FakeDaemon` streams thinking, text and tool-call fragments with the real field set (`strand`, `op`,
`generation`, `ephemeral`, `kind`, and `call_id`, `tool_name` and `arguments_fragment` for a tool call), splits
realistic text (markdown with code fences, CJK, ZWJ emoji, combining accents, long replies) at scalar
boundaries, runs several strands at once, and ends a turn four ways: its entry lands, it is aborted, it fails
with an entry, or it fails with none. It raises approvals mid-turn, writes the operation-keyed result
(`fact.custom/operation-result/{op}`) beside `strand.last_result`, decides approvals by sequence, and sends
`oldest_seq` as the real daemon does (null on every catch-up cut and on a recent window with no entry).

Three sources keep the fake honest. `make record LOOMD_BIN=<loomd>` records real sessions against a daemon it
starts itself, with its own state directory and port (17741, never 7440 or `~/.loom`) and the scripted model
`scripts/fake_provider.py`, so it needs no provider key. The recorded traces (`Tests/LoomCoreTests/Traces`: a
plain reply, reasoning, tool calls, an aborted turn, a failed turn, an approval, two prompts) are replayed through the
production lane and conversation by `TraceReplayTests`, clean and under each push fault, and the clean replay is
the reference. `make conformance LOOM_CHECKOUT=<loom checkout>` runs the same frames through Loom's own
`session_view` in a scratch Gleam project and writes what it draws; a Swift test requires the core to say the
same things in the same order. The two agree on all seven traces. `make contract LOOMD_BIN=<loomd>` runs the
shell's real sockets against a real daemon.

## The hosts are tested too

The simulation drives the core values. The shell that carries them out has its own tests, which run the
real `DaemonHost` and `ReadHost` over a `HostClock` that a test replaces with a virtual clock, and `DaemonHost`
over a fake control socket backed by the simulated control daemon (`DaemonHostTests`, `ReadHostTests`,
`HostTestSupport`). They cover what a core simulation cannot see: holders and tasks, parked callers, the timer,
a call after `stop`, a refresh that must wait for a poll that starts after the change, and a late report about
an old lane. The app's own hosts are tested in `Tests/LoomAppTests`, over the executable target:
`SessionController` (a closed lane is always reported to the daemon core) and `DaemonConnection` (a refused
stop leaves the lane attached). Two UI scenarios found bugs the simulation could not see, because both were in
what the app host reports to the core and not in what the core decides; each now has a test at that seam.

## Commands

```sh
make test                                    # unit tests and a short run of every simulation
make sim SIM_RUNS=50000 SIM_SEED=7           # a long, reproducible campaign
make sim-replay MODEL=SessionModelTests SEED=<hex>   # one seed, step by step
SIM_BENCH=1 swift test --filter SimBenchTests         # schedules per second
make coverage                                # line coverage of the core under the simulations alone
make recall WT=<scratch worktree>            # blind recall; see scripts/recall.sh
make record LOOMD_BIN=<loomd>                # record traces from a real loomd (own state dir and port)
make conformance LOOM_CHECKOUT=<loom>        # regenerate Loom's projection of the traces
make contract LOOMD_BIN=<loomd>              # the shell's real sockets against a real loomd
scripts/cross-process.sh                     # the same seeds in two processes with different hash seeds
make sim-nightly WT=<scratch worktree>       # long campaign, cross-process run and recall, for a schedule
```

## Blind recall

`scripts/recall/*.patch` each reintroduce one fixed bug into the production core. `scripts/recall.sh`
applies one in a scratch worktree and runs the generic swarm from generator seed 1, then 2, and prints
the run at which it failed. Nothing in the harness is specific to a patch. A miss is a harness gap, and a
change that makes the harness miss a patch is a regression.

## Known gaps

- Three project surfaces still decide in the shell, from before `ProjectDesk`: a ticket's pane (`TicketReader`:
  the confirmation, what a lost reply to an act means, when changes are read again), a project's settings
  (`ProjectSettingsView`: what a save at a stale revision does) and the new-project sheet (`NewProjectSheet`: create,
  then read, then save). The simulation sees none of them; the UI scenarios do.
- A poll of the project list that was out when a project was archived can land after it, so the project shows
  again until the next poll. The list is read by `DaemonConnection.refreshProjects`, which keeps no order between
  two reads.
- A project's id is made from its folder's path, so the same path on two machines gives two projects one id. The app
  takes the first daemon that holds the id, for the composer as for a project's page. A message meant for one could
  go to the other when the first stops listing the project between the typing and the press.
- "Stop It" on a message to a worker stops the turn that is running, which is an earlier one while the message waits
  in the queue.

- `AppCore`'s inputs are gathered from observed models, so a change is reported one main-actor turn later,
  as the old observation reported it. Feeding each input to the core where it changes would touch every
  setter of `AppModel`'s observed properties (the catalogue, the feed rows, the reviews, the project boards,
  the machines, the sessions' replies) and would make the core's input order depend on view code. The core's
  own rules do not depend on the delay (B2 recomputes the board from the facts it holds), and the UI scenarios
  read the surfaces after the turn.
- `SessionController.inherit` drops images in flight.
- Layout, focus, the accessibility tree, real WebSocket framing and the real daemon are not simulated beyond
  the recorded traces and the opt-in contract test.
- The recorded traces do not reproduce a turn that fails before its entry lands (the scripted failing model
  writes the failure as an entry), so the failed-turn stream rule rests on the simulation and its unit tests.
- A message sent before the first cut says who the session talks to can be written by an observer's lane
  until that cut arrives; the lane refuses the named mutations from then on, and the daemon refuses by code
  before it. Nothing earlier can know the role.

## What the widened simulation found

Three counts, kept apart.

**Found by the simulation itself** (a rule failed with no one pointing at the code):

1. A stream whose turn failed before its entry landed stayed drawn (X2). Fixed from the daemon's operation-keyed
   result, which also retires a stream that never ended (a lane attached mid-reply).
2. With the fake daemon sending `oldest_seq` as the real one does (null on catch-up cuts and on an empty recent
   window), a lost message could never be settled (liveness). Fixed by reading a null `oldest_seq` on an empty
   recent window as the protocol defines it.
3. The new rule B4 found that the core never moved the window off a session no daemon lists.
4. Rule O5 found that a mutation queued before the first cut said the session was an observer's was still
   written after it; the lane now refuses the named mutations once the role is known.

Triaged as harness artifacts, not bugs (DST section 8): the T7, X2 and T3 false positives while the rules were
written; rule F1 counting a covered session's polls (campaign, generators 102 and 106); the fake daemon's
choices not being seeded per run, which made turns that fail before writing an entry unreachable once an unrelated
choice was added (found because the recall row for that rule silently missed). Policy gaps: none new.

**Caught only by a UI run or an app-host test:** a lane the app closed was never reported to the daemon core
(`older_turns_page_in`, now `LoomAppTests`); the attention feed waited a whole period for a new session
(`appearance_and_size_matrix`, now rule F1); a refused stop left a running session without its lane
(`DaemonConnectionTests`).

**Found by reading:** a session that stopped being resident and returned was not read again for the feed (the
swarm does not catch removing the fix, because the model rarely holds a session out of residence for a poll and
then lets four polls pass); a refused card message was shown nowhere; the thread pane's settle delay and worktree
read bypassed the scheduler; five recall patches had gone stale and one had picked up an unrelated change.
