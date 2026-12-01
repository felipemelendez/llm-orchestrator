# LLM Orchestrator

[![License](https://img.shields.io/github/license/felipemelendez/llm-orchestrator?color=blue)](./LICENSE) [![Last commit](https://img.shields.io/github/last-commit/felipemelendez/llm-orchestrator)](https://github.com/felipemelendez/llm-orchestrator/commits/main) ![Claude Code](https://img.shields.io/badge/Claude%20Code-plugin-blueviolet)

**Plan it, build it, review it, and check it.**

LLM Orchestrator is a plugin for Claude Code, with a smaller part for Codex. It helps the assistant turn an idea into a saved plan, build it task by task, have the change reviewed by independent reviewers, and run the tests before it says the work is done.

New in 0.18.0: agents open as many branches as the work needs, branches can build on each other, pull requests open early as drafts and merge on their own once checks pass, and agents never stop to wait for you. In 0.17.1: the commit hook and the CI audit compare the lock manifest as a whole, so adding an entry to it needs a ruling too. In 0.17.0: every plan task names its review path (Simple, Standard or Full) and the signal behind it; the cadence skill lists in plain words what forces Full, and one signal is enough; a security, privacy or data-integrity finding is deferred only when the person says so, because a failed reproduction does not disprove it. [All changes](./CHANGELOG.md).

## Is it right for you?

It spends more tokens to get a result you can trust: plans, fresh reviewers and real test runs cost more than a single prompt. Use it for multi-step features, refactors across files, debugging that needs investigation first, and work you want to hand off. For one-line fixes, it adds little.

Claude Code already has plan mode, `/code-review`, worktrees and memory. The plugin uses them where they do the job and adds the rules around them: when a step is required, what counts as proof, and in what order steps run. The full comparison: [What Claude Code does and what this adds](./docs/anthropic-ecosystem.md).

## Quick Start

**Requirements:** Claude Code or Codex, plus Bash, Git and Python 3. Node.js is needed only for the visual brainstorming panel. Optional: with both the `claude` and `codex` command-line tools installed, a change written by one is reviewed by the other.

### Install on Claude Code

Run these one at a time inside Claude Code:

```text
/plugin marketplace add felipemelendez/llm-orchestrator
/plugin install llm-orchestrator@llm-orchestrator
```

Restart Claude Code, then run `/plugin`: it is installed when `llm-orchestrator` is listed. More options and settings: [Install and settings](./docs/install.md).

### Install on Codex

In your terminal, clone the repository into a folder you will keep, then:

```sh
git clone https://github.com/felipemelendez/llm-orchestrator.git
cd llm-orchestrator
codex plugin marketplace add "$PWD"
codex plugin add llm-orchestrator@llm-orchestrator
./scripts/install.sh --codex
```

Open a new Codex session, run `/hooks`, and trust the plugin's hooks. Details: [Codex](./docs/codex.md).

### First use

1. On an existing project, run `/llm-orchestrator:onboard` once. The assistant studies the code and, with your approval, writes the project's main decisions and conventions into `CLAUDE.md`. (`/llm-orchestrator:init` is different: it only adds empty starter files and folders, and most projects do not need it.)
2. Ask for what you want, in plain words. For a feature, the assistant asks a few questions, saves a spec, turns it into a plan (`/llm-orchestrator:plan`), builds it, has it reviewed (`/llm-orchestrator:review`) and runs the tests (`/llm-orchestrator:verify`).
3. To work from a plan you already have, say so: "Implement the plan in `docs/feature-plan.md` and report the review and test results."

Every command: [commands guide](./docs/commands-guide.md). A worked example: [walkthrough](./examples/walkthrough.md).

## What happens by default

Out of the box the plugin stays quiet and adds these things:

- **Skills load when a task needs them.** Planning, debugging, test-first work and review each have a skill. Questions and small edits need none.
- **Landing rules for long projects.** One page, `skills/finishing-a-branch/references/landing-rules.md`, says that a passing review is landed in the same session, that a branch builds on main or on the open branch it depends on, and that a branch gets one whole-branch review, then fix-and-check rounds while each finds real defects, before it lands or is split. The session opens with a landing board: which branches are waiting and for how long. Learned on a project that ran 370 reviews in four days and merged nothing.
- **A completion check.** When the assistant finishes work it ends with a `Verification:` line: `PASS` (checks ran and passed), `PENDING`, `BLOCKED` or `NOT APPLICABLE`. If a reply says `Verification: PASS` and no test ran and passed in that turn, a hook sends the assistant a note saying so. You see nothing, and it never blocks.
- **Two guards.** In your main working folder (not a separate worktree the plugin created), git commands that would throw away uncommitted work, such as `git reset --hard` or `git stash`, are refused. So is skipping git's own hooks or commit signing (`--no-verify` and similar).
- **Reviews cannot fill the disk.** The reviewers the plugin starts get a third guard, which refuses commands that could fill the disk; your own sessions do not. Reviews also stop when the disk runs low, and remove their copies when they finish.
- **Two short reminders, only when they apply.** Asking about a library, version or security topic while designing something reminds the assistant to check current docs first. On a very long conversation, the assistant is reminded once to write a handoff note ([when](./docs/install.md#other-settings)).
- **A new session carries on by itself.** When you end a session, ask for a handoff, or the assistant stops with work still open, it leaves one short note for the project outside Git and tells you to open a new session. The new session is shown where the note is (if it is under 7 days old) and how many lanes are open, reads it first, and tells you in a line or two what it is picking up. You never paste a prompt.
- **Nothing leaves your machine.** Usage telemetry is off unless you turn it on.

Every hook and switch: [Settings](./docs/install.md#settings).

## Lanes (optional, for many tickets)

Open `claude` in your project as usual; there is no start command and you do not have to ask for lanes. A question or a single change is handled in that session. When the work is several separate tickets, or a project whose parts each end in their own pull request, the session becomes the lead: it starts each ticket as its own background session in its own worktree, reads the pull request each one opens, and lands them one at a time. If the lead stalls it is restarted in the background and you get a notification; to pick the work up yourself, open `claude` in the project and say to carry on. Details: [docs/specs/lanes.md](./docs/specs/lanes.md).

## The cadence (optional, per project)

The cadence is a set of project rules that matches the amount of checking to the risk of a change. You turn it on per project with `/llm-orchestrator:cadence-init`; projects that do not are unaffected.

Before changing code or tests, the assistant reads the project's rulebook (`docs/llm-orchestrator/LAWS.md`) and picks a path:

- **Simple** — a small change that is easy to undo. Make it, read the diff, run the tests.
- **Standard** — a change in behaviour with real edge cases. Adds one independent review.
- **Full** — a change that touches several systems, is hard to undo, or changes how checks or security work. Adds a reviewed spec, two independent reviews, fixes, and a final check by someone other than the writer.

The rulebook and config change when you say so in the conversation: the assistant edits the file, records a numbered ruling with your words, and commits it alone. Setup and changing the rules: [The cadence](./docs/cadence.md). What the design rests on, with sources: [docs/cadence-evidence.md](./docs/cadence-evidence.md).

## Where to go next

- [Project policy, role settings, shared capacity and test commands](./docs/project-policy.md) — opt-in capabilities that do not require Cadence.
- [Install and settings](./docs/install.md) · [The cadence](./docs/cadence.md) · [Codex](./docs/codex.md) · [Running a review by hand](./docs/codex-provider.md)
- [Commands](./docs/commands-guide.md) · [What Claude Code does and what this adds](./docs/anthropic-ecosystem.md)
- [Measurements](./docs/MEASUREMENTS.md) — what has been measured, including what did not help.
- For contributors: [Architecture](./ARCHITECTURE.md), [Contributing](./CONTRIBUTING.md), [skills guide](./docs/skills-guide.md), [manual testing](./docs/manual-testing.md).

## License

MIT. See [`LICENSE`](./LICENSE).
