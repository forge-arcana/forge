#!/usr/bin/env bash
#
# Tests for the local add-on point in core/hooks/tier-routing.sh and
# core/hooks/tier-guard.sh (core/hooks/README.md "Local add-on"), and for the
# deployed hook modes set by cast-deploy.sh --hooks / --verify-hooks. Every run
# points HOME (and the cast membrane) at a fresh temp dir, so the real
# membrane is never read or written. "No add-on" output is compared byte for
# byte against frozen golden fixtures (fixtures/tier-local-addon/), taken from
# the hook bodies before the add-on point last changed.
# Run:  bash core/scripts/tests/test-tier-local-addon.sh      (non-zero on failure)

set -uo pipefail
umask 022

FORGE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../.." && pwd)"
ROUTE="$FORGE/core/hooks/tier-routing.sh"
GUARD="$FORGE/core/hooks/tier-guard.sh"
FIX="$FORGE/core/scripts/tests/fixtures/tier-local-addon"
W="$(mktemp -d)"
cleanup() {
  local p
  for p in $(cat "$W"/home*/pid 2>/dev/null); do kill "$p" 2>/dev/null; done
  chmod -R u+w "$W" 2>/dev/null
  rm -rf "$W"
}
trap cleanup EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; }
eq() { if [ "$2" = "$3" ]; then ok; else bad "$1: expected [$3], got [$2]"; fi; }
ctx() { printf '%s' "$1" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null; }
ms() { date +%s%3N; }

# --- fixtures --------------------------------------------------------------
n=0
fresh() { # new HOME with an empty hooks dir; sets H
  n=$((n + 1))
  H="$W/home$n"
  mkdir -p "$H/.claude/hooks"
}
transcript() { # transcript <model> -> path
  local p="$W/t-$1.jsonl"
  {
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"hi"}}'
    printf '{"message":{"model":"%s"}}\n' "$1"
    printf '%s\n' 'not json'
  } >"$p"
  printf '%s' "$p"
}
rpay() { printf '{"transcript_path":"%s"}' "$(transcript "$1")"; }
wpay() { printf '{"tool_name":"Write","tool_input":{"file_path":"/x"},"transcript_path":"%s"}' "$(transcript "$1")"; }
spay() { printf '{"tool_name":"Agent","tool_input":{"prompt":"p"},"transcript_path":"%s"}' "$(transcript "$1")"; }
build() { # build <cases.tsv payload spec> -> payload (see cases.tsv header)
  local m="${1#*:}"
  case "$1" in
    rpay:*) rpay "$m" ;;
    wpay:*) wpay "$m" ;;
    spay:*) spay "$m" ;;
    epay:*) printf '{"tool_name":"Edit","tool_input":{"file_path":"/x"},"transcript_path":"%s"}' "$(transcript "$m")" ;;
    npay:*) printf '{"tool_name":"NotebookEdit","tool_input":{"notebook_path":"/x"},"transcript_path":"%s"}' "$(transcript "$m")" ;;
    mpay:*) printf '{"tool_name":"Agent","tool_input":{"prompt":"p","model":"haiku"},"transcript_path":"%s"}' "$(transcript "$m")" ;;
    sub) printf '{"tool_name":"Write","agent_id":"a1","transcript_path":"%s"}' "$(transcript claude-fable-5-2)" ;;
    fork) printf '{"tool_name":"Agent","tool_input":{"subagent_type":"fork"},"transcript_path":"%s"}' "$(transcript claude-fable-5-2)" ;;
    raw:*) printf '%s' "${1#raw:}" ;;
    *) return 1 ;;
  esac
}
addon() { # addon <name> <script body>: an owner-only executable add-on in $H
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$H/.claude/hooks/$1"
  chmod 700 "$H/.claude/hooks/$1"
}
run() { # run <hook> <payload> [env assignments...]: stdout of the hook under $H
  local hook="$1" p="$2"; shift 2
  printf '%s' "$p" | env -u FORGE_ALLOW_INLINE_EDITS -u FORGE_ALLOW_UNTRIAGED_SPAWN HOME="$H" "$@" bash "$hook" 2>/dev/null
}

# === helper block is the same in both hooks ================================
blk() { sed -n '/^# --- Local add-on/,/^# --- end local add-on block/p' "$1"; }
[ -n "$(blk "$ROUTE")" ] && ok || bad "tier-routing has no add-on block"
eq "add-on block identical in both hooks" "$(blk "$ROUTE")" "$(blk "$GUARD")"

# === absent add-on: byte-identical to the golden fixtures ==================
# The fixtures are frozen. A diff is a behaviour change, not a stale fixture.
cases=0
fresh
while IFS=$'\t' read -r label hook spec envv; do
  case "$label" in ''|'#'*) continue ;; esac
  cases=$((cases + 1))
  case "$hook" in route) h="$ROUTE" ;; guard) h="$GUARD" ;; *) bad "fixture $label: unknown hook $hook"; continue ;; esac
  e=(); [ "$envv" = - ] || e=("$envv")
  if [ ! -f "$FIX/$label.out" ]; then bad "fixture $label.out missing"; continue; fi
  p="$(build "$spec")" || { bad "fixture $label: bad payload spec $spec"; continue; }
  if cmp -s <(run "$h" "$p" "${e[@]}") "$FIX/$label.out"; then ok; else bad "no add-on: $label differs from its golden fixture"; fi
done <"$FIX/cases.tsv"
[ "$cases" -ge 26 ] && ok || bad "only $cases golden cases read from $FIX/cases.tsv"
# The same cases with an add-on that fails every guard (group-writable) stay identical.
fresh; addon tier-routing.local 'echo NO'; addon tier-guard.local 'echo allow'
chmod 770 "$H/.claude/hooks/tier-routing.local" "$H/.claude/hooks/tier-guard.local"
for label in route-fable route-haiku guard-write-fable guard-spawn-opus; do
  spec="$(awk -F'\t' -v l="$label" '$1 == l { print $3 }' "$FIX/cases.tsv")"
  case "$label" in route-*) h="$ROUTE" ;; *) h="$GUARD" ;; esac
  cmp -s <(run "$h" "$(build "$spec")") "$FIX/$label.out" && ok || bad "rejected add-on: $label differs from its golden fixture"
done


TOP="$(ctx "$(HOME="$W/none" bash "$ROUTE" <<<"$(rpay claude-fable-5-2)" 2>/dev/null)")"
[ -n "$TOP" ] && ok || bad "no top-tier rubric to compare against"

# === tier-routing: invocation, append, replace =============================
fresh
addon tier-routing.local 'printf "%s" "$1" >"$HOME/arg"; cat >"$HOME/stdin"; exit 1'
run "$ROUTE" "$(rpay claude-fable-5-2)" >/dev/null
eq "routing: model id passed as \$1" "$(cat "$H/arg")" "claude-fable-5-2"
eq "routing: forge text on stdin" "$(cat "$H/stdin")" "$TOP"
run "$ROUTE" "$(rpay claude-sonnet-5-5)" >/dev/null
eq "routing: consulted on a no-text tier" "$(cat "$H/arg")" "claude-sonnet-5-5"
eq "routing: empty stdin when forge has no text" "$(wc -c <"$H/stdin" | tr -d ' ')" 0
rm -f "$H/arg"
run "$ROUTE" '{"transcript_path":"/nonexistent"}' >/dev/null
[ -e "$H/arg" ] && ok || bad "routing: add-on not run with no model id"
eq "routing: empty model id passed when unknown" "$(cat "$H/arg")" ""
eq "routing: empty stdin when unknown model" "$(wc -c <"$H/stdin" | tr -d ' ')" 0

fresh
addon tier-routing.local 'printf "UNKNOWN-MODEL[%s]" "$1"'
for p in '{"transcript_path":"/nonexistent"}' '{}' ''; do
  eq "routing: no model, add-on prints -> emitted for [$p]" "$(ctx "$(run "$ROUTE" "$p")")" "UNKNOWN-MODEL[]"
done
fresh
for p in '{"transcript_path":"/nonexistent"}' '{}' ''; do
  eq "routing: no model, no add-on -> silent for [$p]" "$(run "$ROUTE" "$p" | od -An -c)" "$(printf '' | od -An -c)"
done
fresh; addon tier-routing.local 'exit 0'
eq "routing: no model, silent add-on -> silent" "$(run "$ROUTE" '{}')" ""

fresh
addon tier-routing.local 'cat; printf "\n\nEXTRA LINE"'
out="$(run "$ROUTE" "$(rpay claude-fable-5-2)")"
eq "routing: append on top tier" "$(ctx "$out")" "$TOP"$'\n\nEXTRA LINE'
eq "routing: one JSON object" "$(printf '%s' "$out" | jq -s length)" 1
eq "routing: event name kept" "$(printf '%s' "$out" | jq -r .hookSpecificOutput.hookEventName)" UserPromptSubmit

fresh
addon tier-routing.local 'printf "REPLACED for %s" "$1"'
for m in claude-fable-5-2 claude-haiku-5-5 claude-sonnet-5-5; do
  eq "routing: replace on $m" "$(ctx "$(run "$ROUTE" "$(rpay "$m")")")" "REPLACED for $m"
done

# === tier-routing: fallbacks ===============================================
fallback() { # fallback <label>: top tier keeps forge text, sonnet stays silent
  eq "routing: $1 -> forge text" "$(ctx "$(run "$ROUTE" "$(rpay claude-fable-5-2)")")" "$TOP"
  eq "routing: $1 -> sonnet silent" "$(run "$ROUTE" "$(rpay claude-sonnet-5-5)")" ""
}
fresh; addon tier-routing.local 'exit 0'; fallback "empty output"
fresh; addon tier-routing.local 'printf "\n\n"'; fallback "newline-only output"
fresh; addon tier-routing.local 'echo NOPE; exit 3'; fallback "nonzero exit"
fresh; addon tier-routing.local 'echo NOPE >&2; exit 0'; fallback "stderr only"
fresh; addon tier-routing.local 'sleep 10; echo LATE'
t0="$(date +%s%N)"; fallback "timeout"; t1="$(date +%s%N)"
el=$(( (t1 - t0) / 1000000 ))
[ "$el" -lt 7500 ] && ok || bad "routing: two timed-out runs took ${el}ms (budget not enforced)"

# === guards: mode, ownership, symlinks =====================================
fresh; addon tier-routing.local 'echo GOOD'; chmod 600 "$H/.claude/hooks/tier-routing.local"
fallback "non-executable"
fresh; addon tier-routing.local 'echo GOOD'; chmod 770 "$H/.claude/hooks/tier-routing.local"
fallback "group-writable"
fresh; addon tier-routing.local 'echo GOOD'; chmod 707 "$H/.claude/hooks/tier-routing.local"
fallback "world-writable"
fresh; mkdir "$H/.claude/hooks/tier-routing.local"; fallback "directory"
fresh; ln -s "$W/missing" "$H/.claude/hooks/tier-routing.local"; fallback "dangling symlink"
fresh; mkdir -p "$H/tgt"; printf '#!/usr/bin/env bash\necho LINKED\n' >"$H/tgt/a"; chmod 775 "$H/tgt/a"
ln -s "$H/tgt/a" "$H/.claude/hooks/tier-routing.local"; fallback "symlink to group-writable target"
chmod 700 "$H/tgt/a"
eq "routing: symlink to a safe target is used" "$(ctx "$(run "$ROUTE" "$(rpay claude-fable-5-2)")")" "LINKED"
if [ "$(id -u)" -ne 0 ] && [ "$(stat -L -c %u /bin/echo)" != "$(id -u)" ]; then
  fresh; ln -s /bin/echo "$H/.claude/hooks/tier-routing.local"; fallback "symlink to a file owned by another user"
else
  echo "SKIP: not-owned case (running as root or /bin/echo is ours)"
fi

# === no env var, cwd or relative HOME can redirect the path ================
fresh; EMPTY="$H"
fresh; addon tier-routing.local 'echo HIJACK'; addon tier-guard.local 'echo allow'; EVIL="$H"
H="$EMPTY"
out="$(cd "$EVIL" && run "$ROUTE" "$(rpay claude-fable-5-2)" \
  CLAUDE_CONFIG_DIR="$EVIL/.claude" XDG_CONFIG_HOME="$EVIL" FORGE_PATH="$EVIL" \
  FORGE_MEMBRANE="$EVIL/.claude" CLAUDE_PROJECT_DIR="$EVIL" PWD="$EVIL")"
eq "routing: env and cwd cannot redirect" "$(ctx "$out")" "$TOP"
out="$(cd "$EVIL" && run "$GUARD" "$(wpay claude-fable-5-2)" \
  CLAUDE_CONFIG_DIR="$EVIL/.claude" XDG_CONFIG_HOME="$EVIL" FORGE_PATH="$EVIL" CLAUDE_PROJECT_DIR="$EVIL")"
eq "guard: env and cwd cannot redirect" "$(printf '%s' "$out" | jq -r .hookSpecificOutput.permissionDecision)" deny
mkdir -p "$W/rel/.claude/hooks"; cp "$EVIL/.claude/hooks/tier-routing.local" "$W/rel/.claude/hooks/"
out="$(cd "$W" && printf '%s' "$(rpay claude-fable-5-2)" | env HOME=rel bash "$ROUTE" 2>/dev/null)"
eq "routing: relative HOME ignored" "$(ctx "$out")" "$TOP"

# === tier-guard ============================================================
decision() { printf '%s' "$1" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null; }

fresh
addon tier-guard.local 'printf "%s" "$1" >"$HOME/arg"; cat >"$HOME/stdin"; exit 1'
p="$(wpay claude-fable-5-2)"
eq "guard: write blocks with a failing add-on" "$(decision "$(run "$GUARD" "$p")")" deny
eq "guard: gate name write" "$(cat "$H/arg")" write
eq "guard: original payload on stdin" "$(cat "$H/stdin")" "$p"
p="$(spay claude-fable-5-2)"
run "$GUARD" "$p" >/dev/null
eq "guard: gate name spawn" "$(cat "$H/arg")" spawn
eq "guard: spawn payload on stdin" "$(cat "$H/stdin")" "$p"
rm -f "$H/arg"
run "$GUARD" "$(wpay claude-sonnet-5-5)" >/dev/null
[ ! -e "$H/arg" ] && ok || bad "guard: add-on run when no rule fired"

for body in 'printf allow' 'printf "allow\n"' 'printf "allow \n\t\n"'; do
  fresh; addon tier-guard.local "$body"
  eq "guard: [$body] stands write down" "$(run "$GUARD" "$(wpay claude-fable-5-2)")" ""
  eq "guard: [$body] stands spawn down" "$(run "$GUARD" "$(spay claude-opus-5-5)")" ""
done
for body in 'printf ALLOW' 'exit 0' 'echo allow; exit 1' 'printf "allow extra"' 'printf " allow"' \
            'printf "allow\nallow"' 'sleep 10; echo allow' 'echo deny'; do
  fresh; addon tier-guard.local "$body"
  eq "guard: [$body] keeps the write block" "$(decision "$(run "$GUARD" "$(wpay claude-fable-5-2)")")" deny
done
fresh; addon tier-guard.local 'echo allow'; chmod 770 "$H/.claude/hooks/tier-guard.local"
eq "guard: group-writable add-on ignored" "$(decision "$(run "$GUARD" "$(wpay claude-fable-5-2)")")" deny
fresh; addon tier-guard.local 'echo allow'; chmod 600 "$H/.claude/hooks/tier-guard.local"
eq "guard: non-executable add-on ignored" "$(decision "$(run "$GUARD" "$(wpay claude-fable-5-2)")")" deny


# === stdout cap and detached children ======================================
fresh; addon tier-routing.local 'head -c 20000 /dev/zero | tr "\0" x'
fallback "20000-byte flood"
fresh; addon tier-routing.local 'head -c 16385 /dev/zero | tr "\0" x'
fallback "16385 bytes, one over the cap"
fresh; addon tier-routing.local 'head -c 16384 /dev/zero | tr "\0" y'
out="$(run "$ROUTE" "$(rpay claude-fable-5-2)")"
eq "routing: exactly 16384 bytes accepted" "$(printf '%s' "$(ctx "$out")" | wc -c | tr -d ' ')" 16384
fresh
# ~16000 bytes of text that needs escaping: quotes, backslashes, tabs, newlines, UTF-8
addon tier-routing.local 'for i in $(seq 1 400); do printf "line %03d \"q\" \\\\ \t — é\n" "$i"; done'
want="$(for i in $(seq 1 400); do printf 'line %03d "q" \\ \t — é\n' "$i"; done)"
[ "$(printf '%s\n' "$want" | wc -c)" -gt 8000 ] && [ "$(printf '%s\n' "$want" | wc -c)" -le 16384 ] && ok \
  || bad "large-text fixture is not between 8000 and 16384 bytes"
out="$(run "$ROUTE" "$(rpay claude-sonnet-5-5)")"
printf '%s' "$out" | jq -e . >/dev/null 2>&1 && ok || bad "routing: large text under the cap is not valid JSON"
eq "routing: large text under the cap kept exactly" "$(ctx "$out")" "$want"
eq "routing: large text, one JSON object" "$(printf '%s' "$out" | jq -s length 2>/dev/null)" 1

fresh; addon tier-guard.local 'printf allow; printf "%20000s" ""'
eq "guard: allow padded past the cap keeps the block" "$(decision "$(run "$GUARD" "$(wpay claude-fable-5-2)")")" deny

# A child that detaches (own session, so outside timeout's process group) and
# keeps stdout open must not hold the hook: stdout is a file, not a pipe.
fresh
addon tier-routing.local 'setsid sleep 30 </dev/null 2>/dev/null & echo $! >"$HOME/pid"; echo DETACHED'
t0="$(ms)"; out="$(run "$ROUTE" "$(rpay claude-fable-5-2)")"; el=$(( $(ms) - t0 ))
eq "routing: detached child, add-on exits at once -> its text" "$(ctx "$out")" DETACHED
[ "$el" -lt 2500 ] && ok || bad "routing: detached child held the hook ${el}ms"
kill "$(cat "$H/pid")" 2>/dev/null
fresh
addon tier-routing.local 'setsid sleep 30 </dev/null 2>/dev/null & echo $! >"$HOME/pid"; echo DETACHED; sleep 10'
t0="$(ms)"; out="$(run "$ROUTE" "$(rpay claude-fable-5-2)")"; el=$(( $(ms) - t0 ))
eq "routing: detached child, add-on times out -> forge text" "$(ctx "$out")" "$TOP"
[ "$el" -lt 4500 ] && ok || bad "routing: detached child + timeout took ${el}ms (want about 3s at most)"
kill "$(cat "$H/pid")" 2>/dev/null
fresh
addon tier-guard.local 'setsid sleep 30 </dev/null 2>/dev/null & echo $! >"$HOME/pid"; echo allow; sleep 10'
t0="$(ms)"; out="$(run "$GUARD" "$(wpay claude-fable-5-2)")"; el=$(( $(ms) - t0 ))
eq "guard: detached child, add-on times out -> block" "$(decision "$out")" deny
[ "$el" -lt 4500 ] && ok || bad "guard: detached child + timeout took ${el}ms"
kill "$(cat "$H/pid")" 2>/dev/null

# Temp files are removed on every path: success, failure, over the cap, timeout.
for body in 'echo OK' 'echo NO; exit 3' 'head -c 20000 /dev/zero' 'sleep 10'; do
  fresh; addon tier-routing.local "$body"
  td="$W/tmpd$n"; mkdir -m 700 "$td"
  run "$ROUTE" "$(rpay claude-fable-5-2)" TMPDIR="$td" >/dev/null
  eq "routing: no temp left after [$body]" "$(ls -A "$td")" ""
done
fresh; td="$W/tmpd$n"; mkdir -m 700 "$td"
run "$ROUTE" "$(rpay claude-fable-5-2)" TMPDIR="$td" >/dev/null
eq "routing: no add-on, no temp created" "$(ls -A "$td")" ""

# === guard scope: the target's directory and the link ======================
fresh; mkdir -m 775 "$H/gw"; printf '#!/usr/bin/env bash\necho GW\n' >"$H/gw/a"; chmod 700 "$H/gw/a"
ln -s "$H/gw/a" "$H/.claude/hooks/tier-routing.local"; fallback "target in a group-writable dir"
chmod 757 "$H/gw"; fallback "target in a world-writable dir"
chmod 1777 "$H/gw"; fallback "target in a sticky world-writable dir"
chmod 755 "$H/gw"
eq "routing: same target in a 755 dir is used" "$(ctx "$(run "$ROUTE" "$(rpay claude-fable-5-2)")")" GW
fresh; addon tier-routing.local 'echo DIRECT'; chmod 775 "$H/.claude/hooks"
fallback "add-on directly in a group-writable hooks dir"
chmod 755 "$H/.claude/hooks"
eq "routing: add-on directly in a 755 hooks dir is used" "$(ctx "$(run "$ROUTE" "$(rpay claude-fable-5-2)")")" DIRECT
fresh; mkdir -m 775 "$H/gw"; printf '#!/usr/bin/env bash\necho allow\n' >"$H/gw/g"; chmod 700 "$H/gw/g"
ln -s "$H/gw/g" "$H/.claude/hooks/tier-guard.local"
eq "guard: target in a group-writable dir ignored" "$(decision "$(run "$GUARD" "$(wpay claude-fable-5-2)")")" deny
# Link owned by another user: lstat owner is checked (README "Link owner"), but a
# symlink owned by someone else cannot be created in our own dir without root,
# so this suite cannot build that case. The target-owner case above
# (symlink to /bin/echo) covers a link we own pointing at someone else's file.

# === cast-deploy.sh --hooks / --verify-hooks: deployed hook modes ==========
CAST="$FORGE/core/scripts/cast-deploy.sh"
C="$W/cast"; CM="$C/home/.claude"
mkdir -p "$CM/hooks" "$C/home/.agents"
printf '{}\n' >"$CM/settings.json"
cast() {
  env HOME="$C/home" FORGE_MEMBRANE="$CM" FORGE_AGENTS_DIR="$C/home/.agents" \
    FORGE_AGENTS_RULES_FILE="$C/home/.agents/AGENTS.md" FORGE_PATH="$FORGE" bash "$CAST" "$@" 2>&1
}
cp "$GUARD" "$CM/hooks/tier-guard.sh"; chmod 777 "$CM/hooks/tier-guard.sh"
out="$(cast --hooks)"; rc=$?
eq "cast --hooks exits 0" "$rc" 0
for f in "$FORGE"/core/hooks/*.sh; do
  b="$(basename "$f")"
  eq "cast --hooks: $b deployed mode 755" "$(stat -c %a "$CM/hooks/$b" 2>/dev/null)" 755
done
out="$(cast --verify-hooks)"; rc=$?
eq "cast --verify-hooks clean after deploy" "$rc" 0
chmod 775 "$CM/hooks/tier-routing.sh"
out="$(cast --verify-hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --verify-hooks passed a group-writable hook"
case "$out" in *"| tier-routing.sh | WRITABLE |"*) ok ;; *) bad "cast --verify-hooks: no WRITABLE row for a 775 hook" ;; esac
chmod 757 "$CM/hooks/tier-routing.sh"
case "$(cast --verify-hooks)" in *"| tier-routing.sh | WRITABLE |"*) ok ;; *) bad "cast --verify-hooks: no WRITABLE row for a 757 hook" ;; esac
cast --hooks >/dev/null
eq "cast --hooks repairs the mode" "$(stat -c %a "$CM/hooks/tier-routing.sh")" 755
cast --verify-hooks >/dev/null; eq "cast --verify-hooks clean after repair" "$?" 0
# a directory where a hook belongs fails the deploy (install -T), and nothing lands inside it
rm "$CM/hooks/tier-guard.sh"; mkdir "$CM/hooks/tier-guard.sh"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --hooks succeeded with a directory at a hook's destination"
case "$out" in *tier-guard.sh*) ok ;; *) bad "cast --hooks: output does not name tier-guard.sh" ;; esac
eq "cast --hooks: nothing was installed inside the directory" "$(ls -A "$CM/hooks/tier-guard.sh" | wc -l)" 0
case "$out" in *"Hooks deploy complete"*) bad "cast --hooks printed the success footer with a directory at a hook's destination" ;; *) ok ;; esac
rmdir "$CM/hooks/tier-guard.sh"; cast --hooks >/dev/null
[ -f "$CM/hooks/tier-guard.sh" ] && cmp -s "$FORGE/core/hooks/tier-guard.sh" "$CM/hooks/tier-guard.sh" && ok || bad "cast --hooks: tier-guard.sh not redeployed with the source content"
eq "cast --hooks: the hook deploys again once the directory is gone" "$(stat -c %a "$CM/hooks/tier-guard.sh" 2>/dev/null)" 755
# a symlink to a directory at the destination: the target directory stays empty
rm -rf "$CM/hooks/tier-guard.sh"; mkdir "$C/linkdir"; ln -s "$C/linkdir" "$CM/hooks/tier-guard.sh"
out="$(cast --hooks)"; rc=$?
eq "cast --hooks: a symlink to a directory receives nothing inside the target" "$(ls -A "$C/linkdir" | wc -l)" 0
if [ "$rc" -ne 0 ] || { [ -f "$CM/hooks/tier-guard.sh" ] && [ ! -L "$CM/hooks/tier-guard.sh" ]; }; then ok; else bad "cast --hooks: symlink-to-directory destination neither failed nor was replaced by a regular file"; fi
rm -f "$CM/hooks/tier-guard.sh"; rmdir "$C/linkdir"; cast --hooks >/dev/null
[ -f "$CM/hooks/tier-guard.sh" ] && [ ! -L "$CM/hooks/tier-guard.sh" ] && cmp -s "$FORGE/core/hooks/tier-guard.sh" "$CM/hooks/tier-guard.sh" && ok || bad "cast --hooks: not restored after the symlink case"

# === hooks folder mode; wiring and strip failures ===========================
SJ="$CM/settings.json"; HD="$CM/hooks"
# no group/world write bits on a path (the check itself is not the code under test)
nogw() { [ $(( 8#$(stat -L -c %a "$1") & 8#022 )) -eq 0 ]; }
[ -d "$HD" ] && ok || bad "precondition: hooks folder exists"
for m in 775 757; do
  chmod "$m" "$HD"
  out="$(cast --verify-hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "cast --verify-hooks passed a $m hooks folder"
  case "$out" in *"| hooks | WRITABLE |"*) ok ;; *) bad "cast --verify-hooks: no folder WRITABLE row for a $m folder" ;; esac
  out="$(cast --hooks)"; rc=$?
  eq "cast --hooks exits 0 on a $m folder" "$rc" 0
  nogw "$HD" && ok || bad "cast --hooks left the $m hooks folder group/world-writable"
  case "$out" in *"| hooks | CHMOD |"*) ok ;; *) bad "cast --hooks: no CHMOD row for a $m folder" ;; esac
  eq "cast --hooks: a $m folder becomes exactly 755" "$(stat -c %a "$HD")" 755
  case "$out" in *"Hooks deploy FAILED"*) bad "cast --hooks printed FAILED on a clean run" ;; *) ok ;; esac
  c1="$(printf '%s\n' "$out" | grep -n -m1 '^| hooks | CHMOD |' | cut -d: -f1)"
  d1="$(printf '%s\n' "$out" | grep -n -m1 '| DEPLOYED |' | cut -d: -f1)"
  [ -n "$c1" ] && [ -n "$d1" ] && [ "$c1" -lt "$d1" ] && ok || bad "cast --hooks: CHMOD row not before the first DEPLOYED row ($c1 / $d1)"
  cast --verify-hooks >/dev/null; eq "cast --verify-hooks clean after $m folder repair" "$?" 0
done
# chmod that fails only for go-w, and chmod that reports success and does nothing: hooks are not deployed
REALCHMOD="$(command -v chmod)"
mkdir -p "$C/shim-fail" "$C/shim-noop"
printf '#!/bin/sh\ncase "$*" in *go-w*) exit 1 ;; esac\nexec %s "$@"\n' "$REALCHMOD" >"$C/shim-fail/chmod"
printf '#!/bin/sh\nexit 0\n' >"$C/shim-noop/chmod"
"$REALCHMOD" 755 "$C/shim-fail/chmod" "$C/shim-noop/chmod"
for s in shim-fail shim-noop; do
  chmod 775 "$HD"; rm -f "$HD/pass-start.sh"
  [ "$(stat -c %a "$HD")" = 775 ] && [ ! -e "$HD/pass-start.sh" ] && ok || bad "precondition ($s): 775 folder, body missing"
  out="$(PATH="$C/$s:$PATH" cast --hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "cast --hooks exited 0 with $s and a 775 folder"
  case "$out" in *"| hooks | ERROR |"*) ok ;; *) bad "cast --hooks ($s): no hooks ERROR row" ;; esac
  case "$out" in *"| hooks | CHMOD |"*) bad "cast --hooks ($s): printed a CHMOD row though the folder stayed writable" ;; *) ok ;; esac
  [ ! -e "$HD/pass-start.sh" ] && ok || bad "cast --hooks ($s): installed a body into a writable folder"
  case "$out" in *"Hooks deploy complete"*) bad "cast --hooks ($s): printed the success footer" ;; *) ok ;; esac
done
chmod 755 "$HD"; cast --hooks >/dev/null
# chmod go-w that changes the mode but exits 1: the re-check passes, so the deploy goes ahead
printf '#!/bin/sh\ncase "$*" in *go-w*) %s "$@"; exit 1 ;; esac\nexec %s "$@"\n' "$REALCHMOD" "$REALCHMOD" >"$C/shim-fail/chmod"
chmod 775 "$HD"
[ "$(stat -c %a "$HD")" = 775 ] && ok || bad "precondition (exit-1 shim): 775 folder"
out="$(PATH="$C/shim-fail:$PATH" cast --hooks)"; rc=$?
eq "cast --hooks exits 0 when chmod fixed the mode but exited 1" "$rc" 0
case "$out" in *"| hooks | CHMOD |"*) ok ;; *) bad "cast --hooks (exit-1 shim): no CHMOD row" ;; esac
eq "cast --hooks (exit-1 shim): folder is 755" "$(stat -c %a "$HD")" 755
# a missing folder: umask 077 keeps 700, umask 002 gives 755 (never group-writable), no CHMOD row;
# verify has no folder row for it; a missing parent is not group-writable either
rm -rf "$HD"
[ ! -d "$HD" ] && ok || bad "precondition: hooks folder removed"
case "$(cast --verify-hooks)" in *"| hooks | WRITABLE |"*) bad "cast --verify-hooks: folder row for a missing folder" ;; *) ok ;; esac
out="$(umask 077; cast --hooks)"; rc=$?
eq "cast --hooks creates a missing folder under umask 077 (exit)" "$rc" 0
eq "cast --hooks: a created folder is 700 under umask 077" "$(stat -c %a "$HD")" 700
rm -rf "$HD"
out="$(umask 002; env HOME="$C/home" FORGE_MEMBRANE="$C/np/mem" FORGE_AGENTS_DIR="$C/home/.agents" FORGE_AGENTS_RULES_FILE="$C/home/.agents/AGENTS.md" FORGE_PATH="$FORGE" bash "$CAST" --hooks 2>&1)"; rc=$?
eq "cast --hooks with a missing parent (exit)" "$rc" 0
[ -d "$C/np/mem/hooks" ] && ok || bad "cast --hooks did not create a missing parent and hooks folder"
nogw "$C/np" && nogw "$C/np/mem" && nogw "$C/np/mem/hooks" && ok || bad "cast --hooks created a group-writable folder under umask 002"
out="$(umask 002; cast --hooks)"; rc=$?
eq "cast --hooks creates a missing folder (exit)" "$rc" 0
[ -d "$HD" ] && ok || bad "cast --hooks did not create the hooks folder"
eq "cast --hooks: a created folder is 755 under umask 002" "$(stat -c %a "$HD")" 755
case "$out" in *"| hooks | CHMOD |"*) bad "cast --hooks: CHMOD row for a folder it created" ;; *) ok ;; esac
chmod 700 "$HD"; cast --hooks >/dev/null
eq "cast --hooks leaves a 700 hooks folder at 700" "$(stat -c %a "$HD")" 700
cast --verify-hooks >/dev/null; eq "cast --verify-hooks clean on a 700 folder" "$?" 0
chmod 755 "$HD"
# a symlinked hooks folder whose target is 775
mv "$HD" "$C/realhooks"; ln -s "$C/realhooks" "$HD"; chmod 775 "$C/realhooks"
[ -L "$HD" ] && [ "$(stat -c %a "$C/realhooks")" = 775 ] && ok || bad "precondition: symlinked hooks folder with a 775 target"
out="$(cast --verify-hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --verify-hooks passed a symlinked 775 hooks folder"
case "$out" in *"| hooks | WRITABLE |"*) ok ;; *) bad "cast --verify-hooks: no folder WRITABLE row for a symlinked 775 folder" ;; esac
case "$out" in *"| hooks | WRITABLE | folder "*"is mode 775 "*) ok ;; *) bad "cast --verify-hooks: the symlinked folder's row does not show the target's mode 775" ;; esac
out="$(cast --hooks)"; rc=$?
eq "cast --hooks exits 0 on a symlinked 775 folder" "$rc" 0
nogw "$HD" && ok || bad "cast --hooks left the symlinked hooks folder target group/world-writable"
[ -L "$HD" ] && ok || bad "cast --hooks replaced the hooks folder symlink"
cast --verify-hooks >/dev/null; eq "cast --verify-hooks clean after symlinked folder repair" "$?" 0
# a symlinked folder whose target is already 755 gets no CHMOD row
[ -L "$HD" ] && [ "$(stat -L -c %a "$HD")" = 755 ] && ok || bad "precondition: symlinked folder repaired to 755"
case "$(cast --hooks)" in *"| hooks | CHMOD |"*) bad "cast --hooks: CHMOD row for a symlinked 755 folder" ;; *) ok ;; esac
rm "$HD"; mv "$C/realhooks" "$HD"; chmod 755 "$HD"
# wiring: settings.json that makes every row fail
printf '{"hooks":[]}\n' >"$SJ"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --hooks exited 0 when jq wiring failed"
case "$out" in *"jq wiring failed"*) ok ;; *) bad "cast --hooks: no wiring ERROR row for hooks:[]" ;; esac
case "$out" in *"Hooks deploy complete"*) bad "cast --hooks printed the success footer after a wiring failure" ;; *) ok ;; esac
case "$out" in *"Hooks deploy FAILED"*) ok ;; *) bad "cast --hooks: no FAILED line after a total wiring failure" ;; esac
# only one row fails (.hooks.Stop is a string): the others are still wired.
# This case depends on the FORGE_HOOK_WIRING order: pass-stop.sh (Stop) must sit between rows that wire.
printf '{"hooks":{"Stop":"x"}}\n' >"$SJ"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --hooks exited 0 when one wiring row failed"
case "$out" in *"| pass-stop.sh | ERROR |"*) ok ;; *) bad "cast --hooks: no ERROR row for pass-stop.sh" ;; esac
case "$out" in *"| tier-routing.sh | WIRED |"*) ok ;; *) bad "cast --hooks: tier-routing.sh not wired after pass-stop.sh failed" ;; esac
case "$out" in *"| pass-start.sh | WIRED |"*) ok ;; *) bad "cast --hooks: pass-start.sh (after the failing row) not wired" ;; esac
case "$out" in *"Hooks deploy complete"*) bad "cast --hooks printed the success footer after a partial wiring failure" ;; *) ok ;; esac
case "$out" in *"Hooks deploy FAILED"*) ok ;; *) bad "cast --hooks: no FAILED line after a partial wiring failure" ;; esac
[ "$(jq -r '.hooks.UserPromptSubmit | length' "$SJ" 2>/dev/null)" = 1 ] && ok || bad "settings.json has no UserPromptSubmit entry after the partial failure"
# strip failure: the malformed entry survives, the other rows are still wired, retired bodies kept, FAILED, no footer
printf '{"hooks":{"Stop":[1]}}\n' >"$SJ"
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "precondition: retired body present"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --hooks exited 0 when the jq strip failed"
case "$out" in *"jq strip failed"*) ok ;; *) bad "cast --hooks: no strip ERROR row" ;; esac
case "$out" in *"Hooks deploy complete"*) bad "cast --hooks printed the success footer after a strip failure" ;; *) ok ;; esac
case "$out" in *"Hooks deploy FAILED"*) ok ;; *) bad "cast --hooks: no FAILED line after a strip failure" ;; esac
case "$out" in *"| tier-routing.sh | WIRED |"*) ok ;; *) bad "cast --hooks: other rows not wired after a strip failure" ;; esac
[ "$(jq -c '.hooks.Stop' "$SJ" 2>/dev/null)" = "[1]" ] && ok || bad "strip failure: the malformed Stop entry did not survive"
[ "$(jq -r '.hooks.UserPromptSubmit | length' "$SJ" 2>/dev/null)" = 1 ] && ok || bad "strip failure: settings.json has no UserPromptSubmit entry"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "strip failure removed the retired body"
# strip fails alone (the bad entry is under an event forge does not wire): every row wires, the run still fails
printf '{"hooks":{"Other":[1]}}\n' >"$SJ"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --hooks exited 0 when only the jq strip failed"
case "$out" in *"jq strip failed"*) ok ;; *) bad "cast --hooks: no strip ERROR row (strip alone)" ;; esac
case "$out" in *"jq wiring failed"*) bad "cast --hooks: a wiring row failed in the strip-alone case" ;; *) ok ;; esac
case "$out" in *"Hooks deploy FAILED"*) ok ;; *) bad "cast --hooks: no FAILED line after a strip failure alone" ;; esac
case "$out" in *"Hooks deploy complete"*) bad "cast --hooks printed the success footer after a strip failure alone" ;; *) ok ;; esac
[ -f "$HD/handoff-stop.sh" ] && ok || bad "strip failure alone removed the retired body"
rm -f "$HD/handoff-stop.sh"; printf '{}\n' >"$SJ"; cast --hooks >/dev/null

# === bash -n ===============================================================
bash -n "$ROUTE" && ok || bad "bash -n tier-routing.sh"
bash -n "$GUARD" && ok || bad "bash -n tier-guard.sh"

echo "tier local add-on tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
