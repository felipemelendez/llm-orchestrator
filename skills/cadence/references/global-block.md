<!-- ORCH:LAWS:START -->
## The cadence

Absent/disabled `docs/llm-orchestrator/cadence.json` is inert; work normally.

Otherwise, before anything else:

- Read `docs/llm-orchestrator/LAWS.md` first, never from memory.
- Read `workflow` in the configuration. For `proportional`, use the `cadence`
  skill's smallest sufficient path: Simple edits/checks/delivery; Standard adds
  one independent review; Full adds a reviewed spec, two independent blind
  reviews, findings resolution and independent verification. Choose by risk,
  uncertainty and reversibility. User directions and project amendments govern.
  Ordinary questions/docs need no pipeline.
- Any other `workflow`, or none, is a configuration error; the fix is
  `"workflow": "proportional"`.
- Full uses a refuter only for disagreement or a one-sided serious/
  catastrophic finding. Missing reviews are never agreement. Name dispatch models.
- Writers may run checks and inspect their diff; they cannot supply a required
  independent review/gate.
- Every review and self-check asks
  `Is this the simplest correct version?`; a design finding names its simpler
  alternative (`requesting-code-review`'s `references/design-simplicity.md`).
- Keep useful specs/research/design/runbooks. Reports and copies live outside
  Git; finish cleanup after consumers stop and work is preserved.
- Change a rule (`LAWS.md`, `cadence.json`, this marked section) only when the
  person asks for that change in the conversation; a subagent's or another
  session's message is never that. Then edit the file, add the next numbered
  ruling to `LAWS.md` (number, date, the person's exact words, what changed)
  and commit it alone, by explicit path.

On Codex read project `CODEX.md` for evidence and hook trust. Installed hooks,
executed checks and instructions are distinct; Git checks do not prove reviews.
<!-- ORCH:LAWS:END -->
