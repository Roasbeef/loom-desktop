"""Scenarios for Now: what is new since a person left, what opens by itself, and the composer
that reaches every project.

What the list holds is `MissionKit.WorkRule`, what opens and what is new are
`LoomCore.WorkBoard` and `LoomCore.VisitLine`, and where a message goes is `LoomCore.Courier`.
Their models simulate the rules, so these scenarios prove only that a person meets them. The
`now` snapshot is encoded from the same values the views draw.
"""
from loomui import wait_for
from scenarios import check, scenario, settle
from scenarios_inbox import fresh_repo, wait_row
from scenarios_projects import project, raw


def now(c):
    return c.app.snap()["now"]


def row(c, wanted):
    """A row by its id, with the band it is in."""
    for section in now(c)["sections"]:
        for each in section["rows"]:
            if each["id"] == wanted:
                return dict(each, band=section["title"], open=section["open"])
    return None


def second_project(c):
    """A project beside the cluster's own, so a message can be for either."""
    made = raw(c, "projects.create", {"workspace": str(fresh_repo("harbor")), "name": "harbor"})
    wait_for(lambda: any(p["id"] == made["project"] for p in c.app.snap()["projects"]["projects"]), 30, "the second project")
    return made["project"]


@scenario("AI-50")
def what_ended_while_away_is_new_and_reading_it_does_not_clear_it(c):
    """A session that answers is under "New since you left", stays there once read, and a short absence does not clear it."""
    c.app.cmd("front on")
    sid = c.app.dispatch("Since I left please answer", fresh_repo("now-since"))
    c.app.open_session("Since I left")
    settle(c)
    c.app.go("now")
    key = f"session/{sid}"
    found = wait_for(lambda: (lambda r: r if r and r["band"] == "New since you left" else None)(row(c, key)), 30, "the answer to be new")
    check(found["kind"] in ("Finished", "Idle"), found)

    # Reading a row takes its weight and not its place.
    c.app.cmd("inboxpick " + key)
    wait_for(lambda: not row(c, key)["unread"], 5, "the row to be read")
    check(row(c, key)["band"] == "New since you left", row(c, key))

    # A glance at another app is not an absence, so what was new still is.
    since = now(c)["since"]
    c.app.cmd("front off")
    c.app.cmd("front on")
    check(now(c)["since"] == since, "a moment away moved the line")
    check(row(c, key)["band"] == "New since you left", row(c, key))


@scenario("AI-51")
def an_approval_is_offered_next_and_never_opens_itself(c):
    """After the open thread is settled the next question opens, and an approval is only offered."""
    repo = fresh_repo("now-next")
    c.app.dispatch("Next approval escalate", repo)
    c.app.dispatch("Next note noticefind", repo)
    c.app.go("now")
    approval = wait_row(c, "Approval", "Next approval escalate")
    find = wait_row(c, "Risk", "Next note noticefind")
    c.app.cmd("inboxpick " + find["id"])
    c.app.press("Dismiss")
    wait_for(lambda: c.app.snap()["inbox"]["resolved"], 30, "the find to be settled")
    check(c.app.snap()["inbox"]["open"] == find["id"], "an approval opened by itself")
    wait_for(lambda: now(c)["next"] == approval["id"], 5, "the approval to be offered")
    c.app.see("^Next: Approval: Next approval")
    c.app.press("Open It")
    wait_for(lambda: c.app.snap()["inbox"]["open"] == approval["id"], 5, "the press to open it")


@scenario("PJ-15")
def the_composer_says_where_a_message_goes_before_it_is_sent(c):
    """A message that names a project is addressed to it, one that names none waits for a person to pick, and the receipt says where it went."""
    pid = project(c)
    wait_for(lambda: any(p["id"] == pid for p in c.app.snap()["projects"]["projects"]), 30, "the project in the list")
    other = second_project(c)
    c.app.go("now")

    # The project's name in the message is the address, and the composer shows what it read it from.
    c.app.cmd("nowtype in harbor please add a readme")
    part = now(c)["composer"]["parts"][0]
    check(part["to"] == f"project/{other}" and part["matched"] == "harbor", part)
    c.app.see("^To harbor$")

    # What is open in the list is no address: words that name nothing wait for a pick.
    c.app.cmd("nowtype look into the flaky build")
    composer = now(c)["composer"]
    check(composer["parts"][0]["to"] == "" and not composer["canSend"], composer)
    c.app.see("To which project")
    check(not c.app.enabled("Send"), "a message with no address cannot be sent")
    c.app.cmd(f"nowto 0 {other}")
    wait_for(lambda: now(c)["composer"]["canSend"], 5, "the pick to address it")
    c.app.press("Send")
    receipt = wait_for(
        lambda: next((r for r in now(c)["composer"]["receipts"] if r["state"] == "delivered"), None), 30, "the message to be taken",
    )
    check(receipt["to"] == f"project/{other}" and receipt["text"] == "look into the flaky build", receipt)
    c.app.see("^Sent to harbor: look into the flaky build")

    # Work and a question in one draft are two messages, and one press keeps them as one.
    c.app.cmd("nowtype harbor needs a licence file. What is project-ws doing?")
    parts = now(c)["composer"]["parts"]
    check([p["to"] for p in parts] == [f"project/{other}", f"project/{pid}"], parts)
    c.app.press("Keep as One")
    wait_for(lambda: len(now(c)["composer"]["parts"]) == 1, 5, "one message")
    c.app.cmd("nowtype")
    check(now(c)["composer"]["parts"] == [], "an emptied draft has no parts")
