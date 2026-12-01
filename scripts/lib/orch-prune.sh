#!/usr/bin/env bash
# LLM Orchestrator retention pruning. Run once per session by
# scripts/hooks/session-start.sh, on source "startup" only and not in a dry
# run (it used to run at every turn end, in orch-stop.sh). Deletes by age only, under ${ORCH_HOME:-~/.llm-orchestrator}:
#   memory/.trash/*.md, toolchain/, architecture/   ORCH_SESSION_RETENTION_DAYS (default 90)
#   research/cache/*.md   ORCH_RESEARCH_RETENTION_DAYS (default 30), or the
#                         file's own `cache_ttl_days:` frontmatter
#   handoff/nudged.*      1 day
#   state/retry-cap*      7 days (leftovers of the removed retry-cap hook)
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

exit 0
