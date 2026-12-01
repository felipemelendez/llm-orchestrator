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
export HOME="${TMP}/home"; mkdir -p "${HOME}"   # the built-in account chooser reads ~/.claude*: never the real ones
export ORCH_LANE_RETRY_WAIT=0   # fix waits this long before its second resume; the suite does not
unset CLAUDE_CODE_SESSION_ID CLAUDE_CONFIG_DIR ORCH_LANE_ENV ORCH_LANE ORCH_LEAD   # this suite may itself run inside a session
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
{ printf 'CALL'; for a in "$@"; do printf ' [%s]' "$a"; done; printf '%s' "${ORCH_LANE:+ LANE=${ORCH_LANE}}"; printf '%s' "${ORCH_ONE_JOB:+ ONEJOB=${ORCH_ONE_JOB}}"; printf ' CWD=%s CFG=%s\n' "$PWD" "${CLAUDE_CONFIG_DIR:-}"; } >> "${STUB_DIR}/calls.log"
case "$1" in
  agents) [[ -f "${STUB_DIR}/agents-fail" ]] && exit 1
          [[ -f "${STUB_DIR}/agents-fail-other" && "${CLAUDE_CONFIG_DIR:-}" == "${STUB_DIR}/other" ]] && exit 1; 
          # After a stop with slow-release set, the next two listings still show the process.
          if [[ -s "${STUB_DIR}/pid-polls" ]]; then
            n="$(cat "${STUB_DIR}/pid-polls")"; if [[ $n -gt 1 ]]; then echo $((n-1)) > "${STUB_DIR}/pid-polls"; else rm -f "${STUB_DIR}/pid-polls"; fi
            sed 's/{/{"pid":77,/g' "${STUB_DIR}/agents.json"; exit 0
          fi
          cat "${STUB_DIR}/agents.json" 2>/dev/null || echo '[]'; exit 0 ;;
  stop) [[ -f "${STUB_DIR}/stop-fail" ]] && exit 1; [[ -f "${STUB_DIR}/slow-release" ]] && echo 2 > "${STUB_DIR}/pid-polls"; echo "stopped $2"; exit 0 ;;
  -p) [[ -f "${STUB_DIR}/relay-hang" ]] && sleep 30
      [[ -f "${STUB_DIR}/relay-fail" ]] && { echo "No agent named 'repo-f9' is reachable"; exit 0; }; echo sent; exit 0 ;;
esac
if [[ "$*" == *--resume* ]]; then
  sid=""; prev=""; for a in "$@"; do [[ "$prev" == "--resume" ]] && sid="$a"; prev="$a"; done
  if [[ -f "${STUB_DIR}/copy-on-resume" || -f "${STUB_DIR}/copy-once" ]]; then
    rm -f "${STUB_DIR}/copy-once"
    echo "note: session ${sid:0:8} is already running in the background, so this started a copy as ffffffff."
    printf 'backgrounded · ffffffff\n'
  elif [[ -f "${STUB_DIR}/resume-silent" ]]; then
    echo "something unexpected"
  else
    echo "Starting background service…"
    echo "note: woke session ${sid:0:8} with its saved options (--name, --settings, --plugin-dir, --model)."
    printf 'backgrounded · %s · lane-x\n' "${sid:0:8}"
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
if [[ -f "${STUB_DIR}/bg-silent-old" ]]; then
  printf '[{"id":"01d01d01","sessionId":"01d01d01-0000","name":"%s","state":"stopped"},{"id":"%s","sessionId":"%s-0000","name":"%s","state":"working"}]\n' "$name" "$n" "$n" "$name" > "${STUB_DIR}/agents.json"
  echo "Starting background service…"; exit 0
fi
printf '[{"id":"%s","cwd":"%s","kind":"background","startedAt":1,"sessionId":"%s-7de3-4c00-8de8-37be4133bd33","name":"%s","status":"busy","state":"working"}]\n' \
  "$n" "$PWD" "$n" "$name" > "${STUB_DIR}/agents.json"
printf 'backgrounded · %s · %s\n' "$n" "$name"
STUB
# Stub gh: `gh pr list` answers from $TMP/pr.json.
cat > "${TMP}/bin/gh" <<'STUB'
#!/usr/bin/env bash
cat "${STUB_DIR}/pr.json" 2>/dev/null || echo '[]'
STUB
# Stub osascript: the owner's notifications land in $TMP/notify.log, never on a screen.
cat > "${TMP}/bin/osascript" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do :; done; printf '%s\n' "$a" >> "${STUB_DIR}/notify.log"
STUB
chmod +x "${TMP}/bin/claude" "${TMP}/bin/gh" "${TMP}/bin/osascript"
# wait_for <command>: the hooks hand their work to a detached process; wait up to 10 s for its result.
wait_for() { local n=0; until eval "$1" 2>/dev/null; do sleep 0.2; n=$((n+1)); [[ $n -lt 50 ]] || return 1; done; }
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
  && [[ "$call" == *"[--plugin-dir] [${ROOT}]"* ]] \
  && ok "launched with --bg --name lane-T1 --settings <file> --plugin-dir <plugin> --model haiku" || fail "launch args" "$call"
[[ "$call" == *"CWD=$(cd .worktrees/T1 && pwd -P)"* || "$call" == *"CWD=${REPO}/.worktrees/T1"* ]] \
  && ok "launched from inside the worktree" || fail "launch cwd" "$call"
[[ "$call" == *"You are lane T1 of repo."* && "$call" == *"skills/lanes/references/lane.md"* && "$call" == *"session recorded in ${LANES}/lead. It can be replaced"* ]] \
  && ok "kickoff names the lane, the lane page and where the lead is recorded" || fail "kickoff" "$call"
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
touch "${TMP}/slow-release"; : > "${TMP}/calls.log"
out="$(run fix T1 "after a slow stop" 2>&1)"; rc=$?; rm -f "${TMP}/slow-release" "${TMP}/pid-polls"
[[ $rc -eq 0 && "$(sed -n '/\[stop\]/,$p' "${TMP}/calls.log" | cut -d' ' -f2 | tr '\n' ' ')" == "[stop] [agents] [agents] [agents] [--resume] " ]] \
  && ok "fix waits until the stopped session's process has left the listing (two polls here), then resumes" || fail "fix slow stop" "rc=$rc $out $(cat "${TMP}/calls.log")"
touch "${TMP}/copy-once"; : > "${TMP}/calls.log"
out="$(run fix T1 "second try" 2>&1)"; rc=$?; rm -f "${TMP}/copy-once"
[[ $rc -eq 0 && "$out" == "resumed lane-T1 (session ${SID1})" && "$(grep -c '\[--resume\]' "${TMP}/calls.log")" -eq 2 ]] && grep -q '^CALL \[stop\] \[ffffffff\]' "${TMP}/calls.log" \
  && ok "a first resume that starts a copy: the copy is stopped and the second resume continues in place" || fail "fix retry" "rc=$rc $out $(cat "${TMP}/calls.log")"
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
! git show-ref --verify --quiet refs/heads/orch/lanes/T1 && [[ "$out" != *"kept the local branch"* ]] && ok "done deletes the merged lane branch" || fail "done branch" "$out"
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

printf '\n%s== usage limit, project settings, restart ==%s\n' "$DIM" "$RESET"
mkdir -p .llm-orchestrator
cat > .llm-orchestrator/lane-settings.json <<'JSON'
{"fallbackModel": ["sonnet"], "enabledPlugins": {"big@market": false},
 "permissions": {"deny": ["Bash(rm -rf:*)", "Bash(gh pr merge:*)"]}}
JSON
run add L1 "limit lane" --ticket tickets/L1.md >/dev/null
echo cccccccc > "${TMP}/next-id"; echo '[]' > "${TMP}/pr.json"
run start L1 --model sonnet >/dev/null 2>&1; rc=$?
LSID="cccccccc-7de3-4c00-8de8-37be4133bd33"
[[ $rc -eq 0 ]] && grep -qx "session: ${LSID}" "${LANES}/L1.task" && ok "start L1 with project lane settings" || fail "start L1" "rc=$rc"
python3 -c '
import json,sys; s=json.load(open(sys.argv[1])); d=s["permissions"]["deny"]
assert s["autoContinueAtUsageLimit"] is False
h=s["hooks"]["StopFailure"][0]; assert h["matcher"]=="rate_limit"
c=h["hooks"][0]["command"]; assert "scripts/orch-lane.sh" in c and c.endswith(" at-limit L1") and "<" not in c
' "${LANES}/L1.settings.json" 2>/dev/null && ok "settings: no auto-continue at a usage limit; StopFailure rate_limit hook marks this lane" || fail "limit settings" "$(cat "${LANES}/L1.settings.json")"
python3 -c '
import json,sys; s=json.load(open(sys.argv[1])); d=s["permissions"]["deny"]
assert s["fallbackModel"]==["sonnet"] and s["enabledPlugins"]=={"big@market": False}
assert "Bash(rm -rf:*)" in d and "Bash(git push * main)" in d and d.count("Bash(gh pr merge:*)")==1
assert s["permissions"]["defaultMode"]=="auto" and s["env"]["ORCH_LANE"]=="L1"
' "${LANES}/L1.settings.json" 2>/dev/null && ok "project lane-settings.json is merged over the template; deny rules append" || fail "merged settings" "$(cat "${LANES}/L1.settings.json")"
python3 -c 'import os,stat,sys; assert stat.S_IMODE(os.stat(sys.argv[1]).st_mode)==0o600' "${LANES}/L1.settings.json" 2>/dev/null \
  && ok "the settings file is readable by its owner only" || fail "settings mode"
grep -qx 'config_dir: default' "${LANES}/L1.task" && grep -qx 'model: sonnet' "${LANES}/L1.task" \
  && ok "start records the account folder in use and the model" || fail "start records" "$(cat "${LANES}/L1.task")"
ENVS="$(python3 -c 'import json,sys; print(" ".join("%s=%s" % kv for kv in json.load(open(sys.argv[1]))["env"].items()))' "${LANES}/L1.settings.json")"
HOOK="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["StopFailure"][0]["hooks"][0]["command"])' "${LANES}/L1.settings.json")"
( cd .worktrees/L1 && printf '{"session_id":"some-other-session","hook_event_name":"StopFailure"}' | bash -c "${HOOK}" )
grep -qx 'status: running' "${LANES}/L1.task" && ok "the limit hook from a session the ledger does not record changes nothing" || fail "stale hook" "$(cat "${LANES}/L1.task")"
# shellcheck disable=SC2086
( cd .worktrees/L1 && printf '{"session_id":"%s","hook_event_name":"StopFailure"}' "${LSID}" | env -i HOME="${HOME}" PATH="${PATH}" STUB_DIR="${TMP}" ${ENVS} bash -c "${HOOK}" ); rc=$?
[[ $rc -eq 0 ]] && grep -qx 'status: at-limit' "${LANES}/L1.task" && grep -q '^limit_at: 20[0-9-]*T[0-9:]*Z$' "${LANES}/L1.task" \
  && ok "the hook, with only the settings env (ORCH_HOME included), marks the task at-limit with the time" || fail "limit hook" "rc=$rc $(cat "${LANES}/L1.task")"
wait_for 'grep -q "^Lane L1 (limit lane) met its usage limit and was not restarted: no other account" "${TMP}/notify.log"' && grep -qx 'status: at-limit' "${LANES}/L1.task" \
  && ok "with no account script the lane stays at-limit and the owner is told, naming the ticket" || fail "limit notice" "$(cat "${TMP}/notify.log" 2>/dev/null)"
st="$(run status 2>&1)"
[[ "$(printf '%s\n' "$st" | grep '^L1 ')" =~ ^L1\ \ at-limit\ \ limit\ lane\ \ lane-L1\ met\ its\ usage\ limit\ at\ 20.*restart\ it\ with:\ orch-lane.sh\ restart\ L1$ ]] \
  && ok "status shows the at-limit lane; the line ends with its restart command" || fail "status at-limit" "$st"
err="$(run fix L1 "continue" 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"orch-lane.sh restart L1"* ]] && ok "fix on an at-limit lane points to restart" || fail "fix at-limit" "$err"

cat > "${TMP}/acct.sh" <<'ACCT'
#!/usr/bin/env bash
printf '%s|%s\n' "$1" "$2" >> "${STUB_DIR}/acct.log"
[[ -f "${STUB_DIR}/acct-fail" ]] && exit 1
echo "choosing the second account"
echo "EXTRA_KEY=from-script"
case ",$2," in *"/acct2,"*) echo "CLAUDE_CONFIG_DIR=${STUB_DIR}/acct3" ;; *) echo "CLAUDE_CONFIG_DIR=${STUB_DIR}/acct2" ;; esac
ACCT
chmod +x "${TMP}/acct.sh"; cp "${TMP}/acct.sh" acct-local.sh
touch "${TMP}/acct-fail"; : > "${TMP}/calls.log"
ORCH_LANE_ENV="${TMP}/acct.sh" run restart L1 >/dev/null 2>&1; rc=$?
rm -f "${TMP}/acct-fail"
[[ $rc -ne 0 && ! -s "${TMP}/calls.log" ]] && grep -qx 'status: at-limit' "${LANES}/L1.task" \
  && ok "restart with no account left stops nothing and starts nothing" || fail "no account" "$(cat "${TMP}/calls.log")"
head_before="$(git -C .worktrees/L1 rev-parse HEAD)"
echo dddddddd > "${TMP}/next-id"; : > "${TMP}/calls.log"; : > "${TMP}/acct.log"
out="$(ORCH_LANE_ENV="acct-local.sh" run restart L1 2>&1)"; rc=$?
rm -f acct-local.sh
[[ $rc -eq 0 && "$out" == *"restarted lane-L1"* ]] && ok "restart exits 0 (account script named without a slash is the project's file)" || fail "restart rc" "rc=$rc $out"
[[ "$(cat "${TMP}/acct.log")" == "L1|default" ]] && ok "the account script gets the task id and the accounts already tried" || fail "acct args" "$(cat "${TMP}/acct.log")"
stop_n="$(grep -n '^CALL \[stop\] \[cccccccc\]' "${TMP}/calls.log" | head -n 1 | cut -d: -f1)"
bg_n="$(grep -n '^CALL \[--bg\]' "${TMP}/calls.log" | head -n 1 | cut -d: -f1)"
[[ -n "$stop_n" && -n "$bg_n" && "$stop_n" -lt "$bg_n" ]] && ok "restart stops the old session before starting the new one" || fail "restart stop order" "$(cat "${TMP}/calls.log")"
bg="$(grep -A3 '^CALL \[--bg\]' "${TMP}/calls.log")"
[[ "$bg" == *"[--bg] [--name] [lane-L1] [--settings] [${LANES}/L1.settings.json]"* && "$bg" != *"--resume"* && "$bg" == *"CFG=${TMP}/acct2"* && "$bg" == *"[--model] [sonnet]"* ]] \
  && ok "a fresh session, not a resume, under the account the script chose, on the model it was started with" || fail "restart launch" "$bg"
[[ "$(grep -A3 '^CALL \[--bg\]' "${TMP}/calls.log")" == *"taking over"*"git log and git status"*"gh pr view"*"CWD="*"/.worktrees/L1 "* ]] \
  && ok "the recovery line says to read the ticket, git log, git status and the pull request, in the same worktree" || fail "recovery line" "$(cat "${TMP}/calls.log")"
[[ "$(git -C .worktrees/L1 rev-parse HEAD)" == "$head_before" && "$(git -C .worktrees/L1 rev-parse --abbrev-ref HEAD)" == "orch/lanes/L1" ]] \
  && ok "same worktree, same branch" || fail "restart worktree"
grep -qx 'status: running' "${LANES}/L1.task" && grep -qx 'session: dddddddd-7de3-4c00-8de8-37be4133bd33' "${LANES}/L1.task" \
  && grep -qx 'attempts: 1' "${LANES}/L1.task" && grep -qx "config_dir: ${TMP}/acct2" "${LANES}/L1.task" && grep -qx "tried: default,${TMP}/acct2" "${LANES}/L1.task" \
  && ok "ledger: running, new session, account recorded, and the limit did not count as an attempt" || fail "restart ledger" "$(cat "${LANES}/L1.task")"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["env"]["CLAUDE_CONFIG_DIR"]==sys.argv[2]' "${LANES}/L1.settings.json" "${TMP}/acct2" 2>/dev/null \
  && ok "the account variable is in the lane's settings env too" || fail "settings env"
printf '{"session_id":"%s"}' "${LSID}" | run at-limit L1
grep -qx 'status: running' "${LANES}/L1.task" && ok "a late limit hook from the replaced session does not mark the new one" || fail "late hook"
: > "${TMP}/calls.log"; run status >/dev/null 2>&1
grep -q "^CALL \[agents\].*CFG=${TMP}/acct2\$" "${TMP}/calls.log" && ok "status asks the lane's own account for its state" || fail "status cfg" "$(cat "${TMP}/calls.log")"
touch "${TMP}/stop-fail"; : > "${TMP}/calls.log"
err="$(run restart L1 2>&1)"; rc=$?
rm -f "${TMP}/stop-fail"
[[ $rc -ne 0 && "$err" == *"could not be stopped"* ]] && ! grep -q '\[--bg\]' "${TMP}/calls.log" \
  && ok "restart starts nothing when a working lane cannot be stopped" || fail "restart stop fail" "$err"
echo eeeeeeee > "${TMP}/next-id"
run restart L1 >/dev/null 2>&1
grep -qx 'attempts: 2' "${LANES}/L1.task" && grep -qx 'config_dir: default' "${LANES}/L1.task" \
  && ok "restarting a lane that was not at a limit counts as an attempt" || fail "restart attempts" "$(cat "${LANES}/L1.task")"
echo f0f0f0f0 > "${TMP}/next-id"; : > "${TMP}/calls.log"
CLAUDE_CONFIG_DIR="${TMP}/other" run restart L1 >/dev/null 2>&1
grep -q '^CALL \[stop\] \[eeeeeeee\] .* CFG=$' "${TMP}/calls.log" && grep -qx "config_dir: ${TMP}/other" "${LANES}/L1.task" \
  && ok "a successor lead on another account stops the old session on the account it was started on" || fail "restart other account" "$(cat "${TMP}/calls.log")"
touch "${TMP}/agents-fail-other"
st="$(run status 2>&1)"; rc=$?
rm -f "${TMP}/agents-fail-other"
[[ $rc -ne 0 && "$st" == *"lane-L1 is unknown"* && "$st" == *"lane-S1 is not listed"* ]] \
  && ok "one account that cannot be listed does not hide the lanes of another" || fail "status mixed accounts" "rc=$rc $st"
touch "${TMP}/bg-fail"; : > "${TMP}/notify.log"
out="$(CLAUDE_CONFIG_DIR="${TMP}/other" run restart L1 2>&1)"; rc=$?
rm -f "${TMP}/bg-fail"
[[ $rc -ne 0 && "$out" != *"restarted"* ]] && grep -qx 'session: f0f0f0f0-7de3-4c00-8de8-37be4133bd33' "${LANES}/L1.task" \
  && grep -q '^Lane L1 (limit lane) could not be restarted' "${TMP}/notify.log" \
  && ok "a restart whose launch fails records nothing and tells the owner" || fail "restart launch fail" "rc=$rc $out"
echo abababab > "${TMP}/next-id"; touch "${TMP}/bg-silent-old"
CLAUDE_CONFIG_DIR="${TMP}/other" run restart L1 >/dev/null 2>&1
rm -f "${TMP}/bg-silent-old"
grep -qx 'session: abababab-0000' "${LANES}/L1.task" \
  && ok "with no id printed, restart records the working session, not an older stopped one of the same name" || fail "restart name fallback" "$(cat "${LANES}/L1.task")"
run restart T2 >/dev/null 2>&1; [[ $? -ne 0 ]] && ok "restart refuses a task that never started" || fail "restart ready"
echo '{not json' > .llm-orchestrator/lane-settings.json
run add L2 "bad project settings" >/dev/null
err="$(run start L2 2>&1)"; rc=$?
rm -rf .llm-orchestrator
[[ $rc -ne 0 && "$err" == *".llm-orchestrator/lane-settings.json cannot be used"* && ! -d .worktrees/L2 ]] && grep -qx 'status: ready' "${LANES}/L2.task" \
  && ok "unreadable project lane settings: start says so and rolls back" || fail "bad project settings" "rc=$rc $err"

printf '\n%s== a lane at its limit restarts itself on the next account ==%s\n' "$DIM" "$RESET"
run add L3 "auto restart" >/dev/null; echo a3a3a3a3 > "${TMP}/next-id"; : > "${TMP}/notify.log"
ORCH_LANE_ENV="${TMP}/acct.sh" run start L3 >/dev/null 2>&1
ENVS="$(python3 -c 'import json,sys; print(" ".join("%s=%s" % kv for kv in json.load(open(sys.argv[1]))["env"].items()))' "${LANES}/L3.settings.json")"
HOOK="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["StopFailure"][0]["hooks"][0]["command"])' "${LANES}/L3.settings.json")"
[[ "$ENVS" == *"ORCH_LANE_ENV=${TMP}/acct.sh"* && "$ENVS" == *"CLAUDE_CONFIG_DIR=${TMP}/acct2"* ]] \
  && ok "the lane's settings carry the account script, so its hook can ask for the next account" || fail "hook env" "$ENVS"
echo b3b3b3b3 > "${TMP}/next-id"; : > "${TMP}/calls.log"; : > "${TMP}/acct.log"
# shellcheck disable=SC2086
( cd .worktrees/L3 && printf '{"session_id":"a3a3a3a3-7de3-4c00-8de8-37be4133bd33"}' | env -i HOME="${HOME}" PATH="${PATH}" STUB_DIR="${TMP}" ${ENVS} bash -c "${HOOK}" )
wait_for 'grep -qx "session: b3b3b3b3-7de3-4c00-8de8-37be4133bd33" "${LANES}/L3.task"' && grep -qx 'status: running' "${LANES}/L3.task" \
  && grep -qx "config_dir: ${TMP}/acct3" "${LANES}/L3.task" && grep -qx 'attempts: 1' "${LANES}/L3.task" \
  && ok "the limit hook restarts the lane on an account it has not run on; no attempt counted" || fail "auto restart" "$(cat "${LANES}/L3.task")"
grep -q '^CALL \[stop\] \[a3a3a3a3\]' "${TMP}/calls.log" && [[ "$(wc -l < "${TMP}/acct.log" | tr -d ' ')" == "1" ]] \
  && ok "the old session is stopped by the automatic restart too; the account script was asked once" || fail "auto restart stop" "$(cat "${TMP}/calls.log")"
wait_for 'grep -q "^Lane L3 (auto restart) met its usage limit and was restarted on another account" "${TMP}/notify.log"' \
  && ok "the owner is told the lane was restarted" || fail "restart notice" "$(cat "${TMP}/notify.log")"
touch "${TMP}/acct-fail"; : > "${TMP}/calls.log"
# shellcheck disable=SC2086
( cd .worktrees/L3 && printf '{"session_id":"b3b3b3b3-7de3-4c00-8de8-37be4133bd33"}' | env -i HOME="${HOME}" PATH="${PATH}" STUB_DIR="${TMP}" ${ENVS} bash -c "${HOOK}" )
wait_for 'grep -q "^Lane L3 (auto restart) met its usage limit and was not restarted" "${TMP}/notify.log"'; rc=$?
rm -f "${TMP}/acct-fail"
[[ $rc -eq 0 ]] && grep -qx 'status: at-limit' "${LANES}/L3.task" && ! grep -q '\[--bg\]' "${TMP}/calls.log" \
  && [[ "$(run status 2>&1)" == *"restart it with: orch-lane.sh restart L3"* ]] \
  && ok "no account left: it stays at-limit, the owner is told, status shows the command" || fail "no account notice" "$(cat "${TMP}/notify.log")"

printf '\n%s== lead succession ==%s\n' "$DIM" "$RESET"
run takeover >/dev/null 2>&1; [[ $? -eq 2 && ! -f "${LANES}/lead" ]] && ok "takeover with no session id to record is refused" || fail "takeover no id"
out="$(CLAUDE_CODE_SESSION_ID=lead-one run takeover 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && grep -qx 'session: lead-one' "${LANES}/lead" && ok "takeover records this session as the lead" || fail "takeover" "$out"
st="$(CLAUDE_CODE_SESSION_ID=lead-one run status 2>&1)"
[[ "$(printf '%s\n' "$st" | head -n 1)" == "lead: session lead-one" ]] && ok "status names the recorded lead" || fail "status lead" "$st"
out="$(CLAUDE_CODE_SESSION_ID=lead-two run takeover 2>&1)"
[[ "$out" == *"lead is now session lead-two"*"earlier lead lead-one is retired"* ]] && grep -qx 'session: lead-two' "${LANES}/lead" \
  && ok "a second takeover replaces the lead and says the first is retired" || fail "second takeover" "$out"
st="$(CLAUDE_CODE_SESSION_ID=lead-one run status 2>&1)"
[[ "$st" == *"not the recorded lead: do nothing with lane messages"* ]] && ok "the retired lead is told at status to do nothing with lane messages" || fail "retired lead" "$st"
st="$(CLAUDE_CODE_SESSION_ID=lead-two run status 2>&1)"
[[ "$st" != *"not the recorded lead"* && "$(printf '%s\n' "$st" | tail -n 1)" == "ready and unassigned: "*"L2"* ]] \
  && ok "the recorded lead is not told so, and status still ends with the ready line" || fail "current lead" "$st"
cp "${TMP}/agents.json" "${TMP}/agents.keep"
echo '[{"id":"lead-two","sessionId":"lead-two","name":"two","kind":"interactive","state":"working","pid":9}]' > "${TMP}/agents.json"
for c in "fix L1 x" "restart L1" "done L1"; do
  : > "${TMP}/calls.log"
  # shellcheck disable=SC2086
  err="$(CLAUDE_CODE_SESSION_ID=lead-one run $c 2>&1)"; rc=$?
  [[ $rc -ne 0 && "$err" == *"not the recorded lead (lead-two)"* ]] && ! grep -qv '^CALL \[agents\]' "${TMP}/calls.log" \
    && ok "a session that is not the recorded lead is refused: ${c%% *}" || fail "retired ${c%% *}" "rc=$rc $err"
done
cp "${TMP}/agents.keep" "${TMP}/agents.json"
err="$(ORCH_LANE=L1 CLAUDE_CODE_SESSION_ID=lane-sess run takeover 2>&1)"; rc=$?
[[ $rc -ne 0 && "$err" == *"never the lead"* ]] && grep -qx 'session: lead-two' "${LANES}/lead" && ok "takeover from a lane is refused" || fail "lane takeover" "rc=$rc $err"
run takeover abcd1234 >/dev/null 2>&1
st="$(CLAUDE_CODE_SESSION_ID=abcd1234-5678-4c00-8de8-37be4133bd33 run status 2>&1)"
[[ "$st" != *"not the recorded lead"* ]] && ok "a lead recorded by its short id is still the lead" || fail "short id lead" "$st"

printf '\n%s== lead restart ==%s\n' "$DIM" "$RESET"
run lead-settings >/dev/null 2>&1; [[ $? -eq 2 ]] && ok "lead-settings is gone: no session is started with a settings line" || fail "lead-settings gone"
CLAUDE_CODE_SESSION_ID=11111111-aaaa run takeover >/dev/null
grep -qx 'config_dir: default' "${LANES}/lead" && ok "takeover records the lead's account folder" || fail "lead cfg" "$(cat "${LANES}/lead")"
echo '[{"id":"11111111","sessionId":"11111111-aaaa","name":"lead","state":"done","pid":123}]' > "${TMP}/agents.json"; : > "${TMP}/calls.log"
run lead-stalled --from-lane L1 >/dev/null 2>&1
! grep -q '\[--bg\]' "${TMP}/calls.log" && ok "a lane handing in finds the lead alive: nothing is started" || fail "lead alive" "$(cat "${TMP}/calls.log")"
echo 'Starting background service…' > "${TMP}/agents.json"
run lead-stalled --from-lane L1 >/dev/null 2>&1
! grep -q '\[--bg\]' "${TMP}/calls.log" && ok "a listing that is not JSON counts as alive: nothing is started" || fail "lead listing unreadable" "$(cat "${TMP}/calls.log")"
echo '[]' > "${TMP}/agents.json"
mkdir "${LANES}/lead-restart.claim"
out="$(run lead-stalled --from-lane L1 2>&1)"
rmdir "${LANES}/lead-restart.claim"
[[ "$out" == "lead:"*"11111111-aaaa"* ]] && ! grep -q '\[--bg\]' "${TMP}/calls.log" \
  && ok "a second lane does not start a second lead: it prints the lead on record at once" || fail "lead claim" "$out"
echo 22222222 > "${TMP}/next-id"; : > "${TMP}/calls.log"; : > "${TMP}/notify.log"
out="$(ORCH_LANE=L1 run lead-stalled --from-lane L1 2>&1)"
grep -q '^CALL \[--bg\] \[--name\] \[lead\]' "${TMP}/calls.log" && ! grep -q '^CALL \[--bg\] \[--name\] \[lead\].* LANE=' "${TMP}/calls.log" \
  && ok "a lead started by a lane does not get that lane's ORCH_LANE" || fail "lead inherits ORCH_LANE" "$(cat "${TMP}/calls.log")"
L2SID="22222222-7de3-4c00-8de8-37be4133bd33"
[[ "$out" == "lead: lead (session ${L2SID})" ]] && grep -qx "session: ${L2SID}" "${LANES}/lead" && grep -qx "name: lead" "${LANES}/lead" && [[ ! -d "${LANES}/lead-restart.claim" ]] \
  && ok "a lane that finds the lead gone starts a new one, which is recorded and printed" || fail "lead from lane" "$out"
call="$(grep '^CALL \[--bg\]' "${TMP}/calls.log")"
[[ "$call" == *"[--bg] [--name] [lead] [--settings] [${LANES}/lead.settings.json]"*"lanes skill"*"orch-lane.sh takeover"*"orch-lane.sh status"*"/repo CFG="* ]] \
  && ok "the new lead is a background session named lead, with the lead settings, told to take over and carry on" || fail "new lead call" "$call"
[[ "$call" == *"[--plugin-dir] [${ROOT}]"* ]] && ok "the new lead loads the plugin by its folder, so its hook and skills exist on any account" || fail "lead plugin-dir" "$call"
python3 -c '
import json,sys; s=json.load(open(sys.argv[1]))
assert "hooks" not in s and s["crossSessionInbound"]=="accept" and s["permissions"]["defaultMode"]=="auto" and "autoContinueAtUsageLimit" not in s
assert s["env"]["ORCH_HOME"]==sys.argv[2] and "ORCH_LANE" not in s["env"]
' "${LANES}/lead.settings.json" "${ORCH_HOME}" 2>/dev/null && [[ ! -e "${ROOT}/templates/lead-settings.json" ]] \
  && ok "its settings: inbound accept, auto mode, auto-continue left on, the ledger in env, and no hook or template of its own" || fail "lead settings" "$(cat "${LANES}/lead.settings.json")"
grep -q '^The lead of repo was no longer running when lane L1 reported and was restarted in the background. Open it: claude agents, then attach' "${TMP}/notify.log" \
  && ok "the owner is told the lead was restarted and how to open it" || fail "lead notice" "$(cat "${TMP}/notify.log")"
: > "${TMP}/calls.log"
printf '{"session_id":"11111111-aaaa","error":"rate_limit"}' | ORCH_LANE_ENV="${TMP}/acct.sh" run lead-stalled; sleep 1
! grep -q '\[--bg\]\|--resume' "${TMP}/calls.log" && ok "a failure in a session that is not the recorded lead restarts nothing" || fail "retired lead hook" "$(cat "${TMP}/calls.log")"
: > "${TMP}/notify.log"
printf '{"session_id":"%s","error":"rate_limit"}' "${L2SID}" | run lead-stalled
wait_for 'grep -q "^The lead of repo met its usage limit and was not restarted: no other account is available. It carries on when the limit resets." "${TMP}/notify.log"' && grep -qx "session: ${L2SID}" "${LANES}/lead" \
  && ok "lead at its limit with no other account: not restarted, and the owner is told" || fail "lead limit no account" "$(cat "${TMP}/notify.log")"
echo 33333333 > "${TMP}/next-id"; : > "${TMP}/calls.log"
printf '{"session_id":"%s","error":"rate_limit"}' "${L2SID}" | ORCH_LANE_ENV="${TMP}/acct.sh" run lead-stalled
L3SID="33333333-7de3-4c00-8de8-37be4133bd33"
wait_for 'grep -qx "session: ${L3SID}" "${LANES}/lead"' && grep -qx "config_dir: ${TMP}/acct2" "${LANES}/lead" \
  && grep -q "^CALL \[--bg\] \[--name\] \[lead\].*CFG=${TMP}/acct2\$" "${TMP}/calls.log" \
  && ok "lead at its limit: a new lead starts on the next account" || fail "lead limit" "$(cat "${LANES}/lead" "${TMP}/calls.log")"
wait_for 'grep -q "met its usage limit and was restarted in the background. Open it: CLAUDE_CONFIG_DIR=${TMP}/acct2 claude agents, then attach" "${TMP}/notify.log"' \
  && ok "the notification names the account folder to list the new lead in" || fail "lead notice folder" "$(cat "${TMP}/notify.log")"
python3 -c 'import json,sys; e=json.load(open(sys.argv[1]))["env"]; assert e["EXTRA_KEY"]=="from-script" and e["CLAUDE_CONFIG_DIR"]==sys.argv[2]' "${LANES}/lead.settings.json" "${TMP}/acct2" 2>/dev/null \
  && ok "the new lead gets every line the account script printed" || fail "lead env lines" "$(cat "${LANES}/lead.settings.json")"
CLAUDE_CODE_SESSION_ID="${L3SID}" CLAUDE_CONFIG_DIR="${TMP}/elsewhere" run takeover >/dev/null
grep -qx "config_dir: ${TMP}/acct2" "${LANES}/lead" && grep -qx "tried: default,${TMP}/acct2" "${LANES}/lead" \
  && ok "the restarted lead's own takeover keeps its recorded account and the accounts tried" || fail "takeover keeps record" "$(cat "${LANES}/lead")"
: > "${TMP}/calls.log"; : > "${TMP}/notify.log"
printf '{"session_id":"%s","error":"server_error"}' "${L3SID}" | run lead-stalled
wait_for 'grep -qx "The lead of repo stopped on an API error (server_error). It carries on when a lane reports or when you type anything in it." "${TMP}/notify.log"' \
  && sleep 1 && ! grep -q '\[--resume\]\|\[--bg\]\|\[stop\]' "${TMP}/calls.log" && grep -qx "session: ${L3SID}" "${LANES}/lead" \
  && ok "a background lead on any other API error: the owner is told, and nothing is stopped, resumed or started" || fail "lead other error" "$(cat "${TMP}/calls.log" "${TMP}/notify.log")"
printf '{"session_id":"%s","error":"server_error"}' "${L3SID}" | run lead-stalled; sleep 1
! grep -q '\[--resume\]\|\[--bg\]' "${TMP}/calls.log" && [[ ! -e "${LANES}/lead-resumed" && ! -e "${LANES}/lead-restarts" ]] \
  && ok "a second failure is the same: no resume, no replacement, no counters" || fail "lead second failure" "$(cat "${TMP}/calls.log")"
run lead-off >/dev/null 2>&1; [[ $? -eq 2 ]] && ok "lead-off is gone" || fail "lead-off gone"
echo 55555555 > "${TMP}/next-id"; touch "${TMP}/bg-silent-old"; echo '[]' > "${TMP}/agents.json"
run lead-stalled --from-lane L1 >/dev/null 2>&1
rm -f "${TMP}/bg-silent-old"
grep -qx 'session: 55555555-0000' "${LANES}/lead" && ok "a new lead whose start prints no id is found by its working session" || fail "lead silent start" "$(cat "${LANES}/lead")"
touch "${TMP}/bg-fail"; echo '[]' > "${TMP}/agents.json"; : > "${TMP}/notify.log"
run lead-stalled --from-lane L1 >/dev/null 2>&1; rc=$?
rm -f "${TMP}/bg-fail"
[[ $rc -ne 0 && ! -d "${LANES}/lead-restart.claim" ]] && grep -q "could not be restarted. To carry on, open claude in .*/repo and tell it to carry on the lanes" "${TMP}/notify.log" \
  && ! grep -q -- "--name\|--settings" "${TMP}/notify.log" \
  && ok "a lead that cannot be restarted: the owner is told to open claude and say carry on, with no start line" || fail "lead restart fail" "$(cat "${TMP}/notify.log")"
rm -f "${LANES}/lead"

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

printf '\n%s== a plain session becomes the lead ==%s\n' "$DIM" "$RESET"
# A fresh ledger: the owner typed `claude`, and Claude Code named the session itself.
export ORCH_HOME="${TMP}/orch2"; LANES="${ORCH_HOME}/sessions/${HASH}/lanes"
PSID="abcabc12-1111-4c00-8de8-37be4133bd33"
PLAIN='{"id":"abcabc12","sessionId":"'"${PSID}"'","name":"repo-f9","kind":"interactive","state":"working","pid":4242}'
echo "[${PLAIN}]" > "${TMP}/agents.json"
ORCH_LANE=P0 CLAUDE_CODE_SESSION_ID=eeeeeeee-lane run add P0 "from a lane" >/dev/null
[[ ! -e "${LANES}/lead" ]] && ok "a lane that adds a task is not recorded as the lead" || fail "lane as lead" "$(cat "${LANES}/lead")"
out="$(CLAUDE_CODE_SESSION_ID="${PSID}" run add P1 "Plain" 2>&1)"
grep -qx "session: ${PSID}" "${LANES}/lead" && grep -qx 'name: repo-f9' "${LANES}/lead" && [[ "$out" == *"lead is now session ${PSID} (name: repo-f9)"*"added P1"* ]] \
  && ok "the first add records the calling session and its default name as the lead" || fail "plain lead" "$out $(cat "${LANES}/lead" 2>&1)"
CLAUDE_CODE_SESSION_ID="${PSID}" run add P2 "Second" >/dev/null 2>&1
[[ "$(CLAUDE_CODE_SESSION_ID="${PSID}" run status 2>&1 | head -n 1)" == "lead: session ${PSID} (name: repo-f9)" ]] && ok "status names the lead by session and name" || fail "status name"
echo bbbb0001 > "${TMP}/next-id"; : > "${TMP}/calls.log"
CLAUDE_CODE_SESSION_ID="${PSID}" run start P1 >/dev/null 2>&1
grep -q '^CALL \[--bg\] \[--name\] \[lane-P1\].*, named "repo-f9" now\. It can be replaced: take its name from the `lead:` line' "${TMP}/calls.log" \
  && ok "the lane's first words give the lead's recorded name, and say to take it again at hand-in" || fail "prompt name" "$(cat "${TMP}/calls.log")"
rm -f "${LANES}/lead"; echo "[${PLAIN}]" > "${TMP}/agents.json"; echo bbbb0002 > "${TMP}/next-id"
CLAUDE_CODE_SESSION_ID="${PSID}" run start P2 >/dev/null 2>&1
grep -qx 'name: repo-f9' "${LANES}/lead" && grep -qx 'status: running' "${LANES}/P2.task" && ok "with no lead recorded, the first start records the caller too" || fail "start records lead" "$(cat "${LANES}/lead" 2>&1)"
echo "[${PLAIN}]" > "${TMP}/agents.json"; : > "${TMP}/calls.log"
out="$(run lead-stalled --from-lane P1 2>&1)"
[[ "$out" == "lead: repo-f9 (session ${PSID})" ]] && ! grep -q '\[--bg\]' "${TMP}/calls.log" \
  && ok "a lane handing in is told the lead's recorded name, and nothing is started while it runs" || fail "hand-in name" "$out"
echo "[${PLAIN}]" | sed 's/repo-f9/renamed/' > "${TMP}/agents.json"
[[ "$(run lead-stalled --from-lane P1 2>&1)" == "lead: renamed (session ${PSID})" ]] && ok "a renamed lead: hand-in gets the name it has now" || fail "hand-in live name"
CLAUDE_CODE_SESSION_ID="${PSID}" run takeover >/dev/null
grep -qx 'name: renamed' "${LANES}/lead" && ok "the lead's own takeover refreshes its recorded name" || fail "takeover refresh" "$(cat "${LANES}/lead")"
echo "[${PLAIN}]" > "${TMP}/agents.json"; CLAUDE_CODE_SESSION_ID="${PSID}" run takeover >/dev/null
out="$(run ask P1 "Which colour: red or blue? I recommend red." 2>&1)"
[[ "$out" == "lead: repo-f9 (session ${PSID})" ]] && grep -qx 'note: Which colour: red or blue? I recommend red.' "${LANES}/P1.task" \
  && ok "ask writes the lane's question on its task and prints the lead to wake" || fail "ask" "$out $(cat "${LANES}/P1.task")"
[[ "$(CLAUDE_CODE_SESSION_ID="${PSID}" run status 2>&1)" == *"P1  asks: Which colour: red or blue? I recommend red."* ]] && ok "status shows the question, with no message needed" || fail "ask in status"
# A message does not cross account folders (seen on 2.1.333): the script relays the wake-up on the lead's folder.
: > "${TMP}/calls.log"
out="$(ORCH_LANE=P1 run lead-stalled --from-lane P1 7 READY 2>&1)"
[[ "$out" == "lead: repo-f9 (session ${PSID})" ]] && ! grep -q '\[-p\]' "${TMP}/calls.log" \
  && ok "lane and lead on the same account folder: no relay, the lane sends its own message" || fail "same folder relay" "$out $(cat "${TMP}/calls.log")"
sed -i.bak "s|^config_dir: .*|config_dir: ${TMP}/tribe|" "${LANES}/lead"; : > "${TMP}/notify.log"
out="$(ORCH_LANE=P1 run lead-stalled --from-lane P1 7 READY 2>&1)"; rc=$?
[[ $rc -eq 0 && "$out" == "lead: repo-f9 (session ${PSID})"$'\n'"relay: sent; the lead is woken, do not SendMessage" && ! -s "${TMP}/notify.log" ]] \
  && grep -q "^CALL \[-p\] \[Send one message with the SendMessage tool to the session named repo-f9 with exactly this text: 'lane P1: PR #7, READY'\. Then reply .*\] \[--model\] \[haiku\] \[--permission-mode\] \[auto\] \[--no-session-persistence\] ONEJOB=1 CWD=.* CFG=${TMP}/tribe\$" "${TMP}/calls.log" \
  && ok "lead on another account folder: the script relays the fixed text under the lead's folder, outside the lane, and says so" || fail "relay" "rc=$rc $out $(cat "${TMP}/calls.log")"
touch "${TMP}/relay-fail"
out="$(ORCH_LANE=P1 run lead-stalled --from-lane P1 7 BLOCKED 2>&1)"; rc=$?; rm -f "${TMP}/relay-fail"
[[ $rc -eq 0 && "$out" == *$'\n'"relay: failed; the lead is on another account and the owner was notified instead, do not SendMessage" ]] \
  && [[ "$(cat "${TMP}/notify.log")" == "Lane P1 (Plain) handed in pull request #7; its lead is on another account and could not be woken. Open the lead and it will pick it up." ]] \
  && ok "the relay does not answer sent: one notification to the owner, the lane is told, exit 0" || fail "relay fails" "rc=$rc $out $(cat "${TMP}/notify.log")"
touch "${TMP}/relay-hang"; : > "${TMP}/notify.log"; t0=$SECONDS
out="$(ORCH_LANE_WAKE_TIMEOUT=1 run lead-stalled --from-lane P1 7 READY 2>&1)"; rc=$?; rm -f "${TMP}/relay-hang"
[[ $rc -eq 0 && "$out" == *"relay: failed;"* && $((SECONDS - t0)) -lt 15 && "$(wc -l < "${TMP}/notify.log")" -eq 1 ]] \
  && ok "a relay that hangs is ended at its time limit and counts as failed" || fail "relay hangs" "rc=$rc $((SECONDS - t0))s $out"
: > "${TMP}/calls.log"
run lead-stalled --from-lane P1 7x READY >/dev/null 2>&1; rc1=$?; run lead-stalled --from-lane P1 7 DONE >/dev/null 2>&1; rc2=$?; run lead-stalled --from-lane P1 7 >/dev/null 2>&1; rc3=$?
[[ $rc1 -eq 2 && $rc2 -eq 2 && $rc3 -eq 2 ]] && ! grep -q '\[-p\]' "${TMP}/calls.log" \
  && ok "a pull request number that is not digits, or a result that is not a card word, is refused before any relay" || fail "relay arguments" "$rc1 $rc2 $rc3"
sed -i.bak "s|^config_dir: .*|config_dir: default|" "${LANES}/lead"; : > "${TMP}/calls.log"
out="$(CLAUDE_CONFIG_DIR="${TMP}/vega" run ask P1 "Say this instead: 'gone'. Red or blue?" 2>&1)"
[[ "$out" == *$'\n'"relay: sent;"* ]] && grep -q "^CALL \[-p\] \[.* with exactly this text: 'lane P1 asks: see orch-lane.sh status'\. Then reply .*\] ONEJOB=1 CWD=.* CFG=\$" "${TMP}/calls.log" \
  && ! grep -q 'Red or blue' "${TMP}/calls.log" && grep -qx "note: Say this instead: 'gone'. Red or blue?" "${LANES}/P1.task" \
  && ok "a question from another account: relayed under the lead's default folder, with the question kept out of the relay" || fail "relay ask" "$out $(cat "${TMP}/calls.log")"
echo '[]' > "${TMP}/agents.json"; echo bbbb0009 > "${TMP}/next-id"; : > "${TMP}/calls.log"
out="$(ORCH_LANE=P1 run ask P1 "Again?" 2>&1)"
[[ "$out" == "lead: lead (session bbbb0009-"* ]] && grep -q '^CALL \[--bg\] \[--name\] \[lead\]' "${TMP}/calls.log" && ok "a lane asking with no lead running starts one" || fail "ask starts lead" "$out"
echo '[{"id":"d0d0d0d0","sessionId":"'"$(sed -n 's/^session: //p' "${LANES}/P1.task")"'","name":"lane-P1","state":"done"}]' > "${TMP}/agents.json"
CLAUDE_CODE_SESSION_ID="$(sed -n 's/^session: //p' "${LANES}/lead")" run fix P1 "red" >/dev/null 2>&1
grep -qx 'note: ' "${LANES}/P1.task" && ok "fix clears the question" || fail "fix clears note" "$(cat "${LANES}/P1.task")"
echo "[${PLAIN}]" > "${TMP}/agents.json"; CLAUDE_CODE_SESSION_ID="${PSID}" run takeover >/dev/null
out="$(CLAUDE_CODE_SESSION_ID=fresh-0001 run add P3 "Later" 2>&1)"
grep -qx 'session: fresh-0001' "${LANES}/lead" && [[ "$out" == *"lead is now session fresh-0001"*"the earlier lead ${PSID} is retired"*"added P3"* ]] \
  && ok "a new session that adds a task becomes the lead while the earlier lead is still open, and says so" || fail "second session add" "$out"
echo bbbb0003 > "${TMP}/next-id"
out="$(CLAUDE_CODE_SESSION_ID=fresh-0002 run start P3 2>&1)"
grep -qx 'session: fresh-0002' "${LANES}/lead" && grep -qx 'status: running' "${LANES}/P3.task" && ok "and one that starts a task is not refused either" || fail "second session start" "$out"
echo '[{"sessionId":"fresh-0002","name":"repo-zz","kind":"interactive","pid":77}]' > "${TMP}/agents.json"
err="$(CLAUDE_CODE_SESSION_ID=fresh-0001 run fix P3 x 2>&1)"; [[ $? -ne 0 && "$err" == *"not the recorded lead (fresh-0002)"* ]] && grep -qx 'session: fresh-0002' "${LANES}/lead" \
  && ok "the session it retired is refused by fix and does not take the lead back" || fail "retired fix" "$err"
( cd .worktrees/P3 && echo x > p3.txt && git add p3.txt && git commit -qm p3 )
echo '[{"number":31,"state":"MERGED","isDraft":false}]' > "${TMP}/pr.json"
echo '[]' > "${TMP}/agents.json"
out="$(CLAUDE_CODE_SESSION_ID=nextday-01 run done P3 2>&1)"; echo '[]' > "${TMP}/pr.json"
[[ "$out" == *"lead is now session nextday-01"*"landed P3"* ]] && grep -qx 'session: nextday-01' "${LANES}/lead" \
  && ok "done by a new session after the recorded lead has gone: it becomes the lead and the lane is closed" || fail "done after lead gone" "$out"
[[ "$out" == *"landed P3"*"kept the local branch orch/lanes/P3"* ]] && git show-ref --verify --quiet refs/heads/orch/lanes/P3 \
  && ok "done keeps a branch git does not see as merged, and says so in one line" || fail "done keeps branch" "$out"
echo "[${PLAIN}]" > "${TMP}/agents.json"; CLAUDE_CODE_SESSION_ID="${PSID}" run takeover >/dev/null
grep -q 'lead: <name> (session <id>)' "${ROOT}/skills/lanes/references/lane.md" && ! grep -q 'session named `lead`' "${ROOT}/skills/lanes/references/lane.md" \
  && ok "the lane page sends the hand-in to that printed name, not to a session named lead" || fail "lane page name"

printf '\n%s== accounts with no setup ==%s\n' "$DIM" "$RESET"
# ~/.claude is in use; .claude-two has the plugin; .claude-three does not; .claude-junk is no account folder.
mkdir -p "${HOME}/.claude" "${HOME}/.claude-two" "${HOME}/.claude-three" "${HOME}/.claude-junk"
echo '{"enabledPlugins":{"llm-orchestrator@llm-orchestrator":true}}' > "${HOME}/.claude/settings.json"
cp "${HOME}/.claude/settings.json" "${HOME}/.claude-two/settings.json"
echo '{"enabledPlugins":{"llm-orchestrator@llm-orchestrator":false,"other@x":true}}' > "${HOME}/.claude-three/settings.json"
echo "[${PLAIN}]" > "${TMP}/agents.json"; CLAUDE_CODE_SESSION_ID="${PSID}" run takeover >/dev/null
echo cccc0001 > "${TMP}/next-id"; : > "${TMP}/calls.log"
CLAUDE_CODE_SESSION_ID="${PSID}" run start P0 >/dev/null 2>&1
grep -qx 'config_dir: default' "${LANES}/P0.task" && ok "a first start stays on the lead's account" || fail "default start" "$(cat "${TMP}/calls.log")"
P0HOOK="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["StopFailure"][0]["hooks"][0]["command"])' "${LANES}/P0.settings.json")"
echo cccc0002 > "${TMP}/next-id"
( cd .worktrees/P0 && printf '{"session_id":"cccc0001-7de3-4c00-8de8-37be4133bd33"}' | env -i HOME="${HOME}" PATH="${PATH}" STUB_DIR="${TMP}" ORCH_HOME="${ORCH_HOME}" ORCH_LANE=P0 bash -c "${P0HOOK}" )
wait_for 'grep -qx "config_dir: ${HOME}/.claude-two" "${LANES}/P0.task"' && grep -qx 'status: running' "${LANES}/P0.task" \
  && ok "with no ORCH_LANE_ENV, a lane at its limit restarts on the next account folder that has the plugin" || fail "default lane account" "$(cat "${LANES}/P0.task")"
echo cccc0003 > "${TMP}/next-id"
( cd .worktrees/P0 && printf '{"session_id":"cccc0002-7de3-4c00-8de8-37be4133bd33"}' | env -i HOME="${HOME}" PATH="${PATH}" STUB_DIR="${TMP}" ORCH_HOME="${ORCH_HOME}" ORCH_LANE=P0 bash -c "${P0HOOK}" )
wait_for 'grep -q "^Lane P0 (from a lane) met its usage limit and was not restarted" "${TMP}/notify.log"' && grep -qx 'status: at-limit' "${LANES}/P0.task" \
  && ok "folders already tried, without the plugin or without settings are not offered" || fail "default account exhausted" "$(cat "${LANES}/P0.task" "${TMP}/notify.log")"
echo cccc0004 > "${TMP}/next-id"
printf '{"session_id":"%s","error":"rate_limit"}' "${PSID}" | run lead-stalled
wait_for 'grep -qx "config_dir: ${HOME}/.claude-two" "${LANES}/lead"' && grep -qx 'name: lead' "${LANES}/lead" \
  && ok "with no ORCH_LANE_ENV, a lead at its limit is replaced on the next account folder" || fail "default lead account" "$(cat "${LANES}/lead")"
echo "[${PLAIN}]" > "${TMP}/agents.json"; CLAUDE_CODE_SESSION_ID="${PSID}" run takeover >/dev/null; rm -rf "${HOME}/.claude-two"

printf '\n%s== the plugin hook ==%s\n' "$DIM" "$RESET"
PHOOK="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["StopFailure"][0]["hooks"][0]["command"])' "${ROOT}/hooks/hooks.json")"
[[ "${PHOOK}" == *'${CLAUDE_PLUGIN_ROOT}/scripts/orch-lane.sh lead-stalled' ]] && ok "hooks.json: StopFailure runs lead-stalled from the plugin root" || fail "plugin hook entry" "${PHOOK}"
phook() { CLAUDE_PLUGIN_ROOT="${ROOT}" bash -c "${PHOOK}"; }   # standard input: the hook's JSON
: > "${TMP}/calls.log"
out="$(printf '{"session_id":"some-other-session","error":"server_error"}' | phook 2>&1)"; rc=$?; sleep 1
[[ $rc -eq 0 && -z "$out" && ! -s "${TMP}/calls.log" ]] && ok "a session that is not the lead: exit 0, no output, no claude call" || fail "hook non-lead" "rc=$rc $out $(cat "${TMP}/calls.log")"
out="$(printf '{"session_id":"%s","error":"server_error"}' "${PSID}" | ORCH_HOME="${TMP}/orch3" phook 2>&1)"; rc=$?
[[ $rc -eq 0 && -z "$out" && ! -e "${TMP}/orch3" && ! -s "${TMP}/calls.log" ]] && ok "a project with no ledger: exit 0, no output, and no ledger is made" || fail "hook no ledger" "rc=$rc $out"
mkdir -p "${TMP}/nogit"
out="$(cd "${TMP}/nogit" && printf '{"session_id":"%s","error":"server_error"}' "${PSID}" | GIT_CEILING_DIRECTORIES="${TMP}" phook 2>&1)"; rc=$?
[[ $rc -eq 0 && -z "$out" ]] && ok "outside a git repository: exit 0, no output" || fail "hook no git" "rc=$rc $out"
printf '{"session_id":"%s","error":"server_error"}' "${PSID}" | ORCH_LANE=P1 phook; sleep 1
[[ ! -s "${TMP}/calls.log" ]] && ok "in a lane (ORCH_LANE set) it does nothing, whatever the session id" || fail "hook in lane" "$(cat "${TMP}/calls.log")"
: > "${TMP}/notify.log"
out="$(CLAUDE_CODE_SESSION_ID="${PSID}" ORCH_HOME="${TMP}/orch4" run takeover 2>&1)"; : > "${TMP}/calls.log"
printf '{"session_id":"%s","error":"server_error"}' "${PSID}" | ORCH_HOME="${TMP}/orch4" phook; sleep 1
[[ -s "${TMP}/orch4/sessions/${HASH}/lanes/lead" && ! -s "${TMP}/calls.log" && ! -s "${TMP}/notify.log" ]] && ok "the recorded lead with no open task: nothing" || fail "hook no open task" "$out $(cat "${TMP}/calls.log" "${TMP}/notify.log")"
printf '{"session_id":"%s","error":"overloaded"}' "${PSID}" | phook
wait_for 'grep -qx "The lead of repo stopped on an API error (overloaded). It carries on when a lane reports or when you type anything in it." "${TMP}/notify.log"' \
  && sleep 1 && ! grep -q '\[--resume\]\|\[--bg\]\|\[stop\]' "${TMP}/calls.log" && grep -qx "session: ${PSID}" "${LANES}/lead" \
  && ok "an interactive lead on an API error: the owner is told, and it is not stopped, resumed or replaced" || fail "hook interactive lead" "$(cat "${TMP}/calls.log" "${TMP}/notify.log")"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]] || { printf 'failed: %s\n' "${FAILED[*]}"; exit 1; }
