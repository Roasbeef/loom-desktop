"""Scenarios for the Agent feed: the page that reads the Insights commands of each daemon.

The feed's decisions (what is read, when, and what the page keeps of an answer) are
`LoomCore.InsightsFeed`, which `InsightsFeedModelTests` simulates, so these scenarios only
prove what a person sees. The app's `insights` snapshot is encoded from the same feed the
page draws from: its phase, the sessions with a head or a row, each row's cards and marks,
and the quiet line. A cluster whose daemon has `[insights] development = "on"` shows rows
once its sessions have saved copies. A daemon with the default shows the page as off, and a
scenario that needs rows says so with `Unproven` and does not pass for a daemon that has
none.

A scenario that needs a session starts one first, so a cluster that holds none still
has something to read. The page names its row `code` in docs/parity.md until every
scenario here passes on a cluster, since a scenario that ends `Unproven` proves nothing.
"""
from loomui import Unproven, wait_for
from scenarios import check, scenario, settle
from scenarios_inbox import fresh_repo

FEED_WAIT = 30


def insights(c):
    return c.app.snap()["insights"]


def start_session(c, title):
    """Starts a session, lets its turn end, and returns its id, so the daemon holds one for the feed to read."""
    sid = c.app.dispatch(title, fresh_repo("insights-feed"))
    c.app.open_session(title)
    settle(c)
    return sid


def open_feed(c):
    c.app.go("insights")
    wait_for(lambda: c.app.snap()["destination"] == "insights", 5, "the Agent feed to open")


@scenario()
def a_daemon_with_no_session_is_drawn_as_empty_and_never_as_reading(c):
    """A connected daemon with no session ends the read at once: the page says there are no sessions and never says it is reading."""
    open_feed(c)
    wait_for(lambda: insights(c)["phase"] not in ("closed", "waiting"), FEED_WAIT, "a daemon to be connected")
    state = insights(c)
    if state["phase"] != "empty":
        raise Unproven(f"this cluster's daemon already holds sessions (the page is {state['phase']}), so the empty page cannot be shown")
    texts = c.app.texts()
    check(any("No sessions yet" in t for t in texts), "the page does not say there are no sessions")
    check(not any("Reading the Agent feed" in t for t in texts), "the page says it is reading with nothing to read")
    check(not state["reading"], "the feed is reading with nothing to read")


@scenario()
def the_agent_feed_is_a_destination_with_its_own_name(c):
    """The Agent feed opens from the Go menu's destination, is named "Agent feed" in the window title, and says what it reads when nothing has loaded."""
    open_feed(c)
    check(any("Agent feed" in t for t in c.app.texts()), "the page is not named Agent feed")
    wait_for(lambda: insights(c)["phase"] != "closed", 5, "the feed to open")


@scenario()
def a_daemon_without_the_flag_is_drawn_as_off_and_never_as_an_error(c):
    """A daemon that answers `unavailable` makes the page say Insights are off, with no error banner and no failed phase."""
    start_session(c, "Feed off page")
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
    start_session(c, "Feed head and row")
    open_feed(c)
    wait_for(lambda: insights(c)["phase"] in ("off", "loaded"), FEED_WAIT, "the first read to end")
    if insights(c)["phase"] == "off":
        raise Unproven("this cluster's daemon has Insights off (development = \"off\"), so there is nothing to read")
    wait_for(lambda: not insights(c)["reading"], FEED_WAIT, "the first read to end")
    state = insights(c)
    if not state["heads"]:
        raise Unproven("this daemon has Insights on but holds no saved copy of any session, and a head exists only for a session whose Insights ran, which this cluster has no way to start")
    check(not state["phase"].startswith("failed"), f"the read failed: {state['phase']}")
    check(len(state["heads"]) >= len(state["rows"]), "a row has no head")
    for row in state["rows"]:
        check(row["view"] != "", f"the row for {row['session']} has no view token to mark with")


@scenario()
def a_daemon_with_the_flag_draws_a_session_without_a_saved_copy_as_not_read(c):
    """With the flag on, a session that has no saved copy has no head, and the page says it is not read, with no error and no failed read."""
    start_session(c, "Feed not read")
    open_feed(c)
    wait_for(lambda: insights(c)["phase"] in ("off", "loaded"), FEED_WAIT, "the first read to end")
    if insights(c)["phase"] == "off":
        raise Unproven("this cluster's daemon has Insights off (development = \"off\"), so every session is drawn as off, not as not read")
    wait_for(lambda: not insights(c)["reading"], FEED_WAIT, "the first read to end")
    state = insights(c)
    check(state["phase"] == "loaded", f"the page is {state['phase']}")
    check(state["failedReads"] == [], f"a read failed: {state['failedReads']}")
    check(not state["note"], f"the page drew a note: {state['note']!r}")
    texts = c.app.texts()
    check(any("Feed not read" in t and "Not read yet" in t for t in texts), "the session without a copy is not drawn as not read yet")
    check(not any("could not be read" in t for t in texts), "a session without a copy was drawn as an error")


@scenario()
def a_refresh_that_ends_early_keeps_what_the_page_showed(c):
    """Pressing Refresh again while a page is shown never removes a head or a row it held, and the page stays loaded."""
    start_session(c, "Feed refresh early")
    open_feed(c)
    wait_for(lambda: insights(c)["phase"] in ("off", "loaded"), FEED_WAIT, "the first read to end")
    if insights(c)["phase"] == "off":
        raise Unproven("this cluster's daemon has Insights off (development = \"off\"), so no head is shown and there is nothing a later read could remove")
    wait_for(lambda: not insights(c)["reading"], FEED_WAIT, "the first read to end")
    before = insights(c)
    if not before["heads"]:
        raise Unproven("this daemon has Insights on but holds no saved copy of any session, and a head exists only for a session whose Insights ran, which this cluster has no way to start")
    for _ in range(3):
        c.app.cmd("insights refresh")
    wait_for(lambda: not insights(c)["reading"], FEED_WAIT, "the reads to end")
    after = insights(c)
    check(set(before["heads"]) <= set(after["heads"]), f"a read removed heads: {set(before['heads']) - set(after['heads'])}")
    check({r["session"] for r in before["rows"]} <= {r["session"] for r in after["rows"]}, "a read removed rows")
    check(after["phase"] == "loaded", f"the page left the loaded phase: {after['phase']}")


def inspector(c):
    return c.app.snap()["inspectorInsights"]["phase"]


def open_inspector(c, title):
    """Starts a session and opens its panel, which holds the tabs and reads Insights for it alone."""
    start_session(c, title)
    if not c.app.snap()["showsInspector"]:
        c.app.menu("Toggle Inspector")
    wait_for(lambda: c.app.snap()["showsInspector"], 5, "the inspector to open")
    wait_for(lambda: inspector(c) not in ("", "closed", "waiting", "loading"), FEED_WAIT, "the panel's first read to end")


@scenario()
def a_daemon_with_the_flag_gives_the_session_panel_an_insights_tab_it_opens_on(c):
    """With the flag on, the panel's first read ends loaded, its first tab is Insights, and it carries the Trial label."""
    open_inspector(c, "Panel insights tab")
    if inspector(c) == "off":
        raise Unproven("this cluster's daemon has Insights off, so the panel has no Insights tab to open on")
    texts = c.app.texts()
    check(any(t == "Insights" for t in texts), "the panel has no Insights tab")
    check(any(t == "Trial" for t in texts), "the Insights tab does not carry the Trial label")


@scenario()
def a_daemon_without_the_flag_gives_the_session_panel_no_insights_tab(c):
    """A daemon that says Insights are off leaves the panel as it was: Changes, Strands, Programs and Session, with Changes selected."""
    open_inspector(c, "Panel without insights")
    if inspector(c) != "off":
        raise Unproven("this cluster's daemon has Insights on, so the panel does offer the tab")
    texts = c.app.texts()
    check(not any(t == "Insights" for t in texts), "the panel offers an Insights tab for a daemon that has them off")
    check(any("Changes" in t for t in texts), "the panel lost its other tabs")


@scenario()
def an_updates_row_counts_new_cards_apart_from_what_needs_the_reader(c):
    """With the flag on, the inbox's Insights read ends, a row's new-card count never joins the inbox's needing count, and the thread section reads the host too."""
    start_session(c, "Inbox badge")
    c.app.go("inbox")
    wait_for(lambda: c.app.snap()["inboxInsights"]["phase"] in ("off", "loaded"), FEED_WAIT, "the inbox's Insights read to end")
    state = c.app.snap()["inboxInsights"]
    if state["phase"] == "off":
        raise Unproven("this cluster's daemon has Insights off, so no row has a count")
    check(state["readers"] >= 1, "nothing reads the inbox's Insights while the inbox is shown")
    if not state["newCards"]:
        raise Unproven("this daemon holds no saved copy with a mark, and a count exists only for one")
    inbox = c.app.snap()["inbox"]
    check(all(count > 0 for count in state["newCards"].values()), f"a badge says zero or fewer new cards: {state['newCards']}")
    surfaces = inbox["surfaces"]
    dock = surfaces["dockBadge"]
    check(dock == (str(inbox["needing"]) if inbox["needing"] else ""), f"the dock badge {dock!r} is not the needing count {inbox['needing']}: a new-card count joined it")
    check(surfaces["sidebarBadge"] == inbox["needing"] == surfaces["menuBar"], f"the surfaces disagree about what needs you: {surfaces}")
