---
description: Find a bug's root cause before fixing it (runs the systematic-debugging skill).
---

You are running `/llm-orchestrator:debug`.

User input: $ARGUMENTS (optional — failing command, file path, or symptom)

Steps:

1. Gather the failing thing:
   - If `$ARGUMENTS` is non-empty, treat it as the symptom or command.
   - Otherwise take the failure from the conversation or a failing check you can run; ask once for the failing command only if neither has it.
   - Recent touches: `git log --oneline -10 -- <path>` if a path is implied.

2. Invoke the `systematic-debugging` skill. Follow it.

3. When a hypothesis is confirmed, write the failing reproduction test before the fix. Invoke `verification-before-completion` before claiming the bug is fixed.

Output shape: as defined by `systematic-debugging`.

Constraints:
- No fix before root cause.
- After 3 failed hypotheses, write them up for the person (a PR comment labelled `needs-person` when there is a PR), stop this investigation and move to other work.
- No refactoring during debugging.
