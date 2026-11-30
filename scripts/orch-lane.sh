#!/usr/bin/env bash
# LLM Orchestrator — lanes: the lead's ledger and lane launcher (docs/specs/lanes.md).
#
#   orch-lane.sh add <id> "<title>" [--ticket <path>] [--blocked-by <id,id>]
#   orch-lane.sh start <id> [--model <m>]
#   orch-lane.sh status
#   orch-lane.sh fix <id> "<what>"
#   orch-lane.sh done <id>
#
# The ledger is one `key: value` file per task under
# ~/.llm-orchestrator/sessions/<project-hash>/lanes/, outside Git. Every write
# is temp file then rename, so a reader never sees a half-written task.
# Run by the lead from anywhere in the repository. Bash 3.2 compatible.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/lib/orch-project.sh
. "${SCRIPT_DIR}/lib/orch-project.sh"

OWNER_ID="lanes"   # constant, so any successor lead can release and land

die() { printf 'orch-lane: %s\n' "$1" >&2; exit "${2:-1}"; }

GIT_COMMON="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || die "not inside a git repository; run this from your project"
REPO_ROOT="$(dirname "${GIT_COMMON}")"
cd "${REPO_ROOT}" || die "cannot enter ${REPO_ROOT}"
LANES="${ORCH_HOME:-${HOME}/.llm-orchestrator}/sessions/$(orch_project_hash)/lanes"
mkdir -p "${LANES}/done" || die "cannot create ${LANES}"

valid_id() { [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]] || die "task id may use only letters, digits, dot, dash and underscore; got '$1'" 2; }
task_file() { printf '%s/%s.task' "${LANES}" "$1"; }
get() { sed -n "s/^$2: //p" "$1" | head -n 1; }

# set_fields <file> key value [key value ...]: rewrite to a temp file, then rename.
set_fields() {
  local f="$1" tmp; shift
  tmp="${f}.tmp.$$.${RANDOM}"
  cp "${f}" "${tmp}" || die "cannot write ${tmp}"
  while [[ $# -ge 2 ]]; do
    if grep -q "^$1: " "${tmp}"; then
      awk -v k="$1: " -v v="$2" 'index($0,k)==1 {print k v; next} {print}' "${tmp}" > "${tmp}.x" && mv -f "${tmp}.x" "${tmp}"
    else
      printf '%s: %s\n' "$1" "$2" >> "${tmp}"
    fi
    shift 2
  done
  mv -f "${tmp}" "${f}" || die "cannot write ${f}"
}

# agents_json: the live session list. Read only `id`, `sessionId`, `state`.
agents_json() { claude agents --json --all 2>/dev/null || printf '[]'; }
# session_field <json> <key> <value> <field>
session_field() {
  printf '%s' "$1" | python3 -c '
import json, sys
k, v, f = sys.argv[1:4]
try: rows = json.load(sys.stdin)
except ValueError: rows = []
for r in rows:
    if r.get(k) == v:
        print(r.get(f, "")); break
' "$2" "$3" "$4"
}

# bg_id: the short id from `claude --bg` output ("backgrounded · <id> · <name>").
bg_id() { sed -n 's/^backgrounded · \([A-Za-z0-9]*\).*/\1/p' | head -n 1; }

write_settings() {
  local id="$1" out="${LANES}/$1.settings.json"
  python3 - "${PLUGIN_ROOT}/templates/lane-settings.json" "${id}" "${out}.tmp.$$" <<'PY' || die "cannot write lane settings"
import json, sys
src, lane, out = sys.argv[1:4]
s = json.load(open(src))
s.setdefault("env", {})["ORCH_LANE"] = lane
json.dump(s, open(out, "w"), indent=2)
PY
  mv -f "${out}.tmp.$$" "${out}" || die "cannot write ${out}"
  printf '%s' "${out}"
}

cmd_add() {
  local id="${1:-}" title="${2:-}" ticket="" blocked=""
  [[ -n "${id}" && -n "${title}" ]] || die 'usage: orch-lane.sh add <id> "<title>" [--ticket <path>] [--blocked-by <id,id>]' 2
  valid_id "${id}"; shift 2
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ticket) ticket="${2:-}"; shift 2 ;;
      --blocked-by) blocked="${2:-}"; shift 2 ;;
      *) die "unknown option '$1' for add" 2 ;;
    esac
  done
  [[ -e "${LANES}/done/${id}.task" ]] && die "task ${id} already exists in done/; pick another id"
  local tmp="${LANES}/.${id}.new.$$"
  printf 'id: %s\ntitle: %s\nticket: %s\nstatus: ready\nblocked_by: %s\nsession: \nbranch: \nworktree: \npr: \nattempts: 0\nnote: \n' \
    "${id}" "${title}" "${ticket}" "${blocked}" > "${tmp}" || die "cannot write ${tmp}"
  # ln fails if the target exists, so two adds of one id cannot both win.
  if ! ln "${tmp}" "$(task_file "${id}")" 2>/dev/null; then
    rm -f "${tmp}"; die "task ${id} already exists; see orch-lane.sh status"
  fi
  rm -f "${tmp}"
  printf 'added %s: %s\n' "${id}" "${title}"
}

cmd_start() {
  local id="${1:-}" model=""
  [[ -n "${id}" ]] || die 'usage: orch-lane.sh start <id> [--model <m>]' 2
  valid_id "${id}"; shift
  if [[ "${1:-}" == "--model" ]]; then model="${2:-}"; [[ -n "${model}" ]] || die "--model needs a value" 2; fi
  local f; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}; add it with: orch-lane.sh add ${id} \"<title>\""
  local st; st="$(get "${f}" status)"
  [[ "${st}" == "ready" ]] || die "task ${id} is ${st}, not ready; only a ready task starts"
  local b bf
  for b in $(get "${f}" blocked_by | tr ',' ' '); do
    bf="${LANES}/done/${b}.task"
    [[ -f "${bf}" && "$(get "${bf}" status)" == "landed" ]] || die "task ${id} waits on ${b}, which has not landed"
  done

  local line wt branch
  line="$(bash "${SCRIPT_DIR}/orch-worktree-materialize.sh" "${OWNER_ID}" "${id}")" \
    || die "could not make the worktree for ${id} (see the message above)"
  wt="$(printf '%s' "${line}" | cut -f2)"; branch="$(printf '%s' "${line}" | cut -f3)"

  local settings kickoff out short sid
  settings="$(write_settings "${id}")"
  kickoff="You are lane ${id} of $(basename "${REPO_ROOT}"). The lead is the session named \"lead\".
Task: $(get "${f}" title). Ticket: $(get "${f}" ticket). Branch: ${branch}. Worktree: ${wt}.
Read ${PLUGIN_ROOT}/skills/lanes/references/lane.md, then begin. Nothing else is required reading."
  set -- --bg --name "lane-${id}" --settings "${settings}"
  [[ -n "${model}" ]] && set -- "$@" --model "${model}"
  out="$(cd "${wt}" && claude "$@" "${kickoff}" 2>&1)" \
    || die "claude --bg failed for ${id}: ${out}. The worktree ${wt} stays; fix the cause and run: orch-lane.sh start ${id}"
  short="$(printf '%s\n' "${out}" | bg_id)"
  sid="$(session_field "$(agents_json)" id "${short}" sessionId)"
  [[ -n "${sid}" ]] || die "lane-${id} started but its session id was not found in 'claude agents --json --all'; check it with: claude agents"
  set_fields "${f}" status running session "${sid}" branch "${branch}" worktree "${wt}" \
    attempts "$(( $(get "${f}" attempts) + 1 ))"
  printf 'started lane-%s (session %s) in %s\n' "${id}" "${sid}" "${wt}"
  printf 'next: SendMessage to lane-%s with notify_when_idle\n' "${id}"
}

cmd_status() {
  local json f id st ready="" running=0 owner=0 live
  json="$(agents_json)"
  for f in "${LANES}"/*.task; do
    [[ -f "${f}" ]] || continue
    id="$(get "${f}" id)"; st="$(get "${f}" status)"
    case "${st}" in
      running)
        running=$((running + 1))
        live="$(session_field "${json}" sessionId "$(get "${f}" session)" state)"
        printf '%s  running  lane-%s is %s  %s\n' "${id}" "${id}" "${live:-not listed}" "$(get "${f}" title)" ;;
      ready)
        local b ok=1
        for b in $(get "${f}" blocked_by | tr ',' ' '); do
          [[ "$(get "${LANES}/done/${b}.task" status 2>/dev/null)" == "landed" ]] || ok=0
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
}

cmd_fix() {
  local id="${1:-}" what="${2:-}"
  [[ -n "${id}" && -n "${what}" ]] || die 'usage: orch-lane.sh fix <id> "<what>"' 2
  valid_id "${id}"
  local f sid wt out short; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}"
  sid="$(get "${f}" session)"; wt="$(get "${f}" worktree)"
  [[ -n "${sid}" && -d "${wt}" ]] || die "task ${id} has no lane to continue; start it with: orch-lane.sh start ${id}"
  # A finished lane's process lingers for about an hour; resuming it then starts
  # a copy with a new session id. Stopping it first makes resume continue it.
  claude stop "$(session_field "$(agents_json)" sessionId "${sid}" id)" >/dev/null 2>&1 || true
  out="$(cd "${wt}" && claude --resume "${sid}" --bg --settings "${LANES}/${id}.settings.json" "${what}" 2>&1)" \
    || die "could not resume lane-${id}: ${out}"
  short="$(printf '%s\n' "${out}" | bg_id)"
  case "${sid}" in
    "${short}"*) printf 'resumed lane-%s (session %s)\n' "${id}" "${sid}" ;;
    *) printf 'orch-lane: lane-%s did not resume in place; claude said: %s\n' "${id}" "${out}" >&2; return 1 ;;
  esac
  set_fields "${f}" status running
}

cmd_done() {
  local id="${1:-}"
  [[ -n "${id}" ]] || die 'usage: orch-lane.sh done <id>' 2
  valid_id "${id}"
  local f wt; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}"
  wt="$(get "${f}" worktree)"
  if [[ -n "${wt}" && -d "${wt}" ]]; then
    git worktree remove "${wt}" \
      || die "git refused to remove ${wt}; it has changes not in the branch. Look at them with: git -C ${wt} status"
  fi
  bash "${SCRIPT_DIR}/orch-worktree-materialize.sh" --release "${OWNER_ID}" "${id}" \
    || die "could not release the claim for ${id} (see the message above)"
  set_fields "${f}" status landed
  mv -f "${f}" "${LANES}/done/${id}.task" || die "cannot move ${id} to done/"
  rm -f "${LANES}/${id}.settings.json"
  printf 'landed %s\n' "${id}"
}

case "${1:-}" in
  add|start|status|fix|done) c="$1"; shift; "cmd_${c}" "$@" ;;
  *) die 'usage: orch-lane.sh add|start|status|fix|done (see the top of this script)' 2 ;;
esac
