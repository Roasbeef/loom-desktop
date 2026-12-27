#!/usr/bin/env python3
"""A scripted OpenAI-compatible model endpoint for driving the app offline.

It lets a test daemon run real sessions with no credential and no spend. Each
keyword in the last user turn selects a script:

  escalate   a write outside the workspace, which policy refuses
  demo       a realistic multi-step run: reads, a shell command, a real edit,
             then a markdown report with headings, a list, a table and code
  long       streams about 4000 words at speed, for measuring frame drops
  slow       like the default reply, but slow enough to catch mid-stream
  hang       streams one word, then waits long enough to be stopped
  explode    answers HTTP 400, for a run that fails without retries
  todoboard  builds a phased todo board with the `todo` tool, then finishes one task
  writenote  writes a typed note with the `remember` tool
  proposerule queues a standing rule with the `propose` tool
  heartbeat  creates a recurring schedule with `schedule_create`
  commitwork writes a file and commits it, for the committed-in-this-session patch
  backgroundjob starts a background shell job that outlives the run
  longthink  streams six long lines of reasoning, over 512 bytes, then answers
  think      streams three lines of reasoning, a second apart, then answers
  tour       a write, a command and a read that fails, then a short answer
  program    a code_mode call with a small program
  manysteps N  N quick shell commands in one turn, then a short answer, for a very long fold
  advisenudge the advisor answers the review of this turn with a nudge
  peersend   sends a message to the session whose id is in the prompt, with `peer_send`
  spawnagent starts a subagent with `agent_spawn`, waits for its report, then answers
  stopmid    one finished step, then a reply that hangs, for a turn the person stops
  readpicture reads pixel.png from the workspace, which returns an image
  watchrun   ten shell steps of eight seconds each, with a line of text first, for a session to watch
  slowstep   a shell command that runs for several seconds, for a step still going
  cachehit   an ordinary reply whose usage reports a large cached prefix
  cachemiss  an ordinary reply whose usage reports that prefix billed again
  markdown   a reply with an alert, a footnote, a link and a diagram
  askowner   puts two questions to the owner with `ask`, which ends the turn
  noticefind leaves a risk note with `notice`, which does not stop the run

Anything else streams a short markdown reply. A tool result continues whichever
script produced the call.
"""
import json
import re
import socketserver
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def chunk(delta, finish=None):
    return {
        "id": "chatcmpl-fake",
        "object": "chat.completion.chunk",
        "created": int(time.time()),
        "model": "fake",
        "choices": [{"index": 0, "delta": delta, "finish_reason": finish}],
    }


def call(index, name, arguments):
    return chunk({"tool_calls": [{
        "index": index,
        "id": f"call-{time.time_ns()}-{index}",
        "type": "function",
        "function": {"name": name, "arguments": json.dumps(arguments)},
    }]})


def text_stream(text, delay=0.012):
    for word in text.split(" "):
        yield chunk({"content": word + " "})
        if delay:
            time.sleep(delay)
    yield chunk({}, "stop")


REPORT = """## Retry budget is now per host

The fetcher retried without any bound, so one slow host could hold every worker. I added a **per-host budget** and a jittered backoff.

### What changed

- `fetch.py` wraps each request in a bounded retry loop.
- `BUDGET` caps attempts at three per host, per minute.
- A host over budget fails fast instead of queueing.

| Case | Before | After |
|---|---|---|
| Healthy host | 1 attempt | 1 attempt |
| Flaky host | unbounded | at most 3 |
| Dead host | blocks workers | fails in 40 ms |

### The core of it

```python
def fetch(url, budget=BUDGET):
    for attempt in range(budget):
        try:
            return get(url, timeout=2.0)
        except Timeout:
            time.sleep(backoff(attempt))
    raise BudgetExceeded(url)
```

> The budget resets on a timer rather than on success, so a host that recovers cannot immediately stampede.

All 12 tests pass. Want me to wire the budget into the metrics dashboard next?"""

LONG = " ".join(
    f"Paragraph {i} walks through the `session_channel` credit rule and why a **stop-and-wait** lane keeps replies ordered."
    + ("\n\n" if i % 4 == 3 else "")
    for i in range(240)
)

# A report in the shape agents write at the end of a long task: many sections,
# each with a table, a code block and a list, so it is far taller than a window.
BIG_REPORT = "\n\n".join(
    f"## Finding {i}: report-section-{i}\n\n"
    f"The walk in `cow/walk.go` rehashes every file, which costs **{i * 17} ms** here.\n\n"
    "| Step | Before | After |\n| --- | --- | --- |\n"
    + "\n".join(f"| step {k} | {k * 9} ms | {k * 2} ms |" for k in range(6))
    + "\n\n```go\nfunc scanTree(root string) error {\n\treturn filepath.WalkDir(root, visit)\n}\n```\n\n"
    + "\n".join(f"- point {k} about the cloned index in finding {i}" for k in range(5))
    for i in range(24)
)


# One flowchart the renderer draws and one it refuses, so both paths show.
DIAGRAMS = """The add path, measured:

```mermaid
flowchart LR
    A[git worktree add: 16ms] --> B[scanTree: 87ms]
    B --> C[clonefile: 112ms]
    C --> D[update-index: 41ms]
    D --> E[git status rehash: 479ms]
```

And one that is not valid:

```mermaid
flowchart LR
    A --> 
```

diagram-reply-done"""


PROGRAM = """import cap/proc
import cap/report

pub fn main() -> report.Outcome {
  case proc.run(proc.command(["/bin/sh", "-c", "echo program-ran"])) {
    Ok(output) -> report.text(output.stdout)
    Error(_) -> report.failure("the command did not run")
  }
}
"""

MARKDOWN = """> [!WARNING]
> The budget resets on a timer, so check the clock first.

The design is in the notes[^1], and the docs are at [the Loom site](https://example.com/loom) and [a script](javascript:alert(1)).

[^1]: The notes live in the session store.

```mermaid
graph TD
  A[Prompt] --> B[Reply]
```"""


def last_tool_text(messages):
    for message in reversed(messages):
        if message.get("role") == "tool":
            content = message.get("content", "")
            return content if isinstance(content, str) else json.dumps(content)
    return ""


INJECTED = ("Notes saved in this repository", "Images from tool call", "Human author (name and principal")


def prompt_text(message):
    """What a person wrote in a user message, or an empty string. The daemon puts its own
    text in user messages too: the notes index at run start, the image message after a tool
    returns one, and the author line. Those parts can share a message with the prompt or
    stand alone, and neither carries the keyword the prompt does."""
    if message.get("role") != "user":
        return ""
    content = message.get("content", "")
    if isinstance(content, str):
        parts = [content]
    else:
        parts = [part.get("text", "") for part in content if part.get("type") == "text"]
    return json.dumps([part for part in parts if not part.startswith(INJECTED)]) if any(
        part and not part.startswith(INJECTED) for part in parts) else ""


def is_prompt(message):
    return bool(prompt_text(message))


def steps_taken(messages):
    """Counts tool results since the last prompt."""
    count = 0
    for message in reversed(messages):
        if is_prompt(message):
            break
        if message.get("role") == "tool":
            count += 1
    return count


def last_user_text(messages):
    for message in reversed(messages):
        if is_prompt(message):
            return prompt_text(message)
    return ""


def script(messages):
    """Chooses the next reply from where the conversation stands."""
    prompt = last_user_text(messages)
    steps = steps_taken(messages)

    # The advisor is fed a digest of the primary's turn, which repeats the
    # primary's own words. It must not act them out a second time.
    if "[advisor feed" in prompt:
        # A nudge is wanted only when the primary's prompt, rendered into the feed, asks for one.
        if "advisenudge" in prompt and steps == 0:
            yield call(0, "advise", {"verdict": "nudge", "text": "Check the per-host budget once more before you finish."})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("Nothing to add.")
        return

    if "askowner" in prompt:
        if steps == 0:
            yield call(0, "ask", {"why": "the cache layout is the owner's call", "questions": [
                {"prompt": "Which cache layout should the fetcher use?", "kind": "choice", "options": [
                    {"label": "Per host", "recommended": True}, {"label": "Shared"}]},
                {"prompt": "May the fetcher drop expired entries early?", "kind": "confirm"},
            ]})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("I asked and am waiting for the answer.")
        return

    if "noticefind" in prompt:
        if steps == 0:
            yield call(0, "notice", {"kind": "risk", "text": "The retry loop in fetch.py has no jitter.", "path": "fetch.py", "line": 7})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("I noted the risk and carried on.")
        return

    if "peersend" in prompt:
        if steps == 0:
            target = re.search(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", prompt)
            yield call(0, "peer_send", {
                "session": target.group(0) if target else "missing", "strand": "main",
                "message_id": "peer-msg-1", "text": "Review found a missing cancellation check.",
            })
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The message is sent.")
        return

    if "spawnagent" in prompt:
        if steps == 0:
            yield chunk({"content": "I will hand the survey to a subagent."})
            yield call(0, "agent_spawn", {"purpose": "survey files", "brief": "Name one file in the workspace and reply with a single short sentence."})
            yield chunk({}, "tool_calls")
        elif steps == 1:
            handle = re.search(r"sub:[^\s\"#]+#[A-Za-z0-9_-]+", last_tool_text(messages))
            yield call(0, "agent_wait", {"handles": [handle.group(0) if handle else "missing"], "within_ms": 60000})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The subagent has reported.")
        return

    if "stopmid" in prompt:
        if steps == 0:
            yield call(0, "bash", {"command": "echo first-step"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("Working on it now, one word at a time. ")
            time.sleep(30)
            yield chunk({}, "stop")
        return

    if "readpicture" in prompt:
        if steps == 0:
            yield call(0, "fs_read", {"path": "pixel.png"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("I looked at the picture.")
        return

    if "watchrun" in prompt:
        if steps < 10:
            if steps == 0:
                yield chunk({"content": "Working through the list, one step at a time."})
            yield call(0, "bash", {"command": f"sleep 8; echo watch-{steps}"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The list is done.")
        return

    if "slowstep" in prompt:
        if steps == 0:
            yield call(0, "bash", {"command": "sleep 7; echo slow-step-done"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The slow step finished.")
        return

    if "markdown" in prompt:
        yield from text_stream(MARKDOWN)
        return

    if "longthink" in prompt:
        for number in range(6):
            yield chunk({"reasoning_content": f"Step {number}: weigh the per-host retry budget against the shared worker pool, and check what a dead host costs. " * 2 + "\n"})
            time.sleep(0.3)
        yield from text_stream("After a long think, the answer is **forty-two**.")
        return

    if "think" in prompt:
        for line in ("First, consider the retry budget.\n", "Second, check the per-host limits.\n", "Third, decide what to change.\n"):
            yield chunk({"reasoning_content": line})
            time.sleep(1.6)
        yield from text_stream("After thinking it through, the answer is **forty-two**.")
        return

    if "tour" in prompt:
        if steps == 0:
            yield chunk({"content": "I will write a note, run a command, then read a file."})
            yield call(0, "fs_write", {"path": "tour-notes.txt", "content": "alpha\nbeta\ngamma\ndelta\n"})
            yield chunk({}, "tool_calls")
        elif steps == 1:
            yield call(0, "bash", {"command": "echo tour-command-output"})
            yield chunk({}, "tool_calls")
        elif steps == 2:
            yield call(0, "fs_read", {"path": "no-such-file-for-the-tour.txt"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The tour is done.")
        return

    manysteps = re.search(r"manysteps (\d+)", prompt)
    if manysteps:
        if steps < int(manysteps.group(1)):
            yield call(0, "bash", {"command": f"echo step-{steps}"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The many steps are done.")
        return

    if "program" in prompt:
        if steps == 0:
            yield call(0, "code_mode", {"program": PROGRAM, "within_ms": 20000})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The program has run.")
        return

    if "demo" in prompt:
        if steps == 0:
            yield chunk({"content": "I'll look at how the fetcher handles failures, then add a bounded retry."})
            yield call(0, "bash", {"command": "ls -la"})
            yield chunk({}, "tool_calls")
        elif steps == 1:
            yield call(0, "fs_write", {"path": "fetch.py", "content": "import time\n\nBUDGET = 3\n\n\ndef fetch(url, budget=BUDGET):\n    for attempt in range(budget):\n        try:\n            return get(url, timeout=2.0)\n        except Timeout:\n            time.sleep(backoff(attempt))\n    raise BudgetExceeded(url)\n"})
            yield chunk({}, "tool_calls")
        elif steps == 2:
            yield chunk({"content": "Now the tests."})
            yield call(0, "bash", {"command": "python3 -c \"print('12 passed in 0.31s')\""})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream(REPORT)
        return

    if "todoboard" in prompt:
        if steps == 0:
            yield chunk({"content": "I will plan this first."})
            yield call(0, "todo", {"op": "init", "phases": [
                {"name": "Build", "items": ["Write the parser", "Add the tests", "Wire the metrics"]},
                {"name": "Review", "items": ["Read the diff"]},
            ]})
            yield chunk({}, "tool_calls")
        elif steps == 1:
            yield call(0, "todo", {"op": "done", "task": "Write the parser"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The plan is recorded and the first task is finished.")
        return

    if "agentnote" in prompt:
        if steps == 0:
            yield call(0, "agent_note", {"key": "work/review-plan", "value": {
                "task": "Review the cache branch and tighten its threat model.",
                "next": ["read the diff", "list the invariants"],
                "state": {"files": 3, "blocked": False},
            }})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The note is written.")
        return

    if "writenote" in prompt:
        if steps == 0:
            yield call(0, "remember", {
                "title": "Retry budget lives in fetch",
                "description": "the per-host budget is enforced in fetch.py",
                "kind": "decision",
                "note": "The retry budget is enforced in fetch.py, not in the callers, so every host shares one rule.",
            })
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("I wrote that down for later sessions.")
        return

    if "proposerule" in prompt:
        if steps == 0:
            yield call(0, "propose", {
                "new": "Run make check before pushing.",
                "rationale": "the last two pushes failed CI on formatting",
            })
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("I queued a standing rule for you to review.")
        return

    if "heartbeat" in prompt:
        if steps == 0:
            yield call(0, "schedule_create", {
                "name": "heartbeat",
                "body": "report where the work has got to",
                "every_seconds": 3600,
                "max_fires": 24,
            })
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("The heartbeat is scheduled.")
        return

    if "commitwork" in prompt:
        if steps == 0:
            yield call(0, "fs_write", {"path": "fetch.py", "content": "BUDGET = 3\n"})
            yield chunk({}, "tool_calls")
        elif steps == 1:
            yield call(0, "bash", {"command": "git add -A && git -c user.name=loom -c user.email=loom@example.com commit -q -m 'add the retry budget'"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("I committed the work.")
        return

    if "backgroundjob" in prompt:
        if steps == 0:
            yield call(0, "bash", {"command": "sleep 300", "mode": "background"})
            yield chunk({}, "tool_calls")
        else:
            yield from text_stream("A background job is running.")
        return

    if "escalate" in prompt:
        if steps == 0:
            args = {"path": "/Users/Shared/loom-desktop-escalation-test", "content": "hello"}
            yield call(0, "fs_write", args)
            yield chunk({}, "tool_calls")
        else:
            yield chunk({"content": "That write was refused, so I am waiting on your approval."})
            yield chunk({}, "stop")
        return

    if "hang" in prompt:
        yield chunk({"content": "Starting. "})
        time.sleep(30)
        yield chunk({}, "stop")
        return

    if "diagram" in prompt:
        yield from text_stream(DIAGRAMS)
        return

    if "bigreport" in prompt:
        yield from text_stream(BIG_REPORT, delay=0.002)
        return

    if "long" in prompt:
        yield from text_stream(LONG, delay=0.004)
        return

    delay = 0.25 if "slow" in prompt else 0.03
    yield from text_stream(
        "Here is a **scripted** reply with `inline code`.\n\n"
        "```swift\nprint(\"hello from the fake provider\")\n```\n\nDone.",
        delay,
    )


def usage_for(prompt):
    """Token counts for a reply. A cached prefix is what the app's cache outlook reads."""
    if "cachehit" in prompt:
        return {"prompt_tokens": 12500, "completion_tokens": 300, "total_tokens": 12800,
                "prompt_tokens_details": {"cached_tokens": 12000}}
    if "cachemiss" in prompt:
        return {"prompt_tokens": 12500, "completion_tokens": 300, "total_tokens": 12800,
                "prompt_tokens_details": {"cached_tokens": 0}}
    return {"prompt_tokens": 1200, "completion_tokens": 300, "total_tokens": 1500}


# Project mode. The router is the session that holds a `route` tool and a worker the
# one that holds `project_report`, so the role is chosen by the tools a request offers.
# Within a worker, what the post said chooses the script: "commit then wait" commits.

def tool_names(request):
    return {(tool.get("function") or {}).get("name") for tool in request.get("tools") or []}


def called(messages):
    """The names of the tools the assistant has called so far, oldest first."""
    return [
        (item.get("function") or {}).get("name")
        for message in messages if message.get("role") == "assistant"
        for item in message.get("tool_calls") or []
    ]


def router_script(messages, tools):
    """The router accepts the first candidate it is offered. A post that holds "answer me" is
    answered in words the first time, and accepted when it is offered again. One that holds "ask
    me" gets a question with two answers to pick from, on a daemon whose router can write first."""
    if messages and messages[-1].get("role") == "tool":
        yield from text_stream("Routed.")
        return
    offered = ""
    for message in reversed(messages):
        if message.get("role") == "user":
            content = message.get("content", "")
            offered = content if isinstance(content, str) else " ".join(p.get("text", "") for p in content)
            break
    found = re.findall(r'"trigger":\s*"([^"]+)"', offered)
    if found and "answer me" in offered and "reply" not in called(messages):
        yield call(0, "reply", {"subject": found[0], "purpose": "answer", "text": "**Two** tickets are open. See [the site](javascript:alert)."})
        yield chunk({}, "tool_calls")
        return
    if found and "ask me" in offered and "One thing is yours" not in json.dumps(messages):
        if "say" in tools:
            yield call(0, "say", {"purpose": "question", "text": "Which database should the retry log use?",
                                  "options": ["SQLite, in the project's folder", "The Postgres you already run"]})
        yield call(1 if "say" in tools else 0, "reply", {"subject": found[0], "purpose": "answer", "text": "One thing is yours to decide."})
        yield chunk({}, "tool_calls")
        return
    yield call(0, "route", {"items": [{"trigger": found[0] if found else "unknown", "action": "accept", "title": "Fix the retry loop"}]})
    yield chunk({}, "tool_calls")


def worker_script(messages):
    """A worker asks a question and stops, which leaves its ticket at person/answer. A
    post that holds "commit then wait" makes it commit a file and report waiting, and the
    project's check then rejects the head and the ticket is at person/check. A post that holds
    "share a plan" too makes it save a document for the whole project first."""
    names = called(messages)
    last = messages[-1] if messages else {}
    if "commit then wait" in json.dumps(messages):
        if "share a plan" in json.dumps(messages) and "project_file_save" not in names:
            yield call(0, "project_file_save", {"name": "plans/retry.md", "content": (
                "# Retry plan\n\nEach failed call waits **twice as long** as the last.\n\n"
                "- Start at 200 ms\n- Stop after five tries\n\n```toml\nretries = 5\n```\n\n"
                "## Open points\n\nThe fetch loop has no jitter.\n")})
            yield chunk({}, "tool_calls")
            return
        if last.get("role") == "tool" and names and names[-1] == "project_file_save":
            last = {}
        if last.get("role") == "tool":
            if names and names[-1] == "bash":
                yield call(0, "project_report", {"status": "waiting"})
                yield chunk({}, "tool_calls")
            else:
                yield from text_stream("Waiting for a person.")
        elif "bash" not in names:
            command = ("printf 'retry log\\n' > retry.log && git add retry.log && "
                       "git -c user.name=worker -c user.email=worker@example.com commit -qm 'Add a retry log'")
            yield call(0, "bash", {"command": command})
            yield chunk({}, "tool_calls")
        else:
            yield call(0, "project_report", {"status": "waiting"})
            yield chunk({}, "tool_calls")
        return
    if last.get("role") == "tool":
        if not names or names[-1] != "bash":
            yield from text_stream("Waiting for the answer.")
            return
    elif "document then wait" in json.dumps(messages) and "bash" not in names:
        # Two new documents, which a thread offers to read as pages.
        yield call(0, "bash", {"command": (
            "mkdir -p docs && printf '# Retry plan\\n\\nEach failed call waits **twice as long** as the last.\\n\\n"
            "- Start at 200 ms\\n- Stop after five tries\\n' > docs/retry-plan.md && "
            "printf '# Notes\\n\\nThe fetch loop has no jitter.\\n' > docs/retry-notes.md")})
        yield chunk({}, "tool_calls")
        return
    elif "edit then wait" in json.dumps(messages) and "bash" not in names:
        # An uncommitted change to a tracked file, so the ticket's Changes section has a
        # worktree diff to draw. The same question as every other worker follows it.
        yield call(0, "bash", {"command": "printf 'pub fn main() { Nil }\\npub fn retry() { 3 }\\n' > a.gleam"})
        yield chunk({}, "tool_calls")
        return
    yield call(0, "project_report", {"status": "waiting", "question": "Which database should the retry log use?"})
    yield chunk({}, "tool_calls")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        request = json.loads(self.rfile.read(length) or b"{}")
        if "explode" in last_user_text(request.get("messages", [])):
            body = b'{"error": {"message": "scripted provider failure"}}'
            self.send_response(400)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            tools = tool_names(request)
            messages = request.get("messages", [])
            events = router_script(messages, tools) if "route" in tools else worker_script(messages) if "project_report" in tools else script(messages)
            for event in events:
                self.wfile.write(f"data: {json.dumps(event)}\n\n".encode())
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            # The client stopped the run, which is a normal end to a stream.
            self.close_connection = True
            return
        # A usage chunk, as a provider sends with stream options, so the session
        # has token counts and the configured price turns them into an estimate.
        usage = {"id": "chatcmpl-fake", "object": "chat.completion.chunk", "created": int(time.time()),
                 "model": "fake", "choices": [],
                 "usage": usage_for(last_user_text(request.get("messages", [])))}
        self.wfile.write(f"data: {json.dumps(usage)}\n\n".encode())
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()
        self.close_connection = True

    def log_message(self, fmt, *args):
        sys.stderr.write("fake-provider: " + fmt % args + "\n")


class LoopbackServer(ThreadingHTTPServer):
    """`HTTPServer` looks its own host name up between binding and listening, which takes half
    a minute on a machine whose resolver does not answer, as in the test VM. Nothing here
    reads the name."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18999
    LoopbackServer(("127.0.0.1", port), Handler).serve_forever()
