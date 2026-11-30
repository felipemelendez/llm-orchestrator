#!/usr/bin/env bash
# cadence-init.sh — turn the cadence on for one project: the law documents, the
# marked block in AGENTS.md, the CLAUDE.md import and cadence.json.
#
# WHAT
#   cadence-init.sh [--root <dir>] [--config <cadence.json>] [--adopt] [--dry-run]
#
#   --root <dir>       the project to initialize (default: git toplevel of $PWD,
#                      else CLAUDE_PROJECT_DIR, else $PWD)
#   --config <file>    the cadence.json the user confirmed. Without it the
#                      detector's proposal is used as-is.
#   --adopt            the project already has its own laws. Changes the wording
#                      of the report and drops the "fill in the placeholders"
#                      reminder; it changes nothing about what is written.
#   --dry-run          print the plan and write nothing.
#
# WHY
#   Everything here is an install, and an install that clobbers is worse than no
#   install. So LAWS.md, its companions and cadence.json are `created` when
#   absent and `kept` when present. A marked ORCH:LAWS section that is not the
#   current block is kept too, and named: the block is a rule, and a rule
#   changes only when the person asks for that.
#
#   Earlier releases sealed the rule files: a LOCK.sha256 fingerprint, a
#   commit-msg git hook with its own check script, and Edit(...) deny rules in
#   .claude/settings.json. That seal is gone. A run of this script on a project
#   that still has those pieces removes the ones the old init installed, and
#   nothing else does: there is no migration outside this run.
#
#   REFUSALS ARE A PREFLIGHT. Every condition that can stop this script is
#   checked before the first byte is written, so a refusal never leaves a
#   half-initialized project behind.
#
# EXIT CODES
#   0  the project is initialized (or the plan printed)
#   1  a refusal
#
# NOTES
#   python3 normalizes a --config file and removes the old deny rules from an
#   existing .claude/settings.json; without it the config is copied verbatim
#   and old deny rules are left in place, with a note. ORCH_CADENCE_PYTHON
#   points at another interpreter (or at a path that does not exist, to
#   exercise the python-free path).
#   This script never runs `git config`: when the old hooks directory is gone it
#   prints the one line that un-routes it.
#   Bash 3.2 compatible: no associative arrays, no mapfile, no ${var,,}.  # portable-ok

set -uo pipefail
LC_ALL=C
export LC_ALL

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REF_DIR="$SCRIPT_DIR/../references"

LAWS_REL='docs/llm-orchestrator/LAWS.md'
CFG_REL='docs/llm-orchestrator/cadence.json'
LOCK_REL='docs/llm-orchestrator/LOCK.sha256'
SETTINGS_REL='.claude/settings.json'
SEC_START='<!-- ORCH:LAWS:START -->'
SEC_END='<!-- ORCH:LAWS:END -->'

PY="${ORCH_CADENCE_PYTHON:-python3}"

TMPD="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMPD"' EXIT

OPT_ROOT=""; OPT_CONFIG=""; ADOPT=0; DRY=0

usage() {
  echo "usage: cadence-init.sh [--root <dir>] [--config <cadence.json>] [--adopt] [--dry-run]"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --root)    shift; OPT_ROOT="${1:-}" ;;
    --config)  shift; OPT_CONFIG="${1:-}" ;;
    --adopt)   ADOPT=1 ;;
    --dry-run) DRY=1 ;;
    -h|--help) usage; exit 0 ;;
    *)         echo "unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
  shift
done

if [ -n "$OPT_ROOT" ]; then
  ROOT_DIR="$OPT_ROOT"
else
  t=$(git rev-parse --show-toplevel 2>/dev/null)
  if [ -n "$t" ] && [ -d "$t" ]; then ROOT_DIR="$t"
  elif [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "${CLAUDE_PROJECT_DIR}" ]; then ROOT_DIR="$CLAUDE_PROJECT_DIR"
  else ROOT_DIR="$PWD"; fi
fi
ROOT_DIR="${ROOT_DIR%/}"

have_py() { command -v "$PY" >/dev/null 2>&1 && "$PY" -c 'pass' >/dev/null 2>&1; }

# 0 until the first byte lands. A refusal that fires before it is set can say
# so, which is the difference between "stop, nothing happened" and "stop, and
# now go and work out what half-landed".
WROTE=0

refuse() { # <path-or-empty> <reason>
  if [ -n "$1" ]; then echo "refused $1: $2"; else echo "refused: $2"; fi
  [ "$WROTE" = "0" ] && echo "nothing was written"
  exit 1
}

# A typo in --root should not scaffold a project tree in a directory nobody
# meant to name: mkdir -p later would create the whole path without a word.
[ -d "$ROOT_DIR" ] || refuse "" "no such directory: $ROOT_DIR"
ROOT_PHYS=$(cd "$ROOT_DIR" && pwd -P) || refuse "" "cannot enter $ROOT_DIR"

# Hooks in a directory git never reads are enforcement that does not exist, and
# a hooks-path line printed there is an instruction that cannot be followed.
IS_GIT=0
git -C "$ROOT_DIR" rev-parse --git-dir >/dev/null 2>&1 && IS_GIT=1

# Where a write to <path> actually lands: the link chain followed to its end,
# then the containing directory resolved physically. The one-call GNU flag for
# this is not on BSD, so the chain is walked by hand.
phys_of() { # <path> -> absolute physical path, or non-zero
  local p="$1" t d b n=0
  while [ -L "$p" ] && [ "$n" -lt 32 ]; do
    t=$(readlink "$p") || return 1
    case "$t" in
      /*) p="$t" ;;
      *)  p="$(dirname "$p")/$t" ;;
    esac
    n=$((n+1))
  done
  d=$(dirname "$p"); b=$(basename "$p")
  d=$(cd "$d" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s\n' "${d%/}" "$b"
}

# Where a write to <path> would LAND, whether or not the path exists yet: the
# nearest ancestor that is already there is resolved physically and the
# components that do not exist yet are re-appended. Testing the leaf alone tests
# nothing when the link that leaves the project is a directory two levels up.
land_of() { # <absolute path> -> absolute physical path, or non-zero
  local p="$1" rest="" base ph
  while [ ! -e "$p" ] && [ ! -L "$p" ] && [ "$p" != "/" ]; do
    base="${p##*/}"; p="${p%/*}"; [ -n "$p" ] || p="/"
    if [ -n "$rest" ]; then rest="$base/$rest"; else rest="$base"; fi
  done
  ph=$(phys_of "$p") || return 1
  if [ -n "$rest" ]; then printf '%s/%s\n' "${ph%/}" "$rest"; else printf '%s\n' "$ph"; fi
}

# A write to <path> can succeed when the path itself is writable, or — when it
# does not exist yet — when its nearest existing ancestor directory is.
can_write() { # <absolute path>
  local p="$1" d
  if [ -e "$p" ]; then [ -w "$p" ]; return $?; fi
  d=$(dirname "$p")
  while [ ! -e "$d" ] && [ "$d" != "/" ] && [ "$d" != "." ]; do d=$(dirname "$d"); done
  [ -d "$d" ] && [ -w "$d" ] && [ -x "$d" ]
}

past() { # <verb> -> its past tense, for the report
  case "$1" in
    create)  echo created ;;
    keep)    echo kept ;;
    merge)   echo merged ;;
    replace) echo replaced ;;
    append)  echo appended ;;
    insert)  echo inserted ;;
    remove)  echo removed ;;
    clean)   echo cleaned ;;
    *)       echo "$1" ;;
  esac
}

emit() { # <verb> <path> [<suffix>]
  if [ "$DRY" = "1" ]; then printf 'would %s %s%s\n' "$1" "$2" "${3:-}"
  else printf '%s %s%s\n' "$(past "$1")" "$2" "${3:-}"; fi
}

# The block the cadence writes into AGENTS.md. It lives in templates/ in the
# plugin layout; the Codex install may drop a copy beside the skill's own
# references so a skill copied out of the plugin still carries it. The
# skill-local copy wins: it is the one that travels with these scripts.
BLOCK=""
for cand in "$REF_DIR/global-block.md" "$SCRIPT_DIR/../../../templates/cadence-global-block.md"; do
  if [ -f "$cand" ]; then
    # Normalized, because the refusal NAMES this path: a reader who has to
    # decide which of two installs won cannot do it from a ../../.. spelling.
    BLOCK="$(cd "$(dirname "$cand")" && pwd)/$(basename "$cand")"
    break
  fi
done

# ---------- preflight ---------------------------------------------------------
# Nothing below this block writes; nothing above it does either.

for f in "$REF_DIR/laws.md" "$REF_DIR/design-rulings.md" "$REF_DIR/traps.md"; do
  [ -f "$f" ] || refuse "" "the skill's references are incomplete — $f is missing"
done
[ -n "$BLOCK" ] || refuse "" "cadence-global-block.md was not found beside this script or in templates/"

AGENTS_F="$ROOT_DIR/AGENTS.md"
CLAUDE_F="$ROOT_DIR/CLAUDE.md"
SETTINGS_F="$ROOT_DIR/$SETTINGS_REL"

# Every target this script can write, whether or not it exists yet. A path that
# resolves outside the project is a write into somebody else's file, made under
# a report that names a path inside this one — and the link that takes it there
# is as often a directory two levels up (docs/, .claude/) as the named file, so
# every target is resolved, not only the ones that are links.
for rel in AGENTS.md CLAUDE.md "$SETTINGS_REL" "$LAWS_REL" \
           docs/llm-orchestrator/DESIGN_RULINGS.md \
           docs/llm-orchestrator/TRAPS.md "$CFG_REL"; do
  t="$ROOT_PHYS/$rel"
  # An existing node that is not a regular file is a write that cannot succeed.
  # A directory refuses late, with half the project already on disk; a FIFO or a
  # socket does worse — the write blocks on a reader that never comes and the
  # run never returns at all. One arm covers directories, FIFOs, sockets and
  # devices alike.
  if [ -e "$t" ] && [ ! -f "$t" ]; then
    if [ -d "$t" ]; then tkind="a directory"; else tkind="a special file"; fi
    refuse "$rel" "$tkind is sitting at that path — move it aside, then re-run"
  fi
  ph=$(land_of "$t") || refuse "$rel" "it is a link whose target cannot be resolved"
  case "$ph" in
    "$ROOT_PHYS"/*) ;;
    *) refuse "$rel" "it is a link that leaves the project (it resolves to $ph) — writing through it would edit a file outside $ROOT_DIR" ;;
  esac
done
# CLAUDE.md importing AGENTS.md only works while they are two files. Linked or
# hard-linked together, the import line makes one file import itself.
PH_AGENTS=$(phys_of "$AGENTS_F" 2>/dev/null) || PH_AGENTS=""
PH_CLAUDE=$(phys_of "$CLAUDE_F" 2>/dev/null) || PH_CLAUDE=""
if [ -n "$PH_AGENTS" ] && [ "$PH_AGENTS" = "$PH_CLAUDE" ]; then
  refuse "CLAUDE.md" "it and AGENTS.md are the same file — the import would make that file import itself; separate them, then re-run"
fi
if [ -f "$AGENTS_F" ] && [ -f "$CLAUDE_F" ] && [ "$AGENTS_F" -ef "$CLAUDE_F" ]; then
  refuse "CLAUDE.md" "it and AGENTS.md are the same file — the import would make that file import itself; separate them, then re-run"
fi

# THE SECTION, the one definition:
#   1. the span is the first line containing START through the first line at or
#      after it containing END, inclusive; a marker matches as a plain substring;
#   2. more than one START is duplicate, an END with no START is orphan, a START
#      with no END at or after it is unterminated; each is refused, because a
#      replacement there would guess. None of either is "no section, may
#      receive one";
#   3. `kept` is CONTENT equality: the text strictly between the two marker
#      lines, every line's trailing whitespace stripped (CR included), must
#      equal the interior of the block THIS install resolved. Anything else is
#      kept as it is and reported as differing.
MARK_STARTS=0
marker_rc() { # <file> -> 0 fine (starts in MARK_STARTS), 2 duplicate, 3 unterminated, 4 orphan end
  local f="$1" ns ne ls le
  MARK_STARTS=0
  [ -f "$f" ] || return 0
  ns=$(grep -oF -- "$SEC_START" "$f" 2>/dev/null | wc -l | tr -d ' '); [ -n "$ns" ] || ns=0
  ne=$(grep -oF -- "$SEC_END"   "$f" 2>/dev/null | wc -l | tr -d ' '); [ -n "$ne" ] || ne=0
  MARK_STARTS="$ns"
  if [ "$ns" -gt 1 ]; then return 2; fi
  if [ "$ns" -eq 0 ]; then
    [ "$ne" -eq 0 ] && return 0
    return 4
  fi
  [ "$ne" -eq 0 ] && return 3
  ls=$(grep -nF -- "$SEC_START" "$f" | head -1 | cut -d: -f1)
  le=$(grep -nF -- "$SEC_END" "$f" | cut -d: -f1 | awk -v s="${ls:-0}" '$1 >= s { print; exit }')
  [ -n "$le" ] || return 3
  return 0
}

SEC_L1=""; SEC_L2=""
section_span() { # <file> -> SEC_L1, SEC_L2; non-zero when there is no span
  local f="$1"
  SEC_L1=""; SEC_L2=""
  [ -f "$f" ] || return 1
  SEC_L1=$(grep -nF -- "$SEC_START" "$f" 2>/dev/null | head -1 | cut -d: -f1)
  [ -n "$SEC_L1" ] || return 1
  SEC_L2=$(grep -nF -- "$SEC_END" "$f" 2>/dev/null | cut -d: -f1 \
             | awk -v s="$SEC_L1" '$1 >= s { print; exit }')
  [ -n "$SEC_L2" ] || { SEC_L2=""; return 1; }
  return 0
}

# The text strictly between the two marker lines, every line's trailing
# whitespace removed. [[:space:]] and not [[:blank:]]: the class has to include
# CR, or a CRLF file carrying the exact block is refused and then silently
# rewritten to LF by the replacement below.
section_interior() { # <file> <first line> <last line>
  awk -v a="$2" -v b="$3" 'NR > a && NR < b' "$1" | sed 's/[[:space:]]*$//'
}

# 0 when the file's span IS the block. The file's own span is left in SEC_L1/L2.
section_is_block() { # <file>
  section_span "$1" || return 1
  section_interior "$1" "$SEC_L1" "$SEC_L2" > "$TMPD/sec.have" 2>/dev/null || return 1
  cmp -s "$TMPD/sec.have" "$BLOCK_WANT"
}

SECTION_STALE=0
marker_gate() { # <file> <relative name> — sets SECTION_STALE when the span is not the block
  local rc
  SECTION_STALE=0
  marker_rc "$1"; rc=$?
  case "$rc" in
    2) refuse "$2" "it has a second $SEC_START marker (duplicate marker); one pair per file — repair it, then re-run" ;;
    3) refuse "$2" "it has $SEC_START with no matching $SEC_END (unterminated section); close the section, then re-run" ;;
    4) refuse "$2" "it has $SEC_END with no matching $SEC_START before it (orphan end marker); open the section, then re-run" ;;
  esac
  [ "$MARK_STARTS" = "1" ] || return 0
  section_is_block "$1" && return 0
  # An older release's wording, a project's tailored block, a re-wrap: it is
  # kept and named. The block is a rule file, so replacing it is the person's
  # to ask for, not this script's to decide.
  SECTION_STALE=1
  return 0
}

# The block's own interior, read by the same span rule, computed once.
BLOCK_WANT="$TMPD/block.interior"
section_span "$BLOCK" || refuse "" "the cadence block at $BLOCK carries no ORCH:LAWS marker pair"
section_interior "$BLOCK" "$SEC_L1" "$SEC_L2" > "$BLOCK_WANT" \
  || refuse "" "the cadence block at $BLOCK could not be read"

marker_gate "$AGENTS_F" "AGENTS.md"; A_STARTS="$MARK_STARTS"; A_STALE="$SECTION_STALE"
marker_gate "$CLAUDE_F" "CLAUDE.md"; C_STALE="$SECTION_STALE"

# A block written into a file whose fences do not balance is a block inside a
# fence, where it reads as sample text and governs nothing. Refuse rather than
# bury it. Both fence syntaxes count, and each is counted on its own: a ```
# block may legitimately contain a ~~~ line and the reverse.
fence_parity() { # <file> <relative name>
  local f="$1" rel="$2" ticks tildes
  ticks=$(grep -c '^[[:space:]]*```' "$f" 2>/dev/null | tr -d ' ')
  tildes=$(grep -c '^[[:space:]]*~~~' "$f" 2>/dev/null | tr -d ' ')
  [ -n "$ticks" ] || ticks=0
  [ -n "$tildes" ] || tildes=0
  if [ $((ticks % 2)) -ne 0 ] || [ $((tildes % 2)) -ne 0 ]; then
    refuse "$rel" "its last code fence is never closed ($ticks \`\`\` lines, $tildes ~~~ lines) — appending the block there would bury it inside the fence; close the fence, then re-run"
  fi
}

AGENTS_ACTION="create"
if [ -f "$AGENTS_F" ]; then
  if [ "$A_STARTS" = "1" ]; then
    AGENTS_ACTION="keep"
  else
    fence_parity "$AGENTS_F" "AGENTS.md"
    AGENTS_ACTION="append"
  fi
fi

# CLAUDE.md: `@AGENTS.md` counts only as LINE 1, compared as a fixed string.
# Anywhere else it is prose or sample text, and the session never imports it.
# (A YAML frontmatter block is not a CLAUDE.md feature — Claude Code reads the
# file's first line as the first line — so line 1 stays the rule.)
CLAUDE_ACTION="create"
if [ -f "$CLAUDE_F" ]; then
  line1=$(head -1 "$CLAUDE_F" 2>/dev/null)
  line1="${line1%"${line1##*[![:space:]]}"}"   # trailing whitespace tolerated
  if [ "$line1" = "@AGENTS.md" ]; then CLAUDE_ACTION="keep"; else CLAUDE_ACTION="insert"; fi
fi

# The old seal's deny rules, removed from an existing settings file. Planned
# here, applied after everything else is written.
OLD_RULES_N=0
SETTINGS_NOTE=""
cat > "$TMPD/unseal.py" <<'PYEOF'
import json, sys
path, mode = sys.argv[1], sys.argv[2]
OLD = {"Edit(docs/llm-orchestrator/LAWS.md)", "Edit(docs/llm-orchestrator/cadence.json)",
       "Edit(docs/llm-orchestrator/LOCK.sha256)", "Edit(.claude/settings.json)",
       "Edit(.githooks/**)", "Bash(*cadence-ruling.sh*)"}
try:
    with open(path) as fh:
        d = json.load(fh)
    deny = d["permissions"]["deny"]
    assert isinstance(deny, list)
except Exception:
    print("0"); sys.exit(0)
left = [r for r in deny if r not in OLD]
n = len(deny) - len(left)
if n and mode == "apply":
    if left:
        d["permissions"]["deny"] = left
    else:
        del d["permissions"]["deny"]
        if not d["permissions"]:
            del d["permissions"]
    with open(path, "w") as fh:
        json.dump(d, fh, indent=2)
        fh.write("\n")
    if not d:
        print("EMPTY"); sys.exit(0)
print(n)
PYEOF
if [ -f "$SETTINGS_F" ]; then
  if have_py; then
    OLD_RULES_N=$("$PY" "$TMPD/unseal.py" "$SETTINGS_F" plan 2>/dev/null) || OLD_RULES_N=0
    case "$OLD_RULES_N" in ''|*[!0-9]*) OLD_RULES_N=0 ;; esac
  elif grep -qF 'Edit(docs/llm-orchestrator/LAWS.md)' "$SETTINGS_F" 2>/dev/null; then
    SETTINGS_NOTE="kept $SETTINGS_REL (it still has the old cadence deny rules; python3 is needed to remove them)"
  fi
fi

# A write that cannot succeed is a refusal, and a refusal belongs here, not
# halfway through with `created` already printed for a file that is not there.
can_write "$ROOT_DIR" || refuse "" "$ROOT_DIR is not writable"
can_write "$ROOT_DIR/docs/llm-orchestrator" || refuse "docs/llm-orchestrator" "it cannot be written to — check its permissions"
# `keep` excuses a file from the writability check: nothing will be written to it.
[ "$AGENTS_ACTION" = "keep" ] || can_write "$AGENTS_F" || refuse "AGENTS.md" "it cannot be written to — check its permissions"
[ "$CLAUDE_ACTION" = "keep" ] || can_write "$CLAUDE_F" || refuse "CLAUDE.md" "it cannot be written to — check its permissions"
[ "$OLD_RULES_N" = "0" ] || can_write "$SETTINGS_F" || refuse "$SETTINGS_REL" "it cannot be written to — check its permissions"

# The config that will land, resolved and validated before anything is written.
CFG_NEW="$TMPD/cadence.json"
if [ -n "$OPT_CONFIG" ]; then
  [ -f "$OPT_CONFIG" ] || refuse "" "--config names a file that does not exist: $OPT_CONFIG"
  CFG_SRC="$OPT_CONFIG"
elif [ -f "$ROOT_DIR/$CFG_REL" ]; then
  # Reinstalling instructions is not permission to migrate an existing policy;
  # a change to it is supplied with --config deliberately.
  CFG_SRC="$ROOT_DIR/$CFG_REL"
else
  [ -f "$SCRIPT_DIR/cadence-detect.sh" ] \
    || refuse "" "cadence-detect.sh is not beside this script and no --config was given"
  bash "$SCRIPT_DIR/cadence-detect.sh" --root "$ROOT_DIR" > "$TMPD/detected.json" 2>"$TMPD/detect.err" \
    || refuse "" "the detector failed: $(head -1 "$TMPD/detect.err")"
  CFG_SRC="$TMPD/detected.json"
fi

WORKFLOW_FIX='needs "workflow": "proportional" (the legacy workflow was removed); add or fix that one line'
if have_py; then
  WORKFLOW_FIX="$WORKFLOW_FIX" "$PY" - "$CFG_SRC" "$CFG_NEW" > "$TMPD/cfg.msg" 2>&1 <<'PYEOF'
import json, os, sys
WORKFLOW_FIX = os.environ["WORKFLOW_FIX"]
src, dst = sys.argv[1], sys.argv[2]
try:
    with open(src) as fh:
        d = json.load(fh)
except Exception as exc:
    print("does not parse as JSON: %s" % exc)
    sys.exit(2)
if not isinstance(d, dict):
    print("its top level is not an object")
    sys.exit(2)
# Forced, not defaulted: a config whose "enabled" says false would install a
# cadence that is off while the report says it was turned on.
d["schema"] = 1
d["enabled"] = True
if d.get("workflow") != "proportional":
    print(WORKFLOW_FIX)
    sys.exit(2)
with open(dst, "w") as fh:
    json.dump(d, fh, indent=2)
    fh.write("\n")
prod, tests, configs = (d.get(k) for k in
    ("prod_globs", "test_globs", "verification_config_globs"))
if (not isinstance(prod, list) or not isinstance(tests, list)
        or not prod + tests or not isinstance(configs, list)):
    print("execution evidence scope is incomplete: configure prod_globs/test_globs covering actual source/tests, verification_config_globs, and a real runner.test_cmd. Until configured and checked, verification remains PENDING; initialization does not certify source.")
PYEOF
  [ $? -eq 0 ] || refuse "$CFG_REL" "$(head -1 "$TMPD/cfg.msg")"
else
  # No interpreter: the file is taken verbatim, so the two keys the whole design
  # reads have to be right already. The detector's proposals always are.
  grep -qE '"schema"[[:space:]]*:[[:space:]]*1([[:space:],}]|$)' "$CFG_SRC" \
    || refuse "$CFG_REL" "without python3 the config is copied verbatim and must already carry \"schema\": 1"
  grep -qE '"enabled"[[:space:]]*:[[:space:]]*true([[:space:],}]|$)' "$CFG_SRC" \
    || refuse "$CFG_REL" "without python3 the config is copied verbatim and must already carry \"enabled\": true"
  grep -qE '"workflow"[[:space:]]*:[[:space:]]*"proportional"[[:space:]]*([,}]|$)' "$CFG_SRC" \
    || refuse "$CFG_REL" "$WORKFLOW_FIX"
  cp "$CFG_SRC" "$CFG_NEW" || refuse "$CFG_REL" "could not stage the config"
fi

# ---------- the report header -------------------------------------------------
if [ "$ADOPT" = "1" ]; then
  echo "cadence-init: $ROOT_DIR (adopt — files this project already has are kept as they are)"
else
  echo "cadence-init: $ROOT_DIR"
fi

# ---------- 1. the three law documents ---------------------------------------
LAWS_CREATED=0
[ "$DRY" = "1" ] || mkdir -p "$ROOT_DIR/docs/llm-orchestrator" || refuse "" "cannot create docs/llm-orchestrator under $ROOT_DIR"
# The report line comes AFTER the write, never before it: `created <path>` for a
# write that then failed is a report of work that did not happen.
copy_doc() { # <reference> <relative destination>
  local src="$REF_DIR/$1" dest="$ROOT_DIR/$2"
  if [ -f "$dest" ]; then emit keep "$2"; return 0; fi
  if [ "$DRY" != "1" ]; then
    cp "$src" "$dest" || refuse "$2" "could not write it"
    WROTE=1
  fi
  emit create "$2"
  [ "$2" = "$LAWS_REL" ] && LAWS_CREATED=1
  return 0
}
copy_doc laws.md           "$LAWS_REL"
copy_doc design-rulings.md docs/llm-orchestrator/DESIGN_RULINGS.md
copy_doc traps.md          docs/llm-orchestrator/TRAPS.md

# ---------- 2. AGENTS.md ------------------------------------------------------
STALE_NOTE=" (its ORCH:LAWS section is not the current block; it is a rule, so it changes only when the person asks for that)"
case "$AGENTS_ACTION" in
  keep)
    if [ "$A_STALE" = "1" ]; then emit keep AGENTS.md "$STALE_NOTE"; else emit keep AGENTS.md; fi
    ;;
  create)
    if [ "$DRY" != "1" ]; then
      { printf '# AGENTS.md\n\n'; cat "$BLOCK"; } > "$AGENTS_F" \
        || refuse AGENTS.md "could not write it"
      WROTE=1
    fi
    emit create AGENTS.md
    ;;
  append)
    if [ "$DRY" != "1" ]; then
      # One blank line before the block, and exactly one: a file that already
      # ends with a newline gets the separator, a file that does not gets its
      # terminator first.
      if [ -s "$AGENTS_F" ] && [ -n "$(tail -c 1 "$AGENTS_F")" ]; then printf '\n' >> "$AGENTS_F"; fi
      printf '\n' >> "$AGENTS_F" || refuse AGENTS.md "could not append the block"
      cat "$BLOCK" >> "$AGENTS_F" || refuse AGENTS.md "could not append the block"
      WROTE=1
    fi
    emit append AGENTS.md " (the ORCH:LAWS block)"
    ;;
esac

# ---------- 3. CLAUDE.md ------------------------------------------------------
# `@AGENTS.md` goes in as line 1. Line 1 of a file cannot be inside a code
# fence — a fence has to open on some earlier line — so insertion at the top is
# the one position that is always safe, and it is the position the import needs
# anyway. Every other byte is preserved: the rest of the file is appended
# untouched. Whether the import is already there was decided in the preflight,
# by a fixed-string comparison against LINE 1 — not by a search of the whole
# file, which counts a mention inside a code fence and a near-miss like
# `@AGENTSXmd` (the dot of a regex matches any character) as the real thing.
case "$CLAUDE_ACTION" in
  create)
    if [ "$DRY" != "1" ]; then
      { printf '@AGENTS.md\n\n'
        printf 'This project imports `AGENTS.md`, where its conventions and the cadence block live.\n'
      } > "$CLAUDE_F" || refuse CLAUDE.md "could not write it"
      WROTE=1
    fi
    emit create CLAUDE.md
    ;;
  keep)
    if [ "$C_STALE" = "1" ]; then emit keep CLAUDE.md "$STALE_NOTE"; else emit keep CLAUDE.md; fi
    ;;
  insert)
    if [ "$DRY" != "1" ]; then
      { printf '@AGENTS.md\n'; cat "$CLAUDE_F"; } > "$TMPD/claude.new" \
        && cat "$TMPD/claude.new" > "$CLAUDE_F" || refuse CLAUDE.md "could not insert the import"
      WROTE=1
    fi
    emit insert CLAUDE.md " (@AGENTS.md as line 1)"
    ;;
esac

# ---------- 4. cadence.json, LAST --------------------------------------------
CFG_F="$ROOT_DIR/$CFG_REL"
CFG_WRITE=0
if [ ! -f "$CFG_F" ]; then
  CFG_WRITE=1; CFG_VERB=create; CFG_SUFFIX=""
elif cmp -s "$CFG_NEW" "$CFG_F"; then
  CFG_VERB=keep; CFG_SUFFIX=""
else
  CFG_VERB=keep; CFG_SUFFIX=" (it differs from the one proposed; it is a rule file, so it changes only when the person asks for that)"
fi
if [ "$CFG_WRITE" = "1" ] && [ "$DRY" != "1" ]; then
  cp "$CFG_NEW" "$CFG_F" || refuse "$CFG_REL" "could not write it"
  WROTE=1
fi
emit "$CFG_VERB" "$CFG_REL" "$CFG_SUFFIX"

# ---------- 5. the old rule seal, when this project still has it --------------
# Only the pieces the old init installed: the manifest, the two files it wrote
# under .githooks/ and its six deny rules. A commit-msg hook that is not the
# cadence's stays, and so does anything else in .githooks/.
SEAL_FOUND=0
remove_old() { # <relative path>
  [ -f "$ROOT_DIR/$1" ] || [ -L "$ROOT_DIR/$1" ] || return 0
  if [ "$DRY" != "1" ]; then rm -f -- "$ROOT_DIR/$1" || refuse "$1" "could not remove it"; WROTE=1; fi
  emit remove "$1" " (the old rule seal)"
  SEAL_FOUND=1
}
remove_old "$LOCK_REL"
remove_old .githooks/orch-cadence-check.sh
if [ -f "$ROOT_DIR/.githooks/commit-msg" ] \
   && grep -qF 'orch-cadence-check.sh --commit-msg' "$ROOT_DIR/.githooks/commit-msg" 2>/dev/null; then
  remove_old .githooks/commit-msg
fi
[ "$DRY" = "1" ] || rmdir "$ROOT_DIR/.githooks" 2>/dev/null
if [ "$OLD_RULES_N" != "0" ]; then
  if [ "$DRY" != "1" ]; then
    UNSEAL=$("$PY" "$TMPD/unseal.py" "$SETTINGS_F" apply 2>/dev/null) || refuse "$SETTINGS_REL" "could not remove the old deny rules"
    WROTE=1
    # A settings file that held nothing but those rules was the old init's own.
    [ "$UNSEAL" = "EMPTY" ] && rm -f -- "$SETTINGS_F"
  fi
  emit clean "$SETTINGS_REL" " (-$OLD_RULES_N old cadence deny rules)"
  SEAL_FOUND=1
fi
[ -n "$SETTINGS_NOTE" ] && echo "$SETTINGS_NOTE"

if [ "$DRY" = "1" ]; then
  echo "(--dry-run: nothing above was written)"
  exit 0
fi

echo "execution evidence: configuration alone does not activate enforcement; hooks must be installed, enabled, loaded and trusted in the current harness"
echo "execution evidence activation: not verified by cadence-init; if hooks are inactive, verification remains an instruction, not an enforced result"
if [ -s "$TMPD/cfg.msg" ]; then
  cat "$TMPD/cfg.msg"
fi

# ---------- 6. the recipe -----------------------------------------------------
echo "next:"
STEP=0
if [ "$LAWS_CREATED" = "1" ]; then
  STEP=$((STEP+1)); echo "  $STEP. fill in every <PLACEHOLDER> in $LAWS_REL — it is a template until you do"
fi
if grep -qE 'LOCK\.sha256|cadence-ruling' "$ROOT_DIR/$LAWS_REL" "$AGENTS_F" "$CLAUDE_F" 2>/dev/null; then
  STEP=$((STEP+1)); echo "  $STEP. the rulebook or the marked block still describes the lock or the ruling command; ask for that text to be updated, as a numbered ruling"
fi
if [ "$IS_GIT" = "1" ]; then
  if [ "$(git -C "$ROOT_DIR" config core.hooksPath 2>/dev/null)" = ".githooks" ] && [ ! -d "$ROOT_DIR/.githooks" ]; then
    STEP=$((STEP+1)); echo "  $STEP. this clone still routes its hooks to the removed .githooks; un-route it: git config --unset core.hooksPath"
  fi
  STEP=$((STEP+1)); echo "  $STEP. commit what this run changed, by explicit path"
fi
[ "$STEP" = "0" ] && echo "  nothing"
exit 0
