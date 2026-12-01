## Realistic findings

A finding ranked serious or catastrophic carries one of two things:

- a reproduction: a failing command, test or worked input that was actually
  run on the change; or
- a realistic trigger: who does what, in normal use of this product, to hit
  it.

A serious or catastrophic finding with neither is recorded `dropped`, with
the reason, and never causes a fix, a ticket or another round. An agent may
drop a serious finding on its own, and an unranked one as if it were serious,
except a security, privacy or data-integrity one, which needs the person; a
catastrophic one is dropped only when the person says so (`"person_approved": true`), asked in full: the
finding in plain words, why it has no reproduction or realistic trigger, what
stays blocked until they answer, and the recommendation (usually: drop it). It is not
downgraded to mild and fixed anyway. A guard against a hostile or unlikely
scenario the product does not face is not a finding; a forced failure or a
split-second race nobody meets in ordinary use is noted, not built. Raising a
rank does not make a finding realistic: "a user could in theory" is not a
trigger.

## The round bound

- Mild findings never start another review round. They are fixed without
  re-review, or recorded `ignored` with the reason (`orch-review.py record`
  accepts that for a mild finding without the person). A mild fix that would
  change behaviour is not made: record it `ignored`, naming the issue or plan
  task that carries it as new work.
- A re-review happens only for the fix to a serious or catastrophic finding,
  and it reviews only that fix.
- After two rounds that still fail on the same change, there is no third
  patch. The writer takes the approach from a named prior-art source (a
  library, standard or well-known project that already solves it), or the
  simplest alternative the reviewer named. If neither is possible, the
  coordinator reports the change as blocked: the finding, the two failed
  fixes, and what decision is needed. `orch-review.py` counts the rounds per
  branch and prints `round: N` at `run`, `wait` and `findings`, with this rule
  from round 3; it informs and never refuses (`run --new-change` restarts the
  count on a branch reused for different work).
