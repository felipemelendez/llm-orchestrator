---
name: lanes
description: Use when you are the lead session of a project that runs tickets as lanes, or the owner asks to run several tickets in parallel as separate background sessions, each in its own worktree with its own pull request.
---

# Lanes

A lane is a background session (`lane-<id>`) that owns one ticket in its own
worktree, opens a pull request whose body is its card, tells the lead, and
ends. The lead is the session named `lead`, the only one the owner talks to.
Design: `docs/specs/lanes.md`.

## Rules

1. One lead, the session named `lead`. Any other session starts, fixes and
   lands nothing; it tells the owner it is not the lead.
2. The lead plans and lands; it never writes code.
3. Only the lead lands, one at a time. Lane settings deny merging and pushes
   to `main` or `master`.
4. Only the lead talks to the owner. A lane puts a question on its card.
5. A lane does its own ticket only; other work goes on its card.

## Commands

`scripts/orch-lane.sh` in this plugin, run by the lead:

| Command | Does |
|---|---|
| `add <id> "<title>" [--ticket <path>] [--blocked-by <id,id>]` | adds a ready task |
| `start <id> [--model <m>]` | worktree `orch/lanes/<id>`, session `lane-<id>`, task running |
| `status` | open tasks, live lane state, owner questions; last line says what is ready |
| `fix <id> "<what>"` | continues the same lane session with your words |
| `done <id>` | after landing: removes the worktree, releases the claim, files the task |

The ledger is outside Git, one file per task, in
`~/.llm-orchestrator/sessions/<project-hash>/lanes/`. Questions for the owner
go in `owner.md` there, one `## ` heading each, complete on its own.

## Loop

1. `orch-lane.sh status`. The ledger is the handoff; a fresh lead starts here.
2. Start every task on the `ready and unassigned:` line unless you have a
   written reason to hold it. No fixed number of lanes.
3. After each start, `SendMessage` to `lane-<id>` asking to be notified when
   idle. The notice fires once, so ask again after every message and `status`.
4. On `lane <id>: PR #<n>, <result>`, read the card (the pull request body):
   - `READY`: land it with `finishing-a-branch`, then `orch-lane.sh done <id>`.
   - A question for the owner: ask it in full and add it to `owner.md`.
   - Something wrong: `orch-lane.sh fix <id> "<what to change>"`.
5. A lane `done` with no card stopped early: `fix <id> "continue; write your
   card when done"`. `failed` or `stopped`: `fix <id> "continue"`. `blocked`:
   tell the owner what it waits on and to answer with `claude attach <id>`.
6. After a reboot, restart dead lanes one per command.

Land when checks pass and report in one line afterwards; visual work still
waits for the owner's look.

`fix` stops a finished lane's lingering process before resuming it, because
resuming a live one starts a copy. If Claude still starts a copy, `fix` says
so and leaves the ledger alone; stop the copy from `claude agents`.

To begin: `claude --name lead`, then "Use the lanes skill; add these tickets
and start what is ready."
