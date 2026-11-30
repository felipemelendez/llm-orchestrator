---
name: lanes
description: Use when the work is several independent tickets or a multi-part project whose parts would each end in their own pull request - run them as lanes, one background session per ticket in its own worktree - or when you are already the lead of a project's lanes. Not for a question, a single change, or tightly coupled edits.
---

# Lanes

A lane is a background session (`lane-<id>`) owning one ticket in its own
worktree; its pull request body is its card. Design: `docs/specs/lanes.md`.

## Rules

1. One lead: the session the ledger records, under whatever name it has. The
   first session to `add` or `start` is recorded by that command. Any other
   session starts nothing and does nothing with lane messages.
2. The lead plans and lands; it never writes code.
3. Only the lead lands, one at a time. Lanes cannot merge or push to the base.
4. Only the lead talks to the owner. A lane brings its question to the lead.
5. A lane does its own ticket only; other work goes on its card.

## Commands

`scripts/orch-lane.sh` in this plugin, run by the lead:

| Command | Does |
|---|---|
| `add <id> "<title>" [--ticket <path>] [--blocked-by <id,id>]` | adds a ready task |
| `start <id> [--model <m>]` | worktree `orch/lanes/<id>` from the fetched base branch, session `lane-<id>` |
| `status` | the recorded lead, each lane's state and pull request, owner questions; last line says what is ready |
| `fix <id> "<what>"` | continues a finished lane's session with your words |
| `restart <id> [--model <m>]` | stops the lane's session and starts a fresh one on the same worktree and branch |
| `takeover` | records this session and its name as the lead; any earlier lead is retired; clears `lead-off` |
| `lead-off` | the owner is stopping the lead on purpose: nothing restarts it until the next `takeover` |
| `done <id> [--dropped]` | after its PR merged (or to drop it): removes the worktree, files the task |

If `.llm-orchestrator.json` sets `roles.writer.model`, pass it as `--model`. Questions for the owner go in
`owner.md` in the ledger folder (`~/.llm-orchestrator/sessions/<hash>/lanes/`),
one complete `## ` heading each.

A project's `.llm-orchestrator/lane-settings.json` is merged over the lane
settings (fewer plugins or MCP servers, `fallbackModel`). If `ORCH_LANE_ENV`
names a project script, `start` and `restart` take the lane's account from its
`KEY=VALUE` output.

## Loop

1. Start with `orch-lane.sh status`; there is no handoff file and nothing to
   set up. Your first `add` or `start` records you as the lead unless another
   lead is still running; the script decides that, and refuses you if one is.
   Then run `orch-lane.sh takeover` only when the owner asked you to carry on
   the lanes; otherwise leave them to that lead.
   If `status` later says you are not the recorded lead, a newer lead took
   over: stop acting on lane messages, start and land nothing, and tell the
   owner once.
2. Start every task on the `ready and unassigned:` line unless you have a
   written reason to hold it. No fixed number of lanes.
3. After each start, `SendMessage` to `lane-<id>` asking to be notified when
   idle. The notice fires once, so ask again after every message and `status`.
4. On every lane message or idle notice, run `status` first: it is where a
   retired lead learns it is retired. When a lane reports, or `status` says
   `handed in`, read the card (the pull request body):
   - `READY`: land it with `finishing-a-branch`, keeping the card at the top
     of the body; visual work still waits for the owner's look. Then
     `orch-lane.sh done <id>`. Land only `READY` cards.
   - A question for the owner: ask it in full and add it to `owner.md`.
   - Something wrong: `orch-lane.sh fix <id> "<what to change>"`.
5. `BLOCKED, no PR` by message: the question came in the message; put it to
   the owner, then `fix <id> "<the answer>"`.
6. A lane `done` with a draft or no pull request and no message stopped early:
   `fix <id> "continue; write your card when done"`. `failed` or `stopped`:
   `fix <id> "continue"`. A `working` or `blocked` lane takes words by
   `SendMessage`; a `blocked` one may wait on a prompt (`claude attach <id>`).
7. A lane that meets its account's usage limit restarts itself on the next
   account when `ORCH_LANE_ENV` offers one, and the owner gets a notification.
   If it still shows `at-limit`, no account was left: run the
   `orch-lane.sh restart <id>` that `status` prints when one is.
8. After a reboot, restart dead lanes one per command.

## The lead

No start command: the owner opens `claude` in the project, and the session
that starts using lanes is the lead. Lanes send their messages to its recorded
name. A lead in bypass-permissions mode would hold those messages; use
default, acceptEdits or auto.

The plugin's `StopFailure` hook watches the lead. At its usage limit, a new
lead starts on the next account. On any other API error the session the owner
sits in is left alone: he is told, and it carries on at the next lane message
or anything he types. A background lead is resumed once, then replaced. A lane
handing in starts a new lead if the recorded one is gone. The owner gets a notification each time. A restarted
lead is a background session named `lead`: open it with `claude agents`, then
attach, or open `claude` and say to carry on.

If a lane's message never arrives, `status` still shows its pull request as
handed in.
