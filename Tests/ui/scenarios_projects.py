"""Scenarios for project mode: a project's page, the tickets that wait on a person in Now, and a ticket's pane with its controls.

The cluster's orchestrator holds a repository, `project-ws`, with one commit, and a
`[project]` check that always fails (scripts/dev-cluster.sh). The scripted model plays the
router, which accepts the first message it is offered, and the worker, which asks a question
and stops, or, when the post says "commit then wait", commits a file and reports waiting, so
the check rejects the head and the ticket reads `person/check`.

A project is made, and work posted, through the driver's `projectraw`, since creating one in
the app is its own change. Everything else goes through what a person uses: the pane's
controls are pressed by name, and the daemon's own answers are read back from the app's
`projects` snapshot, which is encoded by the same rule the view draws from.
"""
import json
import os
import time
from pathlib import Path

from loomui import BASE, wait_for
from scenarios import WORKSPACE, check, scenario

TICKET_WAIT = 90


def shoot(c, name):
    """Saves a capture when LOOM_UITEST_SHOTS names a directory. A run that does not asks nothing of the screen."""
    where = os.environ.get("LOOM_UITEST_SHOTS")
    if where:
        Path(where).mkdir(parents=True, exist_ok=True)
        c.app.shot(Path(where) / f"{name}.png")


def raw(c, command, body):
    reply = c.app.cmd(f"projectraw {command} {json.dumps(body)}", timeout=30)
    check(not reply.startswith("error"), f"{command} was refused: {reply}")
    return json.loads(reply)


def project(c):
    """The cluster's project, made once and found again after."""
    made = raw(c, "projects.create", {"workspace": str(BASE / "project-ws"), "name": "project-ws"})
    return made["project"]


def tickets(c, project_id):
    for each in c.app.snap()["projects"]["projects"]:
        if each["id"] == project_id:
            return each["tickets"]
    return []


def wait_ticket(c, project_id, stage, title="Fix the retry loop"):
    return wait_for(
        lambda: next((t for t in tickets(c, project_id) if t["stage"] == stage and t["title"] == title), None),
        TICKET_WAIT, f"a ticket at {stage}",
    )


def open_ticket_thread(c, project_id, ticket):
    """Opens a ticket's thread in the inbox as a click on its row does."""
    row = f"ticket/{project_id}/{ticket['id']}"
    wait_for(lambda: any(r["id"] == row for g in c.app.snap()["inbox"]["groups"] for r in g["rows"]), 30, f"the row {row}")
    c.app.go("now")
    c.app.cmd("inboxpick " + row)
    c.app.see(r"The worker asks|The check|Why it waits", 15)


def fits_the_window(c, *names):
    """Checks that the page is no larger than the window and that each element named is inside it.

    A press by label works on a control no screen shows, so nothing else here notices a page
    drawn past the window's edges.
    """
    def fits():
        window = c.app.snap()["windowFrame"]
        split = next((n["frame"] for n in c.app.tree() if n["role"] == "AXSplitGroup"), None)
        return split is not None and split[2] <= window[2] and split[3] <= window[3] and all(c.app.fully_on_screen(name) for name in names)

    wait_for(fits, 5, f"the page to fit the window with {', '.join(names)} inside it")


def control(c, name):
    """Presses one of a thread's controls, which its card holds while it waits on a person and the header's button always does."""
    if not c.app.enabled(name):
        c.app.press("Thread Actions")
        wait_for(lambda: c.app.enabled(name), 5, f"{name} among the thread's actions")
    c.app.press(name)


@scenario("PJ-01")
def the_projects_entry_is_in_the_sidebar_before_any_project_exists(c):
    """A person with no project finds Projects in the sidebar, and New Project beside it."""
    from loomui import Unproven

    if c.app.snap()["projects"]["projects"]:
        raise Unproven("a project already exists, so the empty sidebar cannot be seen")

    # The sidebar's rows and headings are not in the tree the driver reads, so this asks the app
    # whether it draws the section, and the capture is the evidence for the button and the words.
    # The poll asks `projects.list` every few ticks, so it waits.
    c.app.go("now")
    wait_for(lambda: c.app.snap()["projects"]["offered"], 20, "the sidebar to offer New Project")
    shoot(c, "sidebar-no-project")


@scenario("PJ-01", "PJ-02", "PJ-03", "PJ-04", "PJ-05")
def a_project_is_made_work_is_posted_and_its_ticket_is_acted_on(c):
    """A project's ticket reaches the inbox, is answered, fails its check, and is closed."""
    pid = project(c)
    wait_for(lambda: any(p["id"] == pid for p in c.app.snap()["projects"]["projects"]), 30, "the project in the list")

    # The router accepts the first message, and the worker asks its question.
    raw(c, "projects.post", {"project": pid, "request_id": "post-question", "text": "fix the retry loop"})
    asked = wait_ticket(c, pid, "person/answer")
    check("Answer" in asked["actions"], f"the daemon lists answer: {asked}")

    # The project's page lists the ticket by whose move it is, with the question under its title.
    # The router and the folder are under Context.
    c.app.cmd(f"projectpick {pid}")
    c.app.see("^Waiting on you, [1-9]", 15)
    c.app.see("Fix the retry loop, Which database should")
    shoot(c, "projects-page-work")
    c.app.cmd("projectpane Context")
    c.app.see("Router running|Router saved", 15)
    c.app.see("Folder")
    shoot(c, "projects-page-context")
    c.app.cmd("projectpane threads")
    shown = c.app.snap()["projects"]
    entry = next(p for p in shown["projects"] if p["id"] == pid)
    check("person/answer" in entry["countWords"], f"the counts read in the daemon's words: {entry['countWords']}")
    check(entry["router"], "the project names its router session")
    work = {section["title"]: [row["id"] for row in section["rows"]] for section in entry["work"]}
    check(f"ticket/{asked['id']}" in work.get("Waiting on you", []), f"a ticket that asks is under Waiting on you: {work}")

    # The project's count and the sidebar's heading count the same thing.
    card = next(each for each in shown["cards"] if each["id"] == pid)
    check(card["needing"] >= 1, f"the card says that something waits: {card}")
    heading = next(s for s in c.app.snap()["sidebar"]["Project"] if s["project"] == pid)
    waiting = next((section["count"] for section in entry["work"] if section["title"] == "Waiting on you"), 0)
    check(waiting == card["needing"], f"the page and the card agree: {waiting}, {card['needing']}")
    check(heading["needing"] == card["needing"], f"the heading and the card agree: {heading['needing']}, {card['needing']}")

    # The router and the worker are reached from the project, so the conversation list and the
    # inbox's session threads leave them out while neither waits on the owner.
    snap = c.app.snap()
    listed = {row["id"] for grouping in ("status", "project", "machine") for section in snap["sidebar"].get(grouping, [])
              for row in section["rows"]}
    inbox_ids = {row["id"] for group in snap["inbox"]["groups"] for row in group["rows"]}
    for session in {entry["router"], asked["session"]} - {""}:
        check(session not in listed, f"the sidebar lists the project session {session}")
        check(f"session/{session}" not in inbox_ids, f"the inbox lists the project session {session}")

    # A ticket that waits on an answer is a thread under Needs you, with no session of its own.
    open_ticket_thread(c, pid, asked)
    groups = c.app.snap()["inbox"]["groups"]
    needs = next(g for g in groups if g["title"] == "Needs you")
    mine = [r for r in needs["rows"] if r["id"] == f"ticket/{pid}/{asked['id']}"]
    check(mine and mine[0]["kind"] == "Ticket", f"the ticket is a Needs you row: {needs}")
    check("person/answer" in mine[0]["head"], "the row keeps the daemon's stage word")
    c.app.see("Which database should the retry log use")
    c.app.see("Untrusted text from the worker")
    shoot(c, "inbox-ticket-question")

    # The answer button waits for words, then sends them with the question's number.
    check(not c.app.enabled("Answer"), "an empty answer cannot be sent")
    c.app.cmd(f"ticketdraft {pid} {asked['id']} sqlite")
    wait_for(lambda: c.app.enabled("Answer"), 5, "the Answer button to arm")
    c.app.press("Answer")

    # The daemon takes it, and the worker's next report is a new question or none, so
    # the question the ticket held is not the one it holds now. The row may leave the
    # inbox in between, which ends the pane's own notice with it.
    wait_for(
        lambda: next((t for t in tickets(c, pid) if t["id"] == asked["id"] and t["question"] != asked["question"]), None),
        TICKET_WAIT, "the answered question to be replaced",
    )

    # A second post commits a file and waits. The check fails, and the ticket needs a person.
    raw(c, "projects.post", {"project": pid, "request_id": "post-commit", "text": "commit then wait: add a retry log"})
    failed = wait_for(
        lambda: next((t for t in tickets(c, pid) if t["stage"] == "person/check"), None), TICKET_WAIT, "a ticket at person/check",
    )
    check("Check Again" in failed["actions"] and "Close Ticket" in failed["actions"], f"the check's actions come from the daemon: {failed}")
    check("Publish" not in failed["actions"], "the daemon does not list publish, since the project's publish setting is off by default")

    # The failed check is a ticket to read: under To review, with the output and its cause.
    row = f"ticket/{pid}/{failed['id']}"
    wait_for(lambda: any(r["id"] == row for g in c.app.snap()["inbox"]["groups"] if g["title"] == "To review" for r in g["rows"]), 30, "a To review row")
    c.app.go("now")
    c.app.cmd("inboxpick " + row)
    c.app.see("The check")
    c.app.see(r"Failed, cause: test")
    c.app.see(r"2 tests failed")
    c.app.see("Output, as the check printed it")
    check(not c.app.enabled("Publish"), "no Publish control is drawn for a ticket whose actions do not list it")
    shoot(c, "inbox-ticket-failed-check")

    # On the project's page the ticket is a thread beside the conversation, and the failed check
    # is a card over its reply box. Check Again is sent at once. Close asks once on a button that
    # names it.
    c.app.cmd(f"projectpick {pid} {failed['id']}")
    c.app.see(r"The check failed \(test\)")
    c.app.press("Show the Check")
    c.app.see(r"2 tests failed")
    c.app.see("Post Request|What should the project do", 5)
    shoot(c, "projects-ticket-check")
    c.app.press("Check Again")
    c.app.see("Check started")
    control(c, "Close Ticket")
    c.app.see("Accepts the work and ends the ticket")
    c.app.press("Confirm Close Ticket")
    wait_for(lambda: any(t["id"] == failed["id"] and t["stage"].startswith("ended/") for t in tickets(c, pid)), 30, "the ticket to end")
    check(not any(r["id"] == row for g in c.app.snap()["inbox"]["groups"] for r in g["rows"]), "an ended ticket leaves the inbox")

    # Stop ends the first ticket too, so a later scenario starts with nothing waiting.
    c.app.cmd(f"projectpick {pid} {asked['id']}")
    control(c, "Stop")
    c.app.press("Confirm Stop")
    wait_for(lambda: any(t["id"] == asked["id"] and t["stage"].startswith("ended/") for t in tickets(c, pid)), 30, "the first ticket to end")


def settings_value(c, pid, key):
    body = raw(c, "projects.settings", {"project": pid})
    return next(s["value"] for s in body["settings"] if s["key"] == key)


@scenario("PJ-07", "PJ-08", "PJ-09")
def a_project_is_created_set_up_and_given_work(c):
    """The new-project sheet makes a project, saves its check, and the composer's request becomes a ticket."""
    import subprocess
    from loomui import Unproven

    # The settings and the proposal the sheet's second step shows were added to the
    # daemon after the pinned harness build. Such a daemon makes the project and
    # then cannot give the settings, so the sheet closes at step one, which is the
    # sheet's designed answer and not what this scenario proves.
    for command in ("projects.settings", "projects.propose"):
        if "unsupported control command" in c.app.cmd(f'projectraw {command} {{"project":"none"}}'):
            raise Unproven(f"the daemon does not serve {command}, which the sheet's second step reads")

    repo = BASE / "create-ws"
    if not repo.exists():
        repo.mkdir(parents=True)
        (repo / "Makefile").write_text("unit:\n\ttrue\n\ntest:\n\ttrue\n")
        git = ["git", "-C", str(repo), "-c", "user.name=loom", "-c", "user.email=loom@example.com"]
        subprocess.run(["git", "-C", str(repo), "init", "-q", "-b", "main"], check=True)
        subprocess.run(git + ["add", "Makefile"], check=True)
        subprocess.run(git + ["commit", "-q", "-m", "seed"], check=True)

    # The palette offers the destination and the new-project sheet.
    c.app.cmd("palette open")
    c.app.see("Make a project for a folder")
    c.app.cmd("palette close")

    # Step one chooses the folder. A folder that does not exist is refused in words.
    c.app.go("now")
    # From the menu, since a long sidebar scrolls its Projects heading out of the tree.
    c.app.menu("New Project\u2026")
    c.app.cmd("projectfield new/folder /no/such/folder")
    c.app.see("That folder doesn't exist")
    check(not c.app.enabled("Create Project"), "a missing folder cannot be made a project")
    c.app.cmd(f"projectfield new/folder {repo}")
    wait_for(lambda: c.app.enabled("Create Project"), 5, "Create Project to arm")
    c.app.press("Create Project")

    # Step two shows what the daemon suggests, which ran nothing, and saves what was edited.
    c.app.see("Nothing has run")
    c.app.see(r"Check: .*Makefile|suggests no check")
    shoot(c, "new-project-settings")
    c.app.cmd("projectfield new/check make unit")
    c.app.press("Save Check and Setup")
    pid = next(p["id"] for p in c.app.snap()["projects"]["projects"] if p["name"] == "create-ws")
    wait_for(lambda: settings_value(c, pid, "check") == ["make unit"], 15, "the check to be saved")
    wait_for(lambda: not c.app.snap()["projects"]["creating"], 15, "the sheet to close")
    check(settings_value(c, pid, "check") == ["make unit"], "the daemon holds the saved check")

    # The page's Context reads the settings back with where each value comes from.
    c.app.cmd(f"projectpick {pid}")
    c.app.cmd("projectpane Context")
    c.app.press("Show Settings")
    c.app.see("set for this project")
    check(not c.app.enabled("Post Request"), "an empty request cannot be posted")
    shoot(c, "project-page-settings")
    c.app.cmd("projectpane threads")

    # The composer posts a request, which the router turns into a ticket.
    c.app.cmd(f"projectfield post/{pid} fix the retry loop")
    wait_for(lambda: c.app.enabled("Post Request"), 5, "Post Request to arm")
    c.app.press("Post Request")
    c.app.see("Posted. The router reads it next")
    asked = wait_ticket(c, pid, "person/answer")

    # Closing from the inbox moves the ticket out of it, and the pane that replaces the
    # row still says what was done and where the ticket is now.
    open_ticket_thread(c, pid, asked)
    c.app.press("Close Ticket")
    c.app.press("Confirm Close Ticket")
    wait_for(lambda: any(t["id"] == asked["id"] and t["stage"].startswith("ended/") for t in tickets(c, pid)), 30, "the ticket to end")
    c.app.see(r"Closed . the ticket is now ended/closed")
    shoot(c, "inbox-resolved-ticket-result")
    check(
        c.app.snap()["projects"]["results"].get(f"{pid}/{asked['id']}", "").startswith("Closed"),
        "the result is kept for the ticket",
    )


@scenario("PJ-10")
def a_tickets_changes_are_drawn_as_a_diff(c):
    """A worker's uncommitted edit and its committed file are both drawn as the ticket's diff."""
    pid = project(c)
    known = {t["id"] for t in tickets(c, pid)}

    def fresh(stage):
        return wait_for(
            lambda: next((t for t in tickets(c, pid) if t["id"] not in known and t["stage"] == stage), None),
            TICKET_WAIT, f"a new ticket at {stage}",
        )

    # An edit left uncommitted in the worker's clone is a worktree diff against its head.
    raw(c, "projects.post", {"project": pid, "request_id": "post-edit", "text": "edit then wait: raise the retry count"})
    edited = fresh("person/answer")
    known.add(edited["id"])
    c.app.cmd(f"projectpick {pid} {edited['id']}")
    c.app.see("Changes, 1 file", 30)
    c.app.press("Changes, 1 file")
    wait_for(lambda: c.app.snap()["projects"]["middle"].startswith("changes"), 5, "the changes over the page")
    check(edited["id"] in c.app.snap()["projects"]["beside"], "the thread stays beside its changes")
    c.app.see("review-file/a.gleam|a.gleam", 30)
    c.app.see("Untrusted text from the worker. The daemon reports")
    shoot(c, "projects-ticket-diff")

    # A file the worker committed is in the daemon's read too.
    raw(c, "projects.post", {"project": pid, "request_id": "post-commit-2", "text": "commit then wait: add a retry log"})
    committed = fresh("person/check")
    c.app.cmd(f"projectpick {pid} {committed['id']}")
    check(c.app.snap()["projects"]["middle"] == "conversation", "another thread's changes do not stay over the page")
    c.app.see("Changes, 1 file", 30)
    c.app.press("Changes, 1 file")
    c.app.see("review-file/retry.log|retry.log", 30)
    c.app.press("Back to Conversation")

    for ticket in (edited, committed):
        c.app.cmd(f"projectpick {pid} {ticket['id']}")
        control(c, "Stop")
        c.app.press("Confirm Stop")
        wait_for(lambda: any(t["id"] == ticket["id"] and t["stage"].startswith("ended/") for t in tickets(c, pid)), 30, "the ticket to end")


@scenario("PJ-11", "PJ-13")
def a_project_opens_from_the_palette_on_a_page_with_work_beside_it(c):
    """A project opens by name, on a page that has a composer with the work beside it."""
    pid = project(c)
    wait_for(lambda: any(each["id"] == pid for each in c.app.snap()["projects"]["cards"]), 30, "the project's card")
    c.app.go("now")
    c.app.cmd("palette open")
    wait_for(lambda: c.app.snap()["isPaletteOpen"], 3, "the palette")
    c.app.type("project-ws")
    time.sleep(0.3)
    c.app.key("return")
    wait_for(lambda: c.app.snap()["destination"] == "projects", 5, "the project's page")
    check(c.app.snap()["projects"]["selection"] == f"project/{pid}", c.app.snap()["projects"]["selection"])
    check(not c.app.enabled("Post Request"), "an empty request cannot be posted")
    shoot(c, "project-page")

    # The key for the Inspector folds the project's pane and leaves a session's alone.
    before = c.app.snap()["showsInspector"]
    c.app.menu("Toggle Inspector")
    wait_for(lambda: not c.app.snap()["projects"]["pane"], 5, "the project's pane to close")
    check(c.app.snap()["showsInspector"] == before, "a session's inspector is a separate choice")
    c.app.menu("Toggle Inspector")


@scenario("PJ-12", "HM-01")
def a_session_started_on_a_projects_page_is_listed_in_the_project(c):
    """The composer's second mode starts a session in the project's folder, which the project then lists."""
    pid = project(c)
    wait_for(lambda: any(p["id"] == pid for p in c.app.snap()["projects"]["projects"]), 30, "the project in the list")
    c.app.cmd(f"projectpick {pid}")
    c.app.cmd("projectmode session")
    c.app.see("Send to")
    check(not c.app.enabled("Start Session"), "a session needs a message")
    c.app.cmd(f"projectform {pid} Project page session demo")
    wait_for(lambda: c.app.enabled("Start Session"), 5, "Start Session to arm")
    c.app.press("Start Session")

    # The session opens, and it is under its project in the sidebar and in the project's work.
    sid = c.app.session_id("Project page session demo")
    wait_for(lambda: c.app.snap()["destination"] == f"session:{sid}", 30, "the session to open")
    heading = next(s for s in c.app.snap()["sidebar"]["Project"] if s["project"] == pid)
    check(sid in [row["id"] for row in heading["rows"]], f"the sidebar lists it under its project: {heading}")
    entry = next(p for p in c.app.snap()["projects"]["projects"] if p["id"] == pid)
    check(any(row["id"] == f"session/{sid}" for s in entry["work"] for row in s["rows"]), f"the project's work lists it: {entry['work']}")


def keeps_members(c, pid):
    """Skips on a daemon from before loom's protocol-change/138, which serves none of this."""
    from loomui import Unproven

    entry = wait_for(lambda: next((p for p in c.app.snap()["projects"]["projects"] if p["id"] == pid), None), 30, "the project in the list")
    if not entry["keepsMembers"]:
        raise Unproven("the daemon does not serve projects.get and the commands beside it")


@scenario("PJ-14")
def a_projects_words_are_edited_and_it_is_archived_and_restored(c):
    """A project is renamed and given instructions, leaves the list when archived, and opens when restored."""
    made = raw(c, "projects.create", {"workspace": str(BASE / "project-ws"), "name": "project-ws"})
    pid = made["project"]
    raw(c, "projects.restore", {"project": pid}) if made.get("state") == "archived" else None
    keeps_members(c, pid)
    held = raw(c, "projects.get", {"project": pid})

    # The page's Context leads to the editor, which holds what the daemon holds.
    c.app.cmd(f"projectpick {pid}")
    c.app.cmd("projectpane Context")
    c.app.press("Edit Details\u2026")
    c.app.see("Every session of the project that starts from now on")
    check(not c.app.enabled("Save Details"), "nothing was changed, so nothing can be saved")
    c.app.cmd(f"projectdetails {pid} name Retry work")
    c.app.cmd(f"projectdetails {pid} instructions Prefer small commits.")
    wait_for(lambda: c.app.enabled("Save Details"), 5, "Save Details to arm")

    # A daemon whose router takes a note has a field for it, which says where the note goes.
    keeps_note = "decision_service" in held
    if keeps_note:
        c.app.see("Says which messages belong in this project")
        c.app.cmd(f"projectdetails {pid} routing_note Retries and sweeps.")
    else:
        c.app.not_see("Says which messages belong in this project")
    shoot(c, "project-details")

    # Someone else writes the same field first. The form says so and writes nothing over it.
    raw(c, "projects.update", {"project": pid, "revision": held["revision"], "instructions": "Prefer large commits."})
    c.app.press("Save Details")
    c.app.see("The instructions changed elsewhere", 15)
    check(raw(c, "projects.get", {"project": pid})["instructions"] == "Prefer large commits.", "nothing was replaced yet")
    shoot(c, "project-details-clash")
    c.app.press("Save Details")
    c.app.see("^Saved", 15)
    now = raw(c, "projects.get", {"project": pid})
    check((now["name"], now["instructions"]) == ("Retry work", "Prefer small commits."), f"the daemon holds both: {now}")
    check(not keeps_note or now["routing_note"] == "Retries and sweeps.", f"the daemon holds the note: {now}")
    c.app.press("Done")
    wait_for(lambda: any(s["title"] == "Retry work" for s in c.app.snap()["sidebar"]["Project"]), 15, "the new name in the sidebar")
    c.app.see("Prefer small commits")

    # Archiving asks once, and the project moves from one list to the other.
    c.app.press("Archive Project\u2026")
    c.app.press("Archive Project")
    wait_for(lambda: all(p["id"] != pid for p in c.app.snap()["projects"]["projects"]), 30, "the project to leave the list")
    c.app.menu("Archived Projects\u2026")
    wait_for(lambda: pid in c.app.snap()["projects"]["archived"], 15, "the project among the archived ones")
    shoot(c, "projects-archived")
    c.app.press("Restore Retry work")
    wait_for(lambda: c.app.snap()["projects"]["selection"] == f"project/{pid}", 30, "the restored project's page")
    check(c.app.snap()["projects"]["sheet"] == "", "the sheet gives way to the project")

    back = {"project": pid, "revision": now["revision"], "name": "project-ws", "instructions": ""}
    raw(c, "projects.update", back | ({"routing_note": ""} if keeps_note else {}))


@scenario("PJ-14")
def a_session_is_put_in_a_project_and_taken_out(c):
    """A session from another folder joins a project from its menu, is listed there, and leaves again."""
    pid = project(c)
    keeps_members(c, pid)
    sid = c.app.dispatch("Session for a project demo", WORKSPACE)

    def heading():
        return next(s for s in c.app.snap()["sidebar"]["Project"] if s["project"] == pid)

    check(sid not in [row["id"] for row in heading()["rows"]], "it starts outside the project")
    c.app.cmd(f"sessionproject {sid} {pid}")
    wait_for(lambda: sid in [row["id"] for row in heading()["rows"]], 20, "the session under its project")
    c.app.cmd(f"sessionproject {sid}")
    wait_for(lambda: sid not in [row["id"] for row in heading()["rows"]], 20, "the session to leave the project")
    check(c.app.snap()["projects"]["problem"] == "", "neither move was refused")


def talk(c, pid):
    return next(p["talk"] for p in c.app.snap()["projects"]["projects"] if p["id"] == pid)


@scenario("PJ-16")
def the_router_answers_on_the_projects_page_and_an_answered_request_becomes_work(c):
    """A question is answered in the conversation, and asked for as work it becomes a ticket there."""
    pid = project(c)
    wait_for(lambda: any(each["id"] == pid for each in c.app.snap()["projects"]["cards"]), 30, "the project's card")
    c.app.cmd(f"projectpick {pid}")
    reading = wait_for(lambda: (r := talk(c, pid)["reading"]) and not r.startswith("unread") and r, 15, "the conversation")
    served = c.app.cmd(f"projectraw projects.conversation {json.dumps({'project': pid})}", timeout=30)
    if "unsupported control command" in served:
        check(reading == "unserved", f"an older daemon keeps no conversation, so the transcript stands in: {reading}")
        return
    check(reading != "unserved", "the daemon serves the conversation, so the page draws it")

    sent = raw(c, "projects.post", {"project": pid, "request_id": "post-answer", "text": "answer me: what is left?"})["trigger"]

    def post():
        return next((e for e in talk(c, pid)["entries"] if e["kind"] == "post" and e["trigger"] == sent), None)

    wait_for(lambda: (post() or {}).get("outcome") == "answered", TICKET_WAIT, "the router's answer")
    said = [e["text"] for e in talk(c, pid)["entries"] if e["kind"] == "answer" and e["trigger"] == sent]
    check(len(said) == 1, f"one answer to the request: {said}")
    c.app.see("tickets are open", 10)
    c.app.see("link not followed")
    shoot(c, "project-talk-answered")

    c.app.press("Make This Work")
    made = wait_for(lambda: (post() or {}).get("ticket"), TICKET_WAIT, "the request to become a ticket")
    wait_for(
        lambda: any(e["kind"] == "ticket" and e["ticket"] == made for e in talk(c, pid)["entries"]),
        TICKET_WAIT, "the ticket to need a person in the conversation",
    )
    c.app.see("needed you", 10)
    shoot(c, "project-talk-work")


@scenario("PJ-17", "PJ-18")
def a_thread_is_read_and_answered_beside_the_conversation(c):
    """A thread opens beside the conversation, takes the page and gives it back, and its documents are read as pages."""
    pid = project(c)
    known = {t["id"] for t in tickets(c, pid)}
    raw(c, "projects.post", {"project": pid, "request_id": "post-document", "text": "document then wait: plan the retries"})
    made = wait_for(
        lambda: next((t for t in tickets(c, pid) if t["id"] not in known and t["stage"] == "person/answer"), None),
        TICKET_WAIT, "a ticket that asks",
    )

    def window():
        shown = c.app.snap()["projects"]
        return shown["middle"], shown["beside"]

    # What the worker asks is over the project's composer before its thread is opened.
    c.app.cmd(f"projectpick {pid}")
    c.app.cmd("projectpane threads")
    c.app.see("The worker asks", 15)
    fits_the_window(c, "View Thread", "Request text", "Threads", "Context")
    shoot(c, "project-dock")

    # A click on the row opens the thread in the pane, and the conversation stays.
    c.app.press("Fix the retry loop, Which database should the retry log use?")
    wait_for(lambda: made["id"] in window()[1], 5, "the thread beside the conversation")
    check(window()[0] == "conversation", f"the conversation stays: {window()}")
    c.app.see("Answer in your own words|Answer text")
    c.app.see("Changes, ", 30)

    # What is pressed by label has also to be where a person can see it, at the usual size and a small one.
    for width, height, suffix in ((880, 700, "-880"), (1400, 900, "")):
        c.app.resize(width, height)
        fits_the_window(c, "Answer text", "Answer", "Back to Threads", "Expand Thread", "Request text")
        shoot(c, f"project-thread{suffix}")
        c.app.press("Expand Thread")
        check(window() == (f'thread("{made["id"]}")', "threads"), f"the thread has the page, beside the list: {window()}")
        fits_the_window(c, "Answer text", "Answer", "Threads", "Context")
        shoot(c, f"project-thread-wide{suffix}")
        c.app.press("Collapse Thread")

    # The same page in the other appearance.
    for look in ("dark", "light"):
        c.app.appearance(look)
        fits_the_window(c, "Answer text", "Answer")
        shoot(c, f"project-thread-{look}")
    c.app.appearance("light")
    c.app.resize(1280, 820)

    c.app.see("Document retry-plan.md", 30)

    # A document it wrote is a page to read, with the thread beside it and the next one a press away.
    c.app.press("Document retry-plan.md")
    c.app.see("Stop after five tries")
    c.app.see("^[12] of 2$")
    check(made["id"] in viewer(c)["chat"], f"the thread is beside its document: {viewer(c)}")
    shoot(c, "project-document")
    c.app.press("Previous Document" if c.app.enabled("Previous Document") else "Next Document")
    c.app.see("The fetch loop has no jitter")
    c.app.press("Close Viewer")
    check(viewer(c)["item"] == "" and window()[0] == "conversation" and made["id"] in window()[1], f"the page is as it was: {window()}")
    c.app.press("Document retry-plan.md")
    c.app.see("Stop after five tries")
    escape_closes(c, "a thread's own document")

    # The answer goes to the worker's question, and Back returns to the list.
    c.app.cmd(f"ticketdraft {pid} {made['id']} sqlite")
    wait_for(lambda: c.app.enabled("Answer"), 5, "the Answer button to arm")
    c.app.press("Answer")
    wait_for(
        lambda: next((t for t in tickets(c, pid) if t["id"] == made["id"] and t["question"] != made["question"]), None),
        TICKET_WAIT, "the answered question to be replaced",
    )
    c.app.press("Back to Threads")
    check(window() == ("conversation", "threads"), f"the list is back: {window()}")
    c.app.cmd("projectpane search nothing-like-it")
    c.app.see("No thread matches")
    c.app.cmd("projectpane search")

    c.app.cmd(f"projectpick {pid} {made['id']}")
    control(c, "Stop")
    c.app.press("Confirm Stop")
    wait_for(lambda: any(t["id"] == made["id"] and t["stage"].startswith("ended/") for t in tickets(c, pid)), 30, "the ticket to end")
    c.app.see("This thread was stopped")
    shoot(c, "project-thread-ended")


@scenario("PJ-19")
def the_routers_question_is_answered_from_its_card(c):
    """A question of the router's has a card with its answers. Skip puts it away, and a press on an answer sends it."""
    from loomui import Unproven

    pid = project(c)
    c.app.cmd(f"projectpick {pid}")
    raw(c, "projects.post", {"project": pid, "request_id": "post-ask", "text": "ask me: where should the retry log live?"})

    def said(kind):
        return [e for e in talk(c, pid)["entries"] if e["kind"] == kind]

    wait_for(lambda: any("One thing is yours" in e["text"] for e in said("answer")), TICKET_WAIT, "the router's answer")
    asked = next((e for e in said("message") if e["options"]), None)
    if asked is None:
        raise Unproven("the daemon's router has no say tool, which loom's protocol-change/146 added")
    check(asked["want"] == "answer", f"the question stands: {asked}")
    c.app.see("Answer A: SQLite, in the project's folder", 10)
    shoot(c, "project-question")

    c.app.press("Skip")
    c.app.see("Show Suggested Answers")
    c.app.press("Show Suggested Answers")
    c.app.press("Answer B: The Postgres you already run")
    wait_for(lambda: any(e["text"] == "The Postgres you already run" for e in said("post")), 30, "the answer as the person's own message")
    wait_for(lambda: all(e["want"] != "answer" for e in said("message")), 30, "the question to be over")
    c.app.not_see("Answer B:")
    shoot(c, "project-question-answered")


def shelf(c, pid):
    return next(p["files"] for p in c.app.snap()["projects"]["projects"] if p["id"] == pid)


def viewer(c):
    return c.app.snap()["projects"]["viewer"]


def escape_closes(c, what):
    """Presses Escape, which closes what is read over the window."""
    c.app.key("escape")
    wait_for(lambda: viewer(c)["item"] == "", 5, f"Escape to close {what}")


def png(width, height):
    """A picture of one colour with a darker band, so that a capture shows which way up it is."""
    import struct
    import zlib

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(b"\0" + (b"\x2f\x5f\xae" if y < height // 4 else b"\x8d\xb4\xf2") * width for y in range(height))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


@scenario("PJ-24")
def a_picture_is_read_over_the_window_with_the_chat_beside_it(c):
    """A shared picture opens over the window beside the project's conversation, zooms, and gives the page back."""
    from loomui import Unproven

    pid = project(c)
    c.app.cmd(f"projectpick {pid}")
    c.app.cmd("projectpane context")
    if wait_for(lambda: (shelf(c, pid)["phase"] != "unread") and shelf(c, pid)["phase"], 15, "the files to be read") == "unsupported":
        raise Unproven("the daemon keeps no files for a project, which loom's protocol-change/151 added")
    for name, data in (("mock.png", png(1600, 1000)), ("notes.md", b"# Notes\n\nRead beside the mock.\n")):
        (BASE / name).write_bytes(data)
        c.app.cmd(f"projectfile add {BASE / name}")
        wait_for(lambda: any(r["name"] == name for r in shelf(c, pid)["rows"]), 15, f"{name} to be listed")

    before = c.app.snap()["projects"]
    c.app.press("File mock.png")
    c.app.see("^Image, image/png", 10)
    check(viewer(c)["chat"].startswith("project"), f"the project's conversation is beside it: {viewer(c)}")
    for width, height, suffix in ((880, 700, "-880"), (1400, 900, "")):
        c.app.resize(width, height)
        fits_the_window(c, "Zoom In", "Fit Image", "Save to This Mac", "Hide Chat", "Close Viewer", "Request text")
        shoot(c, f"viewer-picture{suffix}")

    for look in ("dark", "light"):
        c.app.appearance(look)
        shoot(c, f"viewer-picture-{look}")

    # Escape gives the page back, from a view just opened and from its reply box.
    escape_closes(c, "a picture")
    c.app.press("File mock.png")
    c.app.see("^Image, image/png", 10)
    c.app.focus("Request text")
    escape_closes(c, "a picture, from the reply box")
    c.app.press("File mock.png")
    c.app.see("^Image, image/png", 10)

    c.app.press("Zoom In")
    c.app.press("Zoom In")
    check(viewer(c)["zoom"] == 2, f"two steps closer: {viewer(c)}")
    c.app.press("Hide Chat")
    shoot(c, "viewer-picture-zoomed")
    escape_closes(c, "a picture with the chat hidden after zooming")
    c.app.press("File mock.png")
    c.app.see("^Image, image/png", 10)
    c.app.focus("Request text")
    c.app.press("Hide Chat")
    escape_closes(c, "a picture whose reply box was hidden")
    c.app.press("File mock.png")
    c.app.see("^Image, image/png", 10)
    c.app.press("Zoom In")
    c.app.press("Zoom In")
    c.app.press("Hide Chat")

    # The next file is a text. It opens without the chat, which the person hid.
    c.app.press("Next File" if c.app.enabled("Next File") else "Previous File")
    c.app.see("Read beside the mock", 10)
    check(viewer(c)["zoom"] == 0 and not viewer(c)["chatOpen"], f"the zoom was the picture's own: {viewer(c)}")
    c.app.press("Show Chat")
    fits_the_window(c, "Request text")
    for look in ("dark", "light"):
        c.app.appearance(look)
        shoot(c, f"viewer-file-{look}")

    c.app.press("Close Viewer")
    after = c.app.snap()["projects"]
    check(viewer(c)["item"] == "" and all(after[k] == before[k] for k in ("middle", "beside", "pane", "selection")), f"the page is as it was: {after}")
    for name in ("mock.png", "notes.md"):
        c.app.cmd(f"projectfile remove {name}")
    wait_for(lambda: not any(r["name"] in ("mock.png", "notes.md") for r in shelf(c, pid)["rows"]), 15, "the files to be gone")


def comments(c, pid):
    return next(p["comments"] for p in c.app.snap()["projects"]["projects"] if p["id"] == pid)


@scenario("PJ-21")
def a_projects_files_are_added_pinned_and_kept(c):
    """A file added in the context is listed, read, replaced with its old version kept, and removed."""
    from loomui import Unproven

    pid = project(c)
    c.app.cmd(f"projectpick {pid}")
    c.app.cmd("projectpane context")
    if wait_for(lambda: (shelf(c, pid)["phase"] != "unread") and shelf(c, pid)["phase"], 15, "the files to be read") == "unsupported":
        raise Unproven("the daemon keeps no files for a project, which loom's protocol-change/151 added")

    brief = BASE / "brief.md"
    brief.write_text("# Brief\n\nRetry less.\n")
    c.app.cmd(f"projectfile add {brief}")
    wait_for(lambda: any(r["name"] == "brief.md" for r in shelf(c, pid)["rows"]), 15, "the added file to be listed")
    check(shelf(c, pid)["uploads"] == [], f"nothing waits: {shelf(c, pid)['uploads']}")
    c.app.see("File brief.md")
    c.app.see(" used$")
    fits_the_window(c, "File brief.md", "Threads", "Context")

    c.app.cmd("projectfile pin brief.md")
    wait_for(lambda: any(r["pinned"] for r in shelf(c, pid)["rows"]), 10, "the pin")
    shoot(c, "project-files")

    # The page a file is read on, which follows what is saved over it.
    c.app.press("File brief.md")
    c.app.see("Retry less", 10)
    brief.write_text("# Brief\n\nRetry five times.\n")
    c.app.cmd(f"projectfile add {brief}")
    c.app.see("Retry five times", 15)
    # The versions are on the file's row in the context, which the view covers.
    c.app.press("Close Viewer")
    c.app.cmd("projectfile versions brief.md")
    wait_for(lambda: len(shelf(c, pid)["versions"]) == 2, 10, "both versions")
    shoot(c, "project-file-versions")
    c.app.press("Restore")
    c.app.press("File brief.md")
    c.app.see("Retry less", 15)

    c.app.cmd("projectfile remove brief.md")
    c.app.see("This file was removed", 10)
    c.app.press("Close Viewer")


@scenario("PJ-22", "PJ-23")
def a_threads_document_is_read_and_commented_on(c):
    """What a thread saves is a card by its thread and in the list, and a comment on a passage of it reaches the thread."""
    from loomui import Unproven

    pid = project(c)
    c.app.cmd(f"projectpick {pid}")
    if wait_for(lambda: (shelf(c, pid)["phase"] != "unread") and shelf(c, pid)["phase"], 15, "the files to be read") == "unsupported":
        raise Unproven("the daemon keeps no files for a project, which loom's protocol-change/151 added")
    known = {t["id"] for t in tickets(c, pid)}
    raw(c, "projects.post", {"project": pid, "request_id": "post-share", "text": "share a plan, commit then wait: plan the retries"})
    made = wait_for(
        lambda: next((t for t in tickets(c, pid) if t["id"] not in known and t["stage"] == "person/check"), None),
        TICKET_WAIT, "a ticket whose check failed",
    )
    wait_for(lambda: any(r["name"] == "plans/retry.md" and r["by"] == "worker" for r in shelf(c, pid)["rows"]), 15, "the saved plan")

    # Over the list of threads, and then in the thread.
    c.app.cmd("projectpane threads")
    c.app.see("Documents, 1")
    shoot(c, "project-documents")
    c.app.cmd(f"projectpick {pid} {made['id']}")
    # The conversation and the list of threads have cards of the same name, so the thread takes
    # the page and the context is beside it, which leaves the thread's own card.
    c.app.press("Expand Thread")
    c.app.cmd("projectpane context")
    c.app.press("Open plans/retry.md, new" if c.app.enabled("Open plans/retry.md, new") else "Open plans/retry.md")
    c.app.see("Stop after five tries", 10)

    check(made["id"] in viewer(c)["chat"], f"the thread is beside the document: {viewer(c)}")
    fits_the_window(c, "Copy file", "Save to This Mac", "Hide Chat", "Close Viewer")
    shoot(c, "project-file")
    for width, height, suffix in ((880, 700, "-880"), (1400, 900, "")):
        c.app.resize(width, height)
        for look in ("dark", "light"):
            c.app.appearance(look)
            shoot(c, f"viewer-document-{look}{suffix}")
    c.app.resize(1280, 820)

    # A passage is picked, and what is typed about it stays when something else is selected to copy.
    check(c.app.cmd("projectcomment pick twice as long") == "ok", "the passage is on the page")
    wait_for(lambda: comments(c, pid)["quote"] == "twice as long", 5, "the box to quote the passage")
    c.app.cmd("projectcomment type Cap the wait at ten seconds.")
    check(c.app.cmd("projectcomment pick no jitter") == "ok", "the passage to copy is on the page")
    check(comments(c, pid)["quote"] == "twice as long", f"the comment keeps its passage: {comments(c, pid)}")
    fits_the_window(c, "Comment text", "Send Comment", "Close Comment")
    for look in ("dark", "light"):
        c.app.appearance(look)
        shoot(c, f"project-comment-{look}")

    # Escape closes the box first, and keeps what it holds.
    c.app.key("escape")
    wait_for(lambda: comments(c, pid)["open"] == "", 5, "Escape to close the comment box")
    check(viewer(c)["item"] != "", f"the document stays: {viewer(c)}")
    check(c.app.cmd("projectcomment pick twice as long") == "ok", "the passage is on the page")
    c.app.press("Close Comment")
    check(c.app.cmd("projectcomment pick Start at 200") == "ok", "the other passage is on the page")
    check(comments(c, pid)["text"] == "Cap the wait at ten seconds.", f"closing kept the words: {comments(c, pid)}")

    c.app.press("Send Comment")
    sent = wait_for(lambda: next((r for r in comments(c, pid)["sent"] if r["state"] == "sent"), None), 20, "the comment to arrive")
    check(sent["to"] == made["title"], f"it went to the thread: {sent}")
    c.app.see("My comment on", 20)
    shoot(c, "project-comment-sent")
    c.app.press("Dismiss Comment")
    escape_closes(c, "a shared document")
    c.app.cmd(f"projectpick {pid} {made['id']}")
    control(c, "Stop")
    c.app.press("Confirm Stop")


@scenario("PJ-25")
def a_message_takes_a_reaction_and_gives_it_back(c):
    """The button by a message adds an emoji under it, and a press on the emoji takes it back."""
    import subprocess

    from loomui import Unproven

    # A project of its own, since a press by name takes the first button and a long conversation has it out of view.
    repo = BASE / "react-ws"
    if not repo.exists():
        repo.mkdir(parents=True)
        git = ["git", "-C", str(repo), "-c", "user.name=loom", "-c", "user.email=loom@example.com"]
        subprocess.run(git + ["init", "-q", "-b", "main"], check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "seed"], check=True)
    pid = raw(c, "projects.create", {"workspace": str(repo), "name": "react-ws"})["project"]
    wait_for(lambda: any(each["id"] == pid for each in c.app.snap()["projects"]["cards"]), 30, "the project's card")
    c.app.cmd(f"projectpick {pid}")
    sent = raw(c, "projects.post", {"project": pid, "request_id": "post-react", "text": "answer me: what is left?"})["trigger"]

    entries = raw(c, "projects.conversation", {"project": pid})["entries"]
    line = next(e["seq"] for e in entries if e["kind"] == "post" and e["trigger"] == sent)
    body = {"project": pid, "target": f"line:{line}", "emoji": "🎉", "action": "add"}
    if "unsupported control command" in c.app.cmd(f"projectraw projects.react {json.dumps(body)}", timeout=30):
        raise Unproven("the daemon takes no reactions, which loom's protocol-change/152 added")

    # A mark made elsewhere arrives, says who left it, and goes with a press.
    c.app.see("^🎉 1, You$", 30)
    c.app.press("🎉 1, You")
    wait_for(lambda: not any(t.startswith("🎉 1") for t in c.app.texts()), 30, "the reaction to go")

    # Nobody hovers here, as nobody does with VoiceOver, so the button has to be there without it.
    c.app.press("Add a reaction")
    c.app.press("👍")
    c.app.see("^👍 1, You$", 30)
    shoot(c, "project-reaction")
    raw(c, "projects.archive", {"project": pid})


@scenario("PJ-27")
def a_projects_reminder_is_listed_in_its_context_and_cancelled(c):
    """What the router is to be woken for is listed with the project, and a press takes it back."""
    pid = project(c)

    def reminders():
        return next((each["reminders"] for each in c.app.snap()["projects"]["projects"] if each["id"] == pid), [])

    raw(c, "projects.set_reminder", {"project": pid, "text": "read CI", "in_minutes": 90})
    # The page is opened once the app lists the project: one it does not list is left for Now.
    wait_for(lambda: "read CI" in reminders(), 20, "the reminder on the board")
    c.app.cmd(f"projectpick {pid}")
    c.app.cmd("projectpane Context")
    wait_for(lambda: c.app.enabled("Cancel: read CI"), 10, "the reminder's button")
    shoot(c, "project-reminder")
    c.app.press("Cancel: read CI")
    wait_for(lambda: "read CI" not in reminders(), 20, "the reminder to be gone")
