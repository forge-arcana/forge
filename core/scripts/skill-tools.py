#!/usr/bin/env python3
"""skill-tools: report and install the machine tools that skills declare.

A skill declares its tools in SKILL.md frontmatter (Agent Skills spec: human
text goes in `compatibility`, the machine list in a namespaced `metadata` key):

  metadata:
    forge-tools: "npm:repomix@1.2.3=repomix aqua:google/osv-scanner@2.0.0=osv-scanner"

Entries are space-separated `<mise-spec>@<X.Y.Z[-pre][+build]>=<binary>`.
mise (https://mise.jdx.dev) is the installer: `mise use -g <spec>@<version>`.
Two entries that pin the same binary or the same package differently (in one
skill or across skills) are a conflict: reported, and neither is installable.

Subcommands
  status [--skills-dir DIR]...
      TSV on stdout, no header, six columns: kind skill bin spec state found
        MISE  -       mise  -              INSTALLED|MISSING  <version or ->
        PATH  -       -     <shims dir>    ON-PATH|OFF-PATH   -
        ERROR <skill> -     -              MALFORMED|CONFLICT <message>
        TOOL  <skill> <bin> <spec@version> INSTALLED|MISSING|WRONG-VERSION <found>
      Read-only: only `mise --version` and `mise ls --global --json` run (cwd
      $HOME, so no project mise.toml changes the answer); no declared binary
      is ever executed. INSTALLED = mise's global config manages the tool at
      the pin; WRONG-VERSION = it manages another version (found = that
      version); MISSING otherwise (found = `unmanaged-on-path` when a binary of
      that name is on PATH outside mise's dirs, else `-`). ERROR rows (skill
      `-` when none applies) are also written to stderr. Every field is
      sanitized: no tabs, newlines or control characters. Exit 0, 2 on usage.
  install [--skills-dir DIR]... <spec@version>...
      Refuses (exit 3) any spec no skill declares cleanly, or that is in a
      conflict. Needs mise (exit 4, see bootstrap-mise). Runs `mise use -g
      <spec@version>` (cwd $HOME) for each, streaming its output, then diffs
      mise's shims dir: a new shim other than the declared binary is a warning;
      one that shadows a command already on PATH outside mise is an error, and
      the spec is rolled back with `mise unuse -g` (exit 5). Stops with a
      non-zero exit on the first failure.
  bootstrap-mise [--version X.Y.Z] [--allow-unsigned]
      Installs mise to ~/.local/bin/mise from the official release, never via
      curl|sh. Refuses a version below the default pin and a base URL that is
      not https:// or file://. Downloads SHASUMS256.txt and the platform
      .tar.gz and fails closed unless the archive's SHA-256 matches an entry in
      a checksum file whose signature verified. Signature checks, one per
      verifier tool present; each fails closed on a missing signature file, a
      bad signature or a signature by any other key:
        gpg       SHASUMS256.asc against the embedded mise release key
                  (fingerprint pinned, imported into a throwaway keyring, no
                  keyserver); the checksum is read from the signed payload.
        minisign  SHASUMS256.txt.minisig against the pinned mise public key.
      At least one must verify. With neither gpg nor minisign installed it
      fails naming what to install, unless --allow-unsigned is given (then
      checksum-only, said loudly). `gh attestation verify` also runs on the
      archive when gh has that command and is signed in, failing closed.
      Already installed: exit 0 with a message. Installs only under ~/.local
      (scratch dir in $TMPDIR, removed).
  path-setup
      Writes one marked block to ~/.profile and ~/.bashrc (bash/sh profiles
      only; zsh and other shells are not handled) putting ~/.local/bin and
      mise's shims dir on PATH, as single-quoted absolute paths. Idempotent;
      other lines are left alone; a missing ~/.bashrc is not created (a missing
      ~/.profile is). Replaces only a block it wrote itself; a foreign or
      unterminated block, a dangling symlink, or a write error leaves the file
      unchanged and exits 1.

Environment
  SKILL_TOOLS_MISE           path to the mise binary (else PATH, else ~/.local/bin/mise)
  SKILL_TOOLS_MISE_BASE_URL  release download base, https:// or file:// (default GitHub)
  SKILL_TOOLS_MISE_PLATFORM  asset platform, e.g. linux-x64 (default: detected)
  MISE_DATA_DIR              mise data dir (shims live in $MISE_DATA_DIR/shims)
Python 3 stdlib only.
"""
import glob
import hashlib
import hmac
import io
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.error
import urllib.request

DEFAULT_MISE_VERSION = "2026.11.14"
GITHUB_BASE = "https://github.com/jdx/mise/releases/download"
GITHUB_REPO = "jdx/mise"
# https://github.com/jdx/mise/blob/main/minisign.pub (key id 64113EDF160FDEC2)
MINISIGN_PUBKEY = "RWTC3g8W3z4RZK3V3qv7fa1QY4JEWyBtqIHW+85QlJpZc5yG+uNYNBSZ"
# mise release signing key, "mise releases" uid, from keys.openpgp.org by
# fingerprint (the key the installing-mise docs name). Expires 2028-01-02:
# after that gpg reports EXPKEYSIG and bootstrap fails closed until this block
# is refreshed from upstream.
GPG_FINGERPRINT = "24853EC9F655CE80B48E6C3A8B81C9D17413A06D"
GPG_PUBKEY = """-----BEGIN PGP PUBLIC KEY BLOCK-----
Comment: 2485 3EC9 F655 CE80 B48E  6C3A 8B81 C9D1 7413 A06D
Comment: mise releases <release@mise.jdx.dev>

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
S1GIqgTqW7TRaQRg
=MguQ
-----END PGP PUBLIC KEY BLOCK-----
"""

BACKENDS = ("npm", "aqua", "github", "ubi", "cargo", "pipx", "go")
SCRIPT_BACKENDS = ("npm", "cargo", "go", "pipx")  # run package install scripts
# Same patterns forge-plan.sh's awk enforces on status rows; keep them in step.
VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$")
NAME_RE = re.compile(r"^@?[A-Za-z0-9][A-Za-z0-9._/-]*$")
BIN_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
SKILL_RE = BIN_RE
FOUND_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]*$")
XYZ_RE = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
MISE_VER_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
CTRL_RE = re.compile(r"[\x00-\x1f\x7f]+")
MARK_BEGIN = "# >>> forge skill-tools >>>"
MARK_MANAGED = "# Managed by forge skill-tools path-setup; this block is rewritten in place."
MARK_END = "# <<< forge skill-tools <<<"
MAX_DOWNLOAD = 256 * 1024 * 1024
TIMEOUT = 20


class DeclError(ValueError):
    pass


def err(msg):
    sys.stderr.write("skill-tools: %s\n" % msg)


def clean(s):
    """One TSV-safe field: control chars (tab, newline, \\x1f, ESC...) become spaces."""
    s = CTRL_RE.sub(" ", str(s)).strip()
    return s or "-"


# ------------------------------------------------------------------ parsing


def _frontmatter(text):
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return []
    for i in range(1, len(lines)):
        if lines[i].strip() in ("---", "..."):
            return lines[1:i]
    return []


def _scalar(raw):
    """A YAML flow scalar on one line: quoted or plain (trailing # comment dropped)."""
    v = raw.strip()
    if not v:
        return ""
    if v[0] in "\"'":
        q = v[0]
        end = v.find(q, 1)
        if end < 0:
            raise DeclError("forge-tools: unterminated quote")
        rest = v[end + 1:].strip()
        if rest and not rest.startswith("#"):
            raise DeclError("forge-tools: text after closing quote")
        return v[1:end]
    if v[0] in "|>[{":
        raise DeclError("forge-tools: must be a one-line string")
    return re.split(r"\s+#", v, maxsplit=1)[0].strip()


def declared_value(text):
    """Raw forge-tools string from SKILL.md text, or None when not declared."""
    fm = _frontmatter(text)
    in_meta = False
    meta_indent = None
    for line in fm:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        indent = len(line) - len(line.lstrip(" "))
        if indent == 0:
            in_meta = re.match(r"^metadata:\s*(#.*)?$", line) is not None
            if line.startswith("metadata:") and not in_meta:
                raise DeclError("metadata: must be an indented block")
            meta_indent = None
            continue
        if not in_meta:
            continue
        if meta_indent is None:
            meta_indent = indent
        if indent != meta_indent:
            continue
        m = re.match(r"^\s*(['\"]?)forge-tools\1\s*:(.*)$", line)
        if m:
            return _scalar(m.group(2))
    return None


def parse_entries(value):
    """forge-tools string -> list of (spec_name, version, bin). Raises DeclError."""
    out = []
    toks = value.split()
    if not toks:
        raise DeclError("forge-tools: empty")
    for tok in toks:
        spec, eq, binary = tok.rpartition("=")
        if not eq or not spec or not binary:
            raise DeclError("entry %r: expected <spec>@<version>=<binary>" % tok)
        name, at, ver = spec.rpartition("@")
        if not at or not name or not ver:
            raise DeclError("entry %r: missing @<version>" % tok)
        backend, colon, pkg = name.partition(":")
        if not colon or backend not in BACKENDS:
            raise DeclError("entry %r: spec must start with one of %s:" % (tok, ":, ".join(BACKENDS)))
        if not NAME_RE.match(pkg):
            raise DeclError("entry %r: bad package name" % tok)
        if not VERSION_RE.match(ver):
            raise DeclError("entry %r: version must be an exact pin X.Y.Z[-pre][+build]" % tok)
        if not BIN_RE.match(binary):
            raise DeclError("entry %r: bad binary name" % tok)
        out.append((name, ver, binary))
    return out


def default_skills_dir():
    here = os.path.dirname(os.path.realpath(__file__))
    return os.path.join(os.path.dirname(os.path.dirname(here)), "core", "skills")


def find_conflicts(decls):
    """-> (clean_decls, errors). Entries joined by a shared binary or package
    whose specs (name@version) differ conflict; all of them are withheld."""
    parent = {}

    def find(k):
        while parent.setdefault(k, k) != k:
            parent[k] = parent[parent[k]]
            k = parent[k]
        return k

    for _, name, _, binary in decls:
        a, b = find("bin:" + binary), find("pkg:" + name)
        if a != b:
            parent[a] = b
    groups = {}
    for d in decls:
        groups.setdefault(find("pkg:" + d[1]), []).append(d)
    keep, errors = [], []
    for d in decls:
        g = groups[find("pkg:" + d[1])]
        if len({(n, v) for _, n, v, _ in g}) == 1:
            keep.append(d)
    seen = set()
    for d in decls:
        root = find("pkg:" + d[1])
        g = groups[root]
        if root in seen or len({(n, v) for _, n, v, _ in g}) == 1:
            continue
        seen.add(root)
        skills = sorted({s for s, _, _, _ in g})
        parts = ["/%s declares %s@%s=%s" % (s, n, v, b) for s, n, v, b in g]
        errors.append((",".join(skills), "CONFLICT",
                       "conflicting pins: %s; none of these is offered" % "; ".join(parts)))
    return keep, errors


def collect(skills_dirs):
    """-> (decls, errors): decls [(skill, name, ver, bin)] with conflicts removed,
    errors [(skill or '-', state, message)]."""
    decls, errors = [], []
    for d in skills_dirs:
        if not os.path.isdir(d):
            errors.append(("-", "MALFORMED", "skills dir not found: %s" % d))
            continue
        for skill in sorted(os.listdir(d)):
            path = os.path.join(d, skill, "SKILL.md")
            if not os.path.isfile(path):
                continue
            if not SKILL_RE.match(skill):
                errors.append(("-", "MALFORMED", "skill directory name rejected: %r" % skill))
                continue
            try:
                with open(path, encoding="utf-8") as f:
                    value = declared_value(f.read())
                if value is None:
                    continue
                for name, ver, binary in parse_entries(value):
                    decls.append((skill, name, ver, binary))
            except DeclError as e:
                errors.append((skill, "MALFORMED", str(e)))
            except (OSError, UnicodeDecodeError) as e:
                errors.append((skill, "MALFORMED", "cannot read SKILL.md (%s)" % e.__class__.__name__))
    decls, conflicts = find_conflicts(decls)
    return decls, errors + conflicts


# ------------------------------------------------------------------ mise


def home():
    return os.path.expanduser("~")


def find_mise():
    env = os.environ.get("SKILL_TOOLS_MISE")
    if env:
        return env if os.path.isfile(env) and os.access(env, os.X_OK) else None
    p = shutil.which("mise")
    if p:
        return p
    local = os.path.join(home(), ".local", "bin", "mise")
    return local if os.path.isfile(local) and os.access(local, os.X_OK) else None


def run(cmd, timeout=TIMEOUT, cwd=None):
    try:
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           stdin=subprocess.DEVNULL, timeout=timeout, cwd=cwd)
        return r.returncode, r.stdout.decode("utf-8", "replace")
    except (OSError, subprocess.TimeoutExpired):
        return 127, ""


def first_xyz(s):
    m = XYZ_RE.search(s or "")
    return m.group(0) if m else None


def data_dir():
    return os.environ.get("MISE_DATA_DIR") or os.path.join(home(), ".local", "share", "mise")


def shims_dir():
    return os.path.join(data_dir(), "shims")


def unmanaged_which(binary):
    """Path of an executable named binary on PATH outside mise's dirs, or None.
    Never runs it."""
    mise_root = os.path.normpath(data_dir())
    keep = []
    for p in os.environ.get("PATH", "").split(os.pathsep):
        if not p:
            continue
        n = os.path.normpath(p)
        if n == mise_root or n.startswith(mise_root + os.sep):
            continue
        keep.append(p)
    return shutil.which(binary, path=os.pathsep.join(keep)) if keep else None


def mise_ls_global(mise):
    """Tools mise's global config requests (cwd $HOME): {tool: [entries]}."""
    if not mise:
        return {}
    rc, out = run([mise, "ls", "--global", "--json"], cwd=home())
    if rc != 0:
        return {}
    try:
        data = json.loads(out)
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def global_state(ls, name, ver, binary):
    """-> (state, found) from `mise ls --global --json`."""
    entries = None
    for key in (name, binary):
        if isinstance(ls.get(key), list):
            entries = ls[key]
            break
    rows = [e for e in (entries or []) if isinstance(e, dict) and isinstance(e.get("version"), str)]
    if any(e["version"] == ver and e.get("installed") is True for e in rows):
        return "INSTALLED", ver
    other = [e for e in rows if e["version"] != ver]
    if other:
        other.sort(key=lambda e: (e.get("installed") is not True, e.get("active") is not True))
        v = other[0]["version"]
        return "WRONG-VERSION", v if FOUND_RE.match(v) else "?"
    return "MISSING", None


def cmd_status(skills_dirs):
    mise = find_mise()
    rows = []
    if mise:
        rc, out = run([mise, "--version"], cwd=home())
        rows.append(("MISE", "-", "mise", "-", "INSTALLED", first_xyz(out) or "-"))
    else:
        rows.append(("MISE", "-", "mise", "-", "MISSING", "-"))
    sd = shims_dir()
    on = [os.path.normpath(p) for p in os.environ.get("PATH", "").split(os.pathsep) if p]
    rows.append(("PATH", "-", "-", sd, "ON-PATH" if os.path.normpath(sd) in on else "OFF-PATH", "-"))
    decls, errors = collect(skills_dirs)
    for skill, state, msg in errors:
        err("%s: %s" % (skill, msg))
        rows.append(("ERROR", skill, "-", "-", state, msg))
    ls = mise_ls_global(mise) if decls else {}
    for skill, name, ver, binary in decls:
        state, found = global_state(ls, name, ver, binary)
        if state == "MISSING" and unmanaged_which(binary):
            found = "unmanaged-on-path"
        rows.append(("TOOL", skill, binary, "%s@%s" % (name, ver), state, found or "-"))
    for r in rows:
        print("\t".join(clean(c) for c in r))
    return 0


def _shims():
    try:
        return set(os.listdir(shims_dir()))
    except OSError:
        return set()


def cmd_install(skills_dirs, specs):
    decls, errors = collect(skills_dirs)
    for skill, state, msg in errors:
        err("warning: %s: %s" % (skill, msg))
    allowed = {}
    for _, n, v, b in decls:
        allowed.setdefault("%s@%s" % (n, v), set()).add(b)
    refused = [s for s in specs if s not in allowed]
    if refused:
        for s in refused:
            err("refused: %s is not declared cleanly by any skill (undeclared, malformed or conflicting)" % s)
        return 3
    mise = find_mise()
    if not mise:
        err("mise not found; run: skill-tools.py bootstrap-mise")
        return 4
    for s in specs:
        print("skill-tools: mise use -g %s" % s, flush=True)
        before = _shims()
        try:
            rc = subprocess.call([mise, "use", "-g", s], stdin=subprocess.DEVNULL, cwd=home())
        except OSError as e:
            err("cannot run mise (%s)" % e.__class__.__name__)
            return 1
        if rc != 0:
            err("mise use -g %s failed (exit %d)" % (s, rc))
            return rc if 0 < rc < 256 else 1
        extra = sorted(_shims() - before - allowed[s])
        if extra:
            err("warning: %s added shims beyond its declared binary: %s" % (s, ", ".join(extra)))
        shadow = [(n, unmanaged_which(n)) for n in extra]
        shadow = [(n, p) for n, p in shadow if p]
        if shadow:
            for n, p in shadow:
                err("error: %s's shim %r shadows %s already on PATH" % (s, n, p))
            urc = subprocess.call([mise, "unuse", "-g", s], stdin=subprocess.DEVNULL, cwd=home())
            if urc == 0:
                err("rolled back: mise unuse -g %s" % s)
            else:
                err("ROLLBACK FAILED (mise unuse -g %s exit %d): remove it by hand" % (s, urc))
            return 5
    return 0


# ------------------------------------------------------------------ bootstrap


class Fail(Exception):
    pass


def detect_platform():
    env = os.environ.get("SKILL_TOOLS_MISE_PLATFORM")
    if env:
        if not re.match(r"^[a-z]+-[a-z0-9]+(-musl)?$", env):
            raise Fail("SKILL_TOOLS_MISE_PLATFORM must look like linux-x64")
        return env
    sysname = platform.system()
    osname = {"Linux": "linux", "Darwin": "macos"}.get(sysname)
    if not osname:
        raise Fail("unsupported OS: %s" % sysname)
    mach = platform.machine().lower()
    arch = {"x86_64": "x64", "amd64": "x64", "aarch64": "arm64", "arm64": "arm64",
            "armv7l": "armv7"}.get(mach)
    if not arch:
        raise Fail("unsupported architecture: %s" % mach)
    musl = osname == "linux" and bool(glob.glob("/lib/ld-musl-*"))
    return "%s-%s%s" % (osname, arch, "-musl" if musl else "")


def fetch(url, optional=False):
    """Bytes at url; None for a missing optional file. Raises Fail."""
    try:
        with urllib.request.urlopen(url, timeout=60) as r:
            data = r.read(MAX_DOWNLOAD + 1)
    except urllib.error.HTTPError as e:
        if optional and e.code == 404:
            return None
        raise Fail("download failed: %s (HTTP %d)" % (url, e.code))
    except urllib.error.URLError as e:
        if optional and url.startswith("file:") and isinstance(e.reason, FileNotFoundError):
            return None
        raise Fail("download failed: %s (%s)" % (url, e.reason))
    except OSError as e:
        raise Fail("download failed: %s (%s)" % (url, e.__class__.__name__))
    if len(data) > MAX_DOWNLOAD:
        raise Fail("download too large: %s" % url)
    return data


def checksum_for(shasums_text, asset):
    """64-hex SHA-256 for exactly asset (with or without ./), else None."""
    found = None
    for line in shasums_text.splitlines():
        parts = line.split()
        if len(parts) != 2:
            continue
        h, name = parts
        name = name.lstrip("*")
        if name.startswith("./"):
            name = name[2:]
        if name == asset and re.match(r"^[0-9a-fA-F]{64}$", h):
            if found and found != h.lower():
                return None
            found = h.lower()
    return found


def check_minisign(tool, tmp, shasums, base):
    sig = fetch(base + "/SHASUMS256.txt.minisig", optional=True)
    if sig is None:
        raise Fail("minisign: SHASUMS256.txt.minisig not published; refusing (cannot verify)")
    m = os.path.join(tmp, "SHASUMS256.txt")
    s = os.path.join(tmp, "SHASUMS256.txt.minisig")
    with open(m, "wb") as f:
        f.write(shasums)
    with open(s, "wb") as f:
        f.write(sig)
    rc, _ = run([tool, "-V", "-P", MINISIGN_PUBKEY, "-m", m, "-x", s])
    if rc != 0:
        raise Fail("minisign: signature check FAILED for SHASUMS256.txt (bad signature or another key)")
    return "minisign: verified SHASUMS256.txt with the pinned mise key"


def _gpg(tool, env, args, timeout=60):
    try:
        r = subprocess.run([tool, "--batch", "--no-tty"] + args, env=env, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        raise Fail("gpg: did not run")
    return r.returncode, r.stdout.decode("utf-8", "replace")


def check_gpg(tool, tmp, base):
    """-> (message, signed_payload). Raises Fail on anything short of a good
    signature by the embedded mise key."""
    asc = fetch(base + "/SHASUMS256.asc", optional=True)
    if asc is None:
        raise Fail("gpg: SHASUMS256.asc not published; refusing (cannot verify)")
    gh = os.path.join(tmp, "gnupg")
    os.mkdir(gh, 0o700)
    env = dict(os.environ, GNUPGHOME=gh)
    kp = os.path.join(tmp, "key.asc")
    ap = os.path.join(tmp, "SHASUMS256.asc")
    out = os.path.join(tmp, "signed.txt")
    with open(kp, "w") as f:
        f.write(GPG_PUBKEY)
    with open(ap, "wb") as f:
        f.write(asc)
    try:
        _gpg(tool, env, ["--import", kp])
        rc, keys = _gpg(tool, env, ["--with-colons", "--list-keys"])
        fprs = [l.split(":")[9].upper() for l in keys.splitlines()
                if l.startswith("fpr:") and len(l.split(":")) > 9]
        if GPG_FINGERPRINT not in fprs:
            raise Fail("gpg: embedded mise key did not import with fingerprint %s" % GPG_FINGERPRINT)
        rc, st = _gpg(tool, env, ["--status-fd", "1", "--output", out, "--decrypt", ap])
    finally:
        gc = shutil.which("gpgconf")
        if gc:
            try:
                subprocess.run([gc, "--kill", "all"], env=env, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=30)
            except (OSError, subprocess.SubprocessError):
                pass
    status = st.splitlines()
    if any(l.startswith("[GNUPG:] BADSIG") for l in status):
        raise Fail("gpg: BAD signature on SHASUMS256.asc")
    if any(l.startswith("[GNUPG:] NO_PUBKEY") for l in status):
        raise Fail("gpg: SHASUMS256.asc is signed by a key other than the pinned mise key")
    valid = [l.split() for l in status if l.startswith("[GNUPG:] VALIDSIG")]
    good = any(l.startswith("[GNUPG:] GOODSIG") for l in status)
    if rc == 0 and good and valid and all(v[-1].upper() == GPG_FINGERPRINT for v in valid):
        with open(out, "rb") as f:
            return ("gpg: verified SHASUMS256.asc (fingerprint %s)" % GPG_FINGERPRINT), f.read()
    if valid:
        raise Fail("gpg: SHASUMS256.asc is not signed by the pinned mise key")
    raise Fail("gpg: could not verify SHASUMS256.asc")


def check_attestation(archive):
    tool = shutil.which("gh")
    if not tool:
        return "gh attestation: skipped (gh not installed)"
    rc, _ = run([tool, "attestation", "--help"])
    if rc != 0:
        return "gh attestation: skipped (this gh has no attestation command; upgrade gh to enable)"
    rc, _ = run([tool, "auth", "status"])
    if rc != 0:
        return "gh attestation: skipped (gh not signed in)"
    rc, _ = run([tool, "attestation", "verify", archive, "--repo", GITHUB_REPO], timeout=120)
    if rc != 0:
        raise Fail("gh attestation: verification FAILED for the archive")
    return "gh attestation: verified the archive against %s" % GITHUB_REPO


def extract_mise(data):
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tf:
        try:
            m = tf.getmember("mise/bin/mise")
        except KeyError:
            raise Fail("archive has no mise/bin/mise")
        if not m.isreg():
            raise Fail("mise/bin/mise in the archive is not a regular file")
        f = tf.extractfile(m)
        return f.read()


def _vtuple(v):
    return tuple(int(x) for x in v.split("."))


def cmd_bootstrap(version, allow_unsigned):
    if not MISE_VER_RE.match(version):
        err("--version must be X.Y.Z")
        return 2
    if _vtuple(version) < _vtuple(DEFAULT_MISE_VERSION):
        err("--version %s is below the pinned %s; refusing a downgrade" % (version, DEFAULT_MISE_VERSION))
        return 2
    base = (os.environ.get("SKILL_TOOLS_MISE_BASE_URL") or GITHUB_BASE).rstrip("/")
    if not (base.startswith("https://") or base.startswith("file://")):
        err("SKILL_TOOLS_MISE_BASE_URL must be https:// or file://")
        return 2
    existing = find_mise()
    if existing:
        print("skill-tools: mise already installed at %s; nothing to do" % existing)
        return 0
    gpg, minisign = shutil.which("gpg"), shutil.which("minisign")
    if not gpg and not minisign and not allow_unsigned:
        err("no signature verifier found: install gnupg (gpg) or minisign, then rerun;"
            " or pass --allow-unsigned to accept a checksum-only install")
        return 1
    base = "%s/v%s" % (base, version)
    target_dir = os.path.join(home(), ".local", "bin")
    target = os.path.join(target_dir, "mise")
    checks = []
    tmp = tempfile.mkdtemp(prefix="skill-tools-")
    try:
        plat = detect_platform()
        asset = "mise-v%s-%s.tar.gz" % (version, plat)
        print("skill-tools: mise %s, asset %s" % (version, asset), flush=True)
        shasums = fetch(base + "/SHASUMS256.txt")
        sources = []  # (label, checksum text) from signature-verified files only
        if gpg:
            msg, signed = check_gpg(gpg, tmp, base)
            checks.append(msg)
            sources.append(("the gpg-signed SHASUMS256.asc", signed))
        else:
            checks.append("gpg: not installed")
        if minisign:
            checks.append(check_minisign(minisign, tmp, shasums, base))
            sources.append(("the minisign-verified SHASUMS256.txt", shasums))
        else:
            checks.append("minisign: not installed")
        if not sources:
            print("skill-tools: WARNING: --allow-unsigned: NO SIGNATURE VERIFIED;"
                  " this install is CHECKSUM-ONLY against an unsigned SHASUMS256.txt", flush=True)
            sources.append(("the UNSIGNED SHASUMS256.txt", shasums))
        wants = {checksum_for(t.decode("utf-8", "replace"), asset) for _, t in sources}
        if None in wants:
            raise Fail("no SHA-256 entry for %s in %s; refusing to install"
                       % (asset, " / ".join(l for l, _ in sources)))
        if len(wants) != 1:
            raise Fail("signed checksum files disagree for %s; refusing to install" % asset)
        want = wants.pop()
        data = fetch(base + "/" + asset)
        got = hashlib.sha256(data).hexdigest()
        if not hmac.compare_digest(got, want):
            raise Fail("SHA-256 MISMATCH for %s (want %s, got %s); refusing to install"
                       % (asset, want, got))
        checks.insert(0, "sha256: %s matches %s" % (asset, " and ".join(l for l, _ in sources)))
        ap = os.path.join(tmp, asset)
        with open(ap, "wb") as f:
            f.write(data)
        checks.append(check_attestation(ap))
        binary = extract_mise(data)
        os.makedirs(target_dir, mode=0o755, exist_ok=True)
        fd, part = tempfile.mkstemp(prefix=".mise-", dir=target_dir)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(binary)
            os.chmod(part, 0o755)
            os.replace(part, target)
        except BaseException:
            if os.path.exists(part):
                os.unlink(part)
            raise
    except (Fail, tarfile.TarError, OSError) as e:
        if not isinstance(e, Fail):
            e = Fail("install failed (%s: %s)" % (e.__class__.__name__, e))
        for c in checks:
            print("skill-tools: check %s" % c)
        err(str(e))
        return 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    for c in checks:
        print("skill-tools: check %s" % c)
    rc, out = run([target, "--version"])
    print("skill-tools: installed %s (%s)" % (target, (out.strip() or "version not readable")))
    return 0


# ------------------------------------------------------------------ path-setup


def _shell_literal(p):
    if any(c in p for c in "'\n$"):
        raise ValueError("path %r contains a quote, newline or $; cannot write it safely" % p)
    return "'%s'" % p


def _block():
    h = home()
    paths = [os.path.join(h, ".local", "bin"), shims_dir()]
    lines = [MARK_BEGIN, MARK_MANAGED]
    for p in paths:
        q = _shell_literal(p)
        lines.append('case ":$PATH:" in *:%s:*) ;; *) PATH=%s:"$PATH" ;; esac' % (q, q))
    lines += ["export PATH", MARK_END]
    return "\n".join(lines) + "\n"


def upsert_block(text, block):
    """-> new text with exactly one block (replaced in place or appended).
    Raises ValueError for an unterminated block or one path-setup did not write."""
    lines = text.splitlines(keepends=True)
    out, i, placed = [], 0, False
    while i < len(lines):
        if lines[i].rstrip("\r\n") == MARK_BEGIN:
            if i + 1 >= len(lines) or lines[i + 1].rstrip("\r\n") != MARK_MANAGED:
                raise ValueError("block at line %d was not written by path-setup" % (i + 1))
            j = i + 1
            while j < len(lines) and lines[j].rstrip("\r\n") != MARK_END:
                j += 1
            if j >= len(lines):
                raise ValueError("start marker without end marker")
            if not placed:
                out.append(block)
                placed = True
            i = j + 1
            continue
        out.append(lines[i])
        i += 1
    if not placed:
        if out and not out[-1].endswith("\n"):
            out.append("\n")
        if out:
            out.append("\n")
        out.append(block)
    return "".join(out)


def _write_profile(name, path, block):
    """-> exit code for one profile file; never raises."""
    if os.path.islink(path) and not os.path.exists(path):
        err("~/%s is a dangling symlink; left unchanged" % name)
        return 1
    real = os.path.realpath(path)
    exists = os.path.isfile(real)
    if not exists and name != ".profile":
        print("skill-tools: ~/%s absent, not created" % name)
        return 0
    if os.path.exists(real) and not exists:
        err("~/%s is not a regular file; left unchanged" % name)
        return 1
    part = None
    try:
        old = ""
        if exists:
            with open(real, encoding="utf-8", errors="surrogateescape") as f:
                old = f.read()
        try:
            new = upsert_block(old, block)
        except ValueError as e:
            err("~/%s: %s; left unchanged" % (name, e))
            return 1
        if new == old:
            print("skill-tools: ~/%s unchanged (block already current)" % name)
            return 0
        mode = os.stat(real).st_mode & 0o777 if exists else 0o644
        fd, part = tempfile.mkstemp(prefix="." + name + ".", dir=os.path.dirname(real))
        with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(new)
        os.chmod(part, mode)
        os.replace(part, real)
        part = None
    except OSError as e:
        err("~/%s: cannot write (%s: %s); left unchanged" % (name, e.__class__.__name__, e.strerror or e))
        return 1
    finally:
        if part and os.path.exists(part):
            try:
                os.unlink(part)
            except OSError:
                pass
    verb = "created" if not exists else ("updated block in" if MARK_BEGIN in old else "added block to")
    print("skill-tools: %s ~/%s" % (verb, name))
    return 0


def cmd_path_setup():
    try:
        block = _block()
    except ValueError as e:
        err(str(e))
        return 1
    h = home()
    rc = 0
    for name in (".profile", ".bashrc"):
        rc = max(rc, _write_profile(name, os.path.join(h, name), block))
    if os.path.exists(os.path.join(h, ".bash_profile")):
        print("skill-tools: note: ~/.bash_profile exists, so bash login shells read it"
              " instead of ~/.profile; make sure it sources ~/.profile")
    return rc


# ------------------------------------------------------------------ main

USAGE = """usage: skill-tools.py status [--skills-dir DIR]...
       skill-tools.py install [--skills-dir DIR]... <spec@version>...
       skill-tools.py bootstrap-mise [--version X.Y.Z] [--allow-unsigned]
       skill-tools.py path-setup
"""


def _split_dirs(args):
    dirs, rest, i = [], [], 0
    while i < len(args):
        a = args[i]
        if a == "--skills-dir":
            if i + 1 >= len(args):
                raise ValueError
            dirs.append(args[i + 1])
            i += 2
        elif a.startswith("--skills-dir="):
            dirs.append(a.split("=", 1)[1])
            i += 1
        elif a.startswith("-"):
            raise ValueError
        else:
            rest.append(a)
            i += 1
    return dirs or [default_skills_dir()], rest


def _bootstrap_args(args):
    version, allow, i = DEFAULT_MISE_VERSION, False, 0
    while i < len(args):
        a = args[i]
        if a == "--version" and i + 1 < len(args):
            version = args[i + 1]
            i += 2
        elif a.startswith("--version="):
            version = a.split("=", 1)[1]
            i += 1
        elif a == "--allow-unsigned":
            allow = True
            i += 1
        else:
            raise ValueError
    return version, allow


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if not argv:
        sys.stderr.write(USAGE)
        return 2
    cmd, args = argv[0], argv[1:]
    try:
        if cmd == "status":
            dirs, rest = _split_dirs(args)
            if rest:
                raise ValueError
            return cmd_status(dirs)
        if cmd == "install":
            dirs, rest = _split_dirs(args)
            if not rest:
                raise ValueError
            return cmd_install(dirs, rest)
        if cmd == "bootstrap-mise":
            return cmd_bootstrap(*_bootstrap_args(args))
        if cmd == "path-setup":
            if args:
                raise ValueError
            return cmd_path_setup()
    except ValueError:
        pass
    sys.stderr.write(USAGE)
    return 2


if __name__ == "__main__":
    sys.exit(main())
