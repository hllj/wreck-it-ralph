# shellcheck shell=bash
# Shared helpers of the script tests (sourced by run-tests.sh and cases-*.sh).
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
  jq '.claude_bin="'"$ROOT"'/tests/fake-claude.sh" | .coder.self_probe="off"' .harness/config.json > .harness/c && mv .harness/c .harness/config.json && .harness/step.sh trust accept >/dev/null
  git add -A; git commit -qm cfg
}

st_of() { .harness/feature-list.sh list | awk -F'\t' -v id="$1" '$1==id{print $2}'; }
set_cfg() { jq "$1" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; git add -A; git commit -qm cfg >/dev/null 2>&1 || true; }
set_trusted_cfg() { jq "$1" .harness/config.json > .harness/c && mv .harness/c .harness/config.json; .harness/step.sh trust accept >/dev/null; git add -A; git commit -qm cfg >/dev/null 2>&1 || true; }
