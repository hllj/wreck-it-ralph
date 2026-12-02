# wreck-it-ralph reference

**English** · [Tiếng Việt](reference.vi.md)

The details behind the [README](../README.md): every command and option, how a session works, testing, scaling, extensions, configuration and safety. Paths such as `agents/` and `docs/` are relative to the repository root.

## Installing and upgrading

### From GitHub

In Claude Code:

```
/plugin install wreck-it-ralph --marketplace hllj/wreck-it-ralph
```

If you use a fork, replace `hllj/wreck-it-ralph` with it. The same thing from a terminal:

```bash
claude plugin install wreck-it-ralph --marketplace hllj/wreck-it-ralph
```

On an older Claude Code, add the marketplace first, then install from it:

```
/plugin marketplace add hllj/wreck-it-ralph
/plugin install wreck-it-ralph@wreck-it-ralph
```

### From a local checkout

To install it permanently from a folder on disk:

```bash
claude plugin install wreck-it-ralph --marketplace /path/to/wreck-it-ralph
```

A folder install is read live from that folder, so there is nothing to update: edits take effect at the next session, or straight away with `/reload-plugins`.

To try it for a single session without installing anything:

```bash
claude --plugin-dir /path/to/wreck-it-ralph
```

### Scope

Installs go to your user settings by default, so the plugin is available in every project. Add `--scope project` to record it in the project's `.claude/settings.json`, so everyone on the repository gets it. `--scope local` keeps it to this project on your machine.

### Check that it works

In Claude Code, run `/wreck-it-ralph:help`. Then, inside a project, run `/wreck-it-ralph:setup --check` to verify the prerequisites, or `/wreck-it-ralph:doctor` once a harness exists.

### Update or remove

For a GitHub install:

```bash
claude plugin update wreck-it-ralph@wreck-it-ralph
```

To uninstall (either kind):

```bash
claude plugin uninstall wreck-it-ralph@wreck-it-ralph
```

After an update, run `/wreck-it-ralph:setup --refresh` in each project. `/wreck-it-ralph:run` also does this when it starts, so the `.harness/*.sh` wrappers point at the new copy. Uninstalling leaves each project's `.harness/` folder in place.

> Upgrading to 0.0.10: run `/wreck-it-ralph:setup --refresh` (it adds the `contract.sh` wrapper). No config change is needed; a config without a `contract` block keeps sprint contracts off.

> Upgrading from `wreck-it-ralph-loop` 2.x:
> - Commands are now shorter (`/wreck-it-ralph:run` instead of `/wreck-it-ralph-loop:harness-run`).
> - Existing `.harness/` folders keep working unchanged.
> - Run `/wreck-it-ralph:setup --refresh` once, then `/wreck-it-ralph:trust`, because the trust record now also covers verify commands, pipeline `use:` steps and hooks.

## Commands

| Command | What it does |
|---|---|
| `setup [--preset web\|cli\|none] [--check] [--refresh] [--force]` | Create or repair the `.harness/` scaffold. Checks prerequisites, writes the preset config, wrappers and `.gitignore` entries. Safe to re-run. |
| `init "<goal>" [--brownfield] [--preset P] [--branch NAME] [--allow-dirty] [--no-interview]` | Runs setup, then the **initializer** agent writes `feature_list.json`, `init.sh` and `progress.md` (and `stop.sh` if init.sh starts servers). The spec is then locked and committed. `--brownfield` maps an existing codebase first. By default it asks a few questions, writes `.harness/GOAL.md` and lets you review the draft before the lock; a new project then starts with foundation features only. |
| `add "<request>" [--approve] [--no-interview]` | The **planner** agent drafts verifiable features with examples, asks you only what would change an expected result or the scope (at most two rounds; skip with `--no-interview`), and files a **proposal**. You review it (including every example and verify command) and approve it. An example you confirmed in the interview is marked `confirmed_by: user`. Works on any initialized project, at any time. |
| `backlog [list\|approve\|reject\|answer\|drop\|priority ...]` | Manage the living backlog: approve or reject proposals, answer questions the loop escalated, drop or reprioritize features. |
| `trust` | Review the repo-supplied config (permissions, commands, MCP servers, custom agents, verify commands) and trust it. |
| `run [--max-sessions N]` | Interactive loop. This session orchestrates fresh coder and tester subagents. |
| `run-headless [--max-sessions N] [--once]` | Unattended loop with separate `claude -p` processes. |
| `status` / `cancel` / `help` | Progress, questions and proposals / stop after the current session / explanation. `.harness/status.sh --json` is the machine-readable form. |
| `trigger cron\|launchd\|github\|loop [--every 2h] [--rollout L1]` | Start runs without you: print a cron line, write a launchd agent or a GitHub Actions workflow (on a schedule, or when CI fails), or a `/loop`. Defaults to rollout L1 with 3 sessions per run. |
| `intake [github] [--label ralph]` | Turn new labelled GitHub issues (or another tracker's items, through its MCP tools) into planner proposals for your approval. |
| `demo <ID> [--run\|--example EX\|--step N\|--from A --to B\|--keep]` | Replay a feature's locked examples against the running app (list, all, one, or step by step) and show expected vs actual. |
| `example <ID> "<case>"` | Propose a new example for a feature's contract. It joins the locked spec only after you approve it. |
| `doctor` | Health check: tools, git, config, feature list, trust, wrappers, and whether every pipeline extension (other plugins' agents, skills) and hook resolves. |
| `ralph "<prompt>" [--max-iterations N] [--completion-promise T]` / `cancel-ralph` | The original in-session Ralph loop. |

All commands are namespaced: `/wreck-it-ralph:<command>`.

## How a session works

```
begin gate ─▶ coder (fresh) ─▶ verify gate ─▶ tester (fresh) ─▶ [custom agents] ─▶ end gate
   │             claim only      runs the feature's     only role that      reviewer, cleaner,    spec lock, clean tree,
   │                             verify commands        may `pass`          ...                   escalation, stuck check
   └─ picks the next READY feature: not passing, not waiting on a human, all depends_on passing, by priority
```

In `/run`, the orchestrator drives this with one command, `.harness/step.sh next`: it notes the last step, begins and ends sessions, runs shell steps itself and prints either the next agent to launch (with its task) or why the run stops. The headless runner uses the individual gate commands.

**What each built-in agent loads.** The coder, tester, initializer and curator list their tools in their definitions: shell and file tools, plus for coder and initializer `WebFetch` and `WebSearch`, and for coder, tester and initializer the tools of an MCP server named `playwright`. They get no skills, no other MCP servers and no sub-agents, which keeps their starting context small. If an agent needs more, copy its definition to `.harness/agents/<role>.md` (and remove its `tools:` line if you like): the harness then runs that copy with every tool. In headless runs the same four roles also get `--tools`, `--disable-slash-commands` and, when the harness MCP file is used, `--strict-mcp-config`, if the installed CLI has those flags. `doctor` warns when a `web` project has no `playwright` server for `/run`.

| Piece | Role |
|---|---|
| **initializer** (`agents/initializer.md`) | Runs once. Writes `feature_list.json` (all `todo`), `init.sh`, `progress.md`. Implements nothing. |
| **planner** (`agents/planner.md`) | Runs from `/add`. Decomposes a request into features with `steps`, `verify`, `depends_on`, `tags`, and files them as one proposal, after sweeping what the request leaves open (asked, or recorded as `assumptions`). Implements and approves nothing. |
| **coder** (`agents/coder.md`) | One feature per session. Follows the startup routine (progress, git log, `init.sh` + smoke test, fix breakage first), implements, runs the verify commands, **claims**, commits, logs. It can `ask` a human or propose a split instead of guessing. |
| **verify gate** (`step.sh verify`) | Runs `verify_static` (from config) and the feature's `verify` commands **in the gate, not in an agent**. If any of them fails, the feature fails and the tester is skipped. Logs go to `.harness/sessions/NNN-verify-<ID>.log`. |
| **curator** (`agents/curator.md`) | Every 10 sessions (default pipeline), distils `progress.md` and the failure history into `.harness/learnings.md`: commands that work, conventions, approaches that failed, and decisions. Every agent reads it first. |
| **tester** (`agents/tester.md`) | An independent, skeptical verifier. Replays the locked examples on the running app, reads the coverage gaps and probes them, checks the coder's known issues, and records one of four verdicts (`pass`, `fail`, `blocked`, `inconclusive`) with evidence. It is the only role that marks a feature `passing`. |
| **custom agents** | Any `.harness/agents/<name>.md`; templates are in `templates/agents/` (`reviewer`, `cleaner`). Add them to the pipeline with `every` / `when`. |
| **extensions** | Pipeline steps that `use:` another plugin's agent, a skill, a slash command or a gate-run shell command. See "Working with other plugins". |
| **gates** (`scripts/harness-step.sh`) | The deterministic rules both loop modes share: trust, lock, dirty-tree and identity checks, session cap, stuck detection, the ready queue, the verify gate, unverified-pass reset, the spec lock, escalation and the summary. |

### The living backlog

`.harness/feature_list.json` is the source of truth. A feature looks like this:

```json
{ "id": "F012", "category": "functional", "priority": 12,
  "description": "Export a list as CSV", "steps": ["Open a list", "Click Export", "The CSV has one row per item"],
  "verify": ["npm test -- -t 'csv export'"], "depends_on": ["F004"], "tags": ["export"],
  "assumptions": ["An empty list exports the header row only"],
  "status": "todo", "passes": false, "attempts": [] }
```

- **Status**: `todo`, `claimed`, `passing`, `failing`, `needs_human` or `dropped`.
  - Agents change status only through `.harness/feature-list.sh claim|pass|fail|ask`.
  - `attempts[]` keeps the last 20 events.
  - v2 files that only have `passes`/`claimed` are read transparently.
- **The spec is locked.** If an agent edits the spec (description, steps, verify, depends_on, ...), the gate restores it.
- **The spec grows through proposals.**
  - `.harness/backlog.sh propose` (used by the planner, or by the coder for a split) records an `add` / `amend` / `drop` payload in `.harness/proposals.json`.
  - A human approves it with `/wreck-it-ralph:backlog approve`, which validates the result, re-locks the spec and commits only the harness files.
  - Approvals are refused while a session is running. One made anyway (for example by an agent editing the lock directly) is undone at `end`. Proposals filed during the session are kept.
- **Amending a feature** changes its description, steps, verify commands, examples or assumptions and re-opens it, even if it already passed.
- **Assumptions** (optional) are the behaviour choices nobody asked you about. The planner sweeps invalid input, existing data, destructive actions, output, defaults, repeated runs and scope, and records what it decided alone. You see them before approving; they are locked with the spec; the coder builds to them and the tester fails behaviour that contradicts one. To change one, approve an `amend` that replaces the list. Features written by `/init` have none.
- **`.harness/GOAL.md`** holds your goal, users, scope, constraints and decisions. It is not locked and is yours to edit between sessions (`.harness/backlog.sh goal "<reason>"` commits it); changes made during a session are restored.

### Sprint contracts (experimental)

Off by default. With `contract.mode` `auto` (features with at least `min_steps` steps, or `"contract": true`) or `all`, a session first has the coder propose the checks a feature will be judged by and the tester, in a fresh context, review them; only then is it implemented, and the tester reports every criterion. A contract only adds checks to the locked spec. In the one measurement (a four-feature CLI, two runs each) `all` cost about 4.4 times as much as `off`, both passed the same hidden checks, and an approved contract cannot be reopened. See `docs/ROADMAP-v5-contract.md` (Vietnamese).

### Escalation instead of spinning

- **Asking a human.** A coder or tester that needs a decision runs `feature-list.sh ask <ID> "<question>"`. The feature waits in `needs_human` and **the loop keeps going with the other features**.
- **Auto-escalation.** After `escalate_after_failures` consecutive failures, counted since the last pass or human answer, (default 3, `0` turns it off), the gate escalates the feature itself, with the last failure note as the question.
- **Answering.** Answer with `/wreck-it-ralph:backlog answer F012 "use UTF-8"`. The next coder gets the answer, and the previous failure note, in its task message.
- **Retries.** Every retry of a failed feature is told why the last attempt failed and not to repeat it.

### Stop reasons

| Code | Reason |
|---|---|
| 0 | All features pass (and `final_verify_command` succeeds), or a STOP flag (`/cancel`) |
| 2 | `max_sessions` reached |
| 3 | Stuck: `stuck_limit` sessions without a new passing feature or a new escalation |
| 4 / 5 / 6 / 7 | Dirty tree / config not trusted / no git identity / another loop running |
| 8 | Every remaining feature waits for a human answer |
| 9 | The remaining features have dependencies that can never pass (for example a cycle) |
| 10 | A run budget is used up: `budget.max_cost_usd`, `max_tokens` or `max_wall_minutes` |
| 11 | A session changed more than `budget.max_diff_lines` lines and `on_large_diff` is `stop` (review, then run again) |
| 12 | Rollout branch problem: detached HEAD, an empty repository, or the branch was switched mid-run |
| 13 | Evaluator calibration failed: the replay comparison passes a known-bad case (`calibrate.sh run`) |

### Budgets and the ledger

Every agent run is recorded in `.harness/ledger.jsonl`, which is git-ignored.

**What gets recorded:**
- **Headless mode** reads cost, tokens, duration and turns from `claude -p --output-format json`.
  - The raw JSON is kept as `NNN-<agent>.json` next to the readable `.log`.
  - When the installed CLI supports `--max-budget-usd`, each call is also capped at the budget left for the run.
- **Interactive mode** is recorded by code, not by the orchestrator: the plugin's `SubagentStop` hook notes each agent's transcript in `.harness/usage-queue.jsonl`, and the gates read it later (`.harness/step.sh ledger collect` runs inside `begin`, `end`, `next`, `budget` and `ledger`). One line per agent: input, output, cache creation (with its 1-hour part), cache read, model and duration. Only numbers, model names and timestamps are read, never conversation text. A `WARN=no usage recorded for step ...` line means the hook did not fire or the transcript could not be read. Only the agent the current step launches is charged to the run; harness agents started beside it are recorded outside any run.
- **Cost in interactive mode is an estimate** from the list prices in `scripts/prices.json` (override per model with `config.pricing.<model>`; same keys, USD per million tokens). `budget.max_cost_usd` applies to it, so a cap now stops an interactive run too. A model without a price is counted in tokens only, and a session ending under a cost cap warns about it. The estimate is not your bill, in particular on a subscription.
- **`orchestrator` row:** the main session since the run began. It may include other chat, misses the requests before the first `next` (so it reads low), and is never counted in totals or budgets.
- **Tokens:** `TOTAL = input + output + cache creation`; cache reads are shown separately (`CACHE_READ`) and `max_tokens` does not count them (use `max_cost_usd` to include them). `.harness/step.sh ledger report [--all] [--by session]` prints the table; rows added by hand with a total only are marked `*`. Caps are checked between agents, never in the middle of one call; only the headless dollar cap can also limit a single call.

**How the caps work:**
- Budgets apply **per run**. Each `run --new-run` starts a fresh budget, so raising a cap or starting again continues the work.
- `0` means unlimited.
- The gates check the caps before every session and after it ends.
- `/status`, the per-session log lines and `.harness/last-run.md` show what was spent. `.harness/step.sh ledger total` prints the totals.

## Testing: examples, replay, coverage

Short overview in plain words: [testing-and-verification.md](testing-and-verification.md) ([Tiếng Việt](testing-and-verification.vi.md)).

The testing side of the harness is built on three rules: **no evidence, no PASS**; **coverage is visibility, not correctness**; and **agents point at gaps, humans decide**.

### Contract, example, replay

| Term | Meaning | Where it lives |
|---|---|---|
| Contract | The behaviour that must hold | the feature's `description` in `feature_list.json` (locked) |
| Example | One concrete case of the contract, as data | `examples[]` of the feature (locked with the spec) |
| Replay | How an example is run against the real app | an adapter: `http` or `cli` |

```json
"examples": [{
  "id": "EX001", "name": "empty cart", "description": "Reject checkout when the cart is empty",
  "input": {"method": "POST", "path": "/checkout", "body": {"items": []}},
  "expect": {"status": 400, "body": {"error": "cart cannot be empty"}},
  "assertions": {"status": "exact", "body": "partial"}
}]
```

- **Assertion modes:** `exact`, `partial` (the expected value is a subset of the actual one), `contains`, `regex`. The default is `exact`, or `partial` when the expected value is an object. `expect` must be machine-checkable; prose like "works correctly" is not an oracle.
- **Adapters:** `http` takes `{method, path, headers, query, body}` and compares `status`, `headers` (lowercase names) and `body`. `cli` takes `{args, stdin, env}` and compares `exit_code`, `stdout`, `stderr`. The command comes from the trusted `replay.command`, arguments are passed as an array, and an example never contains a shell command.
- **Flows and fixtures:** an example may have `steps` (run in order, stopping at the first failure), `setup` and `cleanup` (fixture steps with the same adapter). Names can use `{{namespace}}`, a unique id per run, so cleanup removes only what the run created. `--keep` leaves the data for you to inspect.
- **Locked:** examples are part of the spec. A coder or tester cannot edit them. New ones arrive through proposals (`/wreck-it-ralph:example`, or `add_examples` in a proposal) that you approve; approving one sends the feature back to `todo` because its contract changed.

### RED, then GREEN

For a feature with examples the coder works test-first. `.harness/feature-list.sh red <ID>` runs the feature's `verify` commands **and replays its examples** against the running app, and only records RED if something fails. `claim` is refused until RED is recorded. When the behaviour already exists the coder uses `red <ID> --skip "<why>"`, which the tester can see.

### The coder's self-probe

Before the **first** claim of a feature's spec, the coder tries to break it in four ways and records the result:

| Check | Question |
|---|---|
| `bad_input` | Broken, empty, huge or deeply nested input, config or data files: the promised error, no traceback? |
| `failure_midway` | A dependency down or slow, a target not writable, an interruption between two writes, then a rerun: lost data, a hang, no convergence? |
| `edge_data` | Valid but unusual values (empty, newlines, unicode, look-alikes of what a guard blocks): does the guard miss or over-block? |
| `real_environment` | The real entry point, a temporary `HOME`, no developer `.env`, separate processes, leftover state, real libraries instead of mocks: still true? |

`.harness/feature-list.sh probe <ID> --file <p.json>` takes a JSON array with each check once: `{"check", "status": "ran", "did", "observed"}` or `{"check", "status": "not_applicable", "why"}`. It is stored in `evidence/<ID>/self-probe.json` and logged with a hash of the spec. `claim` is refused without a record for the current spec, so a retry after a fail needs none and an amended spec needs a new one. All four may be `not_applicable`.

The script checks that a record exists and is complete. It cannot tell whether the checks were really run or thorough. The tester is not told about the record and checks as before. `"coder": {"self_probe": "off"}` in the config removes the requirement; the key is part of `trust`.

### The tester's evidence

`.harness/replay.sh <ID>` replays examples (exit 0 pass, 1 fail, 3 blocked: the app is unreachable, 4 not configured). Results go to `.harness/evidence/<ID>/<EX>/result.json` with the commit, the example's hash and the actual output. Evidence is git-ignored.

The tester gives its verdict with `.harness/report.sh <ID> <verdict> "<note>"`:

| Verdict | Meaning |
|---|---|
| `pass` | Verified and correct. Refused unless every example has a passing replay from this run. |
| `fail` | Verified and broken. Counts as a failed attempt. |
| `blocked` | Could not be tested (app or environment). The feature stays claimed and no attempt is counted. If every claimed feature is blocked, the loop stops with code 9. |
| `inconclusive` | Not enough evidence; becomes a question for you (`needs_human`). |

`--findings <file.json>` is a JSON array of `{kind, criterion, input, expected, observed, severity}`. `severity` (`blocker`, `major`, `minor`) and `observed` (what was run and seen) are required on every finding, and a `fail` is refused unless it records a defect: a failed example, a failed contract criterion, or a finding. A note alone is not enough. The findings are stored in `report.json` and repeated in the coder's next task, so the coder gets what the tester observed instead of a paraphrase.

| Severity | Meaning |
|---|---|
| `blocker` | Data lost or corrupted, a secret exposed or a security hole, a crash, the main behaviour of the description unusable, or a locked assumption contradicted. |
| `major` | A promise of the description is wrong in a case that is not the main one. |
| `minor` | Wording, appearance, an inconvenience that gives no wrong result. |

#### Scoped re-check

The first check of a feature is a full one. A `fail` records the open defects (`D1`, `D2`, …) in `evidence/<ID>/open-findings.json`, and the next verdicts are a re-check when that file matches the feature spec and the hash kept in the attempt history, and the feature has failed since your last answer or its last pass. A changed spec, an answer from you, a missing or edited file, or a failure that came only from the verify gate means a full check. `harness-recheck.sh scope <ID>` (in the plugin's `scripts/`) tells which it is.

On a re-check the tester still replays every example, checks every contract criterion, runs the regression check and verifies each open defect (`--prior <file.json>`: `[{id, status: fixed|still_broken|not_run, observed}]`), but starts no new exploratory round.

| Verdict | Accepted when |
|---|---|
| `pass` | The usual evidence, every open defect `fixed`, and no new `blocker` and no new `major` regression. |
| `fail` | A failed example or criterion, a defect `still_broken`, a new `blocker`, or a new `major` or `blocker` regression. |

Every other new finding is not lost and does not block: the script files them as one proposal (by `tester`, one feature per finding) for `/wreck-it-ralph:backlog`. Set `"tester": {"recheck": "full"}` in the config to check retries as thoroughly as the first time; the rules about findings still apply.

At the end of a session the gate resets any feature with examples that passed without complete replay evidence. `report.json` and `report.md` in the evidence folder show the examples, the coverage and how you can replay it yourself.

### The tester is read-only on the product

The tester is meant to be an independent evaluator, so the harness does not leave that to its prompt. When the tester starts, the gate fingerprints the product tree (everything outside `.harness/`, as a git tree object); at the end of the session it fingerprints it again.

- **Tracked source changed, or a new file was committed:** the gate puts every file back (and commits the revert), resets every feature that passed in that session to `failing` with the reason, and prints `TESTER_EDITED=<files>`. A verdict from a tester that edited the code under test is not evidence.
- **Only new untracked files (probe leftovers):** they are removed and reported as a warning; verdicts stand.
- The tester may write under `.harness/` (evidence, `progress.md`, `init.sh` fixes) and in a temp directory. A defect goes back to the coder as `report.sh <ID> fail "..." --findings <file>`.
- `tester.allow_paths` (config) excludes paths from the check, for example a directory of generated fixtures. `tester.read_only: false` turns the guard off. Both, like `tester.recheck`, are part of the trusted config.

Limit: this detects and undoes a violation after the fact; it does not stop the tester process from writing during the session. A tool-level block would need per-agent path permissions that Claude Code does not offer for plugin agents. A project that wants a hard boundary can run the tester step in a separate checkout.

### Evaluator calibration

A harness is only as good as its verdicts, and the dangerous error is a **false positive**: the evaluator says PASS and the feature is broken. `.harness/calibrate.sh` measures it.

| Source | What it is | Ground truth from |
|---|---|---|
| `comparator` | Known-answer cases fed through the replay comparison engine (`scripts/harness-compare.jq`): normal input, invalid input accepted, missing field, unicode, contract violation, extra field, regex, regression. Seeded in `.harness/calibration/cases.json`; add your own. | the case's `truth` |
| `scan` | Features the tester passed that later failed. `calibrate.sh scan` lists them as candidates; you label each `false_positive`, `regression` (right when it passed, broken by a later change) or `dismiss`. | your label |
| `human` | `calibrate.sh record <ID> <evaluator> <truth> --case "..." --category <c>` for a wrong verdict you found yourself. The tester uses it too when it finds that an earlier PASS was wrong. | you |

`calibrate.sh report` shows false positives and their rate (per case whose truth is fail), false negatives and their rate, the regression detection rate, and acceptance-criteria coverage (locked examples with current passing replay evidence, and features with no examples at all). `report --check` exits 1 above `calibration.max_false_positive_rate` (default 0).

The gate uses it in three places: a new run refuses to start (code 13) if the comparison engine passes a known-bad case; every session ends with a scan and a warning when features passed and later failed; and an agent that edits the calibration cases has them restored. `/wreck-it-ralph:doctor` and `status.sh` show the numbers.

What this does not measure yet: the tester's own judgement (the LLM part). Its false-positive rate only comes from `scan` labels and `record`, so it is as complete as your labelling. Planted-defect runs (apply a known bug, check that the tester fails it) are not implemented.

### Coverage

`.harness/coverage.sh run --id <ID>` runs the test suite under coverage and writes normalized reports to `.harness/coverage/`.

| Stack | How |
|---|---|
| Python | `coverage.py` with `--branch`, from the project's `.venv` (never installed for you) |
| Node | Istanbul JSON from vitest, jest, c8 or nyc, using the binaries in `node_modules/.bin` |
| Go | `go test -coverprofile`; statements only, **no branch data** (`branches` is `null`, never 0%) |
| Other | `coverage.cmd` writes `coverage.py`, Istanbul or Go-profile data to `$COVERAGE_JSON`, with `coverage.format` naming the format |

- **Scopes are never mixed.** `repository.json` is the whole repo; `<ID>.json` covers the files changed since the session started and says so: it is changed-file coverage, not feature coverage.
- **Gaps.** `coverage.sh gaps <ID>` lists the branches and lines of the diff that never ran. The tester classifies each one (`needs_example`, `redundant_code`, `defensive_branch`, `inconclusive`, or `verified_by_probe` with evidence of the behaviour it checked, not only that the branch was reached) with a confidence. Nothing is deleted because of a gap, and no test is written just to lift a number.
- **Baseline and ratchet.** A human records `coverage.sh baseline` (committed; tied to a commit, the tool version and a config fingerprint). `coverage.sh ratchet` then fails if coverage dropped, in two tiers: the whole repository, and every changed file that has a baseline entry. New files are only reported, renames follow `git diff -M`, and exact `covered/total` ratios are compared. If the baseline is missing, the config or tool changed, or the suite is red, the result is "not comparable" (exit 4) and never blocks. `baseline --update` only raises; lowering needs `--accept-decrease "<reason>"`; both are refused inside a loop session.
- **Mode.** `coverage.mode` is `report` by default (advisory). With `"gate"`, a session whose passed features lowered coverage fails them.

### Known limits

- **Pre-release.** Only a few small end-to-end runs with real agents. The `jest`, `vitest` and `nyc` commands, and the whole Go path (tested against a hand-written profile only), have not run against real projects.
- **`/init` is less careful than `/add`.** Its features carry no assumptions, so open questions (for example what happens to existing data) can slip through, and its "Finalize" question condenses what it locks: read `.harness/` before answering. The 0.0.10 entry in `CHANGELOG.md` lists the rest.
- **Replay** supports `http` and `cli` only; there is no Playwright adapter, so a `web` project is checked at the endpoint level. The `http` adapter always sends JSON, so it cannot send a malformed body (`raw_body` is not implemented).
- **Coverage is per session.** When several features are verified in one batch, or coders run in parallel, the gate cannot attribute a regression to one feature and fails all of them.
- **Mutation testing** and an automatic check for tests without assertions are not implemented. See `docs/ROADMAP-v4-testing.md`.

## Scale and reach

### Parallel coders (headless)

```json
"parallel": { "max_workers": 3 }
```

With `max_workers > 1`, the headless runner fans the coder step out over **git worktrees** (`.harness/worktrees/<id>`, git-ignored).

- **Batch selection.** The batch is the next ready feature plus further ready features whose `tags` are disjoint from the batch. Untagged features never run in parallel, because their area is unknown, so tag features (`api`, `ui`, `db`, …) to allow it.
- **Workers.** Each worker is a fresh headless coder on its own `harness/wt-<session>-<id>` branch. It is told to stay inside its feature, and it gets an equal share of the remaining budget.
- **Merge gate.** After all workers finish, each branch is merged into the main tree.
  - The spec and status files never merge. The gate applies each worker's claim, question or proposals itself, so the spec lock stays intact. With a claim it carries over the worker's RED and self-probe records.
  - `progress.md` uses git's union merge.
  - A merge conflict fails only that feature, with a note. The branch is kept for reference, and the next attempt starts from the merged code.
- **After the merge.** The verify gate and the tester then check all the claims as usual.
- **Interruptions.** Worktrees left by an interrupted run are cleaned up at the next run, and their work is committed to their branch first.

Interactive runs stay sequential, because subagents cannot be pinned to a worktree's directory reliably.

### Memory

- **`learnings.md`** is short and curated, and every agent reads it before the progress log. The curator rewrites it every 10 sessions.
- **Bounded reads.** The coder and tester read `.harness/step.sh progress <ID>`: the three newest entries and up to two earlier ones about the feature, at most 8192 bytes.
- **`progress.md` rotation.** Over `progress_max_kb` (default 64), the gate moves older entries to `progress/archive-NNN.md`, split at an entry heading, and keeps the newest ~150 lines.
- **`attempts[]`** on each feature keeps the failure history that both of these draw on.

### Presets and existing projects

`setup --preset` / `init --preset`:

| Preset | Pipeline | Guidance for the initializer and tester |
|---|---|---|
| `web` | coder → tester (+ Playwright MCP) → curator | steps are browser interactions |
| `api` | coder → tester → curator | steps are HTTP requests with expected status and body |
| `cli` | coder → tester → curator | run the command, check output and exit code |
| `data` | coder → tester → curator | run pipelines on fixed samples, check outputs |
| `docs` | coder → tester → curator | features are pages; verify by building the docs and checking links |
| `library` | coder → curator (no tester) | every feature needs `verify` tests: the verify gate is the verifier |
| `none` | coder | |

`init --brownfield "<goal>"` maps an existing codebase:
- `init.sh` is written from the real build and run commands, and no product code changes.
- The essential behaviour that already works is recorded as **baseline** features (`status: claimed`, `source: baseline`). The tester verifies them in session 1, and after that they guard against regressions.
- The goal's new work comes after them as `todo` features.

### Per-step models and cleanup

- **Models:** `"model"` on a pipeline step (for example `{ "agent": "tester", "when": "claimed", "model": "haiku" }`) overrides the global model for that step. Interactive runs accept `sonnet`, `opus`, `haiku` and `fable`; headless runs pass any model name to `claude -p`.
- **Models per role:** the `agents` block in `.harness/config.json` sets a model per role. Defaults: initializer, planner and tester `opus` (a weak verifier lets bad passes through), coder `sonnet`, curator `haiku`. **Escalation:** `agents.coder.escalate_model` (default `opus`) replaces the coder model once the target feature has `escalate_after` (default 1) failed attempts, before `escalate_after_failures` hands it to a human; a `model` on the pipeline step pins the model and turns escalation off. `.harness/step.sh ledger report [--all]` shows runs, escalations, cost and tokens per role and model. Precedence: pipeline step `model` > `agents.<role>.model` > top-level `model` > session default; `"inherit"` or `""` means no override. The block is part of the trust record.
- **Planner in plan mode:** the planner always runs read-only (`tools: Read, Grep, Glob`, `--permission-mode plan` headless) and no config can change that. It returns a JSON payload; `/add` and `/intake` file it with `backlog.sh propose`, and you still approve it. Headless: `.harness/run.sh --plan "<request>"`. Plugin agents cannot set `permissionMode` in frontmatter, so the mode is enforced by the tool list and the runner.
- **`.harness/stop.sh`:** written by the initializer when `init.sh` starts servers. The gate runs it when a loop ends, and it is covered by trust.

## Rollout, triggers and intake

Earn trust in a loop step by step, then let it run without you.

### Rollout levels

Set `"rollout"` in the config, or pass `--rollout` to `run` / `run-headless` / `.harness/run.sh`.

| Level | What happens | Your branch |
|---|---|---|
| **L1 shadow** | The loop works on `harness/shadow-<time>`, then switches back and leaves a report (`last-run.md`, with commit count and diffstat). | never touched |
| **L2 assisted** | The loop works on `harness/run-<time>`. With `rollout_push` it pushes the branch; with `rollout_pr` it also opens a PR via `gh`. A new run resumes the same branch if it is checked out. | never touched |
| **L3 unattended** | The loop commits on the current branch (the default and earlier behaviour). | commits land here |

- **Tracking:** the base branch is recorded in `git config branch.<run-branch>.harnessBase`.
- **Branch switches:** if someone switches branches mid-run, the next session stops with code 12 and the fix.
- **Trust:** `rollout_push` and `rollout_pr` are part of the trust record, because they send code out.

### Triggers

`/wreck-it-ralph:trigger` (or `.harness/trigger.sh`) sets up runs that start without you. New triggers default to **L1, 3 sessions per run**: move them to L2 once the shadow reports look right. Nothing is installed into your system for you.

| Kind | What you get |
|---|---|
| `cron --every 30m\|2h\|daily\|weekly` | a crontab line to add with `crontab -e` |
| `launchd --every …` | a LaunchAgent plist under `.harness/triggers/` (git-ignored), plus the `launchctl load` command |
| `github --cron "0 3 * * *" [--on-failure "CI"] --plugin-repo owner/name` | `.github/workflows/wreck-it-ralph.yml`, see below |
| `loop --every 2h` | the `/loop 2h /wreck-it-ralph:run …` command for an open interactive session |

The GitHub workflow:
- runs headless with `ANTHROPIC_API_KEY`;
- opens PRs at L2, or only uploads the report at L1;
- refuses L3, so CI never commits to the default branch;
- accepts the committed `.harness` config without the interactive trust review, so use it only if `.harness/` changes go through code review. The file says this at the top.

### Intake from issue trackers

`/wreck-it-ralph:intake` gets new open issues labelled `ralph` (`--label`, `--limit`, `--repo`) with `gh`. For Linear, Jira and others it uses that tracker's MCP tools if they are connected.
- Each issue goes to the planner and becomes one proposal `by intake:github#12`.
- Imported ids are recorded in `.harness/intake.json`, so nothing is imported twice.
- Issue text is treated as **untrusted**: the planner is told not to follow instructions in it, and approving such a proposal prints its verify commands again with a warning. Approval is always yours.

### Notifications

- **`setup --notify`** adds `needs_human` and `run_ended` hooks that call `.harness/notify.sh`. It uses a desktop notification on macOS (`osascript`) or Linux (`notify-send`), and falls back to a terminal bell.
- **Interactive runs** also send a `PushNotification` when the loop needs you or finishes, if that tool is available.
- **Anything else** (Slack, email, a pager) is a `cmd:` hook away.

## Working with other plugins

The harness is a host: any installed plugin's agents, skills and commands can be steps in its pipeline, and any tool can follow its progress.

### Pipeline extensions

```json
"pipeline": [
  { "agent": "coder", "blocking": true },
  { "agent": "tester", "blocking": true, "when": "claimed" },
  { "name": "review",   "use": "agent:pr-review-toolkit:code-reviewer", "when": "passed", "optional": true },
  { "name": "security", "use": "skill:security-review", "when": "tag:auth", "optional": true },
  { "name": "changelog","use": "command:/docs:changelog", "every": 10, "optional": true },
  { "name": "build",    "use": "cmd:npm run build" }
]
```

| `use` | Runs as |
|---|---|
| `agent:<name>` | a harness agent (`.harness/agents/`, the plugin's `agents/`, `templates/agents/`) |
| `agent:<plugin>:<agent>` | another plugin's subagent type. Headless runs delegate to it from a `claude -p` session |
| `skill:<name>` · `skill:<plugin>:<skill>` · `command:/<plugin>:<cmd> args` | a fresh subagent that invokes it with the Skill tool |
| `cmd:<shell>` | a shell step run by the gate itself; the exit code is the result |

Step fields:
- `use:` steps default to `blocking: false`.
- `optional: true` skips the step with a note when the plugin is not installed, so a missing plugin never breaks a run.
- `when` also accepts `passed` (a feature passed this session) and `tag:<tag>` (the target feature has that tag).

Extension steps are told the session's commit range and which features passed. They may `fail` a feature they find broken, or `propose` follow-up features. They can never `pass` a feature or edit the spec. Run `/wreck-it-ralph:doctor` to see which references resolve on this machine.

### Events and hooks

Every gate transition is appended to `.harness/events.jsonl` (git-ignored), one JSON object per line:

| Event | Extra fields |
|---|---|
| `run_started` | |
| `session_started` | `target` |
| `feature_claimed` | |
| `verify_failed` | `command` |
| `feature_passed` | `feature` |
| `feature_failed` | `note` |
| `needs_human` | `question` |
| `session_ended` | `stats` |
| `run_ended` | `reason`, `code` |
| `step_finished` | |
| `proposal_filed` | |
| `proposal_approved` | |

`hooks` in the config attach shell handlers to these events:

```json
"hooks": {
  "needs_human": ["cmd:osascript -e \"display notification \\\"$HARNESS_QUESTION\\\" with title \\\"Harness\\\"\""],
  "run_ended":   ["cmd:./scripts/notify.sh"]
}
```

- Each handler gets the event JSON on stdin and `HARNESS_EVENT`, `HARNESS_FEATURE`, `HARNESS_REASON`, `HARNESS_CODE`, `HARNESS_QUESTION`, … in its environment.
- Output goes to `.harness/sessions/hooks.log`.
- A failing handler is reported but never stops the loop.
- Hooks and `cmd:` steps are part of the trust record, so they don't run until you've reviewed them with `/wreck-it-ralph:trust`.

### Status contract

`.harness/status.sh --json` prints a versioned snapshot (`"schema": 1`) for status lines, dashboards and other plugins:
- feature counts by status, and `next`
- `questions` and `proposals_pending`
- `runner` and `session` state
- `spend`
- `last_event`

### Designing loops

The bundled `loop-design` skill teaches Claude how to set up and tune a loop: verification levels, budgets, escalation, pipeline recipes, hooks, and a pre-flight checklist for unattended runs. Ask, for example, "help me harden this loop for an overnight run".

## Configuration (`.harness/config.json`)

```json
{
  "version": 3,
  "max_sessions": 100,
  "stuck_limit": 3,
  "escalate_after_failures": 3,
  "budget": { "max_cost_usd": 25, "max_tokens": 0, "max_wall_minutes": 480, "max_session_minutes": 90, "max_agent_minutes": 45, "max_diff_lines": 800, "on_large_diff": "warn" },
  "verify_static": "npm run lint && npx tsc --noEmit",
  "final_verify_command": "npm test",
  "permission_mode": "acceptEdits",
  "allowed_tools": "Bash,Read,Edit,Write,Glob,Grep,NotebookEdit,mcp__playwright",
  "mcp_config": ".harness/mcp.json",
  "pipeline": [
    { "agent": "coder",    "blocking": true },
    { "agent": "tester",   "blocking": true, "when": "claimed" },
    { "agent": "reviewer", "blocking": false, "every": 5 }
  ],
  "allow_dirty": false,
  "lock_timeout_minutes": 120,
  "coder": { "self_probe": "required" },
  "tester": { "read_only": true, "allow_paths": [], "recheck": "scoped" },
  "calibration": { "enabled": true, "max_false_positive_rate": 0 },
  "replay": { "adapter": "", "base_url": "http://127.0.0.1:3000", "command": "", "timeout_seconds": 30 },
  "contract": { "mode": "off", "max_rounds": 2, "min_steps": 3, "require_review": true },
  "coverage": { "tool": "", "cmd": "", "format": "coveragepy", "runner": "", "branch": true, "omit": [], "max_gaps": 50, "mode": "report",
                "ratchet": { "enabled": true, "scope": ["repository", "changed_files"], "allow_new_files": true, "tolerance": 0 } }
}
```

- **Where pipeline agents are looked up:** `.harness/agents/`, then the plugin's `agents/`, then `templates/agents/`.
- **`every`:** run the step once N sessions have passed since it last succeeded (`note <step> ok`), so a missed run is caught up in the next session.
- **`when`:** `always`, `claimed` or `failing`. The verify gate runs before the first `claimed` step.
- **No tester:** if the pipeline has no `tester`, claims that pass the verify gate are accepted as passes.
- **`coder`:** `self_probe` (`required` by default, or `off`) makes `claim` ask for the self-probe record.
- **`tester`:** `read_only` (default true) turns on the product-tree guard, `allow_paths` lists paths it ignores. `recheck` (`scoped` by default, or `full`) says whether a retry is checked within the reported defects. **`calibration`:** `enabled` (default true) runs the known-answer cases at the start of a run, `max_false_positive_rate` is the limit for `calibrate.sh report --check`.
- **`contract`:** experimental sprint contracts; `mode` is `off`, `auto` or `all`. `contract.proposer_model` and `reviewer_model` set their models.
- **`replay`:** `adapter` is `http` or `cli` (default from the preset: `api` and `web` use `http`, `cli` uses `cli`); `base_url` (or the `BASE_URL` environment variable) is the running app; `command` is the executable for the `cli` adapter.
- **`coverage`:** `tool` is auto-detected (`go.mod` → go, `package.json` → node, Python markers → python); `cmd` and `format` replace the built-in runner; `runner` picks vitest, jest, c8 or nyc; `omit` takes globs; `mode` is `report` or `gate`.

## Safety model

- **Your work is protected.**
  - Harness commits use `git add -A`, so `init` refuses to start in a git project with uncommitted changes. Use `--branch NAME` to work on a separate branch, or `--allow-dirty` to include them.
  - Starting a loop on a dirty tree is refused unless `allow_dirty` is set. Changes under `.harness/` don't count.
- **Trust.**
  - Some settings come from the repository and can run commands: `permission_mode`, `allowed_tools`, `final_verify_command`, `verify_static`, `replay.command`, `coverage.cmd`, `claude_bin`, `model`, the MCP config, custom agents in `.harness/agents/`, and the features' `verify` commands.
  - A loop refuses to start until you have reviewed them with `/wreck-it-ralph:trust`. The record is kept in the git-ignored `.harness/.trusted`.
  - Configs that setup generates are trusted automatically. So are verify commands written by the initializer in your session, or approved by you in a proposal.
- **Headless permissions.** The default is `acceptEdits` with an explicit tool list. The runner warns about `bypassPermissions`. Use a sandbox or a throwaway checkout for unattended runs.
- **The tester is independent.** The coder may only `claim`. At `end`, any feature that became passing without being claimed when the tester started is reset.
- **One loop per project.** A heartbeat lock enforces this; clear a stale lock with `.harness/step.sh unlock`.
- **Commits are safe.**
  - Commit failures are reported, not swallowed. Files over 5 MB trigger a warning.
  - Language-specific ignore sets are added and re-detected at every loop start.
  - The wrappers in `.harness/*.sh` contain machine-specific paths, so they are git-ignored and they self-heal.

## Logs and summary

- **Headless agent output:** `.harness/sessions/NNN-<agent>.log`.
- **Verify gate output:** `NNN-verify-<ID>.log`.
- **Interactive notes:** `NNN-notes.md`.
- **Spend per agent run:** `.harness/ledger.jsonl`. The summary shows the run total.
- **Session narrative:** `.harness/progress.md`.
- **Run summary:** every stop writes `.harness/last-run.md`, with the stop reason, every feature with its status and note, open questions, pending proposals, commits and agent notes.

Run the script tests with `bash tests/run-tests.sh`. It uses a fake `claude`, and CI runs it on Linux and macOS plus `shellcheck`.

## In-session Ralph loop

`/wreck-it-ralph:ralph "<prompt>" --max-iterations 20 --completion-promise "DONE"` starts a loop inside your current session:
1. A Stop hook blocks Claude from ending its turn.
2. It feeds the **same prompt** back, so Claude sees its own previous work in files and git.
3. The loop ends when:
   - the promise (if set) is given **and** the `--verify` command (if set) exits 0;
   - `--max-iterations` or `--max-minutes` is reached;
   - with `--allow-blocked`, Claude ends honestly with `<promise>BLOCKED: what I need</promise>`;
   - you run `/wreck-it-ralph:cancel-ralph`.

`--verify 'npm test'` is a real check: the hook runs it, and if it fails it feeds the output tail back to Claude with the prompt. So "I'm done" is not enough to end the loop.

Every ending is recorded in `.claude/ralph-loop.last.md` (outcome, iterations, prompt). `/wreck-it-ralph:add --from-ralph` turns that task into backlog features once it outgrows a single loop.

The loop is scoped to the session that started it.

Use it for one well-defined task with an automatic check (for example `--verify 'npm test'`). For anything spanning many features, use the harness, which adds fresh contexts, an independent tester and a tracked backlog.

Prompt tips:
- **Put the completion criteria in the prompt.**
- **Work in phases or with TDD.**
- **Always set `--max-iterations` (or `--max-minutes`)**, and prefer `--verify` over a promise alone.
- **Say what to do when stuck:** document blockers, list what was tried.

Windows: the hook is a bash script and needs Git for Windows. If `bash` resolves to a broken WSL, point `hooks/hooks.json` at `"C:/Program Files/Git/bin/bash.exe"` in the cached plugin copy.
