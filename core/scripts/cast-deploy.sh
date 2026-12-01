#!/usr/bin/env bash
# cast-deploy.sh — Generic Forge v2 membrane deploy.
#
# Layout:
#   $AGENTS_DIR/skills/<name>/       neutral cross-tool skill store (Open Agent Skills standard, comment-only)
#   $AGENTS_DIR/scripts/             canonical runtime scripts (none at present)
#   $MEMBRANE/skills/                REAL dir — Claude copies WITH injected `model:` frontmatter
#   $MEMBRANE/scripts/               symlink → $AGENTS_DIR/scripts/ (hooks call by absolute path)
#
# Why skills are NOT symlinked: $AGENTS_DIR/skills is read natively by other tools
# (Codex, Gemini) and must stay vendor-neutral. The Claude copy needs a real `model:`
# frontmatter field (translated from each skill's neutral `<!-- model: -->` hint) so
# Claude Code applies the per-skill model tier (haiku/sonnet/opus). Those two requirements conflict in
# one file, so $MEMBRANE/skills is a real directory holding Claude-flavoured copies.
# Scripts carry no frontmatter, so they stay symlinked — single source of truth where
# divergence isn't needed. The Claude copy is a deterministic function of the neutral
# one (neutral + injected line), regenerated on every cast, so there's no real drift.
#
# Usage:
#   cast-deploy.sh <skill-name> [<skill-name> ...]   deploy specific skills
#   cast-deploy.sh --all                              deploy all skills + scripts + symlinks
#   cast-deploy.sh --verify                           verify all skills match forge
#   cast-deploy.sh --scripts                          deploy runtime scripts only
#   cast-deploy.sh --verify-scripts                   verify runtime scripts match forge
#   cast-deploy.sh --rules                            deploy forge core/rules → full block in $AGENTS_DIR/AGENTS.md + @-import pointer block in $MEMBRANE/CLAUDE.md
#   cast-deploy.sh --verify-rules                     verify both blocks (AGENTS.md full rules, CLAUDE.md import pointer)
#   cast-deploy.sh --hooks                            deploy forge core/hooks/*.sh → membrane hooks/ (+ wire forge's own entries into settings.json)
#   cast-deploy.sh --verify-hooks                     verify membrane hook bodies match forge core/hooks
#   cast-deploy.sh --retire-skills                    remove retired skills (FORGE_SKILL_RETIRED) from both stores, only when unmodified
#   cast-deploy.sh --list-retired-skills              print the retired skill names, one per line
#   cast-deploy.sh --settings                         apply forge settings defaults to membrane settings.json (SET-IF-ABSENT)
#   cast-deploy.sh --verify-settings                  verify forge settings defaults are present in membrane settings.json
#   cast-deploy.sh --bootstrap                        create dirs + symlinks (no skill deploy)
#
# Environment overrides:
#   FORGE_PATH       path to forge repo (canonical) — falls back to CLAUDE.md forge-path: line
#   FORGE_MEMBRANE   harness config dir (default $HOME/.claude)
#   FORGE_AGENTS_DIR canonical Open Agent Skills dir (default $HOME/.agents)
#   FORGE_AGENTS_RULES_FILE  global cross-tool rules file (default $AGENTS_DIR/AGENTS.md)

set -euo pipefail

# --- Resolve paths ---
MEMBRANE="${FORGE_MEMBRANE:-$HOME/.claude}"
AGENTS_DIR="${FORGE_AGENTS_DIR:-$HOME/.agents}"

FORGE_PATH="${FORGE_PATH:-}"
if [[ -z "$FORGE_PATH" && -f "$MEMBRANE/CLAUDE.md" ]]; then
  FORGE_PATH=$(sed -n 's/^forge-path:[[:space:]]*//p' "$MEMBRANE/CLAUDE.md" 2>/dev/null | sed 's/[[:space:]]*$//' || true)
fi
if [[ -z "$FORGE_PATH" ]]; then
  echo "ERROR: forge path not configured. Set FORGE_PATH env var, or add 'forge-path: /path/to/forge' to $MEMBRANE/CLAUDE.md." >&2
  exit 1
fi

FORGE_SKILLS="$FORGE_PATH/core/skills"
FORGE_SCRIPTS="$FORGE_PATH/claude-helpers/scripts"
FORGE_RULES="$FORGE_PATH/core/rules"
AGENTS_RULES_FILE="${FORGE_AGENTS_RULES_FILE:-$AGENTS_DIR/AGENTS.md}"   # global cross-tool file: holds the full forge rules
MEMBRANE_RULES_FILE="$MEMBRANE/CLAUDE.md"   # Claude Code's global file: holds only a short block that @-imports $AGENTS_RULES_FILE (Claude Code reads no user-level AGENTS.md itself)
FORGE_HOOKS="$FORGE_PATH/core/hooks"
MEMBRANE_HOOKS="$MEMBRANE/hooks"
MEMBRANE_SETTINGS_FILE="$MEMBRANE/settings.json"

AGENTS_SKILLS="$AGENTS_DIR/skills"
AGENTS_SCRIPTS="$AGENTS_DIR/scripts"
MEMBRANE_SKILLS="$MEMBRANE/skills"
MEMBRANE_SCRIPTS_LINK="$MEMBRANE/scripts"

# No runtime scripts are deployed to the membrane at present.
SCRIPTS_MANIFEST=()

if [[ ! -d "$FORGE_SKILLS" ]]; then
  echo "ERROR: Forge skills not found at $FORGE_SKILLS" >&2
  exit 1
fi

# --- bootstrap_layout: idempotently create $AGENTS_DIR + symlinks ---
bootstrap_layout() {
  mkdir -p "$AGENTS_SKILLS" "$AGENTS_SCRIPTS" "$MEMBRANE"

  # Skills are deployed to TWO targets that must differ:
  #   $AGENTS_SKILLS   — neutral cross-tool canonical store (comment-only, no frontmatter)
  #   $MEMBRANE_SKILLS — Claude discovery dir, real copies WITH injected `model:` frontmatter
  # Under Phase C, $MEMBRANE/skills was a directory symlink → $AGENTS_SKILLS, so the two
  # were the same files. Per-tool model frontmatter means they can no longer be: convert
  # $MEMBRANE/skills back to a real directory. (Scripts have no frontmatter, so they stay
  # symlinked — single source of truth preserved where divergence isn't needed.)
  if [[ -L "$MEMBRANE_SKILLS" ]]; then
    echo "  ↻ Unlinking $MEMBRANE_SKILLS (was symlink → $AGENTS_SKILLS); becomes a real Claude-flavoured dir"
    rm -f "$MEMBRANE_SKILLS"
  fi
  mkdir -p "$MEMBRANE_SKILLS"

  # Migrate scripts/ if it's a real directory (one-time conversion), then symlink.
  if [[ -d "$MEMBRANE_SCRIPTS_LINK" && ! -L "$MEMBRANE_SCRIPTS_LINK" ]]; then
    echo "  ↻ Migrating existing $MEMBRANE_SCRIPTS_LINK → $AGENTS_SCRIPTS"
    for entry in "$MEMBRANE_SCRIPTS_LINK"/*; do
      [[ -e "$entry" ]] || continue
      base=$(basename "$entry")
      if [[ -e "$AGENTS_SCRIPTS/$base" ]]; then
        rm -rf "$entry"
      else
        mv "$entry" "$AGENTS_SCRIPTS/"
      fi
    done
    rmdir "$MEMBRANE_SCRIPTS_LINK" 2>/dev/null || rm -rf "$MEMBRANE_SCRIPTS_LINK"
  fi

  # Scripts stay symlinked (no per-tool divergence); skills do NOT (Claude copy differs).
  ln -sfn "$AGENTS_SCRIPTS" "$MEMBRANE_SCRIPTS_LINK"
}

# --- Model tier pins. All tiers deploy as exact model ids (not floating
#     aliases) because a floating alias can resolve to a model outside an org's
#     availableModels allowlist, and Claude Code then silently ignores the pin
#     (measured 2026-09-28: a `sonnet`-pinned skill ran at the session model).
#     Change these constants when the allowlist moves: add the new id to
#     availableModels on every machine BEFORE casting the new pin. ---
FORGE_OPUS_MODEL="claude-opus-5-5"
FORGE_SONNET_MODEL="claude-sonnet-5-5"
FORGE_HAIKU_MODEL="claude-haiku-5-5"

# --- tier_to_model: map a neutral model tier to the Claude `model:` value.
#     Shared by injection and --verify so the two can never drift. Returns empty
#     for inherit/unhinted/unknown (ride the session model — nothing injected). ---
tier_to_model() {
  case "$1" in
    haiku)  printf '%s' "$FORGE_HAIKU_MODEL" ;;
    sonnet) printf '%s' "$FORGE_SONNET_MODEL" ;;
    opus)   printf '%s' "$FORGE_OPUS_MODEL" ;;
    *)      printf '' ;;
  esac
}

# --- inject_model_frontmatter: translate the neutral `<!-- model: <tier> -->`
#     comment in a deployed skill into a real `model:` frontmatter field that
#     Claude Code honours. haiku/sonnet/opus are injected (opus as the pinned
#     FORGE_OPUS_MODEL); `inherit` and unhinted skills ride the session model
#     untouched; any other tier value WARNs to stderr and injects nothing (rides
#     the session model). The neutral comment stays in the body, so the source in
#     core/ and the forge-build distributable remain 100% vendor-neutral. Per the
#     Open Agent Skills spec, other tools (Codex/Gemini) ignore the unknown
#     `model:` key — the value is never interpreted, so this is invisible to
#     non-Claude harnesses. ---
inject_model_frontmatter() {
  local file="$1"
  [[ -f "$file" ]] || return 0
  local tier model
  tier=$(grep -m1 -oE '<!--[[:space:]]*model:[[:space:]]*[a-zA-Z]+' "$file" 2>/dev/null | grep -oE '[a-zA-Z]+$' || true)
  case "$tier" in
    ""|haiku|sonnet|opus|inherit) ;;
    *) echo "WARN: unknown model tier '$tier' in $file — no frontmatter injected; skill rides the session model" >&2 ;;
  esac
  model=$(tier_to_model "$tier")
  awk -v model="$model" '
    BEGIN { n = 0 }
    /^---[[:space:]]*$/ {
      n++
      if (n == 2 && model != "") print "model: " model
      print
      next
    }
    (n == 1 && /^model:[[:space:]]/) { next }   # drop any stale injected line inside frontmatter
    { print }
  ' "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}

# --- skill_diff: compare a forge source skill dir against its deployed copy,
#     ignoring the Claude-only `model:` frontmatter line injected above. Echoes
#     the diff (empty == equivalent). Keeps --verify from flagging every skill. ---
skill_diff() {
  local src="$1" dst="$2"
  diff -rq --strip-trailing-cr --exclude=SKILL.md "$src" "$dst" 2>/dev/null || true
  if [[ -f "$src/SKILL.md" && -f "$dst/SKILL.md" ]]; then
    diff --strip-trailing-cr \
      <(grep -v '^model:[[:space:]]' "$src/SKILL.md" 2>/dev/null) \
      <(grep -v '^model:[[:space:]]' "$dst/SKILL.md" 2>/dev/null) 2>/dev/null || true
  fi
}

# --- Rules deploy: write forge's core/rules/ into the global cross-tool
#     $AGENTS_RULES_FILE (~/.agents/AGENTS.md) as a single marker-delimited managed
#     block, and put only a short block with an `@~/.agents/AGENTS.md` import line
#     into the membrane's CLAUDE.md (Claude Code does not read a user-level
#     AGENTS.md itself; the import makes it load every rule). Idempotent — regenerated
#     every cast, so editing a rule in forge core/rules/ + re-casting updates the
#     block in place with no duplication. Personal content outside the markers is
#     never touched (same contract as the forge-path: line /forge manages). This
#     is how a HARD RULE authored in forge reaches every teammate's membrane. ---
RULES_START='<!-- FORGE-RULES:START — managed by /forge; this block is regenerated from forge core/rules/ on every cast. Edit the forge source, not here. -->'
RULES_END='<!-- FORGE-RULES:END -->'

build_rules_block() {
  # Emits the full managed block (markers included) to stdout.
  echo "$RULES_START"
  echo ""
  echo "# Forge-Managed HARD RULES"
  echo ""
  echo "_Deployed from the forge's \`core/rules/\` on each \`/forge\` cast to the global \`AGENTS.md\` (cross-tool; Claude Code imports it from \`CLAUDE.md\`). To change these, edit the forge \`core/rules/\` source and re-cast with \`/forge\` — edits between the markers are overwritten._"
  echo ""
  for f in "$FORGE_RULES"/*.md; do
    [[ -f "$f" ]] || continue
    cat "$f"
    echo ""
  done
  echo "$RULES_END"
}

build_pointer_block() {
  # Emits the short CLAUDE.md block (same markers) that @-imports the global AGENTS.md.
  local import_path="$AGENTS_RULES_FILE"
  if [[ "$import_path" == "$HOME"/* ]]; then
    import_path="~${import_path#"$HOME"}"
  fi
  echo "$RULES_START"
  echo ""
  echo "# Forge-Managed HARD RULES"
  echo ""
  echo "The full forge rules live in the global cross-tool AGENTS.md and are imported below; they are regenerated each cast, so edit the forge \`core/rules/\` source, not either file."
  echo ""
  echo "@$import_path"
  echo ""
  echo "$RULES_END"
}

# upsert_block <file> <blockfile>: create the file, replace the marker-delimited
# block in place, or append it. Content outside the markers is never touched.
# Prints the action word (CREATED / UPDATED / DEPLOYED).
upsert_block() {
  local file="$1" block="$2" tmp
  mkdir -p "$(dirname "$file")"
  if [[ ! -f "$file" ]]; then
    cat "$block" > "$file"
    echo "CREATED"
  elif grep -qF 'FORGE-RULES:START' "$file"; then
    tmp=$(mktemp)
    awk -v blockfile="$block" '
      index($0, "FORGE-RULES:START") {
        while ((getline line < blockfile) > 0) print line
        close(blockfile)
        skip = 1
        next
      }
      index($0, "FORGE-RULES:END") { skip = 0; next }
      skip != 1 { print }
    ' "$file" > "$tmp"
    mv "$tmp" "$file"
    echo "UPDATED"
  else
    printf '\n' >> "$file"
    cat "$block" >> "$file"
    echo "DEPLOYED"
  fi
}

deploy_rules() {
  echo "## Deploying forge core/rules → $AGENTS_RULES_FILE (full) + $MEMBRANE_RULES_FILE (import pointer)"
  echo ""
  if [[ ! -d "$FORGE_RULES" ]]; then
    echo "| rules | SKIP | $FORGE_RULES not found |"
    return 0
  fi

  local block action
  block=$(mktemp)
  build_rules_block > "$block"
  action=$(upsert_block "$AGENTS_RULES_FILE" "$block")
  echo "| agents-rules | $action | full managed block in $AGENTS_RULES_FILE (personal content preserved) |"

  build_pointer_block > "$block"
  action=$(upsert_block "$MEMBRANE_RULES_FILE" "$block")
  echo "| claude-pointer | $action | import pointer block in $MEMBRANE_RULES_FILE (personal content preserved) |"
  rm -f "$block"
  echo ""
  echo "**Rules deploy complete**"
}

# _verify_block <label> <file> <expected-block-builder>: one OK/MISSING/DRIFT row.
_verify_block() {
  local label="$1" file="$2" builder="$3"
  if [[ ! -f "$file" ]] || ! grep -qF 'FORGE-RULES:START' "$file"; then
    echo "| $label | MISSING | no managed block in $file — run cast-deploy.sh --rules |"
    return 1
  fi
  local block current rc=0
  block=$(mktemp); current=$(mktemp)
  "$builder" > "$block"
  awk 'index($0,"FORGE-RULES:START"){f=1} f{print} index($0,"FORGE-RULES:END"){f=0}' "$file" > "$current"
  if diff -q --strip-trailing-cr "$block" "$current" >/dev/null 2>&1; then
    echo "| $label | OK | $file block matches expected |"
  else
    echo "| $label | DRIFT | $file block differs from expected — run cast-deploy.sh --rules |"
    rc=1
  fi
  rm -f "$block" "$current"
  return $rc
}

verify_rules() {
  echo "## Rules Verification"
  echo ""
  local rc=0
  _verify_block agents-rules "$AGENTS_RULES_FILE" build_rules_block || rc=1
  _verify_block claude-pointer "$MEMBRANE_RULES_FILE" build_pointer_block || rc=1
  return $rc
}

# --- Hooks deploy/verify: copy forge core/hooks/*.sh bodies into the
#     membrane's hooks/ dir, then wire ONLY forge's own hook entries (FORGE_HOOK_WIRING) into
#     settings.json via an idempotent jq merge.
#
#     Why forge writes settings.json now: it used to only PRINT "not wired",
#     on the doctrine that wiring was per-user. On a multi-user box that line
#     was N separate manual steps nobody performed — an audit found every
#     human membrane carrying hook BODIES with no registration at all. Bodies
#     without nerves are worse than no bodies: the membrane reads as enforced
#     and enforces nothing. Same managed-block pattern as --rules writing into
#     CLAUDE.md between FORGE-RULES markers; here the entry's `command` string
#     containing the hook filename IS the marker.
#
#     Scope discipline: the merge only ever touches the events named in
#     FORGE_HOOK_WIRING (PreToolUse, UserPromptSubmit, Stop, SessionStart),
#     and within those only array entries whose command matches a forge hook
#     filename. Both the per-row remove and the verify lookup use refs_name (see
#     _retired_jq_defs): a whitespace token, quotes stripped, whose last path
#     component EXACTLY equals the filename — no regex, so a hand-written
#     "/opt/x/bypass-stop.sh" is never mistaken for pass-stop.sh. Retired
#     names are matched the same way.
#     Permissions, env, model,
#     statusline and any hand-written hooks are read and re-emitted verbatim.
#     Remove-then-append makes it idempotent AND self-healing: a stale matcher
#     (e.g. the pre-Agent "Edit|Write|NotebookEdit") is corrected on the next
#     cast. Atomic temp-file + mv, so an interrupted cast cannot leave a
#     truncated settings.json that breaks the harness on next start. ---

# The forge-managed hook registrations. One row per hook body:
#   <filename>|<event>|<matcher>
# The matcher for tier-guard MUST include Agent — the spawn gate is dark
# without it (see core/hooks/tier-guard.sh header). Several rows may share an
# event (tier-guard and arts-gate are both PreToolUse): wiring and verify key
# each row on its exact hook basename, so each row owns its own entry.
FORGE_HOOK_WIRING=(
  "tier-guard.sh|PreToolUse|Edit|Write|NotebookEdit|Agent"
  "arts-gate.sh|PreToolUse|Bash"
  "tier-routing.sh|UserPromptSubmit|"
  "pass-stop.sh|Stop|"
  "pass-start.sh|SessionStart|clear"
)

# Hook bodies forge used to ship and no longer does (renamed or dropped). The
# cast strips their settings.json entries from EVERY event, not just the one
# they were wired under, so a renamed hook never double-fires next to its new
# name. After stripping, --hooks UNLINKS each retired body from the membrane
# hooks/ dir (one RETIRED row per body actually removed). The removal is rm -f
# only, never cp/overwrite in place: a detached job may still be executing the
# old body and bash reads scripts incrementally; unlinking keeps the open inode
# alive until that job exits. The settings-stripping stays so a stale entry on
# a machine that never cast the previous release is still removed. verify
# reports a body still on disk as a RETIRED-BODY warning (non-fatal: the next
# --hooks removes it) and a body still wired as RETIRED-WIRED (an error).
FORGE_HOOK_RETIRED=(handoff-stop.sh handoff-start.sh)

# Skills forge used to ship and no longer does. The cast removes a retired skill
# from BOTH stores (<membrane>/skills and <agents>/skills) so /forge never sees
# it as a membrane-only skill and offers to absorb it back into forge. Guarded:
# a store copy is removed only when it is a plain directory (not a symlink)
# holding EXACTLY the listed files, each byte-identical to what forge shipped
# (SKILL.md compared without its injected `model:` line). Anything else —
# extra files, edited content, a symlink — is a user-modified dir: kept and
# reported, never deleted.
#   <name>|<file>:<sha256>|<file>:<sha256>...
FORGE_SKILL_RETIRED=(
  "handoff|SKILL.md:8b7907dd2aa24e41213c4b9a3b1464a70938d20dc955139cc21eb68933395957|handoff.sh:78769c4868df1912074c7cfbdbf88880ee6dade91e109acb891a435c17426c19"
)

# jq helpers shared by wire_hooks and verify_hooks. A command references a
# retired body when any whitespace-separated token (quotes stripped) has a
# final path component EXACTLY equal to the name — no regex, so a hand-written
# "/opt/x/my-handoff-stop.sh.bak-runner" is not a match.
_retired_jq_defs='
  def refs_name($n): (if type == "string" then . else "" end) | [splits("[[:space:]]+") | gsub("[\"'"'"']"; "") | split("/") | last] | any(. == $n);
  def refs_any($ns): . as $c | any($ns[]; . as $n | $c | refs_name($n));
'

# The forge-managed settings defaults. One row per key:
#   <key>|<json-value>
# Applied with SET-IF-ABSENT semantics: if the key already exists in membrane
# settings.json (user's own choice), it is left untouched; otherwise set to
# this default. Why autoCompactWindow 250k: on 1M-context models auto-compact
# defaults to ~967k, so sessions grow to ~1M before trimming; cache reads
# dominate usage; 250k cap cuts that. Users can still override via env var
# CLAUDE_CODE_AUTO_COMPACT_WINDOW or --autocompact flag.
FORGE_SETTINGS_DEFAULTS=(
  "autoCompactWindow|250000"
)

# Give a settings.json temp file the original's mode before it replaces it
# (mktemp-free redirect creates it under the umask, which may widen 0600).
_keep_settings_mode() {
  if [[ -e "$MEMBRANE_SETTINGS_FILE" ]]; then
    chmod --reference="$MEMBRANE_SETTINGS_FILE" "$1" 2>/dev/null || return 1
  fi
  return 0
}

# Split a FORGE_HOOK_WIRING row into base/event/matcher (matcher may contain |).
_wiring_parts() {
  local row="$1"
  _w_base="${row%%|*}"; row="${row#*|}"
  _w_event="${row%%|*}"; _w_matcher="${row#*|}"
  # No trailing field at all means an empty matcher, not a repeat of the event.
  if [[ "$_w_event" == "$row" ]]; then _w_matcher=""; fi
  return 0   # must end truthy: the script runs under `set -e`
}

# Wire forge's hook entries into the membrane settings.json. Idempotent.
wire_hooks() {
  if ! command -v jq >/dev/null 2>&1; then
    echo "| settings.json | SKIP | jq not found — cannot wire, add entries by hand (see core/hooks/README.md) |"
    return 1
  fi
  [[ -f "$MEMBRANE_SETTINGS_FILE" ]] || echo '{}' > "$MEMBRANE_SETTINGS_FILE"
  if ! jq -e . "$MEMBRANE_SETTINGS_FILE" >/dev/null 2>&1; then
    echo "| settings.json | ERROR | not valid JSON — refusing to touch it |"
    return 1
  fi
  # One-time backup before the first managed write.
  if [[ ! -f "$MEMBRANE_SETTINGS_FILE.pre-forge-hooks.bak" ]]; then
    cp "$MEMBRANE_SETTINGS_FILE" "$MEMBRANE_SETTINGS_FILE.pre-forge-hooks.bak"
  fi
  local row tmp name ev retired_json retired_msgs="" wire_failed=0
  # Strip retired hook entries from every event before (re)wiring. Only the
  # retired hooks[] items are dropped; an entry left with no hooks is dropped;
  # an event array is dropped only if this removal emptied it (pre-existing
  # empty arrays and every other key are re-emitted verbatim).
  retired_json=$(printf '%s\n' "${FORGE_HOOK_RETIRED[@]}" | jq -R . | jq -sc .)
  for name in "${FORGE_HOOK_RETIRED[@]}"; do
    while IFS= read -r ev; do
      [[ -n "$ev" ]] && retired_msgs+="| $name | RETIRED | entry removed from $ev |"$'\n'
    done < <(jq -r --arg n "$name" "$_retired_jq_defs"'
      (.hooks // {}) | if type == "object" then to_entries[] else empty end
      | select((.value | type) == "array")
      | select([.value[]?.hooks[]?.command] | any(refs_name($n)))
      | .key' "$MEMBRANE_SETTINGS_FILE" 2>/dev/null)
  done
  tmp="$MEMBRANE_SETTINGS_FILE.tmp.$$"
  if jq --argjson ns "$retired_json" "$_retired_jq_defs"'
    if (.hooks | type) == "object" then
      .hooks |= reduce keys_unsorted[] as $k (.;
        if (.[$k] | type) == "array" and (.[$k] | length) > 0 then
          [ .[$k][]
            | if (.hooks | type) == "array" and ([.hooks[]?.command] | any(refs_any($ns)))
              then .hooks = [.hooks[] | select((.command | refs_any($ns)) | not)]
                   | select((.hooks | length) > 0)
              else . end ] as $new
          | if ($new | length) == 0 then del(.[$k]) else .[$k] = $new end
        else . end)
    else . end
  ' "$MEMBRANE_SETTINGS_FILE" > "$tmp" 2>/dev/null && [[ -s "$tmp" ]] \
     && _keep_settings_mode "$tmp" && mv "$tmp" "$MEMBRANE_SETTINGS_FILE"; then
    printf '%s' "$retired_msgs"
  else
    rm -f "$tmp"
    echo "| retired hooks | ERROR | jq strip failed — settings.json left unchanged |"
    wire_failed=1
  fi
  for row in "${FORGE_HOOK_WIRING[@]}"; do
    _wiring_parts "$row"
    [[ -f "$MEMBRANE_HOOKS/$_w_base" ]] || continue
    tmp="$MEMBRANE_SETTINGS_FILE.tmp.$$"
    if jq --arg event "$_w_event" \
          --arg matcher "$_w_matcher" \
          --arg base "$_w_base" \
          --arg cmd "$MEMBRANE_HOOKS/$_w_base" "$_retired_jq_defs"'
      .hooks //= {}
      | .hooks[$event] = (
          ((.hooks[$event] // [])
             | map(select([.hooks[]?.command // ""] | any(refs_name($base)) | not)))
          + [{matcher: $matcher, hooks: [{type: "command", command: $cmd}]}]
        )
    ' "$MEMBRANE_SETTINGS_FILE" > "$tmp" 2>/dev/null && [[ -s "$tmp" ]] \
       && _keep_settings_mode "$tmp" && mv "$tmp" "$MEMBRANE_SETTINGS_FILE"; then
      echo "| $_w_base | WIRED | $_w_event matcher='${_w_matcher:-<all>}' |"
    else
      rm -f "$tmp"
      echo "| $_w_base | ERROR | jq wiring failed: could not update .hooks.$_w_event (entry shape, or settings.json not writable) — left unchanged by this row |"
      wire_failed=1
    fi
  done
  if [[ "$wire_failed" -ne 0 ]]; then
    echo ""
    echo "**Hooks deploy FAILED — bodies installed, wiring or retired-entry removal incomplete; retired bodies kept. Check settings.json and its permissions, then rerun --hooks**"
  fi
  return "$wire_failed"
}
# Unlink retired hook bodies (see FORGE_HOOK_RETIRED). Runs AFTER wire_hooks has
# stripped their settings.json entries, so nothing is wired to a missing file.
# rm -f only; one RETIRED row per body actually removed, nothing for an absent one.
unlink_retired_hooks() {
  local name
  for name in "${FORGE_HOOK_RETIRED[@]}"; do
    if [[ -e "$MEMBRANE_HOOKS/$name" || -L "$MEMBRANE_HOOKS/$name" ]]; then
      rm -f "$MEMBRANE_HOOKS/$name"
      echo "| $name | RETIRED | body removed from $MEMBRANE_HOOKS |"
    fi
  done
  return 0   # must end truthy: the script runs under `set -e`
}

deploy_hooks() {
  echo "## Deploying forge core/hooks → $MEMBRANE_HOOKS"
  echo ""
  if [[ ! -d "$FORGE_HOOKS" ]]; then
    echo "| hooks | SKIP | $FORGE_HOOKS not found |"
    return 0
  fi
  (umask go-w; mkdir -p -- "$MEMBRANE_HOOKS")
  # Whoever can write the folder can replace a 755 body by rename: close it (a safe mode is left alone).
  if ! _hook_mode_safe "$MEMBRANE_HOOKS" -L; then
    chmod go-w -- "$MEMBRANE_HOOKS" || true
    if ! _hook_mode_safe "$MEMBRANE_HOOKS" -L; then
      echo "| hooks | ERROR | $MEMBRANE_HOOKS could not be confirmed safe (group- or world-writable, or its mode could not be read or changed) — hooks not deployed |"
      return 1
    fi
    echo "| hooks | CHMOD | $MEMBRANE_HOOKS was group- or world-writable; removed go-w; check any files there that forge did not put there |"
  fi
  local any=0
  for f in "$FORGE_HOOKS"/*.sh; do
    [[ -f "$f" ]] || continue
    any=1
    local base dest
    base=$(basename "$f")
    dest="$MEMBRANE_HOOKS/$base"
    # Fixed 755, never the source's mode: a group-writable forge checkout must
    # not make the deployed hook (which runs on every prompt) group-writable.
    # -T: a directory at the destination fails the deploy instead of receiving the file inside it.
    install -T -m 755 "$f" "$dest"
    echo "| $base | DEPLOYED | $(stat -c %s "$f") bytes, mode $(stat -c %a "$dest") |"
  done
  if [[ "$any" -eq 0 ]]; then
    echo "| hooks | SKIP | no *.sh files found in $FORGE_HOOKS |"
    echo ""
    echo "**Hooks deploy complete — nothing to wire**"
    return 0
  fi
  wire_hooks
  unlink_retired_hooks
  echo ""
  echo "**Hooks deploy complete — bodies installed and forge hook entries wired in $MEMBRANE_SETTINGS_FILE**"
}

# True when a deployed hook body is neither group- nor world-writable.
# Optional 2nd arg -L follows a symlink (used for the hooks folder, not bodies).
_hook_mode_safe() {
  local mode
  mode=$(stat ${2-} -c %a -- "$1" 2>/dev/null) || return 1
  [[ "$mode" =~ ^[0-7]+$ ]] || return 1
  (( (8#$mode & 8#022) == 0 ))
}

verify_hooks() {
  echo "## Hooks Verification"
  echo ""
  local errors=0
  if [[ ! -d "$FORGE_HOOKS" ]]; then
    echo "| hooks | SKIP | $FORGE_HOOKS not found |"
    return 0
  fi
  if [[ -d "$MEMBRANE_HOOKS" ]] && ! _hook_mode_safe "$MEMBRANE_HOOKS" -L; then
    local hm
    hm=$(stat -L -c %a -- "$MEMBRANE_HOOKS" 2>/dev/null) || true
    echo "| hooks | WRITABLE | folder $MEMBRANE_HOOKS is mode ${hm:-unreadable} — not confirmed safe from group or world write — run cast-deploy.sh --hooks, or fix the owner |"
    errors=$((errors + 1))
  fi
  for f in "$FORGE_HOOKS"/*.sh; do
    [[ -f "$f" ]] || continue
    local base dest
    base=$(basename "$f")
    dest="$MEMBRANE_HOOKS/$base"
    if [[ ! -f "$dest" ]]; then
      echo "| $base | MISSING | Not deployed to $MEMBRANE_HOOKS — run cast-deploy.sh --hooks |"
      errors=$((errors + 1))
    elif ! diff -q "$f" "$dest" >/dev/null 2>&1; then
      echo "| $base | DIFFERS | Drift between forge and membrane — run cast-deploy.sh --hooks |"
      errors=$((errors + 1))
    elif ! _hook_mode_safe "$dest"; then
      echo "| $base | WRITABLE | deployed body is mode $(stat -c %a "$dest" 2>/dev/null) (group- or world-writable) — run cast-deploy.sh --hooks |"
      errors=$((errors + 1))
    else
      echo "| $base | OK | In sync |"
    fi
  done

  # Registration check. Bodies alone are NOT enforcement — a membrane with
  # hook files and no settings.json entries reads as guarded and guards
  # nothing, which is strictly worse than having neither. This check FAILS
  # (contributes to a non-zero exit) rather than warning, and it verifies the
  # MATCHER too: a stale tier-guard matcher without Agent leaves the spawn
  # gate dark while every body byte-compares clean.
  local row
  for row in "${FORGE_HOOK_WIRING[@]}"; do
    _wiring_parts "$row"
    [[ -f "$FORGE_HOOKS/$_w_base" ]] || continue
    if [[ ! -f "$MEMBRANE_SETTINGS_FILE" ]]; then
      echo "| $_w_base | UNWIRED | no $MEMBRANE_SETTINGS_FILE — run cast-deploy.sh --hooks |"
      errors=$((errors + 1))
      continue
    fi
    # jq emits the literal token ABSENT when no entry references this hook,
    # so an entry with an empty matcher (tier-routing's "match everything")
    # stays distinguishable from no entry at all.
    local live
    live=$(jq -r --arg event "$_w_event" --arg base "$_w_base" "$_retired_jq_defs"'
      [ (.hooks[$event] // [])[]
        | select([.hooks[]?.command // ""] | any(refs_name($base)))
        | .matcher // "" ] | first // "ABSENT"
    ' "$MEMBRANE_SETTINGS_FILE" 2>/dev/null)
    if [[ "$live" == "ABSENT" ]]; then
      echo "| $_w_base | UNWIRED | body present but no $_w_event entry in settings.json — installed-but-dark |"
      errors=$((errors + 1))
    elif [[ "$live" != "$_w_matcher" ]]; then
      echo "| $_w_base | STALE-MATCHER | $_w_event matcher is '$live', expected '$_w_matcher' — run cast-deploy.sh --hooks |"
      errors=$((errors + 1))
    else
      echo "| $_w_base | WIRED | $_w_event matcher='${_w_matcher:-<all>}' |"
    fi
  done

  # Retired hooks: still wired anywhere is an error (it fires next to, or
  # instead of, its replacement); a leftover body that nothing runs is only a
  # warning (the next --hooks unlinks it) and does not count.
  local name ev
  for name in "${FORGE_HOOK_RETIRED[@]}"; do
    if [[ -f "$MEMBRANE_SETTINGS_FILE" ]]; then
      while IFS= read -r ev; do
        [[ -n "$ev" ]] || continue
        echo "| $name | RETIRED-WIRED | still wired in settings.json under $ev — run cast-deploy.sh --hooks |"
        errors=$((errors + 1))
      done < <(jq -r --arg n "$name" "$_retired_jq_defs"'
        (.hooks // {}) | if type == "object" then to_entries[] else empty end
        | select((.value | type) == "array")
        | select([.value[]?.hooks[]?.command] | any(refs_name($n)))
        | .key' "$MEMBRANE_SETTINGS_FILE" 2>/dev/null)
    fi
    if [[ -e "$MEMBRANE_HOOKS/$name" || -L "$MEMBRANE_HOOKS/$name" ]]; then
      echo "| $name | RETIRED-BODY | warning: retired body still in $MEMBRANE_HOOKS (unused; the next cast-deploy.sh --hooks removes it) |"
    fi
  done

  echo ""
  if [[ $errors -eq 0 ]]; then
    echo "**All hooks verified OK — bodies in sync and wired**"
  else
    echo "**$errors hook issue(s) need attention**"
  fi
  return $errors
}

# --- Settings defaults: apply forge defaults to membrane settings.json with
#     SET-IF-ABSENT semantics. If a key already exists (user's own choice), it
#     is left untouched and reported as KEPT; otherwise it is set and reported
#     as SET. Same atomic jq merge pattern as wire_hooks. ---

apply_settings_defaults() {
  echo "## Applying forge settings defaults to $MEMBRANE_SETTINGS_FILE"
  echo ""
  if ! command -v jq >/dev/null 2>&1; then
    echo "| settings | SKIP | jq not found — cannot apply defaults |"
    return 1
  fi
  [[ -f "$MEMBRANE_SETTINGS_FILE" ]] || echo '{}' > "$MEMBRANE_SETTINGS_FILE"
  if ! jq -e . "$MEMBRANE_SETTINGS_FILE" >/dev/null 2>&1; then
    echo "| settings | ERROR | not valid JSON — refusing to touch it |"
    return 1
  fi
  # One-time backup before the first managed write.
  if [[ ! -f "$MEMBRANE_SETTINGS_FILE.pre-forge-settings.bak" ]]; then
    cp "$MEMBRANE_SETTINGS_FILE" "$MEMBRANE_SETTINGS_FILE.pre-forge-settings.bak"
  fi
  local row key value tmp
  for row in "${FORGE_SETTINGS_DEFAULTS[@]}"; do
    key="${row%%|*}"
    value="${row#*|}"
    # Check if key already exists
    if jq -e --arg k "$key" 'has($k)' "$MEMBRANE_SETTINGS_FILE" >/dev/null 2>&1; then
      local current
      current=$(jq -r --arg k "$key" '.[$k]' "$MEMBRANE_SETTINGS_FILE")
      if [[ "$current" == "$value" ]]; then
        echo "| $key | OK | $value (already set) |"
      else
        echo "| $key | KEPT | user value: $current (forge default: $value) |"
      fi
    else
      tmp="$MEMBRANE_SETTINGS_FILE.tmp.$$"
      if jq --arg k "$key" --argjson v "$value" '. + {($k): $v}' "$MEMBRANE_SETTINGS_FILE" > "$tmp" 2>/dev/null && [[ -s "$tmp" ]] \
         && _keep_settings_mode "$tmp" && mv "$tmp" "$MEMBRANE_SETTINGS_FILE"; then
        echo "| $key | SET | $value |"
      else
        rm -f "$tmp"
        echo "| $key | ERROR | jq merge failed — settings.json left unchanged |"
      fi
    fi
  done
  echo ""
  echo "**Settings defaults applied**"
  return 0
}

verify_settings() {
  echo "## Settings Defaults Verification"
  echo ""
  local errors=0
  if [[ ! -f "$MEMBRANE_SETTINGS_FILE" ]]; then
    echo "| settings | MISSING | no $MEMBRANE_SETTINGS_FILE — run cast-deploy.sh --settings |"
    return 1
  fi
  if ! jq -e . "$MEMBRANE_SETTINGS_FILE" >/dev/null 2>&1; then
    echo "| settings | ERROR | not valid JSON |"
    return 1
  fi
  local row key value
  for row in "${FORGE_SETTINGS_DEFAULTS[@]}"; do
    key="${row%%|*}"
    value="${row#*|}"
    if ! jq -e --arg k "$key" 'has($k)' "$MEMBRANE_SETTINGS_FILE" >/dev/null 2>&1; then
      echo "| $key | MISSING | forge default not set — run cast-deploy.sh --settings |"
      errors=$((errors + 1))
    else
      local current
      current=$(jq -r --arg k "$key" '.[$k]' "$MEMBRANE_SETTINGS_FILE")
      if [[ "$current" == "$value" ]]; then
        echo "| $key | OK | $value |"
      else
        echo "| $key | USER-VALUE | $current (forge default: $value) |"
      fi
    fi
  done
  echo ""
  if [[ $errors -eq 0 ]]; then
    echo "**All settings defaults verified**"
  else
    echo "**$errors setting(s) missing**"
  fi
  return $errors
}

# --- Retired skills (see FORGE_SKILL_RETIRED). ---
# _retired_skill_state <dir> <spec>...: echo ok when <dir> is a plain directory
# holding exactly the spec'd files with the spec'd sha256 (SKILL.md without its
# injected `model:` line); otherwise echo the reason it is not safe to remove.
_retired_skill_state() {
  local d="$1" spec file want got listed expected
  shift
  if [[ -L "$d" || ! -d "$d" ]]; then echo "not a plain directory"; return 0; fi
  listed=$(find "$d" -mindepth 1 -printf '%P\n' 2>/dev/null | LC_ALL=C sort)
  expected=$(for spec in "$@"; do printf '%s\n' "${spec%%:*}"; done | LC_ALL=C sort)
  if [[ "$listed" != "$expected" ]]; then echo "contents differ from what forge shipped"; return 0; fi
  for spec in "$@"; do
    file="${spec%%:*}"; want="${spec#*:}"
    if [[ -L "$d/$file" || ! -f "$d/$file" ]]; then echo "$file is not a regular file"; return 0; fi
    if [[ "$file" == "SKILL.md" ]]; then
      got=$(grep -v '^model:[[:space:]]' "$d/$file" | sha256sum | cut -d' ' -f1)
    else
      got=$(sha256sum "$d/$file" | cut -d' ' -f1)
    fi
    if [[ "$got" != "$want" ]]; then echo "$file was modified"; return 0; fi
  done
  echo ok
}

# retire_skills: remove each retired skill from both stores when unmodified;
# report a row per store actually touched. A modified dir is kept and reported.
retire_skills() {
  echo "## Removing retired skills"
  echo ""
  local row name rest store d state spec specs touched=0
  for row in "${FORGE_SKILL_RETIRED[@]}"; do
    name="${row%%|*}"; rest="${row#*|}"
    IFS='|' read -r -a specs <<< "$rest"
    [[ -n "$name" && "$name" != */* && "$name" != .* ]] || continue
    for store in "$MEMBRANE_SKILLS" "$AGENTS_SKILLS"; do
      d="$store/$name"
      [[ -e "$d" || -L "$d" ]] || continue
      touched=1
      state=$(_retired_skill_state "$d" "${specs[@]}")
      if [[ "$state" == ok ]]; then
        for spec in "${specs[@]}"; do rm -f "$d/${spec%%:*}"; done
        rmdir "$d"
        echo "| $name | RETIRED-SKILL | removed $d |"
      else
        echo "| $name | RETIRED-SKILL-KEPT | $d not removed ($state) — review it and delete by hand if unwanted |"
      fi
    done
  done
  [[ "$touched" -eq 1 ]] || echo "| retired skills | OK | none present |"
  echo ""
  echo "**Retired skills processed**"
  return 0
}

if [[ "${1:-}" == "--retire-skills" ]]; then
  retire_skills
  exit 0
fi

if [[ "${1:-}" == "--list-retired-skills" ]]; then
  for row in "${FORGE_SKILL_RETIRED[@]}"; do echo "${row%%|*}"; done
  exit 0
fi

if [[ "${1:-}" == "--hooks" ]]; then
  deploy_hooks
  exit 0
fi

if [[ "${1:-}" == "--verify-hooks" ]]; then
  verify_hooks
  exit $?
fi

if [[ "${1:-}" == "--settings" ]]; then
  apply_settings_defaults
  exit 0
fi

if [[ "${1:-}" == "--verify-settings" ]]; then
  verify_settings
  exit $?
fi

# --- Verify mode: check all deployed skills for correctness ---
if [[ "${1:-}" == "--verify" ]]; then
  echo "## Deployment Verification"
  echo ""
  errors=0
  # Skills are no longer symlinked — $MEMBRANE_SKILLS must be a REAL directory now.
  if [[ -L "$MEMBRANE_SKILLS" ]]; then
    echo "| layout | STALE-SYMLINK | $MEMBRANE_SKILLS is still a symlink — redeploy to convert to a real dir |"
    errors=$((errors + 1))
  elif [[ ! -d "$MEMBRANE_SKILLS" ]]; then
    echo "| layout | MISSING | $MEMBRANE_SKILLS does not exist |"
    errors=$((errors + 1))
  fi
  for skill_dir in "$FORGE_SKILLS"/*/; do
    skill=$(basename "$skill_dir")
    [[ ! -f "$skill_dir/SKILL.md" ]] && continue
    neutral="$AGENTS_SKILLS/$skill"   # cross-tool copy — must stay comment-only
    claude="$MEMBRANE_SKILLS/$skill"  # Claude copy — carries injected frontmatter
    if [[ ! -d "$claude" || ! -d "$neutral" ]]; then
      echo "| $skill | MISSING | Not deployed to both stores |"
      errors=$((errors + 1))
      continue
    fi
    if [[ -d "$claude/$skill" || -d "$neutral/$skill" ]]; then
      echo "| $skill | NESTED BUG | Found $skill/$skill/ — redeploy needed |"
      errors=$((errors + 1))
      continue
    fi
    # The Claude copy must match forge modulo the injected model: line.
    diff_output=$(skill_diff "$skill_dir" "$claude")
    # If the neutral hint names an injectable tier, the Claude copy must carry the matching frontmatter.
    hint_tier=$(grep -m1 -oE '<!--[[:space:]]*model:[[:space:]]*[a-zA-Z]+' "$neutral/SKILL.md" 2>/dev/null | grep -oE '[a-zA-Z]+$' || true)
    hint_model=$(tier_to_model "$hint_tier")
    # The neutral copy must be byte-identical to forge — NO frontmatter leak into the cross-tool store.
    if grep -q '^model:[[:space:]]' "$neutral/SKILL.md" 2>/dev/null; then
      echo "| $skill | LEAK | model: frontmatter found in neutral cross-tool store |"
      errors=$((errors + 1))
    elif [[ -n "$diff_output" ]]; then
      echo "| $skill | DIFFERS | $diff_output |"
      errors=$((errors + 1))
    elif [[ -n "$hint_model" ]] && ! grep -q "^model:[[:space:]]*${hint_model}[[:space:]]*$" "$claude/SKILL.md" 2>/dev/null; then
      echo "| $skill | NO-INJECT | hint says $hint_tier but Claude copy lacks model: $hint_model frontmatter — redeploy |"
      errors=$((errors + 1))
    else
      echo "| $skill | OK | In sync |"
    fi
  done
  # Retired skills still on disk are a warning only (the next cast removes them).
  for row in "${FORGE_SKILL_RETIRED[@]}"; do
    for store in "$MEMBRANE_SKILLS" "$AGENTS_SKILLS"; do
      if [[ -e "${store}/${row%%|*}" || -L "${store}/${row%%|*}" ]]; then
        echo "| ${row%%|*} | RETIRED-SKILL | warning: retired skill still in $store (run cast-deploy.sh --retire-skills; the next cast removes it) |"
      fi
    done
  done
  echo ""
  verify_rules || errors=$((errors + 1))
  echo ""
  if [[ $errors -eq 0 ]]; then
    echo "**All skills + rules verified OK**"
  else
    echo "**$errors item(s) need attention**"
  fi
  exit $errors
fi

# --- Scripts deploy/verify ---
deploy_scripts() {
  echo "## Deploying ${#SCRIPTS_MANIFEST[@]} runtime script(s) to $AGENTS_SCRIPTS"
  echo ""
  for s in "${SCRIPTS_MANIFEST[@]}"; do
    src="$FORGE_SCRIPTS/$s"
    dest="$AGENTS_SCRIPTS/$s"
    if [[ ! -f "$src" ]]; then
      echo "| $s | SKIP | Not found in forge |"
      continue
    fi
    cp "$src" "$dest"
    chmod +x "$dest"
    echo "| $s | DEPLOYED | $(stat -c %s "$src") bytes |"
  done
  echo ""
  echo "**Scripts deploy complete**"
}

verify_scripts() {
  echo "## Scripts Verification"
  echo ""
  errors=0
  for s in "${SCRIPTS_MANIFEST[@]}"; do
    src="$FORGE_SCRIPTS/$s"
    dest="$AGENTS_SCRIPTS/$s"
    if [[ ! -f "$src" ]]; then
      echo "| $s | MISSING-SOURCE | Not in forge — manifest stale |"
      errors=$((errors + 1))
      continue
    fi
    if [[ ! -f "$dest" ]]; then
      echo "| $s | MISSING | Not deployed |"
      errors=$((errors + 1))
      continue
    fi
    if ! diff -q "$src" "$dest" >/dev/null 2>&1; then
      echo "| $s | DIFFERS | Drift between forge and membrane |"
      errors=$((errors + 1))
    else
      echo "| $s | OK | In sync |"
    fi
  done
  echo ""
  if [[ $errors -eq 0 ]]; then
    echo "**All scripts verified OK**"
  else
    echo "**$errors script(s) need attention**"
  fi
  exit $errors
}

if [[ "${1:-}" == "--rules" ]]; then
  deploy_rules
  exit 0
fi

if [[ "${1:-}" == "--verify-rules" ]]; then
  verify_rules
  exit $?
fi

if [[ "${1:-}" == "--bootstrap" ]]; then
  bootstrap_layout
  echo "Bootstrap complete."
  echo "  Neutral cross-tool skill store: $AGENTS_SKILLS (real dir)"
  echo "  Claude skill dir:               $MEMBRANE_SKILLS (real dir, frontmatter-injected)"
  echo "  Scripts symlink:                $MEMBRANE_SCRIPTS_LINK → $AGENTS_SCRIPTS"
  exit 0
fi

if [[ "${1:-}" == "--scripts" ]]; then
  bootstrap_layout
  deploy_scripts
  exit 0
fi

if [[ "${1:-}" == "--verify-scripts" ]]; then
  verify_scripts
fi

# --- Build skill list ---
skills=()
if [[ "${1:-}" == "--all" ]]; then
  for skill_dir in "$FORGE_SKILLS"/*/; do
    skill=$(basename "$skill_dir")
    [[ ! -f "$skill_dir/SKILL.md" ]] && continue
    skills+=("$skill")
  done
else
  skills=("$@")
fi

if [[ ${#skills[@]} -eq 0 ]]; then
  echo "Usage: cast-deploy.sh <skill-name> [...] | --all | --verify | --scripts | --verify-scripts | --rules | --verify-rules | --hooks | --verify-hooks | --retire-skills | --list-retired-skills | --settings | --verify-settings | --bootstrap" >&2
  exit 1
fi

# Always ensure layout is bootstrapped before deploying
bootstrap_layout

# --- Deploy each skill to BOTH stores ---
#   $AGENTS_SKILLS   neutral cross-tool copy (comment-only, untouched)
#   $MEMBRANE_SKILLS Claude copy (same content + injected `model:` frontmatter)
echo "## Deploying ${#skills[@]} skill(s): neutral → $AGENTS_SKILLS, Claude → $MEMBRANE_SKILLS"
echo ""
for skill in "${skills[@]}"; do
  src="$FORGE_SKILLS/$skill"
  neutral="$AGENTS_SKILLS/$skill"
  claude="$MEMBRANE_SKILLS/$skill"

  if [[ ! -d "$src" ]]; then
    echo "| $skill | SKIP | Not found in forge |"
    continue
  fi

  # Neutral cross-tool copy — NEVER injected, byte-identical to forge source.
  rm -rf "$neutral"
  cp -r "$src" "$neutral"

  # Claude discovery copy — same content, then translate the model hint into real frontmatter.
  rm -rf "$claude"
  cp -r "$src" "$claude"

  if [[ -d "$neutral/$skill" || -d "$claude/$skill" ]]; then
    echo "| $skill | ERROR | Nesting bug detected after copy! |" >&2
    exit 1
  fi

  inject_model_frontmatter "$claude/SKILL.md"

  echo "| $skill | DEPLOYED | $(find "$src" -type f | wc -l) file(s) → both stores |"
done
echo ""
echo "**Deploy complete**"

# --all also removes retired skills, deploys runtime scripts, the forge rules block, hook bodies, and settings defaults
if [[ "${1:-}" == "--all" ]]; then
  echo ""
  retire_skills
  echo ""
  deploy_scripts
  echo ""
  deploy_rules
  echo ""
  deploy_hooks
  echo ""
  apply_settings_defaults
fi
