# THE LAWS — <PROJECT> (stable; read first every session; changed only by a numbered ruling from <OWNER>)

<!--
Template for `docs/llm-orchestrator/LAWS.md`. Fill every `<PLACEHOLDER>`, delete
this comment, and delete any section the project genuinely has no content for —
but not the harm ranking, which reviewers use to grade findings.
A short filled-in example is `laws-example.md` beside this template. An
assistant may draft the text for each placeholder in conversation; the owner
decides what goes in and pastes it here. Projects initialized before the
proportional workflow keep the rulebook they already have.
-->

This file is the project's rulebook. It holds rules, not status: what we are
building, what we promise, what counts as harm, and the decisions already made.
Current work and open questions belong in the conversation or a handoff, never
here. An assistant that believes a rule is wrong says so in its handoff and
keeps working under the rule as written. Only the owner changes this file.

This file is what the cadence lock protects. It changes only by a numbered
ruling from the owner, in a commit whose message carries `Ruling <N>`. The owner
makes that commit with the cadence skill's `cadence-ruling.sh`, in their own
terminal; an assistant proposes the change and never runs it.

## 1. What we are building, and why

<MISSION — two or three sentences: what the project is, who uses it, what it
must never get wrong.>

**The promises — judge every line of work by them.**

<PROMISES — three to five short lines.>

**Harm ranking.** Reviewers grade every finding into one of these three classes.
A catastrophic or serious finding must be fixed before the work is called done;
mild findings are fixed when convenient.
A serious or catastrophic rank needs a reproduction or a realistic trigger
in normal use of the product; a guard against a scenario the product does
not face is not a finding.

- Catastrophic: <the worst things this project can do to a user, plus: a claim
  that checks passed when they did not.>
- Serious: <wrong behavior that blocks or misleads a user, crashes, a test that
  passes without testing anything.>
- Mild: <wording, style, documentation and maintainability issues with no user
  consequence.>

## 2. The laws and rulings — never re-ask

- **Standing orders:** <the owner's own instructions, quoted word for word, that
  bind every session whatever the task is — for example "ticket branches are
  pushed to the project's remote and landed as pull requests", never deploy,
  never run a migration against production, which files only the owner edits.
  A "never" belongs here only for what is truly the owner's alone, such as
  deploys and migrations; "never push" is not a default, because it leaves
  finished work as local merges nobody can review.>
- **Rulings that govern the build:** one line each, newest last, in this shape:
  `Ruling <N> (YYYY-MM-DD, <OWNER>): <one sentence>`. Numbering starts at one
  and only rises. The first ruling is the setup itself: record it here. The
  setup commit needs no ruling number in its message, because there is no
  earlier rule it amends. For every later policy change: pick the next number,
  add its line here, re-record the lock, and put `Ruling <N>` with that number
  in the commit message. The check script reads the highest number in this file
  and refuses a commit whose ruling is not higher than the last committed one.
- **Standing constraints:** <what must never happen without the owner — for
  example never `git add -A`, which trees are never deleted, which files
  another session may be editing.>
- **Hubs:** <the few files whose change touches everything. A change touching
  two of them is split into two changes.>

## 3. Reviewer models

Every time the assistant starts another agent, it names the model. Full work
has two independent reviewers with different instructions: one checks the change
against the spec, the other reads the user scenario and this harm ranking and
looks for the weakest point. Neither sees the other's findings first.
<OPTIONAL MODEL REQUIREMENTS — for example a required reviewer model or
provider; delete this line if the project has none. Different models for the
two reviewers are optional unless stated here.>

## 4. The standard of work

- **Workflow:** `workflow: proportional`. The assistant chooses Simple, Standard
  or Full by risk, uncertainty and how hard the change is to undo, following the
  `cadence` skill. Simple: make the change, read the whole diff, run the
  relevant existing checks, deliver. Standard: state what "done" means, then one
  independent review. Full: a reviewed design, two independent reviews, fixes,
  and verification by someone other than the writer. The person who wrote a
  change never supplies its required review.
- **Design:** every review, self-check and gate also answers
  `Is this the simplest correct version?` and reports a design finding with
  its simpler alternative, graded by the harm ranking above; the question and
  the finding definition are the `requesting-code-review` skill's
  `references/design-simplicity.md`.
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
- **Checks:** <the test, lint and type-check commands for this project, and
  when the full suite is required — for example only for hub changes.>
- **Completion:** every reply ends with `Verification: PASS | PENDING | BLOCKED
  | NOT APPLICABLE — reason`. PASS only when the recorded checks ran on the
  final code. <STRICTER RULE if any — for example "every code change needs a
  passing automated test"; otherwise NOT APPLICABLE is allowed for low-risk
  work with no meaningful automated check.>
- **Branches:** a READY branch is landed the same session. A branch builds
  on main or on the open branch it depends on, with its PR pointed at that
  branch. The fetched main (`origin/main`) is merged into the agent's own open branches, bottom up, at every landing. A branch gets one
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
  are green, the coordinator lands it in that session, never holding it for a sibling: it pushes the branch (never force-pushed, history never rewritten)
  and opens one pull request per ticket, with a short body in plain words that
  a person who was not there can follow, in this shape: Summary / Decisions /
  Review / Verification / Manual checklist for the owner / Open items. It
  turns on auto-merge with a merge commit (or merges once checks are green),
  keeping the project's branch and commit naming, and moves on to other work;
  once the pull request has merged, it pulls the base branch and runs the full
  checks on it one suite at a time.
  A pull request stacked on an open branch is opened, never merged into it:
  it waits for its base to land and is pointed at the project's main branch first.
  <ANY CHANGE — for example a required approving reviewer before the merge;
  otherwise delete this line.>
- **Cleanup:** temporary reviews, logs and copies live outside the repository
  and are removed when the task finishes. Specs, research conclusions, design
  decisions and runbooks are kept.
- **Talking to the owner:** <VOICE — for example lead with the result, plain
  words, say clearly what is finished and what is not.>

## 5. The handoff

A handoff says where things stand, what was verified and by which checks, what
is left in order, what only the owner decides, and any proposed amendment to
these laws. It points at this file instead of repeating it, and it lives outside
Git unless the owner asks for a maintained document.
