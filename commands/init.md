---
description: "Initialize a long-running agent harness (scaffold + initializer agent: feature list, init.sh, progress log, git)"
argument-hint: "GOAL [--brownfield] [--preset web|cli|api|library|data|docs|none] [--max-sessions N] [--branch NAME] [--allow-dirty] [--force] [--no-interview]"
allowed-tools: ["Bash(${CLAUDE_PLUGIN_ROOT}/scripts/harness-setup.sh:*)", "Bash(.harness/feature-list.sh:*)", "Bash(.harness/step.sh agent-info:*)", "Edit(.harness/GOAL.md)", "Agent"]
---

# Harness Init

User arguments: $ARGUMENTS

Split the arguments into the **goal** (the free text), the flags `--brownfield` and `--no-interview` (never passed to setup), and the setup options (`--preset web|cli|api|library|data|docs|none`, `--max-sessions <number>`, `--no-browser`, `--branch <name>`, `--allow-dirty`, `--force`). Never pass the goal text to a shell command. If the user did not say `--brownfield` but the directory already contains a substantial codebase, suggest brownfield mode, and use it only if they agree.

Do these steps in order:

1. Scaffold the harness (safe re-run, keeps an existing config). Run with the Bash tool:
   `"${CLAUDE_PLUGIN_ROOT}/scripts/harness-setup.sh" --for-init` plus only the setup options the user gave (verbatim).
   If it fails (already initialized, missing tools, or uncommitted changes in a git project), tell the user and stop. For uncommitted changes suggest committing/stashing, or re-running with `--branch <name>` / `--allow-dirty`.

**Interview mode** is on unless `--no-interview` was given or the `AskUserQuestion` tool is not available (headless or unattended runs). With it on, steps 2 to 4 all happen **in this same turn**: this command's permissions end with the turn, so ask only with `AskUserQuestion`, never by ending your reply with a question. An empty or failed answer is not an answer: switch interview mode off, tell the user, and continue without it (but never finalize on a review that was shown and not answered: stop as in step 4).

2. Interview mode only. Ask at most two rounds of at most 3 questions: who it is for and the main thing it must do, what is out of scope, and constraints (stack, environment, compatibility). Ask only what the goal text and the project do not already say, offer a recommended option and "You decide". Then write `.harness/GOAL.md` with the sections `## Goal`, `## Users`, `## Out of scope`, `## Constraints`, `## Decisions`; mark each decision with today's date and `user` (they said it) or `assumption` (they left it to you or did not say). Keep it short. In brownfield mode ask mainly what they want to change next.

3. First run `.harness/step.sh agent-info initializer` (if `.harness/step.sh` does not exist yet, skip it) and note the `MODEL=` line. Then launch the **initializer** as a fresh-context subagent with ONE Agent tool call whose parameters are: `subagent_type: "wreck-it-ralph:initializer"`; `run_in_background: false` (it must finish before the next step); and `model` set to the `MODEL=` value you noted whenever it is `sonnet`, `opus`, `haiku` or `fable` (omit `model` only if no such line was printed: do not leave it out because your own model seems fine, the config decides the initializer's model, not yours). Pass it the user's goal verbatim plus the current working directory. With `--brownfield`, start the prompt with `BROWNFIELD: this project already exists; map it and record baseline features as described in your instructions.` In interview mode also put `INTERVIEWED: .harness/GOAL.md holds the user's answers.` at the start. Wait for it to finish. Do not implement any feature yourself.

4. Interview mode only: **review before finalizing**, because finalizing locks the spec. Show the user `.harness/GOAL.md` (read it), every feature in `.harness/feature_list.json` (description, status, examples with `input` and `expect`, every `verify` command verbatim), and in brownfield the main points of `.harness/survey.md`. Then call `AskUserQuestion`:
   - Brownfield first: for the `inferred` GOAL.md entries and anything reported as a possible bug, ask whether it is intended (batch at most 4 questions). A behaviour the user calls a bug must not stay in a baseline example.
   - Then "Finalize this feature list?" with the options "Finalize", "Change something" and "Stop here", naming in the question how many features it locks. The question must stand on its own, since the user may not see your earlier text.
   - "Change something" (or a typed correction, or a bug answer): run a new initializer with the same prompt plus "Revise your draft, do not start over:" and the user's words; update `GOAL.md` only with what the user said; review again. After three revisions, stop.
   - "Stop here", no answer, or too many revisions: do **not** finalize. Tell the user the draft is in `.harness/`, and that after editing it they can finalize with `"${CLAUDE_PLUGIN_ROOT}/scripts/harness-setup.sh" --finalize`.

5. Finalize (validates the feature list, checks init.sh, locks the spec, makes the first commit):
   `"${CLAUDE_PLUGIN_ROOT}/scripts/harness-setup.sh" --finalize`
   If validation fails, send the error back to a new initializer subagent to fix, then finalize again.

6. Report to the user: number of features, how to run, and the next steps. In interview mode the product features are not specified yet: tell them to add the first one with `/wreck-it-ralph:add "<request>"` (it interviews them the same way; new features should depend on the foundation ones), then start the loop with `/wreck-it-ralph:run` (interactive: fresh-context subagents in this session), or for unattended runs `/wreck-it-ralph:run-headless` / `.harness/run.sh` in a terminal. Mention that `/wreck-it-ralph:backlog` manages features and that `.harness/GOAL.md` is theirs to edit between sessions. Mention `.harness/config.json` (pipeline, limits, `verify_static`, `escalate_after_failures`) and, for the web preset, that the Playwright MCP must be available in the session (start Claude Code with `--mcp-config .harness/mcp.json`).
