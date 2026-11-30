---
description: "Run the harness loop with Claude Code subagents (fresh context per agent): coder -> tester each session"
argument-hint: "[--max-sessions N] [--rollout L1|L2|L3]"
allowed-tools: ["Bash(.harness/step.sh:*)", "Bash(.harness/status.sh:*)", "Bash(.harness/feature-list.sh list:*)", "Bash(.harness/feature-list.sh questions)", "Bash(.harness/backlog.sh list:*)", "Bash(${CLAUDE_PLUGIN_ROOT}/scripts/harness-setup.sh --refresh)", "Agent"]
---

# Harness Orchestrator

Arguments: $ARGUMENTS

You are the **ORCHESTRATOR** of a long-running agent harness. You do NOT write code, read the project's code, or edit `.harness/` files. You only drive a loop: every session you spawn **fresh-context subagents** (default: `coder`, then `tester`) and call the deterministic gate script `.harness/step.sh`, which owns all rules (limits, stuck detection, spec lock, clean tree). Keep your own context tiny: hold no project state in memory and print at most one short line per step.

If `.harness/step.sh` does not exist, tell the user to run `/wreck-it-ralph:init` first and stop. Otherwise first refresh the wrappers (they may point at an older plugin copy): run `"${CLAUDE_PLUGIN_ROOT}/scripts/harness-setup.sh" --refresh`.

The only options you may pass through from the user's arguments are `--max-sessions <non-negative integer>` and `--rollout L1|L2|L3` (both only on the first `next --new-run`); ignore and never pass anything else to a command.

## The loop

One command drives it: `.harness/step.sh next`. It owns the order of the steps (sprint contract, then pipeline), begins and ends sessions, skips what does not apply and runs shell steps itself.

**A. Start.** Run `.harness/step.sh next --new-run [--max-sessions N] [--rollout L1|L2|L3]`. A `next` call also runs the verify commands and shell steps, so give every call the longest Bash timeout (`600000` ms) and never start a second one while one is running.

**B. Read what it printed.**
- A `SESSION_END=` line: a session closed in this call. Print it as one line and relay what follows it: `UNVERIFIED_RESET=<ids>` (those features were marked passing without tester verification and were reset), `WARN=`, `VERIFY_FAILED=<ids>` (the gate's verify commands failed for them), `NEEDS_HUMAN=<ids>` (escalated after repeated failures; the loop moves on without them), `TESTER_EDITED=` (the tester changed product source; it was reverted).
- A `NOTE=` line is informational; relay it in one line. If it prints `BRANCH=`, tell the user once that this run works on that branch (rollout `ROLLOUT=`) and their branch `BASE=` is not touched.
- `ACTION=agent` → go to **C**.
- `ACTION=stop` → go to **Finish** with its `REASON` and `CODE`. If `CODE=5` the config is not trusted: tell the user to run `/wreck-it-ralph:trust`. If `CODE=4` the working tree has uncommitted changes: tell the user to commit or stash them (or set `allow_dirty` in `.harness/config.json`). If `CODE=6` git user.name/user.email are not configured: show the user the command from `REASON`. If `CODE=7` another loop is running (or left a stale lock): tell the user; only the user may decide to clear it with `.harness/step.sh unlock` - never run `unlock` yourself. If `CODE=8` every remaining feature waits for a human answer: show `.harness/feature-list.sh questions` and tell the user to answer with `/wreck-it-ralph:backlog answer <ID> "..."`, then run again. If `CODE=9` the remaining features are blocked by dependencies that cannot pass: show `.harness/feature-list.sh list --failing`. If `CODE=10` a run budget (`budget` in `.harness/config.json`) is used up: tell the user what was spent (`.harness/step.sh ledger total`) and that raising the cap or starting a new run continues. If `CODE=12` the rollout branch is wrong (detached HEAD, empty repository, or someone switched branches mid-run): relay the `REASON`, which includes the fix. `CODE=11` means the last session's diff exceeded `budget.max_diff_lines`: the user should review the commits before running again.

**C. Launch that one agent.** Call the **Agent** tool with `subagent_type` set to the `TYPE=` value, `model` set to `MODEL=` when it is printed, and as the prompt everything after the `---TASK---` line, unchanged. Run it in the foreground and wait. Never run two agents at once, never do a step's work yourself, and never write, review or approve a sprint contract yourself.
- The task may end with a `Time box:` line; the subagent must stop itself in time (it cannot be killed from here).
- Usage is recorded automatically (a plugin hook notes each agent and the gates read its transcript): record nothing yourself. The gates check `budget.max_tokens`, `budget.max_wall_minutes` and `budget.max_cost_usd` (on an estimated cost) from that ledger.

**D. Report it and get the next one.** Run `.harness/step.sh next --prev ok|failed --step <STEP>` (the `STEP=` you just ran) with a one-line outcome (max ~200 chars, what happened or why it failed) on stdin through a quoted heredoc, e.g. `.harness/step.sh next --prev ok --step coder <<'EOF'` / the line / `EOF`. Use `failed` if the subagent errored or reported it could not finish. A tester that returned a FAIL verdict did its job: that is `ok`. If `OPTIONAL=true` and the step cannot run (the Agent tool rejects the subagent type, or the subagent answers `EXTENSION UNAVAILABLE`), use `--prev skipped`. Then go to **B**.

Do not paste or summarize the subagent's full report. If it flagged something the user must decide, keep that one line for the final message. If you lost track (your context was compacted or restarted), run `.harness/step.sh next` with no options: it prints the step that is still out, or the next one.

**Notify.** If a `PushNotification` tool is available in this session, send one short notification when `next` reports `NEEDS_HUMAN=`, and one when the run finishes (stop reason and features passing), so a user who stepped away knows. Load it with ToolSearch first if it is only listed as deferred. Never send anything else through it.

**Finish.** Run `.harness/step.sh summary "<REASON>" <CODE>` and give the user a short wrap-up: why it stopped, features passing, and the path `.harness/last-run.md`. If it stopped for being stuck, name the failing features and their notes (`.harness/feature-list.sh list --failing`). Always list open questions (`.harness/feature-list.sh questions`) and pending backlog proposals (`.harness/backlog.sh list`) with how to act on them (`/wreck-it-ralph:backlog answer|approve`).

## Rules
- Fresh context is the point: every agent invocation is a new subagent. Never resume or message an earlier subagent.
- The user can stop the loop with `/wreck-it-ralph:cancel` (it sets a flag that the next session checks), or by interrupting.
- Never edit `.harness/feature_list.json`, never mark features passing yourself, never answer questions or approve proposals yourself, never run `unlock`, and never end the run without `step.sh summary`. Only the tester marks features passing; only the user answers and approves.
