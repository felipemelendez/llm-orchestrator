# Lanes: one lead, short-lived ticket sessions

Status: reviewed spec; slices 1 and 2 built (launcher and ledger; usage limits with automatic restart, account
script, lead succession and lead restart, owner notifications, project lane settings)
Target path: `docs/specs/lanes.md`.

## What this is

A **lane** is a fresh Claude Code session that owns one ticket (or a short chain of tickets on the same files)
in its own git worktree. It writes, reviews and fixes its own change, opens a pull request whose body is its
hand-in card, tells the lead, and ends.
The **lead** is the one session the owner talks to. It does not work on a lane's ticket (anything else the owner asks for in that session it does as usual): it picks work, starts lanes, reads
cards, and lands branches one at a time.

The owner's Phoebe build ran this shape on its own layer (`~/Phoebe-orchestration/hooks/orch.py`, 8,846 lines,
plus `board/`). Measured there: merges to main rose from about 25 to about 67 a day, and lead sessions lasted
300 to 600 minutes instead of handing over every 12 to 28 minutes (`board/metrics.tsv`, `board/lanes/metrics.tsv`).
This spec keeps that shape and drops most of the machinery, because Claude Code now ships the parts Phoebe built
by hand (background sessions, resume, cross-session messages, idle notices, session listing).

### Words used here

- **Worktree**: a second checkout of the same repository in its own folder, on its own branch.
- **Background session**: a Claude Code session started with `claude --bg "<prompt>"`; it runs under a
  supervisor process with no terminal of its own.
- **Card**: the fixed-shape pull request body a lane writes when it finishes.
- **Ledger**: one small file per task saying who owns it and where it stands. It lives outside Git.
- **Landing**: merging a finished pull request into main after its checks pass.

## Built-in primitives: what was checked in the docs (2026-11-30)

| Need | Primitive | Page (code.claude.com/docs/en/…) | What it says |
|---|---|---|---|
| Start a lane with no terminal | `claude --bg --name <n> "<prompt>"` | agent-view | Runs under a supervisor; survives closing the shell; runs in the folder it was launched from |
| Know if a lane is alive | `claude agents --json --all` | agent-view | `state`: `working`, `blocked`, `done`, `failed`, `stopped`. `--all` keeps finished ones listed. Do not parse `~/.claude/jobs/` |
| Continue a lane with new words | `claude --resume <sessionId> --bg "<prompt>"` | agent-view | Continues the same conversation as a background session (v2.1.257+). `claude respawn` takes no prompt, so it is not used |
| Lead hears a lane finished | lane's `SendMessage` to the lead's fixed name; lead's `notify_when_idle` | cross-session-messaging | Plain text over a local socket; wakes an idle session; never counts as the owner's consent. The idle notice is one-shot, belongs to the session that asked, expires after 12 hours |
| Worktree isolation | background sessions move into `.claude/worktrees/` unless already in a linked worktree | agent-view | We start the lane inside the plugin's worktree, so no second one is made |
| Account | `CLAUDE_CONFIG_DIR` | agent-view | A different config folder runs as a separate supervisor with its own sessions |
| What a lane inherits from the launching shell | PATH, provider selection, model aliases | agent-view | Other variables must come through the settings `env` block |

Considered and not used:

- **Agent teams** (agent-teams page): experimental; "no session resumption with in-process teammates", "lead is
  fixed", "one team per session". Lanes must outlive any one lead.
- **Subagents with `isolation: worktree`** (sub-agents page): results return into the caller's context, which is
  what filled Phoebe's lead every 12 to 28 minutes (`orchestration-lanes-2026-11-10/REPORT-to-Felipe.md` 21-23).
  Lanes still use subagents inside themselves for review.
- **tmux tabs** (`orch.py` `open_tab`, `lane_run_script`): replaced by `claude --bg`.

Read from the settings schema and hook list inside the installed Claude Code 2.1.332 (2026-11-30, slice 2); none of
the three was exercised by a live limit:

- `autoContinueAtUsageLimit` (boolean, default true): "When a claude.ai usage limit stops your session, wait for the
  limit to reset and continue the task automatically."
- Hook event `StopFailure`: "Fires instead of Stop when an API error (rate limit, auth failure, etc.) ended the turn.
  Fire-and-forget; hook output and exit codes are ignored." Its matcher values include `rate_limit`.
- `fallbackModel` (list of model names): "Fallback model(s) tried in order when the primary model is overloaded or
  unavailable."
- A session's Bash carries its own id in `CLAUDE_CODE_SESSION_ID` (seen in a running session; not in the docs read).

Proven by one live run (Claude Code 2.1.332, 2026-11-30, slice 1):

- `claude --bg --name <n> --settings <file>` is accepted; the file's `env` reached the session's Bash
  (`ORCH_LANE is set to probe`) and its `permissions.defaultMode: "auto"` applied (`auto mode on`). No fallback.
- A background session will not start in a folder Claude Code has not trusted ("Workspace not trusted. Run
  `claude` in <dir> once and accept the trust prompt"). A worktree under the project's `.worktrees/` inherits the
  project's trust, so lanes start without a prompt once the project itself is trusted.
- `claude agents --json --all` rows carry `id` (8-character short id), `sessionId`, `name`, `state`, `cwd`,
  `kind`, `startedAt`, and while the process lives `pid` and `status`. `claude --bg` prints
  `backgrounded · <id> · <name>`.
- `claude --resume <sessionId> --bg` on a finished session whose process still lingers starts a copy with a new
  session id ("session d3e50fc2 is already running in the background, so this started a copy as 7b7248db").
  Passing flags such as `--settings` again also starts a copy ("background session d3e50fc2 keeps its own saved
  options, so the flags you passed started a copy as 2c82cab0. Without flags, the same command continues d3e50fc2
  itself."). After `claude stop`, `claude --resume <sessionId> --bg "<prompt>"` with no other flags continued
  d3e50fc2 itself, with its saved settings. So `fix` stops a finished lane's lingering process, resumes with no
  flags, and stops any copy Claude still reports and refuses, without touching the ledger.
- Verified live on 2.1.333: resume continues in place only once the stopped session's process is gone.
  `claude stop` returns before that, and a resume in the gap started a copy (named after the prompt); the same
  resume a few seconds later printed `note: woke session <id> with its saved options (--name, --settings,
  --plugin-dir, --model).` and `backgrounded · <id> · lane-<id>`. So `fix` waits after the stop, at most 15
  seconds, until the row has no `pid`, and after a copy it stops the copy and tries once more 5 seconds later.

## 1. Roles and invariant rules

| Role | Writes code | Merges | Talks to owner | Lifetime |
|---|---|---|---|---|
| Owner | no | decides | | |
| Lead (one per project; any name, recorded in the ledger) | never | the only one | the only one | hours; a successor is recorded in its place |
| Lane | only in its own worktree | never | never (asks the lead) | one ticket or short chain; ends at hand-in |
| Subagents inside a lane | in the lane's worktree | never | never | one job |

Rules, each with what makes it true:

1. One lead. The lead is whichever session starts using lanes (owner, 2026-11-30: "I just want to be able to
   start Claude"): there is no start command, no settings file and no fixed name. With no lead recorded, the
   first `add` or `start` records the caller exactly as `orch-lane.sh takeover` does: its id
   (`CLAUDE_CODE_SESSION_ID`, or the id given) and the name its row in `claude agents --json --all` carries (a
   plain session has a default one, the folder name plus two characters) go to the ledger's `lead` file. A lane
   (`ORCH_LANE` set) is never recorded. Lanes address the lead by that recorded name. With `crossSessionInbound`
   unset, a lead in default, acceptEdits or auto mode receives the messages of lanes (auto) with no setting; a
   lead in bypass mode would hold them. `add` and `start` are new work the owner gave this session, so they
   make the caller the lead even when a different recorded lead is still running, and print that the earlier
   one is retired: opening a new `claude` and giving it tickets just works. `fix`, `restart` and `done` refuse a
   session that is not the recorded lead while that lead is running (that is what stops a retired lead woken by
   a lane message from acting); when the recorded lead is no longer running (`lead_alive`), the caller is
   recorded in its place and the command proceeds, so a next-day session can close yesterday's lanes. `status` begins with the recorded
   lead, and tells a session with a different id that it is not the lead and does nothing with lane messages;
   `start`, `fix`, `restart` and `done` refuse that session outright, and the lead runs `status` first on every
   lane message. The recorded id is matched as a prefix, so the short id works. The
   kickoff names the `lead` file and the lead's name then; at hand-in the lane takes the name again from
   `lead-stalled --from-lane`, and if two sessions carry it sends to the one with the recorded id. Nothing
   stops the retired session itself. Fault: Phoebe's retired leads kept
   waking on the next lead's lane messages for 15 hours. Not yet built: session-start showing
   the ledger to every session and telling only `lead` to act on it. Earlier fault: two lead sessions doing each other's work ("Why the fuck did you end
   up doing work from the other orchestration session?"; `kickoffs/2026-11-28-evening-one-session/KICKOFF.md:45`,
   "the worktree rule is enforced only by this note"). Follows: Cognition (one writer per branch).
2. The lead plans and lands; it never implements. Follows: Cursor "scaling agents" (planners never implement).
3. Only the lead lands, one landing at a time. Lanes have `gh pr merge` and pushes to the base branch in their
   permission deny rules. Follows: Gastown Refinery (`GASTOWN-TRIAL.md` row 12, serialized merge); Phoebe trial,
   "It cannot change main" (`REPORT-to-Felipe.md` section 2).
4. Only the lead talks to the owner. A lane that needs a decision writes it in its card and ends; the lead puts it
   to the owner in full. Follows: Phoebe `REPORT-to-Felipe.md` section 2.
5. A lane works its own ticket and nothing else; other work it finds goes on its card. Follows: Cursor (workers
   own their change end to end).

## 2. The ledger

**Where:** `~/.llm-orchestrator/sessions/<project-hash>/lanes/`, beside the worktree registry the materialize
engine already keeps in `sessions/<hash>` (`scripts/orch-worktree-materialize.sh:52`). Never in Git, so no
bookkeeping merges.

**Format:** one file per task, `<id>.task`, plain `key: value` lines:

```
id: T12
title: Delete only what the job built
ticket: tickets/T12.md
status: ready | running | at-limit | landed | escalated | dropped
blocked_by: T9, T10
session: <sessionId>
config_dir: <CLAUDE_CONFIG_DIR used, or empty>
branch: orch/lanes/T12
worktree: /path/.worktrees/T12
attempts: 1
note: free text
limit_at: <UTC time the lane's limit hook marked it at-limit>
tried: default,<config dir>   (accounts this task has run on, oldest first)
model: <the --model it was started with, reused by restart>
```

`config_dir` is always recorded: the folder the account script named, else the lead's own `CLAUDE_CONFIG_DIR`, else
`default` (Claude Code's own folder). Later commands use it whatever account the lead running them is on.

Beside the task files, `lead` holds `session:` and `since:` for the recorded lead (rule 1).

A task is startable only when every `blocked_by` id is `landed`. Landed and dropped files move to `done/`.
`owner.md` beside them holds questions waiting on the owner, each complete on its own (what, why, exactly what to
do, the recommendation).

**Who writes:** only `orch-lane.sh`, run by the lead, and by a lane in one case: its limit hook runs
`orch-lane.sh at-limit <id>` (section 3). Every write is temp file then rename, one file per task, so
two writers can never leave a half-written or interleaved file; the worst case of a mistaken second writer is one
task's last write winning, which rule 1 prevents. Lanes never touch the ledger; their card is the pull request
body. Follows: Gastown beads (durable work record outside the session, `docs/concepts/propulsion-principle.md`),
without Dolt or a server.

**A fresh lead resumes with one command:** `orch-lane.sh status` prints the open tasks, each running lane's state
from `claude agents --json --all` (once per config folder in use), each running lane's pull request read with
`gh pr list --head <branch>` (none, draft = in progress, ready = handed in, merged = ready for `done`), `owner.md`, and what is ready to start. No handoff document is written;
the ledger is the handoff. It replaces 5,000-word handoffs and `board/STATE.md` with its 16 KB cap.

## 3. Lane lifecycle

### Start

`orch-lane.sh start <id> [--model <m>]`:

1. Refuses if the task is not `ready` or a blocker is not `landed`.
2. Makes the worktree with the existing engine under the constant owner id `lanes`:
   `orch-worktree-materialize.sh --base origin/<base> lanes <id>`, after `git fetch origin <base>`, where `<base>`
   is origin's HEAD (else local main or master), so the lane has every landed blocker (atomic claim, rollback on failure, branch `orch/lanes/<id>`).
   A constant id means any successor lead can release the claim and land the branch; the engine keys both to
   the owner id (`orch-worktree-materialize.sh:122-125`, `orch-worktree-integrate.sh:237`).
3. Writes the lane settings (from `templates/lane-settings.json`): `permissions.defaultMode: "auto"` so the lane
   does not stall on prompts (Phoebe started lanes with `--permission-mode auto`, `orch.py:2286`); the deny rules
   of rule 3; `crossSessionInbound: "accept"`; `autoContinueAtUsageLimit: false` and the `StopFailure` hook
   (Death and stalls, below); and `env: {"ORCH_LANE": "<id>"}`, because a background session does
   not inherit other shell variables. If the project has `.llm-orchestrator/lane-settings.json`, it is merged over
   the template first: objects merge, lists append (so a project adds deny rules and cannot remove one), anything
   else replaces. That is where a project turns off plugins and MCP servers a lane does not need and sets
   `fallbackModel`; the plugin names no model. A file that is not a JSON object stops the start.
4. Runs, from inside the worktree: `claude --bg --name lane-<id> --settings <file> "<kickoff>"` (account variables
   from section 7 go in the same `env` block and in the launch's own environment).
   If Claude prints no session id (for example, an untrusted workspace), `start` removes the worktree, the claim
   and the new branch, so `start <id>` can be run again. If the session started but its full id is not listed,
   the task is still recorded `running` with the short id.
5. Reads the new session id from `claude agents --json --all`; writes `running`, `session`, `branch`, `worktree`,
   `attempts+1`.
6. The lead subscribes: `SendMessage` to `lane-<id>` with `notify_when_idle`. It re-subscribes on every message
   to a lane and at every `status`, because the notice is one-shot and belongs to the session that asked.

Follows: Gastown `gt sling` (hand a task to a fresh worker; "if it's on your hook, run it").

### Kickoff (the whole prompt)

```
You are lane <id> of <project>. The lead is the session recorded in <ledger>/lead, named "<name>" now. It can be replaced: take its name from the `lead:` line you get when you hand in, never from memory.
Task: <title>. Ticket: <path>. Branch: <branch>. Worktree: <path>.
Read <plugin>/skills/lanes/references/lane.md, then begin. Nothing else is required reading.
```

Budget: kickoff under 300 tokens; required reading before work (the lane page plus the ticket) under 4,000.
What the session loads on its own (system prompt, project CLAUDE.md and AGENTS.md, skill list) is the project's
to keep small, and `.llm-orchestrator/lane-settings.json` is how it trims what a lane loads. Baseline, from
Phoebe's 128 lane sessions (`board/lanes/metrics.tsv`, `first_call`): 60,587 to 62,195 tokens at the first call
before trimming (11 sessions, median 61,961), and 33,904 to 43,664 after (117 sessions, median 39,318; the owner's
figure is 39.5k). Target: under 25,000. These are measured once, not enforced caps.

`lane.md` says: begin at once; work only in this worktree; open a draft pull request at the first commit
(`skills/finishing-a-branch/SKILL.md:84-85`); pick the cadence path for the change and run its review through the `requesting-code-review` skill; commit code only (no plan, record or work-log files); when done, push, set the pull request body to the
card (`head:` is the pushed commit), mark it ready whatever the result (ready = handed in; the lead lands only READY; a lane resumed by `fix` puts it back to draft with `gh pr ready --undo` first), send the lead one line, and end.

### Hand-in card (the pull request body)

```
lane: <id>   head: <sha>
result: READY | BLOCKED | GAVE-UP
did: <what changed>
checked: <commands run, with their pass line>
review: <verdict, findings fixed>
not done / risks: <lines>
for the owner: <a complete question, or none>
```

The card is at most 1,200 characters (Phoebe's hand-backs fell from 9,520 to about 2,100 characters once capped;
the lead reads every one). Then one message to `lead`: `lane <id>: PR #<n>, <result>`. Hand-in is not stored: `status` reads it from the pull
request. A lane blocked before its first commit has no pull request; it sends `lane <id>: BLOCKED, no PR. <complete
question>` and ends, and the lead answers with `fix`.
Follows: Phoebe `HANDBACKS.md` RELEASED lines (head, clean, what was done and not, next step), in a fixed shape.

### End, fixes, landing

The lane ends at hand-in; nothing waits. A finished background session's process is stopped by the supervisor
after about an hour unattached (agent-view page), so a waiting lane would be unreachable anyway.

- **Fix needed:** the lead runs `orch-lane.sh fix <id> "<what>"`, which is
  `claude stop <id>` (the lingering process of a `done`, `failed` or `stopped` lane) then
  `claude --resume <session> --bg "<what>"` with no other flags, so the session keeps its saved settings. A lane
  still `working` or `blocked` is refused; the lead uses `SendMessage`; the lane continues with its full history,
  updates its card and messages again.
- **Landed:** the lead lands through `skills/finishing-a-branch` (landing verdict, `gh pr ready`, `gh pr merge`),
  the one landing path, keeping the card at the top of the body. Then `orch-lane.sh done <id>`, which refuses
  unless the task is running and its pull request is merged (`done <id> --dropped` files a task as dropped, which
  does not unblock dependents): it checks the claim is owned by `lanes`, then `git worktree remove`, `orch-worktree-materialize.sh
  --release lanes <id>`, task to `done/`. (`orch-worktree-integrate.sh` removes worktrees only after its own local
  merge, `:302`, `:501`, so it is not used for pull-request landings.)

Follows: Gastown polecat lifecycle (`docs/concepts/polecat-lifecycle.md`: "Done means idle — session dies").

### Death and stalls

On each idle notice, and at `status`, the script compares each `running` task with `claude agents --json --all`:

| Lane state | Card on the PR | Meaning | Action |
|---|---|---|---|
| `done` | yes | finished | lead reads card |
| `done` | no | stopped early | `fix <id> "continue; write your card when done"` |
| any; task is `at-limit` | either | at its limit, not dead | `restart <id>`; attempts unchanged |
| `failed` / `stopped`, other cause | either | died | `fix <id> "continue"`, or `restart <id>` (attempts +1) when the session cannot continue |
| `blocked` | | waiting on a prompt or input | lead tells owner in full (what, where to answer) |

**At a usage limit** (built; 25 of Phoebe's 142 lanes had to be replaced for this). The lane's settings carry a
`StopFailure` hook with matcher `rate_limit` that runs `orch-lane.sh at-limit <id>`: it sets the task `at-limit`
with `limit_at`, unless the hook's `session_id` is not the session the ledger records (a replaced session changes
nothing). `autoContinueAtUsageLimit: false` keeps the stopped session from waking when the limit resets and
writing in a worktree its replacement now owns. `status` shows the task as `at-limit` with the one command to run.

The hook then restarts the lane itself (owner, 2026-11-30). It hands the work to a detached copy of the script
(`auto-restart <id>`, in a session of its own, so the hook returns at once and stopping the old session does not
stop it). If the account script offers a folder the task has not run on (`tried`), that runs `restart <id>`;
otherwise the task stays `at-limit`. Either way the owner gets one macOS notification naming the ticket:
restarted, not restarted because no other account is available, or could not be restarted. For this the lane
settings `env` also carries `ORCH_LANE_ENV` as a full path.

`orch-lane.sh restart <id> [--model <m>]` (Phoebe `limit_met`, `orch.py:2708`) takes a `running` or `at-limit`
task whose worktree exists. It asks the account script (section 7) first, stops the old session if it is still
listed (and starts nothing if a `working` or `blocked` one will not stop), then starts a fresh `lane-<id>` session
in the same worktree on the same branch, because a session cannot be resumed under another account. Its prompt is
the kickoff with "taking over from a session that stopped" and: read the lane page and the ticket, then `git log`,
`git status` and the branch's pull request, and carry on. It records the new session, `config_dir` and `tried`;
`attempts` rises only when the task was not `at-limit`. `fix` refuses an `at-limit` task and names `restart`.

**Telling the owner** (built). `notify` runs `osascript -e 'display notification …'` and does nothing where
`osascript` is absent. It fires when a lane meets a limit (saying whether it was restarted), when the lead is
restarted, when it stopped on an API error, and when a restart could not be done.

**A lead that stops** (built; owner, 2026-11-30: "make sure that the lead is restarted if it ever stalls";
reduced the same day after a design review: recovery is two paths, each ending in one notification). No daemon
and no polling.

1. A lane that hands in or asks (`lead-stalled --from-lane <id>`, `ask <id> "<question>"`) finds no live lead:
   the recorded session is not listed by its account's `claude agents --json --all` with a `pid`, or as `working`
   or `blocked` (a listing that cannot be read counts as alive). It starts a background lead on the lead's own
   account. Either way it prints `lead: <name> (session <id>)`, and the lane sends its message to that name.
2. The recorded lead stops at its usage limit. The plugin's `StopFailure` hook in `hooks/hooks.json` runs
   `orch-lane.sh lead-stalled` in every session of every project, so before anything else it exits 0, silently
   and without calling `claude` or `gh`, when `ORCH_LANE` is set (a lane keeps its own limit hook), outside Git,
   when the project has no ledger `lead` file (none is created), when the hook's `session_id` is not the recorded
   lead's, or when no task is open. Only then does it read `error` and detach. On `rate_limit`, when the account
   script offers an account the lead has not tried (asked as `lead`, with the lead's `tried`), a background lead
   starts there; with none, the owner is notified and the lead continues by itself when its limit resets (it
   keeps the default `autoContinueAtUsageLimit`).

Any other API error, for an interactive or a background lead alike: one notification ("stopped on an API error
(<error>). It carries on when a lane reports or when you type anything in it.") and nothing else. Nothing stops
or resumes a lead: an interactive row in `claude agents --json` has no `id` or `state`, so `claude stop` cannot
stop it and `claude --resume <id> --bg` on a running session starts a copy; and overloaded errors are common, so
acting on them would take the owner's terminal session away. Removed with this: resume-once, the `lead-resumed`
stamp, replacement after a second failure, `lead-off`, the three-per-hour bound, and
`templates/lead-settings.json`.

A new lead is `claude --bg --name lead --settings <file> --plugin-dir <plugin> "<prompt>"` from the project
root; the prompt says to use the lanes skill, run `takeover`, then `status`, and carry on. The settings file is
written without a template (auto mode, `crossSessionInbound: accept`, and `ORCH_HOME`, `ORCH_LANE_ENV` and the
account script's lines in `env`); its stall hook is the plugin's own. `launch` passes `--plugin-dir` for lanes
too: the plugin may be enabled in only one account folder, and a session moved to another would otherwise have
neither its skills nor its hooks. The script records the new lead at once (name `lead`, `config_dir`, `tried`),
starts it without the caller's `ORCH_LANE`, and stops the earlier lead if it is listed with an id. One `mkdir`
in the ledger (`lead-restart.claim`, dropped after ten minutes if left behind) lets one caller start it; another
starts nothing and prints the lead on record at once. The owner opens a restarted lead with
`claude agents`, then attach; the notification gives `CLAUDE_CONFIG_DIR=<dir> claude agents` when it is on a
named account folder.

**A lane's question does not depend on a message** (built). `orch-lane.sh ask <id> "<question>"` writes the
question to the task's `note:` field, which `status` prints as `<id>  asks: ...`, then does what a hand-in does
about the lead. The lane's message is only the wake-up.

**A lead on another account folder is woken by the script** (built; seen live on Claude Code 2.1.333,
2026-11-30). A message does not cross account folders: a lane under one folder that sends to a lead under
another gets "No agent named '<name>' is reachable". A one-off headless session started on the lead's folder
does reach it. So `lead-stalled --from-lane <id> [<pr> <result>]` and `ask` compare the lead's recorded
`config_dir` with the caller's (`${CLAUDE_CONFIG_DIR:-default}`). Same: the lane sends its own message.
Different: the script runs `claude -p "<send this text to the session named <lead>>" --model haiku
--permission-mode auto` under the lead's folder, with a 60-second limit and a text it builds itself
(`lane <id>: PR #<n>, <result>`, or `lane <id> asks: see orch-lane.sh status`; never the lane's free words),
and prints `relay: sent`. If the answer is not `sent`, the owner gets one notification and the lane reads
`relay: failed`. Either `relay:` line tells the lane to send nothing; the exit is 0.
`fix` clears the note.

Not yet built: at the third non-limit failure the task goes `escalated` with a complete entry in `owner.md`.
An account limit does not count: "If a helper meets a limit, its ticket is started again on the next account"
(`REPORT-to-Felipe.md:15-16`); at its limit is not dead (`:177`). No turn, token, time or concurrency caps.
Follows: Gastown respawn limit 3 (`internal/cmd/polecat_spawn.go:121`, `internal/cmd/sling.go:176`), liveness by
state rather than patrol agents.

The one guard kept, and its fault: after a reboot `status` lists dead lanes but does not restart them all at once;
the lead restarts them one per command. Fault: load average 32 and "It has 17 shells open. Why?" when everything
restarted together.

## 4. Ownership

Mechanisms, all existing or built in: the worktree registry claim (`orch-worktree-materialize.sh`, create-time);
one worktree per task for subagents writing inside a lane; Claude Code keeping a background session in its own worktree (agent-view page); and rule 1's single
named lead, which answers the recorded incident (two leads, not two lanes).

Not built: a PreToolUse hook refusing writes in another lane's worktree. No incident of a lane writing in another
lane's worktree is on record. Add it if one occurs: about 60 lines, reading `ORCH_LANE` against a marker file.

## 5. Merging

Only the lead lands, one at a time, through `skills/finishing-a-branch` (section 3). The project may substitute its
own landing command (Phoebe: `landing-batch.sh`). Lane deny rules in `templates/lane-settings.json`:
`Bash(gh pr merge:*)` and, with the base branch's name filled in per lane, `Bash(git push * <base>)`,
`Bash(git push * <base> *)`, `Bash(git push *:<base>)`, `Bash(git push *:<base> *)`,
`Bash(git push *:refs/heads/<base>*)`.

No bookkeeping merges: ledger, owner questions and reviews live outside Git; the card is the pull request body.
About half of Phoebe's merges were records; those disappear.

## 6. Idle capacity without the owner asking

`orch-lane.sh status` ends with one line, always (built):
`ready and unassigned: <ids>` or `nothing ready; <n> running; <n> waiting on owner`.
No hook and no daemon: Phoebe added a nudge, removed it, and restored it after tickets sat idle for three hours.
Session-start will print it when a ledger exists (not yet built); the lead runs `status` after every lane message or idle notice and
starts every ready task it has no written reason to hold. No number of lanes is fixed.
Fault: the owner asked "is everything that can be done in parallel being done in parallel?" and reversed a
four-lane cap ("the count of four agents is not a limit"). Phoebe's `max_lanes: 4` (`board/accounts.json`) is not
carried over. Follows: Gastown propulsion principle.

## 7. Multiple accounts

No setup (built). With `ORCH_LANE_ENV` unset, a lane or lead at its usage limit moves to the first of `~/.claude`
and each `~/.claude-*` folder whose `settings.json` has this plugin enabled under `enabledPlugins` (so only real
account folders with the plugin count) that is neither in `tried` nor the folder in use (`default_account`). A
first `start` stays on the lead's account. A project script, below, is optional and wins when set.

Project-side (built). If `ORCH_LANE_ENV` names an executable, `start` and `restart` run it with the task id and
the accounts already tried (the task's `tried`, comma-separated; `default` is the lead's own account). Its
`KEY=VALUE` output lines (e.g. `CLAUDE_CONFIG_DIR=~/.claude-tribe`; other lines are ignored, a leading `~/` is
expanded) go into the environment `claude --bg` is launched with, which is what selects the account's supervisor,
and into the lane settings `env` block (as is `ORCH_HOME` when the lead has it set, so the limit hook finds the
ledger; the settings file is written owner-only). A script named without a slash is the project's own file. A non-zero exit means no account is left: nothing is stopped or started.
The ledger records `config_dir`, and `status`, `fix`, `restart` and `done` ask that folder's supervisor about the
lane. The plugin has no account list and no scanner. Reason: which logins are separate and what plans allow are known only
to the project (`REPORT-to-Felipe.md` section 3: claude and mythos were one login). Follows: Gastown `gt account`
(a file and a lookup; "about 40 lines", `GASTOWN-TRIAL.md` section 3).

## 8. What the plugin ships

| File | New/changed | Size |
|---|---|---|
| `skills/lanes/SKILL.md` | built: the lead's page (the five rules, the loop: takeover, status, start, read cards, fix, restart, land, done) | 83 lines |
| `skills/lanes/references/lane.md` | built: the lane's only required reading | 66 lines |
| `scripts/orch-lane.sh` | built: `add`, `start`, `status`, `fix`, `restart`, `done` (`--dropped`), `takeover`, and for lanes and hooks `ask`, `at-limit` and `lead-stalled` | ~690 lines, bash 3.2 |
| `templates/lane-settings.json` | built: permission mode, deny rules, inbound accept, no auto-continue at a limit, limit hook, env | 29 lines |
| `hooks/hooks.json` | built: `StopFailure` runs `orch-lane.sh lead-stalled`, which acts only for the recorded lead | +11 lines |
| `<project>/.llm-orchestrator/lane-settings.json` | the project's own, optional: merged over the template | |
| `scripts/hooks/session-start.sh` | not yet: print `status` when a ledger exists; act-on-it line only for `lead` | +15 lines |
| `tests/test-orch-lane.sh` | built | ~330 lines |
| `README.md`, `ARCHITECTURE.md`, `AGENTS.md` (unmarked part) | changed: one paragraph each | ~30 lines |

Decided against (2026-11-30, after reading Phoebe's two-week record): tmux, a watchman daemon, a screen "hold"
queue, token guards, alarms, and a git hook guarding main. Lead restart was first on this list and was built the
same day at the owner's word, without a daemon (section 3).

Not built: tmux container; lease file; inbox folder; `wait` command (idle notices replace it); notice system
(SendMessage replaces it); lost-agents log (ledger plus `claude agents` replaces it); account scanner; ownership
hook (section 4); context or dispatch guards with token thresholds (Phoebe's 600,000-token guard refused a needed
dispatch, `hooks/context-guard.py:317`); state-page size caps; metrics files; agent teams.

What a project deletes from Phoebe's layer on adoption: `hooks/orch.py` lane, lease, wait, notice, check and
accounts commands; `board/STATE.md`, `orchestrator.lease`, `notice/`, `inbox/`, `lost-agents/`, `lanes/*.json`,
`*.run.sh`, `*.settings.json`, `lead-restart/`, `retired*`; `hooks/context-guard.py` and `dispatch-guard.py`;
numbered `KICKOFF-SESSION*` / `HANDOFF-*` files and `HANDBACKS.md` / `LIVE-WORKTREES.md`. It keeps
`landing-batch.sh` / `landing-plan.py` as its landing command and an account script for `ORCH_LANE_ENV`.

## 9. Acceptance, rollout, risks, settled decisions

### Acceptance criteria (each observable)

1. One live run: `claude --bg --settings <file>` is accepted and the setting applies (or the fallback is used and
   recorded in the spec).
2. `orch-lane.sh start T1` makes worktree `orch/lanes/T1`, a background session `lane-T1` in `auto` mode with
   `ORCH_LANE=T1` visible in its Bash, and task `running`; `claude agents --json --all` shows it `working`.
3. In a lane, `gh pr merge 1` is refused by permission rules.
4. The lane opens a draft PR at its first commit, ends with the card as PR body, and its message wakes the lead.
5. `orch-lane.sh fix T1 "<words>"` resumes the same session id and the lane acts on the words.
6. A second session that is not the recorded lead is refused by `start` and starts nothing.
7. A successor session, given only "continue", runs `status`, names every running lane, unread card and
   ready task, re-subscribes to idle notices, and can `done` a lane the earlier lead started.
8. Stopping a lane shows it as died in `status`; three non-limit failures set `escalated` with an `owner.md` entry
   (not yet built). A simulated limit marks the task `at-limit`, and `restart` starts a fresh session on the same
   worktree under the account the project script names, without counting an attempt (built; checked with a
   stand-in `claude` in `tests/test-orch-lane.sh`, not yet against a real limit).
9. A lane's tokens at its first tool call are under 25,000 on this repo (read from the transcript, once).
10. Over one working day on a real project: no commit on main that only touches records; no lane missing from
    `status`.

### Staged rollout

- **Slice 1 (built, 0.21.0):** `scripts/orch-lane.sh` (`add`, `start`, `status`, `fix`, `done`),
  `templates/lane-settings.json`, `skills/lanes/SKILL.md`, `skills/lanes/references/lane.md`,
  `tests/test-orch-lane.sh`. Starts with criterion 1. Removes tmux, the lease, the wait loop and handoff files.
- **Slice 2 (built):** the limit hook and `at-limit`; `restart`, by hand and from the hook; `ORCH_LANE_ENV`;
  `takeover` and the recorded lead; lead restart (`lead-stalled`; since then the plugin hook and the lead recorded by name replaced `lead-settings`, and `lead-off` and resume were removed); owner
  notifications; project lane settings; the 1,200-character card.
- **Slice 3:** the session-start line and its `lead`-only wording; escalation at the third non-limit failure.
- **Slice 4:** one live limit and one live lead failure, to confirm what slice 2 assumes (Risks, below); then Phoebe adopts it for one evening's tickets; compare merges/day and lead minutes with
  `board/metrics.tsv`; then delete the listed Phoebe parts.

### Risks

- `claude --bg` flags or `agents --json` fields change: the script reads only `state` and the id.
- Messages are held when lead and lane are in different permission classes (messaging page, inbound default):
  both run in `auto`; lanes set `crossSessionInbound: accept`.
- An idle notice expires after 12 hours or is lost on lead handover: `status` at session start covers it.
- The limit hook does not fire (the event or matcher changes, or a limit ends the session another way): the task
  stays `running` and `status` shows the lane `failed` or `stopped`; the lead runs `restart <id>`, which then counts
  an attempt.
- `autoContinueAtUsageLimit` is documented with scope "user or managed", so whether the value in the lane
  settings file passed by `--settings` is honoured must be checked in the first live run. If it is not, a lane
  at its limit both restarts on another account and wakes by itself when the limit resets.
- `--plugin-dir` together with `--bg` is taken from `claude --help` (both flags listed), not from a live run;
  on an account where the plugin is also installed, whether its hooks then run twice is unchecked (a second
  run finds the claim, or sends a second notification).
- From the Claude Code docs, checked 2026-11-30. Documented: `StopFailure` with matcher `rate_limit` and the
  input fields `session_id`, `error` and `error_details`; `autoContinueAtUsageLimit` (default true) and
  `fallbackModel`; `claude agents --json --all` listing interactive and background sessions, with `pid` and
  `status` while alive. Not documented, and what the first real run must check: (1) hooks inside a `--settings`
  file (Phoebe's lanes ran exactly this way in real use, so it is evidenced, not documented); (2) whether a
  hook's detached child survives `claude stop` of its session. Checked live on 2.1.333:
  cross-session messages do not cross account folders (section 3 has the relay). Also unseen: `claude stop` then `claude --resume <id> --bg` continuing an interactive lead.
- A retired lead is told and refused, not stopped. If one keeps acting, the owner stops it: `claude stop <id>`.
- A lane's message goes to the lead's recorded name, and does not cross account folders (verified live,
  2.1.333). With the lead on another folder the script relays the wake-up there; if the relay fails the owner
  is notified, and the card or the task's `note:` waits for the lead's next `status`.
- `auto` mode lets a lane run commands without prompts inside its worktree; the deny rules keep merge and push to
  main out of its reach.

### Settled decisions (the owner is not asked)

1. Draft pull request at the first commit (`skills/finishing-a-branch/SKILL.md:84-85`).
2. Account choice is a project script, not plugin code.
3. An account limit does not count toward the three attempts; the task restarts on the next account
   (`REPORT-to-Felipe.md:15-16`, `:177`).
4. The lead lands without asking and reports afterwards in one line (LAWS Ruling 6;
   `skills/finishing-a-branch/SKILL.md:8`). Anything visual still waits for the owner's look, as now.

## 10. Cadence path and protected files

Path: **Full.** With the hook gone the build still has shared state written across sessions (task files, PR
bodies), ordering (blockers, serialized landing) and retries with side effects (resume, account restart) — Full
signals in `skills/cadence/SKILL.md` line 31. Full means: this spec reviewed, two independent blind code reviews,
findings resolved, independent verification against the acceptance list.

Protected files touched: none (`AGENTS.md` only outside its `ORCH:LAWS` section). Hub touched:
`scripts/hooks/session-start.sh` (every session runs it; its tests must pass). `hooks/hooks.json` gains one
`StopFailure` entry (every session runs it; `tests/test-hook-latency.sh` times its no-ledger path).
