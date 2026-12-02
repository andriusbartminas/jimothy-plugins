---
name: jimothy
description: Keeps a project visible and steerable from Jimothy, the human's macOS command centre for AI projects, by maintaining a small set of files in .planning/jimothy/ (asks, running tasks, priorities, session logs, project manifest). Use this skill at the start and end of every working session in a project that has a .planning/jimothy/ folder or whose CLAUDE.md or AGENTS.md mentions Jimothy, and in those projects whenever you need a decision, approval or action from a human, can see a decision coming, are about to bury a question or a to-do for the human in chat or a log, or are choosing what to work on next. Also use it when the user asks to set a project up for Jimothy or for their dashboard. Use it even if the user never mentions Jimothy in the chat, and especially when several agents or people work on the same project.
---

# Jimothy

Jimothy is a dashboard the human keeps open all day. For every project it shows what is held up because of them and what that costs, whether the project will still ship on time, and what is in their review queue. It is read from files in `.planning/jimothy/`. If you skip them, the project goes dark and your questions never reach the human.

The human runs many projects with several agents each, at dozens of PRs a day. They do not read chat scrollback or planning prose; they read Jimothy. So anything that needs a human goes into a file Jimothy understands, and every session leaves a short, plain-English trace.

Jimothy describes **the work, not the workers**: "Backup clean-up is waiting", not "Agent 2 is waiting". Name things by the task, in a few plain words, everywhere you write.

## Which projects

Follow this skill only when the repo has a `.planning/jimothy/` folder, its `CLAUDE.md` or `AGENTS.md` mentions Jimothy, or the user asks you to set the project up for Jimothy (or "for my dashboard"). Otherwise create no Jimothy files and do not suggest it: many repos belong to clients or teams, and that is the owner's choice.

## The files

| Path | Who writes it | What it is for |
|---|---|---|
| `project.yaml` | You, once; update when status or ship date changes | Name, summary, status, ship date, working hours |
| `asks/<id>.md` | You create and close; Jimothy writes the answer | Decisions, approvals and tasks for the human, now or coming up |
| `now/<session>.yaml` | The jimothy plugin's hooks in Claude Code; you, without them. Never committed | The task a session is doing right now |
| `priorities.yaml` | The human, through Jimothy. Read-only for you | Now / Next / Later order of work |
| `log/<date>-<session>.md` | You, at session end | What changed, what is next, what is stuck |
| `followups.yaml` | Agents, each their own entries | Agreed work deferred to a later session, on repos without GitHub issues |

Each file has one owner: never edit `priorities.yaml`, and never touch an ask's answer fields or `## Answer`. Formats, field rules and examples are in [references/file-format.md](references/file-format.md); read it the first time you create any of these files in a session. Templates are in `assets/templates/`.

## Jimothy's tools

Where the `jimothy_*` tools are available (Claude Code, once the owner turns on Jimothy's tools in the app's setup), use them instead of writing these files by hand. They check the input, fill in your session, refuse duplicates and secrets, and show the work on the board at once.

| Instead of | Use |
|---|---|
| Writing `asks/<id>.md` | `jimothy_ask` |
| Closing an ask this session filed | `jimothy_close_ask` |
| Writing `log/<date>-<session>.md` | `jimothy_log`, which also releases your claims |
| Reading `priorities.yaml` to pick work | `jimothy_next_task`, which also claims the item so no other session takes it |
| Looking for answers to asks this session filed | `jimothy_answers` |
| Nothing: a one-line note on what you are doing now | `jimothy_status` |

The rest of this skill still decides what to ask, close and log; the tools change only how it is written. The file rules stay the fallback: without the tools, or when a tool refuses because it is not a Jimothy project or cannot tell which session is calling, write the files as [references/file-format.md](references/file-format.md) says. When a tool refuses input as a secret, remove it and name where it lives; never write it by hand instead. `jimothy_ask` has no `task` or `assumed` field yet, so name the waiting work in `cost` and, for a reversible ask you carried on with, say in the context which option you went ahead with and what depends on it. `jimothy_answers` and `jimothy_close_ask` cover only asks this session filed: read `asks/` for the rest, and close an earlier session's ask by hand.

## Session routine

### 1. Start

1. If `.planning/jimothy/` is missing, set the project up (below).
2. In Claude Code with the jimothy plugin, the hooks keep `now/` and print your session id: use it as `cli_session` and `session` on your asks, and never write or delete `now/`. Without the plugin, follow the manual `now/` rule in file-format.md.
3. Act on every `answered` ask first, including early answers to `upcoming` ones, and on replies to questions you asked on GitHub. If you carried on with an `assumed` option and the human chose differently, revisit that work before anything else.
4. Re-check your own (`asked_by`, and `session` on a shared project) `open` and `upcoming` asks older than 24 hours: at this pace they are often overtaken, yet look as urgent as new ones. Bring each up to date or close it with a `## Resolution` saying why.
5. Read `priorities.yaml` (or call `jimothy_next_task`) and take work from the top of `now`, then `next`. A `now` item that fixes tracking goes before anything else. A request in this chat wins over the file.
6. With GSD, read the `.planning/STATE.md` frontmatter for the current position. Do not copy roadmap or state into Jimothy files.

### 2. During work

**Keep a task list** whose in-progress item is named in task language ("Restore test", not "Run the tests"): that name is what the board shows.

**Raise asks; do not bury questions.** When you need a human decision, approval or action you cannot settle from the code, docs, architecture decisions or sensible defaults, file an ask. If the human is in this chat and can answer now, ask with your question tool (in Claude Code, `AskUserQuestion`), two to four options, recommendation first, and record the outcome where the project records decisions (GSD: `STATE.md` Decisions). Never end a reply with a question in prose: people skim, so it is neither answered nor brought back. The hook files one left unanswered as an ask with no cost or options; filing it yourself is better. File an ask whenever you have no question tool, the answer will not come in this session, it affects other agents or people, or the session is ending. On a GitHub issue that already holds the discussion, you may ask there instead; see "Asking on GitHub" in file-format.md.

**Decide whether the work waits:**

- **Reversible**: carry on with your recommended option, `holding: false` and `assumed: <option id>`, and say in the context which work depends on it.
- **Irreversible or sensitive**: stop that work and set `holding: true` (with the plugin, that and `cli_session` are all holding needs). Sensitive means deleting or migrating data; money or billing; production deploys or infrastructure; credentials, permissions or security posture; anything that reaches clients, users or the public; contractual or legal commitments; contradicting an agreed architecture decision. Continue with other unblocked work, or end the session cleanly.

When unsure, treat it as irreversible: a wrongly held task costs one click, a wrongly assumed deletion far more.

**Say what it costs.** Every ask has a `cost` sentence, as concrete as you can: "About 6 PRs of work are queued behind it" beats "Plan 04-03 is blocked", which beats "Waiting for an answer". Jimothy sorts the human's attention by it.

**Declare decisions you can see coming** (a retention period, a naming choice, a launch-day option) as `status: upcoming` with `expected_at`, so the human can decide early and nobody stops when you get there.

**Stay wakeable.** With `autostart: on`, before you stop with something waiting on the human, arm the inbox watch, and claim an answered ask before acting on it; the procedure is "Waiting for an answer" in file-format.md.

**Write asks for a busy person glancing at a dashboard:**
- The title is the question itself, under about 70 characters.
- The context is at most about six sentences: why it matters, what you found, what each option leads to. No jargon or GSD codes left unexplained.
- Two to four concrete options, one `recommended` unless you truly have no view, phrased as what will happen: "Keep for 30 days", not "Option A".
- Set `needed_by` only from a real date. Never put secrets, tokens or credential values in any Jimothy file; name where a secret lives.

### 3. End

Before the session ends (goodbye, task done, a holding ask, or the context nearly full):

1. Turn anything left for the human into an ask with a cost and options: something they must do is `type: task` with what they need in `## Prepared`, a choice is `type: decision`. A log line, chat message, PR body or "Next:" bullet is never enough; name the ask id where the log mentions it. Your PR needs no ask: Jimothy shows open PRs.
2. Track every follow-up you defer ("left for later", "out of scope", "not in this PR"): a linked GitHub issue where the repo uses issues, otherwise a `followups.yaml` entry. Link each instead of only listing it.
3. Close asks you have acted on, with `closed_at` and a one- or two-sentence `## Resolution`. A task answered `done` is the human's word, not proof: check the work where you can and say how; if it does not check out, leave it open and say what is missing in `## Prepared`.
4. Write one log entry (`jimothy_log` where available): a few plain bullets under Changed, Next and Stuck ("Stuck" names the holding ask; an empty section says "Nothing").
5. With GSD, make sure the `STATE.md` frontmatter (status, stopped_at, last_activity, progress) is true; Jimothy shows it as the headline.
6. If the project status or ship date changed, update `project.yaml`.

## Committing

Jimothy reads your working copy directly, with or without a remote. Commit these files with your normal work on your branch, so teammates' machines see them; never push to main just for them. `now/` is never committed. With `commit: false` in `project.yaml`, list `.planning/jimothy/` in `.git/info/exclude` and stage nothing. Stacked PRs: see "Committing" in file-format.md.

## Setting up a project

1. Create `project.yaml` from the template: `name` and a one-line `summary` from the README, `CLAUDE.md` or `.planning/PROJECT.md`; `status: active` and `commit: true` unless told otherwise; `gsd: true` if `.planning/STATE.md` exists; `ship_at` only from a stated date.
2. Create `asks/`, `log/` and `now/` (a `.gitkeep` in `asks/` and `log/`), and add `.planning/jimothy/now/` to `.gitignore`.
3. Seed `priorities.yaml` from the template with empty lists; it is the human's file.
4. If `CLAUDE.md` (or `AGENTS.md`) does not mention Jimothy, add: `This project reports to Jimothy: follow the jimothy skill at the start and end of every session.`
5. Mention the setup in the log. Do not install GSD or invent a roadmap for Jimothy.

## Several agents at once

Assume others are working in the same repo or another worktree right now. Never edit an ask you did not create, except to close it once you have acted on its answer. Before filing an ask, check `asks/` for an open or upcoming one on the same question and reference it instead. In `followups.yaml`, add and close only your own entries, unless you have just done the work another describes; then mark it done and say so.
