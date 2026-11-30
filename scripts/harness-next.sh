#!/bin/bash
# harness-next.sh - the interactive orchestrator's one command (.harness/step.sh next).
#
# Usage: step.sh next [--new-run] [--max-sessions N] [--rollout L1|L2|L3] [--prev ok|failed|skipped [--step NAME]]
#        (with --prev, the one-line note about the step comes on stdin; --step names the step being reported, so a
#        report sent twice is not applied to the step after it)
#
# It notes the previous step, then does everything the gates need until there is an agent to launch: begins and
# ends sessions, runs the sprint contract and pipeline order, skips steps that do not apply, runs `cmd:` steps,
# and stops. It only calls the other step.sh commands, so every rule stays where it was.
# Output: the end-of-session lines of a session closed in this call (SESSION_END= and its warnings), then
#   ACTION=agent SESSION= TARGET= STEP= TYPE= OPTIONAL= [MODEL=] ---TASK--- <everything the subagent receives>
# or ACTION=stop REASON= CODE=
# Called again without --prev while a step is out, it prints that step again.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HARNESS_DIR="${HARNESS_DIR:-.harness}"
export HARNESS_DIR
STATE="$HARNESS_DIR/.step_state.json"
STEP="$PLUGIN_ROOT/scripts/harness-step.sh"
SAVED="$HARNESS_DIR/tmp/next-step.txt"

die() { echo "harness-next: $*" >&2; exit 1; }
emit() { printf '%s=%s\n' "$1" "$2"; }
kv() { sed -n "s/^$1=//p" <<<"$2" | head -n1; }
head_kv() { sed -n "1,/^---PROMPT---\$/s/^$1=//p" <<<"$2" | head -n1; } # spawn-info: keys before the prompt
st() { jq -r "$1" "$STATE" 2>/dev/null || true; }
st_edit() { local tmp="$STATE.tmp.$$"; jq "$@" "$STATE" > "$tmp" && mv "$tmp" "$STATE"; }
stop_now() { emit ACTION stop; emit REASON "$1"; emit CODE "$2"; exit 0; }
note() { printf '%s' "$3" | "$STEP" note "$1" "$2" >/dev/null; } # step status text

newrun=0; prev=""; reported=""; begin_args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --new-run) newrun=1; shift ;;
    --max-sessions) begin_args+=(--max-sessions "${2:?number required}"); shift 2 ;;
    --rollout) begin_args+=(--rollout "${2:?L1|L2|L3 required}"); shift 2 ;;
    --prev) prev="${2:?ok|failed|skipped required}"; shift 2 ;;
    --step) reported="${2:?step name required}"; shift 2 ;;
    *) die "unknown option: $1" ;;
  esac
done
case "$prev" in ""|ok|failed|skipped) ;; *) die "--prev must be ok, failed or skipped" ;; esac
text=""
if [[ -n "$prev" && ! -t 0 ]]; then text="$(cat)"; fi

# One `next` at a time: it ends and begins sessions.
LOCKDIR="$HARNESS_DIR/tmp/next.lock"
mkdir -p "$HARNESS_DIR/tmp"
if ! mkdir "$LOCKDIR" 2>/dev/null; then
  pid="$(cat "$LOCKDIR/pid" 2>/dev/null || true)"
  if { [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; } || { [[ -z "$pid" ]] && [[ -n "$(find "$LOCKDIR" -prune -mmin -1 2>/dev/null)" ]]; }; then
    die "another next is already running (pid ${pid:-unknown}); wait for it, then run next again"
  fi
  rm -rf "$LOCKDIR"; mkdir "$LOCKDIR" || die "another next is already running"
fi
echo $$ > "$LOCKDIR/pid"
trap 'rm -rf "$LOCKDIR"' EXIT

"$STEP" ledger collect >/dev/null 2>&1 || true

# Begin a session. Stops the call when the gate says there is nothing (more) to run.
begin_session() { # extra begin args
  local out
  out="$("$STEP" begin "$@")"
  if [[ "$(kv DECISION "$out")" != continue ]]; then
    rm -f "$SAVED"
    local k; for k in NOTE; do [[ -n "$(kv $k "$out")" ]] && emit $k "$(kv $k "$out")"; done
    stop_now "$(kv REASON "$out")" "$(kv CODE "$out")"
  fi
  sed -n -e '/^NOTE=/p' -e '/^ROLLOUT=/p' -e '/^BRANCH=/p' -e '/^BASE=/p' <<<"$out"
  st_edit '.next = {phase: "contract", cursor: 0, issued: []}'
}

end_session() {
  local out n run issued s
  n="$(st '.session')"; run="$(st '.run')"; issued="$(st '.next.issued // [] | unique | .[]')"
  out="$("$STEP" end)"
  rm -f "$SAVED"
  echo "SESSION_END=$n | $(kv STATS "$out") | commits $(kv COMMITS "$out") | diff $(kv DIFF_LINES "$out") lines | stuck $(kv STUCK "$out")"
  sed -n -e '/^NEEDS_HUMAN=/p' -e '/^WARN=/p' -e '/^VERIFY_FAILED=/p' -e '/^UNVERIFIED_RESET=/p' -e '/^TESTER_EDITED=/p' <<<"$out"
  for s in $issued; do # budgets rely on the ledger: say so when a launched agent left no usage
    jq -es --argjson run "$run" --argjson n "$n" --arg s "$s" 'any(.[]; .run == $run and .session == $n and .agent == $s)' "$HARNESS_DIR/ledger.jsonl" >/dev/null 2>&1 \
      || emit WARN "no usage recorded for step $s (is the plugin's SubagentStop hook active, and can .harness/step.sh ledger collect read the transcript?)"
  done
  st_edit 'del(.next)'
  if [[ "$(kv NEXT "$out")" == stop ]]; then
    st_edit --arg r "$(kv REASON "$out")" --arg c "$(kv CODE "$out")" '.stopped = {reason: $r, code: $c}'
    stop_now "$(kv REASON "$out")" "$(kv CODE "$out")"
  fi
}

step_text() { # name type optional model spawn-info task
  emit ACTION agent; emit SESSION "$(st .session)"; emit TARGET "$(st '.target // "none"')"; emit STEP "$1"; emit TYPE "$2"; emit OPTIONAL "$3"
  [[ -z "$4" ]] || emit MODEL "$4"
  echo "---TASK---"
  if grep -q '^---PROMPT---$' <<<"$5"; then sed '1,/^---PROMPT---$/d' <<<"$5"; echo; fi
  printf '%s\n' "$6"
}

# Try to hand out one step. Exits with the step printed; returns 0 when there was nothing to launch,
# 1 when the session must end now.
issue() { # step blocking
  local name="$1" blocking="$2" task info type optional model limits out rc=0
  task="$("$STEP" task "$name")" || die "could not build the task of step $name" # callers use ||, which turns set -e off here
  if [[ "$task" == SKIP:* ]]; then echo "skip $name: ${task#SKIP: }" >&2; return 0; fi
  info="$("$STEP" spawn-info "$name")" || { note "$name" failed "the step cannot be launched"; [[ "$blocking" == true ]] && return 1; return 0; }
  type="$(head_kv TYPE "$info")"; optional="$(head_kv OPTIONAL "$info")"; model="$(head_kv MODEL "$info")"
  case "$type" in
    gate) "$STEP" run-step "$name" >&2 || rc=$?
          if [[ $rc -ne 0 && "$blocking" == true ]]; then return 1; fi; return 0 ;;
    missing) note "$name" skipped "optional agent not found"; return 0 ;;
  esac
  limits="$("$STEP" timeout "$name")" || die "could not check the time limit of step $name"
  if [[ "$(kv EXPIRED "$limits")" == true ]]; then note "$name" failed "time budget used up"; return 1; fi
  case "$model" in sonnet|opus|haiku|fable) ;; *) model="" ;; esac # other names are for headless runs
  out="$(step_text "$name" "$type" "$optional" "$model" "$info" "$task")"
  mkdir -p "$HARNESS_DIR/tmp"; printf '%s\n' "$out" > "$SAVED"
  st_edit --arg s "$name" --argjson b "$blocking" '.next.pending = {step: $s, blocking: $b} | .next.issued = ((.next.issued // []) + [$s])'
  printf '%s\n' "$out"
  exit 0
}

if [[ $newrun -eq 1 ]]; then
  begin_session --new-run ${begin_args[@]+"${begin_args[@]}"}
else
  [[ -f "$STATE" ]] || die "no run yet: start with next --new-run"
  [[ ${#begin_args[@]} -eq 0 ]] || die "--max-sessions and --rollout need --new-run"
  if [[ -n "$(st '.stopped.code // empty')" ]]; then stop_now "$(st .stopped.reason)" "$(st .stopped.code)"; fi
  pending="$(st '.next.pending.step // empty')"
  if [[ -n "$pending" ]]; then
    if [[ -n "$reported" && "$reported" != "$pending" ]]; then
      echo "harness-next: step $reported was already reported; $pending is the step that is out" >&2; prev=""
    fi
    if [[ -z "$prev" ]]; then [[ -f "$SAVED" ]] || die "step $pending is out but its text is gone: pass --prev ok|failed"; cat "$SAVED"; exit 0; fi
    blocking="$(st '.next.pending.blocking')"
    note "$pending" "$prev" "$text"
    st_edit 'del(.next.pending)'
    if [[ "$prev" == skipped ]]; then st_edit --arg s "$pending" '.next.issued -= [$s]'; fi # nothing ran: no usage to expect
    if [[ "$prev" == failed && "$blocking" == true ]]; then end_session; fi
  fi
fi

while true; do
  if [[ "$(st '.in_session // false')" != true ]]; then begin_session
  elif [[ "$(st '.next.phase // empty')" == "" ]]; then st_edit '.next = {phase: "contract", cursor: 0, issued: []}'; fi

  broken=0
  while [[ "$(st .next.phase)" == contract ]]; do # propose and review until the gate says otherwise
    cn="$("$STEP" contract next)"; action="$(kv ACTION "$cn")"
    case "$action" in
      propose|review)
        cstep="$(kv STEP "$cn")"
        issue "$cstep" true || { broken=1; break; }
        st_edit '.next.phase = "pipeline"' ;; # the step did not apply
      escalated|blocked) echo "contract: $action $(kv TARGET "$cn")" >&2; st_edit '.next.phase = "pipeline"' ;;
      *) st_edit '.next.phase = "pipeline"' ;;
    esac
  done

  if [[ $broken -eq 0 ]]; then
    plan="$("$STEP" plan)"
    while true; do
      i="$(st '.next.cursor')"
      line="$(sed -n "$((i + 1))p" <<<"$plan")"
      [[ -n "$line" ]] || break
      st_edit '.next.cursor += 1'
      IFS=$'\t' read -r name blocking _ <<<"$line"
      issue "$name" "$blocking" || break
    done
  fi
  end_session
done
