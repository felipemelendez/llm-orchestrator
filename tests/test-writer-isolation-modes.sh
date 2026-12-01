#!/usr/bin/env bash
# Writer isolation modes: the contract every writer envelope carries.
#
# Field incident (2026-08-02): a project with a no-worktrees ruling ran every
# writer against ONE repo-root lock; a controller improvised a "hold" as a
# regular FILE at the lock path. Nothing ever released it, one obedient
# implementer stopped dead and the rest learned to bypass the lock. The fix is
# EXPLICIT modes, and no lock anywhere:
#
#   worktree mode        envelope names a worktree path → write only inside it
#   shared-checkout mode envelope declares "shared checkout; controller-
#                        partitioned file ownership" + exclusive file list →
#                        the file list is the ownership boundary
#   solo main checkout   envelope says the writer is alone on the main checkout
#   none declared        no sibling named → work in the starting checkout and
#                        say so in the Status block; sibling named → BLOCKED
#
# This test pins that contract across every surface that carries it (agent
# definition, envelope template, both dispatching skills, the dispatch command).
#
# Bash 3.2 compatible.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMPL="${ROOT}/agents/orch-implementer.md"
TMPL="${ROOT}/templates/implementer-prompt.md"
PAR="${ROOT}/skills/dispatching-parallel-agents/SKILL.md"
SEQ="${ROOT}/skills/dispatching-subagents/SKILL.md"
DSP="${ROOT}/commands/dispatch.md"

MODE_DECL='shared checkout; controller-partitioned file ownership'
MAIN_DECL='main checkout — you are the only writer'

if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi
PASS=0; FAIL=0; FAILED=()
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED+=("$1"); }

has() { grep -qF -- "$2" "$1"; }   # has <file> <literal>

printf '%s== implementer agent: the mode rule ==%s\n' "$DIM" "$RESET"
has "$IMPL" 'Worktree mode' && has "$IMPL" 'Shared-checkout mode' \
  && ok "names both modes explicitly" || fail "implementer mode names" "expected 'Worktree mode' and 'Shared-checkout mode' in $IMPL"
has "$IMPL" "$MODE_DECL" \
  && ok "carries the shared-checkout declaration string" || fail "implementer declaration string" "missing '$MODE_DECL'"
grep -qiF 'no lock of any kind' "$IMPL" \
  && ok "shared mode takes no lock" || fail "implementer shared no-lock" "missing 'no lock of any kind'"
has "$IMPL" 'changes under you' \
  && ok "shared mode: an owned file changing under you mid-task → stop and report" || fail "implementer changed-under-you" "missing 'changes under you'"
has "$IMPL" 'hold-marker' \
  && ok "shared mode bans improvised locks and hold-markers" || fail "implementer hold-marker ban" "missing 'hold-marker'"
has "$IMPL" 'isolated worktree path or an explicit shared-checkout declaration' \
  && ok "sibling named, no mode → BLOCKED (fail closed)" || fail "implementer fail-closed Need" "missing the Need: line"
has "$IMPL" 'Nothing declared, no sibling writer named' && has "$IMPL" 'Isolation: none declared — worked in' \
  && ok "nothing declared, no sibling → works where it was started and reports it" || fail "implementer solo default" "missing the none-declared default or its Status line"
grep -qF 'None of the above declared' "$IMPL" \
  && fail "implementer old refusal gone" "the unconditional 'None of the above declared' refusal is back" || ok "no unconditional refusal when nothing is declared"

printf '\n%s== envelope template mirrors the contract ==%s\n' "$DIM" "$RESET"
has "$TMPL" 'Worktree mode' && has "$TMPL" 'Shared-checkout mode' \
  && ok "template names both modes" || fail "template mode names" "$TMPL"
has "$TMPL" "$MODE_DECL" \
  && ok "template carries the declaration string" || fail "template declaration string" "missing '$MODE_DECL'"
grep -qiF 'no lock of any kind' "$TMPL" \
  && ok "template: shared mode takes no lock" || fail "template shared no-lock" "missing 'no lock of any kind'"
has "$TMPL" 'hold-marker' \
  && ok "template bans improvised hold-markers" || fail "template hold-marker ban" "missing 'hold-marker'"
has "$TMPL" 'isolated worktree path or an explicit shared-checkout declaration' \
  && ok "template: sibling named, no mode → BLOCKED" || fail "template fail-closed Need" "missing the Need: line"
has "$TMPL" 'Isolation: none declared — worked in' && ! grep -qF 'None of the above declared' "$TMPL" \
  && ok "template: nothing declared, no sibling → works where it was started and reports it" || fail "template solo default" "missing the default, or the old unconditional refusal is back"
has "$SEQ" 'works in the checkout it was started in' \
  && ok "dispatching-subagents states the default" || fail "sequential default" "missing 'works in the checkout it was started in'"

RO='A parallel read-only task (an explorer, a researcher, a reviewer) is not a writer'
has "$IMPL" "$RO" && has "$TMPL" "$RO" && ! grep -qF 'or parallel task' "$IMPL" "$TMPL" \
  && ok "a parallel read-only task does not block, in agent and template alike" || fail "read-only sibling wording" "agent and template must both say a read-only parallel task is not a writer, and neither may block on 'parallel task'"

printf '\n%s== controller skills declare the mode ==%s\n' "$DIM" "$RESET"
has "$PAR" "$MODE_DECL" \
  && ok "dispatching-parallel-agents carries the declaration string" || fail "parallel declaration string" "$PAR"
has "$SEQ" "$MODE_DECL" \
  && ok "dispatching-subagents carries the declaration string" || fail "sequential declaration string" "$SEQ"
grep -qiF 'writer cap' "$PAR" \
  && ok "parallel shared-checkout requires a stated writer cap" || fail "parallel writer cap" "missing 'writer cap'"
grep -qiF 'disjoint' "$PAR" \
  && ok "parallel shared-checkout requires disjoint file lists" || fail "parallel disjoint" "missing 'disjoint'"
has "$PAR" 'hold-marker' \
  && ok "parallel bans controller-side hold-markers" || fail "parallel hold-marker ban" "missing 'hold-marker'"
has "$DSP" "$MODE_DECL" \
  && ok "dispatch command carries the declaration string (mode reachable from /dispatch)" || fail "dispatch declaration string" "missing '$MODE_DECL' in $DSP"
has "$SEQ" "$MAIN_DECL" && has "$TMPL" "$MAIN_DECL" \
  && ok "solo main-checkout literal is identical in dispatch skill and template" || fail "main-checkout literal drift" "expected '$MAIN_DECL' in both $SEQ and $TMPL — the two must name the solo mode the same way"

printf '\n'
if (( FAIL == 0 )); then
  printf '%sPASS: test-writer-isolation-modes%s (%d checks)\n' "$GREEN" "$RESET" "$PASS"; exit 0
else
  printf '%sFAIL: test-writer-isolation-modes — %d passed, %d failed.%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
  for c in "${FAILED[@]}"; do printf '  - %s\n' "$c"; done; exit 1
fi
