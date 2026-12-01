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

ON() { set_cfg '.coder.self_probe="required"'; }
sproj() { new_project 2; S=.harness/step.sh; FL=.harness/feature-list.sh; E=.harness/evidence/F001/self-probe.json; ON; rec; }
rec() { jq -n '[("bad_input","failure_midway","edge_data","real_environment") | {check:., status:"ran", did:"cmd", observed:"ok"}]' > "$LOGD/p.json"; }
bad_rec() { rec; jq "$1" "$LOGD/p.json" > "$LOGD/b.json"; }
nothing_recorded() { [[ ! -e $E ]] && jq -e '.features[0].attempts // [] | all(.event != "probe")' .harness/feature_list.json >/dev/null; }
refused() { bad_rec "$1"; ! $FL probe F001 --file "$LOGD/b.json" >/dev/null 2>&1 && nothing_recorded; }

echo "self-probe: claim gate"
sproj
check "claim refused without a record, and says how" '! $FL claim F001 >$LOGD/p2.log 2>&1 && grep -q "probe F001 --file" $LOGD/p2.log && for k in bad_input failure_midway edge_data real_environment; do grep -q $k $LOGD/p2.log || exit 1; done'
check "an object is refused"                 'refused "{}"'
check "a missing check is refused"           'refused ".[0:3]"'
check "a duplicated check is refused"        'refused ".[3] = .[0]"'
check "an unknown check is refused"          'refused ". + [{check:\"other\",status:\"ran\",did:\"a\",observed:\"b\"}]"'
check "an unknown status is refused"         'refused ".[0].status=\"skipped\""'
check "ran with a blank observed is refused" 'refused ".[0].observed=\"  \""'
check "ran without did is refused"           'refused "del(.[0].did)"'
check "not_applicable needs a why"           'refused ".[0]={check:\"bad_input\",status:\"not_applicable\",why:\"\"}"'
check "a non-string text is refused"         'refused ".[0].did=5"'
check "a non-JSON file is refused"           'echo nope > $LOGD/b.json; ! $FL probe F001 --file $LOGD/b.json >/dev/null 2>&1 && nothing_recorded'
check "a missing file is refused"            '! $FL probe F001 --file $LOGD/none.json >/dev/null 2>&1 && nothing_recorded'
check "a valid record is stored with the spec hash" '$FL probe F001 --file $LOGD/p.json >/dev/null && [[ "$(jq -r .spec $E)" == "$($FL spec-hash F001)" && "$(jq ".checks|length" $E)" == 4 ]]'
check "claim allowed with a record"          '$FL claim F001 >/dev/null'
$FL fail F001 x >/dev/null
check "a retry needs no new record"          '$FL claim F001 >/dev/null'
$FL fail F001 y >/dev/null
jq '.features[0].description="changed"' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "an amended spec needs a new record"   '! $FL claim F001 >/dev/null 2>&1'
jq '[.[] | {check, status:"not_applicable", why:"docs only"}]' $LOGD/p.json > $LOGD/na.json
check "all not_applicable with a why is accepted" '$FL probe F001 --file $LOGD/na.json >/dev/null && $FL claim F001 >/dev/null'

new_project 2; FL=.harness/feature-list.sh; $FL claim F001 >/dev/null; $FL fail F001 old >/dev/null; ON
check "a feature failed before the upgrade is refused, with the how" '! $FL claim F001 >$LOGD/p3.log 2>&1 && grep -q "probe F001 --file" $LOGD/p3.log'

sproj; $FL probe F001 --file $LOGD/p.json >/dev/null
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do $FL claim F001 >/dev/null 2>&1; $FL fail F001 again >/dev/null; done
check "many retries do not lose the record"   '$FL claim F001 >/dev/null 2>&1 && jq -e ".features[0].attempts | length == 20" .harness/feature_list.json >/dev/null'

echo "self-probe: config"
sproj
set_cfg '.coder.self_probe="off"'
check "off: claim needs no record"           '! $FL probe-needed F001 && $FL claim F001 >/dev/null'
$FL fail F001 x >/dev/null; set_cfg 'del(.coder)'
check "no key means required"                '! $FL claim F001 >/dev/null 2>&1'
set_cfg '.coder.self_probe="maybe"'
check "an unknown value means required, and says so" '! $FL claim F001 >$LOGD/p4.log 2>&1 && grep -q "coder.self_probe" $LOGD/p4.log'
echo '{' > .harness/config.json
check "a broken config does not drop the requirement" '$FL probe-needed F001 2>/dev/null && ! $FL claim F001 >/dev/null 2>&1'
P="$(mktemp -d)"; cd "$P"; git init -q; git config user.email t@t; git config user.name t; "$ROOT/scripts/harness-setup.sh" >/dev/null 2>&1
check "a fresh harness requires it"          '[[ "$(jq -r .coder.self_probe .harness/config.json)" == required ]]'
new_project 1; ON; .harness/step.sh trust accept >/dev/null
jq '.coder.self_probe="off"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "turning it off is part of trust"      '! .harness/step.sh trust status >/dev/null 2>&1'
check "trust show says when it is off"       'out_has "self_probe" .harness/step.sh trust show'

echo "self-probe: parallel workers"
pproj; set_trusted_cfg '.coder.self_probe="required"'; rec
$S begin --new-run >/dev/null 2>&1; $S fanout plan >/dev/null 2>&1
for id in F001 F002; do (cd .harness/worktrees/$id && .harness/feature-list.sh red $id --skip t >/dev/null && .harness/feature-list.sh probe $id --file $LOGD/p.json >/dev/null && .harness/feature-list.sh claim $id >/dev/null && echo $id > $id.txt && git add -A && git commit -qm "feat: $id"); done
check "workers' probed claims land in the main tree" '$S fanout merge >$LOGD/p5.log 2>&1 && [[ "$($FL claimed | tr "\n" " ")" == "F001 F002 " ]] && ! $FL probe-needed F001'
check "the workers' record files come along"    '[[ "$(jq ".checks|length" .harness/evidence/F001/self-probe.json 2>/dev/null)" == 4 && -f .harness/evidence/F002/self-probe.json ]]'

echo "self-probe: tasks and prompts"
new_project 1; S=.harness/step.sh; FL=.harness/feature-list.sh; set_trusted_cfg '.coder.self_probe="required"'; rec
$S begin --new-run >/dev/null 2>&1
check "the coder task asks for the self-probe"  'out_has "SELF-PROBE of F001 before claiming" $S task coder && out_has "feature-list.sh probe F001 --file" $S task coder && for k in bad_input failure_midway edge_data real_environment; do out_has $k $S task coder || exit 1; done'
$FL probe F001 --file $LOGD/p.json >/dev/null
check "no reminder once recorded"               '! out_has "SELF-PROBE" $S task coder'
$FL claim F001 >/dev/null
check "the tester task never mentions it"       'o="$($S task tester)"; grep -q "awaiting verification: F001" <<<"$o" && ! grep -qi "self.probe" <<<"$o"'
new_project 1; $S begin --new-run >/dev/null 2>&1
check "no reminder when off"                    'out_has "Target feature: F001" $S task coder && ! out_has "SELF-PROBE" $S task coder'
pproj; set_trusted_cfg '.coder.self_probe="required"'
$S begin --new-run >/dev/null 2>&1; $S fanout plan >/dev/null 2>&1
check "a parallel worker is asked too"          'out_has "SELF-PROBE of F001 before claiming" $S fanout task F001'
check "the coder prompt names the command and the four checks" 'grep -q "feature-list.sh probe <ID>" "$ROOT/agents/coder.md" && for k in bad_input failure_midway edge_data real_environment; do grep -q "$k" "$ROOT/agents/coder.md" || exit 1; done'
check "the tester prompt does not"              '! grep -qi "self.probe" "$ROOT/agents/tester.md"'

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo; echo "passed: $PASS  failed: $FAIL"
  [[ $FAIL -eq 0 ]]
fi
