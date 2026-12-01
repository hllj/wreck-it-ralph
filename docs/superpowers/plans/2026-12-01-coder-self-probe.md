# Coder Self-Probe Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The coder cannot make the first claim of a feature spec without recording what it tried against four classes of defect.

**Architecture:** A new `feature-list.sh probe` command validates the record and logs a `probe` attempt event carrying the spec hash; `claim` requires such an event unless `coder.self_probe` is `off`. The parallel merge gate, which re-claims in the main tree, first carries the worker's `red` and `probe` events over.

**Tech Stack:** bash 3.2, git, jq.

**Spec:** `docs/superpowers/specs/2026-12-01-coder-self-probe-design.md`

## Global Constraints

- `bash` 3.2, `git`, `jq`; no new dependency; no `case` inside `$( )`.
- Config key `"coder": {"self_probe": "required"}` is the default, also when the key is missing; `"off"` removes the requirement; any other value warns and means `required`.
- Check keys, exactly: `bad_input`, `failure_midway`, `edge_data`, `real_environment`. Status: `ran` or `not_applicable`.
- The tester, its prompt and its task do not change and never mention the record.
- Existing tests still pass (they may add a record or turn the feature off).

## Review Focus

- A parallel worker's claim must land in the main tree, for features with locked examples too (today it does not).
- An invalid config file or unknown value must not silently remove the requirement.
- A malformed record (not an array, duplicate or unknown key, blank or non-string text) records nothing.
- An amended spec requires a new record.
- A feature already failed before the upgrade is refused at its next claim with a message that says how to submit.

---

### Task 1: The merge gate keeps the worker's RED events

**Files:**
- Modify: `scripts/feature-list.sh` (usage header, new `adopt` command)
- Modify: `scripts/harness-step.sh` (`cmd_fanout` → `merge`)
- Create: `tests/cases-probe.sh`
- Modify: `tests/run-tests.sh` (source the new file after `cases-recheck.sh`)

**Interfaces:**
- Produces: `feature-list.sh adopt <ID> <worker_feature_list.json>`: appends to the feature's `attempts` every `red`, `red-skip` and `probe` event of that file which the main list does not already hold (compared as whole objects), keeping order and the 20-event cap. Prints `adopted <ID>`.

- [ ] **Step 1: Write the failing test**

`tests/cases-probe.sh` has the same header as `tests/cases-recheck.sh` (sources `lib.sh` when `check` is undefined, and prints the totals when run alone the way that file does). Helper `pproj`: `new_project 2`; both features get `tags=[.id]` and one example `{id:"EX001",name:"n",input:{a:1},expect:{status:200}}`; `.harness/feature-list.sh lock`; commit; `set_trusted_cfg '.parallel.max_workers=2'`.

```bash
echo "self-probe: parallel merge"
pproj; S=.harness/step.sh; FL=.harness/feature-list.sh
$S begin --new-run >/dev/null 2>&1; $S fanout plan >/dev/null
for id in F001 F002; do (cd .harness/worktrees/$id && .harness/feature-list.sh red $id --skip t >/dev/null && .harness/feature-list.sh claim $id >/dev/null && echo $id > $id.txt && git add -A && git commit -qm "feat: $id"); done
check "workers' claims with examples land in the main tree" '$S fanout merge >$LOGD/p1.log 2>&1 && [[ "$($FL claimed | tr "\n" " ")" == "F001 F002 " ]]'
check "the RED record came along" 'jq -e ".features[0].attempts | any(.event==\"red-skip\")" .harness/feature_list.json >/dev/null'
```

- [ ] **Step 2: Run it and see it fail**

Run: `bash tests/cases-probe.sh`
Expected: both checks FAIL (`F001 has locked examples but no RED was recorded` in `p1.log`).

- [ ] **Step 3: Implement**

In `merge`, copy `$path/.harness/feature_list.json` to a `mktemp` file before the `git checkout -q "$base" -- …` that discards the worker's status files; after a successful merge and before `claim`, run `adopt` with it; remove the temp file. A `claim` that still fails prints `harness: WARNING <ID>: the worker's claim was refused: <message>` and the loop continues with the next worker.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/cases-probe.sh`
Expected: `failed: 0`.

- [ ] **Step 5: Commit** — `fix: parallel merge keeps the worker's RED record so the claim lands`

---

### Task 2: The probe record and the claim gate

**Files:**
- Modify: `scripts/feature-list.sh` (usage header, `probe`, `probe-needed`, `claim`)
- Modify: `templates/config.json` (top-level `"coder": {"self_probe": "required"}`)
- Modify: `scripts/harness-step.sh` (`trust_material` adds `(if .coder then {coder} else {} end)`; `trust show` prints a line when the value is not `required`)
- Modify: `tests/lib.sh` (`new_project` sets `.coder.self_probe="off"` before `trust accept`, so older tests are unchanged)
- Test: `tests/cases-probe.sh`

**Interfaces:**
- Consumes: `adopt` from Task 1; existing `spec-hash <ID>`.
- Produces: `feature-list.sh probe <ID> --file <p.json>` → writes `$HARNESS_DIR/evidence/<ID>/self-probe.json` `{spec, at, checks}`, logs event `probe` (note: `bad_input=ran …`) with `.spec` on the event, prints `probed <ID>`.
- Produces: `feature-list.sh probe-needed <ID>` → exit 0 when a record is still required, exit 1 when it is satisfied or turned off.

- [ ] **Step 1: Write the failing tests**

Helper `rec`: writes `$LOGD/p.json` with all four keys, each `{"check":K,"status":"ran","did":"cmd","observed":"ok"}`; `bad() <jq filter>` writes a filtered copy to `$LOGD/b.json`. Each project turns the feature on with `set_cfg '.coder.self_probe="required"'`.

Assertions, one `check` each:
- `claim` refused without a record; the message contains `probe F001 --file` and all four keys.
- Refused and nothing recorded (no `probe` event, no evidence file) for each of: `{}`; three of four keys; a duplicated key; an unknown key; `status:"skipped"`; `ran` with `observed:"  "`; `ran` without `did`; `not_applicable` with `why:""`; `did: 5`; a file that is not JSON; a missing file.
- A valid record: `probe` succeeds, `self-probe.json` has `.spec` equal to `spec-hash F001` and four checks, `claim` succeeds.
- All four `not_applicable` with `why` is accepted.
- After `fail`, `claim` succeeds without a new record.
- After editing `.features[0].description`, `claim` is refused.
- A feature with a `claim` and a `fail` event but no `probe` (upgrade case) is refused with the same message.
- `.coder.self_probe="off"`: `claim` succeeds without a record, `probe-needed` exits 1.
- Key deleted: refused. Value `"sometimes"`: refused, output names `coder.self_probe`. Config file that is not JSON: refused.
- Template: a fresh `harness-setup.sh` project has `.coder.self_probe == "required"`.
- Trust: after `new_project`, changing `.coder.self_probe` makes `step.sh trust status` fail.
- Parallel: with the feature on, workers that `red`, `probe`, `claim` both end up claimed in the main tree after `fanout merge`.

- [ ] **Step 2: Run and see them fail**

Run: `bash tests/cases-probe.sh`
Expected: the new checks FAIL (unknown command `probe`; claims succeed).

- [ ] **Step 3: Implement**

`claim` calls the same predicate as `probe-needed`, after the RED check and before the contract check. The predicate is: mode is not `off`, and no attempt has `event == "probe"` and `spec == spec-hash`. The mode is read from `$HARNESS_DIR/config.json` with `.coder.self_probe // "required"`; a read error means `required`.

- [ ] **Step 4: Run the new tests, then the whole suite**

Run: `bash tests/cases-probe.sh` → `failed: 0`.
Run: `bash tests/run-tests.sh` (in the background, output to a file) → `failed: 0`. A test that builds a project without `new_project` and claims turns the feature off the same way.

- [ ] **Step 5: Commit** — `feat: claim needs a self-probe record for the current spec`

---

### Task 3: The coder is told

**Files:**
- Modify: `scripts/harness-step.sh` (`cmd_task` for the coder step; `fanout task`)
- Modify: `agents/coder.md`
- Test: `tests/cases-probe.sh`

**Interfaces:**
- Consumes: `probe-needed <ID>`.
- Produces: one task sentence starting `SELF-PROBE of <ID> before claiming:` naming the four keys and `.harness/feature-list.sh probe <ID> --file <p.json>`.

- [ ] **Step 1: Write the failing tests**

- `step.sh task coder` contains `SELF-PROBE of F001` when a record is needed; not after `probe`; not when `off`.
- `step.sh fanout task F001` contains it when needed.
- `step.sh task tester` (after a probe and claim) contains neither `SELF-PROBE` nor `self-probe`; `grep -ci "self.probe" agents/tester.md` is 0.
- `agents/coder.md` contains all four keys and `feature-list.sh probe`.

- [ ] **Step 2: Run and see them fail** — `bash tests/cases-probe.sh`, the new checks FAIL.

- [ ] **Step 3: Implement**

`coder.md` gets one work rule after "Claim only what is complete", holding the four questions from the spec's table (in English), the JSON shape, and: fix any defect that contradicts the description before claiming; write what you really ran and saw. The `claim` bullet at the end of the work rules says the record comes first.

- [ ] **Step 4: Run** — `bash tests/cases-probe.sh` → `failed: 0`.

- [ ] **Step 5: Commit** — `feat: coder task asks for the self-probe`

---

### Task 4: Documentation

**Files:**
- Modify: `docs/reference.md`, `docs/reference.vi.md` (a short section next to the coder/claim rules, the config example and its bullet), `commands/help.md` (one rule line), `skills/loop-design/SKILL.md` (one bullet), `CHANGELOG.md` (Unreleased: on by default, how to turn off, saving 5–15% estimated and unmeasured, the parallel merge fix), the spec's status line.

**Interfaces:**
- Consumes: names from Tasks 1–3.

- [ ] **Step 1: Write the documentation**
- [ ] **Step 2: Verify**

Run: `grep -l self_probe docs/reference.md docs/reference.vi.md commands/help.md skills/loop-design/SKILL.md CHANGELOG.md templates/config.json | wc -l` → `6`.
Run: `claude plugin validate .` → passes.
Run: `bash tests/run-tests.sh` → `failed: 0`.

- [ ] **Step 3: Commit** — `docs: coder self-probe`
