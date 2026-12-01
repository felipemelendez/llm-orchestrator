# Test suite

Before any commit:

```bash
./tests/run-all.sh             # every suite, discovered — ~3 minutes
```

It discovers the suites, prints one line per suite, dumps the tail of anything that failed,
and exits non-zero with the names. Suites are **discovered, not listed**: CI used to
enumerate them by hand and the list drifted until eight of the 31 suites that existed — the
writer isolation modes, detect, hook latency, and all three handoff
suites — were never run by CI at all, while CI reported green. Any deliberate exclusion
lives in `SKIP` inside the runner with a reason, and prints on every run.

The three fastest signals, if you want them individually:

```bash
./tests/validate-skills.sh     # structural: frontmatter, names, length
./tests/test-portability.sh    # portability: bash 3.2 / BSD / macOS safe
./tests/smoke.sh               # behavior: hooks, lock, install, classifier
```

Set `ORCH_REQUIRE_DEPS=1` to make a missing dependency a failure instead of a skip — that
is what CI does, so a runner that lost `python3` cannot turn six guard suites into green
no-ops. The Codex CLI is not one of those dependencies: the live Codex probes skip when
no `codex` is on the PATH, and fail only when `CODEX_BIN` names one that does not work.

## What each one checks

### `validate-skills.sh` — structural validator

Verifies the static shape of every skill, command, and agent file. Catches typos and frontmatter drift before they reach users.

Checks per **skill** (`skills/<name>/SKILL.md`):
- Frontmatter has `name` + `description`
- Directory name matches `name:` field
- `description` starts with "Use when"
- File is ≤ 250 lines (cap)
- No 4+ consecutive ALL-CAPS words outside code fences
- Any `templates/<file>` references resolve to a real file

Checks per **command** (`commands/<name>.md`):
- Frontmatter `description` present
- Any backticked skill names match an existing skill directory

Checks per **agent** (`agents/<name>.md`):
- Filename matches `name:` field
- `description` present
- `model:` (if set) is one of `haiku | sonnet | opus | fable | inherit`, or a full model id

Output: `OK: 19 skills, 15 commands, 5 agents` on success. Otherwise lines starting with `FAIL:` and exit 1.

### `test-portability.sh` — shell portability scanner

Static scan of every shell script and command body. Flags constructs that work on Linux+GNU but break on macOS (default bash 3.2 + BSD coreutils).

Hard fails on:
- `mapfile` / `readarray` (bash 4+ only)
- `declare -A` (associative arrays; bash 4+)
- `grep -P` (PCRE; GNU-only)
- `date -d` (GNU-only date arithmetic)
- `readlink -f` (GNU-only canonical path)
- `${VAR:+$'\n'...}` (the bash 3.2 quote-expansion bug we hit in round 3)
- Commands that use `shasum` without a `sha1sum`/`cksum` fallback

Warns (doesn't fail) on:
- `sed -i` usage — BSD requires `sed -i ''` with empty arg; check it's gated by a `sed --version` probe
- Hardcoded `~/.llm-orchestrator` paths — should be `${ORCH_HOME:-$HOME/.llm-orchestrator}`

Output: 7 checks pass on success, warnings listed informationally.

### `smoke.sh` — behavior smoke test

Exercises everything that can be tested without a live Claude Code session. Bash 3.2 compatible; runs in ~90 seconds.

Six sections:

1. **Structural** — delegates to `install.sh --check` and `validate-skills.sh`.
2. **Hooks** — runs each hook with realistic inputs:
   - SessionStart → valid JSON, loads the using-orchestrator meta-skill body; finishes on its own when its input is a terminal
   - UserPromptSubmit → valid JSON, reminder mentions the protocol
   - PreToolUse guard → blocks `--no-verify` (exit 2), allows clean commits (exit 0)
   - SubagentStop → accepts both markdown and JSONL transcripts with a `Status:` block, warns (exit 0) when missing
   - SessionStart → prunes `memory/.trash/` older than retention on `startup` only, never in a dry run; the Stop hook does not
3. **Portable lock** — sources `scripts/lib/orch-lock.sh`, runs 10 concurrent writers, expects 10 lines; tests `append_line` for shell-injection safety. The writers get a long lock wait, so a busy machine slows the check instead of failing it.
4. **Classifier** — runs the `/remember` section classifier on 10 canonical facts (`pnpm not npm` → Conventions; `Sara owns auth` → People; `we picked tRPC over GraphQL` → Decisions; etc.). Each fact must land in the expected section.
5. **--copy install** — runs `install.sh --copy` against a fresh git project, verifies every required file landed (`scripts/lib/orch-lock.sh`, `settings.json`, `output-styles/`, `concise-agent-protocol.md`, etc.), checks the generated `settings.json` is valid JSON, checks `hooks.json` paths are absolute, re-runs SessionStart from the copied install.
6. **Documentation** — no stale `OrchestraKit`/`OK_` identifiers remain, README has the Quick Start block, no auto-loading `.mcp.json` is present (only `.mcp.json.example`).

Flags:
- `--quiet` — only print failures and the summary line.
- `--section <name>` — run a single section (one of `structural | hooks | lock | classifier | install | docs`).

Output: per-check `✓` or `✗`, then a summary line. Exit 0 if all green, 1 if any fails.

## What these tests do NOT cover

These scripts catch every bug we can find without involving Claude Code itself. They do **not** verify:

- That Claude Code actually loads the plugin via `/plugin install`
- That the meta-skill body the agent receives produces the right behavior (e.g., agent replies in shape blocks)
- That subagent dispatches actually return well-formed Status blocks
- End-to-end orchestration across `/plan → /dispatch → /review → /verify → /finish`
- Memory loading inside a real session
- The statusline rendering inside the Claude Code UI

For those, install the plugin (`./scripts/install.sh --link` then `/plugin install llm-orchestrator` in a Claude Code session) and use it on a real task. The README's Quick Start has the full flow.

## When to add a new test

Add a check to `smoke.sh` when:
- A bug reaches production (or a reviewer) — add a check that would have caught it.
- A new hook, script, or behavior ships — add a section.
- Output format changes (e.g., a new Status enum value, a new section in memory files).

Add to `validate-skills.sh` when:
- A new skill/command/agent convention is enforced (e.g., a required body section).

Add to `test-portability.sh` when:
- You discover another GNU/Linux-only construct that the team's reviewers caught.

## The full suite

`./tests/run-all.sh` runs all of these. `tests/smoke.sh` runs the structural checks and
shells out to several of them, but not `test-hook-latency.sh`: a timing check run twice
on a busy machine measures the machine. Each suite is also runnable on its own, and every
one exits non-zero on failure.

| Suite | Covers |
|---|---|
| `validate-skills.sh` | skill/command/agent frontmatter, length cap, reference resolution |
| `test-review.sh` (runs `test-review.py`) | `scripts/lib/orch-review.py`, one case per rule in `docs/specs/review-design.md`, with fake `claude` and `codex` programs standing in for `/code-review`, `codex review`, the prover, the refuter, the runner and `codex sandbox`: provider choice with one or both CLIs, the exact flags, both reply parsers, the sandbox proof from the kept transcript and its exact-id deletion, the rank floors, a mild finding never giving `READY`, a drop only through the script's own check on a fresh copy, dropouts never replaced, a write to the real checkout gives `INCOMPLETE` |
| `test-install.sh` | the installer's claims are true: `--copy` rewrites every hook command to an absolute existing path (positive property, independently asserted) and fails closed; `--check` fails on deleted/corrupted shipped files; docs wire every hook; no dead permission rules |
| `test-portability.sh` | GNU-only constructs that break on macOS bash 3.2 / BSD tools |
| `test-protocol-hooks.sh`, `test-protocol-drift.sh` | reply shapes, Status blocks, single-sourcing of the per-turn reminder |
| `test-verify-gate.sh` | what the Stop completion check warns about, and the prose it must stay out of |
| `test-codex-verify-gate.sh` | the Codex twin: the same question asked of a Codex rollout, answered to the agent once and never to the person |
| `test-install-global.sh` | `--global` and `--codex` under a temporary HOME: the block, the removal of what an earlier `--codex` wrote, the plugin's Stop command run for real, and (with `CODEX_BIN` set) a real plugin install listed by Codex |
| `test-guard-no-verify.sh`, `test-destructive-git-guard.sh` | the two PreToolUse guards — both fail-open and false-positive directions |
| `test-worktree-materialize.sh`, `test-worktree-integrate.sh`, `test-writer-isolation-modes.sh` | worktree lifecycle and the writer-isolation mode contract |
| `test-research-classifier.sh`, `test-research-brief.sh` | the classifier's curated examples, the brief contract and research-cache pruning |
| `test-detect.sh`, `test-lib-resolution.sh`, `test-hook-latency.sh` | toolchain detection, lib lookup, per-hook latency budget |
| `test-eval-cases.sh` | every `claude plugin eval` case matches the case schema, fails on its bare scaffold, and passes on its reference solution |
| `test-review-compare.sh` | every planted review defect fails its held-out check but passes the committed tests, the comparison scores replies with the review script's own parsers, and the scorer counts a dry run with fake reviewers correctly |
| `handoff/smoke-handoff.sh`, `handoff/test-precompact.sh`, `handoff/test-token-floor.sh` | handoff artifact lifecycle, pre-compaction capture, token floor |
| `handoff/test-new-session.sh` | a brand-new session is pointed at the project's handoff note and its open lanes; compact, clear, resume and fork are not |

**Isolation is a hard requirement for new suites.** Use `mktemp -d` for both the
scratch dir and `ORCH_HOME`, and clean up with a `trap`. Suites used to share
fixed `/tmp` paths, so two concurrent runs deleted each other's fixtures
mid-suite and one suite failed intermittently — a flake that reads
exactly like a real bug and costs a day.

## CI integration

`.github/workflows/ci.yml` has two steps: a `node --check` on the brainstorming server, and
`bash tests/run-all.sh`. It used to have twenty-three, one per suite, and that enumeration
is what drifted — adding the eight missing suites would have fixed the gap and left the
mechanism that made it, so the enumeration is gone instead. Adding a test file is now
enough to have CI run it.

CI sets `ORCH_REQUIRE_DEPS=1`, and relaxes the hook latency budget to 800ms/1800ms
(from 500/1200): those budgets are calibrated on a dedicated laptop, and a shared 2-vCPU
runner measures the runner. The looser bound still catches the failure that matters — an
unbounded hook is seconds, not tens of milliseconds.

CI runs on Linux; several defects in this area were BSD-vs-GNU differences that passed
silently on one platform, so run the suite locally on macOS too.

Evals are not part of CI and never will be: they make paid API calls. See
[`evals/README.md`](evals/README.md). What *is* in CI is the free part: `test-eval-cases.sh`
(every case is red before the agent runs and can pass) and `test-review-compare.sh` (every
planted defect is real, and the scorer counts correctly).
