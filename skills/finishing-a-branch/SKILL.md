---
name: finishing-a-branch
description: Use when a branch's work is done and tests pass, to land it through a pull request (the default), or merge locally, keep or discard. Nothing destructive without confirmation.
---

# Finishing a branch

`<main>` is the default branch; `<base>` is the branch a pull request points at.

## Short path: the pull request is reviewed and its checks are green

The default with no option supplied (a supplied option always wins) when the
pull request is yours and points at `<main>`, no other ticket builds on it, it
has a landing verdict (Preconditions), landing is authorized (the laws' Landing
rule, a ruling, or the user's request), and its head is the local tip
(`gh pr view <n> --json headRefOid,isDraft` against `git rev-parse <branch>`;
if not, push first and wait for the checks). A draft: `gh pr ready <n>` and
write its title and body as option 1 does, before merging.

1. Merge: `gh pr merge <n> --merge` once `gh pr checks <n> --watch` ends green.
   Checks running and required (`gh api repos/{owner}/{repo}/branches/<main>/protection`
   lists them): `gh pr merge <n> --auto --merge`; unrequired, `--auto` merges at
   once, unchecked. Do not wait: do steps 2 to 5 once it merged. Never
   `--delete-branch` (from a worktree it also switches and deletes locally).
2. Confirm: `gh pr view <n> --json state` says `MERGED`.
3. Update the base: in the checkout that holds `<main>` (`git worktree list`),
   `git pull --ff-only`; if none holds it, `git fetch origin <main>:<main>`.
4. Read CI on the base: `gh run list --branch <main> --limit 1`, for the merge
   commit. Report its state as read (passed, running or failed) without
   waiting. CI runs only on pull requests: report "CI ran on the pull request
   only". Never write a CI result that was not read. Failed: fix it in a new
   pull request.
5. Delete the merged local branch: remove its worktree if marked
   `.orch-worktree`, by `using-git-worktrees`' Cleanup (release the claim
   first; a denied release keeps the worktree), then `git branch -d <branch>`.
   If `-d` refuses: `git branch -D <branch>`, alone in its command; the guard
   allows it only when the branch is an ancestor of the origin default branch
   (`git merge-base --is-ancestor <branch> origin/<main>`). A squash-merged
   branch is not one: its owner deletes it. A
   branch checked out in the main checkout stays: say so in one line, and do
   not switch branches there.

Done. The base check is CI on the pull request and on `<main>`; the full local
suite is not run after the merge. Work that never merged is not deleted, and
destructive git on unmerged work needs the owner (option 4).

The longer procedure below is for the rest:

- **No CI in the project.** After the merge, run the full suite on `<main>`,
  one suite at a time. Red: stop and report.
- **Checks red.** Never merge red; fix the branch first.
- **No pull request yet, or a conflict with the base.** Option 1.
- **Several tickets that build on each other.** Option 1, by
  [references/landing-rules.md](references/landing-rules.md): a landing verdict
  is landed now, never held for a sibling, and nothing new is committed on
  that head.

## Proportional cadence

For enabled `workflow: proportional`, finish the cadence's selected path,
reusing valid checks. Land by the short path or option 1 without a menu when
the laws' Landing rule or the user authorizes it. After consumers stop and
work is preserved, finish resources through the task helper: clean disposable
copies; retain unique/dirty/active work and report its path. Stop here; the
preconditions below are for projects without an enabled cadence.

## Preconditions

Before the longer procedure:
- `/llm-orchestrator:verify` has been run; tests pass.
- `/llm-orchestrator:review` has been run on the whole branch; the verdict is `READY`; or `READY-WITH-FIXES` with its mild findings handled and recorded; or `NOT-READY` with every blocking finding recorded `refuted`, `settled`, `follow-up` or `dropped` and the mild ones handled. None of these needs another review (`receiving-code-review`).
- **Regression check passes.** Run:
  ```bash
  orch_lib() { local n="$1" p; for p in "${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/$n" "$HOME/.claude/llm-orchestrator/scripts/lib/$n" "$(pwd)/.claude/scripts/lib/$n"; do [ -f "$p" ] && { printf '%s\n' "$p"; return; }; done; find "$HOME/.claude/plugins" -name "$n" -path '*llm-orchestrator*' 2>/dev/null | sort -V | tail -1; }
  L=$(orch_lib orch-detect.sh) && . "$L" && orch_regression_check <project-dir>
  ```
  `0`: passes. `1`: a green suite now fails; fix that before any merge or PR. `2`: stderr says whether no baseline was recorded (say so and continue) or no test command is detected anymore (a blocker).

If any precondition is false, do that first.

## Options

An option the user supplied is honoured first (discard still needs the literal confirmation). With none and landing authorized, take the short path or option 1 without the menu; otherwise present it.

```
1. Push and open PR (default)
2. Merge locally into <base> (only when the user picks it)
3. Keep as-is (no action; come back later)
4. Discard
```

On a detached HEAD (`git rev-parse --abbrev-ref HEAD`) drop options 2 and 4 and
push with `git push origin HEAD:refs/heads/<new-branch>`.

### 1. Push and open PR (default)
- **Base.** `git symbolic-ref --short refs/remotes/origin/HEAD` without its `origin/`
  prefix, or ask. A ticket stacked on an open branch (its `Requires landed:` dependency is
  not landed by landing rule 4's test; a PR number: its `headRefName`; `CLOSED` unmerged or
  `isCrossRepository`: build on the default branch, dropping its commits as rule 4 says)
  uses that branch as `<base>` (rule 3). Such a PR is opened, never merged here: it lands
  after its base does, once it points at the default branch.
- **Push.** If the branch has an `OPEN` PR someone else owns (`gh pr view <branch> --json
  state,author`), move your work to a new branch before pushing (rule 9). Then
  `git push -u origin <branch>`. Never rewrite pushed history; investigate a rejected
  push; force-push only with explicit user authorization.
- **One PR per ticket.** An `OPEN` PR on the branch that is yours: reuse it and write its
  title and body, `gh pr edit <n> --title "<title>" --body-file <file>`. Otherwise
  `gh pr create --base <base> --head <branch> --title "<title>" --body-file <file>`,
  `--draft` while work is in progress. Either way, `gh pr ready <n>` on a landing verdict
  unless the person wants it kept a draft. Title and body:
  [references/pr-body.md](references/pr-body.md).
- If the PR's `baseRefName` differs from `<base>` (its old base landed, or the plan now
  names another open branch): `gh pr edit <n> --base <base>`.
- Before any merge, whether or not the PR was retargeted: `git fetch origin`, merge
  `origin/<base>` in (a squash-merged base: landing rule 5), run the checks and push (a
  no-op when the branch is current). A merge that needed conflict resolution gets one
  scoped Standard review of the resolution diff first (rule 2).
- **Merge** only when authorized and the PR's own `baseRefName` is the default branch:
  when the repository requires its checks before a merge (branch protection or a
  ruleset), `gh pr merge <n> --auto --merge`; otherwise, or when auto-merge is off,
  `gh pr merge <n> --merge` once the checks are green. Then the short path's steps 2
  to 5 (rule 5's session-start catch-up does them otherwise). A dropped queue entry or
  failed check: fix it, turn auto-merge on again. With `delete-branch-on-merge` on,
  GitHub points the PRs stacked on `<branch>` at `<main>`; otherwise their owners
  retarget their own PRs (rule 5).
- Many tickets: one PR at a time. After each merge, fetch and merge `origin/<main>` into
  each still-open branch you own that builds on `<main>`, then each updated parent into
  its stacked children, and run the checks (rule 5).
- Not authorized to merge: stop after opening, report the URL, keep the worktree.

### 2. Merge locally (opt-out)
- Only when the user chose it. A ticket stacked on an open branch, or one with an open
  PR, is never merged locally: refuse and offer option 1 (rule 3).
- `git checkout <base>`, `git pull --ff-only` when a remote exists, then
  `git merge --no-ff <branch>`.
- Run the suite on the merged tree: nothing else checks it. If it fails, stop, leave the
  branch and worktree where they are and report; nothing was pushed.
- Only once green: offer cleanup if the branch lived in a worktree marked
  `.orch-worktree`, then `git branch -d <branch>`.

### 3. Keep
- No-op. Print where the branch and worktree live.

### 4. Discard
- Require the user to type the word `discard` literally.
- Only then, from the ticket's own worktree: `git switch --detach`, then hand the person
  `git branch -D <branch>` to run (the guard refuses it for unmerged work). From anywhere
  else they remove the marked worktree first; never a checkout of `<base>` by bare name,
  which can create a tracking copy of another owner's branch.
- A PR you own: `gh pr close <n>`, never with its delete-branch flag (someone else's:
  leave it). When `gh pr list --base <branch>` is empty, hand the person the remote
  deletion too; otherwise comment on each stacked PR that its base was discarded, since
  deleting a branch closes every PR stacked on it.
- Cleanup worktree only if marked `.orch-worktree`.

## Output shape

```
Changed:
- Merged PR #142 with a merge commit; pulled main; deleted feat/x
Verify:
- CI on PR #142: passed; on main: <passed | running | failed, as read>   (no CI: <full suite on main> → <result line>)
Next:
- PR for the next ticket, or none.
```
