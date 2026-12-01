#!/usr/bin/env bash
# LLM Orchestrator — the project's handoff note for the next session.
#
# One file per project, outside Git, overwritten each time:
#   ${ORCH_HOME:-~/.llm-orchestrator}/sessions/<project-hash>/handoff.md
# (the folder scripts/orch-lane.sh keeps its ledger in). session-start.sh shows
# a brand-new session where it is, so the owner carries no prompt by hand.
#
#   orch-handoff-note.sh path    print the note's full path
#   orch-handoff-note.sh write   write the note from standard input, under a
#                                first line naming this session and the time
#                                (refused in a lane: a lane hands in on its
#                                pull request and never replaces this note)
#   orch-handoff-note.sh clear <written-time>
#                                remove the note whose first line carries that
#                                time (its work is finished); a note written
#                                since is another session's and is kept
#
# Run from anywhere in the project. Bash 3.2 compatible.

set -uo pipefail

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=scripts/lib/orch-project.sh
. "${_DIR}/orch-project.sh"

DIR="$(orch_project_session_dir)" || { printf 'orch-handoff-note: cannot work out the project folder\n' >&2; exit 1; }
NOTE="${DIR}/handoff.md"

case "${1:-}" in
  path) printf '%s\n' "${NOTE}" ;;
  write)
    [[ -z "${ORCH_LANE:-}" ]] || { printf 'orch-handoff-note: a lane (%s) never writes the project note; hand in on your pull request\n' "${ORCH_LANE}" >&2; exit 3; }
    [[ -t 0 ]] && { printf 'orch-handoff-note: write reads the note from standard input\n' >&2; exit 2; }
    BODY="$(cat)"
    [[ -n "${BODY//[[:space:]]/}" ]] || { printf 'orch-handoff-note: the note is empty; nothing was written\n' >&2; exit 2; }
    SID="${CLAUDE_CODE_SESSION_ID:-}"
    [[ -n "${SID}" ]] || SID="$(head -n 1 "${DIR}/sid" 2>/dev/null || true)"
    SID="$(printf '%s' "${SID:-unknown}" | tr -c 'A-Za-z0-9._-' '_')"
    mkdir -p "${DIR}" || { printf 'orch-handoff-note: cannot create %s\n' "${DIR}" >&2; exit 1; }
    # Temp file then rename, so a session starting now never reads half a note.
    TMP="${NOTE}.$$"
    if printf 'handoff: session=%s written=%s\n\n%s\n' "${SID}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${BODY}" > "${TMP}" \
       && mv -f "${TMP}" "${NOTE}"; then
      printf '%s\n' "${NOTE}"
    else
      rm -f "${TMP}"; printf 'orch-handoff-note: cannot write %s\n' "${NOTE}" >&2; exit 1
    fi ;;
  clear)
    [[ "${2:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
      || { printf 'usage: orch-handoff-note.sh clear <written-time>, the time on the first line of the note you read\n' >&2; exit 2; }
    [[ -e "${NOTE}" ]] || exit 0
    FIRST=""; IFS= read -r FIRST < "${NOTE}" || true
    if [[ "${FIRST}" == *" written=$2" ]]; then rm -f "${NOTE}"
    else printf 'orch-handoff-note: a newer note is there (not the one written %s); kept\n' "$2"; fi ;;
  *) printf 'usage: orch-handoff-note.sh path|write|clear <written-time>\n' >&2; exit 2 ;;
esac
