#!/usr/bin/env bash
# LLM Orchestrator Stop hook.
# Fires when Claude finishes responding to a turn (NOT at session end).
#
# Two jobs that must stay per-turn. Age-based pruning of trash, caches and
# markers runs once per session instead: scripts/lib/orch-prune.sh, called by
# session-start.sh.
#   1. Sweep stranded *.lockdir directories whose holder is dead.
#   2. Drop worktree-registry claims whose worktree directory is gone.

set -uo pipefail

if [[ ",${ORCH_DISABLED_HOOKS:-}," == *",orch-stop,"* ]]; then
  exit 0
fi

HOME_DIR="${ORCH_HOME:-${HOME}/.llm-orchestrator}"
TOOLCHAIN_CACHE_DIR="${HOME_DIR}/toolchain"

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
[[ -d "${TOOLCHAIN_CACHE_DIR}" ]] && _orch_sweep_lockdirs "${TOOLCHAIN_CACHE_DIR}" || true
[[ -d "${HOME_DIR}/memory" ]] && _orch_sweep_lockdirs "${HOME_DIR}/memory" || true

# Worktree registry: drop ownership claims whose worktree directory is gone.
# Safe to run every turn — an active worktree still exists on disk, so a claim
# for in-flight work is never pruned.
_ORCH_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
[[ -f "${_ORCH_ROOT}/scripts/orch-worktree-materialize.sh" ]] && \
  bash "${_ORCH_ROOT}/scripts/orch-worktree-materialize.sh" --prune >/dev/null 2>&1 || true

exit 0
