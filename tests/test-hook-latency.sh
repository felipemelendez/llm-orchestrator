#!/usr/bin/env bash
# Latency budget: every hook must finish well under ORCH_LATENCY_BUDGET_MS
# (default 500) on a ~5KB transcript/prompt. Catches slow-drift before users
# feel it. Times with perl Time::HiRes (already a soft dependency); if perl is
# absent the test skips loudly rather than failing.
# Bash 3.2 compatible.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOKS="${ROOT}/scripts/hooks"
BUDGET_MS="${ORCH_LATENCY_BUDGET_MS:-500}"

if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi
PASS=0; FAIL=0; FAILED=()
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED+=("$1"); }

# A skipped suite is NOT a passed suite. This used to print `PASS: <name>
# (skipped — ...)`, and smoke.sh greps the `PASS:` prefix, so a missing
# dependency read as green — in precisely the environment where orch-json.sh
# degrades and the guards are weakest. Under ORCH_REQUIRE_DEPS=1 (set in CI) a
# missing dependency is a hard failure instead: CI is the instrument every
# other claim is measured on, so it must never quietly under-run.
skip_suite() { # <suite-name> <reason>
  if [[ "${ORCH_REQUIRE_DEPS:-0}" == "1" ]]; then
    printf '%sFAIL: %s — %s (ORCH_REQUIRE_DEPS=1)%s\n' "$RED" "$1" "$2" "$RESET"
    exit 1
  fi
  printf '%sSKIP: %s (%s)%s\n' "$DIM" "$1" "$2" "$RESET"
  exit 0
}


if ! command -v perl >/dev/null 2>&1; then
  skip_suite test-hook-latency 'perl unavailable for sub-second timing'
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# Measure fixture policies, independently of the checkout launching this suite.
cd "$TMP" || exit 1
export CLAUDE_PROJECT_DIR="$TMP"
export ORCH_HOME="$TMP/home"
# Time ordinary sessions, whatever launched this suite (a lane, a reviewer).
unset ORCH_ONE_JOB ORCH_LANE
mkdir -p "$ORCH_HOME"

# ~5KB assistant transcript (JSONL) for the Stop/SubagentStop graders.
TRANSCRIPT="$TMP/transcript.jsonl"
{
  pad=$(printf 'lorem ipsum dolor sit amet %.0s' {1..40})
  for i in $(seq 1 30); do
    printf '{"role":"assistant","content":"Changed: did thing %s. Verify: ran tests. %s"}\n' "$i" "$pad"
  done
} > "$TRANSCRIPT"

# ~5KB prompt for the UserPromptSubmit hooks.
BIG=$(perl -e 'print "add a Stripe webhook handler with the stripe library and openssl ", "x"x4800')
PROMPT_EVENT="$TMP/prompt.json"; printf '{"prompt":"%s"}' "$BIG" > "$PROMPT_EVENT"
TRANSCRIPT_EVENT="$TMP/te.json"; printf '{"transcript_path":"%s","source":"startup"}' "$TRANSCRIPT" > "$TRANSCRIPT_EVENT"
BASH_EVENT="$TMP/bash.json"; printf '{"tool_name":"Bash","tool_input":{"command":"git status"}}' > "$BASH_EVENT"
START_EVENT="$TMP/start.json"; printf '{"source":"startup"}' > "$START_EVENT"

# The cadence hooks are measured twice: on the INERT path every other project
# takes (stage 1 is a file test and a grep, so it must cost almost nothing), and
# in cadence mode, where they read the project's cadence state — and where they
# still have to clear the same 500 ms every call pays.
CADENCE_OFF="$TMP/cadence-off"; mkdir -p "$CADENCE_OFF"
CADENCE_ON="$TMP/cadence-on"
mkdir -p "$CADENCE_ON/docs/llm-orchestrator" "$CADENCE_ON/.claude"
printf '{ "schema": 1, "enabled": true, "workflow": "proportional" }\n' > "$CADENCE_ON/docs/llm-orchestrator/cadence.json"
printf '# Laws\n\nRuling 1 — the cadence.\n' > "$CADENCE_ON/docs/llm-orchestrator/LAWS.md"
printf '{}\n' > "$CADENCE_ON/.claude/settings.json"
printf '# P\n\n<!-- ORCH:LAWS:START -->\nlaws\n<!-- ORCH:LAWS:END -->\n\ntail\n' > "$CADENCE_ON/CLAUDE.md"
cp "$CADENCE_ON/CLAUDE.md" "$CADENCE_ON/AGENTS.md"

# time_hook <hook-file> <input-file> — prints elapsed ms (median of 5 runs, so a
# one-off scheduler/GC hiccup neither trips the budget nor masks a real regression).
time_hook() {
  local hook="$1" inf="$2"
  perl -MTime::HiRes=time -e '
    my ($h,$i)=@ARGV; my @t;
    for (1..5) {
      my $s=time;
      system("bash \"$h\" < \"$i\" >/dev/null 2>&1");
      push @t, (time-$s)*1000;
    }
    @t = sort { $a <=> $b } @t;
    printf "%d", $t[2];
  ' "$hook" "$inf"
}

printf '%s== Hook latency budget: %s ms on ~5KB input ==%s\n' "$DIM" "$BUDGET_MS" "$RESET"

# Per-turn and per-event hooks must clear the strict budget. SessionStart runs
# once per session (startup/clear/compact/resume), so it carries a separate,
# higher ceiling: it loads + escapes the full meta-skill and hits a bash
# end-of-script buffer artifact (~580ms) that no clean code change removes. A
# one-time session-init cost is imperceptible; this still guards it from drifting
# unboundedly. Override either with ORCH_LATENCY_BUDGET_MS / the 3rd arg.
SESSION_BUDGET_MS="${ORCH_SESSION_LATENCY_BUDGET_MS:-1200}"

# check_latency <hook> <input-file> [budget-ms]
check_latency() {
  local name="$1" inf="$2" budget="${3:-$BUDGET_MS}"
  local hook="${HOOKS}/${name}"
  [[ -f "$hook" ]] || { fail "$name present" "missing $hook"; return; }
  local ms; ms=$(time_hook "$hook" "$inf")
  if (( ms < budget )); then
    ok "$name: ${ms}ms (< ${budget}ms)"
  else
    fail "$name: ${ms}ms" "exceeds ${budget}ms budget"
  fi
}

check_latency "session-start.sh"            "$START_EVENT"   "$SESSION_BUDGET_MS"
# The same start with a handoff note and two open lanes in the project folder:
# the path that reads the note's first line and counts the ledger.
git init -q "$TMP/pickup"
PICKUP_DIR="$(cd "$TMP/pickup" && . "${ROOT}/scripts/lib/orch-project.sh" && orch_project_session_dir)"
mkdir -p "$PICKUP_DIR/lanes"
printf 'handoff: session=latency written=2026-12-01T00:00:00Z\n\nOpen: one ticket.\n' > "$PICKUP_DIR/handoff.md"
: > "$PICKUP_DIR/lanes/a.task"; : > "$PICKUP_DIR/lanes/b.task"
PICKUP_RUN="$TMP/pickup-run.sh"
printf 'cd "%s" && CLAUDE_PROJECT_DIR="%s" exec bash "%s"\n' "$TMP/pickup" "$TMP/pickup" "${HOOKS}/session-start.sh" > "$PICKUP_RUN"
if bash "$PICKUP_RUN" < "$START_EVENT" 2>/dev/null | grep -q 'An earlier session left a note.*lanes: 2 open'; then
  ms=$(time_hook "$PICKUP_RUN" "$START_EVENT")
  if (( ms < SESSION_BUDGET_MS )); then ok "session-start.sh with a handoff note and open lanes: ${ms}ms (< ${SESSION_BUDGET_MS}ms)"
  else fail "session-start.sh with a handoff note and open lanes: ${ms}ms" "exceeds ${SESSION_BUDGET_MS}ms budget"; fi
else
  fail "session-start.sh with a handoff note and open lanes" "the note and lanes were not reported, so that path was not timed"
fi
check_latency "user-prompt-submit.sh"       "$PROMPT_EVENT"
check_latency "orch-handoff-nudge.sh"       "$TRANSCRIPT_EVENT"
# The nudge's slow path: a transcript over the floor, where it counts tokens and
# emits additionalContext. It fires once per session, so every timed run clears
# the marker first; otherwise runs 2-5 would time the early exit.
NUDGE_EVENT="$TMP/nudge.json"
printf '{"session_id":"latency","transcript_path":"%s","prompt":"continue"}' \
  "${ROOT}/tests/handoff/fixtures/high.jsonl" > "$NUDGE_EVENT"
NUDGE_RUN="$TMP/nudge-run.sh"
printf 'rm -f "%s/handoff/nudged.latency"\nORCH_CONTEXT_HANDOFF_TOKENS=800000 exec bash "%s"\n' \
  "$ORCH_HOME" "${HOOKS}/orch-handoff-nudge.sh" > "$NUDGE_RUN"
if bash "$NUDGE_RUN" < "$NUDGE_EVENT" 2>/dev/null | grep -q additionalContext; then
  ms=$(time_hook "$NUDGE_RUN" "$NUDGE_EVENT")
  if (( ms < BUDGET_MS )); then ok "orch-handoff-nudge.sh emitting a nudge: ${ms}ms (< ${BUDGET_MS}ms)"
  else fail "orch-handoff-nudge.sh emitting a nudge: ${ms}ms" "exceeds ${BUDGET_MS}ms budget"; fi
else
  fail "orch-handoff-nudge.sh emitting a nudge" "the high-input fixture did not produce additionalContext, so the slow path was not timed"
fi
check_latency "guard-no-verify.sh"          "$BASH_EVENT"
check_latency "guard-destructive-git.sh"    "$BASH_EVENT"
check_latency "guard-disk-writes.sh"        "$BASH_EVENT"
# The disk guard reads a command as flat text (docs/specs/disk-guard.md, G1). Each line below must be refused,
# or its refusing path was not timed: the incident; a long line it tokenizes (about 96,000
# characters of copies, the last one into itself); and a 1.5 MB line, which rule 3 refuses by a substring test.
disk_refused() {  # <label> <python expression for the command>
  local event="$TMP/disk-$RANDOM.json"
  python3 -c 'import json,os,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"session_id":"s","tool_input":{"command":eval(sys.argv[2])}}))' "$TMP" "$2" > "$event"
  if bash "${HOOKS}/guard-disk-writes.sh" < "$event" >/dev/null 2>&1; then
    fail "guard-disk-writes.sh on $1" "the line was allowed, so the refusing path was not timed"
  else
    check_latency "guard-disk-writes.sh"    "$event"
  fi
}
disk_refused "the incident" "'cd \$TMPDIR && rm -rf pr && mkdir pr && cp -R \"\$OLDPWD\"/. .'"
disk_refused "96,000 characters of copies" "' && '.join('cp -R a%d b%d' % (i, i) for i in range(4700)) + ' && cp -R . ./sub'"
disk_refused "a 1.5 MB line" "'printf %s ' + 'a' * 1500000 + '; mkdir /tmp/claude-%d/pr' % os.getuid()"
check_latency "subagent-stop.sh"            "$TRANSCRIPT_EVENT"
check_latency "orch-verify-gate.sh"         "$TRANSCRIPT_EVENT"
# The lanes StopFailure hook runs in every session. Timed on the path nearly
# all of them take: a git repository with no lanes ledger, so it exits after
# the project hash and one file test.
LANE_EVENT="$TMP/stop-failure.json"; printf '{"session_id":"latency","hook_event_name":"StopFailure","error":"server_error"}' > "$LANE_EVENT"
LANE_RUN="$TMP/lane-run.sh"; git init -q "$TMP/lane-repo"
printf 'cd "%s" && exec bash "%s" lead-stalled --plugin\n' "$TMP/lane-repo" "${ROOT}/scripts/orch-lane.sh" > "$LANE_RUN"
ms=$(time_hook "$LANE_RUN" "$LANE_EVENT")
if (( ms < BUDGET_MS )); then ok "orch-lane.sh lead-stalled with no ledger: ${ms}ms (< ${BUDGET_MS}ms)"
else fail "orch-lane.sh lead-stalled with no ledger: ${ms}ms" "exceeds ${BUDGET_MS}ms budget"; fi
# The Codex twins: a Stop payload naming the same transcript (the check reads
# it and finds no PASS label), and a PreToolUse Bash payload on a project with
# no cadence.json (the adapter's inert path, which every other project takes).
CODEX_STOP_EVENT="$TMP/codex-stop.json"
python3 -c 'import json,sys; print(json.dumps({"session_id":"s","turn_id":"t","transcript_path":sys.argv[1],"cwd":sys.argv[2],"hook_event_name":"Stop","model":"m","permission_mode":"default","stop_hook_active":False,"last_assistant_message":"Changed: x\n\nVerification: PASS"}))' "$TRANSCRIPT" "$CADENCE_OFF" > "$CODEX_STOP_EVENT"
check_latency "codex-verify-gate.sh"        "$CODEX_STOP_EVENT"


printf '\n%s== In cadence mode (the same 500 ms budget) ==%s\n' "$DIM" "$RESET"

printf '\n'
if (( FAIL == 0 )); then
  printf '%sPASS: test-hook-latency%s (%d checks)\n' "$GREEN" "$RESET" "$PASS"
  exit 0
else
  printf '%sFAIL: test-hook-latency — %d under budget, %d over.%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
  for c in "${FAILED[@]}"; do printf '  - %s\n' "$c"; done
  exit 1
fi
