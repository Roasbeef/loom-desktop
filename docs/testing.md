# Testing the app

The test tools exist to answer one question: does the app a person runs do what `docs/parity.md` claims? Unit tests cover the pure rules in `Sources/`, and everything else runs against the real app and a real daemon. [testing-architecture.md](testing-architecture.md) is the map of all the layers, how they relate to Loom's own tests, and what each can and cannot catch.

## The layers

| Layer | Command | What it proves | Judge |
| --- | --- | --- | --- |
| Pure rules | `make test` | Protocol assembly, projection, turn folding, the composer's parse, panel boards, sidebar rows, markdown, diffs, merge rules | XCTest, in `Tests/LoomKitTests/` |
| Simulation | `make test` (`make sim` for a long campaign) | The pure core, `Sources/LoomCore`, under generated schedules of frames, ticks, faults and user intents, with invariants checked after every step | `Tests/LoomCoreTests/`, see `docs/core.md` |
| Scenarios | `make uitest` | Features work end to end against a real cluster | Accessibility tree and app state |
| Scenarios in a VM | `make uitest-vm` | All the scenarios, with nothing on your screen | As above, and pixels |
| Foreground | `make uitest-foreground` | Real key equivalents with a key window. Takes focus briefly | App state |
| Parity | `make parity` | No row claims `yes` without a scenario, and no scenario covers a row that is not `yes` | `tests/ui/parity_check.py` |

## What gates a pull request

`make test` gates every pull request. It runs the unit tests and the simulation, which together
cover everything in `Sources/` that decides something: the lane, the session, the daemon
connection, the dispatch saga, the board and the form rules.

`make uitest` gates a pull request only if it touches the shell or the views: anything under
`App/Sources/`, the `Loom` target in `Package.swift`, `scripts/bundle.sh`, or `Tests/ui/`.
A pull request that changes only `Sources/`, `Tests/LoomCoreTests/` or `Tests/LoomKitTests/` is
covered by the simulation, which runs the production core with only the world replaced, and
needs no screen. The owner runs the UI scenarios before a release, and when a pull request
that does touch the shell or the views is ready, since five of the smoke scenarios need an
unlocked screen.

A scenario leaves the UI suite only after a simulation or unit test covers what it checked and has
failed on a deliberately reintroduced bug (`scripts/recall.sh`). No scenario has been removed yet.

## The app under test

`tests/ui/run.py` does not launch `build/Loom.app` itself. `isolated_app()` in `tests/ui/loomui.py` makes a copy for the run: it copies the built app with `ditto` to `build/uitest-app-<slot>/Loom.app`, sets `CFBundleIdentifier` to `com.roasbeef.loom-desktop.uitest<slot>` with `plutil`, signs the copy ad hoc, and runs `defaults delete` on that identifier. `UserDefaults.standard` is keyed by the bundle identifier, so the copy reads and writes its own preferences and a run never touches the preferences of the app you use. The preferences are emptied once per run and survive a relaunch inside it, which the scenarios about remembered choices rely on.

`make uitest` builds the app with `-DEBUG`, so the copy carries `DebugDriver`. The run sets `LOOM_DEBUG_DRIVER` to a directory under the slot's base path and `LOOM_STATE_DIR` to the throwaway orchestrator's state root.

## How a scenario sees the app

`tests/ui/loomui.py` talks to `App/Sources/DebugDriver.swift`, which compiles only into debug-flagged builds. Commands go through a file that the driver polls every 100 ms, and each waits on its own reply file rather than on a sleep.

| Tool | Use it for |
| --- | --- |
| `app.snap()`, `app.session()` | The app's state as JSON. Prefer this for assertions. |
| `app.see(regex)`, `app.not_see(regex)` | Whether text reached the accessibility tree, which is what a person's screen reader gets. |
| `app.press(label)` | Presses a control by accessibility name, through the action VoiceOver uses. It needs no coordinates and takes no focus. It also finds controls in a popover, and treats a disabled control as absent, so a press waits for it to arm. |
| `app.menu(title)` | Invokes a menu item. Native menus cannot be pressed while tracking, so an action reachable only inside a `Menu` also belongs in the menu bar. |
| `app.focus(label)`, `app.fill(label, text)`, `app.enabled(label)` | Put the caret in a text field of the open sheet by its accessibility name, replace its contents, and read whether a control is enabled. Typing goes to the open sheet, as it does for a person. |
| `app.key(name, mods)`, `app.type(text)` | Real key events. Text goes to the focused field. Shift-modified menu shortcuts cannot be synthesized this way. |
| `app.dispatch`, `app.prompt`, `app.open_session` | Create and drive sessions. |
| `app.shot(path)` | A capture from the window server, with glass composited, which `cacheDisplay` would not show. |
| `app.hitch(seconds)`, `app.stats()` | Frame gaps and CPU. |
| `app.audit()` | Controls with no accessibility name. |
| `cluster.kill(name)` | Fault injection against `orch` or `exec`. |
| `app.snap()["sidebar"]` | The sidebar's rows in every grouping, the saved rows, the machine filter and its counts. The rows are not in the accessibility tree, and the sidebar draws these same values from `SidebarRows`. `app.cmd("select <id>")` selects a row as a click does. |
| `app.cmd("attach <name> <address>")`, `app.cmd("unattach <name>")` | Connect a second daemon without saving it, with the credential in the driver directory's `token` file, and remove it. A scenario that connects through the Connect a Daemon sheet removes the saved daemon with `unattach`. |
| `app.cmd("attachfile <path>")`, `app.cmd("asrole <role>")`, `app.cmd("shutdown")`, `app.cmd("peerlink <from> <to>")`, `app.cmd("staleapprove")` | Debug hooks for what the cluster cannot produce on its own: a file attached through the drop path, a session drawn as another role, a draining daemon (`cluster.restart_orch()` starts it again), two linked sessions, and an answer built from a record that moved. |
| `app.snap()["now"]`, `app.cmd("inboxpick <row id>")` | Now as it is drawn: the headline, the bands with their rows, what a filter hides, the filter and search, what is offered next, when a daemon last answered, when the last visit ended, and the composer's parts and receipts. The list is not in the accessibility tree. `inboxpick` opens a row as a click does. The pane is in the tree. |
| `app.snap()["inbox"]` | The open thread (`open`), the row the list highlights (`highlighted`), whether it is `resolved`, the pane's width, and the board Now is built from. |
| `app.cmd("nowfilter <title>")`, `nowsearch <words>`, `nowfold <n> open\|closed`, `nownext` | Choose a filter, search, fold a band, and take the item offered next, since a menu-style picker opens a tracking menu that a press cannot reach. |
| `app.cmd("nowtype <text>")`, `nowto <part> <project>`, `nowone on\|off`, `nowsend`, `nowreceipt <n> retry\|edit\|dismiss\|stop` | Now's composer: type, send a part to another project, keep a list as one message, send, and act on a receipt. |
| `app.cmd("front on\|off")` | Tells the app the person is here or gone. The app counts itself in front under the driver, because its window is parked off the screen. |
| `app.take_focus()` | Makes the app active with a key window, as `open -b` does. A focused value, which the Session menu's Allow and Deny follow, reaches the menu only then, so a scenario that needs it is marked `foreground` and runs under `make uitest-foreground`. |
| `app.menu_state(title)` | Whether a menu item is `enabled`, `disabled` or `not-found`. The Session menu's Allow and Deny follow the armed approval card in the focused window. |
| `app.snap()["inbox"]["surfaces"]` | The number each surface draws for what needs the owner: Now's badge in the sidebar, window subtitle, Dock tile, menu bar, the sessions the board lists and the sidebar's Needs You rows. All come from `InboxRule.board`. |
| `app.cmd("run <command> <json>")` | Sends one session command from the open session, for set-up a scenario does not itself test. |
| `app.cmd("lanedelay <ms>")`, `app.cmd("pasteimage <path>")`, `app.cmd("strand <id>")`, `app.cmd("stopall")` | Hold each send for a time so the pending line is visible, paste an image through the composer's paste path, focus a strand, and free every daemon slot. `run.py` sends `stopall` before each scenario. |

The scripted model in `scripts/fake_provider.py` chooses its reply from keywords in the prompt: `demo`, `escalate`, `long`, `slow`, `hang`, `explode`, and for the tools a panel shows `todoboard`, `writenote`, `proposerule`, `heartbeat`, `backgroundjob` and `commitwork`. `tour` writes a file, runs a command and reads a missing file, and `program` runs a `code_mode` program. Others make the model start a subagent (`spawnagent`), run a seven second command (`slowstep`), stop mid-reply (`stopmid`), read a picture (`readpicture`), message another session (`peersend` with its id), report a cached prefix or its loss (`cachehit`, `cachemiss`), write a markdown reply (`markdown`), think at length (`longthink`), make the advisor nudge (`advisenudge`), put two questions to the owner (`askowner`), and leave a risk note and carry on (`noticefind`). A stuck strand has no keyword: `/fork` a strand, focus it and prompt it with `explode`. The cluster starts with a 100-token recent tail, so `/compact` has something to cut, and routes the summarize role to the same model, so long reasoning gets a label. It reports token usage, and the cluster prices the model, so a session has an estimated cost. The advisor is routed to the same model, and it ignores these keywords.

The daemons are started with `--codemode-seed`, from `LOOM_CODEMODE_SEED` or the `build/codemode-seed` beside `LOOMD_BIN` (`make codemode-seed` in that checkout). Without it there is no code mode and no evolution plane, and the scenarios that need them fail. The app copy under test is marked `LSBackgroundOnly`, so it never takes focus. SwiftUI fills such an app's accessibility tree at launch, while an ordinary app's stays empty until the app has been active once.

The cluster has an orchestrator `orch`, an executor `box` with a pool `boxes`, a plain repository `proj`, and a second repository with a linked worktree for the rows that name one. It has a single orchestrator. Linking a second one needs a membership ledger, which a static deployment does not have, so the rows that need two stay at `code`. Scenarios that kill the executor run last, and `tests/ui/scenarios_down.py` holds them.

## Adding a scenario

Add a function to `tests/ui/scenarios.py`, and name the parity rows it proves.

```python
@scenario("GO-03", "GO-04")
def goal_pauses_and_resumes(c):
    """Pause stops a goal's spending, and Resume continues it."""
    sid = c.app.dispatch("Goal check", WORKSPACE)
    c.app.open_session("Goal check")
    c.app.press("Pause Goal")
    c.app.see("Paused")
```

Then change the row in `docs/parity.md` to `yes`. Every scenario starts with all daemon slots free. Assert what a person would see, and wait with `wait_for` or `see`, never with a bare `sleep` before an assertion.

## Running several at once

`LOOM_UITEST_SLOT=n` offsets every port, path and node name, and names the app copy and its preferences domain, so independent runs share nothing. `LOOM_CLUSTER_INSIGHTS=on` adds `[insights] development = "on"` to the orchestrator's config, which the Insights scenarios need to read heads and rows; unset, the config is unchanged. `tests/ui/run.py --only text` filters by scenario name or parity id, and `--seed n` reproduces a random walk.

## Visual baselines

`appearance_and_size_matrix` runs first, on a fresh daemon with fixed content, and compares Now and Machines in both appearances at two sizes against `tests/ui/baselines/`. Differences appear as images in `build/uitest/diffs/`. After a deliberate change, run `make uitest-update` and review the changed baselines in the diff.

## What the tools cannot do

- The sidebar's rows are not in the accessibility tree, so a scenario cannot press a row, a project heading or a row's context menu. Each row action is also in the Session menu, which acts on the session in the window, and scenarios use that.
- A pop-up menu opens as its own tracking menu, which neither the tree nor `press` can reach. A choice among a few options is drawn as segments, which `press` can select.
- A locked screen composites nothing: captures come back blank, frames stop, and the inspector's column is not laid out, so its tabs never reach the accessibility tree. Scenarios marked `needs_display` report `blocked` on a locked screen, and a run with any blocked scenario does not exit zero.
- Windows are captured without being frontmost, so controls render in their inactive state. `LOOM_FORCE_ACTIVE=1` approximates active controls. Only `open -b com.roasbeef.loom-desktop` gives the true state, and that takes focus.
- A scripted model cannot show how a real model behaves over a long session.
- The checks read the accessibility tree in process, which is not the same as listening to VoiceOver.
- `scrollup` scrolls the transcript to its top through its own `ScrollPosition` and marks the reader as no longer following, as a person scrolling up does. An earlier version moved AppKit's clip view directly, which SwiftUI undid on its next layout and made `older_turns_page_in` fail intermittently. The scenarios therefore test the app's own scroll logic, not AppKit's trackpad handling, and whether a real trackpad reaches the first line has not been checked.
- A press works on a control the window has cut off, so a passing scenario says nothing about whether a person can reach it. `fully_on_screen` checks the frame, and the approval scenario uses it at three window sizes.
- `tests/ui/readme_shots.py` retakes `docs/images`. Look at the images: the suite does not read them.


## Running the scenarios in a macOS VM

```sh
make uitest-vm-setup                        # once per machine
make uitest-vm LOOM_CHECKOUT=<loom checkout> [ARGS="--only inbox"]
```

`make uitest-vm` runs every scenario, including the ones that read pixels (`needs_display`) or need a key window (`foreground`), in a macOS guest with a screen of its own. Nothing is drawn on your screen and no focus is taken, and the guest's screen never locks, so no scenario is `blocked` for that reason. The report, the captures and the baselines come back to `build/uitest-vm/`.

**The guest.** [Tart](https://github.com/openai/tart) drives Apple's Virtualization framework (`brew install openai/tools/tart`). `scripts/uitest-vm-setup.sh` installs macOS from Apple's own installer into an image called `loom-uitest-base`, creates a user that is logged in at boot, and turns off sleep and the screen lock. It then installs Homebrew, Python with Pillow, git and Erlang. This needs an Apple Silicon Mac on macOS 27 or newer, since older hosts cannot create the guest's user without Setup Assistant.

**A run.** `scripts/uitest-vm.sh` clones the image, boots the clone with no window, copies the build and the daemon in over SSH, runs `Tests/ui/run.py --foreground` from the guest's Terminal, copies the results back and deletes the clone. Every run therefore starts from the same machine. Terminal matters because macOS lets an app come forward when the app that started it is in front, which a run started over SSH never meets. `KEEP_VM=1` keeps the clone and prints how to log in to it. The daemon under test is `bin/loomd` in `LOOM_CHECKOUT`. The cluster's certificates are made by the `loom` and `loomd` installed under `~/.local/lib/loom` (`LOOM_INSTALLED` names another place), as they are on the host.

**Cost.** The installer is a 26 GB download, and the image takes about 38 GB with the tools in it. Tart keeps the installer in `~/.tart/cache`, and it can be deleted once the image exists. A clone shares the image's blocks and has 6 CPUs and 12 GB of memory while it runs. Apple's license allows two guests at once, so two runs can go side by side.

**Baselines.** The guest owns the committed baselines, because its display, wallpaper and scroll bars never change. Retake them with `make uitest-vm LOOM_CHECKOUT=<loom> ARGS="--only appearance --update"`, copy `build/uitest-vm/baselines/` over `Tests/ui/baselines/`, and look at each one. A run on your own screen can differ from them.

**What it cannot judge.** Frame timing. The guest draws through a virtual GPU, and `frames_hold_while_streaming` allows 5% of frames over 25 ms: three runs there gave one pass and two failures, at 5.2% and 8.0%. Judge that scenario on a real screen.
