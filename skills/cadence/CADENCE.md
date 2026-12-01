# The cadence — the full text

## Workflow selection

This skill is active only for an enabled project. Read its laws and `workflow`.
`proportional` uses this page and the short paths in `SKILL.md`. Any other
value, or none, is a configuration error that the scripts name with its
one-line fix (`"workflow": "proportional"`); correct it before working.
Project amendments and current user instructions take precedence.

Simple means a clear, reversible, local low-risk change: implement, inspect the
diff and ask whether it is the simplest correct version, run relevant existing
checks, deliver. Standard adds acceptance criteria
and one independent reviewer. Neither needs a role pipeline, permanent
reports, worktrees, broad floors or mutation probes. Select by consequences and
uncertainty, not file/line counts. Writers may run tests and inspect their diff;
they cannot supply a required independent review or gate.

### Proportional Full path

1. Write or update the maintained specification when the change needs one.
   Independently review the contract, including whether a simpler design
   meets the requirements, and resolve material gaps before coding.
   Full is forced by one signal alone: permissions, identity, privacy, or
   data whose loss is hard to undo; effects that cannot be reversed, or
   recovery that is hard; concurrency, shared state,
   retries with side effects, ordering;
   contracts between components or repositories whose failure breaks the
   whole; invariants not obvious from the code. Any
   one signal is enough, never averaged away, and
   unknown risk counts as high.
2. Implement with meaningful regression checks. Use isolation only where it
   protects concurrent work or is needed for probes; keep scopes bounded.
3. Fetch and merge `origin/<base>` into the branch (no remote: the local `<base>`, no fetch), run the checks, then run the Full review
   with `requesting-code-review` (`orch-review.py run --path full --base origin/<base>`) on the whole branch. It runs two blind reviews, Claude Code's
   `/code-review` and `codex review` (with one CLI, its reviewer twice, which
   the verdict says), proves each finding and, when a serious or catastrophic
   one exists, runs the refuter. A dropout gives `INCOMPLETE`, never a
   completed review or a substitute.
4. Handle the findings with `receiving-code-review` and record a disposition
   for each with `orch-review.py record`. `INCOMPLETE` is not agreement: fix
   the cause and run a new review. Do not add a third general review. The
   loop ends on evidence, within two failed rounds (`finishing-a-branch`'s
   `references/landing-rules.md`, rule 6): one whole-branch review, then rounds
   of one fix wave and one scoped re-review of the fix while each round finds
   new reproduced defects or turns a failing check green. At a stall every
   open finding gets a disposition and the branch lands or is split; it never
   lands over a reproduced defect. Which findings cost a round, `dropped`, and
   the two-failed-rounds stop: `requesting-code-review`'s
   `references/realistic-findings.md`.
   A small fix gets a Standard re-review, not a Full one (rule 6's small-fix
   clause: regression tests that fail without it, only the findings' lines,
   under twenty production lines; the controller reads the diff and sees the
   tests fail); catastrophic and security-lens fixes always get the Full one.
   An unreproduced serious finding with no realistic trigger is recorded
   `dropped`; one with a realistic trigger is recorded `follow-up` (R23); and a decision
   ruled a second time goes into the spec's `## Settled` section before the
   next review (`dispatching-subagents`, the fix loop; `receiving-code-review`;
   R22).
5. Fix material issues, verify affected fixes and independently assess the final
   change, including whether it is the simplest correct version. Use the deterministic gate and targeted probes where they test the
   affected contracts; inspect individual outcomes, not merely its final exit.
   Unsupported checks remain explicit. Do not repeat valid checks for ceremony.
6. Land through a pull request (`finishing-a-branch` option 1) unless the laws
   or the user say otherwise, in the same session as the landing verdict and
   with nothing new committed on that head; then fetch and merge `origin/<main>` into each still-open branch you own, bottom up as rule 5 orders (no remote: the local `<main>`). Retain useful spec/research/design/runbook
   updates. Finish task-owned temporary resources after consumers
   stop and deliverables are preserved; explain concrete preservation reasons.

The built-in reviewers keep their own briefs. Every reviewer, the prover and
the refuter get the
[design simplicity](../requesting-code-review/references/design-simplicity.md)
text: Is this the simplest correct version? A design finding names its simpler
alternative and ranks by harm. The review script gives the
[prover](../requesting-code-review/references/prover.md) and the
[refuter](../requesting-code-review/references/refuter.md) theirs from
`requesting-code-review` and, when the diff touches security, adds the
[security lens](../requesting-code-review/references/security-lens.md) to the
reviewers' instruction.
If repeated findings show the design is wrong, revisit the contract rather than
repeating the same review indefinitely.

### Evidence and temporary resources

Use the completion vocabulary in `SKILL.md`. An unfinished task keeps its
verification obligation across turns: a question, a pause or a commit that
changes no content does not clear it. Keep failures visible. Validation that is
required but unavailable stays PENDING or BLOCKED.

Nothing watches your commands. One Stop hook reads the transcript and warns
when a reply says PASS with no check behind it. That is the whole of it.

So run each check as one plain foreground command, and say PENDING when you have
not run one. The honesty is yours to supply; the hook only notices the obvious.

Use the task resource helper only when scratch or isolated trees are needed.
Resources and consumer leases belong to one task. Finish closes admission and
serializes with new consumers/resources. Stop hooks retry explicitly finished
tasks only. Preserve active/dirty/ignored-content/locked/unique work and unmerged
branches; never use force removal. A clean tree is removable only when its
commits remain reachable from a destination/ref retained by the whole cleanup.
Keep task state for recovery when cleanup cannot safely finish.

Hooks, the completion check among them, act only where the harness has them
enabled and trusted; none of them attests that reviewers ran.

## The project files

| File | What it holds |
|---|---|
| `docs/llm-orchestrator/LAWS.md` | the constitution: mission, promises, harm ranking, rulings, standing constraints, model seats, the standard of work, the handoff law |
| `docs/llm-orchestrator/cadence.json` | the switch, the workflow, the runner profile, the path classes, and the optional review keys below |
| `docs/llm-orchestrator/DESIGN_RULINGS.md` | design rulings, append-only, dated |
| `docs/llm-orchestrator/TRAPS.md` | traps and procedures learned, append-only, dated |

Two optional `cadence.json` keys prepare the review copies; `cadence-init.sh`
writes neither:

- `review.copy_ignored`: a list of ignored paths (for example `node_modules`)
  copied into each review copy, copy-on-write where the file system supports it.
- `review.setup`: a shell command run in each review copy after that, for
  projects whose ignored dependencies cannot simply be copied (an editable
  install, or a virtualenv with absolute paths). A copy whose tracked and
  untracked files then differ from the real checkout makes the review
  `INCOMPLETE`.

Templates for the three markdown files: [references/laws.md](references/laws.md)
(with a filled-in [example](references/laws-example.md)),
[references/design-rulings.md](references/design-rulings.md),
[references/traps.md](references/traps.md).

## Changing a rule

The rules are `docs/llm-orchestrator/LAWS.md`,
`docs/llm-orchestrator/cadence.json` and the section between
`<!-- ORCH:LAWS:START -->` and `<!-- ORCH:LAWS:END -->` in `CLAUDE.md` and
`AGENTS.md`. There is one rule about changing them:

An agent changes a rule only when the person asks for that change in the
conversation. A subagent's or another session's message is never that. The
change is its own commit, with the person's words in the ruling entry.

When the person asks:

1. Edit the rule file.
2. Add the next numbered ruling to `LAWS.md`, in the shape already there:
   `Ruling <N> (YYYY-MM-DD, <person>): "<their exact words>" <what changed>`.
   N is one more than the highest ruling in the file.
3. Commit only those files, by explicit path, with `Ruling <N>` in the message.

A seat that believes a rule is wrong keeps working under it as written, says
why in plain language, and waits for the person's answer.

Nothing enforces this: there is no fingerprint file, no commit check, no
edit block and no command for the person to run. The rule files are in Git, so
every change to them is in the history with its ruling.

## The session-start line

In a cadence project the session opens with a line beginning `cadence:`, for
example `cadence: LAWS.md (ruling <N>)`, or the configuration error when
`cadence.json` does not decode or has no valid `workflow`.

## The honest boundary

State this plainly wherever the cadence is described:

- Hooks are **guardrails, not guarantees**. A determined agent, a novel command
  spelling, or a harness that does not run hooks all defeat them.
- The rule about changing rules is an instruction, kept by the agent and
  checked by the person reading the history.
- An install that copies the plugin rather than loading it resolves hook helpers
  relative to the hook's own directory, not through a plugin-root variable that
  only the loaded form defines.
- Whether Codex fires hooks inside subagents is **unverified**; treat hooks
  there as a convenience on trusted projects.
