#!/usr/bin/env bash
# Tests for the cadence half of the SessionStart hook.
#
# TWO OBLIGATIONS, PULLING OPPOSITE WAYS.
#
#   1. In cadence mode the session must OPEN with the cadence line: which
#      ruling the laws are on (or the configuration error), and an 8-character
#      hash of the guard scripts so a swapped guard is visible. It has to appear
#      on the startup path AND on the post-compaction path AND when the compact
#      path falls through under the minimal profile — and it has to survive the
#      8000-char budget, which truncates the TAIL, so it is PREPENDED.
#      It also has to appear when the meta-skill body is empty, which is where
#      the hook used to exit 0 without printing anything at all.
#
#   2. For everyone else the session opens with no verdict and no reply-format
#      rule: only the short core that says when a skill applies.
#
# The verdict is a REPORT, never enforcement: this hook already exits early on
# ORCH_DISABLED_HOOKS=orch-session-start, so nothing may depend on it.
#
# Bash 3.2 compatible.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="${ROOT}/scripts/hooks/session-start.sh"

if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi
PASS=0; FAIL=0; FAILED=()
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED+=("$1"); }

skip_suite() { # <suite-name> <reason>
  if [[ "${ORCH_REQUIRE_DEPS:-0}" == "1" ]]; then
    printf '%sFAIL: %s — %s (ORCH_REQUIRE_DEPS=1)%s\n' "$RED" "$1" "$2" "$RESET"
    exit 1
  fi
  printf '%sSKIP: %s (%s)%s\n' "$DIM" "$1" "$2" "$RESET"
  exit 0
}

command -v python3 >/dev/null 2>&1 || skip_suite test-cadence-session-start 'python3 unavailable'


TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
export ORCH_HOME="$TMP/orchhome"
mkdir -p "$ORCH_HOME"
FAKE_HOME="$TMP/home"; mkdir -p "$FAKE_HOME/.claude"; printf '{}\n' > "$FAKE_HOME/.claude/settings.json"

STARTUP="$TMP/startup.json"; printf '{"source":"startup","session_id":"s1"}' > "$STARTUP"
COMPACT="$TMP/compact.json"; printf '{"source":"compact","session_id":"s1"}' > "$COMPACT"
RESUME="$TMP/resume.json";  printf '{"source":"resume","session_id":"s1"}'  > "$RESUME"

mkproj() { # mkproj <dir> [enabled]
  local d="$1"
  mkdir -p "$d/docs/llm-orchestrator" "$d/.claude"
  if [[ -n "${2:-}" ]]; then
    printf '{ "schema": 1, "enabled": %s, "workflow": "proportional" }\n' "$2" > "$d/docs/llm-orchestrator/cadence.json"
    printf '# Laws\n\nRuling 3 — the cadence is the process.\n' > "$d/docs/llm-orchestrator/LAWS.md"
  fi
  printf '{}\n' > "$d/.claude/settings.json"
  printf '# P\n\n<!-- ORCH:LAWS:START -->\nlaws\n<!-- ORCH:LAWS:END -->\n' > "$d/CLAUDE.md"
  cp "$d/CLAUDE.md" "$d/AGENTS.md"
}
PROJ="$TMP/proj";   mkproj "$PROJ" true
PLAIN="$TMP/plain"; mkproj "$PLAIN"

run_hook() { # run_hook <hook> <project> <event-file> [env=val ...] ; stdout to $OUT, stderr to $ERRF
  local h="$1" proj="$2" ev="$3"; shift 3
  ( cd "$proj" && env CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$proj" \
      HOME="$FAKE_HOME" ORCH_HOME="$ORCH_HOME" "$@" bash "$h" < "$ev" ) > "$OUT" 2>"$ERRF"
  printf '%s' "$?"
}
OUT="$TMP/out.txt"; ERRF="$TMP/err.txt"

ctx() { # the additionalContext string out of $OUT, or empty
  python3 - "$OUT" <<'PY' 2>/dev/null
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
sys.stdout.write(((d.get("hookSpecificOutput") or {}).get("additionalContext")) or "")
PY
}

GUARD_HASH=$(cat "${ROOT}/scripts/hooks/"guard-*.sh 2>/dev/null | { \
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}';
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | awk '{print $1}';
  else openssl dgst -sha256 | awk '{print $NF}'; fi; } | cut -c1-8)

# =============================================================================
printf '%s== a project that never opted in gets no reply-format rule ==%s\n' "$DIM" "$RESET"
# =============================================================================
for pair in "startup:$STARTUP" "compact:$COMPACT" "resume:$RESUME"; do
  label="${pair%%:*}"; ev="${pair#*:}"
  rc=$(run_hook "$HOOK" "$PLAIN" "$ev")
  C=$(ctx)
  if [[ "$rc" == "0" && -n "$C" ]] && ! printf '%s' "$C" | grep -qE 'Changed:|Verification: PASS|shape header|cadence:'; then
    ok "source=${label}: no verdict and no reply-format rule"
  else
    fail "source=${label}: no verdict and no reply-format rule" "exit $rc, context: $(printf '%s' "$C" | head -c 200)"
  fi
done
run_hook "$HOOK" "$PLAIN" "$STARTUP" >/dev/null
C=$(ctx)
case "$C" in
  *"need no skill"*) ok "startup still carries the rule for when a skill applies" ;;
  *) fail "startup still carries the rule for when a skill applies" "context: $(printf '%s' "$C" | head -c 200)" ;;
esac
for prof in minimal strict; do
  run_hook "$HOOK" "$PLAIN" "$COMPACT" ORCH_HOOK_PROFILE="$prof" >/dev/null
  C=$(ctx)
  printf '%s' "$C" | grep -qE 'Changed:|shape header' \
    && fail "compact under ${prof}: no reply-format rule" "context: $(printf '%s' "$C" | head -c 200)" \
    || ok "compact under ${prof}: no reply-format rule"
done
run_hook "$HOOK" "$PLAIN" "$STARTUP" ORCH_HOOK_DRY_RUN=1 >/dev/null
[[ ! -s "$OUT" ]] && grep -q 'would inject using-orchestrator meta-skill bootstrap' "$ERRF" \
  && ok "dry-run: says what it would inject and prints nothing on stdout" \
  || fail "dry-run: says what it would inject and prints nothing on stdout" "$(head -1 "$ERRF")"

# =============================================================================
printf '%s== the verdict, in cadence mode ==%s\n' "$DIM" "$RESET"
# =============================================================================
rc=$(run_hook "$HOOK" "$PROJ" "$STARTUP")
C=$(ctx)
[[ "$rc" == "0" ]] && ok "startup exits 0" || fail "startup exits 0" "exit $rc"
case "$C" in
  "cadence: LAWS.md (ruling 3) · guards: "*) ok "startup opens with the verdict and the guard hash" ;;
  *) fail "startup opens with the verdict and the guard hash" "context starts: $(printf '%s' "$C" | head -1)" ;;
esac
case "$C" in
  *"guards: ${GUARD_HASH}"*) ok "the guard hash is the sha256 of the concatenated guards" ;;
  *) fail "the guard hash is the sha256 of the concatenated guards" "wanted ${GUARD_HASH}" ;;
esac
case "$C" in
  *"You are running LLM Orchestrator"*) ok "the meta-skill preamble still follows it" ;;
  *) fail "the meta-skill preamble still follows it" "preamble missing" ;;
esac
case "$C" in
  *"## Reply format in a cadence-enabled project"*'`Changed:`'*) ok "an enabled project gets the reply-format block" ;;
  *) fail "an enabled project gets the reply-format block" "format block missing" ;;
esac

run_hook "$HOOK" "$PROJ" "$COMPACT" >/dev/null
C=$(ctx)
case "$C" in
  "cadence: LAWS.md (ruling 3)"*) ok "the compact path opens with the verdict too" ;;
  *) fail "the compact path opens with the verdict too" "context starts: $(printf '%s' "$C" | head -1)" ;;
esac
case "$C" in
  *"Post-compaction recovery"*) ok "the compact recovery note is still there" ;;
  *) fail "the compact recovery note is still there" "note missing" ;;
esac

run_hook "$HOOK" "$PROJ" "$COMPACT" ORCH_HOOK_PROFILE=minimal >/dev/null
C=$(ctx)
case "$C" in
  "cadence: LAWS.md (ruling 3)"*) ok "compact under minimal falls through and still carries the verdict" ;;
  *) fail "compact under minimal falls through and still carries the verdict" "context starts: $(printf '%s' "$C" | head -1)" ;;
esac

# The hook used to exit 0 with no output when the meta body was empty; the
# verdict has to survive that path, which is exactly where a broken plugin
# install would leave a cadence project with no report at all.
EMPTY_ROOT="$TMP/emptyroot"; mkdir -p "$EMPTY_ROOT/skills"
rc=$(run_hook "$HOOK" "$PROJ" "$STARTUP" CLAUDE_PLUGIN_ROOT="$EMPTY_ROOT")
C=$(ctx)
[[ "$rc" == "0" ]] && ok "an empty meta body still exits 0" || fail "an empty meta body still exits 0" "exit $rc"
case "$C" in
  "cadence: LAWS.md (ruling 3)"*) ok "an empty meta body still emits the verdict" ;;
  *) fail "an empty meta body still emits the verdict" "context: $(printf '%s' "$C" | head -1)" ;;
esac
run_hook "$HOOK" "$PLAIN" "$STARTUP" CLAUDE_PLUGIN_ROOT="$EMPTY_ROOT" >/dev/null
[[ ! -s "$OUT" ]] && ok "an empty meta body outside cadence mode still prints nothing" \
  || fail "an empty meta body outside cadence mode still prints nothing" "printed: $(head -c 120 "$OUT")"

# =============================================================================
printf '%s== an old seal is named by a file test, never read ==%s\n' "$DIM" "$RESET"
# =============================================================================
# The rule seal was removed from the plugin. A project whose owner has not yet
# removed his gets one extra line naming the command, and is told rule changes
# wait; the manifest's content is never read, and no snapshot is written.
rm -rf "$ORCH_HOME/state"
printf 'garbage that is not a manifest\n' > "$PROJ/docs/llm-orchestrator/LOCK.sha256"
run_hook "$HOOK" "$PROJ" "$STARTUP" >/dev/null
C=$(ctx)
case "$(printf '%s' "$C" | sed -n 1p)" in
  "cadence: LAWS.md (ruling 3) · guards: "*) ok "the cadence line is unchanged by a manifest" ;;
  *) fail "the cadence line is unchanged by a manifest" "line: $(printf '%s' "$C" | sed -n 1p)" ;;
esac
case "$(printf '%s' "$C" | sed -n 2p)" in
  "cadence: the old rule seal is still here (docs/llm-orchestrator/LOCK.sha256); the owner removes it once with: bash ~/.local/state/llm-orchestrator/last-ruling/run.sh \"$PROJ\"") ok "line 2 names the seal and the owner's command" ;;
  *) fail "line 2 names the seal and the owner's command" "line: $(printf '%s' "$C" | sed -n 2p)" ;;
esac
case "$(printf '%s' "$C" | sed -n 3p)" in
  "Until the owner has removed it, rule changes wait: do not edit LAWS.md"*) ok "line 3 says rule changes wait" ;;
  *) fail "line 3 says rule changes wait" "line: $(printf '%s' "$C" | sed -n 3p)" ;;
esac
run_hook "$HOOK" "$PROJ" "$COMPACT" >/dev/null
case "$(ctx)" in *"the old rule seal is still here"*) ok "the seal line also opens the post-compaction note" ;;
  *) fail "the seal line also opens the post-compaction note" "missing" ;;
esac
ls "$ORCH_HOME"/state/cadence-snapshot.* >/dev/null 2>&1 && fail "no lock snapshot is written" "found one" \
  || ok "no lock snapshot is written"
rm -f "$PROJ/docs/llm-orchestrator/LOCK.sha256"
run_hook "$HOOK" "$PROJ" "$STARTUP" >/dev/null
case "$(ctx)" in *"old rule seal"*|*"rule changes wait"*) fail "no seal line without the manifest" "printed" ;;
  *) ok "no seal line without the manifest" ;;
esac

BADCFG="$TMP/badcfg"; mkproj "$BADCFG"; mkdir -p "$BADCFG/docs/llm-orchestrator"
printf '{"enabled": true, "workflow": "legacy"}\n' > "$BADCFG/docs/llm-orchestrator/cadence.json"
run_hook "$HOOK" "$BADCFG" "$STARTUP" >/dev/null
C=$(ctx)
case "$C" in 'cadence: docs/llm-orchestrator/cadence.json needs "workflow": "proportional"'*) ok "a bad workflow opens the session with the one-line fix" ;;
  *) fail "a bad workflow opens the session with the one-line fix" "context: $(printf '%s' "$C" | head -1)" ;;
esac

# =============================================================================
printf '%s== the landing board rides in front of the body ==%s\n' "$DIM" "$RESET"
# =============================================================================
if command -v git >/dev/null 2>&1; then
  GITPROJ="$TMP/gitproj"; mkproj "$GITPROJ"
  ( cd "$GITPROJ" || exit 1; git init -q 2>/dev/null && git checkout -q -b main 2>/dev/null; \
    git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base; \
    for b in w-a w-b w-c; do \
      git branch "$b" main; \
      sha=$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
            git commit-tree "$(git rev-parse main^{tree})" -p "$(git rev-parse "$b")" -m "$b"); \
      git update-ref "refs/heads/$b" "$sha"; \
    done ) >/dev/null 2>&1
  run_hook "$HOOK" "$GITPROJ" "$STARTUP" >/dev/null
  C=$(ctx)
  case "$C" in "landing board: 3 unmerged branch(es) against main"*) ok "three unmerged branches open the session with the board" ;;
    *) fail "three unmerged branches open the session with the board" "context: $(printf '%s' "$C" | head -c 200)" ;;
  esac
  case "$(printf '%s' "$C" | head -1)" in *"limit"*) fail "the board line names no limit" "line: $(printf '%s' "$C" | head -1)" ;;
    *) ok "the board line names no limit" ;;
  esac
  run_hook "$HOOK" "$GITPROJ" "$COMPACT" >/dev/null
  C=$(ctx)
  case "$C" in "landing board: "*) ok "the board also opens the post-compaction note" ;;
    *) fail "the board also opens the post-compaction note" "context: $(printf '%s' "$C" | head -c 120)" ;;
  esac
  run_hook "$HOOK" "$GITPROJ" "$STARTUP" ORCH_DISABLED_HOOKS=orch-landing-board >/dev/null
  C=$(ctx)
  case "$C" in *"landing board"*) fail "ORCH_DISABLED_HOOKS=orch-landing-board removes the board" "still printed" ;;
    *) ok "ORCH_DISABLED_HOOKS=orch-landing-board removes the board" ;;
  esac
  run_hook "$HOOK" "$PLAIN" "$STARTUP" >/dev/null
  C=$(ctx)
  case "$C" in *"landing board"*) fail "a project without a repository gets no board" "printed" ;;
    *) ok "a project without a repository gets no board" ;;
  esac
else
  printf '%s  (git unavailable: board checks skipped)%s\n' "$DIM" "$RESET"
fi

# =============================================================================
printf '%s== the verdict is a report, never enforcement ==%s\n' "$DIM" "$RESET"
# =============================================================================
rc=$(run_hook "$HOOK" "$PROJ" "$STARTUP" ORCH_DISABLED_HOOKS=orch-session-start)
[[ "$rc" == "0" && ! -s "$OUT" ]] && ok "ORCH_DISABLED_HOOKS=orch-session-start still silences the whole hook" \
  || fail "ORCH_DISABLED_HOOKS=orch-session-start still silences the whole hook" "exit $rc, output $(head -c 80 "$OUT")"

printf '\n'
if (( FAIL == 0 )); then
  printf '%sPASS: test-cadence-session-start%s (%d checks)\n' "$GREEN" "$RESET" "$PASS"
  exit 0
else
  printf '%sFAIL: test-cadence-session-start — %d passed, %d failed.%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
  for c in "${FAILED[@]}"; do printf '  - %s\n' "$c"; done
  exit 1
fi
