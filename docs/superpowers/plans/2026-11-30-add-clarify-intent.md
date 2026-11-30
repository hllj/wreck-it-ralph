# Clarify Intent at `/add` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The planner reviews a fixed list of open points before answering, and every behaviour choice the user did not make is stored on the feature as `assumptions`, shown before approval and honoured by coder and tester.

**Architecture:** `assumptions` is an ordinary spec field on a feature: the validator checks its shape, `backlog.sh amend` may replace it, and the existing spec lock covers it. Everything else is prompt text. No new step, agent or call in the loop.

**Tech Stack:** bash (macOS 3.2 compatible), jq, Markdown prompts, `tests/run-tests.sh`.

**Spec:** `docs/superpowers/specs/2026-11-30-add-clarify-intent-design.md`

## Global Constraints

- `assumptions` is optional; an array (may be empty); every element a string with non-blank content. Features without it are unchanged.
- At most 8 per feature is a planner prompt rule only; the validator does not enforce a count.
- Question limits stay: at most 2 rounds, at most 3 questions each.
- No change to `agents/initializer.md`, `scripts/contract.sh` or the loop pipeline.
- Prompt files are in English; `docs/ROADMAP-v5-contract.md` and the design doc are in Vietnamese.
- Do not commit or push unless the user asks. The tree already holds uncommitted C2-C4 work in some of the same files: never revert or restage it.
- Do not run a real `claude` (cost) without a new explicit yes from the user.
- Do not edit scripts or tests while a suite is running.

## Review Focus

1. Coder finds a locked assumption wrong and the human answers otherwise: the answer alone does not change the spec, so the tester would still fail it. Expected: the coder files an `amend` proposal along with `ask`, and `/backlog answer` tells the user to approve it (Task 3).
2. Blank, non-string, `false` or `null` assumptions are refused, not silently accepted (Task 1).
3. Amending another field keeps the existing assumptions; amending with `[]` clears them (Task 2).
4. A pending proposal that changes assumptions does not change the spec until approved (Task 2).
5. Amending assumptions of a `needs_human` feature keeps it `needs_human`, so the open question is not lost (Task 2).

## Running only the new tests

All new tests go in one block, `echo "feature assumptions"`, placed just before `echo "coverage engine + gaps"` in `tests/run-tests.sh`. To run only that block, from the repo root:

```bash
T="$(mktemp -d)"; { sed -n '1,/^echo "feature-list.sh"/p' tests/run-tests.sh | sed '$d' | sed "s|^ROOT=.*|ROOT=\"$PWD\"|"; sed -n '/^echo "feature assumptions"/,/^echo "coverage engine/p' tests/run-tests.sh | sed '$d'; echo 'echo "passed: $PASS  failed: $FAIL"'; } > "$T/only.sh" && bash "$T/only.sh"
```

---

### Task 1: Validate `assumptions`

**Files:**
- Modify: `scripts/feature-list.sh` (`okfeature` in `validate_file`, and the `validate` error message)
- Test: `tests/run-tests.sh` (new block "feature assumptions")

**Interfaces:**
- Produces: feature field `assumptions: string[]`, accepted by `feature-list.sh validate`.

- [ ] **Step 1: Write the failing tests**

```bash
echo "feature assumptions"
new_project 2
FL=.harness/feature-list.sh
set_as() { jq --argjson a "$1" '.features[0].assumptions = $a' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; }
check "a feature without assumptions is valid"   '$FL validate >/dev/null'
set_as '["blank text counts as empty"]'
check "string assumptions are valid"             '$FL validate >/dev/null'
set_as '[]'
check "an empty list is valid"                   '$FL validate >/dev/null'
for bad_as in '"one"' '[""]' '["  "]' '[1]' '[{"a":1}]' 'false' 'null'; do
  set_as "$bad_as"
  check "assumptions $bad_as is refused"         '! $FL validate >/dev/null 2>&1'
done
check "the refusal names assumptions"            'out_has "assumptions" $FL validate'
set_as '["a"]'; $FL lock >/dev/null; set_as '["b"]'
check "editing an assumption breaks the lock"    '! $FL verify-lock 2>/dev/null'
check "restore reverts it"                       '$FL restore >/dev/null && [[ "$(jq -r ".features[0].assumptions[0]" .harness/feature_list.json)" == a ]]'
```

- [ ] **Step 2: Run the block.** Expected: the 7 "is refused" checks and "the refusal names assumptions" FAIL; the lock checks already pass (the lock covers every spec field).

- [ ] **Step 3: Add the rule to `okfeature`**, using `has("assumptions")` (not `//`, which would let `false` and `null` through), and append "assumptions as a list of non-blank strings" to the error message.

- [ ] **Step 4: Run the block.** Expected: `failed: 0`.

---

### Task 2: Amend `assumptions` through the backlog

**Files:**
- Modify: `scripts/backlog.sh` (`APPLY` amend key list and reset condition; header usage line)
- Test: `tests/run-tests.sh` (same block)

**Interfaces:**
- Consumes: Task 1 validation (`dry_run` already calls it).
- Produces: `amend: [{"id": "F001", "assumptions": [...]}]` replaces the whole list; a `passing`, `claimed` or `failing` feature returns to `todo`.

- [ ] **Step 1: Write the failing tests** (append to the block)

```bash
new_project 2
BL=.harness/backlog.sh
F=.harness/feature_list.json
as() { jq -c --arg id "$1" '.features[] | select(.id == $id) | .assumptions' $F; }
prop() { echo "$1" > $LOGD/as.json; $BL propose --by "${2:-planner}" --reason "as" --file $LOGD/as.json >/dev/null 2>&1 && $BL approve all >/dev/null 2>&1; }
check "add carries assumptions"                  'prop "{\"add\":[{\"description\":\"n\",\"steps\":[\"s\"],\"assumptions\":[\"a\"]}]}" && [[ "$(as F003)" == "[\"a\"]" ]]'
check "a blank assumption is refused at propose" '! prop "{\"add\":[{\"description\":\"m\",\"steps\":[\"s\"],\"assumptions\":[\"\"]}]}"'
$FL claim F003 >/dev/null; $FL pass F003 >/dev/null; git add -A; git commit -qm passed
echo '{"amend":[{"id":"F003","assumptions":["b"]}]}' > $LOGD/as.json
check "a pending proposal changes nothing"       '$BL propose --by coder --reason "as" --file $LOGD/as.json >/dev/null 2>&1 && [[ "$(as F003)" == "[\"a\"]" ]] && $FL verify-lock'
check "approval replaces the list and re-locks"  '$BL approve all >/dev/null 2>&1 && [[ "$(as F003)" == "[\"b\"]" ]] && $FL verify-lock'
check "a passing feature returns to todo"        '[[ "$(jq -r ".features[2].status" $F)" == todo ]]'
check "amending another field keeps them"        'prop "{\"amend\":[{\"id\":\"F003\",\"priority\":9}]}" && [[ "$(as F003)" == "[\"b\"]" ]]'
check "an empty list clears them"                'prop "{\"amend\":[{\"id\":\"F003\",\"assumptions\":[]}]}" && [[ "$(as F003)" == "[]" ]]'
$FL ask F001 "which?" >/dev/null
check "a needs_human feature keeps its question" 'prop "{\"amend\":[{\"id\":\"F001\",\"assumptions\":[\"c\"]}]}" && [[ "$(jq -r ".features[0] | .status + \"|\" + .question" $F)" == "needs_human|which?" ]]'
```

- [ ] **Step 2: Run the block.** Expected FAIL: "approval replaces the list", "returns to todo", "empty list clears", "keeps its question" (an amend of an unlisted key is dropped today).

- [ ] **Step 3: In `APPLY`,** add `"assumptions"` to the amend `IN(...)` list and `($chg | has("assumptions"))` to the reset condition; add `"assumptions"` to the usage line.

- [ ] **Step 4: Run the block.** Expected: `failed: 0`.

---

### Task 3: Prompts

**Files:**
- Modify: `agents/planner.md`, `commands/add.md`, `commands/backlog.md`, `commands/intake.md`, `agents/coder.md`, `agents/tester.md`
- Test: `tests/run-tests.sh` (same block)

**Interfaces:**
- Consumes: the field and amend behaviour of Tasks 1-2.

- [ ] **Step 1: Write the failing tests** (append to the block)

```bash
has_all() { local f="$ROOT/$1" p; shift; for p in "$@"; do grep -qi -- "$p" "$f" || return 1; done; }
check "planner sweeps the seven points"          'has_all agents/planner.md "invalid or over-limit input" "existing data" "destructive" "output format" "default" "repeated or interrupted" "out of scope"'
check "planner outputs capped assumptions"       'has_all agents/planner.md "\"assumptions\"" "at most 8"'
check "/add shows assumptions per feature"       'has_all commands/add.md "each feature.s .assumptions."'
check "/backlog and intake show them"            'has_all commands/backlog.md "each feature.s .assumptions." && has_all commands/intake.md "each feature.s .assumptions."'
check "coder honours them and proposes a change" 'grep -q "Locked assumptions.*ask.*backlog.sh propose" "$ROOT/agents/coder.md"'
check "tester fails behaviour against them"      'grep -q "contradicts a locked assumption.*fail" "$ROOT/agents/tester.md"'
check "/backlog answer points to the amend"      'grep -q "contradicts a locked assumption" "$ROOT/commands/backlog.md"'
```

- [ ] **Step 2: Run the block.** Expected: all 7 new checks FAIL.

- [ ] **Step 3: Edit the prompts.** Content each must state:
  - `planner.md` 3b: after drafting, go through each applicable point: invalid or over-limit input; existing data (kept, changed, lost); destructive actions (confirm, undo); output format, ordering and error messages; default and allowed values; repeated or interrupted runs; what is out of scope. Each is exactly one of: already answered (request, code, project convention, `GOAL.md`), a question, or an assumption. Keep the existing question limit; the rest and "you decide" answers become assumptions. What the user answered goes into `description`, `steps` or examples, not assumptions. Each feature carries `"assumptions"` (add it to the JSON shape in step 4): only choices the user might want different, no implementation details, at most 8 per feature (more means ask or split). `amend` replaces the whole list. Replace "list every assumption in the summary" wording so assumptions go in the features.
  - `add.md` step 3, `backlog.md` approve row and `intake.md` step 4: each must contain the phrase "each feature's `assumptions`" and show them from the payload before approval; in `add.md`, "Change something" covers them.
  - `coder.md` Work rules, one bullet starting "**Locked assumptions.**" on one line: they are part of the spec; if one is wrong or impossible, `ask`, and file `backlog.sh propose --by coder` with an `amend` replacing the list; never silently do otherwise.
  - `tester.md` Procedure step 3, one line: behaviour that contradicts a locked assumption is a `fail`.
  - `backlog.md`, after the table: if an answer contradicts a locked assumption, the spec does not change by itself; show the pending amend proposal and ask the user to approve it (or `/wreck-it-ralph:add` one).

- [ ] **Step 4: Run the block.** Expected: `failed: 0`.

---

### Task 4: Docs and full verification

**Files:**
- Modify: `CHANGELOG.md` (Unreleased, top), `docs/ROADMAP-v5-contract.md`, the design doc (status line and the coder row)

- [ ] **Step 1: CHANGELOG entry:** the sweep, the `assumptions` field, the amend behaviour; say the prompts have not been tried with a real `claude`.
- [ ] **Step 2: ROADMAP:** in the status line and the "Cấu hình" section, state that sprint contract is experimental (thử nghiệm), default `off`, negotiation not developed further, and that an approved contract cannot be reopened. Link the design doc.
- [ ] **Step 3: Design doc:** status "đã implement"; in the `agents/coder.md` row add that the coder also files an `amend` proposal, and `/backlog answer` points to it.
- [ ] **Step 4: Full suite** (about 10 minutes, in the background): `caffeinate -i ./tests/run-tests.sh`. Expected: `failed: 0`.
- [ ] **Step 5:** `git diff --check` prints nothing. Report the diff; do not commit.

## Not in this plan

One real `/add` run on a sample project to see whether the planner follows the sweep. It costs money and needs the user's yes.
