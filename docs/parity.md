# Web UI and native client parity

This inventory lists what a person can do or see in Loom's web UI and says what the native SwiftUI client has today. It was derived from source at Loom commit `6575b5e38` and loom-desktop commit `0fd865c`. The architecture and protocol documents were used for orientation only.

**How to read the columns**

- **Web source** paths are relative to `packages/web_view/src/web_view/` in the Loom tree. Three prefixes name other directories: `wc:` is `packages/web_client/src/web_client/`, `sv:` is `packages/session_view/src/session_view/` and `cd:` is `packages/client/src/client/daemon/`.
- **Native** cites a file by its base name. Those files are in `App/Sources/`, `Sources/LoomKit/`, `Sources/MissionKit/` and `Sources/Markup/` of loom-desktop. A row is `yes` only where the native code was read. It may do the same job with a different control.
- **Wire command or event** names the v2 session or control command. The session page sends session commands on its lane. The web daemon runs most control-plane actions in process (`manager.*`, `server.*`), so for those rows the column names the control command that does the same job, and the web page does not send that frame itself. `local` means the state stays in the page or the browser. `in-process` means no control command was found for it.
- **†** marks a command the web path uses that `docs/client-protocol.md` does not specify. There are two: `advisor_pending` and `sessions.rename`. `server.gleam` also implements `sessions.archived`, which the doc does not specify, but no web path uses it.
- **Native** states mean: `yes`, a UI scenario in `tests/ui/scenarios.py` proves it and `make parity` enforces that; `code`, implemented with no scenario yet; `partial`, part of it exists; `no`, absent.
- **Tier** is a judgment made for this inventory: `1` a daily user notices within a session, `2` regular, `3` rare or admin.

## Home and session list

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| HM-01 | List sessions, grouped by project, newest first | view/sidebar.gleam:362 | `sessions.list` | yes (SidebarRows.sections: each project of the daemon is a row that opens its page, with its sessions newest first under it, and a folder with no project keeps a plain heading; the default grouping; sidebar_groups_by_project_newest_first, a_session_started_on_a_projects_page_is_listed_in_the_project) | 1 |
| HM-02 | Live activity word and dot for each running row (working, idle, needs you) | view/home_table.gleam:1092 | `sessions.activity` | yes (SidebarRows.standing; the row says working, idle or needs you; sidebar_rows_say_what_each_session_is_doing) | 1 |
| HM-03 | Open a running session from a row | view/sidebar.gleam:839 | local; `ui.link` equivalent | code (a running row is selected with the driver's `select`, which assigns the destination a click would; the sidebar's rows are not in the accessibility tree, so no scenario can press one) | 1 |
| HM-04 | Resume a saved session from a row | view/sidebar.gleam:859 | `sessions.open`, `operations.get` | yes (a saved row opens to Resume Session; sidebar_opens_running_and_saved_rows) | 1 |
| HM-05 | Saved sessions behind a remembered "N saved" toggle | view/sidebar.gleam:708 | local | yes (the "N saved" fold is stored in the defaults and toggled by Go > Show Saved Sessions) | 2 |
| HM-06 | Fold quiet rows behind "Show N more" | view/sidebar.gleam:667 | local | no (native lists every row in a scrolling sidebar and needs no bound; kept as a deliberate difference) | 3 |
| HM-07 | Machine pills that filter the list, with counts | view/sidebar.gleam:566 | local | yes (a Machine segment with a count for each machine filters the sidebar; a_machine_filter_keeps_only_that_machines_rows) | 2 |
| HM-08 | Row tag `agent → code` | view/sidebar.gleam:893 | `sessions.list` | yes (RootView.swift:296) | 2 |
| HM-09 | Row subtitle, the first line of the first prompt | view/sidebar.gleam:893 | `sessions.list` | code (SidebarRow draws the daemon's subtitle, unit tested; this app always names a session, so the cluster has no session with a subtitle to show) | 2 |
| HM-10 | Worktree directory name on a row | sessions.gleam:430 | `sessions.list` | yes (SidebarRows.worktree reads the linked worktree pointer of a local workspace; the row's quiet line leads with the directory name) | 3 |
| HM-11 | Sidebar "New session" | view/sidebar.gleam:528 | local | yes (RootView.swift:202) | 1 |
| HM-12 | Sidebar foot: Admin door | view/sidebar.gleam:757 | `ui.link` equivalent | yes (the sidebar's People button opens the people sheet) | 3 |
| HM-13 | Row menu with "Rename, move or delete" | view/sidebar.gleam:932 | local | yes (SessionActions.swift; context menu and Session menu) | 2 |
| HM-14 | Archive a saved row with a question | view/archiving.gleam:206 | `sessions.archive` | yes (SessionActions.swift) | 2 |
| HM-15 | Stop and archive a running row, asking when mid-turn | view/archiving.gleam:310 | `sessions.stop`, `sessions.archive` | yes (SessionActions.swift; stops, waits for saved, archives) | 2 |
| HM-16 | Stop a running row, asking when it is mid-turn | view/home_table.gleam:689 | `sessions.stop` | yes (SessionActions.swift, asks only when mid-turn) | 2 |
| HM-17 | Delete a saved or blocked row, with a question | view/home_table.gleam:746 | `sessions.delete` | yes (SessionActions.swift) | 2 |
| HM-18 | Rename a row in place | view/home_table.gleam:997 | `sessions.rename`† | yes (SessionActions.swift RenameSheet; `sessions.rename` read from server.gleam) | 2 |
| HM-19 | Row state words: saved, moving to, needs attention, failed to start | view/home_table.gleam:1094 | `sessions.list` | partial (SidebarRows.standing words saved, moving to X, needs attention and failed to start: reason are unit tested; the scenario reaches saved only, because no move or failed start can be scripted) | 2 |
| HM-20 | Row age, UTC minute in a title, and membership role | view/home_table.gleam:1111 | `sessions.list` | partial (the quiet line gives the age since creation in words; the daemon sends no membership role in `sessions.list`, so none is drawn) | 3 |
| HM-21 | "Waiting" banner on the home with a Review button | view/new_session.gleam:299 | `sessions.activity` | yes (NowView.swift; what waits is the first band of Now, and an approval is decided only in the pane beside its evidence; an_approval_is_counted_once_and_decided_beside_its_evidence) | 1 |
| HM-22 | Count of waiting sessions on the sidebar menu button | component.gleam:7504 | `sessions.activity` | yes (RootView.swift, Now's badge reads `AppModel.board.needing`, the one count `InboxRule.board` makes of approvals, asks, stuck strands and failed runs, and so do the headline, the window subtitle, the Dock tile, the menu bar, ⌘J and the sidebar's Needs You group; the sidebar's rows are not in the accessibility tree, so an_ask_only_session_is_counted_by_every_surface reads each surface's value from the snapshot and the Dock tile) | 2 |
| HM-23 | Show the full session list from the composer home | view/new_session.gleam:250 | local | yes (Now lists every running session; the_sidebar_foot_opens_people_and_now_lists_everyone) | 2 |
| HM-24 | Note drawn beside the row a press concerned | view/home_table.gleam:243 | local | partial (an action's failure is an alert that names it, in SessionActions.swift; the web draws a note beside the row, and no refusal can be provoked from a row) | 3 |

## New session

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| NS-01 | Prompt box that becomes the first message | view/new_session.gleam:394 | `sessions.create`, `sessions.open`, `subscribe`, `prompt` | yes (RootView.swift:414; AppModel.swift:276) | 1 |
| NS-02 | Session named from the message's first line | composer.gleam:490 | `sessions.create` | yes (RootView.swift:564) | 2 |
| NS-03 | Recent places, "Start again where you worked" | view/new_session.gleam:325 | `sessions.list` | yes (the folder picker's Recent section lists used folders newest first, eight shown; FolderPickerView.swift) | 1 |
| NS-04 | Choose the agent machine | view/new_session.gleam:571 | `sessions.create` | yes (the "Agent runs on" choice lists each connected daemon; a_session_starts_on_another_daemon creates a session on a second one) | 2 |
| NS-05 | Agent option state: checking, unavailable | view/new_session.gleam:629 | in-process | yes (a daemon that is connecting or unreachable is named so in the choice, and a down executor says down; a_down_machine_is_named_and_may_still_be_chosen) | 3 |
| NS-06 | Searchable code picker: folders and workspaces | view/new_session.gleam:771 | `deployment.status` | yes (FolderPickerChip and FolderPickerPopover in FolderPickerView.swift, opened by the chip or Command-O: a focused search over recent folders, projects from `projects.list`, and folders found below the home directory by a bounded, parallel walk of this Mac's disk (`FolderIndex`: depth 6, 2 s, a checkout lists only sub-repositories), started when the popover first opens, since `home.Folders.browse` has no control command; an executor's registered names are searched the same way under their own heading; search then Return chooses) | 2 |
| NS-07 | Typed folder, judged before creation | creations.gleam:413 | `sessions.create` | yes (the chip's typed-path row, NewSessionSheet.swift and FolderCheck in Administration.swift judge the typed path before any request) | 1 |
| NS-08 | Run on an executor | view/create.gleam:511 | `sessions.create` `executor`; `deployment.status` | yes (RootView.swift:431; ControlClient.swift:97) | 2 |
| NS-09 | Run in a pool | view/create.gleam:511 | `sessions.create` `pool` | yes (NewSessionSheet.swift; pools are offered as a place and the daemon picks the executor) | 2 |
| NS-10 | Executor and pool cards: state, free scopes, contradiction, declaration | placements.gleam:71 | `deployment.status` | partial (RootView.swift:542 shows name, platform, free scopes and state; no contradiction text, which needs an executor whose report disagrees with its declaration) | 3 |
| NS-11 | A down executor may still be chosen | view/create.gleam:511 | `sessions.create` | yes (a down executor is chosen with a warning, and the session is created on it) | 3 |
| NS-12 | Workspace select for an executor's registered names | view/create.gleam:852 | `deployment.status` node read | yes (NewSessionSheet.swift; `executor.workspaces` read from the node report, which the old decoder missed) | 2 |
| NS-13 | Typed registered workspace when none is known | view/create.gleam:899 | `sessions.create` | yes (RootView.swift:530) | 3 |
| NS-14 | Choose a model profile | view/new_session.gleam:116 | `sessions.create` | yes (NewSessionSheet.swift; profiles read from the daemon's loom.toml, local daemons only) | 2 |
| NS-15 | Choose the main model | view/new_session.gleam:666 | `sessions.create` | yes (NewSessionSheet.swift; models read from the daemon's loom.toml, local daemons only) | 2 |
| NS-16 | Shareable box | view/create.gleam:956 | `sessions.create` `domain_scope` | yes (NewSessionSheet.swift, `domain_scope: session_only`) | 2 |
| NS-17 | Optional session name with its default stated | view/create.gleam:380 | `sessions.create` | yes (NewSessionSheet.swift) | 3 |
| NS-18 | New session under a project heading | view/create.gleam:278 | `sessions.create` | code (a project heading's plus opens the form on that folder; the sidebar's rows and headings are not in the accessibility tree, and the Session menu's New Session in This Folder is proven) | 2 |
| NS-19 | Remembered folders with "Forget this folder" | view/folders.gleam:136 | in-process (`manager.forget_folder`) | yes (the picker's forget control on a recent row; a per-app list, since the daemon's forget is in-process) | 3 |
| NS-20 | Refusal words for each reason | creations.gleam:251 | `error` reply | yes (Refusal.unopened and Refusal.words give plain words for each code, unit tested; a_refused_creation_is_worded drives one refusal, an unregistered workspace, and finds no protocol text) | 2 |
| NS-21 | Created but message unsent: "Open the session" | view/new_session.gleam:1141 | local | yes (CreatedButUnsent keeps the form open with Open the session when a created session cannot open; Dispatch stays off so no second session is made) | 3 |
| NS-22 | Start on another orchestrator | view/new_session.gleam:617 | in-process (`ui_top.found`) | yes (through a direct connection to a second daemon, which the test points at the executor's daemon since the cluster has one orchestrator; the web's relayed start is not reproduced) | 3 |
| NS-23 | Worktree toggle beside the folder, off by default, local folders only; optional base; a folder that is not the top of a repository is named | view/new_session.gleam:916; creations.gleam:238 | `sessions.create` `worktree` | yes (WorktreeToggle and WorktreeBaseField in NewSessionSheet.swift, shown only for "This Mac" or the agent's own machine and not for an executor or pool; the base is behind a disclosure and judged by the daemon's own rule, `WorktreeWords.problem`; a local folder that is not the top of a primary checkout is named by `WorktreeWords.judge` before any request, and the daemon's `not_a_repository` has the same words; the_worktree_toggle_is_off_by_default_local_only_and_judges_the_folder) | 2 |
| NS-24 | A session in its own worktree is confirmed from the reply and shows its branch in the header and the sidebar tooltip | component.gleam:10216 | `sessions.create`, `sessions.list` `worktree` | yes (`SessionRecord.worktree` decodes `{base, branch}`; `createSession` throws `WorktreeNotHonoured` when a requested worktree is missing from the reply, and the app removes the unopened session and says the daemon is too old; the header's `placeLine` and the row's tooltip name `loom/<id>`; a_session_created_in_a_worktree_shows_its_branch_in_the_header_and_the_sidebar, which reports not run against a daemon without protocol-change/133) | 2 |

## Transcript

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| TR-01 | Live transcript from cuts and pushes | component.gleam:1673 | `subscribe`, `catch_up`, `snapshot_next`, `committed` | yes (SessionLane.swift:55; Conversation.swift:276) | 1 |
| TR-02 | Streaming answer in a live region | view/live.gleam:187 | `stream_delta` | yes (SessionScreen.swift:563) | 1 |
| TR-03 | Thinking row before anything streams, with elapsed time | view/live.gleam:174 | `op_transition`, `stream_delta` | yes (WorkingLine reads Thinking from the recorded input time; reasoning_is_live_then_settled) | 1 |
| TR-04 | Live reasoning row with a preview and expandable text | view/fold_row.gleam:189 | `stream_delta` | yes (LiveReasoning shows the newest line and opens to the text) | 1 |
| TR-05 | Generation rate, `tok/s` | view/heading.gleam:227 | `usage`, `op_transition` | yes (GenerationRate.swift; timed from the first streamed fragment to the usage reading, and read behind the context figure, ContextFigure.swift SessionFigures; generation_speed_is_timed_from_the_stream) | 2 |
| TR-06 | Markdown answers | markdown_view.gleam:248 | `entry` | yes (Markdown.swift alert and footnote blocks, Theme.swift; a mermaid fence draws as a diagram, see TR-08) | 1 |
| TR-07 | Code fences with syntax highlighting | code_view.gleam:67 | `entry` | code (Syntax.swift picks a lexical class for each token and Theme.swift colours it, unit tested; a colour is not in the accessibility tree, and a screen capture proves nothing on a locked screen) | 1 |
| TR-08 | Mermaid diagrams, source disclosure, Copy source, Expand | markdown_view.gleam:248; wc:mermaid.gleam:36 | `entry` | partial (DiagramView.swift draws a closed mermaid fence with the web view's own isolated renderer, with Show Source and Copy code, and a refused diagram shows the parser's message and its source; Expand is unbuilt; a_mermaid_block_draws_as_a_diagram) | 2 |
| TR-09 | Tables that scroll in their own box | markdown_view.gleam:295 | `entry` | yes (Theme.swift:328; the table's cells sit in a scroll area of their own, apart from the report around it) | 2 |
| TR-10 | Clickable links, validated before an anchor is drawn | wc:link.gleam:14 | `entry` | yes (LinkRule.swift applies the web page's rule; a refused address stays as its label and says it was not followed) | 2 |
| TR-11 | A turn's work folded behind one divider with figures | view/lane.gleam:1031 | `history_lineage` for fold steps | yes (Fold in Turns.swift; a_turn_folds_to_one_line_with_figures) | 1 |
| TR-12 | Failed count and "interrupted" on a divider | sv:turns.gleam:173 | `entry` | yes (Fold.isInterrupted, from an aborted response or a cancelled command; the failed count was already proven by a_turn_folds_to_one_line_with_figures) | 2 |
| TR-13 | Step rows with verb, subject and `+n −m` | view/fold_row.gleam:57; sv:step_words.gleam:121 | `entry` | yes (StepWords.of; a write shows +4, hunk counts for edits are unit tested) | 1 |
| TR-14 | Open a step for its full program and result | view/fold_row.gleam:57 | `entry` | yes (a step opens to its whole command or program and its result) | 1 |
| TR-15 | Running step with elapsed time from its record | view/fold_row.gleam:57 | `entry`, `tool_output` | yes (StepClock counts from the call record's time; the scenario watches the seconds move on a seven second command) | 2 |
| TR-16 | Failed step's plain sentence, then its remaining rows | view/lane.gleam:1638; sv:step_words.gleam:398 | `entry` | yes (StepWords.failure, then the raw result when the step opens) | 2 |
| TR-17 | Program card for `code_mode`: outcome, chips, calls, result | view/program_card.gleam:89 | `entry` | yes (ProgramCardView; the scripted model now runs a valid program, so the card shows its outcome, status, one proc.run call, the program and the result) | 2 |
| TR-18 | Settled reasoning: preview, line count, time, body | view/lane.gleam:1400 | `entry` | yes (ReasoningRow: preview, line count, time, body) | 1 |
| TR-19 | Summarizer's label on long reasoning | view/lane.gleam:1467 | `block_summaries`, `block_summary` | yes (SessionController.askForSummaries reads block_summaries for reasoning over 512 bytes and the label draws as Summarized; the cluster routes the summarize role to the scripted model) | 2 |
| TR-20 | A person's message with sender name and role | view/lane.gleam:713 | `entry`, `presence` | yes (SessionScreen.swift RowView names the sender once more than one person has written in the session; with one author no name is drawn, and the fixed word operator is dropped; a_message_names_its_sender_and_role) | 2 |
| TR-21 | Long message shortened with a toggle | view/lane.gleam:1341 | local | no (deliberate difference: the whole message is drawn, so no toggle is needed; a_long_message_is_drawn_whole) | 3 |
| TR-22 | Memory context as a closed row in the fold | sv:turns.gleam:213 | `entry` | yes (MemoryContext.swift, MemoryRow; the notes index the daemon attaches draws closed inside the turn's fold and opens to its text) | 2 |
| TR-23 | Spawned line for a sub-agent | view/lane.gleam:780 | `entry` | yes (SpawnedLine; the scripted model starts a subagent with agent_spawn) | 2 |
| TR-24 | Sub-agent result line, opening to the report | view/lane.gleam:1550 | `entry` | yes (AgentReportLine; agent_wait returns the child's report and the line opens to it) | 2 |
| TR-25 | Peer message card with session, strand and receipt | view/lane.gleam:834 | `entry` | yes (PeerCard: the sender's name, strand and the daemon's origin check, over the message; two sessions linked with peers.link and a scripted peer_send) | 2 |
| TR-26 | Reply to a peer, which drafts the reply | view/lane.gleam:935 | local, then `prompt` | yes (PeerCard Reply to Peer drafts an answer in the composer and sends nothing) | 2 |
| TR-27 | Open the peer's session | view/lane.gleam:956 | local; `ui.link` equivalent | yes (PeerCard Open goes to the sender's session when this app holds it) | 2 |
| TR-28 | Sibling strand's message card | view/lane.gleam:850 | `entry` | yes (StrandFraming removes the Agency's head and foot, and a spawn brief's result contract draws apart in SiblingCard) | 2 |
| TR-29 | Decided approval row in the lane | sv:decisions.gleam:89 | `escalations_decided` | yes (`escalations_decided` rows placed by sequence; a_decided_approval_stays_in_the_lane) | 2 |
| TR-30 | Cache miss row | sv:turns.gleam:351 | `usage` | yes (CacheWatch.detect in Conversation.rows; a 61 second pause, then a request that re-reads 12,000 cached tokens) | 3 |
| TR-31 | Delivered advisor nudge row | sv:turns.gleam:324 | `entry` | yes (AdvisorFrame reads advice, nudge, continuation and feed frames; the scripted advisor answers a feed with an advise nudge, and the primary's transcript labels the delivery) | 3 |
| TR-32 | Compaction, branch and oversized notices | sv:transcript_lines.gleam:2672 | `entry` | yes (the compaction row is proven through /compact; the branch and oversized notices by unit test, since the cluster makes neither) | 2 |
| TR-33 | Provider failure and Stopped rows | sv:transcript_lines.gleam:35 | `entry` | yes (a stopped run leaves a Stopped row; the provider's own error is shown as before) | 2 |
| TR-34 | Load older, by turns | view/lane.gleam:566 | `history_lineage` | yes (`history_lineage` paging until a whole turn arrives, older_turns_page_in) | 1 |
| TR-35 | Beginning-of-conversation and loading words | view/lane.gleam:556 | local | yes (Beginning of the conversation) | 3 |
| TR-36 | Frozen historical browsing, with return to latest | component.gleam:6717 | `history` | no (the app has Load Older Turns; a frozen view of an earlier point in the history is unbuilt) | 2 |
| TR-37 | Follow the tail, keep place when scrolled, Jump to latest | view/lane.gleam:210; wc:follow.gleam:3 | local | yes (SessionScreen.swift:221 and :233; a reader scrolled above the tail gets a Latest control, and a reader above the tail gets a Latest control; pressing it animates, so its return is checked only on an unlocked screen) | 1 |
| TR-38 | Keep the reader's place per strand | wc:follow_rule.gleam:428 | local | no (one scroll position is kept for the transcript; keeping a place per strand needs a display to verify and is unbuilt) | 2 |
| TR-39 | Images in user messages and tool results | view/lane.gleam:1606; image.gleam:77 | `/ui/.../image` route | yes (PictureStrip draws images from a sent message and from a tool result, only when the bytes match the declared type; a press opens one over the window beside its chat, PJ-24) | 2 |
| TR-40 | Large result: View full result, page through, Download | tool_result.gleam:36 | `/ui/.../result` route | no (the app already holds the whole result in its step, so the paged viewer and download are unbuilt) | 3 |
| TR-41 | Queued and steered inputs under the live region | view/live.gleam:98 | `pending_inputs` in metadata | yes (held inputs under the live region) | 1 |
| TR-42 | Timeline dots and tags that focus a strand | view/lane.gleam:640; wc:shell_rule.gleam:1035 | local | no (the web page's timeline row is unbuilt; the strand picker and cards focus a strand) | 3 |
| TR-43 | Observer page is read-only | view/shell.gleam:71 | role in `snapshot_begin` | code (the editor, answer buttons and menu commands go for a role of observer, SessionController.isObserver; the scenario forces the role with a debug command because the cluster has only the owner's attachment, so the daemon granting that role is not exercised) | 2 |

## Composer and slash commands

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| CO-01 | Send when idle | operator_page.gleam:1138 | `prompt` | yes (SessionScreen.swift:754) | 1 |
| CO-02 | Steer when busy | operator_page.gleam:1141 | `steer` | yes (AppModel.swift:681; a steer is in the transcript at once and is not held in the pending list) | 1 |
| CO-03 | Queue when busy, runs after the turn | operator_page.gleam:1140 | `prompt` (held by the daemon) | yes (ComposerModel.swift submit queues with `prompt` when busy; return_queues_and_the_chord_steers) | 1 |
| CO-04 | Send key: Command or Control with Enter | wc:composer_rule.gleam:356 | local | yes (ComposerViews.swift: Return queues or sends, ⌘↩ steers or sends; idle_composer_sends_with_return_or_the_chord) | 1 |
| CO-05 | Slash command list as the draft grows | wc:composer_rule.gleam:361; completion.gleam:39 | local | yes (SlashCommand.swift; CommandList in ComposerViews.swift; the_command_list_follows_the_draft) | 1 |
| CO-06 | Argument rows for effort, goal, model and profile | sv:command.gleam:305; completion.gleam:106 | local | yes (effort levels and model names proven; goal words and profile names are unit tested) | 2 |
| CO-07 | Addressed strand shown above the editor | operator_page.gleam:1066 | local | yes (ComposerViews.swift To line above the editor; the_composer_says_whom_it_addresses_and_who_it_is) | 2 |
| CO-08 | Busy mark and hint | operator_page.gleam:950 | local | yes (the composer swaps Send for a Stop control while the run is busy; the placeholder hint is not in the accessibility tree) | 1 |
| CO-09 | Notice line after a command | operator_page.gleam:1164; sv:notice_words.gleam:35 | reply outcome | yes (ComposerModel.Notice; schedules_list_and_retire, a_refused_draft_returns_to_the_editor) | 2 |
| CO-10 | Who the page acts as, `Owner · operator` | operator_page.gleam:1093 | `snapshot_begin` | yes (ComposerFigures.swift SessionController.who, shown only when the role is not owner; the_composer_says_whom_it_addresses_and_who_it_is) | 3 |
| CO-11 | Cache outlook of the addressed strand | operator_page.gleam:1108 | `usage` | yes (CacheWatch.swift, ComposerFigures.swift CacheOutlookFigure; the label counts idle time only, because the OpenAI dialect never reports a one-hour write and the web page's countdown needs one) | 2 |
| CO-12 | Sent draft as a pending line until taken | wc:pending_rule.gleam:126 | local | yes (DraftLedger; a pending line shows until the daemon takes the draft, a_refused_draft_returns_to_the_editor) | 2 |
| CO-13 | Refused draft restored to the editor | wc:pending_rule.gleam:148 | error reply | yes (a refused draft returns to the editor with the daemon's words) | 2 |
| CO-14 | Returned prompt put back in the editor | operator_page.gleam:1050 | returned draft event | yes (ComposerModel.restoreReturned; the scenario queues a prompt, drains the orchestrator with daemon.shutdown and finds the text in the editor, then starts the orchestrator again) | 2 |
| CO-15 | Attach images by button, paste or drop, with chips and limits | operator_page.gleam:975; wc:attach.gleam:96 | `prompt_content` | yes (paste proven through the real `paste:`; the Attach button and drop share `ComposerModel.attach`; prompt_content) | 2 |
| CO-16 | Submit disabled when empty | wc:composer_rule.gleam:384 | local | yes (the Send control is disabled with an empty draft) | 3 |
| CO-17 | `/compact` | sv:command.gleam:556 | `compact` | yes (typed /compact on a conversation with two replies cuts it and leaves the compaction row; the cluster starts with LOOM_COMPACTION_KEEP_RECENT=100 so a short scripted run has something to cut) | 2 |
| CO-18 | `/abort` | sv:command.gleam:557 | `abort` | yes (equivalent Stop button and key, SessionScreen.swift:693 and :723) | 1 |
| CO-19 | `/steer <text>` | sv:command.gleam:596 | `steer` | yes (typed `/steer`, typed_queue_and_steer_commands) | 2 |
| CO-20 | `/queue <text>` | sv:command.gleam:598 | `follow_up` | yes (`/queue` sends `follow_up`) | 2 |
| CO-21 | `/model <name>` | sv:command.gleam:564 | `set_config` `model_name` | yes (`/model <name>` sends `set_config`; the_command_list_follows_the_draft) | 1 |
| CO-22 | `/effort <level>` | sv:command.gleam:593 | `set_config` `thinking_level` | yes (`/effort <level>` sends `set_config` `thinking_level`) | 2 |
| CO-23 | `/profile`, `/model-profile` show | sv:command.gleam:566 | `profile_get` | yes (`/profile` shows the profile and the names available) | 2 |
| CO-24 | `/profile <name>`, `/profile default` | sv:command.gleam:567 | `profile_set` | yes (/profile lists review, /profile review moves the session and it returns to /profile default) | 2 |
| CO-25 | `/fork <name>` | sv:command.gleam:591 | `fork` | yes (`/fork`; fork_makes_a_strand_and_escape_returns) | 2 |
| CO-26 | `/goal <objective>`, `--budget` | sv:command.gleam:595 | `goal_set` | yes (`/goal [--budget N] <objective>`; the dev cluster now routes an advisor) | 2 |
| CO-27 | `/goal check [command]` | sv:command.gleam:692 | `goal_check` | yes (`/goal check`) | 3 |
| CO-28 | `/goal clear` | sv:command.gleam:677 | `goal_clear` | yes (`/goal clear`) | 2 |
| CO-29 | `/goal pause` | sv:command.gleam:678 | `goal_pause` | yes (`/goal pause`) | 2 |
| CO-30 | `/goal resume` | sv:command.gleam:679 | `goal_resume` | yes (`/goal resume`) | 2 |
| CO-31 | `/schedules` | sv:command.gleam:522 | `schedules` | yes (`/schedules`) | 2 |
| CO-32 | `/unschedule <name> [target]` | sv:command.gleam:600 | `schedule_cancel` | yes (typed /unschedule retires a schedule the agent created) | 3 |
| CO-33 | `/approvals [id]` | sv:command.gleam:532 | `escalations_get`, `escalations_decided` | yes (Decision.ledgerWords in ApprovalWords.swift; lists the ledger and one id) | 3 |
| CO-34 | `/approve <id>` | sv:command.gleam:585 | `approve` | yes (ComposerModel.swift .approve, matched by id prefix) | 3 |
| CO-35 | `/deny <id>` | sv:command.gleam:587 | `deny` | yes (ComposerModel.swift .deny; an id that matches nothing is refused in words) | 3 |
| CO-36 | `/btw <question>` | sv:command.gleam:550 | `btw` | yes (`/btw <question>` opens a side panel and the answer fills it) | 2 |
| CO-37 | `/btw`, `/btw refresh`, `/btw clear`, `/btw cancel`, `/btw close` | sv:command.gleam:541 | `btw`; close is local | yes (ask, refresh, clear, cancel and close each exercised by typed commands) | 3 |
| CO-38 | `/peek <child>`, `/peek close` | sv:command.gleam:547 | `child_history` | code (ComposerModel handles typed /peek and /peek close; the cluster has one orchestrator, so no remote child exists to read) | 2 |
| CO-39 | `/clear`, clears this client's transcript | sv:command.gleam:560 | local | yes (SessionController.clearTranscript hides rows through the newest sequence; the session keeps them) | 3 |
| CO-40 | Skill slash command as a prompt | sv:command.gleam:897 | `prompt` | no (the web page loads no skill list and refuses these as unknown, and the app refuses them the same way, so there is nothing to carry over) | 3 |
| CO-41 | `/machine <name> <workspace>`, `/machine off` | sv:command.gleam:592 | `set_config` `machine` | code (SlashCommand.machine, unit tested; no scenario, because the dev cluster has no executor to attach) | 2 |
| CM-12 | New line in the draft with Shift-Return or Option-Return; Return alone still sends | wc:composer_rule.gleam:286 | local | yes (ComposerViews.swift inserts the line at the caret in the field's editor; shift_return_adds_a_line_and_return_sends) | 2 |

## Approvals

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| AP-01 | Pending card in a region above the composer | operator_page.gleam:712 | escalation cells in metadata | yes (SessionScreen.swift:633) | 1 |
| AP-02 | Who asks and what for, in a sentence | operator_page.gleam:779 | metadata | yes (SessionScreen.swift ApprovalCard, ApprovalWords.swift) | 1 |
| AP-03 | Literal action and authority lists | operator_page.gleam:803 | metadata | yes (SessionScreen.swift:781 and :821) | 1 |
| AP-04 | Deny, naming the tool | operator_page.gleam:775 | `deny` | partial (Deny works, SessionScreen.swift:854; the label names no tool) | 1 |
| AP-05 | Allow once, naming the tool | operator_page.gleam:819 | `approve` | partial (Allow works, SessionScreen.swift:857; the label names no tool) | 1 |
| AP-06 | Allow for this session, on the owner's page where eligible | operator_page.gleam:874 | `approve` `scope` | yes (SessionScreen.swift ApprovalButtons; Escalation.canRemember now includes the exact-action wall grant, proven by unit test since the cluster cannot raise one) | 2 |
| AP-07 | Grants outside the ceiling, listed with their reason | operator_page.gleam:844 | `remote-escalation` cells | code (SessionScreen.swift:802; a remote child's request needs a second orchestrator, which the cluster lacks) | 3 |
| AP-08 | "Cannot be approved from the page" with its reason | operator_page.gleam:830 | metadata | code (the cluster raises only grants the app can translate, so the count of untranslatable ones is covered by unit tests only) | 3 |
| AP-09 | 600 ms arming delay on a new card | operator_page.gleam:793 | local | yes (SessionScreen.swift ApprovalCard arms after 600 ms; the driver will not press a disabled control) | 2 |
| AP-10 | Remote child's request | sv:approval.gleam:97 | `remote-escalation` cells | code (Conversation.swift remote-escalation cells; needs a second orchestrator) | 3 |
| AP-11 | No key acts inside the approval region | wc:shell_rule.gleam:922 | local | no (deliberate difference: the web page removes keys from the approval region, and the app keeps Allow and Deny shortcuts in the Session menu, so a person can answer without the pointer) | 3 |
| AP-12 | Answer a stale record is refused locally, with words | component.gleam:4422 | local | yes (SessionController.isCurrent refuses an answer for a record that moved; the scenario sends a copy one sequence behind and the request stays pending) | 2 |

## Strands and agents

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| ST-01 | Strand cards with name and one status line | view/strip.gleam:272; sv:strand_card.gleam:50 | metadata | yes (StrandsPane.swift, StrandLine.swift) | 1 |
| ST-02 | Focus a strand from its card | view/strip.gleam:457 | local | yes (StrandsPane.swift card focus) | 1 |
| ST-03 | Cache ring or avatar on a card | view/strip.gleam:491 | `usage` | no (the card has no cache ring; the outlook is shown for the addressed strand only, see CO-11) | 3 |
| ST-04 | Needs-approval badge on the Strands tab | wc:shell_rule.gleam:647 | metadata | yes (SessionInspector tab title carries the count) | 2 |
| ST-05 | Settled strands in a closed group, how each ended | view/strip.gleam:350 | metadata | yes (StrandsPane.swift Settled group; main is never settled) | 2 |
| ST-06 | Strand detail: task, model, context, cache, running, recent tools | view/strand_detail.gleam:86 | metadata | yes (StrandsPane.swift StrandDetail: task, model, context, running, recent tools; no cache figure) | 2 |
| ST-07 | Breadcrumb "All strands", with Esc | view/crumb.gleam:61 | local | yes (StrandsPane All Strands button and Escape) | 2 |
| ST-08 | Remote child card with orchestrator and seen age | view/strip.gleam:400 | `remote_children` | code (SessionScreen.swift RemoteChildRow; needs a second orchestrator) | 3 |
| ST-09 | Peek at a remote child's transcript | view/peek.gleam:49 | `child_history` | code (ChildPeekSheet requests the first page only; needs a second orchestrator) | 3 |
| ST-10 | Model on a card when it differs from main | view/strip.gleam:410 | metadata | yes (the card's accessibility value names a model that differs from main's) | 3 |
| ST-11 | Todo board in the dock | view/todo_panel.gleam:153 | `notes` seed, `entry` | yes (TodoDock.swift, TodoBoard.swift) | 1 |
| ST-12 | Reviewer band | view/todo_panel.gleam:82; sv:reviewer_status.gleam:225 | metadata | no (no reviewer band; the advisor's reviews are readable on its strand) | 3 |
| ST-13 | Advisor's pending nudges | view/nudges.gleam:66 | `advisor_pending`† | no (the pending nudge queue, advisor_pending, is not read; a delivered nudge draws as TR-31) | 2 |
| ST-14 | Advisor's settled commentary | view/commentary.gleam:87 | `entry` | no (the advisor's commentary is readable on its own strand and has no summary on the primary's lane) | 2 |
| ST-15 | Fork the strand from a form | view/controls.gleam:76 | `fork` | yes (StrandsPane.swift ForkForm) | 2 |
| ST-16 | Compose to the focused strand | component.gleam:6549 | `prompt`, `steer` | yes (AppModel.swift send follows focusedStrand) | 1 |

## Goals

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| GO-01 | Goal row with status and spend | view/session_tab.gleam:173; sv:goal_view.gleam:563 | `goal_get`, `goal_changed` | yes (GoalControls.swift GoalSection) | 2 |
| GO-02 | Dock goal line while active or paused | view/controls.gleam:113 | `goal_get` | yes (GoalControls.swift GoalDock) | 2 |
| GO-03 | Pause button | operator_page.gleam:623 | `goal_pause` | yes (GoalControls.swift GoalDock) | 2 |
| GO-04 | Resume button | operator_page.gleam:624 | `goal_resume` | yes (GoalControls.swift GoalDock) | 2 |
| GO-05 | Clear button | operator_page.gleam:625 | `goal_clear` | yes (GoalControls.swift GoalDock, asks first) | 2 |
| GO-06 | "No goal is pinned" guidance | view/controls.gleam:142 | local | yes (GoalControls.swift GoalSection, with a form to pin one) | 3 |

## Proposals and evolution

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| PV-01 | Proposals review list, rule or config, with the change | view/proposals.gleam:78 | `proposals_get`, `proposals_changed` | yes (ProposalsPanel.swift ProposalsSection) | 2 |
| PV-02 | Pending proposal card in the dock | view/proposals.gleam:363 | `proposals_get` | yes (PanelDock.swift, ProposalsPanel.swift ProposalCard) | 2 |
| PV-03 | Approve a proposal, after a question | view/proposals.gleam:311 | `proposal_decide` | yes (ProposalsPanel.swift, asks first) | 2 |
| PV-04 | Reject a proposal | view/proposals.gleam:279 | `proposal_decide` | yes (ProposalsPanel.swift) | 2 |
| PV-05 | Count of proposals on the Session tab | wc:shell.gleam:263 | `proposals_changed` | yes (ProposalsPanel.swift section count) | 3 |
| PV-06 | Evolution tab, Read again | view/evolution.gleam:150 | `evolution` `board`; `evolution_changed` | code (EvolutionPane.swift Read Again, in the Session tab's Evolution section, which is drawn only when the board has candidates, publications or history; the scripted cluster produces none) | 3 |
| PV-07 | Live generation per surface | view/evolution.gleam:230 | `evolution` `board` | code (EvolutionPane.swift Published section; the scripted cluster produces no candidates) | 3 |
| PV-08 | Candidates with description, facts, evidence and approval | view/evolution.gleam:344 | `evolution` `board` | code (EvolutionPane.swift candidate cards; the scripted cluster produces no candidates) | 3 |
| PV-09 | Approve or revoke, after a question | view/evolution.gleam:638 | `evolution` `approve`, `revoke` | code (EvolutionPane.swift Approve and Revoke, each asks first; no candidates to try them on) | 3 |
| PV-10 | Select a candidate, with a staging line | view/evolution.gleam:551 | `evolution` `select`, `status` | no (needs a candidate to select, and the scripted cluster cannot produce one; the arguments of `select` and `status` are not in the protocol doc) | 3 |
| PV-11 | Roll back, with a reason | view/evolution.gleam:759 | `evolution` `rollback` | no (same limit as PV-10: no candidate to roll back, and `rollback` is not specified in the protocol doc) | 3 |
| PV-12 | History section | view/evolution.gleam:844 | `evolution` `board` | code (EvolutionPane.swift History section; no decisions to list) | 3 |
| PV-13 | Read core status | view/evolution.gleam:940 | `evolution` `core_status` | yes (CoreStatusSection at the end of the Session tab, behind Daemon core; evolution_tab_reads_the_board_and_core) | 3 |
| PV-14 | Evolution count on its tab | wc:shell_rule.gleam:472 | `evolution` `board` | no (the count is drawn in the pane header only; a count on the tab needs the board read before the tab opens, and no candidate exists in the cluster to show one) | 3 |

## Memory

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| ME-01 | Memory overview: tiles, what the session receives, notes, rules and queue, on the owner's page | view/memory.gleam:40 | `memory_get` | yes (SessionExtras.swift MemorySection, without the tiles) | 3 |

## Notes

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| NO-01 | Notes tab for the focused strand | view/notes.gleam:45 | `notes` | yes (NotesPane.swift, a section of the Session tab) | 2 |
| NO-02 | Refresh | view/notes.gleam:60 | `notes` | yes (NotesPane.swift) | 3 |
| NO-03 | Search keys and values | view/notes.gleam:78 | local | code (NotesPane.swift filters by the search text; the scenario shows the field but never types into it) | 2 |
| NO-04 | Open a note, go back | view/notes.gleam:157; view/notes.gleam:220 | local | yes (NotesPane.swift) | 2 |
| NO-05 | Readable or Raw view of a note | view/notes.gleam:242 | local | yes (NotesPane.swift) | 3 |

## Schedules

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| SC-01 | List schedules, as a command answer | sv:commands.gleam:627 | `schedules` | yes (SessionExtras.swift SchedulesSection) | 2 |
| SC-02 | Retire a schedule | sv:commands.gleam:637 | `schedule_cancel` | yes (SessionExtras.swift SchedulesSection, asks first) | 3 |

The web page has no schedule surface beyond these two commands.

## Jobs

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| JO-01 | Live jobs on the Session tab, refreshed on a timer | view/session_tab.gleam:174; sv:session_summary.gleam:107 | `live_jobs` | yes (SessionExtras.swift JobsSection, every 5 s while the tab is open) | 2 |
| JO-02 | "not read yet" and "at last refresh" wording | view/session_tab.gleam:296 | local | yes (SessionExtras.swift JobsSection) | 3 |

## Queue

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| QU-01 | Held input row with excerpt and words | view/queue_input.gleam:96 | `pending_inputs` | yes (a held input row with its text and a word for its kind) | 1 |
| QU-02 | Open a held input to edit it | view/queue_input.gleam:316 | `queued_input` | yes (`queued_input` loads the full text into an inline editor) | 2 |
| QU-03 | Save the edit at its revision | view/queue_input.gleam:348 | `edit_queued_input` | yes (`edit_queued_input` at the revision) | 2 |
| QU-04 | Remove a held input | view/queue_input.gleam:388 | `remove_queued_input` | yes (`remove_queued_input` at the revision) | 2 |

## Context

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| CX-01 | `ctx ~41%` figure in the top bar | view/heading.gleam:155 | `context` | yes (ContextFigure.swift) | 1 |
| CX-02 | Breakdown: stacked bar, basis words, tokens to auto-compact | view/context_breakdown.gleam:349 | `context` | yes (ContextFigure.swift ContextPanel) | 2 |
| CX-03 | What is in the context, an item list | view/context_breakdown.gleam:491 | `context` | code (the inventory disclosure is an AXDisclosureTriangle, which the driver can now press; opening it hides the breakdown's Compact Now button, so a scenario for it has to run after the compact check and none has been run) | 3 |
| CX-04 | Refresh | view/context_breakdown.gleam:194 | `context` | yes (ContextFigure.swift) | 3 |
| CX-05 | Compact now | view/context_breakdown.gleam:205 | `compact` | yes (ContextFigure.swift; a short session answers Nothing to compact yet) | 2 |
| CX-06 | Children on other orchestrators, their spend | view/context_breakdown.gleam:153 | `remote_usage` in snapshot | code (ContextFigure.swift lists remote_usage; needs a child on a second orchestrator) | 3 |
| CX-07 | Dismiss on an outside press or Escape | wc:dismiss_rule.gleam:100 | local | yes (the popover closes on Escape) | 3 |

## Worktree and diffs

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| WT-01 | Changes tab reads the workspace, refreshing after tool results | cd:ui_socket.gleam:3764 | `worktree_diff` | yes (SessionScreen.swift:1057) | 1 |
| WT-02 | Title, file count and per-file counts | view/worktree.gleam:82; view/worktree.gleam:150 | `worktree_diff` | yes (SessionScreen.swift:1018 and :1082) | 1 |
| WT-03 | One red and green diff per file | view/diff.gleam:38; view/worktree.gleam:127 | `worktree_diff` | code (Theme.swift:438 and Diff.swift draw a patch with full red and green lines, which a step's diff shares; no scenario has read a diff in the Changes tab, which a locked screen does not lay out) | 1 |
| WT-04 | File status words | view/worktree.gleam:180 | `worktree_diff` | yes (SessionScreen.swift FileChange) | 3 |
| WT-05 | Committed in this session | view/worktree.gleam:65 | `worktree_diff` | yes (SessionScreen.swift ChangesPane) | 2 |
| WT-06 | Omitted files and the diff-cut note | view/worktree.gleam:73; view/worktree.gleam:134 | `worktree_diff` | code (SessionScreen.swift draws the omitted-files count and the diff-cut note from `omitted` and `extent`; no scripted diff is large enough to be cut) | 3 |
| WT-07 | Edit board from this session's edits, as a fallback | view/changes.gleam:178; sv:changes_view.gleam:217 | `entry` | no (the Changes tab shows the failure with no board of this session's edits as a fallback) | 2 |
| WT-08 | Edit diffs in a step | view/diff.gleam:52 | `entry` | yes (TranscriptViews.swift: an opened write shows its lines as a patch, a plus mark for each line added) | 1 |
| WT-09 | Read refused or failed, one sentence | view/changes.gleam:240 | `worktree_diff` | code (the Changes tab draws the daemon's message for a failed read; a scenario on a folder that is not a repository could not open the inspector and was not kept, so the row is unproven) | 3 |
| WT-10 | Trace tab: programs, state, result, calls, budget | view/trace.gleam:62; view/trace.gleam:96 | `entry` | code (TracePane.swift, TraceBoard.swift, on the Programs tab; the test cluster has no code-mode toolchain, so only the empty state is shown) | 2 |

## Permissions

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| PE-01 | List what the session remembers | view/remembered.gleam:65 | `permissions` | yes (SessionExtras.swift RememberedSection) | 2 |
| PE-02 | Forget, with a question | view/remembered.gleam:184; view/remembered.gleam:242 | `permission_forget` | yes (SessionExtras.swift RememberedSection, asks first) | 2 |
| PE-03 | Which ended sign-in each permission came from | component.gleam:1340 | in-process | partial (RememberedBoard.swift names who approved and the credential fingerprint, not whether that sign-in has ended; the cluster has no ended sign-in) | 3 |

## Members and sharing

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| SH-01 | Viewers of the session, with roles | view/session_tab.gleam:171; sv:session_summary.gleam:132 | `presence` | code (SessionScreen.swift Session tab lists viewers from presence; the scenario needs an unlocked screen and a second viewer) | 2 |
| SH-02 | Invite as observer or operator | view/share.gleam:289 | `sessions.invite` | yes (SharingSheet.swift; the owner invites by name and role) | 2 |
| SH-03 | Invitation handover: address, token, command, with copy | view/share.gleam:326; view/share.gleam:384 | `sessions.invite` | yes (SharingSheet.swift HandoverView: address, command, token, copy buttons; the command never carries the token) | 2 |
| SH-04 | Hide the token | view/share.gleam:360 | local | yes (SharingSheet.swift HandoverView) | 3 |
| SH-05 | Make a private session shareable, with a question | view/share.gleam:164; view/share.gleam:179 | `sessions.isolate` | yes (SharingSheet.swift; stops, isolates and reopens a running session, because the daemon refuses to isolate a live runtime) | 3 |
| SH-06 | Rename the session from its page | view/rename.gleam:147 | `sessions.rename`† | yes (SessionActions.swift RenameSheet, Session menu) | 2 |
| SH-07 | Accept an invitation with a claim form | page.gleam:761 | `credentials.claim` | yes (the Connect a Daemon sheet takes a claim token: Claim draws a credential, keeps it, binds its digest on `/v2/claim`, and connects as the invited person; an_invitation_is_accepted_with_its_claim) | 3 |

## Credentials and sign-ins

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| CR-01 | Your name, and change it | view/your_name.gleam:72; view/your_name.gleam:107 | `principals.rename` | yes (PeopleSheet.swift, Go menu People…) | 3 |
| CR-02 | People list on the admin page | view/admin_people.gleam:135 | `principals.list` | yes (PeopleSheet.swift) | 3 |
| CR-03 | Rotate a person's credential | view/admin_people.gleam:277 | `credentials.rotate` | yes (PeopleSheet.swift, after a question) | 3 |
| CR-04 | Revoke a person's access, two steps | view/admin_people.gleam:289 | `credentials.revoke` | yes (PeopleSheet.swift, after a question) | 3 |
| CR-05 | Rename a person | view/admin_people.gleam:214 | `principals.rename` | yes (PeopleSheet.swift) | 3 |
| CR-06 | A person's sign-ins, and revoke one | view/admin_people.gleam:330 | `credentials.signins`, `credentials.revoke_login` | code (PeopleSheet.swift lists a person's browser sign-ins and revokes one; the cluster has no browser login) | 3 |
| CR-07 | Claim shown once beside the action | view/admin_claim.gleam:108 | `sessions.invite`, `credentials.rotate` | yes (SharingSheet.swift HandoverView, shared by invite and rotate) | 3 |
| CR-08 | Session members, set role and revoke membership | view/admin_sessions.gleam:222; grants.gleam:219 | `sessions.members`, `sessions.set_role`, `sessions.revoke` | yes (SharingSheet.swift sets a role and removes a member, after a question) | 3 |
| CR-09 | Invitation form with name and role | view/admin_sessions.gleam:491 | `sessions.invite` | yes (SharingSheet.swift) | 3 |
| CR-10 | Make shareable from the admin page | view/admin_sessions.gleam:301 | `sessions.isolate` | yes (SharingSheet.swift) | 3 |
| CR-11 | Grant allowance spent, with the time a place frees | admin.gleam:888; wc:time_rule.gleam:49 | `error` details | no (the daemon's `error` details for a spent grant allowance cannot be provoked in the cluster, so the words and time could not be checked) | 3 |

## Machines and deployment

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| MA-01 | Deployment section, summary line | view/admin_machines.gleam:155 | `deployment.status` | yes (MachinesView.swift:44) | 3 |
| MA-02 | Machines grouped by role | view/admin_machines.gleam:127 | `deployment.status` | yes (MachinesView.swift groups orchestrators, executors and pools) | 3 |
| MA-03 | Row facts and "not linked from here" | view/admin_machines.gleam:391 | `deployment.status` | yes (MachinesView says Not linked from here once the executor is killed) | 3 |
| MA-04 | Pools | view/admin_machines.gleam:554 | `deployment.status` | yes (MachinesView.swift PoolsGroup) | 3 |
| MA-05 | Machine page tab: Overview | view/admin_machine.gleam:191; machines.gleam:551 | `deployment.status` `node` | yes (MachineDetailSheet.swift overview, declaration and ledger) | 3 |
| MA-06 | Machine page tab: Sessions | view/admin_machine.gleam:428; view/admin_machine.gleam:539 | `deployment.status`, `sessions.elsewhere` | yes (MachineDetailSheet.swift lists the sessions that depend on the machine) | 3 |
| MA-07 | Machine page tab: Access, ledger standing | view/admin_machine.gleam:663 | `ledger.status`, `ledger.entries` | no (`ledger.status` and `ledger.entries` answer only on a deployment run from a membership ledger; the scripted cluster is a static deployment) | 3 |
| MA-08 | Copy enroll, renew and revoke commands | view/admin_machine.gleam:681; view/admin_machine.gleam:689; view/admin_machine.gleam:749 | none, the operator runs them | yes (MachineDetailSheet.swift prints the renew, revoke and enroll commands; the app runs none) | 3 |
| MA-09 | Scopes tab: counts and scopes that block a reopen | view/admin_machine.gleam:901 | `deployment.status` | code (MachineDetailSheet.swift shows scope counts and each scope that did not close cleanly; no scope is left unclean, and the script cannot restart the executor after a kill) | 3 |
| MA-10 | Copy the release-scope command | view/admin_machine.gleam:777 | none, the operator runs it | code (MachineDetailSheet.swift prints `loomd executor release <session>` for each unclean scope; none exists) | 3 |
| MA-11 | Show a machine's sessions in the sidebar | admin.gleam:1399 | local | yes (the Machine segment filters the sidebar to one machine's sessions) | 3 |
| MA-12 | Admin page Machines and People parts | admin.gleam:1305 | local | yes (Machines only: MachinesView.swift:9; people are in CR rows) | 3 |
| MA-13 | Placement strip: "Agent on", "Commands on" | view/placement.gleam:42 | `sessions.list` | yes (SessionScreen.swift:102 and :1155) | 2 |
| MA-14 | "Runs on" in the Session tab | view/session_tab.gleam:170 | `sessions.list` | code (SessionScreen.swift:1158 draws the line on the Session tab; that tab is not laid out on a locked screen, and no scenario has read it) | 3 |
| MA-15 | Daemon's name in the sidebar | view/sidebar.gleam:541 | `sessions.list` | yes (RootView.swift:341, the sidebar foot names each daemon by its label once two are connected; with one it counts slots) | 3 |

## Moves

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| MV-01 | Move: list eligible and ineligible destinations | view/home_table.gleam:958; sv:move_candidates.gleam:121 | in-process (`deployment.candidates`) | code (MoveSheet.swift lists orchestrators with the first reason each cannot take the session; the cluster has one orchestrator, so the sheet says there is nowhere to move it) | 3 |
| MV-02 | Move: confirm in the row | view/home_table.gleam:888 | `sessions.move` | code (MoveSheet.swift sends sessions.move; needs a second orchestrator) | 3 |
| MV-03 | Move disabled with a reason for a session with no executor | view/home_table.gleam:774 | local | yes (MoveSheet.swift) | 3 |
| MV-04 | "Moving to" shown on a row | view/home_table.gleam:1094 | `sessions.list` | code (RootView.swift draws Moving to on a row; no move can be started without a second orchestrator) | 3 |
| MV-05 | Moves on a machine page, and Abandon with a question | view/admin_machine.gleam:942; view/admin_machine.gleam:1021 | in-process (`server.abandon_move`) | code (MoveSheet.swift abandons from the session's move sheet; no move can be in flight) | 3 |

## Peers

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| PL-01 | Peer links of the strand | view/peer_links.gleam:74 | `peers.inspect` | yes (PeerLinksSheet.swift, Session menu Peer Links…) | 3 |
| PL-02 | Link: pick session, strand, wake and both directions | view/peer_links.gleam:318; view/peer_links.gleam:354 | `peers.link` | yes (PeerLinksSheet.swift; picks a running session on the same daemon, a strand and a wake setting) | 3 |
| PL-03 | Unlink, naming which directions | view/peer_links.gleam:167; view/peer_links.gleam:406 | `peers.unlink` | yes (PeerLinksSheet.swift, after a question; unlinks outgoing links) | 3 |

## Other orchestrators

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| EL-01 | Sessions grouped by other orchestrators | view/elsewhere.gleam:154 | `sessions.elsewhere` | code (MachinesView.swift:196; needs a second orchestrator, which the scripted static cluster cannot link) | 3 |
| EL-02 | "No answer in time", distinct from no sessions | view/elsewhere.gleam:186 | `sessions.elsewhere` | code (MachinesView.swift:217; same limit) | 3 |
| EL-03 | Where: launch command with a copy box | view/elsewhere.gleam:232; sv:launch_words.gleam:36 | local | code (MachinesView draws LaunchWords.line with a copy button for each session another orchestrator holds, unit tested; the cluster has no second orchestrator, which needs a ledger deployment to link) | 3 |
| EL-04 | Show more | view/elsewhere.gleam:296 | `sessions.elsewhere` `after` | partial (MachinesView.swift:234 says more exist; no Show more, and no second orchestrator to page) | 3 |
| EL-05 | Strip on the owner's home | view/elsewhere.gleam:111 | `sessions.elsewhere` | code (Now states how many sessions other orchestrators hold and links to Machines; same limit) | 3 |
| EL-06 | Sidebar section "On <orchestrator>", opening a relayed page | view/sidebar.gleam:424; view/sidebar.gleam:472 | in-process (`ui_top`) | partial (AppModel.swift merges sessions from daemons connected directly; a relayed section needs a second orchestrator) | 3 |
| EL-07 | Relayed page: read a session on another orchestrator | view/relayed_session.gleam:140; cd:ui_top.gleam:109 | in-process (`ui_top.read`) | partial (only by a direct daemon connection, which a_session_starts_on_another_daemon reaches; no relay) | 3 |
| EL-08 | Relayed page: reply | view/relayed_session.gleam:530; cd:ui_top.gleam:334 | in-process (`ui_top.send`) | partial (only by a direct daemon connection; no relay) | 3 |
| EL-09 | Relayed page: stop | view/relayed_session.gleam:234; cd:ui_top.gleam:355 | in-process (`ui_top.stop`) | partial (only by a direct daemon connection; no relay) | 3 |
| EL-10 | Relayed page: archive | view/relayed_session.gleam:253; cd:ui_top.gleam:374 | in-process (`ui_top.archive`) | no (a relayed page needs a credential for the other orchestrator and a second orchestrator in the cluster, which a static deployment cannot link) | 3 |
| EL-11 | Relayed page: decide an approval | view/relayed_session.gleam:414; cd:ui_top.gleam:403 | in-process (`ui_top.decide`) | partial (only by a direct daemon connection; no relay) | 3 |

## Files and images

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| FI-01 | Image limits from the daemon: four images, 8 MiB | image.gleam:160; image.gleam:168 | local | yes (ImageAttachment.vet: four images and 20 MiB in all, the terminal's limits for a session lane; the web page's 8 MiB bound comes from its frame size and does not apply; a fifth image is refused in words) | 3 |
| FI-02 | Image types checked from their bytes | image.gleam:128 | `prompt_content` | yes (ImageAttachment.mimeType reads the bytes; a text file named .png is refused and a PNG named .dat is accepted) | 3 |
| FI-03 | Rich image row: type, pixel size, bytes | sv:image_header.gleam:242 | `entry` | yes (ImageBlock.caption under each picture: type, pixel size read from the header, and weight) | 3 |
| FI-04 | Paged view of a full tool result | tool_result.gleam:62 | `/ui/.../result` route | no (see TR-40: the whole result is held, and there is no paged view) | 3 |
| FI-05 | Download a full tool result as JSON | tool_result.gleam:49; cd:ui_http.gleam:253 | `/ui/.../result/.../download` route | no (see TR-40: Download needs a save panel, which a scenario cannot drive) | 3 |

## Settings and profiles

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| SE-01 | Theme: system, light or dark | wc:layout_rule.gleam:348 | local | yes (View menu: Use System, Light or Dark Appearance, stored in the defaults; appearance_follows_the_menu_choice) | 3 |
| SE-02 | Saved layout: columns and tab | wc:shell.gleam:539 | local | partial (the inspector being open is remembered and a relaunch proves it; the tab is scene storage and column widths are the system's, neither proven) | 3 |
| SE-03 | Show the session's profile, and switch it | sv:commands.gleam:620; sv:commands.gleam:624 | `profile_get`, `profile_set` | yes (SessionSettingsSheet.swift; `profile_get` and `profile_set`, after a question) | 2 |
| SE-04 | Reasoning effort | sv:command.gleam:344 | `set_config` | yes (SessionSettingsSheet.swift; `set_config` `thinking_level` on the focused strand) | 2 |

## Session panel and top bar

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| PA-01 | Panel tabs: Strands, Changes, Session, Trace, Notes, Evolution | wc:shell_rule.gleam:467 | local | yes (SessionScreen.swift SessionInspector: Changes, Strands, Session, Trace, Notes, Evolution) | 1 |
| PA-02 | Hide and show the panel | wc:shell_rule.gleam:949 | local | yes (LoomApp.swift:75, ⌥⌘I) | 1 |
| PA-03 | Hide and show the sidebar | wc:shell_rule.gleam:946 | local | yes (the toolbar button) | 2 |
| PA-04 | Resize the panel by drag or keys | wc:grip_rule.gleam:208 | local | partial (SwiftUI gives the inspector a draggable edge with a minimum and maximum and exposes no width to set, so there are no keys for it) | 3 |
| PA-05 | Top bar location: workspace and name | view/heading.gleam:75 | `sessions.list` | yes (SessionScreen.swift:114) | 1 |
| PA-06 | Main strand's model in the bar | view/heading.gleam:254 | metadata | yes (SessionScreen.swift:700, in the composer) | 1 |
| PA-07 | Connection pill: connected or disconnected | view/heading.gleam:139 | local | yes (ComposerFigures.swift) | 2 |
| PA-08 | Estimated cost in the bar and Session tab | view/heading.gleam:182; view/session_tab.gleam:175 | `usage` | yes (ContextFigure.swift SessionFigures behind the context figure, and the Session tab; UsageWords.swift; bar_figures_and_tabs) | 1 |
| PA-09 | Home button | view/heading.gleam:286 | local | yes (the Now row in the sidebar, and Go > Now, ⌘1) | 2 |
| PA-10 | Session tab: workspace and session name | view/session_tab.gleam:170 | `sessions.list` | code (SessionScreen.swift:1160 draws the workspace and name on the Session tab; that tab is not laid out on a locked screen, and no scenario has read it) | 2 |
| PA-11 | Page ended notice with fixed advice | view/ended.gleam:27; ending.gleam:170 | close frame | yes (SessionScreen.swift ComposerStack, EndingWords.swift) | 2 |
| PA-12 | Tab title with the waiting count | wc:title_rule.gleam:41 | local | yes (LoomApp.swift:190, the Dock badge counts the inbox board's one count of what needs the owner and is read from the Dock tile; the window title is the session's name and carries no count) | 2 |
| PA-13 | Side question panel: refresh, cancel, clear, close | operator_page.gleam:1265 | `btw` | yes (SideQuestionPanel.swift) | 2 |

## Keyboard shortcuts

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| KB-01 | Command or Control K opens the switcher | wc:switcher_rule.gleam:106 | local | yes (LoomApp.swift, MissionViews.swift) | 1 |
| KB-02 | Switcher: Up, Down, Enter, Escape, typed filter | wc:switcher_rule.gleam:126 | local | yes (MissionViews.swift) | 1 |
| KB-03 | Command or Control B toggles the sidebar | wc:shell_rule.gleam:946 | local | yes (LoomApp.swift Toggle Sidebar, ⌘B; AppModel.sidebarVisibility is shared with the toolbar control) | 2 |
| KB-04 | Command or Control Alt B toggles the panel | wc:shell_rule.gleam:949 | local | yes (⌥⌘I, LoomApp.swift:78) | 2 |
| KB-05 | Escape returns to main | wc:shell_rule.gleam:940 | local | yes (Escape in the composer returns to the main strand) | 2 |
| KB-06 | Composer list: Up, Down, Tab, Enter, Escape | wc:composer_rule.gleam:361 | local | yes (Up, Down, Tab, Return and Escape drive the command list) | 2 |
| KB-07 | Escape in a note goes back | wc:notes.gleam:114 | local | yes (NotesPane cancel shortcut) | 3 |

## Attention inbox

The inbox the web view redesigned (loom `docs/design-notes/attention-inbox/final/mockup.html`). Rows with state `code` are implemented and unit tested, and no UI scenario drives them yet.

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| AI-01 | Feed read: asks, finds and stuck strands per running session, polled about every 30 s | attention_feed.gleam:100 | `sessions.attention` | yes (ControlClient+Attention.swift, AttentionFeed.swift; DaemonConnection.refreshAttention; decoders unit tested; now_orders_work_by_need_and_narrows_it) | 1 |
| AI-02 | Daemon times on the activity row: last message and turn start | sessions.gleam:243 | `sessions.activity` | code (SessionActivity.lastMessageAt and turnStartedAt; they date an Updates or Waiting row) | 2 |
| AI-03 | Groups in the design's order: Needs you, To review, Waiting, Finds, Updates, a folded quiet line | inbox_rule.gleam:75 | `sessions.activity`, `sessions.attention` | yes (WorkRule.rows over InboxRule's board: Needs You, New since you left, Working, Earlier; an approval, an ask, a stuck strand, a failure and a review are one band because each waits on a person, in the order of what it stops and then the longest wait; now_orders_work_by_need_and_narrows_it) | 1 |
| AI-04 | Folder choice with counts equal to each band's rows, "Everything, by need", a stale folder falls back to it | view/sidebar.gleam:634 | local | yes (NowView's filter: Everything, Decisions, To review, Results or Finds, and a search by words; a filter that hides something that waits says how many, and the choice falls back once it is empty; now_orders_work_by_need_and_narrows_it) | 1 |
| AI-05 | Row anatomy: name, age, kind chip, one-line head | view/inbox_parts.gleam:263 | `sessions.activity`, `sessions.attention` | yes (NowRow; the ask is the title, the name and the age are beside it, a pull request has its number and state; model text is drawn with Text(verbatim:); now_orders_work_by_need_and_narrows_it) | 1 |
| AI-06 | Age from the daemon's times, "40m", "1h 22m", marked from one hour, none when the record has no time | thread_words.gleam:60 | `approval.read`, `sessions.activity`, `sessions.attention` | code (InboxRule.shortAge; an approval is aged only from approval.read's raise time) | 1 |
| AI-07 | Order within a group: longest wait first for feed items, then by name; same input in any order draws the same list | attention_rule.gleam:350 | local | code (InboxRule.sections; property tested) | 2 |
| AI-08 | Honest counts: the headline and the rail note say what was read, and count saved sessions from the catalogue's summary once one was read | inbox_rule.gleam:543, attention_rule.gleam:380 | `sessions.saved_attention` | yes (InboxRule.tally, headline and countNote take `InboxSaved`; DaemonConnection.refreshSaved reads at the feed's cadence, batched at 24; a daemon that does not know the command, or no saved session read, keeps "saved sessions not checked"; the saved sessions are counted and not listed, AI-44; saved_sessions_are_counted_from_the_catalogue) | 2 |
| AI-09 | Approve or deny in place from the inbox | view/inbox.gleam:71 | `approve`, `deny` | partial (the app keeps the live card in Now's pane, HM-21, which is the only place in the list where a decision is made, beside the evidence; the Thread menu's Allow, Allow for Session and Deny, which name the tool, act only on an armed card in the focused window, the_session_menu_decides_only_the_armed_card_in_view; the web inbox sends the person to the session's page instead) | 1 |
| AI-10 | Reading pane per thread kind: ask, stuck, find, update, review | view/inbox.gleam:545 | `attention.read`, `session.brief`, `sessions.review`, `approval.read` | yes (InboxPane in InboxThreads.swift; ThreadRule.reads says which reads open a thread; the reads wait 350 ms, then repeat every 15 s while it stays open; a_stuck_strand_is_read_and_retried_from_its_pane, a_find_is_read_and_closed_from_its_pane, an_ask_is_read_and_answered_in_its_pane, a_review_thread_opens_on_the_first_file_and_sends_through_the_outbox, a_working_session_reads_as_an_update_and_offers_queue_and_steer) | 1 |
| AI-11 | Approval thread: title naming the tool or the write grant, evidence rows (tool, command, held by, network, grants, policy today), raise time and age, peer messages since it asked | view/attention_thread.gleam:962 | `approval.read`, `session.brief` | yes (ThreadRule.approvalTitle and evidenceRows; the live Allow and Deny card stays under "Decide", AI-09; an_approval_thread_lays_out_its_evidence) | 1 |
| AI-12 | Ask thread: where it stopped, coordinator card, the questions with options and marks, answered in place (AI-40); read-only for an observer, an answered ask, a strand's ask and an older daemon | view/attention_thread.gleam:402 | `attention.read`, `session.brief` | yes (InboxPane.askBody draws AskAnswering; AnswerRule.offer says form or words; an_ask_is_read_and_answered_in_its_pane) | 1 |
| AI-13 | Stuck thread: title and sentence from the reason code, `retry_after_ms`, parent, Retry | thread_words.gleam:176 | `sessions.attention`, `prompt` | yes (ThreadRule.stuckTitle and stuckPhrase; Retry sends the web's fixed words; a_stuck_strand_is_read_and_retried_from_its_pane) | 1 |
| AI-14 | Find thread: kind, full text, place, Fixed, Filed, Dismiss when the daemon says `may_close` | view/attention_thread.gleam:722 | `attention.read`, `attention.close_find` | yes (FindActions; a_find_is_read_and_closed_from_its_pane) | 2 |
| AI-15 | Update and waiting threads: latest or last message labelled untrusted, last steps, coordinator card, last command | view/inbox.gleam:1030 | `session.brief` | code (InboxPane.sessionBody; model text is drawn with Text(verbatim:)) | 2 |
| AI-16 | To review: idle sessions whose worktree holds changes, read one at a time, and the size line `+N -M, K files, F finds attached` in the pane | review_scan_rule.gleam:157 | `sessions.review` | code (ReviewScan, DaemonConnection.scanReview; an observer's refusal lists no group; the row's head does not yet carry the size; the pane's own read of the review is AI-28) | 2 |
| AI-17 | Message the thread's session from the pane: Send, or Queue and Steer on a working session; an approval's note says the message starts a turn now | thread_send.gleam:129 | `prompt`, `steer` | code (ThreadSend, MessageBar; a review thread whose review is read has the outbox, AI-32, in place of the message box, as the web's review has none) | 1 |
| AI-21 | Lifted rail on the session page: Needs you (approvals, asks, stuck strands) pinned, Insights (finds), counts, hidden when nothing is lifted; lane insights (failed steps, peer messages, results) are not lifted | view/lifted.gleam:309 | `sessions.attention`, `approval.read` | yes (LiftRule.rows, LiftedRail.swift; the lower section of the inspector under the tabs; read about every 5 s while the page is open; the_session_page_lifts_what_waits_and_dates_its_rows) | 1 |
| AI-22 | Rail buttons only for the owner and an operator: Retry the last step on a stuck strand, File issue and Dismiss on a find; an observer reads | view/lifted.gleam:564 | `prompt`, `attention.read`, `attention.close_find` | yes (LiftRule.mayAct; Retry sends the web's fixed prompt on the lane; File issue records `filed` and creates no issue, as on the web; the_session_page_lifts_what_waits_and_dates_its_rows) | 1 |
| AI-23 | Answer an ask in place from the rail | view/lifted.gleam:530 | `attention.read`, `attention.answer` | yes (LiftedRowView.askActions: Answer opens the questions in the row, reading the ask when pressed; the same form as the pane, AI-40; an older daemon keeps the row's "answered in the web view" line; an_ask_is_answered_from_the_session_pages_rail; the page also draws the ask as a card above the composer with the Inspector closed, AskCardView, an_ask_is_answered_from_the_card_above_the_composer) | 2 |
| AI-24 | Jump from a rail row to its row in the stream | view/lifted.gleam:530 | local | no (no scroll-to-row in the transcript yet; an approval is decided in the card above the composer) | 3 |
| AI-25 | Clock times in the local zone on the transcript's rows, from each row's record time | view/lane.gleam:788, view/stamp.gleam:34 | `history`, `catch_up` | yes (TimedRow, ClockTime.words; the time is beside a row's copy button while the pointer is over it, and is the row's label for a screen reader; a row with no time says none; no per-token work; the_session_page_lifts_what_waits_and_dates_its_rows) | 1 |
| AI-26 | Stream head: state words with the turn's age, "running, turn 14m", "stopped for an approval since 12:58" | view/stream_head.gleam:116 | `catch_up`, `approval.read` | code (StreamHead, StreamWords.state; redrawn every 30 s; a time the daemon did not record is not invented) | 1 |
| AI-27 | Approval card words from `approval.read`: tool-named title for a write or network grant, network on or off, policy today, "waiting since" age; Deny first and the 600 ms arming kept | view/attention_thread.gleam:975 | `approval.read`, `approve`, `deny` | yes (ApprovalWords, ApprovalCard.evidence; each line is left out when the daemon left it out; an_approval_thread_lays_out_its_evidence) | 1 |
| AI-28 | Review thread: `sessions.review` read once when the thread opens (refusals for the read allowance retried twice), title "Ready to review: +N −M across K files" (the web draws the agent's head until the title arrives; the desktop says "Ready to review" instead, so agent text is never an unlabelled headline), count pills, the last command, notices for a cut or omitted diff, files in source, tests, docs order, the first file open and the rest folded, red and green numbered hunks | view/review_thread.gleam:132 | `sessions.review`, `session.brief` | yes (ReviewThread.swift, ReviewRule; ThreadReads.review; model text and repository text are drawn with Text(verbatim:); large diffs are held by the decoder's bounds and only an open file builds its rows; Read again after a refusal; a_review_thread_opens_on_the_first_file_and_sends_through_the_outbox) | 1 |
| AI-29 | Finds pinned: at the line a shown hunk holds, else at the top of their file, else under "Noticed along the way" at the top of the pane; every find lands in exactly one place | review_pin_rule.gleam:96 | `sessions.attention`, `sessions.review` | yes (ReviewRule.place; the finds come from the attention feed, so the review draws the finds the last feed read listed; a_review_thread_opens_on_the_first_file_and_sends_through_the_outbox) | 1 |
| AI-30 | Verdict Approve, Request changes and Comment, staged by a segmented control, replaced by choosing another segment and taken back with Clear (the web takes it back by pressing it again); sent as words in the prompt | view/review_thread.gleam:523 | `prompt` | yes (ReviewOutbox; the verdict is not a daemon command on the web either, so nothing blocks it here; shown to everyone but an observer; a_review_thread_opens_on_the_first_file_and_sends_through_the_outbox) | 1 |
| AI-31 | A comment for each file, staged and replaced where it stood, bounded at 4096 bytes | review_stage_rule.gleam:162 | `prompt` | code (ReviewFileView.commentForm, ReviewOutbox.comment) | 2 |
| AI-32 | Outbox bar: "Not sent." or "To name · N staged.", a chip for each staged item, Clear, Send; Send closes each staged find at the revision read, then delivers one prompt; a refused close halts it with nothing sent, a refused prompt keeps the staging; the prompt is refused above 16,384 bytes before any close | view/review_thread.gleam:650 | `attention.close_find`, `attention.read`, `prompt` | yes (OutboxBar, ReviewOutbox.send; the web's button reads "Send & next" and the desktop's reads "Send" because it does not advance the list; a_review_thread_opens_on_the_first_file_and_sends_through_the_outbox) | 1 |
| AI-33 | Committed work drawn apart from the working tree | review_feed.gleam:223 | `sessions.review` | no (the daemon merges committed hunks into each file's list, working tree first, with no marker on the wire, and the web view draws one list too, so there is nothing to separate) | 3 |
| AI-40 | Answer form: a control for each question kind (confirm Yes or No, choice, multiple with its bounds, checklist, fill by format) and Other in one's own words on any; Send answers checks the entries as the daemon does, sends at the revision read, then reads the ask again | view/attention_thread.gleam:473 | `attention.answer`, `attention.read` | yes (AskAnswerForm, AnswerRule.check mirrors core/attention_answer; a question kind this app does not know leaves the ask read-only; the whole prompt's size is checked by the daemon alone; an_ask_is_read_and_answered_in_its_pane, an_ask_is_answered_from_the_session_pages_rail, an_ask_is_answered_from_the_card_above_the_composer) | 1 |
| AI-41 | Refusals in the daemon's words (stale epoch, a failed key, forbidden, not found, not resident, conflict, unavailable); after any send, however it ended (delivered, refused or lost), the form is held until the form's own read of the ask has landed; no refusal message is read to decide that | thread_send.gleam:129 | `attention.answer`, `attention.read` | code (AnswerRule.refusalWords, AnswerFlow; Read again appears while held) | 1 |
| AI-42 | No answer controls for an observer or an ask that is answered or routed to a strand; an unknown-command reply from an older daemon puts the ask back to read-only until the daemon restarts | view/attention_thread.gleam:473 | `attention.answer` | yes (AnswerRule.offer; DaemonConnection.cannotTakeAnswers is kept for the daemon's epoch, so a restart tries again; the form is offered until the first refusal because the daemon's hello does not name its commands; an_ask_is_answered_from_the_session_pages_rail) | 1 |
| AI-44 | A row for each saved session that holds something open, with Resume | view/attention_thread.gleam:204 | `sessions.saved_attention`, `sessions.open` | no (saved sessions are counted in the headline and the rail note, AI-08, and not listed; the count says they came from the catalogue) | 2 |
| AI-45 | Notifications outside the window for what needs the owner: an approval, an ask, a stuck strand or a failed run, one thread per session, removed when the item resolves, and a click opens the thread; no actions | in-process | local | yes (Notices.plan diffs two boards, Announcer and NoticeClicks are the thin adapter; the session's own text is labelled untrusted and a notification never decides; a_notification_plans_for_an_ask_and_a_click_opens_its_thread) | 1 |
| AI-46 | A working session's card on the board: title, state with time in the turn, the agent's latest message clamped to three lines under an untrusted-text label, the current step, and one line of strands, a failed command and the machine; a disclosure expands it in place to the full message, the last four steps (the most the brief holds), each strand with its glance and the last command with its exit | in-process | `sessions.activity`, `session.brief` | yes (UpdateCard.make and UpdateCardView; briefs are read one at a time, about one a second in all, for at most eight Updates sessions, oldest read first; in the list a working session is a one-line row since Now, and the card is on the board of AI-47; watch_all_shows_a_live_card_for_each_working_session) | 1 |
| AI-47 | Watch all: a toolbar toggle that shows a responsive grid of the same cards, expanded, one for each working session, in the reading pane, also when no thread is open; a card opens its thread; the order is by recent activity when first laid out and stable after | in-process | `sessions.activity`, `session.brief` | yes (UpdateBoardView, UpdateBoard.order; native only, the web has no board; watch_all_shows_a_live_card_for_each_working_session) | 2 |
| AI-48 | The Agent feed: every session's Insights on one page, with marks and a catch-up of all sessions at once | view/insights.gleam | `sessions.insight_heads`, `sessions.insight_cards`, `insights.mark`, `insights.caught_up` | partial (the page was retired for Now, whose rows and panes show the same cards beside the work they are about: a session's Insights are its panel's first tab, AI-49, and an update or a review opens with Where it stands and its new cards; now_reads_insights_while_it_is_shown_and_a_count_is_never_zero. There is no control that marks every session caught up. InsightsFeed in LoomCore still decides every read and InsightsFeedModelTests simulates it) | 2 |
| AI-49 | Session Insights: the panel's first tab, which it opens on until another is chosen (remembered under `inspectorTab.v2`), hidden when the daemon says Insights are off; the header (how far it covers, the newer records, a Trial label, the new count since the mark, Mark caught up to HH:MM (drawn only when a press clears a new card; otherwise "N newer than the brief (it covers up to T) stay new."), a menu to turn off for this session or delete, which asks first and says what it removes: the cards, the saved copy and every reader's marks, and that the transcript is not touched); Loom's own records first, the groups with new cards and open problems first, then Before you last caught up and Settled folded; every empty state in words. An inbox update or review opens with Where it stands and the new cards, and an Updates row counts new cards that are never a need | view/insights.gleam (session pane) | `sessions.insight_heads`, `sessions.insight_cards`, `insights.mark`, `insights.caught_up`, `insights.switch`, `insights.delete` | code (SessionInsightsPage, InspectorTab and `InsightsRule.markReach` in MissionKit, SessionInsightsView and SessionInsightsPane in App; SessionInsightsPageTests, InsightsMarkReachTests and SessionInsightsOfferTests; SessionInsightsModelTests T6 and T7 simulate the press; the two scenarios in scenarios_insights.py are written and not yet run. A card's records are read once each time it opens and drawn under Sources, with a refusal in words (InsightsFeedModelTests S1 to S3, InsightsHostTests, InsightsContractTests). Not drawn: the model, the facts folds, Open in transcript, and the "Check this" mark on a claim, since no reply carries it yet) | 2 |
| AI-50 | New since you left: what ended or was answered while the person was gone for ten minutes or more is a band of its own under what waits, with a line in each project's conversation above what they have not seen; reading a row does not clear it, and "New" ends at the next visit | none | local | yes (VisitLine and Visits in LoomCore decide the line, WorkBoard the band; VisitLineModelTests simulates it; what_ended_while_away_is_new_and_reading_it_does_not_clear_it) | 1 |
| AI-51 | After a decision the next item that waits is opened, except an approval, which is offered as "Next" with a button and opened only by a press, and nothing opens while the person types | none | local | yes (WorkBoard in LoomCore; WorkBoardModelTests simulates it; an_approval_is_offered_next_and_never_opens_itself) | 1 |

## Projects

Project mode (loom issue #1167): one router per repository decides what becomes work, and each ticket runs in a worker session of its own. The desktop draws the same daemon commands the web project pages do (`projects.list`, `projects.board`, `projects.ticket` and the acts on a ticket), and is not a port of the web layout. A stage is drawn with the daemon's own word, `person/check` included.

| ID | Capability | Web source (file:line) | Wire command or event | Native | Tier |
|---|---|---|---|---|---|
| PJ-01 | A Projects section, always in the sidebar once a daemon answers (with New Project in its heading), whose rows open pages that list each project's tickets and sessions by whose move it is, with what each ticket last said under its title | view/projects.gleam | `projects.list`, `projects.board` | yes (RootView, ProjectPage, ProjectPlaces.work; a_project_is_made_work_is_posted_and_its_ticket_is_acted_on) | 1 |
| PJ-02 | A ticket that waits on a person is an inbox thread: an answer or a decision under Needs you, a review or a failed check under To review, and the badge counts the first | ticket_rule.gleam:lane | `projects.board` | yes (InboxRule.ticketRows, ProjectRule.lane; the same scenario) | 1 |
| PJ-03 | A ticket's pane: why it exists, the thread, the worker's question labelled untrusted, an answer box, the check's output with its cause | view/ticket_thread.gleam | `projects.ticket`, `projects.answer` | yes (TicketPane; the same scenario) | 1 |
| PJ-04 | A control for each action the daemon lists and none for any other: Answer, Check Again, Retry, Close, Publish, Stop; Close, Stop and Publish ask once | ticket_rule.gleam:controls | `projects.answer`, `projects.recheck`, `projects.retry`, `projects.close`, `projects.publish`, `projects.stop` | yes (ProjectRule.controls; TicketReader.press; Publish is listed by the daemon only while the project's publish setting is on, and no scenario publishes) | 1 |
| PJ-05 | A project's router: its session and what it is doing, the replies it queued, and the messages it declined with their age and an Offer Again, under the page's Context tab; a worker is reached from its ticket | none | `projects.board`, `sessions.list` | yes (ProjectContext; a project's router and workers are left out of the conversation list; the same scenario) | 2 |
| PJ-06 | What the router decided: a trigger routed to a ticket, or declined with a typed reason, as a log | none | none | no (the daemon serves no such read; only messages declined three times are listed, under Not routed) | 2 |
| PJ-07 | Make a project: choose a folder (the shared picker, `FolderPickerChip`, folders only and no No-folder row; `FolderChoice.choose` is its Open folder panel), name it, see what the daemon suggests for the check and setup (it runs nothing), edit both, save or skip; also in the command palette | view/projects.gleam | `projects.create`, `projects.propose`, `projects.settings`, `projects.set_settings` | yes (NewProjectSheet, ProjectSetup; a_project_is_created_set_up_and_given_work) | 1 |
| PJ-08 | A project's settings with the source of each value, saved as only the keys that changed at the revision read; publishing needs the remote's URL confirmed and stands alone | view/projects.gleam | `projects.settings`, `projects.set_settings` | yes (ProjectSettingsView, ProjectSetup.plan; the same scenario saves the check, and the plan is unit tested; no scenario turns publishing on) | 1 |
| PJ-09 | A request composer that posts work to the router, keyed by a request id so a retry cannot post twice, and the ticket it becomes | view/projects.gleam | `projects.post` | yes (ProjectDesk, ProjectComposer, at the foot of the project's page; a_project_is_created_set_up_and_given_work) | 1 |
| PJ-10 | A ticket's changes in the app's diff view, red removed and green added, read-only: the worker session's files, uncommitted and committed, with the words for a session that reports no change and for a worker whose session is saved | view/ticket_thread.gleam | `sessions.review` | yes (TicketChanges draws ReviewThread without verdict, comments or finds; the read is run apart from the view's task so a cancelled exchange cannot close the control connection; a_tickets_changes_are_drawn_as_a_diff) | 1 |
| PJ-11 | Every project in one list, with what needs the owner and what is working in each, most recent first, and a way to find one by name | none | `projects.list`, `projects.board`, `sessions.list` | yes (the sidebar's Projects section, a row for each with a glyph for its state, what needs the owner counted, and its sessions folded under it; ⌘K and Now's filter find one by name; the gallery page was retired for Now; ProjectPlaces.card, unit tested; a_project_opens_from_the_palette_on_a_page_with_work_beside_it) | 1 |
| PJ-12 | Start a session from a project's page, in the folder or a worktree of its own, which joins the project on a daemon that keeps members | none | `sessions.create` | yes (SessionLauncher over DispatchForm; a_session_started_on_a_projects_page_is_listed_in_the_project) | 1 |
| PJ-13 | A project's page as a conversation: what the owner and the router said (PJ-16), or the router's transcript, read only, from a daemon that keeps no conversation, over the composer, with the threads and the context in a pane beside it that ⌥⌘I folds | none | `sessions.list`, the session socket | yes (ProjectConversation, ProjectSidePane; the same scenario as PJ-11) | 1 |
| PJ-14 | A project's name, description, instructions and routing note, archive and restore, and which sessions it holds | none | `projects.get`, `projects.update`, `projects.archive`, `projects.restore`, `projects.add_session`, `projects.remove_session` | yes (ProjectCabinet, ProjectDetailsSheet, ArchivedProjectsSheet, SessionProjectMenu; a_projects_words_are_edited_and_it_is_archived_and_restored, a_session_is_put_in_a_project_and_taken_out; offered only on a daemon that keeps members) | 1 |
| PJ-15 | One composer that reaches every project from Now: it shows where a message will go before it is sent (a project, or a ticket's worker), a person can change that or split a list into one message for each line, and each message sent has a receipt that says sent, not sent or not known, with Try Again under the same id | none | `projects.post`, `prompt`, `sessions.list` | yes (AddressRule in MissionKit proposes, Courier in LoomCore decides, CourierHost sends, NowComposer draws; CourierModelTests simulates it; the_composer_says_where_a_message_goes_before_it_is_sent) | 1 |
| PJ-16 | The conversation with a project's router: each request with what became of it, the router's answers, what it wrote or asked first (PJ-19), and the tickets that came to need the owner or ended, read a page at a time, with an answered request turned into work | none | `projects.conversation`, `projects.requeue` | yes (ProjectTalk in LoomCore decides what is read, ProjectTalkHost reads, ProjectTalkRule words it, ProjectTalkView draws; ProjectTalkModelTests simulates it; the_router_answers_on_the_projects_page_and_an_answered_request_becomes_work) | 1 |
| PJ-17 | A ticket as a thread beside the conversation: the worker's chat with a reply box, or an answer box while it asks, the check's failure as a card, the ticket's record and controls behind one button, and the whole page for it when asked; a list of threads with a search | none | `projects.ticket`, `projects.answer`, the session socket | yes (ProjectWindow in LoomCore decides, ProjectThreadRule words it, ProjectThread draws; ProjectWindowModelTests simulates it; a_thread_is_read_and_answered_beside_the_conversation) | 1 |
| PJ-18 | The new Markdown documents among a thread's changes, each a page to read over the window with the thread beside it | none | `sessions.review` | yes (ProjectThreadRule.documents, ThreadDocumentPage; the same scenario; a changed document is a diff only, since the daemon sends its changed lines) | 2 |
| PJ-19 | A question of the router's as a card: its answers with a letter each, sent by a press, the thread it is about, and Skip | none | `projects.conversation`, `projects.post` | yes (ProjectDesk.choose and .skip, DecisionCard; the_routers_question_is_answered_from_its_card, on a daemon with loom's protocol-change/146) | 1 |
| PJ-20 | What a thread asks, over the project's composer: a worker's question, or its approval with the evidence, decided without opening the thread | none | the inbox board, `approval.read` | code (ProjectThreadRule.docked, ProjectDock; a question is seen by the scenario of PJ-17, and no scenario makes a worker wait on an approval) | 1 |
| PJ-21 | The files a project's sessions share, in its context: add by a drop or a panel, pin, the versions of each with who saved them, bring one back, remove, save to this Mac, and the room they take | none | `projects.files`, `projects.file_versions`, `projects.pin_file`, `projects.remove_file`, `projects.restore_file`, `projects.clear_file_history`, the two HTTP routes for contents | yes (ProjectShelf in LoomCore decides, ProjectShelfHost sends, ProjectFileRule words it, ProjectFilesSection draws; ProjectShelfModelTests simulates it; a_projects_files_are_added_pinned_and_kept, on a daemon with loom's protocol-change/151) | 1 |
| PJ-22 | What the project's threads made for the owner to see, as cards: over the list of threads, in the thread and under what the conversation says of it, each opening over the window as a page, or as the picture it is, that follows what is saved over it | none | `projects.files`, the HTTP route for contents | yes (ProjectFileRule.artifacts, ArtifactStrip, ThreadFiles, ProjectFilePage; a_threads_document_is_read_and_commented_on) | 1 |
| PJ-23 | A comment on a passage of a document, which goes to the thread that wrote it with the passage quoted, or to the project when that thread takes no message | none | `prompt`, `projects.post` | yes (ProjectRemarks in LoomCore decides, ProjectRemarkRule words it, DocumentReader draws; ProjectRemarksModelTests simulates it; the same scenario as PJ-22) | 1 |
| PJ-24 | A file, a document or a picture read over the whole window, with the chat it came from docked beside it and its reply box working: the next one, zoom, save to this Mac, hide the chat, and close back to the page as it was | none | none | yes (ProjectViewer in LoomCore decides, ViewerOverlay draws; ProjectViewerModelTests simulates it; a_picture_is_read_over_the_window_with_the_chat_beside_it) | 1 |
| PJ-25 | Emoji on the conversation's posts, answers and messages: chips with who left each, a press to add or take back the person's own, and a picker | none | `projects.react`, `projects.conversation` | yes (ProjectDesk.press decides, ProjectDeskHost sends, ProjectTalkRule words it, ProjectTalkView draws; ProjectReactionModelTests simulates it; a_message_takes_a_reaction_and_gives_it_back, on a daemon with loom's protocol-change/152) | 1 |
| PJ-26 | What the router may not send or change by itself, over the project's threads: a held reply or thread start with Send and Discard, and a proposed setting with Approve and Decline | view/project_page.gleam | `projects.board`, `projects.settle_reply`, `projects.settle_proposal` | code (ProjectRulings in LoomCore decides, ProjectRulingsHost sends, ProjectRulingRule words it, ProjectWaiting draws; ProjectRulingsModelTests simulates it; no scenario, since only a router with a model behind it holds anything) | 1 |
| PJ-27 | What the router is to be woken for, in the project's context, each with Cancel; setting one is a word to the router or `loom project remind` | view/project_page.gleam | `projects.reminders`, `projects.drop_reminder` | yes (ProjectReminders; a_projects_reminder_is_listed_in_its_context_and_cancelled) | 2 |
| PJ-28 | Projects of several machines side by side, also when two machines keep a project in the same folder and so give it the same id: a request, an answer, a ruling or a file goes only to the machine that holds the project, and a name used on two machines says which one it is on | none | `projects.*`, `sessions.list` | yes (ProjectScope in LoomKit, at DaemonHost and ProjectFileRoutes; ProjectState.merged; unit and host tested over two fake daemons, and no scenario connects two) | 1 |

## Not applicable natively

| Web item | Source | Why |
|---|---|---|
| Tickets and `ui.link` exchange | cd:ui_sessions.gleam:546; cd:ui_http.gleam:605 | A page gets authority from a one-use ticket. The native client uses a bearer token over its own sockets. |
| Session and login cookies | cd:ui_http.gleam:805; cd:ui_http.gleam:839 | Browser credential storage. Native uses the keychain and the owner token file (AppModel.swift:31, Discovery.swift:84). |
| Page keys and nonces | cd:ui_sessions.gleam:898; cd:ui_sessions.gleam:910 | They bind a tab's socket to its page. |
| Origin checks and content security policy | cd:ui_origin.gleam:68; cd:ui_http.gleam:951; page.gleam:1083 | Browser security model. |
| Lustre transport and event path admission | cd:ui_socket.gleam:358; cd:ui_relay.gleam:173 | Server component machinery. |
| Page lifetime, oldest-page eviction and reconnect | ending.gleam:170 | Lifetime of a keyed page. Native reconnects its sockets (AppModel.swift:164). |
| Resume page, bookmark and exchange confirmation | page.gleam:596; view/signins.gleam:163 | They restore a browser login. |
| Sign out, sign out everywhere, and "Sign in another device" | view/signins.gleam:222; view/signins.gleam:313; view/signins.gleam:336 | They end or mint browser logins. Native has Disconnect for a saved daemon (MachinesView.swift:57). |
| Account popover and its Escape | wc:popover_rule.gleam:102; view/home_bar.gleam:119 | It holds the sign-in panel above. |
| Admin page's ending pill and Back control | view/home_bar.gleam:77; wc:back.gleam:2 | The page has a fifteen-minute deadline and history entries. |
| `<loom-switch>` navigation | view/switch.gleam:29 | A native window changes destination without a browser navigation. |
| `<loom-waiting>` page | wc:waiting.gleam:65 | Native has its own daemon-missing screen (RootView.swift:57). |
| File drop guard | wc:drop_guard.gleam:32 | Prevents a browser navigating to a dropped file. |
| `/help`, `/models`, `/model` alone, `/strands`, `/strand`, `/agents`, `/peers`, `/access`, `/evolution`, `/sessions`, `/rename`, `/notes`, `/diff`, `/summary`, `/trace`, `/context`, `/contextall`, `/details`, `/goal` alone, `/queue` alone, `/quit` | sv:command.gleam:518; component.gleam:4392 | The composer parses them, then `page_command` refuses each one as a terminal surface. They are terminal commands and not web capabilities. |
| `/add-dir`, `/add-write-dir` | sv:command.gleam:572; component.gleam:4403 | Parsed and refused by the page, with a pointer to the daemon's host. |

## Summary

`python3 tests/ui/parity_check.py` prints the counts by state and tier from the rows above, so they are not repeated here.

### Native capabilities the web UI does not have

- Connect several daemons at once, with one merged list, and keep their credentials in the keychain (AppModel.swift:31, :495; MachinesView.swift:247).
- Inbox of attention items grouped by what each needs, and answering approvals from it (NowView.swift).
- One list of all work for every daemon and project, in the order of what it stops, with the pane beside it (NowView.swift), and one composer that reaches every project (NowComposer.swift).
- Failed runs and unhealthy machines as inbox items, with the sessions that depend on each machine (Attention.swift:138, :210).
- Menu bar item with the waiting count (LoomApp.swift:46), Dock badge and background notifications (LoomApp.swift:190, :200), and a Settings toggle for them (LoomApp.swift:221).
- Keys to answer an approval: ⇧⌘A and ⇧⌘D, in the Inbox menu (InboxCommandViews.swift, `InboxMenu`).
- Stop button and keys on the session: ⌘. and Escape (LoomApp.swift:123; SessionScreen.swift:691, :723). The web page removed its Stop button.
- Next session needing you: ⌘J (LoomApp.swift:92). Direct keys for the views: ⌘1, ⌘2, ⌘3 (LoomApp.swift:85).
- Find in transcript: ⌘F (SessionScreen.swift:119; LoomApp.swift:125). Refresh changes key: ⇧⌘R (LoomApp.swift:127).
- Fuzzy palette including commands, ordered by attention with no query (MissionViews.swift).
- Open a session in its own window (RootView.swift:226; LoomApp.swift:28), reveal its workspace in Finder (RootView.swift:230), and copy a session ID (RootView.swift:234; SessionScreen.swift:1184).
- Copy buttons on messages and replies (SessionScreen.swift:291, :311).
- Bold marking of a reply not yet seen, kept across launches (AppModel.swift:389).
- Grouping the sidebar by status (RootView.swift:117).
- Daemon capacity meter (RootView.swift:361) and a per-machine scope meter (MachinesView.swift:176).
- Start `loomd` when it is missing (RootView.swift:76; AppModel.swift:445).
- Workspace chooser using the system folder panel (RootView.swift:551).
- Usage totals: input, output, cache read (SessionScreen.swift:1163).
