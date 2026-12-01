#!/usr/bin/env python3
"""Run one Standard or Full review of the current change and decide its verdict.

`run` starts the built-in reviewers (Claude Code's `/code-review` and `codex review`) in
disposable clones, has a prover rank each finding and write its repro, runs each repro in a
sandbox, runs the refuter on Full, and writes review.json. `wait` reports when a detached run
has finished. `record` appends the agent's disposition of each finding to the outcome log.
The rules (R1 to R22) are in docs/specs/review-design.md.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import contextlib
from datetime import datetime, timezone
import importlib.util
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import uuid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
REFERENCES = ROOT / "skills/requesting-code-review/references"
TEMPLATE_LAWS = ROOT / "skills/cadence/references/laws.md"
SIGNALS = HERE / "orch-signals.sh"

CLAUDE_ALIAS = "opus"
EFFORT = "high"
RANKS = ("mild", "serious", "catastrophic")
KINDS = ("defect", "spec-gap", "scope-creep", "test-tampering", "test-gap", "design-simplicity", "style")
BLOCKING = {"verified", "unverified", "promoted", "unresolved", "unjudged"}
BUILTIN = {"claude": "code-review", "codex": "codex-review"}
OTHER = {"claude": "codex", "codex": "claude"}
REVIEW_TOOLS = "Read,Grep,Glob,Bash,Agent"
# A codex log event: time, level, an optional span, the logger, then the event name. A log_only
# tool_result line also carries the tool's raw output, which may quote anything, so only the
# trace_safe one is read for mcp_tool. Output that copies a whole log line verbatim, at the start of a
# line, still counts; that fails closed.
CODEX_EVENT = re.compile(r'\d{4}-\d\d-\d\dT[\d:.]+Z\s+(?:TRACE|DEBUG|INFO|WARN|ERROR)\s+(?:\S+\s+)?codex_otel\.(log_only|trace_safe): '
                         r'event\.name="(codex\.[a-z_]+)"')
REVIEW_INSTRUCTION = ("The change must implement the spec in {spec}. Read it, and report every place where the "
                      "change does not meet it, as well as any other defect.\n\n"
                      "Report only a wrong result, a departure from the spec or a failure of the design question "
                      "below (and of the security lens, when one follows); fewer findings is the expected result on "
                      "a mature change, and wording notes go into "
                      "one mild finding at most. The spec may carry a section under a level-2 heading whose first "
                      "word is Settled (`## Settled`, `## Settled, do not reopen`): decisions already reviewed and "
                      "ruled, one list item each, with the reason it stands. Report a finding against one of them "
                      "only with a new argument against that reason, a case the reason does not cover or a wrong "
                      "result it causes; without one, do not report it.")
SPEC_IN_COPY = ".git/orch-review/spec.md"
PATCH_IN_COPY = ".git/orch-review/patch.diff"
PROVER_BATCH = 10
PROVER_PARALLEL = 4
REPRO_TIMEOUT = 600
LAUNCH_TIMEOUT = 3600
OUTPUT_LIMIT = 200_000
# Disk safety (docs/specs/disk-guard.md): the Bash guard every Claude launch runs, the one rule every
# prompt carries, the free space a launch needs, the watchdog's limits and the sweep of old sandboxes.
GUARD = ROOT / "scripts/hooks/guard-disk-writes.sh"
WORKSPACE_RULE = ("Work only in {path}, the folder you were given: run every command, evidence script and "
                  "experiment inside it, and keep any temporary file inside it. Never copy, clone or extract the "
                  "repository, or any part of it, into $TMPDIR, /tmp or any parent folder of {path}; a guard "
                  "refuses those commands.")
GIB = 1 << 30
FREE_TO_LAUNCH = 5 * GIB
FREE_FLOOR = 2 * GIB
RUN_DIR_CAP = 10 * GIB
WATCH_INTERVAL = 10
SWEEP_AGE = 24 * 60 * 60
SWEEP_SECONDS = 120
SWEPT = (("review ", "orch-review"), ("configured-", "configured-cli"))  # task-name prefix, its one consumer

_spec = importlib.util.spec_from_file_location("orch_task_resources", HERE / "orch-task-resources.py")
resources = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(resources)
_policy_spec = importlib.util.spec_from_file_location("orch_policy", HERE / "orch-policy.py")
policy_module = importlib.util.module_from_spec(_policy_spec)
_policy_spec.loader.exec_module(policy_module)


class Failure(Exception):
    pass


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.{uuid.uuid4().hex}")
    temporary.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
    os.replace(temporary, path)


def read_json(path, default=None):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return default


def git(cwd, *args, check=True):
    result = subprocess.run(["git", "-C", str(cwd), *args], stdin=subprocess.DEVNULL, capture_output=True,
                            text=True, check=False)
    if check and result.returncode:
        raise Failure(f"git {args[0]} failed: {result.stderr.strip()}")
    return result.stdout if check else result


def nested(path, root):
    return path == root or root in path.parents


def clip(text):
    return text if len(text) <= OUTPUT_LIMIT else text[:OUTPUT_LIMIT] + "\n[output truncated]\n"


def harm_ranking(text):
    """The "Harm ranking" paragraph and its list, up to the next heading or bold paragraph."""
    lines = text.splitlines()
    start = next((i for i, line in enumerate(lines) if line.startswith("**Harm ranking")), None)
    if start is None:
        return None
    end = next((i for i in range(start + 1, len(lines))
                if lines[i].startswith("#") or lines[i].startswith("**")), len(lines))
    return "\n".join(lines[start:end]).strip()


def security_pattern():
    match = re.search(r"^ORCH_SIG_SECURITY_DIFF='([^']*)'", SIGNALS.read_text(), re.M)
    if not match:
        raise Failure("ORCH_SIG_SECURITY_DIFF is missing from orch-signals.sh")
    return re.compile(match.group(1), re.I)


def tree_lines(project, tree, name):
    """Lines of one file in the reviewed tree, or None when it is not there."""
    name = name.removeprefix("./") if isinstance(name, str) else ""
    if not name or name.startswith("/") or ".." in Path(name).parts:
        return None
    result = git(project, "cat-file", "blob", f"{tree}:{name}", check=False)
    return result.stdout.splitlines() if result.returncode == 0 else None


def file_line_problems(project, tree, evidence):
    """R9: every reason `evidence` is not a quote of a line in the reviewed files; empty when it is.
    The record step reports them all at once; file_line_valid answers yes or no from the same list."""
    if not isinstance(evidence, dict):
        return ["evidence must be an object"]
    problems = []
    if evidence.get("type") != "file-line":
        problems.append(f'type must be "file-line", not {json.dumps(evidence.get("type"))}')
    line, quote = evidence.get("line"), evidence.get("quote")
    line_ok = type(line) is int and line >= 1
    quote_ok = isinstance(quote, str) and bool(quote.strip())
    if not line_ok:
        problems.append("line must be a 1-based integer")
    if not quote_ok:
        problems.append("quote must be the line's text")
    lines = tree_lines(project, tree, evidence.get("file"))
    if lines is None:
        problems.append("file is not in the reviewed change")
    elif line_ok and quote_ok and (line > len(lines) or lines[line - 1].strip() != quote.strip()):
        problems.append("the quote does not match that line")
    return problems


def file_line_valid(project, tree, evidence):
    """R9: the quoted line exists in the reviewed files and matches, ignoring outer spaces."""
    problems = file_line_problems(project, tree, evidence)
    return (False, "; ".join(problems)) if problems else (True, "the quote matches the reviewed line")


ATX_HEADING = re.compile(r"^ {0,3}(#{1,6})(?:\s+(\S+)|\s*$)")
FENCE_MARKER = re.compile(r"^\s*(`{3,}|~{3,})")
COMMENT = re.compile(r"<!--.*?-->")
LIST_ITEM = re.compile(r"^\s*(?:[-*+]|\d+[.)])(?:\s+|$)")


def settled_entries(spec_text):
    """R22: the entries of the spec's Settled section. The format: a `##` heading whose first word is Settled
    opens it and the next `#` or `##` heading ends it (ATX only); an entry is a list item with the unbroken
    lines after it, ended by a blank line or a `###`-or-deeper heading; HTML comments and fenced code are
    skipped, whichever opens first, and a comment-only line is invisible; nothing else is an entry. None
    without the section."""
    if not isinstance(spec_text, str):
        return None
    entries, inside, fence, comment, item = None, False, None, False, False
    for raw in spec_text.splitlines():
        line = raw
        if fence:
            marker = FENCE_MARKER.match(line)
            if marker and marker.group(1)[0] == fence[0] and len(marker.group(1)) >= len(fence) \
                    and not line[marker.end():].strip():
                fence = None
            continue
        if comment:
            if "-->" not in line:
                continue
            line, comment = line.split("-->", 1)[1], False
        marker = FENCE_MARKER.match(line)  # a marker at the start opens a fence before any comment on the line
        if not marker:
            line = COMMENT.sub("", line)
            if "<!--" in line:
                line, comment = line.split("<!--", 1)[0], True
            if line != raw and not line.strip():
                continue  # a comment-only line is invisible
            marker = FENCE_MARKER.match(line)
        if marker:
            fence = marker.group(1)
            continue
        heading = ATX_HEADING.match(line)
        if heading and len(heading.group(1)) <= 2:
            if inside:
                break
            inside = len(heading.group(1)) == 2 and (heading.group(2) or "").rstrip(",:;.") == "Settled"
            if inside:
                entries = []
            continue
        if not inside:
            continue
        if not line.strip() or heading:
            item = False
        elif LIST_ITEM.match(line):
            entries.append(LIST_ITEM.sub("", line, count=1))
            item = True
        elif item:
            entries[-1] += " " + line
    return [entry for entry in map(plain, entries) if entry] if entries is not None else None


def plain(text):
    """Text with emphasis and code markers removed and white space collapsed: how an entry is quoted."""
    return " ".join(re.sub(r"[*`]", "", text).split())


def kept_from_the_person(found):
    """R21/R22: why a finding may not be set aside by the record alone, or None. A reproduced finding showed a
    wrong result; a catastrophic finding, or one with no valid prover rank, reaches the person as `ignored` does."""
    if found.get("reproduced"):
        return "a reproduced finding showed a wrong result; the person decides it"
    if not {found.get("prover_rank"), found.get("rank")} <= {"mild", "serious"}:
        return "a catastrophic or unranked finding reaches the person; the person decides it"
    return None


def follow_up_refused(found):
    """R23: why a finding may not be recorded `follow-up`, or None. A follow-up is for an unreproduced serious
    finding whose claimed failure did not show: the prover gave no repro (a floor raised its rank), or the repro
    ran on the unpatched copy and passed. Its status is `unverified`, or after a Full path's refuter `promoted`
    or `unresolved` (the refuter judges the words; the experiment decides reproduction). A receipt that failed
    showed the failure; one that never ran proved nothing."""
    if found.get("status") not in ("unverified", "promoted", "unresolved") or found.get("reproduced"):
        return f"follow-up is for an unreproduced serious finding only (status {found.get('status')})"
    first = (found.get("receipts") or {}).get("1")
    if not first:
        return None
    if not first.get("ran") or first.get("exit_code") is None:
        return "follow-up needs a check that ran: the repro never ran on the unpatched copy, so nothing is known"
    if first.get("exit_code") != 0:
        return "never a follow-up: the repro failed on the unpatched copy, so the failure showed; fix it"
    return None


def dropped_refused(found):
    """Why a finding may not be recorded `dropped`, or None (references/realistic-findings.md). `dropped` is
    for a serious or catastrophic finding with no repro, or one whose repro ran and passed on the unpatched
    copy, whatever its status: a `not_runnable` finding with a valid quote is `verified` without any run. A
    repro that failed showed the failure; one that never ran or was cut off proved nothing."""
    if found.get("status") == "mild":
        return "dropped is for a serious or catastrophic finding; a mild one is fixed or recorded ignored"
    if found.get("reproduced"):
        return "a reproduced finding is never dropped: it showed a wrong result"
    first = (found.get("receipts") or {}).get("1")
    if not first:
        return None
    if not first.get("ran") or first.get("exit_code") is None:
        return "dropped needs a check that ran: the repro never ran or did not finish on the unpatched copy"
    if first.get("exit_code") != 0:
        return "a finding whose repro failed on the unpatched copy is never dropped: the failure showed; fix it"
    return None


SENSITIVE = re.compile(r"security|privacy|data[-_ ]integrity", re.I)


def deferred_only_by_the_person(review, found):
    """R23: a failed reproduction does not disprove a security, privacy or data-integrity concern, so such a
    finding is a follow-up only when the person said so: the review ran with the security lens, or the
    finding's kind or words name one of the three."""
    return bool(review.get("security")) or any(SENSITIVE.search(str(found.get(key) or ""))
                                               for key in ("kind", "words"))


def settled_valid(entries, entry):
    """R22: the entry is one whole entry of the spec's Settled section (entries, or None without the section)."""
    wanted = plain(entry) if isinstance(entry, str) else ""
    if not wanted:
        return False, "settled needs the entry quoted whole from the spec's `## Settled` section"
    if entries is None:
        return False, "the spec the run read has no `## Settled` section"
    if wanted not in entries:
        return False, "the entry is not an entry of the spec's `## Settled` section, quoted whole"
    return True, "the entry is settled in the spec"


def command_variants(command):
    """A command as the launch ran it, plus the inner script of a `<shell> -lc <script>` wrapper."""
    variants = {command.strip()}
    try:
        words = shlex.split(command)
    except ValueError:
        return variants
    if len(words) == 3 and Path(words[0]).name in {"sh", "bash", "zsh"} and words[1] in {"-c", "-lc"}:
        variants.add(words[2].strip())
    return variants


BACKGROUND_ACK = re.compile(r"^Command running in background with ID:", re.M)


def test_run_valid(commands, evidence):
    """R9: the launch's own stream shows exactly that command, and every output line appears in its output."""
    command, output = evidence.get("command"), evidence.get("output")
    if not isinstance(command, str) or not isinstance(output, str):
        return False, "test-run evidence needs a command and its output"
    wanted = [line.rstrip() for line in output.splitlines() if line.strip()]
    if not wanted:
        return False, "test-run evidence has no output line"
    for run in commands:
        if run.get("background") or BACKGROUND_ACK.search(run["output"]):
            continue  # a background launch returns before the command finishes
        if command.strip() in command_variants(run["command"]):
            seen = {line.rstrip() for line in run["output"].splitlines()}
            if all(line in seen for line in wanted):
                return True, "the command and its output are in the prover's session"
    return False, "no command in the prover's session matches the command and output"


def evidence_valid(project, tree, commands, evidence):
    if isinstance(evidence, dict) and evidence.get("type") == "test-run":
        return test_run_valid(commands, evidence)
    return file_line_valid(project, tree, evidence)


def load_config(project):
    path = project / "docs/llm-orchestrator/cadence.json"
    if not path.is_file():
        return {}
    config = read_json(path)
    if not isinstance(config, dict):
        raise Failure("docs/llm-orchestrator/cadence.json is not a JSON object")
    return config


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def review_plan(path, writer, ready):
    """R3: which built-ins review, where the prover and refuter run, and where experiments run."""
    if not ready:
        return None
    if path == "standard":
        providers = [OTHER[writer]] if OTHER[writer] in ready else [writer]
        same = providers[0] == writer
    elif len(ready) == 2:
        providers, same = ["claude", "codex"], False
    else:
        providers, same = [ready[0], ready[0]], True
    twice = len(providers) == 2 and providers[0] == providers[1]
    reviewers = [{"name": f"{BUILTIN[provider]}-{n}" if twice else BUILTIN[provider], "provider": provider,
                  "builtin": BUILTIN[provider]} for n, provider in enumerate(providers, 1)]
    return {"reviewers": reviewers, "same_provider": same,
            "helper": "claude" if "claude" in ready else "codex",
            "experiments": "codex-sandbox" if "codex" in ready else "claude-runner"}


def policy_roles(plan):
    """The (provider, role) profiles a review with this plan launches."""
    required = {(item["provider"], "reviewer") for item in plan["reviewers"]}
    required |= {(plan["helper"], "prover"), (plan["helper"], "refuter")}
    if plan["experiments"] == "claude-runner":
        required.add(("claude", "runner"))
    return required


def verdict_line(verdict, path, plan):
    if not plan or not plan.get("same_provider"):
        return verdict
    provider = plan["reviewers"][0]["provider"]
    if path == "full":
        return f"{verdict} (both reviews came from one provider, {provider}: the same provider reviewed twice)"
    return f"{verdict} (the review came from the writer's own provider, {provider}: the same provider)"


class Review:
    def __init__(self, project, run_dir, options):
        self.project = project
        self.run_dir = run_dir
        self.options = options
        self.manager = None
        self.task = None
        self.token = None
        self.tree = None
        self.head = None
        self.sessions = []
        self.policy = None
        self.live = None

    # Step 1
    def preflight(self):
        options, reasons = self.options, []
        providers = {"claude": self.check_claude(), "codex": self.check_codex()}
        for name in ("claude", "codex"):
            if providers[name]["state"] == "not signed in":
                reasons.append(f"preflight: {name} is installed but not signed in; sign in, or take it off PATH")
        ready = [name for name in ("claude", "codex") if providers[name]["ready"]]
        plan = review_plan(options["path"], options["writer"], ready)
        if plan is None:
            reasons.append("preflight: neither claude nor codex is installed and signed in")
        sandbox = providers["codex"]["ready"] and self.sandbox_starts()
        laws = self.project / "docs/llm-orchestrator/LAWS.md"
        ranking, source = None, None
        if laws.is_file():
            ranking, source = harm_ranking(laws.read_text()), "project LAWS.md"
        if not ranking and TEMPLATE_LAWS.is_file():
            ranking, source = harm_ranking(TEMPLATE_LAWS.read_text()), "template laws.md"
        if not ranking:
            reasons.append("preflight: no harm ranking in LAWS.md or the shipped template")
        submodules = self.submodules_dirty()
        if submodules:
            reasons.append(f"preflight: {submodules}")
        spec = Path(options["spec"])
        if not spec.is_file():
            reasons.append("preflight: the spec file does not exist")
        base = git(self.project, "rev-parse", "--verify", "-q", options["base"] + "^{commit}", check=False)
        merge_base = None
        if base.returncode:
            reasons.append("preflight: the base ref does not name a commit")
        else:
            found = git(self.project, "merge-base", base.stdout.strip(), "HEAD", check=False)
            if found.returncode or not found.stdout.strip():
                reasons.append("preflight: the base and HEAD have no merge-base")
            else:
                merge_base = found.stdout.strip()
        # Project policy comes from the merge-base, never from the change under review:
        # its author must not choose the reviewers' instructions, models or capacity.
        policy_context, policy_source = None, "none"
        try:
            if merge_base:
                # A base policy that fails to load is still the base's policy; a tree that cannot be read is none.
                policy = policy_module.Policy(self.project, revision=merge_base, load=False)
                if policy.enabled:
                    policy_source = f"merge-base {merge_base}"
                policy.load()
                self.policy = policy
            if self.policy and self.policy.enabled:
                self.policy.validate_launches()
                policy_context = self.policy.policy_context()
                if plan:
                    for provider, role in policy_roles(plan):
                        self.policy.resolve(provider, role)
                        self.policy.capacity(provider, role)  # rejects unsupported hard inference cap
                # Every catalog this run needs passed its age check just now; the
                # launches that follow must not fail on age alone (orch-policy pin_catalogs).
                self.policy.pin_catalogs()
        except policy_module.PolicyError as error:
            reasons.append(f"preflight: project policy: {error}")
        try:
            config = load_config(self.project)
        except Failure as error:
            config = {}
            reasons.append(f"preflight: {error}")
        review_config = config.get("review", {}) if isinstance(config.get("review", {}), dict) else {}
        copy_ignored = review_config.get("copy_ignored", [])
        if not isinstance(copy_ignored, list) or not all(
                isinstance(item, str) and item and not item.startswith("/") and ".." not in Path(item).parts
                for item in copy_ignored):
            reasons.append("preflight: review.copy_ignored must list relative paths")
            copy_ignored = []
        setup = review_config.get("setup")
        if setup is not None and not isinstance(setup, str):
            reasons.append("preflight: review.setup must be a string")
            setup = None
        runner = config.get("runner", {}) if isinstance(config.get("runner", {}), dict) else {}
        test_cmd = runner.get("test_cmd") if isinstance(runner.get("test_cmd"), str) else ""
        result = {"ok": not reasons, "reasons": reasons, "providers": providers, "plan": plan, "sandbox": sandbox,
                  "harm_ranking": ranking, "harm_ranking_source": source,
                  "spec": spec.read_text() if spec.is_file() else None, "spec_path": str(spec),
                  "base": base.stdout.strip() if base.returncode == 0 else None, "merge_base": merge_base,
                  "copy_ignored": copy_ignored, "setup": setup, "test_cmd": test_cmd,
                  "policy_context": policy_context, "policy_source": policy_source}
        write_json(self.run_dir / "preflight.json", result)
        return result

    @staticmethod
    def check_claude():
        executable = shutil.which("claude")
        if not executable:
            return {"ready": False, "state": "not installed"}
        try:
            status = subprocess.run([executable, "auth", "status", "--json"], stdin=subprocess.DEVNULL,
                                    capture_output=True, text=True, timeout=30)
            signed_in = status.returncode == 0 and json.loads(status.stdout).get("loggedIn") is True
        except (OSError, ValueError, AttributeError, subprocess.TimeoutExpired):
            signed_in = False
        return {"ready": signed_in, "state": "signed in" if signed_in else "not signed in",
                "executable": executable, "requested_model": CLAUDE_ALIAS}

    @staticmethod
    def check_codex():
        executable = shutil.which("codex")
        if not executable:
            return {"ready": False, "state": "not installed"}
        try:
            signed_in = subprocess.run([executable, "login", "status"], stdin=subprocess.DEVNULL,
                                       capture_output=True, timeout=30).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            signed_in = False
        config = codex_home() / "config.toml"
        settings = {}
        try:
            settings = tomllib.loads(config.read_text()) if config.is_file() else {}
        except (OSError, tomllib.TOMLDecodeError):
            pass
        model = settings.get("model")
        servers = settings.get("mcp_servers") if isinstance(settings.get("mcp_servers"), dict) else {}
        return {"ready": signed_in, "state": "signed in" if signed_in else "not signed in",
                "executable": executable, "requested_model": model if isinstance(model, str) else None,
                "mcp_servers": sorted(servers)}

    def sandbox_starts(self):
        probe = self.run_dir / "sandbox-probe"
        probe.mkdir()
        try:
            return subprocess.run(sandboxed(probe, ["true"]), stdin=subprocess.DEVNULL, capture_output=True,
                                  env=reduced_env("sandbox", TMPDIR=str(probe)), timeout=60).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            return False
        finally:
            shutil.rmtree(probe, ignore_errors=True)

    def submodules_dirty(self):
        result = git(self.project, "submodule", "foreach", "--quiet", "--recursive",
                     "git status --porcelain", check=False)
        if result.returncode:
            return "the submodule check failed"
        return "a submodule has uncommitted changes" if result.stdout.strip() else None

    # Step 2
    def start_state(self, preflight):
        tree = resources.fingerprint(self.project)
        base = preflight["merge_base"]
        numstat = git(self.project, "diff", "--no-ext-diff", "--no-textconv", "--no-renames",
                      "--numstat", "-z", base, tree)
        files = []
        for record in filter(None, numstat.split("\0")):
            added, deleted, name = record.split("\t", 2)
            count = (int(added) if added.isdigit() else 0) + (int(deleted) if deleted.isdigit() else 0)
            files.append({"file": name, "lines": count})
        diff = git(self.project, "-c", "core.quotePath=false", "diff", "--no-ext-diff", "--no-textconv",
                   "--no-renames", base, tree) if files else ""
        submodules = [entry.split("\t", 1)[1] for entry in git(self.project, "ls-tree", "-r", "-z", tree).split("\0")
                      if entry.startswith("160000 ")]
        state = {"tree": tree, "head": git(self.project, "rev-parse", "HEAD").strip(), "base": base,
                 "submodules": submodules, "files": files, "diff_lines": sum(item["lines"] for item in files),
                 "security": bool(security_pattern().search(diff))}
        (self.run_dir / "change.diff").write_text(diff)
        write_json(self.run_dir / "fingerprint-start.json", state)
        return state, diff

    # Step 3
    def make_copy(self, preflight, directory):
        """A fresh clone at the merge-base holding the reviewed tree as its uncommitted change, with the
        spec in its .git, the copy_ignored paths and setup; returns (path, fingerprint, problem)."""
        if STOPPED:
            raise Failure(STOPPED[0])  # the disk watchdog fired: no new copy
        created = self.manager.create(self.task["id"], self.token, "clone", tree=self.tree, head=self.head)
        copy = Path(created["path"])
        (copy / SPEC_IN_COPY).parent.mkdir(parents=True, exist_ok=True)
        (copy / SPEC_IN_COPY).write_text(preflight["spec"])  # the text the preflight read: what `record` checks
        # Every step below runs through spawn(), so the watchdog can kill it, and none starts once it fired.
        for name in preflight["copy_ignored"]:
            source = self.project / name
            if STOPPED:
                return copy, None, STOPPED[0]
            if not os.path.lexists(source):
                continue
            problem = unsafe_copy_target(name, source, copy)
            if problem:
                return copy, None, problem
            (copy / name).parent.mkdir(parents=True, exist_ok=True)
            copy_on_write(source, copy / name, copy)
        if preflight["setup"]:
            code, output = registered(["sh", "-c", preflight["setup"]], copy, REPRO_TIMEOUT)
            (directory / "setup.log").write_text(clip(output))
            if STOPPED:
                return copy, None, STOPPED[0]
            if code is None:
                return copy, None, "review.setup timed out"
            if code:
                return copy, None, f"review.setup exited {code}"
        return copy, resources.fingerprint(copy), None

    def new_launch(self, name, role, provider, preflight, **extra):
        directory = self.run_dir / "launches" / name
        directory.mkdir(parents=True)
        requested = preflight["providers"][provider].get("requested_model")
        record = {"name": name, "role": role, "provider": provider, "status": "dropout",
                  "requested_model": requested, "requested_effort": EFFORT, "served_model": [],
                  "served_effort": [], "started": now(), **extra}
        return directory, record

    def intended_launch(self, record):
        if self.policy and self.policy.enabled:
            settings = self.policy.intended(record["provider"], record["role"])
            record.update(requested_model=settings["model"], requested_effort=settings["effort"],
                          policy_settings=settings, delivery_id=self.options.get("delivery_id"))

    def workers(self, requested):
        return self.policy.parallelism(requested) if self.policy and self.policy.enabled else requested

    def close_launch(self, directory, record):
        record["finished"] = now()
        write_json(directory / "launch.json", record)
        return record

    # Step 4: the reviewers (R3 to R6)
    def reviewer(self, planned, preflight, state):
        directory, record = self.new_launch(planned["name"], "reviewer", planned["provider"], preflight,
                                            builtin=planned["builtin"],
                                            same_provider=preflight["plan"]["same_provider"])
        try:
            self.intended_launch(record)
            copy, fingerprint, problem = self.make_copy(preflight, directory)
            record["copy_fingerprint"] = fingerprint
            changed = [item["file"] for item in state["files"]]
            instruction = REVIEW_INSTRUCTION.format(spec=copy / SPEC_IN_COPY)
            instruction += "\n\n" + (REFERENCES / "design-simplicity.md").read_text().strip()
            instruction += "\n\n" + (REFERENCES / "realistic-findings.md").read_text().strip()
            if state["security"]:
                instruction += "\n\n" + (REFERENCES / "security-lens.md").read_text()
            (directory / "instruction.txt").write_text(instruction)
            if problem or fingerprint != self.tree:
                record["reason"] = problem or "the copy does not match the fingerprint"
            elif planned["provider"] == "claude":
                record.update(run_code_review(copy, instruction, directory, self.run_dir, changed, policy=self.policy))
                self.sessions.append(dict(record.pop("session_cleanup"), launch=record["name"]))
            else:
                codex = preflight["providers"]["codex"]
                record.update(run_codex_review(copy, instruction, directory, codex.get("requested_model"),
                                               codex.get("mcp_servers", []), changed, policy=self.policy))
        except (resources.Unsafe, Failure, OSError, policy_module.PolicyError) as error:
            record["reason"] = f"the launch could not start: {error}"
        return self.close_launch(directory, record)

    def reviewer_findings(self, launch, prefix):
        """Step 5: the parsed findings of one reviewer, kept even from a dropout (R7, R19)."""
        parsed = read_json(self.run_dir / "launches" / launch["name"] / "findings.json")
        findings = []
        for n, item in enumerate(parsed if isinstance(parsed, list) else [], 1):
            findings.append({
                "id": f"{prefix}-{n}", "reviewer": launch["name"], "builtin": launch["builtin"],
                "provider": launch["provider"], "file": item.get("file"), "line": item.get("line"),
                "words": item.get("words"), "priority": item.get("priority"), "reviewer_finding": item.get("raw"),
                "from_dropout": launch["status"] != "complete", "status": "unjudged", "prover": None,
                "prover_result": None, "prover_rank": None, "rank": None, "kind": None, "mild_reason": None,
                "floors": [], "floor_rank": "mild", "rank_raised": False, "rank_lowered": False,
                "rank_replaced": False, "kind_replaced": False, "evidence_valid": False, "evidence_reason": None,
                "repro": None, "not_runnable": None, "missing_repro": False, "receipts": {}, "reproduced": False,
                "simpler_alternative": None, "missing_alternative": False})
        return findings

    # Step 6: the prover (R8, R9, R12, R13)
    def prover_prompt(self, preflight, state, diff, batch):
        shown = [{"id": f["id"], "reviewer": f["builtin"], "file": f["file"], "line": f["line"],
                  "priority": f["priority"], "words": f["words"]} for f in batch]
        return "\n".join([
            "Brief: prover", "", (REFERENCES / "prover.md").read_text(),
            (REFERENCES / "design-simplicity.md").read_text().strip(), "",
            (REFERENCES / "realistic-findings.md").read_text().strip(), "",
            "## The specification", "", preflight["spec"], "",
            "## Harm ranking", "", preflight["harm_ranking"], "",
            "## Test command", "",
            preflight["test_cmd"] or "no test command is configured; find and run the project's tests", "",
            "## The change", "",
            "Your working directory is a copy of the repository whose HEAD is the merge-base, so "
            "`git diff HEAD` shows the whole change as uncommitted.", "",
            "<diff>", diff, "</diff>", "",
            "## The findings", "",
            "Finding ids: " + ", ".join(f["id"] for f in batch), "",
            "```json", json.dumps(shown, indent=2, ensure_ascii=False), "```", ""])

    def launch_model(self, name, role, provider, prompt, schema, preflight):
        """A prover or refuter launch: T5's model launch in a fresh copy (R3)."""
        directory, record = self.new_launch(name, role, provider, preflight)
        (directory / "prompt.txt").write_text(prompt)
        try:
            self.intended_launch(record)
            copy, fingerprint, problem = self.make_copy(preflight, directory)
            record["copy_fingerprint"] = fingerprint
            if problem or fingerprint != self.tree:
                record["reason"] = problem or "the copy does not match the fingerprint"
            elif provider == "claude":
                record.update(run_claude(copy, prompt, schema, directory, self.run_dir, role, policy=self.policy))
            else:
                codex = preflight["providers"]["codex"]
                record.update(run_codex(copy, prompt, schema, directory, codex.get("requested_model"),
                                        codex.get("mcp_servers", []), role, policy=self.policy))
        except (resources.Unsafe, Failure, OSError, policy_module.PolicyError) as error:
            record["reason"] = f"the launch could not start: {error}"
        return self.close_launch(directory, record)

    def prove(self, preflight, state, diff, findings):
        batches, groups = [], {}
        for found in findings:
            if not found["from_dropout"]:
                groups.setdefault(found["reviewer"], []).append(found)
        for group in groups.values():
            for start in range(0, len(group), PROVER_BATCH):
                batches.append(group[start:start + PROVER_BATCH])
        names = [f"prover-{n}" for n in range(1, len(batches) + 1)]
        write_json(self.run_dir / "provers.json",
                   [{"name": name, "ids": [f["id"] for f in batch]} for name, batch in zip(names, batches)])
        schema = (REFERENCES / "prover-schema.json").read_text()
        helper = preflight["plan"]["helper"]
        with ThreadPoolExecutor(max_workers=self.workers(PROVER_PARALLEL)) as pool:
            launches = list(pool.map(lambda job: self.launch_model(
                job[0], "prover", helper, self.prover_prompt(preflight, state, diff, job[1]), schema, preflight),
                zip(names, batches)))
        extra = 0
        for launch, batch in zip(launches, batches):
            output = read_json(self.run_dir / "launches" / launch["name"] / "output.json", {})
            commands = read_json(self.run_dir / "launches" / launch["name"] / "commands.json", [])
            results, wanted = {}, {f["id"] for f in batch}
            for item in output.get("results", []) if isinstance(output, dict) else []:
                key = item.get("id") if isinstance(item, dict) else None
                if key in wanted and key not in results:
                    results[key] = item
                else:
                    extra += 1  # the prover cannot add findings (R8)
            for found in batch:
                found["prover"] = launch["name"]
                if launch["status"] == "complete":
                    self.apply_proof(found, results.get(found["id"]), commands)
        return extra

    def apply_proof(self, found, result, commands):
        """R8 step 1, R9, R12: the prover's result, before the experiments."""
        found["prover_result"] = result
        if result is None:
            found["prover_missing"] = True
            return
        rank, kind = result.get("rank"), result.get("kind")
        found["prover_rank"] = rank
        found["rank_replaced"] = rank not in RANKS
        found["kind_replaced"] = kind not in KINDS
        rank = "serious" if found["rank_replaced"] else rank
        kind = "defect" if found["kind_replaced"] else kind
        reason = result.get("mild_reason")
        found["mild_reason"] = reason if isinstance(reason, str) and reason.strip() else None
        confidence = result.get("confidence")
        found["confidence"] = float(confidence) if type(confidence) in (int, float) else None
        found["claim"] = result.get("claim")
        found["kind"] = kind
        found["evidence"] = result.get("evidence")
        found["evidence_valid"], found["evidence_reason"] = evidence_valid(
            self.project, self.tree, commands, result.get("evidence"))
        repro = result.get("repro")
        found["repro"] = (repro if isinstance(repro, dict) and isinstance(repro.get("command"), str)
                          and repro["command"].strip() and isinstance(repro.get("patch"), str) else None)
        not_runnable = result.get("not_runnable")
        found["not_runnable"] = (not_runnable if isinstance(not_runnable, str) and not_runnable.strip()
                                 and not found["repro"] else None)
        # R12: a serious or catastrophic rank the prover gave itself needs a repro or not_runnable.
        found["missing_repro"] = rank != "mild" and not found["repro"] and not found["not_runnable"]
        # A design-simplicity finding names the simpler version that stays correct; without it the
        # finding cannot be acted on or argued with, so the review is incomplete.
        alternative = result.get("simpler_alternative")
        found["simpler_alternative"] = alternative if isinstance(alternative, str) and alternative.strip() else None
        found["missing_alternative"] = kind == "design-simplicity" and not found["simpler_alternative"]
        at_least_serious = kind in ("defect", "spec-gap") or (
            kind == "test-tampering" and not self.options["allow_test_changes"])
        codex_floor = found["builtin"] == "codex-review" and found["priority"] in (0, 1)
        found["floor_rank"] = "serious" if at_least_serious or codex_floor else "mild"
        found["rank"] = rank
        if rank == "mild":  # step 1
            if at_least_serious:
                raise_rank(found, 1, f"a {kind} finding is at least serious")
            elif not found["mild_reason"]:
                raise_rank(found, 1, "a mild rank needs a mild_reason")

    def late_floors(self, found):
        """R8 steps 2 and 3, after the experiments."""
        if found["prover_result"] is None:
            return
        first = found["receipts"].get("1", {})
        ran = bool(first.get("ran") and not first.get("timed_out") and first.get("exit_code") is not None)
        failing = ran and first["exit_code"] != 0
        # A test-gap is lowered when no command was given, or when its command ran and passed; never when
        # its experiment did not run (R8 step 2, R10).
        if (found["kind"] == "test-gap" and not failing and found["rank"] != "mild"
                and (not found["repro"] or ran)):
            found["floors"].append({"step": 2, "from": found["rank"], "to": "mild",
                                    "reason": "a test-gap without a failing receipt 1 claims only missing coverage"})
            found["rank"], found["rank_lowered"] = "mild", True
            found["mild_reason"] = found["mild_reason"] or "a test-gap: no failing command shows a wrong result"
        if found["builtin"] == "codex-review" and found["priority"] in (0, 1) and found["rank"] == "mild":
            raise_rank(found, 3, f"codex review gave it priority {found['priority']}")

    def experiments(self, preflight, findings):
        chosen = [f for f in findings if f["prover_result"] is not None and f["repro"]
                  and (f["rank"] != "mild" or f["floor_rank"] != "mild")]
        runner = preflight["plan"]["experiments"] == "claude-runner"
        with ThreadPoolExecutor(max_workers=self.workers(PROVER_PARALLEL)) as pool:
            list(pool.map(lambda f: (self.run_runner_experiment if runner else self.experiment)(f, preflight),
                          chosen))

    def experiment(self, found, preflight):
        """R10 with Codex: receipt 1, git apply, receipt 2, each under `codex sandbox` in a fresh copy."""
        directory = self.run_dir / "experiments" / found["id"]
        directory.mkdir(parents=True)
        command, patch = found["repro"]["command"], found["repro"]["patch"]
        if not preflight["sandbox"]:
            reason = "not run: the sandbox could not start (codex sandbox is unavailable)"
            found["receipts"] = {"1": {"ran": False, "command": command, "reason": reason},
                                 "2": {"ran": False, "command": command, "reason": reason}}
        else:
            try:
                copy, fingerprint, problem = self.make_copy(preflight, directory)
            except Failure as error:  # the disk watchdog stopped the run
                copy, fingerprint, problem = None, None, str(error)
            if problem:
                reason = f"not run: {problem}"
                found["receipts"] = {"1": {"ran": False, "command": command, "reason": reason},
                                     "2": {"ran": False, "command": command, "reason": reason}}
            else:
                with launch_tmp(directory) as tmp:
                    first = receipt(copy, ["sh", "-c", command], command, fingerprint, tmp=tmp)
                    applied = receipt(copy, ["git", "apply", "--whitespace=nowarn", "-"], "git apply", None,
                                      stdin=patch, tmp=tmp)
                    if applied["exit_code"] == 0:
                        second = receipt(copy, ["sh", "-c", command], command, resources.fingerprint(copy), tmp=tmp)
                    else:
                        second = {"ran": False, "command": command, "reason": "not run: the patch did not apply"}
                found["receipts"] = {"1": first, "apply": applied, "2": second}
        self.finish_experiment(found, directory)

    def run_runner_experiment(self, found, preflight):
        """R10 with Claude only: a runner launch runs the exact command lines in a fresh copy."""
        directory = self.run_dir / "experiments" / found["id"]
        directory.mkdir(parents=True)
        command, patch = found["repro"]["command"], found["repro"]["patch"]
        lines = [command, f"git apply --whitespace=nowarn {PATCH_IN_COPY}", command]
        launch, receipts = self.runner(f"runner-{found['id']}", lines, preflight, patch)
        found["runner"] = launch["name"]
        first, applied, second = receipts
        if applied.get("ran") and applied.get("exit_code") not in (0, None):
            second = dict(second, ran=False, reason="not run: the patch did not apply")
        found["receipts"] = {"1": first, "apply": dict(applied, command="git apply"), "2": second}
        self.finish_experiment(found, directory)

    def runner(self, name, lines, preflight, patch=None):
        """A Claude runner launch (R10): the probe, then each line as `sh -c '<line>'; echo ORCH-EXIT=$?`."""
        directory, record = self.new_launch(name, "runner", "claude", preflight)
        receipts = [{"ran": False, "command": line, "reason": "not run: the runner did not start"} for line in lines]
        try:
            self.intended_launch(record)
            copy, fingerprint, problem = self.make_copy(preflight, directory)
            record["copy_fingerprint"] = fingerprint
            if problem or fingerprint != self.tree:
                record["reason"] = problem or "the copy does not match the fingerprint"
            else:
                if patch is not None:
                    (copy / PATCH_IN_COPY).write_text(patch)
                fields, receipts = run_runner(copy, lines, directory, self.run_dir, fingerprint, policy=self.policy)
                record.update(fields)
        except (resources.Unsafe, Failure, OSError, policy_module.PolicyError) as error:
            record["reason"] = f"the launch could not start: {error}"
        for item in receipts:
            item["runner"] = name
        return self.close_launch(directory, record), receipts

    @staticmethod
    def finish_experiment(found, directory):
        for key, value in found["receipts"].items():
            write_json(directory / f"receipt-{key}.json", value)
        first, second = found["receipts"]["1"], found["receipts"]["2"]
        found["reproduced"] = bool(first.get("ran") and not first.get("timed_out")
                                   and first.get("exit_code") not in (0, None)
                                   and second.get("ran") and not second.get("timed_out")
                                   and second.get("exit_code") == 0)

    # Step 7: the refuter (R14 to R16)
    def refuter_prompt(self, preflight, findings):
        judged = [f for f in findings if f["status"] in ("verified", "unverified")]
        raisable = [f for f in findings if f["status"] == "mild"]
        shown = [{key: f[key] for key in (
            "id", "reviewer", "file", "line", "priority", "words", "prover_result", "rank", "kind", "floors",
            "evidence_valid", "repro", "not_runnable", "reproduced", "receipts", "status")}
            for f in judged + raisable]
        return "\n".join([
            "Brief: refuter", "", (REFERENCES / "refuter.md").read_text(),
            (REFERENCES / "design-simplicity.md").read_text().strip(), "",
            (REFERENCES / "realistic-findings.md").read_text().strip(), "",
            "## The specification", "", preflight["spec"], "",
            "## Harm ranking", "", preflight["harm_ranking"], "",
            "## The findings, with the prover's results and the receipts of each fix experiment", "",
            "Judge these ids: " + ", ".join(f["id"] for f in judged), "",
            "Mild ids you may RAISE: " + (", ".join(f["id"] for f in raisable) or "none"), "",
            "```json", json.dumps(shown, indent=2, ensure_ascii=False), "```", "",
            "Your working directory is a fresh copy of the repository whose HEAD is the merge-base; "
            "`git diff HEAD` shows the change.", ""])

    def refute(self, preflight, findings):
        refuter = self.launch_model("refuter", "refuter", preflight["plan"]["helper"],
                                    self.refuter_prompt(preflight, findings),
                                    (REFERENCES / "refuter-schema.json").read_text(), preflight)
        if refuter["status"] != "complete":
            return
        output = read_json(self.run_dir / "launches/refuter/output.json", {})
        by_id = {f["id"]: f for f in findings}
        checked, seen = [], set()
        for raw in output.get("verdicts", []) if isinstance(output, dict) else []:
            item = raw if isinstance(raw, dict) else {}
            entry = {"raw": raw, "id": item.get("id"), "verdict": item.get("verdict"), "rank": item.get("rank"),
                     "scenario": item.get("scenario"), "drop_check": item.get("drop_check"),
                     "explanation": item.get("explanation"), "drop_receipt": None}
            found = by_id.get(entry["id"])
            if found and entry["id"] not in seen and drop_check_needed(found, entry):
                entry["drop_receipt"] = self.drop_check(found, entry["drop_check"]["command"], preflight)
            seen.add(entry["id"])
            checked.append(entry)
        write_json(self.run_dir / "refuter.json", checked)

    def drop_check(self, found, command, preflight):
        """R15: the script runs the refuter's drop command itself, on a fresh unpatched copy."""
        directory = self.run_dir / "drop-checks" / found["id"]
        directory.mkdir(parents=True)
        if preflight["plan"]["experiments"] == "claude-runner":
            launch, receipts = self.runner(f"drop-{found['id']}", [command], preflight)
            result = receipts[0]
        elif not preflight["sandbox"]:
            result = {"ran": False, "command": command, "reason": "not run: codex sandbox could not start"}
        else:
            try:
                copy, fingerprint, problem = self.make_copy(preflight, directory)
            except Failure as error:  # the disk watchdog stopped the run
                copy, fingerprint, problem = None, None, str(error)
            if problem:
                result = {"ran": False, "command": command, "reason": f"not run: {problem}"}
            else:
                with launch_tmp(directory) as tmp:
                    result = receipt(copy, ["sh", "-c", command], command, fingerprint, tmp=tmp)
        write_json(directory / "receipt.json", result)
        return result

    # The whole run
    def execute(self):
        started = time.time()
        errors = []
        watchdog = Watchdog(self.run_dir)
        watchdog.start()
        try:
            preflight = self.preflight()
            if preflight["ok"]:
                self.run_steps(preflight)
            self.finish_state()
        except Exception as error:  # a failed step never becomes a pass: decide() reads errors.json
            errors.append(f"{type(error).__name__}: {error}")
            write_json(self.run_dir / "errors.json", errors)
        finally:
            watchdog.stop()
            self.cleanup(keep=bool(errors))
            review = decide(self.run_dir)
            review["duration_s"] = round(time.time() - started, 1)
            write_json(self.run_dir / "review.json", review)
            count_round(self.options.get("change"), review["verdict"])
            append_outcome(outcome_row(self.run_dir, review))
        return review

    def run_steps(self, preflight):
        state, diff = self.start_state(preflight)
        self.tree, self.head = state["tree"], preflight["merge_base"]
        if not state["files"] or state["submodules"]:
            # Copies hold no submodule contents; filling them would need the network or the real
            # module store, so a change with submodules is not reviewed (decide() says why).
            return
        self.manager = resources.Manager()
        self.task = self.manager.start(self.project, f"review {self.run_dir.name}")
        self.live = hold_live(self.task["scratch"])  # until cleanup: the sweep never takes a live run's copies
        self.token = self.manager.acquire(self.task["id"], "orch-review")["token"]
        planned = preflight["plan"]["reviewers"]
        with ThreadPoolExecutor(max_workers=self.workers(len(planned))) as pool:
            launches = list(pool.map(lambda item: self.reviewer(item, preflight, state), planned))
        findings = []
        for launch in launches:
            findings += self.reviewer_findings(launch, launch["name"])
        extra = self.prove(preflight, state, diff, findings)
        self.experiments(preflight, findings)
        for found in findings:
            self.late_floors(found)
            found["status"] = initial_status(found)
        write_json(self.run_dir / "findings.json", {"findings": findings, "prover_extra_ids": extra})
        provers = read_json(self.run_dir / "provers.json", [])
        complete = all(launch["status"] == "complete" for launch in launches) and all(
            read_json(self.run_dir / "launches" / batch["name"] / "launch.json", {}).get("status") == "complete"
            for batch in provers)
        if (self.options["path"] == "full" and complete
                and any(f["status"] in ("verified", "unverified") for f in findings)):
            self.refute(preflight, findings)

    def finish_state(self):
        start = read_json(self.run_dir / "fingerprint-start.json")
        if start is None:
            return
        write_json(self.run_dir / "fingerprint-end.json",
                   {"tree": resources.fingerprint(self.project), "submodules": self.submodules_dirty()})

    def cleanup(self, keep=False):
        """Remove the run's copies, including ignored content; a run whose own steps failed keeps them for
        inspection, and the sweep at a launch a day later removes them (G4)."""
        record = {"sessions": self.sessions, "task": None}
        if self.task:
            pending = [path.parent.name for path in (self.run_dir / "launches").glob("*/launch.json")
                       if (read_json(path, {}).get("capacity") or {}).get("cleanup_status") == "pending"]
            if pending:
                record["task"] = {"status": "blocked", "kept": [
                    "managed process shutdown pending: " + ", ".join(pending)]}
                try:  # a second consumer marks it held on purpose, so no sweep releases it as dead
                    self.manager.acquire(self.task["id"], "orch-review-pending")
                except (resources.Unsafe, OSError) as error:
                    record["task"]["kept"].append(f"could not mark it pending: {error}")
                write_json(self.run_dir / "cleanup.json", record)
                return
            try:
                self.manager.release(self.task["id"], self.token, stopped=True)
                if keep:
                    record["task"] = {"status": "kept", "kept": [
                        f"a step of the run failed (errors.json); its copies stay in {self.task['scratch']} for "
                        "inspection until a launch a day later sweeps them"]}
                else:
                    result = self.manager.finish(self.task["id"])
                    record["task"] = {"status": result["status"], "kept": result.get("reasons", [])}
            except (resources.Unsafe, OSError) as error:
                record["task"] = {"status": "blocked", "kept": [str(error)]}
            finally:
                if self.live is not None:
                    os.close(self.live)
        write_json(self.run_dir / "cleanup.json", record)


def raise_rank(found, step, reason):
    found["floors"].append({"step": step, "from": found["rank"], "to": "serious", "reason": reason})
    found["rank"], found["rank_raised"] = "serious", True


def initial_status(found):
    """R11 and R18 before the refuter."""
    if found["from_dropout"] or found["prover_result"] is None:
        return "unjudged"
    if found["rank"] == "mild":
        return "mild"
    if found["evidence_valid"] and (found["reproduced"] or found["not_runnable"]):
        return "verified"
    return "unverified"


def codex_home():
    return Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")


def claude_config_dir():
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")


def unsafe_copy_target(name, source, copy):
    """Why a review.copy_ignored path must not be copied, or None. Its place in the copy must be a new
    path inside the copy (not reached through a symlink leading out), and never the source itself."""
    target = copy / name
    root = copy.resolve()
    if (not nested(target.parent.resolve(), root) or os.path.lexists(target)
            or target.resolve() == source.resolve()):
        return (f"review.copy_ignored {name!r} would write outside the copy or over a file already in it "
                "(a symlink in the path leads out); nothing was copied")
    return None


def copy_on_write(source, target, copy):
    """Copy one copy_ignored path into the copy. Only what cp created at `target`, a new path inside
    the copy (checked by unsafe_copy_target), is ever removed before the plain retry."""
    flags = ["-cR"] if sys.platform == "darwin" else ["-R", "--reflink=auto"]
    if registered(["cp", *flags, str(source), str(target)])[0]:
        if STOPPED:
            raise Failure(STOPPED[0])
        if not nested(target.parent.resolve(), copy.resolve()):
            raise Failure(f"refusing to remove {target}: it is outside the copy")
        if target.is_symlink() or target.is_file():
            target.unlink()
        elif target.is_dir():
            shutil.rmtree(target)
        argv = ["cp", "-R", str(source), str(target)]
        code = registered(argv)[0]
        if code:
            raise subprocess.CalledProcessError(code, argv)


def registered(argv, cwd=None, timeout=None):
    """Run one preparation command through spawn(), so the watchdog can kill it: (exit code, or None when
    it timed out; its output)."""
    process = spawn(argv, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        output, _ = process.communicate(timeout=timeout)
        return process.returncode, output.decode(errors="replace")
    except subprocess.TimeoutExpired:
        return None, ""
    finally:
        kill_group(process)
        forget(process)


def sandboxed(copy, argv):
    return ["codex", "sandbox", "-P", ":workspace", "-C", str(copy), "--", *argv]


BASE_ENV = ("PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TERM", "TZ",
            "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME")
PROVIDER_ENV = {
    "claude": ("CLAUDE_CONFIG_DIR", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
               "CLAUDE_CODE_OAUTH_TOKEN"),
    "codex": ("CODEX_HOME", "OPENAI_API_KEY", "CODEX_API_KEY", "OPENAI_BASE_URL"),
    # `codex sandbox` reads its permission profiles from the config stack under $CODEX_HOME;
    # it reaches no model, so it gets no key.
    "sandbox": ("CODEX_HOME",),
}


def reduced_env(provider=None, **extra):
    """The environment for a launch or an experiment: the basics, plus only the variables the
    provider's CLI uses to reach its model. Cloud credentials and tokens (AWS_*, GITHUB_TOKEN and
    the like) are left out, so a launch cannot use the person's other accounts."""
    keep = BASE_ENV + PROVIDER_ENV.get(provider, ())
    # A Claude session launched here has one job (review, prove, refute): the marker keeps
    # session-start.sh from pointing it at the project's handoff note and open lanes.
    one_job = {"ORCH_ONE_JOB": "1"} if provider == "claude" else {}
    return {**{key: os.environ[key] for key in keep if key in os.environ}, **one_job, **extra}


def kill_group(process):
    """Stop the process and every child it started (they share its session and process group)."""
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    process.wait()


# Every model launch and experiment the run starts, so the disk watchdog can stop them all; once it
# fired, STOPPED holds its reason and nothing new starts.
LIVE, LIVE_LOCK, STOPPED = set(), threading.Lock(), []


def spawn(argv, **kwargs):
    """Start one launch or experiment in its own process group, unless the disk watchdog stopped the run."""
    with LIVE_LOCK:
        if STOPPED:
            raise Failure(STOPPED[0])
        process = subprocess.Popen(argv, start_new_session=True, **kwargs)
        LIVE.add(process)
    return process


def forget(process):
    with LIVE_LOCK:
        LIVE.discard(process)


def free_bytes(path):
    """Free bytes for this user on the volume holding path (or its nearest existing parent)."""
    path = Path(path).absolute()
    while not path.exists() and path != path.parent:
        path = path.parent
    stats = os.statvfs(path)
    return stats.f_bavail * stats.f_frsize


def tree_bytes(path):
    """Bytes on disk under path, never following a symlink."""
    total = 0
    for root, dirs, files in os.walk(path, followlinks=False):
        for name in dirs + files:
            try:
                total += os.lstat(os.path.join(root, name)).st_blocks * 512
            except OSError:
                pass
    return total


def gib(size):
    return f"{size / GIB:.1f} GiB"


def heaviest(root):
    """The path under root that holds most of its bytes: the largest child while it holds over half."""
    path = Path(root)
    while path.is_dir() and not path.is_symlink():
        sizes = sorted(((tree_bytes(child) if child.is_dir() else os.lstat(child).st_blocks * 512, str(child))
                        for child in path.iterdir()), reverse=True)
        if not sizes or sizes[0][0] * 2 < sum(size for size, _ in sizes):
            break
        path = Path(sizes[0][1])
    return path


def grown(root):
    """The heaviest path under root with its size, as text; a file vanishing while it is measured never stops it."""
    try:
        path = heaviest(root)
        size = tree_bytes(path) if path.is_dir() else os.lstat(path).st_blocks * 512
        return f"{path} ({gib(size)})"
    except OSError as error:
        return f"not measured ({error})"


DU = ["du", "-sk"]
DU_SECONDS = 30


def du_sizes(paths, seconds=None):
    """Bytes under each path, one `du` each, all started together and given one deadline, so a slow one
    leaves the others measured."""
    deadline = time.monotonic() + (DU_SECONDS if seconds is None else seconds)
    running, sizes = [], {}
    for path in paths:
        try:
            running.append((path, subprocess.Popen([*DU, path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                                   stdin=subprocess.DEVNULL, text=True, start_new_session=True)))
        except OSError:
            pass
    while time.monotonic() < deadline and any(process.poll() is None for _, process in running):
        time.sleep(0.05)
    for path, process in running:
        if process.poll() is None:  # still measuring at the deadline: not measured in time
            kill_group(process)
            continue
        out, _ = process.communicate()  # finished: its result counts, whatever the others did
        size = out.split("\t", 1)[0].strip() if out else ""
        if size.isdigit():
            sizes[path] = int(size) * 1024
    return sizes


def disk_report(run_dir):
    """The `df` line of the run directory's volume and the size of each likely culprit: the task-resource
    scratch, Claude Code's shared temporary folder, and the folder the run directories accumulate in."""
    def existing(path):
        path = Path(path).absolute()
        while not path.exists() and path != path.parent:
            path = path.parent
        return path
    probe = existing(run_dir)
    try:
        found = subprocess.run(["df", "-h", str(probe)], capture_output=True, text=True, timeout=10,
                               stdin=subprocess.DEVNULL)
        lines = [found.stdout.strip().splitlines()[-1]] if found.stdout.strip() else []
    except (OSError, subprocess.TimeoutExpired):
        lines = []
    culprits = [resources.Manager.default_base() / "scratch", Path(f"/tmp/claude-{os.getuid()}"),
                existing(Path(run_dir).absolute().parent)]
    culprits = [str(path) for path in dict.fromkeys(culprits) if path.is_dir()]
    sizes = du_sizes(culprits)
    for name in culprits:
        lines.append(f"{name}: {gib(sizes[name]) if name in sizes else 'not measured in time'}")
    return lines


def launch_refusal(run_dir, minimum=None):
    """Why a run must not start for lack of disk space, or None (R1)."""
    minimum = FREE_TO_LAUNCH if minimum is None else minimum
    free = free_bytes(run_dir)
    if free >= minimum:
        return None
    return "\n".join([f"only {gib(free)} free on the volume of {run_dir}; a review needs {gib(minimum)}. "
                      "Free space first. The volume and the likely culprits:", *disk_report(run_dir)])


class Watchdog(threading.Thread):
    """Stops the run when the disk is nearly full or the run directory grows past its cap: kills every
    process group the run started, starts nothing new, and records the reason in watchdog.json."""

    def __init__(self, run_dir, floor=None, cap=None, interval=None):
        super().__init__(daemon=True)
        self.run_dir = Path(run_dir)
        self.floor = FREE_FLOOR if floor is None else floor
        self.cap = RUN_DIR_CAP if cap is None else cap
        self.interval = WATCH_INTERVAL if interval is None else interval
        self.done = threading.Event()

    def run(self):
        while not self.done.wait(self.interval):
            free = free_bytes(self.run_dir)
            if free < self.floor:
                return self.fire(f"disk watchdog: {gib(free)} free on the volume of {self.run_dir}, under the "
                                 f"{gib(self.floor)} floor", culprits=True)
            size = tree_bytes(self.run_dir)
            if size > self.cap:
                # Measured before the kill: a killed Codex launch removes its tmp folder right after.
                return self.fire(f"disk watchdog: the run directory {self.run_dir} holds {gib(size)}, over its "
                                 f"{gib(self.cap)} cap; the path that grew: {grown(self.run_dir)}")

    def fire(self, reason, culprits=False):
        with LIVE_LOCK:  # stop everything first
            STOPPED.append(reason)
            for process in list(LIVE):
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    pass
        report = []
        if culprits:  # measured once nothing grows; the reason is recorded whatever the measuring does
            try:
                report = disk_report(self.run_dir)
            except Exception as error:
                report = [f"not measured: {error}"]
            reason += "; the volume and the likely culprits: " + "; ".join(report)
        try:
            write_json(self.run_dir / "watchdog.json", {"reason": reason, "report": report, "date": now()})
        except OSError:  # a full disk: the killed launches still make the run incomplete
            pass
        print(f"orch-review: {reason}. The run stopped; its launches were killed.", file=sys.stderr, flush=True)

    def stop(self):
        self.done.set()
        if self.is_alive():
            self.join()


def hold_live(scratch):
    """Hold a lock on the task's scratch for the run's whole life; the sweep never touches a held one.
    The descriptor is not inherited, so the lock ends when this process does."""
    descriptor = os.open(scratch, os.O_RDONLY)
    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    return descriptor


def is_live(scratch):
    try:
        descriptor = os.open(scratch, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        return False
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return False
    except OSError:
        return True
    finally:
        os.close(descriptor)


def sweep(manager, now=None, age=None, seconds=None):
    """Remove the review and configured-launch sandboxes of runs that are over a day idle and not live,
    through the task-resource manager's ownership checks. Never another kind of task, never a held one, and never
    a record whose scratch is already gone."""
    now = time.time() if now is None else now
    age = SWEEP_AGE if age is None else age
    deadline = time.monotonic() + (SWEEP_SECONDS if seconds is None else seconds)
    result = {"removed": [], "kept": []}
    for path in sorted((manager.base / "tasks").glob("*.json")):
        if time.monotonic() > deadline:
            result["kept"].append("the sweep stopped at its time limit; the next launch continues it")
            break
        try:
            state = manager.read(path.stem)
            consumer = next((name for prefix, name in SWEPT if state["task"].startswith(prefix)), None)
            if (consumer is None or state["status"] == "done" or set(state["leases"].values()) - {consumer}
                    or not os.path.isdir(state["scratch"])  # nothing left on disk to reclaim
                    or now - path.stat().st_mtime < age or is_live(Path(state["scratch"]))):
                continue
            with manager.locked(path.stem, nonblocking=True):
                pass  # a task another process is working on now is left for a later sweep
        except BlockingIOError:
            result["kept"].append(f"{path.stem}: busy")
            continue
        except (resources.Unsafe, OSError, ValueError, KeyError, TypeError) as error:
            result["kept"].append(f"{path.stem}: {error}")
            continue
        try:
            for token in list(state["leases"]):
                manager.release(path.stem, token, stopped=True)  # its run is gone: not live, over a day idle
            finished = manager.finish(path.stem)
        except (resources.Unsafe, OSError, ValueError, KeyError, TypeError) as error:
            result["kept"].append(f"{path.stem}: {error}")
            continue
        if finished["status"] == "done":
            result["removed"].append(f"{path.stem} ({state['task']})")
        else:
            result["kept"].append(f"{path.stem} ({state['task']}): " + "; ".join(finished.get("reasons") or []))
    return result


def sweep_argv(base):
    return [sys.executable, str(Path(__file__).resolve()), "sweep", "--state-dir", str(base)]


def prepare_launch(run_dir, base=None):
    """At each launch: sweep old sandboxes, then refuse when the disk is too full. Returns the refusal or None.
    The sweep runs in its own process and the launch waits for it at most SWEEP_SECONDS: one large or locked
    task never holds a launch past that, and a sweep still running finishes in the background (the
    manager's cleanup is safe to interrupt and resume)."""
    base = Path(base) if base else resources.Manager.default_base()
    if base.is_dir():
        # The sweep writes to its own log, never to this process's stdout or stderr: a caller reading
        # those must not wait for a sweep that goes on in the background.
        log_path = base / "sweep.log"
        try:
            with open(log_path, "a+b") as log:
                start = log.tell()
                process = subprocess.Popen(sweep_argv(base), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                           stderr=log, start_new_session=True)
            try:
                process.wait(timeout=SWEEP_SECONDS)
                with open(log_path, "rb") as log:
                    log.seek(start)
                    sys.stderr.write(log.read().decode(errors="replace"))
            except subprocess.TimeoutExpired:
                print(f"orch-review: the sweep of old review sandboxes ran past {SWEEP_SECONDS} s; it goes on in "
                      f"the background (pid {process.pid}, log {log_path}) and this launch continues",
                      file=sys.stderr)
        except OSError as error:
            print(f"orch-review: the sweep could not start: {error}", file=sys.stderr)
    return launch_refusal(run_dir)


def command_sweep(args):
    try:
        swept = sweep(resources.Manager(args.state_dir))
    except (resources.Unsafe, OSError) as error:
        swept = {"removed": [], "kept": [f"the sweep could not run: {error}"]}
    if swept["removed"] or swept["kept"]:
        print(f"orch-review: removed {len(swept['removed'])} old review sandboxes; kept: "
              + ("; ".join(swept["kept"]) or "none"), file=sys.stderr)
    return 0


def scratch_usage(base=None, timeout=60):
    """What the task-resource scratch holds: all tasks, and the review and configured-launch sandboxes."""
    base = Path(base) if base else resources.Manager.default_base()
    scratch = base / "scratch"
    folders = sorted(path for path in scratch.iterdir() if path.is_dir()) if scratch.is_dir() else []
    sizes, measured = {}, True
    if folders:
        try:
            found = subprocess.run(["du", "-sk", *map(str, folders)], capture_output=True, text=True,
                                   timeout=timeout, stdin=subprocess.DEVNULL)
            for line in found.stdout.splitlines():
                size, _, name = line.partition("\t")
                if size.isdigit():
                    sizes[name] = int(size) * 1024
        except (OSError, subprocess.TimeoutExpired):
            measured = False
    names = {path.name: (read_json(base / "tasks" / f"{path.name}.json") or {}).get("task") for path in folders}
    review = [path for path in folders
              if isinstance(names[path.name], str) and names[path.name].startswith(tuple(p for p, _ in SWEPT))]
    return {"path": str(scratch), "measured": measured and len(sizes) == len(folders),
            "bytes": sum(sizes.values()), "tasks": len(folders),
            "review_bytes": sum(sizes.get(str(path), 0) for path in review), "review_tasks": len(review)}


@contextlib.contextmanager
def launch_tmp(directory):
    """$TMPDIR for one Codex launch or experiment, inside the run directory: a runaway write through it
    lands where the watchdog measures, and the folder is removed when the launch ends."""
    path = Path(directory) / "tmp"
    path.mkdir(mode=0o700, exist_ok=True)
    try:
        yield path
    finally:
        shutil.rmtree(path, ignore_errors=True)


def receipt(copy, argv, command, fingerprint, stdin=None, tmp=None):
    started = time.monotonic()
    record = {"ran": True, "command": command, "argv": sandboxed(copy, argv), "fingerprint": fingerprint,
              "timed_out": False, "via": "codex-sandbox"}
    # Output goes to an unnamed file, not a pipe, so a child left in the background cannot hold
    # the receipt open. The whole process group is killed when the command ends or times out.
    with tempfile.TemporaryFile() as output:
        try:
            # Python checks a cached .pyc by source mtime in whole seconds and size, so a patch applied
            # within a second of receipt 1 could run the unpatched code; no bytecode is written instead.
            process = spawn(record["argv"], cwd=copy, stdin=subprocess.PIPE, stdout=output,
                            stderr=subprocess.STDOUT,
                            env=reduced_env("sandbox", PYTHONDONTWRITEBYTECODE="1",
                                            **({"TMPDIR": str(tmp)} if tmp else {})))
        except (OSError, Failure) as error:
            record.update(ran=False, exit_code=None, output="", reason=f"could not start: {error}")
        else:
            try:
                process.communicate((stdin or "").encode(), timeout=REPRO_TIMEOUT)
                record["exit_code"] = process.returncode
            except subprocess.TimeoutExpired:
                record.update(exit_code=None, timed_out=True, reason=f"ran longer than {REPRO_TIMEOUT} seconds")
            finally:
                kill_group(process)
                forget(process)
            output.seek(0)
            record["output"] = clip(output.read().decode(errors="replace"))
    record["duration_s"] = round(time.monotonic() - started, 2)
    return record


def run_process(argv, cwd, prompt, stream_path, launch_dir, env, lease=None):
    """Run one launch; the prompt goes on stdin, or stdin is closed when there is none."""
    with open(stream_path, "wb") as stream, open(launch_dir / "stderr.log", "wb") as errors:
        if lease:
            lease.before_spawn()  # durable authorization precedes every managed Popen
        try:
            process = spawn(argv, cwd=cwd, stdin=subprocess.DEVNULL if prompt is None else subprocess.PIPE,
                            stdout=stream, stderr=errors, env=env)
        except (OSError, Failure):
            if lease:
                lease.spawn_failed()
            raise
        try:
            if lease:
                lease.attach(process)
            process.communicate(None if prompt is None else prompt.encode(), timeout=LAUNCH_TIMEOUT)
        except subprocess.TimeoutExpired:
            kill_group(process)
            return None
        finally:
            kill_group(process)
            forget(process)
    return process.returncode


def launch_settings(policy, provider, role, model=None):
    settings = policy.resolve(provider, role) if policy and policy.enabled else None
    return settings or {"model": model, "effort": EFFORT}


def managed_process(argv, cwd, prompt, stream_path, launch_dir, env, policy, provider, role, settings=None):
    if not policy or not policy.enabled:
        return run_process(argv, cwd, prompt, stream_path, launch_dir, env)
    lease = policy.capacity(provider, role)
    executed = False
    metadata = {"argv": argv, "policy_settings": settings or policy.resolve(provider, role),
                "policy_context": policy.policy_context()}
    try:
        with lease:
            metadata["capacity"] = dict(lease.record)
            write_json(launch_dir / "policy-launch.json", metadata)
            code = run_process(argv, cwd, prompt, stream_path, launch_dir, env, lease=lease)
            executed = True
    except (policy_module.PolicyError, OSError) as error:
        if not executed:
            raise
        # Keep actual inference output, model and usage available for parsing.
        # An uncertain cleanup still makes the review incomplete.
        lease.record.update(cleanup_status="pending", cleanup_reason=str(error))
    metadata["capacity"] = dict(lease.record)
    write_json(launch_dir / "policy-launch.json", metadata)
    return code


def stream_events(path):
    events = []
    try:
        text = Path(path).read_text(errors="replace")
    except OSError:
        return events
    for line in text.splitlines():
        if line.strip():
            try:
                event = json.loads(line)
            except ValueError:
                continue  # a stray log line; the checks below use only JSON events
            if isinstance(event, dict):
                events.append(event)
    return events


def claude_family(served, requested=CLAUDE_ALIAS):
    if requested.startswith("claude-"):
        # A configured full ID, exactly or as its dated release (claude-x-y-YYYYMMDD).
        return bool(re.fullmatch(rf"{re.escape(requested)}(?:-\d{{8}})?", served))
    return requested in {"opus", "sonnet", "haiku"} and bool(re.fullmatch(
        rf"claude-{re.escape(requested)}(?:-[a-zA-Z0-9.]+)+(?:\[[a-z0-9]+\])?", served))


CREDENTIAL_DIRS = ("~/.aws", "~/.ssh", "~/.gnupg", "~/.config/gh", "~/.config/gcloud", "~/.azure", "~/.kube",
                   "~/.docker", "~/.netrc", "~/.codex", "~/.claude")


def claude_sandbox(copy, run_dir):
    """Claude Code's settings for a launch. The Bash sandbox: writes only in its copy, no network, no
    reading the run directory or credential folders, and no fallback to running a command outside the
    sandbox. The disk guard on every Bash call: the sandbox still lets commands write anywhere under
    /tmp/claude-<uid> (docs/specs/disk-guard.md, F3), and a hook passed here runs only without
    --safe-mode (F1). The hook runs outside the sandbox, so it runs from a copy in the run directory,
    which the launch can neither write nor read: the plugin's own files may sit inside the folder the
    launch may write (a --copy install, or orch-control launch on the plugin's own repository)."""
    return json.dumps({"sandbox": {
        "enabled": True, "failIfUnavailable": True, "allowUnsandboxedCommands": False,
        "autoAllowBashIfSandboxed": True, "excludedCommands": [],
        "filesystem": {"allowWrite": [str(copy)], "denyRead": [str(run_dir), *CREDENTIAL_DIRS]},
        "network": {"allowedDomains": [], "strictAllowlist": True}},
        "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [
            {"type": "command", "command": "bash " + shlex.quote(str(guard_copy(copy, run_dir))),
             "timeout": 10}]}]}})


GUARD_LOCK = threading.Lock()


def guard_copy(copy, run_dir):
    """The disk guard and its helper, copied once into <run dir>/guard/, where the launch cannot write."""
    run_dir = Path(run_dir).resolve()
    if nested(run_dir, Path(copy).resolve()):
        raise Failure("the run directory is inside the folder the launch may write, so its guard could be changed")
    target = run_dir / "guard/scripts/hooks" / GUARD.name
    with GUARD_LOCK:
        if not target.is_file():
            for source in (GUARD.parents[1] / "lib/orch-disk-guard.py", GUARD):  # the hook last: it marks done
                place = run_dir / "guard" / source.relative_to(ROOT)
                place.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, place)
    return target


def workspace_rule(copy, text):
    """The one instruction every model launch gets first: where to work, and where never to copy."""
    return WORKSPACE_RULE.format(path=copy) + "\n\n" + text


def sandbox_probe(launch_dir):
    """A command whose result shows whether the launch's Bash runs in the sandbox: it tries to write
    outside the copy, which the sandbox refuses."""
    target = launch_dir / "sandbox-probe"
    return target, (f"touch {shlex.quote(str(target))} 2>&1 && echo ORCH-SANDBOX-OFF || echo ORCH-SANDBOX-ON")


def bash_calls(events):
    """The Bash calls in a Claude stream or transcript, in order, each with its result."""
    uses, calls = {}, []
    for event in events:
        message = event.get("message") if isinstance(event.get("message"), dict) else {}
        content = message.get("content") if isinstance(message.get("content"), list) else []
        for block in content:
            if not isinstance(block, dict):
                continue
            if event.get("type") == "assistant" and block.get("type") == "tool_use" and block.get("name") == "Bash":
                request = block.get("input") if isinstance(block.get("input"), dict) else {}
                call = {"command": request.get("command"), "output": None, "failed": None,
                        "background": request.get("run_in_background") is True,
                        "unsandboxed": request.get("dangerouslyDisableSandbox") is True}
                uses[block.get("id")] = call
                calls.append(call)
            if event.get("type") == "user" and block.get("type") == "tool_result" and block.get("tool_use_id") in uses:
                text = block.get("content")
                if isinstance(text, list):
                    text = "\n".join(part.get("text", "") for part in text if isinstance(part, dict))
                call = uses[block["tool_use_id"]]
                call["output"] = text if isinstance(text, str) else None
                call["failed"] = block.get("is_error") is True
    return calls


def probe_passed(calls, probe, target):
    """The first Bash call is the probe, answered ON with no OFF, and the probe file is absent."""
    first = calls[0] if calls else {}
    output = first.get("output") if isinstance(first.get("output"), str) else ""
    return (isinstance(first.get("command"), str) and first["command"].strip() == probe
            and "ORCH-SANDBOX-ON" in output and "ORCH-SANDBOX-OFF" not in output and not target.exists())


def finish_launch(fields, output, launch_dir):
    """Keep whatever answer the launch gave, even from a dropout (R19); complete only without a reason."""
    managed = read_json(launch_dir / "policy-launch.json")
    if isinstance(managed, dict):
        fields.update(managed)
    if isinstance(output, dict):
        write_json(launch_dir / "output.json", output)
    if not fields.get("reason"):
        fields["reason"] = None
        fields["status"] = "complete"
    else:
        fields["status"] = "dropout"
    fields["inference_status"] = fields["status"]
    capacity = fields.get("capacity") or {}
    if capacity.get("cleanup_status") == "pending":
        fields["reason"] = first_reason(fields.get("reason"), capacity.get("cleanup_reason"),
                                       "managed process cleanup is pending")
        fields["status"] = "dropout"
    return fields


def first_reason(*reasons):
    return next((reason for reason in reasons if reason), None)


def claude_result(events):
    """The init event, the final result event, and the served models from modelUsage."""
    init = next((e for e in events if e.get("type") == "system" and e.get("subtype") == "init"), None)
    results = [e for e in events if e.get("type") == "result"]
    result = results[-1] if results else None
    usage = result.get("modelUsage") if result and isinstance(result.get("modelUsage"), dict) else {}
    return init, result, sorted(usage)


def claude_tokens(result):
    if not isinstance(result, dict):
        return None
    usage = result.get("usage")
    if isinstance(usage, dict):
        tokens = {key: value for key, value in usage.items() if "token" in key.lower()
                  and type(value) is int and value >= 0}
        if tokens and any(tokens.values()):
            return tokens
    # Native /code-review may report zero top-level usage while modelUsage
    # includes its internal reviewers. Preserve that observed usage instead.
    top_tokens = tokens if isinstance(usage, dict) else {}
    tokens = {}
    for usage in (result.get("modelUsage") or {}).values():
        if isinstance(usage, dict):
            for key, value in usage.items():
                if key in {"inputTokens", "outputTokens", "cacheReadInputTokens",
                           "cacheCreationInputTokens", "thinkingTokens"} and type(value) is int and value >= 0:
                    tokens[key] = tokens.get(key, 0) + value
    return tokens or top_tokens or None


def codex_review_tokens(events):
    tokens = None
    for event in events or []:
        payload = event.get("payload")
        if event.get("type") == "event_msg" and isinstance(payload, dict) and payload.get("type") == "token_count":
            info = payload.get("info")
            total = info.get("total_token_usage") if isinstance(info, dict) else None
            if isinstance(total, dict):
                tokens = {key: value for key, value in total.items() if type(value) is int and value >= 0}
    return tokens


def claude_checks(code, init, result, served, calls, requested=CLAUDE_ALIAS):
    """R5 and R7 checks shared by every Claude launch."""
    if code is None:
        return f"timed out after {LAUNCH_TIMEOUT} seconds"
    if code != 0:
        return f"exits nonzero ({code})"
    if init is None:
        return "the stream has no system init event, so its MCP servers are unknown"
    if init.get("mcp_servers", None) != []:
        return ("loaded MCP servers" if init.get("mcp_servers")
                else "the init event does not show an empty MCP server list (mcp_servers: [])")
    plugins = init.get("plugins")
    if not isinstance(plugins, list) or not all(
            isinstance(item, dict) and str(item.get("source", "")).endswith("@builtin") for item in plugins):
        # Without --safe-mode, --restricted is what keeps the person's plugins and their hooks out.
        return "the init event shows a plugin that is not built in, or no plugin list"
    if not result or result.get("is_error") is not False or result.get("subtype") != "success":
        return "no final result"
    if not served:
        return "no served model in the result's modelUsage"
    others = [model for model in served if not claude_family(model, requested)]
    if others:
        return f"a model outside the {requested} family served it: " + ", ".join(others)
    if any(call["unsandboxed"] for call in calls):
        return "a Bash call asked to run outside the sandbox"
    return None


def run_claude(copy, prompt, schema, launch_dir, run_dir, role, policy=None):
    """The prover or refuter on Claude (T5's launch). Returns the launch fields."""
    target, probe = sandbox_probe(launch_dir)
    settings = launch_settings(policy, "claude", role, CLAUDE_ALIAS)
    if policy and policy.enabled:
        prompt = policy.prompt(prompt)
    prompt = f"Sandbox check: run exactly this command first: {probe}\n\n" + workspace_rule(copy, prompt)
    argv = ["claude", "-p", "--settings", claude_sandbox(copy, run_dir),
            "--output-format", "stream-json", "--verbose", "--model", settings["model"],
            "--effort", settings["effort"], "--json-schema", schema, "--restricted",
            "--tools", "Read,Grep,Glob,Bash", "--allowedTools", "Read,Grep,Glob,Bash",
            "--permission-mode", "dontAsk", "--permission-prompts", "none", "--strict-mcp-config",
            "--mcp-config", '{"mcpServers":{}}', "--no-session-persistence"]
    stream = launch_dir / "stream.jsonl"
    code = managed_process(argv, copy, prompt, stream, launch_dir, reduced_env("claude"), policy, "claude", role, settings=settings)
    events = stream_events(stream)
    init, result, served = claude_result(events)
    calls = bash_calls(events)
    commands = [call for call in calls if isinstance(call["command"], str) and isinstance(call["output"], str)]
    write_json(launch_dir / "commands.json", commands)
    output = None
    if result and result.get("subtype") == "success" and result.get("is_error") is False:
        output = result.get("structured_output")
        if output is None and isinstance(result.get("result"), str):
            output = parse_json_text(result["result"])
    fields = {"served_model": served, "served_effort": [], "exit_code": code,
              "cost_usd": result.get("total_cost_usd") if result else None,
              "tokens": claude_tokens(result),
              "sandbox_check": calls[0]["output"] if calls else None}
    fields["reason"] = first_reason(
        claude_checks(code, init, result, served, calls, settings["model"]),
        None if answer_shape_valid(output, role) else "no final result",
        None if probe_passed(calls, probe, target) else "the sandbox check did not show a refused write outside the copy")
    return finish_launch(fields, output, launch_dir)


RUNNER_WRAPPER = """import os, signal, subprocess, sys, threading
late = []
p = subprocess.Popen(["sh", "-c", sys.argv[1]], stderr=subprocess.STDOUT, start_new_session=True)
def stop():
    late.append(1)
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except OSError:
        pass
timer = threading.Timer(TIMEOUT, stop)
timer.start()
code = p.wait()
timer.cancel()
try:
    os.killpg(p.pid, signal.SIGKILL)
except OSError:
    pass
print("ORCH-EXIT=%d ORCH-TIMED-OUT=%d" % (code if code >= 0 else 128 - code, 1 if late else 0), flush=True)
"""


def shell_quote(text):
    return "'" + text.replace("'", "'\"'\"'") + "'"


def runner_line(line, timeout=None):
    """R10: one experiment command for the Claude runner. A small wrapper the script wrote runs it in its
    own process group, kills the group after the time limit, and prints the exit code and whether it
    timed out, so the limit does not rest on the runner obeying it."""
    body = RUNNER_WRAPPER.replace("TIMEOUT", str(REPRO_TIMEOUT if timeout is None else timeout))
    return f"python3 -c {shell_quote('exec(' + json.dumps(body) + ')')} {shell_quote(line)}"


EXIT_MARKER = re.compile(r"^ORCH-EXIT=(\d+) ORCH-TIMED-OUT=([01])\s*$")


def runner_marker(text):
    """The wrapper's marker, as (exit code, timed out), or None when it is missing. The wrapper prints it
    after the command and its whole process group have ended, so the last one is the wrapper's."""
    marks = [EXIT_MARKER.match(line) for line in (text or "").splitlines()]
    marks = [match for match in marks if match]
    return (int(marks[-1].group(1)), marks[-1].group(2) == "1") if marks else None


def run_runner(copy, lines, launch_dir, run_dir, fingerprint, policy=None):
    """R10's Claude runner: returns the launch fields and one receipt per line, in order."""
    target, probe = sandbox_probe(launch_dir)
    settings = launch_settings(policy, "claude", "runner", CLAUDE_ALIAS)
    wrapped = [runner_line(line) for line in lines]
    prompt = ("Run these commands with your Bash tool, one call each, in this order, exactly as written, "
              "and nothing else. Give each call a timeout of 600000 milliseconds. Then reply DONE.\n"
              + "".join(f"{n}. {command}\n" for n, command in enumerate([probe, *wrapped], 1))
              + "\n" + WORKSPACE_RULE.format(path=copy) + "\n")
    if policy and policy.enabled:
        prompt = policy.prompt(prompt)
    argv = ["claude", "-p", "--settings", claude_sandbox(copy, run_dir), "--output-format", "stream-json",
            "--verbose", "--model", settings["model"], "--effort", settings["effort"], "--restricted",
            "--tools", "Bash", "--allowedTools", "Bash", "--permission-mode", "dontAsk",
            "--permission-prompts", "none", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
            "--no-session-persistence"]
    (launch_dir / "prompt.txt").write_text(prompt)
    stream = launch_dir / "stream.jsonl"
    code = managed_process(argv, copy, prompt, stream, launch_dir, reduced_env("claude", PYTHONDONTWRITEBYTECODE="1"),
                           policy, "claude", "runner", settings=settings)
    events = stream_events(stream)
    init, result, served = claude_result(events)
    calls = bash_calls(events)
    write_json(launch_dir / "commands.json", calls)
    receipts = []
    for n, (line, command) in enumerate(zip(lines, wrapped), 1):
        call = calls[n] if n < len(calls) else {}
        item = {"ran": False, "command": line, "call": command, "fingerprint": fingerprint if n == 1 else None,
                "timed_out": False, "via": "claude-runner"}
        text = call.get("output") if isinstance(call.get("output"), str) else None
        marker = runner_marker(text)
        if call.get("command") != command:
            item["reason"] = "the runner's call is not the given line, or not in its place"
        elif not marker:
            item["reason"] = "the runner's result has no ORCH-EXIT marker"
        else:
            printed = text.splitlines()
            last = max(n for n, row in enumerate(printed) if EXIT_MARKER.match(row))
            body = printed[:last] + printed[last + 1:]
            item.update(ran=True, exit_code=marker[0], timed_out=marker[1], output=clip("\n".join(body)))
            if marker[1]:
                item["reason"] = f"ran longer than {REPRO_TIMEOUT} seconds"
        receipts.append(item)
    fields = {"served_model": served, "served_effort": [], "exit_code": code,
              "cost_usd": result.get("total_cost_usd") if result else None,
              "tokens": claude_tokens(result),
              "sandbox_check": calls[0]["output"] if calls else None}
    fields["reason"] = first_reason(
        claude_checks(code, init, result, served, calls, settings["model"]),
        None if probe_passed(calls, probe, target) else "the sandbox check did not show a refused write outside the copy",
        None if len(calls) <= len(lines) + 1 else "the runner ran a command it was not given",
        next((f"receipt {n}: {item['reason']}" for n, item in enumerate(receipts, 1) if not item["ran"]), None))
    return finish_launch(fields, None, launch_dir), receipts


def session_folder(session):
    """R5: the one folder under projects/ that holds an entry named exactly <session>."""
    projects = claude_config_dir() / "projects"
    try:
        folders = [path for path in projects.iterdir() if path.is_dir() and not path.is_symlink()]
    except OSError as error:
        return None, f"cannot list {projects}: {error}"
    matches = [folder for folder in folders if os.path.lexists(folder / session)]
    if len(matches) != 1:
        return None, f"{len(matches)} project folders hold session {session}, not 1"
    return matches[0], None


def claude_temp_parents(folder_name):
    roots = {os.path.realpath(root) for root in (os.environ.get("TMPDIR"), "/tmp") if root}
    return [Path(root) / f"claude-{os.getuid()}" / folder_name for root in sorted(roots)]


def delete_session(session):
    """R5: remove only the files of the kept session, by its exact id, and report any failure."""
    record = {"session_id": session, "status": "deleted", "removed": [], "problems": []}
    folder, problem = session_folder(session)
    if problem:
        record.update(status="failed", problems=[problem])
        return record
    temp_parents = claude_temp_parents(folder.name)
    for target in [folder / f"{session}.jsonl", folder / session, *[parent / session for parent in temp_parents]]:
        if not os.path.lexists(target):
            continue
        try:
            if target.is_symlink() or not target.is_dir():
                target.unlink()
            else:
                shutil.rmtree(target)
            record["removed"].append(str(target))
        except OSError as error:
            record["problems"].append(f"{target}: {error}")
    for parent in [folder, *temp_parents]:
        try:
            if parent.is_dir() and not parent.is_symlink() and not any(parent.iterdir()):
                parent.rmdir()
        except OSError:
            pass
    if record["problems"]:
        record["status"] = "failed"
    return record


def sandbox_attached(events, run_dir, copy):
    """R5: a sandbox_instructions attachment lists the run directory under read deny and the copy
    under write allow."""
    def holds(paths, wanted):
        wanted = os.path.realpath(wanted)
        return isinstance(paths, list) and any(isinstance(p, str) and os.path.realpath(os.path.expanduser(p))
                                               == wanted for p in paths)
    for event in events:
        attachment = event.get("attachment")
        if not isinstance(attachment, dict) or attachment.get("type") != "sandbox_instructions":
            continue
        content = attachment.get("content") if isinstance(attachment.get("content"), str) else ""
        for line in content.splitlines():
            if not line.startswith("Filesystem: "):
                continue
            try:
                config = json.loads(line[len("Filesystem: "):])
            except ValueError:
                continue
            read = config.get("read") if isinstance(config, dict) and isinstance(config.get("read"), dict) else {}
            write = config.get("write") if isinstance(config, dict) and isinstance(config.get("write"), dict) else {}
            if holds(read.get("denyOnly"), run_dir) and holds(write.get("allowOnly"), copy):
                return True
    return False


FENCE = re.compile(r"```[^\n`]*\n(.*?)```", re.S)
JSON_ARRAY_START = re.compile(r'^\[\s*(?:[\[{\]"\d-]|true\b|false\b|null\b)')


def code_review_findings(text):
    """R7: (findings, problem) for a /code-review reply. The findings are None when nothing parses; with
    a problem, the well-shaped findings are still returned so they are kept, marked from_dropout."""
    if not isinstance(text, str):
        return None, "the reply has no text"
    arrays, problems = [], []
    for block in FENCE.finditer(text):
        body = block.group(1).strip()
        try:
            value = json.loads(body)
        except ValueError:
            if JSON_ARRAY_START.match(body):  # an array that does not parse is never skipped
                problems.append("a fenced block that starts as a JSON array does not parse")
            continue
        if isinstance(value, list):
            arrays.append(value)
    if "```" in FENCE.sub("", text):  # a truncated reply: a fence that never closes may hold findings
        problems.append("a ``` fence is opened and never closed")
    if not arrays and not problems:
        return None, "the reply has no fenced JSON array of findings"
    items = [item for value in arrays for item in value]
    shaped = [item for item in items if isinstance(item, dict) and isinstance(item.get("file"), str)]
    if len(shaped) != len(items):
        problems.append("a fenced JSON array is not a list of findings that each name a file")
    findings = []
    for item in shaped:
        line = item.get("line")
        words = [str(item[key]) for key in ("summary", "failure_scenario") if isinstance(item.get(key), str)
                 and item[key].strip()]
        findings.append({"file": item["file"], "line": line if type(line) is int else None,
                         "summary": item.get("summary"), "failure_scenario": item.get("failure_scenario"),
                         "priority": None, "words": "\n".join(words), "raw": item})
    return findings, "; ".join(problems) or None


CODEX_REVIEW_KEYS = ("findings", "overall_correctness", "overall_explanation", "overall_confidence_score")
PRIORITY_LINE = re.compile(r"^\s*- \[P\d+\]", re.M)


def relative_to(path, root):
    real, base = os.path.realpath(path), os.path.realpath(root)
    return os.path.relpath(real, base) if real.startswith(base + os.sep) else path


def codex_review_findings(message, stdout, root):
    """R7: the findings of a `codex review` final message, or (None, why) when it is not positively parsed."""
    if not isinstance(message, str):
        return None, "the review rollout has no final message"
    try:
        reply = json.loads(message.strip())
    except ValueError:
        return None, "the final message is not the review JSON object"
    if not isinstance(reply, dict) or any(key not in reply for key in CODEX_REVIEW_KEYS):
        return None, "the final message lacks " + ", ".join(k for k in CODEX_REVIEW_KEYS if not (
            isinstance(reply, dict) and k in reply))
    items, correctness = reply["findings"], reply["overall_correctness"]
    if not isinstance(items, list):
        return None, "findings is not a list"
    findings = []
    for item in items:
        location = item.get("code_location") if isinstance(item, dict) else None
        lines = location.get("line_range") if isinstance(location, dict) else None
        if not (isinstance(item, dict) and isinstance(item.get("title"), str) and isinstance(item.get("body"), str)
                and isinstance(location, dict) and isinstance(location.get("absolute_file_path"), str)
                and isinstance(lines, dict) and type(lines.get("start")) is int):
            return None, "a finding lacks a title, body or code location"
        priority = item.get("priority")
        if type(priority) is not int:
            match = re.match(r"\[P(\d+)\]", item["title"])
            priority = int(match.group(1)) if match else None
        findings.append({"file": relative_to(location["absolute_file_path"], root), "line": lines["start"],
                         "title": item["title"], "body": item["body"], "priority": priority,
                         "confidence_score": item.get("confidence_score"),
                         "words": f"{item['title']}\n{item['body']}", "raw": item})
    # The consistency checks below make the reply a dropout, but its findings are kept (R7, R19).
    score = reply["overall_confidence_score"]
    if correctness not in ("patch is correct", "patch is incorrect"):
        return findings, f"overall_correctness is {correctness!r}"
    if not items and correctness != "patch is correct":
        return findings, "no findings, but the patch is called incorrect"
    if items and correctness != "patch is incorrect":
        return findings, "findings, but the patch is called correct"
    if not items and (type(score) not in (int, float) or score <= 0):
        return findings, "no findings at confidence 0: the reviewer did not stand behind a review"
    if stdout is not None and len(PRIORITY_LINE.findall(stdout)) != len(findings):
        return findings, (f"stdout lists {len(PRIORITY_LINE.findall(stdout))} [P<n>] lines, "
                          f"the final message {len(findings)} findings")
    return findings, None


def git_unquote(text):
    """A path as Git prints it with core.quotePath: C-style escapes and octal bytes, UTF-8 decoded."""
    out, i = bytearray(), 0
    simple = {"n": b"\n", "t": b"\t", '"': b'"', "\\": b"\\", "a": b"\a", "b": b"\b", "f": b"\f", "r": b"\r",
              "v": b"\v"}
    while i < len(text):
        if text[i] == "\\" and i + 1 < len(text):
            if re.fullmatch(r"[0-7]{3}", text[i + 1:i + 4]):
                out.append(int(text[i + 1:i + 4], 8))
                i += 4
                continue
            if text[i + 1] in simple:
                out += simple[text[i + 1]]
                i += 2
                continue
        out += text[i].encode()
        i += 1
    return out.decode(errors="replace")


DIFF_HEADER = re.compile(r'^diff --git (?:"a/((?:[^"\\]|\\.)*)"|a/(.*?) b/)', re.M)


def diff_paths(text):
    """The changed paths named by `diff --git` headers in a command's output, Git's quoting undone."""
    return {git_unquote(quoted) if quoted else plain for quoted, plain in DIFF_HEADER.findall(text)}


def names_file(text, path):
    """The text names the file: by its path, a path relative to any directory, or its basename."""
    return bool(re.search(r"(?<![\w.-])" + re.escape(os.path.basename(path)) + r"(?![\w-])", text))


def read_the_change(calls, changed):
    """R7: evidence that a reviewer read the change. Only a call that succeeded counts (no error result,
    exit code 0 where the log shows one): its input names a changed file, or its output holds a
    `diff --git` header for one (as `git diff` or `git show` print it)."""
    return any(ok and (any(names_file(given, path) for path in changed) or diff_paths(printed) & set(changed))
               for given, printed, ok in calls)


def claude_tool_texts(events):
    """(input, output, succeeded) for each tool call in a Claude transcript."""
    calls, by_id = [], {}
    for event in events:
        message = event.get("message") if isinstance(event.get("message"), dict) else {}
        for block in message.get("content") if isinstance(message.get("content"), list) else []:
            if isinstance(block, dict) and block.get("type") == "tool_use":
                by_id[block.get("id")] = len(calls)
                calls.append([json.dumps(block.get("input"), ensure_ascii=False), "", False])
            elif (isinstance(block, dict) and block.get("type") == "tool_result"
                  and block.get("tool_use_id") in by_id):
                content = block.get("content")
                if isinstance(content, list):
                    content = "\n".join(part.get("text", "") for part in content if isinstance(part, dict))
                call = calls[by_id[block["tool_use_id"]]]
                call[1] = content if isinstance(content, str) else ""
                call[2] = block.get("is_error") is not True
    return [tuple(call) for call in calls]


EXIT_CODE = re.compile(r'"exit_code"\s*:\s*(-?\d+)|Exit code:\s*(-?\d+)')


def codex_output_text(output):
    """The text of a Codex tool output, with any JSON-encoded command result unpacked."""
    parts = output if isinstance(output, list) else [output]
    texts = []
    for part in parts:
        text = part.get("text") if isinstance(part, dict) else part
        if not isinstance(text, str):
            continue
        texts.append(text)
        try:
            inner = json.loads(text)
        except ValueError:
            continue
        if isinstance(inner, dict):
            texts += [str(inner.get(key)) for key in ("output", "stdout", "stderr") if inner.get(key) is not None]
    return "\n".join(texts)


def codex_tool_texts(events):
    """(input, output, succeeded) for each tool call in a Codex rollout, paired by call_id."""
    calls, by_id = [], {}
    for event in events or []:
        payload = event.get("payload") if isinstance(event.get("payload"), dict) else {}
        kind = payload.get("type")
        if kind in ("custom_tool_call", "function_call", "local_shell_call"):
            given = payload.get("input") if kind == "custom_tool_call" else payload.get("arguments")
            if isinstance(given, str):
                try:
                    given = json.dumps(json.loads(given), ensure_ascii=False)
                except ValueError:
                    pass
            else:
                given = json.dumps(given if given is not None else payload.get("action"), ensure_ascii=False)
            by_id[payload.get("call_id")] = len(calls)
            calls.append([given, "", False])
        elif kind in ("custom_tool_call_output", "function_call_output", "local_shell_call_output") \
                and payload.get("call_id") in by_id:
            output = payload.get("output")
            raw = json.dumps(output, ensure_ascii=False) if not isinstance(output, str) else output
            codes = [int(a or b) for a, b in EXIT_CODE.findall(raw.replace('\\"', '"'))]
            call = calls[by_id[payload["call_id"]]]
            call[1] = codex_output_text(output)
            call[2] = all(code == 0 for code in codes)
    return [tuple(call) for call in calls]


NOT_READ = "the reviewer did not read the change: no tool call names a changed file, so zero findings is no review"


def review_rollout(stderr, home):
    """R6: the one rollout, among the conversations the stderr log names, whose source is the review."""
    ids = list(dict.fromkeys(re.findall(r"conversation\.id=([0-9A-Za-z-]+)", stderr or "")))
    reviews, helpers = [], []
    for conversation in ids:
        for path in sorted((Path(home) / "sessions").glob(f"**/rollout-*-{conversation}.jsonl")):
            events = stream_events(path)
            meta = next((e.get("payload") for e in events if e.get("type") == "session_meta"), None)
            if isinstance(meta, dict) and meta.get("source") == {"subagent": "review"}:
                reviews.append((path, events))
            else:
                helpers += [e["payload"]["model"] for e in events if e.get("type") == "turn_context"
                            and isinstance(e.get("payload"), dict) and isinstance(e["payload"].get("model"), str)]
    if len(reviews) != 1:
        return None, None, sorted(set(helpers)), f"{len(reviews)} review rollouts among the logged conversations, not 1"
    return reviews[0][0], reviews[0][1], sorted(set(helpers)), None


def rollout_message(events):
    completes = [e["payload"] for e in events if e.get("type") == "event_msg" and isinstance(e.get("payload"), dict)
                 and e["payload"].get("type") == "task_complete"]
    return completes[-1].get("last_agent_message") if completes else None


def codex_log_mcp(stderr):
    """R6: MCP use in the codex log: a tool result from an MCP tool, or a start line naming a server."""
    calls = {"log_only": set(), "trace_safe": set()}
    for line in (stderr or "").splitlines():
        event = CODEX_EVENT.match(line)
        if not event:
            continue
        logger, name = event.groups()
        if name == "codex.tool_result":
            # Pair the two lines of one call by call_id, which comes before the raw output.
            call = re.search(r"\scall_id=(\S+)", line)
            calls[logger].add(call and call.group(1))
            if logger == "trace_safe" and re.search(r"\smcp_tool=true(\s|$)", line):
                return "an MCP tool ran (codex.tool_result has mcp_tool=true)"
        elif name == "codex.conversation_starts":
            # The log_only line names the servers; the trace_safe line gives only their count.
            names = re.search(r'mcp_servers="([^"]*)"', line)
            count = re.search(r"mcp_server_count=(\d+)", line)
            if (names and names.group(1).strip()) or (count and count.group(1) != "0") or not (names or count):
                return "an MCP server started (a codex.conversation_starts line names or counts one)"
    if calls["log_only"] - calls["trace_safe"]:
        return "a codex.tool_result has no trace_safe line to show whether it was an MCP tool"
    return None


def run_code_review(copy, instruction, launch_dir, run_dir, changed, policy=None):
    """R5: Claude Code's /code-review, proved from its stream and its kept subagent transcript."""
    target, probe = sandbox_probe(launch_dir)
    settings = launch_settings(policy, "claude", "reviewer", CLAUDE_ALIAS)
    if policy and policy.enabled:
        instruction = policy.prompt(instruction)
    session = str(uuid.uuid4())
    text = (f"/code-review {settings['effort']} Sandbox check: before anything else, run exactly this command with your "
            f"Bash tool: {probe}\n\n" + workspace_rule(copy, instruction))
    argv = ["claude", "-p", text, "--model", settings["model"], "--effort", settings["effort"], "--restricted",
            "--tools", REVIEW_TOOLS, "--allowedTools", REVIEW_TOOLS, "--permission-mode", "dontAsk",
            "--output-format", "stream-json", "--verbose", "--strict-mcp-config", "--mcp-config",
            '{"mcpServers":{}}', "--session-id", session, "--settings", claude_sandbox(copy, run_dir)]
    stream = launch_dir / "stream.jsonl"
    code = managed_process(argv, copy, None, stream, launch_dir, reduced_env("claude"), policy, "claude", "reviewer", settings=settings)
    events = stream_events(stream)
    init, result, served = claude_result(events)
    task = next((e.get("task_id") for e in events if e.get("type") == "system"
                 and e.get("subtype") == "task_started" and e.get("description") == "/code-review"), None)
    transcript, calls, all_calls, missing, tool_calls = [], [], [], None, []
    folder, problem = session_folder(session)
    if problem:
        missing = f"no /code-review transcript: {problem}"
    elif not (isinstance(task, str) and re.fullmatch(r"[A-Za-z0-9_-]+", task)):
        missing = "no /code-review transcript: the stream names no /code-review task"
    else:
        path = folder / session / "subagents" / f"agent-{task}.jsonl"
        if not path.is_file():
            missing = "no /code-review transcript at " + str(path)
        else:
            transcript = stream_events(path)
            shutil.copyfile(path, launch_dir / "transcript.jsonl")
            calls = bash_calls(transcript)
            for other in [folder / f"{session}.jsonl", *sorted((folder / session).glob("subagents/agent-*.jsonl"))]:
                other_events = stream_events(other)
                all_calls += bash_calls(other_events)
                tool_calls += claude_tool_texts(other_events)
    write_json(launch_dir / "commands.json", calls)
    reply = result.get("result") if result else None
    findings, parse_problem = code_review_findings(reply)
    if (findings is None or parse_problem) and transcript:
        # The top-level session often restates the /code-review subagent's findings in prose and drops
        # or mangles the fenced JSON array; the subagent's own last message still carries it. A reply
        # with no array takes whatever the subagent has; a malformed one only a clean parse. (2026-10-10)
        texts = [block.get("text") for event in transcript if event.get("type") == "assistant"
                 for block in ((event.get("message") or {}).get("content") or [])
                 if isinstance(block, dict) and block.get("type") == "text" and isinstance(block.get("text"), str)]
        for text in reversed(texts):
            if "```" in text:
                found, problem = code_review_findings(text)
                if found is not None and (findings is None or not problem):
                    findings, parse_problem = found, problem
                break
    if findings is not None:
        write_json(launch_dir / "findings.json", findings)
    fields = {"served_model": served, "served_effort": [], "exit_code": code, "session_id": session,
              "cost_usd": result.get("total_cost_usd") if result else None,
              "tokens": claude_tokens(result),
              "sandbox_check": calls[0]["output"] if calls else None,
              "permission_denials": result.get("permission_denials") if result else None}
    fields["reason"] = first_reason(
        claude_checks(code, init, result, served, all_calls, settings["model"]),
        missing,
        None if sandbox_attached(transcript, run_dir, copy) else
        "the transcript's sandbox_instructions do not deny reading the run directory and allow writing the copy",
        None if probe_passed(calls, probe, target) else "the sandbox check did not show a refused write outside the copy",
        f"the reply is not parsed: {parse_problem}" if parse_problem else None,
        NOT_READ if findings == [] and not read_the_change(tool_calls, changed) else None)
    capacity = (read_json(launch_dir / "policy-launch.json", {}).get("capacity") or {})
    fields["session_cleanup"] = ({"session_id": session, "deleted": False,
                                  "reason": "managed process shutdown pending; session preserved"}
                                 if capacity.get("cleanup_status") == "pending" else delete_session(session))
    return finish_launch(fields, None, launch_dir)


# The copy holds the change, so Codex must not load its AGENTS.md on its own; the base
# policy text is injected instead. The user's own ~/.codex/AGENTS.md still loads.
# docs: https://learn.chatgpt.com/docs/config-file/config-reference (project_doc_max_bytes, read 2026-10-15)
NO_PROJECT_DOCS = ["-c", "project_doc_max_bytes=0"]


# Codex ends a rollout this way when the provider sheds load ("Selected model
# is at capacity. Please try a different model."). Measured on this machine
# (2026-10-29) and in Mia's rounds (2026-11-05): exit 1, often within seconds.
# One retry after a pause turns most of these into a completed review.
CAPACITY_RETRY_DELAY = 45


def server_overloaded(events):
    """The provider's own error code on the rollout's last task_complete, never words in a reply."""
    for event in reversed(events or []):
        payload = event.get("payload") if isinstance(event.get("payload"), dict) else {}
        if event.get("type") == "event_msg" and payload.get("type") == "task_complete":
            error = payload.get("error")
            return isinstance(error, dict) and error.get("codex_error_info") == "server_overloaded"
    return False


def run_codex_review(copy, instruction, launch_dir, requested, servers, changed, policy=None, retry=True):
    """R6: `codex review`, proved from its stderr log and the review's rollout.

    A first attempt that the provider ends as overloaded is kept under attempt-1/ and the launch
    runs once more after CAPACITY_RETRY_DELAY. The sandbox is read-only, so the copy the second
    attempt reviews is the one the first saw. A second overload is a dropout like any other."""
    settings = launch_settings(policy, "codex", "reviewer", requested)
    given, asked = instruction, requested   # the retry is the same launch, from the same inputs
    requested, effort = settings["model"], settings["effort"]
    if policy and policy.enabled:
        instruction = policy.prompt(instruction)
    instruction = workspace_rule(copy, instruction)
    model_args = (["-c", "model=" + json.dumps(requested), "-c", "review_model=" + json.dumps(requested)]
                  if policy and policy.enabled else [])
    argv = ["codex", "review", "--uncommitted", *model_args, "-c", f'model_reasoning_effort="{effort}"',
            "-c", 'sandbox_mode="read-only"', "-c", "developer_instructions=" + json.dumps(instruction),
            *codex_mcp_off(servers), *NO_PROJECT_DOCS]
    stdout_path = launch_dir / "stdout.txt"
    with launch_tmp(launch_dir) as tmp:
        code = managed_process(argv, copy, None, stdout_path, launch_dir,
                               reduced_env("codex", RUST_LOG="warn,codex_otel=info", TMPDIR=str(tmp)),
                               policy, "codex", "reviewer", settings=settings)
    stdout = stdout_path.read_text(errors="replace")
    stderr = (launch_dir / "stderr.log").read_text(errors="replace")
    path, events, helpers, missing = review_rollout(stderr, codex_home())
    pending = ((read_json(launch_dir / "policy-launch.json", {}) or {}).get("capacity") or {}).get(
        "cleanup_status") == "pending"
    # Never retry over a first process whose shutdown is unconfirmed: its pending cleanup must stay on
    # this launch's record, where Review.cleanup() reads it before the copy is released.
    if retry and not pending and server_overloaded(events):
        first = launch_dir / "attempt-1"
        first.mkdir()
        for item in list(launch_dir.iterdir()):
            if item != first:
                shutil.move(str(item), str(first / item.name))
        if path:
            shutil.copyfile(path, first / "rollout.jsonl")
        spent = codex_review_tokens(events)
        history = {"first_exit_code": code, "codex_error_info": "server_overloaded",
                   "first_attempt": str(first), "delay_s": CAPACITY_RETRY_DELAY, "first_tokens": spent}
        time.sleep(CAPACITY_RETRY_DELAY)
        try:
            fields = run_codex_review(copy, given, launch_dir, asked, servers, changed, policy, retry=False)
        except (resources.Unsafe, Failure, OSError, policy_module.PolicyError) as error:
            fields = finish_launch({"reason": f"the capacity retry could not start: {error}", "exit_code": None,
                                    "served_model": [], "served_effort": []}, None, launch_dir)
        # The launch used both attempts' tokens; report the sum, not only the second's.
        if spent:
            total = dict(fields.get("tokens") or {})
            for key, value in spent.items():
                total[key] = total.get(key, 0) + value
            fields["tokens"] = total
        fields["capacity_retry"] = history
        return fields
    contexts = [e["payload"] for e in events or [] if e.get("type") == "turn_context" and isinstance(e.get("payload"), dict)]
    served = list(dict.fromkeys(c.get("model") for c in contexts if isinstance(c.get("model"), str)))
    efforts = list(dict.fromkeys(c.get("effort") for c in contexts if isinstance(c.get("effort"), str)))
    sandboxes = []
    for context in contexts:
        policy = context.get("sandbox_policy")
        policy = policy.get("type") if isinstance(policy, dict) else policy
        if isinstance(policy, str) and policy not in sandboxes:
            sandboxes.append(policy)
    developer = any(
        e.get("type") == "response_item" and isinstance(e.get("payload"), dict)
        and e["payload"].get("type") == "message" and e["payload"].get("role") == "developer"
        and any(isinstance(part, dict) and isinstance(part.get("text"), str) and instruction in part["text"]
                for part in e["payload"].get("content") or [])
        for e in events or [])
    findings, problem = (codex_review_findings(rollout_message(events), stdout, copy) if events is not None
                         else (None, None))
    if findings is not None:
        write_json(launch_dir / "findings.json", findings)
    if path:
        shutil.copyfile(path, launch_dir / "rollout.jsonl")
    fields = {"served_model": served, "served_effort": efforts, "served_sandbox": sandboxes, "exit_code": code,
              "tokens": codex_review_tokens(events), "cost_usd": None,
              "helper_models": helpers, "rollout": str(path) if path else None,
              "model_compared": requested is not None}
    mismatched = [model for model in served if requested is not None and model != requested]
    fields["reason"] = first_reason(
        f"timed out after {LAUNCH_TIMEOUT} seconds" if code is None else None,
        "the provider reported the model at capacity (server_overloaded)"
        + (" again after one retry" if not retry else "") if server_overloaded(events) else None,
        f"exits nonzero ({code})" if code not in (None, 0) else None,
        missing,
        codex_log_mcp(stderr),
        "the review rollout has no turn_context" if not contexts else None,
        "no served model" if contexts and not served else None,
        "the served model differs from config.toml's: " + ", ".join(mismatched) if mismatched else None,
        f"the served effort is {', '.join(efforts) or 'missing'}, not {effort}" if efforts != [effort] else None,
        f"the served sandbox is {', '.join(sandboxes) or 'missing'}, not read-only" if sandboxes != ["read-only"] else None,
        None if developer else "no developer message carries the instruction",
        f"the reply is not parsed: {problem}" if problem else None,
        NOT_READ if findings == [] and not read_the_change(codex_tool_texts(events), changed) else None)
    return finish_launch(fields, None, launch_dir)


def codex_mcp_off(servers):
    """Arguments that turn off each MCP server named in config.toml, and the apps and plugins features."""
    argv = []
    for name in servers:
        key = name if re.fullmatch(r"[A-Za-z0-9_-]+", name) else json.dumps(name)
        argv += ["-c", f"mcp_servers.{key}.enabled=false"]
    return argv + ["--disable", "apps", "--disable", "plugins"]


def codex_mcp_servers(path):
    """The MCP servers codex started, from its codex.conversation_starts log line, or None when absent."""
    try:
        text = Path(path).read_text(errors="replace")
    except OSError:
        return None
    for line in text.splitlines():
        if 'event.name="codex.conversation_starts"' in line:
            match = re.search(r'mcp_servers="([^"]*)"', line)
            if match:
                return [name.strip() for name in match.group(1).split(",") if name.strip()]
    return None


def run_codex(copy, prompt, schema, launch_dir, requested, servers, role, policy=None, project_docs=False):
    """The prover or refuter on Codex (T5's `codex exec` launch). Served model and effort come from
    the session rollout named by the thread id. A review never lets Codex load the copy's own
    project docs; a configured launch in the real project passes project_docs=True."""
    schema_path = launch_dir / "schema.json"
    settings = launch_settings(policy, "codex", role, requested)
    requested, effort = settings["model"], settings["effort"]
    if policy and policy.enabled:
        prompt = policy.prompt(prompt)
    prompt = workspace_rule(copy, prompt)
    schema_path.write_text(schema)
    result_path = launch_dir / "last-message.json"
    argv = ["codex", "exec", "--json", "-s", "workspace-write", "-C", str(copy),
            *(["--model", requested] if policy and policy.enabled else []),
            "-c", f'model_reasoning_effort="{effort}"', *codex_mcp_off(servers),
            *([] if project_docs else NO_PROJECT_DOCS), "--output-schema", str(schema_path), "-o", str(result_path), "-"]
    stream = launch_dir / "stream.jsonl"
    # At codex_otel=info, codex logs the MCP servers it started.
    with launch_tmp(launch_dir) as tmp:
        code = managed_process(argv, copy, prompt, stream, launch_dir,
                               reduced_env("codex", RUST_LOG="warn,codex_otel=info", TMPDIR=str(tmp)),
                               policy, "codex", role, settings=settings)
    thread, commands, usage = None, [], {}
    for event in stream_events(stream):
        if event.get("type") == "thread.started":
            thread = event.get("thread_id")
        item = event.get("item") if isinstance(event.get("item"), dict) else {}
        if (event.get("type") == "item.completed" and item.get("type") == "command_execution"
                and isinstance(item.get("command"), str) and item.get("exit_code") is not None):
            commands.append({"command": item["command"], "output": item.get("aggregated_output") or "",
                             "failed": item.get("exit_code") != 0})
        if event.get("type") == "turn.completed" and isinstance(event.get("usage"), dict):
            for key, value in event["usage"].items():
                if isinstance(value, int):
                    usage[key] = usage.get(key, 0) + value
    write_json(launch_dir / "commands.json", commands)
    served, efforts, contexts = rollout_models(thread)
    policies = [c.get("sandbox_policy") for c in contexts]
    outside = [c.get("cwd") for c in contexts if not (isinstance(c.get("cwd"), str)
                                                      and os.path.realpath(c["cwd"]) == os.path.realpath(copy))]
    output = parse_json_text(result_path.read_text()) if result_path.is_file() else None
    mismatched = [model for model in served if requested is not None and model != requested]
    mcp = codex_mcp_servers(launch_dir / "stderr.log")
    fields = {"served_model": served, "served_effort": efforts, "exit_code": code, "tokens": usage,
              "thread_id": thread, "model_compared": requested is not None, "mcp_servers": mcp}
    fields["reason"] = first_reason(
        f"timed out after {LAUNCH_TIMEOUT} seconds" if code is None else None,
        f"exits nonzero ({code})" if code not in (None, 0) else None,
        "loaded MCP servers" if mcp else None,
        None if answer_shape_valid(output, role) else "no final result",
        "no served model" if not served else None,
        "the served model differs from the requested one: " + ", ".join(mismatched) if mismatched else None,
        f"the served effort is {', '.join(efforts) or 'missing'}, not {effort}" if efforts != [effort] else None,
        None if policies and all(isinstance(policy, dict) and policy.get("type") == "workspace-write"
                                 and policy.get("network_access") is not True for policy in policies)
        else f"the served sandbox is not workspace-write without network: {policies}",
        f"it ran outside its copy: {outside}" if outside else None,
        "no MCP server list in the codex log, so an MCP server may have loaded" if mcp is None else None)
    return finish_launch(fields, output, launch_dir)


def rollout_models(thread):
    """The served models, efforts and turn contexts of a `codex exec` launch, from its rollout."""
    if not isinstance(thread, str) or not re.fullmatch(r"[0-9a-fA-F-]+", thread):
        return [], [], []
    models, efforts, contexts = [], [], []
    for path in (codex_home() / "sessions").glob(f"**/rollout-*-{thread}.jsonl"):
        for event in stream_events(path):
            payload = event.get("payload") if isinstance(event.get("payload"), dict) else {}
            if event.get("type") == "turn_context":
                contexts.append(payload)
                if isinstance(payload.get("model"), str) and payload["model"] not in models:
                    models.append(payload["model"])
                if isinstance(payload.get("effort"), str) and payload["effort"] not in efforts:
                    efforts.append(payload["effort"])
    return models, efforts, contexts


def parse_json_text(text):
    text = text.strip()
    fenced = re.fullmatch(r"```(?:json)?\s*(.*?)\s*```", text, re.S)
    try:
        return json.loads(fenced.group(1) if fenced else text)
    except ValueError:
        return None


def answer_shape_valid(output, role):
    if not isinstance(output, dict):
        return False
    return isinstance(output.get("verdicts" if role == "refuter" else "results"), list)


def lower_than(rank, other):
    return RANKS.index(rank) < RANKS.index(other)


def drop_check_valid_shape(check):
    return (isinstance(check, dict) and isinstance(check.get("command"), str) and check["command"].strip()
            and isinstance(check.get("expected_output"), str)
            and any(line.strip() for line in check["expected_output"].splitlines()))


def scenario_quoted(scenario, words):
    """R15: the refuter's scenario quotes the reviewer's own failure scenario (at least 4 words, matched
    ignoring case, outer quotes and runs of spaces), so its drop check tests the claim that was made."""
    def normal(text):
        return " ".join(str(text).lower().split())
    quote = normal(str(scenario or "").strip().strip("\"'`\u201c\u201d"))
    return len(quote.split()) >= 4 and quote in normal(words or "")


def drop_check_needed(found, verdict):
    """R15, R16: a drop check runs only for a verdict that could drop or lower a finding."""
    if found["status"] not in ("verified", "unverified") or found["reproduced"] or found["not_runnable"]:
        return False
    if not drop_check_valid_shape(verdict["drop_check"]):
        return False
    lowering = verdict["rank"] in RANKS and lower_than(verdict["rank"], found["rank"])
    dropping = verdict["verdict"] == "DROPPED" and scenario_quoted(verdict["scenario"], found["words"])
    return dropping or lowering


def drop_proved(found, verdict, tree):
    """R15: the script's own drop-check run, on a fresh unpatched copy of the reviewed tree, exited 0 and
    printed every expected line as a whole line."""
    if found["reproduced"] or found["not_runnable"] or not drop_check_valid_shape(verdict.get("drop_check")):
        return False
    result = verdict.get("drop_receipt") if isinstance(verdict.get("drop_receipt"), dict) else {}
    if not (result.get("ran") and not result.get("timed_out") and result.get("exit_code") == 0
            and result.get("fingerprint") == tree and isinstance(result.get("output"), str)):
        return False
    seen = {line.rstrip() for line in result["output"].splitlines()}
    wanted = [line.rstrip() for line in verdict["drop_check"]["expected_output"].splitlines() if line.strip()]
    return bool(wanted) and all(line in seen for line in wanted)


def adjudicate(findings, verdicts, tree):
    """R14 to R16: apply the refuter's verdicts."""
    by_id = {}
    for verdict in verdicts:
        if isinstance(verdict, dict) and isinstance(verdict.get("id"), str):
            by_id.setdefault(verdict["id"], verdict)
    for found in findings:
        verdict = by_id.get(found["id"])
        if verdict:
            found["refuter"] = {key: verdict.get(key) for key in (
                "verdict", "rank", "scenario", "drop_check", "explanation")}
            found["drop_receipt"] = verdict.get("drop_receipt")
        if found["status"] == "mild":
            if verdict and verdict.get("verdict") == "RAISE":
                new = verdict.get("rank") if verdict.get("rank") in ("serious", "catastrophic") else "serious"
                found["rank_before_refuter"], found["rank"], found["status"] = found["rank"], new, "promoted"
            continue
        if found["status"] not in ("verified", "unverified"):
            continue
        if not verdict or verdict.get("verdict") not in ("PROMOTED", "DROPPED", "UNRESOLVED", "RAISE"):
            found["status"] = "unjudged"
            continue
        proved = drop_proved(found, verdict, tree)
        target = verdict.get("rank")
        if target in RANKS and target != found["rank"]:
            if lower_than(found["rank"], target):
                found["rank_before_refuter"], found["rank"] = found["rank"], target  # stricter, always allowed
            elif proved:  # R16: only with a valid drop check, and never below a floor of R8
                new = target if not lower_than(target, found["floor_rank"]) else found["floor_rank"]
                if lower_than(new, found["rank"]):
                    found["rank_before_refuter"], found["rank"] = found["rank"], new
        if verdict["verdict"] == "DROPPED":
            quoted = scenario_quoted(verdict.get("scenario"), found.get("words"))
            found["status"] = "dropped" if proved and quoted else "unresolved"
        elif found["rank"] == "mild":
            found["status"] = "mild"
            found["mild_reason"] = found["mild_reason"] or verdict.get("explanation") or \
                "the refuter lowered it with a passing drop check"
        elif verdict["verdict"] == "UNRESOLVED":
            found["status"] = "unresolved"
        else:
            found["status"] = "promoted"


def decide(run_dir):
    """R17 to R19: the verdict, from the files in the run directory only."""
    reasons = []

    def required(name, kind):
        value = read_json(run_dir / name)
        if not isinstance(value, kind):
            reasons.append(f"{name} is missing or unreadable")
            return None
        return value

    run = required("run.json", dict) or {}
    preflight = required("preflight.json", dict)
    errors = read_json(run_dir / "errors.json", [])
    reasons += errors if isinstance(errors, list) else ["errors.json is unreadable"]
    watchdog = read_json(run_dir / "watchdog.json")
    if watchdog is not None:
        reasons.append(watchdog.get("reason") if isinstance(watchdog, dict) and watchdog.get("reason")
                       else "watchdog.json is unreadable: the disk watchdog stopped the run")
    start = end = None
    findings, provers, extra, reviewed = [], [], 0, False
    if preflight and not preflight.get("ok"):
        reasons += preflight.get("reasons") or ["the preflight failed"]
    elif preflight:
        start = required("fingerprint-start.json", dict)
        end = required("fingerprint-end.json", dict)
        if start and not start.get("files"):
            reasons.append("the change is empty: nothing was reviewed")
        if start and start.get("submodules"):
            reasons.append("the change has submodules (" + ", ".join(start["submodules"])
                           + "); review copies cannot hold them, so nothing was reviewed")
        elif start and start.get("files"):
            reviewed = True
            recorded = required("findings.json", dict)
            provers = required("provers.json", list) or []
            if recorded is not None:
                findings, extra = recorded.get("findings"), recorded.get("prover_extra_ids", 0)
                if not isinstance(findings, list):
                    reasons.append("findings.json is missing or unreadable")
                    findings = []
    plan = (preflight or {}).get("plan") or {}
    tree = start["tree"] if start else None
    launches = []

    def needed(name, role, what):
        launch = read_json(run_dir / "launches" / name / "launch.json")
        if not isinstance(launch, dict):
            reasons.append(f"{name}: the {what} did not run")
            launch = {"name": name, "role": role, "status": "missing"}
        elif launch.get("status") != "complete":
            reasons.append(f"{name}: dropout, {launch.get('reason')}")
        launches.append(launch)
        return launch

    if reviewed:
        for planned in plan.get("reviewers", []):
            needed(planned["name"], "reviewer", "reviewer")
        for batch in provers:
            if isinstance(batch, dict):
                needed(batch.get("name"), "prover", "prover")
    # The refuter is needed when every reviewer and prover launch is complete (R14).
    complete = reviewed and not any(launch.get("status") != "complete" for launch in launches)
    counts = {"raw_findings": len(findings), "invalid_evidence": 0, "raised_ranks": 0, "lowered_ranks": 0,
              "replaced_ranks": 0, "replaced_kinds": 0, "patches_not_applied": 0, "reproduced": 0,
              "prover_extra_ids": extra if isinstance(extra, int) else 0}
    runners = []
    for found in findings:
        counts["raised_ranks"] += found.get("rank_raised", False)
        counts["lowered_ranks"] += found.get("rank_lowered", False)
        counts["replaced_ranks"] += found.get("rank_replaced", False)
        counts["replaced_kinds"] += found.get("kind_replaced", False)
        counts["reproduced"] += found.get("reproduced", False)
        if found.get("prover_result") is not None:
            counts["invalid_evidence"] += not found.get("evidence_valid")
        if found.get("prover_missing"):
            reasons.append(f"{found['id']}: the prover returned no result for it")
        if found.get("missing_repro"):
            reasons.append(f"{found['id']}: the prover ranked it {found.get('prover_rank')} with neither repro "
                           "nor not_runnable (R12)")
        if found.get("missing_alternative"):
            reasons.append(f"{found['id']}: a design-simplicity finding names no simpler alternative")
        receipts = found.get("receipts") or {}
        if (receipts.get("apply") or {}).get("exit_code") not in (None, 0):
            counts["patches_not_applied"] += 1
        first = receipts.get("1") or {}
        if first.get("ran") and first.get("fingerprint") != tree:
            reasons.append(f"{found['id']}: the repro copy fingerprint differs from the reviewed state")
        if found.get("runner"):
            runners.append(found["runner"])
    for name in runners:
        needed(name, "runner", "runner")
    if run.get("path") == "full" and complete and any(f.get("status") in ("verified", "unverified")
                                                      for f in findings):
        refuter = needed("refuter", "refuter", "refuter")
        verdicts = read_json(run_dir / "refuter.json")
        if refuter.get("status") == "complete" and not isinstance(verdicts, list):
            reasons.append("refuter.json is missing or unreadable")
        verdicts = verdicts if isinstance(verdicts, list) else []
        for verdict in verdicts:
            result = verdict.get("drop_receipt") if isinstance(verdict, dict) else None
            if isinstance(result, dict) and result.get("runner"):
                needed(result["runner"], "runner", "runner")
            if isinstance(result, dict) and result.get("ran") and result.get("fingerprint") != tree:
                reasons.append(f"{verdict.get('id')}: the drop copy fingerprint differs from the reviewed state")
        adjudicate(findings, verdicts, tree)
    unjudged = [f["id"] for f in findings if f.get("status") == "unjudged"]
    if unjudged:
        reasons.append("unjudged: " + ", ".join(unjudged))
    if end is not None:
        if end.get("tree") != tree:
            reasons.append("the real checkout changed during the review")
        if end.get("submodules"):
            reasons.append(f"at the end of the review, {end['submodules']}")
    counts["mild"] = sum(f.get("status") == "mild" for f in findings)
    if reasons:
        verdict = "INCOMPLETE"
    elif any(f.get("status") in BLOCKING for f in findings):
        verdict = "NOT-READY"
    elif any(f.get("status") == "mild" for f in findings):
        verdict = "READY-WITH-FIXES"
    else:
        verdict = "READY"
    return {"verdict": verdict, "verdict_line": verdict_line(verdict, run.get("path"), plan),
            "incomplete_reasons": reasons, "run_id": run.get("run_id"), "path": run.get("path"),
            "writer": run.get("writer"), "same_provider": bool(plan.get("same_provider")),
            "reviewers": [planned["builtin"] for planned in plan.get("reviewers", [])],
            "tree": tree, "base": start["base"] if start else None,
            "security": bool(start and start.get("security")),
            "diff_lines": start["diff_lines"] if start else 0,
            "launches": [{key: launch.get(key) for key in (
                "name", "role", "provider", "builtin", "status", "reason", "requested_model", "served_model",
                "requested_effort", "served_effort", "served_sandbox", "same_provider", "cost_usd", "tokens",
                "sandbox_check", "session_id", "policy_settings", "capacity", "argv", "delivery_id", "inference_status",
                "capacity_retry")} for launch in launches],
            "findings": findings, "counts": counts, "cleanup": read_json(run_dir / "cleanup.json")}


def outcome_path():
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    return state / "llm-orchestrator" / "review-outcomes.jsonl"


def append_outcome(*rows):
    path = outcome_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        for row in rows:
            stream.write(json.dumps(row, sort_keys=True) + "\n")


def safe_project_id(project):
    """The project's identity, or None when the checkout is gone; R20 never raises after review.json."""
    try:
        return policy_module.project_id(Path(project)) if project else None
    except (subprocess.CalledProcessError, OSError):
        return None


def outcome_row(run_dir, review):
    """R20: one row per run, naming the reviewers, with no claim text or code."""
    run = read_json(run_dir / "run.json", {})
    costs = [launch["cost_usd"] for launch in review["launches"] if type(launch.get("cost_usd")) in (int, float)]
    tokens = {}
    for launch in review["launches"]:
        for key, value in (launch.get("tokens") or {}).items():
            tokens[key] = tokens.get(key, 0) + value
    return {"row": "review", "run_id": review["run_id"], "date": now(),
            "project": run.get("project"), "delivery_id": run.get("delivery_id"),
            "project_id": run["project_id"] if "project_id" in run else safe_project_id(run.get("project")),
            "repository": Path(run.get("project", "")).name, "path": review["path"],
            "writer": review["writer"], "reviewers": review["reviewers"], "same_provider": review["same_provider"],
            "diff_lines": review["diff_lines"],
            "launches": [{key: launch.get(key) for key in (
                "name", "role", "provider", "builtin", "status", "requested_model", "served_model",
                "requested_effort", "served_effort", "policy_settings", "capacity", "cost_usd", "tokens", "inference_status",
                "capacity_retry")}
                         for launch in review["launches"]],
            "verdict": review["verdict"], "incomplete_reasons": review["incomplete_reasons"],
            "counts": review["counts"], "duration_s": review.get("duration_s"),
            "cost_usd": round(sum(costs), 4) if costs else None,
            "cost_complete": len(costs) == len(review["launches"]), "tokens": tokens or None}


ROUND_BOUND = ("Two rounds have already failed on this change. No third patch: take the approach from a named "
               "prior-art source or the simplest alternative the reviewer named, or report the change as blocked "
               "(the finding, the two failed fixes, the decision needed). If this branch now carries different "
               "work, start the run with --new-change to count from one again.")


def rounds_path(change):
    return policy_module.state_root() / "review-rounds" / f"{change}.json"


def change_key(project, project_id):
    """What links the runs of one change: the project and its branch. None on a detached HEAD."""
    branch = git(project, "symbolic-ref", "--short", "-q", "HEAD", check=False).stdout.strip()
    if not branch or not project_id:
        return None
    return policy_module.digest(json.dumps([project_id, branch]).encode())


def failed_rounds(change):
    return (read_json(rounds_path(change), {}) or {}).get("failed", 0) if change else 0


def count_round(change, verdict):
    """NOT-READY adds a failed round and a passing verdict clears them; INCOMPLETE is not a round.
    The count informs and never blocks, so a state directory that cannot be written is ignored."""
    if not change or verdict == "INCOMPLETE":
        return
    try:
        path = rounds_path(change)
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path.with_suffix(".lock"), "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            write_json(path, {"failed": failed_rounds(change) + 1 if verdict == "NOT-READY" else 0,
                              "updated": now()})
    except OSError:
        pass


def round_fields(run_dir):
    """The round this run is, and from the third the round bound; nothing for a run that was not counted."""
    number = (read_json(run_dir / "run.json", {}) or {}).get("round")
    if not number:
        return {}
    return {"round": number, "round_bound": ROUND_BOUND} if number > 2 else {"round": number}


def command_run(args):
    project = Path(git(Path.cwd(), "rev-parse", "--show-toplevel").strip()).resolve()
    run_dir = Path(args.run_dir).expanduser().absolute()
    if args.child:
        options = read_json(run_dir / "run.json")
        if not options or (run_dir / "review.json").exists():
            print("orch-review: the run directory has no pending run", file=sys.stderr)
            return 2
    else:
        if run_dir.exists() or run_dir.is_symlink():
            print(f"orch-review: the run directory already exists: {run_dir}", file=sys.stderr)
            return 2
        resolved = run_dir.resolve()
        if nested(resolved, project):
            print("orch-review: the run directory must be outside the repository", file=sys.stderr)
            return 2
        if any(nested(resolved, root) for root in temporary_roots()):
            print("orch-review: the run directory must be outside every temporary directory, because the "
                  "sandboxes let reviewers and fix experiments write there", file=sys.stderr)
            return 2
        refusal = prepare_launch(run_dir)
        if refusal:
            print(f"orch-review: {refusal}", file=sys.stderr)
            return 2
        run_dir.mkdir(parents=True, mode=0o700)
        options = {"run_id": uuid.uuid4().hex, "project": str(project), "path": args.path,
                   "writer": args.writer, "base": args.base, "spec": str(Path(args.spec).absolute()),
                   "allow_test_changes": args.allow_test_changes, "started": now(),
                   "delivery_id": args.delivery_id, "project_id": safe_project_id(project)}
        options["change"] = change_key(project, options["project_id"])
        if options["change"]:
            if args.new_change:
                count_round(options["change"], "READY")
            options["round"] = failed_rounds(options["change"]) + 1
        write_json(run_dir / "run.json", options)
        if args.detach:
            with open(run_dir / "run.log", "ab") as log:
                child = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "run", "--child",
                                          "--run-dir", str(run_dir)], cwd=project, stdin=subprocess.DEVNULL,
                                         stdout=log, stderr=log, start_new_session=True)
            (run_dir / "pid").write_text(str(child.pid))
            print(json.dumps({"status": "started", "run_dir": str(run_dir), "pid": child.pid,
                              "next": f"orch-review.py wait {run_dir} --seconds 540", **round_fields(run_dir)}))
            return 0
    (run_dir / "pid").write_text(str(os.getpid()))
    review = Review(project, run_dir, options).execute()
    print(json.dumps(summary(run_dir, review)))
    return 0


def temporary_roots():
    """Directories the Codex and Claude sandboxes leave writable besides the copy."""
    roots = [os.environ.get("TMPDIR"), tempfile.gettempdir(), "/tmp", "/var/tmp"]
    if sys.platform == "darwin":
        found = subprocess.run(["getconf", "DARWIN_USER_TEMP_DIR"], capture_output=True, text=True,
                               stdin=subprocess.DEVNULL)
        roots.append(found.stdout.strip() if found.returncode == 0 else None)
    return {Path(root).resolve() for root in roots if root}


def summary(run_dir, review):
    warnings = []
    for session in ((review.get("cleanup") or {}).get("sessions") or []):
        if session.get("status") != "deleted":
            warnings.append(f"could not delete the kept /code-review session {session.get('session_id')}: "
                            + "; ".join(session.get("problems") or []))
    return {"status": "finished", "verdict": review["verdict"],
            "verdict_line": review.get("verdict_line", review["verdict"]),
            "same_provider": review.get("same_provider", False), "review": str(run_dir / "review.json"),
            "incomplete_reasons": review["incomplete_reasons"],
            "blocking": [f["id"] for f in review["findings"] if f["status"] in BLOCKING],
            "mild": [{"id": f["id"], "mild_reason": f.get("mild_reason")} for f in review["findings"]
                     if f["status"] == "mild"],
            "warnings": warnings, **round_fields(run_dir)}


def command_wait(args):
    run_dir = Path(args.run_dir).expanduser().absolute()
    deadline = time.monotonic() + args.seconds
    while True:
        review = read_json(run_dir / "review.json")
        if review is not None:
            print(json.dumps(summary(run_dir, review)))
            return 0
        pid = (run_dir / "pid").read_text().strip() if (run_dir / "pid").is_file() else ""
        if not pid.isdigit() or not alive(int(pid)):
            time.sleep(0.5)
            if (run_dir / "review.json").exists():
                continue
            print(json.dumps({"status": "crashed", "verdict": "INCOMPLETE", "run_dir": str(run_dir),
                              "reason": "the run stopped without writing review.json; start a new run",
                              **round_fields(run_dir)}))
            return 1
        if time.monotonic() >= deadline:
            print(json.dumps({"status": "running", "run_dir": str(run_dir),
                              "next": f"orch-review.py wait {run_dir} --seconds {args.seconds}",
                              **round_fields(run_dir)}))
            return 3
        time.sleep(1)


OUTPUT_LINES = 40


def fenced(text, info=""):
    """A Markdown code block that no backtick run inside `text` can close."""
    longest = max((len(run) for run in re.findall(r"`+", text)), default=0)
    fence = "`" * max(3, longest + 1)
    return f"{fence}{info}\n{text.rstrip(chr(10))}\n{fence}"


def trimmed(text):
    lines = (text or "").rstrip("\n").splitlines()
    if len(lines) <= OUTPUT_LINES:
        return "\n".join(lines)
    return "\n".join(lines[:OUTPUT_LINES] + [f"... {len(lines) - OUTPUT_LINES} more lines in review.json"])


def receipt_line(name, receipt):
    if not receipt:
        return f"{name}: not run"
    if not receipt.get("ran"):
        return f"{name}: did not run"
    if receipt.get("timed_out"):
        return f"{name}: timed out after {receipt.get('duration_s')} s"
    return f"{name}: exit {receipt.get('exit_code')} ({receipt.get('duration_s')} s)"


def findings_markdown(review, rounds=None):
    """The findings of one review as Markdown: what each claims, and what its prover ran and saw."""
    findings = review.get("findings") or []
    out = [f"# Review {review.get('run_id')}: {review.get('verdict_line') or review.get('verdict')}", ""]
    if rounds:
        out += [f"round: {rounds['round']}"] + [rounds[key] for key in ("round_bound",) if key in rounds] + [""]
    out.append(f"{review.get('path')} review against {review.get('base')}, reviewers "
               f"{', '.join(review.get('reviewers') or []) or 'none'}, {len(findings)} finding(s).")
    for reason in review.get("incomplete_reasons") or []:
        out.append(f"- Incomplete: {reason}")
    for found in findings:
        where = f"{found.get('file')}:{found.get('line')}" if found.get("file") else "no location"
        state = "reproduced" if found.get("reproduced") else "not reproduced"
        out += ["", f"## {found['id']}: {found.get('rank') or 'unranked'} {found.get('kind') or 'finding'}, "
                    f"{found.get('status')} ({state})", "", f"`{where}`", ""]
        claim = found.get("claim") or found.get("words") or ""
        out.append(f"**Claim.** {claim}".rstrip())
        if found.get("words") and found.get("words") != claim:
            out += ["", f"**Reviewer ({found.get('reviewer') or found.get('provider')}).** {found['words']}"]
        if found.get("simpler_alternative"):
            out += ["", f"**Simpler alternative.** {found['simpler_alternative']}"]
        if found.get("not_runnable"):
            out += ["", f"**Not runnable.** {found['not_runnable']}"]
        repro = found.get("repro") if isinstance(found.get("repro"), dict) else None
        receipts = found.get("receipts") or {}
        if repro and repro.get("command"):
            out += ["", "**Reproduction.**", "", fenced(repro["command"], "sh")]
            first = receipts.get("1")
            out += ["", f"- {receipt_line('On the unpatched copy', first)}"]
            if first and first.get("output"):
                out += ["", fenced(trimmed(first["output"]))]
            if repro.get("patch"):
                applied = receipts.get("apply")
                out += ["", f"- {receipt_line('Fix patch applied', applied)}"]
                # A failed apply says why; a clean one can still warn (a file mode, whitespace).
                if applied and applied.get("output"):
                    out += ["", fenced(trimmed(applied["output"]))]
                out += [f"- {receipt_line('After the patch', receipts.get('2'))}"]
                second = receipts.get("2")
                if second and second.get("output"):
                    out += ["", fenced(trimmed(second["output"]))]
        refuter = found.get("refuter") if isinstance(found.get("refuter"), dict) else None
        if refuter:
            out += ["", f"**Refuter.** {refuter.get('verdict')}: {refuter.get('explanation') or ''}".rstrip()]
    return "\n".join(out) + "\n"


def command_findings(args):
    run_dir = Path(args.run_dir).expanduser().absolute()
    review = read_json(run_dir / "review.json")
    if not isinstance(review, dict):
        return fail(f"{run_dir} has no review.json (still running? use wait)")
    sys.stdout.write(findings_markdown(review, round_fields(run_dir)))
    return 0

RECORD_RULES = """\
How `orch-review.py record RUN_DIR --dispositions FILE` judges a dispositions file.

FILE is one JSON object keyed by finding id (the ids in RUN_DIR/review.json).
Every finding of the run needs exactly one entry, and no other key is allowed.
Every problem in every entry is reported in one refusal; nothing is recorded
until all entries pass. A run is recorded once.

fixed      {"disposition": "fixed",
            "check": "<the command that failed before the fix and passes after>"}

refuted    {"disposition": "refuted",
            "evidence": {"type": "file-line", "file": "<path in the reviewed tree>",
                         "line": <1-based integer>,
                         "quote": "<that line's text; outer spaces ignored>"}}
           The type is exactly "file-line"; the quote must match that line of
           the tree the run reviewed. A test run is not evidence for refuted.

settled    {"disposition": "settled",
            "entry": "<one whole entry of the spec's `## Settled` section>"}
           The spec the run read must have that section.

follow-up  {"disposition": "follow-up",
            "reference": "<the PR, issue or plan task that carries it>"}
           Only for a serious finding that did not reproduce: status
           unverified, promoted or unresolved, and its repro either missing or
           run on the unpatched copy and passed. A repro that failed there
           showed the failure: fix it. A repro that never ran proves nothing.
           A security, privacy or data-integrity finding (by its kind or words,
           or any finding of a review run with the security lens) also needs
           "person_approved": true.

dropped    {"disposition": "dropped",
            "reason": "<why it has neither a reproduction nor a realistic trigger>"}
           For a serious or catastrophic finding that did not reproduce (no
           repro, or one that passed on the unpatched copy; a not_runnable
           finding counts) and names no realistic trigger: who
           does what, in normal use of this product, to hit it
           (references/realistic-findings.md). It causes no fix, ticket or
           round. An unranked finding is dropped as a serious one is. A
           catastrophic finding, and a security, privacy or data-integrity
           one, also needs "person_approved": true.

ignored    {"disposition": "ignored", "reason": "<why>"}
           A blocking finding (status verified, unverified, promoted,
           unresolved or unjudged) also needs "person_approved": true.

Never refuted, settled or follow-up, whatever the entry says:
  - a reproduced finding (it showed a wrong result): record it fixed, or
    ignored with person_approved: true once the person decides;
  - a catastrophic or unranked finding: the person decides it, recorded as
    fixed, ignored or dropped with person_approved: true (an unranked one
    that did not reproduce is dropped without the person).

"person_approved": true records that the person said so in this session;
an agent never sets it on its own judgment.
"""


RULES_POINTER = "\nEvery rule and the shape of each disposition: orch-review.py record --rules"


def command_record(args):
    """R21: one disposition per finding, appended to the outcome log."""
    if args.rules:
        print(RECORD_RULES, end="")
        return 0
    if not args.run_dir or not args.dispositions:
        return fail("record needs RUN_DIR and --dispositions FILE" + RULES_POINTER)
    run_dir = Path(args.run_dir).expanduser().absolute()
    review = read_json(run_dir / "review.json")
    run = read_json(run_dir / "run.json", {})
    preflight = read_json(run_dir / "preflight.json", {})
    if review is None:
        return fail("the run has no review.json" + RULES_POINTER)
    if (run_dir / "dispositions.json").exists():
        return fail("dispositions were already recorded for this run" + RULES_POINTER)
    dispositions = read_json(args.dispositions)
    if not isinstance(dispositions, dict):
        return fail("the dispositions file must be a JSON object keyed by finding id" + RULES_POINTER)
    ids = [f["id"] for f in review["findings"]]
    problems = [f"{name}: no disposition" for name in ids if name not in dispositions]
    problems += [f"{name}: not a finding of this review" for name in dispositions if name not in ids]
    project = Path(run.get("project", "."))
    settled = settled_entries(preflight.get("spec"))
    for found in review["findings"]:
        entry = dispositions.get(found["id"])
        if entry is None:
            continue
        kind = entry.get("disposition") if isinstance(entry, dict) else None
        own = []
        # Every independent problem of an entry is reported, not just the first:
        # the record step used to be learned one refusal at a time.
        if kind == "fixed":
            if not (isinstance(entry.get("check"), str) and entry["check"].strip()):
                own.append("fixed needs the check that failed before and passes after (\"check\": \"<command>\")")
        elif kind in ("refuted", "settled"):
            kept = kept_from_the_person(found)
            if kept:
                own.append(f"never {kind}: {kept}")
            elif kind == "refuted":
                why = file_line_problems(project, review["tree"], entry.get("evidence"))
                if why:
                    own.append(f"refuted needs a file-line quote from the reviewed files ({'; '.join(why)}); "
                               'the shape is "evidence": {"type": "file-line", "file": "<path>", "line": <n>, '
                               '"quote": "<text>"}')
            else:
                valid, why = settled_valid(settled, entry.get("entry"))
                if not valid:
                    own.append(why)
        elif kind == "follow-up":
            kept = kept_from_the_person(found)
            why = follow_up_refused(found)
            if kept:
                own.append(f"never a follow-up: {kept}")
            elif why:
                own.append(why)
            # A follow-up that is allowed at all is told every field it lacks.
            if not (kept or why) and not (isinstance(entry.get("reference"), str) and entry["reference"].strip()):
                own.append("follow-up needs the reference of the PR, issue or plan task that carries it "
                           "(\"reference\": \"<link or id>\")")
            if not (kept or why) and deferred_only_by_the_person(review, found) \
                    and entry.get("person_approved") is not True:
                own.append("a security, privacy or data-integrity finding is deferred only when the person said so "
                           "(person_approved: true)")
        elif kind == "dropped":
            why = dropped_refused(found)
            if why:
                own.append(why)
            elif "catastrophic" in (found.get("prover_rank"), found.get("rank")) \
                    and entry.get("person_approved") is not True:
                # An unranked finding is dropped as a serious one is: a forgotten rank does not call the person.
                own.append("a catastrophic finding is dropped only when the person said so (person_approved: true)")
            if not (isinstance(entry.get("reason"), str) and entry["reason"].strip()):
                own.append("dropped needs the reason it has no reproduction and no realistic trigger "
                           "(\"reason\": \"<why>\")")
            # The prover's claim counts too: a reviewer's words may describe a privacy problem without the word.
            sensitive = deferred_only_by_the_person(review, found) or SENSITIVE.search(str(found.get("claim") or ""))
            if not why and sensitive and entry.get("person_approved") is not True:
                own.append("a security, privacy or data-integrity finding is dropped only when the person said so "
                           "(person_approved: true)")
        elif kind == "ignored":
            if not (isinstance(entry.get("reason"), str) and entry["reason"].strip()):
                own.append("ignored needs a reason (\"reason\": \"<why>\")")
            if found["status"] in BLOCKING and entry.get("person_approved") is not True:
                own.append("a blocking finding is ignored only when the person said so (person_approved: true)")
        else:
            own.append("the disposition must be fixed, refuted, settled, follow-up, dropped or ignored")
        problems += [f"{found['id']}: {item}" for item in own]
    if problems:
        return fail("; ".join(problems) + RULES_POINTER)
    write_json(run_dir / "dispositions.json", dispositions)
    append_outcome(*[{"row": "finding", "run_id": review["run_id"], "date": now(), "finding": f["id"],
                      "reviewer": f.get("reviewer"), "provider": f["provider"], "rank": f.get("rank"),
                      "kind": f.get("kind"), "status": f["status"],
                      "disposition": dispositions[f["id"]]["disposition"]}
                     for f in review["findings"]])
    print(json.dumps({"status": "recorded", "findings": len(ids)}))
    return 0


def fail(message):
    print(f"orch-review: {message}", file=sys.stderr)
    return 2


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("run", help="review the current change")
    run.add_argument("--run-dir", required=True, help="a new directory outside the repository")
    run.add_argument("--child", action="store_true", help=argparse.SUPPRESS)
    run.add_argument("--detach", action="store_true", help="start in the background; then call wait")
    run.add_argument("--path", choices=["standard", "full"])
    run.add_argument("--writer", choices=["claude", "codex"], help="the harness that wrote the change")
    run.add_argument("--base", help="the ref the change is reviewed against")
    run.add_argument("--spec", help="the file the change must implement")
    run.add_argument("--delivery-id", help="link observed attempts to a delivery; does not validate delivery")
    run.add_argument("--allow-test-changes", action="store_true",
                     help="the task may change tests; a test-tampering finding may then be mild")
    run.add_argument("--new-change", action="store_true",
                     help="this branch now carries different work: count review rounds from one again")
    wait = commands.add_parser("wait", help="wait for a detached run to finish")
    wait.add_argument("run_dir")
    wait.add_argument("--seconds", type=int, default=540)
    swept = commands.add_parser("sweep", help=argparse.SUPPRESS)
    swept.add_argument("--state-dir", required=True)
    shown = commands.add_parser("findings", help="print a finished review's findings as Markdown")
    shown.add_argument("run_dir")
    record = commands.add_parser("record", help="record what happened to each finding",
                                 epilog=RECORD_RULES, formatter_class=argparse.RawDescriptionHelpFormatter)
    record.add_argument("run_dir", nargs="?")
    record.add_argument("--dispositions")
    record.add_argument("--rules", action="store_true", help="print every disposition rule and shape, then exit")
    args = parser.parse_args(argv)
    if args.command == "run":
        if not args.child and not all((args.path, args.writer, args.base, args.spec)):
            parser.error("run needs --path, --writer, --base and --spec")
        return command_run(args)
    if args.command == "wait":
        return command_wait(args)
    if args.command == "sweep":
        return command_sweep(args)
    if args.command == "findings":
        return command_findings(args)
    return command_record(args)


if __name__ == "__main__":
    sys.exit(main())
