#!/usr/bin/env bash
# A brand-new session is shown the project's handoff note by itself, so the
# owner carries no prompt from one session to the next.
#
# Contract:
#   - scripts/lib/orch-handoff-note.sh keeps one note per project outside Git,
#     in the folder scripts/orch-lane.sh keeps its ledger in, under a first
#     line naming the writing session and an ISO time.
#   - session-start.sh on source=startup points at that note when it is under
#     7 days old, and adds one line when the lanes ledger has open tasks.
#   - compact, clear, resume and fork get neither; nor does a lane, the minimal
#     profile, or a project with no note and no open lane.
#
# Bash 3.2 compatible. Exits non-zero on any failure.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOK="${ROOT}/scripts/hooks/session-start.sh"
NOTE_SH="${ROOT}/scripts/lib/orch-handoff-note.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
export ORCH_HOME="${TMP}/orch-home"
unset ORCH_LANE ORCH_HOOK_PROFILE ORCH_DISABLED_HOOKS CLAUDE_CODE_SESSION_ID CLAUDE_PROJECT_DIR

if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi
PASS=0; FAIL=0; FAILED=()
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED+=("$1"); }

# A project with a remote, a subdirectory and a linked worktree: all three must
# reach the same note.
PROJ="${TMP}/proj"
git init -q "${PROJ}"
git -C "${PROJ}" remote add origin "https://example.invalid/new-session-test.git"
git -C "${PROJ}" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
mkdir -p "${PROJ}/src"
git -C "${PROJ}" worktree add -q "${TMP}/wt" -b side >/dev/null 2>&1
# The same project folder scripts/orch-lane.sh derives (its SESSION_DIR line).
# shellcheck source=../../scripts/lib/orch-project.sh
. "${ROOT}/scripts/lib/orch-project.sh"
SDIR="${ORCH_HOME}/sessions/$(cd "${PROJ}" && orch_project_hash)"
NOTE="${SDIR}/handoff.md"

# start <source> [dir] — the injected context, decoded; empty when none.
start() {
  printf '{"hook_event_name":"SessionStart","source":"%s","session_id":"new-1"}' "$1" \
    | (cd "${2:-${PROJ}}" && CLAUDE_PROJECT_DIR="${2:-${PROJ}}" bash "${HOOK}" 2>/dev/null) \
    | python3 -c 'import json,sys
try: print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])
except Exception: pass'
}
has()  { if printf '%s' "$2" | grep -qF -- "$3"; then ok "$1"; else fail "$1" "missing: $3"; fi; }
lacks() { if printf '%s' "$2" | grep -qF -- "$3"; then fail "$1" "present: $3"; else ok "$1"; fi; }

printf '%s== No note and no open lane ==%s\n' "$DIM" "$RESET"
BASE=$(start startup)
has   "startup still loads the meta-skill" "$BASE" "Using LLM Orchestrator"
lacks "no note, no lanes: no pickup text"  "$BASE" "An earlier session left a note"
lacks "no note, no lanes: no lanes line"   "$BASE" "lanes: "

printf '\n%s== The note script ==%s\n' "$DIM" "$RESET"
[[ "$(cd "${PROJ}" && bash "${NOTE_SH}" path)" == "${NOTE}" ]] \
  && ok "path is handoff.md in the project folder the lanes ledger uses" \
  || fail "path" "got $(cd "${PROJ}" && bash "${NOTE_SH}" path), want ${NOTE}"
[[ "$(cd "${PROJ}/src" && bash "${NOTE_SH}" path)" == "${NOTE}" && "$(cd "${TMP}/wt" && bash "${NOTE_SH}" path)" == "${NOTE}" ]] \
  && ok "a subdirectory and a linked worktree give the same path" || fail "path from subdirectory and worktree" "differs from ${NOTE}"
printf 'Open: ticket 12 on branch feat/x, pull request 7.\n' | (cd "${PROJ}" && CLAUDE_CODE_SESSION_ID=writer-1 bash "${NOTE_SH}" write >/dev/null)
FIRST=$(head -n 1 "${NOTE}" 2>/dev/null)
[[ "${FIRST}" =~ ^handoff:\ session=writer-1\ written=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
  && ok "write: the first line carries the session id and an ISO time" || fail "write first line" "got: ${FIRST}"
grep -qF 'ticket 12 on branch feat/x' "${NOTE}" && ok "write: the body is kept" || fail "write body" "$(cat "${NOTE}" 2>/dev/null)"
printf 'Open: ticket 13.\n' | (cd "${PROJ}" && bash "${NOTE_SH}" write >/dev/null)
if grep -qF 'ticket 13' "${NOTE}" && ! grep -qF 'ticket 12' "${NOTE}" && [[ "$(ls "${SDIR}" | grep -c handoff)" == "1" ]]; then
  ok "write again: one file, replaced"
else fail "write again" "$(ls "${SDIR}"; cat "${NOTE}")"; fi
head -n 1 "${NOTE}" | grep -q '^handoff: session=new-1 ' \
  && ok "write without a session variable takes the id the hook recorded" || fail "session id fallback" "$(head -n 1 "${NOTE}")"
if printf '  \n' | (cd "${PROJ}" && bash "${NOTE_SH}" write >/dev/null 2>&1); then fail "an empty note is refused" "exit 0"
else grep -qF 'ticket 13' "${NOTE}" && ok "an empty note is refused and the old one kept" || fail "empty note" "the old note was lost"; fi

printf '\n%s== A new session is shown a fresh note ==%s\n' "$DIM" "$RESET"
WHEN=$(head -n 1 "${NOTE}" | sed 's/.*written=//')
OUT=$(start startup)
has "startup: says an earlier session left a note"  "$OUT" "An earlier session left a note: ${NOTE} (written ${WHEN})."
has "startup: read it first and carry on"            "$OUT" "Read it before anything else and carry on the open work it lists, unless the owner says otherwise."
has "startup: first reply says what is picked up"    "$OUT" "Your first reply tells the owner in one or two lines what you are picking up."
has "startup: the meta-skill still loads"            "$OUT" "Using LLM Orchestrator"
lacks "startup: the note's body is not injected"     "$OUT" "ticket 13"
lacks "startup with no open lane: no lanes line"     "$OUT" "lanes: "
WORDS=$(printf '%s\n' "$OUT" | grep -F 'An earlier session left a note' | wc -w | tr -d ' ')
(( WORDS > 0 && WORDS <= 60 )) && ok "the pickup text is ${WORDS} words (at most 60)" || fail "pickup text length" "${WORDS} words"
has "startup from a subdirectory finds the note" "$(start startup "${PROJ}/src")" "An earlier session left a note: ${NOTE}"
has "startup in a linked worktree finds the note" "$(start startup "${TMP}/wt")" "An earlier session left a note: ${NOTE}"

printf '\n%s== Only a real start ==%s\n' "$DIM" "$RESET"
mkdir -p "${SDIR}/lanes"; printf 'title: a\n' > "${SDIR}/lanes/a.task"
for src in compact clear resume fork; do
  O=$(start "$src")
  [[ -n "$O" ]] || fail "$src: the hook still emits its context" "empty output"
  lacks "$src: no new-session text" "$O" "An earlier session left a note"
  lacks "$src: no lanes line"       "$O" "lanes: "
done
has "compact: the post-compaction note is still there" "$(start compact)" "resumed immediately after native context compaction"
rm -f "${SDIR}/lanes/a.task"

printf '\n%s== Switches ==%s\n' "$DIM" "$RESET"
lacks "a lane is told nothing"         "$(ORCH_LANE=a start startup)" "An earlier session left a note"
O=$(ORCH_ONE_JOB=1 start startup)
has   "a session launched for one job still gets the meta-skill" "$O" "Using LLM Orchestrator"
lacks "a session launched for one job is not pointed at the note" "$O" "An earlier session left a note"
printf 'title: a\n' > "${SDIR}/lanes/a.task"
lacks "a session launched for one job gets no lanes line" "$(ORCH_ONE_JOB=1 start startup)" "lanes: "
rm -f "${SDIR}/lanes/a.task"
lacks "the minimal profile is silent"  "$(ORCH_HOOK_PROFILE=minimal start startup)" "An earlier session left a note"
lacks "orch-handoff-nudge disabled is silent" "$(ORCH_DISABLED_HOOKS=orch-handoff-nudge start startup)" "An earlier session left a note"

printf '\n%s== Open lanes ==%s\n' "$DIM" "$RESET"
mkdir -p "${SDIR}/lanes/done"
printf 'title: a\n' > "${SDIR}/lanes/a.task"; printf 'title: b\n' > "${SDIR}/lanes/b.task"
printf 'title: old\n' > "${SDIR}/lanes/done/old.task"; printf 'lead\n' > "${SDIR}/lanes/lead"
OUT=$(start startup)
has "two open tasks add the lanes line"  "$OUT" "lanes: 2 open; run orch-lane.sh status"
has "the note pointer is still there"    "$OUT" "An earlier session left a note"

printf '\n%s== A note older than 7 days ==%s\n' "$DIM" "$RESET"
python3 -c 'import os,sys,time; t=time.time()-8*86400; os.utime(sys.argv[1],(t,t))' "${NOTE}"
OUT=$(start startup)
lacks "an 8-day-old note is not shown"        "$OUT" "An earlier session left a note"
has   "open lanes are reported without a note" "$OUT" "lanes: 2 open; run orch-lane.sh status"
python3 -c 'import os,sys,time; t=time.time()-6*86400; os.utime(sys.argv[1],(t,t))' "${NOTE}"
has "a 6-day-old note is shown" "$(start startup)" "An earlier session left a note"

printf '\n%s== Cleared ==%s\n' "$DIM" "$RESET"
(cd "${PROJ}" && bash "${NOTE_SH}" clear)
[[ ! -e "${NOTE}" ]] && ok "clear removes the note" || fail "clear" "the note is still there"
rm -f "${SDIR}/lanes/a.task" "${SDIR}/lanes/b.task"
OUT=$(start startup)
lacks "cleared, lanes done: no pickup text" "$OUT" "An earlier session left a note"
lacks "cleared, lanes done: no lanes line (done tasks do not count)" "$OUT" "lanes: "
[[ "$OUT" == "$BASE" ]] && ok "the context is byte-identical to a project that never had a note" \
  || fail "nothing added" "the context differs from the no-note baseline"

printf '\n'
if (( FAIL == 0 )); then
  printf '%sPASS: test-new-session%s (%d checks)\n' "$GREEN" "$RESET" "$PASS"
  exit 0
else
  printf '%sFAIL: test-new-session — %d passed, %d failed.%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
  for c in "${FAILED[@]}"; do printf '  - %s\n' "$c"; done
  exit 1
fi
