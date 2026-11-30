---
description: Turn the cadence on for this project — the rulebook, the marked block and cadence.json. Proposes a cadence.json for you to confirm first.
argument-hint: "[--adopt] [--dry-run]"
---

You are running `/llm-orchestrator:cadence-init`.

User input: $ARGUMENTS (optional — `--adopt` when this project already has its own laws; `--dry-run` to see the plan without writing anything)

This command is the conversation; `cadence-init.sh` is the mechanism. Your job is
to get the project's `cadence.json` right with the user before the script writes
anything, because that file is what every later layer reads.

## Steps

### 1. Locate the cadence skill's scripts

```bash
CAD=""
for p in \
    "${CLAUDE_PLUGIN_ROOT:-}/skills/cadence/scripts" \
    "$HOME/.claude/llm-orchestrator/skills/cadence/scripts" \
    "$(pwd)/.claude/skills/cadence/scripts"; do
  [[ -d "$p" ]] && { CAD="$p"; break; }
done
if [[ -z "$CAD" ]]; then
  found=$(find "$HOME/.claude/plugins" -name 'cadence-init.sh' -path '*llm-orchestrator*' 2>/dev/null | sort -V | tail -1)
  [[ -n "$found" ]] && CAD="$(dirname "$found")"
fi
if [[ -z "$CAD" || ! -f "$CAD/cadence-init.sh" ]]; then
  echo "cadence scripts not found. Reinstall the plugin." >&2
  exit 1
fi
ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
```

### 2. Propose a `cadence.json`

```bash
bash "$CAD/cadence-detect.sh" --root "$ROOT"
```

Show the user the whole proposal, not a summary — it is the contract the gate
and the hooks read. Then say in one line what it detected and
ask them to confirm or correct. Before writing the configuration, confirm:

- `workflow` is `proportional`. The init refuses any other value, or none.
- `runner.test_cmd`, `prod_globs` and `test_globs` match where this project's
  tests, production code and test files actually live. A `profile` of `unknown`
  means no test command was found: ask for the real command now rather than
  inventing one. If the user chooses to continue without one, say plainly that
  verification will stay pending until it is added, and that adding it later is
  a rule change they ask for, recorded as a numbered ruling.
- `typecheck_cmd` is right, or intentionally empty.

### 3. Write the confirmed JSON to a temp file

Only after the user confirms. Write exactly what they agreed to, and note the
path it prints: step 4 is a separate command and does not have `$CFG`.

```bash
CFG=$(mktemp)
cat > "$CFG" <<'JSON'
<the confirmed cadence.json, verbatim>
JSON
printf '%s\n' "$CFG"
```

### 4. Run the init

```bash
CFG="<the path step 3 printed>"
bash "$CAD/cadence-init.sh" --root "$ROOT" --config "$CFG"
```

Add `--adopt` when the user says this project already has its own laws (it
changes the report's wording and drops the placeholder reminder; nothing is
overwritten either way). Add `--dry-run` when they asked to see the plan first —
then stop and show them the plan.

The script writes, in this order: `LAWS.md` and its two companions →
`AGENTS.md` → `CLAUDE.md` → `docs/llm-orchestrator/cadence.json` last. It never
overwrites `LAWS.md`, its companions or `cadence.json`: each one the project
already has comes back as `kept`. A marked `ORCH:LAWS` section that is not the
current block is kept too, and the report says so; replace it only when the
user asks, as a rule change with its numbered ruling.

In a project that still has the old rule seal it then removes what the old
init installed: `docs/llm-orchestrator/LOCK.sha256`,
`.githooks/orch-cadence-check.sh`, the cadence's `.githooks/commit-msg`, and
its deny rules in `.claude/settings.json` (`removed` / `cleaned`). Anything else
in `.githooks/` or the settings file stays.

### 5. Report

Open with `Changed:` and print the script's report once, verbatim — it names
`created` / `kept` / `removed` / `cleaned` / `refused` per path. Under `Next:`
relay the script's own numbered recipe in the order it printed it. When it
prints `git config --unset core.hooksPath`, relay that line for the user to
run; never run `git config` for them.

End with an honest completion line: while the rulebook still has placeholders,
`Verification: PENDING — rulebook completion remains`. Initialization is not
test execution, so never write PASS here.

Then help the user write the laws. Point them at the filled-in example beside
the template, `skills/cadence/references/laws-example.md`, and draft wording
for each placeholder in the conversation: the project's purpose, its promises,
the harm ranking, standing orders, the Landing rule and hub files. Ask what is
true for this project rather than inventing it. Landing through a pull request
is the default the template drafts: ticket branches are pushed and merged
through one PR each, with a full PR summary. "Never push" is not a template
value; a "never" is for what is truly the owner's alone, such as deploys and
migrations. Draft a local-merge-only rule only when the owner asks for one.
Write into `LAWS.md` only the wording the user approved in the conversation.

## Constraints

- Re-running this on an already-initialized project keeps its `LAWS.md`, its
  companions, its `cadence.json` and its marked section, and removes an old
  rule seal if one is there.
- Never run `git config` for the user: when the script prints the un-route
  line, relay it.
- `LAWS.md` and `cadence.json` are rules: write to them only what the user asked
  for in this conversation, and never edit a `LAWS.md` the project already had
  unless they ask. `--adopt` exists so you do not have to touch it.
- If the script refuses (an unclosed code fence in `AGENTS.md`, a duplicate
  marker, a config that does not parse), relay the refusal and
  stop. It is a preflight: nothing was written.
- The `cadence` skill carries what to do once the cadence is on.
