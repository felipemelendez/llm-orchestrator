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
#   - a project that still has the old seal gets one line naming the owner's
#     command, and not one byte of the seal changes.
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

printf '\n%s== an old rule seal is named in one line and never touched ==%s\n' "$DIM" "$RESET"
O="$TMP/sealed"; mkrepo "$O"; mkdir -p "$O/docs/llm-orchestrator" "$O/.githooks" "$O/.claude"
printf 'deadbeef  x\n' > "$O/docs/llm-orchestrator/LOCK.sha256"
printf '#!/usr/bin/env bash\nexit 0\n' > "$O/.githooks/commit-msg"
printf '#!/usr/bin/env bash\nexit 0\n' > "$O/.githooks/orch-cadence-check.sh"
printf '{"permissions":{"deny":["Edit(docs/llm-orchestrator/LAWS.md)","Edit(.githooks/**)"]}}\n' > "$O/.claude/settings.json"
( cd "$O" && git config core.hooksPath .githooks )
SEAL_SHA=$( { cat "$O/docs/llm-orchestrator/LOCK.sha256" "$O/.githooks/commit-msg" "$O/.githooks/orch-cadence-check.sh" "$O/.claude/settings.json"; } | shasum -a 256 )
for mode in --dry-run ""; do
  # shellcheck disable=SC2086
  RC=$(run "$O" $mode)
  [[ "$RC" == "0" ]] && [[ "$(grep -c 'the old rule seal is still here' "$OUT")" == "1" ]] \
    && has "$OUT" "bash ~/.local/state/llm-orchestrator/last-ruling/run.sh \"$O\"" \
    && ok "a sealed project gets the one line naming the owner's command${mode:+ ($mode)}" || fail "sealed line${mode}" "rc=$RC $(cat "$OUT")"
done
NOW_SHA=$( { cat "$O/docs/llm-orchestrator/LOCK.sha256" "$O/.githooks/commit-msg" "$O/.githooks/orch-cadence-check.sh" "$O/.claude/settings.json"; } | shasum -a 256 )
[[ "$SEAL_SHA" == "$NOW_SHA" ]] && ok "the manifest, both hook files and the settings file are byte-identical" || fail "sealed untouched" "changed"
[[ "$(git -C "$O" config core.hooksPath)" == ".githooks" && ! -e "$O/.gitignore" ]] && ok "core.hooksPath and .gitignore are untouched" || fail "sealed config" ""
if grep -qE 'removed|cleaned|hooksPath' "$OUT"; then fail "sealed report" "$(cat "$OUT")"; else ok "the report removes nothing and names no hook routing"; fi
RC=$(run "$F")
if has "$OUT" "old rule seal"; then fail "unsealed line" "printed with no LOCK.sha256"; else ok "a project without the manifest gets no seal line"; fi

printf '\n%s== CLAUDE.md and AGENTS.md as one file is refused ==%s\n' "$DIM" "$RESET"
R="$TMP/samelink"; mkrepo "$R"; printf '# one\n' > "$R/AGENTS.md"; ln -s AGENTS.md "$R/CLAUDE.md"
refused "a CLAUDE.md that links to AGENTS.md is refused" "$R" "it and AGENTS.md are the same file"
R="$TMP/samehard"; mkrepo "$R"; printf '# one\n' > "$R/AGENTS.md"; ln "$R/AGENTS.md" "$R/CLAUDE.md"
refused "a CLAUDE.md hard-linked to AGENTS.md is refused" "$R" "it and AGENTS.md are the same file"

printf '\n%s== a write that cannot succeed is refused, never reported as done ==%s\n' "$DIM" "$RESET"
if [[ "$(id -u)" != "0" ]]; then
  W="$TMP/unwritable"; mkrepo "$W"; mkdir -p "$W/docs/llm-orchestrator"; chmod 500 "$W/docs/llm-orchestrator"
  refused "an unwritable docs/llm-orchestrator is refused" "$W" "refused docs/llm-orchestrator: it cannot be written to"
  chmod 700 "$W/docs/llm-orchestrator"
  W="$TMP/unwritable-agents"; mkrepo "$W"; printf '# A\n' > "$W/AGENTS.md"; chmod 400 "$W/AGENTS.md"
  refused "an unwritable AGENTS.md is refused" "$W" "refused AGENTS.md: it cannot be written to"
  W="$TMP/unwritable-claude"; mkrepo "$W"; printf '# C\n' > "$W/CLAUDE.md"; chmod 400 "$W/CLAUDE.md"
  refused "an unwritable CLAUDE.md is refused" "$W" "refused CLAUDE.md: it cannot be written to"
  W="$TMP/readonly-kept"; mkrepo "$W"; { printf '# A\n\n'; cat "$BLOCK"; } > "$W/AGENTS.md"; chmod 400 "$W/AGENTS.md"
  RC=$(run "$W"); [[ "$RC" == "0" ]] && has "$OUT" "kept AGENTS.md" && ok "a read-only AGENTS.md that is only kept does not refuse" || fail "readonly kept" "rc=$RC $(cat "$OUT")"
else
  ok "running as root — the unwritable probes are skipped"
fi

printf '\n%s== a target that is not a regular file is refused, FIFO included ==%s\n' "$DIM" "$RESET"
FIFOD="$TMP/fifoset"; mkrepo "$FIFOD"
if mkfifo "$FIFOD/AGENTS.md" 2>/dev/null; then
  bash "$INIT" --root "$FIFOD" > "$OUT" 2> "$ERR" &
  FPID=$!
  WAITED=0
  while kill -0 "$FPID" 2>/dev/null && [[ "$WAITED" -lt 50 ]]; do sleep 0.1; WAITED=$((WAITED+1)); done
  if kill -0 "$FPID" 2>/dev/null; then
    kill -9 "$FPID" 2>/dev/null
    { cat "$FIFOD/AGENTS.md" >/dev/null 2>&1 & }
    DPID=$!
    sleep 1
    kill -9 "$DPID" 2>/dev/null
    wait "$FPID" 2>/dev/null
    RC=124
  else
    wait "$FPID"; RC=$?
  fi
  [[ "$RC" == "1" ]] && ok "a FIFO at AGENTS.md exits 1 without hanging" || fail "fifo exit" "rc=$RC (124 = still running after 5s) out=$(cat "$OUT")"
  has "$OUT" 'refused AGENTS.md' && has "$OUT" 'special file' && ok "the refusal names the path and calls it a special file" || fail "fifo reason" "$(cat "$OUT")"
  [[ ! -f "$FIFOD/docs/llm-orchestrator/LAWS.md" && ! -f "$FIFOD/CLAUDE.md" ]] && has "$OUT" 'nothing was written' \
    && ok "nothing is written ahead of the FIFO refusal" || fail "fifo partial" "$(ls -R "$FIFOD" 2>/dev/null | tr '\n' ' ')"
else
  ok "mkfifo is unavailable here — the special-file probe is skipped"
fi

printf '\n%s== markers are counted; code fences around them are not read ==%s\n' "$DIM" "$RESET"
FP1="$TMP/fencedpair"; mkrepo "$FP1"
{ printf '# Agents\n\nWhat the cadence would add:\n\n'
  printf '```\n<!-- ORCH:LAWS:START -->\nsample laws\n<!-- ORCH:LAWS:END -->\n```\n\nTail.\n'; } > "$FP1/AGENTS.md"
BEFORE=$(sha "$FP1/AGENTS.md"); RC=$(run "$FP1")
[[ "$RC" == "0" && "$BEFORE" == "$(sha "$FP1/AGENTS.md")" ]] && has "$OUT" "kept AGENTS.md (its ORCH:LAWS section is not the current block" \
  && ok "a fenced sample pair is one section that differs: kept, named, byte-identical" || fail "fpair" "rc=$RC $(cat "$OUT")"
FP2="$TMP/fencedpair-claude"; mkrepo "$FP2"
{ printf '@AGENTS.md\n\n# Claude\n\n'; printf '```\n<!-- ORCH:LAWS:START -->\nsample laws\n<!-- ORCH:LAWS:END -->\n```\n'; } > "$FP2/CLAUDE.md"
BEFORE=$(sha "$FP2/CLAUDE.md"); RC=$(run "$FP2")
[[ "$RC" == "0" && "$BEFORE" == "$(sha "$FP2/CLAUDE.md")" ]] && has "$OUT" "kept CLAUDE.md (its ORCH:LAWS section is not the current block" \
  && ok "the same shape in CLAUDE.md is kept and named" || fail "fpair2" "rc=$RC $(cat "$OUT")"
FP3="$TMP/livepair-plus-fenced"; mkrepo "$FP3"
{ printf '# Agents\n\n<!-- ORCH:LAWS:START -->\nthe laws\n<!-- ORCH:LAWS:END -->\n\nFor reference, the shape:\n\n'
  printf '```\n<!-- ORCH:LAWS:START -->\nsample\n<!-- ORCH:LAWS:END -->\n```\n'; } > "$FP3/AGENTS.md"
refused "a live pair plus a fenced sample is a duplicate marker" "$FP3" "duplicate marker"
FP4="$TMP/livepair-plain"; mkrepo "$FP4"
{ printf '# Agents\n\n'; cat "$BLOCK"; } > "$FP4/AGENTS.md"
BEFORE=$(sha "$FP4/AGENTS.md"); RC=$(run "$FP4")
[[ "$RC" == "0" && "$BEFORE" == "$(sha "$FP4/AGENTS.md")" ]] && grep -qx 'kept AGENTS.md' "$OUT" \
  && ok "the exact block with no fence is kept with no note" || fail "fpair4" "rc=$RC $(cat "$OUT")"
FP6="$TMP/fenced-exact"; mkrepo "$FP6"
{ printf '# Agents\n\n```\n'; cat "$BLOCK"; printf '```\n'; } > "$FP6/AGENTS.md"
RC=$(run "$FP6"); [[ "$RC" == "0" ]] && grep -qx 'kept AGENTS.md' "$OUT" && ok "a fence around the exact block is kept (the fence lines fall outside the pair)" || fail "fpair6" "rc=$RC $(cat "$OUT")"
FP5="$TMP/fenced-start-only"; mkrepo "$FP5"
{ printf '# Agents\n\nThe block opens with:\n\n'; printf '```\n<!-- ORCH:LAWS:START -->\n```\n\nTail.\n'; } > "$FP5/AGENTS.md"
refused "a fenced lone start marker is unterminated" "$FP5" "unterminated section"
FP7="$TMP/strayend"; mkrepo "$FP7"
{ printf '# Agents\n\n'; cat "$BLOCK"; printf '\n<!-- ORCH:LAWS:END -->\n'; } > "$FP7/AGENTS.md"
RC=$(run "$FP7"); [[ "$RC" == "0" ]] && ok "a stray second end marker is not a duplicate" || fail "strayend" "rc=$RC $(cat "$OUT")"
for variant in indent blank; do
  FV="$TMP/variant-$variant"; mkrepo "$FV"
  case "$variant" in
    indent) sed 's/^/    /' "$BLOCK" > "$FV/AGENTS.md" ;;
    blank)  awk 'NR==3{print ""} {print}' "$BLOCK" > "$FV/AGENTS.md" ;;
  esac
  RC=$(run "$FV"); has "$OUT" "kept AGENTS.md (its ORCH:LAWS section is not the current block" \
    && ok "the block with an $variant change differs and is named" || fail "variant $variant" "rc=$RC $(cat "$OUT")"
done

printf '\n%s== the command file'"'"'s steps 3 and 4 work as separate commands ==%s\n' "$DIM" "$RESET"
CMDF="${ROOT}/commands/cadence-init.md"
block() { awk -v h="$1" 'index($0, h) == 1 {f = 1; next} f && /^```bash$/ {b = 1; next} b && /^```$/ {exit} b {print}' "$CMDF"; }
S34="$TMP/steps34"; mkdir -p "$S34/cad"
printf 'printf "%%s\\n" "$@" > "%s/args"\n' "$S34" > "$S34/cad/cadence-init.sh"
CFGPATH="$(cd "$S34" && ROOT="$S34" CAD="$S34/cad" bash -c "$(block '### 3.')" 2>/dev/null | tail -1)"
STEP4="$(block '### 4.')"; STEP4="${STEP4//<the path step 3 printed>/$CFGPATH}"
(cd "$S34" && ROOT="$S34" CAD="$S34/cad" bash -c "$STEP4" >/dev/null 2>&1)
GOT="$(awk 'p {print; exit} $0 == "--config" {p = 1}' "$S34/args" 2>/dev/null)"
[[ -n "$GOT" && -f "$GOT" && "$GOT" == "$CFGPATH" ]] && ok "step 4 hands the init the file step 3 wrote" \
  || fail "steps 3-4" "step 3 printed '${CFGPATH}', step 4 passed --config '${GOT}'"
[[ -n "$CFGPATH" ]] && rm -f "$CFGPATH"

printf '\n%s== without python3 a verbatim config must already be right ==%s\n' "$DIM" "$RESET"
NP="$TMP/nopy"; mkrepo "$NP"; printf '{"schema": 1, "enabled": true, "workflow": "proportional"}\n' > "$TMP/np.json"
RC=$(ORCH_CADENCE_PYTHON="$TMP/no-such-python" run "$NP" --config "$TMP/np.json")
[[ "$RC" == "0" ]] && cmp -s "$TMP/np.json" "$NP/docs/llm-orchestrator/cadence.json" && ok "no python3: the config is copied verbatim" || fail "nopy" "rc=$RC $(cat "$OUT")"
NP2="$TMP/nopy2"; mkrepo "$NP2"; printf '{"schema": 1, "enabled": false, "workflow": "proportional"}\n' > "$TMP/np2.json"
RC=$(ORCH_CADENCE_PYTHON="$TMP/no-such-python" run "$NP2" --config "$TMP/np2.json")
[[ "$RC" == "1" ]] && has "$OUT" 'must already carry "enabled": true' && ok "no python3: a config that is off is refused" || fail "nopy2" "rc=$RC $(cat "$OUT")"

printf '\n%s== the command file describes this script ==%s\n' "$DIM" "$RESET"
CMD="${ROOT}/commands/cadence-init.md"
if grep -qE -- '--lock|ruling\.sh|--audit|armed|git config core\.hooksPath \.githooks' "$CMD"; then
  fail "command file" "$(grep -nE -- '--lock|ruling\.sh|--audit|armed|git config core\.hooksPath \.githooks' "$CMD" | head -3)"
else ok "the command file names no lock, ruling command or hook routing"; fi
has "$CMD" "is kept too, and the report says so" && has "$CMD" "changes nothing about the seal" && ok "the command file names the differing-block note and the seal line" || fail "command file cleanup" ""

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
