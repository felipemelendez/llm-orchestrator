#!/usr/bin/env bash
# Tests for scripts/hooks/guard-destructive-git.sh — blocks working-tree-
# destroying git (stash save, reset --hard, clean -f, checkout --, restore,
# branch -D, worktree remove --force) and allows the safe/read-only forms.
#
# Bash 3.2 compatible. Exits non-zero on any failure.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="${ROOT}/scripts/hooks/guard-destructive-git.sh"

if [[ -t 1 ]]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else GREEN=""; RED=""; DIM=""; RESET=""; fi
PASS=0; FAIL=0; FAILED=()
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS+1)); }
fail() { printf '  %s✗%s %s\n    %s\n' "$RED" "$RESET" "$1" "${2:-}"; FAIL=$((FAIL+1)); FAILED+=("$1"); }

[[ -f "$GUARD" ]] || { printf '%sFAIL%s — not found: %s\n' "$RED" "$RESET" "$GUARD"; exit 1; }

# Two real contexts: a MAIN checkout (.git is a directory) and one of OUR linked
# worktrees (.git is a file + an .orch-worktree marker). The guard keys its
# context-scoped relaxation on $PWD, so we run it FROM each directory.
TMP="$(mktemp -d)"; trap 'cd /; rm -rf "$TMP"' EXIT
MAINDIR="$TMP/main"; mkdir -p "$MAINDIR"
( cd "$MAINDIR" && git init -q && git config user.email t@t.t && git config user.name t \
    && echo s > s.txt && git add s.txt && git commit -qm s \
    && git worktree add -q "$TMP/wt" -b wtb >/dev/null 2>&1 && touch "$TMP/wt/.orch-worktree" )
WT="$TMP/wt"

# rc of the guard for a command string, run from the MAIN checkout (RELAX off).
# The payload is built with a real JSON encoder: hand-interpolating a command
# that contains quotes produced INVALID JSON, which the guard correctly treats
# as undecodable and falls back to a raw scan — so quote-related cases were
# testing the fallback, not the rule. Written to a file rather than piped, so
# `pipefail` cannot turn a hook's early exit (SIGPIPE on the writer) into a
# fake non-zero result.
_PAYLOAD="$(mktemp)"
trap 'rm -f "$_PAYLOAD"' EXIT
_mkpayload() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -c "
import json, sys
print(json.dumps({'tool_name':'Bash','tool_input':{'command':sys.argv[1]}}))" "$1" > "$_PAYLOAD"
  else
    printf '{"tool_input":{"command":"%s"}}' "$1" > "$_PAYLOAD"
  fi
}
rc_for()    { _mkpayload "$1"; ( cd "$MAINDIR" && bash "$GUARD" < "$_PAYLOAD" ) >/dev/null 2>&1; echo $?; }
# ...and run from inside one of our marked worktrees (RELAX eligible).
rc_for_wt() { _mkpayload "$1"; ( cd "$WT" && bash "$GUARD" < "$_PAYLOAD" ) >/dev/null 2>&1; echo $?; }

blocks()    { local cmd="$1"; [[ "$(rc_for "$cmd")" == "2" ]] && ok "BLOCK: $cmd" || fail "BLOCK: $cmd" "expected exit 2"; }
allows()    { local cmd="$1"; [[ "$(rc_for "$cmd")" == "0" ]] && ok "ALLOW: $cmd" || fail "ALLOW: $cmd" "expected exit 0"; }
blocks_wt() { local cmd="$1"; [[ "$(rc_for_wt "$cmd")" == "2" ]] && ok "WT-BLOCK: $cmd" || fail "WT-BLOCK: $cmd" "expected exit 2"; }
allows_wt() { local cmd="$1"; [[ "$(rc_for_wt "$cmd")" == "0" ]] && ok "WT-ALLOW: $cmd" || fail "WT-ALLOW: $cmd" "expected exit 0"; }

# --- Fallback parity: cross the two axes the suite never crossed --------------
# Every check above picks ONE layer (which path decides) and ONE spelling, and
# the suite historically never combined "a spelling only the classifier
# understands" with "a command shape that knocks the classifier off its
# confident path". That blind spot was shared with the code: `git reset --h`
# blocked, `nice git reset --h` ran. These helpers force the bail: a launcher
# word (`nice` is in the INTERP set) and a trailing `$?` each make the
# confident pass exit 3, so the verdict must come from the paranoid re-parse.
blocks_fallback() {
  local cmd="$1"
  [[ "$(rc_for "nice ${cmd}")" == "2" ]] && ok "FB-launcher BLOCK: $cmd" \
    || fail "FB-launcher BLOCK: nice $cmd" "expected exit 2"
  [[ "$(rc_for "${cmd} && echo \$?")" == "2" ]] && ok "FB-dollar BLOCK: $cmd" \
    || fail "FB-dollar BLOCK: $cmd && echo \$?" "expected exit 2"
}
allows_fallback() {
  local cmd="$1"
  [[ "$(rc_for "nice ${cmd}")" == "0" ]] && ok "FB-launcher ALLOW: $cmd" \
    || fail "FB-launcher ALLOW: nice $cmd" "expected exit 0"
  [[ "$(rc_for "${cmd} && echo \$?")" == "0" ]] && ok "FB-dollar ALLOW: $cmd" \
    || fail "FB-dollar ALLOW: $cmd && echo \$?" "expected exit 0"
}

printf '%s== blocks working-tree-destroying git ==%s\n' "$DIM" "$RESET"
blocks "git stash"
blocks "git stash push -m wip"
blocks "git stash push --include-untracked -m x"
blocks "git stash -u"
blocks "git stash save wip"
blocks "git stash drop"
blocks "git stash clear"
blocks "git stash pop"
blocks "git stash apply stash@{0}"
blocks "git stash branch feat"
blocks "git reset --hard"
blocks "git reset --hard HEAD"
blocks "echo done && git reset --hard"
blocks "git clean -fd"
blocks "git clean -f"
blocks "git clean -fdx"
blocks "git checkout -- src/file.ts"
blocks "git checkout ."
blocks "git restore src/file.ts"
blocks "git restore --worktree src/file.ts"
blocks "git branch -D feat/x"
blocks "git worktree remove --force .worktrees/x"
blocks "git stash && bash tests/smoke.sh && git stash pop"

printf '\n%s== blocks branch-switch (overwrites the working tree) ==%s\n' "$DIM" "$RESET"
blocks "git checkout main"
blocks "git checkout feat/other"
blocks "git checkout HEAD~1"
blocks "git switch main"
blocks "git switch -"

printf '\n%s== blocks global-option bypasses (git -C / --git-dir) ==%s\n' "$DIM" "$RESET"
blocks "git -C /repo stash"
blocks "git -C /repo reset --hard"
blocks "git -C /repo clean -fd"
blocks "git -C /repo checkout main"
blocks "git -c core.pager=cat reset --hard"
blocks "git --git-dir=/repo/.git reset --hard"
blocks "git -C /repo -c x=y reset --hard"

printf '\n%s== blocks newly-covered destructive forms ==%s\n' "$DIM" "$RESET"
blocks "git reset --keep HEAD~1"
blocks "git reset --merge HEAD"
blocks "git rm -f src/file.ts"
blocks "git rm -rf src/"
blocks "git restore -W --staged src/file.ts"
blocks "git restore -W src/file.ts"
blocks "rm -rf .git"
blocks "rm -rf .worktrees/feat-x"
blocks "rm -fr .git/"

printf '\n%s== spellings git accepts that a regex guard missed ==%s\n' "$DIM" "$RESET"
# Every case here was measured ALLOWED by the spelling-matching guard, and
# every one was measured to really run against git 2.54. Three mechanisms:
# long-option abbreviation (git takes any unambiguous prefix), VALUELESS global
# options (the old absorber stripped only the five value-taking ones), and a
# line continuation (the newline rewrite tracked quotes but not a backslash).
blocks "git reset --h HEAD~1"
blocks "git reset --ha HEAD~1"
blocks "git reset --har HEAD~1"
blocks "git reset --k HEAD~1"
blocks "git reset --mer HEAD~1"
blocks "git clean --for -d"
blocks "git clean --forc"
blocks "git restore --workt src/file.ts"
blocks "git worktree remove --fo .worktrees/x"
blocks "git branch --delete --forc feat/x"
blocks "git --no-pager checkout -f main"
blocks "git -P checkout -f main"
blocks "git --no-pager switch main"
blocks "git --no-pager stash"
blocks "git --paginate reset --hard"
blocks "git --no-optional-locks checkout main"
blocks "$(printf 'git reset \\\n--hard HEAD~1')"
blocks "$(printf 'git \\\n--no-pager \\\ncheckout -f main')"

printf '\n%s== FALLBACK PARITY: the same spellings must block off the confident path ==%s\n' "$DIM" "$RESET"
# Measured before the paranoid re-parse existed: every command below was
# ALLOWED with a `nice ` prefix or a trailing `&& echo $?` while the bare form
# blocked — the classifier bailed (exit 3) and the spelling regexes only knew
# canonical spellings. rc=0 was reproduced for `nice git reset --h HEAD~1` and
# `git reset --h HEAD~1 && echo $HOME` against real git; both really reset.
blocks_fallback "git reset --hard"
blocks_fallback "git reset --h HEAD~1"
blocks_fallback "git reset --ha HEAD~1"
blocks_fallback "git reset --k HEAD~1"
blocks_fallback "git reset --mer HEAD~1"
blocks_fallback "git clean -fd"
blocks_fallback "git clean --for -d"
blocks_fallback "git clean -x -f"
blocks_fallback "git stash"
blocks_fallback "git checkout main"
blocks_fallback "git checkout -- src/file.ts"
blocks_fallback "git restore --workt src/file.ts"
blocks_fallback "git worktree remove --fo .worktrees/x"
blocks_fallback "git branch -D feat/x"
blocks_fallback "git branch -df feat"
blocks_fallback "git branch --delete --forc feat/x"
blocks_fallback "git branch -M main other"
blocks_fallback "git --no-pager checkout -f main"
blocks_fallback "git --no-pager switch main"
blocks_fallback "git --paginate reset --hard"
blocks_fallback "rm -rf .git"
blocks_fallback "rm -R .git"
blocks_fallback "rm -rf .git*"
blocks_fallback "rm --recursive --force .git"
blocks_fallback "rm -rf .worktrees/feat-x"
# ...and the benign forms must stay benign on the SAME forced path, or the
# fix for the fail-open is just a new false-positive machine.
allows_fallback "git status --short"
allows_fallback "git log --oneline"
allows_fallback "git commit -m message"
allows_fallback "git add -A"
allows_fallback "git checkout -b feat/x"
allows_fallback "git switch -c feat/y"
allows_fallback "git stash list"
allows_fallback "git push origin main"

printf '\n%s== remote destruction: push is the least recoverable class ==%s\n' "$DIM" "$RESET"
# Measured against a local bare remote: `git push --force` rewrote main from
# 3 commits to 1. Blocking the recoverable local `branch -D` while allowing
# the unrecoverable remote equivalent was the defect class exactly.
# --force-with-lease is blocked BY DECISION: the lease only protects against
# refs moved since the local remote-tracking state was fetched — precisely the
# state a shared checkout with parallel agents cannot trust — and it is still
# remote history rewriting, so it takes the same explicit human opt-in.
blocks "git push --force"
blocks "git push -f"
blocks "git push origin --delete feat"
blocks "git push origin :feat"
blocks "git push origin +main"
blocks "git push --force-with-lease"
blocks "git push --force-with-lease=main origin main"
blocks "git push --force-if-includes --force-with-lease"
blocks "git push --mirror backup"
blocks "git push --prune origin"
blocks "git push --delete origin feat"
blocks "git push -d origin feat"
blocks_fallback "git push --force"
blocks_fallback "git push origin :feat"
allows "git push"
allows "git push origin main"
allows "git push -u origin feat/x"
allows "git push --tags"
allows "git push --dry-run origin main"
allows "git push origin HEAD:refs/heads/feat"
allows "git push git@example.com:org/repo.git main"

printf '\n%s== plumbing ref deletion: update-ref ==%s\n' "$DIM" "$RESET"
# Measured: `git update-ref -d refs/heads/X` deleted the branch with none of
# porcelain's protections. --stdin batches the same operations invisibly.
blocks "git update-ref -d refs/heads/feat"
blocks "git update-ref --stdin"
blocks_fallback "git update-ref -d refs/heads/feat"
allows "git update-ref refs/heads/feat abc1234"

printf '\n%s== the --abort family runs an internal hard reset ==%s\n' "$DIM" "$RESET"
# Measured: conflict-resolution work in the tree was gone after `merge
# --abort`. Worktree-local harm, so relax-scoped like reset --hard; --quit
# and --continue leave the tree alone and stay allowed.
blocks "git merge --abort"
blocks "git rebase --abort"
blocks "git am --abort"
blocks "git cherry-pick --abort"
blocks_fallback "git merge --abort"
allows "git rebase --continue"
allows "git merge --quit"
allows "git cherry-pick --continue"
allows_wt "git merge --abort"
allows_wt "git rebase --abort"

printf '\n%s== checkout -B / switch -C reset an existing branch ==%s\n' "$DIM" "$RESET"
# Measured: `git checkout -B main HEAD~2` rode the branch-CREATION exemption
# and dropped commits (c3 c2 c1 -> c1) — the same harm `git branch -M` is
# blocked for. Branch refs are repo-global, so this blocks even in a worktree.
blocks "git checkout -B main HEAD~2"
blocks "git switch -C main HEAD~2"
blocks "git switch --force-create main HEAD~2"
blocks_fallback "git checkout -B main HEAD~2"
blocks_wt "git checkout -B main HEAD~2"
allows "git checkout -b feat/new"
allows "git switch -c feat/new"

printf '\n%s== git rm --cached is index-only and must not block ==%s\n' "$DIM" "$RESET"
# --cached never touches the working tree — it is the remedy git itself
# prints for an accidentally-added embedded repo, and this guard was blocking
# the fix git recommends. -n/--dry-run touch nothing at all.
allows "git rm -r --cached .claude/worktrees"
allows "git rm --cached notes.txt"
allows "git rm -rf --cached vendor/"
allows "git rm -n -r src/"
allows "git rm --dry-run -r src/"
allows_fallback "git rm -r --cached .claude/worktrees"
blocks "git rm -rf vendor/"

printf '\n%s== variables and quoted mentions: block the flag, never the mention ==%s\n' "$DIM" "$RESET"
# A token that is NOTHING BUT a variable reference, in argument position, is
# data. Bailing on every `$` made the guard a raw-payload scanner: a read-only
# search carrying "$DIR" was hard-blocked (measured rc=2 pre-fix).
allows 'grep -rn "git reset --hard" "$DIR"'
allows 'git log --grep="git clean -fd" -- "$FILE"'
allows 'git commit -m "reset the counter" -m "$BODY"'
blocks 'git reset --h HEAD~1 && echo $HOME'
blocks 'git checkout $BRANCH'
blocks 'bash -c "git reset --hard $BRANCH"'
# A fused token can EXPAND into the flag; stripping the reference must expose it.
blocks 'git reset --hard$X'
# A heredoc that merely QUOTES a destructive form is a mention, not an
# invocation — but a shell heredoc that IS the invocation still blocks.
allows "$(printf 'python3 - <<PY\ntext = "the --hard flag discards work"\nprint(text)\nPY')"
blocks "$(printf 'bash - <<SH\ngit reset --hard\nSH')"

printf '\n%s== found by adversarial review of the classifier itself ==%s\n' "$DIM" "$RESET"
# Brace expansion must keep the PREFIX. Blanking the punctuation turned
# `--{hard,hard}` into ['--','hard','hard'], and a bare `--` is the pathspec
# separator — so a reset bash runs as `git reset --hard --hard` parsed as a
# reset with NO flags. Verified: `set -- --{hard,hard}` -> `--hard --hard`.
blocks 'git reset --{hard,hard}'
blocks 'git clean --{force,force}'
blocks 'rm -rf .{git,foo}'
# An env-assignment word does not consume the command position, so the
# interpreter behind it must still be seen (classifier -> 3, guard -> raw scan).
blocks 'FOO=1 bash -c "git reset --hard"'
blocks 'X=1 sh -c "git clean -fdx"'
# --force removes git's unmerged-branch protection whatever the verb spelling.
# Measured on git 2.54: `git branch -d feat` rc=1 (kept); `-d -f` and `-df`
# rc=0, branch DESTROYED. Requiring exactly -D or --delete+--force missed both.
blocks 'git branch -d -f feat'
blocks 'git branch -df feat'
blocks 'git branch --delete --force feat'
# Bare repositories are named `<name>.git`. Matching only whole path
# COMPONENTS fixed a `.github/` false positive and silently stopped covering
# the bare-repo case, which is the harm the rule names.
blocks 'rm -rf myrepo.git'
blocks 'rm -rf /srv/repos/project.git'

printf '\n%s== second-pass review: the classifier is the ONLY line of defence ==%s\n' "$DIM" "$RESET"
# The hook exits 0 immediately on a confident classifier verdict, so a
# classifier gap is a FULL allow, not a fall-back to the spelling rules. Each
# case below was measured allowed end-to-end through the real hook.
#
# An env-assignment prefix: the rm rule was the file's only POSITIONAL rule,
# so `FOO=1 rm -rf .git` had `FOO=1` as its command word. (`env rm -rf .git`
# was already caught — env is an interpreter — so the bare prefix was the hole.)
blocks 'FOO=1 rm -rf .git'
blocks 'A=1 B=2 rm -rf .git'
blocks 'FOO=1 rm -rf .worktrees/feat-x'
# `-R` is a documented recursive flag on GNU and BSD rm alike.
blocks 'rm -R .git'
blocks 'rm -Rf .worktrees/x'
# shlex hands over the LITERAL token; bash expands the glob at execution.
blocks 'rm -rf .git*'
blocks 'rm -rf .worktrees*'
# A `}` before `{` made expand_braces raise, which main() caught as exit 3 —
# so ONE poisoned token disarmed the semantic layer for the whole line.
blocks "$(printf "echo '}{a,b' ; git reset --h")"
blocks "$(printf "echo 'x}y{a,b' ; git clean -f")"
# A force RENAME drops the destination branch exactly as -D would.
blocks 'git branch -M main other'
blocks 'git branch --move --force main other'

printf '\n%s== a padded command cannot stall the guard into a fail-open ==%s\n' "$DIM" "$RESET"
# Brace expansion is multiplicative. Unbounded, `{a,b}` x26 produced
# 67,108,864 words in 26 seconds — and Claude Code treats a hook that times
# out or errors as a FAILURE, which lets the command run. So padding a
# destructive command with brace groups was a denial-of-guard. The expansion
# is now capped; assert both that the verdict is still BLOCK and that it
# arrives quickly.
PAD=""
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26; do PAD="${PAD}{a,b}"; done
_t0=$(date +%s)
RC=$(rc_for "git reset --hard ${PAD}")
_elapsed=$(( $(date +%s) - _t0 ))
[[ "$RC" == "2" ]] && ok "brace-padded destructive command still blocks" \
  || fail "brace-padded command" "expected 2, got $RC"
[[ ${_elapsed} -lt 10 ]] && ok "verdict returned in ${_elapsed}s (was 26s+ unbounded)" \
  || fail "guard stalled" "took ${_elapsed}s — a slow hook reads as a fail-open"

printf '\n%s== false positives: a guard that blocks these gets switched off ==%s\n' "$DIM" "$RESET"
# Neither touches the working tree or the stash ref.
allows "git stash create"
allows "git stash store abc1234"
allows "rm -rf .github"
allows "rm -rf src/github-client"
# `--help` touches nothing, and branch CREATION is the documented exception —
# blocking them while allowing `--h` on a destructive reset is the profile of a
# guard users disable. Note git resolves `--h` to `--hard`, NOT `--help`
# (verified: it printed "HEAD is now at" and moved the tree), so the help
# exemption must not cover a prefix that could name a destructive option.
allows "git checkout --help"
allows "git switch --help"
allows "git reset --help"
allows "git clean --help"
allows "git checkout -q -b newbranch"
allows "git switch --create newbranch"
# ...but --force revokes the creation exemption. Measured against git 2.54:
# `git checkout -b safe` carried an uncommitted edit over intact, while
# `git checkout -f -b forced` silently discarded it. Plain creation is safe
# only because git refuses to clobber; -f removes exactly that protection, so
# it must not ride along inside the exemption.
blocks "git checkout -f -b newbranch main"
blocks "git checkout --force -b newbranch"
blocks "git switch -f -c newbranch"
blocks "git switch --force --create newbranch"
blocks "git switch --discard-changes main"
allows "git checkout -b feat/x main"
allows "git branch -d merged-topic"
allows "git branch --list"
allows "git branch --format=%(refname)"

printf '\n%s== allows safe / read-only git ==%s\n' "$DIM" "$RESET"
allows "git stash list"
allows "git stash show"
allows "git restore --staged src/file.ts"
allows "git restore --staged ."
allows "git reset --soft HEAD~1"
allows "git reset HEAD~1"
allows "git status --short"
allows "git diff --stat"
allows "git add -A"
allows "git commit -m message"
allows "git checkout -b feat/x"
allows "git switch -c feat/x"
allows "git -C /repo status"
allows "git -C /repo log --oneline"
allows "git log --oneline"
allows "git commit-graph write"

printf '\n%s== context-scope: worktree-LOCAL destructive git allowed inside our worktree ==%s\n' "$DIM" "$RESET"
allows_wt "git stash"
allows_wt "git stash pop"
allows_wt "git stash apply"
allows_wt "git reset --hard"
allows_wt "git reset --hard HEAD"
allows_wt "git clean -fd"
allows_wt "git checkout main"
allows_wt "git switch other"
allows_wt "git restore src/file.ts"
allows_wt "git rm -f src/file.ts"
allows_wt "git stash && npm test && git stash pop"
allows_wt "git stash && pytest -q && git stash pop"

printf '\n%s== context-scope: reach-beyond / shared-state still blocked in a worktree ==%s\n' "$DIM" "$RESET"
blocks_wt "git branch -D feat/x"
blocks_wt "git worktree remove --force ."
blocks_wt "rm -rf .git"
blocks_wt "rm -rf .worktrees/x"
blocks_wt "git stash drop"
blocks_wt "git stash clear"
blocks_wt "git stash branch feat"
blocks_wt "git stash pop stash@{1}"
blocks_wt "git stash apply stash@{0}"

printf '\n%s== context-scope: directory-retarget refused even inside a worktree ==%s\n' "$DIM" "$RESET"
blocks_wt "git -C /main stash"
blocks_wt "git -C /main reset --hard"
blocks_wt "cd /main && git reset --hard"
blocks_wt "env -C /main git reset --hard"
blocks_wt "env --chdir=/main git reset --hard"
blocks_wt "GIT_DIR=/main/.git git stash"
# word-boundary: a command merely containing 'env' (printenv) still relaxes
allows_wt "printenv PATH && git stash"
blocks_wt "git --git-dir=/main/.git reset --hard"
blocks_wt "bash -c 'cd /main && git reset --hard'"
blocks_wt "python3 -c 'import os;os.chdir(\"/m\");os.system(\"git reset --hard\")'"
# an interpreter anywhere in the chain refuses relaxation (can't prove it won't chdir) — safe over-block
blocks_wt "git stash && bash tests/run.sh && git stash pop"

printf '\n%s== context-scope: precedence + unmarked worktree ==%s\n' "$DIM" "$RESET"
blocks_wt "git stash pop && git branch -D feat"
# strip the marker → no longer one of ours → relaxation must NOT apply
rm -f "$WT/.orch-worktree"
[[ "$(rc_for_wt 'git stash')" == "2" ]] && ok "unmarked linked worktree → git stash BLOCKED" || fail "unmarked worktree should block"
touch "$WT/.orch-worktree"
# the main checkout still blocks the same worktree-local commands
blocks "git stash"
blocks "git reset --hard"

printf '\n%s== REGRESSION: the creation exception is per-segment, not per-payload ==%s\n' "$DIM" "$RESET"
# The `checkout -b` / `switch -c` exception describes ONE invocation. Tested
# against the whole compound command, any co-occurring `-b` disarmed the rule
# and a real branch switch — which overwrites every differing tracked file —
# was allowed through.
blocks 'git checkout -b tmp && git checkout main'
blocks 'git switch -c tmp; git switch main'
blocks "echo 'git checkout -b x' ; git checkout main"
allows 'git checkout -b feature/x'
allows 'git switch -c feature/y'

printf '\n%s== REGRESSION: quoted patterns are arguments, not invocations ==%s\n' "$DIM" "$RESET"
# Scanning the raw payload blocked read-only searches for the guard's own
# patterns — the most likely benign hit there is. A shell re-entry point
# (bash -c, $(), backticks) turns quoted text back into code, so those still block.
allows 'grep -rn "git reset --hard" scripts/'
allows "git log --grep='git reset --hard'"
allows 'rg "git clean -fd" docs/'
blocks 'bash -c "git reset --hard"'
blocks 'sh -c "git clean -fd"'
blocks 'eval "git reset --hard"'

printf '\n%s== REGRESSION: a model-written description never blocks a clean command ==%s\n' "$DIM" "$RESET"
DESC_RC=$(python3 -c "
import json
print(json.dumps({'tool_name':'Bash','tool_input':{
  'command':'git commit -m fix',
  'description':'commit the fix without git reset --hard'}}))" \
  | bash "$GUARD" >/dev/null 2>&1; echo $?)
[[ "$DESC_RC" == "0" ]] && ok "pattern only in the description → allowed" || fail "description-only block" "expected 0, got $DESC_RC"

printf '\n%s== REGRESSION: git re-entering itself ==%s\n' "$DIM" "$RESET"
# `git -c alias.X=<body> X` defines an alias inline and runs it; a body starting
# with `!` is arbitrary shell. Measured: one such command destroyed a repository
# while scanning as `git -c __ORCH_ARG__ pwn` — the guard's own -c stripper
# deleted the payload before any rule saw it. These rules read the RAW command,
# because a rule about text that quoting hides has to read the text.
blocks "git -c alias.zz=reset zz --hard"
blocks "git -c alias.zz='reset --hard' zz"
blocks "git -c alias.pwn='!rm -rf .git' pwn"
blocks "git -c alias.bd='branch -D' bd other"
blocks "git submodule foreach 'touch /tmp/x'"
blocks "git bisect run ./script.sh"
blocks "git rebase --exec 'touch /tmp/x' main"
blocks "git difftool -y --extcmd='touch /tmp/x' HEAD -- f"
blocks "git filter-branch --tree-filter 'touch /tmp/x' HEAD"
# Plumbing equivalents of a hard reset, previously covered by no rule at all.
blocks "git read-tree --reset -u HEAD"
blocks "git checkout-index -f -a"

printf '\n%s== REGRESSION: brace expansion is real word-splitting ==%s\n' "$DIM" "$RESET"
# `{a,b}` is one opaque token to shlex and two words to bash.
blocks "git {reset,--hard}"
blocks "git {clean,-fdx}"
blocks "git {checkout,-f,other}"
blocks "git {branch,-D,other}"
blocks "git {restore,.}"
blocks "rm {-rf,.git}"

printf '\n%s== REGRESSION: a newline separates commands ==%s\n' "$DIM" "$RESET"
# shlex treats a newline as ordinary whitespace, so two commands collapsed into
# one segment and the `checkout -b` creation exemption from the first covered
# the real branch switch in the second — the hole the per-segment fix closed for
# `&&` and `;`, reopened for the way a model most naturally writes two commands.
blocks "$(printf 'git checkout -b tmp\ngit checkout main')"
blocks "$(printf 'git switch -c tmp\ngit switch main')"
blocks "$(printf 'git checkout -b a\ngit checkout -b b\ngit checkout main')"
allows "$(printf 'cd sub\nnpm test')"

printf '\n%s== malformed payloads must never fail OPEN ==%s\n' "$DIM" "$RESET"
# Mutation-found gap: adding a JSON-parse fail-open to this guard left all 130
# checks green — there was no malformed-payload case at all. A guard that can
# be argued out of firing by a broken event is not a guard. Each payload below
# is undecodable in a different way and must still reach the block decision by
# falling back to a raw scan.
raw_rc() { printf '%s' "$1" > "$_PAYLOAD"; ( cd "$MAINDIR" && bash "$GUARD" < "$_PAYLOAD" ) >/dev/null 2>&1; echo $?; }
# Undecodable AND carrying destructive text → must still block via the raw scan.
for _bad in \
  'not json at all git reset --hard' \
  '{"tool_input":{"command":"git reset --hard"' \
  '{"tool_input":{"command":"git clean -fd"' \
  '{"tool_input":{"command":"git reset --hard"},,,}' \
  '{"tool_input" "command" "git stash"}' ; do
  RC=$(raw_rc "$_bad")
  if [[ "$RC" == "2" ]]; then ok "undecodable + destructive still blocks: ${_bad:0:34}"
  else fail "undecodable + destructive blocks: ${_bad:0:34}" "expected 2, got $RC — FAIL-OPEN"; fi
done
# Malformed but carrying NO destructive text: there is nothing to block, so
# allowing is correct — but the guard must exit cleanly rather than crash.
# (A non-0/non-2 exit is a hook ERROR, which Claude Code treats as allow, so a
# crash on a weird payload is itself a fail-open.)
for _empty in '{"tool_input":' '{}' '{"tool_input":{"command":' '' 'null'; do
  RC=$(raw_rc "$_empty")
  if [[ "$RC" == "0" || "$RC" == "2" ]]; then ok "malformed-but-harmless payload exits cleanly (rc=$RC): ${_empty:0:24}"
  else fail "malformed payload crashed: ${_empty:0:24}" "got $RC — a crash code reads as ALLOW"; fi
done

printf '\n%s== forged worktree markers must not unlock the relaxation ==%s\n' "$DIM" "$RESET"
# Mutation-found gap: dropping the `gitdir:` CONTENT check left every check
# green. Both file tests alone are forgeable — mkdir a dir, write a .git FILE
# pointing anywhere, touch .orch-worktree — and `git reset --hard HEAD~2` then
# ran against the SHARED checkout with no cd and no -C for the retarget grep
# to catch. A real linked worktree's .git resolves into .git/worktrees/<name>.
FORGE="$TMP/forged"; mkdir -p "$FORGE"
printf 'gitdir: %s/.git\n' "$MAINDIR" > "$FORGE/.git"
touch "$FORGE/.orch-worktree"
forged_rc() { _mkpayload "$1"; ( cd "$FORGE" && bash "$GUARD" < "$_PAYLOAD" ) >/dev/null 2>&1; echo $?; }
for _cmd in "git reset --hard HEAD~2" "git clean -fd" "git stash" "git checkout main"; do
  RC=$(forged_rc "$_cmd")
  if [[ "$RC" == "2" ]]; then ok "forged .git marker does NOT relax: $_cmd"
  else fail "forged marker relaxed: $_cmd" "expected 2, got $RC — a spoofed worktree got worktree privileges"; fi
done
# A .git file pointing at a plausible-looking but non-worktrees path is also a forgery.
printf 'gitdir: %s/.git/modules/x\n' "$MAINDIR" > "$FORGE/.git"
RC=$(forged_rc "git reset --hard HEAD~2")
[[ "$RC" == "2" ]] && ok "gitdir pointing outside .git/worktrees/ does not relax" \
  || fail "non-worktrees gitdir relaxed" "expected 2, got $RC"

printf '\n%s== branch -D: a merged branch may go, unmerged work may not ==%s\n' "$DIM" "$RESET"
# Landing a pull request ended with a `git branch -D` only the owner could run:
# after a squash merge plain `-d` refuses, and the guard refused `-D` whatever
# the branch held. A branch with nothing unmerged has nothing to drop. `gh` is
# a stub here, so no check reaches the network; it leaves a marker when asked.
MR="$TMP/merged"; mkdir -p "$MR" "$TMP/bin"
( cd "$MR" && { git init -q -b main 2>/dev/null || { git init -q && git checkout -q -b main; }; } \
    && git config user.email t@t.t && git config user.name t \
    && echo s > s.txt && git add s.txt && git commit -qm s \
    && git branch done-topic && git branch other-done && git branch master \
    && git update-ref refs/remotes/origin/main HEAD \
    && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main \
    && git checkout -q -b open-topic && echo w > w.txt && git add w.txt && git commit -qm w \
    && git branch squashed \
    && git checkout -q -b squashed-then-more && echo m > m.txt && git add m.txt && git commit -qm m \
    && git checkout -q main && echo l > l.txt && git add l.txt && git commit -qm local-only \
    && git branch on-local-main ) >/dev/null 2>&1
SQ_TIP=$(git -C "$MR" rev-parse squashed)
# Stands in for: gh pr view <branch> --json state,headRefOid
cat > "$TMP/bin/gh" <<GH
#!/usr/bin/env bash
: > "$TMP/gh-asked"
case "\$3" in
  squashed|squashed-then-more) printf '{"state":"MERGED","headRefOid":"%s"}\n' "$SQ_TIP" ;;
  open-topic) printf '{"state":"OPEN","headRefOid":"%s"}\n' "$SQ_TIP" ;;
  *) exit 1 ;;
esac
GH
chmod +x "$TMP/bin/gh"
rc_for_mr() { _mkpayload "$1"; ( cd "$MR" && PATH="$TMP/bin:$PATH" bash "$GUARD" < "$_PAYLOAD" ) >/dev/null 2>&1; echo $?; }
allows_mr() { [[ "$(rc_for_mr "$1")" == "0" ]] && ok "MERGED-ALLOW: $1" || fail "MERGED-ALLOW: $1" "expected exit 0"; }
blocks_mr() { [[ "$(rc_for_mr "$1")" == "2" ]] && ok "UNMERGED-BLOCK: $1" || fail "UNMERGED-BLOCK: $1" "expected exit 2"; }
if command -v python3 >/dev/null 2>&1; then
# An ancestor of the origin default branch: nothing to lose, and gh is not asked.
allows_mr "git branch -D done-topic"
allows_mr "git branch -d -f done-topic"
allows_mr "git branch --delete --force done-topic other-done"
# The redirects agents habitually add are still "on its own"; nothing else is.
allows_mr "git branch -D done-topic 2>&1"
allows_mr "git branch -D done-topic >/dev/null 2>&1"
allows_mr "git branch -D done-topic 2>/dev/null"
# With no remote gh is never asked, so its MERGED answer unlocks nothing.
blocks_mr "git branch -D squashed"
[[ ! -e "$TMP/gh-asked" ]] && ok "no remote: gh is not asked" || fail "no remote: gh is not asked" "the stub ran"
# With a remote, a squash-merged pull request counts, but only at the same tip:
# a commit made after the merge is unmerged work.
git -C "$MR" remote add origin https://example.invalid/x.git
# Plain -d was always allowed and git itself protects it: no merge proof, no gh wait.
allows_mr "git branch -d squashed"
allows_mr "git branch -d open-topic"
[[ ! -e "$TMP/gh-asked" ]] && ok "plain -d never asks gh" || fail "plain -d never asks gh" "the stub ran"
allows_mr "git branch -D squashed"
[[ -e "$TMP/gh-asked" ]] && ok "a forced delete of a non-ancestor asks gh" || fail "a forced delete of a non-ancestor asks gh" "the stub did not run"
blocks_mr "git branch -D squashed-then-more"
fi
# Unmerged work stays refused, alone or beside a merged branch.
blocks_mr "git branch -D open-topic"
blocks_mr "git branch -D done-topic open-topic"
blocks_mr "git branch -D no-such-branch"
# Merged means on the ORIGIN default branch: a commit that is only on the local
# main was never pushed, and a local main or master proves nothing.
blocks_mr "git branch -D on-local-main"
# A base branch is never exempt, alone or vouching for another (measured: with
# main and master at one unpushed commit, `-D main master` deleted both).
blocks_mr "git branch -D main"
blocks_mr "git branch -D master"
blocks_mr "git branch -D main master"
blocks_mr "git branch -D done-topic master"
# The exemption is one whole command: nothing may move the branch, or the
# directory, between the check and the deletion.
blocks_mr "git commit -qm x && git branch -D done-topic"
blocks_mr "git branch -D done-topic; git branch -D open-topic"
blocks_mr "git branch -D done-topic;"
blocks_mr "git branch -D done-topic > out.txt"
blocks_mr "git branch -D done-topic | cat"
blocks_mr "cd /elsewhere && git branch -D done-topic"
blocks_mr "git -C /elsewhere branch -D done-topic"
blocks_mr "nice git branch -D done-topic"
blocks_mr "git branch -D -r origin/done-topic"
blocks_mr "git branch -M done-topic open-topic"
blocks_mr 'git branch -D $B'
# Anything the tokenizer could read differently from bash is not exempted:
# shlex drops `#...` as a comment, bash keeps `open#x` as one word.
blocks_mr "git branch -D done-topic open-topic#x"
blocks_mr "git branch -D done-topic #open-topic"
blocks_mr "git branch -D 'done-topic'"
blocks_mr "git branch -D done-topic@{1}"
# A gh that fails never unlocks the deletion.
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin/gh"
blocks_mr "git branch -D squashed"
if command -v python3 >/dev/null 2>&1; then
# The origin default branch is the base whatever it is called, and is itself
# never deleted; a leftover origin/main is no longer a base.
git -C "$MR" branch trunk open-topic
git -C "$MR" update-ref refs/remotes/origin/trunk "$(git -C "$MR" rev-parse open-topic)"
git -C "$MR" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
allows_mr "git branch -D open-topic"
blocks_mr "git branch -D trunk"
blocks_mr "git branch -D squashed-then-more"
# No origin default branch recorded: no ancestry proof at all.
git -C "$MR" symbolic-ref -d refs/remotes/origin/HEAD
blocks_mr "git branch -D done-topic"
fi
# Without the classifier every force-delete is refused, and the message must
# not promise an exemption this path never grants.
FB_MSG=$(grep -A2 '^# --- git branch -D / --delete --force' "$GUARD"; grep 'reason="git branch -D' "$GUARD")
case "$FB_MSG" in *"every force-delete is refused"*) ok "the regex fallback's message promises no exemption" ;;
  *) fail "the regex fallback's message promises no exemption" "wording changed" ;; esac
case "$(grep 'reason="git branch -D' "$GUARD")" in *"allowed only"*) fail "the regex fallback's message promises no exemption (no 'allowed only')" "it does" ;;
  *) ok "the regex fallback's message says nothing is allowed there" ;; esac

printf '\n%s== ORCH_ALLOW_DESTRUCTIVE_GIT=1 overrides (lets it through) ==%s\n' "$DIM" "$RESET"
OVR=$(printf '{"tool_input":{"command":"git reset --hard"}}' | ORCH_ALLOW_DESTRUCTIVE_GIT=1 bash "$GUARD" >/dev/null 2>&1; echo $?)
[[ "$OVR" == "0" ]] && ok "ORCH_ALLOW_DESTRUCTIVE_GIT=1 → git reset --hard allowed" || fail "override" "expected exit 0, got $OVR"

# Moved here from the removed telemetry suite: dry-run must never disarm the guard.
# rc_for runs the guard inside the MAINDIR fixture, so the result does not
# depend on the folder the suite was started from.
rc=$(ORCH_HOOK_DRY_RUN=1 rc_for "git reset --hard HEAD~3")
if [[ "$rc" == "2" ]]; then ok "guard still blocks under ORCH_HOOK_DRY_RUN (exit 2)"
else fail "guard not bypassable by dry-run" "expected exit 2, got $rc"; fi

printf '\n'
if (( FAIL == 0 )); then
  printf '%sPASS: test-destructive-git-guard%s (%d checks)\n' "$GREEN" "$RESET" "$PASS"
  exit 0
else
  printf '%sFAIL: test-destructive-git-guard — %d passed, %d failed.%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
  for c in "${FAILED[@]}"; do printf '  - %s\n' "$c"; done
  exit 1
fi
