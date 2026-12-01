---
name: handing-off-to-fresh-context
description: Use when context is filling on a long task, when the owner says he is ending this session or starting a new one, when he asks for a kickoff, handoff or start prompt, or when you stop with work still open. Leaves a short note so the work resumes by itself after compaction or in a new session.
---

# Handing off to fresh context

Leave a brief note carrying conversational state so work survives compaction. Existing task requirements and source remain authoritative; a handoff is not execution evidence.

## When to use

- At a clean stopping point — a step finished, tests green, nothing in flight. Best moment.
- When the handoff-nudge hook tells you to (it fires once when context first crosses 950K tokens).
- When the user runs `/llm-orchestrator:handoff`.
- When the owner says he is ending this session or starting a new one, or asks for a kickoff, handoff or start prompt; and whenever you stop with work still open. These also write the note for a new session, below.

## When NOT to use

- Before compaction without an enabled cadence: mid-step with edits in flight or tests red — finish to a clean point first. With one: preserve an honest pending handoff if context pressure interrupts work. Neither holds back the note for a new session: when the owner is switching sessions or you stop with work open, write it then and record the red check as pending.
- Short tasks that will finish before context strains.

## Steps

1. Read project cadence configuration. With `enabled: true` and `workflow: "proportional"`, use task-owned scratch outside the repository. Resolve installed `orch-task-resources.py` through the cadence skill; if needed, allocate with `python3 <helper> start --project <root> --task <slug>`. Acquire a consumer lease before writing `<scratch>/handoff.md`. Report the task ID, recovery state path and note path in the conversation. Never adopt arbitrary scratch or another task's note. A disabled or absent cadence uses `docs/llm-orchestrator/handoffs/<date>-<slug>.md`. Overwrite the same note, never create v2 siblings.
2. Write a few bullets, nothing more:
   - **What's done / what's next** — one line each.
   - **Verification** — actual command/result and trusted receipt pointer if available, plus pending checks or failures. Never turn a remembered result into fresh evidence.
   - **Don't-do notes** — anything that emerged this session that isn't obvious from the code.
3. Keep it short. Release the lease after consumers stop, but retain unfinished task resources. Call helper `finish` only after deliverables are preserved and the note is consumed; pausing or compaction never marks completion.

## The note for a new session

A brand-new session in this project is shown one note at start, kept outside Git. `scripts/lib/orch-handoff-note.sh` in this plugin (two folders above this skill's folder) prints its path with `path`, replaces it from standard input with `write` (adding a first line with the session id and time), and removes it with `clear <written time>`. A lane never writes it.

Write or refresh it on the last two triggers above and when the handoff nudge fires. Same short shape, for a session that saw none of this conversation: what is open and who owns it, what is running, what is next, what not to touch. Use full paths, branch names and pull request numbers, and in a cadence project the task ID and the scratch note's path; never "as discussed above". Then tell the owner one line: "Open a new session in this project; it will pick this up by itself." Never print a prompt for him to paste.

A new note replaces the old one, and the session that reads a note clears it, with the command its start message gives, when the work it listed is finished; a note written since is kept.

## Output shape

Announce `Changed:` with the path and the project's `Verification:` (enabled cadence) or `Verify:` (no cadence) disposition. Preserve outstanding source obligations. Don't switch sessions unless context is full.

## Resume contract

Proportional: recover the exact task ID/state, inspect helper `status`, and acquire a lease before reading the note. Reconcile against source and pending work. Reuse matching trusted execution evidence while covered inputs remain unchanged; rerun only affected stale, missing, failed or required checks. A turn boundary alone never requires rerunning checks. Retain the note until consumed.

Without an enabled cadence: run the verify command first and confirm green. If it diverges from the note, debug that first.

## Anti-patterns

- Writing a long document — it's a few bullets, not a report. Cite `git diff` / the plan for detail.
- Duplicating the plan file's checkboxes — the plan file is the source of truth.
- Treating a handoff's prose as proof of passing checks.
