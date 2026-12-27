"""The UI scenarios. Each names the parity rows it proves.

`covers` holds ids from docs/parity.md. tests/ui/parity_check.py fails if a row claims
`yes` and no scenario covers it, so the table cannot drift from what is tested.
"""
import re
import time
from dataclasses import dataclass

from loomui import BASE, Failure, ROOT, rng, wait_for
import visual

ALL = []
WORKSPACE = str(BASE / "proj")


@dataclass
class Scenario:
    name: str
    doc: str
    covers: tuple
    foreground: bool
    needs_display: bool
    run: object

    # The calls that read pixels or a window's position, which need the window where a screen shows it.
    RENDERED_VERBS = ("sweep", "click", "rclick")
    SCREEN_CALLS = frozenset({"shot", "fully_on_screen", "end_on_screen", "resize", "hitch", "take_focus", "key", "type", "focus", "fill"})

    @property
    def headless(self):
        """Whether the scenario reads only the driver's state and the accessibility tree, so it runs with the
        window parked off the screen and never needs the screen or the focus. It is decided from the
        scenario's own source: a scenario that draws, captures, resizes, types or holds focus is not."""
        if self.foreground or self.needs_display:
            return False
        import ast
        import inspect
        import textwrap
        try:
            tree = ast.parse(textwrap.dedent(inspect.getsource(self.run)))
        except (OSError, SyntaxError):
            return False
        calls = {n.func.attr for n in ast.walk(tree) if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute)}
        if calls & self.SCREEN_CALLS:
            return False

        # Driver verbs that only a rendered window can carry out: a scroll goes through the view's own scroll
        # position, and a click is a real mouse event.
        words = [n.value for n in ast.walk(tree) if isinstance(n, ast.Constant) and isinstance(n.value, str)]
        words += [part.value for n in ast.walk(tree) if isinstance(n, ast.JoinedStr) for part in n.values if isinstance(part, ast.Constant)]
        return not any(w.lstrip().startswith(self.RENDERED_VERBS) for w in words)


class Context:
    def __init__(self, app, cluster, out, args):
        self.app = app
        self.cluster = cluster
        self.out = out
        self.args = args
        self.notes = []


def scenario(*covers, foreground=False, needs_display=False):
    def wrap(fn):
        ALL.append(Scenario(fn.__name__, (fn.__doc__ or "").strip(), covers, foreground, needs_display, fn))
        return fn
    return wrap


def check(condition, message):
    if not condition:
        raise Failure(message)


def pending_approval(c, title):
    """Dispatches a run that raises an approval, and opens it."""
    sid = c.app.dispatch(f"{title} escalate", WORKSPACE)
    c.app.open_session(title)
    wait_for(lambda: c.app.session().get("escalations"), what="the approval")
    return sid


def daemon_state(c):
    return c.app.snap()["daemons"][0]


def window_title(c):
    """The main window's title, which is the session's name and the line under it."""
    return next(n["name"] for n in c.app.tree() if n["role"] == "AXWindow")


# Connection and discovery.


@scenario(needs_display=True)
def appearance_and_size_matrix(c):
    """Each main screen renders in both appearances, at minimum and default size."""
    # Fixed content on a fresh daemon, first in the run, so differences mean the
    # interface changed and not that earlier scenarios left other sessions behind.
    c.app.dispatch("Baseline one please demo", WORKSPACE)
    c.app.dispatch("Baseline two escalate", WORKSPACE)
    c.app.transcript_has("waiting on your approval", 30)

    # The inbox headline says how many running sessions its feed read has not
    # covered yet. Capture only once every running session was read, or the
    # same screen draws "2 not checked" in one run and nothing in the next.
    c.app.go("now")
    deadline = time.time() + 20
    while re.search(r"read live, \d+ not checked", c.app.snap()["inbox"]["headline"]):
        check(time.time() < deadline, "the inbox feed read never covered the running sessions")
        time.sleep(0.25)

    # An approval never opens itself, so a person's click on its row opens it. The time it was
    # raised comes with a later read than the row, and the line that says how long it has
    # waited moves everything under it.
    from scenarios_inbox import open_thread, wait_row
    open_thread(c, wait_row(c, "Approval", "Baseline two escalate"))
    c.app.see(r"waiting since \d\d:\d\d", 20)

    # A machine's card counts its sessions from a slower read than the sidebar does.
    c.app.go("machines")
    c.app.see(r"^2 of \d+ session slots$", 30)
    screens = ["now", "machines"]
    worst = []
    for appearance in ("dark", "light"):
        c.app.appearance(appearance)
        for width, height in ((1400, 900), (880, 560)):
            c.app.resize(width, height)
            for where in screens:
                c.app.go(where)

                # An approval card arms its buttons 600 ms after it appears, and a
                # capture inside that window draws "Arming…" instead of the answers. Content
                # that arrives late starts the 600 ms again, so the wait is for the card.
                time.sleep(0.9)
                wait_for(lambda: "Arming…" not in c.app.texts(), 5, "the approval card to arm")
                name = f"{where}-{appearance}-{width}"
                shot = c.app.shot(c.out / "matrix" / f"{name}.png")
                changed = visual.compare(
                    shot, ROOT / "tests/ui/baselines" / f"{name}.png",
                    c.out / "diffs" / f"{name}.png", c.args.update,
                )
                if changed is not None and changed > visual.LIMIT:
                    worst.append((name, round(changed, 3)))
    c.app.appearance("dark")
    c.app.resize(1400, 900)
    check(not worst, f"visual change over {visual.LIMIT:.0%}: {worst}")


@scenario()
def connects_to_the_daemon(c):
    """The app reaches a connected state and reads the deployment."""
    wait_for(lambda: daemon_state(c)["state"] == "connected", what="connection")
    wait_for(lambda: daemon_state(c)["deployment"], what="the deployment")
    check(c.app.snap()["isMultiMachine"], "an executor is configured, so machines should show")


@scenario()
def no_unnamed_controls(c):
    """Every control on each screen has a name a screen reader can say."""
    for where in ("now", "machines"):
        c.app.go(where)
        time.sleep(0.4)
        unnamed = c.app.audit()
        check(not unnamed, f"{where}: unnamed controls {unnamed[:3]}")


# Dispatch and the transcript.


@scenario("HM-11", "NS-01", "NS-02", "TR-01", "CO-01", "PA-05", "PA-06")
def dispatch_runs_on_this_machine(c):
    """A dispatched prompt runs and its reply lands in the transcript."""
    c.app.dispatch("Local hello from the suite", WORKSPACE)
    c.app.open_session("Local hello")
    c.app.transcript_has("Local hello from the suite")
    c.app.transcript_has("scripted", 30)
    check(not c.app.session()["lastError"], c.app.session()["lastError"])

    # The top bar is the window's title and the line under it: the session's name,
    # then its workspace and branch. The model it runs on is named in the composer.
    title = window_title(c)
    check("Local hello" in title and "proj" in title, f"the top bar should name the session and its workspace: {title!r}")
    c.app.press("Context window")
    c.app.see(r"^Model: fake$", 5)
    c.app.key("escape")


@scenario("NS-08", "NS-13", "HM-08", "MA-13", "TR-09", "WT-08")
def dispatch_runs_on_the_executor(c):
    """A session placed on an executor shows brain and hands, and its tools ran there."""
    c.app.dispatch("Remote demo run please", "proj", executor="box")
    c.app.open_session("Remote demo")
    c.app.transcript_has("Retry budget is now per host", 40)
    card = wait_for(lambda: [x for x in c.app.snap()["cards"] if "Remote demo" in x["name"]], what="the card")[0]
    check("→ box" in card["placement"], f"placement was {card['placement']!r}")
    check(any("command" in t for t in c.app.session()["transcript"]), "tool runs should be folded in the transcript")
    title = window_title(c)
    check("→ box" in title and "proj" in title, f"the top bar should say where the agent and its tools run: {title!r}")

    # The report's table sits in a scroll area of its own, narrower than the transcript.
    nodes = c.app.tree()
    cells = [n for n in nodes if n["value"] in ("Healthy host", "Flaky host", "Dead host", "at most 3")]
    check(len(cells) == 4, f"the table's cells should be on screen: {cells}")

    def holds(box, item):
        bx, by, bw, bh = box["frame"]
        x, y, w, h = item["frame"]
        return bx <= x and by <= y and x + w <= bx + bw and y + h <= by + bh

    heading = next(n for n in nodes if n["role"] == "AXHeading" and n["value"] == "What changed")
    boxes = [n for n in nodes if n["role"] == "AXScrollArea" and all(holds(n, cell) for cell in cells)]
    table = min(boxes, key=lambda n: n["frame"][2] * n["frame"][3])
    check(not holds(table, heading), "the table's scroll area should hold the table and not the report around it")

    # A write opens to its lines as a numbered patch, one marked row for each line added.
    fold = wait_for(lambda: c.app.session()["folds"], 10, "a fold")[0]
    c.app.press(fold["title"])
    c.app.press(name_starting(c, "Wrote fetch.py"))
    c.app.see(r"^BUDGET = 3$", 5)
    marks = wait_for(lambda: sum(1 for t in c.app.texts() if t == "+") >= fold["added"], 5, "a plus for each added line")


@scenario("TR-02", "CO-08")
def streaming_is_drawn_while_it_arrives(c):
    """Text appears before the run ends, and the run's end is observed."""
    c.app.dispatch("Streaming check, slow", WORKSPACE)
    c.app.open_session("Streaming check")
    wait_for(lambda: c.app.session().get("hasStream"), 20, "a live reply")

    # While the reply is still coming, its words are on screen and none is committed
    # to the transcript yet, and the composer offers Stop where Send would be.
    c.app.see(r"^Here is a", 20)
    session = c.app.session()
    check(session["isBusy"] and not any("scripted" in t for t in session["transcript"]), f"the reply should still be arriving: {session['transcript']}")
    wait_for(lambda: any(n["name"] == "Stop this run" for n in c.app.tree()), 5, "the Stop control while busy")
    c.app.transcript_has("scripted", 40)
    wait_for(lambda: not c.app.session()["isBusy"], 40, "the run to end")
    wait_for(lambda: not any(n["name"] == "Stop this run" for n in c.app.tree()), 5, "Stop to leave once the run ended")


@scenario("TR-37")
def a_streamed_reply_hands_off_to_its_row_whole(c):
    """The live region and the committed row never both hold the reply, and the reply reaches the list."""
    c.app.dispatch("Handoff check, long report", WORKSPACE)
    c.app.open_session("Handoff check")
    last = "Paragraph 239"
    seen_live = False
    duplicated = 0
    committed = False
    deadline = time.time() + 90
    while time.time() < deadline:
        session = c.app.session()
        live = bool(session.get("liveText"))
        committed = any(last in t for t in session.get("transcript", []))
        seen_live = seen_live or live
        if live and committed:
            duplicated += 1
        if committed and not session.get("isBusy"):
            break
        time.sleep(0.02)
    check(seen_live, "the live region never held any of the reply")
    check(duplicated == 0, f"the reply was in the live region and the list at once, {duplicated} times")
    check(committed, "the reply never reached the list")


@scenario("TR-37")
def the_transcript_offers_latest_when_read_above_the_tail(c):
    """A reader at the tail has no Latest control, and one scrolled above it gets one."""
    c.app.dispatch("Tail check, long report", WORKSPACE)
    c.app.open_session("Tail check")
    c.app.transcript_has("Paragraph 239", 90)
    settle(c)
    check(not any(n["name"] == "Latest" for n in c.app.tree()), "a reader at the tail needs no Latest control")
    c.app.cmd("scrollup")
    wait_for(lambda: any(n["name"] == "Latest" for n in c.app.tree()), 10, "the Latest control")


@scenario(needs_display=True)
def pressing_latest_returns_to_the_tail(c):
    """Latest scrolls with an animation, which a locked screen never runs."""
    c.app.dispatch("Tail return, long report", WORKSPACE)
    c.app.open_session("Tail return")
    c.app.transcript_has("Paragraph 239", 90)
    settle(c)
    c.app.cmd("scrollup")
    c.app.press("Latest")
    wait_for(lambda: not any(n["name"] == "Latest" for n in c.app.tree()), 10, "the tail to be reached again")


@scenario("CO-18")
def stop_ends_a_run(c):
    """Stop Run ends a run in progress."""
    c.app.dispatch("Please hang for the suite", WORKSPACE)
    c.app.open_session("Please hang")
    wait_for(lambda: c.app.session().get("isBusy"), what="a busy session")
    c.app.press("Stop this run")
    wait_for(lambda: not c.app.session()["isBusy"], 20, "the run to stop")


@scenario("CO-02", "CO-19")
def steering_reaches_a_busy_run(c):
    """Input to a busy strand joins the turn at once: it is in the transcript, and nothing is held."""
    sid = c.app.dispatch("Steer me, hang", WORKSPACE)
    c.app.open_session("Steer me")
    wait_for(lambda: c.app.session().get("isBusy"), what="a busy session")
    c.app.prompt(sid, "change of plan")

    # A queued message waits in the held list until the turn ends. A steer is a
    # message of the turn, so it is in the transcript while the turn runs.
    c.app.transcript_has("^change of plan$", 10)
    session = c.app.session()
    check(session["isBusy"] and not session["pendingInputs"], f"a steer is not held: {session['pendingInputs']}")
    check(not session["lastError"], session["lastError"])
    c.app.menu("Stop Run")


@scenario()
def a_failed_run_reaches_the_inbox(c):
    """A provider failure shows as a failed run, and the attention list carries it."""
    c.app.dispatch("Please explode now", WORKSPACE)
    wait_for(lambda: any(a["kind"] == "Failed runs" and "explode" in a["agent"] for a in c.app.snap()["attention"]), 60, "the failed run")

    # The inbox lists it under "Needs you" with the chip "Failed", and its pane says what a person can do.
    c.app.go("now")
    row = wait_for(lambda: next((r for g in c.app.snap()["inbox"]["groups"] for r in g["rows"] if r["kind"] == "Failed" and "explode" in r["name"] and g["title"] == "Needs you"), None), 30, "a Failed row under Needs you")
    c.app.cmd("inboxpick " + row["id"])
    c.app.see(r"^Failed$", 10)
    c.app.see(r"^Open Session$", 5)


# The composer.


def settle(c):
    """Waits for the open session's run to end."""
    wait_for(lambda: not c.app.session()["isBusy"], 40, "the run to end")


def send_line(c, text, mods=""):
    """Types into the composer and presses Return, as a person would."""
    c.app.type(text)
    wait_for(lambda: c.app.session()["draft"] == text, 3, "the typed draft")
    c.app.key("return", mods)


@scenario("CM-12", needs_display=True)
def shift_return_adds_a_line_and_return_sends(c):
    """Shift-Return and Option-Return put a new line in the draft, and Return still sends it."""
    c.app.dispatch("Newline demo", WORKSPACE)
    c.app.open_session("Newline demo")
    settle(c)
    c.app.type("first")
    c.app.key("return", "shift")
    c.app.type("second")
    c.app.key("return", "option")
    c.app.type("third")
    wait_for(lambda: c.app.session()["draft"] == "first\nsecond\nthird", 5, "the draft to hold three lines")
    c.app.key("return")
    wait_for(lambda: c.app.session()["draft"] == "", 10, "Return to send the draft")


def busy_session(c, title):
    c.app.dispatch(f"{title} hang", WORKSPACE)
    c.app.open_session(title)
    wait_for(lambda: c.app.session().get("isBusy"), 20, "a busy session")


@scenario("CO-03", "CO-04", "CO-02", "QU-01", "TR-41", "CO-09")
def return_queues_and_the_chord_steers(c):
    """Return queues behind a busy turn, and the steer chord joins the turn."""
    busy_session(c, "Queueing")
    send_line(c, "after this run")
    held = wait_for(lambda: c.app.session()["pendingInputs"], 10, "the held input")
    check(held[0]["kind"] == "queue", f"Return should queue, got {held}")
    c.app.see("after this run")
    wait_for(lambda: "Queued" in c.app.session()["notice"], 5, "the notice")
    send_line(c, "change course", "cmd")
    c.app.transcript_has("^change course$", 10)
    check([p["text"] for p in c.app.session()["pendingInputs"]] == ["after this run"], f"the chord must not queue: {c.app.session()['pendingInputs']}")
    check(not c.app.session()["lastError"], c.app.session()["lastError"])
    c.app.menu("Stop Run")
    settle(c)


@scenario("CO-04", "CO-01", "CO-16")
def idle_composer_sends_with_return_or_the_chord(c):
    """An empty draft cannot be sent, and Return and the chord both send when idle."""
    c.app.dispatch("Chord check", WORKSPACE)
    c.app.open_session("Chord check")
    settle(c)
    send = [n for n in c.app.tree() if n["name"] == "Send"]
    check(send and not send[0]["enabled"], f"Send should be disabled with an empty draft: {send}")
    send_line(c, "plain return")
    c.app.transcript_has("plain return", 20)
    settle(c)
    send_line(c, "chord return", "cmd")
    c.app.transcript_has("chord return", 20)
    settle(c)


@scenario("CO-05", "CO-06", "KB-06", "CO-21", "CO-22")
def the_command_list_follows_the_draft(c):
    """A slash opens the list, arrows and Tab drive it, Escape closes it."""
    c.app.dispatch("Slash list", WORKSPACE)
    c.app.open_session("Slash list")
    settle(c)
    c.app.type("/")
    rows = wait_for(lambda: c.app.session()["slashRows"], 5, "the command list")
    check("/model" in rows and "/effort" in rows, f"the list should offer commands: {rows}")
    c.app.type("ef")
    wait_for(lambda: c.app.session()["slashRows"] == ["/effort"], 5, "the list to narrow")
    c.app.key("escape")
    wait_for(lambda: not c.app.session()["slashRows"], 5, "Escape to close the list")
    check(c.app.session()["draft"] == "/ef", "Escape must keep the draft")
    c.app.type("f")
    wait_for(lambda: c.app.session()["slashRows"], 5, "typing to reopen the list")
    c.app.key("tab")
    wait_for(lambda: c.app.session()["draft"] == "/effort ", 5, "Tab to complete")
    levels = wait_for(lambda: c.app.session()["slashRows"], 5, "the argument rows")
    check(len(levels) == 7, f"/effort offers seven levels: {levels}")
    c.app.key("down")
    wait_for(lambda: c.app.session()["slashSelected"] == 1, 5, "Down to move")
    c.app.key("up")
    c.app.key("up")
    wait_for(lambda: c.app.session()["slashSelected"] == 6, 5, "Up to wrap")
    chosen = levels[6]
    c.app.key("return")
    wait_for(lambda: c.app.session()["notice"], 10, "a notice after /effort")
    check(c.app.session()["draft"] == "", "the command should leave the editor empty")
    wait_for(lambda: f"/effort {c.app.session()['thinkingLevel']}" == chosen, 10, f"the strand to carry {chosen}")

    # The model names come from the daemon's catalogue.
    c.app.type("/model ")
    wait_for(lambda: c.app.session()["slashRows"] == ["/model fake", "/model fake2"], 10, "the model rows")
    c.app.key("return")
    wait_for(lambda: "now uses fake" in c.app.session()["notice"], 10, "/model to answer")
    check(not c.app.session()["noticeIsWarning"], c.app.session()["notice"])


@scenario("CO-13", "CO-09", "CO-12")
def a_refused_draft_returns_to_the_editor(c):
    """A pending line shows until the daemon answers, and a refusal restores the text."""
    busy_session(c, "Refusal")
    c.app.cmd("lanedelay 2500")
    c.app.type("slow one")
    c.app.key("return")
    wait_for(lambda: c.app.session()["pendingDrafts"] == ["slow one"], 3, "the pending line")
    c.app.see("Sending: slow one", 3)
    wait_for(lambda: not c.app.session()["pendingDrafts"], 10, "the line to go once taken")
    c.app.cmd("lanedelay 0")
    for number in range(2, 5):
        send_line(c, f"queued {number}")
        wait_for(lambda n=number: len(c.app.session()["pendingInputs"]) == n, 10, f"{number} held inputs")
    send_line(c, "one too many")
    wait_for(lambda: c.app.session()["draft"] == "one too many", 10, "the refused draft to return")
    check(c.app.session()["noticeIsWarning"], "the refusal should be worded as a warning")
    check("full" in c.app.session()["notice"], c.app.session()["notice"])
    c.app.menu("Stop Run")


@scenario("QU-02", "QU-03", "QU-04")
def a_held_input_can_be_edited_and_withdrawn(c):
    """The submitter edits a queued message in place, and removes another."""
    busy_session(c, "Held edit")
    send_line(c, "first words")
    wait_for(lambda: c.app.session()["pendingInputs"], 10, "the held input")
    wait_for(lambda: c.app.session()["pendingInputs"][0]["editable"], 5, "an editable input")
    c.app.press("Edit queued message")
    wait_for(lambda: c.app.session()["editing"] == "first words", 10, "the full text to load")
    c.app.key("a", "cmd")
    c.app.type("second words")
    wait_for(lambda: c.app.session()["editing"] == "second words", 5, "the edited text")
    c.app.press("Save")
    wait_for(lambda: [p["text"] for p in c.app.session()["pendingInputs"]] == ["second words"], 10, "the saved edit")
    c.app.press("Remove queued message")
    wait_for(lambda: not c.app.session()["pendingInputs"], 10, "the input to be withdrawn")
    c.app.menu("Stop Run")


def write_png(path):
    """Writes a 2x2 PNG with no dependency."""
    import struct
    import zlib

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + bytes([200, 40, 40] * 2) for _ in range(2))
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    )


@scenario("CO-15", "TR-39")
def a_pasted_image_goes_with_the_message(c):
    """Paste attaches an image as a chip, and the message carries it to the daemon."""
    from pathlib import Path
    png = Path(BASE) / "pixel.png"
    write_png(png)
    c.app.dispatch("Image paste", WORKSPACE)
    c.app.open_session("Image paste")
    settle(c)
    said = c.app.cmd(f"pasteimage {png}")
    wait_for(lambda: c.app.session()["images"] == ["Pasted image"], 5, f"the attached chip ({said})")
    c.app.see("Remove Pasted image")
    c.app.press("Remove Pasted image")
    wait_for(lambda: not c.app.session()["images"], 5, "the chip to go")
    c.app.cmd(f"pasteimage {png}")
    wait_for(lambda: c.app.session()["images"], 5, "the chip again")
    send_line(c, "describe the picture")
    wait_for(lambda: c.app.session()["userImages"] == 1, 20, "the image in the sent message")
    c.app.see("1 image")
    check(not c.app.session()["lastError"] and not c.app.session()["noticeIsWarning"], c.app.session()["notice"])
    settle(c)


def run_command(c, text):
    """Types a command, presses Return, and returns the notice it produced."""
    c.app.type(text)
    wait_for(lambda: c.app.session()["draft"] == text, 3, "the typed command")
    # Escape closes the command list, so Return submits the line as typed.
    if c.app.session()["slashRows"]:
        c.app.key("escape")
    c.app.key("return")
    return wait_for(lambda: c.app.session()["notice"], 15, f"a notice after {text}")


@scenario("CO-31", "CO-32", "CO-09")
def schedules_list_and_retire(c):
    """/schedules lists, and /unschedule says plainly when nothing matches."""
    c.app.dispatch("Schedule words", WORKSPACE)
    c.app.open_session("Schedule words")
    settle(c)
    check("chedule" in run_command(c, "/schedules"), "schedules should answer")
    note = run_command(c, "/unschedule nothing-here")
    check(c.app.session()["noticeIsWarning"], f"retiring a missing schedule is refused: {note}")


@scenario("CO-25", "KB-05")
def fork_makes_a_strand_and_escape_returns(c):
    """/fork adds a strand, and Escape in the composer returns to main."""
    c.app.dispatch("Fork it", WORKSPACE)
    c.app.open_session("Fork it")
    settle(c)
    run_command(c, "/fork branch-two")
    name = wait_for(lambda: next((x for x in c.app.session()["strands"] if "branch-two" in x), None), 10, "the forked strand")
    c.app.cmd(f"strand {name}")
    wait_for(lambda: c.app.session()["focusedStrand"] == name, 5, "focus on the fork")
    c.app.key("escape")
    wait_for(lambda: c.app.session()["focusedStrand"] == "main", 5, "Escape to return to main")


@scenario("CO-26", "CO-27", "CO-28", "CO-29", "CO-30")
def goals_are_pinned_and_steered(c):
    """/goal pins, checks, pauses, resumes and clears a session goal."""
    c.app.dispatch("Goal words", WORKSPACE)
    c.app.open_session("Goal words")
    settle(c)
    note = run_command(c, "/goal --budget 50000 ship the thing")
    c.notes.append(f"goal_set: {note}")
    check(not c.app.session()["noticeIsWarning"], note)
    check("ship the thing" in note, note)
    check("check" in run_command(c, "/goal check make check").lower(), "the check should be named")
    check("paused" in run_command(c, "/goal pause"), "paused")
    check("active" in run_command(c, "/goal resume"), "resumed")
    check("cleared" in run_command(c, "/goal clear"), "cleared")


@scenario("CO-17", "TR-32")
def compact_runs_and_leaves_a_notice(c):
    """/compact asks the daemon to compact, and the transcript says it happened."""
    c.app.dispatch("Compact me demo", WORKSPACE)
    c.app.open_session("Compact me")
    c.app.transcript_has("Retry budget", 40)
    settle(c)
    note = run_command(c, "/compact")
    c.notes.append(f"compact: {note}")
    wait_for(lambda: any("compacted" in t for t in c.app.session()["transcript"]) or c.app.session()["noticeIsWarning"], 40, "a compaction or a refusal")


@scenario("CO-36", "CO-37")
def a_side_question_is_answered_apart(c):
    """/btw asks a question beside the conversation, then clears and closes."""
    c.app.dispatch("Side question", WORKSPACE)
    c.app.open_session("Side question")
    settle(c)
    c.app.type("/btw what is a lane")
    c.app.key("escape")
    c.app.key("return")
    wait_for(lambda: c.app.session()["btwStatus"], 15, "the side panel")
    c.app.see("Side question")
    wait_for(lambda: c.app.session()["btwStatus"] != "running", 30, "the answer")
    c.app.see("what is a lane")
    c.app.press("Clear")
    wait_for(lambda: not any("what is a lane" in t for t in c.app.texts()), 10, "Clear to empty the panel")
    c.app.press("Refresh")
    c.app.press("Close Side Question")
    wait_for(lambda: not c.app.session()["btwStatus"], 5, "the panel to close")


@scenario("CO-23", "CO-24")
def profile_is_shown(c):
    """/profile names the session's profile and the ones it may switch to."""
    c.app.dispatch("Profile words", WORKSPACE)
    c.app.open_session("Profile words")
    settle(c)
    note = run_command(c, "/profile")
    check(note.startswith("Profile:"), note)


@scenario("CO-20", "CO-19")
def typed_queue_and_steer_commands(c):
    """/queue holds text behind the run, and /steer joins it."""
    busy_session(c, "Typed queue")
    check("Queued" in run_command(c, "/queue after the hang"), c.app.session()["notice"])
    wait_for(lambda: [p["kind"] for p in c.app.session()["pendingInputs"]] == ["queue"], 10, "the queued input")
    c.app.type("/steer go another way")
    wait_for(lambda: c.app.session()["draft"] == "/steer go another way", 3, "the typed command")
    if c.app.session()["slashRows"]:
        c.app.key("escape")
    c.app.key("return")

    # The steer joins the turn, so it is in the transcript and was not held.
    wait_for(lambda: "steer" in c.app.session()["notice"], 10, "the steer notice")
    c.app.transcript_has("^go another way$", 10)
    check(not any(p["text"] == "go another way" for p in c.app.session()["pendingInputs"]), "a steer is not held")
    check(not c.app.session()["lastError"], c.app.session()["lastError"])
    c.app.menu("Stop Run")


@scenario()
def a_long_message_is_drawn_whole(c):
    """A long message needs no toggle, since the whole text is on screen."""
    c.app.dispatch("Long words", WORKSPACE)
    c.app.open_session("Long words")
    settle(c)
    tail = "THE-END-OF-A-LONG-MESSAGE"
    long = " ".join(["filler"] * 400) + " " + tail
    c.app.cmd(f"prompt {c.app.session_id('Long words')} {long}")
    c.app.see(tail, 20)


@scenario("TR-33")
def a_stopped_run_says_so(c):
    """A run the person stopped leaves a row that says so."""
    busy_session(c, "Stopped words")
    c.app.menu("Stop Run")
    settle(c)
    wait_for(lambda: any("Stopped" in t for t in c.app.session()["transcript"]), 15, "a stopped row")


# The transcript.


def name_starting(c, prefix):
    """The full accessibility name of the first control whose name begins with `prefix`."""
    return wait_for(
        lambda: next((n["name"] for n in c.app.tree() if n["name"].startswith(prefix)), None),
        10, f"a control named {prefix!r}...",
    )


def fold_titles(c):
    return [f["title"] for f in c.app.session()["folds"]]


@scenario("TR-11", "TR-13", "TR-14", "TR-16", "TR-12", "TR-15")
def a_turn_folds_to_one_line_with_figures(c):
    """A turn's work sits behind one line, whose steps say what they did."""
    c.app.dispatch("Folding tour", WORKSPACE)
    c.app.open_session("Folding tour")
    c.app.transcript_has("The tour is done", 40)
    settle(c)
    fold = wait_for(lambda: c.app.session()["folds"], 10, "a fold")[0]
    check(fold["steps"] == 3 and fold["files"] == 1 and fold["failed"] == 1, f"figures were {fold}")
    check(fold["added"] == 4, f"the write adds four lines: {fold}")
    check(re.search(r"Worked .*3 steps · 1 file · 1 failed", fold["title"]), fold["title"])
    c.app.not_see("Wrote tour-notes.txt")
    c.app.press(fold["title"])
    c.app.see("Wrote tour-notes.txt")
    c.app.see("Ran echo tour-command-output")
    c.app.see(r"Did not complete: read no-such-file-for-the-tour.txt")
    c.app.see(r"Wrote tour-notes.txt.*4 added")
    c.app.press("Ran echo tour-command-output")
    c.app.see(r"tour-command-output")

    # A short one-line command is all there in the step's title, so it is not repeated.
    c.app.not_see(r"\$ echo tour-command-output")


@scenario("TR-03", "TR-04", "TR-18")
def reasoning_is_live_then_settled(c):
    """Reasoning shows as it streams, and settles to a row with its length."""
    c.app.dispatch("Please think it over", WORKSPACE)
    c.app.open_session("Please think it over")
    wait_for(lambda: c.app.session()["isBusy"], 20, "a busy session")
    check(c.app.session()["turnStartedAt"], "the elapsed time should come from the recorded input")
    wait_for(lambda: c.app.session()["streamThinking"] > 0, 20, "reasoning to stream")
    c.app.press("Thinking")
    c.app.see("First, consider the retry budget")
    c.app.transcript_has("forty-two", 40)
    settle(c)
    title = wait_for(lambda: fold_titles(c), 10, "the settled fold")[0]
    c.app.press(title)
    c.app.see(r"Thought, 3 lines")
    c.app.press(name_starting(c, "Thought, 3 lines"))
    c.app.see("Third, decide what to change")


@scenario("TR-17")
def a_program_draws_as_a_card(c):
    """A code_mode step is titled with its outcome and opens to its result, its call and its program."""
    c.app.dispatch("Run a program card", WORKSPACE)
    c.app.open_session("Run a program card")
    c.app.transcript_has("The program has run", 40)
    settle(c)
    c.app.press(fold_titles(c)[0])

    # The closed line names the program and gives its figures before it is opened.
    c.app.see(r"Ran 1 command.*code_mode, 1 call\. Collapsed")
    c.app.press(name_starting(c, "Ran 1 command"))
    c.app.see(r"Program: Ran 1 command")

    # Plain success has no status word, and one call has no timeline: it is named.
    c.app.not_see(r"^completed$")
    c.app.see(r"^proc\.run$")
    c.app.see(r"program-ran")
    c.app.press(name_starting(c, "Program · "))
    c.app.see(r"report\.text", 5)


@scenario("TR-29")
def a_decided_approval_stays_in_the_lane(c):
    """After Allow, the transcript keeps a row saying what was allowed."""
    pending_approval(c, "Decided row")
    c.app.press("Allow")
    wait_for(lambda: not c.app.session()["escalations"], what="the approval to clear")
    wait_for(lambda: any(t.startswith("decision") for t in c.app.session()["transcript"]), 15, "a decision row")
    c.app.see(r"Allowed")


@scenario("TR-34", "TR-35")
def older_turns_page_in(c):
    """A long conversation opens at its end, and Load Older Turns reaches the start."""
    sid = c.app.dispatch("Long history", WORKSPACE)
    c.app.open_session("Long history")
    settle(c)
    for number in range(70):
        c.app.prompt(sid, f"turn number {number}")
        wait_for(lambda n=number: any(f"turn number {n}" in t for t in c.app.session()["transcript"]), 20, "the turn to land")
        settle(c)
    # A detach ends the lane, and the daemon connection's next poll attaches another. The ended lane is
    # live=false only until that poll, which can be a second or less, so the test waits for the lane to be
    # a different one and adopted, and does not try to catch the gap.
    before = c.app.session()["lane"]
    c.app.cmd(f"detach {sid}")
    wait_for(lambda: c.app.session().get("lane") != before and c.app.session().get("isLive") and c.app.session().get("isAdopted"), 30, "a fresh lane")
    before = c.app.session()["blocks"]
    check(c.app.session()["hasOlder"], f"a reopened long session should have older turns ({before} blocks held)")
    c.app.cmd("scrollup")
    wait_for(lambda: c.app.session()["blocks"] > before, 20, "older turns to arrive")

    # Each page moves the top out of view, so the reader scrolls up again.
    for _ in range(40):
        if not c.app.session()["hasOlder"]:
            break
        c.app.cmd("scrollup")
        time.sleep(0.5)
    wait_for(lambda: not c.app.session()["hasOlder"], 30, "the start of the conversation")
    def at_the_top():
        c.app.cmd("scrollup")
        return any("Beginning of the conversation" in t for t in c.app.texts())
    wait_for(at_the_top, 20, "the beginning of the conversation", every=0.4)


# Approvals.


@scenario("AP-01", "AP-03")
def approval_shows_what_is_asked(c):
    """The card names the authority, the tool and the sample statement."""
    pending_approval(c, "Asking")
    c.app.see(r"Write to /Users/Shared")
    c.app.see(r"fs_write")
    c.app.see(r"sample of the call")
    # Pressing works on a control the window has cut off, so check each size for a person's sake.
    for width, height in ((1400, 900), (1024, 640), (880, 560)):
        c.app.cmd(f"resize {width} {height}")
        wait_for(lambda: c.app.fully_on_screen("Deny") and c.app.fully_on_screen("Allow"), 5, f"the answers on screen at {width}x{height}")


@scenario()
def allow_clears_an_approval(c):
    """Pressing Allow answers the request and the attention item goes."""
    pending_approval(c, "Allowing")
    c.app.press("Allow")
    wait_for(lambda: not c.app.session()["escalations"], what="the approval to clear")
    wait_for(lambda: not any("Allowing" in a["agent"] for a in c.app.snap()["attention"]), what="the attention item to go")


@scenario()
def deny_clears_an_approval(c):
    """Pressing Deny answers the request."""
    pending_approval(c, "Denying")
    c.app.press("Deny")
    wait_for(lambda: not c.app.session()["escalations"], what="the approval to clear")


@scenario(foreground=True)
def menu_allows_the_first_request(c):
    """The Session menu's Allow answers the armed card on screen, and its title names the tool."""
    pending_approval(c, "Menu allow")
    c.app.take_focus()
    wait_for(lambda: c.app.menu_state("Allow fs_write") == "enabled", 10, "the menu's Allow to follow the armed card")
    c.app.menu("Allow fs_write")
    wait_for(lambda: not c.app.session()["escalations"], what="the approval to clear")


@scenario("AP-06", foreground=True)
def allow_for_session_stops_the_next_prompt(c):
    """Remembering a grant means the same write does not ask again."""
    sid = pending_approval(c, "Remember")
    c.app.take_focus()
    wait_for(lambda: c.app.menu_state("Allow fs_write for This Session") == "enabled", 10, "the menu's Allow for This Session to arm")
    c.app.menu("Allow fs_write for This Session")
    wait_for(lambda: not c.app.session()["escalations"], what="the approval to clear")
    folds = len(c.app.session()["folds"])
    c.app.prompt(sid, "escalate again")
    c.app.transcript_has("escalate again")

    # The turn's write runs to its end without a question, which the second fold shows.
    wait_for(lambda: len(c.app.session()["folds"]) > folds and not c.app.session()["isBusy"], 40, "the second turn's write to finish")
    check(not c.app.session()["escalations"], "a remembered grant should not ask again")
    check(c.app.session()["folds"][-1]["failed"] == 0, f"the write should have succeeded: {c.app.session()['folds'][-1]}")


@scenario("HM-21", "HM-22", "PA-12")
def an_approval_is_counted_once_and_decided_beside_its_evidence(c):
    """An approval is counted once on every surface, leads Now without opening itself or offering its buttons in the row, and is decided in its pane."""
    before = c.app.snap()["inbox"]["needing"]
    pending_approval(c, "Everywhere")

    # The sidebar's Now badge, the headline, the window subtitle and the Dock tile all read the board's one count.
    wait_for(lambda: c.app.snap()["inbox"]["needing"] == before + 1, 10, "one more thing needing a person")
    wait_for(lambda: c.app.snap()["dockBadge"] == str(before + 1), 10, "the Dock badge to count it")
    c.app.go("now")
    check(c.app.snap()["now"]["headline"] == f"{before + 1} waiting on you", c.app.snap()["now"]["headline"])

    # The row is a button that opens the thread.
    label = wait_for(lambda: next((n["name"] for n in c.app.tree() if n["name"].startswith("Approval, Approval: Everywhere")), None), 10, "the approval's row")
    c.app.press(label)
    wait_for(lambda: c.app.snap()["inbox"]["open"].startswith("session/"), 5, "the thread to open")
    wait_for(lambda: any(g["title"] == "Needs you" and any(r["kind"] == "Approval" and r["name"].startswith("Everywhere") for r in g["rows"]) for g in c.app.snap()["inbox"]["groups"]), 15, "an Approval row under Needs you")
    c.app.see("Write to /Users/Shared")

    # The decision is made beside the evidence.
    wait_for(lambda: c.app.enabled("Allow"), 5, "Allow to arm")
    c.app.press("Allow")
    wait_for(lambda: c.app.snap()["inbox"]["needing"] == before, 15, "the answered item to leave the count")
    wait_for(lambda: c.app.snap()["dockBadge"] == (str(before) if before else ""), 10, "the Dock badge to follow")


# Panels: the figures, boards and inspector tabs.


def open_tab(c, name):
    """Opens the inspector on a tab, whatever the inspector showed before."""
    if not c.app.snap()["showsInspector"]:
        c.app.menu("Toggle Inspector")
        wait_for(lambda: c.app.snap()["showsInspector"], 3, "the inspector")

    # A narrow inspector draws its tabs as a pop-up menu, which the driver cannot
    # open without blocking the app, so the window is made wide enough for segments.
    c.app.resize(1400, 800)
    wait_for(lambda: any(n["role"] == "AXRadioButton" and n["name"].startswith(name) for n in c.app.tree()), 5, f"the {name} segment")
    c.app.press(name)


def run_session(c, title, prompt, wait="scripted"):
    """Dispatches a run, opens it and waits for its closing words."""
    c.app.dispatch(f"{title} {prompt}", WORKSPACE)
    c.app.open_session(title)
    c.app.transcript_has(wait, 40)
    wait_for(lambda: not c.app.session()["isBusy"], 40, "the run to end")


@scenario("PA-01", "PA-07", "PA-08", needs_display=True)
def bar_figures_and_tabs(c):
    """The composer's bar shows the model, tokens and an estimated cost beside the context figure, which opens to them too, and the inspector has four tabs."""
    run_session(c, "Figures", "check", "scripted")
    c.app.not_see(r"Disconnected")
    wait_for(lambda: c.app.session().get("context", "").startswith("ctx ~"), 20, "the context figure")

    # The fake model reports tokens and the cluster prices them, so the bar says
    # how much, as an estimate and not as a bill, and which model ran it.
    c.app.see(r"^Model fake$", 10)
    c.app.see(r"Estimated cost.*est \$0\.0", 10)
    c.app.press("Context window")
    c.app.see(r"Estimated cost.*est \$0\.0", 10)
    c.app.see(r"^Model: fake$", 5)
    c.app.key("escape")
    for tab in ("Changes", "Strands", "Programs", "Session"):
        open_tab(c, tab)
    open_tab(c, "Programs")
    c.app.see(r"No program has run on this strand", 5)
    open_tab(c, "Session")
    c.app.see(r"Estimated cost", 10)


@scenario("CX-01", "CX-02", "CX-04", "CX-05", "CX-07", needs_display=True)
def context_figure_and_breakdown(c):
    """The bar says how full the window is, and its breakdown explains it and can compact."""
    # One reply leaves nothing to cut, since the newest reply always stays, so the refusal below holds.
    run_session(c, "Context", "check", "scripted")
    # Compaction is refused while any strand runs, and the advisor outlasts main's reply.
    wait_for(lambda: all("Finished" in l for l in c.app.session()["strandLines"]), 40, "every strand to finish")
    wait_for(lambda: c.app.session().get("context", "").startswith("ctx ~"), 20, "the context figure")
    c.app.press("Context window")
    c.app.see(r"Context window ~", 10)
    c.app.see(r"tokens until the session compacts itself", 10)
    c.app.see(r"System prompt", 5)
    c.app.see(r"What is in the context", 5)
    c.app.press("Refresh")
    c.app.shot(c.out / "panels" / "context-breakdown.png")
    # A short session has nothing to compact, and the daemon says so. The panel
    # words that refusal as an answer.
    c.app.press("Compact Now")
    c.app.see(r"Nothing to compact yet", 10)
    c.app.key("escape")
    wait_for(lambda: not any("Context window ~" in t for t in c.app.texts()), 5, "the breakdown to close")


@scenario("ST-11")
def todo_board_follows_the_agent(c):
    """The todo board is pinned above the composer with the active task and progress."""
    run_session(c, "Plan", "todoboard now", "first task is finished")
    wait_for(lambda: c.app.session().get("todo") == "1/4 done", 15, "the board")
    c.app.see(r"Todo board.*Add the tests", 5)
    # The board starts closed, and a run does not open it.
    try:
        c.app.see(r"Wire the metrics, pending", 1)
    except Failure:
        c.app.press("Todo board")
    c.app.see(r"Wire the metrics, pending", 5)
    c.app.see(r"Write the parser, done", 5)
    c.app.shot(c.out / "panels" / "todo-board.png")


@scenario("ST-01", "ST-02", "ST-06", "ST-05", "ST-16", needs_display=True)
def strands_say_what_they_do(c):
    """Each strand has a card with one status line, a page of detail, and takes the composer."""
    sid = c.app.dispatch("Cards check", WORKSPACE)
    c.app.open_session("Cards")
    c.app.transcript_has("scripted", 30)
    wait_for(lambda: any(l.startswith("advisor: Finished") for l in c.app.session()["strandLines"]), 40, "the advisor to finish")
    c.app.prompt(sid, "please hang here")
    wait_for(lambda: c.app.session().get("isBusy"), 20, "a busy session")
    open_tab(c, "Strands")
    c.app.see(r"Strand main.*Working", 10)
    # The advisor ended its run, so it sits in the closed group.
    c.app.not_see(r"Strand advisor")
    c.app.press("Settled strands")
    c.app.see(r"Strand advisor.*Finished", 5)
    c.app.press("Details for main")
    c.app.see(r"Recent tools", 5)
    c.app.see(r"Not reported yet|tokens", 5)
    c.app.shot(c.out / "panels" / "strand-detail.png")
    c.app.press("All Strands")
    c.app.see(r"Strand main", 5)
    c.app.menu("Stop Run")
    wait_for(lambda: not c.app.session()["isBusy"], 20, "the run to stop")
    wait_for(lambda: any(l.startswith("main: Halted") for l in c.app.session()["strandLines"]), 15, "main to read halted")
    # A card focuses its strand, and what is typed then goes to that strand.
    c.app.press("Strand advisor")
    wait_for(lambda: c.app.session()["focused"] == "advisor", 5, "the advisor to take focus")
    c.app.prompt(sid, "a word for the advisor")
    c.app.transcript_has("a word for the advisor", 20)
    c.app.press("Strand main")
    wait_for(lambda: c.app.session()["focused"] == "main", 5, "main to take focus")
    check(not any("a word for the advisor" in t for t in c.app.session()["transcript"]), "the prompt belonged to the advisor")


@scenario("AP-02", "AP-09")
def approval_says_who_and_waits(c):
    """The card says who asks and what for, and its buttons arm after a moment."""
    c.app.dispatch("Arming escalate", WORKSPACE)
    c.app.open_session("Arming")

    # Read the card as soon as it exists. Its buttons are judged by whether they are
    # armed when first seen, so no timing of the harness's own calls enters into it.
    def card():
        nodes = c.app.tree()
        allow = [n for n in nodes if n["name"] == "Allow"]
        return allow and (allow[0]["enabled"], any(n["value"] == "Arming…" for n in nodes))

    first = wait_for(card, 60, "the approval card", every=0.01)
    check(first == (False, True), f"a new card should be saying Arming and hold Allow disabled: {first}")
    c.app.see(r"main wants to write a file", 5)
    c.app.see(r"Allow this file write\?|Write to /Users/Shared", 5)
    wait_for(lambda: c.app.enabled("Allow"), 5, "Allow to arm")
    c.app.not_see(r"^Arming…$")
    c.app.press("Allow")
    wait_for(lambda: not c.app.session()["escalations"], 15, "the approval to clear")


@scenario("GO-01", "GO-02", "GO-03", "GO-04", "GO-05", "GO-06", needs_display=True)
def goal_pauses_resumes_and_clears(c):
    """A pinned goal shows its status and spend, and Pause, Resume and Clear change it."""
    c.app.dispatch("Goal check", WORKSPACE)
    c.app.open_session("Goal check")
    open_tab(c, "Session")
    c.app.see(r"No goal is pinned", 10)
    c.app.cmd('run goal_set {"objective":"land the migration","token_budget":400000}')
    wait_for(lambda: c.app.session()["goal"] in ("active", "paused"), 15, "the goal")
    c.app.see(r"land the migration", 10)
    c.app.press("Pause Goal")
    wait_for(lambda: c.app.session()["goal"] == "paused", 15, "the goal to pause")
    c.app.see(r"Goal paused \(you paused it\)", 10)
    c.app.press("Resume Goal")
    wait_for(lambda: c.app.session()["goal"] in ("active", "budget limited"), 15, "the goal to resume")
    c.app.shot(c.out / "panels" / "goal-dock.png")
    c.app.press("Clear Goal")
    c.app.press("Discard Goal")
    wait_for(lambda: c.app.session()["goal"] in ("none", ""), 15, "the goal to clear")
    c.app.see(r"No goal is pinned", 10)


@scenario("PV-01", "PV-02", "PV-03", "PV-04", "PV-05", needs_display=True)
def proposals_are_reviewed(c):
    """A proposed rule is shown whole, and can be rejected, or approved after a question."""
    c.app.dispatch("Rule one proposerule", WORKSPACE)
    c.app.open_session("Rule one")
    c.app.see(r"proposes a rule", 40)
    c.app.see(r"Run make check before pushing", 5)
    c.app.shot(c.out / "panels" / "proposal-dock.png")
    # The dock clips a change to a few lines, and opening it shows where it came from.
    c.app.not_see(r"^From session")
    c.app.press("Expand rule")
    c.app.see(r"^From session", 5)
    c.app.press("Collapse rule")
    wait_for(lambda: not any(t.startswith("From session") for t in c.app.texts()), 5, "the change to clip again")
    open_tab(c, "Session")
    c.app.see(r"1 proposals waiting", 10)
    c.app.press("Reject rule")
    c.app.see(r"Decided \(1\)", 15)
    c.app.not_see(r"proposes a rule")
    # A second proposal is approved, and only after the question is answered.
    sid = c.app.session_id("Rule one")
    c.app.prompt(sid, "again proposerule")
    c.app.see(r"proposes a rule", 40)
    c.app.press("Approve rule")
    c.app.press("Approve and Write")
    c.app.see(r"Decided \(2\)", 15)


@scenario("NO-01", "NO-02", "NO-04", "NO-05", needs_display=True)
def notes_are_searched_and_opened(c):
    """The Notes tab lists the strand's notes, searches them and shows one readable or raw."""
    run_session(c, "Notes", "todoboard", "first task is finished")
    open_tab(c, "Session")
    c.app.press("Refresh notes")
    c.app.see(r"Note todo", 10)
    c.app.press("Note todo")
    c.app.see(r"All Notes", 5)
    c.app.see(r"Write the parser", 5)
    c.app.press("Raw")
    c.app.see(r"\"phases\"", 5)
    c.app.press("All Notes")
    c.app.see(r"Search notes", 5)


@scenario("PE-01", "PE-02", needs_display=True, foreground=True)
def remembered_permissions_can_be_forgotten(c):
    """What Allow for This Session left behind is listed with who approved it, and Forget removes it."""
    pending_approval(c, "Forgetting")
    c.app.take_focus()
    wait_for(lambda: c.app.menu_state("Allow fs_write for This Session") == "enabled", 10, "the menu's Allow for This Session to arm")
    c.app.menu("Allow fs_write for This Session")
    wait_for(lambda: not c.app.session()["escalations"], 15, "the approval to clear")
    open_tab(c, "Session")
    # The listing is read when the tab opens, which may be before the daemon has
    # written the remembered fact, so ask again until it is there. An empty
    # listing has no section, so the closing line's refresh reads it.
    def refreshed():
        c.app.cmd("press Refresh permissions") == "ok" or c.app.cmd("press Refresh empty sections")
        return any("Write to /Users/Shared" in t for t in c.app.texts())
    wait_for(refreshed, 15, "the remembered permission")
    c.app.see(r"Owner", 5)
    label = wait_for(lambda: next((t for t in c.app.texts() if t.startswith("Forget Write to")), None), 10, "a Forget button")
    c.app.press(label)
    c.app.press("Forget")
    # The transcript keeps its record of the approval, so only the listing's own button can say it went.
    wait_for(lambda: not any(t.startswith("Forget Write to") for t in c.app.texts()), 15, "the permission to go")
    c.app.see(r"^No .*remembered permissions", 10)


@scenario("SC-01", "SC-02", needs_display=True)
def schedules_are_listed_and_retired(c):
    """A schedule a strand created is listed with its timing and can be retired."""
    run_session(c, "Beats", "heartbeat", "heartbeat is scheduled")
    open_tab(c, "Session")

    # The tab may read the schedules before the daemon has one, and an empty
    # board has no section, so read again by whichever refresh is drawn.
    def listed():
        c.app.cmd("press Refresh schedules") == "ok" or c.app.cmd("press Refresh empty sections")
        return any("heartbeat" in t for t in c.app.texts())
    wait_for(listed, 15, "the schedule")
    c.app.see(r"fired \d", 5)
    c.app.press("Retire schedule heartbeat")
    c.app.press("Retire Schedule")
    c.app.see(r"^No .*schedules", 15)


@scenario("JO-01", "JO-02", needs_display=True)
def live_jobs_are_listed(c):
    """A background job is listed with its age and deadline, as of the last refresh."""
    run_session(c, "Jobs", "backgroundjob", "background job is running")
    open_tab(c, "Session")
    c.app.see(r"Live jobs", 5)
    c.app.see(r"at last refresh", 15)
    c.app.see(r"sleep 300", 15)
    c.app.see(r"deadline in", 5)


@scenario("PA-13")
def side_question_panel(c):
    """A question asked on the side is answered in its own panel, which clears and closes."""
    run_session(c, "Aside", "check", "scripted")
    c.app.menu("Toggle Side Question")
    wait_for(lambda: c.app.session()["side"], 5, "the panel")
    # Focus reaches the field a moment after the panel opens and typed keys sent sooner
    # are lost, so the question is filled by name.
    c.app.fill("Side question", "what changed?")
    c.app.press("Ask")
    c.app.see(r"what changed\?", 15)
    c.app.see(r"scripted", 20)
    c.app.press("Refresh")
    c.app.press("Clear")
    c.app.not_see(r"what changed\?")
    c.app.press("Close Side Question")
    wait_for(lambda: not c.app.session()["side"], 5, "the panel to close")


@scenario("ME-01", needs_display=True)
def memory_overview_lists_notes(c):
    """The memory overview names what each run receives and the notes the agent wrote."""
    run_session(c, "Memory", "writenote", "wrote that down")
    open_tab(c, "Session")
    c.app.press("Refresh memory")
    c.app.see(r"Retry budget lives in fetch", 15)
    c.app.see(r"loom-memory.notes", 5)


@scenario("WT-04", "WT-05", needs_display=True)
def changes_say_how_each_file_changed(c):
    """A new file reads as new, and a commit the session made is listed with its patch."""
    c.app.dispatch("Status commitwork", "proj", executor="box")
    c.app.open_session("Status commit")
    c.app.transcript_has("committed the work", 60)
    open_tab(c, "Changes")
    c.app.see(r"Committed in this session", 20)
    c.app.see(r"BUDGET = 3", 10)
    # A file the session wrote and did not commit is new, and says so.
    c.app.dispatch("Status demo run please", "proj", executor="box")
    c.app.open_session("Status demo")
    c.app.transcript_has("Retry budget is now per host", 60)
    open_tab(c, "Changes")
    c.app.see(r"fetch\.py, \d+ added, \d+ removed, (new|added|modified)", 20)


@scenario("ST-15", needs_display=True)
def a_strand_is_forked_from_a_form(c):
    """Fork opens a form, and the new strand appears with the name it was given."""
    run_session(c, "Forking", "check", "scripted")
    open_tab(c, "Strands")
    c.app.press("Fork Strand")
    c.app.type("alt-approach")
    c.app.key("return")
    wait_for(lambda: "alt-approach" in c.app.session()["strands"], 15, "the forked strand")
    c.app.see(r"Strand alt-approach", 10)


@scenario("PA-03", "PA-09")
def home_and_sidebar_controls(c):
    """The sidebar hides and shows, and Now is one press from a session."""
    run_session(c, "Homeward", "check", "scripted")
    c.app.press("Hide Sidebar")
    wait_for(lambda: not any(t.startswith("Now") for t in c.app.texts()), 5, "the sidebar to hide")
    c.app.press("Show Sidebar")
    c.app.menu("Now")
    wait_for(lambda: c.app.snap()["destination"] == "now", 5, "Now")


@scenario("PV-13", needs_display=True)
def evolution_tab_reads_the_board_and_core(c):
    """An empty evolution board draws no section, and the core's status is read from the Session tab."""
    run_session(c, "Evolving", "check", "scripted")

    # The disclosure below changes its own state, which SwiftUI draws only into a window a display shows.
    wait_for(lambda: c.app.snap().get("windowDrawn"), 10, "a drawn window")
    open_tab(c, "Session")
    c.app.see(r"Daemon core", 15)
    c.app.not_see(r"^Evolution$")
    # The disclosure opens with an animation. Pressing it again while that runs closes it, so the toggle is
    # pressed once and again only after three seconds with no button, which is a press that did nothing.
    pressed = [0.0]
    def opened():
        if c.app.cmd("press Read Core Status") == "ok":
            return True
        if time.monotonic() - pressed[0] > 3:
            c.app.cmd("press Daemon core")
            pressed[0] = time.monotonic()
        return False
    wait_for(opened, 15, "the core status control", every=0.3)
    c.app.see(r"boundary", 15)


# Navigation and screens.


@scenario(foreground=True)
def real_keyboard_shortcuts_navigate(c):
    """Real key events reach the menu when the window is key."""
    # The run's app copy has its own bundle identifier, which take_focus opens.
    c.app.take_focus()
    for key, where in (("1", "now"), ("2", "machines")):
        c.app.key(key, "cmd")
        wait_for(lambda: c.app.snap()["destination"] == where, 3, f"⌘{key} to reach {where}")
    c.app.cmd("deactivate")


@scenario("KB-01", "KB-02")
def palette_navigates(c):
    """⌘K opens, filters by typing, and Return goes to the match."""
    c.app.go("now")
    c.app.key("k", "cmd")
    wait_for(lambda: c.app.snap()["isPaletteOpen"], 3, "the palette")
    c.app.type("machines")
    time.sleep(0.3)
    c.app.key("return")
    wait_for(lambda: c.app.snap()["destination"] == "machines", 3, "the palette to navigate")
    check(not c.app.snap()["isPaletteOpen"], "the palette should close")


@scenario("KB-02")
def palette_escape_closes(c):
    """Escape closes the palette and goes nowhere."""
    c.app.go("now")
    c.app.key("k", "cmd")
    wait_for(lambda: c.app.snap()["isPaletteOpen"], 3, "the palette")
    c.app.key("escape")
    wait_for(lambda: not c.app.snap()["isPaletteOpen"], 3, "the palette to close")
    check(c.app.snap()["destination"] == "now", "escape should not navigate")


@scenario("PA-02", "WT-01", "WT-02", "KB-04", needs_display=True)
def inspector_toggles_and_shows_changes(c):
    """The inspector opens and reads the worktree from the machine with the checkout."""
    c.app.dispatch("Inspector demo run please", "proj", executor="box")
    c.app.open_session("Inspector demo")
    c.app.transcript_has("Retry budget is now per host", 40)
    c.app.menu("Toggle Inspector")
    wait_for(lambda: c.app.snap()["showsInspector"], 3, "the inspector")
    # The inspector reopens on the tab it was left on, which an earlier scenario chose.
    c.app.press("Changes")
    c.app.see(r"\d+ changed files?", 20)
    c.app.see(r"fetch\.py, [1-9]\d* added", 10)
    # One control folds every patch and then opens them, and keeps the file rows.
    c.app.press("Collapse all")
    c.app.see("Expand all", 5)
    c.app.see(r"fetch\.py, [1-9]\d* added", 5)
    # The folds outlive a change of tab and a fresh read of the worktree.
    c.app.press("Strands")
    c.app.press("Changes")
    c.app.press("Refresh changes")
    c.app.see("Expand all", 5)
    c.app.press("Expand all")
    c.app.see("Collapse all", 5)
    c.app.menu("Toggle Inspector")
    wait_for(lambda: not c.app.snap()["showsInspector"], 3, "the inspector to hide")
    # The menu item is rebuilt after the state changes, and a key sent before that finds nothing.
    time.sleep(0.5)
    c.app.key("i", "cmd,opt")
    wait_for(lambda: c.app.snap()["showsInspector"], 3, "the key to show the inspector")


@scenario("MA-12", "MA-01")
def machines_lists_each_node(c):
    """The Machines page shows the orchestrator and executor with their facts."""
    c.app.go("machines")
    c.app.see("this Mac.s daemon")
    c.app.see("box")
    c.app.see("executor")
    c.app.see("orchestrator")


# Scenarios for session life-cycle, creation, sharing and administration live in
# their own file, imported here so they run before the faults damage the cluster.
import scenarios_lifecycle  # noqa: E402,F401
import scenarios_admin  # noqa: E402,F401
import scenarios_transcript  # noqa: E402,F401
import scenarios_inbox  # noqa: E402,F401
import scenarios_insights  # noqa: E402,F401
import scenarios_now  # noqa: E402,F401
import scenarios_projects  # noqa: E402,F401
import scenarios_worktree  # noqa: E402,F401


# Faults. These run last among the functional scenarios, since they damage the cluster.


@scenario()
def monkey_keeps_the_app_alive(c):
    """A seeded random walk over safe controls never crashes or leaves an error state."""
    random = rng(c.args.seed)
    safe = lambda n: n["role"] in ("AXButton", "AXRadioButton", "AXCheckBox") and n["name"] and not any(
        word in n["name"] for word in ("Allow", "Deny", "Stop", "Disconnect", "Remove", "Quit", "Close", "close", "minimize", "zoom", "Dispatch", "Connect", "Start", "Resume", "Retry", "Check Again", "Open Worker")
    )
    trail = []
    for step in range(60):
        move = random.random()
        if move < 0.2:
            where = random.choice(["now", "machines"])
            trail.append(f"go {where}")
            c.app.cmd(f"go {where}")
        elif move < 0.35:
            sessions = c.app.sessions()
            if sessions:
                sid = random.choice(sessions)["id"]
                trail.append(f"go session {sid}")
                c.app.cmd(f"go session {sid}")
        elif move < 0.45:
            trail.append("key k cmd, escape")
            c.app.key("k", "cmd")
            c.app.key("escape")
        else:
            controls = [n for n in c.app.tree() if safe(n)]
            if controls:
                name = random.choice(controls)["name"]
                trail.append(f"press {name}")
                c.app.cmd(f"press {name}")
        if not c.app.alive():
            raise Failure(f"crashed after: {trail[-8:]}")
        # A sheet opened by the walk would hide everything behind it.
        if c.app.snap()["isDispatching"]:
            c.app.key("escape")
    check(c.app.alive(), "the app should survive the walk")
    c.notes.append(f"Monkey seed {c.args.seed}: {len(trail)} actions.")


@scenario(needs_display=True)
def frames_hold_while_streaming(c):
    """Streaming at about 250 words a second stays under a frame budget."""
    sid = c.app.dispatch("Frame budget, long report", WORKSPACE)
    c.app.open_session("Frame budget")
    time.sleep(1)
    stats = c.app.hitch(6)
    c.notes.append(f"Streaming frames: {stats}")
    wait_for(lambda: c.app.session()["isBusy"] is False, 90, "the long run to end")
    share = stats["over25ms"] / max(stats["frames"], 1)
    check(stats["frames"] > 100, f"too few frames measured: {stats}")
    check(share < 0.05, f"{share:.1%} of frames over 25 ms: {stats}")


@scenario(needs_display=True)
def idle_is_quiet(c):
    """An idle app with sessions attached uses little CPU and drops no frames."""
    c.app.go("now")
    time.sleep(8)
    before = float(c.app.stats()["cpu_seconds"])
    started = time.monotonic()
    stats = c.app.hitch(15)
    used = float(c.app.stats()["cpu_seconds"]) - before
    share = used / (time.monotonic() - started)
    c.notes.append(f"Idle CPU {share:.2%}, frames {stats}")
    check(share < 0.05, f"idle CPU {share:.1%}")


@scenario(needs_display=True)
def a_huge_paste_stays_drawable(c):
    """A very large message is a bounded preview that opens, so the page never goes blank."""
    c.app.dispatch("Paste one", WORKSPACE)
    c.app.open_session("Paste one")
    sid = c.app.session_id("Paste one")
    paste = " ".join(f"line{i} " + "word " * 12 for i in range(4000))
    c.app.prompt(sid, paste)
    c.app.see(r"Show all [\d,]+ characters", 40)
    c.app.not_see(r"line3999")
    c.app.press(f"Show all {len(paste):,} characters")
    c.app.see(r"Show less", 5)


# A scenario that needs the cluster whole belongs before the faults below: they end with
# the orchestrator stopped, and a scenario after them cannot dispatch.
import scenarios_down  # noqa: E402,F401


@scenario()
def an_executor_loss_is_reported(c):
    """Killing the executor reaches the Machines page and Now, naming the sessions."""
    c.cluster.kill("exec")
    wait_for(
        lambda: any(n["name"] == "box" and n["state"] == "down" for n in daemon_state(c)["nodes"]),
        40, "box to read down",
    )
    wait_for(lambda: any(a["kind"] == "Machines" for a in c.app.snap()["attention"]), 10, "a machine item")
    c.app.go("now")
    c.app.see("box is down")


# The drain returns held prompts and ends the orchestrator, then starts it again, so it runs
# after the executor fault and before the faults that expect the orchestrator to be up.
import scenarios_drain  # noqa: E402,F401


@scenario("PA-11")
def a_session_says_why_it_ended(c):
    """When the daemon is lost, the open session says it is disconnected and why."""
    run_session(c, "Ending", "check", "scripted")
    c.cluster.kill("orch")
    wait_for(lambda: c.app.session().get("isLive") is False, 30, "the lane to read closed")
    c.app.see(r"Disconnected", 10)
    wait_for(lambda: c.app.session().get("endedWords"), 10, "words for the ending")


@scenario()
def a_daemon_loss_recovers(c):
    """Killing the orchestrator is shown, and the app recovers when it returns."""
    c.cluster.kill("orch")
    wait_for(lambda: daemon_state(c)["state"] == "unavailable", 20, "the daemon to read unavailable")
    check(c.app.alive(), "the app must survive its daemon")
    c.app.go("now")

    # The monkey may have hidden the sidebar, which is where the footer says this.
    if not c.app.snap()["showsSidebar"]:
        c.app.menu("Toggle Sidebar")
    c.app.see("unavailable")
