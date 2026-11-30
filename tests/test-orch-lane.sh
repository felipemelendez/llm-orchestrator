#!/usr/bin/env bash
# Tests for scripts/orch-lane.sh — the lanes ledger and launcher.
# Hermetic: a throwaway git repo, ORCH_HOME under mktemp -d, and a stub
# `claude` first on PATH that records its arguments and prints canned output
# shaped like Claude Code 2.1.332's (`claude --bg`, `claude agents --json --all`).
# No real session starts. Bash 3.2 compatible. Exits non-zero on any failure.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="${ROOT}/scripts/orch-lane.sh"

if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi
PASS=0; FAIL=0; FAILED=()
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED+=("$1"); }

[[ -f "$SCRIPT" ]] || { printf '%sFAIL%s — not found: %s\n' "$RED" "$RESET" "$SCRIPT"; exit 1; }

TMP="$(mktemp -d)"
trap 'cd /; rm -rf "${TMP}"' EXIT
export ORCH_HOME="${TMP}/orch"
REPO="${TMP}/repo"
mkdir -p "${REPO}" "${TMP}/bin"
cd "${REPO}" || exit 1
git init -q
git config user.email t@t.t; git config user.name t
printf '.worktrees/\n' > .gitignore; git add .gitignore; git commit -qm seed

# Stub claude. Each `--bg` start gets the next id from $TMP/next-id; the stub
# answers `agents --json --all` from $TMP/agents.json; every call is logged.
export STUB_DIR="${TMP}"
cat > "${TMP}/bin/claude" <<'STUB'
#!/usr/bin/env bash
{ printf 'CALL'; for a in "$@"; do printf ' [%s]' "$a"; done; printf ' CWD=%s\n' "$PWD"; } >> "${STUB_DIR}/calls.log"
case "$1" in
  agents) cat "${STUB_DIR}/agents.json" 2>/dev/null || echo '[]'; exit 0 ;;
  stop) echo "stopped $2"; exit 0 ;;
esac
if [[ "$*" == *--resume* ]]; then
  sid=""; prev=""; for a in "$@"; do [[ "$prev" == "--resume" ]] && sid="$a"; prev="$a"; done
  if [[ -f "${STUB_DIR}/copy-on-resume" ]]; then
    echo "note: session ${sid:0:8} is already running in the background, so this started a copy as ffffffff."
    printf 'backgrounded · ffffffff\n'
  else
    printf 'backgrounded · %s\n' "${sid:0:8}"
  fi
  exit 0
fi
n="$(cat "${STUB_DIR}/next-id")"; name=""; prev=""
for a in "$@"; do [[ "$prev" == "--name" ]] && name="$a"; prev="$a"; done
printf '[{"id":"%s","cwd":"%s","kind":"background","startedAt":1,"sessionId":"%s-7de3-4c00-8de8-37be4133bd33","name":"%s","status":"busy","state":"working"}]\n' \
  "$n" "$PWD" "$n" "$name" > "${STUB_DIR}/agents.json"
printf 'backgrounded · %s · %s\n' "$n" "$name"
STUB
chmod +x "${TMP}/bin/claude"
export PATH="${TMP}/bin:${PATH}"
echo d3e50fc2 > "${TMP}/next-id"

run() { bash "$SCRIPT" "$@"; }
HASH="$(bash -c '. '"${ROOT}"'/scripts/lib/orch-project.sh; orch_project_hash')"
LANES="${ORCH_HOME}/sessions/${HASH}/lanes"

printf '%s== add ==%s\n' "$DIM" "$RESET"
run add T1 "First task" --ticket tickets/T1.md >/dev/null; rc=$?
[[ $rc -eq 0 && -f "${LANES}/T1.task" ]] && ok "add writes T1.task" || fail "add T1" "rc=$rc"
grep -qx 'status: ready' "${LANES}/T1.task" && grep -qx 'ticket: tickets/T1.md' "${LANES}/T1.task" \
  && ok "new task is ready with its ticket" || fail "T1 fields" "$(cat "${LANES}/T1.task")"
run add T2 "Second" --blocked-by T1 >/dev/null
grep -qx 'blocked_by: T1' "${LANES}/T2.task" && ok "add records blocked_by" || fail "blocked_by"
run add T1 "Again" >/dev/null 2>&1; [[ $? -ne 0 ]] && ok "adding an existing id is refused" || fail "duplicate add"
run add 'bad/id' "x" >/dev/null 2>&1; [[ $? -ne 0 ]] && ok "an id with a slash is refused" || fail "bad id"

printf '\n%s== start refuses what is not startable ==%s\n' "$DIM" "$RESET"
err="$(run start T2 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"waits on T1"* ]] && ok "start refuses a task whose blocker has not landed" || fail "blocked start" "rc=$rc $err"
[[ ! -d .worktrees/T2 ]] && ok "no worktree made for the blocked task" || fail "blocked worktree"

printf '\n%s== start ==%s\n' "$DIM" "$RESET"
out="$(run start T1 --model haiku 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "start T1 exits 0" || fail "start T1" "rc=$rc $out"
[[ -d .worktrees/T1 ]] && git show-ref --verify --quiet refs/heads/orch/lanes/T1 \
  && ok "worktree .worktrees/T1 on branch orch/lanes/T1" || fail "worktree/branch"
call="$(cat "${TMP}/calls.log")"   # the one launch so far; the kickoff spans lines
[[ "$call" == *"[--name] [lane-T1]"* && "$call" == *"[--model] [haiku]"* && "$call" == *"[--settings] [${LANES}/T1.settings.json]"* ]] \
  && ok "launched with --bg --name lane-T1 --settings <file> --model haiku" || fail "launch args" "$call"
[[ "$call" == *"CWD=$(cd .worktrees/T1 && pwd -P)"* || "$call" == *"CWD=${REPO}/.worktrees/T1"* ]] \
  && ok "launched from inside the worktree" || fail "launch cwd" "$call"
[[ "$call" == *"You are lane T1 of repo."* && "$call" == *"skills/lanes/references/lane.md"* ]] \
  && ok "kickoff names the lane and the lane page" || fail "kickoff" "$call"
python3 -c '
import json,sys; s=json.load(open(sys.argv[1]))
assert s["env"]["ORCH_LANE"]=="T1"; assert s["permissions"]["defaultMode"]=="auto"
assert "Bash(gh pr merge:*)" in s["permissions"]["deny"]; assert s["crossSessionInbound"]=="accept"
' "${LANES}/T1.settings.json" 2>/dev/null && ok "settings: ORCH_LANE=T1, auto mode, merge denied, inbound accept" || fail "settings content"
grep -qx 'status: running' "${LANES}/T1.task" && grep -qx 'session: d3e50fc2-7de3-4c00-8de8-37be4133bd33' "${LANES}/T1.task" \
  && grep -qx 'attempts: 1' "${LANES}/T1.task" && ok "task records running, sessionId and attempts 1" || fail "running fields" "$(cat "${LANES}/T1.task")"
run start T1 >/dev/null 2>&1; [[ $? -ne 0 ]] && ok "start refuses a task that is not ready" || fail "start running task"

printf '\n%s== status ==%s\n' "$DIM" "$RESET"
run add T3 "Third" >/dev/null
st="$(run status 2>&1)"
[[ "$st" == *"T1  running  lane-T1 is working"* ]] && ok "status shows the running lane's live state" || fail "status live" "$st"
[[ "$st" == *"T2  waiting on T1"* ]] && ok "status shows the blocked task" || fail "status blocked" "$st"
[[ "$(printf '%s\n' "$st" | tail -n 1)" == "ready and unassigned: T3" ]] && ok "last line: ready and unassigned: T3" || fail "status last line" "$st"

printf '\n%s== fix ==%s\n' "$DIM" "$RESET"
: > "${TMP}/calls.log"
out="$(run fix T1 "address the review" 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "fix exits 0" || fail "fix rc" "$out"
grep -q '^CALL \[stop\] \[d3e50fc2\]' "${TMP}/calls.log" && ok "fix stops the lingering process first" || fail "fix stop" "$(cat "${TMP}/calls.log")"
grep -q '\[--resume\] \[d3e50fc2-7de3-4c00-8de8-37be4133bd33\] \[--bg\].*\[address the review\]' "${TMP}/calls.log" \
  && ok "fix resumes the same sessionId with the words" || fail "fix resume" "$(cat "${TMP}/calls.log")"
touch "${TMP}/copy-on-resume"
run fix T1 "again" >/dev/null 2>&1; [[ $? -ne 0 ]] && ok "fix reports when Claude started a copy instead" || fail "fix copy"
rm -f "${TMP}/copy-on-resume"
grep -qx 'session: d3e50fc2-7de3-4c00-8de8-37be4133bd33' "${LANES}/T1.task" && ok "session id unchanged after fix" || fail "fix session"

printf '\n%s== done ==%s\n' "$DIM" "$RESET"
out="$(run done T1 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "done exits 0" || fail "done rc" "$out"
[[ ! -d .worktrees/T1 ]] && ok "worktree removed" || fail "worktree still there"
[[ -f "${LANES}/done/T1.task" && ! -f "${LANES}/T1.task" ]] && grep -qx 'status: landed' "${LANES}/done/T1.task" \
  && ok "task marked landed and moved to done/" || fail "done file"
[[ ! -d "${ORCH_HOME}/sessions/${HASH}/owners/T1" ]] && ok "worktree claim released" || fail "claim released"
st="$(run status 2>&1)"
[[ "$(printf '%s\n' "$st" | tail -n 1)" == "ready and unassigned: T2, T3" ]] && ok "T2 is ready once T1 landed" || fail "after done" "$st"

printf '\n%s== concurrency ==%s\n' "$DIM" "$RESET"
for i in 1 2 3 4 5 6; do run add C1 "racer ${i}" >/dev/null 2>&1 & done; wait
n="$(grep -c '^title: racer' "${LANES}/C1.task")"
[[ "$n" == "1" && "$(wc -l < "${LANES}/C1.task" | tr -d ' ')" == "11" ]] && ok "six concurrent adds of one id leave one whole file" || fail "concurrent add" "$(cat "${LANES}/C1.task")"
echo aaaaaaaa > "${TMP}/next-id"
run start C1 >"${TMP}/s1" 2>&1 & run start C1 >"${TMP}/s2" 2>&1 & wait
wins="$(grep -l '^started lane-C1' "${TMP}/s1" "${TMP}/s2" | wc -l | tr -d ' ')"
[[ "$wins" == "1" ]] && ok "two concurrent starts: exactly one launches" || fail "concurrent start" "$(cat "${TMP}/s1" "${TMP}/s2")"
grep -qx 'status: running' "${LANES}/C1.task" && [[ "$(grep -c '^status: ' "${LANES}/C1.task")" == "1" ]] \
  && ok "task file still whole after the race" || fail "race file" "$(cat "${LANES}/C1.task")"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]] || { printf 'failed: %s\n' "${FAILED[*]}"; exit 1; }
