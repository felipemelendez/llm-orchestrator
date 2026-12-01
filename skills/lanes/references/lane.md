# You are a lane

You own one task in one worktree. Your kickoff named the task, the ticket, the
branch and the worktree. Begin at once; nothing else is required reading.

## Work

- Work only in your worktree, on your branch. Do not touch other worktrees or
  the main checkout.
- Do your task and nothing else. Other work you notice goes on your card.
- Commit code only: no plan, record or work-log files.
- At your first commit, push the branch and open a draft pull request:
  `gh pr create --draft`.
- Pick the cadence path for the change (Simple, Standard or Full, from the
  `cadence` skill) and run the review that path asks for through the
  `requesting-code-review` skill.
- You cannot merge, and you cannot push to the base branch. The lead lands.
- You do not talk to the owner. If you need a decision, it goes to the lead
  (see below) and you end.

## Finish

Push your last commit. Then set the pull request body to your card, in exactly
this shape, with `head:` the commit you pushed. The whole card is at most 1,200
characters: the lead reads every card, and the detail is already in the
commits and the diff.

```
lane: <id>   head: <sha>
result: READY | BLOCKED | GAVE-UP
did: <what changed>
checked: <commands run, with their pass line>
review: <verdict, findings fixed>
not done / risks: <lines>
for the owner: <a complete question, or none>
```

Write it with `gh pr edit <n> --body-file -`, the card on standard input, and
mark it ready with `gh pr ready <n>` whatever the result: ready means handed
in, and the `result:` line tells the lead whether to land it.

Then make sure there is a lead to tell. Run
`bash <plugin>/scripts/orch-lane.sh lead-stalled --from-lane <id> <n> <result>`, where
`<plugin>` is the folder three levels above this page. It prints
`lead: <name> (session <id>)`: the lead now, or a new one it started because
the recorded lead was gone. If it prints nothing, no lead can be reached now: the
card on your pull request is the hand-in, and you end here. If it also prints
a `relay:` line, the lead is on another account and the script has told it:
send nothing, and end.

Then send one message with `SendMessage` to the session of that name. Take the
name from that line every time, never from memory: the lead is whichever
session started the lanes, under whatever name Claude Code gave it, and it can
be replaced. If more than one session of that name is listed, send only to the
one with that session id.

```
lane <id>: PR #<n>, <result>
```

and end. Do not wait for an answer. If the lead wants more, it will continue
this conversation with new instructions; then put the pull request back to
draft (`gh pr ready <n> --undo`), do them, push, update the card, mark it ready
and message the lead again.

## Blocked before your first commit

If you need a decision before you have changed anything, there is no pull
request to carry a card. Run
`bash <plugin>/scripts/orch-lane.sh ask <id> "<one complete question: what, why, the options, your recommendation>"`,
at most 1,200 characters. It keeps the question on your task, where the lead
reads it, and prints the same lines as in Finish. Then, unless one is a
`relay:` line, send that lead one message as a wake-up,
`lane <id>: BLOCKED, no PR, see status`, and end.
The lead answers with new instructions.

## If you took over from a stopped session

Your kickoff says so. The work so far is in this worktree: read the ticket,
`git log`, `git status` and the pull request, then carry on. Do not start over.
