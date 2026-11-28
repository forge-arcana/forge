#!/usr/bin/env bash
#
# Tests for the TOOL rows of forge-plan.sh and the Tool Status section of
# forge-status.sh. forge-plan.sh is fed synthetic status reports on stdin;
# forge-status.sh runs against a temp forge/membrane with a stubbed
# skill-tools.py. Never touches the real membrane.
# Run:  bash core/scripts/tests/test-forge-plan-tools.sh      (non-zero on failure)

HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."
PLAN="$HERE/forge-plan.sh"
STATUS="$HERE/forge-status.sh"
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

pass=0
fail=0
chk() { # name, haystack, needle  (needle must be present)
  if grep -qF -- "$3" <<<"$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1 (missing: $3)"; fi
}
chk_not() { # name, haystack, needle  (needle must be absent)
  if grep -qF -- "$3" <<<"$2"; then fail=$((fail + 1)); echo "FAIL: $1 (unexpected: $3)"; else pass=$((pass + 1)); fi
}

T=$'\t'
report() { # tool rows from stdin appended to an otherwise-clean report
  cat <<'EOF'
## Skill Drift Report

| Skill | Status | Action |
|-------|--------|--------|
| poke | IDENTICAL | -- |

## Learning Status

## Memory Status

| File | In Membrane | In Forge | Status |
|------|-------------|----------|--------|

## Classification Checks

## Tool Status

EOF
  cat
  printf '\n## Membrane Status -- Summary\n'
}
plan() { bash "$PLAN" --stdin; }

# 1. mise missing, all three tools missing
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}MISSING${T}-
PATH${T}-${T}-${T}/home/u/.local/share/mise/shims${T}OFF-PATH${T}-
TOOL${T}pare${T}repomix${T}npm:repomix@1.2.3${T}MISSING${T}-
TOOL${T}pare${T}osv-scanner${T}aqua:google/osv-scanner@2.0.0${T}MISSING${T}-
TOOL${T}pare${T}hyperfine${T}aqua:sharkdp/hyperfine@1.19.0${T}MISSING${T}-
EOF
)
chk "all-missing: bootstrap row" "$OUT" "bootstrap mise"
chk "all-missing: bootstrap text" "$OUT" "signature-verified, user-local"
chk "all-missing: npm row notes install scripts" "$OUT" "npm:repomix@1.2.3 via mise (for /pare) (runs package install scripts)"
chk_not "all-missing: aqua row has no scripts note" "$OUT" "hyperfine@1.19.0 via mise (for /pare) (runs"
chk "all-missing: install repomix" "$OUT" "install repomix"
chk "all-missing: install spec" "$OUT" "npm:repomix@1.2.3 via mise (for /pare)"
chk "all-missing: install hyperfine" "$OUT" "aqua:sharkdp/hyperfine@1.19.0 via mise (for /pare)"
chk "all-missing: path row" "$OUT" "add mise shims to shell profile"
chk "all-missing: 5 items" "$OUT" "5 items"
chk "all-missing: incoming header" "$OUT" "↓ INCOMING (forge → you) — 5 items"
ORDER=$(grep -oE 'bootstrap mise|install repomix|install osv-scanner|install hyperfine|path ' <<<"$OUT" | tr '\n' ',')
chk "all-missing: row order" "$ORDER" "bootstrap mise,install repomix,install osv-scanner,install hyperfine,path ,"
chk "all-missing: numbered 1" "$OUT" "[ ] 1  tool"
chk "all-missing: numbered 5" "$OUT" "[ ] 5  tool"

# 2. mise present, tool missing: no bootstrap row
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
TOOL${T}pare${T}repomix${T}npm:repomix@1.2.3${T}MISSING${T}-
EOF
)
chk "mise-present: install row" "$OUT" "install repomix"
chk_not "mise-present: no bootstrap" "$OUT" "bootstrap mise"
chk_not "mise-present: no path row" "$OUT" "shell profile"

# 3. same spec declared by two skills: one row naming both
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
TOOL${T}pare${T}repomix${T}npm:repomix@1.2.3${T}MISSING${T}-
TOOL${T}other${T}repomix${T}npm:repomix@1.2.3${T}MISSING${T}-
EOF
)
chk "shared spec: one row" "$OUT" "1 items"
chk "shared spec: both skills" "$OUT" "(for /pare, /other)"

# 4. wrong version
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
TOOL${T}pare${T}hyperfine${T}aqua:sharkdp/hyperfine@1.19.0${T}WRONG-VERSION${T}1.18.0
EOF
)
chk "wrong-version: update row" "$OUT" "update hyperfine"
chk "wrong-version: text carries the full spec" "$OUT" "1.18.0 → aqua:sharkdp/hyperfine@1.19.0 via mise (for /pare)"

# 4b. same wrong-version spec from two skills: one update row naming both
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
TOOL${T}pare${T}hyperfine${T}aqua:sharkdp/hyperfine@1.19.0${T}WRONG-VERSION${T}1.18.0
TOOL${T}other${T}hyperfine${T}aqua:sharkdp/hyperfine@1.19.0${T}WRONG-VERSION${T}1.18.0
EOF
)
chk "shared update: one row" "$OUT" "1 items"
chk "shared update: both skills" "$OUT" "(for /pare, /other)"

# 4c. unmanaged copy on PATH: install row says it will shadow it
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
TOOL${T}pare${T}hyperfine${T}aqua:sharkdp/hyperfine@1.19.0${T}MISSING${T}unmanaged-on-path
EOF
)
chk "unmanaged: install row" "$OUT" "install hyperfine"
chk "unmanaged: shadow note" "$OUT" "shadows an unmanaged copy already on PATH"

# 5. installed tools emit nothing (no mise path, on PATH)
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
TOOL${T}pare${T}repomix${T}npm:repomix@1.2.3${T}INSTALLED${T}1.2.3
EOF
)
chk "no rows: synced" "$OUT" "✓ Membrane synced."
chk_not "no rows: no tool row" "$OUT" "tool"

# 6a. OFF-PATH, all tools INSTALLED (found is a bare version): path row emitted
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}OFF-PATH${T}-
TOOL${T}pare${T}repomix${T}npm:repomix@1.2.3${T}INSTALLED${T}1.2.3
TOOL${T}pare${T}hyperfine${T}aqua:sharkdp/hyperfine@1.19.0${T}INSTALLED${T}1.19.0
EOF
)
chk "off-path+installed: path row" "$OUT" "add mise shims to shell profile"
chk_not "off-path+installed: no install" "$OUT" "install repomix"

# 6b. OFF-PATH, no TOOL rows at all: no path row
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}MISSING${T}-
PATH${T}-${T}-${T}/s${T}OFF-PATH${T}-
EOF
)
chk "off-path alone: synced" "$OUT" "✓ Membrane synced."
chk_not "off-path alone: no path row" "$OUT" "shell profile"

# 6c. ON-PATH with a missing tool: install row, no path row
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
TOOL${T}pare${T}repomix${T}npm:repomix@1.2.3${T}MISSING${T}-
EOF
)
chk "on-path: install row" "$OUT" "install repomix"
chk_not "on-path: no path row" "$OUT" "shell profile"

# 8. tool status skipped line and absent section: no rows, no crash
OUT=$(report <<EOF | plan
(tool status skipped: python3 not found)
EOF
)
chk "skipped line: synced" "$OUT" "✓ Membrane synced."
OUT=$(printf '## Skill Drift Report\n\n## Learning Status\n\n## Memory Status\n\n## Classification Checks\n' | plan)
chk "no section: synced" "$OUT" "✓ Membrane synced."

# 8b. report with only a Tool Status section (no Learning table): exit 0
printf '## Tool Status\n\n(tool status skipped: python3 not found)\n\n## Membrane Status -- Summary\n' | bash "$PLAN" --stdin >/dev/null 2>&1
rc=$?
if [[ $rc -eq 0 ]]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: tool-status-only report exit code ($rc, want 0)"; fi

# 10. ERROR rows become CONFLICTS naming the skill
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
ERROR${T}gamma${T}-${T}-${T}MALFORMED${T}entry 'npm:x=x': missing @<version>
ERROR${T}one,two${T}-${T}-${T}CONFLICT${T}conflicting pins: /one declares npm:px@1.0.0=px; /two declares npm:px@2.0.0=px
EOF
)
chk "error: conflicts heading" "$OUT" "⚠ CONFLICTS (both changed) — 2 items"
chk "error: malformed row names skill" "$OUT" "tool       gamma                  MALFORMED"
chk "error: malformed message" "$OUT" "tool declaration: entry 'npm:x=x': missing @<version>"
chk "error: conflict row names both skills" "$OUT" "one,two"
chk_not "error: nothing incoming" "$OUT" "INCOMING"

# 11. row injection: only well-shaped rows are accepted; the rest are CONFLICTS
OUT=$(report <<EOF | plan
MISE${T}-${T}mise${T}-${T}INSTALLED${T}2024.1.1
PATH${T}-${T}-${T}/s${T}ON-PATH${T}-
TOOL${T}pare${T}evil${T}npm:evil@1.0.0; rm -rf ~${T}MISSING${T}-
TOOL${T}pare${T}evil2${T}npm:evil2@latest${T}MISSING${T}-
TOOL${T}pare${T}evil3${T}npm:evil3@1.0.0${T}MISSING${T}-${T}extra
TOOL${T}pare${T}evil4${T}npm:evil4@1.0.0${T}MAYBE${T}-
TOOL${T}p are${T}evil5${T}npm:evil5@1.0.0${T}MISSING${T}-
EVIL${T}-${T}-${T}-${T}MISSING${T}-
## Membrane Status
## Something
TOOL${T}pare${T}repomix${T}npm:repomix@1.2.3${T}MISSING${T}-
EOF
)
chk "inject: a heading does not hide later rows" "$OUT" "install repomix"
chk "inject: rejected rows are conflicts" "$OUT" "⚠ CONFLICTS (both changed) — 8 items"
chk "inject: rejection text" "$OUT" "tool status line rejected: TOOL pare evil npm:evil@1.0.0; rm -rf ~ MISSING -"
chk "inject: heading line rejected" "$OUT" "tool status line rejected: ## Something"
chk_not "inject: bad spec not installable" "$OUT" "install evil"
chk "inject: only one incoming" "$OUT" "↓ INCOMING (forge → you) — 1 items"

# 9. forge-status.sh Tool Status section (stubbed skill-tools.py, temp forge + membrane)
if command -v node >/dev/null 2>&1; then
  F="$TMPD/forge"
  M="$TMPD/membrane"
  mkdir -p "$F/core/scripts" "$F/core/skills/demo" "$F/learnings" "$F/memory" "$M/skills" "$M/learnings" "$M/memory"
  printf -- '---\nname: demo\n---\n' >"$F/core/skills/demo/SKILL.md"
  git -C "$F" init -q
  cat >"$F/core/scripts/skill-tools.py" <<'PY'
import sys
print("MISE\t-\tmise\t-\tMISSING\t-")
print("TOOL\tdemo\tfoo\tnpm:foo@1.0.0\tMISSING\t-")
print("ERROR\tdemo\t-\t-\tMALFORMED\tbad entry")
PY
  OUT=$(FORGE_PATH="$F" FORGE_MEMBRANE="$M" bash "$STATUS" --fetch 2>&1)
  chk "status: section heading" "$OUT" "## Tool Status"
  chk "status: stub rows printed" "$OUT" "npm:foo@1.0.0"
  chk "status: ERROR rows printed" "$OUT" "MALFORMED${T}bad entry"
  rm -f "$F/core/scripts/skill-tools.py"
  OUT=$(FORGE_PATH="$F" FORGE_MEMBRANE="$M" bash "$STATUS" --fetch 2>&1)
  chk "status: missing helper does not fail" "$OUT" "tool status skipped: skill-tools.py not found"
  chk "status: run completes" "$OUT" "## Membrane Status -- Summary"
else
  echo "SKIP: node not found, forge-status.sh tests skipped"
fi

echo "forge-plan-tools: $pass passed, $fail failed"
[[ $fail -eq 0 ]]
