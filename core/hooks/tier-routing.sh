#!/usr/bin/env bash
#
# UserPromptSubmit hook — injects the top-tier delegation rubric, but only
# when the session is actually running on a top-tier model.
#
# Why: this used to be model-blind (no model field is given to hooks) and
# injected generic text on every turn. We now derive the model ourselves by
# reading the tail of the transcript for the last `.message.model` seen.
# Top-tier sessions (fable/mythos/opus) get the plan-and-delegate rubric.
# Haiku sessions get a one-line label (cheap tier, writes allowed, no
# delegation required). Every other model (sonnet, etc.) gets no injected text.
#
# Why fail open / fail silent on every error path: this hook runs on EVERY
# user prompt. A crash, a missing transcript, a malformed JSONL line, or an
# unknown model must never block or corrupt the prompt. When we cannot prove
# the session is top-tier, we say nothing — silence is always safe here;
# emitting the rubric to a cheap session is not.
#
# Contract: read JSON on stdin, emit hookSpecificOutput.additionalContext on
# stdout (or nothing), exit 0. Exit 2 would BLOCK and erase the prompt —
# never do that here. Timeout is 30s; this must stay dependency-light,
# read only a bounded tail of the transcript, and never touch the network.

set -uo pipefail

# --- Local add-on (core/hooks/README.md "Local add-on"). This block is
# byte-identical in tier-routing.sh and tier-guard.sh; a test holds them equal.
# local_addon <name> <arg> <stdin-text>: runs $HOME/.claude/hooks/<name> as a
# child process (never sourced) under a fixed 2s budget (TERM to its process
# group, then KILL 1s later), stderr discarded. Its stdin and stdout are private
# temp files, never pipes, so a child it leaves behind cannot hold the hook past
# the budget; the temp dir is removed on every path. Prints its stdout and
# returns its exit status; stdout over 16384 bytes is a failure (125, nothing
# printed). Returns 125 without running anything when the add-on is absent or
# fails a guard: the path and its readlink -f target are regular executable
# files owned by this user and neither group- nor world-writable; the path
# itself (lstat, so a link) is owned by this user; the target's directory is
# owned by this user or root and neither group- nor world-writable. The path
# comes from $HOME only; no env var, cwd or forge path can move it. Linux only
# (GNU stat, readlink -f, timeout); any failed check means absent.
local_addon() (
  home="${HOME:-}"
  case "$home" in /*) ;; *) exit 125 ;; esac
  path="$home/.claude/hooks/$1"
  [ -e "$path" ] || exit 125
  command -v timeout >/dev/null 2>&1 || exit 125
  target="$(readlink -f -- "$path" 2>/dev/null)" || exit 125
  [ -n "$target" ] || exit 125
  [ "$(stat -c %u -- "$path" 2>/dev/null)" = "$EUID" ] || exit 125
  for f in "$path" "$target"; do
    [ -f "$f" ] && [ -x "$f" ] && [ -O "$f" ] || exit 125
  done
  dir="${target%/*}"
  [ -n "$dir" ] || dir=/
  [ -d "$dir" ] || exit 125
  case "$(stat -c %u -- "$dir" 2>/dev/null)" in "$EUID"|0) ;; *) exit 125 ;; esac
  for f in "$path" "$target" "$dir"; do
    mode="$(stat -L -c %a -- "$f" 2>/dev/null)" || exit 125
    case "$mode" in ''|*[!0-7]*) exit 125 ;; esac
    [ $(( 8#$mode & 8#022 )) -eq 0 ] || exit 125
  done
  tmp="$(mktemp -d 2>/dev/null)" || exit 125
  trap 'rm -rf -- "$tmp"' EXIT
  trap 'exit 125' HUP INT TERM
  printf '%s' "$3" >"$tmp/in" 2>/dev/null || exit 125
  timeout -k 1 2 "$target" "$2" <"$tmp/in" >"$tmp/out" 2>/dev/null
  rc=$?
  [ "$(head -c 16385 -- "$tmp/out" 2>/dev/null | wc -c)" -le 16384 ] || exit 125
  head -c 16384 -- "$tmp/out" 2>/dev/null
  exit "$rc"
)
# --- end local add-on block

# Read stdin JSON (the hook payload). Tolerate empty/malformed input.
payload="$(cat 2>/dev/null)"

transcript_path="$(printf '%s' "$payload" | jq -r '.transcript_path // empty' 2>/dev/null)"

model=""
if [ -n "${transcript_path:-}" ] && [ -f "$transcript_path" ]; then
  model="$(tail -n 400 "$transcript_path" 2>/dev/null \
    | jq -R 'fromjson? | select(.message.model) | .message.model' 2>/dev/null \
    | tail -n 1 \
    | jq -r . 2>/dev/null)"
fi

if [ "${model:-null}" = "null" ]; then
  # Unknown model: forge says nothing. The local add-on below is still
  # consulted, with an empty model id.
  model=""
fi

case "$model" in
  "")
    text=""
    ;;
  *fable*|*mythos*|*opus*)
    # top tier — the plan-and-delegate rubric
    text="You are running on ${model} — a top-tier model. Your output is a PLAN, not an artifact.

Read what you need to understand the problem and design the solution. Then delegate every unit of implementation to a subagent, passing the model parameter explicitly: model: haiku for mechanical work (collation, formatting, template filling, scanning), model: sonnet for implementation-to-spec (writing code, editing files, running tests, building scripts to a design you have already settled).

Keep for yourself only: the design, the delegation brief, review of what comes back, and the final verdict.

Delegating does not skip the arts: a feature or multi-file change still goes through /smith (it delegates for you). Say in one line which arts will run, and gate with /poke, /pound (security, identity, auth) and /preen (UI) before /wrap.

Writing to files is blocked on this tier — that is deliberate, not a malfunction. If a write is denied, spawn a subagent to make the edit."
    ;;
  *haiku*)
    # Haiku cheap tier: no delegation, no artifact block, explicit label
    text="You are running on ${model} — a cheap-tier model. Writes are allowed. No delegation required."
    ;;
  *)
    # Other cheap tiers (Sonnet, etc.) — no injected text
    text=""
    ;;
esac

# Local add-on: consulted on every run, with the model id (empty when unknown)
# as $1 and forge's text (possibly empty) on stdin. Exit 0 with non-empty stdout replaces the text.
if addon_text="$(local_addon tier-routing.local "$model" "$text")" && [ -n "$addon_text" ]; then
  text="$addon_text"
fi

if [ -z "$text" ]; then
  exit 0
fi

# The text goes to jq on stdin, never as an argument: add-on text can be large.
printf '%s' "$text" | jq -Rs '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":.}}' 2>/dev/null

exit 0
