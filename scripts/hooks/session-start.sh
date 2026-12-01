#!/usr/bin/env bash
# LLM Orchestrator SessionStart hook.
#
# Loads the using-orchestrator meta-skill core (when a skill applies) as session
# context, plus its reply-format block only in a project whose cadence.json is
# enabled. User-curated facts live in Claude Code's native CLAUDE.md; plugin
# state is read by the skills that use it, not ambient.
#
# The meta-skill bootstrap always loads. The post-compaction advisory is
# profile-aware: suppressed under ORCH_HOOK_PROFILE=minimal and when
# ORCH_DISABLED_HOOKS contains "orch-handoff-nudge". Disable this hook entirely
# via ORCH_DISABLED_HOOKS containing "orch-session-start".

set -uo pipefail

PROFILE="${ORCH_HOOK_PROFILE:-standard}"
DISABLED="${ORCH_DISABLED_HOOKS:-}"

if [[ ",${DISABLED}," == *",orch-session-start,"* ]]; then
  exit 0
fi

# One loud, early notice if python3 is missing: the subagent Status grader and
# the completion check both no-op without it. Each also warns when it runs,
# but that stderr is easy to miss; this surfaces it once at session start.
# Informational only — never fails the hook. Silent under the minimal profile.
if [[ "${PROFILE}" != "minimal" ]] && ! command -v python3 >/dev/null 2>&1; then
  printf 'LLM Orchestrator: python3 not found — the subagent Status grader and the completion check are disabled. Install python3 to enable them, or set ORCH_HOOK_PROFILE=minimal to silence this notice.\n' >&2
fi

ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
MAX_CHARS="${ORCH_SESSION_MAX_CHARS:-8000}"

# Read the hook event JSON from stdin to detect the session source. SessionStart
# fires with source in {startup, clear, compact, resume, fork}. When source==compact,
# this is the first turn AFTER native compaction — the moment to advise the
# controller that the in-flight narrative is lossy. A PreCompact hook exists,
# but carries no additionalContext in hookSpecificOutput — it can block
# compaction, not add to it — so this is where that advisory lives.
# Read it only from a non-tty stdin: a bare `bash session-start.sh` in a
# terminal would otherwise block in `cat` forever.
INPUT=""
[[ -t 0 ]] || INPUT=$(cat || true)
# Extract the source, matching only the documented enum values. Claude Code's
# SessionStart payload is flat (source is a top-level field), so the first match
# is the real value. (This takes the first enum-valued "source" in the payload;
# it does not anchor to the top level — fine because the payload does not nest
# another enum-valued source.)
SOURCE=$(printf '%s' "${INPUT}" | grep -oE '"source"[[:space:]]*:[[:space:]]*"(startup|clear|compact|resume|fork)"' | sed 's/.*"\([^"]*\)"$/\1/' | head -1)

# Retention pruning, the stale-lock sweep and the worktree-registry prune, once
# per session: only on a real start, not on clear, compact or resume, and never
# in a dry run. (They used to run at every turn end.)
if [[ "${SOURCE}" == "startup" && "${ORCH_HOOK_DRY_RUN:-0}" != "1" && -f "${ROOT}/scripts/lib/orch-prune.sh" ]]; then
  bash "${ROOT}/scripts/lib/orch-prune.sh" >/dev/null 2>&1 || true
fi

# Persist the Claude Code session id so the worktree registry can key ownership
# on it (used by orch-worktree-materialize.sh --list / --release; NOT on the
# writer's anti-clobber critical path, so an absent sid degrades visibility only).
# Best-effort: never fail the hook over this.
SESSION_ID=$(printf '%s' "${INPUT}" | grep -oE '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | sed 's/.*"\([^"]*\)"$/\1/' | head -1)
if [[ -n "${SESSION_ID}" ]] && . "${ROOT}/scripts/lib/orch-project.sh" 2>/dev/null && declare -f orch_project_hash >/dev/null 2>&1; then
  _sid_dir="${ORCH_HOME:-${HOME}/.llm-orchestrator}/sessions/$(orch_project_hash)"
  mkdir -p "${_sid_dir}" 2>/dev/null && printf '%s\n' "${SESSION_ID}" > "${_sid_dir}/sid" 2>/dev/null || true
fi

strip_frontmatter() {
  awk '
    BEGIN { in_fm=0; passed=0 }
    /^---$/ {
      if (passed==0 && in_fm==0) { in_fm=1; next }
      else if (in_fm==1) { in_fm=0; passed=1; next }
    }
    passed==1 || (passed==0 && in_fm==0) { print }
  ' "$1"
}

# Extract one marked block of the meta-skill (<!-- ORCH:<NAME>:START/END -->),
# so SessionStart injects the short core instead of the whole ~2,000-token body.
# The rest of the file (routing table, dispatch detail) is loaded when the agent
# reads the skill. Prints nothing if the markers are absent — for the EAGER
# block the caller then falls back to the full body, so a custom meta-skill
# without markers keeps working.
extract_block() { # <file> <NAME>
  # Buffer the block and emit it only once a matching END marker is seen. A
  # malformed START-without-END therefore prints nothing (fail closed) rather
  # than grabbing the file to EOF.
  awk -v s="<!-- ORCH:$2:START -->" -v e="<!-- ORCH:$2:END -->" '
    $0 == s { grab=1; buf=""; next }
    $0 == e { if (grab) seen=1; grab=0; next }
    grab { buf = buf $0 "\n" }
    END  { if (seen) printf "%s", buf }
  ' "$1"
}

json_escape() {
  local s
  s=$(cat)
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\r'/\\r}
  s=${s//$'\t'/\\t}
  s=${s//$'\b'/\\b}
  s=${s//$'\f'/\\f}
  printf '"%s"' "${s}"
}

truncate_at_line() {
  local input="$1"
  local cap="$2"
  if (( ${#input} <= cap )); then
    printf '%s' "${input}"
    return
  fi
  local head="${input:0:cap}"
  head="${head%$'\n'*}"
  printf '%s\n\n[truncated — raise ORCH_SESSION_MAX_CHARS to see more]' "${head}"
}

# ---------------------------------------------------------------------------
# The cadence verdict.
#
# Stage 1 is orch_protocol_workflow, the same test the per-turn hook uses, so
# the two hooks always agree on whether the cadence is on. A project without a
# cadence.json pays one git call and nothing else: no cadence line and no
# reply-format rule (tests/test-cadence-session-start.sh). A cadence.json that
# does not decode still gets the line, which reports the error, but no
# reply-format rule.
#
# The line is PREPENDED because truncation drops the TAIL. It is a REPORT and
# never enforcement — this hook already exits early on
# ORCH_DISABLED_HOOKS=orch-session-start, so nothing may depend on it.
# ---------------------------------------------------------------------------
CADENCE_PREFIX=""
CADENCE_STATE=""
CADENCE_PROJ="${CLAUDE_PROJECT_DIR:-${PWD}}"
# Resolve the library from this script's own location first, so a wrong CLAUDE_PLUGIN_ROOT still finds it; fall back to ROOT.
# With neither present the install is broken and the cadence reads as off.
PROTOCOL_LIB="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)/../lib/orch-protocol.sh"
[[ -f "${PROTOCOL_LIB}" ]] || PROTOCOL_LIB="${ROOT}/scripts/lib/orch-protocol.sh"
if [[ -f "${PROTOCOL_LIB}" ]] && source "${PROTOCOL_LIB}"; then
  CADENCE_PROJ=$(orch_cadence_root "${INPUT}")
  CADENCE_STATE=$(orch_protocol_workflow "${INPUT}")
fi
CADENCE_PROJ="${CADENCE_PROJ%/}"
# The reply-format rule and the recovery reminder need the cadence on.
CADENCE_ON=""
[[ "${CADENCE_STATE}" == "proportional" ]] && CADENCE_ON=1
if [[ -n "${CADENCE_STATE}" ]]; then
  _orch_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 | awk '{print $NF}'
    else printf 'nosha256'; fi
  }
  HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)"
  # One line: the rulebook and its highest ruling, or the configuration error.
  VERDICT=$(orch_protocol_config_error "${CADENCE_STATE}")
  if [[ -z "${VERDICT}" ]]; then
    _laws="${CADENCE_PROJ}/docs/llm-orchestrator/LAWS.md"
    if [[ -f "${_laws}" ]]; then
      _ruling=$(grep -oE 'Ruling [0-9]+' "${_laws}" 2>/dev/null | grep -oE '[0-9]+' | sort -n | tail -1)
      VERDICT="cadence: LAWS.md (ruling ${_ruling:-—})"
    else
      VERDICT="cadence: LAWS.md absent"
    fi
  fi
  GUARDS="none"
  if ls "${HOOK_DIR}"/guard-*.sh >/dev/null 2>&1; then
    GUARDS=$(cat "${HOOK_DIR}"/guard-*.sh 2>/dev/null | _orch_sha256 | cut -c1-8)
  fi
  CADENCE_PREFIX="${VERDICT} · guards: ${GUARDS}
"
  # A project the owner has not yet unsealed: one file test, no hashing. The
  # marked block's rule about editing rule files does not apply there yet.
  if [[ -f "${CADENCE_PROJ}/docs/llm-orchestrator/LOCK.sha256" ]]; then
    CADENCE_PREFIX="${CADENCE_PREFIX}cadence: the old rule seal is still here (docs/llm-orchestrator/LOCK.sha256); the owner removes it once with: bash ~/.local/state/llm-orchestrator/last-ruling/run-all.sh
Until the owner has removed it, rule changes wait: do not edit LAWS.md, cadence.json or the marked block, whatever the block says.
"
  fi
  CADENCE_PREFIX="${CADENCE_PREFIX}
"
fi

# ---------------------------------------------------------------------------
# The landing board: unmerged branches against the base, so the session opens
# knowing what is waiting to land (skills/finishing-a-branch/references/
# landing-rules.md, rule 1). A REPORT, never enforcement: read-only git,
# no network, best effort, and nothing may depend on it.
# It rides in front of the body with the cadence verdict so truncation cannot
# drop it. Disable with ORCH_DISABLED_HOOKS containing "orch-landing-board".
# ---------------------------------------------------------------------------
BOARD=""
if [[ ",${DISABLED}," != *",orch-landing-board,"* ]]; then
  # The same script /llm-orchestrator:dispatch prints, so the two never
  # disagree. Resolve it from this hook's own location first (a --copy
  # install has no plugin root variable), then from ROOT.
  BOARD_SH="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)/../orch-landing-board.sh"
  [[ -f "${BOARD_SH}" ]] || BOARD_SH="${ROOT}/scripts/orch-landing-board.sh"
  if [[ -f "${BOARD_SH}" ]]; then
    BOARD=$(bash "${BOARD_SH}" --root "${CADENCE_PROJ}" 2>/dev/null)
    [[ -n "${BOARD}" ]] && BOARD="${BOARD}

"
  fi
fi
CADENCE_PREFIX="${CADENCE_PREFIX}${BOARD}"

# ---------------------------------------------------------------------------
# A new session picks up where the last one stopped, with no prompt from the
# owner. On a real start only (never compact, clear, resume or fork): point at
# the project's handoff note when it is under 7 days old, and count the open
# lanes. File tests and local git only. Nothing is added when there is no note
# and no open lane. A lane has its own brief, so it is told nothing; nor is a
# session the plugin launched for one job (ORCH_ONE_JOB=1: a reviewer, prover,
# refuter or the lanes relay), which must never act on the note. It follows
# this hook's own switch and no other: a session is told to promise the owner
# the pickup, so the nudge switch and the minimal profile must not withhold it.
# The note is written by scripts/lib/orch-handoff-note.sh, and the pointer ends
# with that script's command to clear the note that was read.
# ---------------------------------------------------------------------------
PICKUP=""
if [[ "${SOURCE}" == "startup" && -z "${ORCH_LANE:-}" && "${ORCH_ONE_JOB:-}" != "1" ]] \
   && declare -f orch_project_session_dir >/dev/null 2>&1; then
  _pick_dir=$(orch_project_session_dir "${CLAUDE_PROJECT_DIR:-${PWD}}" 2>/dev/null)
  _pick_note="${_pick_dir}/handoff.md"
  if [[ -n "${_pick_dir}" && -s "${_pick_note}" && -n "$(find "${_pick_note}" -mmin -10080 2>/dev/null)" ]]; then
    _pick_first=""; _pick_when="time not recorded"; _pick_clear=""
    IFS= read -r _pick_first < "${_pick_note}" || true
    # Only a well-formed time is copied out of the note, never its free text.
    [[ "${_pick_first}" =~ written=([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z) ]] && _pick_when="${BASH_REMATCH[1]}"
    _pick_sh="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../lib" 2>/dev/null && pwd)/orch-handoff-note.sh"
    # The time makes the clear exact: a note written since is kept.
    [[ "${_pick_when}" == *Z && -f "${_pick_sh}" ]] && _pick_clear=" When that work is done, run: bash \"${_pick_sh}\" clear ${_pick_when}"
    # The note's text is shown here, not left to be read: it lives outside the
    # project, and a session is refused (or stops to ask) when it reads there.
    # Seen live on 2026-12-01. Capped; the header line is left out.
    _pick_body="$(tail -n +2 "${_pick_note}" 2>/dev/null | head -c 3000)"
    [[ "$(wc -c < "${_pick_note}" 2>/dev/null || echo 0)" -gt 3200 ]] && _pick_body="${_pick_body}
[cut here; the rest is in ${_pick_note}]"
    PICKUP="An earlier session left a note (written ${_pick_when}), shown below. Carry on the open work it lists, unless the owner says otherwise. Your first reply tells the owner in one or two lines what you are picking up.${_pick_clear}
--- note from the earlier session ---
${_pick_body}
--- end of note ---
"
  fi
  if [[ -n "${_pick_dir}" && -d "${_pick_dir}/lanes" ]]; then
    set -- "${_pick_dir}/lanes"/*.task
    [[ -e "$1" ]] && PICKUP="${PICKUP}lanes: $# open; run orch-lane.sh status
"
    set --
  fi
  [[ -n "${PICKUP}" ]] && CADENCE_PREFIX="${CADENCE_PREFIX}${PICKUP}
"
fi

# Shared project capabilities are opt-in independently of Cadence. Find only
# the current Git root's canonical config, including worktrees (.git is a file).
# Unconfigured projects pay no extra subprocess and keep their existing output.
POLICY_PROJECT=""
_policy_scan="${CADENCE_PROJ}"
while [[ -n "${_policy_scan}" ]]; do
  if [[ -e "${_policy_scan}/.git" || -L "${_policy_scan}/.git" ]]; then
    if [[ -e "${_policy_scan}/.llm-orchestrator.json" || -L "${_policy_scan}/.llm-orchestrator.json" ]]; then
      POLICY_PROJECT="${_policy_scan}"
    fi
    break
  fi
  [[ "${_policy_scan}" == "/" ]] && break
  _policy_scan="${_policy_scan%/*}"
  [[ -n "${_policy_scan}" ]] || _policy_scan="/"
done

load_project_policy() {
  local helper result
  helper="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)/../lib/orch-session-context.py"
  [[ -f "${helper}" ]] || helper="${ROOT}/scripts/lib/orch-session-context.py"
  if command -v python3 >/dev/null 2>&1 && [[ -f "${helper}" ]]; then
    if result=$(printf '%s' "$1" | python3 "${helper}" --project "${POLICY_PROJECT}" \
        --source "${SOURCE:-unknown}" --max-chars "${MAX_CHARS}"); then
      if [[ -n "${result}" ]]; then printf '%s' "${result}"; return; fi
    fi
  fi
  printf '%s' 'Shared project policy ERROR: startup loading is unavailable. Install python3 or repair the plugin; run orch-control.py session --project <Git-root> and read its policy before work. Policy loading is pending.'
}

META_BODY=""
META_FILE="${ROOT}/skills/using-orchestrator/SKILL.md"
if [[ -f "${META_FILE}" ]]; then
  # Prefer the lean eager core; fall back to the full body if unmarked.
  META_BODY=$(extract_block "${META_FILE}" EAGER)
  if [[ -z "${META_BODY}" ]]; then
    META_BODY=$(strip_frontmatter "${META_FILE}")
  elif [[ -n "${CADENCE_ON}" ]]; then
    # The six reply headers are a cadence-project rule. Everywhere else the
    # session gets no reply-format rule from this plugin.
    FORMAT_BODY=$(extract_block "${META_FILE}" FORMAT)
    [[ -n "${FORMAT_BODY}" ]] && META_BODY="${META_BODY}

${FORMAT_BODY}"
  fi
fi

# Prepend a short preamble naming the Skill tool as the invocation surface for
# the rest of the catalog, so the agent knows where the process lives.
#
# It used to end "skipping a skill that applies is the failure mode, not
# invoking one and discarding it" — an instruction to distrust one's own
# relevance judgement, injected into every session. That is the inverse of the
# Claude 5 guidance ("Then: give Claude rules / Now: let Claude use
# judgement"), and it was the last surviving copy after the same phrasing was
# removed from the meta-skill and CLAUDE.md. The skill descriptions are already
# in context and are the real trigger surface; a mandate on top of them buys
# nothing and costs the model its own judgement about relevance.
PREAMBLE="You are running LLM Orchestrator. Below is the core of your 'using-orchestrator' meta-skill. The rest of the catalog loads through the 'Skill' tool — each skill's description says when it applies.

---
"
POSTAMBLE="
---"

# The post-compaction recovery note is the reactive half of the handoff feature.
# Honour the "minimal/disabled = silent" invariant.
PRESSURE_DISABLED=0
if [[ ",${DISABLED}," == *",orch-handoff-nudge,"* ]] || [[ "${PROFILE}" == "minimal" ]]; then
  PRESSURE_DISABLED=1
fi

# Compact path — emit the lean recovery note plus, in a cadence-enabled project,
# the canonical protocol reminder (NOT the ~8K meta body, which would risk the
# 10,000-char additionalContext cap). The reminder is included here so the
# format survives compaction without depending on the per-turn hook.
# The newest-handoff path is derived live (a pointer, never the artifact body).
if [[ "${SOURCE}" == "compact" ]] && [[ "${PRESSURE_DISABLED}" == "0" ]]; then
  PROTOCOL_MARKER="orch-proportional-reminder"
  HANDOFF_DIR="${CADENCE_PROJ}/docs/llm-orchestrator/handoffs"
  NEWEST="none"
  if [[ -z "${CADENCE_ON}" && -d "${HANDOFF_DIR}" ]]; then
    # Newest by modification time (robust to regeneration in place). The note
    # also tells the next turn the plan file is authoritative over the artifact,
    # so a wrong pick self-corrects, but mtime is the right primary signal.
    _newest=$(ls -1t "${HANDOFF_DIR}"/*.md 2>/dev/null | head -1)
    [[ -n "${_newest}" ]] && NEWEST="${_newest}"
  fi
  HANDOFF_HINT=""
  [[ "${NEWEST}" != "none" ]] && HANDOFF_HINT=" (newest: ${NEWEST})"

  # Canonical protocol reminder (single source: concise-agent-protocol.md).
  # It carries the reply-format rule, so only a cadence-enabled project gets it.
  CANON_FILE="${ROOT}/concise-agent-protocol.md"
  PROTOCOL_CORE=""
  [[ -n "${CADENCE_ON}" && -f "${CANON_FILE}" ]] && PROTOCOL_CORE=$(awk -v s="<!-- $PROTOCOL_MARKER-start -->" -v e="<!-- $PROTOCOL_MARKER-end -->" '$0==s{f=1;next} $0==e{f=0} f' "${CANON_FILE}" 2>/dev/null)

  if [[ -n "${CADENCE_ON}" ]]; then
    NOTE="

---
**Post-compaction recovery.** This session resumed immediately after native context compaction. Reconcile the summary against current source and unfinished task requirements.

- Recover the active task's exact resource-helper ID/state and external handoff path from the conversation. Check helper status and acquire a consumer lease before reading. Never choose another task's note by filename or age; if the pointer is unavailable, reconstruct pending work from the conversation and source without inventing evidence.
- Reuse matching trusted execution evidence while covered inputs remain unchanged. A turn boundary alone does not require rerunning checks; affected stale, failed, missing or required checks remain pending.
- Retain unfinished handoff resources. Finish cleanup only after consumers stop, the note is consumed and deliverables are preserved. Stop/compaction is not task completion.

${PROTOCOL_CORE}"
  else
    NOTE="

---
**Post-compaction recovery.** This session resumed immediately after native context compaction. The narrative above the boundary is a lossy summary — treat in-flight details (file:line refs, test counts, what was just edited) as unverified.

Before continuing or claiming any work done:
- If a plan file exists, reconcile against its checkboxes — they are authoritative over any handoff artifact. Re-run the verification baseline if it looks stale.
- If a handoff file exists${HANDOFF_HINT}, check that its frontmatter slug matches the active plan; if not, discard it and rebuild from the plan file and git history.
- If every task in the plan is checked, stop and report — do not invent work.

${PROTOCOL_CORE}"
  fi

  [[ -z "${PROTOCOL_CORE}" ]] && NOTE="${NOTE%$'\n\n'}"
  # Without the cadence there is no reminder to re-establish the format, but the
  # rule for when a skill applies was lost with the summary, so it goes back in.
  if [[ -z "${CADENCE_ON}" && -n "${META_BODY}" ]]; then
    NOTE="${NOTE}

${PREAMBLE}${META_BODY}${POSTAMBLE}"
  fi
  NOTE="${CADENCE_PREFIX}${NOTE}"
  NOTE=$(truncate_at_line "${NOTE}" "${MAX_CHARS}")

  if [[ "${ORCH_HOOK_DRY_RUN:-0}" == "1" ]]; then
    printf 'orch-dry-run[session-start]: would inject post-compaction recovery note (%s chars)\n' "${#NOTE}" >&2
    exit 0
  fi
  [[ -z "${POLICY_PROJECT}" ]] || NOTE=$(load_project_policy "${NOTE}")
  ESCAPED=$(printf '%s' "${NOTE}" | json_escape)
  printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":%s}}\n' "${ESCAPED}"
  exit 0
fi

# ---------------------------------------------------------------------------
# Normal path — startup / clear / resume (and compact under minimal/disabled,
# which falls through here and emits the meta-skill with no recovery note).
# Load the using-orchestrator meta-skill as session context.
# ---------------------------------------------------------------------------
if [[ -z "${META_BODY}" ]]; then
  # A missing or unmarked meta-skill used to end the hook here, silently. In
  # cadence mode that is exactly the session that most needs the verdict — the
  # plugin is half-installed — so the report goes out on its own.
  if [[ -n "${CADENCE_PREFIX}" || -n "${POLICY_PROJECT}" ]]; then
    if [[ "${ORCH_HOOK_DRY_RUN:-0}" == "1" ]]; then
      printf 'orch-dry-run[session-start]: would inject the cadence verdict (%s chars)\n' "${#CADENCE_PREFIX}" >&2
      exit 0
    fi
    [[ -z "${POLICY_PROJECT}" ]] || CADENCE_PREFIX=$(load_project_policy "${CADENCE_PREFIX}")
    ESCAPED=$(printf '%s' "${CADENCE_PREFIX}" | json_escape)
    printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":%s}}\n' "${ESCAPED}"; exit 0
  fi
  exit 0
fi


BODY="${CADENCE_PREFIX}${PREAMBLE}${META_BODY}${POSTAMBLE}"

BODY=$(truncate_at_line "${BODY}" "${MAX_CHARS}")

if [[ "${ORCH_HOOK_DRY_RUN:-0}" == "1" ]]; then
  printf 'orch-dry-run[session-start]: would inject using-orchestrator meta-skill bootstrap (%s chars)\n' "${#BODY}" >&2
  exit 0
fi

# Keep the printf and `exit 0` on one line. With exit on a separate line, bash
# does a standalone trailing read after the printf that stalls ~570ms per
# session start once stdin has been consumed (a script-buffer artifact; the
# same-line form makes bash read the command and exit together). Regression-
# guarded by tests/test-hook-latency.sh.
[[ -z "${POLICY_PROJECT}" ]] || BODY=$(load_project_policy "${BODY}")
ESCAPED=$(printf '%s' "${BODY}" | json_escape)

printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":%s}}\n' "${ESCAPED}"; exit 0
