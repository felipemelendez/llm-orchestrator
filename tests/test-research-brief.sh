#!/usr/bin/env bash
#
# SCOPE, STATED HONESTLY. Most checks here are greps against markdown, and a
# grep against a prompt cannot prove what the model DOES with it — the
# observable is behaviour, never text. What these checks legitimately enforce
# is a DOCUMENT CONTRACT: the literal outcome tokens the controller routes on
# must exist, and the load-bearing rules must not be silently inverted.
#
# The distinction is not academic. The CONTRADICTED assertion below used to be
# polarity-blind: rewriting the rule to say the opposite of what it means still
# passed all 42 checks, because the assertion matched vocabulary rather than
# meaning. Assertions that can only ever go green are worse than no assertions,
# because they are counted. Behavioural claims about the agent belong in
# tests/evals/, which runs the model; they do not belong here.
# Validates that templates/research-brief.md has the required structure for
# all three first-class outcomes (VERIFIED, COULDN'T_VERIFY, CONTRADICTED),
# and that agents/orch-researcher.md matches the contract the brief defines.
#
# This is structural — content quality (whether actual research is accurate)
# requires real MCP calls and is tested in docs/manual-testing.md.
#
# Bash 3.2 compatible.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$ROOT/templates/research-brief.md"
AGENT="$ROOT/agents/orch-researcher.md"

if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi

PASS=0
FAIL=0
FAILED=()

ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED+=("$1"); }

must_grep() {
  local file="$1" pattern="$2" desc="$3"
  if grep -qE "$pattern" "$file"; then
    ok "$desc"
  else
    fail "$desc" "missing pattern: $pattern in $(basename "$file")"
  fi
}

# ============================================================
# Brief template structural checks
# ============================================================
printf '%s== Research brief template ==%s\n' "$DIM" "$RESET"

if [[ ! -f "$TEMPLATE" ]]; then
  fail "Template exists" "$TEMPLATE not found"
else
  ok "Template exists"

  # All four outcomes must be documented
  must_grep "$TEMPLATE" 'VERIFIED' "Template documents VERIFIED outcome"
  must_grep "$TEMPLATE" "COULDN'T_VERIFY" "Template documents COULDN'T_VERIFY outcome"
  must_grep "$TEMPLATE" 'CONTRADICTED' "Template documents CONTRADICTED outcome"
  must_grep "$TEMPLATE" 'NOT_APPLICABLE' "Template documents NOT_APPLICABLE outcome (Fix 2)"
  must_grep "$TEMPLATE" '\*\*Premise\*\*' "Template has Premise field (required for NOT_APPLICABLE)"
  must_grep "$TEMPLATE" '\*\*Reality\*\*' "Template has Reality field (required for NOT_APPLICABLE)"

  # Required structural sections
  must_grep "$TEMPLATE" '^## Summary' "Template has Summary section"
  must_grep "$TEMPLATE" '^## What was verified' "Template has 'What was verified' section"
  must_grep "$TEMPLATE" 'Recommended revision' "Template has Recommended revision section (for CONTRADICTED)"
  must_grep "$TEMPLATE" '^## Sources' "Template has Sources section"
  must_grep "$TEMPLATE" '^## Notes' "Template has Notes section for sub-confidence observations"

  # Citation format: every example URL must have a retrieval date
  if grep -E '^- <URL>' "$TEMPLATE" | grep -vE '\(retrieved [0-9]{4}-[0-9]{2}-[0-9]{2}\)' >/dev/null; then
    fail "Citation date format" "found a URL example without (retrieved YYYY-MM-DD) tag"
  else
    ok "Every citation example carries a retrieval date"
  fi

  # CONTRADICTED severity field is required
  must_grep "$TEMPLATE" 'Severity:.*Critical.*Important' "CONTRADICTED severity (Critical/Important) documented"

  # Frontmatter must list Outcome as first-class
  must_grep "$TEMPLATE" '^Outcome:.*VERIFIED.*COULDN' "Template's frontmatter Outcome line lists all three"

  # Recommended revision must require Before/After (the copy-paste-ready format)
  must_grep "$TEMPLATE" '\*\*Before\*\*' "Recommended revision uses Before/After format (copy-paste-ready)"
  must_grep "$TEMPLATE" '\*\*After\*\*' "Recommended revision uses Before/After format (copy-paste-ready)"
fi

# ============================================================
# orch-researcher agent structural checks
# ============================================================
printf '\n%s== orch-researcher agent ==%s\n' "$DIM" "$RESET"

if [[ ! -f "$AGENT" ]]; then
  fail "Agent exists" "$AGENT not found"
else
  ok "Agent exists"

  # Frontmatter — match the validator's expectations
  must_grep "$AGENT" '^name: orch-researcher$' "Frontmatter name matches filename"
  # 2026-09-21: repinned fable -> opus with the rest of the agents. The policy
  # list in tests/validate-skills.sh carries the reasoning; this assertion just
  # follows it, and exists so the researcher's pin cannot drift on its own.
  must_grep "$AGENT" '^model: opus$' "Model is opus (owner policy, see tests/validate-skills.sh)"
  # Effort must NOT be pinned: agents inherit the session preference (HAL found
  # higher effort reduced accuracy in most runs; Anthropic says effort is a
  # general preference, and pinning would override the user's session choice).
  if grep -q '^effort: ' "$AGENT"; then
    fail "Effort is not pinned (inherits session)" "found a pinned effort: line"
  else
    ok "Effort is not pinned (inherits session)"
  fi
  must_grep "$AGENT" '^tools:.*WebFetch' "Agent has WebFetch tool"
  must_grep "$AGENT" '^tools:.*WebSearch' "Agent has WebSearch tool"
  must_grep "$AGENT" '^tools:.*Read' "Agent has Read tool"
  must_grep "$AGENT" '^tools:.*Write' "Agent has Write tool (for brief artifact)"

  # All four outcomes must be honored
  must_grep "$AGENT" 'Status: VERIFIED' "Agent documents VERIFIED status"
  must_grep "$AGENT" 'Status: COULDN'"'"'T_VERIFY' "Agent documents COULDN'T_VERIFY status"
  must_grep "$AGENT" 'Status: CONTRADICTED' "Agent documents CONTRADICTED status"
  must_grep "$AGENT" 'Status: NOT_APPLICABLE' "Agent documents NOT_APPLICABLE status (Fix 2)"
  if grep -qE 'soft-pedaling.*COULDN.*NOT_APPLICABLE|CONTRADICTED.*COULDN.*NOT_APPLICABLE.*soft' "$AGENT" \
     || grep -qE 'Soft-pedaling.*CONTRADICTED.*COULDN.*NOT_APPLICABLE' "$AGENT"; then
    ok "Agent forbids soft-pedaling into NOT_APPLICABLE (anti-pattern documented)"
  else
    fail "Anti-soft-pedal-NA rule" "agent must explicitly forbid demoting CONTRADICTED/COULDN'T_VERIFY into NOT_APPLICABLE"
  fi

  # The contradicted-is-first-class invariant — the most important property in
  # this file, and the one whose old assertion was POLARITY-BLIND.
  #
  # It used to be `grep -qE 'first-class|do not soft-pedal|halts the workflow'`,
  # which matches vocabulary, not meaning. Measured: rewriting the rule to
  # "**This does NOT halt the workflow.** Proceed with the plan as written"
  # — the exact inversion of the invariant — still passed all 42 checks,
  # because the surrounding heading still contained "first-class" and
  # "do not soft-pedal".
  #
  # A text assertion cannot prove the model's behaviour; what it CAN do is
  # refuse to pass when the document states the opposite. So: the affirmative
  # form must be present AND no negated form may appear in the CONTRADICTED
  # section. (Elsewhere "does NOT halt" is legitimate — NOT_APPLICABLE says
  # exactly that — so the scan is scoped to the section.)
  CONTRA_SECTION="$(awk '/^### CONTRADICTED/{f=1} f&&/^### /&&!/^### CONTRADICTED/{f=0} f' "$AGENT")"
  if ! printf '%s' "$CONTRA_SECTION" | grep -qE 'halts the workflow|must be revised'; then
    fail "CONTRADICTED first-class invariant" "the CONTRADICTED section must state that it halts the workflow"
  elif printf '%s' "$CONTRA_SECTION" | grep -qiE 'does not halt|does NOT halt|never halts|do not halt|proceed (with|anyway)'; then
    fail "CONTRADICTED polarity" "the CONTRADICTED section contains a NEGATED halt rule — the invariant is inverted"
  else
    ok "Agent treats CONTRADICTED as first-class, and the rule is not negated"
  fi

  # Anti-soft-pedal: explicit warning against demoting CONTRADICTED → COULDN'T_VERIFY
  if grep -qE 'Soft-pedaling|soft-pedal|wave.*past|wave a CONTRADICTED' "$AGENT"; then
    ok "Agent forbids soft-pedaling CONTRADICTED"
  else
    fail "Anti-soft-pedal rule" "agent must forbid demoting CONTRADICTED to a softer outcome"
  fi

  # Citation discipline
  must_grep "$AGENT" 'retrieval date' "Agent requires retrieval dates on citations"

  # Cache write step
  must_grep "$AGENT" 'cache' "Agent writes cache entries for fetched libraries"

  # Stakes-driven depth
  must_grep "$AGENT" 'Stakes-driven depth' "Agent has stakes-driven depth section"

  # Source-type routing — NOT Context7-as-default.
  # The agent must describe authority hierarchy / question→source routing,
  # not pick a single MCP reflexively. Context7 may appear as ONE example
  # but should not be presented as THE preferred docs MCP for every task.
  if grep -qiE 'authority (order|hierarchy)|authority hierarchy' "$AGENT"; then
    ok "Agent describes question-to-source authority hierarchy (not Context7-first)"
  else
    fail "Authority-hierarchy framing" "agent must describe per-question authority hierarchy, not a fixed tool default"
  fi

  if grep -qiE '(vendor[- ]specific|vendor-owned).*mcp|vendor mcp' "$AGENT"; then
    ok "Agent names vendor-specific MCPs as a source class"
  else
    fail "Vendor MCP framing" "agent must acknowledge vendor MCPs (Stripe, Cloudflare, etc.) as a distinct authority class"
  fi

  if grep -qiE 'filesystem|lockfile|package\.json' "$AGENT"; then
    ok "Agent uses filesystem/lockfile reads for installed-version ground truth"
  else
    fail "Installed-version source" "agent must distinguish 'what's installed' from 'what's current upstream'"
  fi

  if grep -qiE 'github mcp|advisories|changelog' "$AGENT"; then
    ok "Agent acknowledges GitHub MCP / advisories / changelogs as source class"
  else
    fail "Changelog/advisory source" "agent must acknowledge GitHub MCP / advisories / changelogs as a distinct authority class"
  fi

  # Hard budget cap
  must_grep "$AGENT" 'budget' "Agent has explicit wall-clock / lookup budget"
fi

# ============================================================
# Session start (scripts/lib/orch-prune.sh) must prune the research cache
# ============================================================
printf '\n%s== Session-start pruning ==%s\n' "$DIM" "$RESET"
must_grep "$ROOT/scripts/lib/orch-prune.sh" 'RESEARCH_CACHE_DIR' "Pruning tracks research cache dir"
must_grep "$ROOT/scripts/lib/orch-prune.sh" 'ORCH_RESEARCH_RETENTION_DAYS' "Pruning honors ORCH_RESEARCH_RETENTION_DAYS env var"
must_grep "$ROOT/scripts/hooks/session-start.sh" 'orch-prune.sh' "SessionStart runs the pruning"

# Cache TTL: run SessionStart against an isolated home and check what it prunes.
printf '\n%s== Cache TTL frontmatter tests ==%s\n' "$DIM" "$RESET"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
OLD35="$(date -v-35d +%Y%m%d%H%M 2>/dev/null || date -d "35 days ago" +%Y%m%d%H%M)"  # portable-ok: BSD-first, GNU fallback
CACHE=$TMP/cache
mkdir -p "$CACHE/research/cache"

# old + no frontmatter → default 30d → prune
cat > "$CACHE/research/cache/no-fm.md" <<'EOF'
# old cache, no fm
EOF
touch -t "$OLD35" "$CACHE/research/cache/no-fm.md"

# old + 90-day TTL → don't prune
cat > "$CACHE/research/cache/long.md" <<'EOF'
---
cache_ttl_days: 90
---
# stable lib
EOF
touch -t "$OLD35" "$CACHE/research/cache/long.md"

# old + 7-day TTL → prune
cat > "$CACHE/research/cache/short.md" <<'EOF'
---
cache_ttl_days: 7
---
# volatile
EOF
touch -t "$OLD35" "$CACHE/research/cache/short.md"

# fresh + no fm → don't prune
cat > "$CACHE/research/cache/fresh.md" <<'EOF'
# fresh
EOF
touch -t "$(date -v-1d +%Y%m%d%H%M 2>/dev/null || date -d '1 day ago' +%Y%m%d%H%M)" "$CACHE/research/cache/fresh.md"  # portable-ok: BSD-first, GNU fallback

printf '{"source":"startup"}' | ORCH_HOME="$CACHE" bash "${ROOT}/scripts/hooks/session-start.sh" >/dev/null 2>&1

if [[ -f "$CACHE/research/cache/long.md" ]]; then ok "90-day TTL keeps 35d-old cache"; else fail "90-day TTL" "long.md was pruned"; fi
if [[ -f "$CACHE/research/cache/fresh.md" ]]; then ok "Fresh cache survives"; else fail "fresh cache" "pruned"; fi
if [[ ! -f "$CACHE/research/cache/no-fm.md" ]]; then ok "Default 30d TTL prunes 35d-old cache"; else fail "default TTL" "no-fm.md still present"; fi
if [[ ! -f "$CACHE/research/cache/short.md" ]]; then ok "7-day TTL prunes 35d-old cache"; else fail "7-day TTL" "short.md still present"; fi

# ============================================================
# Summary
# ============================================================
printf '\n'
if (( FAIL == 0 )); then
  printf '%sAll %d brief/agent checks passed.%s\n' "$GREEN" "$PASS" "$RESET"
  exit 0
else
  printf '%s%d passed, %d failed.%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
  for c in "${FAILED[@]}"; do printf '  - %s\n' "$c"; done
  exit 1
fi
