#!/usr/bin/env bash
# LLM Orchestrator — lanes: the lead's ledger and lane launcher (docs/specs/lanes.md).
#
#   orch-lane.sh add <id> "<title>" [--ticket <path>] [--blocked-by <id,id>]
#   orch-lane.sh start <id> [--model <m>]
#   orch-lane.sh status
#   orch-lane.sh fix <id> "<what>"
#   orch-lane.sh done <id> [--dropped]
#
# The ledger is one `key: value` file per task under
# ~/.llm-orchestrator/sessions/<project-hash>/lanes/, outside Git. Every write
# is temp file then rename, so a reader never sees a half-written task.
# Hand-in is not stored: `status` and `done` read it from the lane branch's
# pull request. Run by the lead from anywhere in the repository. Bash 3.2.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PLUGIN_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/lib/orch-project.sh
. "${SCRIPT_DIR}/lib/orch-project.sh"

OWNER_ID="lanes"   # constant, so any successor lead can release and land

die() { printf 'orch-lane: %s\n' "$1" >&2; exit "${2:-1}"; }

GIT_COMMON="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || die "not inside a git repository; run this from your project"
REPO_ROOT="$(dirname "${GIT_COMMON}")"
cd "${REPO_ROOT}" || die "cannot enter ${REPO_ROOT}"
SESSION_DIR="${ORCH_HOME:-${HOME}/.llm-orchestrator}/sessions/$(orch_project_hash)"
LANES="${SESSION_DIR}/lanes"
mkdir -p "${LANES}/done" || die "cannot create ${LANES}"

valid_id() { [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]] || die "task id may use only letters, digits, dot, dash and underscore; got '$1'" 2; }
task_file() { printf '%s/%s.task' "${LANES}" "$1"; }
get() { sed -n "s/^$2: //p" "$1" 2>/dev/null | head -n 1; }
oneline() { printf '%s' "$1" | tr '\r\n' '  '; }

# set_fields <file> key value [key value ...]: rewrite to a temp file, then rename.
set_fields() {
  local f="$1" tmp v; shift
  tmp="${f}.tmp.$$.${RANDOM}"
  cp "${f}" "${tmp}" || { rm -f "${tmp}"; die "cannot write ${tmp}"; }
  while [[ $# -ge 2 ]]; do
    v="$(oneline "$2")"
    if grep -q "^$1: " "${tmp}"; then
      awk -v k="$1: " -v v="${v}" 'index($0,k)==1 {print k v; next} {print}' "${tmp}" > "${tmp}.x" \
        && mv -f "${tmp}.x" "${tmp}" || { rm -f "${tmp}" "${tmp}.x"; die "cannot write ${f}"; }
    else
      printf '%s: %s\n' "$1" "${v}" >> "${tmp}" || { rm -f "${tmp}"; die "cannot write ${f}"; }
    fi
    shift 2
  done
  mv -f "${tmp}" "${f}" || die "cannot write ${f}"
}

# agents_json: the live session list. Only `id`, `sessionId`, `state` are read.
agents_json() {
  claude agents --json --all 2>/dev/null \
    || die "could not ask Claude Code for its sessions ('claude agents --json --all' failed); lane states are unknown. Check that 'claude' runs here."
}
# json_field <json> <key> <value> <field>: <field> of the first row whose <key> is <value>.
json_field() {
  printf '%s' "$1" | python3 -c '
import json, sys
k, v, f = sys.argv[1:4]
for r in json.load(sys.stdin):
    if str(r.get(k)) == v:
        print(r.get(f, "")); break
' "$2" "$3" "$4"
}

# lane_field <json> <session> <field>: the ledger may hold the sessionId or only the short id.
lane_field() {
  local v; v="$(json_field "$1" sessionId "$2" "$3")"
  [[ -n "${v}" ]] || v="$(json_field "$1" id "$2" "$3")"
  printf '%s' "${v}"
}

# bg_id: the short id from `claude --bg` output ("backgrounded · <id> · <name>").
bg_id() { sed -n 's/^backgrounded · \([A-Za-z0-9]*\).*/\1/p' | head -n 1; }

# pr_of <branch>: "<number> <OPEN|MERGED|CLOSED> <draft true|false>", or "none".
pr_of() {
  local out
  out="$(gh pr list --head "$1" --state all --json number,state,isDraft 2>/dev/null)" || return 1
  printf '%s' "${out}" | python3 -c '
import json, sys
rows = json.load(sys.stdin)
print("%s %s %s" % (rows[0]["number"], rows[0]["state"], str(rows[0]["isDraft"]).lower()) if rows else "none")'
}

# base_branch: origin's HEAD when known, else local main or master.
base_branch() {
  local h b
  h="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)"
  [[ -n "${h}" ]] && { printf '%s' "${h#origin/}"; return; }
  for b in main master; do git show-ref --verify --quiet "refs/heads/${b}" && { printf '%s' "${b}"; return; }; done
  die "cannot tell the base branch; run: git remote set-head origin --auto"
}

write_settings() {
  local id="$1" base="$2" out="${LANES}/$1.settings.json"
  python3 - "${PLUGIN_ROOT}/templates/lane-settings.json" "${id}" "${base}" "${out}.tmp.$$" <<'PY' || return 1
import json, sys
src, lane, base, out = sys.argv[1:5]
s = json.load(open(src))
s["permissions"]["deny"] = [r.replace("<base>", base) for r in s["permissions"]["deny"]]
s["env"]["ORCH_LANE"] = lane
json.dump(s, open(out, "w"), indent=2)
PY
  mv -f "${out}.tmp.$$" "${out}" || return 1
  printf '%s' "${out}"
}

# remove_lane <id> <worktree>: refuse unless the claim is ours, then remove and release.
remove_lane() {
  [[ -n "$2" ]] || return 0   # never started: no worktree, no claim
  local meta="${SESSION_DIR}/owners/$1/meta"
  [[ -s "${meta}" ]] || die "no worktree claim for $1 is recorded (${meta}); nothing was removed. Check what is at its worktree with: git worktree list"
  [[ "$(cut -f1 "${meta}")" == "${OWNER_ID}" ]] \
    || die "the worktree claim for $1 belongs to $(cut -f1 "${meta}"), not to lanes; nothing was removed"
  if [[ -n "$2" && -d "$2" ]]; then
    git worktree remove "$2" \
      || die "git refused to remove $2; it has changes not in the branch. Look at them with: git -C $2 status"
  fi
  bash "${SCRIPT_DIR}/orch-worktree-materialize.sh" --release "${OWNER_ID}" "$1" \
    || die "could not release the claim for $1 (see the message above)"
}

# unmake <id> <worktree> <branch>: undo a start whose lane never launched. The
# branch was made by this start and holds no commits of its own.
unmake() { remove_lane "$1" "$2"; git branch -D "$3" >/dev/null 2>&1; }

cmd_add() {
  local id="${1:-}" title="${2:-}" ticket="" blocked=""
  [[ -n "${id}" && -n "${title}" ]] || die 'usage: orch-lane.sh add <id> "<title>" [--ticket <path>] [--blocked-by <id,id>]' 2
  valid_id "${id}"; shift 2
  while [[ $# -gt 0 ]]; do
    [[ $# -ge 2 && -n "$2" ]] || die "$1 needs a value" 2
    case "$1" in
      --ticket) ticket="$2" ;;
      --blocked-by) blocked="$2" ;;
      *) die "unknown option '$1' for add" 2 ;;
    esac
    shift 2
  done
  [[ -e "${LANES}/done/${id}.task" ]] && die "task ${id} already exists in done/; pick another id"
  local tmp="${LANES}/.${id}.new.$$"
  printf 'id: %s\ntitle: %s\nticket: %s\nstatus: ready\nblocked_by: %s\nsession: \nbranch: \nworktree: \nattempts: 0\nnote: \n' \
    "${id}" "$(oneline "${title}")" "$(oneline "${ticket}")" "$(oneline "${blocked}")" > "${tmp}" \
    || { rm -f "${tmp}"; die "cannot write ${tmp}"; }
  # ln fails if the target exists, so two adds of one id cannot both win.
  if ! ln "${tmp}" "$(task_file "${id}")" 2>/dev/null; then
    rm -f "${tmp}"; die "task ${id} already exists; see orch-lane.sh status"
  fi
  rm -f "${tmp}"
  printf 'added %s: %s\n' "${id}" "$(oneline "${title}")"
}

cmd_start() {
  local id="${1:-}" model=""
  [[ -n "${id}" ]] || die 'usage: orch-lane.sh start <id> [--model <m>]' 2
  valid_id "${id}"; shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --model) [[ -n "${2:-}" ]] || die "--model needs a value" 2; model="$2"; shift 2 ;;
      *) die "unknown argument '$1' for start" 2 ;;
    esac
  done
  local f; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}; add it with: orch-lane.sh add ${id} \"<title>\""
  local st; st="$(get "${f}" status)"
  [[ "${st}" == "ready" ]] || die "task ${id} is ${st}, not ready; only a ready task starts"
  local b
  for b in $(get "${f}" blocked_by | tr ',' ' '); do
    [[ "$(get "${LANES}/done/${b}.task" status)" == "landed" ]] || die "task ${id} waits on ${b}, which has not landed"
  done

  # Base the lane on the remote base branch, fetched now, so it has every landed blocker.
  local base ref="" line wt branch
  base="$(base_branch)" || exit 1
  if git remote get-url origin >/dev/null 2>&1; then
    git fetch -q origin "${base}" || die "could not fetch origin/${base}; check the network and run start again"
    ref="origin/${base}"
  else
    ref="${base}"
  fi
  line="$(bash "${SCRIPT_DIR}/orch-worktree-materialize.sh" --base "${ref}" "${OWNER_ID}" "${id}")" \
    || die "could not make the worktree for ${id} (see the message above)"
  wt="$(printf '%s' "${line}" | cut -f2)"; branch="$(printf '%s' "${line}" | cut -f3)"

  local settings kickoff out short sid
  settings="$(write_settings "${id}" "${base}")" && [[ -s "${settings}" ]] \
    || { unmake "${id}" "${wt}" "${branch}"; die "could not write the lane settings for ${id}; nothing was started"; }
  kickoff="You are lane ${id} of $(basename "${REPO_ROOT}"). The lead is the session named \"lead\".
Task: $(get "${f}" title). Ticket: $(get "${f}" ticket). Branch: ${branch}. Worktree: ${wt}.
Read ${PLUGIN_ROOT}/skills/lanes/references/lane.md, then begin. Nothing else is required reading."
  set -- --bg --name "lane-${id}" --settings "${settings}"
  [[ -n "${model}" ]] && set -- "$@" --model "${model}"
  out="$(cd "${wt}" && claude "$@" "${kickoff}" 2>&1)"
  short="$(printf '%s\n' "${out}" | bg_id)"
  [[ -n "${short}" ]] || short="$(json_field "$(agents_json)" name "lane-${id}" id)"
  if [[ -z "${short}" ]]; then
    unmake "${id}" "${wt}" "${branch}"
    die "claude did not start lane-${id}; it said: ${out}
The worktree was removed. Fix the cause and run: orch-lane.sh start ${id}"
  fi
  sid="$(json_field "$(agents_json)" id "${short}" sessionId)"
  set_fields "${f}" status running session "${sid:-${short}}" branch "${branch}" worktree "${wt}" \
    attempts "$(( $(get "${f}" attempts) + 1 ))"
  [[ -n "${sid}" ]] || die "lane-${id} started as ${short}, but its full session id was not listed; the ledger records ${short}. Check it with: claude agents"
  printf 'started lane-%s (session %s) in %s\n' "${id}" "${sid}" "${wt}"
  printf 'next: SendMessage to lane-%s with notify_when_idle\n' "${id}"
}

cmd_status() {
  local json f id st ready="" running=0 owner=0 live pr gh_ok=1
  local agents_ok=1
  json="$(agents_json)" || { agents_ok=0; json='[]'; }
  command -v gh >/dev/null 2>&1 || gh_ok=0
  for f in "${LANES}"/*.task; do
    [[ -f "${f}" ]] || continue
    id="$(get "${f}" id)"; st="$(get "${f}" status)"
    case "${st}" in
      running)
        running=$((running + 1))
        live="$(lane_field "${json}" "$(get "${f}" session)" state)"
        if [[ ${gh_ok} -eq 0 ]]; then pr="pull request unknown (gh is not installed)"
        elif ! pr="$(pr_of "$(get "${f}" branch)")"; then pr="pull request unknown (gh could not be asked)"
        else
          set -- ${pr}
          case "$*" in
            none) pr="no pull request yet" ;;
            *" MERGED "*) pr="PR #$1 merged: run orch-lane.sh done ${id}" ;;
            *" OPEN true") pr="PR #$1 draft, in progress" ;;
            *" OPEN false") pr="PR #$1 handed in: read its card" ;;
            *) pr="PR #$1 $2" ;;
          esac
        fi
        printf '%s  running  lane-%s is %s; %s  %s\n' "${id}" "${id}" "$( [[ ${agents_ok} -eq 1 ]] && printf '%s' "${live:-not listed}" || printf 'unknown')" "${pr}" "$(get "${f}" title)" ;;
      ready)
        local b ok=1
        for b in $(get "${f}" blocked_by | tr ',' ' '); do
          [[ "$(get "${LANES}/done/${b}.task" status)" == "landed" ]] || ok=0
        done
        if [[ ${ok} -eq 1 ]]; then ready="${ready}${ready:+, }${id}"; printf '%s  ready  %s\n' "${id}" "$(get "${f}" title)"
        else printf '%s  waiting on %s  %s\n' "${id}" "$(get "${f}" blocked_by)" "$(get "${f}" title)"; fi ;;
      *) printf '%s  %s  %s\n' "${id}" "${st}" "$(get "${f}" title)" ;;
    esac
  done
  if [[ -s "${LANES}/owner.md" ]]; then
    owner="$(grep -c '^## ' "${LANES}/owner.md")"
    printf '\nwaiting on the owner (%s):\n' "${LANES}/owner.md"; cat "${LANES}/owner.md"; printf '\n'
  fi
  if [[ -n "${ready}" ]]; then printf 'ready and unassigned: %s\n' "${ready}"
  else printf 'nothing ready; %s running; %s waiting on owner\n' "${running}" "${owner}"; fi
  [[ ${agents_ok} -eq 1 ]] || exit 1
}

cmd_fix() {
  local id="${1:-}" what="${2:-}"
  [[ -n "${id}" && -n "${what}" ]] || die 'usage: orch-lane.sh fix <id> "<what>"' 2
  valid_id "${id}"
  local f sid wt json state short out; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}"
  sid="$(get "${f}" session)"; wt="$(get "${f}" worktree)"
  [[ -n "${sid}" && -d "${wt}" ]] || die "task ${id} has no lane to continue; start it with: orch-lane.sh start ${id}"
  json="$(agents_json)" || exit 1
  state="$(lane_field "${json}" "${sid}" state)"
  case "${state}" in
    working|blocked) die "lane-${id} is ${state}; send it the words with SendMessage to lane-${id} instead of fix" ;;
    done|failed|stopped)
      # A finished lane's process lingers for about an hour; resuming it then
      # starts a copy. Stopping it first makes resume continue it. The session
      # keeps its saved settings; passing flags again would also start a copy.
      claude stop "$(lane_field "${json}" "${sid}" id)" >/dev/null 2>&1 || true ;;
  esac
  # A leading space keeps words such as "- item" from being read as an option.
  case "${what}" in -*) what=" ${what}" ;; esac
  out="$(cd "${wt}" && claude --resume "${sid}" --bg "${what}" 2>&1)"
  short="$(printf '%s\n' "${out}" | bg_id)"
  [[ -n "${short}" ]] || die "could not resume lane-${id}; claude said: ${out}"
  case "${sid}" in
    "${short}"*) ;;
    *) if claude stop "${short}" >/dev/null 2>&1; then
         die "lane-${id} did not resume in place (Claude started copy ${short}, now stopped); claude said: ${out}"
       fi
       die "lane-${id} did not resume in place, and copy ${short} is still running; stop it with: claude stop ${short}" ;;
  esac
  set_fields "${f}" status running
  printf 'resumed lane-%s (session %s)\n' "${id}" "${sid}"
}

cmd_done() {
  local id="${1:-}" dropped=0
  [[ -n "${id}" ]] || die 'usage: orch-lane.sh done <id> [--dropped]' 2
  valid_id "${id}"
  case "${2:-}" in --dropped) dropped=1 ;; "") ;; *) die "unknown argument '$2' for done" 2 ;; esac
  local f st pr; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}"
  st="$(get "${f}" status)"
  if [[ ${dropped} -eq 1 && -n "$(get "${f}" session)" ]]; then
    local json state
    json="$(agents_json)" || exit 1
    state="$(lane_field "${json}" "$(get "${f}" session)" state)"
    case "${state}" in
      working|blocked) die "lane-${id} is ${state}; stop it first with: claude stop $(lane_field "${json}" "$(get "${f}" session)" id)" ;;
    esac
  fi
  if [[ ${dropped} -eq 0 ]]; then
    [[ "${st}" == "running" ]] || die "task ${id} is ${st}; only a started lane lands. To drop it: orch-lane.sh done ${id} --dropped"
    command -v gh >/dev/null 2>&1 || die "gh is not installed, so the merge of ${id}'s pull request cannot be checked"
    pr="$(pr_of "$(get "${f}" branch)")" || die "gh could not be asked about ${id}'s pull request; check 'gh auth status'"
    [[ "${pr}" == *" MERGED "* ]] \
      || die "the pull request for ${id} is not merged (${pr}); land it first, or drop the task with: orch-lane.sh done ${id} --dropped"
  fi
  remove_lane "${id}" "$(get "${f}" worktree)"
  if [[ ${dropped} -eq 1 ]]; then st=dropped; else st=landed; fi
  set_fields "${f}" status "${st}"
  mv -f "${f}" "${LANES}/done/${id}.task" || die "cannot move ${id} to done/"
  rm -f "${LANES}/${id}.settings.json"
  printf '%s %s\n' "${st}" "${id}"
}

case "${1:-}" in
  add|start|status|fix|done) c="$1"; shift; "cmd_${c}" "$@" ;;
  *) die 'usage: orch-lane.sh add|start|status|fix|done (see the top of this script)' 2 ;;
esac
