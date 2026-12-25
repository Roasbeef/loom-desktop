"""Scenarios for Insights where a person meets them: a session's panel, and the counts on Now's rows.

What is read, when, and what is kept of an answer is `LoomCore.InsightsFeed`, which
`InsightsFeedModelTests` simulates, so these scenarios only prove what a person sees. A
daemon with `[insights] development = "on"` gives a session's panel its tab. One with the
default gives none, and a scenario that needs the other kind says so with `Unproven`.
"""
from loomui import Unproven, wait_for
from scenarios import check, scenario, settle
from scenarios_inbox import fresh_repo

FEED_WAIT = 30


def start_session(c, title):
    """Starts a session, lets its turn end, and returns its id, so the daemon holds one for the feed to read."""
    sid = c.app.dispatch(title, fresh_repo("insights-feed"))
    c.app.open_session(title)
    settle(c)
    return sid


def inspector(c):
    return c.app.snap()["inspectorInsights"]["phase"]


def has_segment(c, name):
    """Whether the panel's tab picker has a segment with this title. The lifted rail's group title can read the same, so the tree's radio buttons are what is matched."""
    return any(n["role"] == "AXRadioButton" and n["name"].startswith(name) for n in c.app.tree())


def open_inspector(c, title):
    """Starts a session and opens its panel, which holds the tabs and reads Insights for it alone."""
    start_session(c, title)
    if not c.app.snap()["showsInspector"]:
        c.app.menu("Toggle Inspector")
    wait_for(lambda: c.app.snap()["showsInspector"], 5, "the inspector to open")
    wait_for(lambda: inspector(c) not in ("", "closed", "waiting", "loading"), FEED_WAIT, "the panel's first read to end")


@scenario()
def a_daemon_with_the_flag_gives_the_session_panel_an_insights_tab(c):
    """With the flag on, the panel's first read ends, it offers Insights, and that tab carries the Trial label. The panel keeps the tab a person last chose, so which one a new panel opens on is held by the unit tests."""
    open_inspector(c, "Panel insights tab")
    if inspector(c) == "off":
        raise Unproven("this cluster's daemon has Insights off, so the panel has no Insights tab")
    check(has_segment(c, "Insights"), "the panel's picker has no Insights segment")
    c.app.press("Insights")
    wait_for(lambda: any(t.startswith("Trial") for t in c.app.texts()), 5, "the Insights tab's Trial label")


@scenario()
def a_daemon_without_the_flag_gives_the_session_panel_no_insights_tab(c):
    """A daemon that says Insights are off leaves the panel as it was: Changes, Strands, Programs and Session, with Changes selected."""
    open_inspector(c, "Panel without insights")
    if inspector(c) != "off":
        raise Unproven("this cluster's daemon has Insights on, so the panel does offer the tab")
    check(not has_segment(c, "Insights"), "the panel offers an Insights segment for a daemon that has them off")
    check(has_segment(c, "Changes"), "the panel lost its other tabs")


@scenario()
def now_reads_insights_while_it_is_shown_and_a_count_is_never_zero(c):
    """With the flag on, Now's Insights host is open while Now is shown, and every new-card count it reports is above zero. That a count never joins the needing count is held by the unit tests and simulation, not here, since every figure this snapshot could compare comes from the same board."""
    start_session(c, "Now badge")
    c.app.go("now")
    wait_for(lambda: c.app.snap()["inboxInsights"]["phase"] in ("off", "loaded"), FEED_WAIT, "Now's Insights read to end")
    state = c.app.snap()["inboxInsights"]
    if state["phase"] == "off":
        raise Unproven("this cluster's daemon has Insights off, so no row has a count")
    check(state["readers"] == 1, f"Now's Insights host has {state['readers']} readers, not one")
    if not state["newCards"]:
        raise Unproven("this daemon holds no saved copy with a mark, and a count exists only for one")
    check(all(count > 0 for count in state["newCards"].values()), f"a badge says zero or fewer new cards: {state['newCards']}")


@scenario()
def deleting_a_sessions_insights_asks_first_and_says_what_it_removes(c):
    """The menu's "Delete insights…" opens a confirmation that names the cards, the saved copy and every reader's marks, says the transcript is not touched, and deletes nothing until the destructive button is pressed. Cancel closes it."""
    open_inspector(c, "Delete insights asks first")
    if inspector(c) == "off":
        raise Unproven("this cluster's daemon has Insights off, so the panel has no Insights tab to delete from")
    if not any(n["name"] == "Insights menu" for n in c.app.tree()):
        raise Unproven("the panel's Insights tab has no menu, which only the session's owner is given")
    c.app.press("Insights menu")
    c.app.press("Delete insights…")
    wait_for(lambda: any("The saved copy of those cards." in t for t in c.app.texts()), 5, "the confirmation to open")
    texts = c.app.texts()
    check(any("The cards written for this session." in t for t in texts), "the confirmation does not name the cards")
    check(any("Every reader's marks on them." in t for t in texts), "the confirmation does not name the marks")
    check(any("transcript is not touched" in t for t in texts), "the confirmation does not say the transcript is kept")
    c.app.press("Cancel")
    wait_for(lambda: not any("The saved copy of those cards." in t for t in c.app.texts()), 5, "the confirmation to close")
