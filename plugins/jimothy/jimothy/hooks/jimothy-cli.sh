#!/usr/bin/env bash
# Claude Code hook: hand the hook payload to Jimothy's local store (`jimothy-cli hook`), and at
# SessionStart and SessionEnd re-mirror the project's files (`jimothy-cli mirror`).
# Installed by the jimothy Claude Code plugin, or by hand with skill/jimothy/hooks/install.sh
# Runs from its own async entries in hooks.json, and in line from jimothy-session.sh at SessionEnd,
# so the file work of the other hooks never waits on it. The binary comes with the Jimothy app; the
# plugin does not ship it. Fail-open: without an executable binary this does nothing, its output is
# discarded and its errors ignored, so the board, which reads files, never depends on it.
# JIMOTHY_CLI overrides the binary path, for test-hooks.sh. Always exits 0.
set -u

CLI=${JIMOTHY_CLI:-"$HOME/Library/Application Support/Jimothy/bin/jimothy-cli"}
[ -x "$CLI" ] || exit 0

INPUT=$(cat || true)
# The store's process map needs the claude pid: this script's parent, not this shell (design section 4.4).
printf '%s' "$INPUT" | CLAUDE_PID=${CLAUDE_PID:-$PPID} "$CLI" hook >/dev/null 2>&1 || true

event=$(printf '%s' "$INPUT" | grep -o '"hook_event_name" *: *"[^"\\]*"' | head -1 | sed 's/.*: *"//; s/"$//')
case "$event" in SessionStart | SessionEnd) ;; *) exit 0 ;; esac

# Mirror only a Jimothy project: a mirror run creates a project row, and rows are never deleted.
dir=$(printf '%s' "$INPUT" | grep -o '"cwd" *: *"[^"\\]*"' | head -1 | sed 's/.*: *"//; s/"$//')
dir=${dir:-${CLAUDE_PROJECT_DIR:-$PWD}}
[ -d "$dir/.planning/jimothy" ] || exit 0

# A worktree mirrors as its main checkout, the rule Hook.projectRoot applies: its .git file reads
# `gitdir: <main git dir>/worktrees/<name>`.
root=$dir
if [ -f "$dir/.git" ]; then
  gitdir=$(sed -n '1s/^gitdir: *//p' "$dir/.git" 2>/dev/null)
  [ -n "$gitdir" ] && gitdir=$(cd "$dir" 2>/dev/null && cd "$gitdir" 2>/dev/null && pwd)
  case "$gitdir" in /*/worktrees/*) root=${gitdir%/*/worktrees/*} ;; esac
fi
"$CLI" mirror "$root" </dev/null >/dev/null 2>&1 || true
exit 0
