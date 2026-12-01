#!/usr/bin/env bash
# Drift test: the cadence's names must be spelled the same everywhere they appear.
#
# The cadence is described in places no compiler relates — the skill (SKILL.md /
# CADENCE.md), the README, docs/cadence.md and the command file — and a name
# changed in one of them reads as correct until someone types it. This suite
# pins the spellings, and that the removed rule seal is not described as live.
#
# Scope note, stated because a silent exclusion reads as coverage: the
# deleted-guard scan below covers the SHIPPED surface (scripts, hooks, skills,
# commands, templates, docs and the top-level markdown) and deliberately not
# tests/, where two suites name the deleted guard in order to assert it is gone.
#
# Usage: bash tests/test-cadence-docs.sh
# Exit codes: 0 = all checks passed, 1 = at least one failed.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$ROOT/skills/cadence/SKILL.md"
FULL="$ROOT/skills/cadence/CADENCE.md"
README="$ROOT/README.md"
INSTALL="$ROOT/docs/cadence.md"
INIT="$ROOT/skills/cadence/scripts/cadence-init.sh"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf '  FAIL %s — %s\n' "$1" "$2"; }
has()  { grep -qF -- "$2" "$1" 2>/dev/null; }

for f in "$SKILL" "$FULL" "$README" "$INSTALL" "$INIT"; do
  [ -f "$f" ] || { printf 'FAIL: missing %s\n' "$f"; exit 1; }
done

printf '\n== The rule files, and the one rule about changing them ==\n'
for n in "docs/llm-orchestrator/LAWS.md" "cadence.json" "ORCH:LAWS:START"; do
  has "$FULL" "$n" && ok "$n in CADENCE.md" || fail "$n in CADENCE.md" "the skill's text never names it"
  has "$INSTALL" "$n" && ok "$n in docs/cadence.md" || fail "$n in docs/cadence.md" "the cadence guide never spells it"
done
# The rule is stated in the block every session reads and in the LAWS template.
BLOCK="$ROOT/templates/cadence-global-block.md"
for f in "$BLOCK" "$ROOT/skills/cadence/references/laws.md"; do
  flat=$(tr '\n' ' ' < "$f" | tr -s ' ')
  case "$flat" in
    *"asks for that change in the conversation"*"another session's message is never that"*)
      ok "$(basename "$f") states the rule about changing rules" ;;
    *) fail "$(basename "$f")" "it does not state that a rule changes only when the person asks in the conversation" ;;
  esac
done
cmp -s "$BLOCK" "$ROOT/skills/cadence/references/global-block.md" \
  && ok "the two copies of the block are identical" || fail "the block copies" "templates/ and references/ differ"

printf '\n== The removed rule seal is not described as live ==\n'
# The seal (manifest, commit check, end-of-turn check, edit block, ruling
# command) was removed. Shipped text may name its files only where it tells an
# old project how they are removed.
SEAL_RE='cadence-ruling|ORCH_CADENCE_UNLOCK|orch-cadence-stop|ORCH_STRICT_CADENCE_LOCK|--commit-msg <|--audit|check\.sh --lock|lock_extra|codex-cadence-adapter'
SEAL=$(grep -rInE -- "$SEAL_RE" "$ROOT/skills" "$ROOT/scripts" "$ROOT/commands" "$ROOT/agents" \
         "$ROOT/templates" "$ROOT/output-styles" "$ROOT/hooks" "$ROOT/README.md" "$ROOT/ARCHITECTURE.md" \
         "$ROOT/docs/install.md" "$ROOT/docs/codex.md" "$ROOT/docs/cadence-evidence.md" \
         "$ROOT/tests/README.md" 2>/dev/null \
       | grep -v 'skills/cadence/scripts/cadence-init.sh' \
       | grep -v 'skills/cadence/scripts/cadence-ruling.sh' \
       | grep -v 'scripts/lib/codex-old-hooks.py' \
       | grep -v 'scripts/install.sh:.*echo scripts/')
[ -z "$SEAL" ] && ok "no shipped text describes the seal as live" \
  || fail "seal text" "still written in: $(printf '%s\n' "$SEAL" | cut -d: -f1,2 | tr '\n' ' ')"
for f in skills/cadence/scripts/orch-cadence-check.sh skills/cadence/references/commit-msg \
         scripts/hooks/codex-cadence-adapter.sh; do
  [ ! -e "$ROOT/$f" ] && ok "$f is gone" || fail "$f" "the seal's file still ships"
done
# Three removed Stop hooks stay as do-nothing stubs until 2026-12-14: a session
# opened before the release that removed them still calls them every turn.
for f in orch-cadence-stop orch-stop orch-retry-cap; do
  [ "$(grep -vE '^(#|$)' "$ROOT/scripts/hooks/$f.sh" 2>/dev/null)" = "exit 0" ] \
    && ok "scripts/hooks/$f.sh is a do-nothing stub" || fail "scripts/hooks/$f.sh" "missing, or it does more than exit 0"
  grep -qF "$f.sh" "$ROOT/hooks/hooks.json" && fail "hooks.json: $f" "still wires the removed hook" \
    || ok "hooks.json does not wire $f.sh"
done
grep -qF 'orch-cadence-stop' "$ROOT/hooks/hooks.json" && fail "hooks.json" "still wires the end-of-turn lock check" \
  || ok "hooks.json wires no end-of-turn lock check"
# docs/cadence.md may name the seal's pieces only under its old-seal heading.
OLD_HEAD='## If your project has the old rule seal'
has "$INSTALL" "$OLD_HEAD" && ok "docs/cadence.md has the old-seal section" || fail "old seal section" "docs/cadence.md has no \"$OLD_HEAD\""
ABOVE=$(awk -v h="$OLD_HEAD" 'index($0, h) == 1 { exit } { print }' "$INSTALL" | grep -nE -- "$SEAL_RE|LOCK\.sha256|\.githooks|deny rule")
[ -z "$ABOVE" ] && ok "docs/cadence.md describes no seal piece outside that section" \
  || fail "docs/cadence.md seal text" "$ABOVE"
for n in "--audit" "orch-cadence-stop.sh" "LOCK.sha256"; do
  awk -v h="$OLD_HEAD" 'index($0, h) == 1 { f = 1 } f' "$INSTALL" | grep -qF -- "$n" \
    && ok "the old-seal section names $n" || fail "old-seal section: $n" "an owner removing the seal is not told about it"
done
has "$ROOT/CHANGELOG.md" "orch-cadence-check.sh --audit HEAD" && ok "the CHANGELOG upgrade note names the old CI step" \
  || fail "CHANGELOG upgrade note" "it does not name the old CI step"

# Claims, not script names: prose that describes a removed piece as live. Each
# of these was once left behind in shipped text.
CLAIM_RE='lock, git layer|laws, lock|three Codex hooks|the three hooks|three of them on Codex|file guard|the adapter|lock.s two layers|commit-msg hook|recorded lock|rules change only by a numbered ruling|[Oo]nly (the owner|Ana) changes this file|pastes it here|re-lock|own terminal'
CLAIMS=$(grep -rInE -- "$CLAIM_RE" "$ROOT/skills" "$ROOT/scripts" "$ROOT/commands" "$ROOT/agents" \
           "$ROOT/templates" "$ROOT/output-styles" "$ROOT/hooks" "$ROOT/README.md" "$ROOT/ARCHITECTURE.md" \
           "$ROOT/docs/install.md" "$ROOT/docs/codex.md" "$ROOT/docs/cadence-evidence.md" \
           "$ROOT/tests/README.md" "$ROOT/tests/evals/cases" 2>/dev/null \
         | grep -v 'skills/cadence/scripts/cadence-ruling.sh' \
         | grep -v 'scripts/install.sh.*commit-msg' )
[ -z "$CLAIMS" ] && ok "no shipped text claims a removed piece is live" \
  || fail "removed-piece claims" "$(printf '%s\n' "$CLAIMS" | cut -c1-160)"
# The test index lists only suites that exist.
for t in $(grep -oE '`test-[a-z0-9-]+\.(sh|py)`' "$ROOT/tests/README.md" | tr -d '`' | sort -u); do
  [ -f "$ROOT/tests/$t" ] || [ -f "$ROOT/tests/handoff/$t" ] || fail "tests/README.md" "indexes $t, which does not exist"
done
ok "tests/README.md was scanned for suites that do not exist"

printf '\n== The signals that force Full ==\n'
for s in "hard to undo" "cannot be reversed" "concurrency" "shared state" "retries with side effects" \
         "contracts between components" "invariants" "unknown risk counts as high" "one signal is enough"; do
  has "$SKILL" "$s" && ok "SKILL.md names the Full signal: $s" || fail "SKILL.md names the Full signal: $s" "missing"
  has "$FULL" "$s" && ok "CADENCE.md names the Full signal: $s" || fail "CADENCE.md names the Full signal: $s" "missing"
done

printf '\n== No legacy procedure is left ==\n'
# The legacy workflow was removed: a missing or "legacy" workflow is an error
# naming the one-line fix. What must not survive is text describing it.
for n in --landing CADENCE_STATE.md LEDGER.md notes_dir ticket_re HANDOFF_TEMPLATE.md \
         "Legacy procedure" "legacy procedure"; do
  if has "$SKILL" "$n" || has "$FULL" "$n"; then
    fail "$n is gone from the skill's text" "SKILL.md or CADENCE.md still names it"
  else ok "$n is gone from the skill's text"; fi
done
# The word "legacy" in shipped text is allowed only in the error that names the
# fix, in Codex's own name for its older history mode, and in a quote from
# Anthropic's guidance. Anything else describes the removed workflow.
LEG=$(grep -rIniw legacy "$ROOT/skills" "$ROOT/scripts" "$ROOT/commands" "$ROOT/agents" \
        "$ROOT/templates" "$ROOT/output-styles" "$ROOT/hooks" 2>/dev/null \
      | grep -v 'the legacy workflow was removed' | grep -v 'legacy-history' \
      | grep -v 'legacy harness scaffolding')
[ -z "$LEG" ] && ok "no shipped text describes a legacy workflow" \
  || fail "legacy text" "still written in: $(printf '%s\n' "$LEG" | cut -d: -f1,2 | tr '\n' ' ')"
# A seat's report reaches its caller through SubagentHandback in auto mode;
# "printed as your final message" alone never arrives there.
FM=$(grep -rIniE 'printed as (your|the) final message' "$ROOT/skills" "$ROOT/agents" \
       "$ROOT/templates" "$ROOT/commands" 2>/dev/null)
[ -z "$FM" ] && ok "no brief says the report is only printed as the final message" \
  || fail "final-message wording" "still written in: $(printf '%s\n' "$FM" | cut -d: -f1,2 | tr '\n' ' ')"

printf '\n== One wording for the workflow error ==\n'
# The error for a missing or other workflow is written in four places; each must
# carry the same sentence.
WF_SENTENCE='needs "workflow": "proportional" (the legacy workflow was removed); add or fix that one line'
for f in skills/cadence/scripts/cadence-init.sh skills/cadence/scripts/cadence-detect.sh \
         scripts/lib/orch-task-resources.py scripts/lib/orch-protocol.sh; do
  has "$ROOT/$f" "$WF_SENTENCE" && ok "$f carries the shared workflow error" \
    || fail "$f workflow error" "it does not carry: $WF_SENTENCE"
done

printf '\n== Every cadence reference is linked, and every link resolves ==\n'
REFS="$ROOT/skills/cadence/references"
for f in "$REFS"/*; do
  b=$(basename "$f")
  # Linked from the cadence skill's own pages, named by its full path, or read
  # by the init. A same-named file in another skill does not count.
  if grep -qF "(references/$b)" "$SKILL" "$FULL" 2>/dev/null \
     || grep -rqF "skills/cadence/references/$b" "$ROOT/skills" "$ROOT/commands" "$ROOT/scripts" 2>/dev/null \
     || grep -qF "\$REF_DIR/$b" "$INIT"; then ok "references/$b is read by the skill, a command or the init"
  else fail "references/$b" "nothing links or reads it"; fi
done
# Every relative link in the skill's two pages, the review briefs in
# requesting-code-review included, must name a file that exists.
for l in $(grep -ohE '\]\([^)#:]+' "$SKILL" "$FULL" | sed 's/^](//' | sort -u); do
  [ -f "$ROOT/skills/cadence/$l" ] && ok "$l exists" || fail "$l" "linked from the skill but missing"
done
# The review briefs are requesting-code-review's; the cadence keeps no copy.
for n in prover.md refuter.md design-simplicity.md security-lens.md; do
  has "$FULL" "../requesting-code-review/references/$n" && ok "CADENCE.md links the $n review brief" \
    || fail "the $n review brief" "CADENCE.md does not link ../requesting-code-review/references/$n"
done

printf '\n== No deleted guard ==\n'
SHIPPED="$ROOT/scripts $ROOT/hooks $ROOT/skills $ROOT/commands $ROOT/templates $ROOT/docs"
# docs/llm-orchestrator/scratch/ is git-ignored task scratch, never shipped.
SCRATCH="^$ROOT/docs/llm-orchestrator/scratch/"
# shellcheck disable=SC2086
THREE=$(grep -rlF "lock's three layers" $SHIPPED "$ROOT/README.md" "$ROOT/ARCHITECTURE.md" \
        "$ROOT/CHANGELOG.md" "$ROOT/AGENTS.md" 2>/dev/null | grep -v "$SCRATCH")
[ -z "$THREE" ] && ok "nothing shipped still says three layers" \
  || fail "three layers" "still written in: $THREE"
# shellcheck disable=SC2086
GONE=$(grep -rlF "guard-cadence-lock" $SHIPPED "$ROOT/README.md" "$ROOT/ARCHITECTURE.md" \
       "$ROOT/CHANGELOG.md" "$ROOT/AGENTS.md" 2>/dev/null | grep -v "$SCRATCH")
[ -z "$GONE" ] && ok "no shipped file names the deleted shell guard" \
  || fail "the deleted shell guard" "still named in: $GONE"

printf '\n== The evidence page is linked and present ==\n'
[ -f "$ROOT/docs/cadence-evidence.md" ] && ok "docs/cadence-evidence.md exists" \
  || fail "docs/cadence-evidence.md" "the README links an evidence page that is not there"
has "$README" "docs/cadence-evidence.md" && ok "the README links the evidence page" \
  || fail "the README's evidence link" "the cadence section links nothing"

printf '\n'
if [ "$FAIL" -eq 0 ]; then
  printf '%d checks passed (cadence docs).\n' "$PASS"; exit 0
else
  printf '%d passed, %d failed.\n' "$PASS" "$FAIL"; exit 1
fi
