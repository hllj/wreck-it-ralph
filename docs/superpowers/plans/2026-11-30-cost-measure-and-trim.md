# Cost Measurement and Trimming Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Record the cost of every harness agent in code, and cut the context each agent and the orchestrator carry, without changing models or how work is judged.

**Architecture:** A `SubagentStop` hook only queues a pointer to the transcript; `scripts/harness-usage.sh` parses queued transcripts later and upserts one ledger line per agent. Agent frontmatter and headless flags restrict tools. Two new gate commands, `step.sh progress` and `step.sh next`, replace whole-file log reads and the orchestrator's per-step command chain.

**Tech Stack:** bash 3.2, git, jq. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-11-30-cost-measure-and-trim-design.md`

## Global Constraints

- `bash` 3.2, `git`, `jq`; macOS and Linux. No new dependencies.
- All 675 existing checks keep passing; a check changes only when this plan changes the behaviour it asserts.
- A harness installed by an older version still works after `/wreck-it-ralph:setup --refresh`.
- Do not change models, effort, escalation, or tester pass/fail rules. `budget.max_tokens` keeps excluding cache reads.
- The hook never fails a session: it always exits 0. Usage collection reads numbers and model names only, never conversation text.
- Estimated cost is always labelled as estimated.
- Commit messages end with the attribution line the session gives.

## Review Focus

1. A queued transcript is missing, half written or has a broken line: no crash; good lines are counted; a missing file stays queued with one warning.
2. The same agent stops twice (resumed) or is collected twice: still one ledger line, with the newest totals.
3. The plugin hook fires in a project without `.harness/`, or inside a headless run: nothing is written.
4. The orchestrator restarts mid-session and calls `next` without `--prev`: the same step is issued again; no session or note is lost.
5. Project and transcript paths contain spaces: queue and collection still work.

---

## File Structure

| File | Responsibility |
|---|---|
| `tests/lib.sh` (new) | shared test helpers, moved out of `run-tests.sh` |
| `tests/cases-cost.sh` (new) | all checks of this plan; runs alone or sourced by `run-tests.sh` |
| `scripts/prices.json` (new) | dated list prices per model |
| `scripts/harness-usage.sh` (new) | parse transcripts, price them, upsert ledger lines |
| `hooks/usage-hook.sh` (new) | queue a transcript pointer |
| `scripts/harness-progress.sh` (new) | bounded excerpt of `progress.md` |
| `scripts/harness-next.sh` (new) | orchestrator's single command, built on existing `step.sh` subcommands |
| `scripts/harness-step.sh` | dispatch new subcommands, ledger totals/report, step state, `every` |
| `scripts/harness-run.sh` | headless flags, `HARNESS_HEADLESS`, note on success, parallel model |

---

### Task 1: Separate test file for fast iteration

**Files:**
- Create: `tests/lib.sh`, `tests/cases-cost.sh`
- Modify: `tests/run-tests.sh` (head, and just before the final `passed:` line), `.github/workflows/ci.yml` (shellcheck glob already covers `tests/*.sh`)

**Interfaces:**
- Produces: `tests/lib.sh` defines `ROOT PASS FAIL LOGD ok bad out_has check new_project st_of set_cfg set_trusted_cfg`, moved unchanged from `run-tests.sh`. `bash tests/cases-cost.sh` runs only the new cases and exits non-zero on failure.

- [ ] **Step 1:** Move the listed helpers into `tests/lib.sh` and source it from `run-tests.sh`.
- [ ] **Step 2:** Create `tests/cases-cost.sh`: source `lib.sh` only when `check` is undefined, print the summary and set the exit code only when run directly (`[[ "${BASH_SOURCE[0]}" == "$0" ]]`). Source it from `run-tests.sh` before the summary.
- [ ] **Step 3:** Run `bash tests/cases-cost.sh`. Expected: `passed: 0  failed: 0`, exit 0.
- [ ] **Step 4:** Run `bash tests/run-tests.sh` (over 10 minutes; run in background). Expected: `passed: 675  failed: 0`.
- [ ] **Step 5:** Commit `test: shared helpers and a separate cost test file`.

---

### Task 2: Collect usage from transcripts

**Files:**
- Create: `scripts/prices.json`, `scripts/harness-usage.sh`
- Modify: `scripts/harness-step.sh` (`ledger_totals`, `ledger_cache_read`, `cmd_ledger`), `scripts/harness-ignores.sh` (add `usage-queue.jsonl`)
- Test: `tests/cases-cost.sh`

**Interfaces:**
- Produces: `.harness/usage-queue.jsonl`, one object per line:
  `{"at","run":int,"session":int,"step":str,"escalated":bool,"agent_id":str,"agent_type":str,"transcript":path,"main_transcript":path,"session_uuid":str}`
- Produces: `harness-usage.sh collect` (also `step.sh ledger collect`), exit 0. It upserts into `ledger.jsonl` by `agent_id`:
  `{at, run, session, agent: step, mode: "interactive", model, escalated?, agent_id, source: "transcript", input_tokens, output_tokens, cache_creation_tokens, cache_creation_1h_tokens, cache_read_tokens, requests, duration_ms, cost_usd?, cost_estimated?: true}`
- `prices.json`: `{"updated":"2026-11-03","models":{"<id>":{"input","output","cache_read","cache_write_5m","cache_write_1h","over":{"prompt_tokens",...same five}?}}}` in USD per million tokens:

| model | input | output | cache_read | write_5m | write_1h |
|---|---|---|---|---|---|
| `claude-opus-5-5` | 4 | 20 | 0.20 | 5 | 8 |
| `claude-sonnet-5-5` | 2 | 10 | 0.10 | 2.5 | 4 |
| `claude-haiku-5-5` (prompt ≤ 100000) | 0.10 | 0.50 | 0.01 | 0.125 | 0.2 |
| `claude-haiku-5-5` (`over`) | 0.50 | 2.50 | 0.05 | 0.625 | 1 |

Rules: group assistant records by `requestId` (fallback `message.id`), take the maximum of each usage field, drop model `<synthetic>`, skip unparsable lines. Strip a `[...]` suffix from model ids. `config.pricing.<id>` overrides the file. Price per request; an unpriced model gives no `cost_usd`. A queue entry stays in the queue while its `run` equals the current run (re-read each time, so a late transcript write is picked up); older entries are removed once recorded. An unreadable transcript stays queued and warns on stderr.

The orchestrator: for the current run, sum `main_transcript` requests with `timestamp` at or after the run start, as one line `agent: "orchestrator"`, `agent_id: "main:<session_uuid>:<run>"`. `ledger_totals`, `ledger_cache_read` and the report's `TOTAL` row exclude `orchestrator`; the report shows its row and says it is not counted and may include other chat. When any row is estimated the report prints `NOTE: cost is estimated from scripts/prices.json (<updated>)`; unpriced models are named in a note.

- [ ] **Step 1: Write the failing checks.** In `cases-cost.sh` add `fx_transcript <file> <model>` writing JSONL with request `r1` as two records (`input 2, cache_creation 1000 (5m), cache_read 2000`, `output` 10 then 50), request `r2` (`input 2, cache_creation 500 (1h), cache_read 3000, output 100`), one `<synthetic>` record with large numbers, and one line `not json`. Add `fx_queue <agent_id> <step> <file>`. In a `new_project 1` with state `{"run":1,"session":1}`:

```bash
check "collect sums requests once"      'S ledger collect; jq -es "map(select(.agent_id==\"a1\")) | length==1 and (.[0] | .input_tokens==4 and .output_tokens==150 and .cache_creation_tokens==1500 and .cache_creation_1h_tokens==500 and .cache_read_tokens==5000 and .requests==2)" .harness/ledger.jsonl'
check "collect prices opus"             'jq -es ".[0] | .cost_usd==0.013016 and .cost_estimated==true" .harness/ledger.jsonl'
check "collect twice keeps one line"    'S ledger collect; [[ $(grep -c "\"a1\"" .harness/ledger.jsonl) == 1 ]]'
check "a grown transcript replaces it"  'append r3 output 100; S ledger collect; jq -es "map(select(.agent_id==\"a1\")) | length==1 and .[0].output_tokens==250" .harness/ledger.jsonl'
check "config.pricing overrides"        'cost_usd follows .pricing["claude-opus-5-5"].output = 0'
check "haiku uses the higher tier above 100k" 'one request with cache_read 200000, output 1000000 costs 2.5 + 200000*0.05/1e6'
check "unknown model has no cost"       'no cost_usd key; report names the model'
check "missing transcript stays queued" 'collect exits 0, warns, queue still has the entry, no ledger line'
check "paths with spaces work"          'same as the first check with "$LOGD/dir with space/t.jsonl"'
check "orchestrator row excluded from totals" 'main transcript older request ignored; TOKENS and COST unchanged; report has a row "orchestrator"'
check "usage queue is git-ignored"      'grep -qxF usage-queue.jsonl .harness/.gitignore'
```

`S` is `.harness/step.sh`; write the prose lines as real `jq` assertions with the numbers shown.

- [ ] **Step 2:** Run `bash tests/cases-cost.sh`. Expected: the new checks fail with `usage: ledger add|total|report`.
- [ ] **Step 3:** Implement `harness-usage.sh` (one `jq -Rn` pass per transcript using `fromjson?`), `prices.json`, the `ledger collect` dispatch, and the totals/report changes. Round `cost_usd` to 6 decimals.
- [ ] **Step 4:** Run `bash tests/cases-cost.sh`. Expected: all pass.
- [ ] **Step 5:** Commit `feat: collect agent usage from transcripts with estimated cost`.

---

### Task 3: The hook, and wiring it into the gate

**Files:**
- Create: `hooks/usage-hook.sh`
- Modify: `hooks/hooks.json`, `scripts/harness-step.sh` (`cmd_task`, `cmd_begin`, `cmd_end`, `ledger`, `budget` dispatch), `scripts/harness-run.sh`, `commands/run.md` (item B.3)
- Test: `tests/cases-cost.sh`

**Interfaces:**
- Consumes: queue format and `ledger collect` from Task 2.
- Produces: `.step_state.json` gains `step_name` (set by `cmd_task` when it returns a task) and `step_escalated` (`agent_model` result for that step).

Hook rules: read stdin JSON; project dir is its `cwd`, else that directory's git toplevel. Exit 0 and write nothing when there is no `.harness/config.json` or `HARNESS_HEADLESS` is set. Accept when `agent_type` starts with `wreck-it-ralph:` or the state has `in_session: true`. In a session, `step`, `run`, `session`, `escalated` come from the state; otherwise `run: 0`, `session: 0`, `step` is the part of `agent_type` after `:`. `transcript` = `agent_transcript_path`, `main_transcript` = `transcript_path`, `session_uuid` = `session_id`. Every error path exits 0.

Gate: call `ledger collect` (output discarded, failure ignored) at the start of `begin`, `end`, `budget`, `ledger total`, `ledger report`. `begin --new-run` collects before it replaces the state. `harness-run.sh` does `export HARNESS_HEADLESS=1`. `run.md`: delete the `ledger add` instruction and say usage is recorded automatically; keep the sentence on budgets and add that `max_cost_usd` now applies, on estimated cost.

- [ ] **Step 1: Write the failing checks.**

```bash
hk() { jq -cn --arg c "$PWD" --arg t "$1" --arg p "$2" '{cwd:$c,session_id:"u1",agent_id:"a9",agent_type:$t,agent_transcript_path:$p,transcript_path:$p}' | bash "$ROOT/hooks/usage-hook.sh"; }
check "hook queues a harness agent outside a session" 'run 0, step "planner" for wreck-it-ralph:planner'
check "hook uses the step name in a session"          'after S begin --new-run; S task coder: step=="coder", run and session from state'
check "hook queues extension agents only in session"  'general-purpose: queued in session, ignored outside'
check "hook is silent without a harness"              'in an empty git repo: exit 0, no .harness created'
check "hook is silent in headless runs"               'HARNESS_HEADLESS=1: queue unchanged'
check "hook survives garbage input"                   'echo "x" | bash "$ROOT/hooks/usage-hook.sh"; exit 0'
check "end records usage without ledger add"          'S end; ledger has agent coder from the queued fixture'
check "max_cost_usd stops on estimated cost"          'set_cfg .budget.max_cost_usd=0.01; S begin prints CODE=10'
check "headless exports the marker"                   'grep -q "export HARNESS_HEADLESS=1" "$ROOT/scripts/harness-run.sh"'
check "/run no longer records the ledger itself"      '! grep -q "step.sh ledger add" "$ROOT/commands/run.md"'
check "plugin registers SubagentStop"                 'jq -e ".hooks.SubagentStop" "$ROOT/hooks/hooks.json"'
```

- [ ] **Step 2:** Run `bash tests/cases-cost.sh`. Expected: the new checks fail.
- [ ] **Step 3:** Implement. `hooks.json` entry: command `bash "${CLAUDE_PLUGIN_ROOT}/hooks/usage-hook.sh"`, `timeout` 10, no matcher.
- [ ] **Step 4:** Run `bash tests/cases-cost.sh`, then the full suite. Expected: all pass.
- [ ] **Step 5:** Commit `feat: record interactive agent usage through a SubagentStop hook`.

---

### Task 4: Real baseline (ask the user first)

**Files:** none in the repo except `docs/superpowers/plans/` notes at the end of this plan.

- [ ] **Step 1:** Ask the user to approve spending (estimated under USD 10 for this and Task 9 together). Do not run without a yes. If refused, record that and go on.
- [ ] **Step 2:** In a scratch directory, set up a small CLI harness with a fixed 3-feature backlog (keep the feature list file for Task 9). Run `/wreck-it-ralph:run` with this checkout loaded (`claude --plugin-dir <repo>`; confirm the flag in `claude --help`).
- [ ] **Step 3:** Verify: `.harness/step.sh ledger report --by session` has one row for every agent call seen in the session, each with a model and cost, plus an `orchestrator` row. If a row is missing, fix before continuing (likely causes: hook input field names, late transcript writes).
- [ ] **Step 4:** Record the report, the first-request context of coder and tester, and orchestrator requests per session.

---

### Task 5: Restrict tools

**Files:**
- Modify: `agents/coder.md`, `agents/initializer.md`, `agents/tester.md`, `agents/curator.md` (frontmatter), `scripts/harness-run.sh` (`run_agent`), `scripts/harness-doctor.sh`, `tests/fake-claude.sh` (`--help` prints `--tools`, `--disable-slash-commands`, `--strict-mcp-config` when `FAKE_SLIM_FLAGS` is set)
- Test: `tests/cases-cost.sh`

**Interfaces:**
- Produces exact frontmatter lines (keep `disallowedTools`):
  - coder, initializer: `tools: Bash, Read, Edit, Write, NotebookEdit, Glob, Grep, WebFetch, WebSearch, Monitor, TaskStop, mcp__playwright__*`
  - tester: `tools: Bash, Read, Edit, Write, Glob, Grep, Monitor, TaskStop, mcp__playwright__*`
  - curator: `tools: Bash, Read, Edit, Write, Glob, Grep`

Headless: only when the step resolves to `$PLUGIN_ROOT/agents/<role>.md` for those four roles and the probed CLI lists the flag: `--tools <that role's frontmatter list without mcp__ entries, comma separated>`, `--disable-slash-commands`, and `--strict-mcp-config` when `--mcp-config` is passed. Read the list from the frontmatter so it is written once. Overrides in `.harness/agents/` and extension steps get none of these.

Doctor: when `preset` is `web`, check for a server named `playwright` in `.mcp.json` or `$HOME/.claude.json` `mcpServers`; if absent, `warn "no MCP server named playwright for /run: coder and tester only get browser tools from a server with that name"`.

- [ ] **Step 1: Write the failing checks:** the four exact lines (`grep -qxF`); headless `--once` with `FAKE_SLIM_FLAGS=1 FAKE_ARGS_LOG` shows `--tools Bash,Read,Edit,Write,NotebookEdit,Glob,Grep,WebFetch,WebSearch,Monitor,TaskStop` and `--disable-slash-commands`, without `--strict-mcp-config` on the cli preset; the web preset adds it; without `FAKE_SLIM_FLAGS` none appear; with `.harness/agents/coder.md` present the coder call has no `--tools`; doctor warns in a web project with isolated `HOME` and stays quiet once `.mcp.json` names `playwright`.
- [ ] **Step 2:** Run `bash tests/cases-cost.sh`. Expected: fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the new file, then the full suite. Expected: all pass.
- [ ] **Step 5:** Commit `feat: load only the tools each harness agent needs`.

---

### Task 6: Bounded progress reads, catch-up `every`, parallel model

**Files:**
- Create: `scripts/harness-progress.sh`
- Modify: `scripts/harness-step.sh` (dispatch `progress`, `cmd_task` line with `n % every`, `cmd_note`), `scripts/harness-run.sh` (note `ok` after a successful step; `run_parallel_coders` passes model and escalated to `record_usage`), `scripts/harness-ignores.sh` (`.step_last.json`), `agents/coder.md` (startup step 2), `agents/tester.md` (procedure step 1), `commands/run.md` (item B.4)
- Test: `tests/cases-cost.sh`

**Interfaces:**
- Produces: `step.sh progress [<ID>]`: entries are blocks starting with `^## `; prints, in file order, the 3 newest plus up to 2 newest earlier entries containing `<ID>` as a whole word; output at most 8192 bytes, and when cut ends with `[cut: full log in .harness/progress.md]`. With no entries it prints the file, same cap.
- Produces: `.harness/.step_last.json` `{"<step>": <session of last ok note>}`. `cmd_task` skips when `n - last < every` (`last` defaults to 0): `SKIP: runs every N sessions`.

Prompt wording: coder and tester replace "read `.harness/progress.md`" with "run `.harness/step.sh progress <target ID>` (the recent entries; `grep` the file when you need older ones)". `run.md` B.4 adds: "A tester that returned a FAIL verdict did its job: note `ok`. `failed` is only for an agent that errored or could not finish."

- [ ] **Step 1: Write the failing checks:** with entries E1..E8 where E1, E2, E3 mention `F001` and E4 mentions `F0010`: `progress F001` contains E2, E3, E6, E7, E8 and not E1, E4, E5; a 20000-byte newest entry yields ≤ 8192 bytes ending in the cut line; a file without `## ` is printed. For `every: 3`: session 2 skips, session 4 with no earlier ok runs; after `S note curator ok x`, sessions 5 and 6 skip, 7 runs; a `failed` note does not reset. Headless fan-out ledger rows for coder have `.model=="sonnet"`. Both prompts contain `step.sh progress`; `run.md` contains `FAIL verdict did its job`.
- [ ] **Step 2:** Run `bash tests/cases-cost.sh`. Expected: fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the new file, then the full suite; update only the checks that assert the old modulo rule or old prompt text. Expected: all pass.
- [ ] **Step 5:** Commit `feat: bounded progress reads; run due steps that were missed`.

---

### Task 7: `step.sh next`

**Files:**
- Create: `scripts/harness-next.sh`
- Modify: `scripts/harness-step.sh` (dispatch), `commands/run.md` (rewrite the loop; keep every stop-code explanation, Notify, Finish and Rules), `tests/run-tests.sh` (the `/run drives the contract loop` check now asserts `step.sh next`)
- Test: `tests/cases-cost.sh`

**Interfaces:**
- Consumes: `begin`, `contract next`, `plan`, `task`, `spawn-info`, `timeout`, `run-step`, `note`, `end`, `ledger collect`, each invoked as a `harness-step.sh` subprocess.
- Produces: `step.sh next [--new-run] [--max-sessions N] [--rollout L1|L2|L3] [--prev ok|failed]`, note text on stdin. Output:
  - the previous session's `end` lines when one ended in this call (`NEEDS_HUMAN`, `WARN`, `VERIFY_FAILED`, `UNVERIFIED_RESET`, `TESTER_EDITED` unchanged), preceded by `SESSION_END=<n> | <stats> | commits <c> | stuck <s>`
  - `ACTION=agent`, `SESSION`, `TARGET`, `STEP`, `TYPE`, `OPTIONAL`, `MODEL` (when set), then `---TASK---` and everything the subagent must receive (for `general-purpose`: the `---PROMPT---` text, a blank line, the task)
  - or `ACTION=stop`, `REASON`, `CODE`
- State: `pending` `{step, blocking, phase, cursor}` in `.step_state.json`.

Behaviour: every call starts with `ledger collect` (failure ignored). `--new-run` begins a run and drops any pending step. With a pending step and `--prev`, note it; `failed` on a blocking step ends the session. With a pending step and no `--prev`, print the same step again. With no session open, `begin` (a non-`continue` decision prints `ACTION=stop`). Contract steps come before pipeline steps; a contract step failure ends the session. Handle `SKIP:` silently (one line on stderr), `TYPE=gate` with `run-step`, `TYPE=missing` with a `skipped` note, `EXPIRED=true` with a `failed` note and end of session. When no step is left, `end`; `NEXT=stop` prints `ACTION=stop`, else begin the next session and continue in the same call.

`end` addition: for each step this session that `next` issued as `ACTION=agent` and has no ledger line, `emit WARN "no usage recorded for step <name> (is the plugin's SubagentStop hook active?)"`.

`run.md` loop: `next --new-run`, then repeat: Agent with `TYPE`, `MODEL`, the task block; then `next --prev ok|failed` with a one-line note, until `ACTION=stop`; then `summary`.

- [ ] **Step 1: Write the failing checks** in `new_project 2`:

```bash
check "next opens a session on the coder"      'S next --new-run: ACTION=agent STEP=coder TYPE=wreck-it-ralph:coder MODEL=sonnet, task has "Target feature: F001"'
check "next without --prev repeats the step"   'same STEP and SESSION; session_count unchanged'
check "next moves to the tester"               'FL claim F001; next --prev ok <<<"done": STEP=tester; notes file has "coder ok: done"'
check "next ends and begins in one call"       'FL pass F001; next --prev ok: SESSION_END=1, STEP=coder, SESSION=2, TARGET=F002'
check "a failed blocking step ends the session" 'next --prev failed: no tester for session 2; SESSION_END=2'
check "next stops when done"                   'claim+pass F002 through next: ACTION=stop CODE=0'
check "next passes begin refusals through"     'dirty tree + --new-run: ACTION=stop CODE=4'
check "next runs cmd steps itself"             'pipeline step use "cmd:touch ran.flag": file created, never ACTION=agent for it'
check "next gives extensions their prompt"     'skill: step: TYPE=general-purpose, task block contains "Use the Skill tool" and "Target feature"'
check "next drives contract steps first"       'contract.mode all: first STEP=contract'
check "end warns about unrecorded usage"       'a session issued by next with an empty queue prints WARN=no usage recorded for step coder'
check "/run uses next"                         'grep -q "step.sh next --new-run" "$ROOT/commands/run.md"'
```

- [ ] **Step 2:** Run `bash tests/cases-cost.sh`. Expected: fail.
- [ ] **Step 3:** Implement `harness-next.sh` and rewrite the loop section of `run.md`; its `allowed-tools` already covers `.harness/step.sh:*`.
- [ ] **Step 4:** Run the new file, then the full suite. Expected: all pass.
- [ ] **Step 5:** Commit `feat: one gate command drives the interactive loop`.

---

### Task 8: Documentation

**Files:** `docs/reference.md`, `docs/reference.vi.md`, `README.md`, `README.vi.md`, `commands/help.md`, `CHANGELOG.md`, `skills/loop-design/SKILL.md`

- [ ] **Step 1:** Document: automatic usage recording and estimated cost; `max_cost_usd` now applying to `/run`; tool restriction, the `.harness/agents/<role>.md` escape and the `playwright` server name; headless no longer loading user skills and MCP for the four roles; `step.sh progress`, `step.sh next`; the new `every` meaning; `config.pricing`. Add an `Unreleased` changelog entry that lists what was not tried with real agents. No version bump.
- [ ] **Step 2:** Run `grep -rnE 'ledger add|every [0-9]+ sessions|--max-tokens' docs/reference*.md commands skills` and fix statements that are now wrong. Run `claude plugin validate .`: Expected `Validation passed`.
- [ ] **Step 3:** Run the full suite. Expected: all pass.
- [ ] **Step 4:** Commit `docs: cost recording, tool limits and the new gate commands`.

---

### Task 9: Real comparison (ask the user first)

- [ ] **Step 1:** Ask before spending, unless the Task 4 approval clearly covered this run too.
- [ ] **Step 2:** Repeat Task 4 with the same feature list on the finished code. Also run one `web` preset feature, or record that it was not tried.
- [ ] **Step 3:** Check: coder and tester start without errors when no `playwright` server exists; their tool list excludes `Skill`; first-request context under 25k (target); at most 5 orchestrator requests per coder-and-tester session; all features pass as in the baseline; no `no usage recorded` warning.
- [ ] **Step 4:** Write the before/after table into `CHANGELOG.md` with its limits (one run each), update the spec status line, commit `docs: measured effect of the cost changes`.
