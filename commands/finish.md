---
description: Land the current branch through a pull request (the default), or merge locally, keep or discard. Nothing destructive without confirmation.
---

You are running `/llm-orchestrator:finish`.

User input: $ARGUMENTS (optional — chosen option number 1-4)

Preconditions:
- `/llm-orchestrator:verify` returned green.
- `/llm-orchestrator:review` verdict is `READY`; or `READY-WITH-FIXES` with the mild findings handled; or `NOT-READY` with every blocking finding recorded `refuted`, `settled`, `follow-up` or `dropped` and the mild ones handled (mild findings never start another round).
- Every task heading checkbox in the plan file is ticked.

If preconditions are not met, stop and report which one. If they are met, this
runs now: a landing verdict is landed in the session it arrives, never held
for a sibling (`finishing-a-branch`'s `references/landing-rules.md`).

Short path: an option named in `$ARGUMENTS` always wins. With none, when the
branch's pull request is already open against the default branch, reviewed,
at the local tip, with checks green or running, no other ticket builds on it
(tickets that build on each other go through option 1 and the landing rules),
and landing is authorized, follow the skill's short path (merge, confirm,
update the base, read CI on the base, delete the merged local branch) and go
to step 6. CI on the pull request and on the default branch is the base
check; the full local suite is not run after the merge.

Steps:

1. Invoke `finishing-a-branch`.

2. Detect environment:
   - Current branch (`git rev-parse --abbrev-ref HEAD`).
   - Detached HEAD?
   - In a worktree (`git rev-parse --git-dir` vs `--git-common-dir`)?
   - Worktree marked (`.orch-worktree` present)?
   - Base branch (`git symbolic-ref --short refs/remotes/origin/HEAD` without its `origin/`
     prefix, or ask). A ticket stacked on an open branch (its `Requires landed:` dependency is
     not landed by landing rule 4's test; a PR number: its `headRefName`; `CLOSED` unmerged or
     `isCrossRepository`: build on the default branch, rule 4) uses that branch as `<base>`; the
     skill's option 1 says the rest.

3. If `$ARGUMENTS` names an option, honour it (go to step 4). If it is empty and landing is authorized (the laws' Landing rule, a ruling, or the user's request), take option 1 without a menu. Only when neither applies, present the options menu with a one-line recommendation:

```
1. Push and open PR (default)
2. Merge locally into <base> (only when the user picks it)
3. Keep as-is
4. Discard (requires typing "discard")
```

4. On user choice (or `$ARGUMENTS` if provided):
   - **1**: follow `finishing-a-branch` option 1 exactly (push, PR reuse or create, retarget,
     merge, then the short path's steps). Worktree cleanup only after the merge.
   - **2**: follow the skill's option 2 exactly. Offer worktree cleanup.
   - **3**: Print where branch + worktree live.
   - **4**: require the literal word `discard`, then follow the skill's option 4 exactly.

5. Worktree cleanup (only when user accepted):
   - Must have `.orch-worktree` marker.
   - `cd <main repo root>` first.
   - `git worktree remove <path> && git worktree prune`.

6. Report:

```
Changed:
- <pushed and opened PR #N | merged PR #N; CI on <main>: <passed | running | failed, as read; or "CI ran on the pull request only"> | merged locally | kept | discarded>
- <worktree cleaned up | preserved>
Next:
- <next step>
```

Constraints:
- Never force-push, and never rewrite pushed history. Investigate a rejected push.
- Never delete a worktree without the `.orch-worktree` marker.
- Never auto-discard without the literal `discard` word.
- Never delete a branch whose work has not merged; that needs the owner.
