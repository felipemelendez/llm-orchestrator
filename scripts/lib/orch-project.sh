#!/usr/bin/env bash
# LLM Orchestrator shared project identity + filesystem helpers.
#
# Sourced by hooks and scripts that need to resolve the project hash (for the
# memory file, cache directories, the worktree registry).
#
# Single source of truth so every consumer computes the same hash for the same
# project. session-start.sh
# currently has an inline copy of project_hash / sha1_of — that copy is left
# in place deliberately (refactoring it out of session-start is out of scope
# for this round) but the canonical implementations live here.
#
# Bash 3.2 compatible.

# Portable SHA-1 helper: shasum on macOS, sha1sum on Linux, cksum as last resort.
orch_sha1_of() {
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum | cut -c1-12
  elif command -v sha1sum >/dev/null 2>&1; then
    printf '%s' "$1" | sha1sum | cut -c1-12
  else
    printf '%s' "$1" | cksum | tr -d ' ' | cut -c1-12
  fi
}

# Resolve the project hash. git remote URL wins (survives clones); falls back
# to repo root, then to PWD. Mirrors session-start.sh's project_hash().
orch_project_hash() {
  if git rev-parse --show-toplevel >/dev/null 2>&1; then
    local remote
    remote=$(git config --get remote.origin.url 2>/dev/null || true)
    if [[ -n "${remote}" ]]; then
      orch_sha1_of "${remote}"
      return
    fi
    orch_sha1_of "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
    return
  fi
  orch_sha1_of "${PWD}"
}

# The project's state folder outside Git: the folder scripts/orch-lane.sh keeps
# its ledger in (sessions/<project-hash>/ under ORCH_HOME), by the same rule.
# The hash is taken at the main checkout's root, so a subdirectory and a linked
# worktree give the same folder. Local git only; no network.
orch_project_session_dir() { # [start-dir]
  (
    cd "${1:-.}" 2>/dev/null || exit 1
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
      && cd "$(dirname "${common}")" 2>/dev/null
    printf '%s/sessions/%s' "${ORCH_HOME:-${HOME}/.llm-orchestrator}" "$(orch_project_hash)"
  )
}

# Where is this project's cadence?
#
# Every hook that asks whether the cadence is on uses this one rule, so session
# start, the per-turn hook, the guards and the stop hooks always agree:
#
#   1. Start at CLAUDE_PROJECT_DIR if set, else the hook event's cwd, else PWD.
#   2. Walk up, one directory at a time, and stop at the first directory that
#      holds docs/llm-orchestrator/cadence.json. Never walk past the git top
#      level (a directory holding .git, a file in a worktree or submodule) or /.
#   3. If no directory on the way holds one, the answer is the start directory.
#      Outside any git repository only the start directory itself counts.
#
# So a cadence project nested inside a larger repository (cadence.json in
# /repo/app) is found from /repo/app and from /repo/app/src alike, and a session
# launched from a subdirectory of a cadence repository finds the repository's
# cadence.json.
#
# Pure bash: no fork, no python3, so the guards can call it on every command.

# orch_cadence_find [hook-input-json] — sets ORCH_CADENCE_ROOT.
orch_cadence_find() {
  local start="${CLAUDE_PROJECT_DIR:-}" d re='"cwd"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)"'
  if [[ -z "${start}" && "${1:-}" =~ $re ]]; then
    start="${BASH_REMATCH[1]}"
    start="${start//\\\//\/}"
    start="${start//\\\"/\"}"
    start="${start//\\\\/\\}"
  fi
  [[ -n "${start}" ]] || start="${PWD}"
  [[ "${start}" == /* ]] || start="${PWD%/}/${start}"
  while [[ "${start}" == */ && "${start}" != "/" ]]; do start="${start%/}"; done
  local found="" in_git=""
  d="${start}"
  while :; do
    if [[ -z "${found}" && -f "${d%/}/docs/llm-orchestrator/cadence.json" ]]; then
      found="${d}"
      [[ "${d}" == "${start}" ]] && break
    fi
    if [[ -e "${d%/}/.git" ]]; then in_git=1; break; fi
    [[ "${d}" == "/" ]] && break
    d="${d%/*}"
    [[ -n "${d}" ]] || d="/"
  done
  # Outside any git repository only the start directory counts, so a stray
  # cadence.json in $HOME cannot turn the cadence on for every folder below it.
  if [[ -n "${found}" && ( "${found}" == "${start}" || -n "${in_git}" ) ]]; then
    ORCH_CADENCE_ROOT="${found}"
  else
    ORCH_CADENCE_ROOT="${start}"
  fi
}

# orch_cadence_root [hook-input-json] — prints the same answer.
orch_cadence_root() {
  orch_cadence_find "${1:-}"
  printf '%s' "${ORCH_CADENCE_ROOT}"
}
