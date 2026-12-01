#!/bin/bash
# harness-step.sh - deterministic gates for one harness session.
#
# Shared by BOTH loop modes so the rules live in code, not in an LLM's memory:
#   - /harness-run  (Claude Code orchestrator spawning coder/tester subagents)
#   - .harness/run.sh (headless runner spawning `claude -p` processes)
#
# Usage: .harness/step.sh <command> [args]
#   begin [--new-run] [--max-sessions N] [--owner-pid PID] [--rollout L1|L2|L3]
#         Decide whether to start another session. Prints KEY=VALUE lines:
#         DECISION=continue|done|stop  SESSION=n  TARGET=<feature id>  STATS=...  REASON=...  CODE=<exit code>
#   contract next                judge the last sprint contract step and say what runs next: ACTION=none|propose|review|done|escalated|blocked
#   plan                         list pipeline steps: name<TAB>blocking<TAB>every<TAB>when
#   task <name>                  print the task message for the step, or "SKIP: <why>"
#   agent-info <role>            MODEL=, PERMISSION_MODE=, READ_ONLY= for a role launched outside the pipeline (planner, initializer)
#   spawn-info <name>            TYPE=<subagent type> | general-purpose | gate, OPTIONAL=true|false;
#                                for general-purpose the prompt follows "---PROMPT---"
#   run-step <name>              run a `cmd:` pipeline step in the gate (exit code = result)
#   fanout plan|task <ID>|merge|cleanup   parallel coders in git worktrees (headless; parallel.max_workers > 1):
#                                plan picks the batch and creates worktrees (WORKERS=n, WORKER=<id> <path>),
#                                merge folds each worker branch back and applies its claim/question/proposals
#   end                          after the pipeline: spec-lock check, clean tree, stuck detection.
#                                Prints PASSING, STATS, COMMITS, STUCK, NEXT=continue|stop, REASON, CODE
#   summary <reason> <code>      print + save the run summary (.harness/last-run.md)
#   note <agent> ok|failed|skipped [text]   append one line to this session's notes (text may come from stdin)
#   ledger add <agent> [--cost USD] [--tokens N] [--input-tokens N] [--output-tokens N] [--ms N] [--turns N] [--mode M]
#                                record what an agent run cost (headless: parsed from claude's JSON output;
#                                interactive: the orchestrator passes the usage the Agent tool reported)
#   ledger report [--all] [--by session]   tokens (in, out, cache, total), escalations and, when known, cost per role and model
#   ledger total                 TOKENS= (in + out + cache creation; cache reads excluded), CACHE_READ=, COST=, MINUTES=, RUNS=
#   next [--new-run] [--prev ok|failed|skipped]   interactive loop: note the last step, print the next agent or the stop
#   progress [<ID>]              the recent progress.md entries and the ones about <ID> (at most 8192 bytes)
#   budget                       REMAINING_USD= (empty when no cost cap) for the current run
#   verify                       run gate-owned verify commands for claimed features (also run
#                                automatically before the tester and at `end`); failures -> `fail`
#   trust status|show|accept|accept-verify   review/record the risky repo-supplied config (README "Trust")
#   unlock                       remove a stale loop lock (use only when no loop is running)
#
# begin --new-run stop codes: 4 dirty tree, 5 config not trusted, 6 git identity missing, 7 another loop running
# begin/end stop codes:       2 max sessions, 3 stuck, 8 waiting for a human answer, 9 blocked by dependencies,
#                             10 budget exhausted (cost/tokens/wall time), 11 session diff over budget.max_diff_lines,
#                             12 rollout branch problem (detached HEAD, no commits, or not on the run branch)
#                             13 evaluator calibration failed (the replay comparison passes a known-bad case)
#
# Rollout (config `rollout`, or --rollout on a new run):
#   L3  unattended: commit on the current branch (default)
#   L2  assisted:   work on a new branch harness/run-<time>; at the end optionally push it and open a PR
#                   (rollout_push / rollout_pr); your branch is never committed to
#   L1  shadow:     work on harness/shadow-<time>, then switch back to your branch and leave only a report

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HARNESS_DIR="${HARNESS_DIR:-.harness}"
export HARNESS_DIR
CFG="$HARNESS_DIR/config.json"
FL="$PLUGIN_ROOT/scripts/feature-list.sh"
STATE="$HARNESS_DIR/.step_state.json"
SESSION_FILE="$HARNESS_DIR/session_count"
STEP_LAST="$HARNESS_DIR/.step_last.json" # session of each step's last successful run
# shellcheck source=harness-ignores.sh
source "$PLUGIN_ROOT/scripts/harness-ignores.sh"
# shellcheck source=harness-lib.sh
source "$PLUGIN_ROOT/scripts/harness-lib.sh"

die() { echo "harness-step: $*" >&2; exit 1; }
command -v jq >/dev/null || die "jq is required"
[[ -f "$CFG" ]] || die "$CFG missing - run /wreck-it-ralph:init first"
[[ "${1:-}" == "trust" || -f "$HARNESS_DIR/feature_list.json" ]] || die "feature_list.json missing - initializer has not run"
git rev-parse --git-dir >/dev/null 2>&1 || die "not a git repository"
if [[ -f "$HARNESS_DIR/.step_state.json" ]] && ! jq -e 'type == "object"' "$HARNESS_DIR/.step_state.json" >/dev/null 2>&1; then
  die "$HARNESS_DIR/.step_state.json is corrupted; start a new run with: .harness/step.sh begin --new-run"
fi

cfg() { jq -r "$1" "$CFG"; }
emit() { printf '%s=%s\n' "$1" "$2"; }
st_get() { jq -r --arg k "$1" '.[$k] // empty' "$STATE" 2>/dev/null || true; }
st_set() { local tmp="$STATE.tmp.$$"; jq --arg k "$1" --argjson v "$2" '.[$k] = $v' "$STATE" > "$tmp" && mv "$tmp" "$STATE"; }
st_set_s() { st_set "$1" "$(jq -Rn --arg s "$2" '$s')"; }
passing() { "$FL" stats | sed 's#/.*##'; }
claimed_ids() { "$FL" claimed | tr '\n' ' ' | sed 's/ *$//'; }
st_get_json() { jq -c --arg k "$1" '.[$k] // []' "$STATE" 2>/dev/null || echo '[]'; }
git_identity_ok() { [[ -n "$(git config user.email 2>/dev/null)" && -n "$(git config user.name 2>/dev/null)" ]] || [[ -n "${GIT_AUTHOR_EMAIL:-}" && -n "${GIT_AUTHOR_NAME:-}" ]]; }
COMMIT_FAILED=0
safe_commit() { # message; never swallows a failure
  git add -A
  git diff --cached --quiet && return 0
  if ! git commit -qm "$1" >/dev/null 2>&1; then
    echo "harness: WARNING git commit failed (is git user.name/user.email set? a hook failing?)" >&2
    COMMIT_FAILED=1; return 1
  fi
}
# Pipeline steps: {"agent": "coder"} (classic) or {"name": "review", "use": "agent:plugin:agent" | "agent:name" |
# "skill:name" | "command:/plugin:cmd args" | "cmd:shell", "optional": true}. A step's name is its handle.
STEPNAME='def stepname: .name // .agent // ((.use // "step") | sub("^[a-z]+:\\s*/?"; "") | gsub("[^A-Za-z0-9_-]+"; "-") | .[0:40]);'
step_entry() { # the two sprint-contract steps exist without a pipeline entry
  jq -c --arg a "$1" "$STEPNAME"' . as $c | [.pipeline[]? | select(stepname == $a)] | .[0] //
    (if $a == "contract" then {name: $a, use: "agent:coder", model: ($c.contract.proposer_model // "")}
     elif $a == "contract-review" then {name: $a, use: "agent:tester", model: ($c.contract.reviewer_model // "")}
     else {} end)' "$CFG"
}
# Per-role settings (config "agents": {"<role>": {"model": "...", "permission_mode": "..."}}).
# Precedence for the model: pipeline step "model" > agents.<role>.model > top-level "model" > session default.
# The planner ALWAYS runs in plan mode (read-only, it returns a proposal payload and the orchestrator files it):
# no config value can weaken that.
# Escalation (coder only): once the target feature has >= agents.coder.escalate_after failed attempts, the
# coder runs on agents.coder.escalate_model instead of its normal model, before the loop gives up and asks
# a human. A "model" set on the pipeline step pins it and disables escalation.
ESCALATED=""
agent_model() { # role [step-entry-json]
  local role="$1" entry="${2-}" m; [[ -n "$entry" ]] || entry="{}"
  ESCALATED=""
  m="$(jq -r '.model // ""' <<<"$entry")"
  if [[ -z "$m" && "$role" == coder ]]; then
    local em ea tgt fails
    em="$(jq -r '.agents.coder.escalate_model // ""' "$CFG")"; ea="$(jq -r '.agents.coder.escalate_after // 1' "$CFG")"
    tgt="$(st_get target 2>/dev/null || true)"
    if [[ -n "$em" && "$em" != inherit && -n "$tgt" && "$tgt" != none && "$ea" =~ ^[0-9]+$ && "$ea" -gt 0 ]]; then
      fails="$("$FL" failures "$tgt" 2>/dev/null || echo 0)"
      if [[ "$fails" =~ ^[0-9]+$ && "$fails" -ge "$ea" ]]; then ESCALATED="true"; echo "$em"; return 0; fi
    fi
  fi
  [[ -z "$m" ]] && m="$(jq -r --arg r "$role" '.agents[$r].model // ""' "$CFG")"
  [[ -z "$m" ]] && m="$(jq -r '.model // ""' "$CFG")"
  [[ "$m" == inherit ]] && m=""
  echo "$m"
}
esc_flag() { agent_model "$1" "${2-}" >/dev/null; echo "$ESCALATED"; }  # NB: subshell-free, sets ESCALATED in this call only
agent_perm() { # role [step-entry-json]
  local role="$1" entry="${2-}" p; [[ -n "$entry" ]] || entry="{}"
  [[ "$role" == planner ]] && { echo plan; return 0; }
  p="$(jq -r '.permission_mode // ""' <<<"$entry")"
  [[ -z "$p" ]] && p="$(jq -r --arg r "$role" '.agents[$r].permission_mode // ""' "$CFG")"
  echo "$p"
}
cmd_agent_info() { # <role>: what a command needs to launch that role as a subagent
  local role="${1:?role required (initializer|planner|coder|tester|curator)}" m p
  m="$(agent_model "$role")"; p="$(agent_perm "$role")"
  echo "ROLE=$role"; [[ -n "$m" ]] && echo "MODEL=$m"; [[ -n "$p" ]] && echo "PERMISSION_MODE=$p"
  [[ "$role" == planner ]] && echo "READ_ONLY=true"
  return 0
}
is_extension() { case "$1" in agent:*:*|skill:*|command:*) return 0 ;; esac; return 1; } # another plugin's agent / a skill
has_tester() { jq -e 'any(.pipeline[]?; .agent == "tester" or .use == "agent:tester")' "$CFG" >/dev/null; }
hooks_allowed() { is_trusted; }


# ---------- trust: repo-supplied config can execute code, so it must be reviewed once per machine ----------
TRUST_FILE="$HARNESS_DIR/.trusted"
mcp_path() { cfg '.mcp_config // ""'; }
trust_material() { # everything that can run commands or steer agents with elevated rights
  jq -S '{permission_mode, allowed_tools, final_verify_command, verify_static, claude_bin, model, mcp_config,
          uses: [.pipeline[]? | .use // empty], models: [.pipeline[]? | .model // empty], agents: (.agents // {}), hooks: (.hooks // {}),
          rollout_push, rollout_pr, parallel} + (if .replay then {replay} else {} end) + (if .tester then {tester} else {} end) + (if .coder then {coder} else {} end) + (if .coverage then {coverage: {tool: .coverage.tool, cmd: .coverage.cmd}} else {} end)' "$CFG"
  local m; m="$(mcp_path)"; if [[ -n "$m" && -f "$m" ]]; then echo "## mcp: $m"; cat "$m"; fi
  local f; for f in $(ls "$HARNESS_DIR"/agents/*.md 2>/dev/null | sort); do echo "## agent: $f"; cat "$f"; done
}
trust_hash() { trust_material | sha; }
# Per-feature verify commands are trusted separately (line 2 of .trusted): the initializer and approved
# proposals add them, and both are reviewed by the user, so they can be accepted without re-trusting config.
# Part 2 also covers .harness/stop.sh, which the initializer writes and the gate runs at the end of a run.
verify_hash() {
  local v; v="$("$FL" verify-cmds 2>/dev/null || true)"
  [[ -f "$HARNESS_DIR/stop.sh" ]] && v="$v"$'\n## stop.sh\n'"$(cat "$HARNESS_DIR/stop.sh")"
  if [[ -z "$v" ]]; then echo none; else printf '%s' "$v" | sha; fi
}
config_trusted() { [[ -f "$TRUST_FILE" && "$(sed -n 1p "$TRUST_FILE")" == "$(trust_hash)" ]]; }
is_trusted() { config_trusted && [[ "$(sed -n 2p "$TRUST_FILE" | sed 's/^$/none/')" == "$(verify_hash)" ]]; }

cmd_trust() {
  case "${1:-status}" in
    status) if is_trusted; then echo "trusted"; else echo "NOT trusted: run /wreck-it-ralph:trust to review" >&2; return 1; fi ;;
    accept-verify) # extend trust to the current feature verify commands; only if the config itself is trusted
      config_trusted || die "config is not trusted; review it with /wreck-it-ralph:trust"
      { trust_hash; verify_hash; } > "$TRUST_FILE"; echo "verify commands trusted" ;;
    show)
      echo "These settings come from files in this repository and can run commands on your machine:"
      echo
      echo "permission_mode:      $(cfg '.permission_mode // "default"')"
      echo "allowed_tools:        $(cfg '.allowed_tools // ""')"
      echo "claude_bin:           $(cfg '.claude_bin // "claude"')"
      echo "model:                $(cfg '.model // ""')"
      echo "final_verify_command: $(cfg '.final_verify_command // ""')"
      echo "verify_static:        $(cfg '.verify_static // ""')"
      if [[ -n "$(cfg '.coverage.cmd // ""')" ]]; then echo "coverage.cmd:         $(cfg '.coverage.cmd') (runs the test suite under coverage)"; fi
      if [[ "$(cfg '(.tester.allow_paths // []) | length')" != 0 ]]; then echo "tester.allow_paths:    $(cfg '.tester.allow_paths | join(", ")') (the read-only guard ignores these paths)"; fi
      if [[ "$(cfg '.tester.read_only | if . == null then true else . end')" != true ]]; then echo "tester.read_only:     false (the tester may edit product source)"; fi
      if [[ "$(cfg '.coder.self_probe // "required"')" != required ]]; then echo "coder.self_probe:     $(cfg '.coder.self_probe') (\"off\": the coder may claim without recording what it tried)"; fi
      if [[ -n "$(cfg '.replay.command // ""')" ]]; then echo "replay.command:       $(cfg '.replay.command') (runs with example arguments; replay.base_url: $(cfg '.replay.base_url // ""'))"; fi
      local u; u="$(jq -r '.pipeline[]? | select(.use) | "  \(.name // "-"): \(.use)\(if .optional then " (optional)" else "" end)"' "$CFG")"
      if [[ -n "$u" ]]; then echo; echo "Pipeline extensions (other plugins' agents/skills, shell steps):"; echo "$u"; fi
      local h; h="$(jq -r '(.hooks // {}) | to_entries[] | .key as $k | (.value | if type == "string" then [.] else . end)[] | "  \($k): \(.)"' "$CFG")"
      if [[ -n "$h" ]]; then echo; echo "Hooks (run on harness events):"; echo "$h"; fi
      local v; v="$("$FL" verify-cmds 2>/dev/null || true)"
      if [[ -n "$v" ]]; then echo; echo "Feature verify commands (feature_list.json):"; printf '%s\n' "$v" | sort -u | sed 's/^/  $ /'; fi
      if [[ -f "$HARNESS_DIR/stop.sh" ]]; then echo; echo "Cleanup script run by the gate at the end of each run ($HARNESS_DIR/stop.sh):"; sed 's/^/  | /' "$HARNESS_DIR/stop.sh"; fi
      local am; am="$(jq -r '(.agents // {}) | to_entries[] | select(.value.model or .value.permission_mode) | "  \(.key): model=\(.value.model // "-") permission_mode=\(if .key == "planner" then "plan (always)" else (.value.permission_mode // "-") end)"' "$CFG")"
      if [[ -n "$am" ]]; then echo; echo "Per-role agents:"; echo "$am"; fi
      local pm; pm="$(jq -r '.pipeline[]? | select(.model) | "  \(.name // .agent): \(.model)"' "$CFG")"
      if [[ -n "$pm" ]]; then echo; echo "Per-step models:"; echo "$pm"; fi
      local m; m="$(mcp_path)"
      if [[ -n "$m" && -f "$m" ]]; then echo; echo "MCP servers ($m):"; jq -r '.mcpServers | to_entries[] | "  \(.key): \(.value.command) \((.value.args // []) | join(" "))"' "$m" 2>/dev/null || cat "$m"; fi
      local f any=0; for f in "$HARNESS_DIR"/agents/*.md; do [[ -f "$f" ]] || continue; any=1; done
      if [[ $any -eq 1 ]]; then echo; echo "Custom agent prompts (.harness/agents/):"; ls "$HARNESS_DIR"/agents/*.md | sed 's/^/  /'; fi
      echo; if is_trusted; then echo "Status: trusted"; else echo "Status: NOT trusted yet"; fi ;;
    accept) { trust_hash; verify_hash; } > "$TRUST_FILE"; echo "trust recorded" ;;
    *) die "usage: trust status|show|accept|accept-verify" ;;
  esac
}


# ---------- single loop per project (heartbeat lock; headless runners also register their pid) ----------
LOCK="$HARNESS_DIR/.lock"   # lock_live() comes from harness-lib.sh
lock_write() { jq -n --argjson pid "$1" --argjson ts "$(date +%s)" '{pid:$pid, ts:$ts}' > "$LOCK"; }
lock_touch() { [[ -f "$LOCK" ]] && lock_write "$(jq -r '.pid // 0' "$LOCK" 2>/dev/null || echo 0)" || true; }

# stop decision helper (prints DECISION lines)
stop_decision() { emit DECISION stop; emit REASON "$1"; emit CODE "$2"; }

# Keep progress.md small enough to read every session: move older entries to progress/archive-NNN.md
# (split at an entry heading), keep the newest ~150 lines. learnings.md holds the distilled lessons.
rotate_progress() {
  local f="$HARNESS_DIR/progress.md" max size total cut n arch
  max="$(cfg '.progress_max_kb // 64')"
  [[ -f "$f" && "$max" =~ ^[0-9]+$ && "$max" -gt 0 ]] || return 0
  size="$(wc -c < "$f" | tr -d ' ')"
  (( size > max * 1024 )) || return 0
  total="$(wc -l < "$f" | tr -d ' ')"; cut=$(( total - 150 )); (( cut > 1 )) || return 0
  cut="$(awk -v c="$cut" 'NR >= c && /^## / {print NR; exit}' "$f")"; cut="${cut:-$(( total - 150 ))}"
  mkdir -p "$HARNESS_DIR/progress"
  n=$(( $(find "$HARNESS_DIR/progress" -name 'archive-*.md' | wc -l) + 1 )); arch="$HARNESS_DIR/progress/archive-$(printf '%03d' "$n").md"
  head -n $(( cut - 1 )) "$f" > "$arch"
  { echo "# Progress log"; echo
    echo "(append-only; older entries were moved to progress/archive-*.md; distilled lessons are in learnings.md)"; echo
    tail -n +"$cut" "$f"; } > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
  echo "harness: progress.md over ${max}KB; moved older entries to $arch" >&2
}

ensure_clean_state() { # session
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "harness: agents left uncommitted changes; committing so the next session starts clean" >&2
    local big f
    big="$(git status --porcelain --untracked-files=all | sed 's/^...//' | while IFS= read -r f; do
      [[ -f "$f" && "$(wc -c < "$f")" -gt 5242880 ]] && echo "$f"; done | head -n 3 || true)"
    [[ -n "$big" ]] && echo "harness: WARNING large files (>5MB) are being committed; consider .gitignore: $(echo "$big" | tr '\n' ' ')" >&2
    safe_commit "harness: session $1 auto-commit (uncommitted changes left by agent)" || true
  fi
}

check_spec_lock() {
  if ! "$FL" verify-lock 2>/dev/null; then
    echo "harness: an agent edited the feature spec; restoring it from the lock snapshot" >&2
    "$FL" restore >&2
    safe_commit "harness: restored feature_list.json spec (agents may only change statuses)" || true
  fi
}

final_verification() { # 0 if ok or not configured
  local cmd; cmd="$(cfg '.final_verify_command // ""')"
  [[ -z "$cmd" ]] && return 0
  mkdir -p "$HARNESS_DIR/sessions"
  bash -c "$cmd" > "$HARNESS_DIR/sessions/final-verify.log" 2>&1
}

SNAP_LOCK="$HARNESS_DIR/.lock_snapshot.json"
SNAP_PROPS="$HARNESS_DIR/.proposals_snapshot.json"
LIST_LOCK="$HARNESS_DIR/.feature_list.lock.json"
PROPS="$HARNESS_DIR/proposals.json"

LEDGER="$HARNESS_DIR/ledger.jsonl"
bcfg() { jq -r --arg k "$1" '(.budget // {})[$k] // 0' "$CFG"; }   # budget.<key>, 0 = unlimited
num_ok() { [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]; }

ledger_totals() { # -> "cost tokens runs" for the current run (state .run)
  local run; run="$(st_get run)"
  if [[ -z "$run" || ! -f "$LEDGER" ]]; then echo "0 0 0"; return 0; fi
  jq -rs --argjson run "$run" '[.[] | select(.run == $run and .agent != "orchestrator")] as $e
    | "\([$e[].cost_usd // 0] | add // 0 | . * 10000 | round / 10000) \([$e[] | (.input_tokens // 0) + (.output_tokens // 0) + (.cache_creation_tokens // 0) + (.tokens // 0)] | add // 0) \($e | length)"' "$LEDGER" 2>/dev/null || echo "0 0 0"
}
ledger_cache_read() { # cache-read tokens of the current run (not part of TOKENS)
  local run; run="$(st_get run)"
  if [[ -z "$run" || ! -f "$LEDGER" ]]; then echo 0; return 0; fi
  jq -rs --argjson run "$run" '[.[] | select(.run == $run and .agent != "orchestrator") | .cache_read_tokens // 0] | add // 0' "$LEDGER" 2>/dev/null || echo 0
}
run_minutes() { local run; run="$(st_get run)"; if [[ -n "$run" ]]; then echo $(( ($(date +%s) - run) / 60 )); else echo 0; fi; }

collect_usage() { "$PLUGIN_ROOT/scripts/harness-usage.sh" collect; } # queued agent transcripts -> ledger lines
collect_quietly() { collect_usage >/dev/null 2>&1 || true; }               # never lets usage recording stop the loop
mark_step() { # name entry: what the usage hook records for the agent that runs this step
  [[ -f "$STATE" ]] || return 0
  local role="$1" use; use="$(jq -r '.use // ""' <<<"$2")"
  case "$use" in agent:*:*) ;; agent:*) role="${use#agent:}" ;; esac
  st_set_s step_name "$1"; st_set_s step_type "$( (cmd_spawn_info "$1" 2>/dev/null || true) | sed -n 's/^TYPE=//p' | head -n1)"
  st_set step_escalated "$([[ -n "$(esc_flag "$role" "$2")" ]] && echo true || echo false)"
}
cmd_ledger() {
  local sub="${1:-}"; shift || true
  case "$sub" in
    add)
      local agent="${1:?agent required}" cost="" tokens="" itok="" otok="" ms="" turns="" mode="interactive" model="" esc="" ccre="" cread=""; shift
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --cost) cost="${2:-}"; shift 2 ;; --tokens) tokens="${2:-}"; shift 2 ;;
          --input-tokens) itok="${2:-}"; shift 2 ;; --output-tokens) otok="${2:-}"; shift 2 ;;
          --ms) ms="${2:-}"; shift 2 ;; --turns) turns="${2:-}"; shift 2 ;; --mode) mode="${2:-}"; shift 2 ;; --cache-creation) ccre="${2:-}"; shift 2 ;; --cache-read) cread="${2:-}"; shift 2 ;; --model) model="${2:-}"; shift 2 ;; --escalated) esc="true"; shift ;;
          *) die "unknown ledger option: $1" ;;
        esac
      done
      local v; for v in "$cost" "$tokens" "$itok" "$otok" "$ccre" "$cread" "$ms" "$turns"; do [[ -z "$v" ]] || num_ok "$v" || die "ledger values must be numbers, got: $v"; done
      local run session; run="$(st_get run)"; session="$(st_get session)"
      jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson run "${run:-0}" --argjson session "${session:-0}" \
        --arg agent "$agent" --arg mode "$mode" --arg model "$model" --arg esc "$esc" --arg cost "$cost" --arg tokens "$tokens" --arg itok "$itok" --arg otok "$otok" --arg ccre "$ccre" --arg cread "$cread" --arg ms "$ms" --arg turns "$turns" '
        def n($x): if $x == "" then null else ($x | tonumber) end;
        {at: $at, run: $run, session: $session, agent: $agent, mode: $mode, model: (if $model == "" then null else $model end), escalated: (if $esc == "true" then true else null end), cost_usd: n($cost), tokens: n($tokens),
         input_tokens: n($itok), output_tokens: n($otok), cache_creation_tokens: n($ccre), cache_read_tokens: n($cread), duration_ms: n($ms), turns: n($turns)} | with_entries(select(.value != null))' >> "$LEDGER"
      echo "recorded"
      ;;
    collect) collect_usage ;;
    total)
      collect_quietly
      local t; read -r -a t <<<"$(ledger_totals)"
      emit COST "${t[0]}"; emit TOKENS "${t[1]}"; emit CACHE_READ "$(ledger_cache_read)"; emit MINUTES "$(run_minutes)"; emit RUNS "${t[2]}"
      ;;
    report) # tokens per role and model: ledger report [--all] [--by session]  (default: the current run)
      collect_usage >/dev/null || true
      [[ -f "$LEDGER" ]] || { echo "no ledger yet"; return 0; }
      local run="" by="role"
      run="$(st_get run)"
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --all) run=""; shift ;;
          --by) by="${2:-}"; [[ "$by" == session || "$by" == role ]] || die "--by role|session"; shift 2 ;;
          *) die "usage: ledger report [--all] [--by role|session]" ;;
        esac
      done
      local tbl
      tbl="$(jq -rs --arg run "$run" --arg by "$by" --arg priced "$(jq -r '.updated // "-"' "$PLUGIN_ROOT/scripts/prices.json")" '
        def tot: (.input_tokens // 0) + (.output_tokens // 0) + (.cache_creation_tokens // 0) + (.tokens // 0);
        def splitless: (.tokens != null and .input_tokens == null);
        def r2: . * 100 | round / 100;
        [.[] | select($run == "" or (.run | tostring) == $run)] as $e
        | [$e[] | select(.agent != "orchestrator")] as $counted
        | ([$e[] | select(.cost_usd != null)] | length > 0) as $hascost
        | if ($e | length) == 0 then "no runs recorded"
          else
            ((if $by == "session" then ["SESSION"] else [] end)
              + ["ROLE","MODEL","RUNS","ESC","IN","OUT","CACHE_NEW","TOTAL","CACHE_READ"]
              + (if $hascost then ["COST_USD"] else [] end) + ["MINUTES"] | @tsv),
            ($e | group_by(if $by == "session" then [.session, .agent, (.model // "-")] else [.agent, (.model // "-")] end)[] | . as $g
              | ((if $by == "session" then [($g[0].session | tostring)] else [] end)
                + [$g[0].agent, ($g[0].model // "-"), ($g | length), ([$g[] | select(.escalated)] | length),
                   ([$g[].input_tokens // 0] | add), ([$g[].output_tokens // 0] | add), ([$g[].cache_creation_tokens // 0] | add),
                   (([$g[] | tot] | add | tostring) + (if any($g[]; splitless) then "*" else "" end)),
                   ([$g[].cache_read_tokens // 0] | add)]
                + (if $hascost then [([$g[].cost_usd // 0] | add | r2)] else [] end)
                + [([$g[].duration_ms // 0] | add / 60000 | . * 10 | round / 10)]) | @tsv),
            (((if $by == "session" then ["TOTAL","-"] else ["TOTAL"] end)
                + ["-", ($counted | length), ([$counted[] | select(.escalated)] | length),
                   ([$counted[].input_tokens // 0] | add // 0), ([$counted[].output_tokens // 0] | add // 0), ([$counted[].cache_creation_tokens // 0] | add // 0),
                   ([$counted[] | tot] | add // 0), ([$counted[].cache_read_tokens // 0] | add // 0)]
                + (if $hascost then [([$counted[].cost_usd // 0] | add // 0 | r2)] else [] end) + ["-"]) | @tsv),
            (if any($e[]; .cost_estimated) then "NOTE: cost is estimated from scripts/prices.json (\($priced)) and config.pricing" else empty end),
            ([$e[] | select(.source == "transcript" and .cost_usd == null) | .model] | unique
              | if length > 0 then "NOTE: no price for: \(join(", ")) (tokens are counted, cost is not)" else empty end),
            (if any($e[]; .agent == "orchestrator") then "NOTE: orchestrator is the main session since the run began (it may include other chat); it is not counted in TOTAL or any budget" else empty end),
            (if any($e[]; splitless)
             then "NOTE: * in-session runs report a total only (no in/out/cache split). TOTAL = in + out + cache_new; CACHE_READ is not counted"
             else "NOTE: TOTAL = in + out + cache_new; CACHE_READ is not counted" end)
          end' "$LEDGER")"
      printf '%s\n' "$tbl" | grep -v '^NOTE: ' | column -t -s "$(printf '\t')"
      printf '%s\n' "$tbl" | sed -n 's/^NOTE: //p' ;;
    *) die "usage: ledger add|collect|total|report [--all] [--by role|session]" ;;
  esac
}

cmd_budget() {
  collect_quietly
  local cap; cap="$(bcfg max_cost_usd)"
  if [[ "$cap" == "0" ]]; then emit REMAINING_USD ""; return 0; fi
  local t; read -r -a t <<<"$(ledger_totals)"
  emit REMAINING_USD "$(jq -n --argjson c "$cap" --argjson s "${t[0]}" '[$c - $s, 0] | max | . * 100 | floor / 100')"
}

# Wall-time limits for ONE agent call: the tightest of budget.max_agent_minutes, what is left of
# budget.max_session_minutes (since `begin`) and what is left of budget.max_wall_minutes (since the run began).
# Sets T_SECS (0 = no cap), T_SRC (agent|session|run) and T_EXPIRED (true when a session/run cap is already used up).
timeout_calc() {
  local now cap es run left; now="$(date +%s)"; T_SECS=0; T_SRC=""; T_EXPIRED=false
  _t_pick() { # seconds-left source
    left="$1"; if (( left <= 0 )); then T_EXPIRED=true; left=1; fi
    if (( T_SECS == 0 || left < T_SECS )); then T_SECS=$left; T_SRC="$2"; fi
  }
  cap="$(bcfg max_agent_minutes)"
  if [[ "$cap" != "0" ]]; then _t_pick "$(jq -n --argjson c "$cap" '$c * 60 | floor')" agent; fi
  cap="$(bcfg max_session_minutes)"; es="$(st_get session_epoch)"
  if [[ "$cap" != "0" && -n "$es" ]]; then _t_pick "$(jq -n --argjson c "$cap" --argjson e "$es" --argjson n "$now" '$c * 60 - ($n - $e) | floor')" session; fi
  cap="$(bcfg max_wall_minutes)"; run="$(st_get run)"
  if [[ "$cap" != "0" && -n "$run" ]]; then _t_pick "$(jq -n --argjson c "$cap" --argjson e "$run" --argjson n "$now" '$c * 60 - ($n - $e) | floor')" run; fi
  return 0
}
cmd_timeout() { # [agent]: how long may this agent run? (the headless runner enforces it; interactive mode cannot kill a subagent)
  timeout_calc; emit TIMEOUT_SECONDS "$T_SECS"; emit SOURCE "$T_SRC"; emit EXPIRED "$T_EXPIRED"
}

budget_exhausted() { # prints a reason when a run budget is used up
  local t cap; read -r -a t <<<"$(ledger_totals)"
  cap="$(bcfg max_cost_usd)"
  if [[ "$cap" != "0" ]] && jq -en --argjson c "$cap" --argjson s "${t[0]}" '$s >= $c' >/dev/null; then echo "cost \$${t[0]} reached budget.max_cost_usd \$$cap"; return 0; fi
  cap="$(bcfg max_tokens)"
  if [[ "$cap" != "0" && "${t[1]%.*}" -ge "$cap" ]]; then echo "${t[1]%.*} tokens reached budget.max_tokens $cap"; return 0; fi
  cap="$(bcfg max_wall_minutes)"
  if [[ "$cap" != "0" && "$(run_minutes)" -ge "$cap" ]]; then echo "$(run_minutes) minutes reached budget.max_wall_minutes $cap"; return 0; fi
  return 1
}

session_diff_lines() { # lines added+removed since the session started, outside .harness/
  local base; base="$(st_get head_before)"
  if [[ -z "$base" || "$base" == none ]]; then echo 0; return 0; fi
  git diff --numstat "$base" HEAD -- . ':!.harness' 2>/dev/null | awk '$1 ~ /^[0-9]+$/ {s += $1 + $2} END {print s + 0}'
}

ids_json() { "$FL" ids --status "$1" | jq -R -s -c 'split("\n")|map(select(length>0))'; }

# ---------- tester read-only guard ----------
# The tester is an independent evaluator: it may write under .harness/ and temp dirs, never the product. The gate
# does not trust that to a prompt: it fingerprints the product tree (everything outside .harness/ and
# tester.allow_paths) as a git tree object when the tester starts and again at `end`.
product_tree() {
  local idx rc=0 spec=(. ':!.harness') p
  while IFS= read -r p; do [[ -n "$p" ]] && spec+=(":(exclude)$p"); done < <(jq -r '(.tester.allow_paths // [])[]' "$CFG" 2>/dev/null)
  idx="$(mktemp "${TMPDIR:-/tmp}/ralph-idx.XXXXXX")"; rm -f "$idx"
  GIT_INDEX_FILE="$idx" git add -A -- "${spec[@]}" >/dev/null 2>&1 || rc=1
  [[ $rc -eq 0 ]] && GIT_INDEX_FILE="$idx" git write-tree 2>/dev/null || rc=1
  rm -f "$idx"; return $rc
}
tester_guard_on() { [[ "$(cfg '.tester.read_only | if . == null then true else . end')" == true ]]; }
GUARD_FILES=""; GUARD_STRAY=""
# Compare the product tree with the tester's start snapshot. Puts every change back. Sets GUARD_FILES (tracked
# source changed: the tester's evidence is void) and GUARD_STRAY (new untracked files only: probe leftovers, removed).
tester_guard() { # [commit message when changes are reverted]
  local before after line st path
  before="$(st_get tester_tree)"; [[ -n "$before" ]] || return 0
  st_set_s tester_tree ""
  after="$(product_tree)" || { echo "harness: WARNING could not fingerprint the product tree; tester read-only check skipped" >&2; return 0; }
  [[ "$after" == "$before" ]] && return 0
  while IFS=$'\t' read -r st path; do
    [[ -z "$path" ]] && continue
    if [[ "$st" == A ]]; then
      if git cat-file -e "HEAD:$path" 2>/dev/null; then GUARD_FILES="$GUARD_FILES $path"; git rm -q -f -- "$path" >/dev/null 2>&1 || rm -f -- "$path"
      else GUARD_STRAY="$GUARD_STRAY $path"; rm -rf -- "$path"; fi
    else
      GUARD_FILES="$GUARD_FILES $path"; git checkout -q "$before" -- "$path" >/dev/null 2>&1 || echo "harness: WARNING could not restore $path" >&2
    fi
  done < <(git -c core.quotepath=off diff-tree -r --name-status "$before" "$after")
  GUARD_FILES="${GUARD_FILES# }"; GUARD_STRAY="${GUARD_STRAY# }"
  local msg="${1-}"
  [[ -n "$msg" ]] || msg="harness: reverted the tester's edits to product source (the tester is read-only)"
  [[ -n "$GUARD_FILES" ]] && safe_commit "$msg" || true
  return 0
}

# ---------- GOAL.md guard ----------
# GOAL.md is a living document, but only the user changes it (through the main session, between loop sessions).
# Reviewers judge work against it, so an agent that could edit it could move the goal to fit its work.
GOAL_REL="GOAL.md"; GOAL_RESTORED=0
goal_snapshot() {
  if [[ -f "$HARNESS_DIR/$GOAL_REL" ]]; then cp "$HARNESS_DIR/$GOAL_REL" "$HARNESS_DIR/.goal.snapshot"; st_set_s goal_snapshot present
  else rm -f "$HARNESS_DIR/.goal.snapshot"; st_set_s goal_snapshot absent; fi
}
goal_guard() {
  local state goal="$HARNESS_DIR/$GOAL_REL" snap="$HARNESS_DIR/.goal.snapshot"
  state="$(st_get goal_snapshot)"; GOAL_RESTORED=0
  case "$state" in
    present) [[ -f "$snap" ]] || return 0; cmp -s "$snap" "$goal" 2>/dev/null && return 0 ;;
    absent)  [[ -e "$goal" ]] || return 0 ;;
    *) return 0 ;; # a session begun by an older version
  esac
  if [[ -f "$goal" ]]; then mkdir -p "$HARNESS_DIR/tmp"; cp "$goal" "$HARNESS_DIR/tmp/GOAL.rejected.md"; fi
  if [[ "$state" == present ]]; then cp "$snap" "$goal"; else rm -f "$goal"; fi
  GOAL_RESTORED=1
  echo "harness: WARNING GOAL.md changed during the session (only the user changes it); restored" >&2
  if [[ "$state" == present ]] || git ls-files --error-unmatch "$goal" >/dev/null 2>&1; then
    git add -A -- "$goal" >/dev/null 2>&1 || true
    git diff --cached --quiet -- "$goal" || git commit -qm "harness: restored GOAL.md (only the user changes it)" -- "$goal" >/dev/null 2>&1 \
      || echo "harness: WARNING could not commit the restored GOAL.md" >&2
  fi
  return 0
}

# ---------- sprint contract loop ----------
# Before the coder implements, a proposer writes a contract and an independent reviewer judges it, in the same
# session, until it is approved, needs a human, or stops making progress. The gate owns the transitions:
# only an approval it saw happen in a review step counts, and neither step may change the product.
CONTRACT="$PLUGIN_ROOT/scripts/contract.sh"
GATE_CONTRACTS="$HARNESS_DIR/.contracts_gate.json"
contract_on() { [[ "$(cfg '.contract.mode // "off"')" != off ]]; }
contract_required() { # id
  local rc=0; "$CONTRACT" required "$1" || rc=$?
  [[ $rc -le 1 ]] || die "cannot tell whether $1 needs a sprint contract (fix contract in $CFG)"
  return $rc
}
contract_open() { jq -e --arg id "$1" '.features[] | select(.id == $id) | .dropped != true and ((.status // "todo") | IN("todo", "failing"))' "$HARNESS_DIR/feature_list.json" >/dev/null 2>&1; }
gate_record() { # id content-hash
  local tmp="$GATE_CONTRACTS.tmp.$$"
  [[ -f "$GATE_CONTRACTS" ]] || echo '{}' > "$GATE_CONTRACTS"
  jq --arg id "$1" --arg h "$2" '.[$id] = $h' "$GATE_CONTRACTS" > "$tmp" && mv "$tmp" "$GATE_CONTRACTS"
}
gate_approved() { # id: approved, unchanged, not stale, and the gate saw the approval
  "$CONTRACT" check "$1" >/dev/null 2>&1 || return 1
  [[ "$(jq -r --arg id "$1" '.[$id] // ""' "$GATE_CONTRACTS" 2>/dev/null)" == "$("$CONTRACT" info "$1" | jq -r .hash)" ]]
}
contract_block() { st_set contract_blocked true; echo "harness: WARNING sprint contract of $1: $2" >&2; }
contract_settle() { # judge what the last contract step did
  local step id before info state start_hash edited=0
  step="$(st_get contract_step)"; [[ -n "$step" ]] || return 0
  id="$(st_get target)"; before="$(st_get contract_before)"; st_set_s contract_step ""
  st_set_s tester_tree "$(st_get contract_tree)"; st_set_s contract_tree ""
  GUARD_FILES=""; GUARD_STRAY=""
  tester_guard "harness: reverted product edits made by a sprint contract step (no code before an approved contract)"
  [[ -n "$GUARD_FILES$GUARD_STRAY" ]] && edited=1
  GUARD_FILES=""; GUARD_STRAY=""
  info="$("$CONTRACT" info "$id")"; state="$(jq -r .state <<<"$info")"
  if [[ "$step" == contract ]]; then
    if [[ "$state" == approved ]]; then "$CONTRACT" void "$id" "the proposer cannot approve its own contract"; info="$("$CONTRACT" info "$id")"; fi
    if [[ $edited -eq 1 ]]; then contract_block "$id" "the proposer changed the product; reverted"
    elif [[ "$(jq -r '"\(.state)|\(.round)|\(.hash)|\(.stale)|\(.escalated)"' <<<"$info")" == "$before" ]]; then contract_block "$id" "the proposer did not propose a contract"; fi
  else
    start_hash="$(cut -d'|' -f3 <<<"$before")"
    if [[ $edited -eq 1 || "$(jq -r .hash <<<"$info")" != "$start_hash" ]]; then
      [[ -n "$state" ]] && "$CONTRACT" void "$id" "the reviewer changed the contract or the product"
      contract_block "$id" "the reviewer changed the contract or the product; its verdict is void"
    elif [[ "$state" == approved ]]; then gate_record "$id" "$start_hash"
    elif [[ "$state" == proposed ]]; then contract_block "$id" "the reviewer recorded no verdict"
    fi
  fi
}
contract_act() { # action step id: remember what is about to run
  st_set_s contract_step "$2"
  st_set_s contract_before "$("$CONTRACT" info "$3" | jq -r '"\(.state)|\(.round)|\(.hash)|\(.stale)|\(.escalated)"')"
  st_set_s contract_tree "$(product_tree 2>/dev/null || true)"
  emit ACTION "$1"; emit STEP "$2"; emit TARGET "$3"
}
cmd_contract() {
  [[ "${1:-}" == next ]] || die "usage: contract next"
  local id info state max
  [[ "$(st_get in_session)" == true ]] || die "contract next needs a session (run begin first)"
  contract_settle
  if [[ "$(st_get contract_blocked)" == true ]]; then emit ACTION blocked; return 0; fi
  id="$(st_get target)"
  if ! contract_on || [[ -z "$id" || "$id" == none ]] || ! contract_open "$id" || ! contract_required "$id"; then emit ACTION none; return 0; fi
  max="$(cfg '.contract.max_rounds // 2')"; [[ "$max" =~ ^[0-9]+$ && "$max" -gt 0 ]] || die "contract.max_rounds must be a positive number"
  info="$("$CONTRACT" info "$id")"; state="$(jq -r .state <<<"$info")"
  if [[ "$state" == approved && "$(jq -r .stale <<<"$info")" == false ]]; then
    if gate_approved "$id"; then emit ACTION "done"; emit TARGET "$id"; return 0; fi
    "$CONTRACT" void "$id" "no review step approved this content"; info="$("$CONTRACT" info "$id")"; state=proposed
  fi
  if [[ -z "$state" || "$(jq -r .stale <<<"$info")" == true ]]; then contract_act propose contract "$id"; return 0; fi
  if [[ "$state" == proposed ]]; then
    if [[ "$(cfg '.contract.require_review | if . == null then true else . end')" != true ]]; then
      "$CONTRACT" review "$id" approved >/dev/null; gate_record "$id" "$("$CONTRACT" info "$id" | jq -r .hash)"
      emit ACTION "done"; emit TARGET "$id"; return 0
    fi
    contract_act review contract-review "$id"; return 0
  fi
  # needs_revision or needs_human
  if [[ "$(jq -r .escalated <<<"$info")" == true ]]; then contract_act propose contract "$id"; return 0; fi
  if [[ "$state" == needs_human || "$(jq -r .repeated <<<"$info")" == true || "$(jq -r .round <<<"$info")" -ge "$max" ]]; then
    "$CONTRACT" escalate "$id" >/dev/null; emit ACTION escalated; emit TARGET "$id"; return 0
  fi
  contract_act propose contract "$id"
}
contract_task() { # step id -> the task text of a contract step
  local step="$1" id="$2" round findings=""
  round="$("$CONTRACT" status "$id" | cut -f3)"
  if [[ "$step" == contract ]]; then
    [[ -f "$HARNESS_DIR/contracts/$id.review-$round.json" ]] \
      && findings="$(jq -r 'def list(f): [.findings[] | select(f) | "[\(.criterion // "-")] \(.issue)"] | join("; ");
          select(.verdict != "approved")
          | "The last review (round \(.round)) asked for changes, fix each: " + list((.severity // "blocking") == "blocking")
            + (list(.severity == "advisory") as $a | if $a == "" then "" else ". Optional (advisory, take only the cheap ones): " + $a end)' "$HARNESS_DIR/contracts/$id.review-$round.json")"
    printf '%s' "Mode: CONTRACT PROPOSAL for $id. Do NOT implement anything and do not change any file outside .harness/. Write the sprint contract to .harness/tmp/contract-$id.json and submit it with .harness/contract.sh propose $id --file .harness/tmp/contract-$id.json (fix what it reports until it is accepted). $(feature_context "$id") $findings"
  else
    local history="" last="" prev="$HARNESS_DIR/contracts/$id.review-$((round - 1)).json"
    if [[ $round -ge 2 && -f "$prev" ]]; then
      history="$(jq -r '"Round \(.round) blocked on: " + ([.findings[] | select((.severity // "blocking") == "blocking") | "[\(.criterion // "-")] \(.issue)"] | join("; "))
          + ". Block now only if one of these is still not fixed, the revision broke something, or a correct implementation would fail the contract (or a wrong one be required); anything you could have raised earlier is advisory."' "$prev")"
    fi
    [[ "$round" -ge "$(cfg '.contract.max_rounds // 2')" ]] && last=" This is the last round: a needs_revision now stops the feature until a human answers."
    printf '%s' "Mode: CONTRACT REVIEW of $id (round $round). Do not change the contract or any file outside .harness/. Read .harness/feature-list.sh show $id, .harness/contract.sh show $id and .harness/GOAL.md if present; judge the contract against the spec only. Record one verdict: .harness/contract.sh review $id approved, or .harness/contract.sh review $id needs_revision|needs_human --file <findings.json> with [{\"criterion\": \"C001\", \"issue\": \"...\", \"severity\": \"blocking|advisory\"}]. Only blocking findings justify needs_revision or needs_human; when every open point is advisory, approve and pass them with --file. $history$last $(jq -r --arg id "$id" '.features[] | select(.id == $id) | if (.answer // "") != "" then "Human answer for \(.id): \(.answer)." else "" end' "$HARNESS_DIR/feature_list.json")"
  fi
}
contract_enforce() { # a feature claimed this session needs a contract the gate saw approved
  local id
  contract_on || return 0
  for id in $(jq -r -n --argjson before "$(st_get_json contract_claimed_before)" --argjson now "$(ids_json claimed)" --argjson passed "$(ids_json passing)" \
      --argjson pb "$(st_get_json pass_ids_before)" '(($now + ($passed - $pb)) - $before) | .[]'); do
    contract_required "$id" || continue
    gate_approved "$id" && continue
    "$FL" fail "$id" "claimed without a sprint contract approved by the review step; reset" >/dev/null
    echo "harness: WARNING $id was claimed without an approved sprint contract; reset to failing" >&2
    st_set contract_unauth "$(st_get_json contract_unauth | jq -c --arg id "$id" '. + [$id]')"
  done
}

cmd_begin() {
  local newrun=0 maxs="" owner=0 rollout_opt=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --new-run) newrun=1; shift ;;
      --rollout) rollout_opt="${2:?L1|L2|L3 required}"; shift 2 ;;
      --max-sessions) maxs="${2:?number required}"; shift 2 ;;
      --owner-pid) owner="${2:?pid required}"; shift 2 ;;
      *) die "unknown option: $1" ;;
    esac
  done
  [[ "$owner" =~ ^[0-9]+$ ]] || die "--owner-pid must be a number"
  [[ -z "$maxs" || "$maxs" =~ ^[0-9]+$ ]] || die "--max-sessions must be a non-negative integer, got: $maxs"
  [[ -z "$rollout_opt" || "$rollout_opt" =~ ^L[123]$ ]] || die "--rollout must be L1, L2 or L3, got: $rollout_opt"
  mkdir -p "$HARNESS_DIR/sessions"
  collect_quietly # before a new run replaces the state the queued entries belong to
  if [[ $newrun -eq 1 || ! -f "$STATE" ]]; then
    if ! is_trusted; then
      stop_decision "harness config is not trusted yet (it can run commands): review it with /wreck-it-ralph:trust, then start again" 5; return 0
    fi
    if ! git_identity_ok; then
      stop_decision "git identity is not configured, so harness commits would fail: git config user.name \"Your Name\" && git config user.email you@example.com" 6; return 0
    fi
    if [[ "$(cfg '.allow_dirty // false')" != "true" ]] && git rev-parse --verify -q HEAD >/dev/null 2>&1; then
      local dirty; dirty="$(git status --porcelain --untracked-files=all -- . ':!.harness' ':!.gitignore' 2>/dev/null | head -n 5 || true)"
      if [[ -n "$dirty" ]]; then
        stop_decision "uncommitted changes in the working tree would be swept into harness commits; commit/stash them (or set allow_dirty in config.json): $(echo "$dirty" | tr '\n' ';' | cut -c1-200)" 4; return 0
      fi
    fi
    if lock_live; then
      stop_decision "another harness loop is already running here (lock: $LOCK). If none is running, clear it with: .harness/step.sh unlock" 7; return 0
    fi
    if [[ "$(cfg '.calibration.enabled | if . == null then true else . end')" == true ]]; then
      local crc=0 cout
      cout="$("$PLUGIN_ROOT/scripts/harness-calibrate.sh" run --quiet 2>&1)" || crc=$?
      if [[ $crc -eq 2 ]]; then
        stop_decision "evaluator calibration failed: the replay comparison passes a known-bad case (a false positive, the most dangerous error). Details: .harness/calibrate.sh run. $(tail -n 1 <<<"$cout")" 13; return 0
      fi
      [[ $crc -ne 0 ]] && emit NOTE "evaluator calibration: $(tail -n 1 <<<"$cout") (a false negative: the engine fails a case that should pass; see .harness/calibrate.sh run)"
    fi
    lock_write "$owner"
    if [[ -f "$HARNESS_DIR/STOP" ]]; then rm -f "$HARNESS_DIR/STOP"; emit NOTE "cleared a STOP flag left from an earlier cancel (starting a new run overrides it)"; fi
    local rollout base="" rbranch=""
    rollout="${rollout_opt:-$(cfg '.rollout // "L3"')}"
    [[ "$rollout" =~ ^L[123]$ ]] || { rm -f "$LOCK"; die "config rollout must be L1, L2 or L3, got: $rollout"; }
    if [[ "$rollout" != L3 ]]; then
      base="$(git branch --show-current 2>/dev/null || true)"
      if [[ -z "$base" ]] || ! git rev-parse --verify -q HEAD >/dev/null 2>&1; then
        rm -f "$LOCK"; stop_decision "rollout $rollout needs a checked-out branch with at least one commit (detached HEAD or empty repository)" 12; return 0
      fi
      if [[ "$base" == harness/* && -n "$(git config "branch.$base.harnessBase" 2>/dev/null)" ]]; then
        rbranch="$base"; base="$(git config "branch.$rbranch.harnessBase")"   # resume an earlier run branch
      else
        rbranch="harness/$([[ "$rollout" == L1 ]] && echo shadow || echo run)-$(date +%Y%m%d-%H%M%S)"
        git checkout -q -b "$rbranch" || { rm -f "$LOCK"; stop_decision "could not create branch $rbranch" 12; return 0; }
        git config "branch.$rbranch.harnessBase" "$base"; git config "branch.$rbranch.harnessRollout" "$rollout"
      fi
      emit ROLLOUT "$rollout"; emit BRANCH "$rbranch"; emit BASE "$base"
    fi
    jq -n --argjson run "$(date +%s)" --arg head "$(git rev-parse HEAD 2>/dev/null || echo "")" \
          --argjson max "${maxs:-$(cfg '.max_sessions // 100')}" \
      --argjson s0 "$(cat "$SESSION_FILE" 2>/dev/null || echo 0)" \
      --arg rollout "$rollout" --arg rb "$rbranch" --arg base "$base" \
      --argjson headless "$([[ -n "${HARNESS_HEADLESS:-}" ]] && echo true || echo false)" \
      '{headless:$headless, run:$run, start_head:$head, ran:0, stuck:0, extra_task:"", max:$max, session:0, session_start:$s0, in_session:false,
        rollout:$rollout, run_branch:$rb, base_branch:$base}' > "$STATE"
    ensure_all_ignores "$HARNESS_DIR" >&2 || true
    [[ -d "$WT_DIR" ]] && cmd_fanout cleanup
    fire run_started "stats=$("$FL" stats)" >&2
  fi

  lock_touch
  local ran max stuck limit
  ran="$(st_get ran)"; max="$(st_get max)"; stuck="$(st_get stuck)"; limit="$(cfg '.stuck_limit // 3')"

  if [[ -f "$HARNESS_DIR/STOP" ]]; then
    emit DECISION stop; emit REASON "stopped by STOP flag"; emit CODE 0; return 0
  fi
  local rb; rb="$(st_get run_branch)"
  if [[ -n "$rb" && "$(git branch --show-current 2>/dev/null)" != "$rb" ]]; then
    stop_decision "not on this run's branch $rb (now on '$(git branch --show-current 2>/dev/null)'); switch back with: git checkout $rb" 12; return 0
  fi
  if [[ "$ran" -ge "$max" ]]; then
    emit DECISION stop; emit REASON "max sessions reached"; emit CODE 2; return 0
  fi
  if [[ "$stuck" -ge "$limit" ]]; then
    emit DECISION stop; emit REASON "stuck: no progress for $limit sessions"; emit CODE 3; return 0
  fi
  local spent; if spent="$(budget_exhausted)"; then
    emit DECISION stop; emit REASON "budget exhausted: $spent"; emit CODE 10; return 0
  fi
  if "$FL" done; then
    if final_verification; then
      emit DECISION done; emit REASON "complete: all features pass"; emit CODE 0; return 0
    fi
    st_set_s extra_task "All features are marked passing but the final verification command failed (output in $HARNESS_DIR/sessions/final-verify.log). Command: $(cfg '.final_verify_command'). Fix the root cause."
  fi

  local target; target="$("$FL" next | cut -f1 || true)"
  if [[ -z "$target" && -z "$(claimed_ids)" ]] && ! "$FL" done; then
    local waiting; waiting="$("$FL" ids --status needs_human | tr '\n' ' ' | sed 's/ *$//')"
    if [[ -n "$waiting" ]]; then
      stop_decision "waiting for a human: $waiting need an answer (see .harness/feature-list.sh questions; answer with /wreck-it-ralph:backlog answer <ID> \"...\")" 8; return 0
    fi
    stop_decision "blocked: no remaining feature has its dependencies passing ($("$FL" list --failing | cut -f1 | tr '\n' ' ' | sed 's/ *$//'))" 9; return 0
  fi

  if [[ -z "$target" && -n "$(claimed_ids)" ]]; then
    local run_iso; run_iso="$(date -u -r "$(st_get run)" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(st_get run)" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "")"
    if [[ -n "$run_iso" && "$(claimed_ids)" == "$("$FL" blocked-ids --since "$run_iso" | tr '\n' ' ' | sed 's/ *$//')" ]]; then
      stop_decision "blocked: the tester could not verify $(claimed_ids) (app or environment problem, not a logic failure; see progress.md and .harness/evidence/). Fix it (.harness/init.sh must start the app), then run again" 9; return 0
    fi
  fi

  local n; n=$(( $(cat "$SESSION_FILE" 2>/dev/null || echo 0) + 1 ))
  echo "$n" > "$SESSION_FILE"
  st_set session "$n"; st_set ran $((ran + 1))
  st_set pass_before "$(passing)"
  st_set human_before "$("$FL" count needs_human)"
  st_set pass_ids_before "$(ids_json passing)"
  st_set verified_ids '[]'
  st_set verify_done 0
  st_set_s verify_failed ""
  st_set_s head_before "$(git rev-parse HEAD 2>/dev/null || echo none)"
  st_set_s tester_tree ""
  if [[ -f "$HARNESS_DIR/calibration/cases.json" ]]; then cp "$HARNESS_DIR/calibration/cases.json" "$HARNESS_DIR/.calibration_cases.snapshot"; else rm -f "$HARNESS_DIR/.calibration_cases.snapshot"; fi
  st_set_s target "$target"
  goal_snapshot
  st_set_s contract_step ""; st_set_s contract_tree ""; st_set contract_blocked false; st_set contract_unauth '[]'
  st_set contract_claimed_before "$(ids_json claimed)"
  # Snapshot the spec lock and proposals: an approval made during the session is undone at `end`.
  if [[ -f "$LIST_LOCK" ]]; then cp "$LIST_LOCK" "$SNAP_LOCK"; else rm -f "$SNAP_LOCK"; fi
  if [[ -f "$PROPS" ]]; then cp "$PROPS" "$SNAP_PROPS"; else rm -f "$SNAP_PROPS"; fi
  st_set in_session true
  st_set_s session_started_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  st_set session_epoch "$(date +%s)"
  fire session_started "session=$n" "target=${target:-none}" "stats=$("$FL" stats)" >&2
  emit DECISION continue; emit SESSION "$n"; emit TARGET "${target:-none}"; emit STATS "$("$FL" stats)"
}

cmd_plan() { jq -r "$STEPNAME"' .pipeline[] | [stepname, (if has("blocking") then .blocking else (has("use") | not) end), (.every // 1), (.when // "always")] | @tsv' "$CFG"; }

# Gate-owned verification: commands the agents cannot fake. Runs once per session, before the
# tester (or any step with when=claimed), and at `end` when no such step ran.
cmd_verify() {
  local n; n="$(st_get session)"
  contract_enforce
  [[ "$(st_get verify_done)" == "1" ]] && return 0
  st_set verify_done 1
  local static id cmd failed ran log failed_ids=""
  static="$(cfg '.verify_static // ""')"
  for id in $(claimed_ids); do
    fire feature_claimed "feature=$id" "session=${n:-0}" >&2
    failed=""; ran=0; log="$HARNESS_DIR/sessions/$(printf '%03d' "${n:-0}")-verify-$id.log"
    while IFS= read -r cmd; do
      [[ -z "$cmd" ]] && continue
      ran=1; printf '$ %s\n' "$cmd" >> "$log"
      if ! bash -c "$cmd" >> "$log" 2>&1 < /dev/null; then failed="$cmd"; break; fi
    done < <( { [[ -n "$static" ]] && printf '%s\n' "$static"; "$FL" verify-cmds "$id"; } || true )
    if [[ -n "$failed" ]]; then
      "$FL" fail "$id" "verify command failed: $failed | $(tail -n 5 "$log" | tr '\n' ' ' | cut -c1-240) (log: $log)" >/dev/null
      echo "harness: verify failed for $id: $failed" >&2
      fire verify_failed "feature=$id" "command=$failed" "session=${n:-0}" >&2
      failed_ids="$failed_ids $id"
    elif [[ $ran -eq 1 ]]; then
      echo "harness: verify commands passed for $id" >&2
    fi
  done
  st_set_s verify_failed "${failed_ids# }"
  [[ -n "$failed_ids" ]] && emit VERIFY_FAILED "${failed_ids# }"
  return 0
}

# one defect as task text, long values cut
DEFECT_LINE='def line: "[\(if .id then "\(.id) " else "" end)\(.severity // "?")/\(.kind // "?")\(if .criterion then " " + (.criterion | tostring | .[0:120]) else "" end)] input \(.input | tojson | .[0:120]) expected \(.expected | tojson | .[0:120]) observed \(.observed | tojson | .[0:120])";'
feature_context() { # id -> extra task text for a retry: last failure, human answer
  [[ -z "$1" ]] && return 0
  jq -r --arg id "$1" '.features[] | select(.id == $id)
    | ([ (if (.answer // "") != "" then "Human answer for \(.id): \(.answer)." else empty end),
         (if (.notes // "") != "" then "Previous attempt failed: \(.notes | .[0:400]). Do not repeat the approach that failed." else empty end) ] | join(" "))' \
    "$HARNESS_DIR/feature_list.json"
  local rj="$HARNESS_DIR/evidence/$1/report.json"
  if [[ -f "$rj" ]]; then
    jq -r 'select(.status == "failed" and ((.contract.failed // 0) > 0))
      | "Failed contract criteria (fix each): " + ([.contract.criteria[] | select(.status == "fail") | "[\(.id)] \(.text | .[0:120]): observed \(.observed | .[0:160])"] | .[0:5] | join(" | "))' "$rj" 2>/dev/null || true
  fi
  # the open defects outlive a later blocked verdict, so they come first; without that file, the last report's findings
  local of="$HARNESS_DIR/evidence/$1/open-findings.json"
  if jq -e '.open | type == "array"' "$of" >/dev/null 2>&1; then
    jq -r "$DEFECT_LINE"' select((.open | length) > 0) | "Tester findings (fix each; they are observed, not guesses): " + ([.open[] | line] | join(" | "))' "$of" 2>/dev/null || true
  elif [[ -f "$rj" ]]; then
    jq -r "$DEFECT_LINE"' select(.status == "failed" and ((.findings // []) | length) > 0)
      | "Tester findings (fix each; they are observed, not guesses): " + ([.findings[0:5][] | line] | join(" | "))' "$rj" 2>/dev/null || true
  fi
}

probe_task() { # id -> the self-probe reminder while the feature still needs its record
  [[ -n "$1" && "$1" != none ]] && "$FL" probe-needed "$1" 2>/dev/null || return 0
  echo "SELF-PROBE of $1 before claiming: try bad_input, failure_midway, edge_data and real_environment (see your self-probe rule), fix whatever contradicts the description, then record what you ran and saw with .harness/feature-list.sh probe $1 --file <p.json>; claim is refused without it."
}

cmd_task() {
  local agent="${1:?step name required}" entry n every when target extra
  entry="$(step_entry "$agent")"
  every="$(jq -r '.every // 1' <<<"$entry")"; when="$(jq -r '.when // "always"' <<<"$entry")"
  n="$(st_get session)"; target="$(st_get target)"; extra="$(st_get extra_task)"
  if (( every > 1 )); then # due once N sessions have passed since it last succeeded, so a missed run is caught up
    local last; last="$(jq -r --arg a "$agent" '.[$a] // 0' "$STEP_LAST" 2>/dev/null || echo 0)"
    [[ "$last" =~ ^[0-9]+$ ]] && (( last <= n )) || last=0 # a restarted session count forgets old successes
    if (( n - last < every )); then echo "SKIP: runs every $every sessions"; return 0; fi
  fi
  if [[ "$agent" == contract || "$agent" == contract-review ]]; then
    [[ "$(st_get contract_step)" == "$agent" ]] || { echo "SKIP: no contract step is due (run: contract next)"; return 0; }
    local ct; ct="Harness session $n. Progress: $("$FL" stats). Target feature: $target. $(contract_task "$agent" "$target")"
    mark_step "$agent" "$entry"
    timeout_calc
    [[ "$T_SECS" -gt 0 ]] && ct="$ct Time box: you have about $(( (T_SECS + 59) / 60 )) minutes of wall time ($T_SRC limit)."
    echo "$ct"; return 0
  fi
  local is_coder=0; [[ "$agent" == coder || "$(jq -r '.use // .agent // ""' <<<"$entry")" == agent:coder ]] && is_coder=1
  if [[ $is_coder -eq 1 ]] && contract_on && [[ -n "$target" && "$target" != none ]] && contract_required "$target" && ! gate_approved "$target"; then   # also after an escalation (needs_human)
    echo "SKIP: $target has no approved sprint contract"; return 0
  fi
  if [[ "$when" == "claimed" || "$agent" == "tester" ]]; then cmd_verify >/dev/null; fi
  if [[ "$when" == "claimed" && -z "$(claimed_ids)" ]]; then echo "SKIP: nothing claimed$( [[ -n "$(st_get verify_failed)" ]] && echo " (verify commands failed: $(st_get verify_failed))")"; return 0; fi
  if [[ "$when" == "failing" && -z "$("$FL" next)" ]]; then echo "SKIP: nothing failing"; return 0; fi
  if [[ "$when" == "passed" && -z "$(newly_passing)" ]]; then echo "SKIP: nothing passed this session"; return 0; fi
  if [[ "$when" == tag:* ]]; then
    local tag="${when#tag:}"
    if ! jq -e --arg id "$target" --arg t "$tag" '.features[] | select(.id == $id) | (.tags // []) | index($t)' "$HARNESS_DIR/feature_list.json" >/dev/null 2>&1; then
      echo "SKIP: target ${target:-none} is not tagged $tag"; return 0
    fi
  fi
  if [[ "$agent" == "tester" ]]; then st_set_s tester_started_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; fi
  if [[ "$agent" == "tester" ]] && tester_guard_on; then st_set_s tester_tree "$(product_tree 2>/dev/null || true)"; fi
  if [[ "$agent" == "tester" ]]; then st_set verified_ids "$("$FL" claimed | jq -R -s -c 'split("\n")|map(select(length>0))')"; fi
  local task="Harness session $n. Progress: $("$FL" stats). Target feature: ${target:-none}. Features awaiting verification: $(claimed_ids)."
  local ctx; ctx="$(feature_context "$target")"
  [[ -n "$ctx" && "$agent" != "tester" ]] && task="$task $ctx"
  if [[ $is_coder -eq 1 ]]; then local pt; pt="$(probe_task "$target")"; [[ -n "$pt" ]] && task="$task $pt"; fi
  if [[ "$agent" == "tester" ]]; then
    local rid rsc
    for rid in $(claimed_ids); do
      rsc="$("$PLUGIN_ROOT/scripts/harness-recheck.sh" scope "$rid")" || continue
      [[ -n "$rsc" ]] || continue
      task="$task RE-CHECK of $rid (scoped). Follow \"Re-check mode\": replay and check the contract as always, verify each open defect and report them with --prior <file.json> [{\"id\": \"D1\", \"status\": \"fixed|still_broken|not_run\", \"observed\": \"...\"}], and start no new exploratory round. Open defects of $rid: $(jq -r "$DEFECT_LINE"' [.open[] | line] | if length == 0 then "none recorded as findings (see the failed examples and criteria)" else join(" | ") end' <<<"$rsc")."
    done
  fi
  [[ -n "$extra" ]] && task="$task $extra"
  if contract_on; then
    local notes
    if [[ $is_coder -eq 1 && -n "$target" && "$target" != none ]] && gate_approved "$target"; then
      task="$task Approved sprint contract: read .harness/contract.sh show $target and implement every criterion; you cannot change it."
      notes="$("$CONTRACT" notes "$target")"
      [[ -n "$notes" ]] && task="$task Reviewer notes on $target (advisory, not criteria; take the cheap ones): $notes."
    elif [[ "$agent" == tester ]]; then
      local cid with=""; for cid in $(claimed_ids); do gate_approved "$cid" && with="$with $cid"; done
      for cid in $with; do
        notes="$("$CONTRACT" notes "$cid")"
        [[ -n "$notes" ]] && task="$task Reviewer notes on $cid (advisory: worth probing, never a criterion result; a real defect is a finding): $notes."
      done
      [[ -n "$with" ]] && task="$task Approved sprint contracts exist for:$with. Besides the locked examples, check every criterion of .harness/contract.sh show <ID>; any failed criterion fails the feature. Report each non-example criterion with .harness/report.sh <ID> <verdict> \"<note>\" --criteria <file.json> holding [{\"id\": \"C001\", \"status\": \"pass|fail|not_run\", \"observed\": \"what you ran and saw\"}]."
    fi
  fi
  if is_extension "$(jq -r '.use // ""' <<<"$entry")"; then
    local np; np="$(newly_passing | tr '\n' ' ' | sed 's/ *$//')"
    task="$task Commits this session: $(st_get head_before)..HEAD. Features passed this session: ${np:-none}.
You are an extension step '$agent' in a long-running agent harness (state in .harness/, see .harness/progress.md). Do your job on the work of this session.
Rules: never edit .harness/feature_list.json and never run feature-list.sh pass/claim. If you find that a feature passed this session is actually broken, run: .harness/feature-list.sh fail <ID> \"<precise reason>\". To suggest follow-up work, file a proposal: .harness/backlog.sh propose --by $agent --reason \"...\" --file <payload.json> (payload: {\"add\":[{\"description\":...,\"steps\":[...]}]}). Append a short '$agent' entry with your findings to .harness/progress.md, commit any change you make, and leave git status clean. Finish with a 2-3 line summary."
  fi
  mark_step "$agent" "$entry"
  timeout_calc
  if [[ "$T_SECS" -gt 0 ]]; then
    task="$task Time box: you have about $(( (T_SECS + 59) / 60 )) minutes of wall time ($T_SRC limit). If it is running out, commit what works, record the state in .harness/progress.md and stop; do not start new work or keep probing."
  fi
  echo "$task"
}

newly_passing() { jq -r -n --argjson before "$(st_get_json pass_ids_before)" --argjson now "$(ids_json passing)" '$now - $before | .[]'; }

resolve_agent() {
  local p
  for p in "$HARNESS_DIR/agents/$1.md" "$PLUGIN_ROOT/agents/$1.md" "$PLUGIN_ROOT/templates/agents/$1.md"; do
    [[ -f "$p" ]] && { echo "$p"; return 0; }
  done
  return 1
}

cmd_spawn_info() {
  local name="${1:?step name required}" def entry use optional ref
  entry="$(step_entry "$name")"
  use="$(jq -r '.use // ""' <<<"$entry")"; optional="$(jq -r '.optional // false' <<<"$entry")"
  [[ -z "$use" ]] && use="agent:$name"
  local role="$name" model perm
  case "$use" in agent:*:*) ;; agent:*) role="${use#agent:}" ;; esac
  model="$(agent_model "$role" "$entry")"; perm="$(agent_perm "$role" "$entry")"
  [[ -n "$model" ]] && echo "MODEL=$model"
  [[ -n "$(esc_flag "$role" "$entry")" ]] && echo "ESCALATED=true"
  [[ -n "$perm" ]] && echo "PERMISSION_MODE=$perm"
  case "$use" in
    agent:*:*) # another plugin's agent, e.g. agent:pr-review-toolkit:code-reviewer
      echo "TYPE=${use#agent:}"; echo "OPTIONAL=$optional" ;;
    agent:*)
      ref="${use#agent:}"
      def="$(resolve_agent "$ref")" || {
        [[ "$optional" == true ]] && { echo "TYPE=missing"; echo "OPTIONAL=true"; return 0; }
        die "agent '$ref' not found (looked in $HARNESS_DIR/agents, plugin agents/, templates/agents/)"; }
      if [[ "$def" == "$PLUGIN_ROOT/agents/$ref.md" ]]; then
        echo "TYPE=wreck-it-ralph:$ref"; echo "OPTIONAL=$optional"
      else
        echo "TYPE=general-purpose"; echo "OPTIONAL=$optional"; echo "---PROMPT---"
        awk '/^---$/{i++; next} i>=2' "$def"
      fi ;;
    skill:*|command:*) # a skill or slash command, run by a fresh general-purpose subagent
      ref="${use#*:}"; ref="${ref# }"
      echo "TYPE=general-purpose"; echo "OPTIONAL=$optional"; echo "---PROMPT---"
      echo "Use the Skill tool to invoke \`${ref}\` (a skill or slash command provided by another plugin or the user's setup), and follow its instructions, applied to the harness work described below. If that skill or command is not available in this session, say exactly 'EXTENSION UNAVAILABLE: ${ref}' and stop without doing anything else." ;;
    cmd:*) echo "TYPE=gate"; echo "OPTIONAL=$optional" ;;
    *) die "step '$name': unknown use '$use' (expected agent:, skill:, command: or cmd:)" ;;
  esac
}

cmd_run_step() { # run a cmd: step in the gate (trusted config only)
  local name="${1:?step name required}" entry use n log rc=0
  entry="$(step_entry "$name")"; use="$(jq -r '.use // ""' <<<"$entry")"
  [[ "$use" == cmd:* ]] || die "step '$name' is not a cmd: step"
  is_trusted || die "config is not trusted; review it with /wreck-it-ralph:trust"
  n="$(st_get session)"; log="$HARNESS_DIR/sessions/$(printf '%03d' "${n:-0}")-$name.log"
  bash -c "${use#cmd:}" > "$log" 2>&1 < /dev/null || rc=$?
  if [[ $rc -eq 0 ]]; then cmd_note "$name" ok "cmd passed" >/dev/null; echo "OK"
  else cmd_note "$name" failed "cmd exited $rc: $(tail -n 3 "$log" | tr '\n' ' ' | cut -c1-200)" >/dev/null; echo "FAILED exit $rc (log: $log)"; fi
  fire step_finished "step=$name" "result=$([[ $rc -eq 0 ]] && echo ok || echo failed)" "session=${n:-0}"
  return $rc
}

# Undo backlog approvals made while the session ran (only humans approve, and only between sessions).
check_backlog_snapshot() {
  [[ -f "$SNAP_LOCK" ]] || return 0
  if ! cmp -s "$SNAP_LOCK" "$LIST_LOCK" 2>/dev/null; then
    echo "harness: the feature spec lock changed during the session (approvals are human-only, between sessions); undoing it" >&2
    cp "$SNAP_LOCK" "$LIST_LOCK"
    # Keep proposals filed during the session (agents may propose), but put any approval back to pending.
    if [[ -f "$PROPS" ]]; then
      local tmp="$PROPS.tmp.$$" snap='{"proposals":[]}'
      [[ -f "$SNAP_PROPS" ]] && snap="$(cat "$SNAP_PROPS")"
      jq --argjson snap "$snap" '
        ($snap.proposals | map({key: .id, value: .status}) | from_entries) as $was
        | .proposals |= map(if .status == "approved" and ($was[.id] // "pending") != "approved"
                            then .status = "pending" | del(.decided_at) else . end)' "$PROPS" > "$tmp" && mv "$tmp" "$PROPS"
    fi
    "$FL" restore >&2
    REVERTED=1
  fi
}

cmd_end() {
  local n limit stuck before after
  n="$(st_get session)"; limit="$(cfg '.stuck_limit // 3')"; stuck="$(st_get stuck)"
  collect_quietly
  REVERTED=0; CAL_RESTORED=0
  if [[ "$(fanout_workers | jq length)" -gt 0 ]]; then cmd_fanout merge >/dev/null; fi   # a runner that skipped it
  check_backlog_snapshot
  contract_settle
  cmd_verify >/dev/null
  if ! has_tester; then # no tester in the pipeline: verified claims are accepted as passes
    local id; for id in $(claimed_ids); do "$FL" pass "$id" >/dev/null; echo "harness: (no tester in pipeline) accepted claim $id" >&2; done
  fi
  local unauth=""
  unauth="$(st_get_json contract_unauth | jq -r 'map(" " + .) | join("")')"
  if [[ -f "$HARNESS_DIR/.calibration_cases.snapshot" ]] && ! cmp -s "$HARNESS_DIR/.calibration_cases.snapshot" "$HARNESS_DIR/calibration/cases.json" 2>/dev/null; then
    cp "$HARNESS_DIR/.calibration_cases.snapshot" "$HARNESS_DIR/calibration/cases.json"
    echo "harness: an agent edited the calibration cases (human-owned); restored" >&2
    CAL_RESTORED=1
  fi
  if has_tester; then # the tester is read-only on the product: undo and void its verdicts if it edited source
    tester_guard
    if [[ -n "$GUARD_FILES" ]]; then
      local gid
      for gid in $(newly_passing); do
        "$FL" fail "$gid" "the tester modified product source ($(cut -c1-160 <<<"$GUARD_FILES")); the edits were reverted and its verdict is void. The tester only reports findings, it never fixes" >/dev/null
        unauth="$unauth $gid"
      done
      echo "harness: WARNING the tester edited product source ($GUARD_FILES); reverted, and its passes this session were reset" >&2
    fi
    [[ -n "$GUARD_STRAY" ]] && echo "harness: the tester left new files in the project ($GUARD_STRAY); removed (probe leftovers belong in a temp dir)" >&2
  fi
  goal_guard
  if has_tester; then # only features claimed when the tester started may become passing
    local id
    for id in $(jq -r -n --argjson before "$(st_get_json pass_ids_before)" --argjson ok "$(st_get_json verified_ids)" \
          --argjson now "$(ids_json passing)" '$now - $before - $ok | .[]'); do
      "$FL" fail "$id" "marked passing without tester verification (must be claimed, then passed by the tester); reset" >/dev/null
      echo "harness: WARNING $id was marked passing without tester verification; reset to failing" >&2
      unauth="$unauth $id"
    done
  fi
  if has_tester; then # no evidence, no PASS: a verified feature with examples needs complete replay results from this tester run
    local eid
    for eid in $(newly_passing); do
      [[ "$(jq -r --arg id "$eid" '.features[] | select(.id == $id) | ((.examples // []) | length) > 0' "$HARNESS_DIR/feature_list.json")" == true ]] \
        || { contract_on && contract_required "$eid"; } || continue
      if ! "$PLUGIN_ROOT/scripts/harness-report.sh" check "$eid" --since "$(st_get tester_started_at)" >/dev/null 2>"$HARNESS_DIR/sessions/.evidence.err"; then
        "$FL" fail "$eid" "marked passing without complete replay evidence or contract results ($(tr '\n' ' ' < "$HARNESS_DIR/sessions/.evidence.err" | cut -c1-200)); run .harness/replay.sh $eid and report with .harness/report.sh (with --criteria if it has a contract)" >/dev/null
        echo "harness: WARNING $eid passed without replay evidence or complete contract results; reset to failing" >&2
        unauth="$unauth $eid"
      fi
    done
  fi
  # Coverage ratchet gate (only coverage.mode = "gate"): coverage must not drop below the committed baseline. It runs
  # the suite once per session; features passed in a session whose coverage regressed are failed (not comparable
  # or unavailable coverage never blocks, it only warns).
  if [[ "$(cfg '.coverage.mode // "report"')" == gate && -n "$(newly_passing)" ]]; then
    local crc=0 rrc=0 cids; cids="$(newly_passing | tr '\n' ' ' | sed 's/ *$//')"
    "$PLUGIN_ROOT/scripts/harness-coverage.sh" run --id session --since "$(st_get head_before)" >/dev/null 2>"$HARNESS_DIR/sessions/.coverage.err" || crc=$?
    if [[ $crc -eq 0 ]]; then
      "$PLUGIN_ROOT/scripts/harness-coverage.sh" ratchet --id session >/dev/null 2>"$HARNESS_DIR/sessions/.coverage.err" || rrc=$?
      if [[ $rrc -eq 1 ]]; then
        local cid
        for cid in $cids; do
          "$FL" fail "$cid" "coverage ratchet regressed in this session: $(sed 's/^coverage: //' "$HARNESS_DIR/sessions/.coverage.err" | tr '\n' ' ' | cut -c1-260). Cover what you changed (do not delete tests or lower the bar) or ask for a deliberate baseline change" >/dev/null
          unauth="$unauth $cid"
        done
        echo "harness: WARNING coverage ratchet regressed; failed:$cids" >&2
      elif [[ $rrc -eq 4 ]]; then echo "harness: coverage ratchet skipped: $(tr '\n' ' ' < "$HARNESS_DIR/sessions/.coverage.err" | cut -c1-200)" >&2
      fi
    else
      echo "harness: coverage gate skipped, coverage unavailable: $(tr '\n' ' ' < "$HARNESS_DIR/sessions/.coverage.err" | cut -c1-200)" >&2
    fi
  fi
  # Escalate features that keep failing so the loop can move on (skip-and-continue).
  local esc escalated="" fid fails
  esc="$(cfg '.escalate_after_failures // 3')"
  if [[ "$esc" =~ ^[0-9]+$ && "$esc" -gt 0 ]]; then
    for fid in $("$FL" ids --status failing); do
      fails="$("$FL" failures "$fid")"
      if [[ "$fails" -ge "$esc" ]]; then
        "$FL" ask "$fid" "failed $fails attempts in a row; last note: $(jq -r --arg id "$fid" '.features[] | select(.id == $id) | .notes // "" | .[0:200]' "$HARNESS_DIR/feature_list.json"). Clarify the requirement, give a hint, or drop it." >/dev/null
        echo "harness: $fid failed $fails times; escalated to a human (needs_human)" >&2
        escalated="$escalated $fid"
      fi
    done
  fi
  local since fid2; since="$(st_get session_started_at)"
  for fid2 in $(newly_passing); do
    fire feature_passed "feature=$fid2" "session=$n" >&2
    # branches kept from merge conflicts are no longer needed once the feature passes
    git for-each-ref --format='%(refname:short)' "refs/heads/harness/wt-*-$fid2" | while IFS= read -r b; do git branch -q -D "$b" >/dev/null 2>&1 || true; done
  done
  for fid2 in $(jq -r --arg since "${since:-0}" '.features[] | select((.status // "") != "passing" and any((.attempts // [])[]; .event == "fail" and (.at // "") >= $since)) | .id' "$HARNESS_DIR/feature_list.json"); do
    fire feature_failed "feature=$fid2" "session=$n" "note=$(jq -r --arg id "$fid2" '.features[] | select(.id == $id) | .notes // "" | .[0:300]' "$HARNESS_DIR/feature_list.json")" >&2
  done
  for fid2 in $(jq -r --arg since "${since:-0}" '.features[] | select(.status == "needs_human" and ((.attempts // [])[-1] | (.at // "") >= $since)) | .id' "$HARNESS_DIR/feature_list.json"); do
    fire needs_human "feature=$fid2" "session=$n" "question=$(jq -r --arg id "$fid2" '.features[] | select(.id == $id) | .question // "" | .[0:300]' "$HARNESS_DIR/feature_list.json")" >&2
  done
  CAL_SCAN=""; [[ "$(cfg '.calibration.enabled | if . == null then true else . end')" == true ]] && CAL_SCAN="$("$PLUGIN_ROOT/scripts/harness-calibrate.sh" scan 2>/dev/null | tail -n 1 || true)"
  check_spec_lock
  rotate_progress
  ensure_clean_state "$n"
  lock_touch
  st_set in_session false
  before="$(st_get pass_before)"; after="$(passing)"
  # Progress = more features passing, or a feature handed to a human (the loop can move on).
  if [[ "$after" -gt "$before" || "$("$FL" count needs_human)" -gt "$(st_get human_before)" ]]; then stuck=0; else stuck=$((stuck + 1)); fi
  st_set stuck "$stuck"; st_set_s extra_task ""
  emit PASSING "$after"; emit STATS "$("$FL" stats)"
  emit COMMITS "$(git rev-list --count "$(st_get head_before)"..HEAD 2>/dev/null || echo '?')"
  emit STUCK "$stuck/$limit"
  local maxd lines large=0; maxd="$(bcfg max_diff_lines)"; lines="$(session_diff_lines)"
  emit DIFF_LINES "$lines"
  local blind=""
  if [[ "$(bcfg max_cost_usd)" != "0" && -f "$LEDGER" ]]; then
    blind="$(jq -rs --argjson run "$(st_get run)" '[.[] | select(.run == $run and .source == "transcript" and .agent != "orchestrator" and .cost_usd == null) | .model] | unique | join(", ")' "$LEDGER" 2>/dev/null || true)"
  fi
  [[ -z "$blind" ]] || emit WARN "budget.max_cost_usd cannot see agents on a model without a price: $blind (add it to config.pricing)"
  if [[ "$maxd" != "0" && "$lines" -gt "$maxd" ]]; then
    large=1; emit WARN "session $n changed $lines lines (budget.max_diff_lines $maxd); review the commits"
  fi
  [[ -n "$unauth" ]] && emit UNVERIFIED_RESET "${unauth# }"
  [[ -n "$GUARD_FILES" ]] && emit TESTER_EDITED "$GUARD_FILES"
  [[ -n "$GUARD_STRAY" ]] && emit WARN "the tester left new files in the project; removed: $GUARD_STRAY"
  [[ ${CAL_RESTORED:-0} -eq 1 ]] && emit WARN "an agent edited the calibration cases; restored"
  [[ "$(st_get contract_blocked)" == true ]] && emit WARN "the sprint contract of $(st_get target) made no progress this session; see $HARNESS_DIR/sessions/"
  [[ ${GOAL_RESTORED:-0} -eq 1 ]] && emit WARN "GOAL.md was changed during the session; restored (the rejected text is in $HARNESS_DIR/tmp/GOAL.rejected.md; change it between sessions)"
  if [[ "$(cfg '.calibration.enabled | if . == null then true else . end')" == true ]]; then
    [[ "${CAL_SCAN:-}" =~ ^calibrate:\ ([1-9][0-9]*)\ new ]] && emit WARN "evaluator calibration: ${BASH_REMATCH[1]} feature(s) passed and later failed (possible false positives). Review: .harness/calibrate.sh candidates"
  fi
  fire session_ended "session=$n" "stats=$("$FL" stats)" "stuck=$stuck/$limit" >&2
  [[ -n "$(st_get verify_failed)" ]] && emit VERIFY_FAILED "$(st_get verify_failed)"
  [[ -n "$escalated" ]] && emit NEEDS_HUMAN "${escalated# }"
  [[ $REVERTED -eq 1 ]] && emit WARN "a backlog approval made during the session was undone; approve between sessions"
  [[ $COMMIT_FAILED -eq 1 ]] && emit WARN "a git commit failed; check git user.name/user.email"
  local spent
  if [[ "$stuck" -ge "$limit" ]]; then
    emit NEXT stop; emit REASON "stuck: no progress for $limit sessions"; emit CODE 3
  elif [[ $large -eq 1 && "$(jq -r '(.budget // {}).on_large_diff // "warn"' "$CFG")" == "stop" ]]; then
    emit NEXT stop; emit REASON "large diff: session $n changed $lines lines (over budget.max_diff_lines $maxd); review it, then run again"; emit CODE 11
  elif spent="$(budget_exhausted)"; then
    emit NEXT stop; emit REASON "budget exhausted: $spent"; emit CODE 10
  else
    emit NEXT continue
  fi
}

cmd_note() { # agent status [text | stdin]
  local agent="${1:?agent}" status="${2:?ok|failed|skipped}" text n file
  shift 2
  case "$status" in ok|failed|skipped) ;; *) die "status must be ok, failed or skipped" ;; esac
  text="$*"; if [[ -z "$text" && ! -t 0 ]]; then text="$(cat)"; fi
  text="$(printf '%s' "$text" | tr '\n\r' '  ' | cut -c1-300)"
  n="$(st_get session)"; mkdir -p "$HARNESS_DIR/sessions"
  file="$HARNESS_DIR/sessions/$(printf '%03d' "${n:-0}")-notes.md"
  printf -- '- [%s] %s %s: %s\n' "$(date +%H:%M:%S)" "$agent" "$status" "$text" >> "$file"
  if [[ "$status" != failed ]]; then # what "every: N" counts from (a skipped step waits too; a failed one is retried)
    local last='{}'; [[ -f "$STEP_LAST" ]] && last="$(jq -c 'select(type == "object")' "$STEP_LAST" 2>/dev/null || echo '{}')"
    [[ -n "$last" ]] || last='{}'
    jq -c --arg a "$agent" --argjson n "${n:-0}" '.[$a] = $n' <<<"$last" > "$STEP_LAST.tmp.$$" && mv "$STEP_LAST.tmp.$$" "$STEP_LAST"
  fi
  echo "noted"
}

rollout_finish() { # rollout run_branch base -> markdown lines (L2: optional push + PR)
  local rollout="$1" rb="$2" base="$3" n stat
  n="$(git rev-list --count "$base..$rb" 2>/dev/null || echo '?')"
  stat="$(git diff --shortstat "$base...$rb" 2>/dev/null | sed 's/^ *//')"
  if [[ "$rollout" == L1 ]]; then
    echo "- Shadow run on branch \`$rb\`: $n commits (${stat:-no changes}). Your branch \`$base\` was not touched; the loop switches back to it now."
    echo "- Inspect: \`git log $base..$rb\` and \`git diff $base...$rb\`. Delete it with \`git branch -D $rb\`."
    echo "- When shadow runs keep being right, move to \`\"rollout\": \"L2\"\` (branch + PR) or L3."
    return 0
  fi
  echo "- Work is on branch \`$rb\`: $n commits (${stat:-no changes}). Base: \`$base\` (not touched)."
  if [[ "$(cfg '.rollout_push // false')" == true || "$(cfg '.rollout_pr // false')" == true ]]; then
    if git push -q -u origin "$rb" >/dev/null 2>&1; then echo "- Pushed \`$rb\` to origin."
    else echo "- WARNING: could not push \`$rb\` to origin."; fi
  fi
  if [[ "$(cfg '.rollout_pr // false')" == true ]]; then
    if command -v gh >/dev/null 2>&1; then
      local url
      if url="$(gh pr create --base "$base" --head "$rb" --title "harness: $("$FL" stats)" --body "Opened by the wreck-it-ralph harness (rollout L2). See .harness/last-run.md and .harness/progress.md on the branch." 2>&1)"; then
        echo "- Pull request: $url"; fire pr_opened "branch=$rb" "base=$base" "url=$url" >&2
      else echo "- WARNING: gh pr create failed: $(echo "$url" | tail -n 1)"; fi
    else echo "- rollout_pr is set but the GitHub CLI (gh) is not installed."; fi
  fi
  echo "- Review: \`git diff $base...$rb\`. Merge: \`git checkout $base && git merge $rb\`."
}

# ---------- parallel fan-out (headless) ----------
WT_DIR="$HARNESS_DIR/worktrees"
fanout_workers() { jq -c '.fanout // []' "$STATE" 2>/dev/null || echo '[]'; }

cmd_fanout() {
  local sub="${1:-}"; shift || true
  case "$sub" in
    plan)
      local max n target ids id path branch list='[]'
      max="$(jq -r '(.parallel // {}).max_workers // 1' "$CFG")"; n="$(st_get session)"; target="$(st_get target)"
      [[ "$max" =~ ^[0-9]+$ && "$max" -gt 1 && -n "$target" ]] || { emit WORKERS 1; return 0; }
      if contract_on; then emit WORKERS 1; return 0; fi   # contracts are agreed one feature at a time
      ids="$("$FL" batch "$max")"
      if [[ "$(wc -l <<<"$ids" | tr -d ' ')" -lt 2 ]]; then emit WORKERS 1; return 0; fi
      # progress.md: concatenate both sides instead of conflicting
      local attrs; attrs="$(git rev-parse --git-path info/attributes)"; mkdir -p "$(dirname "$attrs")"
      grep -qxF ".harness/progress.md merge=union" "$attrs" 2>/dev/null || echo ".harness/progress.md merge=union" >> "$attrs"
      mkdir -p "$WT_DIR"
      for id in $ids; do
        path="$WT_DIR/$id"; branch="harness/wt-$n-$id"
        git worktree add -q -b "$branch" "$path" HEAD >/dev/null 2>&1 || { echo "harness: could not create worktree for $id; it stays for a later session" >&2; continue; }
        (cd "$path" && HARNESS_DIR=.harness "$PLUGIN_ROOT/scripts/harness-setup.sh" --refresh >/dev/null 2>&1) || true
        list="$(jq -c --arg id "$id" --arg p "$path" --arg b "$branch" '. + [{id: $id, path: $p, branch: $b}]' <<<"$list")"
        emit WORKER "$id $path"
      done
      st_set fanout "$list"
      emit WORKERS "$(jq length <<<"$list")"
      fire fanout_started "session=$n" "features=$(jq -r 'map(.id) | join(" ")' <<<"$list")" >&2
      ;;
    task)
      local id="${1:?feature id required}" n k total ctx
      n="$(st_get session)"; total="$(fanout_workers | jq length)"
      k="$(fanout_workers | jq -r --arg id "$id" 'map(.id) | index($id) // empty')"; [[ -n "$k" ]] || die "$id is not a worker this session"
      ctx="$(feature_context "$id")"
      local pt; pt="$(probe_task "$id")"; [[ -n "$pt" ]] && ctx="${ctx:+$ctx }$pt"
      echo "Harness session $n, parallel worker $((k + 1)) of $total. Progress: $("$FL" stats). Target feature: $id. Features awaiting verification: none.${ctx:+ $ctx}
You are one of $total coders building different features at the same time, each in its own git worktree (this directory). Your branch is merged into the main tree after all workers finish, so: stay strictly inside what $id needs, do not refactor or reformat shared code, do not rename shared files, and keep your progress.md entry to your feature. Claim with .harness/feature-list.sh claim $id as usual; the harness applies it after the merge."
      ;;
    merge)
      local w id path branch status question base merged="" conflicts="" n
      n="$(st_get session)"; base="$(st_get head_before)"
      for w in $(fanout_workers | jq -c '.[]'); do
        id="$(jq -r .id <<<"$w")"; path="$(jq -r .path <<<"$w")"; branch="$(jq -r .branch <<<"$w")"
        [[ -d "$path" ]] || continue
        ( cd "$path" && git add -A && { git diff --cached --quiet || git commit -qm "harness: worker $id leftovers"; } ) >/dev/null 2>&1 || true
        status="$(cd "$path" && HARNESS_DIR=.harness "$FL" show "$id" 2>/dev/null | jq -r '.status // ""')"
        question="$(cd "$path" && HARNESS_DIR=.harness "$FL" show "$id" 2>/dev/null | jq -r '.question // ""')"
        # proposals the worker filed: re-file them in the main tree
        if [[ -f "$path/.harness/proposals.json" ]]; then
          local p known; known="$(jq -c '[.proposals[]?.id]' "$PROPS" 2>/dev/null || echo '[]')"
          while IFS= read -r p; do
            [[ -z "$p" ]] && continue
            jq -c .payload <<<"$p" | "$PLUGIN_ROOT/scripts/backlog.sh" propose --by "$(jq -r .by <<<"$p")" --reason "$(jq -r .reason <<<"$p") (from parallel worker $id)" >/dev/null 2>&1 \
              || echo "harness: WARNING could not re-file proposal $(jq -r .id <<<"$p") from worker $id" >&2
          done < <(jq -c --argjson k "$known" --slurpfile base <(git show "$base:.harness/proposals.json" 2>/dev/null || echo '{"proposals":[]}') \
                      '($base[0].proposals | map(.id)) as $b | .proposals[] | select(.status == "pending" and (.id as $i | $b | index($i) | not))' "$path/.harness/proposals.json")
        fi
        # claim is checked again in the main tree, so the records it asks for must come along
        local records; records="$(mktemp)"
        cp "$path/.harness/feature_list.json" "$records" 2>/dev/null || true
        # spec and status files never merge: the gate applies the worker's outcome itself
        ( cd "$path" && git checkout -q "$base" -- .harness/feature_list.json .harness/.feature_list.lock.json .harness/proposals.json 2>/dev/null
          git add -A .harness && { git diff --cached --quiet || git commit -qm "harness: worker $id: status files are applied by the merge gate"; } ) >/dev/null 2>&1 || true
        if git merge -q --no-ff --no-edit -m "harness: merge parallel work on $id (session $n)" "$branch" >/dev/null 2>&1; then
          merged="$merged $id"
          case "$status" in
            claimed)
              local why
              "$FL" adopt "$id" "$records" >/dev/null 2>&1 || echo "harness: WARNING $id: the worker's records could not be read" >&2
              if [[ -f "$path/.harness/evidence/$id/self-probe.json" ]]; then # evidence is git-ignored: the merge does not bring it
                mkdir -p "$HARNESS_DIR/evidence/$id" && cp "$path/.harness/evidence/$id/self-probe.json" "$HARNESS_DIR/evidence/$id/" \
                  || echo "harness: WARNING $id: could not copy the worker's self-probe record" >&2
              fi
              why="$("$FL" claim "$id" 2>&1 >/dev/null)" || echo "harness: WARNING $id: the worker's claim was refused: $why" >&2 ;;
            needs_human) "$FL" ask "$id" "${question:-the parallel worker asked for help}" >/dev/null ;;
          esac
        else
          git merge --abort >/dev/null 2>&1 || git reset -q --merge >/dev/null 2>&1 || true
          "$FL" requeue "$id" "merge conflict with other parallel work in session $n; the next attempt starts from the merged code and runs without parallel neighbours" >/dev/null
          conflicts="$conflicts $id"
          echo "harness: $id conflicted with parallel work; its branch $branch is kept for reference" >&2
        fi
        rm -f "$records"
        git worktree remove --force "$path" >/dev/null 2>&1 || true
        [[ " $conflicts " == *" $id "* ]] || git branch -q -D "$branch" >/dev/null 2>&1 || true
      done
      git worktree prune >/dev/null 2>&1 || true
      st_set fanout '[]'
      emit MERGED "${merged# }"; [[ -n "$conflicts" ]] && emit CONFLICTS "${conflicts# }"
      fire fanout_merged "session=$n" "merged=${merged# }" "conflicts=${conflicts# }" >&2
      return 0
      ;;
    cleanup) # leftovers of an interrupted fan-out: keep the work on its branch, remove the worktree
      local d
      for d in "$WT_DIR"/*/; do
        [[ -d "$d" ]] || continue
        ( cd "$d" && git add -A && { git diff --cached --quiet || git commit -qm "harness: interrupted worker leftovers"; } ) >/dev/null 2>&1 || true
        git worktree remove --force "$d" >/dev/null 2>&1 && echo "harness: removed leftover worktree $d (its branch is kept)" >&2
      done
      git worktree prune >/dev/null 2>&1 || true
      ;;
    *) die "usage: fanout plan|task <ID>|merge|cleanup" ;;
  esac
}

cmd_unlock() { rm -f "$LOCK"; echo "lock removed"; }

cmd_summary() {
  local reason="${1:-finished}" code="${2:-0}" out="$HARNESS_DIR/last-run.md" start_head
  # Codes 4-7 mean `begin --new-run` refused to start: the lock and state may belong to another,
  # still running loop, so leave them (and last-run.md) alone.
  case "$code" in 4|5|6|7) echo "Run not started: $reason"; fire run_refused "reason=$reason" "code=$code" >&2; return 0 ;; esac
  collect_quietly
  [[ -f "$STATE" ]] && st_set run_ended true # later chat in this session is not part of the run
  start_head="$(st_get start_head)"
  local rollout rb base rollout_text=""
  rollout="$(st_get rollout)"; rb="$(st_get run_branch)"; base="$(st_get base_branch)"
  if [[ -n "$rb" ]]; then rollout_text="$(rollout_finish "$rollout" "$rb" "$base")"; fi
  {
    echo "# Harness run summary"
    echo
    echo "- **Stop reason:** $reason (exit code $code)"
    echo "- **Features:** $("$FL" stats)"
    echo "- **Sessions this run:** $(st_get ran)"
    local t; read -r -a t <<<"$(ledger_totals)"
    echo "- **Usage this run:** ${t[1]} tokens$(jq -rn --argjson c "${t[0]}" 'if $c > 0 then " (cost $" + ($c|tostring) + ")" else "" end') | $(run_minutes) min | ${t[2]} agent runs recorded"
    if [[ -n "$rollout_text" ]]; then echo; echo "## Rollout $rollout"; echo; echo "$rollout_text"; fi
    echo
    echo "## Features"
    echo
    echo "| id | status | description | notes |"
    echo "|---|---|---|---|"
    "$FL" table
    local q; q="$("$FL" questions)"
    if [[ -n "$q" ]]; then echo; echo "## Waiting for a human"; echo; printf '%s\n' "$q" | sed 's/\t/: /; s/^/- /'; fi
    local pend; pend="$(jq -r '.proposals[]? | select(.status == "pending") | "- \(.id): \(.reason)"' "$PROPS" 2>/dev/null || true)"
    if [[ -n "$pend" ]]; then echo; echo "## Backlog proposals awaiting approval"; echo; echo "$pend"; fi
    if [[ -n "$start_head" ]]; then
      echo
      echo "## Commits this run"
      echo
      git log --oneline "$start_head"..HEAD 2>/dev/null | sed 's/^/- /'
    fi
    local s0 nf b num any=0; s0="$(st_get session_start)"; s0="${s0:-0}"
    for nf in "$HARNESS_DIR"/sessions/*-notes.md; do
      [[ -f "$nf" ]] || continue; b="$(basename "$nf")"; num="${b%%-*}"
      [[ "$num" =~ ^[0-9]+$ ]] && (( 10#$num > s0 )) || continue
      if [[ $any -eq 0 ]]; then echo; echo "## Agent notes"; echo; any=1; fi
      echo "Session $((10#$num)):"; cat "$nf"
    done
  } > "$out"
  fire run_ended "reason=$reason" "code=$code" "stats=$("$FL" stats)" "rollout=${rollout:-L3}" "branch=$rb" >&2
  if [[ -f "$HARNESS_DIR/stop.sh" ]]; then   # dev servers etc. that init.sh started
    if is_trusted; then bash "$HARNESS_DIR/stop.sh" >> "$HARNESS_DIR/sessions/stop.log" 2>&1 < /dev/null || echo "harness: WARNING .harness/stop.sh failed (see sessions/stop.log)" >&2
    else echo "harness: .harness/stop.sh skipped (not trusted)" >&2; fi
  fi
  if [[ "$rollout" == L1 && -n "$base" && "$(git branch --show-current 2>/dev/null)" == "$rb" ]]; then
    if [[ -z "$(git status --porcelain)" ]]; then git checkout -q "$base" 2>/dev/null || echo "harness: WARNING could not switch back to $base" >&2
    else echo "harness: WARNING working tree not clean; staying on $rb (switch back with: git checkout $base)" >&2; fi
  fi
  rm -f "$LOCK"
  echo
  sed 's/^#\+ //' "$out"
  echo
  echo "(saved to $out)"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  begin)       cmd_begin "$@" ;;
  plan)        cmd_plan ;;
  contract)    cmd_contract "$@" ;;
  agent-info)  cmd_agent_info "$@" ;;
  task)        cmd_task "$@" ;;
  spawn-info)  cmd_spawn_info "$@" ;;
  end)         cmd_end ;;
  verify)      cmd_verify ;;
  run-step)    cmd_run_step "$@" ;;
  fanout)      cmd_fanout "$@" ;;
  summary)     cmd_summary "$@" ;;
  trust)       cmd_trust "$@" ;;
  note)        cmd_note "$@" ;;
  ledger)      cmd_ledger "$@" ;;
  progress)    "$PLUGIN_ROOT/scripts/harness-progress.sh" "$@" ;;
  next)        exec "$PLUGIN_ROOT/scripts/harness-next.sh" "$@" ;;
  budget)      cmd_budget ;;
  timeout)     cmd_timeout "$@" ;;
  unlock)      cmd_unlock ;;
  *) sed -n '2,52p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 1 ;;
esac
