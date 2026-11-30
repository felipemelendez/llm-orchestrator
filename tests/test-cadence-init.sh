#!/usr/bin/env bash
# Tests for skills/cadence/scripts/cadence-init.sh — the project-scoped writes.
#
# What this suite pins:
#   - init never overwrites LAWS.md, its companions or cadence.json; AGENTS.md
#     is appended to and CLAUDE.md gains `@AGENTS.md` as line 1, every other
#     byte kept; the block never lands inside an unclosed code fence;
#   - a marked ORCH:LAWS section that is not the current block is kept and
#     named (it is a rule; the person asks for the change); malformed markers
#     are refused;
#   - every refusal is a preflight (nothing written);
#   - no rule seal is installed: no manifest, no deny rules, no git hooks, no
#     `git config`;
#   - a project that still has the old seal loses exactly the pieces the old
#     init installed, and nothing else.
#
# Bash 3.2 compatible. Never touches the real HOME; every fixture is a
# `mktemp -d` repo.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INIT="${ROOT}/skills/cadence/scripts/cadence-init.sh"
REFS="${ROOT}/skills/cadence/references"
# The block the init compares against: it prefers the skill's own copy under
# references/ when the installers ship one, and falls back to the template —
# the same order cadence-init.sh resolves, so the "compared against" pins name
# the file the script actually read.
BLOCK="${ROOT}/skills/cadence/references/global-block.md"
[[ -f "$BLOCK" ]] || BLOCK="${ROOT}/templates/cadence-global-block.md"

if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi
PASS=0; FAIL=0; FAILED=()
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED+=("$1"); }

skip_suite() { # <suite-name> <reason>
  if [[ "${ORCH_REQUIRE_DEPS:-0}" == "1" ]]; then
    printf '%sFAIL: %s — %s (ORCH_REQUIRE_DEPS=1)%s\n' "$RED" "$1" "$2" "$RESET"
    exit 1
  fi
  printf '%sSKIP: %s (%s)%s\n' "$DIM" "$1" "$2" "$RESET"
  exit 0
}

command -v git >/dev/null 2>&1 || skip_suite test-cadence-init 'git unavailable'
command -v python3 >/dev/null 2>&1 || skip_suite test-cadence-init 'python3 unavailable'
if [[ ! -f "$INIT" ]]; then
  printf '%s✗%s missing script: %s\n' "$RED" "$RESET" "$INIT"
  printf '%sFAIL: test-cadence-init — 0 passed, 1 failed.%s\n' "$RED" "$RESET"; exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# The operator's own home must not decide this suite's outcome, and this suite
# must never write to it.
REAL_HOME="$HOME"
REAL_HOME_SHA=""
[[ -f "$REAL_HOME/.claude/settings.json" ]] && REAL_HOME_SHA="$(shasum -a 256 "$REAL_HOME/.claude/settings.json" 2>/dev/null | awk '{print $1}')"
export HOME="$TMP/home"; mkdir -p "$HOME/.claude"
export GIT_CONFIG_NOSYSTEM=1
GIT_ID=(-c user.email=cadence@test -c user.name=cadence)
unset ORCH_CADENCE_PYTHON

OUT="$TMP/out.txt"; ERR="$TMP/err.txt"

run() { # run <root> <args...> -> stdout in $OUT, stderr in $ERR, echoes rc
  local p="$1"; shift
  bash "$INIT" --root "$p" "$@" > "$OUT" 2> "$ERR"; echo $?
}
has()  { grep -qF -- "$2" "$1"; }
hasre(){ grep -qE -- "$2" "$1"; }
sha()  { shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'; }
mtime(){ stat -f '%Fm' "$1" 2>/dev/null || stat -c '%.9Y' "$1" 2>/dev/null; }
# The line number of the first line of $OUT containing <string>, or empty.
lineof(){ grep -nF -- "$2" "$1" 2>/dev/null | head -1 | cut -d: -f1; }
tree_sha() { # every regular file under <dir>, path + content, one digest
  ( cd "$1" && find . -type f ! -path './.git/*' -print0 | sort -z \
      | xargs -0 shasum -a 256 2>/dev/null | shasum -a 256 | awk '{print $1}' )
}
mkproj() { mkdir -p "$1"; }
mkrepo() { mkdir -p "$1"; ( cd "$1" && git init -q . ) >/dev/null 2>&1; }

SEC_START='<!-- ORCH:LAWS:START -->'
SEC_END='<!-- ORCH:LAWS:END -->'

printf '\n%s== a fresh project gets the rulebook, the block, the import and the config ==%s\n' "$DIM" "$RESET"
F="$TMP/fresh"; mkrepo "$F"
RC=$(run "$F")
[[ "$RC" == "0" ]] && ok "a fresh project initializes at exit 0" || fail "fresh exit" "rc=$RC out=$(cat "$OUT") err=$(cat "$ERR")"
MISSING=""
for f in docs/llm-orchestrator/LAWS.md docs/llm-orchestrator/DESIGN_RULINGS.md \
         docs/llm-orchestrator/TRAPS.md docs/llm-orchestrator/cadence.json AGENTS.md CLAUDE.md; do
  [[ -f "$F/$f" ]] || MISSING="$MISSING $f"
done
[[ -z "$MISSING" ]] && ok "every file of the cadence exists after one run" || fail "fresh files" "missing:$MISSING"
EXTRA=""
for f in docs/llm-orchestrator/LOCK.sha256 .claude/settings.json .githooks .gitignore; do
  [[ -e "$F/$f" ]] && EXTRA="$EXTRA $f"
done
[[ -z "$EXTRA" ]] && ok "no seal is installed: no manifest, no deny rules, no git hooks" || fail "fresh seal" "present:$EXTRA"
[[ -z "$(git -C "$F" config core.hooksPath 2>/dev/null)" ]] && ok "git config is never touched" || fail "fresh hooksPath" "set"
[[ "$(head -1 "$F/CLAUDE.md")" == "@AGENTS.md" ]] && ok "CLAUDE.md imports AGENTS.md on line 1" || fail "fresh import" "$(head -1 "$F/CLAUDE.md")"
sed -n "/$SEC_START/,/$SEC_END/p" "$F/AGENTS.md" | cmp -s - "$BLOCK" && ok "AGENTS.md carries the shipped block" || fail "fresh block" "differs"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d["enabled"] is True and d["workflow"]=="proportional" and "lock_extra" not in d else 1)' "$F/docs/llm-orchestrator/cadence.json" \
  && ok "cadence.json is enabled, proportional, and has no lock_extra" || fail "fresh config" "$(cat "$F/docs/llm-orchestrator/cadence.json")"
if grep -qiE 'lock|ruling\.sh|hooksPath|deny' "$OUT"; then fail "fresh report" "$(grep -iE 'lock|ruling\.sh|hooksPath|deny' "$OUT" | head -3)"; else ok "the report mentions no lock, hook routing or deny rule"; fi
has "$OUT" "fill in every <PLACEHOLDER>" && has "$OUT" "commit what this run changed, by explicit path" \
  && ok "the recipe is: fill the placeholders, commit" || fail "fresh recipe" "$(cat "$OUT")"

printf '\n%s== the second run changes nothing ==%s\n' "$DIM" "$RESET"
BEFORE=$(tree_sha "$F"); RC=$(run "$F"); AFTER=$(tree_sha "$F")
[[ "$RC" == "0" && "$BEFORE" == "$AFTER" ]] && ok "a re-run leaves every byte as it was" || fail "idempotent" "rc=$RC"
if grep -qE '^(created|removed|cleaned|appended|inserted) ' "$OUT"; then fail "idempotent report" "$(cat "$OUT")"; else ok "every path line of the re-run is kept"; fi

printf '\n%s== existing files keep their bytes ==%s\n' "$DIM" "$RESET"
E="$TMP/existing"; mkrepo "$E"
printf '# Mine\n\nline two\n' > "$E/CLAUDE.md"; printf '# Agents\n\nhouse rules\n' > "$E/AGENTS.md"
mkdir -p "$E/docs/llm-orchestrator"; printf 'MY LAWS\n' > "$E/docs/llm-orchestrator/LAWS.md"
RC=$(run "$E" --adopt)
[[ "$RC" == "0" ]] && ok "an existing project initializes" || fail "existing exit" "rc=$RC $(cat "$OUT")"
[[ "$(cat "$E/docs/llm-orchestrator/LAWS.md")" == "MY LAWS" ]] && ok "an existing LAWS.md is kept" || fail "laws kept" ""
[[ "$(head -1 "$E/CLAUDE.md")" == "@AGENTS.md" && "$(tail -n +2 "$E/CLAUDE.md")" == "$(printf '# Mine\n\nline two')" ]] \
  && ok "CLAUDE.md gains the import as line 1 and keeps the rest" || fail "claude insert" "$(cat "$E/CLAUDE.md")"
[[ "$(head -3 "$E/AGENTS.md")" == "$(printf '# Agents\n\nhouse rules')" ]] && grep -qF "$SEC_START" "$E/AGENTS.md" \
  && ok "AGENTS.md is appended to, never rewritten" || fail "agents append" ""
if has "$OUT" "PLACEHOLDER"; then fail "adopt recipe" "names placeholders for laws it did not write"; else ok "--adopt over existing laws drops the placeholder step"; fi

printf '\n%s== refusals are a preflight: nothing is written ==%s\n' "$DIM" "$RESET"
refused() { # <label> <root> <needle> [args...]
  local label="$1" root="$2" needle="$3" before rc; shift 3
  before=$(tree_sha "$root"); rc=$(run "$root" "$@")
  if [[ "$rc" == "1" ]] && has "$OUT" "$needle" && has "$OUT" "nothing was written" && [[ "$(tree_sha "$root")" == "$before" ]]; then
    ok "$label"; else fail "$label" "rc=$rc out=$(cat "$OUT")"; fi
}
R="$TMP/fence"; mkrepo "$R"; printf '# A\n\n```\nopen\n' > "$R/AGENTS.md"
refused "an unclosed fence in AGENTS.md is refused" "$R" "code fence is never closed"
R="$TMP/tilde"; mkrepo "$R"; printf '# A\n\n~~~\nopen\n' > "$R/AGENTS.md"
refused "a tilde fence counts as a fence" "$R" "code fence is never closed"
R="$TMP/dup"; mkrepo "$R"; { cat "$BLOCK"; cat "$BLOCK"; } > "$R/AGENTS.md"
refused "a second ORCH:LAWS pair is refused" "$R" "duplicate marker"
R="$TMP/unterm"; mkrepo "$R"; printf '%s\ntext\n' "$SEC_START" > "$R/AGENTS.md"
refused "a section with no end marker is refused" "$R" "unterminated section"
R="$TMP/orphan"; mkrepo "$R"; printf 'text\n%s\n' "$SEC_END" > "$R/CLAUDE.md"
refused "an end marker with no start is refused" "$R" "orphan end marker"
R="$TMP/dirat"; mkrepo "$R"; mkdir -p "$R/docs/llm-orchestrator/LAWS.md"
refused "a directory sitting at a target path is refused" "$R" "a directory is sitting at that path"
R="$TMP/link"; mkrepo "$R"; mkdir -p "$TMP/outside"; ln -s "$TMP/outside" "$R/docs"
refused "a link that leaves the project is refused" "$R" "a link that leaves the project"
[[ -z "$(ls -A "$TMP/outside")" ]] && ok "nothing was written through the link" || fail "link write" "$(ls -A "$TMP/outside")"
R="$TMP/badwf"; mkrepo "$R"; printf '{"schema":1,"enabled":true,"workflow":"legacy"}\n' > "$TMP/badwf.json"
refused "a config without workflow proportional is refused" "$R" 'needs "workflow": "proportional"' --config "$TMP/badwf.json"
if grep -qE 'ruling|armed' "$OUT"; then fail "workflow wording" "$(cat "$OUT")"; else ok "the workflow refusal names no ruling command"; fi
RC=$(run "$TMP/does-not-exist")
[[ "$RC" == "1" ]] && has "$OUT" "no such directory" && [[ ! -e "$TMP/does-not-exist" ]] && ok "--root must name a directory that exists" || fail "root" "rc=$RC"

printf '\n%s== --dry-run writes nothing; --config is what lands ==%s\n' "$DIM" "$RESET"
D="$TMP/dry"; mkrepo "$D"; BEFORE=$(tree_sha "$D"); RC=$(run "$D" --dry-run)
[[ "$RC" == "0" && "$(tree_sha "$D")" == "$BEFORE" ]] && has "$OUT" "would create AGENTS.md" && ok "--dry-run prints the plan and writes nothing" || fail "dry" "rc=$RC $(cat "$OUT")"
G="$TMP/cfg"; mkrepo "$G"
cat > "$TMP/confirmed.json" <<'JSON'
{ "schema": 9, "enabled": false, "workflow": "proportional", "scratch_dir": "docs/scratch",
  "runner": { "profile": "pytest", "test_cmd": "python3 -m pytest -q" } }
JSON
RC=$(run "$G" --config "$TMP/confirmed.json")
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if (d["schema"],d["enabled"],d["scratch_dir"])==(1,True,"docs/scratch") else 1)' "$G/docs/llm-orchestrator/cadence.json" \
  && ok "--config lands with schema and enabled forced" || fail "config" "rc=$RC"
printf '{"schema":1,"enabled":true,"workflow":"proportional","scratch_dir":"other"}\n' > "$TMP/other.json"
BEFORE=$(sha "$G/docs/llm-orchestrator/cadence.json"); RC=$(run "$G" --config "$TMP/other.json")
[[ "$(sha "$G/docs/llm-orchestrator/cadence.json")" == "$BEFORE" ]] && has "$OUT" "it is a rule file" \
  && ok "an existing cadence.json is never replaced by a re-run" || fail "config kept" "$(cat "$OUT")"

printf '\n%s== a marked section that is not the current block is kept, and named ==%s\n' "$DIM" "$RESET"
S="$TMP/stale"; mkrepo "$S"
{ printf '# Agents\n\nabove\n\n'; printf '%s\n## The cadence\n\n- old seal bullet: LOCK.sha256\n%s\n' "$SEC_START" "$SEC_END"; printf '\nbelow\n'; } > "$S/AGENTS.md"
BEFORE=$(sha "$S/AGENTS.md"); RC=$(run "$S")
[[ "$RC" == "0" && "$(sha "$S/AGENTS.md")" == "$BEFORE" ]] && ok "a section that differs is not rewritten" || fail "stale kept" "rc=$RC $(cat "$OUT")"
has "$OUT" "kept AGENTS.md (its ORCH:LAWS section is not the current block" && ok "the report names the differing section" || fail "stale note" "$(cat "$OUT")"
has "$OUT" "still describes the lock or the ruling command" && ok "the recipe says the block still describes the seal" || fail "stale recipe" "$(cat "$OUT")"
C="$TMP/stale-claude"; mkrepo "$C"
{ printf '@AGENTS.md\n\n'; printf '%s\nold\n%s\n' "$SEC_START" "$SEC_END"; } > "$C/CLAUDE.md"
BEFORE=$(sha "$C/CLAUDE.md"); RC=$(run "$C")
[[ "$(sha "$C/CLAUDE.md")" == "$BEFORE" ]] && has "$OUT" "kept CLAUDE.md (its ORCH:LAWS section is not the current block" \
  && ok "the content rule runs on CLAUDE.md too" || fail "stale claude" "$(cat "$OUT")"
K="$TMP/crlf"; mkrepo "$K"; sed 's/$/\r/' "$BLOCK" > "$K/AGENTS.md"; BEFORE=$(sha "$K/AGENTS.md")
RC=$(run "$K")
[[ "$(sha "$K/AGENTS.md")" == "$BEFORE" ]] && has "$OUT" "kept AGENTS.md" && ok "the exact block with CRLF endings is kept" || fail "crlf" "$(cat "$OUT")"

printf '\n%s== a root that is not a git repository works ==%s\n' "$DIM" "$RESET"
N="$TMP/nogit"; mkproj "$N"; RC=$(run "$N")
[[ "$RC" == "0" && -f "$N/docs/llm-orchestrator/cadence.json" ]] && ok "no git, same files" || fail "nogit" "rc=$RC $(cat "$OUT")"
if has "$OUT" "commit what this run changed"; then fail "nogit recipe" "names a commit"; else ok "no commit step outside a repository"; fi

printf '\n%s== an old rule seal is removed, and only what the old init installed ==%s\n' "$DIM" "$RESET"
old_seal() { # <root> — what a pre-removal init left behind
  mkrepo "$1"; mkdir -p "$1/docs/llm-orchestrator" "$1/.githooks" "$1/.claude"
  printf '# THE LAWS\n\nThis file is what the cadence lock protects (LOCK.sha256).\n`Ruling 1 (2026-01-01, Ana): setup.`\n' > "$1/docs/llm-orchestrator/LAWS.md"
  printf '{"schema":1,"enabled":true,"workflow":"proportional"}\n' > "$1/docs/llm-orchestrator/cadence.json"
  printf 'deadbeef  x\n' > "$1/docs/llm-orchestrator/LOCK.sha256"
  printf '#!/usr/bin/env bash\nbash .githooks/orch-cadence-check.sh --commit-msg "$1"\n' > "$1/.githooks/commit-msg"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$1/.githooks/orch-cadence-check.sh"
  python3 - "$1/.claude/settings.json" "${2:-}" <<'PY'
import json, sys
deny = ["Edit(docs/llm-orchestrator/LAWS.md)", "Edit(docs/llm-orchestrator/cadence.json)",
        "Edit(docs/llm-orchestrator/LOCK.sha256)", "Edit(.claude/settings.json)",
        "Edit(.githooks/**)", "Bash(*cadence-" + "ruling.sh*)"]
d = {"permissions": {"deny": deny}}
if sys.argv[2] == "own":
    d["permissions"]["deny"].insert(2, "Read(./.env)")
    d["env"] = {"KEEP": "1"}
json.dump(d, open(sys.argv[1], "w"), indent=2)
PY
  ( cd "$1" && git config core.hooksPath .githooks )
}
O="$TMP/old-own"; old_seal "$O" own
printf '#!/bin/sh\nexit 0\n' > "$O/.githooks/pre-push"
RC=$(run "$O" --dry-run)
[[ "$RC" == "0" && -f "$O/docs/llm-orchestrator/LOCK.sha256" && -f "$O/.githooks/commit-msg" ]] && has "$OUT" "would remove docs/llm-orchestrator/LOCK.sha256" \
  && ok "--dry-run names the removals and removes nothing" || fail "old dry" "$(cat "$OUT")"
LAWS_SHA=$(sha "$O/docs/llm-orchestrator/LAWS.md"); RC=$(run "$O")
[[ "$RC" == "0" ]] && ok "init over an old seal exits 0" || fail "old rc" "rc=$RC $(cat "$OUT")"
[[ ! -e "$O/docs/llm-orchestrator/LOCK.sha256" && ! -e "$O/.githooks/commit-msg" && ! -e "$O/.githooks/orch-cadence-check.sh" ]] \
  && ok "the manifest and the two cadence hook files are removed" || fail "old removed" "$(ls -A "$O/.githooks" "$O/docs/llm-orchestrator")"
[[ -f "$O/.githooks/pre-push" ]] && ok "an unrelated hook stays" || fail "old pre-push" "gone"
python3 - "$O/.claude/settings.json" <<'PY' && ok "the six cadence deny rules go; the project's own rule and keys stay" || fail "old settings" "$(cat "$O/.claude/settings.json")"
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if d == {"permissions": {"deny": ["Read(./.env)"]}, "env": {"KEEP": "1"}} else 1)
PY
[[ "$(sha "$O/docs/llm-orchestrator/LAWS.md")" == "$LAWS_SHA" ]] && ok "LAWS.md is not rewritten" || fail "old laws" "changed"
has "$OUT" "still describes the lock or the ruling command" && ok "the recipe says LAWS.md still describes the seal" || fail "old laws note" "$(cat "$OUT")"
[[ "$(git -C "$O" config core.hooksPath)" == ".githooks" ]] && ok "core.hooksPath is left alone" || fail "old hooksPath" ""
if has "$OUT" "git config --unset core.hooksPath"; then fail "old unroute" "printed with a hook still living there"; else ok "no un-route line while another hook lives there"; fi

O2="$TMP/old-only"; old_seal "$O2"
RC=$(run "$O2")
[[ ! -e "$O2/.githooks" ]] && ok "an emptied .githooks is removed" || fail "old2 dir" "$(ls -A "$O2/.githooks")"
[[ ! -e "$O2/.claude/settings.json" ]] && ok "a settings file that held only those rules is removed" || fail "old2 settings" "$(cat "$O2/.claude/settings.json")"
has "$OUT" "git config --unset core.hooksPath" && [[ "$(git -C "$O2" config core.hooksPath)" == ".githooks" ]] \
  && ok "the un-route line is printed, never run" || fail "old2 unroute" "$(cat "$OUT")"
BEFORE=$(tree_sha "$O2"); RC=$(run "$O2")
[[ "$(tree_sha "$O2")" == "$BEFORE" ]] && ok "a run after the cleanup changes nothing" || fail "old2 again" "$(cat "$OUT")"

O3="$TMP/old-foreign"; old_seal "$O3"
printf '#!/bin/sh\n# the project'"'"'s own hook\nexit 0\n' > "$O3/.githooks/commit-msg"
RC=$(run "$O3")
[[ -f "$O3/.githooks/commit-msg" && ! -e "$O3/.githooks/orch-cadence-check.sh" ]] && ok "a commit-msg hook that is not the cadence's stays" || fail "old3" "$(ls -A "$O3/.githooks")"

O4="$TMP/old-nopy"; old_seal "$O4"
RC=$(ORCH_CADENCE_PYTHON="$TMP/no-such-python" run "$O4" --config "$O4/docs/llm-orchestrator/cadence.json")
[[ "$RC" == "0" ]] && has "$OUT" "python3 is needed to remove them" && grep -qF 'Edit(.githooks/**)' "$O4/.claude/settings.json" \
  && ok "without python3 the old deny rules are left, with a note" || fail "old nopy" "rc=$RC $(cat "$OUT")"

printf '\n%s== the command file describes this script ==%s\n' "$DIM" "$RESET"
CMD="${ROOT}/commands/cadence-init.md"
if grep -qE -- '--lock|ruling\.sh|--audit|armed|git config core\.hooksPath \.githooks' "$CMD"; then
  fail "command file" "$(grep -nE -- '--lock|ruling\.sh|--audit|armed|git config core\.hooksPath \.githooks' "$CMD" | head -3)"
else ok "the command file names no lock, ruling command or hook routing"; fi
has "$CMD" "is kept too, and the report says so" && has "$CMD" "LOCK.sha256" && ok "the command file names the differing-block note and the old-seal cleanup" || fail "command file cleanup" ""

printf '\n%s== the real HOME is never written ==%s\n' "$DIM" "$RESET"
NOW_SHA=""
[[ -f "$REAL_HOME/.claude/settings.json" ]] && NOW_SHA="$(shasum -a 256 "$REAL_HOME/.claude/settings.json" 2>/dev/null | awk '{print $1}')"
[[ "$REAL_HOME_SHA" == "$NOW_SHA" ]] && ok "the operator's ~/.claude/settings.json is byte-identical after the suite" || fail "real HOME touched" "$REAL_HOME_SHA -> $NOW_SHA"

printf '\n'
if (( FAIL == 0 )); then
  printf '%sPASS: test-cadence-init%s (%d checks)\n' "$GREEN" "$RESET" "$PASS"; exit 0
else
  printf '%sFAIL: test-cadence-init — %d passed, %d failed.%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
  for c in "${FAILED[@]}"; do printf '  - %s\n' "$c"; done; exit 1
fi
