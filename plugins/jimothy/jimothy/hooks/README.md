# Jimothy Claude Code hooks

These hooks keep `.planning/jimothy/now/<session>.yaml` for every Claude Code session, so the
dashboard shows what each session is doing and when it waits, without the agent writing that file.
When Claude Code is blocked on a permission prompt, one of them sets the file to `state: waiting`.

None of them approves or denies a permission. Peon-ping and other hooks can keep
running on the same event.

## Install

With the Claude Code plugin (`/plugin install jimothy@jimothy-plugins`), these hooks are installed and kept up to date for you (`hooks.json`); nothing else to do.

Without the plugin, from a source checkout:

```bash
./skill/jimothy/hooks/install.sh
```

Then merge the printed `SessionStart`, `PermissionRequest`, `PostToolUse`, `UserPromptSubmit`, `Stop` and `SessionEnd` entries
into `~/.claude/settings.json`. Where an event already has entries, add these to its list.

Self-test: `./skill/jimothy/hooks/test-hooks.sh` runs every hook against synthetic stdin JSON in a
throwaway folder.

## Session file (SessionStart, UserPromptSubmit, Stop, SessionEnd)

`jimothy-session.sh` owns `now/<session_id>.yaml` for the session; agents must not write or delete it.

- SessionStart creates or refreshes it (`created_by: session-hook`, `state: running`, `task`,
  `task_source`, `started_at`, `updated_at`, `branch`, `cli_session`, `transcript`); a resumed session
  keeps its task and `started_at`. It writes `now/.gitignore` (`*`) if missing, deletes other
  `session-hook` files whose transcript and file have been quiet for 6 hours (never a file without that
  tag), and prints the session id to use as `cli_session` on asks.
- UserPromptSubmit (async) records the first line of the prompt as `last_prompt` and clears a pending question.
- Stop refreshes `task`, `updated_at` and `branch` (and `started_at` when the task changes). It sets
  `state: waiting` and `ask: <id>` while an `open` ask with `holding: true` names this session as
  `cli_session`, otherwise `state: running`, and clears a permission wait. It also records a buried
  question (below).
- SessionEnd files a question still pending as an ask (below), then deletes the file and hands the payload to the local store (below). It reads no transcript and runs no git, so it stays fast.

The task is the in-progress item of the session's task list (TodoWrite, TaskCreate/TaskUpdate, or the
desktop app's plan), read from the last 8 MB of the transcript; else the session title; else the
prompt, cut to 60 characters; else `Working`. `task_source` says which (`list`, `title`, `prompt`,
`none`). Text that looks like a secret (`ghp_`, `sk-`, `AKIA`, `token=`, 32+ base64 or hex characters
and similar) is never stored: such a prompt gives the task `Working`.

## Permission waits

- Skips repos without `.planning/jimothy/`
- Updates an existing `now/` file for the session when possible, tagging it `waiting_on: permission`
- Creates a short waiting file if none exists (`task: Waiting on permission`, `created_by: permission-hook`)
- Always exits 0

## Clearing the wait

`jimothy-permission-clear.sh` runs on `PostToolUse` (the approved tool has run); the session hook
clears a permission wait on `UserPromptSubmit` (you typed, often after denying) and `Stop` (the reply
ended). It acts only on a permission wait (`waiting_on: permission`, or a file the permission hook
created), never on another kind of wait. For the same session id it:

- deletes the `now/` file the permission hook created;
- sets `state: running` on an agent's own file that the hook marked waiting, keeping its task;
- leaves alone a wait the agent set itself on an ask (`ask:` names an ask id), and every other session's file.

It runs after every tool call, so it checks the session's file with `grep` first and starts Python
only when that file is waiting (about 20 ms when there is nothing to do). It is async and always exits 0.

If a session crashes before it can clear, Jimothy itself stops showing the wait: a `state: waiting`
file with no `ask` that has not changed for 10 minutes (neither `updated_at` nor the file) counts as
stale. A file the hook created is hidden; an agent's file shows as running. A real permission prompt
left unanswered for over 10 minutes therefore drops off the board too, though the session still shows it.

## No buried questions (Stop, SessionEnd)

At Stop, `jimothy-session.sh` checks the reply (`last_assistant_message`, else the transcript). If its
last paragraph ends with a question for the human and the turn did not use `AskUserQuestion`, it:

- records it in the session file: `state: waiting`, `waiting_on: reply`, `question` (200 characters at
  most), `question_at`, and the closing paragraph as `question_context`;
- blocks once with a reason: ask it with `AskUserQuestion` (two to four options, recommendation first),
  or file a Jimothy ask if the answer will not come in this session. Never twice in a row
  (`stop_hook_active`), so a rhetorical question costs one extra turn at most.

A later reply that no longer ends with a question, or a new prompt from you, clears the record. If the
session ends with it still there (SessionEnd, or the SessionStart sweep after a crash) and the session
filed no ask after `question_at`, the hook writes `asks/<YYYYMMDD-HHMM>-<slug>.md`: `type: decision`,
`risk: reversible`, `holding: false`, no options, `created_by: question-hook`, a fixed cost sentence and
the closing paragraph as `## Context`. It is created with `O_EXCL` (`-2`, `-3` on a clash) and never
through a symlinked `asks/` folder or file. Code blocks are ignored, questions earlier in the reply are
fine, and question text is stored only after the secret scrub (token-shaped runs become `[removed]`).

## Local store (every event)

When the Jimothy app is installed, it links `~/Library/Application Support/Jimothy/bin/jimothy-cli` to
the copy in the app. `jimothy-cli.sh` hands each hook payload to `jimothy-cli hook`, which records
sessions, waits and events in the app's local database, and at SessionStart and SessionEnd runs
`jimothy-cli mirror` on the project (a worktree mirrors as its main checkout). It runs from its own
async entries, so the file work above never waits on it; only SessionEnd calls it in line, from
`jimothy-session.sh` after the file work, since the session is ending.

The plugin does not ship the binary, and nothing above depends on it. If the path is not executable the
script does nothing; the binary's output is discarded and its errors ignored, so a missing or broken
binary changes nothing on the board, which still reads the files. `JIMOTHY_CLI` overrides the path, for
`test-hooks.sh`.
