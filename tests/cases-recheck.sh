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

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo; echo "passed: $PASS  failed: $FAIL"
  [[ $FAIL -eq 0 ]]
fi
