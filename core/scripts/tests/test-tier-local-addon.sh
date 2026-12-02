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

# === malformed settings.json: verify, settings defaults, retired entries ====
inc() { case "$1" in *"$2"*) ok ;; *) bad "$3" ;; esac; }
exc() { case "$1" in *"$2"*) bad "$3" ;; *) ok ;; esac; }
REALJQ="$(command -v jq)"
[ -f "$HD/tier-guard.sh" ] && [ -f "$HD/pass-stop.sh" ] && ok || bad "precondition: hook bodies deployed"
# verify: a settings.json it cannot read gives UNREADABLE rows and a summary, not an abort
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "precondition: retired body present for the verify cases"
for spec in '{"hooks":[]}|UNREADABLE' '{"hooks":{"Stop":"x"}}|UNWIRED' '{"hooks":{"Stop":[1]}}|UNWIRED'; do
  shape="${spec%|*}"; other="${spec##*|}"
  printf '%s\n' "$shape" >"$SJ"
  out="$(cast --verify-hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "verify [$shape]: exited 0"
  inc "$out" "| pass-stop.sh | UNREADABLE | settings.json: .hooks.Stop could not be read — fix it, then run cast-deploy.sh --hooks |" "verify [$shape]: no UNREADABLE row for pass-stop.sh"
  inc "$out" "hook issue(s) need attention" "verify [$shape]: no summary line"
  inc "$out" "| tier-routing.sh | $other |" "verify [$shape]: tier-routing.sh row is not $other"
  inc "$out" "| tier-guard.sh | OK | In sync |" "verify [$shape]: body rows missing"
  inc "$out" "| handoff-stop.sh | RETIRED-BODY |" "verify [$shape]: retired rows did not run"
  exc "$out" "All hooks verified OK" "verify [$shape]: printed the all-clear"
  exc "$out" "| pass-stop.sh | WIRED |" "verify [$shape]: an unreadable row also reported as WIRED"
done
rm -f "$HD/handoff-stop.sh"
printf '{}\n' >"$SJ"; cast --hooks >/dev/null
out="$(cast --verify-hooks)"; rc=$?
eq "verify: a readable file still verifies clean" "$rc" 0
exc "$out" "UNREADABLE" "verify: UNREADABLE row on a readable file"

# settings defaults
mkdir -p "$C/shim-jq"
printf '#!/bin/sh\ncase "$*" in *"--argjson v "*) exit 1 ;; esac\nexec %s "$@"\n' "$REALJQ" >"$C/shim-jq/jq"
chmod 755 "$C/shim-jq/jq"
PATH="$C/shim-jq:$PATH" jq -n --argjson v 1 '$v' >/dev/null 2>&1; [ "$?" -ne 0 ] && ok || bad "precondition: jq shim fails a --argjson v call"
[ "$(PATH="$C/shim-jq:$PATH" jq -n '1')" = 1 ] && ok || bad "precondition: jq shim passes other calls"
printf '{}\n' >"$SJ"
out="$(cast --settings)"; rc=$?
eq "settings: a normal run exits 0" "$rc" 0
inc "$out" "| autoCompactWindow | SET | 250000 |" "settings: no SET row on a normal run"
inc "$out" "**Settings defaults applied**" "settings: no success line on a normal run"
exc "$out" "FAILED" "settings: FAILED on a normal run"
out="$(cast --settings)"; rc=$?
eq "settings: a second run exits 0" "$rc" 0
inc "$out" "| autoCompactWindow | OK | 250000 (already set) |" "settings: no OK row on the second run"
[ -f "$SJ.pre-forge-settings.bak" ] && ok || bad "precondition: settings backup exists"
expect_failed() { # expect_failed <label> <output> <rc>
  [ "$3" -ne 0 ] && ok || bad "$1: exited 0"
  inc "$2" "| autoCompactWindow | ERROR |" "$1: no ERROR row"
  inc "$2" "**Settings defaults FAILED — check settings.json and its permissions, then rerun --settings**" "$1: no FAILED line"
  exc "$2" "Settings defaults applied" "$1: printed the success line"
  exc "$2" "| autoCompactWindow | SET |" "$1: SET row"
  exc "$2" "| autoCompactWindow | KEPT |" "$1: KEPT row"
}
printf '{}\n' >"$SJ"
out="$(PATH="$C/shim-jq:$PATH" cast --settings)"; rc=$?
expect_failed "settings (merge fails)" "$out" "$rc"
eq "settings (merge fails): file unchanged" "$(cat "$SJ")" "{}"
for shape in '[]' '"x"'; do
  printf '%s\n' "$shape" >"$SJ"
  out="$(cast --settings)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "settings (file is $shape): exited 0"
  inc "$out" "| settings | ERROR | not valid JSON, or not a single JSON object — refusing to touch it |" "settings (file is $shape): no gate row"
  exc "$out" "Settings defaults applied" "settings (file is $shape): printed the success line"
  eq "settings (file is $shape): file unchanged" "$(cat "$SJ")" "$shape"
done
if [ "$(id -u)" -ne 0 ]; then
  printf '{}\n' >"$SJ"
  chmod 500 "$CM"
  if ( : >"$CM/probe" ) 2>/dev/null; then chmod 755 "$CM"; rm -f "$CM/probe"; bad "precondition: mode 500 membrane is still writable"; fi
  out="$(cast --settings)"; rc=$?
  chmod 755 "$CM"
  expect_failed "settings (read-only membrane)" "$out" "$rc"
  eq "settings (read-only membrane): file unchanged" "$(cat "$SJ")" "{}"
else
  echo "SKIP: read-only membrane case (running as root)"
fi
# --all: the failure carries through to the exit code
printf '{}\n' >"$SJ"
out="$(cast --all)"; rc=$?
eq "cast --all: a normal run exits 0" "$rc" 0
printf '{}\n' >"$SJ"
out="$(PATH="$C/shim-jq:$PATH" cast --all)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --all exited 0 after a settings defaults failure"
inc "$out" "**Settings defaults FAILED" "cast --all: no settings FAILED line"
printf '{}\n' >"$SJ"; cast --hooks >/dev/null

# retired entries the strip cannot reach
retired_case() { # retired_case <label> <json> <verify event>
  printf '%s\n' "$2" >"$SJ"
  printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
  [ -f "$HD/handoff-stop.sh" ] && ok || bad "precondition ($1): retired body present"
  out="$(cast --hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "retired ($1): cast --hooks exited 0"
  [ -f "$HD/handoff-stop.sh" ] && ok || bad "retired ($1): body was removed"
  exc "$out" "| handoff-stop.sh | RETIRED | entry removed" "retired ($1): an entry-removed row for a wired entry"
  exc "$out" "| handoff-stop.sh | RETIRED | body removed" "retired ($1): a body-removed row"
  inc "$out" "| retired hooks | ERROR | handoff-stop.sh is still wired in settings.json — file kept; remove the entry by hand, then rerun --hooks |" "retired ($1): no still-wired ERROR row"
  inc "$out" "Hooks deploy FAILED" "retired ($1): no FAILED line"
  exc "$out" "Hooks deploy complete" "retired ($1): printed the success footer"
  out="$(cast --verify-hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "retired ($1): verify exited 0"
  inc "$out" "| handoff-stop.sh | RETIRED-WIRED | still wired in settings.json under $3 — run cast-deploy.sh --hooks, and remove the entry by hand if it stays |" "retired ($1): no RETIRED-WIRED row under $3"
  eq "retired ($1): exactly one RETIRED-WIRED row" "$(printf '%s\n' "$out" | grep -c 'RETIRED-WIRED')" 1
  rm -f "$HD/handoff-stop.sh"
}
retired_case "object where the event array belongs" '{"hooks":{"Stop":{"a":{"hooks":[{"command":"/h/handoff-stop.sh"}]}}}}' Stop
retired_case "hooks an object inside an entry" '{"hooks":{"Other":[{"hooks":{"a":{"command":"/h/handoff-stop.sh"}}}]}}' Other
# the still-wired check itself fails (jq shim): unknown row, FAILED, body kept, no entry-removed row
mkdir -p "$C/shim-chk"
printf '#!/bin/sh\ncase "$*" in *\x27$ns[] as\x27*) exit 1 ;; esac\nexec %s "$@"\n' "$REALJQ" >"$C/shim-chk/jq"
chmod 755 "$C/shim-chk/jq"
PATH="$C/shim-chk:$PATH" jq -n '$ns[] as $n | 1' >/dev/null 2>&1; [ "$?" -ne 0 ] && ok || bad "precondition: check shim fails the still-wired check"
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"command":"/h/handoff-stop.sh"}]}]}}' >"$SJ"
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
out="$(PATH="$C/shim-chk:$PATH" cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "retired (check fails): exited 0"
inc "$out" "| retired hooks | ERROR | could not check whether retired hooks are still wired — bodies kept;" "retired (check fails): no could-not-check row"
inc "$out" "Hooks deploy FAILED" "retired (check fails): no FAILED line"
exc "$out" "entry removed" "retired (check fails): entry-removed row printed"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "retired (check fails): body removed"
rm -f "$HD/handoff-stop.sh"
# no event to name: .hooks itself carries the command, or is an array of commands
printf '%s\n' '{"hooks":{"command":"/h/handoff-stop.sh"}}' >"$SJ"
inc "$(cast --verify-hooks)" "| handoff-stop.sh | RETIRED-WIRED | still wired in settings.json under settings.json — run cast-deploy.sh --hooks, and remove the entry by hand if it stays |" "verify: no settings.json row for a command directly under .hooks"
printf '%s\n' '{"hooks":[{"command":"/h/handoff-stop.sh"}]}' >"$SJ"
inc "$(cast --verify-hooks)" "| handoff-stop.sh | RETIRED-WIRED | still wired in settings.json under settings.json — run cast-deploy.sh --hooks, and remove the entry by hand if it stays |" "verify: no settings.json row for a command inside a .hooks array"
# a normal retired entry: still removed, with its row, and its body unlinked
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"command":"/h/handoff-stop.sh"}]}]}}' >"$SJ"
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "precondition: retired body present for the normal removal"
out="$(cast --hooks)"; rc=$?
eq "retired: a normal entry exits 0" "$rc" 0
inc "$out" "| handoff-stop.sh | RETIRED | entry removed from Stop |" "retired: no entry-removed row"
inc "$out" "| handoff-stop.sh | RETIRED | body removed from" "retired: no body-removed row"
[ ! -e "$HD/handoff-stop.sh" ] && ok || bad "retired: body not unlinked"
exc "$out" "FAILED" "retired: FAILED on a normal removal"
inc "$out" "Hooks deploy complete" "retired: no success footer on a normal removal"
cast --verify-hooks >/dev/null; eq "retired: verify clean after a normal removal" "$?" 0
# plain retired entry, no cast: one RETIRED-WIRED row, not two
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"command":"/h/handoff-stop.sh"}]}]}}' >"$SJ"
eq "verify: a plain retired entry gives one RETIRED-WIRED row" "$(cast --verify-hooks | grep -c 'RETIRED-WIRED')" 1
# text that is not a command never fails the deploy
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"type":"prompt","prompt":"see /h/handoff-stop.sh"}]}],"Other":[{"description":"/h/handoff-stop.sh","hooks":[{"type":"command","command":"/h/run.sh","note":"handoff-stop.sh"}]}]}}' >"$SJ"
out="$(cast --hooks)"; rc=$?
eq "retired: non-command text mentioning the name exits 0" "$rc" 0
exc "$out" "still wired" "retired: non-command text reported as still wired"
exc "$out" "FAILED" "retired: non-command text gave FAILED"
cast --verify-hooks >/dev/null; eq "retired: verify clean with non-command text" "$?" 0
rm -f "$HD/handoff-stop.sh"; printf '{}\n' >"$SJ"; cast --hooks >/dev/null

# === one settings gate; refuse-only name match; explicit all-clear ==========
RET=(handoff-stop.sh handoff-start.sh)
HOOKS_OK_FOOTER="Hooks deploy complete"
reset_wired() { # forge entries wired into a clean settings.json, no retired bodies
  rm -f "${HD:?}"/handoff-stop.sh "${HD:?}"/handoff-start.sh "${SJ:?}.pre-forge-hooks.bak" "${SJ:?}.pre-forge-settings.bak"
  printf '{}\n' >"$SJ"; cast --hooks >/dev/null
}
count() { printf '%s\n' "$1" | grep -c -F -- "$2"; }
# merge <json> into settings.json (object merge), keeping the wired forge entries
addjson() { local t; t="$(jq -c --argjson x "$1" '. * $x' "$SJ")" && printf '%s\n' "$t" >"$SJ"; }

# --- the gate: every managed read and write refuses a file that is not one object
GATE_NAMES=(empty blank array two-objects array-then-object string-then-object null invalid)
GATE_BODIES=('' '

' '[]' '{} {}' '[] {"a":1}' '"x" {}' 'null' 'not json{')
for gi in "${!GATE_NAMES[@]}"; do
  g="${GATE_NAMES[$gi]}"
  reset_wired
  printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
  printf '%s' "${GATE_BODIES[$gi]}" >"$SJ"; cp "$SJ" "$C/gate.expected"
  out="$(cast --hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "gate [$g] --hooks: exited 0"
  cmp -s "$SJ" "$C/gate.expected" && ok || bad "gate [$g] --hooks: file changed"
  inc "$out" "| settings.json | ERROR | not valid JSON, or not a single JSON object — refusing to touch it |" "gate [$g] --hooks: no gate row"
  exc "$out" "$HOOKS_OK_FOOTER" "gate [$g] --hooks: success footer"
  inc "$out" "Hooks deploy FAILED" "gate [$g] --hooks: no FAILED line"
  [ -f "$HD/handoff-stop.sh" ] && ok || bad "gate [$g] --hooks: retired body removed"
  out="$(cast --settings)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "gate [$g] --settings: exited 0"
  cmp -s "$SJ" "$C/gate.expected" && ok || bad "gate [$g] --settings: file changed"
  inc "$out" "| settings | ERROR | not valid JSON, or not a single JSON object — refusing to touch it |" "gate [$g] --settings: no gate row"
  exc "$out" "Settings defaults applied" "gate [$g] --settings: success line"
  out="$(cast --verify-settings)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "gate [$g] --verify-settings: exited 0"
  cmp -s "$SJ" "$C/gate.expected" && ok || bad "gate [$g] --verify-settings: file changed"
  inc "$out" "| settings | ERROR | not valid JSON, or not a single JSON object |" "gate [$g] --verify-settings: no gate row"
  exc "$out" "All settings defaults verified" "gate [$g] --verify-settings: all-clear"
  out="$(cast --verify-hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "gate [$g] --verify-hooks: exited 0"
  cmp -s "$SJ" "$C/gate.expected" && ok || bad "gate [$g] --verify-hooks: file changed"
  eq "gate [$g] --verify-hooks: one settings.json UNREADABLE row" "$(count "$out" '| settings.json | UNREADABLE | not valid JSON, or not a single JSON object — fix it by hand, then run cast-deploy.sh --hooks |')" 1
  eq "gate [$g] --verify-hooks: one UNREADABLE row in all, no per-row or retired rows" "$(count "$out" 'UNREADABLE')" 1
  exc "$out" "RETIRED-WIRED" "gate [$g] --verify-hooks: RETIRED-WIRED row"
  exc "$out" "| WIRED |" "gate [$g] --verify-hooks: WIRED row"
  exc "$out" "UNWIRED" "gate [$g] --verify-hooks: UNWIRED row"
  inc "$out" "| handoff-stop.sh | RETIRED-BODY | warning: retired body still in $HD (kept until settings.json no longer references it) |" "gate [$g] --verify-hooks: RETIRED-BODY row claims the body is unused"
  inc "$out" "**1 hook issue(s) need attention**" "gate [$g] --verify-hooks: summary is not exactly one issue"
done
rm -f "${SJ:?}" "${HD:?}/handoff-stop.sh"
out="$(cast --hooks)"; rc=$?
eq "gate: a missing settings.json is created by --hooks" "$rc" 0
eq "gate: ... as an object" "$(jq -c 'type' "$SJ")" '"object"'
rm -f "${SJ:?}"
out="$(cast --settings)"; rc=$?
eq "gate: a missing settings.json is created by --settings" "$rc" 0
eq "gate: ... holding the default" "$(jq -c '.autoCompactWindow' "$SJ")" 250000
# jq missing, file present: one row, one error, the summary still printed
mkdir -p "$C/nojq"
for t in bash env mktemp cat stat rm dirname basename diff install sed chmod mv cp readlink grep head sort find printf; do
  tp="$(command -v "$t" 2>/dev/null)"; [ -n "$tp" ] && ln -sf "$tp" "$C/nojq/$t"
done
reset_wired
out="$(env PATH="$C/nojq" HOME="$C/home" FORGE_MEMBRANE="$CM" FORGE_AGENTS_DIR="$C/home/.agents" FORGE_AGENTS_RULES_FILE="$C/home/.agents/AGENTS.md" FORGE_PATH="$FORGE" "$C/nojq/bash" "$CAST" --verify-hooks 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "verify-hooks without jq exited 0"
eq "verify-hooks without jq: one jq-not-found row" "$(count "$out" 'jq was not found')" 1
eq "verify-hooks without jq: that is the only UNREADABLE row" "$(count "$out" 'UNREADABLE')" 1
inc "$out" "**1 hook issue(s) need attention**" "verify-hooks without jq: summary"
exc "$out" "| WIRED |" "verify-hooks without jq: per-row WIRED"

# --- name matching: each form through --hooks and --verify-hooks, body checked on disk
# label | settings fragment (XX = the retired name, XE = it with an escaped dot) | m = must match, n = must not | y = the cast's own strip also removes it
# strip=y: --hooks removes the entry and succeeds; m with strip=n: --hooks must refuse and keep the body.
FORMS=(
  'semi-true|{"hooks":{"Other":[{"hooks":[{"command":"/h/XX; true"}]}]}}|m|n'
  'semi-nospace|{"hooks":{"Other":[{"hooks":[{"command":"XX;true"}]}]}}|m|n'
  'redirect|{"hooks":{"Other":[{"hooks":[{"command":"XX>/dev/null"}]}]}}|m|n'
  'pipe|{"hooks":{"Other":[{"hooks":[{"command":"XX|cat"}]}]}}|m|n'
  'paren|{"hooks":{"Other":[{"hooks":[{"command":"(XX)"}]}]}}|m|n'
  'and|{"hooks":{"Other":[{"hooks":[{"command":"a&&XX"}]}]}}|m|n'
  'equals|{"hooks":{"Other":[{"hooks":[{"command":"V=XX"}]}]}}|m|n'
  'comma|{"hooks":{"Other":[{"hooks":[{"command":"a,XX"}]}]}}|m|n'
  'assign|{"hooks":{"Other":[{"hooks":[{"command":"A=1 XX"}]}]}}|m|y'
  'quoted|{"hooks":{"Other":[{"hooks":[{"command":"\"/h/XX\""}]}]}}|m|y'
  'var-brace|{"hooks":{"Other":[{"hooks":[{"command":"${D}XX"}]}]}}|m|n'
  'brace-list|{"hooks":{"Other":[{"hooks":[{"command":"{x,XX}"}]}]}}|m|n'
  'subst|{"hooks":{"Other":[{"hooks":[{"command":"$(XX)"}]}]}}|m|n'
  'stdin-redirect|{"hooks":{"Other":[{"hooks":[{"command":"<XX"}]}]}}|m|n'
  'escaped|{"hooks":{"Other":[{"hooks":[{"command":"/h/XE"}]}]}}|m|n'
  'nul|{"hooks":{"Other":[{"hooks":[{"command":"/h/XX\u0000"}]}]}}|m|n'
  'args|{"hooks":{"Other":[{"hooks":[{"command":"/bin/run","args":["XX"]}]}]}}|m|n'
  'args-nested|{"hooks":{"Other":[{"hooks":[{"command":"/bin/run","args":[["--x",{"a":"/h/XX"}]]}]}]}}|m|n'
  'cmd-array|{"hooks":{"Other":[{"hooks":[{"command":["/bin/sh","/h/XX"]}]}]}}|m|n'
  'deep|{"hooks":{"Other":[{"hooks":[{"a":{"b":{"command":"/h/XX"}}}]}]}}|m|n'
  'bak-runner|{"hooks":{"Other":[{"hooks":[{"command":"/h/my-XX.bak-runner"}]}]}}|n|y'
  'dot-bak|{"hooks":{"Other":[{"hooks":[{"command":"/h/XX.bak"}]}]}}|n|y'
  'bypass|{"hooks":{"Other":[{"hooks":[{"command":"/opt/bypass-XX"}]}]}}|n|y'
)
for f in "${FORMS[@]}"; do
  label="${f%%|*}"; rest="${f#*|}"; frag="${rest%|*|*}"; rest2="${rest#"$frag"|}"; want="${rest2%|*}"; strip="${rest2#*|}"
  for name in "${RET[@]}"; do
    esc="${name%.sh}"'\\\\.sh'
    j="${frag//XX/$name}"; j="${j//XE/$esc}"
    printf '%s' "$j" | jq -e . >/dev/null 2>&1 || { bad "form [$label/$name]: fragment is not valid JSON: $j"; continue; }
    # --hooks
    reset_wired; addjson "$j"
    printf '#!/bin/sh\n' >"$HD/$name"
    pre="$(jq -c '.hooks.Other' "$SJ")"
    out="$(cast --hooks)"; rc=$?
    # an entry that does not name the body is the user's own: --hooks leaves it alone
    if [ "$want" = n ]; then eq "form [$label/$name] --hooks: the user's entry survives" "$(jq -c '.hooks.Other' "$SJ")" "$pre"; fi
    if [ "$want" = m ] && [ "$strip" = n ]; then
      [ "$rc" -ne 0 ] && ok || bad "form [$label/$name] --hooks: exited 0"
      [ -f "$HD/$name" ] && ok || bad "form [$label/$name] --hooks: body removed"
      inc "$out" "| retired hooks | ERROR | $name is still wired in settings.json — file kept;" "form [$label/$name] --hooks: no still-wired row"
      eq "form [$label/$name] --hooks: one still-wired row" "$(count "$out" "| retired hooks | ERROR | $name is still wired")" 1
      exc "$out" "$HOOKS_OK_FOOTER" "form [$label/$name] --hooks: success footer"
    else
      eq "form [$label/$name] --hooks: exit" "$rc" 0
      [ ! -e "$HD/$name" ] && ok || bad "form [$label/$name] --hooks: body kept"
      exc "$out" "still wired" "form [$label/$name] --hooks: still-wired row"
      inc "$out" "$HOOKS_OK_FOOTER" "form [$label/$name] --hooks: no footer"
    fi
    # --verify-hooks, body on disk, fresh wired file
    reset_wired; addjson "$j"
    printf '#!/bin/sh\n' >"$HD/$name"
    out="$(cast --verify-hooks)"; rc=$?
    if [ "$want" = m ]; then
      [ "$rc" -ne 0 ] && ok || bad "form [$label/$name] --verify-hooks: exited 0"
      eq "form [$label/$name] --verify-hooks: one RETIRED-WIRED row for $name" "$(count "$out" "| $name | RETIRED-WIRED |")" 1
      eq "form [$label/$name] --verify-hooks: no RETIRED-WIRED row for the other name" "$(count "$out" "RETIRED-WIRED")" 1
      inc "$out" "| $name | RETIRED-BODY | warning: retired body still in $HD (kept until settings.json no longer references it) |" "form [$label/$name] --verify-hooks: body row"
    else
      eq "form [$label/$name] --verify-hooks: exit" "$rc" 0
      exc "$out" "RETIRED-WIRED" "form [$label/$name] --verify-hooks: RETIRED-WIRED row"
      inc "$out" "| $name | RETIRED-BODY | warning: retired body still in $HD (unused; the next cast-deploy.sh --hooks removes it) |" "form [$label/$name] --verify-hooks: body row"
    fi
    [ -f "$HD/$name" ] && ok || bad "form [$label/$name] --verify-hooks: verify touched the body"
  done
done
reset_wired
# a retired name outside .hooks (statusLine, any other key) never refuses and never reports
for name in "${RET[@]}"; do
  reset_wired
  addjson "{\"statusLine\":{\"type\":\"command\",\"command\":\"/h/$name\"},\"other\":{\"command\":\"$name\"}}"
  printf '#!/bin/sh\n' >"$HD/$name"
  out="$(cast --verify-hooks)"; rc=$?
  eq "statusLine/$name: verify exit" "$rc" 0
  exc "$out" "RETIRED-WIRED" "statusLine/$name: verify row"
  out="$(cast --hooks)"; rc=$?
  eq "statusLine/$name: --hooks exit" "$rc" 0
  exc "$out" "still wired" "statusLine/$name: --hooks row"
  [ ! -e "$HD/$name" ] && ok || bad "statusLine/$name: body kept"
  eq "statusLine/$name: statusLine untouched" "$(jq -r '.statusLine.command' "$SJ")" "/h/$name"
done
# deeper nesting: exactly one RETIRED-WIRED, either name
for name in "${RET[@]}"; do
  reset_wired
  addjson "{\"hooks\":{\"Other\":[{\"hooks\":[{\"x\":{\"y\":[{\"command\":\"/h/$name\"},{\"command\":\"/h/$name\"}]}}]}]}}"
  eq "deep/$name: exactly one RETIRED-WIRED" "$(count "$(cast --verify-hooks)" "RETIRED-WIRED")" 1
done
# the second retired name in the shapes the strip cannot read
retired_name_case() { # <label> <json> <event shown by verify>
  printf '%s\n' "$2" >"$SJ"
  out="$(cast --hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "$name ($1): --hooks exited 0"
  [ -f "$HD/$name" ] && ok || bad "$name ($1): body removed"
  inc "$out" "| retired hooks | ERROR | $name is still wired in settings.json — file kept; remove the entry by hand, then rerun --hooks |" "$name ($1): no still-wired row"
  out="$(cast --verify-hooks)"
  inc "$out" "| $name | RETIRED-WIRED | still wired in settings.json under $3 — run cast-deploy.sh --hooks, and remove the entry by hand if it stays |" "$name ($1): verify row"
  eq "$name ($1): one RETIRED-WIRED row" "$(count "$out" "RETIRED-WIRED")" 1
}
for name in "${RET[@]}"; do
  reset_wired
  printf '#!/bin/sh\n' >"$HD/$name"
  retired_name_case "object event" "{\"hooks\":{\"Stop\":{\"a\":{\"hooks\":[{\"command\":\"/h/$name\"}]}}}}" Stop
  retired_name_case "object entry hooks" "{\"hooks\":{\"Other\":[{\"hooks\":{\"a\":{\"command\":\"/h/$name\"}}}]}}" Other
  retired_name_case "direct under hooks" "{\"hooks\":{\"command\":\"/h/$name\"}}" settings.json
  retired_name_case "hooks array" "{\"hooks\":[{\"command\":\"/h/$name\"}]}" settings.json
  rm -f "${HD:?}/${name:?}"
done
reset_wired
# per name and per event: handoff-stop wired in two events, only one the strip can read
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"command":"/h/handoff-stop.sh"}]}],"Other":[{"hooks":[{"command":"handoff-stop.sh;true"}]}],"Third":[{"hooks":[{"command":"/h/handoff-start.sh"}]}]}}' >"$SJ"
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"; printf '#!/bin/sh\n' >"$HD/handoff-start.sh"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "per-event: exited 0"
inc "$out" "| handoff-stop.sh | RETIRED | entry removed from Stop |" "per-event: Stop entry row missing (it is gone)"
exc "$out" "entry removed from Other" "per-event: Other entry row printed though it stays"
inc "$out" "| handoff-start.sh | RETIRED | entry removed from Third |" "per-event: other name's entry row missing"
[ -f "$HD/handoff-stop.sh" ] && [ -f "$HD/handoff-start.sh" ] && ok || bad "per-event: a body was removed while one entry stays wired"
rm -f "${HD:?}/handoff-stop.sh" "${HD:?}/handoff-start.sh"; reset_wired

# --- the check runs on the file as it is at that moment (a shim empties it first)
mkdir -p "$C/shim-empty"
printf '#!/bin/sh\ncase "$*" in *\x27$ns[] as\x27*) : >%s ;; esac\nexec %s "$@"\n' "$SJ" "$REALJQ" >"$C/shim-empty/jq"
chmod 755 "$C/shim-empty/jq"
reset_wired
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
addjson '{"hooks":{"Other":[{"hooks":[{"command":"/h/handoff-stop.sh"}]}]}}'
out="$(PATH="$C/shim-empty:$PATH" cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "emptied file: exited 0"
inc "$out" "| retired hooks | ERROR | could not check whether retired hooks are still wired — bodies kept;" "emptied file: no could-not-check row"
exc "$out" "entry removed" "emptied file: entry-removed row printed"
exc "$out" "$HOOKS_OK_FOOTER" "emptied file: success footer"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "emptied file: body removed"
rm -f "${HD:?}/handoff-stop.sh"
# a shim that fails only the verify retired query
mkdir -p "$C/shim-vq"
printf '#!/bin/sh\ncase "$*" in *"--arg n "*) exit 1 ;; esac\nexec %s "$@"\n' "$REALJQ" >"$C/shim-vq/jq"
chmod 755 "$C/shim-vq/jq"
reset_wired
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
out="$(PATH="$C/shim-vq:$PATH" cast --verify-hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "verify retired-query failure: exited 0"
eq "verify retired-query failure: one UNREADABLE row per retired name" "$(count "$out" "| UNREADABLE | settings.json: could not check whether")" 2
inc "$out" "| handoff-stop.sh | UNREADABLE | settings.json: could not check whether handoff-stop.sh is still wired — fix it, then run cast-deploy.sh --hooks |" "verify retired-query failure: row text"
inc "$out" "| tier-routing.sh | WIRED |" "verify retired-query failure: the per-row checks still ran"
inc "$out" "| handoff-stop.sh | RETIRED-BODY | warning: retired body still in $HD (kept until settings.json no longer references it) |" "verify retired-query failure: RETIRED-BODY claims the body is unused"
exc "$out" "RETIRED-WIRED" "verify retired-query failure: RETIRED-WIRED row"
inc "$out" "**2 hook issue(s) need attention**" "verify retired-query failure: error count"
rm -f "${HD:?}/handoff-stop.sh"

# --- explicit statuses: errexit off, and deploy_hooks called inside an `if`
mkdir -p "$C/var"
sed 's/^set -euo pipefail$/set -uo pipefail/' "$CAST" >"$C/var/noe.sh"
awk '{ if ($0 == "  deploy_hooks") { getline nxt; if (nxt == "  exit $?") print "  if deploy_hooks; then exit 0; else exit 1; fi"; else { print; print nxt } } else print }' "$CAST" >"$C/var/inif.sh"
cmp -s "$CAST" "$C/var/noe.sh" && bad "precondition: the -e copy equals the script" || ok
cmp -s "$CAST" "$C/var/inif.sh" && bad "precondition: the if copy equals the script" || ok
grep -q 'if deploy_hooks; then exit 0' "$C/var/inif.sh" && ok || bad "precondition: the if copy has no if"
castv() { # castv <script> args...
  local sc="$1"; shift
  env HOME="$C/home" FORGE_MEMBRANE="$CM" FORGE_AGENTS_DIR="$C/home/.agents" \
    FORGE_AGENTS_RULES_FILE="$C/home/.agents/AGENTS.md" FORGE_PATH="$FORGE" bash "$sc" "$@" 2>&1
}
for v in noe inif; do
  sc="$C/var/$v.sh"
  for name in "${RET[@]}"; do
    reset_wired; addjson "{\"hooks\":{\"Other\":[{\"hooks\":[{\"command\":\"$name;true\"}]}]}}"
    printf '#!/bin/sh\n' >"$HD/$name"
    out="$(castv "$sc" --hooks)"; rc=$?
    [ "$rc" -ne 0 ] && ok || bad "variant $v/$name still wired: exited 0"
    [ -f "$HD/$name" ] && ok || bad "variant $v/$name still wired: body removed"
    exc "$out" "$HOOKS_OK_FOOTER" "variant $v/$name still wired: success footer"
    rm -f "${HD:?}/${name:?}"
  done
  reset_wired; printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
  printf '[]' >"$SJ"; cp "$SJ" "$C/gate.expected"
  out="$(castv "$sc" --hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "variant $v: invalid settings --hooks exited 0"
  cmp -s "$SJ" "$C/gate.expected" && ok || bad "variant $v: invalid settings file changed"
  [ -f "$HD/handoff-stop.sh" ] && ok || bad "variant $v: invalid settings removed the body"
  out="$(castv "$sc" --settings)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "variant $v: invalid settings --settings exited 0"
  reset_wired
  addjson '{"hooks":{"Stop":[{"hooks":[{"command":"/h/handoff-stop.sh"}]}]}}'
  printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
  out="$(castv "$sc" --hooks)"; rc=$?
  eq "variant $v: a healthy retired entry exits 0" "$rc" 0
  [ ! -e "$HD/handoff-stop.sh" ] && ok || bad "variant $v: healthy deploy kept the body"
  if [ "$(id -u)" -ne 0 ]; then
    reset_wired; printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
    rm -f "${SJ:?}.pre-forge-hooks.bak"; chmod 500 "$CM"
    out="$(castv "$sc" --hooks)"; rc=$?
    chmod 755 "$CM"
    [ "$rc" -ne 0 ] && ok || bad "variant $v: read-only membrane exited 0"
    [ -f "$HD/handoff-stop.sh" ] && ok || bad "variant $v: read-only membrane removed the body"
    exc "$out" "$HOOKS_OK_FOOTER" "variant $v: read-only membrane success footer"
    rm -f "${HD:?}/handoff-stop.sh"
    reset_wired; rm -f "${SJ:?}.pre-forge-settings.bak"; chmod 500 "$CM"
    out="$(castv "$sc" --settings)"; rc=$?
    chmod 755 "$CM"
    [ "$rc" -ne 0 ] && ok || bad "variant $v: read-only membrane --settings exited 0"
  fi
done
# read-only membrane, no backup yet: the run stops with an ERROR row and a non-zero exit
if [ "$(id -u)" -ne 0 ]; then
  reset_wired; printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
  rm -f "${SJ:?}.pre-forge-hooks.bak"; cp "${SJ:?}" "$C/ro.expected"; chmod 500 "$CM"
  out="$(cast --hooks)"; rc=$?
  chmod 755 "$CM"
  [ "$rc" -ne 0 ] && ok || bad "read-only membrane (no backup): --hooks exited 0"
  inc "$out" "| settings.json | ERROR | could not write the one-time backup — settings.json left unchanged |" "read-only membrane: no backup ERROR row"
  cmp -s "$SJ" "$C/ro.expected" && ok || bad "read-only membrane: settings.json changed"
  [ -f "$HD/handoff-stop.sh" ] && ok || bad "read-only membrane: body removed"
  exc "$out" "$HOOKS_OK_FOOTER" "read-only membrane: success footer"
  rm -f "${HD:?}/handoff-stop.sh"
  reset_wired; rm -f "${SJ:?}.pre-forge-settings.bak"; chmod 500 "$CM"
  out="$(cast --settings)"; rc=$?
  chmod 755 "$CM"
  [ "$rc" -ne 0 ] && ok || bad "read-only membrane (no backup): --settings exited 0"
  inc "$out" "| settings | ERROR | could not write the one-time backup — settings.json left unchanged |" "read-only membrane: --settings no backup ERROR row"
  exc "$out" "Settings defaults applied" "read-only membrane: --settings success line"
  rm -f "${SJ:?}"; chmod 500 "$CM"
  out="$(cast --hooks)"; rc=$?
  chmod 755 "$CM"
  [ "$rc" -ne 0 ] && ok || bad "read-only membrane (no settings.json): --hooks exited 0"
  inc "$out" "| settings.json | ERROR | could not create it — nothing wired |" "read-only membrane: --hooks create row"
  chmod 500 "$CM"
  out="$(cast --settings)"; rc=$?
  chmod 755 "$CM"
  [ "$rc" -ne 0 ] && ok || bad "read-only membrane (no settings.json): --settings exited 0"
  inc "$out" "| settings | ERROR | could not create $SJ — nothing applied |" "read-only membrane: --settings create row"
fi
reset_wired

# --- shapes verify must refuse to read as "no entry"
shapecase() { # shapecase <label> <settings json> <expected row word for pass-stop.sh>
  printf '%s\n' "$2" >"$SJ"
  out="$(cast --verify-hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "shape ($1): verify exited 0"
  inc "$out" "| pass-stop.sh | $3 |" "shape ($1): pass-stop.sh row is not $3"
  eq "shape ($1): the body row plus exactly one wiring row for pass-stop.sh" "$(count "$out" "| pass-stop.sh |")" 2
}
shapecase "event is an object" '{"hooks":{"Stop":{"a":1}}}' UNREADABLE
shapecase "event is an empty object" '{"hooks":{"Stop":{}}}' UNREADABLE
shapecase "event is a number" '{"hooks":{"Stop":5}}' UNREADABLE
shapecase "entry hooks is an object" '{"hooks":{"Stop":[{"hooks":{"a":{"command":"pass-stop.sh"}}}]}}' UNREADABLE
shapecase "entry hooks is a string" '{"hooks":{"Stop":[{"hooks":"pass-stop.sh"}]}}' UNREADABLE
shapecase "entry hooks is a number" '{"hooks":{"Stop":[{"hooks":3}]}}' UNREADABLE
shapecase "event is null" '{"hooks":{"Stop":null}}' UNWIRED
shapecase "event is an empty array" '{"hooks":{"Stop":[]}}' UNWIRED
shapecase "entry has no hooks key" '{"hooks":{"Stop":[{"matcher":""}]}}' UNWIRED
reset_wired
# an event named empty, with a newline or with a NUL: one row each
EVJ=('""' '"a\nb"' '"\u0000"')
for ei in 0 1 2; do
  reset_wired
  printf '%s\n' "$(jq -c --argjson k "${EVJ[$ei]}" '.hooks[$k] = [{"hooks":[{"command":"/h/handoff-stop.sh;true"}]}]' "$SJ")" >"$SJ.new"
  mv "$SJ.new" "$SJ"
  out="$(cast --verify-hooks)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "event name #$ei: verify exited 0"
  eq "event name #$ei: exactly one RETIRED-WIRED row" "$(count "$out" "RETIRED-WIRED")" 1
  eq "event name #$ei: the row names the event as JSON" "$(count "$out" "| handoff-stop.sh | RETIRED-WIRED | still wired in settings.json under ${EVJ[$ei]} — run")" 1
  # and a strippable form of the same name through --hooks: exactly one entry-removed row
  reset_wired
  printf '%s\n' "$(jq -c --argjson k "${EVJ[$ei]}" '.hooks[$k] = [{"hooks":[{"command":"/h/handoff-stop.sh"}]}]' "$SJ")" >"$SJ.new"
  mv "$SJ.new" "$SJ"
  out="$(cast --hooks)"; rc=$?
  eq "event name #$ei: --hooks exit" "$rc" 0
  eq "event name #$ei: one entry-removed row" "$(count "$out" "| handoff-stop.sh | RETIRED | entry removed from")" 1
  inc "$out" "entry removed from ${EVJ[$ei]} |" "event name #$ei: the row names the event as JSON"
done
reset_wired
# 256 wired events must not wrap the exit status to 0
printf '%s\n' "$(jq -c '.hooks += ([range(256) | {key: "E\(.)", value: [{hooks: [{command: "/h/handoff-stop.sh;true"}]}]}] | from_entries)' "$SJ")" >"$SJ.new"
mv "$SJ.new" "$SJ"
out="$(cast --verify-hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "256 wired events: verify exited 0"
inc "$out" "**256 hook issue(s) need attention**" "256 wired events: summary"
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "256 wired events: --hooks exited 0"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "256 wired events: body removed"
rm -f "${HD:?}/handoff-stop.sh"
reset_wired
# a healthy deploy with a retired entry: entry and body go, exit 0, for each retired name
for name in "${RET[@]}"; do
  reset_wired; addjson "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"command\":\"/h/$name\"}]}]}}"
  printf '#!/bin/sh\n' >"$HD/$name"
  out="$(cast --hooks)"; rc=$?
  eq "healthy/$name: exit" "$rc" 0
  inc "$out" "| $name | RETIRED | entry removed from Stop |" "healthy/$name: entry row"
  inc "$out" "| $name | RETIRED | body removed from $HD |" "healthy/$name: body row"
  [ ! -e "$HD/$name" ] && ok || bad "healthy/$name: body kept"
  eq "healthy/$name: entry gone" "$(jq -r '[.. | strings | select(contains("handoff"))] | length' "$SJ")" 0
  inc "$out" "$HOOKS_OK_FOOTER" "healthy/$name: footer"
done
reset_wired
# --all carries a hooks failure to the exit status
printf '%s\n' '{"hooks":{"Other":[{"hooks":[{"command":"handoff-stop.sh;true"}]}]}}' >"$SJ"
out="$(cast --all)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "cast --all exited 0 after a hooks failure"
reset_wired

# a retired body that cannot be removed (a non-empty directory): ERROR row, non-zero, no body row, no footer
reset_wired
mkdir -p "$HD/handoff-stop.sh/sub"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "unremovable body: --hooks exited 0"
inc "$out" "| handoff-stop.sh | ERROR | could not remove the retired body from $HD |" "unremovable body: no ERROR row"
exc "$out" "| handoff-stop.sh | RETIRED | body removed" "unremovable body: body-removed row"
exc "$out" "$HOOKS_OK_FOOTER" "unremovable body: success footer"
chmod -R u+w "${HD:?}/handoff-stop.sh"; rm -rf "${HD:?}/handoff-stop.sh"
# a still-wired name with no body on disk: the row does not claim a file was kept
reset_wired; addjson '{"hooks":{"Other":[{"hooks":[{"command":"handoff-stop.sh;true"}]}]}}'
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "still wired without a body: exited 0"
inc "$out" "| retired hooks | ERROR | handoff-stop.sh is still wired in settings.json — remove the entry by hand, then rerun --hooks |" "still wired without a body: row text"
exc "$out" "file kept" "still wired without a body: row claims a kept file"
# a backup that cannot be written although the folder can (dangling symlink in its place)
reset_wired; printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
rm -f "${SJ:?}.pre-forge-hooks.bak"; ln -s "$C/no-such-dir/x" "${SJ:?}.pre-forge-hooks.bak"
cp "$SJ" "$C/bak.expected"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "unwritable hooks backup: exited 0"
inc "$out" "| settings.json | ERROR | could not write the one-time backup — settings.json left unchanged |" "unwritable hooks backup: no ERROR row"
cmp -s "$SJ" "$C/bak.expected" && ok || bad "unwritable hooks backup: settings.json changed"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "unwritable hooks backup: body removed"
rm -f "${SJ:?}.pre-forge-hooks.bak" "${HD:?}/handoff-stop.sh"
reset_wired
rm -f "${SJ:?}.pre-forge-settings.bak"; ln -s "$C/no-such-dir/x" "${SJ:?}.pre-forge-settings.bak"
cp "$SJ" "$C/bak.expected"
out="$(cast --settings)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "unwritable settings backup: exited 0"
inc "$out" "| settings | ERROR | could not write the one-time backup — settings.json left unchanged |" "unwritable settings backup: no ERROR row"
cmp -s "$SJ" "$C/bak.expected" && ok || bad "unwritable settings backup: settings.json changed"
rm -f "${SJ:?}.pre-forge-settings.bak"
reset_wired
# a hook body that cannot be installed (directory in its place): ERROR row, no wiring, non-zero
rm -f "${HD:?}/tier-guard.sh"; mkdir "${HD:?}/tier-guard.sh"
out="$(cast --hooks)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "uninstallable body: exited 0"
exc "$out" "$HOOKS_OK_FOOTER" "uninstallable body: success footer"
rmdir "$HD/tier-guard.sh"
reset_wired

# === the retired list is built and checked before anything is written =======
# mkshim <dir> <sh body>: a jq in front of PATH that runs <body> first, then the real jq
mkshim() {
  mkdir -p "$C/$1"
  printf '#!/bin/sh\n%s\nexec %s "$@"\n' "$2" "$REALJQ" >"$C/$1/jq"
  chmod 755 "$C/$1/jq"
}
# the list is built in bash: a name that is empty or outside [A-Za-z0-9._-] stops the run
# before anything is written. Copies of the script (and of its errexit-off / in-an-if variants)
# carry a bad second name; the first name is valid and has a body, so a run that went on would
# remove it.
BADV=(space slash quote empty)
BADN_space='has space.sh'; BADN_slash='dir/handoff-start.sh'; BADN_quote='x"y.sh'; BADN_empty=''
for b in cast noe inif; do
  case "$b" in cast) base="$CAST" ;; *) base="$C/var/$b.sh" ;; esac
  for bv in "${BADV[@]}"; do
    nm="BADN_$bv"
    sed "s|^FORGE_HOOK_RETIRED=(.*)\$|FORGE_HOOK_RETIRED=(handoff-stop.sh '${!nm}')|" "$base" >"$C/var/bad-$bv-$b.sh"
    grep -qF "FORGE_HOOK_RETIRED=(handoff-stop.sh '${!nm}')" "$C/var/bad-$bv-$b.sh" && ok || bad "precondition: bad-list copy ($bv/$b) has the bad list"
  done
done
for how in hooks all noe inif; do
  for bv in "${BADV[@]}"; do
    reset_wired
    addjson '{"hooks":{"Stop":[{"hooks":[{"command":"/h/handoff-stop.sh"}]}]}}'
    printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
    cp "$SJ" "$C/lf.expected"
    case "$how" in
      hooks) out="$(castv "$C/var/bad-$bv-cast.sh" --hooks)"; rc=$? ;;
      all)   out="$(castv "$C/var/bad-$bv-cast.sh" --all)"; rc=$? ;;
      *)     out="$(castv "$C/var/bad-$bv-$how.sh" --hooks)"; rc=$? ;;
    esac
    [ "$rc" -ne 0 ] && ok || bad "retired list ($bv/$how): exited 0"
    [ -f "$HD/handoff-stop.sh" ] && ok || bad "retired list ($bv/$how): body removed"
    exc "$out" "entry removed" "retired list ($bv/$how): entry-removed row printed"
    exc "$out" "$HOOKS_OK_FOOTER" "retired list ($bv/$how): success footer"
    exc "$out" "WIRED" "retired list ($bv/$how): a WIRED row"
    inc "$out" "| retired hooks | ERROR | could not build the list of retired hooks — nothing changed |" "retired list ($bv/$how): no could-not-build row"
    cmp -s "$SJ" "$C/lf.expected" && ok || bad "retired list ($bv/$how): settings.json changed"
  done
done
# the still-wired check is the only call with `$ns[] as`
mkshim shim-nochk 'case "$*" in *\$ns\[\]\ as*) exit 0 ;; esac'
[ -z "$(PATH="$C/shim-nochk:$PATH" jq -n --argjson ns '[1]' '$ns[] as $n | 1' 2>/dev/null)" ] && ok || bad "precondition: shim-nochk silences the still-wired check"
lf_run() { # lf_run <shim dir> <cast|all|noe|inif>; sets out rc
  case "$2" in
    cast) out="$(PATH="$C/$1:$PATH" cast --hooks)"; rc=$? ;;
    all)  out="$(PATH="$C/$1:$PATH" cast --all)"; rc=$? ;;
    *)    out="$(PATH="$C/$1:$PATH" castv "$C/var/$2.sh" --hooks)"; rc=$? ;;
  esac
}
for how in cast all noe inif; do
  for s in nochk; do
    reset_wired
    addjson '{"hooks":{"Stop":[{"hooks":[{"command":"/h/handoff-stop.sh"}]}]}}'
    printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
    lf_run "shim-$s" "$how"
    [ "$rc" -ne 0 ] && ok || bad "retired list ($s/$how): exited 0"
    [ -f "$HD/handoff-stop.sh" ] && ok || bad "retired list ($s/$how): body removed"
    exc "$out" "entry removed" "retired list ($s/$how): entry-removed row printed"
    exc "$out" "$HOOKS_OK_FOOTER" "retired list ($s/$how): success footer"
    inc "$out" "| retired hooks | ERROR | could not check whether retired hooks are still wired" "retired list ($s/$how): no could-not-check row"
  done
done
reset_wired
# a check cut short after the last name's references but before its marker (killed mid-stream):
# the entry survives the strip (command text the strip does not read), so only the marker's
# presence stands between "wired" and "clear"
mkshim shim-nomark 'case "$*" in *\$ns\[\]\ as*) "'"$REALJQ"'" "$@" | grep -v "\"handoff-start.sh\",true,"; exit 0 ;; esac'
# the same cut as a stream killed one line early, with handoff-start.sh wired: the last line
# printed would be that name's marker (marker last) or its last reference (marker first)
mkshim shim-dropend 'case "$*" in *\$ns\[\]\ as*) "'"$REALJQ"'" "$@" | sed "\$d"; exit 0 ;; esac'
for how in cast all; do
  reset_wired
  addjson '{"hooks":{"Other":[{"hooks":[{"command":"handoff-start.sh;true"}]}]}}'
  printf '#!/bin/sh\n' >"$HD/handoff-start.sh"
  lf_run shim-dropend "$how"
  [ "$rc" -ne 0 ] && ok || bad "last line dropped ($how): exited 0"
  [ -f "$HD/handoff-start.sh" ] && ok || bad "last line dropped ($how): body removed"
  exc "$out" "$HOOKS_OK_FOOTER" "last line dropped ($how): success footer"
  inc "$out" "could not check whether retired hooks are still wired" "last line dropped ($how): no could-not-check row"
done
for how in cast all; do
  reset_wired
  addjson '{"hooks":{"Other":[{"hooks":[{"command":"handoff-stop.sh;true"}]}]}}'
  printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
  lf_run shim-nomark "$how"
  [ "$rc" -ne 0 ] && ok || bad "last marker missing ($how): exited 0"
  [ -f "$HD/handoff-stop.sh" ] && ok || bad "last marker missing ($how): body removed"
  exc "$out" "$HOOKS_OK_FOOTER" "last marker missing ($how): success footer"
  inc "$out" "| retired hooks | ERROR | could not check whether retired hooks are still wired" "last marker missing ($how): no could-not-check row"
done
# a check that passes only the `,true]` lines and exits 0
mkshim shim-markonly 'case "$*" in *\$ns\[\]\ as*) "'"$REALJQ"'" "$@" | grep ",true,"; exit 0 ;; esac'
for how in cast all; do
  reset_wired
  addjson '{"hooks":{"Other":[{"hooks":[{"command":"handoff-stop.sh;true"}]}]}}'
  printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
  lf_run shim-markonly "$how"
  [ "$rc" -ne 0 ] && ok || bad "marker-only check ($how): exited 0"
  [ -f "$HD/handoff-stop.sh" ] && ok || bad "marker-only check ($how): body removed"
  exc "$out" "$HOOKS_OK_FOOTER" "marker-only check ($how): success footer"
  inc "$out" "could not check whether retired hooks are still wired" "marker-only check ($how): no could-not-check row"
done
reset_wired
# an empty FORGE_HOOK_RETIRED skips the retired steps; a user path ending in a slash is not a match
sed 's/^FORGE_HOOK_RETIRED=(.*)$/FORGE_HOOK_RETIRED=()/' "$CAST" >"$C/var/noret.sh"
grep -q '^FORGE_HOOK_RETIRED=()$' "$C/var/noret.sh" && ok || bad "precondition: the empty-list copy has an empty list"
addjson '{"hooks":{"Other":[{"hooks":[{"command":"tar -C /srv/data/ x"}]}]}}'
printf '#!/bin/sh\n' >"$HD/handoff-stop.sh"
pre="$(jq -c '.hooks.Other' "$SJ")"
out="$(castv "$C/var/noret.sh" --hooks)"; rc=$?
eq "empty retired list: --hooks exits 0" "$rc" 0
eq "empty retired list: the user's entry survives" "$(jq -c '.hooks.Other' "$SJ")" "$pre"
inc "$out" "$HOOKS_OK_FOOTER" "empty retired list: no success footer"
exc "$out" "ERROR" "empty retired list: an ERROR row"
inc "$out" "| pass-stop.sh |" "empty retired list: wiring did not run"
[ -f "$HD/handoff-stop.sh" ] && ok || bad "empty retired list: a body was unlinked"
castv "$C/var/noret.sh" --verify-hooks >/dev/null; eq "empty retired list: --verify-hooks exits 0" "$?" 0
rm -f "${HD:?}/handoff-stop.sh"
reset_wired

# --- --verify and --verify-scripts: a count that is a multiple of 256 must not wrap to 0
FK="$C/fk"; mkdir -p "$FK/core/skills"; ln -s "$FORGE/core/rules" "$FK/core/rules"
castfk() {
  env HOME="$C/home" FORGE_MEMBRANE="$CM" FORGE_AGENTS_DIR="$C/home/.agents" \
    FORGE_AGENTS_RULES_FILE="$C/home/.agents/AGENTS.md" FORGE_PATH="$FK" bash "$CAST" "$@" 2>&1
}
# rules and layout errors count too: find that base count, then add skills up to exactly 256
out="$(castfk --verify)"
base="$(printf '%s\n' "$out" | sed -n 's/^\*\*\([0-9]*\) item(s) need attention\*\*$/\1/p')"; base="${base:-0}"
for ((i = 0; i < 256 - base; i++)); do mkdir -p "$FK/core/skills/s$i"; : >"$FK/core/skills/s$i/SKILL.md"; done
out="$(castfk --verify)"; rc=$?
inc "$out" "**256 item(s) need attention**" "256 missing skills: summary is not 256"
[ "$rc" -ne 0 ] && ok || bad "256 missing skills: --verify exited 0"
sed 's/^SCRIPTS_MANIFEST=()$/SCRIPTS_MANIFEST=(s{1..256}.sh)/' "$CAST" >"$C/var/s256.sh"
grep -q '^SCRIPTS_MANIFEST=(s{1..256}.sh)$' "$C/var/s256.sh" && ok || bad "precondition: the 256-script copy has a manifest"
out="$(castv "$C/var/s256.sh" --verify-scripts)"; rc=$?
inc "$out" "**256 script(s) need attention**" "256 missing scripts: summary is not 256"
[ "$rc" -ne 0 ] && ok || bad "256 missing scripts: --verify-scripts exited 0"

# --- settings defaults: a failed query never overwrites or misreports the user's value
mkshim shim-has 'case "$*" in *"-e --arg k "*"has("*) exit 1 ;; esac'
mkshim shim-cur 'case "$*" in *"-c --arg k "*) exit 1 ;; esac'
mkshim shim-curempty 'case "$*" in *"-c --arg k "*) exit 0 ;; esac'
printf '{"autoCompactWindow":900000}\n' >"$SJ"
PATH="$C/shim-has:$PATH" jq -e --arg k autoCompactWindow 'has($k)' "$SJ" >/dev/null 2>&1; [ "$?" -ne 0 ] && ok || bad "precondition: shim-has fails the has() query"
PATH="$C/shim-cur:$PATH" jq -c --arg k autoCompactWindow '.[$k]' "$SJ" >/dev/null 2>&1; [ "$?" -ne 0 ] && ok || bad "precondition: shim-cur fails the value read"
[ -z "$(PATH="$C/shim-curempty:$PATH" jq -c --arg k autoCompactWindow '.[$k]' "$SJ")" ] && ok || bad "precondition: shim-curempty prints nothing for the value read"
PATH="$C/shim-curempty:$PATH" jq -c --arg k autoCompactWindow '.[$k]' "$SJ" >/dev/null 2>&1; eq "precondition: shim-curempty exits 0" "$?" 0
out="$(PATH="$C/shim-has:$PATH" cast --settings)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "settings (has() fails): exited 0"
eq "settings (has() fails): the user's value survives" "$(jq -c '.autoCompactWindow' "$SJ")" 900000
exc "$out" "| autoCompactWindow | SET |" "settings (has() fails): a SET row for a kept value"
inc "$out" "| autoCompactWindow | ERROR |" "settings (has() fails): no ERROR row"
inc "$out" "**Settings defaults FAILED" "settings (has() fails): no FAILED line"
out="$(PATH="$C/shim-cur:$PATH" cast --settings)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "settings (value read fails): exited 0"
inc "$out" "| autoCompactWindow | ERROR |" "settings (value read fails): no ERROR row"
exc "$out" "| autoCompactWindow | KEPT |" "settings (value read fails): a KEPT row"
inc "$out" "**Settings defaults FAILED" "settings (value read fails): no FAILED line"
eq "settings (value read fails): file unchanged" "$(jq -c '.autoCompactWindow' "$SJ")" 900000
out="$(PATH="$C/shim-cur:$PATH" cast --verify-settings)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "verify-settings (value read fails): exited 0"
inc "$out" "| autoCompactWindow | ERROR |" "verify-settings (value read fails): no ERROR row"
exc "$out" "| autoCompactWindow | USER-VALUE |" "verify-settings (value read fails): a USER-VALUE row"
exc "$out" "All settings defaults verified" "verify-settings (value read fails): all-clear"
inc "$out" "setting(s) missing or unreadable" "verify-settings (value read fails): footer does not name unreadable"
# a value read that exits 0 with no output is a failed read, not a value
cp "$SJ" "$C/cur.expected"
out="$(PATH="$C/shim-curempty:$PATH" cast --settings)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "settings (empty value read): exited 0"
inc "$out" "| autoCompactWindow | ERROR |" "settings (empty value read): no ERROR row"
exc "$out" "| autoCompactWindow | KEPT |" "settings (empty value read): a KEPT row"
exc "$out" "| autoCompactWindow | OK |" "settings (empty value read): an OK row"
inc "$out" "**Settings defaults FAILED" "settings (empty value read): no FAILED line"
exc "$out" "**Settings defaults applied**" "settings (empty value read): all-clear"
cmp -s "$SJ" "$C/cur.expected" && ok || bad "settings (empty value read): settings.json changed"
out="$(PATH="$C/shim-curempty:$PATH" cast --verify-settings)"; rc=$?
[ "$rc" -ne 0 ] && ok || bad "verify-settings (empty value read): exited 0"
inc "$out" "| autoCompactWindow | ERROR |" "verify-settings (empty value read): no ERROR row"
exc "$out" "| autoCompactWindow | USER-VALUE |" "verify-settings (empty value read): a USER-VALUE row"
exc "$out" "| autoCompactWindow | OK |" "verify-settings (empty value read): an OK row"
exc "$out" "All settings defaults verified" "verify-settings (empty value read): all-clear"
cmp -s "$SJ" "$C/cur.expected" && ok || bad "verify-settings (empty value read): settings.json changed"
# a string "250000" is not the number 250000: a user value, never already set
DEFN=250000
grep -qF '"autoCompactWindow|250000"' "$CAST" && ok || bad "precondition: the autoCompactWindow default is 250000"
printf '{"autoCompactWindow":"%s"}\n' "$DEFN" >"$SJ"
cp "$SJ" "$C/cur.expected"
out="$(cast --settings)"; rc=$?
inc "$out" "| autoCompactWindow | KEPT | user value: \"$DEFN\"" "settings (string default): not reported as a kept user value"
exc "$out" "| autoCompactWindow | OK |" "settings (string default): reported as already set"
cmp -s "$SJ" "$C/cur.expected" && ok || bad "settings (string default): settings.json changed"
out="$(cast --verify-settings)"
inc "$out" "| autoCompactWindow | USER-VALUE | \"$DEFN\"" "verify-settings (string default): not reported as a user value"
exc "$out" "| autoCompactWindow | OK |" "verify-settings (string default): reported OK"
cmp -s "$SJ" "$C/cur.expected" && ok || bad "verify-settings (string default): settings.json changed"
# the number itself is OK
printf '{"autoCompactWindow":%s}\n' "$DEFN" >"$SJ"
out="$(cast --verify-settings)"
inc "$out" "| autoCompactWindow | OK |" "verify-settings (number default): not OK"
# the same number written differently is still the default
for lit in 250000.0 2.5e5; do
  printf '{"autoCompactWindow":%s}\n' "$lit" >"$SJ"
  cp "$SJ" "$C/cur.expected"
  out="$(cast --settings)"; rc=$?
  eq "settings ($lit): exit status" "$rc" 0
  inc "$out" "| autoCompactWindow | OK |" "settings ($lit): not OK"
  exc "$out" "| autoCompactWindow | KEPT |" "settings ($lit): a KEPT row"
  cmp -s "$SJ" "$C/cur.expected" && ok || bad "settings ($lit): settings.json changed"
  out="$(cast --verify-settings)"; rc=$?
  eq "verify-settings ($lit): exit status" "$rc" 0
  inc "$out" "| autoCompactWindow | OK |" "verify-settings ($lit): not OK"
  exc "$out" "| autoCompactWindow | USER-VALUE |" "verify-settings ($lit): a USER-VALUE row"
  cmp -s "$SJ" "$C/cur.expected" && ok || bad "verify-settings ($lit): settings.json changed"
done
# a compare that fails (exit 5) is an error, never OK or a user value
mkshim shim-cmp5 'case "$*" in *"== \$v"*) exit 5 ;; esac'
PATH="$C/shim-cmp5:$PATH" jq -e --arg k autoCompactWindow --argjson v 1 '.[$k] == $v' "$SJ" >/dev/null 2>&1; eq "precondition: shim-cmp5 exits 5 on the compare" "$?" 5
for val in 250000 900000; do
  printf '{"autoCompactWindow":%s}\n' "$val" >"$SJ"
  cp "$SJ" "$C/cur.expected"
  out="$(PATH="$C/shim-cmp5:$PATH" cast --settings)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "settings (compare fails, $val): exited 0"
  inc "$out" "| autoCompactWindow | ERROR |" "settings (compare fails, $val): no ERROR row"
  exc "$out" "| autoCompactWindow | KEPT |" "settings (compare fails, $val): a KEPT row"
  exc "$out" "| autoCompactWindow | OK |" "settings (compare fails, $val): an OK row"
  exc "$out" "**Settings defaults applied**" "settings (compare fails, $val): all-clear"
  cmp -s "$SJ" "$C/cur.expected" && ok || bad "settings (compare fails, $val): settings.json changed"
  out="$(PATH="$C/shim-cmp5:$PATH" cast --verify-settings)"; rc=$?
  [ "$rc" -ne 0 ] && ok || bad "verify-settings (compare fails, $val): exited 0"
  inc "$out" "| autoCompactWindow | ERROR |" "verify-settings (compare fails, $val): no ERROR row"
  exc "$out" "| autoCompactWindow | USER-VALUE |" "verify-settings (compare fails, $val): a USER-VALUE row"
  exc "$out" "| autoCompactWindow | OK |" "verify-settings (compare fails, $val): an OK row"
  exc "$out" "All settings defaults verified" "verify-settings (compare fails, $val): all-clear"
  cmp -s "$SJ" "$C/cur.expected" && ok || bad "verify-settings (compare fails, $val): settings.json changed"
done
reset_wired

# === bash -n ===============================================================
bash -n "$ROUTE" && ok || bad "bash -n tier-routing.sh"
bash -n "$GUARD" && ok || bad "bash -n tier-guard.sh"

echo "tier local add-on tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
