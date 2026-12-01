#!/usr/bin/env bash
# LLM Orchestrator smoke test.
#
# Runs every check that can pass without a live Claude Code session:
#   - Structural: install --check, validate-skills
#   - Hooks: SessionStart, UserPromptSubmit, PreToolUse guard, SubagentStop, Stop
#   - Portable lock under concurrent load (no flock dependency)
#   - /remember section classifier on canonical facts
#   - --copy install: every required file lands, settings.json is valid JSON
#   - Memory: SessionStart loads using-orchestrator skill only (user facts in CLAUDE.md)
#
# Bash 3.2 compatible (works on stock macOS).
# Usage:  ./tests/smoke.sh            run everything
#         ./tests/smoke.sh --quiet    only print failures + summary
#         ./tests/smoke.sh --section <name>   run a single section
#
# Exit codes: 0 = all green, 1 = at least one failure.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
QUIET=0
SECTION=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --quiet) QUIET=1; shift ;;
    --section) SECTION="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,/^$/p' "$0" | sed 's/^# \?//'
      exit 0 ;;
    *) echo "unknown flag: $1" >&2; exit 2 ;;
  esac
done

PASS=0
FAIL=0
SKIP=0
FAILED_CHECKS=()

# ANSI for terminals, plain for pipes/CI
if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi

ok()   { (( QUIET )) || printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
# A check that could not run is neither a pass nor a failure. Counting it as a
# pass would make the total claim coverage the run does not have.
skipped() { (( QUIET )) || printf '  %s~%s %s\n' "$DIM" "$RESET" "$1"; SKIP=$((SKIP+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED_CHECKS+=("$1"); }
section() { (( QUIET )) || printf '\n%s== %s ==%s\n' "$DIM" "$1" "$RESET"; }

# `check NAME CMD`: run CMD silently; ok/fail based on exit code
check() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$name"
  else fail "$name" "command: $*"; fi
}

# `check_out NAME EXPECTED CMD`: run CMD, ok if stdout contains EXPECTED
# On ANY failure the captured output is printed (last 40 lines), not discarded.
# Discarding it meant a red CI run named the broken suite and nothing else —
# the log could not say WHY, so every remote failure cost a blind round-trip.
check_out() {
  local name="$1" expected="$2"; shift 2
  local out
  if ! out=$("$@" 2>&1); then
    fail "$name" "command failed: $*"
    printf '%s\n' "$out" | tail -40 | sed 's/^/      | /'
    return
  fi
  if printf '%s' "$out" | grep -qF -- "$expected"; then ok "$name"
  else
    fail "$name" "expected '$expected' in output"
    printf '%s\n' "$out" | tail -40 | sed 's/^/      | /'
  fi
}

# `check_suite NAME EXPECTED CMD`: like check_out, but a sub-suite that reports
# `SKIP:` is counted as skipped rather than passed or failed.
#
# Six suites used to print `PASS: <name> (skipped — python3 unavailable)` and
# this file greps the `PASS:` prefix, so a missing dependency read as green —
# in exactly the environment where orch-json.sh degrades and the guards are
# weakest. They now print `SKIP:`; this helper is the reporting half of that.
check_suite() {
  local name="$1" expected="$2"; shift 2
  local out
  if ! out=$("$@" 2>&1); then
    fail "$name" "command failed: $*"
    printf '%s\n' "$out" | tail -40 | sed 's/^/      | /'
    return
  fi
  if printf '%s' "$out" | grep -q '^SKIP:'; then
    skipped "$name — $(printf '%s' "$out" | grep -m1 '^SKIP:' | sed 's/^SKIP: //')"
  elif printf '%s' "$out" | grep -qF -- "$expected"; then
    ok "$name"
  else
    fail "$name" "expected '$expected' in output"
    printf '%s\n' "$out" | tail -40 | sed 's/^/      | /'
  fi
}

# Conditional section gate
should_run() { [[ -z "$SECTION" || "$SECTION" == "$1" ]]; }

# Per-run scratch root. Fixed /tmp paths were shared by every concurrent run, so
# one run's `rm -rf` wiped another's fixtures mid-suite.
export SMOKE_TMP   # exported: some checks run inside `bash -c` subshells
SMOKE_TMP=$(mktemp -d)
cleanup() { rm -rf "$SMOKE_TMP" 2>/dev/null || true; }
trap cleanup EXIT

# ------------------------------------------------------------
# 1. Structural checks (delegate to existing scripts)
# ------------------------------------------------------------
if should_run structural; then
  section "Structural"
  # tests/test-hook-latency.sh is not repeated here. It measures time, so run a
  # second time inside this suite on a busy machine it failed for the machine,
  # not the hooks. run-all.sh and CI run it once, on its own.
  check_out "install --check passes" "OK" "${ROOT}/scripts/install.sh" --check
  check_out "validate-skills passes" "OK:" "${ROOT}/tests/validate-skills.sh"
  check_out "installer + packaging contract tests pass" "PASS: test-install" \
            bash "${ROOT}/tests/test-install.sh"
  check_out "lib-resolution contract tests pass" "PASS: test-lib-resolution" \
            bash "${ROOT}/tests/test-lib-resolution.sh"
  check_out "research-classifier curated examples pass" "classifier checks passed" \
            "${ROOT}/tests/test-research-classifier.sh"
  check_out "research-brief + orch-researcher contract pass" "All 47 brief/agent checks passed" \
            "${ROOT}/tests/test-research-brief.sh"
  check_out "protocol hook e2e tests pass" "checks passed" \
            bash "${ROOT}/tests/test-protocol-hooks.sh"
  check_out "detect toolchain + cache tests pass" "All 48 detect checks passed" \
            bash "${ROOT}/tests/test-detect.sh"
  check_out "handoff smoke tests pass" "PASS: smoke-handoff" \
            bash "${ROOT}/tests/handoff/smoke-handoff.sh"
  check_out "handoff nudge/floor tests pass" "PASS: test-token-floor" \
            bash "${ROOT}/tests/handoff/test-token-floor.sh"
  check_out "handoff precompact tests pass" "PASS: test-precompact" \
            bash "${ROOT}/tests/handoff/test-precompact.sh"
  check_suite "verify-gate tests pass" "PASS: test-verify-gate" \
            bash "${ROOT}/tests/test-verify-gate.sh"
  check_out "protocol single-source drift tests pass" "PASS: test-protocol-drift" \
            bash "${ROOT}/tests/test-protocol-drift.sh"
  check_out "lock reclaim tests pass" "PASS: test-lock-reclaim" \
            bash "${ROOT}/tests/test-lock-reclaim.sh"
  check_out "writer isolation mode contract tests pass" "PASS: test-writer-isolation-modes" \
            bash "${ROOT}/tests/test-writer-isolation-modes.sh"
  check_suite "no-verify guard tests pass" "PASS: test-guard-no-verify" \
            bash "${ROOT}/tests/test-guard-no-verify.sh"
  check_out "destructive-git guard tests pass" "PASS: test-destructive-git-guard" \
            bash "${ROOT}/tests/test-destructive-git-guard.sh"
fi

# ------------------------------------------------------------
# 2. Hook smoke tests
# ------------------------------------------------------------
if should_run hooks; then
  section "Hooks"

  # SessionStart — loads the using-orchestrator skill body only. User-curated
  # project facts now live in CLAUDE.md (native), loaded by Claude Code itself.
  # CLAUDE_PROJECT_DIR points at scratch, a project with no cadence, independent
  # of the launching checkout's own cadence policy.
  CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$SMOKE_TMP" ORCH_HOME="$SMOKE_TMP/mem" \
    bash "${ROOT}/scripts/hooks/session-start.sh" < /dev/null > $SMOKE_TMP/out.json 2>&1

  check "SessionStart emits valid JSON" python3 -m json.tool $SMOKE_TMP/out.json
  check_out "SessionStart loads using-orchestrator skill" "Using LLM Orchestrator" \
            cat $SMOKE_TMP/out.json
  # Eager-body budget guard: the SessionStart injection must stay lean (only the
  # marked protocol core, not the full meta-skill). Catches accidental re-bloat.
  # 2026-11-30: 3500 to 3550 for the one line that sends separate tickets to lanes without being asked.
  check "SessionStart eager body stays lean (< 3550 bytes)" \
    bash -c '[ "$(wc -c < $SMOKE_TMP/out.json)" -lt 3550 ]'

  check "SessionStart without a cadence carries no reply-format rule" \
    bash -c "! grep -q 'Changed:' $SMOKE_TMP/out.json"

  # Run by hand in a terminal, the hook's input is that terminal, which never
  # ends. The hook must not wait for it. It runs in a pseudo-terminal here and
  # is killed after 20 seconds; exit 0 only when it finished on its own.
  check "SessionStart does not wait on a terminal for input" \
    env CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$SMOKE_TMP" ORCH_HOME="$SMOKE_TMP/mem" \
    python3 -c '
import os, pty, select, sys, time
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", sys.argv[1]])
deadline = time.time() + 20
while time.time() < deadline:
    if select.select([fd], [], [], 0.1)[0]:
        try:
            os.read(fd, 65536)
        except OSError:
            pass
    done, status = os.waitpid(pid, os.WNOHANG)
    if done:
        sys.exit(0)
os.kill(pid, 9)
os.waitpid(pid, 0)
sys.exit(1)
' "${ROOT}/scripts/hooks/session-start.sh"

  # UserPromptSubmit — silent without an enabled cadence
  printf '{"session_id":"smoke","prompt":"x"}' | CLAUDE_PROJECT_DIR="$SMOKE_TMP" ORCH_HOME="$(mktemp -d)" bash "${ROOT}/scripts/hooks/user-prompt-submit.sh" > $SMOKE_TMP/out.json 2>&1
  check "UserPromptSubmit injects nothing without an enabled cadence" \
    bash -c "[ ! -s $SMOKE_TMP/out.json ]"

  # UserPromptSubmit — injects the protocol reminder in an enabled project
  mkdir -p $SMOKE_TMP/enabled/docs/llm-orchestrator
  printf '{"enabled": true, "workflow": "proportional"}\n' > $SMOKE_TMP/enabled/docs/llm-orchestrator/cadence.json
  printf '{"session_id":"smoke","prompt":"x"}' | CLAUDE_PROJECT_DIR="$SMOKE_TMP/enabled" ORCH_HOME="$(mktemp -d)" bash "${ROOT}/scripts/hooks/user-prompt-submit.sh" > $SMOKE_TMP/out.json 2>&1
  check "UserPromptSubmit emits valid JSON" python3 -m json.tool $SMOKE_TMP/out.json
  check_out "UserPromptSubmit reminder mentions the six shape headers" "Changed:" \
            cat $SMOKE_TMP/out.json
  check_out "UserPromptSubmit asks for the Verification: line" "Verification: PASS" \
            cat $SMOKE_TMP/out.json

  # PreToolUse guard — blocks --no-verify
  bash -c 'echo "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit --no-verify -m foo\"}}" | bash "'"${ROOT}"'/scripts/hooks/guard-no-verify.sh"' >/dev/null 2>&1
  rc=$?
  if [[ $rc -eq 2 ]]; then ok "Guard blocks --no-verify (exit 2)"
  else fail "Guard blocks --no-verify" "expected exit 2, got $rc"; fi

  # Guard allows clean commit
  bash -c 'echo "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m foo\"}}" | bash "'"${ROOT}"'/scripts/hooks/guard-no-verify.sh"' >/dev/null 2>&1
  rc=$?
  if [[ $rc -eq 0 ]]; then ok "Guard allows clean commit (exit 0)"
  else fail "Guard allows clean commit" "expected exit 0, got $rc"; fi

  # SubagentStop — markdown transcript with Status block (implementer contract)
  cat > $SMOKE_TMP/transcript.md <<'EOF'
Doing the thing.
Status: DONE
Summary: ok
Verify:
- pnpm test → 1 passed
EOF
  rc=$(echo "{\"transcript_path\":\"$SMOKE_TMP/transcript.md\",\"agent_type\":\"llm-orchestrator:orch-implementer\"}" | \
       bash "${ROOT}/scripts/hooks/subagent-stop.sh" >/dev/null 2>&1; echo $?)
  if [[ "$rc" == "0" ]]; then ok "SubagentStop accepts markdown Status block"
  else fail "SubagentStop markdown transcript" "exit $rc"; fi

  # SubagentStop — JSONL transcript with escaped \n
  echo '{"role":"assistant","content":"work done.\nStatus: DONE\nSummary: ok"}' \
    > $SMOKE_TMP/transcript.jsonl
  rc=$(echo "{\"transcript_path\":\"$SMOKE_TMP/transcript.jsonl\",\"agent_type\":\"llm-orchestrator:orch-implementer\"}" | \
       bash "${ROOT}/scripts/hooks/subagent-stop.sh" >/dev/null 2>&1; echo $?)
  if [[ "$rc" == "0" ]]; then ok "SubagentStop accepts JSONL escaped-newline Status block"
  else fail "SubagentStop JSONL transcript" "exit $rc"; fi

  # SubagentStop — implementer without Status block warns but does not block
  echo "no status block here" > $SMOKE_TMP/transcript.md
  out=$(echo "{\"transcript_path\":\"$SMOKE_TMP/transcript.md\",\"agent_type\":\"llm-orchestrator:orch-implementer\"}" | \
        bash "${ROOT}/scripts/hooks/subagent-stop.sh" 2>&1)
  rc=$?
  if [[ "$rc" == "0" ]] && [[ "$out" == *"without a valid Status"* ]]; then
    ok "SubagentStop warns on missing Status block (exit 0)"
  else fail "SubagentStop missing-Status behavior" "exit=$rc out=$out"; fi

  # SubagentStop — empty final message = premature termination → warns
  out=$(echo "{\"agent_type\":\"llm-orchestrator:orch-implementer\",\"last_assistant_message\":\"\"}" | \
        bash "${ROOT}/scripts/hooks/subagent-stop.sh" 2>&1)
  rc=$?
  if [[ "$rc" == "0" ]] && [[ "$out" == *"premature termination"* ]]; then
    ok "SubagentStop treats an empty subagent return as failure, not success"
  else fail "SubagentStop empty-return inversion" "exit=$rc out=$out"; fi

  # Pruning runs once per session: the Stop hook leaves old trash alone, and
  # SessionStart deletes it.
  mkdir -p $SMOKE_TMP/prune/memory/.trash
  touch -t 202001010000 $SMOKE_TMP/prune/memory/.trash/old.md
  ORCH_HOME="$SMOKE_TMP/prune" bash "${ROOT}/scripts/hooks/orch-stop.sh" >/dev/null 2>&1
  if [[ -f $SMOKE_TMP/prune/memory/.trash/old.md ]]; then
    ok "Stop hook no longer prunes trash every turn"
  else fail "Stop hook still prunes" "old trash file was deleted at turn end"; fi
  for _ev in '{"source":"compact"}' '{"source":"clear"}' '{"source":"resume"}'; do
    printf '%s' "$_ev" | ORCH_HOME="$SMOKE_TMP/prune" bash "${ROOT}/scripts/hooks/session-start.sh" >/dev/null 2>&1
  done
  if [[ -f $SMOKE_TMP/prune/memory/.trash/old.md ]]; then
    ok "SessionStart does not prune on compact, clear or resume"
  else fail "SessionStart pruned mid-session" "old trash file was deleted on compact, clear or resume"; fi
  printf '{"source":"startup"}' | ORCH_HOME="$SMOKE_TMP/prune" ORCH_HOOK_DRY_RUN=1 bash "${ROOT}/scripts/hooks/session-start.sh" >/dev/null 2>&1
  if [[ -f $SMOKE_TMP/prune/memory/.trash/old.md ]]; then
    ok "SessionStart dry run deletes nothing"
  else fail "SessionStart dry run pruned" "old trash file was deleted under ORCH_HOOK_DRY_RUN=1"; fi
  printf '{"source":"startup"}' | ORCH_HOME="$SMOKE_TMP/prune" bash "${ROOT}/scripts/hooks/session-start.sh" >/dev/null 2>&1
  if [[ ! -f $SMOKE_TMP/prune/memory/.trash/old.md ]]; then
    ok "SessionStart prunes trash older than retention on startup"
  else fail "SessionStart trash pruning" "old trash file still present"; fi
fi

# ------------------------------------------------------------
# 3. Portable lock under concurrent load (no flock dependency)
# ------------------------------------------------------------
if should_run lock; then
  section "Portable lock"
  # shellcheck disable=SC1091
  source "${ROOT}/scripts/lib/orch-lock.sh"
  TF="$SMOKE_TMP/lock.txt"
  rm -f "$TF" "$TF.lock" "$TF.lockdir"
  # Each writer READ-MODIFY-WRITES the whole file: read it, pause, rewrite it
  # with one line appended. The old writers were single `>>` appends — atomic
  # at the syscall level on their own — so stubbing with_lock to a no-op still
  # produced 10 lines and the check could not detect a missing lock. With a
  # rewrite in the middle, an unserialised interleaving loses lines.
  # The writers queue for one lock, so the last waits for all the others. The
  # default 10-second wait is enough on an idle machine and not on a busy one,
  # where a timed-out writer drops its line and the check fails for the wrong
  # reason. This check is about serialisation, not speed: wait up to 120s.
  export ORCH_LOCK_TIMEOUT=120
  for i in 1 2 3 4 5 6 7 8 9 10; do
    ( with_lock "$TF" bash -c "c=\$(cat '$TF' 2>/dev/null || true); sleep 0.05; { [ -n \"\$c\" ] && printf '%s\n' \"\$c\"; echo line-$i; } > '$TF'" ) &
  done
  wait
  LINES=$(wc -l < "$TF" 2>/dev/null | tr -d ' ')
  if [[ "$LINES" == "10" ]]; then ok "10 concurrent with_lock read-modify-write writers → 10 lines"
  else fail "Portable lock concurrent" "expected 10 lines, got $LINES"; fi

  # Stress: injection-safe append
  append_line "$TF" '%s injection $(rm -rf /) `evil`'
  if tail -1 "$TF" | grep -qF '%s injection $(rm -rf /) `evil`'; then
    ok "append_line preserves shell-special chars as literal"
  else fail "append_line injection safety" "special chars mangled"; fi

  # append_under_section — the helper used by /remember
  TF2="$SMOKE_TMP/section.md"
  rm -f "$TF2" "$TF2.lock" "$TF2.lockdir"
  printf '## Conventions\n## Notes\n' > "$TF2"
  append_under_section "$TF2" "Conventions" "- pnpm not npm (2026-01-01)"
  if grep -q '^- pnpm not npm' "$TF2" && head -2 "$TF2" | grep -q 'Conventions'; then
    ok "append_under_section inserts under the named section"
  else fail "append_under_section" "did not insert correctly"; fi

  # Concurrent insert under same section
  rm -f "$TF2" "$TF2.lock" "$TF2.lockdir"
  printf '## Conventions\n' > "$TF2"
  for i in 1 2 3 4 5; do
    ( append_under_section "$TF2" "Conventions" "- fact-$i" ) &
  done
  wait
  COUNT=$(grep -c '^- fact-' "$TF2")
  if [[ "$COUNT" == "5" ]]; then ok "5 concurrent append_under_section → 5 entries"
  else fail "append_under_section concurrent" "expected 5, got $COUNT"; fi

  # Ubuntu 26.04's mkdir (rust-coreutils 0.8-0.10) tells a caller "done" when
  # the folder appeared after its own check, so two racers can both win one
  # lock (docs/specs/folder-locks.md). The concurrent checks above catch that
  # only by chance; this fake, first on PATH, makes the lie certain: it runs
  # the real mkdir and reports success whenever the path is then a folder.
  LYING_BIN="$SMOKE_TMP/lying-mkdir"; mkdir -p "$LYING_BIN"
  printf '#!/usr/bin/env bash\n%q "$@" && exit 0\nrc=$?\n[[ -d "${@: -1}" ]] && exit 0\nexit $rc\n' \
    "$(command -v mkdir)" > "$LYING_BIN/mkdir"
  chmod +x "$LYING_BIN/mkdir"
  TF3="$SMOKE_TMP/lying.txt"
  mkdir "$TF3.lockdir"; printf '%s\n' "$$" > "$TF3.lockdir/pid"   # held by this live shell
  if ! declare -F orch_mkdir_once >/dev/null; then
    fail "orch_mkdir_once" "orch-lock.sh defines no orch_mkdir_once"
  elif ( PATH="$LYING_BIN:$PATH" orch_mkdir_once "$TF3.lockdir" ); then
    fail "orch_mkdir_once under a lying mkdir" "reported creating a folder that already exists"
  else ok "orch_mkdir_once refuses an existing folder even when mkdir says done"; fi
  if ( PATH="$LYING_BIN:$PATH" ORCH_LOCK_TIMEOUT=1 with_lock "$TF3" true ) 2>/dev/null; then
    fail "with_lock under a lying mkdir" "took a lock a live process holds"
  else ok "with_lock waits for a live holder even when mkdir says done"; fi
  [[ "$(cat "$TF3.lockdir/pid" 2>/dev/null)" == "$$" ]] && ok "the live holder's lock is untouched" \
    || fail "with_lock under a lying mkdir" "the live holder's lock was changed or removed"
  # Without perl, the helper falls back to the mkdir program: still one winner
  # where that program is correct. A PATH holding only a real mkdir hides perl.
  NOPERL_BIN="$SMOKE_TMP/no-perl"; mkdir -p "$NOPERL_BIN"
  ln -s "$(command -v mkdir)" "$NOPERL_BIN/mkdir"
  if ( PATH="$NOPERL_BIN"; orch_mkdir_once "$TF3.fallback" ) && [[ -d "$TF3.fallback" ]] \
     && ! ( PATH="$NOPERL_BIN"; orch_mkdir_once "$TF3.fallback" ); then
    ok "without perl, orch_mkdir_once creates a new folder and refuses an existing one"
  else fail "orch_mkdir_once without perl" "the mkdir fallback did not create once and refuse after"; fi
  # A perl that is found but cannot run (an unset version-manager shim exits
  # 126) makes the create fail. It never hands the create to the mkdir program,
  # which on 26.04 says "done" for a folder that exists (docs/specs/folder-locks.md,
  # Settled). Checked with the lying mkdir behind it: an existing folder is
  # refused, and nothing is created in its place.
  BADPERL_BIN="$SMOKE_TMP/bad-perl"; mkdir -p "$BADPERL_BIN"
  printf '#!/bin/sh\nexit 126\n' > "$BADPERL_BIN/perl"; chmod +x "$BADPERL_BIN/perl"
  mkdir -p "$TF3.badperl"
  if ( PATH="$BADPERL_BIN:$LYING_BIN:$PATH"; orch_mkdir_once "$TF3.badperl" ) \
     || ( PATH="$BADPERL_BIN:$LYING_BIN:$PATH"; orch_mkdir_once "$TF3.badperl-new" ) \
     || [[ -e "$TF3.badperl-new" ]]; then
    fail "orch_mkdir_once with a broken perl" "a perl that cannot run handed the create to the mkdir program"
  else ok "a perl that cannot run fails the create, never the mkdir program"; fi

  rm -rf "$TF3.lockdir" "$TF3.fallback" "$TF3.badperl" "$TF3.badperl-new" "$LYING_BIN" "$NOPERL_BIN" "$BADPERL_BIN"
  rm -f "$TF" "$TF.lock" "$TF.lockdir" "$TF2" "$TF2.lock" "$TF2.lockdir"
  unset ORCH_LOCK_TIMEOUT
fi

# ------------------------------------------------------------
# 4. /remember section classifier
# ------------------------------------------------------------
if should_run classifier; then
  section "/remember classifier"

  # The classifier under test is EXTRACTED from commands/remember.md, not
  # reimplemented here. This block used to hold its own copy of the case
  # statement, and the two had already drifted (remember.md classifies
  # "X over Y" as a Decision; the copy did not) — so the suite was testing
  # code that ships nowhere. If the extraction comes back empty the check
  # FAILS; a test that silently reverts to a local copy is the same defect.
  CLASSIFY_SRC=$(sed -n '/LOWER=\$(printf/,/esac/p' "${ROOT}/commands/remember.md" | sed 's/^[[:space:]]*//')
  classify() {
    local ARGUMENTS="$1" LOWER="" SECTION=""
    [[ -n "$CLASSIFY_SRC" ]] || { printf 'EXTRACTION-FAILED'; return; }
    eval "$CLASSIFY_SRC"
    printf '%s' "$SECTION"
  }

  expect() {
    local fact="$1" want="$2"
    local got
    got=$(classify "$fact")
    if [[ "$got" == "$want" ]]; then ok "'$fact' → $want"
    else fail "Classifier" "'$fact' got '$got', expected '$want'"; fi
  }

  expect "pnpm not npm"                  "Conventions"
  expect "use Vitest for tests"          "Conventions"
  expect "prefer Biome over ESLint"      "Conventions"
  expect "we picked tRPC over GraphQL"   "Decisions"
  # The case that PROVED the drift: remember.md's Decisions arm has a bare
  # "X over Y" pattern; the deleted local copy did not, so this fact
  # classified as Notes under the copy and Decisions under the real rules.
  expect "flask over django"             "Decisions"
  expect "chose Postgres over Mongo"     "Decisions"
  expect "Sara owns auth"                "People"
  expect "Sara is the auth owner"        "People"
  expect "API team owns billing"         "People"
  expect "main branch is trunk"          "Notes"
fi

# ------------------------------------------------------------
# 5. --copy install end-to-end
# ------------------------------------------------------------
if should_run install; then
  section "--copy install"
  rm -rf $SMOKE_TMP/proj
  mkdir -p $SMOKE_TMP/proj
  ( cd $SMOKE_TMP/proj && git init -q && git -c user.email=ci@local -c user.name=ci commit --allow-empty -q -m initial )

  "${ROOT}/scripts/install.sh" --copy $SMOKE_TMP/proj >/dev/null 2>&1
  rc=$?
  if [[ $rc -ne 0 ]]; then
    fail "install.sh --copy exits 0" "got $rc"
  else ok "install.sh --copy exits 0"; fi

  for f in \
      .claude/scripts/lib/orch-lock.sh \
      .claude/scripts/hooks/session-start.sh \
      .claude/scripts/hooks/orch-stop.sh \
      .claude/scripts/hooks/user-prompt-submit.sh \
      .claude/scripts/hooks/subagent-stop.sh \
      .claude/scripts/hooks/guard-no-verify.sh \
      .claude/scripts/statusline.sh \
      .claude/output-styles/orchestrator.md \
      .claude/concise-agent-protocol.md \
      .claude/settings.json \
      .claude/docs/install.md \
      .claude/hooks/hooks.json; do
    if [[ -f $SMOKE_TMP/proj/$f ]]; then ok "--copy placed $f"
    else fail "--copy missing $f" "expected at $SMOKE_TMP/proj/$f"; fi
  done

  check "Generated settings.json is valid JSON" \
        python3 -m json.tool $SMOKE_TMP/proj/.claude/settings.json
  # Positive property, not absence-of-one-spelling: every command hook in the
  # INSTALLED hooks.json must be an absolute path that exists on disk. The old
  # check grepped for bare $CLAUDE_PLUGIN_ROOT while the file writes braced
  # ${CLAUDE_PLUGIN_ROOT} — blind in exactly the way the installer was, so it
  # stayed green for the whole life of the bug. A regressed no-op rewrite now
  # fails this check (placeholders are not absolute existing paths).
  check "hooks.json rewritten: every command path absolute and existing" \
        python3 "${ROOT}/scripts/lib/check-hook-paths.py" $SMOKE_TMP/proj/.claude/hooks/hooks.json
  check "hooks.json rewritten: no CLAUDE_PLUGIN_ROOT text survives (any spelling)" \
        bash -c "! grep -q 'CLAUDE_PLUGIN_ROOT' $SMOKE_TMP/proj/.claude/hooks/hooks.json"

  # Re-run SessionStart from the copied install
  CLAUDE_PLUGIN_ROOT="$SMOKE_TMP/proj/.claude" ORCH_HOME="$SMOKE_TMP/proj-mem" \
    bash $SMOKE_TMP/proj/.claude/scripts/hooks/session-start.sh < /dev/null > $SMOKE_TMP/out.json 2>&1
  check "SessionStart from --copy emits valid JSON" \
        python3 -m json.tool $SMOKE_TMP/out.json
  rm -rf $SMOKE_TMP/proj-mem
fi

# ------------------------------------------------------------
# 6. Documentation sanity (no stale references)
# ------------------------------------------------------------
if should_run docs; then
  section "Documentation"
  # No old "OrchestraKit" or "OK_" identifiers should remain in non-test files.
  # Tests intentionally reference these names when explaining the checks.
  STALE=$(grep -rln 'OrchestraKit\|OK_HOOK\|OK_DISABLED\|OK_ALLOW' "$ROOT" 2>/dev/null \
          | grep -v '\.git/' \
          | grep -v '^.*/tests/' \
          | grep -v '^.*/docs/llm-orchestrator/' || true)
  if [[ -n "$STALE" ]]; then
    fail "No stale OrchestraKit/OK_ identifiers" "found in: $STALE"
  else ok "No stale OrchestraKit/OK_ identifiers (excluding tests/)"; fi

  # README has a Quick Start section (case-insensitive, anywhere in file)
  if grep -qi '^## Quick [Ss]tart' "$ROOT/README.md"; then
    ok "README has Quick Start section"
  else
    fail "README has Quick Start section" "no '## Quick start' heading found"
  fi

  # No phantom .mcp.json (must be .mcp.json.example)
  if [[ -f "$ROOT/.mcp.json" && ! -f "$ROOT/.mcp.json.example" ]]; then
    fail "MCP config is .example, not auto-load .mcp.json" "found bare .mcp.json"
  else ok ".mcp.json is .example only (no auto-launch)"; fi

  # If a --link install is present, the slash commands' LOCK_LIB probe
  # should find orch-lock.sh at ~/.claude/llm-orchestrator/scripts/lib/.
  LINK_TARGET="$HOME/.claude/llm-orchestrator"
  if [[ -L "$LINK_TARGET" || -d "$LINK_TARGET" ]]; then
    if [[ -f "$LINK_TARGET/scripts/lib/orch-lock.sh" ]]; then
      ok "--link install: orch-lock.sh resolvable from ~/.claude/llm-orchestrator/scripts/lib/"
    else
      fail "--link install missing orch-lock.sh" "expected at $LINK_TARGET/scripts/lib/orch-lock.sh — /remember will fail"
    fi
  else
    # Not a pass — the check did not run. Counting it green would claim
    # coverage this machine does not have.
    skipped "--link install resolution (no --link install present on this machine)"
  fi

  # Plugin marketplace registry exists and is valid JSON
  if [[ ! -f "$ROOT/.claude-plugin/marketplace.json" ]]; then
    fail "marketplace.json present" ".claude-plugin/marketplace.json missing; /plugin marketplace add will fail"
  elif ! python3 -m json.tool < "$ROOT/.claude-plugin/marketplace.json" >/dev/null 2>&1; then
    fail "marketplace.json valid JSON" "parse failed"
  elif ! grep -q '"plugins"' "$ROOT/.claude-plugin/marketplace.json"; then
    fail "marketplace.json has 'plugins' array" "missing key"
  else
    ok "marketplace.json present, valid, lists plugins"
  fi

  # plugin.json present, parseable, and matches Claude Code's schema
  if [[ ! -f "$ROOT/.claude-plugin/plugin.json" ]]; then
    fail "plugin.json present" ".claude-plugin/plugin.json missing"
  elif ! python3 -m json.tool < "$ROOT/.claude-plugin/plugin.json" >/dev/null 2>&1; then
    fail "plugin.json valid JSON" "parse failed"
  else
    SCHEMA_OK=$(python3 -c "
import json, sys
d = json.load(open('$ROOT/.claude-plugin/plugin.json'))
if 'author' in d:
    if not isinstance(d['author'], dict):
        print('author_not_object'); sys.exit(1)
    if 'name' not in d['author']:
        print('author_missing_name'); sys.exit(1)
print('ok')
" 2>&1)
    if [[ "$SCHEMA_OK" == "ok" ]]; then
      ok "plugin.json present and matches Claude Code schema"
    else
      fail "plugin.json schema" "$SCHEMA_OK (author must be {\"name\": ...} object)"
    fi
  fi

  # hooks.json must use the nested hooks:[{type, command}] format
  # (Claude Code plugin schema — flat command field doesn't fire)
  HOOK_FMT_OK=$(python3 -c "
import json, sys
d = json.load(open('$ROOT/hooks/hooks.json'))
if 'hooks' not in d:
    print('missing_hooks_key'); sys.exit(1)
for event, matchers in d['hooks'].items():
    if not isinstance(matchers, list):
        print(f'{event}_not_list'); sys.exit(1)
    for m in matchers:
        if 'hooks' not in m or not isinstance(m['hooks'], list):
            print(f'{event}_missing_inner_hooks_array'); sys.exit(1)
        for h in m['hooks']:
            t = h.get('type')
            if t == 'command' and 'command' in h:
                continue
            if t == 'prompt' and 'prompt' in h:
                continue
            print(f'{event}_inner_hook_malformed'); sys.exit(1)
print('ok')
" 2>&1)
  if [[ "$HOOK_FMT_OK" == "ok" ]]; then
    ok "hooks.json uses nested hooks:[{type,command|prompt}] schema"
  else
    fail "hooks.json schema" "$HOOK_FMT_OK — plugin hooks need {matcher,hooks:[{type:'command',command:'...'}]}"
  fi

  # Hook output JSON must include hookEventName field
  OUT=$(CLAUDE_PLUGIN_ROOT="$ROOT" ORCH_HOME="$SMOKE_TMP/fmt" bash "$ROOT/scripts/hooks/session-start.sh" < /dev/null 2>/dev/null)
  if printf '%s' "$OUT" | python3 -c "
import json, sys
d = json.load(sys.stdin)
sys.exit(0 if d.get('hookSpecificOutput', {}).get('hookEventName') == 'SessionStart' else 1)
" 2>/dev/null; then
    ok "SessionStart output includes hookEventName field"
  else
    fail "SessionStart hookEventName" "missing from output JSON"
  fi

  mkdir -p $SMOKE_TMP/fmt/docs/llm-orchestrator
  printf '{"enabled": true, "workflow": "proportional"}\n' > $SMOKE_TMP/fmt/docs/llm-orchestrator/cadence.json
  OUT=$(printf '{"session_id":"smoke","prompt":"x"}' | CLAUDE_PROJECT_DIR="$SMOKE_TMP/fmt" ORCH_HOME="$(mktemp -d)" bash "$ROOT/scripts/hooks/user-prompt-submit.sh" 2>/dev/null)
  if printf '%s' "$OUT" | python3 -c "
import json, sys
d = json.load(sys.stdin)
sys.exit(0 if d.get('hookSpecificOutput', {}).get('hookEventName') == 'UserPromptSubmit' else 1)
" 2>/dev/null; then
    ok "UserPromptSubmit output includes hookEventName field"
  else
    fail "UserPromptSubmit hookEventName" "missing from output JSON"
  fi
  rm -rf $SMOKE_TMP/fmt
fi

# ------------------------------------------------------------
# Summary
# ------------------------------------------------------------
printf '\n'
# The skip count appears in BOTH branches: a check that did not run is part of
# the story whether the run was green or red. And "All" is only claimed when
# nothing was skipped — "All N passed, M skipped" is false advertising.
if (( FAIL == 0 )); then
  if (( SKIP > 0 )); then
    printf '%s%d checks passed%s, %d skipped.\n' "$GREEN" "$PASS" "$RESET" "$SKIP"
  else
    printf '%sAll %d checks passed.%s\n' "$GREEN" "$PASS" "$RESET"
  fi
  exit 0
else
  if (( SKIP > 0 )); then
    printf '%s%d passed, %d failed%s, %d skipped.\n' "$RED" "$PASS" "$FAIL" "$RESET" "$SKIP"
  else
    printf '%s%d passed, %d failed.%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
  fi
  printf 'Failed:\n'
  for c in "${FAILED_CHECKS[@]}"; do printf '  - %s\n' "$c"; done
  exit 1
fi
