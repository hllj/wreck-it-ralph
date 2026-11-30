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

rproj; fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1; $FL claim F001 >/dev/null; $R F001 pass "" >/dev/null 2>&1
check "a pass forgets the open defects"      '[[ "$(st_of F001)" == PASS && ! -e $O ]]'

rproj; echo '{"run":1,"session":1,"tester_started_at":"2026-11-30T10:00:00Z"}' > .harness/.step_state.json
fnd major; $R F001 fail x --findings $LOGD/f.json >/dev/null 2>&1
check "same run: judged like its first report" '[[ -f $O && -z "$(SC)" ]]'
echo '{"run":1,"session":2,"tester_started_at":"2026-11-30T10:00:00Z"}' > .harness/.step_state.json
check "next run: scoped"                     '[[ -n "$(SC)" ]]'

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo; echo "passed: $PASS  failed: $FAIL"
  [[ $FAIL -eq 0 ]]
fi
