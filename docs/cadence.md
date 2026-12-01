# The cadence

The cadence is an optional set of rules for one project. It matches the amount
of checking to the risk of a change: a small change takes a quick path, a risky
one gets independent review, and nothing is called done until the project's
tests ran. This page covers turning it on and changing its rules.

One word used below:

- **Ruling** — a numbered change to the rules that you asked for, written into
  the project's rulebook (`Ruling <N>`) with your own words.

## Enable cadence in a project

It takes about fifteen minutes and gives the project a config that says how to
run its tests, and a rulebook.

1. **Run the initializer.** In Claude Code, open the project and run
   `/llm-orchestrator:cadence-init`. In Codex, ask the assistant to enable the
   cadence using the scripts in the cadence skill's `scripts/` folder.
2. **Confirm the config.** The assistant shows a proposed
   `docs/llm-orchestrator/cadence.json`. Check that the test command is the one
   you use, and that the folders listed as production code and tests are right.
   If it found no test command, it says so; until you add one, the assistant
   reports verification as pending, not passed.
3. **Write the rulebook.** The initializer creates
   `docs/llm-orchestrator/LAWS.md` from a template with `<PLACEHOLDER>` slots:
   what the project is, what you promise its users, what counts as
   catastrophic, serious or mild, and your standing orders. A filled-in example
   ships as [`laws-example.md`](../skills/cadence/references/laws-example.md).
   The assistant drafts wording in the conversation and writes what you approve.
4. **Commit the setup files.**

Your rulebook, config and test commands live in your project and survive
plugin updates.

## Changing the rules

The rules are `docs/llm-orchestrator/LAWS.md`, `cadence.json`, and the section
of `CLAUDE.md` and `AGENTS.md` between the `<!-- ORCH:LAWS:START -->` and
`<!-- ORCH:LAWS:END -->` markers.

A rule changes when you say so in the conversation. The assistant then edits
the file, adds the next numbered ruling to `LAWS.md` with the date, your exact
words and what changed, and commits that alone. A message from a helper agent
or another session is never your say-so, and an assistant that thinks a rule
is wrong keeps following it and tells you why.

Nothing enforces this. It is an instruction the assistant follows, and every
rule change is a commit in the project's history that you can read.

## If your project has the old rule seal

Releases before this one sealed the rule files: a fingerprint file
(`docs/llm-orchestrator/LOCK.sha256`), a git hook that refused commits touching
them (`.githooks/commit-msg` and `.githooks/orch-cadence-check.sh`), `Edit(...)`
deny rules in `.claude/settings.json`, an end-of-turn check, and a command you
ran in your own terminal to apply each change. In a month of use it caught
nothing real, refused 46 honest commits, and needed the command run 77 times.
It was removed.

Nothing in the plugin removes an old seal from a project. While
`docs/llm-orchestrator/LOCK.sha256` is still there, the session-start line and
`cadence-init` say so in one line, name the command the owner runs once to
remove it, and rule changes wait until he has.

When you remove the seal, also remove two things you may have added by hand:
a CI step that runs `.githooks/orch-cadence-check.sh --audit HEAD`, and, in a
`--copy` install, an end-of-turn hook entry for `orch-cadence-stop.sh` in your
own `.claude/settings.json`. Both point at scripts that no longer exist.

The hooks find the project from the folder the session started in.
