#!/bin/bash
# Coder self-probe checks. Run alone (bash tests/cases-probe.sh) or as part of run-tests.sh.
if ! declare -F check >/dev/null; then
  set -uo pipefail
  # shellcheck source=lib.sh
  source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
fi

pproj() { # two independent features with a locked example, two parallel workers
  new_project 2; S=.harness/step.sh; FL=.harness/feature-list.sh
  jq '.features |= map(.tags=[.id] | .examples=[{id:"EX001",name:"n",input:{a:1},expect:{status:200}}])' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
  $FL lock >/dev/null; git add -A; git commit -qm ex
  set_trusted_cfg '.parallel.max_workers=2'
}

echo "self-probe: parallel merge"
pproj
$S begin --new-run >/dev/null 2>&1; $S fanout plan >/dev/null 2>&1
for id in F001 F002; do (cd .harness/worktrees/$id && .harness/feature-list.sh red $id --skip t >/dev/null && .harness/feature-list.sh claim $id >/dev/null && echo $id > $id.txt && git add -A && git commit -qm "feat: $id"); done
check "workers' claims with examples land in the main tree" '$S fanout merge >$LOGD/p1.log 2>&1 && [[ "$($FL claimed | tr "\n" " ")" == "F001 F002 " ]]'
check "the RED record came along" 'jq -e ".features[0].attempts | any(.event==\"red-skip\")" .harness/feature_list.json >/dev/null'

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo; echo "passed: $PASS  failed: $FAIL"
  [[ $FAIL -eq 0 ]]
fi
