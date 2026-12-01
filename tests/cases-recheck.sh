#!/bin/bash
# Scoped re-verification checks. Run alone (bash tests/cases-recheck.sh) or as part of run-tests.sh.
if ! declare -F check >/dev/null; then
  set -uo pipefail
  # shellcheck source=lib.sh
  source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
fi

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

echo "recheck: open defects and scope"
SC() { "$ROOT/scripts/harness-recheck.sh" scope F001; }
rproj
check "first check is not scoped"            '[[ -x "$ROOT/scripts/harness-recheck.sh" && -z "$(SC)" ]]'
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
set_cfg '.tester.recheck="scoped"'; check "recheck: scoped turns it on" '[[ -n "$(SC)" ]]'
set_cfg '.tester.recheck="sometimes"'; check "an unknown recheck value is a full check, and says so" '[[ -z "$(SC 2>/dev/null)" ]] && out_has "tester.recheck" "$ROOT/scripts/harness-recheck.sh" scope F001'
set_cfg 'del(.tester.recheck)';     check "no key means scoped" '[[ -n "$(SC)" ]]'
jq '.features[0].description="changed"' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "a changed spec means full check"      '[[ -z "$(SC)" ]]'

rproj; fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1
$FL ask F001 "which?" >/dev/null; $FL answer F001 "that" >/dev/null; $FL claim F001 >/dev/null
check "a human answer means full check"      '[[ -f $O && -z "$(SC)" ]]'

rproj; fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1; $FL claim F001 >/dev/null
check "no open file means full check"        '[[ -n "$(SC)" ]] && rm -f $O && [[ -z "$(SC)" ]]'

rproj; fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1; $FL claim F001 >/dev/null; echo '[{"id":"D1","status":"fixed","observed":"ran it"}]' > $LOGD/p.json; $R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1
check "a pass forgets the open defects"      '[[ "$(st_of F001)" == PASS && ! -e $O ]]'

rproj; echo '{"run":1,"session":1,"tester_started_at":"2026-11-30T10:00:00Z"}' > .harness/.step_state.json
fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1
check "same run: judged like its first report" '[[ -f $O && -z "$(SC)" ]]'
echo '{"run":1,"session":2,"tester_started_at":"2026-11-30T10:00:00Z"}' > .harness/.step_state.json
check "next run: scoped"                     '[[ -n "$(SC)" ]]'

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

retry; pr fixed; fnd minor
echo '{"run":1,"session":3,"tester_started_at":"2026-11-30T11:00:00Z"}' > .harness/.step_state.json; pr still_broken
$R F001 fail x --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1
$R F001 fail x --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1
check "a repeated report files the proposal once" '[[ "$(pend)" == 1 ]] && jq -e "[.open[].id]==[\"D1\"] and .next==2" $O >/dev/null'
pr fixed
check "a repeated report can still correct itself to pass" '$R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1 && [[ "$(st_of F001)" == PASS ]]'

rproj; jq '.replay = {adapter:"cli", command:"echo"}' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
jq '.features[0].examples=[{id:"EX001",name:"e",input:{args:["hi"]},expect:{stdout:"bye"}}]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
.harness/replay.sh F001 --quiet >/dev/null 2>&1; $R F001 fail "replay" >/dev/null 2>&1; $FL red F001 --skip t >/dev/null; $FL claim F001 >/dev/null; .harness/replay.sh F001 --quiet >/dev/null 2>&1
check "a failing example still fails a re-check" '[[ -n "$("$ROOT/scripts/harness-recheck.sh" scope F001)" ]] && $R F001 fail "replay again" >/dev/null 2>&1 && [[ "$(st_of F001)" == FAIL ]]'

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

echo "recheck: review findings"
SC() { "$ROOT/scripts/harness-recheck.sh" scope F001; }
retry; $FL ask F001 "which?" >/dev/null; $FL answer F001 "that" >/dev/null; $FL claim F001 >/dev/null
$FL fail F001 "verify gate" >/dev/null; $FL claim F001 >/dev/null
check "a gate fail after an answer stays a full check" '[[ -f $O && -z "$(SC)" ]]'

retry; echo '{"run":1,"session":2,"tester_started_at":"2026-11-30T10:00:00Z"}' > .harness/.step_state.json
pr fixed; $R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1; fnd minor
check "same run: pass then a minor fail is refused" '! $R F001 fail x --prior $LOGD/p.json --findings $LOGD/f.json >/dev/null 2>&1 && [[ "$(st_of F001)" == PASS ]]'
pr still_broken
check "same run: pass can be corrected to still broken" '$R F001 fail x --prior $LOGD/p.json >/dev/null 2>&1 && [[ "$(st_of F001)" == FAIL ]] && jq -e "[.open[].id]==[\"D1\"]" $O >/dev/null'
echo '{"run":1,"session":3,"tester_started_at":"2026-11-30T12:00:00Z"}' > .harness/.step_state.json; $FL claim F001 >/dev/null
check "the next run is scoped on that fail"  'SC | jq -e "[.open[].id]==[\"D1\"]" >/dev/null'
retry; echo '{"run":1,"session":2,"tester_started_at":"2026-11-30T10:00:00Z"}' > .harness/.step_state.json
pr fixed; $R F001 pass "" --prior $LOGD/p.json >/dev/null 2>&1
echo '{"run":1,"session":3,"tester_started_at":"2026-11-30T12:00:00Z"}' > .harness/.step_state.json
check "a later run after a pass is a full check" '[[ -z "$(SC)" ]]'

retry; pr not_run
check "not run: both refusals point to blocked or inconclusive" '! $R F001 pass "" --prior $LOGD/p.json >$LOGD/n1.log 2>&1 && ! $R F001 fail x --prior $LOGD/p.json >$LOGD/n2.log 2>&1 && grep -q "blocked.*inconclusive" $LOGD/n1.log && grep -q "blocked.*inconclusive" $LOGD/n2.log && ! grep -q "report pass" $LOGD/n2.log'
check "the tester prompt says what to do when a defect cannot be checked" 'sed -n "/^## Re-check mode/,/^## Procedure/p" "$ROOT/agents/tester.md" | grep -q "not_run.*blocked.*inconclusive"'

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo; echo "passed: $PASS  failed: $FAIL"
  [[ $FAIL -eq 0 ]]
fi
