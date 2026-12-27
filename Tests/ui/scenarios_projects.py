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

    # The project's page lists the ticket by whose move it is and keeps the daemon's own
    # stage word on the row. The router and what it declined are under Context.
    c.app.cmd(f"projectpick {pid}")
    c.app.see("^Needs you, [1-9]", 15)
    c.app.see("Fix the retry loop, person/answer")
    shoot(c, "projects-page-work")
    c.app.cmd("projectpane Context")
    c.app.see("Router running|Router saved", 15)
    c.app.see("Not routed")
    shoot(c, "projects-page-context")
    c.app.cmd("projectpane Work")
    shown = c.app.snap()["projects"]
    entry = next(p for p in shown["projects"] if p["id"] == pid)
    check("person/answer" in entry["countWords"], f"the counts read in the daemon's words: {entry['countWords']}")
    check(entry["router"], "the project names its router session")
    work = {section["title"]: [row["id"] for row in section["rows"]] for section in entry["work"]}
    check(f"ticket/{asked['id']}" in work.get("Needs you", []), f"a ticket that asks is under Needs you: {work}")

    # The project's count and the sidebar's heading count the same thing.
    card = next(each for each in shown["cards"] if each["id"] == pid)
    check(card["needing"] >= 1, f"the card says that something waits: {card}")
    heading = next(s for s in c.app.snap()["sidebar"]["Project"] if s["project"] == pid)
    waiting = next((section["count"] for section in entry["work"] if section["title"] == "Needs you"), 0)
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

    # The same pane is on the project's page, where it stays while the ticket's stage
    # changes under it. Check Again is sent at once. Close asks once on a button that names it.
    c.app.cmd(f"projectpick {pid} {failed['id']}")
    c.app.see("The check")
    shoot(c, "projects-ticket-check")
    c.app.press("Check Again")
    c.app.see("Check started")
    c.app.press("Close Ticket")
    c.app.see("Accepts the work and ends the ticket")
    c.app.press("Confirm Close Ticket")
    wait_for(lambda: any(t["id"] == failed["id"] and t["stage"].startswith("ended/") for t in tickets(c, pid)), 30, "the ticket to end")
    check(not any(r["id"] == row for g in c.app.snap()["inbox"]["groups"] for r in g["rows"]), "an ended ticket leaves the inbox")

    # Stop ends the first ticket too, so a later scenario starts with nothing waiting.
    c.app.cmd(f"projectpick {pid} {asked['id']}")
    c.app.press("Stop")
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
    c.app.see("set for this project")
    check(not c.app.enabled("Post Request"), "an empty request cannot be posted")
    shoot(c, "project-page-settings")
    c.app.cmd("projectpane Work")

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
    c.app.see("Changes")
    c.app.see("review-file/a.gleam|a.gleam", 30)
    c.app.see("Untrusted text from the worker. The daemon reports")
    shoot(c, "projects-ticket-diff")

    # A file the worker committed is in the daemon's read too.
    raw(c, "projects.post", {"project": pid, "request_id": "post-commit-2", "text": "commit then wait: add a retry log"})
    committed = fresh("person/check")
    c.app.cmd(f"projectpick {pid} {committed['id']}")
    c.app.see("review-file/retry.log|retry.log", 30)

    for ticket in (edited, committed):
        c.app.cmd(f"projectpick {pid} {ticket['id']}")
        c.app.press("Stop")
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
