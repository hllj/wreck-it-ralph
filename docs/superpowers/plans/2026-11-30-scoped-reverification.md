# Scoped Re-verification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A retried feature fails only for reported defects, regressions or new blockers; every other new finding becomes a proposal.

**Architecture:** `harness-report.sh` records open defects per feature on every `fail` and enforces the verdict rules. A small new script decides whether a feature is on a scoped re-check; the report script and the tester task both ask it.

**Tech Stack:** bash 3.2, git, jq. Tests are shell checks (`tests/lib.sh`).

**Spec:** `docs/superpowers/specs/2026-11-30-scoped-reverification-design.md`

## Global Constraints

- bash 3.2, `git`, `jq`; macOS and Linux; no new dependency. No `case` inside `$( )`.
- Severity is `blocker|major|minor`. **Blocking new finding** = `severity == "blocker"`, or `kind == "regression"` with `severity == "major"`.
- Prior status is `fixed|still_broken|not_run`.
- Config: `tester.recheck` is `"scoped"` (also when absent) or `"full"`.
- The first check keeps its pass/fail criteria. Models, replay, contract, coverage, escalation are unchanged.
- A refused verdict writes nothing and changes no feature status.
- Harnesses installed by older versions keep working after `setup --refresh` (no new wrapper needed).

## Review Focus

- Open-defect file edited or emptied by an agent: the feature gets a full check (Task 2).
- Spec amended after a fail, or a human answered: full check (Task 2).
- Tester reports the same feature twice in one run: the second report is judged like the first, not against its own findings (Task 2).
- Proposal filing fails: the verdict still applies, a warning is printed, findings stay in `report.json` (Task 3).
- Findings with long or non-string `input`/`expected`/`observed`: task text and proposals stay truncated and valid JSON (Tasks 3, 4).

---

### Task 1: Every recorded defect has a severity and evidence

**Files:**
- Create: `tests/cases-recheck.sh` (same standalone header as `tests/cases-cost.sh`)
- Modify: `scripts/harness-report.sh` (option parsing, verdict checks), `tests/run-tests.sh` (source the new file after `cases-cost.sh`)

**Interfaces:**
- Produces: test helpers `fnd <severity> [kind] [observed]` (writes `$LOGD/f.json`, a one-finding array) and `rproj` (`new_project 1`, claim `F001`; `R=.harness/report.sh`, `FL=.harness/feature-list.sh`, `O=.harness/evidence/F001/open-findings.json`).

- [ ] **Step 1: Write the failing tests**

```bash
fnd() { jq -n --arg s "$1" --arg k "${2:-probe}" --arg o "${3:-got 500}" '[{kind:$k,criterion:"c",input:"empty",expected:"400",observed:$o,severity:$s}]' > "$LOGD/f.json"; }
rproj() { new_project 1; R=.harness/report.sh; FL=.harness/feature-list.sh; O=.harness/evidence/F001/open-findings.json; $FL claim F001 >/dev/null; }

echo "recheck: findings are complete"
rproj
check "a fail with only a note is refused"   '! $R F001 fail "broken" >$LOGD/k1.log 2>&1 && grep -q -- "--findings" $LOGD/k1.log && [[ "$($FL claimed)" == F001 && ! -e .harness/evidence/F001/report.json ]]'
fnd huge
check "an unknown severity is refused"       '! $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1'
fnd major probe "  "
check "a finding without evidence is refused" '! $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1'
echo '[]' > $LOGD/f.json
check "an empty findings list is no defect"  '! $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1'
fnd minor
check "a first-check fail may be minor"      '$R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1 && [[ "$(st_of F001)" == FAIL ]]'
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/cases-recheck.sh`
Expected: the first four checks fail, the fifth passes.

- [ ] **Step 3: Validate in `harness-report.sh`**

Each finding needs `severity` in the set and `observed` that is non-null and, if a string, non-blank. `fail` needs at least one of: a replay result `fail|error`, a failed contract criterion, one finding. Refusals exit non-zero before anything under `evidence/` is written.

- [ ] **Step 4: Verify pass**

Run: `bash tests/cases-recheck.sh`
Expected: `failed: 0` (print the totals at the end when run standalone).

- [ ] **Step 5: Commit** (`feat: findings need severity and evidence; a fail needs a recorded defect`)

---

### Task 2: Open defects and when a re-check is scoped

**Files:**
- Create: `scripts/harness-recheck.sh`
- Modify: `scripts/feature-list.sh` (`fail`, new `spec-hash`), `scripts/harness-report.sh`, `tests/cases-recheck.sh`

**Interfaces:**
- Produces:
  - `feature-list.sh fail <ID> <note> [<sha>]`: a non-empty `<sha>` is stored as `.defects` on that attempt event.
  - `feature-list.sh spec-hash <ID>`: sha256 of `jq -cS` of the feature's `{description, steps, examples, assumptions, verify}`.
  - `harness-recheck.sh scope <ID>`: prints `{"open":[...],"next":N}` when the feature is on a scoped re-check, nothing otherwise; always exit 0 for a known feature.
  - `evidence/<ID>/open-findings.json`: `{spec, run, next, open:[{id:"D1",kind,criterion,input,expected,observed,severity}], base}`. `run` is `"<run>:<session>:<tester_started_at>"` from `.step_state.json`, `""` without it; `base` is what that report was judged against (`{open,next}` or `null`).

`scope` rules, in order; any miss prints nothing:
1. `tester.recheck` is absent or `"scoped"` (any other value than these and `"full"` warns on stderr and counts as full).
2. The open file exists and parses.
3. Its `spec` equals `spec-hash`.
4. The latest attempt event carrying `.defects` equals the sha of the open file.
5. `failures <ID>` > 0.
6. If `run` is non-empty and equals the current run key, print `base` (nothing when null) instead of `{open,next}`.

- [ ] **Step 1: Write the failing tests**

```bash
echo "recheck: open defects and scope"
SC() { "$ROOT/scripts/harness-recheck.sh" scope F001; }
rproj
check "first check is not scoped"            '[[ -z "$(SC)" ]]'
fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1
check "a fail records open defects"          'jq -e ".open|length==1 and .[0].id==\"D1\" and .[0].severity==\"major\"" $O >/dev/null'
$FL claim F001 >/dev/null
check "the retry is scoped"                  'SC | jq -e ".open[0].id==\"D1\" and .next==2" >/dev/null'
$R F001 blocked "app down" >/dev/null 2>&1
check "blocked keeps the scope"              '[[ -n "$(SC)" ]]'
$FL fail F001 "verify gate" >/dev/null; $FL claim F001 >/dev/null
check "a gate fail keeps the scope"          '[[ -n "$(SC)" ]]'
cp $O $LOGD/o.bak; jq '.open=[]' $LOGD/o.bak > $O
check "an edited file means full check"      '[[ -z "$(SC)" ]]'
cp $LOGD/o.bak $O
set_cfg '.tester.recheck="full"';   check "recheck: full turns it off" '[[ -z "$(SC)" ]]'
set_cfg '.tester.recheck="scoped"'
jq '.features[0].description="changed"' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "a changed spec means full check"      '[[ -z "$(SC)" ]]'

rproj; fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1
$FL ask F001 "which?" >/dev/null; $FL answer F001 "that" >/dev/null; $FL claim F001 >/dev/null
check "a human answer means full check"      '[[ -z "$(SC)" ]]'

rproj; fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1; $FL claim F001 >/dev/null
check "no open file means full check"        'rm -f $O; [[ -z "$(SC)" ]]'

rproj; echo '{"run":1,"session":1,"tester_started_at":"2026-11-30T10:00:00Z"}' > .harness/.step_state.json
fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1
check "same run: judged like its first report" '[[ -z "$(SC)" ]]'
echo '{"run":1,"session":2,"tester_started_at":"2026-11-30T10:00:00Z"}' > .harness/.step_state.json
check "next run: scoped"                     '[[ -n "$(SC)" ]]'
```

Tests that call `claim` right after a gate-level `fail` rely on `new_project` features having no examples.

- [ ] **Step 2: Run to verify they fail** — Run: `bash tests/cases-recheck.sh`; Expected: the new checks fail (script not found), Task 1 checks pass.
- [ ] **Step 3: Implement** the two `feature-list.sh` additions, `harness-recheck.sh` (executable), and in `harness-report.sh`: on a first-check `fail` write the open file with all findings numbered from `D1`, then call `fail` with its sha; on `pass` delete it.
- [ ] **Step 4: Verify pass** — Run: `bash tests/cases-recheck.sh`; Expected: `failed: 0`.
- [ ] **Step 5: Commit** (`feat: record open defects and decide when a re-check is scoped`)

---

### Task 3: Verdict rules on a re-check, and deferred findings

**Files:**
- Modify: `scripts/harness-report.sh` (header comment too), `tests/cases-recheck.sh`

**Interfaces:**
- Consumes: `harness-recheck.sh scope <ID>`.
- Produces: `report.sh ... [--prior <file.json>]`, array of `{id, status, observed}`; `observed` required unless `not_run`. `report.json` gains `recheck` (bool), `prior` (array), `deferred` (array of findings), `open` (array, `[]` on pass). `report.md` lists prior results and deferred findings.

Rules on a scoped re-check:
- `--prior` outside a re-check, or with an unknown id, is refused.
- `pass`: today's conditions, and every open id is `fixed`, and no blocking new finding.
- `fail`: a failed example or criterion, or a prior `still_broken`, or a blocking new finding; otherwise refused with a message that says to report `pass` and pass the findings with `--findings`.
- New open list after `fail`: priors not reported `fixed` (observed updated when given) plus blocking new findings, numbered from `next`.
- Deferred = non-blocking new findings, on `pass` and `fail`. After the verdict is applied, file one proposal with `backlog.sh propose --by tester --reason "found while re-checking <ID>: <n> non-blocking finding(s)"`, payload `{add:[...]}`, one feature per finding: description `Fix (found re-checking <ID>): <criterion or kind>: <observed, 200 chars>`, steps `Reproduce with input: …`, `Expected: …`, `Observed: …`. Skip when a pending proposal has the identical payload. Print `report: deferred <n> finding(s) -> <PID>`; on failure print a `WARNING` and keep the exit status of the verdict.

- [ ] **Step 1: Write the failing tests**

```bash
echo "recheck: verdicts"
pr() { jq -n --arg s "$1" '[{id:"D1",status:$s,observed:"ran it"}]' > "$LOGD/p.json"; }
retry() { rproj; fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1; $FL claim F001 >/dev/null; }
PR=.harness/proposals.json; pend() { jq '[.proposals[]|select(.status=="pending")]|length' $PR; }

retry
check "pass needs every prior defect"        '! $R F001 pass "" >$LOGD/k2.log 2>&1 && grep -q "D1" $LOGD/k2.log && [[ "$($FL claimed)" == F001 ]]'
pr still_broken
check "still broken cannot pass"             '! $R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1'
pr not_run
check "not run cannot pass"                  '! $R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1'
echo '[{"id":"D9","status":"fixed","observed":"x"}]' > $LOGD/p.json
check "unknown prior id is refused"          '! $R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1'
echo '[{"id":"D1","status":"fixed"}]' > $LOGD/p.json
check "fixed needs evidence"                 '! $R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1'
pr fixed; fnd blocker
check "a new blocker cannot pass"            '! $R F001 pass "" --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1'
fnd major regression
check "a major regression cannot pass"       '! $R F001 pass "" --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1'
fnd major
check "a new major alone cannot fail"        '! $R F001 fail x --prior $LOGD/p.json --findings $LOGD/f.json >$LOGD/k3.log 2>&1 && grep -q "report pass" $LOGD/k3.log && [[ "$(pend)" == 0 ]]'
check "pass defers it to a proposal"         '$R F001 pass "" --prior $LOGD/p.json --findings $LOGD/f.json >$LOGD/k4.log 2>&1 && [[ "$(st_of F001)" == PASS && "$(pend)" == 1 && ! -e $O ]] && grep -q "deferred 1" $LOGD/k4.log'
check "the proposal names the feature and what was seen" 'jq -e ".proposals[-1] | .by==\"tester\" and (.payload.add[0].description | test(\"F001\") and test(\"got 500\"))" $PR >/dev/null'
check "report.json says what was deferred"   'jq -e ".recheck==true and (.deferred|length)==1 and .open==[]" .harness/evidence/F001/report.json >/dev/null'

retry; fnd minor regression; pr fixed
check "a minor regression is deferred"       '$R F001 pass "" --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1 && [[ "$(pend)" == 1 ]]'

retry; pr still_broken; fnd minor
check "still broken fails and defers the rest" '$R F001 fail x --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1 && [[ "$(st_of F001)" == FAIL && "$(pend)" == 1 ]] && jq -e "[.open[].id]==[\"D1\"]" $O >/dev/null'

retry; pr fixed; fnd blocker
check "a new blocker fails and replaces the fixed one" '$R F001 fail x --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1 && jq -e "[.open[].id]==[\"D2\"]" $O >/dev/null && [[ "$(pend)" == 0 ]]'

retry; pr fixed; fnd minor; echo 'not json' > $PR
check "a failed proposal does not block the verdict" '$R F001 pass "" --prior $LOGD/p.json --findings $LOGD/f.json >$LOGD/k5.log 2>&1 && [[ "$(st_of F001)" == PASS ]] && grep -q WARNING $LOGD/k5.log && jq -e ".deferred|length==1" .harness/evidence/F001/report.json >/dev/null'

retry; pr fixed; jq -n '[{kind:"probe",input:{a:("x"*5000)},expected:[1],observed:{b:("y"*5000)},severity:"minor"}]' > $LOGD/f.json
check "long and non-string values are truncated" '$R F001 pass "" --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1 && jq -e ".proposals[-1].payload.add[0] | (.description|length)<=300 and all(.steps[]; length<=300)" $PR >/dev/null'

rproj; pr fixed
check "--prior is refused on a first check"  '! $R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1'
```

Existing contract tests in `tests/run-tests.sh` must keep passing: a failed criterion is a defect on both kinds of check.

- [ ] **Step 2: Run to verify they fail** — Run: `bash tests/cases-recheck.sh`; Expected: new checks fail on the unknown option `--prior`.
- [ ] **Step 3: Implement** the rules above. Compute scope once, before any write.
- [ ] **Step 4: Verify pass** — Run: `bash tests/cases-recheck.sh`; Expected: `failed: 0`.
- [ ] **Step 5: Commit** (`feat: scoped re-check verdict rules; defer other findings to a proposal`)

---

### Task 4: Tell the tester and the coder

**Files:**
- Modify: `scripts/harness-step.sh` (`feature_context`, `cmd_task`), `agents/tester.md`, `tests/cases-recheck.sh`

**Interfaces:**
- Consumes: `harness-recheck.sh scope <ID>`, the open file.
- Produces: tester task sentence starting `RE-CHECK of <ID> (scoped).`, listing each open defect as `[Dn severity/kind criterion] input … expected … observed …` (values cut to 120 chars, no limit of five), and naming `--prior`. The coder's `Tester findings` sentence comes from the open file's `.open` (with the ids) when that file exists, else from `report.json` findings as today.

- [ ] **Step 1: Write the failing tests**

```bash
echo "recheck: tasks"
S=.harness/step.sh
rproj; fnd major probe "$(printf 'z%.0s' $(seq 1 600))"; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1
git add -A; git commit -qm f >/dev/null 2>&1 || true
$S begin --new-run >/dev/null 2>&1; OUT="$($S task coder)"
check "the coder gets the open defects with ids" 'grep -q "Tester findings.*D1" <<<"$OUT"'
$FL claim F001 >/dev/null; OUT="$($S task tester)"
check "the tester task announces the re-check"   'grep -q "RE-CHECK of F001 (scoped)\." <<<"$OUT" && grep -q "D1 major/probe" <<<"$OUT" && grep -q -- "--prior" <<<"$OUT"'
check "defect text is truncated"                 '! grep -q "$(printf "z%.0s" $(seq 1 200))" <<<"$OUT"'
new_project 1; $S begin --new-run >/dev/null 2>&1; $FL claim F001 >/dev/null; OUT="$($S task tester)"
check "a first check has no re-check text"       '! grep -q "RE-CHECK" <<<"$OUT"'
check "the tester prompt covers re-checks"       'grep -q "^## Re-check mode" "$ROOT/agents/tester.md" && grep -q -- "--prior" "$ROOT/agents/tester.md" && grep -q "blocker" "$ROOT/agents/tester.md"'
```

- [ ] **Step 2: Run to verify they fail** — Run: `bash tests/cases-recheck.sh`; Expected: all but "no re-check text" fail.
- [ ] **Step 3: Implement.** In `agents/tester.md`:
  - `fail` bullet: findings are required unless an example or criterion failed; define the three severities with the spec's table; `observed` is evidence.
  - Step 6: a regression fail needs `--findings` with `kind: regression`.
  - New section `## Re-check mode`, applying per feature named by a `RE-CHECK` sentence and overriding steps 5 and 9's exploration: still start the app, replay all examples, check all contract criteria, regression check, classify unclassified coverage gaps; verify each open defect and report it with `--prior`; probe only inputs close to the old defects; report incidental findings honestly with severity (the script defers non-blocking ones to a proposal, so do not file one yourself and do not inflate severity to block); a locked-assumption contradiction is a `blocker`.
- [ ] **Step 4: Verify pass** — Run: `bash tests/cases-recheck.sh`; Expected: `failed: 0`.
- [ ] **Step 5: Commit** (`feat: tester and coder tasks follow the open defects`)

---

### Task 5: Config, docs and the whole suite

**Files:**
- Modify: `templates/config.json` (`tester.recheck: "scoped"`), `docs/reference.md` and `docs/reference.vi.md` (section "The tester's evidence" and the read-only bullets: severities, defect requirement, re-check rules, `--prior`, `tester.recheck`, `harness-recheck.sh`), `commands/help.md` (one line where the tester is described), `skills/loop-design/SKILL.md` (the config key, if it lists `tester.*`), `CHANGELOG.md` (Unreleased: behaviour changes, default on, savings unmeasured), `docs/ROADMAP-v5-contract.md` (row "Tester: chỉ fail khi…": done only for re-checks), the spec's status line.

- [ ] **Step 1: Edit the files.** State in the changelog that `fail` with only a note is now refused.
- [ ] **Step 2: Run the whole suite on a copy** — Run: copy the repo to the scratchpad and run `bash tests/run-tests.sh` there in the background (over 10 minutes); Expected: `failed: 0`. A pre-existing test that fails only because it reports `fail` without a defect gets a finding added, nothing else.
- [ ] **Step 3: Validate** — Run: `claude plugin validate .` and, when installed, `shellcheck scripts/harness-report.sh scripts/harness-recheck.sh tests/cases-recheck.sh`; Expected: no errors.
- [ ] **Step 4: Commit** (`docs: scoped re-verification`)
