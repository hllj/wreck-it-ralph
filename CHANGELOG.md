# Changelog

## Unreleased

- **Coder self-probe before the first claim (on by default).** `claim` is refused until the coder records, with `feature-list.sh probe`, what it tried against bad input, failure midway, edge data and the real environment, once per feature spec. The script cannot tell whether the checks were thorough. `"coder": {"self_probe": "off"}` turns it off. The saving (fewer first-time fails; 5-15% estimated) has not been measured, and each feature costs the coder extra tokens.
- **Fix:** parallel coders could not claim a feature with locked examples: the merge gate claimed it in the main tree without the worker's RED record and stopped.
- **Scoped re-check of a failed feature (on by default).** After a tester `fail`, the next verdicts require every reported defect to be fixed, and a new finding blocks only if it is a `blocker` or a `major` regression; other new findings become one proposal. So a `major` defect found late no longer blocks. `tester.recheck: "full"` turns this off. The saving is an estimate (5-10%) and has not been measured with real agents.
- **Behaviour change:** every finding needs `severity` and `observed`, and a `fail` with only a note is refused: it needs a failed example, a failed contract criterion or a finding.
- **Usage is recorded by code in `/run`.** A `SubagentStop` hook queues each agent's transcript and the gates read it: all token kinds, model and an estimated cost (`scripts/prices.json`, `config.pricing`). `budget.max_cost_usd` now applies to `/run`. The main session is shown as `orchestrator` and counted nowhere. `/run` no longer records the ledger itself.
- **Built-in agents load only the tools they need.** Coder, tester, initializer and curator list their tools: no skills, no MCP server other than `playwright`. Copy an agent to `.harness/agents/` to give it everything. Headless runs also pass `--tools`, `--disable-slash-commands` and, with the harness MCP file, `--strict-mcp-config`. `doctor` warns about a `web` project without a `playwright` server.
- **`step.sh progress <ID>`** gives agents a bounded excerpt of `progress.md`; coder and tester use it.
- **`every: N`** now counts from the step's last success, so a missed curator run is caught up. A tester's FAIL verdict is explicitly a finished step.
- **`step.sh next`** drives `/run` with one command per step.
- Parallel coders are recorded with their model.
- A skipped `every: N` step also waits N sessions; a failed one is retried in the next session.
- **Measured once with real agents** (a three-feature CLI backlog, `/run` through `claude -p`, orchestrator and coder on Sonnet 5.5, tester on Opus 5.5, contracts off; one run before the trimming, at commit `028104c`, and one after):

  | | before | after |
  |---|---|---|
  | Cost reported by the CLI | $1.58 | $0.80 |
  | Agents (this ledger, estimate): coder / tester | $0.30 / $1.00 | $0.14 / $0.42 |
  | First request context: coder / tester | about 28k / 29k | about 14k / 13.5k |
  | Requests: coder / tester (3 agents each) | 12 / 27 | 13 / 18 |
  | Orchestrator requests (3 sessions) | 22 | 16 |
  | Features passing | 3/3 | 3/3 |

  The hook recorded all six agents in both runs, with no missing-usage warning, and its figures matched the CLI's per-model cost for the tester. Both apps answered the same 15 extra probes identically (both crash on a corrupt store file, which the spec does not cover).
- **Limits of that measurement.** One run per side on a very small backlog, so it cannot show a quality difference, and part of the tester's saving is fewer tool calls, which one run cannot separate from chance. The starting context here (about 28k) is smaller than in the desktop runs that motivated the change (about 60k). The target of at most 5 orchestrator requests per session was narrowly missed (5.3, counting start and finish).
- **Known gap:** the `orchestrator` row starts at the first `next`, so it misses the session's opening request; in these runs it showed about half of the main session's cost.
- Not tried with real agents: a `web` project (`mcp__playwright__*` in plugin agents, a Playwright server under another name), the headless flags, parallel coders, contracts and `/add`.

## 0.0.10 (pre-release)

- Tried end to end with real `claude` on a small notes CLI (`/init`, `/add`, then the headless loop with contracts off): both features passed in two sessions for about $1.60, and the four recorded assumptions held in an independent check. One run, interview answers given by a script.
- **Known limits of this release.**
  - Features written by `/init` get no sweep and no `assumptions`. In the run above, the notes app silently overwrote a notes file that held valid JSON of another shape; the tester only filed it as a proposal.
  - The `/init` "Finalize" question condenses what it locks: `GOAL.md` and some steps were missing and `verify` commands were shortened. Review `.harness/` before you answer.
  - In an interviewed greenfield project the initializer may write a product feature as the "thinnest path" foundation.
  - `/add` once skipped the second planner run when every answer matched its recommendation, and its closing summaries have listed fewer assumptions than were locked and named `/backlog` as a way to correct them (use `/add`).
  - Not tried with real agents: the tester failing behaviour that contradicts an assumption, `/run` with the new parts, `--no-interview`, and the contract review change.
  - An approved sprint contract cannot be reopened (contracts are experimental, default `off`).
  - Minor: the planner's amend field list omits `assumptions` and `examples`; a zero-width space counts as an assumption; the contract has its own field also called `assumptions`.
- **`/add` writes the whole proposal into the approval question.** A real run asked to approve after showing no examples, assumptions or `verify` commands, and the question pointed at a summary that did not exist. The question text now carries every example, assumption and command; `--approve` repeats them in the final answer. Re-run once with real `claude` on a small todo CLI: all 6 examples, 7 assumptions and 2 `verify` commands were in the question (assumptions and examples condensed, commands verbatim). Not tried: `--approve`, `--no-interview`, headless, or how the question renders in the desktop app.
- **Intent is clarified when a feature is added.** The planner sweeps seven points (invalid input, existing data, destructive actions, output, defaults, repeated or interrupted runs, out of scope); each is already answered, asked, or recorded as an assumption. Features have an optional `assumptions` list (non-blank strings, locked with the spec, replaceable by `amend`, which sends a built feature back to `todo`). `/add`, `/backlog` and intake show them before approval; the coder builds to them and files an `amend` when one is wrong; the tester fails behaviour that contradicts one. No new step in the loop, and the question limits are unchanged. The planner and `/add` parts were tried with real `claude` twice on a small todo CLI (see the entry above); how the coder and tester treat assumptions is covered by the scripted tests only. Sprint contracts are now marked experimental.
- **Contract reviews separate blocking from advisory findings.** After C4 showed 4 of 8 features stopping for a human at `max_rounds`, each finding has a `severity` (missing means blocking). Sending a contract back needs a blocking finding; an approval may carry advisory ones only, which reach the coder and tester as notes (`contract.sh notes <ID>`). Later rounds are told what blocked before and that older points are advisory, and the last round is told it will stop the feature. Escalation questions and repeat detection use blocking findings only. Tested with stub agents; the effect on real escalation rates has not been measured.
- **Sprint contract measured (C4).** Same four-feature CLI backlog, two real runs with contracts off and two with `all`: about 4.4x the cost ($1.54 vs $6.85 per run) and agent time, 4 of 8 features stopped for a human at `max_rounds`, and both modes passed all 35 hidden checks, so this backlog showed no quality difference (one extreme-input bug was found and fixed in one contract run only). The default stays `off`; enable it per risky feature. Numbers and limits in `docs/ROADMAP-v5-contract.md`.
- **Verification against a sprint contract.** `report.sh --criteria <file>` records a result per criterion (`example` ones come from replay; the tester may only fail them). `pass` is refused unless the contract is approved and unchanged and every criterion passed; unknown criteria are refused. The report pins the contract hash, the end-of-session gate resets a pass without a complete report of that run, and failed criteria reach the coder's next task. Coder and tester prompts say how to build and verify against a contract. `observed` is the tester's own statement: `proposed_example`, `verify` and `probe` are not re-run by the script. Tried with real `claude` on a one-feature todo CLI: the whole loop passed in one session (about $1.19, of which the contract steps were $0.82); with a seeded first implementation the real tester failed the right criterion and the real coder fixed it in the next session.
- The coder's contract prompt and the lint message now show both shapes of a `proposed_example` (a real run had its first proposal refused and went searching the harness files). In the C4 runs none of 21 proposals was refused for its shape.
- **Sprint contract loop.** With `contract.mode` on, each session first runs `contract` (coder) and `contract-review` (tester, own model via `contract.reviewer_model`) until approval, at most `max_rounds` rounds; a repeated finding, `needs_human` or too many rounds becomes a question (`stage: contract`). `step.sh contract next` drives `/run` and the headless runner. The gate counts only approvals it saw in a review step, reverts product edits made by either step, resets claims without such an approval, and runs one coder at a time. Tested with stub agents, plus two real `claude` runs of the two contract steps only (one small feature; both reached approval in round 2; about $1 and 3 minutes each). The first approved a contract that rewired `replay.command` through a wrapper, so both prompts now send changes to the verification setup to a human; no run since has tried to do that, so the new rule is unproven. The full loop was tried afterwards (see the verification entry above).
- **Sprint contract core.** `contract.sh lint|propose|review|check|status|show|required`: a contract adds checks to a feature before implementation, must cover every step and keep every locked example, and is hashed on approval together with the feature spec. With `contract.mode` `auto` or `all`, `claim` is refused without an approved, unchanged contract. Default `off`. The hashes catch drift, not deliberate forgery: agents can write under `.harness/`.
- **`/add` interview.** The planner drafts first and asks about anything a reasonable user could want different in an expected result or the scope, with options and a recommendation. Questions and approval use `AskUserQuestion` inside the same turn, because the command permissions end with the turn (found by a real run: the write after a chat answer was denied). Without that tool the planner decides and the proposal stays pending. Examples must show a successful use, with `setup`/`steps` where needed. `QUESTIONS` come with a `DRAFT` payload that is never filed and is handed to the next round (at most two). `/add` shows every example before approval; `--no-interview` skips the questions. The headless `run.sh --plan` files nothing when the answer contains questions, even with a draft.
- **`confirmed_by` on examples** (`user` or `planner`, optional). `backlog.sh propose` demotes `user` unless `--confirmed` is passed with `--by planner|user`. It is information about provenance, not a security control.
- Planner: sizing rules (fewer, fuller features; group edge cases; split only when parts can be delivered independently), up to about 6 examples for a grouped feature, and it reads `.harness/GOAL.md` when present.
- Planner and initializer: told that `cli` replay removes one trailing newline from actual output (a real run produced examples that could never pass).
- Tried with a real `claude` on a small todo CLI: the in-turn interview (answered by a test driver, not in the desktop or terminal UI) and the headless fallback. Not tried: changing a proposal at the approval question, `--approve`, a second question round. The newline note has not been tried in a real run.
- **`/init` interview and review.** `/init` asks a few questions, writes `.harness/GOAL.md`, and shows the draft for approval before the spec is locked (`--no-interview`, or no `AskUserQuestion`, keeps the old behaviour). Interviewed greenfield projects get only foundation features, built by the coder; product features follow with `/add`. Brownfield writes `.harness/survey.md`, marks GOAL.md entries `observed` or `inferred`, keeps 5-15 baseline features and asks about suspected bugs.
- **`GOAL.md` guard.** Not locked, but the gate restores any change made during a loop session (the rejected text is kept in `.harness/tmp/`). `backlog.sh goal <reason>` commits the user's change between sessions; agents read the file.

## 0.0.9 (pre-release)

- Coder, tester, initializer and curator agents: the Claude desktop app's task-list tools (`mcp__ccd_turn__update_plan`, `mcp__ccd_turn__wrap_up`) are listed in `disallowedTools`. Subagents inherited them, some runs called `update_plan`, and the app rejected the call with a `PreToolUse` hook error. The planner already limits its tools. Not yet confirmed in a real agent run.

## 0.0.8 (pre-release)

- **The tester is read-only on the product, enforced by the gate.** The gate fingerprints the product tree (everything outside `.harness/`) when the tester starts and at the end of the session. If tracked source changed or a new file was committed, the edits are reverted and committed, every feature passed in that session is reset to failing, and `TESTER_EDITED` is reported. New untracked files (probe leftovers) are removed with a warning. Config: `tester.read_only`, `tester.allow_paths` (trust-relevant). The tester prompt says it may only write under `.harness/` and a temp directory.
- **Structured findings.** `report.sh <ID> fail "<note>" --findings <file.json>` stores `{kind, criterion, input, expected, observed, severity}` in `report.json`; the coder's next task for that feature repeats them.
- **Evaluator calibration** (`.harness/calibrate.sh`): known-answer cases through the replay comparison engine (now in `scripts/harness-compare.jq`, shared with replay), `scan`/`label` for features that passed and later failed, `record` for human-labelled outcomes, and a `report` with false-positive and false-negative rates, regression detection rate and acceptance-criteria coverage. A new run stops with code 13 if the engine passes a known-bad case; agents cannot edit the cases. `doctor` and `status` show it.
- **Wall-time limits for one agent and one session.** New `budget.max_agent_minutes` (default 45 in new configs) and `budget.max_session_minutes` (default 90); existing configs without the keys stay unlimited. `step.sh timeout <agent>` returns the tightest of the agent cap, what is left of the session cap and what is left of `max_wall_minutes`. The headless runner now enforces it with a portable watchdog (TERM, then KILL after `HARNESS_KILL_GRACE`, default 10 s), records the stop in the session log and notes, and a timed-out blocking agent ends the session; the gate still runs, so committed work is kept. A used-up session or run cap stops later agents from starting. Every task now carries a `Time box:` line so the agent can wrap up on its own, including in interactive `/run`, which cannot kill a subagent.
- Not done: the run-level `max_wall_minutes` still only stops at the next `begin` in the interactive mode; tested with the fake `claude` only.
- Not done: the tester's own judgement is only calibrated through labels, there are no planted-defect runs, and the read-only guard detects and reverts after the fact rather than blocking writes during the session. None of this has run with a real `claude` yet; it is covered by the scripted tests only.

## 0.0.7 (pre-release)

- Coder and tester prompts: keep checks inside the project. Examples, tests and README commands run with a temporary `HOME` and store paths, and the tester never reads, changes or deletes a pre-existing file at the app's default location. Found by a real `/run` on a todo CLI: the coder ran the README example with the default store location and wrote `~/.todo.json` into the real home directory. This is a prompt rule, not a technical block, and it has not been tried in a real run yet.
- Verified for real on that todo project (6 features): the coder on `sonnet` and the tester on `opus` as configured, the first escalations of the coder to `opus` after failed attempts (twice, on one feature), a tester `inconclusive` that became a question for a human and a run that stopped and resumed after the answer, and the corrected failure count (features that had passed were not escalated).
- Known: the tester kept finding rarer and rarer corrupt-store crashes on one feature (three attempts); there is no natural stopping point for that kind of probing yet. Python 3.8 and coverage were not available on the test machine.

## 0.0.6 (pre-release)

- Initializer prompt: the list is sized to the project (tiny tool 5-12 features, small app 12-40, large product 40-200) and edge cases are grouped into the same feature instead of one feature each. A real `/init` on a 3-command todo CLI produced 30 features with the old prompt and 6 with the new one.
- `/init` now passes the configured initializer model to the Agent call explicitly. Found by a real run: with a `haiku` main session the initializer ran on `haiku`. After the change the Agent call carries `model: opus`.
- Verified for real: `/init` end to end (scaffold, locked spec, examples, first commit, no permission denials). Not awaited before this release: the full result of the last run with the initializer on `opus`; the 6-feature result above came from a `haiku` initializer.
- Known: after `/init` the config can be untrusted because the initializer sets `replay.command`; run `/wreck-it-ralph:trust` before the loop.

## 0.0.5 (pre-release)

- Fix found by running `/add` for real with a `haiku` main session: the orchestrator left the planner Agent call in the background, so the proposal could not be filed (a background subagent finishes in a later turn where the command's `allowed-tools` no longer apply). `/add`, `/intake` and `/init` now require `run_in_background: false`.
- Verified for real: the planner model from `agents` reaches the subagent (a `haiku` session plus an `opus` planner, both in `modelUsage`), and filing works from a `haiku` main session after the fix (2 of 2).
- Known limit: this depends on the model following the instruction; the filing step is not covered by an automated test.

## 0.0.4 (pre-release)

- Fix found by a real `/run`: `feature-list.sh failures` counted every failed attempt since the last human answer, so a feature that failed, was fixed and later re-opened (for example by an amend) was escalated to the stronger coder model for nothing, and could be handed to a human. It now counts only fails since the last pass or answer.
- Verified for real: `/run` end to end (5/5 features, tester fail then fix, a proposal from the tester), the `agents` config applied (model `opus` and the `escalated` flag recorded in the ledger).

## 0.0.3 (pre-release)

- Fix found by running `/add` with a real `claude` session: `/add` and `/intake` now grant `Edit(.harness/tmp/**)` (a `Write(...)` rule is not honored) and file the planner's payload with `backlog.sh propose --file`; a JSON heredoc is rejected by the shell safety check. Existing projects need `/wreck-it-ralph:setup --refresh` so `.harness/tmp/` is git-ignored.
- Verified for real: `run.sh --plan` and `/add` (proposal filed, human approval asked) and the planner's `QUESTIONS` path.

## 0.0.2 (pre-release)

- `agents` config block: model (and permission mode) per role, with defaults opus/sonnet/haiku; `step.sh agent-info <role>`; `spawn-info` and the headless runner honor them.
- Tester defaults to `opus`. The coder escalates to `agents.coder.escalate_model` after failed attempts (`escalate_after`), and `ledger report` shows usage per role and model (the ledger now records `model` and `escalated`).
- Usage is reported in tokens: the ledger stores input, output, cache creation and cache read separately; `TOTAL = input + output + cache creation` (cache reads excluded and shown as `CACHE_READ`); `ledger report --by session`; cost is shown only when known; the run log, `/status` and `last-run.md` show tokens first.
- The planner always runs in plan mode (read-only tools, returns a payload that the caller files); new `run.sh --plan "<request>"`.

## 0.0.1 (pre-release)

The version number was reset to 0.0.1. Everything before this was numbered 3.0.0 to 3.4.1 internally and was never released under that scheme; `docs/ROADMAP-v3.md` and `REVIEW.md` keep those numbers as history. The `"version": 3` in `.harness/config.json` is the config schema version and is unchanged.

### Harness (carried over)
- Living feature backlog with proposals you approve, fresh-context coder, verify gate, tester, curator, escalation to a human, stuck detection, budgets, staged rollout (L1-L3), parallel coders in worktrees, triggers and issue intake, presets and brownfield mode, extensions from other plugins, and the in-session Ralph loop.

### Testing subsystem (new in this release; see `docs/ROADMAP-v4-testing.md`)
- **Locked examples.** `examples[]` on a feature (id `EXnnn`, `input`, `expect`, `assertions` of `exact|partial|contains|regex`), validated and locked with the spec. Optional `steps`, `setup`, `cleanup` with `{{namespace}}`.
- **RED then GREEN.** `feature-list.sh red <ID>` runs the verify commands and replays the examples against the running app; `claim` is refused until RED (or `red --skip`) is recorded.
- **Replay engine.** `replay.sh <ID> [--example|--step|--from/--to|--keep|--list|--steps]` with `http` and `cli` adapters, no shell from examples, evidence under `.harness/evidence/`, exit codes 0/1/2/3 (blocked)/4 (not configured). `/wreck-it-ralph:demo` wraps it.
- **Evidence-based verdicts.** `report.sh <ID> pass|fail|blocked|inconclusive`; `pass` is refused without complete replay evidence from the tester's run, and the end gate resets a feature that passed without it. `blocked` is not a failed attempt; if every claimed feature is blocked the loop stops (code 9).
- **Proposals for examples.** `/wreck-it-ralph:example` and `add_examples` / `examples` in `amend` payloads.
- **Coverage.** `coverage.sh run|gaps|classify|check|show|baseline|ratchet` with a normalized schema; Python (coverage.py), Node (vitest, jest, c8, nyc via Istanbul JSON) and Go (cover profile, statements only), or a custom `coverage.cmd` with `coverage.format`. Changed-file scope (never called feature coverage), gaps with source context classified by the tester, a baseline tied to commit, tool version and config fingerprint, a two-tier ratchet (repository, changed files), and `coverage.mode: gate`.
- **Tester** rewritten: replay integrity, replay, coverage-guided probing, four verdicts, no editing of examples.

### Fixes
- A test that depended on a plugin copy installed under the real `$HOME` (stale wrapper) now isolates `HOME`.
- `jq`'s `//` treats `false` as empty, which made `coverage.branch: false` and `coverage.ratchet.enabled: false` ineffective; fixed.
- `harness-setup.sh` lists the replay, report and coverage wrappers.

### Verified, and not
- 456 script tests pass (fake `claude`; CI runs them on Linux and macOS with shellcheck).
- One real end-to-end run: a small Python API (3 features, 2 sessions, about $1.77). The real coder recorded RED before claiming and found and fixed a crash; the real tester replayed, probed, used coverage and the ratchet, and filed a proposal.
- Not exercised against real projects: jest, vitest and nyc runs, the whole Go path (profile parsing is tested with a hand-written profile), parallel coders with examples.

### Known limits
- No Playwright adapter: `web` projects are replayed at the endpoint level only.
- The `http` adapter always sends JSON (`raw_body` is not implemented), so a malformed body cannot be sent.
- Coverage is attributed per session, not per feature; a regression in a batch fails every feature passed in that session.
- Mutation testing and a static "test has no assertion" check (M11) are not implemented.
