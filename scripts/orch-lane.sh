#!/usr/bin/env bash
# LLM Orchestrator — lanes: the lead's ledger and lane launcher (docs/specs/lanes.md).
#
#   orch-lane.sh add <id> "<title>" [--ticket <path>] [--blocked-by <id,id>]
#   orch-lane.sh start <id> [--model <m>]
#   orch-lane.sh status
#   orch-lane.sh fix <id> "<what>"
#   orch-lane.sh restart <id> [--model <m>]   a fresh session on the same worktree
#   orch-lane.sh done <id> [--dropped]
#   orch-lane.sh takeover [<session-id>]      record this session, and its name, as the lead
#   orch-lane.sh at-limit <id>                run by a lane's own StopFailure hook
#   orch-lane.sh ask <id> "<question>"        a lane's question: kept on its task, shown by status
#   orch-lane.sh lead-stalled                 run by the plugin's StopFailure hook in every
#                                             session: acts only for the recorded lead
#   orch-lane.sh lead-stalled --from-lane <id> [<pr> <result>]   run by a lane handing in:
#                                             start a lead if none is running, print its name,
#                                             and wake it when it is on another account
#
# A project may add lane settings in .llm-orchestrator/lane-settings.json
# (merged over templates/lane-settings.json) and name an account script in
# ORCH_LANE_ENV: it is run with the task id and the accounts already tried, and
# its KEY=VALUE lines (e.g. CLAUDE_CONFIG_DIR=~/.claude-two) go to the lane.
# With none, a session at its usage limit moves to the next of ~/.claude and
# ~/.claude-* that has this plugin enabled (default_account).
#
# The lead is whichever session first runs `add` or `start` (or `takeover`):
# no start command and no fixed name. Lanes address it by its recorded name.
#
# The ledger is one `key: value` file per task under
# ~/.llm-orchestrator/sessions/<project-hash>/lanes/, outside Git. Every write
# is temp file then rename, so a reader never sees a half-written task.
# Hand-in is not stored: `status` and `done` read it from the lane branch's
# pull request. Run by the lead from anywhere in the repository. Bash 3.2.

set -uo pipefail

# The plugin's StopFailure hook runs `lead-stalled` in every session of every
# project. It must cost a ledger read and say nothing unless that session is
# the recorded lead: no lane, no session outside Git, no project without a
# ledger.
HOOK=0
if [[ "${1:-}" == "lead-stalled" ]]; then case "${2:-}" in --from-lane|--detached) ;; *) HOOK=1 ;; esac; fi
[[ ${HOOK} -eq 0 || -z "${ORCH_LANE:-}" ]] || exit 0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PLUGIN_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/lib/orch-project.sh
. "${SCRIPT_DIR}/lib/orch-project.sh"

OWNER_ID="lanes"   # constant, so any successor lead can release and land

die() { printf 'orch-lane: %s\n' "$1" >&2; exit "${2:-1}"; }

GIT_COMMON="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || { [[ ${HOOK} -eq 0 ]] || exit 0; die "not inside a git repository; run this from your project"; }
REPO_ROOT="$(dirname "${GIT_COMMON}")"
cd "${REPO_ROOT}" || die "cannot enter ${REPO_ROOT}"
SESSION_DIR="${ORCH_HOME:-${HOME}/.llm-orchestrator}/sessions/$(orch_project_hash)"
LANES="${SESSION_DIR}/lanes"
[[ ${HOOK} -eq 0 || -s "${LANES}/lead" ]] || exit 0
mkdir -p "${LANES}/done" || die "cannot create ${LANES}"
# Hooks run this script from a lane's worktree, so the account script is named in full.
case "${ORCH_LANE_ENV:-}" in ""|/*) ;; *) ORCH_LANE_ENV="${REPO_ROOT}/${ORCH_LANE_ENV}" ;; esac

valid_id() { [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]] || die "task id may use only letters, digits, dot, dash and underscore; got '$1'" 2; }
task_file() { printf '%s/%s.task' "${LANES}" "$1"; }
get() { sed -n "s/^$2: //p" "$1" 2>/dev/null | head -n 1; }
oneline() { printf '%s' "$1" | tr '\r\n' '  '; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# in_cfg <dir> <command...>: run under the account folder a lane was started
# with, whatever account the caller is on. `default` is Claude Code's own
# folder (no CLAUDE_CONFIG_DIR); empty is a task from before this was recorded.
in_cfg() {
  local d="$1"; shift
  case "${d}" in
    "") "$@" ;;
    default) ( unset CLAUDE_CONFIG_DIR; "$@" ) ;;
    *) CLAUDE_CONFIG_DIR="${d}" "$@" ;;
  esac
}
# is_lead: false only when a lead is recorded and this session is another one.
# The recorded id may be the short id, so it is matched as a prefix.
is_lead() {
  local l; l="$(get "${LANES}/lead" session)"
  [[ -n "${l}" && -n "${CLAUDE_CODE_SESSION_ID:-}" ]] || return 0
  case "${CLAUDE_CODE_SESSION_ID}" in "${l}"*) return 0 ;; esac
  return 1
}
require_lead() {
  [[ -z "${AUTO:-}" ]] || return 0   # the script's own restart of a lane at its limit
  # A recorded lead that is no longer running never refuses anyone: the caller takes its place.
  is_lead || lead_alive "$(get "${LANES}/lead" session)" "$(get "${LANES}/lead" config_dir)" || ensure_lead
  is_lead || die "this session is not the recorded lead ($(get "${LANES}/lead" session)): it does nothing with lane messages. To take over: orch-lane.sh takeover"
}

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
# notify <words>: one macOS notification for the owner; nothing where osascript is absent.
notify() {
  command -v osascript >/dev/null 2>&1 || return 0
  osascript -e 'on run a' -e 'display notification (item 1 of a) with title "Lanes"' -e 'end run' "$1" >/dev/null 2>&1 || true
}
# detach <subcommand...>: run this script again in a session of its own, so a
# hook returns at once and stopping the session that ran the hook does not stop it.
detach() {
  ( python3 -c 'import os, sys; os.setsid(); os.execvp("bash", ["bash"] + sys.argv[1:])' \
      "${SCRIPT_DIR}/orch-lane.sh" "$@" </dev/null >/dev/null 2>&1 & )
}
# hook_field <json> <field>: one field of a hook's input.
hook_field() {
  printf '%s' "$1" | python3 -c '
import json, sys
try: print(json.load(sys.stdin).get(sys.argv[1]) or "")
except Exception: pass' "$2" 2>/dev/null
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
# working_id <json> <name> <not-id>: the id of a working session of that name
# other than <not-id>. Earlier, stopped sessions of a lane stay listed under
# its name, so only a working one can be the session just started.
working_id() {
  printf '%s' "$1" | python3 -c '
import json, sys
n, x = sys.argv[1:3]
for r in json.load(sys.stdin):
    if r.get("name") == n and r.get("state") == "working" and r.get("id") != x:
        print(r.get("id", "")); break
' "$2" "$3"
}

# lane_field <json> <session> <field>: the ledger may hold the sessionId or only the short id.
lane_field() {
  local v; v="$(json_field "$1" sessionId "$2" "$3")"
  [[ -n "${v}" ]] || v="$(json_field "$1" id "$2" "$3")"
  printf '%s' "${v}"
}

# session_name <session> [<config-dir>]: the name Claude Code lists that session
# under (a plain session has a default one), or nothing when it is not listed.
session_name() {
  local json; json="$(in_cfg "${2:-}" agents_json 2>/dev/null)" || return 0
  printf '%s' "${json}" | python3 -c '
import json, sys
s = sys.argv[1]
try: rows = json.load(sys.stdin)
except ValueError: sys.exit(0)
for r in rows:
    if str(r.get("sessionId", "")).startswith(s) or r.get("id") == s:
        print(r.get("name") or ""); break' "$1" 2>/dev/null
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

# write_settings <id> <base> <env-lines>: the template, the project's own
# .llm-orchestrator/lane-settings.json merged over it (objects merge, lists
# append, anything else replaces), then the lane's placeholders and env.
# With id `lead` there is no template: auto mode, inbound accept and the env.
write_settings() {
  local id="$1" base="$2" out="${LANES}/$1.settings.json"
  ORCH_LANE_ENV_LINES="$3" python3 - "$( [[ "${id}" == "lead" ]] || printf '%s' "${PLUGIN_ROOT}/templates/lane-settings.json" )" "${id}" "${base}" \
    "${SCRIPT_DIR}/orch-lane.sh" "$( [[ "${id}" == "lead" ]] || printf '%s' "${REPO_ROOT}/.llm-orchestrator/lane-settings.json" )" "${out}.tmp.$$" <<'PY' || return 1
import json, os, shlex, sys
src, lane, base, script, extra, out = sys.argv[1:7]
def merge(a, b):
    for k, v in b.items():
        if isinstance(v, dict) and isinstance(a.get(k), dict): merge(a[k], v)
        elif isinstance(v, list) and isinstance(a.get(k), list): a[k] += [x for x in v if x not in a[k]]
        else: a[k] = v
def fill(x):
    if isinstance(x, dict): return {k: fill(v) for k, v in x.items()}
    if isinstance(x, list): return [fill(v) for v in x]
    if isinstance(x, str):
        return x.replace("<base>", base).replace("<lane-script>", shlex.quote(script)).replace("<lane>", lane)
    return x
s = json.load(open(src)) if src else {"permissions": {"defaultMode": "auto"}, "crossSessionInbound": "accept"}
if os.path.isfile(extra):
    try:
        p = json.load(open(extra))
        assert isinstance(p, dict), "it must hold one JSON object"
    except (ValueError, AssertionError) as e:
        sys.exit("orch-lane: %s cannot be used: %s" % (extra, e))
    merge(s, p)
s = fill(s)
if not isinstance(s.get("env"), dict): s["env"] = {}
for line in os.environ.get("ORCH_LANE_ENV_LINES", "").splitlines():
    k, sep, v = line.partition("=")
    if sep: s["env"][k] = v
if lane != "lead": s["env"]["ORCH_LANE"] = lane
os.umask(0o077)   # the env block may hold whatever the account script printed
json.dump(s, open(out, "w"), indent=2)
PY
  mv -f "${out}.tmp.$$" "${out}" || return 1
  printf '%s' "${out}"
}

# default_account <tried>: with no project script, the first of ~/.claude and
# ~/.claude-* that has this plugin enabled in its settings.json (so it is a
# real account folder) and is neither tried nor the one in use.
default_account() {
  python3 - "$1" "${CLAUDE_CONFIG_DIR:-default}" <<'PY'
import glob, json, os, sys
home = os.path.expanduser("~"); tried = set(sys.argv[1].split(",")) | {sys.argv[2]}
if "default" in tried: tried.add(home + "/.claude")
for d in [home + "/.claude"] + sorted(glob.glob(home + "/.claude-*")):
    try: on = json.load(open(d + "/settings.json")).get("enabledPlugins") or {}
    except (OSError, ValueError, AttributeError): continue
    if d not in tried and any(v and k.split("@")[0] == "llm-orchestrator" for k, v in on.items()):
        print("CLAUDE_CONFIG_DIR=" + d); break
PY
}

# account_env <id> <tried>: the KEY=VALUE lines of the project's account
# script when ORCH_LANE_ENV names one. Without one: nothing for a first start
# (no account tried: the lane runs where the lead does), else default_account.
account_env() {
  if [[ -z "${ORCH_LANE_ENV:-}" ]]; then [[ -z "$2" ]] || default_account "$2"; return 0; fi
  [[ -f "${ORCH_LANE_ENV}" && -x "${ORCH_LANE_ENV}" ]] || die "ORCH_LANE_ENV names ${ORCH_LANE_ENV}, which is not an executable file"
  local out
  out="$("${ORCH_LANE_ENV}" "$1" "$2")" \
    || die "the account script ${ORCH_LANE_ENV} gave no account for $1 (already tried: ${2:-none}); nothing was started"
  printf '%s\n' "${out}" | grep -E '^[A-Za-z_][A-Za-z0-9_]*=' | sed "s|=~/|=${HOME}/|" || true
}

# pick_account <who> <tried>: the script's lines, when they name an account
# folder <who> has not run on yet; else nothing. The script is asked once.
pick_account() {
  local envl new
  envl="$(account_env "$1" "$2" 2>/dev/null)" || return 0
  new="$(printf '%s\n' "${envl}" | sed -n 's/^CLAUDE_CONFIG_DIR=//p' | head -n 1)"
  case ",$2," in *",${new},"*) return 0 ;; esac
  printf '%s\n' "${envl}"
}
# hook_env: what a background session's hooks need and do not inherit.
hook_env() {
  [[ -z "${ORCH_HOME:-}" ]] || printf 'ORCH_HOME=%s\n' "${ORCH_HOME}"
  [[ -z "${ORCH_LANE_ENV:-}" ]] || printf 'ORCH_LANE_ENV=%s\n' "${ORCH_LANE_ENV}"
}

# brief <task-file> <branch> <worktree>: what every lane session is told first.
brief() {
  local n; n="$(get "${LANES}/lead" name)"
  printf 'The lead is the session recorded in %s/lead%s. It can be replaced: take its name from the `lead:` line you get when you hand in, never from memory.\nTask: %s. Ticket: %s. Branch: %s. Worktree: %s.' \
    "${LANES}" "${n:+, named \"${n}\" now}" "$(get "$1" title)" "$(get "$1" ticket)" "$2" "$3"
}

# launch <id> <worktree> <base> <model> <env-lines> <prompt> [<not-id>]: write
# the settings and start the background session from inside the worktree.
# With id `lead` it starts the lead, from the folder given.
# Sets LAUNCH_SHORT (empty if none started), LAUNCH_OUT and LAUNCH_CFG;
# returns 1 only when the settings could not be written.
launch() {
  local id="$1" wt="$2" base="$3" model="$4" envl="$5" prompt="$6" skip="${7:-}" settings line name="lane-$1"
  local envargs rc; envargs=("ORCH_LANE=${id}")
  [[ "${id}" != "lead" ]] || { name="lead"; envargs=("ORCH_LEAD=1"); }
  LAUNCH_SHORT=""; LAUNCH_OUT=""; LAUNCH_CFG=""
  # A background session inherits no shell variables, and its hook must find
  # this ledger and the account script; then whatever the account script said.
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    envargs+=("${line}")
    case "${line}" in CLAUDE_CONFIG_DIR=*) LAUNCH_CFG="${line#*=}" ;; esac
  done <<< "$(hook_env; printf '%s\n' "${envl}")"
  # Record the folder in use even when the script named none: a later lead may be on another account.
  [[ -n "${LAUNCH_CFG}" ]] || LAUNCH_CFG="${CLAUDE_CONFIG_DIR:-default}"
  settings="$(write_settings "${id}" "${base}" "$(printf '%s\n' "${envargs[@]}")")" && [[ -s "${settings}" ]] || return 1
  # The plugin by its folder: an account folder may not have it installed, and
  # the session needs its skills and (the lead) its StopFailure hook.
  set -- --bg --name "${name}" --settings "${settings}" --plugin-dir "${PLUGIN_ROOT}"
  [[ -n "${model}" ]] && set -- "$@" --model "${model}"
  LAUNCH_OUT="$(cd "${wt}" && env "${envargs[@]}" claude "$@" "${prompt}" 2>&1)"; rc=$?
  LAUNCH_SHORT="$(printf '%s\n' "${LAUNCH_OUT}" | bg_id)"
  if [[ -z "${LAUNCH_SHORT}" && ${rc} -eq 0 ]]; then
    LAUNCH_SHORT="$(working_id "$(in_cfg "${LAUNCH_CFG}" agents_json)" "${name}" "${skip}")"
  fi
  [[ "${LAUNCH_SHORT}" != "${skip}" ]] || LAUNCH_SHORT=""
  return 0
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
  ensure_lead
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
  ensure_lead
  require_lead
  local f; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}; add it with: orch-lane.sh add ${id} \"<title>\""
  local st; st="$(get "${f}" status)"
  [[ "${st}" == "ready" ]] || die "task ${id} is ${st}, not ready; only a ready task starts"
  local b
  for b in $(get "${f}" blocked_by | tr ',' ' '); do
    [[ "$(get "${LANES}/done/${b}.task" status)" == "landed" ]] || die "task ${id} waits on ${b}, which has not landed"
  done

  local envl; envl="$(account_env "${id}" "")" || exit 1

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

  local kickoff sid
  kickoff="You are lane ${id} of $(basename "${REPO_ROOT}"). $(brief "${f}" "${branch}" "${wt}")
Read ${PLUGIN_ROOT}/skills/lanes/references/lane.md, then begin. Nothing else is required reading."
  launch "${id}" "${wt}" "${base}" "${model}" "${envl}" "${kickoff}" \
    || { unmake "${id}" "${wt}" "${branch}"; die "could not write the lane settings for ${id}; nothing was started"; }
  if [[ -z "${LAUNCH_SHORT}" ]]; then
    unmake "${id}" "${wt}" "${branch}"
    die "claude did not start lane-${id}; it said: ${LAUNCH_OUT}
The worktree was removed. Fix the cause and run: orch-lane.sh start ${id}"
  fi
  sid="$(json_field "$(in_cfg "${LAUNCH_CFG}" agents_json)" id "${LAUNCH_SHORT}" sessionId)"
  set_fields "${f}" status running session "${sid:-${LAUNCH_SHORT}}" branch "${branch}" worktree "${wt}" \
    attempts "$(( $(get "${f}" attempts) + 1 ))" config_dir "${LAUNCH_CFG}" tried "${LAUNCH_CFG}" model "${model}"
  [[ -n "${sid}" ]] || die "lane-${id} started as ${LAUNCH_SHORT}, but its full session id was not listed; the ledger records ${LAUNCH_SHORT}. Check it with: claude agents"
  printf 'started lane-%s (session %s) in %s\n' "${id}" "${sid}" "${wt}"
  printf 'next: SendMessage to lane-%s with notify_when_idle\n' "${id}"
}

# restart <id>: a fresh session on the same worktree and branch, for a lane
# that met its usage limit (a session cannot be resumed under another account)
# or died beyond `fix`. A limit does not count as an attempt.
cmd_restart() {
  local id="${1:-}" model=""
  [[ -n "${id}" ]] || die 'usage: orch-lane.sh restart <id> [--model <m>]' 2
  valid_id "${id}"; shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --model) [[ -n "${2:-}" ]] || die "--model needs a value" 2; model="$2"; shift 2 ;;
      *) die "unknown argument '$1' for restart" 2 ;;
    esac
  done
  require_lead
  local f st wt branch old cfg tried envl json short state base prompt sid attempts
  f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}"
  [[ -n "${model}" ]] || model="$(get "${f}" model)"   # the model it was started with, unless another is named
  st="$(get "${f}" status)"; wt="$(get "${f}" worktree)"; branch="$(get "${f}" branch)"
  case "${st}" in running|at-limit) ;; *) die "task ${id} is ${st}; only a started lane restarts. Start it with: orch-lane.sh start ${id}" ;; esac
  [[ -n "${wt}" && -d "${wt}" ]] || die "the worktree of ${id} (${wt:-none recorded}) is gone, so there is nothing to carry on from; see: git worktree list"
  old="$(get "${f}" session)"; cfg="$(get "${f}" config_dir)"; tried="$(get "${f}" tried)"
  envl="${AUTO:-}"   # by hand: another account only at a limit, or when the project's script chooses
  [[ -n "${envl}" || ( "${st}" != "at-limit" && -z "${ORCH_LANE_ENV:-}" ) ]] || envl="$(account_env "${id}" "${tried}")" || exit 1
  base="$(base_branch)" || exit 1

  # Two sessions must never write in one worktree: the old one stops first.
  json="$(in_cfg "${cfg}" agents_json)" || exit 1
  short="$(lane_field "${json}" "${old}" id)"; state="$(lane_field "${json}" "${old}" state)"
  if [[ -n "${short}" ]] && ! in_cfg "${cfg}" claude stop "${short}" >/dev/null 2>&1; then
    case "${state}" in
      working|blocked) die "lane-${id} is still ${state} and could not be stopped, so nothing was started. Stop it with: claude stop ${short}  then run: orch-lane.sh restart ${id}" ;;
    esac
  fi

  prompt="You are lane ${id} of $(basename "${REPO_ROOT}"), taking over from a session that stopped. $(brief "${f}" "${branch}" "${wt}")
Read ${PLUGIN_ROOT}/skills/lanes/references/lane.md and the ticket; then git log and git status here, and this branch's pull request (gh pr view) if it has one. Carry on from where the work stands."
  launch "${id}" "${wt}" "${base}" "${model}" "${envl}" "${prompt}" "${short}" \
    || die "could not write the lane settings for ${id}; nothing was started"
  [[ -n "${LAUNCH_SHORT}" || -n "${AUTO:-}" ]] || notify "Lane ${id} ($(get "${f}" title)) could not be restarted. See: orch-lane.sh status"
  [[ -n "${LAUNCH_SHORT}" ]] || die "claude did not start a new lane-${id}; it said: ${LAUNCH_OUT}
The worktree and branch are untouched. Fix the cause and run: orch-lane.sh restart ${id}"
  sid="$(json_field "$(in_cfg "${LAUNCH_CFG}" agents_json)" id "${LAUNCH_SHORT}" sessionId)"
  attempts="$(get "${f}" attempts)"; [[ "${st}" == "at-limit" ]] || attempts=$(( attempts + 1 ))
  set_fields "${f}" status running session "${sid:-${LAUNCH_SHORT}}" attempts "${attempts}" \
    config_dir "${LAUNCH_CFG}" tried "${tried}${tried:+,}${LAUNCH_CFG}" limit_at "" model "${model}"
  printf 'restarted lane-%s (session %s) in %s\n' "${id}" "${sid:-${LAUNCH_SHORT}}" "${wt}"
  printf 'next: SendMessage to lane-%s with notify_when_idle\n' "${id}"
}

# at-limit <id>: run by the lane's own StopFailure hook (matcher rate_limit),
# with the hook's JSON on standard input. A session the ledger no longer
# records (one that was replaced) changes nothing.
cmd_at_limit() {
  local id="${1:-${ORCH_LANE:-}}" f sid hook=""
  [[ -n "${id}" ]] || die 'usage: orch-lane.sh at-limit <id>' 2
  valid_id "${id}"
  f="$(task_file "${id}")"
  [[ -f "${f}" && "$(get "${f}" status)" == "running" ]] || exit 0
  [[ -t 0 ]] || hook="$(hook_field "$(cat)" session_id)"
  sid="$(get "${f}" session)"
  if [[ -n "${hook}" && -n "${sid}" ]]; then case "${hook}" in "${sid}"*) ;; *) exit 0 ;; esac; fi
  set_fields "${f}" status at-limit limit_at "$(now)"
  detach auto-restart "${id}"
}

# auto-restart <id>: after at-limit, away from the hook. Restarts the lane on
# an account it has not run on, if the project's script offers one, and tells
# the owner either way.
cmd_auto_restart() {
  local id="$1" f what envl; f="$(task_file "${id}")"
  [[ -f "${f}" && "$(get "${f}" status)" == "at-limit" ]] || exit 0
  what="Lane ${id} ($(get "${f}" title)) met its usage limit"
  envl="$(pick_account "${id}" "$(get "${f}" tried)")"
  if [[ -z "${envl}" ]]; then
    notify "${what} and was not restarted: no other account is available. Restart it with: orch-lane.sh restart ${id}"
  elif ( AUTO="${envl}"; cmd_restart "${id}" ) >/dev/null 2>&1; then
    notify "${what} and was restarted on another account."
  else
    notify "${what} and could not be restarted. See: orch-lane.sh status"
  fi
}

# record_lead <session> <config-dir> <tried> <name>: who the lead is, and the
# name lanes send their messages to.
record_lead() {
  local tmp="${LANES}/.lead.tmp.$$"
  printf 'session: %s\nname: %s\nsince: %s\nconfig_dir: %s\ntried: %s\n' "$1" "$(oneline "$4")" "$(now)" "$2" "$3" > "${tmp}" && mv -f "${tmp}" "${LANES}/lead" \
    || { rm -f "${tmp}"; die "cannot write ${LANES}/lead"; }
}

# ensure_lead: the lead is whoever the owner gives lane work to. `add` and
# `start` record the calling session, taking over from any other recorded
# lead, running or not, and say so; a lane never is recorded. `fix`, `restart`
# and `done` refuse another session only while the recorded lead is running.
ensure_lead() {
  [[ -n "${CLAUDE_CODE_SESSION_ID:-}" && -z "${ORCH_LANE:-}" ]] || return 0
  is_lead && [[ -n "$(get "${LANES}/lead" session)" ]] || cmd_takeover
}

# lead_label: the recorded lead, for `status`.
lead_label() {
  local n; n="$(get "${LANES}/lead" name)"
  printf 'session %s%s' "$(get "${LANES}/lead" session)" "${n:+ (name: ${n})}"
}

# lead_name: the name the lead has now (a session can be renamed); the recorded one if it is not listed.
lead_name() {
  local n; n="$(session_name "$(get "${LANES}/lead" session)" "$(get "${LANES}/lead" config_dir)")"
  printf '%s' "${n:-$(get "${LANES}/lead" name)}"
}
# say_lead: the line a lane reads for where to send its message.
say_lead() {
  local s n; s="$(get "${LANES}/lead" session)"; n="$(lead_name)"
  if [[ -n "${n}" ]]; then printf 'lead: %s (session %s)\n' "${n}" "${s}"
  else printf 'lead: session %s has no recorded name; find its name in: claude agents --json --all\n' "${s}"; fi
}

# lead_alive <session> <config-dir>: is that session's process still there?
# A listing that cannot be read counts as alive: never restart on a guess.
lead_alive() {
  local json; json="$(in_cfg "$2" agents_json 2>/dev/null)" || return 0
  printf '%s' "${json}" | python3 -c '
import json, sys
s = sys.argv[1]
try: rows = json.load(sys.stdin)
except ValueError: sys.exit(0)
for r in rows:
    if str(r.get("sessionId", "")).startswith(s) or r.get("id") == s:
        sys.exit(0 if r.get("pid") or r.get("state") in ("working", "blocked") else 1)
sys.exit(1)' "$1"
}

# new_lead <old-session> <old-config-dir> <env-lines> <tried> <why>: start a
# background lead and record it, on the old lead's account unless the lines
# name another. One caller at a time: the mkdir is the claim, and a second
# caller starts nothing and prints the lead on record.
new_lead() {
  local old="$1" oldcfg="$2" envl="$3" tried="$4" why="$5" claim="${LANES}/lead-restart.claim" sid prompt oldshort where="claude agents"
  [[ -z "$(find "${claim}" -maxdepth 0 -mmin +10 2>/dev/null)" ]] || rmdir "${claim}" 2>/dev/null
  mkdir "${claim}" 2>/dev/null || { say_lead; return 0; }
  unset ORCH_LANE   # a lane starting it must not hand the lead its own lane id: that would silence the lead's hooks
  case "${oldcfg}" in default) unset CLAUDE_CONFIG_DIR ;; "") ;; *) export CLAUDE_CONFIG_DIR="${oldcfg}" ;; esac
  oldshort="$(lane_field "$(agents_json 2>/dev/null || printf '[]')" "${old}" id 2>/dev/null)"
  prompt="You are the new lead of $(basename "${REPO_ROOT}"): the earlier lead ${why}. Use the lanes skill. Run ${SCRIPT_DIR}/orch-lane.sh takeover, then ${SCRIPT_DIR}/orch-lane.sh status, and carry on landing and starting lanes."
  launch lead "${REPO_ROOT}" "" "" "${envl}" "${prompt}" "${oldshort}" || LAUNCH_SHORT=""
  if [[ -z "${LAUNCH_SHORT}" ]]; then
    rmdir "${claim}" 2>/dev/null
    notify "The lead of $(basename "${REPO_ROOT}") ${why} and could not be restarted. To carry on, open claude in ${REPO_ROOT} and tell it to carry on the lanes."
    die "a new lead could not be started; claude said: ${LAUNCH_OUT:-nothing (the lead settings could not be written)}"
  fi
  sid="$(json_field "$(in_cfg "${LAUNCH_CFG}" agents_json 2>/dev/null)" id "${LAUNCH_SHORT}" sessionId 2>/dev/null)"
  case ",${tried}," in *",${LAUNCH_CFG},"*) ;; *) tried="${tried}${tried:+,}${LAUNCH_CFG}" ;; esac
  record_lead "${sid:-${LAUNCH_SHORT}}" "${LAUNCH_CFG}" "${tried}" lead
  # The earlier lead must not act beside the new one; it is refused in any case.
  [[ -z "${oldshort}" ]] || claude stop "${oldshort}" >/dev/null 2>&1 || true
  rmdir "${claim}" 2>/dev/null
  [[ "${LAUNCH_CFG}" == "default" ]] || where="CLAUDE_CONFIG_DIR=${LAUNCH_CFG} claude agents"
  notify "The lead of $(basename "${REPO_ROOT}") ${why} and was restarted in the background. Open it: ${where}, then attach."
  say_lead
}

# wake_lead <own-folder> <lane> <text> <what>: a message does not cross account
# folders (seen on Claude Code 2.1.333), so for a lead on another one a one-off
# session on the lead's folder sends the fixed text, and a `relay:` line tells
# the lane not to. The text is the script's own: never the lane's free words.
wake_lead() {
  local cfg n out=""; cfg="$(get "${LANES}/lead" config_dir)"; n="$(lead_name)"
  # `default` and ~/.claude are one folder.
  local a="${cfg/#default/${HOME}/.claude}" b="${1/#default/${HOME}/.claude}"
  [[ -n "${cfg}" && "${a%/}" != "${b%/}" ]] || return 0
  # ORCH_ONE_JOB: the relay only sends; session-start.sh then shows it no handoff note to carry on.
  [[ -z "${n}" ]] || out="$(unset ORCH_LANE; export ORCH_ONE_JOB=1; in_cfg "${cfg}" python3 -c 'import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, start_new_session=True)
try: print(p.communicate(timeout=float(sys.argv[1]))[0].strip())
except subprocess.TimeoutExpired: os.killpg(p.pid, signal.SIGKILL)' "${ORCH_LANE_WAKE_TIMEOUT:-60}" \
    claude -p "Send one message with the SendMessage tool to the session named ${n} with exactly this text: '$3'. Then reply with the single word sent, or the exact error if the tool is missing or the send fails." --model haiku --permission-mode auto --no-session-persistence 2>/dev/null)"
  if [[ "${out}" == "sent" ]]; then printf 'relay: sent; the lead is woken, do not SendMessage\n'; return 0; fi
  notify "Lane $2 ($(get "$(task_file "$2")" title)) $4; its lead is on another account and could not be woken. Open the lead and it will pick it up."
  printf 'relay: failed; the lead is on another account and the owner was notified instead, do not SendMessage\n'
}

# hand_to_lead <lane> <text> <what>: a lane is about to tell the lead something.
# With no lead running, one is started; either way the lead's name is printed.
hand_to_lead() {
  local old cfg mine="${CLAUDE_CONFIG_DIR:-default}"; old="$(get "${LANES}/lead" session)"; cfg="$(get "${LANES}/lead" config_dir)"
  [[ -n "${old}" ]] || return 0
  if lead_alive "${old}" "${cfg}"; then say_lead
  else new_lead "${old}" "${cfg}" "" "$(get "${LANES}/lead" tried)" "was no longer running when lane $1 reported"; fi
  wake_lead "${mine}" "$@"
}

# ask <id> "<question>": a lane's question for the lead, kept on its task so
# `status` shows it whether or not the lane's message arrives.
cmd_ask() {
  local id="${1:-}" q="${2:-}" f
  [[ -n "${id}" && -n "${q}" ]] || die 'usage: orch-lane.sh ask <id> "<question>"' 2
  valid_id "${id}"; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}"
  set_fields "${f}" note "${q}"
  hand_to_lead "${id}" "lane ${id} asks: see orch-lane.sh status" "has a question"
}

# lead-stalled: `--from-lane <id>` from a lane about to hand in, or from the
# plugin's StopFailure hook (its JSON on standard input). The hook starts a
# new lead only at a usage limit with an untried account on offer; any other
# failure is a notification, and the session is left as it is.
cmd_lead_stalled() {
  local old tried hook="" sid err new what
  old="$(get "${LANES}/lead" session)"; tried="$(get "${LANES}/lead" tried)"
  [[ -n "${old}" ]] || exit 0
  case "${1:-}" in
    --from-lane)
      [[ -n "${2:-}" ]] || die 'usage: orch-lane.sh lead-stalled --from-lane <id> [<pr-number> READY|BLOCKED|GAVE-UP]' 2
      valid_id "$2"
      [[ $# -gt 2 ]] || { hand_to_lead "$2" "lane $2: handed in, see orch-lane.sh status" "handed in"; exit 0; }
      [[ "$3" =~ ^[0-9]+$ && "${4:-}" =~ ^(READY|BLOCKED|GAVE-UP)$ ]] || die "the pull request number is digits and the result is READY, BLOCKED or GAVE-UP; got '$3 ${4:-}'" 2
      hand_to_lead "$2" "lane $2: PR #$3, $4" "handed in pull request #$3"; exit 0 ;;
    --detached) sid="${2:-}"; err="${3:-}" ;;
    *) [[ -t 0 ]] || hook="$(cat)"
       sid="$(hook_field "${hook}" session_id)"
       case "${sid}" in "${old}"*) ;; *) exit 0 ;; esac   # any session but the recorded lead: nothing
       ls "${LANES}"/*.task >/dev/null 2>&1 || exit 0      # no open task: no lanes to carry on
       detach lead-stalled --detached "${sid}" "$(hook_field "${hook}" error)"; exit 0 ;;
  esac
  what="The lead of $(basename "${REPO_ROOT}")"
  if [[ "${err}" != "rate_limit" ]]; then
    notify "${what} stopped on an API error (${err:-unknown}). It carries on when a lane reports or when you type anything in it."
  elif new="$(pick_account lead "${tried}")" && [[ -n "${new}" ]]; then
    new_lead "${old}" "$(get "${LANES}/lead" config_dir)" "${new}" "${tried}" "met its usage limit" >/dev/null
  else
    notify "${what} met its usage limit and was not restarted: no other account is available. It carries on when the limit resets."
  fi
}

# takeover [<session-id>]: record which session is the lead, with the name
# Claude Code lists it under. An earlier lead then reads at `status` that it
# is retired.
cmd_takeover() {
  local sid="${1:-${CLAUDE_CODE_SESSION_ID:-}}" old name
  [[ -z "${ORCH_LANE:-}" ]] || die "a lane (${ORCH_LANE}) is never the lead; nothing was recorded"
  [[ -n "${sid}" ]] || die 'usage: orch-lane.sh takeover <session-id>  (CLAUDE_CODE_SESSION_ID is not set here; your id is the sessionId of your row in: claude agents --json --all)' 2
  [[ "${sid}" =~ ^[A-Za-z0-9-]+$ ]] || die "a session id uses only letters, digits and dashes; got '${sid}'" 2
  old="$(get "${LANES}/lead" session)"
  case "${old:+${sid}}" in
    "") ;;
    "${old}"*)   # a restarted lead's own takeover: its account and history stand
      name="$(session_name "${sid}")"; [[ -z "${name}" ]] || set_fields "${LANES}/lead" name "${name}"
      printf 'lead is still session %s\n' "${old}"; return 0 ;;
  esac
  name="$(session_name "${sid}")"
  record_lead "${sid}" "${CLAUDE_CONFIG_DIR:-default}" "${CLAUDE_CONFIG_DIR:-default}" "${name}"
  printf 'lead is now session %s (name: %s)\n' "${sid}" "${name:-not listed by claude agents}"
  [[ -z "${old}" || "${old}" == "${sid}" ]] || printf 'the earlier lead %s is retired: it does nothing with lane messages\n' "${old}"
}

cmd_status() {
  local json f id st ready="" running=0 owner=0 live pr gh_ok=1 cfg ljson lok lead
  local agents_ok=1 here_ok=1 here="${CLAUDE_CONFIG_DIR:-default}"
  json="$(agents_json)" || { agents_ok=0; here_ok=0; json='[]'; }
  command -v gh >/dev/null 2>&1 || gh_ok=0
  lead="$(get "${LANES}/lead" session)"
  if ! is_lead; then
    printf 'lead: %s. This session is not the recorded lead: do nothing with lane messages. To take over: orch-lane.sh takeover\n' "$(lead_label)"
  elif [[ -n "${lead}" ]]; then
    printf 'lead: %s\n' "$(lead_label)"
  fi
  for f in "${LANES}"/*.task; do
    [[ -f "${f}" ]] || continue
    id="$(get "${f}" id)"; st="$(get "${f}" status)"
    case "${st}" in
      running|at-limit)
        [[ "${st}" != "running" ]] || running=$((running + 1))
        cfg="$(get "${f}" config_dir)"; ljson="${json}"; lok=${here_ok}
        if [[ -n "${cfg}" && "${cfg}" != "${here}" ]]; then   # a lane on another account is listed by that account's supervisor
          lok=1; ljson="$(in_cfg "${cfg}" agents_json)" || { lok=0; agents_ok=0; ljson='[]'; }
        fi
        live="$(lane_field "${ljson}" "$(get "${f}" session)" state)"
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
        [[ -z "$(get "${f}" note)" ]] || printf '%s  asks: %s\n' "${id}" "$(get "${f}" note)"
        if [[ "${st}" == "at-limit" ]]; then
          printf '%s  at-limit  %s  lane-%s met its usage limit at %s; %s; restart it with: orch-lane.sh restart %s\n' "${id}" "$(get "${f}" title)" "${id}" "$(get "${f}" limit_at)" "${pr}" "${id}"
        else
          printf '%s  running  lane-%s is %s; %s  %s\n' "${id}" "${id}" "$( [[ ${lok} -eq 1 ]] && printf '%s' "${live:-not listed}" || printf 'unknown')" "${pr}" "$(get "${f}" title)"
        fi ;;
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
  require_lead
  local f sid wt json state short out cfg n=0 again=1; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}"
  sid="$(get "${f}" session)"; wt="$(get "${f}" worktree)"; cfg="$(get "${f}" config_dir)"
  [[ -n "${sid}" && -d "${wt}" ]] || die "task ${id} has no lane to continue; start it with: orch-lane.sh start ${id}"
  [[ "$(get "${f}" status)" != "at-limit" ]] \
    || die "lane-${id} met its account's usage limit; start a fresh session on its worktree with: orch-lane.sh restart ${id}"
  json="$(in_cfg "${cfg}" agents_json)" || exit 1
  state="$(lane_field "${json}" "${sid}" state)"
  case "${state}" in
    working|blocked) die "lane-${id} is ${state}; send it the words with SendMessage to lane-${id} instead of fix" ;;
    done|failed|stopped)
      # A finished lane's process lingers for about an hour; resuming it then
      # starts a copy. Stopping it first makes resume continue it. The session
      # keeps its saved settings; passing flags again would also start a copy.
      in_cfg "${cfg}" claude stop "$(lane_field "${json}" "${sid}" id)" >/dev/null 2>&1 || true
      # The stop returns before the process is gone, and a resume in that gap
      # starts a copy too (seen on 2.1.333): wait, at most 15 s, for the pid to leave the listing.
      while [[ $n -lt 15 && "$(lane_field "$(in_cfg "${cfg}" agents_json 2>/dev/null)" "${sid}" pid 2>/dev/null)" =~ ^[0-9]+$ ]]; do
        sleep 1; n=$((n+1))
      done ;;
  esac
  # A leading space keeps words such as "- item" from being read as an option.
  case "${what}" in -*) what=" ${what}" ;; esac
  while :; do
    out="$(cd "${wt}" && in_cfg "${cfg}" claude --resume "${sid}" --bg "${what}" 2>&1)"
    short="$(printf '%s\n' "${out}" | bg_id)"
    [[ -n "${short}" ]] || die "could not resume lane-${id}; claude said: ${out}"
    case "${sid}" in "${short}"*) break ;; esac
    in_cfg "${cfg}" claude stop "${short}" >/dev/null 2>&1 \
      || die "lane-${id} did not resume in place, and copy ${short} is still running; stop it with: claude stop ${short}"
    # One more try, later: the stopped session may still have been letting go.
    [[ ${again} -eq 1 ]] || die "lane-${id} did not resume in place (Claude started copy ${short}, now stopped); claude said: ${out}"
    again=0; sleep "${ORCH_LANE_RETRY_WAIT:-5}"
  done
  set_fields "${f}" status running note ""
  printf 'resumed lane-%s (session %s)\n' "${id}" "${sid}"
}

cmd_done() {
  local id="${1:-}" dropped=0
  [[ -n "${id}" ]] || die 'usage: orch-lane.sh done <id> [--dropped]' 2
  valid_id "${id}"
  case "${2:-}" in --dropped) dropped=1 ;; "") ;; *) die "unknown argument '$2' for done" 2 ;; esac
  require_lead
  local f st pr branch; f="$(task_file "${id}")"
  [[ -f "${f}" ]] || die "no open task ${id}"
  st="$(get "${f}" status)"; branch="$(get "${f}" branch)"
  if [[ ${dropped} -eq 1 && -n "$(get "${f}" session)" ]]; then
    local json state
    json="$(in_cfg "$(get "${f}" config_dir)" agents_json)" || exit 1
    state="$(lane_field "${json}" "$(get "${f}" session)" state)"
    case "${state}" in
      working|blocked) die "lane-${id} is ${state}; stop it first with: claude stop $(lane_field "${json}" "$(get "${f}" session)" id)" ;;
    esac
  fi
  if [[ ${dropped} -eq 0 ]]; then
    [[ "${st}" == "running" || "${st}" == "at-limit" ]] || die "task ${id} is ${st}; only a started lane lands. To drop it: orch-lane.sh done ${id} --dropped"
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
  [[ ${dropped} -eq 0 && -n "${branch}" ]] || return 0
  git branch -q -d "${branch}" 2>/dev/null \
    || printf 'kept the local branch %s: git does not see it as merged here (a squash merge looks so). Delete it with: git branch -D %s\n' "${branch}" "${branch}"
}

case "${1:-}" in
  add|start|status|fix|restart|done|takeover|ask) c="$1"; shift; "cmd_${c}" "$@" ;;
  at-limit) shift; cmd_at_limit "$@" ;;
  auto-restart) shift; cmd_auto_restart "$@" ;;
  lead-stalled) shift; cmd_lead_stalled "$@" ;;
  *) die 'usage: orch-lane.sh add|start|status|fix|restart|done|takeover (see the top of this script)' 2 ;;
esac
