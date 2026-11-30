# THE LAWS — Ledgerly (stable; read first every session; changed only by a numbered ruling from Ana)

<!--
A filled-in example of `docs/llm-orchestrator/LAWS.md` for a small, made-up
project, kept short on purpose. Copy the shape, not the content: your laws
should say what is true for your project. The template with placeholders is
`laws.md` beside this file.
-->

This file is the project's rulebook. It holds rules, not status: what we are
making, what we promise, what counts as harm, and the decisions already made.
Current work and open questions go in the conversation or a handoff, not here.
If an assistant thinks a rule is wrong, it says so in its handoff and keeps
following the rule. Only Ana changes this file.

This file is what the cadence lock protects. It changes only by a numbered
ruling from Ana, in a commit whose message carries `Ruling <N>`. Ana makes that
commit with the cadence skill's `cadence-ruling.sh`, in her own terminal; an
assistant proposes the change and never runs it.

## 1. What we are building, and why

Ledgerly is a web app where freelancers record invoices and see what is still
unpaid. Users trust it with money figures; losing or miscounting one is the
worst thing it can do.

**The promises — judge every line of work by them.**

- No invoice is ever lost, duplicated or silently changed.
- Every total shown to a user is computed from the stored invoices, never
  cached separately.
- Nothing is called done without a passing test run on the final code.

**Harm ranking.** Reviewers grade every finding into one of these three classes.
A catastrophic or serious finding must be fixed before the work is called done;
mild findings are fixed when convenient.
A serious or catastrophic rank needs a reproduction or a realistic trigger
in normal use of the product; a guard against a scenario the product does
not face is not a finding.

- Catastrophic: lost or duplicated invoices; a wrong total; another user's
  data shown; a claim that tests passed when they did not.
- Serious: a page that crashes or blocks a common action; a slowdown that
  makes the app unusable; a test that passes without testing anything.
- Mild: wording, layout, code style and documentation issues with no user
  consequence.

## 2. The laws and rulings — never re-ask

- **Standing orders:** each ticket is worked on its own branch, pushed to
  the project's remote and landed as a pull request (see Landing below);
  never run database migrations against anything but the local database;
  Ana deploys, assistants never do.
- **Rulings that govern the build:**
  `Ruling <N> (2026-09-18, Ana): adopt the proportional workflow; Simple for local reversible changes, Standard for bounded behavior changes, Full for anything touching billing totals or authentication.`
  In a real rulebook `<N>` is a number. This first ruling is number one; the
  setup commit itself needs no ruling number. Each later ruling takes the next
  number, and its commit message carries that number.
- **Standing constraints:** the `migrations/` folder is Ana's; propose a
  migration as text instead of writing it. Never delete another session's
  branch or worktree.
- **Hubs:** `src/billing/totals.ts` and `src/auth/session.ts`. A change that
  touches both is split into two changes.

## 3. Reviewer models

Every time the assistant starts another agent, it names the model. Reviews run
on the strongest available model; the two reviewers on Full work get different
instructions, one written from the spec and one written in plain language with
the harm ranking, and neither sees the other's findings first. Ledgerly does
not require different models for the two reviewers.

## 4. The standard of work

- **Workflow:** `workflow: proportional`. Simple means edit, read the whole
  diff, run the relevant tests, deliver. Standard adds acceptance criteria and
  one independent review. Full follows the cadence skill's Full path. The
  person who wrote a change never supplies its required review.
- **Design:** every review also answers
  `Is this the simplest correct version?`; a design finding names the simpler
  alternative and is graded by the harm ranking (the `requesting-code-review`
  skill's `references/design-simplicity.md`).
- **Checks:** `npm test` for the affected area with two workers; `npm run
  typecheck` after any TypeScript change. Full suites only for hub changes.
- **Completion:** end every reply with `Verification: PASS | PENDING | BLOCKED |
  NOT APPLICABLE — reason`. PASS only when the checks ran on the final code.
  Ledgerly is deliberately stricter than the skill's default: every completed
  code change needs a passing automated test, so NOT APPLICABLE is reserved for
  documentation and configuration text.
- **Rounds:** review rounds are bounded (the `dispatching-subagents` fix
  loop). A finding is ranked by its consequence under the harm ranking above,
  as the prover ranks it, never by the reviewer's label; a serious or
  catastrophic one is fixed and its fix re-reviewed, and a review that returns
  only mild findings is the last one; mild findings never start another
  round, and after two rounds that still fail on the same change the writer
  takes a named prior-art approach or the reviewer's simpler alternative, or
  the work is reported blocked. A serious or catastrophic finding carries a
  reproduction or a realistic trigger (who does what, in normal use, to hit
  it), or it is recorded dropped (the `requesting-code-review` skill's
  `references/realistic-findings.md`). A decision reviewed and ruled twice is
  written into the spec's `## Settled` section with the reason it stands; a
  later finding against it needs a new argument against that reason, or it is
  recorded as settled (never a reproduced, catastrophic or unranked one).
- **Branches:** a READY branch is landed the same session. A branch builds
  on `main` or on the open branch it depends on, with its PR pointed at that
  branch. The fetched `origin/main` is merged into the assistant's own open branches, bottom up, at every landing. A branch gets one
  whole-branch review at landing, then rounds of one fix wave and one scoped
  re-review while each finds new reproduced defects; a round with none is a
  stall, adjudicated, and no branch lands over a reproduced defect. A serious
  finding the prover could not reproduce is recorded as a follow-up, not
  another round. Pull requests stay small; what is green lands and the
  rest follows in its own PR (the `finishing-a-branch` skill's
  `references/landing-rules.md`).
- **Landing:** when a branch's review is READY (or READY-WITH-FIXES with its
  mild findings handled and recorded, or NOT-READY with every blocking finding
  recorded refuted, settled or follow-up; none of these needs another review) and its checks
  are green, the assistant lands it in that session, never holding it for a sibling: it pushes the branch (never force-pushed, history never rewritten)
  and opens one pull request per ticket, with a short body in plain words that
  Ana can follow without the conversation, in this shape: Summary / Decisions /
  Review / Verification / Manual checklist for Ana / Open items.
  It turns on auto-merge with a merge commit (or merges once checks are
  green), keeping the project's branch and commit naming, and moves on to
  other work; once the pull request has merged, it pulls `main` and runs the
  full checks on `main` one suite at a time.
  A pull request stacked on an open branch is opened, never merged into it:
  it waits for its base to land and is pointed at `main` first.
- **Cleanup:** temporary reviews and copies live outside the repository and
  are removed when the task finishes; keep specs and design notes.
- **Talking to Ana:** lead with the result, plain words, say clearly what is
  finished and what is not.

## 5. The handoff

A handoff says where things stand, what was verified and how, what is left in
order, and what only Ana decides. It points at this file instead of repeating
it.
