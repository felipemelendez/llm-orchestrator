#!/usr/bin/env bash
# LLM Orchestrator session-start housekeeping. Run once per session by
# scripts/hooks/session-start.sh, on source "startup" only and not in a dry
# run (all of it used to run at every turn end, in the removed orch-stop.sh).
# Deletes by age, under ${ORCH_HOME:-~/.llm-orchestrator}:
#   memory/.trash/*.md, toolchain/, architecture/   ORCH_SESSION_RETENTION_DAYS (default 90)
#   research/cache/*.md   ORCH_RESEARCH_RETENTION_DAYS (default 30), or the
#                         file's own `cache_ttl_days:` frontmatter
#   handoff/nudged.*      1 day
#   state/retry-cap*      7 days (leftovers of the removed retry-cap hook)
# Then sweeps stranded *.lockdir directories whose holder is dead, and drops
# worktree-registry claims whose worktree directory is gone.
# Off with ORCH_DISABLED_HOOKS containing "orch-stop", the name it always had.
# Never fails its caller; a missing directory is not an error.

set -uo pipefail

if [[ ",${ORCH_DISABLED_HOOKS:-}," == *",orch-stop,"* ]]; then
  exit 0
fi

RETENTION_DAYS="${ORCH_SESSION_RETENTION_DAYS:-90}"
RESEARCH_RETENTION_DAYS="${ORCH_RESEARCH_RETENTION_DAYS:-30}"
HOME_DIR="${ORCH_HOME:-${HOME}/.llm-orchestrator}"
RESEARCH_CACHE_DIR="${HOME_DIR}/research/cache"

[[ -d "${HOME_DIR}/memory/.trash" ]] && find "${HOME_DIR}/memory/.trash" -name '*.md' -type f -mtime "+${RETENTION_DAYS}" -delete 2>/dev/null || true
[[ -d "${HOME_DIR}/toolchain" ]] && find "${HOME_DIR}/toolchain" -type f -mtime "+${RETENTION_DAYS}" -delete 2>/dev/null || true
[[ -d "${HOME_DIR}/architecture" ]] && find "${HOME_DIR}/architecture" -type f -mtime "+${RETENTION_DAYS}" -delete 2>/dev/null || true
[[ -d "${HOME_DIR}/handoff" ]] && find "${HOME_DIR}/handoff" -name 'nudged.*' -type f -mtime +1 -delete 2>/dev/null || true
[[ -d "${HOME_DIR}/state" ]] && find "${HOME_DIR}/state" -name 'retry-cap*' -type f -mtime +7 -delete 2>/dev/null || true

# Research cache uses its own (shorter) retention since docs change faster than
# sessions. A cache file with `cache_ttl_days: <N>` in frontmatter is pruned at
# <N> days instead of the default.
if [[ -d "${RESEARCH_CACHE_DIR}" ]]; then
  while IFS= read -r cache_file; do
    [[ -z "${cache_file}" ]] && continue
    per_file_ttl=$(awk '
      BEGIN { in_fm=0 }
      /^---$/ { if (in_fm==0) { in_fm=1; next } else { exit } }
      in_fm==1 && /^cache_ttl_days:[[:space:]]*[0-9]+/ {
        gsub(/[^0-9]/, ""); print; exit
      }
    ' "${cache_file}" 2>/dev/null)
    ttl="${per_file_ttl:-${RESEARCH_RETENTION_DAYS}}"
    if [[ -n "$(find "${cache_file}" -mtime "+${ttl}" -print 2>/dev/null)" ]]; then
      rm -f "${cache_file}" 2>/dev/null || true
    fi
  done < <(find "${RESEARCH_CACHE_DIR}" -name '*.md' -type f 2>/dev/null)
fi

# Stranded .lockdir directories. With_lock's own dead-pid/TTL steal is the
# primary recovery; this is the janitor for lock
# paths nothing contends on anymore, and it exists to break the PID-reuse
# deadlock (a rebooted host where the recorded pid now names an unrelated live
# process that with_lock will wait on forever).
#
# Age alone is NOT proof of death — the exact rule with_lock's TTL branch was
# fixed to enforce. A bare `find ... -exec rm -rf` robbed a live holder mid-
# write on the strength of a slow turn. So: read the lockdir's recorded pid
# and SKIP when that process is alive (ps as the arbiter when kill -0 fails —
# EPERM against another uid's live process is not death). A missing or
# non-numeric pid proves nothing is holding it: sweep.
_orch_sweep_lockdirs() { # <dir>
  local d pid
  while IFS= read -r d; do
    [[ -n "${d}" && -d "${d}" ]] || continue
    pid="$(cat "${d}/pid" 2>/dev/null || true)"
    if [[ -n "${pid}" && "${pid}" != *[!0-9]* ]]; then
      if kill -0 "${pid}" 2>/dev/null || ps -p "${pid}" >/dev/null 2>&1; then
        continue   # live holder — a slow turn is not a stranded lock
      fi
    fi
    rm -rf "${d}" 2>/dev/null || true
  done < <(find "$1" -name '*.lockdir' -type d -mmin +60 2>/dev/null)
}
[[ -d "${HOME_DIR}/toolchain" ]] && _orch_sweep_lockdirs "${HOME_DIR}/toolchain" || true
[[ -d "${HOME_DIR}/memory" ]] && _orch_sweep_lockdirs "${HOME_DIR}/memory" || true

# Worktree registry: drop ownership claims whose worktree directory is gone.
# An active worktree still exists on disk, so a claim for in-flight work is
# never pruned.
_ORCH_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
[[ -f "${_ORCH_ROOT}/scripts/orch-worktree-materialize.sh" ]] && \
  bash "${_ORCH_ROOT}/scripts/orch-worktree-materialize.sh" --prune >/dev/null 2>&1 || true

exit 0
