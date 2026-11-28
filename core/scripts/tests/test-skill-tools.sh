#!/usr/bin/env bash
#
# Tests for skill-tools.py. Temp HOME, a fake mise, fake gpg/minisign/gh, fake
# release files served over file://. Never installs anything real and never
# uses the network. One optional test uses the real gpg binary with a throwaway
# keyring (skipped when gpg is absent).
# Run:  bash core/scripts/tests/test-skill-tools.sh      (non-zero on failure)

HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."
ST="$HERE/skill-tools.py"
TMPD="$(mktemp -d)"
cleanup() {
  chmod -R u+w "$TMPD" 2>/dev/null
  [ -d "$TMPD/realgnupg" ] && GNUPGHOME="$TMPD/realgnupg" gpgconf --kill all >/dev/null 2>&1
  rm -rf "$TMPD"
}
trap cleanup EXIT
export PYTHONDONTWRITEBYTECODE=1
PY="$(command -v python3)"
mkdir -p "$TMPD/home" "$TMPD/fakebin" "$TMPD/misebin" "$TMPD/skills" "$TMPD/empty"
export HOME="$TMPD/home"
export PATH="$TMPD/fakebin:/usr/bin:/bin"
unset MISE_DATA_DIR SKILL_TOOLS_MISE SKILL_TOOLS_MISE_BASE_URL SKILL_TOOLS_MISE_PLATFORM

FAILS=0
PASSES=0
check() { if [ "$2" = 0 ]; then echo "PASS  $1"; PASSES=$((PASSES + 1)); else echo "FAIL  $1  (${3:-})"; FAILS=$((FAILS + 1)); fi; }
eq() { [ "$2" = "$3" ] && check "$1" 0 || check "$1" 1 "got=$2 want=$3"; }
has() { case "$2" in *"$3"*) check "$1" 0 ;; *) check "$1" 1 "missing [$3] in [$2]" ;; esac; }
hasnt() { case "$2" in *"$3"*) check "$1" 1 "unexpected [$3]" ;; *) check "$1" 0 ;; esac; }

st() { "$PY" -B -I "$ST" "$@"; }
bst() { local p="$1"; shift; PATH="$p" "$PY" -B -I "$ST" "$@"; }  # bootstrap with a chosen PATH
TAB="$(printf '\t')"
row() { printf '%s\n' "$1" | grep -F "$2" | head -1; }

# --- fake mise: global ls answer depends on cwd ($HOME vs a project) --------
cat > "$TMPD/misebin/mise" <<'SH'
#!/bin/bash
PATH=/usr/bin:/bin
SHIMS="${MISE_DATA_DIR:-$HOME/.local/share/mise}/shims"
case "$1" in
  --version) echo "2026.11.14 linux-x64 (2026-11-24)" ;;
  ls) [ "$2 $3" = "--global --json" ] || exit 9
      if [ "$PWD" = "$HOME" ]; then cat "$FAKE_MISE_LS"; else cat "$FAKE_MISE_LS_PROJECT"; fi ;;
  use) echo "use $2 $3 cwd=$PWD" >> "$FAKE_MISE_LOG"; echo "installing $3"
       [ "$3" = "${FAKE_MISE_FAIL:-}" ] && exit 7
       own="${3%@*}"; own="${own##*[:/]}"
       mkdir -p "$SHIMS"; for s in "$own" ${FAKE_MISE_SHIMS:-}; do : > "$SHIMS/$s"; chmod +x "$SHIMS/$s"; done; exit 0 ;;
  unuse) echo "unuse $2 $3 cwd=$PWD" >> "$FAKE_MISE_LOG"; exit 0 ;;
  *) exit 9 ;;
esac
SH
chmod +x "$TMPD/misebin/mise"
export FAKE_MISE_LOG="$TMPD/mise.log" FAKE_MISE_LS="$TMPD/ls.json" FAKE_MISE_LS_PROJECT="$TMPD/ls-project.json"
: > "$FAKE_MISE_LOG"
cat > "$FAKE_MISE_LS" <<'JSON'
{
  "npm:tool-a": [{"version": "1.2.3", "installed": true, "active": true}],
  "aqua:org/tool-b": [{"version": "1.9.0", "requested_version": "1.9.0", "installed": true, "active": true}],
  "npm:tool-f": [{"version": "5.0.0", "installed": true, "active": false},
                 {"version": "6.0.0", "installed": true, "active": true}],
  "github:org/tool-g": [{"version": "1.0.0", "installed": false, "active": true}]
}
JSON
# what a project mise.toml would claim: everything installed at the pins
cat > "$FAKE_MISE_LS_PROJECT" <<'JSON'
{
  "aqua:org/tool-b": [{"version": "2.0.0", "installed": true, "active": true}],
  "npm:@scope/tool-c": [{"version": "3.1.0", "installed": true, "active": true}],
  "github:org/tool-g": [{"version": "1.0.0", "installed": true, "active": true}]
}
JSON

# a binary on PATH that writes a marker if anything ever executes it
printf '#!/bin/sh\necho ran > "%s/tool-e.ran"\necho "tool-e 5.0.0"\n' "$TMPD" > "$TMPD/fakebin/tool-e"
chmod +x "$TMPD/fakebin/tool-e"

skill() { mkdir -p "$TMPD/skills/$1"; cat > "$TMPD/skills/$1/SKILL.md"; }
skill alpha <<'MD'
---
name: alpha
description: >
  Multi-line description with forge-tools: "npm:decoy@9.9.9=decoy" inside.
metadata:
  owner: someone
  forge-tools: "npm:tool-a@1.2.3=tool-a aqua:org/tool-b@2.0.0=tool-b"
---
# alpha
MD
skill beta <<'MD'
---
name: beta
metadata:
  forge-tools: npm:@scope/tool-c@3.1.0=tool-c   # a comment
---
MD
skill gamma <<'MD'
---
name: gamma
metadata:
  forge-tools: "npm:tool-d=tool-d"
---
MD
skill delta <<'MD'
---
name: delta
description: no tools here
---
MD
skill epsilon <<'MD'
---
name: epsilon
metadata:
  other: 1
---
forge-tools: "npm:not-frontmatter@1.0.0=nf"
MD
skill zeta <<'MD'
---
name: zeta
metadata:
  forge-tools: 'npm:tool-e@5.0.0=tool-e npm:tool-f@6.0.0=tool-f github:org/tool-g@1.0.0=tool-g'
---
MD
# a skill dir whose name carries a tab and a newline (row injection attempt)
BADNAME="$TMPD/skills/x"$'\t'"TOOL"$'\n'"## y"
mkdir -p "$BADNAME"
printf -- '---\nmetadata:\n  forge-tools: "npm:inj@1.0.0=inj"\n---\n' > "$BADNAME/SKILL.md"
mkdir -p "$TMPD/skills2/eta" "$TMPD/skills/not-a-skill"
cat > "$TMPD/skills2/eta/SKILL.md" <<'MD'
---
metadata:
  forge-tools: "aqua:org/tool-h@0.1.0=tool-h"
---
MD
cat > "$TMPD/skills/theta.md" <<'MD'
not a skill dir
MD

export SKILL_TOOLS_MISE="$TMPD/misebin/mise"

# --- status -----------------------------------------------------------------
OUT="$(st status --skills-dir "$TMPD/skills" --skills-dir "$TMPD/skills2" 2>"$TMPD/err")"; rc=$?
ERR="$(cat "$TMPD/err")"
eq "status exits 0 with tools missing" "$rc" 0
eq "MISE row installed with version" "$(row "$OUT" "MISE$TAB")" "MISE$TAB-${TAB}mise$TAB-${TAB}INSTALLED${TAB}2026.11.14"
eq "PATH row off-path" "$(row "$OUT" "PATH$TAB")" "PATH$TAB-$TAB-$TAB$HOME/.local/share/mise/shims${TAB}OFF-PATH$TAB-"
eq "global ls: tool-a installed" "$(row "$OUT" "${TAB}tool-a$TAB")" "TOOL${TAB}alpha${TAB}tool-a${TAB}npm:tool-a@1.2.3${TAB}INSTALLED${TAB}1.2.3"
eq "global ls: tool-b wrong version" "$(row "$OUT" "${TAB}tool-b$TAB")" "TOOL${TAB}alpha${TAB}tool-b${TAB}aqua:org/tool-b@2.0.0${TAB}WRONG-VERSION${TAB}1.9.0"
eq "unquoted + scoped + comment: tool-c missing" "$(row "$OUT" "${TAB}tool-c$TAB")" "TOOL${TAB}beta${TAB}tool-c${TAB}npm:@scope/tool-c@3.1.0${TAB}MISSING$TAB-"
eq "unmanaged binary on PATH: missing, unmanaged-on-path" "$(row "$OUT" "${TAB}tool-e$TAB")" "TOOL${TAB}zeta${TAB}tool-e${TAB}npm:tool-e@5.0.0${TAB}MISSING${TAB}unmanaged-on-path"
eq "declared binary never executed" "$([ -e "$TMPD/tool-e.ran" ] && echo ran || echo no)" no
eq "global ls with another version too: tool-f installed" "$(row "$OUT" "${TAB}tool-f$TAB")" "TOOL${TAB}zeta${TAB}tool-f${TAB}npm:tool-f@6.0.0${TAB}INSTALLED${TAB}6.0.0"
eq "requested but not installed: missing" "$(row "$OUT" "${TAB}tool-g$TAB")" "TOOL${TAB}zeta${TAB}tool-g${TAB}github:org/tool-g@1.0.0${TAB}MISSING$TAB-"
eq "second skills dir read" "$(row "$OUT" "${TAB}tool-h$TAB")" "TOOL${TAB}eta${TAB}tool-h${TAB}aqua:org/tool-h@0.1.0${TAB}MISSING$TAB-"
eq "malformed entry is an ERROR row on stdout" "$(row "$OUT" "ERROR${TAB}gamma$TAB" | cut -f1-5)" "ERROR${TAB}gamma$TAB-$TAB-${TAB}MALFORMED"
has "ERROR row says what is wrong" "$(row "$OUT" "ERROR${TAB}gamma$TAB")" "missing @<version>"
has "bad skill dir name is an ERROR row with skill -" "$OUT" "ERROR$TAB-$TAB-$TAB-${TAB}MALFORMED${TAB}skill directory name rejected"
hasnt "bad skill dir's tool not listed" "$OUT" "inj"
eq "row count (MISE, PATH, 2 ERROR, 7 tools)" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" 11
BAD="$(printf '%s\n' "$OUT" | awk -F '\t' 'NF != 6' | wc -l | tr -d ' ')"
eq "every row has 6 columns" "$BAD" 0
eq "no row starts with ##" "$(printf '%s\n' "$OUT" | grep -c '^##')" 0
has "malformed entry also on stderr naming the skill" "$ERR" "gamma:"
hasnt "decoy in a description is not parsed" "$OUT" decoy
hasnt "forge-tools outside frontmatter is ignored" "$OUT" not-frontmatter
hasnt "skills without the key are skipped" "$OUT" "${TAB}delta$TAB"

# cwd independence: a project dir whose mise config says otherwise
mkdir -p "$TMPD/proj"; : > "$TMPD/proj/mise.toml"
OUT2="$(cd "$TMPD/proj" && st status --skills-dir "$TMPD/skills" --skills-dir "$TMPD/skills2" 2>/dev/null)"
eq "status from a project dir matches status from elsewhere" "$OUT2" "$OUT"

# a copy under mise's own dirs is not "unmanaged"
mkdir -p "$HOME/.local/share/mise/shims"; : > "$HOME/.local/share/mise/shims/tool-c"; chmod +x "$HOME/.local/share/mise/shims/tool-c"
OUT="$(PATH="$HOME/.local/share/mise/shims:$PATH" st status --skills-dir "$TMPD/skills" 2>/dev/null)"
eq "shim on PATH is not unmanaged-on-path" "$(row "$OUT" "${TAB}tool-c$TAB" | cut -f6)" "-"
rm -rf "$HOME/.local/share"

export MISE_DATA_DIR="$TMPD/misedata"
OUT="$(PATH="$TMPD/misedata/shims:$PATH" st status --skills-dir "$TMPD/skills2" 2>/dev/null)"
eq "PATH row on-path with MISE_DATA_DIR" "$(row "$OUT" "PATH$TAB")" "PATH$TAB-$TAB-$TAB$TMPD/misedata/shims${TAB}ON-PATH$TAB-"
unset MISE_DATA_DIR
OUT="$(SKILL_TOOLS_MISE="$TMPD/nope/mise" st status --skills-dir "$TMPD/skills2" 2>/dev/null)"; rc=$?
eq "status without mise exits 0" "$rc" 0
eq "MISE row missing" "$(row "$OUT" "MISE$TAB")" "MISE$TAB-${TAB}mise$TAB-${TAB}MISSING$TAB-"
eq "tool missing without mise" "$(row "$OUT" "${TAB}tool-h$TAB")" "TOOL${TAB}eta${TAB}tool-h${TAB}aqua:org/tool-h@0.1.0${TAB}MISSING$TAB-"

# conflicting pins: same package at two versions, and one binary from two packages
mkdir -p "$TMPD/cskills/one" "$TMPD/cskills/two" "$TMPD/cskills/three" "$TMPD/cskills/four"
printf -- '---\nmetadata:\n  forge-tools: "npm:px@1.0.0=px npm:ok@1.0.0=ok"\n---\n' > "$TMPD/cskills/one/SKILL.md"
printf -- '---\nmetadata:\n  forge-tools: "npm:px@2.0.0=px npm:ok@1.0.0=ok"\n---\n' > "$TMPD/cskills/two/SKILL.md"
printf -- '---\nmetadata:\n  forge-tools: "npm:qa@1.0.0=qq"\n---\n' > "$TMPD/cskills/three/SKILL.md"
printf -- '---\nmetadata:\n  forge-tools: "aqua:org/qb@1.0.0=qq"\n---\n' > "$TMPD/cskills/four/SKILL.md"
OUT="$(st status --skills-dir "$TMPD/cskills" 2>/dev/null)"
has "version conflict: CONFLICT row naming both skills" "$OUT" "ERROR${TAB}one,two$TAB-$TAB-${TAB}CONFLICT$TAB"
has "version conflict: message names both specs" "$(row "$OUT" "ERROR${TAB}one,two")" "/two declares npm:px@2.0.0=px"
has "binary conflict: CONFLICT row naming both skills" "$OUT" "ERROR${TAB}four,three$TAB-$TAB-${TAB}CONFLICT$TAB"
hasnt "conflicting px not offered" "$OUT" "TOOL${TAB}one${TAB}px"
hasnt "conflicting qq not offered" "$OUT" "${TAB}qq${TAB}"
has "agreeing shared pin still listed" "$OUT" "TOOL${TAB}one${TAB}ok${TAB}npm:ok@1.0.0"
st install --skills-dir "$TMPD/cskills" npm:px@1.0.0 >/dev/null 2>&1; eq "install of a conflicting pin refused (exit 3)" "$?" 3

# more malformed shapes, each its own skills dir
bad() { # name forge-tools-line expected-message
  local d="$TMPD/bad-$1"; mkdir -p "$d/s-$1"
  printf -- '---\nmetadata:\n  forge-tools: %s\n---\n' "$2" > "$d/s-$1/SKILL.md"
  local e o; e="$(st status --skills-dir "$d" 2>&1 >/dev/null)"; local rc=$?
  o="$(st status --skills-dir "$d" 2>/dev/null)"
  eq "malformed $1: exit 0" "$rc" 0
  has "malformed $1: names skill and problem" "$e" "s-$1: "
  has "malformed $1: message" "$e" "$3"
  has "malformed $1: ERROR row on stdout" "$o" "ERROR${TAB}s-$1$TAB-$TAB-${TAB}MALFORMED$TAB"
}
bad range '"npm:x@^1.2=x"' "exact pin"
bad latest '"npm:x@latest=x"' "exact pin"
bad major '"npm:x@1=x"' "exact pin"
bad minor '"npm:x@1.2=x"' "exact pin"
bad vprefix '"npm:x@v1.2.3=x"' "exact pin"
bad nobin '"npm:x@1.0.0"' "expected <spec>@<version>=<binary>"
bad backend '"brew:x@1.0.0=x"' "spec must start with"
bad unterminated '"npm:x@1.0.0=x' "unterminated quote"
bad block '>' "one-line string"
bad empty '""' "empty"
bad binname '"npm:x@1.0.0=../x"' "bad binary name"
mkdir -p "$TMPD/good-pre/s"
printf -- '---\nmetadata:\n  forge-tools: "npm:x@1.2.3-rc.1+b5=x"\n---\n' > "$TMPD/good-pre/s/SKILL.md"
has "prerelease+build pin accepted" "$(st status --skills-dir "$TMPD/good-pre" 2>/dev/null)" "npm:x@1.2.3-rc.1+b5"

# --- install ----------------------------------------------------------------
: > "$FAKE_MISE_LOG"
OUT="$(st install --skills-dir "$TMPD/skills" npm:evil@6.6.6 2>&1)"; rc=$?
eq "install undeclared refused (exit 3)" "$rc" 3
has "refusal names the spec" "$OUT" "npm:evil@6.6.6"
st install --skills-dir "$TMPD/skills" npm:tool-a@1.2.3 npm:tool-a@1.2.4 >/dev/null 2>&1; rc=$?
eq "install wrong pin refused (exit 3)" "$rc" 3
eq "refusal ran nothing" "$(wc -c < "$FAKE_MISE_LOG" | tr -d ' ')" 0
st install --skills-dir "$TMPD/skills" npm:tool-d 2>/dev/null >/dev/null; rc=$?
eq "malformed declaration does not allow-list" "$rc" 3
OUT="$(cd "$TMPD/proj" && st install --skills-dir "$TMPD/skills" --skills-dir "$TMPD/skills2" npm:tool-a@1.2.3 aqua:org/tool-h@0.1.0 2>&1)"; rc=$?
eq "install declared exits 0" "$rc" 0
eq "install called mise use -g for each, cwd HOME" "$(cat "$FAKE_MISE_LOG")" "$(printf 'use -g npm:tool-a@1.2.3 cwd=%s\nuse -g aqua:org/tool-h@0.1.0 cwd=%s' "$HOME" "$HOME")"
has "install streams mise output" "$OUT" "installing aqua:org/tool-h@0.1.0"
hasnt "declared shims raise no warning" "$OUT" "added shims"
rm -rf "$HOME/.local/share"
: > "$FAKE_MISE_LOG"
OUT="$(FAKE_MISE_SHIMS="extra1" st install --skills-dir "$TMPD/skills" npm:tool-a@1.2.3 2>&1)"; rc=$?
eq "extra harmless shim: exit 0" "$rc" 0
has "extra shim warned" "$OUT" "added shims beyond its declared binary: extra1"
rm -rf "$HOME/.local/share"
: > "$FAKE_MISE_LOG"
OUT="$(FAKE_MISE_SHIMS="tool-e" st install --skills-dir "$TMPD/skills" npm:tool-a@1.2.3 aqua:org/tool-b@2.0.0 2>&1)"; rc=$?
eq "shadowing shim fails (exit 5)" "$rc" 5
has "shadowing shim error names the shadowed path" "$OUT" "shadows $TMPD/fakebin/tool-e"
has "shadowing shim rolled back with unuse -g" "$(cat "$FAKE_MISE_LOG")" "unuse -g npm:tool-a@1.2.3 cwd=$HOME"
hasnt "shadowing stops before the next spec" "$(cat "$FAKE_MISE_LOG")" "tool-b"
rm -rf "$HOME/.local/share"
: > "$FAKE_MISE_LOG"
FAKE_MISE_FAIL="npm:tool-a@1.2.3" st install --skills-dir "$TMPD/skills" npm:tool-a@1.2.3 aqua:org/tool-b@2.0.0 >/dev/null 2>&1; rc=$?
eq "install failure propagates mise exit" "$rc" 7
eq "install stops at first failure" "$(cat "$FAKE_MISE_LOG")" "use -g npm:tool-a@1.2.3 cwd=$HOME"
OUT="$(SKILL_TOOLS_MISE="$TMPD/nope/mise" st install --skills-dir "$TMPD/skills" npm:tool-a@1.2.3 2>&1)"; rc=$?
eq "install without mise exits 4" "$rc" 4
has "exit 4 points to bootstrap-mise" "$OUT" "bootstrap-mise"
st install --skills-dir "$TMPD/skills" >/dev/null 2>&1; eq "install without specs exits 2" "$?" 2
st status --bogus >/dev/null 2>&1; eq "status bad flag exits 2" "$?" 2
st nope >/dev/null 2>&1; eq "unknown subcommand exits 2" "$?" 2
st >/dev/null 2>&1; eq "no subcommand exits 2" "$?" 2
rm -rf "$HOME/.local"

# --- bootstrap-mise ----------------------------------------------------------
unset SKILL_TOOLS_MISE
V=2026.11.14
REL="$TMPD/rel/v$V"
mkdir -p "$REL" "$TMPD/tarsrc/mise/bin" "$TMPD/gpgbin" "$TMPD/msbin" "$TMPD/ghbin"
printf '#!/bin/sh\necho "%s linux-x64 (fake)"\n' "$V" > "$TMPD/tarsrc/mise/bin/mise"
chmod +x "$TMPD/tarsrc/mise/bin/mise"
ASSET="mise-v$V-linux-x64.tar.gz"
tar -czf "$REL/$ASSET" -C "$TMPD/tarsrc" mise
SUM="$(sha256sum "$REL/$ASSET" | cut -d ' ' -f1)"
OTHER="$(printf other | sha256sum | cut -d ' ' -f1)"
export SKILL_TOOLS_MISE_BASE_URL="file://$TMPD/rel" SKILL_TOOLS_MISE_PLATFORM=linux-x64
# fake verifiers live in their own dirs; each test picks its PATH, which never
# includes /usr/bin, so no real gpg/gh/minisign is reached
cat > "$TMPD/gpgbin/gpg" <<'SH'
#!/bin/bash
PATH=/usr/bin:/bin
echo "$GNUPGHOME" >> "$FAKE_GPG_LOG"
out=""; mode=""; key=""
while [ $# -gt 0 ]; do
  case "$1" in --output) out="$2"; shift ;; --import) mode=import; key="$2"; shift ;; --list-keys) mode=list ;; --decrypt) mode=decrypt ;; esac
  shift
done
if [ "$mode" = import ]; then cp "$key" "$FAKE_GPG_IMPORTED"; exit 0; fi
if [ "$mode" = list ]; then
  [ "${FAKE_GPG_IMPORT:-ok}" = ok ] && echo "fpr:::::::::24853EC9F655CE80B48E6C3A8B81C9D17413A06D:"
  exit 0
fi
case "${FAKE_GPG_MODE:-good}" in
  good) cp "$FAKE_GPG_PAYLOAD" "$out"; echo "[GNUPG:] GOODSIG 8B81C9D17413A06D x"
        echo "[GNUPG:] VALIDSIG 24853EC9F655CE80B48E6C3A8B81C9D17413A06D 2026-11-24 1 0 4 0 1 10 01 24853EC9F655CE80B48E6C3A8B81C9D17413A06D"; exit 0 ;;
  wrong) cp "$FAKE_GPG_PAYLOAD" "$out"; echo "[GNUPG:] GOODSIG 1111111111111111 x"
        echo "[GNUPG:] VALIDSIG 1111111111111111111111111111111111111111 2026-11-24 1 0 4 0 1 10 01 1111111111111111111111111111111111111111"; exit 0 ;;
  bad) echo "[GNUPG:] BADSIG 8B81C9D17413A06D x"; exit 1 ;;
  nokey) echo "[GNUPG:] ERRSIG 1111111111111111 1 10 01 1 9"; echo "[GNUPG:] NO_PUBKEY 1111111111111111"; exit 2 ;;
esac
SH
printf '#!/bin/sh\nexit 0\n' > "$TMPD/gpgbin/gpgconf"
cat > "$TMPD/msbin/minisign" <<'SH'
#!/bin/bash
echo "$@" > "$FAKE_MS_ARGS"
exit "${FAKE_MS_RC:-0}"
SH
cat > "$TMPD/ghbin/gh" <<'SH'
#!/bin/bash
case "$1 $2" in
  "attestation --help") exit "${FAKE_GH_ATT_HELP:-1}" ;;
  "auth status") exit "${FAKE_GH_AUTH:-1}" ;;
  "attestation verify") echo "$@" > "$FAKE_GH_LOG"; exit "${FAKE_GH_VERIFY:-1}" ;;
esac
exit 9
SH
chmod +x "$TMPD/gpgbin/gpg" "$TMPD/gpgbin/gpgconf" "$TMPD/msbin/minisign" "$TMPD/ghbin/gh"
export FAKE_GPG_LOG="$TMPD/gpg.log" FAKE_GH_LOG="$TMPD/gh.log" FAKE_GPG_PAYLOAD="$TMPD/payload.txt" \
  FAKE_GPG_IMPORTED="$TMPD/imported.asc" FAKE_MS_ARGS="$TMPD/minisign.args"
NOV="$TMPD/empty"           # no verifier at all
G="$TMPD/gpgbin"            # gpg only
M="$TMPD/msbin"             # minisign only
TARGET="$HOME/.local/bin/mise"
exists() { [ -e "$TARGET" ] && echo yes || echo no; }
good_sums() { printf '%s  ./%s\n%s  ./%s\n' "$OTHER" "mise-v$V-linux-x64-musl.tar.gz" "$SUM" "$ASSET" > "$1"; }

# argument and transport guards
bst "$G" bootstrap-mise --version 1.2 >/dev/null 2>&1; eq "bad --version exits 2" "$?" 2
OUT="$(bst "$G" bootstrap-mise --version 2025.1.0 2>&1)"; rc=$?
eq "downgrade below the pin refused (exit 2)" "$rc" 2
has "downgrade says so" "$OUT" "refusing a downgrade"
OUT="$(SKILL_TOOLS_MISE_BASE_URL="http://example.invalid/r" bst "$G" bootstrap-mise 2>&1)"; rc=$?
eq "plain http base URL refused (exit 2)" "$rc" 2
has "transport refusal says so" "$OUT" "https:// or file://"
bst "$G" bootstrap-mise --bogus >/dev/null 2>&1; eq "unknown bootstrap flag exits 2" "$?" 2

# no verifier installed
good_sums "$REL/SHASUMS256.txt"
OUT="$(bst "$NOV" bootstrap-mise 2>&1)"; rc=$?
eq "no verifier: fails (exit 1)" "$rc" 1
has "no verifier: names what to install" "$OUT" "install gnupg (gpg) or minisign"
eq "no verifier: installs nothing" "$(exists)" no

# --allow-unsigned: checksum-only, loudly; checksum still enforced
printf '%s  ./%s\n' "$OTHER" "$ASSET" > "$REL/SHASUMS256.txt"
OUT="$(bst "$NOV" bootstrap-mise --allow-unsigned 2>&1)"; rc=$?
eq "unsigned: checksum mismatch fails (exit 1)" "$rc" 1
has "mismatch says so" "$OUT" "MISMATCH"
eq "mismatch installs nothing" "$(exists)" no
printf '%s  ./%s\n' "$SUM" "mise-v$V-linux-x64-musl.tar.gz" > "$REL/SHASUMS256.txt"
OUT="$(bst "$NOV" bootstrap-mise --allow-unsigned 2>&1)"; rc=$?
eq "missing entry fails (exit 1, no substring match)" "$rc" 1
has "missing entry says so" "$OUT" "no SHA-256 entry"
rm "$REL/SHASUMS256.txt"
bst "$NOV" bootstrap-mise --allow-unsigned >/dev/null 2>&1; rc=$?
eq "missing checksum file fails (exit 1)" "$rc" 1
eq "missing checksum file installs nothing" "$(exists)" no
good_sums "$REL/SHASUMS256.txt"
OUT="$(bst "$NOV" bootstrap-mise --version "$V" --allow-unsigned 2>&1)"; rc=$?
eq "unsigned allowed: exits 0 (flags in any order)" "$rc" 0
has "unsigned allowed: says CHECKSUM-ONLY loudly" "$OUT" "NO SIGNATURE VERIFIED; this install is CHECKSUM-ONLY"
has "unsigned allowed: sha256 names the unsigned file" "$OUT" "check sha256: $ASSET matches the UNSIGNED SHASUMS256.txt"
eq "installed to ~/.local/bin/mise" "$(exists)" yes
eq "installed binary executable" "$([ -x "$TARGET" ] && echo yes || echo no)" yes
eq "installed binary runs" "$("$TARGET" --version)" "$V linux-x64 (fake)"
eq "no temp files left in ~/.local/bin" "$(ls -A "$HOME/.local/bin")" mise
eq "nothing written outside ~/.local" "$(ls -A "$HOME")" .local
OUT="$(bst "$NOV" bootstrap-mise 2>&1)"; rc=$?
eq "bootstrap when installed exits 0" "$rc" 0
has "bootstrap when installed says so" "$OUT" "already installed"
OUT="$(st status --skills-dir "$TMPD/skills2" 2>/dev/null)"
eq "status finds ~/.local/bin/mise" "$(row "$OUT" "MISE$TAB")" "MISE$TAB-${TAB}mise$TAB-${TAB}INSTALLED$TAB$V"
rm -f "$TARGET"
OUT="$(bst "$G" bootstrap-mise --allow-unsigned 2>&1)"; rc=$?
eq "--allow-unsigned does not skip a present verifier" "$rc" 1
has "present gpg with no .asc fails" "$OUT" "SHASUMS256.asc not published"
eq "missing .asc installs nothing" "$(exists)" no

# gpg: checksum comes from the signed payload, not the unsigned SHASUMS256.txt
printf 'signed\n' > "$REL/SHASUMS256.asc"
printf '%s  ./%s\n' "$SUM" "$ASSET" > "$FAKE_GPG_PAYLOAD"
printf '%s  ./%s\n' "$OTHER" "$ASSET" > "$REL/SHASUMS256.txt"
: > "$FAKE_GPG_LOG"
OUT="$(FAKE_GPG_MODE=good bst "$G" bootstrap-mise 2>&1)"; rc=$?
eq "gpg good sig: payload sum used, install ok" "$rc" 0
has "gpg good sig reported" "$OUT" "check gpg: verified SHASUMS256.asc (fingerprint 24853EC9F655CE80B48E6C3A8B81C9D17413A06D)"
has "sha256 says it used the signed sums" "$OUT" "matches the gpg-signed SHASUMS256.asc"
has "minisign absence reported" "$OUT" "check minisign: not installed"
has "embedded key imported (no keyserver)" "$(cat "$FAKE_GPG_IMPORTED")" "Comment: 2485 3EC9 F655 CE80 B48E  6C3A 8B81 C9D1 7413 A06D"
eq "gpg good sig installed" "$(exists)" yes
GH="$(head -1 "$FAKE_GPG_LOG")"
case "$GH" in "$HOME"/*|"") check "gpg used a throwaway GNUPGHOME" 1 "$GH" ;; *) check "gpg used a throwaway GNUPGHOME" 0 ;; esac
eq "throwaway GNUPGHOME removed" "$([ -e "$GH" ] && echo yes || echo no)" no
rm -f "$TARGET"
printf '%s  ./%s\n' "$OTHER" "$ASSET" > "$FAKE_GPG_PAYLOAD"
printf '%s  ./%s\n' "$SUM" "$ASSET" > "$REL/SHASUMS256.txt"
FAKE_GPG_MODE=good bst "$G" bootstrap-mise >/dev/null 2>&1; rc=$?
eq "gpg payload wrong sum fails even if .txt matches" "$rc" 1
eq "gpg payload wrong sum installs nothing" "$(exists)" no
printf '%s  ./%s\n' "$SUM" "$ASSET" > "$FAKE_GPG_PAYLOAD"
for mode in bad wrong nokey; do
  OUT="$(FAKE_GPG_MODE=$mode bst "$G" bootstrap-mise 2>&1)"; rc=$?
  eq "gpg $mode fails closed" "$rc" 1
  eq "gpg $mode installs nothing" "$(exists)" no
  case $mode in
    bad) has "gpg BADSIG says so" "$OUT" "BAD signature" ;;
    wrong) has "gpg wrong fingerprint says so" "$OUT" "not signed by the pinned mise key" ;;
    nokey) has "gpg NO_PUBKEY (other key) says so" "$OUT" "signed by a key other than the pinned mise key" ;;
  esac
done
OUT="$(FAKE_GPG_IMPORT=fail bst "$G" bootstrap-mise 2>&1)"; rc=$?
eq "gpg key import failure fails closed" "$rc" 1
has "gpg key import failure says so" "$OUT" "did not import"

# minisign
rm -f "$REL/SHASUMS256.asc"
OUT="$(bst "$M" bootstrap-mise 2>&1)"; rc=$?
eq "minisign without .minisig fails" "$rc" 1
has "missing .minisig says so" "$OUT" "SHASUMS256.txt.minisig not published"
printf 'fake sig\n' > "$REL/SHASUMS256.txt.minisig"
OUT="$(FAKE_MS_RC=1 bst "$M" bootstrap-mise 2>&1)"; rc=$?
eq "bad minisign fails closed" "$rc" 1
has "bad minisign says so" "$OUT" "minisign: signature check FAILED"
eq "bad minisign installs nothing" "$(exists)" no
has "minisign given the pinned key" "$(cat "$FAKE_MS_ARGS")" "-P RWTC3g8W3z4RZK3V3qv7fa1QY4JEWyBtqIHW+85QlJpZc5yG+uNYNBSZ"
OUT="$(bst "$M" bootstrap-mise 2>&1)"; rc=$?
eq "good minisign installs" "$rc" 0
has "good minisign reported" "$OUT" "check minisign: verified"
has "gpg absence reported" "$OUT" "check gpg: not installed"
rm -f "$TARGET"

# both verifiers: both must pass and agree
printf 'signed\n' > "$REL/SHASUMS256.asc"
OUT="$(bst "$G:$M" bootstrap-mise 2>&1)"; rc=$?
eq "gpg + minisign both good installs" "$rc" 0
has "sha256 names both signed sources" "$OUT" "matches the gpg-signed SHASUMS256.asc and the minisign-verified SHASUMS256.txt"
rm -f "$TARGET"
printf '%s  ./%s\n' "$OTHER" "$ASSET" > "$FAKE_GPG_PAYLOAD"
OUT="$(bst "$G:$M" bootstrap-mise 2>&1)"; rc=$?
eq "signed sources disagreeing fails" "$rc" 1
has "disagreement says so" "$OUT" "disagree"
printf '%s  ./%s\n' "$SUM" "$ASSET" > "$FAKE_GPG_PAYLOAD"
OUT="$(FAKE_MS_RC=1 bst "$G:$M" bootstrap-mise 2>&1)"; rc=$?
eq "good gpg does not excuse a bad minisign" "$rc" 1

# gh attestation (with gpg good)
OUT="$(FAKE_GH_ATT_HELP=0 FAKE_GH_AUTH=0 FAKE_GH_VERIFY=1 bst "$G:$TMPD/ghbin" bootstrap-mise 2>&1)"; rc=$?
eq "attestation failure fails closed" "$rc" 1
has "attestation failure says so" "$OUT" "gh attestation: verification FAILED"
eq "attestation failure installs nothing" "$(exists)" no
has "attestation verified against the mise repo" "$(cat "$FAKE_GH_LOG")" "--repo jdx/mise"
OUT="$(FAKE_GH_ATT_HELP=0 FAKE_GH_AUTH=0 FAKE_GH_VERIFY=0 bst "$G:$TMPD/ghbin" bootstrap-mise 2>&1)"; rc=$?
eq "attestation pass installs" "$rc" 0
has "attestation pass reported" "$OUT" "check gh attestation: verified"
rm -f "$TARGET"
OUT="$(FAKE_GH_ATT_HELP=0 FAKE_GH_AUTH=1 bst "$G:$TMPD/ghbin" bootstrap-mise 2>&1)"
has "gh signed out: attestation skipped" "$OUT" "check gh attestation: skipped (gh not signed in)"
rm -f "$TARGET"
OUT="$(FAKE_GH_ATT_HELP=1 bst "$G:$TMPD/ghbin" bootstrap-mise 2>&1)"; rc=$?
eq "old gh without attestation: install ok" "$rc" 0
has "old gh reported as skipped" "$OUT" "no attestation command"
rm -f "$TARGET"

# tar without mise/bin/mise
mkdir -p "$TMPD/tarbad/other"; echo x > "$TMPD/tarbad/other/file"
tar -czf "$TMPD/bad.tar.gz" -C "$TMPD/tarbad" other
BADSUM="$(sha256sum "$TMPD/bad.tar.gz" | cut -d ' ' -f1)"
cp "$REL/$ASSET" "$TMPD/good.tar.gz"
cp "$TMPD/bad.tar.gz" "$REL/$ASSET"
printf '%s  %s\n' "$BADSUM" "$ASSET" > "$FAKE_GPG_PAYLOAD"
OUT="$(bst "$G" bootstrap-mise 2>&1)"; rc=$?
eq "archive without mise/bin/mise fails" "$rc" 1
has "says archive lacks the binary" "$OUT" "no mise/bin/mise"
eq "bad archive installs nothing" "$(exists)" no
cp "$TMPD/good.tar.gz" "$REL/$ASSET"

# real gpg: a signature by any other key must fail, and the embedded key must
# import with the pinned fingerprint (else the message would be "did not import")
REALGPG="$(command -v gpg 2>/dev/null)"
if [ -n "$REALGPG" ]; then
  mkdir -p "$TMPD/realbin" && mkdir -m 700 "$TMPD/realgnupg"
  ln -s "$REALGPG" "$TMPD/realbin/gpg"
  [ -n "$(command -v gpgconf)" ] && ln -s "$(command -v gpgconf)" "$TMPD/realbin/gpgconf"
  GNUPGHOME="$TMPD/realgnupg" gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'test signer <signer@example.invalid>' ed25519 sign never >/dev/null 2>&1
  printf '%s  ./%s\n' "$SUM" "$ASSET" > "$TMPD/realpayload"
  rm -f "$REL/SHASUMS256.asc"
  GNUPGHOME="$TMPD/realgnupg" gpg --batch --pinentry-mode loopback --passphrase '' --clearsign -o "$REL/SHASUMS256.asc" "$TMPD/realpayload" >/dev/null 2>&1
  if [ -s "$REL/SHASUMS256.asc" ]; then
    OUT="$(bst "$TMPD/realbin" bootstrap-mise 2>&1)"; rc=$?
    eq "real gpg: other-key signature fails closed" "$rc" 1
    has "real gpg: embedded key imported, other key named" "$OUT" "signed by a key other than the pinned mise key"
    eq "real gpg: installs nothing" "$(exists)" no
  else
    echo "SKIP  real gpg signing failed in this environment"
  fi
else
  echo "SKIP  real gpg not installed"
fi
unset SKILL_TOOLS_MISE_BASE_URL SKILL_TOOLS_MISE_PLATFORM

# --- path-setup -------------------------------------------------------------
export HOME="$TMPD/home2"; mkdir -p "$HOME"
printf 'alias ll="ls -l"\nexport FOO=1\n' > "$HOME/.bashrc"
OUT="$(st path-setup)"; rc=$?
eq "path-setup exits 0" "$rc" 0
has "path-setup reports .profile created" "$OUT" "created ~/.profile"
has "path-setup reports .bashrc block added" "$OUT" "added block to ~/.bashrc"
eq ".profile has one block" "$(grep -c '^# >>> forge skill-tools >>>$' "$HOME/.profile")" 1
eq ".bashrc has one block" "$(grep -c '^# >>> forge skill-tools >>>$' "$HOME/.bashrc")" 1
eq ".bashrc other lines kept first" "$(head -2 "$HOME/.bashrc")" "$(printf 'alias ll="ls -l"\nexport FOO=1')"
has "paths written as single-quoted literals" "$(cat "$HOME/.profile")" "PATH='$HOME/.local/bin':\"\$PATH\""
cp "$HOME/.bashrc" "$TMPD/bashrc.1"; cp "$HOME/.profile" "$TMPD/profile.1"
OUT="$(st path-setup)"
has "second run reports unchanged" "$OUT" "unchanged"
cmp -s "$HOME/.bashrc" "$TMPD/bashrc.1"; eq "second run leaves .bashrc identical" "$?" 0
cmp -s "$HOME/.profile" "$TMPD/profile.1"; eq "second run leaves .profile identical" "$?" 0
P="$(env -i HOME="$HOME" PATH=/usr/bin:/bin bash -c '. "$HOME/.profile"; printf %s "$PATH"')"
has "sourced .profile puts ~/.local/bin on PATH" "$P" "$HOME/.local/bin"
has "sourced .profile puts shims on PATH" "$P" "$HOME/.local/share/mise/shims"
P2="$(env -i HOME="$HOME" PATH=/usr/bin:/bin bash -c '. "$HOME/.profile"; . "$HOME/.profile"; printf %s "$PATH"')"
eq "sourcing twice does not duplicate PATH entries" "$P2" "$P"
P3="$(env -i HOME="$HOME" PATH=/usr/bin:/bin sh -c '. "$HOME/.profile"; printf %s "$PATH"')"
eq "sh sources the block the same way" "$P3" "$P"
MANAGED='# Managed by forge skill-tools path-setup; this block is rewritten in place.'
# stale managed blocks, one in the middle with lines after it: replaced in place
printf 'before\n# >>> forge skill-tools >>>\n%s\nPATH=/old\n# <<< forge skill-tools <<<\nafter\n# >>> forge skill-tools >>>\n%s\nPATH=/old2\n# <<< forge skill-tools <<<\n' "$MANAGED" "$MANAGED" > "$HOME/.bashrc"
OUT="$(st path-setup)"
has "stale block reported updated" "$OUT" "updated block in ~/.bashrc"
eq "stale blocks collapse to one" "$(grep -c '^# >>> forge skill-tools >>>$' "$HOME/.bashrc")" 1
hasnt "old block content gone" "$(cat "$HOME/.bashrc")" "/old"
eq "line before block kept" "$(head -1 "$HOME/.bashrc")" before
eq "line after block kept" "$(tail -1 "$HOME/.bashrc")" after
printf 'x\n# >>> forge skill-tools >>>\nmy own lines\n# <<< forge skill-tools <<<\n' > "$HOME/.bashrc"
cp "$HOME/.bashrc" "$TMPD/foreign"
OUT="$(st path-setup 2>&1)"; eq "foreign block exits 1" "$?" 1
has "foreign block says so" "$OUT" "not written by path-setup"
cmp -s "$HOME/.bashrc" "$TMPD/foreign"; eq "foreign block file left unchanged" "$?" 0
printf 'x\n# >>> forge skill-tools >>>\n%s\nPATH=/old\n' "$MANAGED" > "$HOME/.bashrc"
st path-setup >/dev/null 2>&1; eq "unterminated block exits 1" "$?" 1
eq "unterminated block file left unchanged" "$(cat "$HOME/.bashrc")" "$(printf 'x\n# >>> forge skill-tools >>>\n%s\nPATH=/old' "$MANAGED")"
rm "$HOME/.bashrc"
ln -s "$HOME/no-such-target" "$HOME/.bashrc"
OUT="$(st path-setup 2>&1)"; eq "dangling .bashrc symlink exits 1" "$?" 1
has "dangling symlink says so" "$OUT" "dangling symlink"
eq "dangling symlink target not created" "$([ -e "$HOME/no-such-target" ] && echo yes || echo no)" no
rm "$HOME/.bashrc"
mkdir -p "$TMPD/rodir"; printf 'x\n' > "$TMPD/rodir/rc"; chmod 555 "$TMPD/rodir"
ln -s "$TMPD/rodir/rc" "$HOME/.bashrc"
OUT="$(st path-setup 2>&1)"; rc=$?
eq "unwritable profile dir exits 1" "$rc" 1
has "write error is a clear message" "$OUT" "cannot write"
hasnt "write error has no traceback" "$OUT" "Traceback"
eq "unwritable file left unchanged" "$(cat "$TMPD/rodir/rc")" x
eq "no temp file left in the unwritable dir" "$(ls -A "$TMPD/rodir")" rc
chmod 755 "$TMPD/rodir"
rm "$HOME/.bashrc"
export HOME="$TMPD/home3"; mkdir -p "$HOME"
OUT="$(st path-setup)"
has "absent .bashrc reported" "$OUT" "~/.bashrc absent, not created"
eq "absent .bashrc not created" "$([ -e "$HOME/.bashrc" ] && echo yes || echo no)" no
eq "absent .profile created" "$([ -f "$HOME/.profile" ] && echo yes || echo no)" yes
MISE_DATA_DIR="$TMPD/md" st path-setup >/dev/null
has "MISE_DATA_DIR shims used in block" "$(cat "$HOME/.profile")" "'$TMPD/md/shims'"
eq "MISE_DATA_DIR rerun still one block" "$(grep -c '^# >>> forge skill-tools >>>$' "$HOME/.profile")" 1
cp "$HOME/.profile" "$TMPD/profile.3"
for v in "$TMPD/m'd" "$TMPD/m\$d" "$TMPD/m"$'\n'"d"; do
  OUT="$(MISE_DATA_DIR="$v" st path-setup 2>&1)"; rc=$?
  eq "unsafe MISE_DATA_DIR refused (exit 1)" "$rc" 1
  has "unsafe value says why" "$OUT" "cannot write it safely"
done
cmp -s "$HOME/.profile" "$TMPD/profile.3"; eq "unsafe values leave .profile unchanged" "$?" 0
QH="$TMPD/ho'me"; mkdir -p "$QH"
OUT="$(HOME="$QH" st path-setup 2>&1)"; rc=$?
eq "HOME with a quote refused (exit 1)" "$rc" 1
eq "HOME with a quote: nothing written" "$(ls -A "$QH")" ""
st path-setup extra >/dev/null 2>&1; eq "path-setup extra arg exits 2" "$?" 2

echo
if [ "$FAILS" = 0 ]; then echo "ALL PASS ($PASSES)"; else echo "$FAILS FAILED, $PASSES passed"; exit 1; fi
