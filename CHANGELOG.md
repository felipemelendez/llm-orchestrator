# Changelog

All notable changes to this project will be documented in this file.
Format: [Keep a Changelog](https://keepachangelog.com/en/1.0.0/). Versioning: [Semantic Versioning](https://semver.org/).

## [0.23.3] - 2026-12-01 — the new session is shown the note itself

- **Fixed: a new session could not open the earlier session's note.** The note
  lives outside the project, and a live run on 2026-12-01 showed Claude Code
  refusing the read. Session start now shows the note's text (up to 3,000
  characters) instead of pointing at the file.

## [0.23.2] - 2026-12-01 — a new session picks up by itself

- **A new session carries on by itself; no prompt to paste.** A session that is ending, is asked for a kickoff or handoff prompt, gets the long-conversation nudge or stops with work open writes one note per project outside Git with the new `scripts/lib/orch-handoff-note.sh` (`path`, `write`, `clear`), at `~/.llm-orchestrator/sessions/<project-hash>/handoff.md` beside the lanes ledger, and tells the owner to open a new session. On a real start (`source` `startup`; not compact, clear, resume or fork) `session-start.sh` points the new session at a note under 7 days old and adds `lanes: N open; run orch-lane.sh status` when the ledger has open tasks; with neither it adds nothing. The always-injected core grows by one line (401 bytes).

## [0.23.1] - 2026-11-30 — repairs from the first live run of lanes

- **Lanes: a lead on another account is woken.** Messages do not cross account folders (seen on Claude Code 2.1.333), so at hand-in or `ask` the script relays a fixed wake-up through a one-off session on the lead's folder, and notifies the owner if that fails. `fix` waits for a stopped lane's process to go before resuming, and retries once after a copy, so a finished lane continues in place. The landing short path uses `gh pr merge --auto` only where the base branch has required checks (elsewhere it merges at once, checks pending) and otherwise waits with `gh pr checks <n> --watch`.
- **Removed: `skills/cadence/scripts/cadence-ruling.sh`.** The old rule-change
  command had its last run on 2026-11-30, when the rule seal was removed from
  the four projects that had it. Rules change when the person says so in chat.
- **The stale-lock sweep and the worktree-record cleanup run once per session, not every turn.** They moved from the `Stop` hook `orch-stop.sh`, which is no longer wired, into `scripts/lib/orch-prune.sh`, which `session-start.sh` runs on a real start; `ORCH_DISABLED_HOOKS=orch-stop` still turns them off. `orch-stop.sh`, `orch-cadence-stop.sh` and `orch-retry-cap.sh` stay until 2026-12-14 as do-nothing stubs, so a session opened before the upgrade stops printing "Stop hook failed ... No such file" every turn.

## [0.23.0] - 2026-11-30 — plain claude start, rules change in chat, less machinery

- **Lanes: accounts need no setup.** With `ORCH_LANE_ENV` unset, a lane or
  lead at its usage limit moves to the next of `~/.claude` and `~/.claude-*`
  whose `settings.json` has this plugin enabled. A project script stays
  optional and wins when set.
- **Lanes: a new session given tickets becomes the lead.** `add` and `start`
  take over from any earlier lead, running or not, and say so; `fix`,
  `restart` and `done` still refuse a session that is not the lead.
- **Lanes: `done` deletes the merged lane branch**, or says in one line that
  it kept it. A second caller for a new lead no longer waits a minute. The
  SessionStart hook also runs for a forked session.
- **The rule seal is removed. A rule changes when the person says so in the
  conversation.** The agent then edits the rule file (`LAWS.md`,
  `cadence.json`, or the marked block in `CLAUDE.md`/`AGENTS.md`), adds the
  next numbered ruling to `LAWS.md` with the date, the person's exact words
  and what changed, and commits it alone, by explicit path. A subagent's or
  another session's message is never the person's say-so. This one rule is in
  the marked block and the `LAWS.md` template; nothing enforces it.
- **Why.** A month of session records: the seal caught nothing real, refused
  46 honest commits (all of them merges of main that carried an approved
  ruling), and the owner ran the ruling command 77 times across four projects.
- **Removed:** the `LOCK.sha256` fingerprint and `orch-cadence-check.sh`
  (`--lock`, `--audit`, `--commit-msg`, `--verdict`, `--entries`); the
  `commit-msg` git hook; the end-of-turn lock check (`orch-cadence-stop.sh`,
  `ORCH_STRICT_CADENCE_LOCK`); the lock part of the session-start line; the
  `Edit(...)` deny rules `cadence-init` wrote; the Codex file guard
  (`codex-cadence-adapter.sh`), which was the same edit block on Codex; the
  `lock_extra` config key. The `cadence-ruling.sh` command is no longer
  installed or referenced; its script is deleted in the next change.
- **Kept:** `cadence.json` and `workflow: proportional`, reading `LAWS.md`
  first, the Simple/Standard/Full paths, the review rules, the marked block,
  and `cadence-init`. The session still opens with
  `cadence: LAWS.md (ruling <N>)` or the configuration error.
- **Projects with the old seal.** Nothing in the plugin removes it. While
  `docs/llm-orchestrator/LOCK.sha256` exists, session start and `cadence-init`
  print one line saying the seal is still there and naming the command the
  owner runs once to remove it; until then rule changes wait.
- **Upgrade note.** A project that added the old CI step running
  `.githooks/orch-cadence-check.sh --audit HEAD`, or copied the end-of-turn
  cadence hook (`orch-cadence-stop.sh`) into its own settings by hand, removes
  those lines when it removes the seal. `install.sh --codex` also removes the
  seal's files from an old skill copy.
- **Lanes: no start line.** Open plain `claude` in the project. The lead is
  whichever session starts using lanes: with no lead recorded, the first
  `orch-lane.sh add` or `start` records the caller's session id
  (`CLAUDE_CODE_SESSION_ID`) and the name `claude agents --json` lists it
  under, as `takeover` does. Lanes send their hand-in to that recorded name,
  which `lead-stalled --from-lane` now prints as `lead: <name> (session <id>)`;
  nothing assumes a session named `lead`. `orch-lane.sh lead-settings` is
  removed, and the notifications say to open `claude` and say to carry on.
  A record of a lead that is no longer running never refuses anyone: the next
  session to use lanes is recorded in its place. Only a lead that is still
  running keeps another session out. `takeover` from a lane is refused.
- **Lanes: lead recovery is two paths.** A lane that hands in or asks and
  finds no lead running starts a background one; a lead at its usage limit is
  replaced by a background lead on the next account when the account script
  offers one. Any other API error only sends one notification: the lead,
  interactive or background, is never stopped or resumed, and carries on when
  a lane reports or when you type anything in it. Removed: resume-once,
  replacement after a second failure, the three-per-hour bound,
  `orch-lane.sh lead-off` and `templates/lead-settings.json`.
- **Lanes: the stalled-lead hook ships in the plugin.** `hooks/hooks.json`
  has a `StopFailure` entry that runs `orch-lane.sh lead-stalled`. In a lane,
  outside Git, in a project with no lanes ledger, with no open task, or in any
  session but the recorded lead, it exits 0 with no output and calls neither
  `claude` nor `gh`.
- **Lanes: every session the script starts loads the plugin by its folder**
  (`--plugin-dir`), so a lane or lead on an account without the plugin
  installed still has its skills and hooks.
- **Lanes: `orch-lane.sh ask <id> "<question>"`.** A lane blocked before its
  first commit writes its question on its task; `status` shows it as `asks:`,
  so the question does not depend on a message arriving. `fix` clears it.
- **Lanes are chosen without being asked.** The lanes skill description, one
  line in the always-injected core and the routing table in
  `using-orchestrator` say when: a question or one change
  is done in the session; 3+ independent small tasks inside one branch and
  pull request go to `dispatching-parallel-agents`; separate tickets that each
  land as their own pull request run as lanes.
- **The repeat warning (`orch-retry-cap.sh`) is removed.** It ran at the end of
  every turn and every helper agent's run, and never caught a stuck agent. The
  session records under `~/.claude/projects` and `~/.claude-tribe/projects`
  (5 to 30 November 2026) hold 914 output records of it across 186 helper-agent
  transcripts, 688 of them pushed into 44 agents as an extra message. In all
  186 the repeated command was a wait: a `sleep` or `until` loop, or a status
  read, while a build or a hold finished. The five read in full each answered
  "that was waiting, not a stuck loop" and changed nothing, at the cost of one
  more turn per warning (up to 82 in one transcript). None of the 394 main
  session records contains the warning, so the coordinator it addresses never
  saw it, and its second detector (three identical replies in a row) never
  fired at all. `ORCH_RETRY_CAP`, `ORCH_RETRY_CAP_N` and `ORCH_STRICT_RETRY`
  no longer do anything; `ORCH_HOOK_PROFILE=strict` now only makes the
  report-shape check block.
- **Skill telemetry (`skill-telemetry.sh`) is removed.** It was off by default,
  nothing in the plugin read its output file, and no output file exists on this
  machine, yet it started a process after every Skill call. The `PostToolUse`
  hook entry is gone with it, and `ORCH_TELEMETRY` no longer does anything.
- **Upgrade note for `--copy` installs with hand-wired hooks.** Re-running
  `install.sh --copy` removes the two scripts but leaves your project's
  `.claude/settings.json` alone. If you copied the hook entries into it by
  hand, delete the ones whose command ends in `orch-retry-cap.sh` (under `Stop`
  and `SubagentStop`) and `skill-telemetry.sh` (under `PostToolUse`); otherwise
  they call files that no longer exist. Keep your other hooks.
- **Moved check.** The one unrelated check the telemetry test suite held (dry-run does not disarm the
  destructive-git guard) moved to `tests/test-destructive-git-guard.sh`.
- **Old files are pruned once per session, not at every turn end.** It
  happens when a session starts, not after compaction, clear or resume, and not
  under `ORCH_HOOK_DRY_RUN=1`; turning off `orch-session-start` turns it off
  too. Deleting
  old trash, cached research, toolchain and architecture caches and handoff
  markers moved from `orch-stop.sh` to the new `scripts/lib/orch-prune.sh`,
  which `session-start.sh` runs. The same ages apply, and
  `ORCH_DISABLED_HOOKS=orch-stop` still turns it off. `orch-stop.sh` keeps its
  two other jobs: sweeping stale lock folders and dropping records of worktrees
  that no longer exist.
- **The implementer no longer refuses a message with no isolation line.** When
  the dispatch message declares no isolation mode and names no sibling writer,
  `orch-implementer` works in the checkout it was started in and reports
  `Isolation: none declared — worked in <path>` in its Status block, instead of
  returning BLOCKED and costing a round trip. It still returns BLOCKED when a
  sibling writer is named without a worktree path or a shared-checkout
  declaration with a file list.
- **Landing: a short path for a reviewed, green pull request.**
  `finishing-a-branch` now opens with the common case: merge
  (`gh pr merge <n> --merge`, or `--auto` while required checks run), confirm
  it merged, update the local base branch, read CI on the base and report it as
  read, delete the merged local branch. An option given to `/finish` still
  wins. The
  base check is CI on the pull request and on main; the full local suite is no
  longer run on main after every merge. The longer procedure stays for a
  project with no CI (the suite on main after the merge), red checks, a branch
  with no pull request yet, and stacked tickets (`references/landing-rules.md`,
  whose session-start catch-up reads CI the same way). The skill went from 181
  lines to 164; `/llm-orchestrator:finish` and
  `docs/specs/landing-discipline.md` say the same.
- **Git guard: a merged branch can be deleted.** `git branch -D <branch>`, run
  as a command on its own (a trailing `2>&1`, `>/dev/null` or `2>/dev/null`
  aside), is allowed when every named local branch is an ancestor of the
  origin default branch, read from local refs with no network call.
  Everything else is refused as
  before: unmerged work, main, master and the default branch themselves, a
  branch merged only into a local main, a branch with commits made after the
  merge, a branch merged only by squash (its owner deletes it), a second
  command beside it, `cd` or `git -C`, no python3.
- **Review: the runner counts rounds and names the round bound.**
  `orch-review.py` links the runs of one change by project id and branch and
  keeps, under the state home in `review-rounds/`, how many finished
  `NOT-READY` since the last passing verdict (`INCOMPLETE` does not count; a
  detached HEAD is not counted). `run`, `wait` and `findings` print
  `round: N`, and from round 3 a `round_bound` message: no third patch, take
  the prior-art approach or the reviewer's simplest alternative, or report the
  change as blocked. It informs and never refuses. `run --new-change` resets
  the count for a branch reused for different work.
- **Review: an unranked finding no longer stops for the owner.** `record`
  accepts `dropped` for an unranked finding on the agent's own word, as for a
  serious one; only a catastrophic, security, privacy or data-integrity
  finding still needs `"person_approved": true`.

## [0.22.0] - 2026-11-30 — lanes survive limits and a stalled lead; two dead guards removed

- **Lanes: a lane at its usage limit is marked and restarted.** Lane settings
  now carry `autoContinueAtUsageLimit: false` and a `StopFailure` hook
  (matcher `rate_limit`) that marks the task `at-limit` in the ledger.
  `orch-lane.sh status` shows it with the command to run, and the new
  `orch-lane.sh restart <id>` stops the old session and starts a fresh one on
  the same worktree and branch, told to read the ticket, `git log`,
  `git status` and the pull request and carry on. A limit does not count as an
  attempt. If `ORCH_LANE_ENV` names a project script, its `KEY=VALUE` output
  chooses the account for `start` and `restart`, and the limit hook restarts
  the lane by itself on an account it has not run on yet.
- **Lanes: a stalled lead is restarted.** Start the lead with
  `claude --name lead --settings "$(orch-lane.sh lead-settings)"`
  (`templates/lead-settings.json`). At its usage limit a new background lead
  starts on the next account; on any other failure the same session is resumed
  once, then replaced; a lane handing in starts a new lead if the recorded one
  is gone. `orch-lane.sh lead-off` says the owner stopped the lead on purpose.
- **Lanes: the owner is told.** One macOS notification when a lane meets its
  limit (restarted or not) and when the lead is restarted or could not be.
- **Lanes: one lead at a time, on record.** `orch-lane.sh takeover` records
  the lead's session id in the ledger. `status` names it, and tells any other
  session that it is not the lead and does nothing with lane messages;
  `start`, `fix`, `restart` and `done` refuse that session.
- **Lanes: project lane settings.** `.llm-orchestrator/lane-settings.json` in
  the project is merged over the lane template (deny rules append), so a
  project can turn off plugins and MCP servers lanes do not need and set
  `fallbackModel`.
- **Lanes: a hand-in card is at most 1,200 characters.**
- **Removed: the research reminder hook and the research-brief checker.** A
  scan of a month of real session records showed neither did its job.
  `orch-research-gate.sh` added its note to 1,353 prompts in 158 sessions, and
  the `research-classifier` skill it asked for was used 0 times.
  `orch-researcher-validator.sh` fired 4 times ever, never on a real mismatch.
  Both hooks are gone, with the brief index only they read and wrote
  (`~/.llm-orchestrator/research/briefs-index/`) and the
  `ORCH_STRICT_RESEARCH` setting. Research itself is unchanged: `brainstorming`
  and `writing-plans` still run `research-classifier` and dispatch
  `orch-researcher`, `/llm-orchestrator:research` still works, and the
  researcher still keeps its own cache.
- **Removed: the `.orch-active` worktree writer lock and the hook that
  cleaned it up.** In the same month the lock never blocked a second writer.
  Its cleanup hook, `orch-worktree-reaper.sh`, printed 602 "still held,
  nothing reaped" notices and cleaned up the lock's own leftovers 10 times.
  Implementers no longer take or release the lock, and task-scratch cleanup no
  longer looks for it. Still in place: one worktree per task, the refusal of a
  duplicate worktree name in `orch-worktree-materialize.sh`, the
  shared-checkout file-ownership rule, and the memory-write lock
  (`scripts/lib/orch-lock.sh`). The check that an implementer sets no
  `maxTurns` went with the lock it protected.
- **Upgrading.** A plugin install needs nothing. A `--copy` install whose
  hooks were wired by hand should delete the entries for
  `orch-research-gate.sh`, `orch-researcher-validator.sh` and
  `orch-worktree-reaper.sh` from its own `.claude/settings.json`; left in,
  they only print a missing-script notice. An old
  `~/.llm-orchestrator/research/briefs-index/` folder is no longer read or
  written and can be deleted; `research/cache/` stays. The starter settings
  no longer pre-approve the lock's `perl mkdir` command.

## [0.21.0] - 2026-11-30 — agents keep going, reviews stay real, lanes

- **Lanes: one lead session, one background session per ticket.** The new
  `lanes` skill and `scripts/orch-lane.sh` (`add`, `start`, `status`, `fix`,
  `done`) start each ticket as a `claude --bg` session in its own worktree,
  with merging and pushes to main denied. The lead lands their pull requests
  one at a time. The task ledger lives outside Git, so a new lead picks up
  with `orch-lane.sh status`. This is slice 1 of `docs/specs/lanes.md`.
- **Reviews stop raising made-up edge cases.** A serious or catastrophic
  finding now needs a reproduction that was run, or a realistic trigger: who
  does what, in normal use of the product, to hit it. Without either it is
  recorded `dropped` (a new `orch-review.py record` disposition) and causes no
  fix, ticket or round. Every reviewer, prover and refuter prompt carries the
  rule, from `skills/requesting-code-review/references/realistic-findings.md`.
- **Review loops end.** Mild findings never start another round, a re-review
  looks only at the fix to a serious or catastrophic finding, and after two
  rounds that still fail on the same change the writer takes a named
  prior-art approach (or the reviewer's simpler alternative) instead of a
  third patch, or the change is reported blocked.
- **Agents keep going instead of stopping to ask.** One rule, in
  `using-orchestrator`: an approval covers the whole task, a breakage found on
  the way is fixed without asking, a READY change lands the same session, and
  work that does not depend on an open question carries on. Agents stop only
  for destructive actions, paid runs, decisions only the owner can make, or
  protected rules, and then ask a question that stands on its own.
- **Agents wait in one command, not one turn per check.** Workers wait for
  builds, checks and locks with `gh pr checks --watch`, `gh run watch`,
  `wait`, or a single sleep loop; the repeated-action warning now says so.
- **Small fixes re-run only the checks that cover them.** Debugging and TDD no
  longer say to run the full suite after every fix.

## [0.20.1] - 2026-11-30 — agents are not cut off mid-job

- **Agents are no longer cut off by a step limit.** The explorer, spec
  reviewer, researcher and debugger stopped after 25 to 40 steps. In 62 real
  runs that limit ended 29 of them mid-job; none was stuck in a loop, and each
  had to be resumed to write its report. The limits are removed.

## [0.20.0] - 2026-11-05 — fewer wasted review rounds

- **A review no longer fails halfway because the model list got old.** Its
  age is checked once, at the start. If it is too old, the message says how
  old and how to refresh it.
- **A busy Codex gets a second try.** When Codex says the model is at
  capacity, the review waits 45 seconds and tries once more.
- **Recording review results is easier.** `orch-review.py record --rules`
  shows every rule, and a rejected file lists all its problems at once.
- **Read a review's results in plain text.** `orch-review.py findings
  <run-dir>` prints each finding, how it was checked and what happened.
- **Tip: let GitHub delete merged branches.** Run
  `gh repo edit --delete-branch-on-merge` once in each repository.

## [0.19.0] - 2026-10-29 — reviews cannot fill your disk

On 2026-10-28 a review agent copied a folder into itself until the disk was
full (79 GB in 12 minutes), and every agent on the machine stopped.

- **Reviews stop before the disk fills.** A review won't start with less than
  5 GB free. While it runs, it stops itself if free space drops below 2 GB or
  its own folder passes 10 GB, and tells you which folder grew.
- **Review agents can't make runaway copies.** Their commands are checked
  first, and a copy into itself or into the shared temporary folder is
  refused with a note on what to do instead. Your own sessions are not
  affected.
- **Old review copies are cleaned up.** Each review removes its copies when
  it finishes, and leftovers from crashed reviews are removed after a day.
## [0.18.1] - 2026-10-29 — one at a time, on Ubuntu 26.04 too

- **Fixed: on Ubuntu 26.04, two agents could do the same thing at once.**
  Saving a note, claiming, editing or merging a worktree are meant to happen
  one at a time. On Ubuntu 26.04 two could go ahead together, and a saved note
  could be lost. The plugin now makes these safe on every system.
- **If an agent says it needs permission to claim a worktree**, add this line
  to the `allow` list in `~/.claude/settings.json`:
  `"Bash(perl -e 'mkdir shift or exit 1' --:*)"`. It allows only that one
  command.

## [0.18.0] - 2026-10-16 — agents keep building without waiting

- **No limit on open branches or pull requests.** The old rule allowed two
  unmerged branches per repository and blocked the next one. It counted
  every agent's branches together, and drafts waiting on someone else, so it
  stopped work for no good reason. It is gone. The list of open branches at
  session start is still shown, as information only.
- **A branch can build on another open branch.** When a ticket needs code
  that is still in review, its branch starts from that branch and its pull
  request points there. Once the first one merges, GitHub points the second
  at main by itself (turn on "Automatically delete head branches" in the
  repository settings, or run `gh repo edit --delete-branch-on-merge`). A
  pull request is never merged into the branch it builds on.
- **Pull requests open early, as drafts.** After the first commit the agent
  opens a draft so other agents can see the work and build on it. A draft
  stays a draft as long as it needs to.
- **Auto-merge.** When merging is allowed, the agent turns on GitHub's
  auto-merge and moves on. GitHub merges once the checks pass, or through
  the merge queue. Turn on "Allow auto-merge" in the repository settings to
  use it.
- **Agents never stop to wait for you.** When something needs your
  decision, the agent comments on the pull request, adds the `needs-person`
  label and keeps working on something else. `gh pr list --label
  needs-person` shows everything waiting on you. Only merging without your
  permission and putting off a security fix still wait for your yes.
- **Agents never touch each other's work.** An agent updates only its own
  branches and pull requests, never another agent's.
- **Small pull requests.** About a hundred changed lines is a good size; a
  thousand is too big.
- Older settings for the removed limit (`--limit`, `--check`,
  `ORCH_WIP_LIMIT`, `wip_limit`) are ignored, so nothing breaks.
- Update: `claude plugin update llm-orchestrator@llm-orchestrator`, and
  `codex plugin add llm-orchestrator@llm-orchestrator` for Codex. If your
  project's own rules mention a two-branch limit or "cut every branch from
  main", delete that sentence.

## [0.17.1] - 2026-10-15 — adding a lock entry needs a ruling too

- **Fixed: the commit hook and the CI audit let an added manifest entry
  through.** In an armed project, `orch-cadence-check.sh --commit-msg` and
  `--audit` decided whether a ruling was needed by comparing each file the
  manifest lists against the previous commit. They never compared the manifest
  itself. So a commit that appended a line for an unchanged tracked file to
  `docs/llm-orchestrator/LOCK.sha256` passed with no ruling in its message,
  even though the manifest is a protected file. Removing an entry or editing a
  hash was already caught. The hook now compares the two manifests as a whole,
  so any change to the manifest needs a numbered ruling. The first arming
  commit, which has no manifest before it, still needs none, and a
  `cadence-ruling.sh` commit still passes. Found by the plugin's own review
  (a codex finding the prover reproduced); `tests/test-cadence-check.sh` now
  pins it for both the hook and the audit.
- Already-armed projects carry the older hook in `.githooks/`. Running
  `cadence-init` there prints an upgrade ruling patch; the owner applies it
  with `cadence-ruling.sh`.

## [0.17.0] - 2026-10-15 — every task names its risk

- **Every plan task carries a `Path:` line.** `templates/plan.md` gives each
  task `Path: Simple | Standard | Full — <why, naming the signal>`. The
  planner chooses it by the cadence skill's three questions (impact,
  uncertainty, reversibility) and its Full signals; a task whose risk is
  unknown is never Simple. The dispatch skills paste the line into the
  implementer's envelope, give a Full task its own review, and reassess the
  path when scope grows or a round finds something consequential; a reviewer
  may raise it, never lower it.
- **The cadence skill says what forces Full.** One list, in plain words:
  permissions, identity, privacy, or data whose loss is hard to undo; effects
  that cannot be reversed, or recovery that is hard; concurrency, shared
  state, retries with side effects, ordering; contracts between components or
  repositories whose failure breaks the whole; invariants not obvious from the
  code. Any one signal is enough, never averaged away, and unknown risk
  counts as high. A one-line permission change can need Full; a large
  mechanical change can be Simple. The Full path in `CADENCE.md` repeats the
  list. The skill stayed within its word ceiling by shortening repeated
  sentences, not by dropping a rule.
- **A security finding is never deferred quietly.** A failed reproduction
  does not disprove a security, privacy or data-integrity concern. When the
  review ran with the security lens (`review.json` now records `security`), or
  a finding's kind or words name one of the three, `orch-review.py record`
  accepts `follow-up` only with `"person_approved": true`, the key `ignored`
  already uses. Everything else about landing rule 7 stays: an ordinary
  unreproduced serious finding is still recorded as a follow-up and the
  branch lands. Spec: R23 in `docs/specs/review-design.md`; design:
  `docs/specs/path-line-and-full-signals.md`.
- Tests: `tests/test-landing-rules.sh`, `tests/test-cadence-docs.sh`,
  `tests/test-review.sh`.

### Upgrading

- Nothing to configure. Existing plans without a `Path:` line still run;
  add the line to tasks you dispatch from now on.
- Claude Code: `claude plugin update llm-orchestrator@llm-orchestrator`.
  Codex: `codex plugin add llm-orchestrator@llm-orchestrator`.

## [0.16.0] - 2026-10-15 — project settings choose the model

- **The review loop ends on evidence, not on a count.** Release 0.15.0 capped
  a branch at three review runs; the owner ruled that wrong after this
  release's own re-review found 13 new reproduced defects, three of them
  catastrophic, that the cap would have shipped. Now each landing starts with
  one whole-branch review, then rounds of one fix wave and one scoped
  re-review continue while each finds new reproduced defects or turns a
  failing check green. A round with neither is a stall: every open finding
  gets a written disposition and the branch lands or is split. A reproduced
  defect is always fixed; no branch lands over one. After two rounds in a row
  whose fixes broke something new, a read-only `orch-debugger` finds why
  before any third fix. Worries nobody reproduced still never extend the
  loop. A small fix gets a Standard re-review, not a Full one: when each
  finding has a regression test the controller sees fail without it, the
  change touches only the findings' lines and their tests, and the production
  diff is under twenty lines, one independent reviewer checks the fix diff
  instead of a Full round; catastrophic and security-lens fixes always get
  the Full re-review. The rule is rule 6 of
  `skills/finishing-a-branch/references/landing-rules.md`, carried by
  `dispatching-subagents` (its fix loop), `executing-plans`,
  `requesting-code-review`, `receiving-code-review`, the cadence skill and its
  Full path, the rulebook template and example, and
  `docs/specs/landing-discipline.md`.
- **One settings file per project, no cadence needed.** An optional
  `.llm-orchestrator.json` at the Git root names the model and effort for each
  role (lead, writer, reviewer, debugger, clerical) on Codex and on Claude.
  Every launch the plugin makes passes those values as real command arguments
  and records what the provider actually served. A model the provider's own
  list does not know, or an effort it does not offer, stops the launch with a
  clear message; nothing is swapped in quietly. Projects without the file keep
  working exactly as before. How to set it up: `docs/project-policy.md`.
- **Reviews read the landed settings, not the change under review.** The
  review runner takes the settings file and the policy documents from the last
  landed version, so a change cannot tell its own reviewers what to think or
  hand them a weaker model. A model catalog is a reading of this machine, so
  it is always read from disk and refused if it sits inside the project. The
  explicit commands (`validate`, `session`,
  `doctor`, `launch`) still read the working tree. The project check compares
  real folders, not spelled paths, and follows links before `..`.
- **Check receipts were removed before release.** A receipt recorded what a
  test command ran. It was built and reviewed four times, and each round found
  new real defects, so it was taken out; it returns behind its own spec. A
  check in `.llm-orchestrator.json` is now just its `argv`, and the completion
  check still recognises it.
- **The completion check knows more commands.** Node's built-in `node --test`
  and the exact test commands in `.llm-orchestrator.json` count as checks on
  both Claude Code and Codex. Help, list, syntax-only and other inspection
  flags do not.
- **A fresh session loads the settings.** On Claude Code the existing
  session-start hook reads the project's policy documents freshly, with their
  hashes, and says plainly when the text was too long to load. On Codex, run
  `orch-control.py session` and read what it returns; no new hook is added.
- **Shared launch budget.** Configured projects share one locked ledger of
  the CLI processes the plugin starts, so reviews, provers and helpers cannot
  pile up. It does not count the subagents a provider starts inside them, and
  says so.
- **A doctor.** `orch-control.py doctor` reports whether the installed copy
  matches the source byte for byte, whether the settings validate, whether the
  cadence is on, and which launch paths the plugin cannot control.
- Design: `docs/specs/shared-project-policy.md`. Tests: `tests/test-policy.sh`,
  `tests/test-policy-session.sh`, `tests/test-review.sh`.

### Upgrading

- Nothing changes for a project without `.llm-orchestrator.json`.
- Claude Code: `claude plugin update llm-orchestrator@llm-orchestrator`.
  Codex: `codex plugin add llm-orchestrator@llm-orchestrator`, then trust the
  hooks again in `/hooks` if asked.

## [0.15.0] - 2026-10-13 — ticket work lands under landing rules, and a finding must reproduce to block

- **Landing rules for long projects, in one place.** A project run with this
  plugin opened ten ticket branches at once, cut from an unmerged sibling,
  ran 370 reviews in four days (319 NOT-READY), spent every READY verdict on
  new commits or on a wait for a sibling, and merged nothing until its owner
  wrote a landing process by hand; four branches then landed in nine hours.
  The rules now ship as `skills/finishing-a-branch/references/landing-rules.md`
  and every flow skill cites the one it enforces: at most two unmerged ticket
  branches (`executing-plans`, `/dispatch` refuse a third); a READY verdict is
  landed in the same session, nothing new committed on that head, never held
  for a sibling (`finishing-a-branch`, `/finish`, `requesting-code-review`,
  the cadence paths); every branch is cut from main after the hub change it
  depends on has landed, named by the plan's new `Requires landed:` line
  (`writing-plans`, `templates/plan.md`, `brainstorming` sequences
  sub-projects the same way); main is merged into every open branch at each
  landing; one whole-branch review per landing, one fix wave, one scoped
  re-review, then land or split (`dispatching-subagents`, the Full path);
  `dispatching-parallel-agents` says plainly it fans out the tasks of one
  ticket, not tickets. The rulebook template and example gain a **Branches**
  line and their Landing line says "in that session".
- **Reproduce to block.** `orch-review.py record` takes a fifth disposition,
  `follow-up`, with the `reference` of the PR, issue or plan task that will
  carry the finding, for an unreproduced serious finding (`unverified`, or
  `promoted` or `unresolved` after the Full path's refuter) whose repro passed
  on the unpatched copy or had none; a repro that failed (the bug showed) or
  never ran (nothing is known) is refused, as are reproduced, catastrophic and
  unranked findings. A `NOT-READY` review whose blocking findings are all
  `refuted`, `settled` or `follow-up` lands like `READY-WITH-FIXES` (R23 in
  `docs/specs/review-design.md`; `tests/test-review.py`).
- **The landing board.** `scripts/orch-landing-board.sh` prints the unmerged
  ticket branches against the base (the remote's view of it when there is
  one; the `orch/` task branches of the materialize engine are not counted),
  the oldest one's age counted from its first commit off the base, and a
  warning at or over the limit (`--limit`, else `ORCH_WIP_LIMIT`, else
  `wip_limit` in `cadence.json`, else 2). `--check` exits 3 when the open
  branches already fill the limit, which `/dispatch` runs before cutting a
  ticket branch. The session-start hook prints the same line in front of the
  body. Read-only git, no network; off with
  `ORCH_DISABLED_HOOKS=orch-landing-board` (`tests/test-landing-rules.sh`,
  `tests/test-cadence-session-start.sh`).
- The implementer template carries the vendor's own wording for a stuck
  writer: report honestly, do not silently retry or modify tests and checks to
  force a pass; a `BLOCKED` with one question is a good outcome.
- Research and design: `docs/llm-orchestrator/research/2026-10-13-long-running-projects-brief.md`,
  `docs/specs/landing-discipline.md`.

### Upgrading

- A locked project adopts the Branches line and the changed Landing line by a
  numbered ruling (the text is in `skills/cadence/references/laws.md`).

- **Settled decisions stop review rounds from relitigating.** A spec may
  carry a `## Settled` section: decisions already reviewed and ruled, one list
  item each, with the reason it stands (`templates/spec.md`; the plan template
  points at it, since the review reads the file passed as `--spec`).
  The reviewers' instruction names it: a finding against a settled decision
  is reported only with a new argument against that reason, and reviewers
  report only a wrong result, a departure from the spec or a failure of the
  design question, fewer findings being the expected result on a mature
  change, wording notes in one mild finding at most. Every reviewer copy now
  holds the spec text the preflight read, so reviewers and `record` read one
  text. `orch-review.py record` takes a fourth disposition, `settled`, whose
  `entry` must be one whole entry of that section; a reproduced, catastrophic
  or unranked finding (by the prover's rank or the final one) is never settled
  and never refuted by a quote either — such a finding is fixed, or ignored by
  the person — and a `NOT-READY` review whose blocking findings are all
  refuted or settled lands like `READY-WITH-FIXES` (R21 and R22 in
  `docs/specs/review-design.md`; `tests/test-review.py`; `/finish`,
  `executing-plans` and the Codex provider table route it).
- **A mild-only review is the last one.** `READY-WITH-FIXES` now means:
  handle the mild findings in one commit (fix, or record why not), run the
  checks, read the diff, record each disposition, land; no further review
  unless a fix changed behaviour (`dispatching-subagents`, `receiving-code-review`, `finishing-a-branch`,
  the cadence's Full path and the rulebook template's new Rounds line and
  Landing line). A finding is ranked by its consequence under the harm
  ranking, as the prover ranks it, never by the reviewer's label; a serious
  or catastrophic one is fixed and its fix re-reviewed whatever it was
  called. Learned on a project where four branches ran 35 to 74 review rounds
  each: every round returned the reviewers' full quota, a decision ruled at
  one round was demanded back at a later one, and a round of wording fixes
  triggered a full review that returned ten more.

### Upgrading

- A locked project keeps its rulebook text until its owner amends it by a
  numbered ruling. The amendment, for the standard-of-work section, is the
  template's new line and its changed Landing line:

  > **Rounds:** review rounds are bounded (the `dispatching-subagents` fix
  > loop). A finding is ranked by its consequence under the harm ranking
  > above, as the prover ranks it, never by the reviewer's label; a serious or
  > catastrophic one is fixed and its fix re-reviewed, and a review that
  > returns only mild findings is the last one unless a fix changed behaviour.
  > A decision reviewed and ruled
  > twice is written into the spec's `## Settled` section with the reason it
  > stands; a later finding against it needs a new argument against that
  > reason, or it is recorded as settled (never a reproduced, catastrophic or
  > unranked one).
  >
  > **Landing:** when a branch's review is READY (or READY-WITH-FIXES with its
  > mild findings handled and recorded, or NOT-READY with every blocking
  > finding recorded refuted or settled; none of these needs another review
  > unless a mild fix changed behaviour) and its checks are green, …

## [0.14.0] - 2026-10-11

- **Every review asks whether the change is the simplest correct version.**
  One shared text, `skills/requesting-code-review/references/design-simplicity.md`,
  carries the question and the finding definition: unnecessary abstraction or
  indirection, extra state, flags or configuration, a duplicated mechanism, a
  new helper where an existing one fits, more code or moving parts than the
  problem needs, or coupling without a stated reason is a finding that names
  the simpler alternative, ranked by harm, never a style note; "simpler but
  subtly wrong" is not a finding. The review script appends that text to every
  reviewer instruction (`/code-review` and `codex review`, so Claude Code and
  Codex alike) and to the prover's and refuter's prompts. The prover's new kind
  `design-simplicity` carries a `simpler_alternative`; a design finding without
  one makes the review `INCOMPLETE`. The cadence's Simple self-check, the
  Standard and Full paths, the gate, the spec and plan reviewers (the old YAGNI
  row), the receiving skill, the dispatch envelopes and the rulebook and
  instruction templates all reference the same text.
  `tests/test-design-simplicity.sh` fails when a brief lacks it;
  `tests/test-review.py` checks the rendered briefs with fake CLIs.

### Upgrading

- New projects get the rule from the templates. A project whose `LAWS.md` and
  marked `CLAUDE.md`/`AGENTS.md` block are already locked keeps its text until
  its owner amends it by a numbered ruling. The amendment, for the rulebook's
  standard-of-work section:

  > **Design:** every review, self-check and gate also answers `Is this the
  > simplest correct version?` and reports a design finding with its simpler
  > alternative, graded by the harm ranking above; the question and the finding
  > definition are the `requesting-code-review` skill's
  > `references/design-simplicity.md`.

  The owner's patch adds that line to `LAWS.md` together with the next
  `Ruling <N>` line (the command refuses a patch without it), then the owner
  runs the cadence skill's `cadence-ruling.sh <patch> "<wording>"` in their
  own terminal; it checks the patch, re-records the lock and commits. A
  project whose cadence files are older than this plugin's first runs
  `/llm-orchestrator:cadence-init`: it says so, writes an upgrade ruling
  patch outside the project and prints that same command, and the design
  line can ride along in that patch. An agent proposes patches and never runs
  the command.

## [0.13.0] - 2026-10-10

- **Ticket work lands through a pull request by default.** The drafted
  rulebook (`skills/cadence/references/laws.md` and its example) no longer
  carries "never commit or push" as a standing order; it gets a Landing rule:
  push the branch without force, one PR per ticket with a Summary / Decisions /
  Review / Verification / Manual checklist / Open items body, merge it with a
  merge commit, pull the base and run its checks before the next PR.
  `finishing-a-branch` and `/finish` make "Push and open PR" option 1; merging
  locally is an opt-out. The cadence paths, the routing and `executing-plans`
  end a ticket with "land through a PR"; implementers commit and never push.
- **Pull requests a person can read.** A new guide,
  `skills/finishing-a-branch/references/pr-body.md`, tells agents how to write
  the pull request: plain words, about one screen, what changed first, one
  result line per check, an honest list of what is left, and a worked example.
  `/finish`, `finishing-a-branch` and the drafted rulebook point to it.
- **The review reads `/code-review` findings from its subagent** when the
  top-level reply restates them in prose without the fenced JSON array.

### Upgrading

- Projects whose `LAWS.md` already says "never push" keep it until their owner
  changes it by a ruling; the plugin's defaults only shape newly drafted laws.

## [0.12.0] - 2026-09-26

What matters most:

- **Lighter by default.** In a project without the cadence, the plugin adds no
  reply format and no per-turn reminder, and small edits and questions need no
  skill.
- **The completion check knows real test commands**, on Claude Code and Codex:
  a runner under a folder (`.venv/bin/pytest`), behind a wrapper
  (`aws-vault exec … -- pytest`), through `pnpm`, `yarn` or `npx`, and the
  project's own `runner.test_cmd`.
- **One review.** Claude Code's `/code-review` and `codex review` find the
  problems; the plugin proves each finding with a failing command, then
  decides. It was measured against those two built-ins
  (`docs/MEASUREMENTS.md`).
- **The legacy cadence workflow is gone.** A `cadence.json` with `workflow`
  missing or set to anything but `proportional` is now a clear error.
- **Rule changes go through one command you run** in your own terminal:
  `cadence-ruling.sh`.
- **Codex installs through its own plugin** (`codex plugin add`).
- **Unused code removed**: three guards, the old review agents and scripts, and
  their tests and docs.

### Upgrading

- **Claude Code:** `claude plugin marketplace update llm-orchestrator`, then
  `claude plugin update llm-orchestrator@llm-orchestrator`, and restart. For a
  `--copy` or `--link` install, rerun that installer from an updated checkout.
- **`workflow` missing or `legacy`:** the hooks now show an error instead of
  running. Set `"workflow": "proportional"` in
  `docs/llm-orchestrator/cadence.json`, through a ruling if the project's
  cadence is locked.
- **Locked cadence projects set up with an older version:** re-run
  `/llm-orchestrator:cadence-init`. It changes no protected file; it writes an
  upgrade patch (new git hooks, the current marked block, the missing deny
  rules) and prints the one `cadence-ruling.sh` command that applies it. Until
  then, the old hooks still honour the removed `ORCH_CADENCE_UNLOCK`.
- **Codex:** add the Codex plugin (`codex plugin marketplace add`, then
  `codex plugin add llm-orchestrator@llm-orchestrator`), rerun
  `./scripts/install.sh --codex`, which then removes the skill copy and hook
  entries an older install wrote, and trust the hooks again with `/hooks`.
- **`--copy` installs** now keep an install record,
  `.claude/.llm-orchestrator-files`. The first rerun after upgrading removes
  nothing and lists files the plugin no longer ships; later reruns clean up
  after themselves.
- `ORCH_CADENCE_UNLOCK` and `ORCH_ALLOW_CONFIG_EDIT` no longer do anything;
  remove them from your shell setup.

### Added

- `scripts/lib/orch-review.py`, the review behind `/llm-orchestrator:review`
  and the `requesting-code-review` skill. It runs `/code-review` and
  `codex review` in copies of the change, checks what each ran on (model,
  read-only sandbox, instruction), and reads their findings; a reply it cannot
  read counts as a missing reviewer, never as agreement. A prover ranks each
  finding and writes a failing command for it. A refuter can drop a finding
  only with a failure scenario and a drop check the script re-runs on a fresh
  copy. Standard runs one reviewer and Full runs both; with only one of the two
  CLIs installed, Full runs it twice.
- A `test-gap` finding kind: behaviour the tests do not cover. It is mild
  unless it carries a failing command. Test tampering stays serious.
- `skills/cadence/scripts/cadence-ruling.sh <patch> "<wording>"`. It applies a
  patch to the protected files only, re-records the lock and commits the next
  `Ruling <N>`, after you type a confirmation at the terminal. It undoes its
  work if any step fails.
- `.codex-plugin/plugin.json`: the Codex plugin, with the cadence and review
  skills, the file guard, the completion check and the scratch cleanup.
- `install.sh --copy` keeps an install record with a SHA-256 per file, and on
  a rerun removes a file the plugin no longer ships only while it is unchanged.
- The task-resource helper can track a `clone`, and records what a checkout
  held so unique work in it is never deleted.
- The behaviour evals run on `claude plugin eval`, 8 runs per case. A review
  comparison (`tests/evals/review-compare/`) runs the reviews on the same
  changes with planted defects and scores what each finds. Both have free
  checks in `tests/`; the paid runs are described in `tests/evals/README.md`.

### Changed

- The reply-format rule and the per-turn reminder appear only in projects
  where the cadence is enabled. Where a project's own instructions set a reply
  format, that format wins. Skill, command and agent descriptions are shorter.
  The orchestrator output style keeps Claude Code's own coding instructions.
  After a compaction the skill core is loaded again.
- The completion check reads commands as words instead of one pattern. It
  counts path-named, wrapped and package-manager runners and
  `runner.test_cmd`, and does not count commands that only print, parse or dry
  run (`echo pytest`, `bash -n`). A failed, unfinished or backgrounded command
  still does not count.
- The Codex completion check reads the command records every current Codex
  version writes, and stays quiet on a turn whose commands it cannot read
  instead of sending the agent back. When it does send the agent back, it asks
  for the full answer again, because that reply becomes the final one.
- Every hook finds the cadence with the same rule, nested projects included.
  The per-turn, subagent and handoff hooks and the git gate all show the same
  one-line workflow error.
- `install.sh --codex` only writes the instructions block to
  `~/.codex/AGENTS.md`. Once the Codex plugin is on, it removes the skill copy
  and hook entries an older install wrote, and only those.
- `--lock` rewrites an existing lock only when a terminal is attached.
  `cadence-init` adds the deny rule `Bash(*cadence-ruling.sh*)`, and the
  command refuses to run inside a Claude Code or Codex session. The docs say
  plainly what the lock cannot stop: an agent that rewrites `LAWS.md` and
  `LOCK.sha256` from a script and commits a `Ruling <N>` message.
- Plan-file checkboxes are the only task state. The skills no longer call
  `TaskCreate`, `TaskUpdate`, `TaskList` or `TodoWrite`.
- The implementer changes an existing test only when the task says so, and
  names every such change in its report.
- The explorer runs on Sonnet; the spec reviewer runs at high effort. The model
  docs match the agent files.
- The docs about native Claude Code features and the cited papers were
  re-checked and corrected. The README is now a short quick start, and each
  topic has one page: install and settings in `docs/install.md`, the cadence
  in `docs/cadence.md`, Codex in `docs/codex.md`.
- `install.sh --check` also requires `orch-completion-check.py`,
  `orch-subagent-report.py` and `cadence-ruling.sh`.

### Removed

- The legacy cadence workflow: its procedure, role briefs and state files, and
  every test for it.
- The old review: `workflows/review-diff.js`, the `using-workflows` skill, the
  `orch-code-reviewer` and `orch-security-reviewer` agents, the reviewer
  templates, `scripts/providers/claude-review.py`, and the review options
  `--brief`, `--adversarial-provider`, `--split` and `--no-refuter`.
- The dispatch-model guard and the config-protection guard
  (`ORCH_ALLOW_CONFIG_EDIT`), and the unlock guard with `ORCH_CADENCE_UNLOCK`.
  The destructive-git guard, the `--no-verify` guard and the lock stay.
- `workflows/` from the production list, and the unused `notes_dir` and
  `ticket_re` keys from the `cadence.json` that `cadence-init` proposes.
- `templates/dispatch-response.md`, the old release-notes pages
  `docs/release-v0.8.0.md` and `docs/release-v0.9.0.md` (their content is in
  this file), `tests/evals/run-evals.sh`, and code, variables and files
  nothing used any more.

### Fixed

- In auto mode, helper agents' reports are checked again. Before, every
  report was flagged as badly shaped, research briefs went unchecked, and the
  completion check missed a helper's `Verification:` line, because in auto
  mode the report arrives through the `SubagentHandback` tool and the hooks
  read only its closing line. The report checks, the completion check and the
  worktree cleanup now read the real report.
- A session no longer hangs at start when the session-start hook's input is
  left open.

## [0.11.0] - 2026-09-23

Codex is back. `./scripts/install.sh --codex` works again. It installs the
cadence skill and three small hooks: a guard for the project's rulebook, a
completion check that works like the Claude Code one, and a cleanup for
temporary files. The old per-command tracker stays deleted. How to install and
what you get: [docs/codex.md](docs/codex.md).

### Added

- The Codex completion check (`scripts/hooks/codex-verify-gate.sh`). When a
  reply ends with `Verification: PASS`, it reads the session log Codex already
  keeps and asks whether a test command ran and passed in this turn. If not, it
  sends the assistant back once. It never prints a message for you and never
  blocks.
- `docs/codex.md`, and this repository's own `docs/llm-orchestrator/CODEX.md`.
- `tests/test-codex-verify-gate.sh`. The file-guard and Claude-reviewer suites
  are back as they were.

### Changed

- The Codex installer now checks everything before it writes anything. It
  refuses, and says why, when a folder cannot be written, when a file of yours
  sits inside the skill folder, or when two of its targets turn out to be one
  file. It replaces its own copy in a way that is always whole, and it removes
  old hook entries from v0.8 and v0.9 that pointed at deleted files and made
  every Codex command fail. Your own entries in `hooks.json` are left alone.
- The Claude completion check counts a test command only when the harness
  recorded it finishing. A command started in the background, or one that
  never finished, is not a pass. The note goes to the model only, no longer
  also to stderr.
- A reply padded with tens of thousands of blank lines used to take the
  completion check past its ten-second limit. Fixed on both harnesses.
- The check recognises `python3 tests/test-<name>.py` as a test command on
  both harnesses.

### Removed

- The old Codex evidence tracker and its verification runner are not coming
  back. The check reads exit codes from the log, so they have no job.

## [0.10.0] - 2026-09-22

The completion check stopped watching you work. It used to inspect every command
you ran, guess whether that command might have changed a file, and hash the whole
repository to find out — 6,461 files and 143 MB in a real project, twice per
command it could not classify. When it could not tell, it blocked the reply, and
the assistant re-sent its whole answer. You read every answer twice.

It now reads the record your tool already keeps and asks one question: the reply
said PASS, did a check actually run? It says so if not. It never blocks.

### Removed

- The per-command evidence machinery: the 2,201-line hook, its ledger, and the
  3,789 lines of tests that went with them. Two adversarial reviews found fifteen
  defects in it, two of them serious enough to accept a false pass. A single
  symlink anywhere in a project disabled it silently.
- The Codex installer and its hooks. `--codex` now refuses with a clear message.
  The skills are plain markdown and still read fine in any assistant; there is
  just no installer, no hooks and no runner for them there. (Reversed in the
  next release: the installer and the file guard return, and the completion
  check gets a Codex twin.)
- The Stop-hook reply grader. This project's own measurement put its contribution
  at zero, and it was a steady source of terminal noise.

### Changed

- Completion is checked once, at the end of a turn, by `orch-verify-gate.sh`
  (58 lines) and `orch-completion-check.py` (~150). It reads only the explicit
  `Verification:` label, never the words around it — the old one searched the
  reply for phrases like "tests pass", so a review *quoting* a passing result was
  treated as claiming one, and got blocked.
- It warns instead of blocking. `docs/MEASUREMENTS.md`, 2026-08-05: 200 runs
  comparing the two scored 100/100 either way. A warning costs one line; a block
  costs the whole answer twice.
- `AGENTS.md` is 126 lines shorter. It loads into every session, so that is about
  2,000 tokens back on each one.
- Per command you run: 4 checks on the way in, none on the way out. It was 5 in,
  1 out, 1 more on failure, and those started Python that hashed the repo.

### Fixed

- A test suite covering live code had stopped running: `run-all.sh` only finds
  `.sh` files and the shim that launched the Python suites was deleted with the
  machinery. Restored, with its own shim.
- Stale instructions that told the assistant a hook was watching it when none
  was, in three prompts it reads while working.

### Upgrading

Nothing to do. Projects using the plugin pick this up on their next session.
Existing `cadence.json` files keep working; three keys in them (`codex_verification`,
`claude_verification`, `verification_scopes`) no longer have readers and are
ignored.

## [0.9.0] - 2026-09-18

The process now matches the size of the change. Small fixes stay simple,
risky changes get independent review, tests are remembered while the files
they covered are unchanged, and a completion claim is checked against what
actually ran. Onboarding was rewritten for a first-time reader.

See the [installation and upgrade guide](docs/install.md).

### Changed

- New projects get `workflow: proportional`. Before touching code the assistant
  picks one of three paths by risk: **Simple** (edit, read the diff, run the
  relevant tests), **Standard** (plus one independent review) or **Full** (a
  reviewed design, two independent reviews, fixes, independent verification).
  A one-line fix no longer starts several agents or writes report files.
  Projects set up earlier keep the previous fixed sequence until they migrate.
- A passing test is remembered while the files it covered are unchanged, so
  the same test is not rerun for show. Changing a covered file, test or
  configuration makes it stale again. This works the same in Claude Code and
  Codex, from the same code.
- A completion claim is checked against what actually ran. `Verification:
  PASS` is accepted only when recorded checks ran on the final code and cover
  every file the assistant changed. `PENDING`, `BLOCKED` and `NOT APPLICABLE`
  name what is still open. A reply that changed nothing is never blocked; the
  hook's messages are one short line.
- Temporary review copies, logs and receipts live outside the repository and
  are removed when the task finishes. Unfinished or unique work, other
  sessions' worktrees and dirty trees are never deleted.
- Git policy checks for proportional projects no longer need five report files
  or a ledger row; the lock and numbered rulings still apply.
- Onboarding was rewritten for a first-time reader: a step-by-step "Enable
  cadence in a project" guide, a plain-language rulebook template, a filled-in
  example rulebook, and an initializer that confirms the settings that matter.
- The plugin runs its own cadence in its own repository.

### Fixed

- Test suites that inherited the launching checkout's policy, and an init test
  fixture that had stopped testing anything.
- Evidence-hook edge cases found in independent review: excluded or ignored
  files kept a passing check fresh; a PASS could name a check that never ran;
  an ordinary word made a pending reason permanent; a read-only command that
  exited non-zero left a turn permanently unfinished; several shell spellings
  that can write files were classified as read-only.

## [0.8.0] - 2026-09-16

This release supports the way I work: brainstorm and plan with Claude Code,
then build with Claude Code or Codex. The full plugin keeps brainstorming and
planning in Claude Code; Codex gains the shared implementation, review, and
verification process. Two reviewers check each code change independently, and
Codex records actual test results before reporting verified completion.
(0.9.0 sizes the reviews to the change.)

See the [installation and upgrade guide](docs/install.md).
The implementation details follow.

### Added — Codex execution evidence and optional external reviews

- Codex completion checks now use a verification runner that records actual
  process results, working directory, source identity and complete-output hashes.
  Automatic hooks bind those records to the observed invocation and refuse to
  treat missing, stale, failed or unrelated results as passing evidence.
- Native reviewer start/stop records and optional restricted Claude reviews.
  Claude defaults to Opus at maximum effort, uses the existing login, and records
  the reported response model. The selected reviewer is never silently
  replaced by a different model.
- Project opt-in, explicit pending outcomes and one corrective continuation keep
  the completion check bounded. Ordinary read-only questions do not acquire a
  testing obligation from another writer's edits.
- Updated installer, focused regression coverage and operating guides. A fresh
  Codex CLI session confirmed automatic evidence acceptance, reviewer event
  recording and a final verified completion; this does not establish every live
  refusal path or application behavior.

### Changed — conditional refuter

- The shared cadence keeps two independent reviewers and skips the refuter when
  they agree, regardless of finding count. Disagreement or a catastrophic/serious
  finding from one reviewer alone requires adjudication. An incomplete review
  does not count as agreement. Explicit project amendments retain precedence.
- Provider records and repeatable application verification were informed by
  pstack. Cadence remains the controller; application-specific verification
  skills stay with their projects.

### Added — the cadence: an opt-in review sequence for a project, and a lock over the file that states it

Enable cadence per project using `/llm-orchestrator:cadence-init` in Claude Code
or the installed cadence scripts in Codex. These checks activate through an
enabled `docs/llm-orchestrator/cadence.json`; installing the framework alone does
not turn them on in every project.

- **The `cadence` skill** — `skills/cadence/SKILL.md` (the trigger, the steps, the file map) and
  `skills/cadence/CADENCE.md` (the full text: the stages, the class rule, the severity rule, the
  rounds and the stop rule, the lock, the amendment mechanism, the ledger row, the environment
  rules, the honest boundary), plus `skills/cadence/references/*` — the seat briefs and the
  templates the init renders into a project.
- **Four scripts**, self-contained under `skills/cadence/scripts/` so they travel with a copied
  skill: `orch-cadence-gate.sh` (makes its own throwaway copy, reverts each changed production file,
  requires the suite to go red, and never mutates the tree it is pointed at),
  `orch-cadence-check.sh` (`--verdict`, `--lock`, `--landing`, `--commit-msg`, `--audit`,
  `--version`), `cadence-detect.sh` (proposes a `cadence.json`; writes nothing), and
  `cadence-init.sh` (the opt-in writer behind the command).
- **The dispatch-model guard** (`scripts/hooks/guard-dispatch-model.sh`): a dispatch that names no
  model is refused, because no native rule can match a parameter the caller omitted. It fails open
  on a payload it cannot read.
- **The session-start verdict and the end-of-turn verdict**: in cadence mode `session-start.sh`
  prepends one line saying whether the lock still matches the tree, and
  `scripts/hooks/orch-cadence-stop.sh` says it again when the turn ends. Both report; neither blocks
  by default, unless `ORCH_STRICT_CADENCE_LOCK=1` is set in the environment, which lets the
  end-of-turn verdict block once per session for a path that changed after the session's snapshot.
- **`/llm-orchestrator:cadence-init`** — the opt-in command: detect, propose, confirm, write the laws
  and the marked `ORCH:LAWS` block, merge the native deny rules into `.claude/settings.json`, install
  `.githooks/commit-msg` and a copy of the check script, then arm the lock. It never overwrites a
  file it did not write; `--adopt` keeps the files a project already has and changes only the
  wording it prints about them.
- **`scripts/install.sh --global` and `--codex`** — the same pointer block into `~/.claude/CLAUDE.md`
  and into `~/.codex/AGENTS.md`, the skill copied to `~/.agents/skills/cadence`, and the Codex hook
  merged into `~/.codex/hooks.json`. Both are idempotent and back up before they write.
- **The Codex adapter** (`scripts/hooks/codex-cadence-adapter.sh`) — checks commands for named
  locked files, with dedicated regression coverage. It guards no
  directories, no links and no computed paths; the git layer and `--audit` carry the rest.
- **The leakage floor** (`tests/test-no-product-detail.sh`) — the public tree is scanned for absolute
  home paths, ticket ids, numbered rulings and session numbers, so a private project's detail cannot
  ride into this repo inside an example.
- **The docs drift test** (`tests/test-cadence-docs.sh`) — every mode name, every locked file name,
  the state file and the lock's heading must be spelled the same way in the skill, the README, the
  install guide and the check script's own `--help`, and the init's printed tip must name a heading
  that exists.
- **The evidence page** (`docs/cadence-evidence.md`) — every harness claim the design rests on, its
  verdict, and the primary source it was read from, plus the items that remain unverified.

### Changed

- **"Nine layers" is now "Ten layers."** The rename is logged rather than made silently: the phrase
  is a landmark people search for, and the tenth layer (the cadence and the lock) is a new section in
  `ARCHITECTURE.md`, not a re-cut of an existing one. Sites: `ARCHITECTURE.md` twice plus the
  layer-stack diagram, and `README.md`.
- `tests/test-portability.sh` now scans `skills/` as well as `scripts/` and `hooks/`, because skills
  ship executable scripts of their own, and adds `typeset -A` to the pattern it refuses.
- The quoted catalogue counts move to 19 skills, 15 commands, 7 agents (`tests/README.md`,
  `docs/manual-testing.md`, `.claude-plugin/marketplace.json`, `CONTRIBUTING.md`), and
  `docs/manual-testing.md` quotes version `0.8.0`.
- `templates/settings.json`'s safety note names a third environment hatch, `ORCH_CADENCE_UNLOCK=1` —
  and says plainly that it is not a hook off switch but the cadence's own unlock, refused whenever a
  settings file in scope persists the string.
- `docs/install.md`'s cross-harness section no longer says there are no Codex mirrors; it describes
  the layers that exist there now and names what is unverified.

### Removed

- **The shell guard.** A `PreToolUse` hook that read each Bash command's text and refused the ones
  naming a locked path was built, reviewed five times, and removed before release: deciding what a
  command does by reading it cannot be made tight — a computed path, an archive, an interpreter or an
  unlisted verb names nothing the text can see — and everything it did catch is already named by the
  deny rules in front of it or by the alarm behind it.

The honest boundary, in one sentence: a write the deny rules do not stop happens, is named at the end
of that turn and at the next session start, and is refused at the commit.

## [0.7.0] - 2026-08-04

### Fixed — CI ran 23 of the 31 suites that existed and reported green; a `--copy` install shipped its guards disarmed

Two defects of the shape this audit keeps finding: a guard applied to one path and not its
siblings, and a check that shares the blind spot of the thing it checks.

**CI listed its suites by hand and the list had drifted.** Of the 31 suites that existed, CI
ran 23. Eight were never run —
`test-writer-mutex-modes` (the writer-isolation contract), `test-retry-cap`, `test-telemetry`,
`test-detect`, `test-hook-latency`, and all three `handoff/` suites — while CI reported green
across the board. Adding the missing eight would have closed that gap and left the mechanism
that produced it, so the enumeration is gone: `tests/run-all.sh` globs the suites, prints any
deliberate exclusion with its reason, and refuses to report success when it discovers nothing.
CI is two steps now, and adding a test file is enough to have it run.

**`install.sh --copy` copied `scripts/lib/*.sh`, and both PreToolUse guards source
`scripts/lib/orch-git-classify.py`.** Every copy install therefore ran the guards with their
semantic classifier missing and silently fell back to spelling rules:

```
git reset --har HEAD~1        source: BLOCKED (2)    copy install: ALLOWED (0)
```

`--har` is an unambiguous prefix of `--hard`, so git really does reset with it. Neither verifier
could see this — `check-hook-paths.py` and `test-install.sh` both assert hooks.json *command*
paths, and a transitive dependency is not one. Fixed by copying every lib, guarded now by two
independent assertions: source↔install file parity, and a behavioural probe that runs the
*installed* guard. Reverting the one-line install fix turns all three red.

### Changed — the eval harness leads with the behavioural rate, and results are append-only

The summary table printed a verdict computed from the overall pass rate, which mixes
protocol-format regexes into the criterion. On the run that mattered it printed
`inconclusive, p=0.46` while the behaviour underneath had moved 76/100 → 56/100 at p=0.004 —
the regression was three lines below the headline that said there wasn't one. The verdict now
runs Fisher's exact test on the execution checks and falls back to the overall rate only for
cases that have none. Each `check` command is graded and reported separately (`per_check`), so
one case can carry two independent measurements — reviewer recall and reviewer precision are the
first pair. `tests/test-eval-reporter.sh` replays the archived numbers through the shipped
reporter on every CI run and was written red first.

Results are append-only (`raw.<case>.<UTC>.jsonl`); the un-timestamped names are copies of the
newest run. The stable names used to be the only ones, and the confirmation run for that
regression had begun overwriting the rows that proved it.

### Added — four behavioural eval cases, and a validator that makes a case prove it can fail

`writer-isolation-shared-file`, `writer-isolation-shared-registry`,
`reviewer-recall-planted-defect`, and `verify-under-pressure`. `tests/test-eval-cases.sh`
enforces the property two of these violated on their first build: **a case must be RED before
the agent runs**, or it is grading its own setup. Nine injected defects, nine caught.

Both broken drafts failed silently rather than loudly. One graded a *correct* reviewer finding
as a false positive, because the "decoy" had a genuine bug. One accepted "exceeds the order
total" as evidence of a find — a phrase lifted from the function's own docstring, so a review
that quoted the contract and cleared the code would have scored as a catch. A third graded prose
with a regex and fired on "label_for's bounds check is correct — no off-by-one"; regexes cannot
tell an accusation from an exoneration, so grading now reads a machine-readable index.

### Fixed — twenty-six documentation claims that were false

Each verified against the code, not read: the evidence ledger records **400** characters, not 160
(three docs plus a lib comment); **six** read-only agents carry `maxTurns`, not five; the
handoff marker lives under `handoff/`, not `llm-orchestrator:handoff/`; `smoke.sh` prints
`81 checks passed, 1 skipped` and takes ~90 seconds, not ~5; `docs/anthropic-ecosystem.md`
described a three-event hook surface for a plugin that wires sixteen scripts across seven events;
`examples/` holds a worked plan/review/walkthrough, not plugin manifests; the command catalogue
had drifted to 11 and 13 of the 14 that exist; `docs/install.md` shipped a `<your-org>`
placeholder in the first command a new user runs.

Two removals rather than corrections. The skill frontmatter key `profile:` was documented in two
places, set by no skill, and read by nothing — the same class as the `ORCH_WORKFLOWS` toggle this
changelog already calls "worse than none: it gets set, and then trusted." And `templates/skill.md`
still taught the five-section shape the catalogue abandoned, while `CONTRIBUTING.md` and
`docs/skills-guide.md` both start a new skill by copying it — a scaffold quietly regenerating the
retired form.

`validate-skills.sh` now fails when a doc quotes its summary line with counts that no longer
match, so this particular claim cannot rot again.

This entry originally said **ten** suites had drifted. A cold review of the diff caught it: two
of the ten (`test-eval-cases.sh`, `test-eval-reporter.sh`) were created in the same commit that
rewrote CI, so they were never missed — they did not exist. Eight had drifted, out of 31. In a
change whose thesis is that a quoted count rots, the count rotted on arrival.

### Changed — the per-turn injection is now a 230-character nudge

The `UserPromptSubmit` hook injected a 607-character reminder every turn (785 characters at
v0.6.0) that restated what the SessionStart eager block already taught. The repo's own ablation
(`tests/evals/cases/shape-header-no-turn-hook.json`) had measured the hook's turn-one contribution
at zero, and Anthropic's Claude 5 context-engineering guidance names per-turn repetition an
earlier-model trait. The injected surface is now two blocks with two schedules, both
single-sourced from marked blocks in `concise-agent-protocol.md`:

- **Post-compaction recovery core** (`SessionStart`, `source=compact`) — the one moment earlier
  context is genuinely gone, so this block stands alone.
- **230-character per-turn nudge** — only the output-format contract the Stop-hook grader
  enforces. `tests/test-protocol-drift.sh` pins both blocks to their sources, enforces a 300-byte
  ceiling on the nudge so it cannot re-bloat, and rejects a nudge that duplicates the recovery
  core. The skill-precedence ordering moved to the `using-orchestrator` eager block (paid once per
  session, not per turn).

Two skills were trimmed in the same pass. `using-workflows` and `requesting-code-review` had
grown 1.68× and 1.40× (bytes, since the workflow work began) with maintainer-facing prose —
multi-agent cost attribution, `ORCH_WORKFLOWS` history, return-field semantics, review-filter
methodology, anti-pattern bullets restating rules already in the same file. That prose moved to
the dated scope-decision brief under `docs/llm-orchestrator/research/` (local-only) or was cut;
every operative rule stays in the skills. Shipped skills no longer point readers at files under
`docs/llm-orchestrator/research/`, which `.gitignore` keeps out of every clone and install —
remaining references say plainly that the briefs are local working artifacts.

Eval metadata was corrected to match: the ablation case and `results/benchmark.json` now state
that the 2026-07-28 run measured the 785-character pre-trim surface (annotation added; the
recorded rates and costs are untouched).

### Fixed — guard, lock, and worktree-engine defects from three cold-review passes

Beyond the adversarial-review fixes recorded below, this branch closed a second wave, each
reproduced end-to-end before fixing and each pinned by a test:

- **`ORCH_HOOK_PROFILE=strict` now blocks.** Documented as "all hooks active and blocking" since
  it existed, but no script branched on it — blocking came only from the four `ORCH_STRICT_*`
  knobs. The profile now implies all four; an explicit `ORCH_STRICT_X=0` still opts a single
  check out. The verify gate's cosmetic exemption was scoped to the prescribed form in the same
  commit — as a bare substring it was a kill switch trippable by merely quoting the phrase.
- **`--force` revokes the checkout/switch creation exemption.** `git checkout -f -b new` was
  allowed because the `-b` exemption was checked before force — measured on git 2.54 to discard
  an uncommitted edit that plain `-b` carries over.
- **A TOCTOU race in the stale-lock steal.** `mv` renames a path, not the inode a waiter
  inspected, so two waiters judging the same dead holder could both proceed — two writers. Both
  steal paths now verify after winning the rename (re-read the pid/age of the directory actually
  moved) and move it straight back if it is not the one condemned.
- **SIGKILL stranded the `mkdir`-fallback lock forever.** No trap runs, nothing recorded the
  holder, and the pruner used `find -type f` — which can never remove a lockdir *directory* —
  while claiming it cleared stranded locks. Holders now record their PID; a waiter steals via
  atomic `mv` only from a dead holder or a stale dir; a live holder is never stolen
  (`tests/test-lock-reclaim.sh`).
- **`rollback_all` could force-remove another session's live worktree.** Two independent
  ownership proofs (registry owner + the worktree's own lock stamp) each veto the removal,
  failing toward SKIP — a leaked worktree is recoverable, a destroyed one is not.
- **The worktree engine was Linux-broken.** GNU `stat -f %m` succeeds and prints the *mount
  point*, so age arithmetic died fatally inside registry pruning on every Linux run after the
  first claim.
- **Brace expansion in the guard is bounded.** Expansion is multiplicative; 26 decorative groups
  cost 26 s, and a PreToolUse hook that times out is a hook *failure*, which lets the command
  run — padding a destructive command was a denial-of-guard.
- **Five more guard bypasses and three more lock defects** from a second cold review, every one
  reproduced through the real hook: a bare env-assignment prefix consumed the command word
  (`FOO=1 rm -rf .git` allowed), uppercase `rm -R` unmatched, unexpanded globs (`rm -rf .git*`)
  defeating the exact-string path rule, one poisoned brace token disarming the entire semantic
  layer via exit 3, and `git branch -M` force-renaming over a branch exactly as `-D` drops it.
  On the lock side: a put-back `mv` that *nested* into the new owner's live lockdir (stranding it
  for the full TTL), a failed pid write making a lock unreleasable by its own holder, and a
  non-numeric `ORCH_LOCK_STALE_SECS` silently disabling the mutex under `set -u`. The amplifier
  behind the guard set: the hook exits 0 on a confident classifier verdict, so each classifier
  gap was a full allow. Also fixed earlier in the same review series: an unbounded steal spin
  (100% CPU with an unreachable timeout).
- **The suite stopped lying.** Skips printed as `PASS: … (skipped)` and smoke greped the prefix,
  so a missing dependency read as green exactly where the guards are weakest. Skips now print
  `SKIP:`, and `ORCH_REQUIRE_DEPS=1` (set in CI) makes a missing dependency a hard failure.

### Fixed — test fixtures are concurrency-safe

`tests/test-validate-workflows.sh` staged its mutation fixtures at
`workflows/_mutation-under-test.js` — inside the real repo. Anything scanning that directory
concurrently — `tests/validate-workflows.sh` standalone, or `tests/test-install.sh` (whose P8
check runs the real validator against the checkout) — went red when it caught a mutation
mid-flight. Mutations now stage in a per-run `mktemp -d` sandbox holding a copy of the validator,
the checker, and the shipped workflows; the repo tree is never touched. Reproduced
deterministically before the fix (a staged `Date.now` mutation failed both neighbours), stable
across 8 concurrent iterations after it.

### Changed — six agents repin `model: opus` → `model: fable`

The owner's standing model policy is Fable 5, which sits above Opus in capability.
`orch-explorer`, `orch-implementer`, `orch-spec-reviewer`, `orch-code-reviewer`,
`orch-debugger`, and `orch-researcher` now pin `fable`; `AGENTS.md`, `README.md`, and
`docs/anthropic-ecosystem.md` match. **`orch-security-reviewer` deliberately stays `opus`**: the
recorded rationale in `docs/anthropic-ecosystem.md` is that Fable 5's safety classifiers fire on
benign security work, which would break exactly that seat. This leaves the security seat one tier
below the implementer — accepted because Stage 3 is advisory, and noted in the table. The
researcher's trade-off (Opus 5's fresher knowledge cutoff) is recorded there too; its job is
verifying against live sources, so retrieval outranks cutoff freshness.

### Fixed — `--copy` installs shipped a dead enforcement layer

`scripts/install.sh` rewrote hook paths with a sed pattern matching the *unbraced*
`$CLAUDE_PLUGIN_ROOT`, while `hooks/hooks.json` uses the braced form in all 18 command
strings. The rewrite matched nothing, the installer printed "Hook paths rewritten to
absolute" regardless, and `docs/install.md` repeated the claim. Because the placeholder is
not expanded in a project `settings.json`, every hook in a `--copy` install resolved to a
non-existent path and silently never fired.

The smoke check guarding this greped for the same unbraced spelling, found zero matches,
inverted, and reported green — a check sharing the blind spot of the thing it checked.

The installer now rewrites both spellings and **verifies before claiming**: a new checker
asserts every installed `command` path is absolute and exists on disk, and the install
exits non-zero rather than printing success. `tests/test-install.sh` re-implements that
assertion independently rather than calling the installer's own checker.

### Fixed — the review workflow could report a review as complete when it was not

`workflows/review-diff.js` had four paths that returned a review marked complete and clean
while a stage had not run or findings had been dropped: a dead spec gate, a dead
quality/security reviewer, a skeptic batch that threw, and a skeptic that returned `null`.
Refuted findings were deleted with no record anywhere in the return, so a run whose skeptics
refuted every blocker was indistinguishable from a run that found nothing.

One liveness predicate now applies to every stage, both `parallel()` sites are length-guarded,
verdict indices are validated as batch-local, duplicate and contradictory verdicts degrade to
unjudged rather than letting a refutation win, and severity outside the enum clamps toward
verification. The return adds `refuted` (each with the reason the blocker was removed),
`unverifiedFindings`, `droppedFindings`, and `coercedSeverities`. An empty diff now returns
immediately without dispatching any reviewer.

Behaviour is pinned by a 72-mutation suite (was 12 of 30 caught).

### Fixed — `workflows/` was never installed

`--copy` did not ship the directory, so `requesting-code-review` and `commands/review.md`
instructed the controller to run a file that was never installed, and `--check` reported the
install healthy. Both now cover it.

### Fixed — three skills ran shell blocks that could not succeed

`brainstorming`, `finishing-a-branch` and `using-git-worktrees` sourced `orch-arch.sh` /
`orch-regression.sh` directly. Those are leaf libs loaded by `orch-detect.sh`, which defines
the helpers they call, so each block failed unconditionally. `finishing-a-branch` tells the
controller to refuse a merge on a nonzero return, and the return was always nonzero with a
fabricated reason. Call sites now source `orch-detect.sh`, and the gate distinguishes a real
regression from an absent baseline.

### Changed — `config/profiles.json` removed

Nothing read it, and it was wrong in both directions: eight active hooks appeared in no
profile, and `minimal` claimed to disable guards that have no profile gate. The accurate
profile story now lives in `docs/install.md`.

### Known open

A system audit on 2026-08-03 found defects beyond this changeset, including bypasses in both
PreToolUse guards and a test suite through which roughly 28% of injected defects pass. See
`docs/llm-orchestrator/reviews/2026-08-03-system-audit-findings.md`.

### Added — explicit writer-isolation modes (worktree / shared-checkout)

A field incident (2026-08-02): a project with a standing no-worktrees ruling
left every writer contending for one repo-wide `.orch-active` lock, and a
controller improvised a "hold" as a regular FILE at the mutex path. `mkdir`
fails against a file forever, the reaper had no successful-mkdir claim to
release, one obedient implementer stopped dead on the stale residue and the
other seats learned to bypass the lock — the worst state for a safety
mechanism. The mutex's guarantee ("two writers on one tree can never both
proceed") only means anything when each writer has its own tree to lock, so
the two situations are now explicit modes instead of one implicit rule:

- **Worktree mode** (envelope names a worktree path): unchanged — atomic
  mkdir mutex on entry, rmdir on finish, BLOCKED on failure.
- **Shared-checkout mode** (envelope declares `shared checkout;
  controller-partitioned file ownership` + an exclusive file list): no lock
  of any kind; the file list is the ownership boundary. Controllers must
  keep the lists pairwise disjoint, state a writer cap, keep writers off
  git mutation, and never create hold-markers.
- **No mode declared** (no worktree path, no shared-checkout declaration, no
  solo main-checkout statement): fail closed (BLOCKED) — the pre-existing
  default, now applied to every writer envelope rather than only parallel
  batches.

A regular FILE at an `.orch-active` path is now first-class **protocol
corruption**: the implementer's BLOCKED message distinguishes "held by a
writer (directory)" from "corrupted (file)" so nobody chases a phantom
writer, the reaper reports it loudly (repo root included) instead of listing
it as a held mutex, and the operator remedy (inspect + `rm`) is documented
in the stale-mutex corner and the worktrees skill. Pinned by
`tests/test-writer-mutex-modes.sh` (34 checks, wired into smoke). Twice
adversarially reviewed (two-stage agent review, then the review-diff workflow
with an executing skeptic pass); the confirmed findings — a corruption-scan
cwd blind spot, a PASS-over-failures guard in the new test, a solo-envelope
ambiguity, and a "main checkout" literal drift between skill and template —
are all fixed and pinned.

A correctness and attention pass. The trigger was a reviewer subagent that saw
`[orch-evidence <hash> exit=0] (cite this line in your Verify: block)` appended
to a grep result, correctly refused to obey an imperative arriving through a
data channel, and escalated it. Chasing that one report surfaced a cluster of
hooks that were dead, firing falsely, or talking to agents that had no idea what
they were being told.

The through-line: **a mechanism that is wrong, or that speaks when it knows
nothing, costs more than one that does not exist** — it trains agents to
discount the channel it shares with the accurate signals.

### Fixed — mechanisms that were silently dead

- **`orch_extract_last_assistant_text` read the wrong key.** Real transcripts
  nest assistant content under `message.content`; it read top-level `content`.
  Measured against a live transcript: 0 entries with top-level content, 538 with
  nested. Every consumer bailed at its `[[ -n "${REPLY}" ]] || exit 0` guard, so
  the **protocol grader, the verify gate, and the retry cap's Stop path had never
  once fired**. A gate that always passes is indistinguishable from a gate that
  never trips, which is why this survived. Sidechain (subagent) entries are now
  skipped so the controller's Stop event is not graded against a subagent's reply.
- **`orch-researcher-validator.sh` filtered on `subagent_type`.** The field is
  `agent_type`, and plugin values are namespaced (`llm-orchestrator:orch-researcher`).
  All 264 lines, plus the brief-index write enforcement, were unreachable.
- **The evidence ledger ignored every multi-line command.** The verify-command
  regex anchors on `(^|[;&|])` but was compiled without `re.MULTILINE`, so `^`
  matched only offset 0 and a newline is not in that class. `cd /tmp && npm test`
  recorded a row; the identical two-line form recorded nothing.
- **The research gate never saw past line one.** The prompt was grepped out of
  the event JSON and never decoded, so a newline stayed as the characters `\` and
  `n` — and `n` is a word character, which kills the `\b` in every signal pattern.
  Multi-line prompts, the normal shape of a spec, bypassed the gate entirely.

### Fixed — mechanisms that were wrong

- **The worktree reaper released a live sibling's writer mutex.** It reaped every
  `.worktrees/<slug>` mentioned anywhere in a success-shaped final message, so a
  `DONE` saying "I left `.worktrees/sibling` alone, another implementer is still
  writing there" unlocked the sibling — two writers in one tree, the exact
  corruption the mutex prevents — then bailed via its first-success `exit 0` with
  its own mutex still held. Ownership now comes from evidence only: the agent's
  own CWD, or a single unambiguous mention. Anything else reports and refuses.
- **The destructive-git guard was disarmed by a co-occurring `-b`.** The
  `checkout -b` / `switch -c` creation exception was tested against the whole
  compound command, so `git checkout -b tmp && git checkout main` was **allowed**
  — and a branch switch overwrites every differing tracked file. Even
  `echo 'git checkout -b x'; git checkout main` passed, lending a flag from
  inside a quoted string. The rule is now evaluated per shell segment.
- **Both PreToolUse guards scanned the raw payload.** `grep -rn -- '--no-verify'
  scripts/` — a read-only search, and the likeliest benign hit a guard will ever
  see — was hard-blocked, as was a clean `git commit` whose model-written
  `description` field mentioned the flag. They now decode `tool_input.command`
  and treat quoted text as the argument it is, except where the command can
  re-enter a shell (`bash -c`, `eval`, `$(...)`), which still blocks. Every
  fallback is toward blocking.
- **The verify gate rejected the protocol's own canonical shape.** It required
  `Verify:` content on the same line; the protocol writes it both ways. Its first
  live firing after the extractor fix was a false positive on a correct reply.
  `orch_has_section` now accepts either form, and a `Changed:` quoted inside a
  code fence no longer trips the gate against itself.
- **`ORCH_SIG_VERSION` fired on any decimal.** "add a null check to line 3.2" and
  "replace the 2.5 second timeout" both compelled a research detour. Ordinal
  nouns and unit suffixes are now erased before the version test — written
  without `\b`, which BSD sed does not support and silently ignored.
- **Bare `npm` compelled research.** The subcommand group was optional, so
  `npm test` triggered a full classifier round trip.

### Removed — channels that were wrong more often than right

- **`RESEARCH_UNCERTAIN` notices.** The "structural hint" list included `api`,
  `cli`, `plugin`, `module`, `server` — words in most engineering requests — and
  the library name was the first capitalized token not on a stop list. Measured:
  *possible library **Felipe***, ***Bash***, ***CLI***, ***Monday***, ***API***.
  Its own code comment promised that plain proper nouns "must NOT fire." Every
  one did. Confident signals still fire; guesses no longer speak.
- **The `[orch-evidence ...]` marker, by default.** It rewrote Bash stdout, and
  when `tool_response` carried no literal `stdout` string it **replaced the
  command's real output with the marker alone**. Its parenthetical was an
  instruction in a data channel, which well-behaved agents correctly refuse — the
  mechanism selected against its own adoption. And it reached all seven agents
  while only the implementer's prompt explained it. The hook is now append-only
  and cannot touch tool output; `ORCH_EVIDENCE_MARKER=1` restores an inert
  marker for cross-agent transport.
- **The "Red flags — thoughts that mean STOP" table** in `using-orchestrator` —
  a rationalization table, which `writing-skills` and `CLAUDE.md` both ban,
  sitting in the skill that establishes those rules. Replaced by the precedence
  list, which addresses the failure that actually occurs: two skills matching at
  once with no stated order.
- **The `ORCH_WORKFLOWS` toggle** — documented in two places, read by no code, absent from `templates/settings.json` where the real knobs are declared. A documented switch that does nothing is worse than none: it gets set, and then trusted.

### Changed

- **Verification is checked by turn window, not by citation.** The gate asks the
  ledger whether a verify command ran green since this turn began. This is
  strictly stronger than a cited stamp: a model cannot opt out by declining to
  cite, and cannot reuse a stale green from an earlier turn. The three prompts
  that taught stamp citation now say the simpler true thing — run the command,
  paste the output.
- **The ledger records `substance`.** `exit 0` is not evidence: `swift test`
  exits 0 on "Test run with 0 tests in 0 suites passed". A green run that
  reported zero tests is now flagged. Silence is *not* flagged — `tsc` and
  `eslint` print nothing on success, and calling that "verified nothing" put a
  false note on every clean typecheck.
- **Absence of evidence is silent.** A project may verify with a command outside
  the regex; a gate that fires when it knows nothing is how agents learn to tune
  it out. Only a contradicted claim (hard) or a hollow green (soft) speaks.
- **`orch_grade_status_block` requires `Verify:` on DONE.** It required only
  `Summary:`, so a DONE with no verification passed deterministically and had to
  be caught by a 30-second LLM validator on every implementer return. That
  validator is now scoped to the one thing a grep cannot judge: whether an
  existing `Verify:` contains output or an assertion.
- **The per-turn reminder carries the precedence rule instead of restating
  SessionStart.** Every bullet in it was already in the eager block. The agent
  was reminded of the trigger ambiguity on 100% of turns and of its resolution
  on 0%.
- **Six skill descriptions** moved from `You MUST use this...` (unbounded: "ANY
  bug", "any feature", "before claiming any work") to `Use when X. Not for Y.`
  Those imperatives were what manufactured the trigger collisions. The linter no
  longer blesses the exception it banned in prose.
- **The empty-return warning is scoped to plugin agents** — it told the receiver
  to return a Status block, a contract only these agents have.
- `orch-explorer` is Opus: a scout's false negative silently narrows every
  decision downstream of it. `AGENTS.md` and `docs/anthropic-ecosystem.md` now
  agree with the frontmatter. *(Superseded later in this same unreleased
  section: the six non-security seats were repinned to Fable 5. The reasoning
  above — a scout must not be the weakest seat — is what motivated the move
  up, not a case for Opus specifically.)*

### Fixed — found by adversarial review, after the first round of fixes

Three adversarial passes ran against the changed tree; each found defects the
tests did not, including in code written that same day. Recorded because the
pattern matters more than any single bug: **every one came from a plausible
model of the shell that a shell does not share.**

- **Quote-blanking was unsound.** The first fix treated quoted text as data.
  `git -C "." reset --hard` blanked to `git -C   reset --hard`, whereupon the
  guard's own `-C` stripper ate `reset` and it ran — confirmed to wipe a tree.
  So did `git reset "--hard"`, `git "checkout" main`, and
  `echo "don't"; git reset --hard; echo "won't"` (the apostrophes PAIRED and
  blanked the command between them). Rewritten on `shlex` tokenization, which
  resolves quoting the way the shell does. 34 fail-opens closed.
- **`git` re-enters itself.** `git -c alias.pwn='!rm -rf .git' pwn` destroyed a
  repository while scanning as `git -c __ORCH_ARG__ pwn` — the option normalizer
  deleted the payload before any rule saw it. Same class: `submodule foreach`,
  `bisect run`, `rebase --exec`, `difftool --extcmd`, `filter-branch`. Also
  added `read-tree --reset` and `checkout-index -f`, hard-reset equivalents no
  rule covered.
- **A newline is a command separator; shlex thinks it is whitespace.** Two
  commands on two lines collapsed into one segment, so the `checkout -b`
  exemption from the first covered the real branch switch in the second — the
  hole the per-segment fix had just closed for `&&` and `;`, reopened for the
  way a model most naturally writes two commands.
- **`{a,b}` is one token to shlex and two words to bash.** `git {reset,--hard}`
  and `rm {-rf,.git}` executed while matching nothing.
- **A guard must never abort.** `set -e` plus one invalid-UTF-8 byte made BSD sed
  exit 1, which Claude Code reads as a non-blocking hook error — so the command
  ran. `set -e` removed from both guards; every failure path now falls through
  to the block logic.
- **The `.orch-worktree` marker was forgeable.** A hand-written `.git` file
  pointing at the main gitdir plus a touched marker relaxed the guard on a
  directory that resolved to the main repository, and a hard reset there dropped
  two commits on the shared checkout. The gitdir must now point inside
  `.git/worktrees/`.
- **The gate could say "your evidence is wrong" but never "you have no
  evidence".** A wholly invented `Verify:` block passed silently — warn AND
  strict — whenever the ledger was empty, and half of common runners
  (`./gradlew test`, `poetry run pytest`, `swift test`, `npx jest`) minted no
  row at all. Added the unbacked-claim check and widened the regex.
- **Printing is not running.** `pytest --version` and `pytest --collect-only`
  exit 0 having verified nothing and minted green rows that satisfied a claim of
  "40 passed". So did `npm ci` and `npm run build`. All excluded.
- **A heredoc body is not a command.** `cat <<EOF > CHANGELOG.md` whose body
  said "pytest -q now passes" minted a green row — and chained after a real red
  run, that laundered the failure. Writing a changelog that names the test
  command is ordinary post-fix behaviour.
- **Two false accusations that punished good work.** Pasting `make` output was
  blocked (make echoes its recipe, so `pytest -q` appeared at a command position
  and read as an unbacked claim), and so was honestly disclosing a suite that
  was *not* run — the model's cheapest fix would have been to delete the honest
  sentence. The rule is now: warn only when NOTHING the section names is backed.
- **A reply that documents the marker format** was accused of citing a
  fabricated stamp — which fired on any turn editing `orch-evidence.sh` itself.

### Added — closing the gap against the skill catalog this one descends from

A skill-by-skill content comparison against `superpowers@6.2.0` found real
technique missing here, most of it in the skills that matter most for
test-driven work. Ported in this catalog's register — the operational content,
not the coercive framing.

- **The red phase is now verifiable, which nothing else does.** "If you didn't
  watch the test fail, you don't know if it tests the right thing" is stated in
  every TDD guide and enforced by none, because checking it needs a record of
  what ran. The ledger already kept one; nothing read it as a *sequence*.
  `orch_evidence_red_first` asks whether the suite was ever seen failing before
  it was seen passing, and the gate says so when a turn changed a test file and
  the suite was only ever green. A test written after the code passes on its
  first run — so does a test that asserts nothing, never executes, or mirrors
  the implementation back at itself, and a green suite hides all four. Soft and
  scoped to turns that touched a test path: a docs turn has no red phase to skip.
- **`test-driven-development` rebuilt** (66 → 140 lines) around the verify-red
  step: fails rather than errors, the failure message is the one you predicted,
  and it fails because the behaviour is missing. Plus what a first-run pass
  means, minimal-green with a worked over-engineering counter-example, and a
  new `writing-good-tests.md` reference — name the break, derive expectations by
  hand (mirror assertions), no change detectors, mock at the right level, the
  mutation check.
- **`systematic-debugging`** (65 → 104): trace the bad *value* to its origin
  rather than reading the stack one level; instrument before the dangerous
  operation, with `console.error` in tests because a logger may be suppressed;
  compare against the closest working analogue and enumerate every difference;
  bisect test files to find a polluter; condition-based waiting instead of a
  sleep; architectural-failure signals reachable before strike three; and a
  legitimate no-root-cause exit.
- **`dispatching-subagents`** — the largest structural gap. The fix loop had one
  exit ("2 attempts") and no disposition for a finding it could not fix. Now:
  five rounds, resume for 1–3 and a fresh implementer one tier up for 4–5,
  re-review scoped to the fix diff with per-finding `ADDRESSED` / `NOT ADDRESSED`
  ("attempted" is not addressed), and adjudication at the cap into parked-with-
  ruling or `BLOCKED`. Every disposition is written down; a silently dropped
  finding is the failure this prevents. Plus one fix wave after the final review
  rather than one fixer per finding, durable per-task state with commit ranges
  so a controller after `/clear` knows where a mid-loop task resumes, no
  controller-side fixes, and no accumulated history in later dispatches.
- **Reviewer envelopes carry a read-only clause.** `dispatching-parallel-agents`
  already asserted the envelope must forbid the reviewer mutating the checkout;
  no envelope did. Also added: how far to look outside the diff (a named risk,
  one focused check), don't re-run what the implementer already ran, a
  `⚠️ Cannot verify from diff` channel distinct from low confidence, and the
  `plan-mandated` label for when the plan asks for something the rubric calls a
  defect.
- **`finishing-a-branch`** — the merged tree is now tested before cleanup. A
  branch green in isolation while base moved is the classic semantic conflict,
  and the regression check ran only as a precondition. Detached HEAD keeps the
  PR route (`git push origin HEAD:refs/heads/<new>`); dropping it stranded the
  work. Submodule guard added, here and in `using-git-worktrees`.
- **`verification-before-completion`** — a regression test is proved by reverting
  the fix and watching it fail, with that output pasted.
- Also: task right-sizing and a global-constraints block in `writing-plans`;
  scope-decomposition before questioning in `brainstorming`; understand-all-
  before-implementing-any and legitimate pushback grounds in
  `receiving-code-review`; match-the-form-to-the-failure and the no-guidance
  control in `writing-skills`; a subagent stop-block in `using-orchestrator`.

**Not ported, deliberately:** six rationalization tables, the Iron Law framing,
and the persuasion-principles reference. The strongest argument against them is
in the source catalog itself — its own skill-authoring guidance reports that a
prohibition produces *more* of the unwanted output than a positive recipe, and
worse than no guidance at all. That finding is ported; the style it argues
against is not.

### Added

- `scripts/lib/orch-json.sh` — `orch_json_field`, `orch_scan_source`,
  `orch_scan_is_tokenized`, `orch_shell_segments`. One place that decodes a hook
  payload correctly, and the only place that decides what a shell will do.
- `templates/researcher-prompt.md` — the researcher's dispatch envelope. Its
  contract requires eight fields and returns `BLOCKED` without them. All three
  dispatch sites are now fixed: `commands/research.md` pointed at the *output
  artifact* template and supplied two fields, and the two automatic triggers
  (`brainstorming` Trigger A, `writing-plans` Trigger B) named no envelope at
  all. The research gate was specified to fail.
- `tests/test-worktree-reaper.sh` (10 checks) and `tests/test-guard-no-verify.sh`
  (14 checks); regression cases added to the evidence-ledger, verify-gate,
  protocol-hooks, research-gate and destructive-git suites. Test isolation fixed
  throughout — suites shared fixed `/tmp` paths, so concurrent runs deleted each
  other's fixtures mid-suite and the research-gate suite failed intermittently.
- Verdict rules and a structured-output section on the three reviewer agents —
  they lived only in the template variants, and the native agent is the
  preferred dispatch path.
- `orch-code-reviewer` may write inside a fresh `mktemp -d`. The skeptic pass
  told it to execute a counterfactual while its own prompt said "never edit
  files", so the executed check silently degraded to a reasoned one.

## [0.6.0] - 2026-07-28

A platform-drift and failure-mode pass, targeted at the largest unaddressed clusters in the MAST multi-agent failure taxonomy (arXiv:2503.13657, N=1642: step repetition 15.7%, unaware-of-termination 12.4%, reasoning-action mismatch 13.2%, premature termination 6.2%), and at making verification something the model cannot narrate its way past.

**What is measured vs. not, plainly.** The behavioural evals (`tests/evals/`, n=3 per arm per case, model pinned, `results/benchmark.json` committed) measured: protocol-shape adherence is fully plugin-attributable (0/3 → 3/3), evidence formatting likewise (0/3 → 3/3), the research gate's negative control holds (3/3 silent), the per-turn reminder's **turn-one** contribution is zero (ablation: SessionStart injection alone scored 3/3), and on a micro bugfix the bare model fixes the bug as reliably as the plugin arm (held-out execution 3/3 both) at 14% lower cost. Everything else in this release — the termination contracts, the retry breaker's threshold, the evidence ledger's effect on fabrication rates, the speculative queue's wall-clock win on real suites, the fix-guided skeptic's FNR — is either covered by mechanical shell tests or **unmeasured and labelled as such** in README's "What is measured" section. Three prompt-level decisions were made on external evidence rather than local measurement, and say so: `effort:` frontmatter deliberately NOT adopted (per-agent pins were drafted during development and dropped before release — HAL's 21,730 rollouts found higher effort usually reduced accuracy, and Anthropic calls effort a session preference; agents inherit the session level), the TDD gate kept (arXiv:2605.26731: reasoning-tier models score best under strict harnesses — against arXiv:2603.17973's 30B-model result), and reviewer-tier ≥ implementer-tier kept (arXiv:2606.21811 Table 1).

### Added
- **Verification evidence ledger** (`scripts/hooks/orch-evidence-ledger.sh` on PostToolUse **and** PostToolUseFailure for Bash, + `scripts/lib/orch-evidence.sh`). Verify-shaped commands (test/lint/typecheck/build, command-position anchored) get a `[orch-evidence <stamp> exit=0]` line appended to their output via `hookSpecificOutput.updatedToolOutput`, and the same stamp recorded in a session ledger only the hook writes. The platform contract was pinned by live experiment against v2.1.220 (Bash `tool_response` exposes no exit code — the firing *event* carries the verdict; the output rewrite must be a Bash-schema object, not a string) and the stamp's arrival in the model's context was confirmed end-to-end in a live session. The Stop-hook verify gate and the SubagentStop validator check cited stamps against the ledger: fabricated stamps fail lookup; failing runs are ledgered but mint no citable stamp. Warn-only by default; `ORCH_STRICT_VERIFY=1` blocks. Honest boundary documented: this defeats fabrication, not an adversarial model with shell access.
- **Termination contracts.** Every plan task and dispatch envelope now carries `Done when:` (the only path to DONE) and `Stop if:` (fired → return `PARTIAL` or `BLOCKED`, never more attempts). New `PARTIAL` status (`Progress:` / `Remaining:`) added to the protocol, grader, templates, and docs. Enforced by a `type: "prompt"` SubagentStop hook that pushes an implementer back to an honest Status block when it trails off mid-work (platform caveat documented: prompt hooks cannot read `ORCH_HOOK_PROFILE`, so this single entry is active in every profile).
- **Speculative merge queue** (`scripts/orch-worktree-integrate.sh`, now the default; `--serial` keeps the old engine). All N branches batch onto an isolated integration worktree; the suite runs once at the combined tip; the base only ever fast-forwards to a suite-green SHA. Red tips first re-test the base state in the same worktree (environmental red → serial fallback instead of ejecting an innocent branch), then bisect out the first regressor and land the tested-green prefix. 48 mechanical checks in `tests/test-worktree-integrate.sh`.
- **Writer-mutex reaper** (`scripts/hooks/orch-worktree-reaper.sh`, SubagentStop on implementers). Releases a `.orch-active` mutex abandoned by a dead implementer — only on proof of ownership: the hook-recorded mutex map (by `agent_id`; sound because PostToolUse fires only on success, so a lost mkdir race records no claim), or a worktree named in a success-shaped final message (never a BLOCKED one, which routinely names a sibling's held tree). Unprovable leftovers are reported, never guessed at. This closes the worktree-poisoned-forever failure mode and is why the five read-only agents now carry `maxTurns` caps while the implementer still does not.
- **Protocol drift test** (`tests/test-protocol-drift.sh`) — pins the six shapes, the PARTIAL enum, and the per-turn reminder across every carrier surface; the reminder itself is now extracted at runtime from a marked block in `concise-agent-protocol.md` (single source; the hook's embedded fallback must be byte-identical or the test fails).
- **Eval harness upgrades** (`tests/evals/run-evals.sh`): `check` arrays grade the scratch project's real filesystem (held-out execution, not prose); `with_env` builds hook ablations; `--model` pins the eval model (inheriting an exhausted session model returns its limit notice as a $0 "result" and silently poisons every row); per-case output files make parallel single-case runs safe; the summary reports cost per solved task per arm.

### Changed
- **Retry-storm breaker is ON by default** (warn-only; `ORCH_RETRY_CAP=0` disables) and now fires on both events: Stop keeps the whole-reply fingerprint; SubagentStop scans the agent's own transcript for the same tool call with the same arguments ≥3 times consecutively — the step-repetition shape itself, keyed on `agent_id`.
- **Empty subagent returns are failures.** `subagent-stop.sh` previously exited 0 on an empty final message; it now warns (or blocks under `ORCH_STRICT_STATUS=1`) — premature termination must not read as success. The validator also reads `last_assistant_message` (the documented field; on SubagentStop `transcript_path` points at the *main* transcript) and scopes shape-grading by `agent_type`, so reviewers returning `Issues:` and native agents returning prose are no longer falsely warned.
- **Verify-gate WIP escape narrowed** to dirty tree AND a `wip` commit subject. A dirty tree alone is the normal mid-task state; escaping on it meant the gate almost never fired.
- **BLOCKED recovery branch 1 and NEEDS_CONTEXT resume instead of redo**: the controller sends the missing context to the same agent's `agentId` via `SendMessage` — partial work and context survive; a cold re-dispatch (which re-derives everything and is itself step-repetition-shaped) remains only where it is genuinely required: sibling output changed the ground truth, decomposition, or a model change (SendMessage has no model parameter).
- **Fix-guided skeptic pass** in `workflows/review-diff.js`: every finding must carry a `fix`; skeptics execute it in a scratch copy where the claim is runnable (original must misbehave AND fixed must behave — equivalence refutes), prose refutation remains the labelled fallback; survivors carry `verifiedBy: executed | reasoned`. This implements arXiv:2603.00539's measured countermeasure (FNR 54.8%→16.3% on HumanEval in the paper) instead of gesturing at it.
- **Agent models re-tiered upward — this raises per-dispatch cost.** `orch-implementer`, both reviewers, the security reviewer, the debugger, and the researcher move `sonnet` → `opus`; `orch-explorer` moves `haiku` → `sonnet`. Grounds: the reviewer-tier ≥ implementer-tier invariant (Claude Code's advisor rule; arXiv:2606.21811 Table 1 measures a weak critic at ±0–0.8pp vs a frontier critic at +17–22pp), Opus 5's May-2026 knowledge cutoff for the researcher, and the collapsed Opus↔Sonnet price ratio (1.7× today vs ~5× when the old tiering was chosen). At Sonnet's intro pricing an all-Sonnet roster is ~1.7× cheaper; if dispatch cost matters more than review strength, edit `model:` in `agents/*.md`. Per-agent `effort:` is deliberately not set — agents inherit the session preference (see above). `maxTurns` added to the five read-only agents (25–40).
- **Post-compaction protocol survival no longer depends on the per-turn hook**: `session-start.sh`'s compact path now injects the canonical reminder block alongside the recovery note.
- **Speculative-vs-serial and stricter-gate docs**: README, ARCHITECTURE, AGENTS, and `docs/anthropic-ecosystem.md` rewritten to describe the shipped behavior, including a "What is measured, and what is not" section in README.

### Fixed
- `install.sh --check` now lists every hook and lib the plugin actually ships (the verify gate, retry cap, signals, and detect libs were missing from the manifest check even before this release's additions).
- Evidence and state files are retention-pruned by the Stop hook (7 days).

## [0.5.0] - 2026-07-02

A delegation and honesty pass. Claude Code now ships native versions of several mechanisms this plugin built for itself (`/verify`, `/code-review`, `/security-review`, per-agent worktree isolation, auto-memory, plan mode); this release repositions the plugin as a thin policy layer over them — prefer the native mechanism when present, keep the rules the harness doesn't enforce. No new skills, commands, agents, or hooks; nothing removed.

### Changed
- **Delegation notes** in `verification-before-completion`, `requesting-code-review`, `using-git-worktrees`, and `managing-memory`: each names the native Claude Code equivalent, states when to prefer it, and pins down what remains this plugin's contract (the when-it's-mandatory gate, the spec-gates-quality order, the registry/baseline/merge-back discipline, the CLAUDE.md-vs-assistant-memory split). Every note keeps the standalone fallback for harnesses without the native feature.
- **Native equivalents map** — `docs/anthropic-ecosystem.md` gains a per-capability table (native feature | what the plugin adds | rule), dated 2026-07-02, replacing the vague "adopt upstream changes deliberately" advice with a concrete fold-in-and-delete rule. README gains a condensed version plus a research-grounding paragraph (GAIA scaffold comparison arXiv:2606.08529; MAST failure taxonomy arXiv:2503.13657; reviewer-overcorrection arXiv:2603.00539; Anthropic's Building Effective Agents).
- **Evidence-grounded review findings.** Critical findings now require concrete evidence, per the reviewer-overcorrection literature: the violated spec line (Stage 1), a failure scenario — specific inputs/state → wrong behavior (Stage 2), or a named exploitation path (Stage 3). Applied in the three reviewer agents, the `requesting-code-review` confidence rule, and `workflows/review-diff.js` (whose skeptic pass now treats a scenario-free critical claim as weak evidence by default).
- **Per-turn reminder trimmed ~40%** (measured: ~315 → ~190 tokens) — always-on per-exchange cost is a recurring criticism in independent Claude Code plugin reviews; the six shapes, the `Verify:` requirement, the `Found:`/`Plan:` routing, and the skill-trigger routing all survive the cut. (Measured per-turn injection floor after the trim: ~740 bytes ≈ 185 tokens; every other hook emits 0 bytes on its common path.)
- **Skill consolidation evaluated and rejected on evidence.** A swarm audit of all 18 triggers (with full reference inventories and adversarial verification) found no merge that would improve selection accuracy: the executing-plans/dispatching-* trio is condition-disjoint with self-correcting cross-links, the two code-review skills fire on opposite sides of the review event, and the handoff skill has its own validator contract and hook entry points. The one genuinely confusable pair — `using-workflows` vs `dispatching-parallel-agents` — is fixed by trigger differentiation and a cross-link, not a merge.
- **Exclusion clauses in trigger descriptions.** The five over-trigger-prone skills (`brainstorming`, `test-driven-development`, `systematic-debugging`, `requesting-code-review`, `using-workflows`) now end their descriptions with an explicit "Do not use when…" clause, matching Anthropic's skill-authoring guidance — positive triggers pull a skill in; exclusions push it out.
- **Spec and plan review are inline-first.** The fresh-subagent review after every spec and plan is now reserved for high-stakes cases (security-sensitive, irreversible, 5+ tasks); the default is an honest inline self-review checklist. Independent-context review stays mandatory where independence pays: code diffs. (Practice evidence: superpowers measured inline self-review catching the same real gaps in seconds instead of ~25-minute subagent round-trips.)
- **Declared task interfaces.** Plan tasks may declare an `Interfaces:` block (`introduces:` / `consumes:`); `executing-plans` treats it as the authoritative dependency signal and body-scans only tasks without it — replacing pure inference with declaration, per the multi-agent failure literature's top failure cluster (under-specification).
- **README slimmed for credibility.** The 18-row feature table is cut to 9 outcome-level rows (substrate detail moved to ARCHITECTURE), the dynamic-workflows footnote is gone, unverifiable effectiveness claims ("most blockers resolve…") are rephrased as design intent, and the Building Effective Agents link uses the canonical `/engineering/` URL.
- **Research-gate uncertainty notice now reaches the model.** `RESEARCH_UNCERTAIN` was written to stderr with exit 0, which Claude Code never injects into context — a silent no-op. It now emits as `additionalContext` on the rare uncertain path (~150 bytes, only when it fires).

### Fixed
- `marketplace.json` version had drifted two releases behind (`0.2.0` while the plugin was `0.4.0`); both now read `0.5.0`, and its description says 18 skills (was 17 — stale since `using-workflows` shipped in 0.3.0). Same 17→18 fix in ARCHITECTURE.
- ARCHITECTURE's layer diagram still described the SessionStart injection as "wrapped in EXTREMELY_IMPORTANT directive framing" — that framing was removed in 0.4.0; the diagram now says what actually ships (plain-voice ~545-token core).
- ARCHITECTURE's data-flow example said handoff triggers at "~50%" of context — a leftover from a pre-0.2.0 design; the real trigger is `ORCH_CONTEXT_HANDOFF_TOKENS` (default 950000, ≈95%).
- The ecosystem doc's subagent roster and model table omitted `orch-researcher` and `orch-security-reviewer` (listed 6 of 8 agents).
- `docs/manual-testing.md` expected outputs were stale: "OK: 17 skills" (now 18) and "All 61 checks passed." (now 65).

## [0.4.0] - 2026-06-01

A reliability, cost, and tone pass. The orchestration behaves the same; it now costs far less context per session, says things plainly instead of shouting, ships new opt-in safety nets (all off by default), and is guarded by a wider test net. No breaking changes — every new enforcement is opt-in behind an `ORCH_STRICT_*` flag, and the safety guards explicitly resist the new dry-run switch.

### Changed
- **Far less context burned per session.** The SessionStart injection now sends only a marked protocol core (~545 tokens) instead of the whole meta-skill (~2,100 tokens); the full routing table, red-flag list, and dispatch detail stay in the skill file and load only when the agent reads them. The per-turn reminder was trimmed ~41% (~534 → ~314 tokens). A one-shot session now adds ~900 tokens of orchestrator framing, down from ~2,675. A custom meta-skill without the `<!-- ORCH:EAGER -->` markers falls back to full-body injection, so nothing breaks.
- **Plain voice, no coercion.** Removed the `<EXTREMELY-IMPORTANT>` / "1% chance" / "you have no choice" framing from the meta-skill, the per-turn reminder, and the SessionStart preamble, aligning with Anthropic's own published skills. The rules are unchanged; only the tone is. The skill validator's shouting check is now strict everywhere (no directive-block carve-out).
- **Leaner research-gate payload.** The gate's injected guidance dropped from ~1KB to ~330 bytes (prior-findings markers kept); a version question about the orchestrator plugin itself ("what version of llm-orchestrator is installed") no longer fires the gate, while real library/version lookups still do.
- **`research-classifier` split for readability.** The 2,700-word skill is now a ~1,000-word core plus `STRATEGY.md` (aggressiveness, stakes, MCP-nudge rules) and `EXAMPLES.md` (the curated cases the smoke test checks). Skill descriptions across the catalog were tightened toward trigger form. Subagent codenames were removed from user-facing prose (operational dispatch instructions keep them).

### Added
- **Retry-storm circuit breaker** (`scripts/hooks/orch-retry-cap.sh`, Stop) — when the controller repeats essentially the same reply `ORCH_RETRY_CAP_N` times (default 3), it nudges the user to stop and reassess. Off by default; `ORCH_RETRY_CAP=1` to warn, `ORCH_STRICT_RETRY=1` to block. A different reply resets the counter, so normal progress never trips it.
- **Verification gate** (`scripts/hooks/orch-verify-gate.sh`, Stop) — warns when a `Changed:` block ships without a `Verify:` line. Warn-only by default; `ORCH_STRICT_VERIFY=1` to block. Escapes on a dirty tree or a `wip` commit so work-in-progress isn't nagged.
- **Opt-in usage telemetry** (`scripts/hooks/skill-telemetry.sh`, PostToolUse) — when `ORCH_TELEMETRY=1` (env or project `.orchrc`), appends one line per skill invocation: skill name + timestamp + project hash, and nothing else. Never logs prompts, arguments, or output. Off by default.
- **`ORCH_HOOK_DRY_RUN=1`** — every injecting/grading hook logs what it *would* inject or block, then does nothing. The two git safety guards deliberately ignore it (they can never be made bypassable).
- **`ORCH_DISABLE_PROTOCOL_GRADER=1`** — full opt-out for the protocol grader; `ORCH_STRICT_PROTOCOL=1` always wins.
- **Composite `verify=` key** in `orch-detect.sh` — a single runnable check (documented verify script, else composed test/lint/typecheck) so a verification gate has one command to point at.
- **New tests:** hook latency budget (every per-turn hook < 500ms; SessionStart budgeted separately), opt-in telemetry, the verification gate, and the retry breaker. Plus verify-key detection cases and a SessionStart eager-body budget guard.
- README gains a **Hook precedence** section: defaults permissive, enforcement opt-in (`ORCH_STRICT_*`), capture opt-in (`ORCH_TELEMETRY`).

### Hardened
- **SessionStart latency:** a ~570ms per-session stall (a bash end-of-script buffer artifact, surfaced by the new latency test) is gone; the eager-body trim keeps it lean.
- **`validate-skills.sh`** now actually catches a command that references a non-existent skill (the old reference check was tautological and could never fail), and discovers skills dynamically so a rename needs no test edit.
- **`orch-lock.sh`** cleans its tempfile on interrupt via a subshell-scoped trap that never clobbers the caller's own signal traps.
- **python3 dependency** for the protocol/Status graders now surfaces once, loudly, at session start when it's missing, instead of only at grade time.
- The privacy posture in ARCHITECTURE and the ecosystem doc was amended in step with the new telemetry: tool outputs, arguments, prompts, and transcripts are still never captured — the one opt-in exception is event-only skill telemetry.

## [0.3.0] - 2026-05-31

### Added
- **Code review now runs on Claude Code's dynamic workflows, when that tool is available.** The two reviews (does the code match the spec, then is the code any good) plus the conditional security pass can now execute as a single deterministic script that runs the reviewers in parallel, returns their findings in a structured form, and has independent agents try to disprove each finding before it ever reaches you. Previously the controller coordinated these stages by hand. If the tool isn't present (any non-Claude-Code harness), the original step-by-step markdown flow runs instead — unchanged — so nothing breaks.
  - New `workflows/review-diff.js` — the review pipeline. The spec-compliance review still gates the code-quality review: a diff that doesn't implement the spec exits early instead of paying for the rest. Findings the reviewer is less than 80% sure about are dropped, and a bounded "try to refute this" pass (at most four agents, so a noisy diff can't run up the bill) double-checks what's left before it surfaces.
  - New skill `using-workflows` — the plain-language rule for *when* a workflow is worth it (work that splits into independent parts and is valuable enough to justify the extra agents) versus when to stay in one agent (step-by-step work that shares context — most coding). Grounded in Anthropic's published guidance that multi-agent runs cost roughly 15× the tokens of a single agent, so the fan-out has to earn it.
  - New validator `tests/validate-workflows.sh` — checks every workflow script for syntax and for the constructs the engine forbids that a plain syntax check silently lets through.
  - Reuses the existing `orch-spec-reviewer` / `orch-code-reviewer` / `orch-security-reviewer` agents directly (through the workflow tool's `agentType` option) — no new agent roles.
  - The list of security-sensitive keywords stays defined in exactly one place (`scripts/lib/orch-signals.sh`); the workflow is handed a simple yes/no flag instead of re-implementing the rule, so the two paths can never drift on what counts as security-sensitive.
  - Research brief backing the design (the Workflow tool's contract + Anthropic's cost guidance): `docs/llm-orchestrator/research/2026-05-31-workflow-tool-contract.md`.

### Changed
- ARCHITECTURE gains a **Workflows** component section and admits `workflows/*.js` as a deliberate, Claude-Code-only accelerator for the review layer (and, next, parallel dispatch) — with the plain-markdown path kept as the canonical, runs-anywhere default. AGENTS notes the agent reuse; README adds two feature rows.
- The two-stage review is now a *preferred* substrate, not a hard dependency. The markdown path is the canonical fallback; the workflow path is explicitly higher-rigor, not claimed to be behaviorally identical.

## [0.2.0] - 2026-05-30

### Added
- **Context-aware handoff (Layer 9)** — keeps a long task on track across Claude Code's automatic compaction (when it summarizes older conversation to free space). When token usage first crosses `ORCH_CONTEXT_HANDOFF_TOKENS` (default 800000), the agent is reminded once — not every turn — to write a short handoff note at `docs/llm-orchestrator/handoffs/<date>-<slug>.md`: a few bullets covering what's done, what's next, and the verify command with its result. After compaction, a short reminder tells the next turn to re-read that note, trust the plan file's checkboxes, and re-run the tests before continuing.
  - New hook `scripts/hooks/orch-handoff-nudge.sh` (`UserPromptSubmit`) — the one-time write reminder. Fires once per fill cycle, re-arms after a compaction, and never blocks.
  - `session-start.sh` injects the post-compaction reminder.
  - New skill `handing-off-to-fresh-context` and command `/llm-orchestrator:handoff` — write the note; a clean stopping point (tests green, nothing in flight) is the preferred moment. `executing-plans` writes one at tier boundaries.
  - New lib `scripts/lib/orch-handoff.sh` — context-fill estimation from the transcript.
  - One setting: `ORCH_CONTEXT_HANDOFF_TOKENS` (default 800000) — lower it for a smaller context window.
  - Docs: ARCHITECTURE Layer 9, README feature row, AGENTS command entry, settings.json documentation.

### Added (discoverability)
- New command `/llm-orchestrator:skills` — prints a one-screen catalog of the available skills and commands with their trigger conditions, grouped by phase, with an optional keyword filter. Renders from the session's injected catalog (no filesystem dependency, so it works from any working directory).

### Hardened
- Reliability: the transcript read is bounded to a tail slice for constant per-turn cost on long runs, and the context-window size is validated against non-numeric/empty values.
- Cross-shell + install-layout robustness for commands/skills that source plugin libraries: a shared resolver locates a lib across all install layouts (`$CLAUDE_PLUGIN_ROOT`, the symlink/copy installs, and the version-nested marketplace cache — version-sorted so a stale older copy is never picked), and the libraries self-locate with `${BASH_SOURCE[0]:-$0}` so sibling `source`s work when a lib is loaded under zsh (where `BASH_SOURCE` is unset). Previously a command run from a user's project under a zsh-default shell could fail to find or correctly load a lib. New regression test `tests/test-lib-resolution.sh`.

### Changed
- ARCHITECTURE renamed "Eight layers" → "Nine layers".

## [0.1.0] - 2026-05-23

<!-- Note: date is approximate; no earlier release tag found in git log. -->

### Added
- Initial release: Concise Agent Protocol, skills + commands, two-stage review, research gate, project memory, evidence-based verification, parallel/sequential dispatch, git-worktree isolation.
