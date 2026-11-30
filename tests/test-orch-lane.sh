#!/usr/bin/env bash
# Tests for scripts/orch-lane.sh — the lanes ledger and launcher.
# Hermetic: a throwaway git repo with a local bare origin, ORCH_HOME under
# mktemp -d, and stub `claude` and `gh` first on PATH. The claude stub records
# its arguments and prints output shaped like Claude Code 2.1.332's
# (`claude --bg`, `claude agents --json --all`). No real session starts.
# Bash 3.2 compatible. Exits non-zero on any failure.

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
git init -q --bare -b main "${TMP}/origin.git"
cd "${REPO}" || exit 1
git init -q -b main
git config user.email t@t.t; git config user.name t
printf '.worktrees/\n' > .gitignore; git add .gitignore; git commit -qm seed
git remote add origin "${TMP}/origin.git"; git push -q origin main; git remote set-head origin main
# The lead's checkout sits on a feature branch with a commit main does not have.
git checkout -q -b feature; echo f > feature.txt; git add feature.txt; git commit -qm feature

# Stub claude. `--bg` starts take ids from $TMP/next-id; `agents` answers from
# $TMP/agents.json; files in $TMP switch on failure modes; every call is logged.
export STUB_DIR="${TMP}"
cat > "${TMP}/bin/claude" <<'STUB'
#!/usr/bin/env bash
{ printf 'CALL'; for a in "$@"; do printf ' [%s]' "$a"; done; printf ' CWD=%s\n' "$PWD"; } >> "${STUB_DIR}/calls.log"
case "$1" in
  agents) [[ -f "${STUB_DIR}/agents-fail" ]] && exit 1; cat "${STUB_DIR}/agents.json" 2>/dev/null || echo '[]'; exit 0 ;;
  stop) [[ -f "${STUB_DIR}/stop-fail" ]] && exit 1; echo "stopped $2"; exit 0 ;;
esac
if [[ "$*" == *--resume* ]]; then
  sid=""; prev=""; for a in "$@"; do [[ "$prev" == "--resume" ]] && sid="$a"; prev="$a"; done
  if [[ -f "${STUB_DIR}/copy-on-resume" ]]; then
    echo "note: session ${sid:0:8} is already running in the background, so this started a copy as ffffffff."
    printf 'backgrounded · ffffffff\n'
  elif [[ -f "${STUB_DIR}/resume-silent" ]]; then
    echo "something unexpected"
  else
    printf 'backgrounded · %s\n' "${sid:0:8}"
  fi
  exit 0
fi
if [[ -f "${STUB_DIR}/bg-silent" ]]; then
  n="$(cat "${STUB_DIR}/next-id")"
  printf '[{"id":"%s","cwd":"%s","kind":"background","startedAt":1,"sessionId":"%s-0000","name":"lane-S1","state":"working"}]\n' "$n" "$PWD" "$n" > "${STUB_DIR}/agents.json"
  echo "Starting background service…"; exit 0
fi
if [[ -f "${STUB_DIR}/bg-fail" ]]; then
  echo "Workspace not trusted. Run \`claude\` in $PWD once and accept the trust prompt, then retry."; exit 1
fi
n="$(cat "${STUB_DIR}/next-id")"; name=""; prev=""
for a in "$@"; do [[ "$prev" == "--name" ]] && name="$a"; prev="$a"; done
printf '[{"id":"%s","cwd":"%s","kind":"background","startedAt":1,"sessionId":"%s-7de3-4c00-8de8-37be4133bd33","name":"%s","status":"busy","state":"working"}]\n' \
  "$n" "$PWD" "$n" "$name" > "${STUB_DIR}/agents.json"
printf 'backgrounded · %s · %s\n' "$n" "$name"
STUB
# Stub gh: `gh pr list` answers from $TMP/pr.json.
cat > "${TMP}/bin/gh" <<'STUB'
#!/usr/bin/env bash
cat "${STUB_DIR}/pr.json" 2>/dev/null || echo '[]'
STUB
chmod +x "${TMP}/bin/claude" "${TMP}/bin/gh"
export PATH="${TMP}/bin:${PATH}"
echo d3e50fc2 > "${TMP}/next-id"
set_state() { sed -i.bak "s/\"state\":\"[a-z]*\"/\"state\":\"$1\"/" "${TMP}/agents.json"; }

run() { bash "$SCRIPT" "$@"; }
HASH="$(bash -c '. "'"${ROOT}"'/scripts/lib/orch-project.sh"; orch_project_hash')"
LANES="${ORCH_HOME}/sessions/${HASH}/lanes"
SID1="d3e50fc2-7de3-4c00-8de8-37be4133bd33"

printf '%s== add ==%s\n' "$DIM" "$RESET"
run add T1 "First task" --ticket "tickets/T1.md
second line of the ticket" >/dev/null; rc=$?
[[ $rc -eq 0 && -f "${LANES}/T1.task" ]] && ok "add writes T1.task" || fail "add T1" "rc=$rc"
grep -qx 'status: ready' "${LANES}/T1.task" && grep -qx 'ticket: tickets/T1.md second line of the ticket' "${LANES}/T1.task" \
  && ok "new task is ready; a multi-line ticket is flattened to one line" || fail "T1 fields" "$(cat "${LANES}/T1.task")"
run add T2 "Second" --blocked-by T1 >/dev/null
grep -qx 'blocked_by: T1' "${LANES}/T2.task" && ok "add records blocked_by" || fail "blocked_by"
run add T1 "Again" >/dev/null 2>&1; [[ $? -ne 0 ]] && ok "adding an existing id is refused" || fail "duplicate add"
run add 'bad/id' "x" >/dev/null 2>&1; [[ $? -ne 0 ]] && ok "an id with a slash is refused" || fail "bad id"
for opt in --ticket --blocked-by; do
  ( run add X9 "x" "$opt" >/dev/null 2>&1 ) & p=$!; sleep 0; n=0
  while kill -0 $p 2>/dev/null && [[ $n -lt 50 ]]; do sleep 0.1; n=$((n+1)); done
  if kill -0 $p 2>/dev/null; then kill $p; fail "add $opt with no value hangs"
  else wait $p; [[ $? -ne 0 && ! -f "${LANES}/X9.task" ]] && ok "add $opt with no value fails" || fail "add $opt no value"; fi
done

printf '\n%s== start refuses what is not startable ==%s\n' "$DIM" "$RESET"
err="$(run start T2 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"waits on T1"* ]] && ok "start refuses a task whose blocker has not landed" || fail "blocked start" "rc=$rc $err"
[[ ! -d .worktrees/T2 ]] && ok "no worktree made for the blocked task" || fail "blocked worktree"
run start T1 --bogus >/dev/null 2>&1; [[ $? -ne 0 && ! -d .worktrees/T1 ]] && ok "start rejects an unknown argument" || fail "unknown arg"

printf '\n%s== start: launch failure rolls back ==%s\n' "$DIM" "$RESET"
touch "${TMP}/bg-fail"
err="$(run start T1 2>&1)"; rc=$?
rm -f "${TMP}/bg-fail"
[[ $rc -ne 0 && "$err" == *"Workspace not trusted"* ]] && ok "start reports claude's own words" || fail "bg fail msg" "$err"
[[ ! -d .worktrees/T1 && ! -d "${ORCH_HOME}/sessions/${HASH}/owners/T1" ]] && grep -qx 'status: ready' "${LANES}/T1.task" \
  && ok "worktree and claim removed; task still ready" || fail "rollback"

printf '\n%s== start ==%s\n' "$DIM" "$RESET"
: > "${TMP}/calls.log"
out="$(run start T1 --model haiku 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "start T1 exits 0 (the retry after a failed launch works)" || fail "start T1" "rc=$rc $out"
[[ -d .worktrees/T1 ]] && git show-ref --verify --quiet refs/heads/orch/lanes/T1 \
  && ok "worktree .worktrees/T1 on branch orch/lanes/T1" || fail "worktree/branch"
[[ "$(git -C .worktrees/T1 rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] \
  && ok "lane is based on origin/main, not the lead's feature branch" || fail "lane base"
call="$(cat "${TMP}/calls.log")"
[[ "$call" == *"[--bg] [--name] [lane-T1]"* && "$call" == *"[--model] [haiku]"* && "$call" == *"[--settings] [${LANES}/T1.settings.json]"* ]] \
  && ok "launched with --bg --name lane-T1 --settings <file> --model haiku" || fail "launch args" "$call"
[[ "$call" == *"CWD=$(cd .worktrees/T1 && pwd -P)"* || "$call" == *"CWD=${REPO}/.worktrees/T1"* ]] \
  && ok "launched from inside the worktree" || fail "launch cwd" "$call"
[[ "$call" == *"You are lane T1 of repo."* && "$call" == *"skills/lanes/references/lane.md"* ]] \
  && ok "kickoff names the lane and the lane page" || fail "kickoff" "$call"
python3 -c '
import json,sys; s=json.load(open(sys.argv[1])); d=s["permissions"]["deny"]
assert s["env"]["ORCH_LANE"]=="T1"; assert s["permissions"]["defaultMode"]=="auto"
assert "Bash(gh pr merge:*)" in d and "Bash(git push * main)" in d and "Bash(git push *:main)" in d
assert not any("<base>" in r for r in d); assert s["crossSessionInbound"]=="accept"
' "${LANES}/T1.settings.json" 2>/dev/null && ok "settings: ORCH_LANE=T1, auto, merge and push to main denied, inbound accept" || fail "settings content" "$(cat "${LANES}/T1.settings.json")"
grep -qx 'status: running' "${LANES}/T1.task" && grep -qx "session: ${SID1}" "${LANES}/T1.task" \
  && grep -qx 'attempts: 1' "${LANES}/T1.task" && ok "task records running, sessionId and attempts 1" || fail "running fields" "$(cat "${LANES}/T1.task")"
run start T1 >/dev/null 2>&1; [[ $? -ne 0 ]] && ok "start refuses a task that is not ready" || fail "start running task"

printf '\n%s== status ==%s\n' "$DIM" "$RESET"
run add T3 "Third" >/dev/null
st="$(run status 2>&1)"
[[ "$st" == *"T1  running  lane-T1 is working; no pull request yet"* ]] && ok "status shows live state and no PR" || fail "status live" "$st"
[[ "$st" == *"T2  waiting on T1"* ]] && ok "status shows the blocked task" || fail "status blocked" "$st"
[[ "$(printf '%s\n' "$st" | tail -n 1)" == "ready and unassigned: T3" ]] && ok "last line: ready and unassigned: T3" || fail "status last line" "$st"
echo '[{"number":12,"state":"OPEN","isDraft":false}]' > "${TMP}/pr.json"; set_state done
st="$(run status 2>&1)"
[[ "$st" == *"lane-T1 is done; PR #12 handed in: read its card"* ]] && ok "status shows a handed-in PR" || fail "status handed in" "$st"
touch "${TMP}/agents-fail"
st="$(run status 2>&1)"; rc=$?
rm -f "${TMP}/agents-fail"
[[ $rc -ne 0 && "$st" == *"could not ask Claude Code"* && "$st" == *"lane-T1 is unknown"* \
   && "$(printf '%s\n' "$st" | tail -n 1)" == "ready and unassigned: T3" ]] \
  && ok "status still lists tasks, marks state unknown, ends with the ready line, exits non-zero" || fail "agents fail" "rc=$rc $st"

printf '\n%s== fix ==%s\n' "$DIM" "$RESET"
set_state working; : > "${TMP}/calls.log"
err="$(run fix T1 "more" 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"SendMessage"* ]] && ! grep -q '\[stop\]' "${TMP}/calls.log" \
  && ok "fix refuses a working lane and does not stop it" || fail "fix working" "$err"
set_state done; : > "${TMP}/calls.log"
out="$(run fix T1 "address the review" 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "fix exits 0" || fail "fix rc" "$out"
grep -q '^CALL \[stop\] \[d3e50fc2\]' "${TMP}/calls.log" && ok "fix stops the lingering process first" || fail "fix stop" "$(cat "${TMP}/calls.log")"
grep -q "\[--resume\] \[${SID1}\] \[--bg\].*\[address the review\]" "${TMP}/calls.log" \
  && ok "fix resumes the same sessionId with the words" || fail "fix resume" "$(cat "${TMP}/calls.log")"
! grep -q '\[--resume\].*\[--settings\]' "${TMP}/calls.log" && ok "fix passes no flags, so Claude keeps the lane's saved settings" || fail "fix flags"
touch "${TMP}/copy-on-resume"; : > "${TMP}/calls.log"
run fix T1 "again" >/dev/null 2>&1; rc=$?
rm -f "${TMP}/copy-on-resume"
[[ $rc -ne 0 ]] && grep -q '^CALL \[stop\] \[ffffffff\]' "${TMP}/calls.log" \
  && ok "fix reports a copy and stops it" || fail "fix copy" "$(cat "${TMP}/calls.log")"
touch "${TMP}/copy-on-resume" "${TMP}/stop-fail"
err="$(run fix T1 "again" 2>&1)"; rc=$?
rm -f "${TMP}/copy-on-resume" "${TMP}/stop-fail"
[[ $rc -ne 0 && "$err" == *"still running"*"claude stop ffffffff"* ]] && ok "fix says a copy it could not stop is still running" || fail "fix copy stop fail" "$err"
: > "${TMP}/calls.log"
run fix T1 "- a bullet" >/dev/null 2>&1
grep -q '\[--bg\] \[ - a bullet\]' "${TMP}/calls.log" && ok "fix keeps words starting with - from reading as an option" || fail "fix dash" "$(cat "${TMP}/calls.log")"
touch "${TMP}/resume-silent"
run fix T1 "again" >/dev/null 2>&1; rc=$?
rm -f "${TMP}/resume-silent"
[[ $rc -ne 0 ]] && ok "fix fails when claude names no session" || fail "fix empty id"
grep -qx "session: ${SID1}" "${LANES}/T1.task" && ok "session id unchanged after fix" || fail "fix session"

printf '\n%s== done ==%s\n' "$DIM" "$RESET"
err="$(run done T1 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"not merged"* && -d .worktrees/T1 ]] && ok "done refuses while the PR is not merged" || fail "done unmerged" "$err"
err="$(run done T3 2>&1)"; rc=$?
[[ $rc -ne 0 && -f "${LANES}/T3.task" ]] && ok "done refuses a task that never started" || fail "done ready" "$err"
mkdir -p "${ORCH_HOME}/sessions/${HASH}/owners/T1"; mv "${ORCH_HOME}/sessions/${HASH}/owners/T1/meta" "${TMP}/meta.keep"
printf 'someone\tb\tw\t0\n' > "${ORCH_HOME}/sessions/${HASH}/owners/T1/meta"
echo '[{"number":12,"state":"MERGED","isDraft":false}]' > "${TMP}/pr.json"
run done T1 >/dev/null 2>&1; rc=$?
[[ $rc -ne 0 && -d .worktrees/T1 ]] && ok "done checks the claim owner before removing anything" || fail "done owner"
mv -f "${TMP}/meta.keep" "${ORCH_HOME}/sessions/${HASH}/owners/T1/meta"
out="$(run done T1 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "done exits 0 once the PR is merged" || fail "done rc" "$out"
[[ ! -d .worktrees/T1 ]] && ok "worktree removed" || fail "worktree still there"
[[ -f "${LANES}/done/T1.task" && ! -f "${LANES}/T1.task" ]] && grep -qx 'status: landed' "${LANES}/done/T1.task" \
  && ok "task marked landed and moved to done/" || fail "done file"
[[ ! -d "${ORCH_HOME}/sessions/${HASH}/owners/T1" ]] && ok "worktree claim released" || fail "claim released"
st="$(run status 2>&1)"
[[ "$(printf '%s\n' "$st" | tail -n 1)" == "ready and unassigned: T2, T3" ]] && ok "T2 is ready once T1 landed" || fail "after done" "$st"
run done T3 --dropped >/dev/null 2>&1
grep -qx 'status: dropped' "${LANES}/done/T3.task" 2>/dev/null && ok "done --dropped files a task as dropped" || fail "dropped"
run add T4 "after dropped" --blocked-by T3 >/dev/null
[[ "$(run status 2>&1)" == *"T4  waiting on T3"* ]] && ok "a dropped blocker does not unblock" || fail "dropped unblocks"

printf '\n%s== second round ==%s\n' "$DIM" "$RESET"
run add S1 "silent start" >/dev/null; echo bbbbbbbb > "${TMP}/next-id"; touch "${TMP}/bg-silent"
run start S1 >/dev/null 2>&1; rm -f "${TMP}/bg-silent"
[[ -d .worktrees/S1 ]] && grep -qx 'status: running' "${LANES}/S1.task" && grep -qx 'session: bbbbbbbb-0000' "${LANES}/S1.task" \
  && ok "start with no backgrounded line but a listed lane-S1 records it running" || fail "silent start" "$(cat "${LANES}/S1.task")"
sed -i.bak "s/^session: .*/session: bbbbbbbb/" "${LANES}/S1.task"; : > "${TMP}/calls.log"
err="$(run fix S1 "x" 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"working"* ]] && ! grep -q '\[stop\]\|--resume' "${TMP}/calls.log" \
  && ok "fix finds a working lane by its short id and refuses" || fail "fix short id" "$err"
err="$(run done S1 --dropped 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"stop it first"* && -d .worktrees/S1 ]] && ok "done --dropped refuses a working lane" || fail "drop working" "$err"
rm -rf "${ORCH_HOME}/sessions/${HASH}/owners/S1"; set_state done
err="$(run done S1 --dropped 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"no worktree claim"* && -d .worktrees/S1 ]] && ok "done refuses when no claim is recorded" || fail "no claim" "$err"

printf '\n%s== concurrency ==%s\n' "$DIM" "$RESET"
for i in 1 2 3 4 5 6; do run add C1 "racer ${i}" >/dev/null 2>&1 & done; wait
n="$(grep -c '^title: racer' "${LANES}/C1.task")"
[[ "$n" == "1" && "$(wc -l < "${LANES}/C1.task" | tr -d ' ')" == "10" ]] && ok "six concurrent adds of one id leave one whole file" || fail "concurrent add" "$(cat "${LANES}/C1.task")"
echo aaaaaaaa > "${TMP}/next-id"
run start C1 >"${TMP}/s1" 2>&1 & run start C1 >"${TMP}/s2" 2>&1 & wait
wins="$(grep -l '^started lane-C1' "${TMP}/s1" "${TMP}/s2" | wc -l | tr -d ' ')"
[[ "$wins" == "1" ]] && ok "two concurrent starts: exactly one launches" || fail "concurrent start" "$(cat "${TMP}/s1" "${TMP}/s2")"
grep -qx 'status: running' "${LANES}/C1.task" && [[ "$(grep -c '^status: ' "${LANES}/C1.task")" == "1" ]] \
  && ok "task file still whole after the race" || fail "race file" "$(cat "${LANES}/C1.task")"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]] || { printf 'failed: %s\n' "${FAILED[*]}"; exit 1; }
