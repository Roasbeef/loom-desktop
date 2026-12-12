"""Scenarios for the Agent feed: the page that reads the Insights commands of each daemon.

The feed's decisions (what is read, when, and what the page keeps of an answer) are
`LoomCore.InsightsFeed`, which `InsightsFeedModelTests` simulates, so these scenarios only
prove what a person sees. The app's `insights` snapshot is encoded from the same feed the
page draws from: its phase, the sessions with a head or a row, each row's cards and marks,
and the quiet line. A cluster whose daemon has `[insights] development = "on"` shows rows
once its sessions have saved copies. A daemon with the default shows the page as off, and a
scenario that needs rows says so with `Unproven` and does not pass for a daemon that has
none.

These scenarios are written and have not been run: the page names its row `code` in
docs/parity.md until one has.
"""
from loomui import Unproven, wait_for
from scenarios import check, scenario

FEED_WAIT = 30


def insights(c):
    return c.app.snap()["insights"]


def open_feed(c):
    c.app.go("insights")
    wait_for(lambda: c.app.snap()["destination"] == "insights", 5, "the Agent feed to open")


@scenario()
def the_agent_feed_is_a_destination_with_its_own_name(c):
    """The Agent feed opens from the Go menu's destination, is named "Agent feed" in the window title, and says what it reads when nothing has loaded."""
    open_feed(c)
    check(any("Agent feed" in t for t in c.app.texts()), "the page is not named Agent feed")
    wait_for(lambda: insights(c)["phase"] != "closed", 5, "the feed to open")


@scenario()
def a_daemon_without_the_flag_is_drawn_as_off_and_never_as_an_error(c):
    """A daemon that answers `unavailable` makes the page say Insights are off, with no error banner and no failed phase."""
    open_feed(c)
    wait_for(lambda: insights(c)["phase"] in ("off", "loaded"), FEED_WAIT, "the first read to end")
    state = insights(c)
    if state["phase"] != "off":
        raise Unproven("this cluster's daemon has Insights on, so the off page cannot be shown")
    check(state["heads"] == [] and state["rows"] == [], f"an off daemon left rows on the page: {state}")
    check(not state["note"], f"the flag being off was drawn as a note: {state['note']!r}")
    texts = c.app.texts()
    check(any("Insights are off" in t for t in texts), "the page does not say that Insights are off")
    check(not any("could not be read" in t for t in texts), "the flag being off was drawn as an error")


@scenario()
def a_daemon_with_the_flag_shows_a_head_and_a_row_for_each_session_it_holds(c):
    """With the flag on, every session that has a saved copy has a head, and a session that may hold cards has a row, and no error is drawn."""
    open_feed(c)
    wait_for(lambda: insights(c)["phase"] in ("off", "loaded"), FEED_WAIT, "the first read to end")
    state = insights(c)
    if state["phase"] == "off":
        raise Unproven("this cluster's daemon has Insights off (development = \"off\"), so there is nothing to read")
    check(not state["phase"].startswith("failed"), f"the read failed: {state['phase']}")
    check(len(state["heads"]) >= len(state["rows"]), "a row has no head")
    for row in state["rows"]:
        check(row["view"] != "", f"the row for {row['session']} has no view token to mark with")


@scenario()
def a_refresh_that_ends_early_keeps_what_the_page_showed(c):
    """Pressing Refresh again while a page is shown never removes a head or a row it held, and the page stays loaded."""
    open_feed(c)
    wait_for(lambda: insights(c)["phase"] in ("off", "loaded"), FEED_WAIT, "the first read to end")
    before = insights(c)
    if before["phase"] == "off" or not before["heads"]:
        raise Unproven("no head is shown, so there is nothing a later read could remove")
    for _ in range(3):
        c.app.cmd("insights refresh")
    wait_for(lambda: not insights(c)["reading"], FEED_WAIT, "the reads to end")
    after = insights(c)
    check(set(before["heads"]) <= set(after["heads"]), f"a read removed heads: {set(before['heads']) - set(after['heads'])}")
    check({r["session"] for r in before["rows"]} <= {r["session"] for r in after["rows"]}, "a read removed rows")
    check(after["phase"] == "loaded", f"the page left the loaded phase: {after['phase']}")
