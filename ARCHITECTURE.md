# Architecture

How LLM Orchestrator works, for contributors. For installing and using it, start with the [`README.md`](./README.md); for a worked example, see [`examples/walkthrough.md`](./examples/walkthrough.md).

The plugin is folder-shaped: no runtime, no daemon, no compiled binary. It is Markdown, JSON, small shell and Python scripts, and a few plain-text files in the user's home directory. Code review (Layer 6) is one Python script, `scripts/lib/orch-review.py`, that runs on both Claude Code and Codex. The skills, commands and agent prompts are portable to any tool that reads Markdown; the hooks are Claude Code's, except the three Codex gets through `.codex-plugin/plugin.json` (the cadence file guard, the completion check and scratch cleanup) — see [Why this shape](#why-this-shape).

Part one, **Ten layers**, walks through what each piece does and which failure it answers. Part two, **Component contract**, is the reference: file shapes, frontmatter rules, hook profiles, data flow.

---

## Ten layers

Each solves one of the failure modes that single-agent AI tooling exhibits on real multi-step work.

### Layer 1 — Memory (defers to native, classifies on write)

User-curated project facts live in **your project's `CLAUDE.md`** — Claude Code's native memory. The plugin adds the write side: `/llm-orchestrator:remember Dana owns the billing service` classifies the fact (Conventions / Decisions / People / Notes) and appends it under the right `## Section`, and `/llm-orchestrator:forget` soft-deletes matching lines so accidents are recoverable. Writes take a portable file lock: a lock folder made with the mkdir system call (through perl when it is installed, not the `mkdir` program, which on Ubuntu 26.04 can tell two writers "done").

Plugin-internal state is described under [Memory](#memory) in the component contract. For cross-session continuity, use Claude Code's native `claude --continue` or `/resume`.

### Layer 2 — Workflow scaffolding (skills + commands)

Every task category has a defined workflow that produces a durable artifact:

| You ask for...           | Workflow                            | Artifact written                    |
|--------------------------|-------------------------------------|--------------------------------------|
| An open-ended feature    | `brainstorming` skill               | `docs/llm-orchestrator/specs/...md`  |
| Visual brainstorming     | `brainstorming` skill (visual companion) | browser mockups + `docs/llm-orchestrator/specs/...md` |
| Implementation of a spec | `writing-plans` skill               | `docs/llm-orchestrator/plans/...md`  |
| Spec/plan review (inline self-review; subagent escalation for high-stakes) | `brainstorming` / `writing-plans` review step | issues fixed before implementation begins |
| A bug fix                | `systematic-debugging` skill        | failing test + minimal fix           |
| A code review            | `requesting-code-review` skill      | `review.json` in a run directory outside the repository |

The spec file gets read by `/llm-orchestrator:plan` (which produces the plan file), the plan file gets read by `/llm-orchestrator:dispatch` (which executes it), and the plan file's checkboxes track state across `/clear`.

18 first-party skills today, capped at ~40 by design — past that, discoverability collapses. Published skill-library research also reports that selection accuracy drops sharply once trigger descriptions become semantically confusable, so the binding constraint is distinct triggers, not the raw count.

### Layer 3 — State machine for multi-step work

The `executing-plans` skill walks a plan task-by-task. The plan file's checkboxes are the only task state: `### 1. Implement nowIso() with TDD  - [ ]` flips to `- [x]` as each task completes. They survive `/clear` and `/exit`.

If you `/clear` mid-orchestration, the next session reads the plan file, counts checked boxes, and knows exactly where to resume.

Above the plan sits the landing discipline for a project with many tickets (`skills/finishing-a-branch/references/landing-rules.md`): each ticket branch built on main or on the open branch it depends on (`Requires landed:` in the plan header names it), one whole-branch review per landing, then rounds of one fix wave and one scoped re-review while each finds new reproduced defects (a round with none is a stall that is adjudicated, never a landing over a reproduced defect), a READY verdict landed in the same session, main merged into the agent's own open branches, bottom up, at each landing, and a serious finding the prover could not reproduce recorded as a `follow-up` instead of another round. The session-start hook prints the landing board (unmerged branches, their names, the oldest one's age) so a session opens knowing what is waiting. The spec is `docs/specs/landing-discipline.md`; the failure it answers is in `docs/llm-orchestrator/research/2026-10-13-long-running-projects-brief.md`.

### Layer 4 — Parallel dispatch when work allows it

When multiple tasks are truly independent (no shared files, no order dependency), the controller dispatches them in **one batch** of parallel implementers. Three implementers running concurrently complete in roughly the time of one. The `dispatching-parallel-agents` skill encodes the routing logic.

**The isolation invariant.** No two agents ever write the same file concurrently, and writers never share a tree *undeclared* — concurrent writes to one checkout race and clobber each other (a parallel agent that ran `git stash` on the shared tree once silently discarded in-flight work; `git stash` internally runs `git reset --hard`). So parallelism is allowed in exactly three safe shapes: (1) **read-only fan-out** — reviewers, explorers, researchers only read and report, safe to run together on the shared checkout; (2) **isolated writers** — each parallel implementer runs in its own git worktree (separate dir + branch), and the controller merges the branches back **sequentially** after review; (3) **declared shared-checkout writers** — only when the project rules out worktrees, concurrent writers share the checkout under an explicit envelope declaration (`shared checkout; controller-partitioned file ownership`) with pairwise-disjoint exclusive file lists, a stated writer cap, no git mutation by writers, and no locks or hold-markers of any kind — the file list, not a mutex, is the ownership boundary. (Shapes 1 and 2 carry mechanical backstops; shape 3 does not — `git add`/`commit` and a cross-partition `Edit` are unguarded there, which is why it is admissible only under an explicit owner ruling that rules out worktrees.) Two backstops enforce this beyond the prose: the read-only agent prompts forbid mutating git, and a `PreToolUse/Bash` guard (`scripts/hooks/guard-destructive-git.sh`) blocks working-tree-destroying commands for the controller and every subagent — `stash` save forms, `reset --hard/--keep/--merge`, `clean -f`, `checkout`/`switch` (branch switch *and* path discard), `restore` (worktree), `git rm -f`, `branch -D`, `worktree remove --force`, and `rm -rf` of `.git`/`.worktrees`. It normalizes git's global options (`-C <dir>`, `--git-dir=`, `-c k=v`) before matching, so `git -C /repo reset --hard` cannot slip past. Overridable only via `ORCH_ALLOW_DESTRUCTIVE_GIT=1` in the hook's own environment (an inline prefix in the scanned command does not disarm it). **Context-scoped:** the worktree-local commands (`stash`/`reset --hard`/`clean`/`checkout`/`restore`/`git rm`) are *allowed* when the command runs inside one of our isolated worktrees (detected fail-closed via `$PWD/.git` being a file + an `.orch-worktree` marker), so agents can freely test on a clean tree there — but they stay blocked on the shared main checkout, and a directory-retargeting form (`git -C`, `cd`, `env -C`, an interpreter) refuses the relaxation. The reach-beyond commands (`branch -D`, `worktree remove --force`, `rm -rf .git/.worktrees`, `stash drop/clear`) are blocked everywhere. The guard is the backstop; the primary control is structural — parallel writers run in **separate worktree directories**, so their file writes physically cannot collide, and the implementer agent fails closed (`BLOCKED`) if dispatched as a writer with neither a worktree path nor an explicit shared-checkout declaration in its envelope.

**Merge-back (the join half).** Splitting safely is only half of orchestration; the value is the recombined result. `scripts/orch-worktree-integrate.sh` is the symmetric partner to materialize, and since v0.6 it runs a **speculative merge queue** by default — the discipline Zuul and GitHub merge queues use: all N branches are merged sequentially onto a throwaway integration branch in an isolated worktree, and the detected suite runs **once** against the combined tip. Green tip → the base fast-forwards to it atomically (N branches land for one suite run instead of N). Red tip → the engine first re-tests the *base* state inside the same worktree (a suite red for environmental reasons — untracked deps — must not eject an innocent branch; that case falls back to the serial engine), then bisects the merge points for the longest explicitly-tested-green prefix, lands exactly that, ejects the first failing branch (kept on the integration branch for inspection), and reports the rest `Pending` with a `Re-run:` line. The safety invariant is *stronger* than the old serial engine's: the base's only mutation is ever a `--ff-only` move to a suite-green SHA — it never holds an untested or half-merged commit. `--serial` keeps the original engine (merge → test → merge → test, failed merge left on base for inspection). Both modes abort conflicts cleanly, stop on empty branches (a BLOCKED writer that produced nothing must not silently "pass"), release registry claims, and remove merged worktrees.

When tasks are dependent or touch shared files — or the writers cannot be isolated — the controller falls back to sequential dispatch, with a review after each sensitive or Full task (safe by construction: one writer on the tree at a time). A single plan can mix both — independent tasks go in an isolated-worktree parallel group; dependent ones become sequential. The controller routes automatically.

**Lanes (longer work than one session holds).** For a project with many tickets, `skills/lanes` runs each ticket as a background Claude Code session (`claude --bg`) in its own worktree, made by the same materialize engine under the constant owner id `lanes`. One lead session, named `lead`, adds tasks, starts lanes, reads each lane's card (its pull request body), lands one at a time, and runs `orch-lane.sh done`. `scripts/orch-lane.sh` keeps a ledger of one small file per task outside Git, so a fresh lead resumes with `orch-lane.sh takeover` and `orch-lane.sh status` and no handoff document; the ledger records which session is the lead, and an earlier one is told at `status` to act on nothing. A lane that meets its account's usage limit marks itself `at-limit` through a `StopFailure` hook in its settings (`templates/lane-settings.json`, with the project's `.llm-orchestrator/lane-settings.json` merged over it), and `orch-lane.sh restart` starts a fresh session on the same worktree, on the account a project script named in `ORCH_LANE_ENV` chooses; the hook does that restart itself when another account is offered. The lead's own settings (`templates/lead-settings.json`, written by `orch-lane.sh lead-settings`) carry a `StopFailure` hook that restarts a stalled lead, and a lane handing in starts a new lead if the recorded one is gone. Design: `docs/specs/lanes.md`.

### Layer 5 — Autonomous blocker recovery

When a subagent returns `Status: BLOCKED`, the controller reads the `Need:` line and routes through a 5-branch recovery tree **before** interrupting you:

```
BLOCKED: Need: <X>
   ├── Branch 1 (Missing context) ──→ RESUME the same agent via SendMessage (by agentId)
   ├── Branch 2 (Waiting on sibling task) ──→ dispatch sibling, paste output, re-dispatch fresh
   ├── Branch 3 (Task too large/ambiguous) ──→ decompose into 2-3 subtasks
   ├── Branch 4 (Model can't reason about it) ──→ re-dispatch with stronger model
   └── Branch 5 (Genuinely needs the user) ──→ STOP — ask one specific question
```

Branches 1–4 happen invisibly. You only ever see branch 5 — the tree is designed so a blocker gets four autonomous resolution attempts before it costs the user attention.

Branch 1 (and `NEEDS_CONTEXT`) is a **resume, not a redo**: the controller sends the missing context to the blocked agent's `agentId` via `SendMessage`, and the agent continues with its full working context — the files it already read, the exact point it stopped — instead of a cold re-dispatch that re-derives everything (redo-from-zero is itself the step-repetition failure mode, MAST FM-1.3). Resume is scoped narrowly on purpose: branch 4 *cannot* resume (SendMessage has no model parameter), and branches 2–3 re-dispatch fresh because the ground truth of the task changed. The `PARTIAL` status (a fired `Stop if:` with `Progress:`/`Remaining:`) routes the same way — resume with unblocking guidance by default, fresh dispatch with the progress pasted when the transcript shows a retry storm.

### Layer 6 — Code review by one script

`scripts/lib/orch-review.py` runs every review step in a fixed order and decides the verdict last, from files it wrote in the run directory. The agent starts it once (`run --detach`, then `wait` until it finishes), so no step can be skipped. The full rules are in `docs/specs/review-design.md`.

The reviewers are the built-in ones: Claude Code's `/code-review` and `codex review`. A comparison on changes with planted defects ([`docs/MEASUREMENTS.md`](./docs/MEASUREMENTS.md)) found that the plugin's own reviewers found no more than either built-in and took longer; what they added was proof and a blocking decision. So the built-ins find, and the script proves, decides and records.

- **Standard** runs one reviewer, from the provider that did not write the change when its CLI is installed (`codex review` on Claude Code, `/code-review` on Codex), otherwise the writer's own, recorded as `same_provider`.
- **Full** runs one `/code-review` and one `codex review`. With only one CLI installed, that provider's reviewer runs twice, each in its own copy and session, neither seeing the other's reply; `same_provider` is recorded and the verdict line says both reviews came from one provider. When every reviewer and prover finished and a serious or catastrophic finding remains, a refuter judges those findings.
- **Security** is a lens added to the reviewers' instruction when the diff matches `ORCH_SIG_SECURITY_DIFF` in `scripts/lib/orch-signals.sh`. There is no separate security reviewer.

Each reviewer, prover, runner, experiment and refuter gets a fresh disposable clone (the `clone` kind in `scripts/lib/orch-task-resources.py`) whose HEAD is the merge-base, so the whole change, committed or not, is its uncommitted change; the spec sits in the clone's `.git/orch-review/spec.md`. The script records a fingerprint of the real checkout (a tree id of every tracked and untracked, non-ignored file) before and after, and the review is `INCOMPLETE` if it changed.

The script proves what each built-in ran on. `/code-review` runs with `--restricted` (not `--safe-mode`, under which the disk guard passed in `--settings` would not run; the `init` event must list only built-in plugins), no MCP servers, a named session and Claude Code's Bash sandbox; its subagent's tool calls are only in the kept session transcript, so the script reads it there (a `sandbox_instructions` attachment that denies the run directory and allows the copy, and a first Bash call that proves the sandbox refuses a write outside the copy), checks every `modelUsage` key is in the `opus` family, then deletes that session by its exact id. `codex review` runs read-only with MCP servers, apps and plugins off; the script finds the review's own rollout among the conversations its log names and checks the served model, effort `high`, the `read-only` sandbox, the instruction as a developer message, and that no MCP tool ran. A reply the script cannot parse, like any failed check, is a dropout, and its parseable findings stay listed; zero findings count only when a tool call of the reviewer named a changed file or showed its diff.

A prover (`references/prover.md`, on Claude when installed, else Codex) ranks each finding by the harm ranking and writes a failing command and a patch, or says why no command can show it; it cannot drop or add a finding. The script then applies fixed floors: a defect or spec gap is at least serious, and so is test tampering unless tests may change; only a test gap, scope creep or style note may be mild, and only with a reason; a test gap with no failing command is mild; a `codex review` priority 0 or 1 finding is at least serious. The script runs the command, applies the patch and runs the command again in `codex sandbox -P :workspace -C <copy> --` (or, with Claude only, in a sandboxed Claude runner that runs each command inside a small timeout wrapper the script wrote, and whose receipts it reads from the stream), and records each run as a receipt ([arXiv:2603.00539](https://arxiv.org/abs/2603.00539)). A reviewer finding never becomes a note: a mild one keeps the verdict at `READY-WITH-FIXES` at most. The refuter may drop a finding only by quoting the reviewer's failure scenario (at least four of the reviewer's words) and giving a drop command that the script itself runs on a fresh unpatched copy, and never one the experiment reproduced or one marked `not_runnable`. Every launch and experiment starts with a reduced environment that leaves out cloud credentials and tokens. The run directory must be outside the repository and outside every temporary directory, because the sandboxes can write there.

The verdict is `INCOMPLETE` when anything the review needs is missing (a failed preflight, a reviewer, prover or runner dropout, a served model outside the requested one, a prover result missing, an unjudged finding); otherwise `NOT-READY` when a finding blocks, `READY-WITH-FIXES` when only mild findings remain, and `READY` otherwise. A dropout is never replaced by another provider or model. Every run appends a row naming its reviewers, without claim text or code, to `${XDG_STATE_HOME:-~/.local/state}/llm-orchestrator/review-outcomes.jsonl`, and `orch-review.py record` adds what happened to each finding (fixed, refuted, settled, follow-up, dropped or ignored). The reviewers' instruction tells them to report only a wrong result, a departure from the spec or a failure of the design question, and not to reopen a decision the spec lists under `## Settled` without a new argument against its reason; `settled` quotes one whole entry of that section, and `record` refuses `settled` and `refuted` alike for a reproduced, catastrophic or unranked finding, which is fixed or ignored by the person. A review whose surviving findings are all mild, or whose blocking findings are all refuted, settled, follow-up or dropped, is the last one: the agent handles them, runs the checks, reads the diff, records, and lands; mild findings never start another round. A serious or catastrophic finding with neither a reproduction nor a realistic trigger is recorded `dropped` (`skills/requesting-code-review/references/realistic-findings.md`, which every reviewer, prover and refuter prompt carries), and after two rounds that still fail on the same change the writer takes a prior-art approach or the change is reported blocked.

**Disk safety** ([`docs/specs/disk-guard.md`](./docs/specs/disk-guard.md)). On 2026-10-28 a reviewer copied a folder into itself in Claude Code's shared temporary folder and filled the disk in twelve minutes. Four things now stop that. Every Claude launch gets the `PreToolUse/Bash` disk guard (`scripts/hooks/guard-disk-writes.sh`) in its `--settings`; it is not in `hooks/hooks.json`, so ordinary sessions and their subagents do not run it. It reads the command as flat text and refuses a closed list: any mention of `$TMPDIR`, `/tmp`, `mktemp` or `claude-<digits>` outside the session's own folder, a recursive copy whose paths are not spelled out or whose destination is inside a source, a `tar | tar` pipeline, and an over-long command holding either; anything else runs, bounded by the watchdog, and a launch runs it from a copy in the run directory that the launch can neither read nor write. Every prompt starts with one rule: work only in the copy, and never copy it into `$TMPDIR`, `/tmp` or a parent folder; each Codex launch and experiment gets `TMPDIR` in its own folder inside the run directory. `run` and `orch-control.py launch` refuse to start with less than 5 GiB free, and a watchdog checks every 10 seconds, killing every process group the run started below 2 GiB free or past a 10 GiB run directory, which makes the run `INCOMPLETE` and names the path that grew. A run removes its copies at the end (a run whose own steps failed keeps them for inspection), and each launch first sweeps review sandboxes over a day idle whose run holds no lock, through the task-resource manager's ownership checks; `orch-control.py capacity status` reports the scratch size.

The script cannot ask the person anything while it runs, and it does not fix the change; fixing stays with the agent (`receiving-code-review`).

### Layer 7 — Evidence-based completion

Every claim of "done" includes the actual command output that proves it. A `Changed:` block without a `Verify:` line is incomplete:

```
Changed:
- src/users.ts:42 — guard against undefined session
- src/users.test.ts — new test: guest with no session
Verify:
- pnpm test → 142 passed (was 141 + 1 failing)
```

The sharp question for any completion check is: **does the model sit between the check and the verdict?** Here it does not. One hook, `scripts/hooks/orch-verify-gate.sh` (on `Stop` and `SubagentStop`), reads the transcript the harness already writes and asks one thing: the reply is labelled `Verification: PASS` — did a check actually run and succeed in this turn? If not, it hands the model one note as `additionalContext`; nothing is printed for the person. On `SubagentStop` the reply is the report the subagent sent its caller, read by `scripts/lib/orch-subagent-report.py` (in auto mode the `SubagentHandback` message), and the commands are read from the subagent's own transcript. Nothing is cited by the model, nothing is appended to its tool output, and a passing run from an earlier turn does not carry over.

Two rules shape it, both learned the hard way:

- **It reads the label, never the prose.** Only an explicit `Verification: PASS` line counts — something the agent deliberately writes. The version before it searched the whole reply for phrases like "tests pass", so an audit *quoting* a passing result was treated as claiming one, and the reply got blocked.
- **It warns; it never blocks.** Warning and blocking scored the same when compared ([`docs/MEASUREMENTS.md`](./docs/MEASUREMENTS.md)). A warning costs one note the model reads. A block costs the whole answer twice, in the terminal and in the context window.

A turn begins at the last thing the person actually typed, so tool results and hook output cannot be mistaken for a new turn. A command counts as a check when the harness itself wrote a finished, non-error result for it — a failed one, an unfinished one and a background launch are ignored — and the command has to run a test runner (`pytest`, `npm test`, `go test`, `make test`, a script under `tests/`, and so on). The command is split into words (quotes kept together; operators end a segment; redirections, `#` comments and heredoc bodies are dropped) and each segment is read from the left: leading `VAR=value`, `env`, `time`, `timeout N` and `cd dir`, with their options, are skipped; then one of a short list of wrappers up to its first `--` (`aws-vault exec`, `doppler run`, `op run`, `dotenvx run`, `infisical run`, `mise exec`); then a package manager or runner front such as `npx`, `pnpm`, `yarn` or `uv run` with the options it is known to take; and the next word, by its last path part, must be a known runner, some with a target among their later words (`make -C app test`). A runner asked only to print, plan, list or skip (`make -n test`, `cargo test --no-run`, `pytest --markers`) does not count. So `.ve/bin/pytest`, `/usr/bin/make test` and `pnpm --filter web vitest run` count, and `pnpm -w add -D vitest`, `git diff -- tests/x.sh` and `aws-vault exec p -- echo -- pytest` do not. A command with a quote left open is not read as a check. The lists are data in one place, `scripts/lib/orch-completion-check.py`, and reading the command is linear in its length. When the project's `docs/llm-orchestrator/cadence.json` sets `runner.test_cmd`, a command in which its words appear where a segment's command starts counts too; an optional `.llm-orchestrator.json` also supplies exact custom check argv, independently of Cadence. Node's built-in `node --test` is recognized with its interpreter options. Without either configuration, only the built-in lists apply. An unlisted, unconfigured runner remains invisible to this classifier. The split only finds which program runs; it does not judge what the shell does with the result: `npm test &`, `false && npm test` and `|| true` get past it, which is the deliberate case the laws leave to the agent's honesty (`docs/specs/codex-completion-check.md` lists them).

The same check runs on Codex (`scripts/hooks/codex-verify-gate.sh` and `scripts/lib/codex-completion-check.py`), reading Codex's own session log with the same label rule, the same command rules and the same note. One difference, forced by the harness: Codex's Stop hook can only warn the person or send the agent back with a reason, so there the note is a single continuation to the agent, which also tells it to repeat its full answer (its reply becomes the final answer), and the person sees nothing. It stays quiet on that continuation, so it fires once per turn. It also stays quiet on a turn whose commands Codex did not record: in a thread with legacy history, commands run inside a code-mode `exec` script leave no record, so there a false PASS is not caught.

Honest boundary: this catches an invented or careless claim — the failure that actually happens. It cannot catch a model determined to fake a run, and it says nothing about whether the command was the *right* one or whether the suite covers the change.

Reinforced two more ways: in a cadence-enabled project a `UserPromptSubmit` hook injects a per-turn reminder of the rule, and the `verification-before-completion` skill fires when the agent is about to claim something works. Failed verifications open with `Found:` (the bug) and a debugging path — not `Changed:`. The team never pretends.

### Layer 8 — Pre-spec verification

Before `brainstorming` writes a spec or `writing-plans` writes a plan, the controller dispatches `orch-researcher` (Opus) to verify the planned approach against current docs and on-disk state. The researcher returns one of four outcomes: `VERIFIED`, `CONTRADICTED` (halts the workflow until the spec is revised), `COULDN'T_VERIFY` (annotates the spec), or `NOT_APPLICABLE`. The classifier in front of it is biased toward `SKIP` — most tasks don't trigger research.

### Layer 9 — Context-aware handoff

**What it does.** On a long task the context window fills up, and Claude Code compacts the conversation — summarizing older history to free space. The summary is lossy: in-flight detail (which files were mid-edit, exact test counts, the verification baseline) can drop out. This layer carries that detail across the gap. The agent writes a short handoff note while the detail is still in context, and a post-compaction reminder tells the next turn to read it back.

The handoff note is a short file — `docs/llm-orchestrator/handoffs/<date>-<slug>.md`, or in a cadence-enabled project a `handoff.md` in the task's scratch folder outside the repository — a few plain bullets: what's done, what's next, the verify command and its result. One per task, overwritten in place as work progresses. Three triggers write it: (1) **stage boundary** (preferred) — the agent writes at a clean seam, e.g. after a green test run or between batches; (2) **handoff-nudge hook** (`scripts/hooks/orch-handoff-nudge.sh`, `UserPromptSubmit`) — when token usage first crosses `ORCH_CONTEXT_HANDOFF_TOKENS` (default 950000) it reminds the agent once to write the note; (3) **`/llm-orchestrator:handoff`** — manual. The note references plan-file checkboxes rather than copying them, so a fresh controller orients in one read.

After compaction, `session-start.sh` injects a short recovery note pointing to the newest handoff artifact. It tells the next turn to re-read that note, treat the summary as lossy, reconcile against the plan-file checkboxes (authoritative), re-verify if the baseline looks stale, and stop if all tasks are checked.

### Layer 10 — The cadence and the lock

**The failure mode.** A review process that lives in prose drifts: the stage that costs the most gets skipped first, a reviewer that finds nothing is read as a clean bill, and the sentence that says a stage is mandatory is one edit away from saying it is optional. Nothing in the harness notices either the skip or the edit.

**The mechanism.** A project opts in by running `/llm-orchestrator:cadence-init`, which writes `docs/llm-orchestrator/cadence.json` (the switch and the project's runner grammar), the laws, a marked `ORCH:LAWS` pointer block into `AGENTS.md` and `CLAUDE.md`, the native deny rules, the git layer, and then arms the lock. The project runs `workflow: proportional` (a missing or different `workflow` is an error: the check script, the init, the detector and the per-turn, subagent and handoff hooks all name it in one shared line, which says the fix goes through a ruling once the project is armed; no hook falls back to acting as if there were no cadence), and from then on every change to production code or tests takes one of three paths by risk: Simple is direct work, Standard adds one independent reviewer, Full adds a reviewed spec and two blind reviewers. A writer may run the checks itself, but it cannot supply the independent review. The project's own laws win over the default.

The review itself is `orch-review.py` (Layer 6): on Full it runs the refuter when a serious or catastrophic finding remains after the prover, and a missing or incomplete review gives `INCOMPLETE`, never a pass.

The gate script (`skills/cadence/scripts/orch-cadence-gate.sh`) makes its own throwaway copy of the tree, reverts each changed production file and requires the suite to go red; it never mutates the directory it is pointed at. The git gate (`orch-cadence-check.sh`) checks something narrower: that the policy files are intact and that any amendment carries a ruling. That is all it proves — not that tests ran, not that a reviewer read anything. A reply saying `Verification: PASS` is a claim, not evidence.

**Task scratch.** `scripts/lib/orch-task-resources.py` owns the scratch directories, file copies, worktrees and disposable clones a task uses, outside the repo. It deletes a clone only when the clone holds no ref, stash, commit or worktree beyond those it had when made. A consumer takes a lease before touching scratch and states, on release, that it and its children have stopped. The Stop hook (`scripts/hooks/orch-task-cleanup.sh`) may only retry cleanup of tasks already marked finished — age, process id, or a confident-sounding final message never count as "done". Finished records are kept seven days; unfinished ones are kept indefinitely.

The lock over all of it is two layers: the native `Edit(...)` deny rules and the `commit-msg` git hook; the session-start line, the end-of-turn verdict and `--audit` in CI report rather than prevent. The user-facing account, with what the lock cannot stop, is `docs/cadence.md` ("The lock's two layers"). The cadence hooks (the session-start line, the cadence Stop verdict, and on Codex the file guard) are inert in a project without an enabled `cadence.json`; the completion check and the task-scratch cleanup are ordinary plugin hooks that run everywhere.

**Files.** `skills/cadence/SKILL.md` and `skills/cadence/CADENCE.md` (the text), `skills/cadence/references/*` (the templates the init renders), `skills/cadence/scripts/{orch-cadence-gate.sh,orch-cadence-check.sh,cadence-detect.sh,cadence-init.sh,cadence-ruling.sh}`, `commands/cadence-init.md`, `scripts/hooks/{session-start.sh,orch-task-cleanup.sh}`, `scripts/lib/orch-task-resources.py`, `templates/cadence-global-block.md`, and in the opted-in project `docs/llm-orchestrator/{LAWS.md,cadence.json,LOCK.sha256}` plus `.githooks/{commit-msg,orch-cadence-check.sh}`. On Codex, `scripts/hooks/codex-cadence-adapter.sh` (with `scripts/lib/codex-cadence-read-command.py`) stands in for the deny rules, `scripts/hooks/codex-verify-gate.sh` for the completion check, `.codex-plugin/plugin.json` registers both and the cleanup when installed with `codex plugin add`, and `scripts/install.sh --codex` renders only the instructions block; `docs/codex.md` is the user-facing page.

**Amendment path.** `skills/cadence/scripts/cadence-ruling.sh <patch> "<wording>"`, run by the person in their own terminal: it refuses a patch outside the lock set (sources of renames and deletions included), a change outside a marked section, or one that no longer applies, refuses when an agent-session variable is set, reads a typed confirmation from `/dev/tty`, applies the patch, re-records the lock with `orch-cadence-check.sh --lock`, commits `Ruling <N>: <wording>` and runs `--audit HEAD`, undoing everything on failure or interruption. In an armed project `cadence-init` writes an upgrade ruling patch instead of touching protected files. `--lock` rewrites an existing lock only when a terminal is attached. An agent's shell has none; the known limit is stated in `docs/cadence.md` ("What the lock cannot stop"). The hooks themselves are ordinary hooks: `ORCH_DISABLED_HOOKS` and `ORCH_HOOK_PROFILE` name them like any other, except the Codex file guard. Not opting in is the fullest hatch there is.

### Models and effort

The agent roster and model pins are listed in `docs/anthropic-ecosystem.md` and `AGENTS.md`; the agent files are the source of truth, and `tests/validate-skills.sh` checks every pin.

Model and effort are separate. The model is what the agent can do; effort is
how much work it puts in (files read, tools used, steps taken), per Anthropic's
[guide to choosing a model and effort level](https://claude.com/blog/claude-model-and-effort-level-in-claude-code).
If an agent did not know enough, raise the model; if it did not try hard
enough, raise the effort.

A reviewer should be at least as capable as what it reviews. In
[arXiv:2606.21811](https://arxiv.org/abs/2606.21811) (v2, Table 1), untrained
small critics changed a coding agent's success rate by −3.6 to +8.2 points,
while a Claude Opus critic added about 18 points. The paper's own point is that
*trained* small critics can do well at lower cost; the plugin uses untrained
reviewers, so it keeps them at full capability.

**Effort** is set only for reviewers: `orch-spec-reviewer` has `effort: high`,
and `orch-review.py` starts `/code-review`, `codex review`, the prover and the
refuter at `high`. Every other agent uses the session's level (on Opus the
default is `medium`). More effort is not always better: one large study found
equal or lower accuracy with more reasoning in 21 of 36 settings
([arXiv:2510.11977](https://arxiv.org/abs/2510.11977)). A pinned level
overrides your session's level either way.

Effort is resolved in this order: `CLAUDE_CODE_EFFORT_LEVEL`, then the agent's
frontmatter, then the session level, then the model default. A level the model
does not support falls back to the highest one it does. The `Agent` tool takes
a `model` but not an `effort`, so a per-task effort needs its own CLI process,
which is what `orch-review.py` starts.

**Turn limits.** No agent has `maxTurns`. The read-only agents carried caps of
25 to 40 until 2026-11-30; across 62 runs the caps cut off 29, none of them
looping, and each cost a resume and a thinner report. `orch-implementer` never
had one, because a hard stop could leave its worktree lock held.

### Engineering features (cross-layer)

**Termination discipline (MAST-informed).** The MAST taxonomy ([arXiv:2503.13657](https://arxiv.org/abs/2503.13657), N=1642 traces) puts step repetition at 15.7% of multi-agent failures, unawareness of termination conditions at 12.4%, and premature termination at 6.2%. The plugin answers all three mechanically:

- *Termination contracts.* Every dispatched task carries `Done when:` (the observable end state — the only path to `DONE`) and `Stop if:` (the abort conditions — a fired one returns `PARTIAL` or `BLOCKED`, never more attempts). The plan template requires both per task; `writing-plans` enforces it; the templates paste them into every envelope. `subagent-stop.sh` then checks the shape of what came back: the report the subagent sent its caller. In auto mode that report is the `SubagentHandback` tool's message, read from the subagent's own transcript, because `last_assistant_message` then holds only the closing text ("Report delivered to caller."); otherwise it is `last_assistant_message`. `orch-researcher-validator.sh`, `orch-worktree-reaper.sh` and the completion check read the report the same way; the rules are in `scripts/lib/orch-subagent-report.py`. The strongest available check is an `agent`-type `Stop` hook that re-runs the suite itself: an agent cannot forge a run that happens after it stops. It is not shipped, because it costs a subagent every turn; a project that wants it adds a `type: "agent"` `Stop` hook to its own `.claude/settings.json` whose prompt runs the suite and returns `{"ok": false, "reason": ...}` on failure. (A `type: "prompt"` hook cannot do this: it is one model call with no tools.)
- *Retry-storm breaker.* `orch-retry-cap.sh` is ON by default (warn-only; `ORCH_RETRY_CAP=0` disables, `ORCH_STRICT_RETRY=1` blocks). On `Stop` it fingerprints the controller's replies (3 near-identical in a row → stuck loop). On `SubagentStop` it scans the agent's own transcript for the same tool call with the same arguments executed ≥3 times consecutively — the step-repetition shape itself, keyed on `agent_id`.
- *Premature termination is failure.* A subagent that finishes with an empty final message used to pass silently; `subagent-stop.sh` now treats it as a failure signal. No agent carries a `maxTurns` cap (on the implementer one would strand its writer mutex), and a SubagentStop **reaper** (`orch-worktree-reaper.sh`) releases a mutex abandoned by a dead implementer — but only on *proof of ownership*: the worktree the agent's own CWD sits inside, or failing that, the single worktree named in a success-shaped report. A message naming TWO worktrees reaps nothing — a success return names a sibling's tree just as routinely as a BLOCKED one, and releasing a live sibling's mutex puts two writers in one tree. Anything unprovable is reported, not reaped — a live sibling's mutex must never be released — and the controller frees true leftovers by hand once all implementers finish. A regular *file* at a mutex path (repo root included) is reported as **protocol corruption**, never listed as held: it is an improvised hold-marker no successful `mkdir` claimed, so no writer owns it and the operator removes it by hand (`rm`).

Four further capabilities span multiple layers and are documented here rather than in a single layer:

**Toolchain-aware verification.** Before a `Verify:` line is written, `scripts/lib/orch-detect.sh` inspects the project root for manifest and config files (`package.json`, `pyproject.toml`, `Cargo.toml`, `go.mod`, `Makefile`) to identify the test runner and build tool. Node projects always map to `npm run <script>`; the package manager itself is not detected. The detected commands are used verbatim in `Verify:` lines. Results are cached under `~/.llm-orchestrator/toolchain/<hash>/config.md` and re-detected only when manifest content changes.

**Regression guard.** When a worktree is created (`using-git-worktrees` skill), `orch_regression_baseline` (`scripts/lib/orch-regression.sh`) runs the detected test suite and records the outcome to `~/.llm-orchestrator/toolchain/<hash>/baseline.<tree-hash>.md`. Before a branch is merged or a PR opened (`finishing-a-branch` skill), `orch_regression_check` re-runs the suite and compares against that baseline. If a previously-green test now fails, finishing is refused until the regression is fixed or the user explicitly overrides.

**Security review.** When the diff matches security-sensitive tokens (`ORCH_SIG_SECURITY_DIFF`: auth, crypto, payments, secrets, jwt, oauth, tls/ssl and similar), `orch-review.py` adds `skills/requesting-code-review/references/security-lens.md` to the reviewers' instruction: injection, missing auth checks, exposed secrets, crypto misuse, unsafe deserialization, SSRF/CSRF and sensitive data in logs.

**Design review.** Every reviewer instruction, and the prover's and refuter's prompts, carry `skills/requesting-code-review/references/design-simplicity.md`: Is this the simplest correct version? That file defines the design findings, each named with its simpler alternative and ranked by harm. The prover's `design-simplicity` kind carries a `simpler_alternative`; a design finding without one makes the review `INCOMPLETE`.

**Convention detection.** The shell function `orch_detect_conventions` reads manifest and config files to detect coding conventions — naming patterns, linter, formatter, test runner, indentation hints. It is an on-demand helper (e.g., to seed or audit `./CLAUDE.md`) rather than auto-injected into every dispatch. Conventions are sourced from `./CLAUDE.md`; implementers read the pasted `## Conventions` section in the `## Project conventions` slot of `templates/implementer-prompt.md`. Detection results are cached per-project in `~/.llm-orchestrator/toolchain/<hash>/config.md`. `/llm-orchestrator:remember` writes to `## Conventions` in CLAUDE.md.

**Architecture grounding (per-task, silent).** When brainstorming a non-trivial change on an existing codebase (skipped for greenfield projects and trivial edits), the brainstorming skill silently reads the recorded `## Decisions` and `## Conventions` sections of `./CLAUDE.md` and, on a cache hit from `orch_arch_cached "$PWD"`, the arch cache as well — then applies them as hard constraints on the spec. No questions are asked, no `orch-explorer` is dispatched, and no `/llm-orchestrator:remember` proposal is made during a task. Codebase study, the surfacing of decisions, and the proposal to record them happen once via `/llm-orchestrator:onboard` (see the paragraph below). On a cache miss, the brainstorming skill still applies whatever `## Decisions`/`## Conventions` exist in `./CLAUDE.md` silently, and at most emits one tip line suggesting the user run `/llm-orchestrator:onboard`.

The recorded `## Decisions` section of CLAUDE.md flows downstream to `templates/implementer-prompt.md` (the `## Decisions` slot, treated as hard constraints).

**`/llm-orchestrator:onboard` — one-time capture front-end.** `/llm-orchestrator:onboard` (`commands/onboard.md`) is the user-facing entry point for the architecture-grounding pipeline. It is designed to run once per project, before the first feature task. Steps: (1) idempotency check via `orch_arch_cached "$PWD"` (`scripts/lib/orch-arch.sh`) — if already onboarded, it prints a notice and exits immediately; (2) read-only study via `orch-explorer` to map the stack, data layer, module boundaries, error-handling, and key dependencies, plus `orch_detect_conventions` for coding conventions; (3) drafts `## Decisions` and `## Conventions` content; (4) single approval gate — shows the draft and asks once "Write this to `./CLAUDE.md`? (yes / no)" — no other questions; (5) on approval, appends to `./CLAUDE.md` via `append_under_section` (never overwrites existing content) and calls `orch_arch_record` to mark the project onboarded. All per-task work after `/llm-orchestrator:onboard` reads the recorded decisions silently through the normal architecture-grounding path; the user is not asked again.

---

## Component contract

How the pieces fit together at the file level.

### Skills

- File: `skills/<name>/SKILL.md`
- Frontmatter: `name` (matches the folder) and `description` (starts with `Use when`).
- Body: short Markdown, no required sections; most end with an `Output shape`. At most 250 lines, and each skill has a word ceiling.
- Linter: `tests/validate-skills.sh`. Authoring guide: `docs/skills-guide.md`.

### Commands

- File: `commands/<name>.md`
- Frontmatter: `description`.
- Body: a prompt the harness sends when the user types `/<name>`. References skills by name.

### Hooks

- File: `hooks/hooks.json` wires events → `scripts/hooks/<name>.sh`.
- Profiles via `ORCH_HOOK_PROFILE`:
  - `minimal` — bootstrap only: loads the `using-orchestrator` core at SessionStart (plus the Concise Agent Protocol's fixed response shapes in a cadence-enabled project).
  - `standard` (default) — adds UserPromptSubmit reminders (cadence-enabled projects only), the research gate and handoff nudge, the PreToolUse guards, SubagentStop validators + retry breaker + implementer mutex reaper, and at Stop the completion check, the retry breaker, task-scratch cleanup and retention pruning.
  - `strict` — the same hooks, with the shape checks blocking: a malformed or empty Status block and a retry storm both stop the turn. It implies `ORCH_STRICT_STATUS` and `ORCH_STRICT_RETRY`; either can be set to `0` to opt one check back out. The completion check never blocks in any profile (on Codex it takes the one route to the agent that harness offers); `minimal` turns it off along with the other per-turn hooks — see Layer 7 for why it warns.
- A hook that named the matching skills inline was measured and removed: it made results worse ([`docs/MEASUREMENTS.md`](./docs/MEASUREMENTS.md)).
- Disable individual hooks with `ORCH_DISABLED_HOOKS="hook-a,hook-b"`. Exceptions: `guard-destructive-git.sh` ignores both this list and the profile, so a data-loss guard never shares an off switch with style hooks (its only opt-out is `ORCH_ALLOW_DESTRUCTIVE_GIT=1`), and the Codex file guard has no opt-out. The cadence's own hooks are inert until a project's `docs/llm-orchestrator/cadence.json` says `"enabled": true`. The full list of names and switches is in `docs/install.md` ("Settings").

### Templates

- File: `templates/<name>.md`.
- Used by commands and skills. Output lands at `docs/llm-orchestrator/{specs,plans,research,handoffs}/YYYY-MM-DD-<slug>.md` in the user's project, where it is committed as a version-controlled handoff. (In *this* repository `.gitignore` keeps those four folders local, so never point a shipped skill at a file under them.)

### Review script

- File: `scripts/lib/orch-review.py`, with `run`, `wait` and `record`. Its briefs and JSON schemas are in `skills/requesting-code-review/references/` (`prover.md`, `refuter.md`, `design-simplicity.md`, `security-lens.md`, `prover-schema.json`, `refuter-schema.json`); the reviewers are the built-in `/code-review` and `codex review`, which keep their own briefs.
- A run directory must be new and outside the repository. It holds the prompts, event streams, receipts, `review.json` and a `pid` file for `wait`.
- Optional `cadence.json` keys: `review.copy_ignored` lists ignored paths (for example a dependency folder) copied into each clone, using copy-on-write where the file system supports it; `review.setup` is a shell command run in each clone. `cadence-init.sh` writes neither.
- Tests: `tests/test-review.py` (through `tests/test-review.sh`), with fake `claude` and `codex` programs and fake rollouts, one case per rule.

### Optional project policy

`.llm-orchestrator.json` is a separate opt-in from Cadence. Existing Claude
SessionStart uses `orch-session-context.py` to load fresh canonical text/hashes,
with an explicit pending-read manifest for oversized policy. Codex uses the
explicit session API; no new hook definitions are installed. The existing review
runner delegates configuration and admission to `scripts/lib/orch-policy.py`,
reading the configuration and policy documents from the merge-base, never from
the change under review;
`orch-control.py` exposes validation, fresh policy loading, diagnostics, configured
launches and explicit capacity reconciliation. Models/efforts are validated at
each actual CLI boundary. A single external locked ledger admits outer CLI
processes across configured projects. Host-native agents and provider-internal
fanout cannot be counted reliably and are reported as uncontrolled.

Configured launches append their attempts to the existing review-outcomes log.
A model catalog is a fact about this machine, read from disk and refused inside
the project. Node built-in and exact configured custom checks
(`checks.<name>.argv`) also feed the existing completion classifier.
No new orchestration service or Git-tracked live handoff board is introduced.
See `docs/project-policy.md` for boundaries, commands and update/rollback.

### Context-handoff components

- **Skill:** `skills/handing-off-to-fresh-context/SKILL.md` — fires at stage boundaries (after a green test run, between batches) and on manual invocation; writes the handoff artifact and instructs the controller to surface a resume prompt for the fresh session.
- **Command:** `commands/handoff.md` — `/llm-orchestrator:handoff`; user-facing entry point.
- **Proactive hook:** `scripts/hooks/orch-handoff-nudge.sh` — on `UserPromptSubmit`, estimates fill from the transcript's `message.usage` and, when usage first crosses `ORCH_CONTEXT_HANDOFF_TOKENS` (default 950000), injects a one-time `additionalContext` nudge telling the agent to write the handoff note. Fire-once per fill cycle via a per-session marker under `${ORCH_HOME:-~/.llm-orchestrator}/handoff/nudged.<session_id>` (re-armed when usage drops back below the floor, e.g. after a compaction; pruned by `orch-stop.sh`). It never blocks. Silent under `ORCH_HOOK_PROFILE=minimal` and `ORCH_DISABLED_HOOKS=orch-handoff-nudge`.
- **Reactive hook:** `scripts/hooks/session-start.sh` on `source=compact` injects the lean post-compaction recovery note (no meta-skill body, under the 10,000-char `additionalContext` cap; derives the newest handoff artifact by mtime). Same minimal/disable suppression.
- **Lib:** `scripts/lib/orch-handoff.sh` — token/fill estimation from the transcript (`orch_handoff_total_tokens` skips synthetic all-zero usage lines; `orch_handoff_window_tokens`; `orch_handoff_estimate_pct`), used by the nudge hook to decide when usage has crossed the floor.
- **Note format:** there is no rigid template — the skill (`skills/handing-off-to-fresh-context/SKILL.md`) describes the few bullets to write (what's done / next, the verify command + its green output, any "don't do X"). The note is a convenience; the plan file remains the authoritative recovery anchor.

### Memory

- **User-facing facts** live in Claude Code's native `./CLAUDE.md` (project) and `~/.claude/CLAUDE.md` (user). `/llm-orchestrator:remember` classifies on write into `## Conventions` / `## Decisions` / `## People` / `## Notes`. `/llm-orchestrator:forget` soft-deletes to `~/.llm-orchestrator/memory/.trash/`. Both go through `with_lock` (`scripts/lib/orch-lock.sh`, portable across macOS/Linux). The `## Decisions` section is fed into the implementer prompt so recorded architectural choices bind the implementation.
- **Plugin-internal state** lives at `~/.llm-orchestrator/memory/<project-hash>.md` — reserved for `## Research config` (aggressiveness knob) and `declined_mcp:` entries. Read at trigger time by `orch-research-gate.sh`, not at SessionStart.
- **Research cache + brief index** live at `~/.llm-orchestrator/research/cache/<hash>/` and `~/.llm-orchestrator/research/briefs-index/<hash>.md`. Written by the SubagentStop validator after `orch-researcher` returns; read by the gate hook on the next compelled trigger.
- `<project-hash>` = SHA-1 of (a) git remote origin URL, (b) repo root path, or (c) cwd, in that order. Resolved by `scripts/lib/orch-project.sh`.
- Every hook finds the cadence with one rule (`orch_cadence_find` in `scripts/lib/orch-project.sh`): start at `CLAUDE_PROJECT_DIR`, else the event's cwd, else the current directory; walk up to the git top level and take the nearest directory holding `docs/llm-orchestrator/cadence.json` (outside any git repository only the start directory counts). So a cadence project nested inside a larger repository, and a session launched from a subdirectory, look the same to session start, the per-turn hook, the guards and the stop hooks.
- For projects without shared policy, SessionStart loads the using-orchestrator core only: when a skill applies, and ordinary questions and small edits need none. Its reply-format block (the six headers) and the per-turn reminder are added only where `docs/llm-orchestrator/cadence.json` is enabled, and a reply format the project's own instructions set wins over them. CLAUDE.md loading is Claude Code's native responsibility.
- No background observer, and nothing leaves the machine. One PostToolUse hook exists — skill telemetry, event-only and off by default. Nothing records your commands or their output: the completion check reads the transcript the harness already keeps and writes nothing back. The little state there is lives in `~/.llm-orchestrator/state/<project-hash>/` (the retry breaker's reply fingerprints) and `~/.llm-orchestrator/handoff/` (the fire-once nudge marker), both pruned by the Stop hook.

---

## Layer stack (visual)

```
┌──────────────────────────────────────────────────────────────────┐
│ Harness (Claude Code)                                            │
│   - loads skills, commands, hooks                                │
│   - other tools can read the markdown; the hooks are Claude's,   │
│     bar the file guard and completion check Codex also gets      │
└─────┬────────────────────────────────────────────────────────────┘
      │
      ▼
┌──────────────────────────────────────────────────────────────────┐
│ Bootstrap: SessionStart hook                                     │
│   - injects the using-orchestrator core (~500 tokens; body on    │
│     demand); the reply format only in cadence-enabled projects   │
└─────┬────────────────────────────────────────────────────────────┘
      │
      ▼
┌──────────────────────────────────────────────────────────────────┐
│ Skills (skills/<name>/SKILL.md)                                  │
│   - on-demand via Skill tool                                     │
│   - one file each, two-key frontmatter                           │
└─────┬────────────────────────────────────────────────────────────┘
      │
      ▼
┌──────────────────────────────────────────────────────────────────┐
│ Commands (commands/<name>.md)                                    │
│   - user-typed `/<name>`                                         │
│   - body is a prompt; references skills + templates              │
└─────┬────────────────────────────────────────────────────────────┘
      │
      ▼
┌──────────────────────────────────────────────────────────────────┐
│ Templates (templates/*.md)                                       │
│   - plan, spec, research brief, implementer/researcher prompts   │
│   - artifacts get committed to docs/llm-orchestrator/            │
└─────┬────────────────────────────────────────────────────────────┘
      │
      ▼
┌──────────────────────────────────────────────────────────────────┐
│ Hooks (hooks/hooks.json → scripts/hooks/*.sh)                    │
│   - SessionStart (bootstrap + post-compaction recovery),         │
│     UserPromptSubmit (reminder + research gate + handoff nudge), │
│     PreToolUse (guards), PostToolUse (skill telemetry, opt-in),  │
│     SubagentStop (validators + retry breaker + mutex reaper),    │
│     Stop (completion check + retry breaker + cleanup + prune)    │
│   - profiles: minimal | standard | strict                        │
└─────┬────────────────────────────────────────────────────────────┘
      │
      ▼
┌──────────────────────────────────────────────────────────────────┐
│ Cadence (opt-in; inert without an enabled cadence.json)          │
│   - skills/cadence: the text, the templates, the scripts         │
│   - Simple / Standard / Full by risk                             │
│   - the lock: deny rules, then the commit-msg hook               │
│     (reporting only: session line, --audit in CI)                │
└──────────────────────────────────────────────────────────────────┘

User home directory (created on first use):
  ~/.llm-orchestrator/
  ├── memory/<project-hash>.md             plugin-internal: ## Research config + declined_mcp only
  ├── memory/.trash/                       soft-deleted lines from /llm-orchestrator:forget
  ├── research/cache/<hash>/<lib>.md       dated doc snapshots per library
  ├── research/briefs-index/<hash>.md      brief retrieval index for compounding lookups
  ├── toolchain/<hash>/config.md           detected test runner / build tool per project
  │                 baseline.<tree-hash>.md  baseline test run for the regression guard
  └── architecture/<hash>/decisions.md    cached architectural decisions per project
                                           (manifest-sha stamped; stale on manifest change)

User-curated project facts live in Claude Code's native ./CLAUDE.md (loaded by
Claude Code itself, not by this plugin's SessionStart hook).
```

---

## Why this shape

- **Harness boundaries.** Skills and prompts are portable instructions — any harness that reads markdown gets the guidance. The enforcement is Claude Code's: its hooks own the session, the guards and dispatch. Codex gets two pieces of it, the cadence file guard and the completion check, and nothing else; `.codex-plugin/plugin.json` names only those hooks and the cadence and review skills, so adding the repository as a Codex plugin does not load the Claude Code hooks. The git layer (the `commit-msg` hook and `--audit` in CI) is the part that works without a harness at all, and it proves only that the policy files are intact and amendments carry a ruling — never that tests or reviews ran.
- **One file per skill** keeps discovery cheap. `ls skills/` is the catalog.
- **Plain-markdown memory** is grep-able, readable, editable, and trivially backed up.
- **Single hooks.json** with calls to `scripts/hooks/*.sh` keeps logic out of inline `node -e` strings.
- **Templates committed to the project** create version-controlled handoffs between phases.

**Grounding.** The design follows published evidence:

- The scaffold around a model matters: one study found it moved GAIA accuracy by up to 28 points within one model ([arXiv:2606.08529](https://arxiv.org/abs/2606.08529), a single-author preprint); on coding tasks another found it moved pass rates by at most 8 points but tokens per solved task by up to 40x ([arXiv:2607.22585](https://arxiv.org/abs/2607.22585)).
- Missing or wrong verification is 17.3% of failures across 1,642 multi-agent traces (MAST, [arXiv:2503.13657](https://arxiv.org/abs/2503.13657)).
- LLM code reviewers over-flag correct code, and asking for more explanation makes it worse; a proposed fix run as a test is the countermeasure ([arXiv:2603.00539](https://arxiv.org/abs/2603.00539)), which `orch-review.py` implements.
- Anthropic advises adding complexity only when it demonstrably improves outcomes ([Building Effective Agents](https://www.anthropic.com/engineering/building-effective-agents)).

---

## Data flow: one example feature

1. User: "Add support for X."
2. Research gate fires if X touches a library or version (Layer 8). If `CONTRADICTED`, the workflow halts here.
3. Agent invokes `brainstorming` → writes `docs/llm-orchestrator/specs/<date>-X-spec.md`. User reviews.
4. Agent invokes `writing-plans` → writes `docs/llm-orchestrator/plans/<date>-X-plan.md`. User reviews.
5. Agent runs `/llm-orchestrator:worktree` to isolate.
6. Agent runs `/llm-orchestrator:dispatch` per task → implementers return `Status:` blocks. Parallel where independent, sequential where dependent.
6a. When context usage crosses `ORCH_CONTEXT_HANDOFF_TOKENS` (default 950000, ≈95% of the window) — or at any clean stage boundary the controller chooses — it regenerates the handoff artifact (`docs/llm-orchestrator/handoffs/<date>-<slug>.md`) and the user resumes in a fresh session — which runs the embedded verification baseline before continuing.
7. Agent runs `/llm-orchestrator:review` → `orch-review.py` runs the built-in reviewers and writes `review.json` with a verdict; the agent handles the findings with `receiving-code-review` and records each disposition.
8. Agent invokes `verification-before-completion` before claiming done.
9. Agent runs `/llm-orchestrator:finish` → merge / PR / keep / discard menu.
10. Next session resumes via Claude Code's native `claude --continue` or starts fresh; project conventions persist via CLAUDE.md; research priors via the gate hook's cache + brief-index reads.

---

## What lives where

| Path                          | Purpose                                          |
|-------------------------------|--------------------------------------------------|
| Repo root                     | First-look docs (README, LICENSE, ARCHITECTURE)  |
| `docs/`                       | User guides (install, Codex, commands, skills), evidence and measurements, manual testing |
| `skills/`, `commands/`        | Machine-readable artifacts the harness loads     |
| `agents/`                     | Subagent definitions (`orch-implementer`, etc.)  |
| `templates/`                  | Spec / plan / prompt templates                   |
| `hooks/`, `scripts/`          | Glue + runtime guardrails                        |
| `examples/`                   | A worked plan and an end-to-end walkthrough      |
| `docs/examples/`              | Illustrative response-shape examples             |
| `tests/`                      | Validators (smoke, drift detection, portability) |
| `docs/llm-orchestrator/handoffs/` | Controller-handoff artifacts (one per long task; committed in user projects, gitignored here) |

---

## Non-goals

- Not a multi-agent runtime. Agents are dispatched by the harness, not orchestrated by us.
- Not a surveillance system. Tool outputs, arguments, prompts, and transcripts are never captured. The one optional exception is event-only skill telemetry (`ORCH_TELEMETRY=1`, off by default): it appends skill name + timestamp + project hash to `~/.llm-orchestrator/telemetry/skills.jsonl` — and nothing else. Opt-in only.
- Not a security framework. We expose hook profiles; the harness owns sandboxing.
- Not a skill catalog warehouse. We cap first-party skills at ~40 by design.
