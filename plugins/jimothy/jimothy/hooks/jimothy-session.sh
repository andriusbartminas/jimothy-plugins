#!/usr/bin/env bash
# Claude Code SessionStart / UserPromptSubmit / Stop / SessionEnd hook: keep this session's
# .planning/jimothy/now/<session_id>.yaml for the whole session, so agents never write or delete it.
# Installed by the jimothy Claude Code plugin, or by hand with skill/jimothy/hooks/install.sh
# SessionStart creates or refreshes the file and sweeps files of sessions quiet for 6 hours;
# UserPromptSubmit records the scrubbed prompt and clears a pending question; Stop refreshes the task
# and the wait on a holding ask, and records a question left at the end of the reply (sending it back
# once); SessionEnd files a question still pending as an ask, then deletes the file.
# Only in projects with .planning/jimothy/. Always exits 0.
set -uo pipefail

INPUT=$(cat || true)

# SessionEnd hands the payload to the local store in line, after the file work: the session is
# ending, so an async entry might not finish. The other events reach it from their own async entries
# in hooks.json. jimothy-cli.sh finds the project itself (a subfolder too), so this runs outside the
# check below as well.
event=$(printf '%s' "$INPUT" | grep -o '"hook_event_name" *: *"[^"\\]*"' | head -1 | sed 's/.*: *"//; s/"$//' || true)
finish() {
  [ "$event" = SessionEnd ] && printf '%s' "$INPUT" | "$(dirname "$0")/jimothy-cli.sh" >/dev/null 2>&1
  exit 0
}

# Outside a Jimothy project do nothing else, before any interpreter starts.
dir=$(printf '%s' "$INPUT" | grep -o '"cwd" *: *"[^"\\]*"' | head -1 | sed 's/.*: *"//; s/"$//' || true)
dir=${dir:-${CLAUDE_PROJECT_DIR:-$PWD}}
[ -d "$dir/.planning/jimothy" ] || finish

# -I keeps the project folder and PYTHON* variables off the import path.
python3 -I - "$INPUT" <<'PY' || true
import json, os, re, subprocess, sys, time
from datetime import datetime
from pathlib import Path

raw = sys.argv[1] if len(sys.argv) > 1 else ""
try:
    data = json.loads(raw) if raw.strip() else {}
except Exception:
    sys.exit(0)
if not isinstance(data, dict):
    sys.exit(0)

event = data.get("hook_event_name") or ""
cwd = Path(data.get("cwd") or os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
jimothy = cwd / ".planning" / "jimothy"
now_dir = jimothy / "now"
asks_dir = jimothy / "asks"
# A symlinked folder or file must never redirect a write or a delete, so refuse them all.
if not jimothy.is_dir() or any(p.is_symlink() for p in (cwd / ".planning", jimothy, now_dir)):
    sys.exit(0)

session_raw = str(data.get("session_id") or "claude")
safe = re.sub(r"[^A-Za-z0-9._-]", "-", session_raw[:64]) or "claude"
target = now_dir / f"{safe}.yaml"
if target.is_symlink():
    sys.exit(0)

TOKEN = re.compile(
    r"gh[pousr]_\w+|github_[p]at_\w+|sk-[\w-]{8,}|xox[a-z]-[\w-]+|AKIA[0-9A-Z]{12,}|-----BEGIN"
    r"|(?i:\b(?:api[_-]?key|key|token|secret|password|passwd)\s*[=:]\s*\S+)"
)
LONG = re.compile(r"[A-Za-z0-9+/=_-]{32,}")

def clean(text):
    """First line of text, or None when it holds anything token-shaped (never stored, never shown)."""
    if not isinstance(text, str):
        return None
    if TOKEN.search(text) or any(re.search(r"\d", m) for m in LONG.findall(text)):
        return None
    line = next((l.strip() for l in text.splitlines() if l.strip()), "")
    return line or None

def scrub(text):
    """Text with every token-shaped run replaced, for reply text that is kept."""
    text = TOKEN.sub("[removed]", text)
    return LONG.sub(lambda m: "[removed]" if re.search(r"\d", m.group()) else m.group(), text)

def cut(text, limit):
    if len(text) <= limit:
        return text
    head = text[:limit + 1].rsplit(" ", 1)[0] if " " in text[:limit + 1] else text[:limit]
    return head.rstrip(" ,;:-") or text[:limit]

def field(text, key):
    m = re.search(rf"(?m)^{re.escape(key)}:[ \t]*(.*?)[ \t]*$", text)
    if not m:
        return ""
    v = m.group(1)
    if v.startswith('"'):
        try:
            return json.loads(v)
        except Exception:
            pass
    v = re.sub(r"\s+#.*$", "", v)
    return "" if v in ("null", "~") else v.strip("\"'")

def set_field(text, key, value):
    line = f"{key}: {value}"
    pat = re.compile(rf"(?m)^{re.escape(key)}:.*$")
    if pat.search(text):
        return pat.sub(lambda _: line, text, count=1)
    return text.rstrip("\n") + ("\n" if text.strip() else "") + line + "\n"

def drop_field(text, key):
    return re.sub(rf"(?m)^{re.escape(key)}:.*\n?", "", text)

def write(path, text):
    tmp = path.with_name(path.name + ".tmp")
    tmp.unlink(missing_ok=True)   # removes a planted symlink itself, never what it points at
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)

def tail(transcript):
    """Lines of the transcript's last 8 MB, or [] when it cannot be read."""
    try:
        fh = open(transcript, "rb")
    except Exception:
        return []
    # shortcut: reads only the last 8 MB, so a list made earlier is missed; keep an offset cache if Stop passes ~300 ms.
    with fh:
        size = os.fstat(fh.fileno()).st_size
        if size > 8 << 20:
            fh.seek(size - (8 << 20))
            fh.readline()
        return fh.read().splitlines()

def last_turn(transcript):
    """Text and tool names of the assistant messages since the last human prompt."""
    texts, tools = [], []
    for line in tail(transcript):
        try:
            entry = json.loads(line)
            kind, content = entry.get("type"), (entry.get("message") or {}).get("content")
            if kind == "user" and (isinstance(content, str) or isinstance(content, list) and any(
                    isinstance(c, dict) and c.get("type") == "text" for c in content)):
                texts, tools = [], []   # a new human prompt starts a new turn
            elif kind == "assistant" and isinstance(content, list):
                for b in content:
                    if isinstance(b, dict) and b.get("type") == "text":
                        texts.append(b.get("text") or "")
                    elif isinstance(b, dict) and b.get("type") == "tool_use":
                        tools.append(b.get("name") or "")
        except Exception:
            continue
    return texts, tools

def closing_question(reply):
    """(question, closing paragraph) when the reply's closing paragraph ends with a question, else None."""
    reply = re.sub(r"```.*?```", "", reply or "", flags=re.S).strip()   # code blocks do not count
    paragraphs = [p.strip() for p in re.split(r"\n\s*\n", reply) if p.strip()]
    sentences = [s for s in re.split(r"(?<=[.!?])\s+", paragraphs[-1]) if s.strip()] if paragraphs else []
    if not sentences or not sentences[-1].rstrip(" *_)\"'").endswith("?"):
        return None
    return sentences[-1].strip(), paragraphs[-1]

def clear_question(text):
    for key in ("question", "question_at", "question_context"):
        text = drop_field(text, key)
    if field(text, "waiting_on") == "reply":
        text = drop_field(text, "waiting_on")
        if not field(text, "ask"):
            text = set_field(text, "state", "running")
    return text

def when(value):
    try:
        return datetime.fromisoformat(value).astimezone()
    except Exception:
        return None

def promote(body):
    """File a question still pending in a now file as an ask, unless the session filed one after it."""
    question, session = field(body, "question"), field(body, "cli_session")
    if field(body, "waiting_on") != "reply" or not question or asks_dir.is_symlink():
        return
    asked = when(field(body, "question_at"))
    asks_dir.mkdir(exist_ok=True)
    for path in asks_dir.glob("*.md"):
        try:
            if path.is_symlink() or not path.is_file():
                continue
            head = path.read_text(encoding="utf-8", errors="replace")[:8192].split("\n---", 1)[0]
        except Exception:
            continue
        filed = when(field(head, "asked_at"))
        # Asks often carry minutes only, so one filed in the same minute as the question counts.
        if session and field(head, "cli_session") == session and filed and asked and filed >= asked.replace(second=0):
            return
    q = lambda v: json.dumps(v, ensure_ascii=False) if v else "null"
    slug = "-".join(re.findall(r"[a-z0-9]+", question.lower())[:6])[:48].strip("-") or "question"
    base = f"{datetime.now():%Y%m%d-%H%M}-{slug}"
    for n in range(1, 100):
        name = base if n == 1 else f"{base}-{n}"
        lines = ["---", "version: 2", f"id: {name}", "type: decision", "status: open",
                 f"title: {q(cut(question, 70))}", f"task: {q(field(body, 'task') or 'Working')}",
                 f"cost: {q(COST)}", "risk: reversible", "holding: false", "assumed: null",
                 "asked_by: claude-code", "created_by: question-hook", f"cli_session: {q(session)}",
                 f"branch: {q(field(body, 'branch'))}", f"asked_at: {q(stamp)}", "options: []",
                 "answer: null", "answered_by: null", "answered_at: null", "closed_at: null", "---", "",
                 "## Context", "", field(body, "question_context") or question, "",
                 "## Prepared", "", "## Answer", "", "## Resolution", ""]
        try:   # O_EXCL never follows or replaces a planted symlink: that name counts as taken
            fd = os.open(asks_dir / f"{name}.md", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
        except FileExistsError:
            continue
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write("\n".join(lines))
        return

COST = "Not stated: filed by the Jimothy hook when the session ended with this question unanswered."
REASON = ("Your reply ends with a question for the human in prose. People skim long replies, so it will "
          "not be answered. Ask it with AskUserQuestion (two to four options, recommendation first), "
          "or if the answer will not come in this session, file it as a Jimothy ask "
          "(.planning/jimothy/asks/). If it was rhetorical, end the reply without it.")
stamp = datetime.now().astimezone().isoformat(timespec="seconds")

if event == "SessionEnd":   # nothing slow here: no git, no transcript
    try:
        if target.is_file():
            promote(target.read_text(encoding="utf-8", errors="replace"))
    finally:
        target.unlink(missing_ok=True)
    sys.exit(0)

def list_task(transcript):
    """In-progress item of the session's task list, from the transcript; best effort."""
    lines = tail(transcript)
    todo = plan = None
    tasks, pending, current = {}, {}, None
    for line in lines:
        if b"TodoWrite" not in line and b"Task" not in line and b"update_plan" not in line:
            continue
        try:
            entry = json.loads(line)
            content = (entry.get("message") or {}).get("content")
            if entry.get("isSidechain") or not isinstance(content, list):
                continue
            for b in content:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "tool_result" and b.get("tool_use_id") in pending:
                    res = entry.get("toolUseResult")
                    tid = res.get("task", {}).get("id") if isinstance(res, dict) and isinstance(res.get("task"), dict) else None
                    m = re.search(r"Task #(\w+)", json.dumps(b.get("content")))
                    tid = str(tid or (m.group(1) if m else len(tasks) + 1))
                    tasks[tid] = pending.pop(b["tool_use_id"])
                    continue
                if entry.get("type") != "assistant" or b.get("type") != "tool_use":
                    continue
                name, inp = b.get("name"), b.get("input") or {}
                if name == "TodoWrite":
                    item = next((t for t in inp.get("todos") or [] if t.get("status") == "in_progress"), None)
                    current = item and (item.get("activeForm") or item.get("content"))
                elif name == "TaskCreate":
                    pending[b.get("id")] = dict(inp, status="pending")
                elif name == "TaskUpdate":
                    t = tasks.setdefault(str(inp.get("taskId")), {})
                    t.update({k: inp[k] for k in ("status", "subject", "activeForm") if k in inp})
                    item = next((t for t in tasks.values() if t.get("status") == "in_progress"), None)
                    current = item and (item.get("subject") or item.get("activeForm"))
                elif name == "mcp__ccd_turn__update_plan":
                    if isinstance(inp.get("items"), list):
                        plan = [dict(i) for i in inp["items"] if isinstance(i, dict)]
                    if plan is None:
                        continue
                    if inp.get("advance"):
                        i = next((n for n, p in enumerate(plan) if p.get("status") == "in_progress"), -1)
                        if i >= 0:
                            plan[i]["status"] = "completed"
                        nxt = next((p for p in plan[i + 1:] if p.get("status") == "pending"), None)
                        if nxt:
                            nxt["status"] = "in_progress"
                    for n in inp.get("done") or []:
                        if isinstance(n, int) and 0 < n <= len(plan):
                            plan[n - 1]["status"] = "completed"
                    if isinstance(inp.get("start"), int) and 0 < inp["start"] <= len(plan):
                        plan[inp["start"] - 1]["status"] = "in_progress"
                    item = next((p for p in plan if p.get("status") == "in_progress"), None)
                    current = item and item.get("content")
        except Exception:
            continue
    return current

def derive(text, transcript):
    for source, value, limit in (
        ("list", transcript and clean(list_task(transcript)), 120),
        ("title", field(text, "session_title"), 120),
        ("prompt", field(text, "last_prompt"), 60),
    ):
        if value:
            return cut(value, limit), source
    return "Working", "none"

def set_task(text, task, source, stamp):
    if field(text, "task") != task:
        text = set_field(text, "started_at", json.dumps(stamp))
    text = set_field(text, "task", json.dumps(task))
    return set_field(text, "task_source", source)

def branch():
    try:
        return subprocess.check_output(["git", "-C", str(cwd), "rev-parse", "--abbrev-ref", "HEAD"],
                                       text=True, stderr=subprocess.DEVNULL, timeout=2).strip()
    except Exception:
        return ""

def holding_ask():
    """Id of an open ask this session is holding on, or ''."""
    if asks_dir.is_symlink() or not asks_dir.is_dir():
        return ""
    for path in sorted(asks_dir.glob("*.md")):
        try:
            if path.is_symlink() or not path.is_file():
                continue
            head = path.read_text(encoding="utf-8", errors="replace")[:8192].split("\n---", 1)[0]
        except Exception:
            continue
        if (field(head, "status") == "open" and field(head, "holding") == "true"
                and field(head, "cli_session") in (session_raw, safe)):
            return field(head, "id") or path.stem
    return ""

transcript = data.get("transcript_path") or ""
existed = target.is_file()
text = target.read_text(encoding="utf-8", errors="replace") if existed else ""
owned = existed and field(text, "created_by") == "session-hook"
if not existed:
    text = "\n".join(["version: 2", f"session: {safe}", "agent: claude-code", "created_by: session-hook",
                      "state: running", 'task: "Working"', "task_source: none",
                      f"started_at: {json.dumps(stamp)}", "ask: null", ""])
now_dir.mkdir(exist_ok=True)
text = set_field(text, "created_by", "session-hook")
text = set_field(text, "updated_at", json.dumps(stamp))
text = set_field(text, "cli_session", json.dumps(session_raw[:64]))
if transcript:
    text = set_field(text, "transcript", json.dumps(str(transcript)))

if event == "SessionStart":
    title = clean(data.get("session_title"))
    if title:
        text = set_field(text, "session_title", json.dumps(title))
    if not owned:   # resume keeps started_at and task
        text = set_task(text, *derive(text, transcript), stamp)
    b = branch()
    text = set_field(text, "branch", json.dumps(b) if b else "null")
    gitignore = now_dir / ".gitignore"
    if not gitignore.exists() and not gitignore.is_symlink():
        try:
            fd = os.open(gitignore, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
            os.write(fd, b"*\n")
            os.close(fd)
        except OSError:
            pass
    # Sweep files of sessions that ended without SessionEnd (crash, killed): only this hook's own
    # files, quiet for 6 hours by both the transcript and the file itself.
    cutoff = time.time() - 6 * 3600
    for other in now_dir.glob("*.yaml"):
        try:
            if other == target or other.is_symlink() or not other.is_file():
                continue
            body = other.read_text(encoding="utf-8", errors="replace")
            if field(body, "created_by") != "session-hook":
                continue
            tr = field(body, "transcript")
            last = max(other.stat().st_mtime, os.stat(tr).st_mtime if tr and os.path.exists(tr) else 0)
            if last < cutoff:
                try:
                    promote(body)
                finally:
                    other.unlink()
        except Exception:
            continue
    print(f"Jimothy: this session's id is {safe}; put it as cli_session on every ask you file.")
    print("Jimothy: hooks keep .planning/jimothy/now/ for this session; do not write or delete it.")

elif event == "UserPromptSubmit":
    prompt = clean(data.get("prompt"))
    text = set_field(text, "last_prompt", json.dumps(cut(prompt, 200)) if prompt else "null")
    text = clear_question(text)   # the owner has replied
    if field(text, "task_source") not in ("list", "title"):
        text = set_task(text, *derive(text, None), stamp)

elif event == "Stop":
    text = set_task(text, *derive(text, transcript), stamp)
    b = branch()
    text = set_field(text, "branch", json.dumps(b) if b else "null")
    ask = holding_ask()
    text = set_field(text, "state", "waiting" if ask else "running")
    text = set_field(text, "ask", ask if ask else "null")
    reply = data.get("last_assistant_message")
    texts, tools = ([reply], None) if isinstance(reply, str) else last_turn(transcript)
    found = closing_question(texts[-1]) if texts else None
    if found and tools is None:   # the payload names no tools, so read the transcript only when needed
        tools = last_turn(transcript)[1]
    if found and "AskUserQuestion" not in tools:
        question = cut(scrub(found[0]), 200)
        if field(text, "question") != question or not field(text, "question_at"):
            text = set_field(text, "question_at", json.dumps(stamp))
        text = set_field(text, "question", json.dumps(question))
        text = set_field(text, "question_context", json.dumps(scrub(found[1])[:4000]))
        text = set_field(text, "state", "waiting")
        text = set_field(text, "waiting_on", "reply")
    else:
        text = clear_question(text)
else:
    sys.exit(0)

if field(text, "waiting_on") == "permission":   # the session has moved on from the prompt
    text = drop_field(text, "waiting_on")
    if event != "Stop" and not field(text, "ask"):
        text = set_field(text, "state", "running")
write(target, text)
if event == "Stop" and field(text, "waiting_on") == "reply" and not data.get("stop_hook_active"):
    print(json.dumps({"decision": "block", "reason": REASON}))
PY

finish
