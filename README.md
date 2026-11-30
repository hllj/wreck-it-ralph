# wreck-it-ralph

**English** · [Tiếng Việt](README.vi.md)

A Claude Code plugin that builds software **one feature at a time, over as many sessions as it takes**. Every agent starts with a fresh context, the plan and the proof live on disk and in git, and scripts (not the model) decide what counts as done.

> **Status: 0.0.10, a pre-release.** Covered by its own test suite and a few small end-to-end runs with real agents. Read [Known limits](#known-limits) before relying on it.

## How it works

```
you: /init, /add          loop, one session per feature
      │                   ┌────────────────────────────────────────────┐
      ▼                   │ coder ─▶ verify gate ─▶ tester ─▶ end gate │
 locked feature list ───▶ │ builds   runs your      judges   clean tree│
 (examples, assumptions)  │          test commands                     │
                          └────────────────────────────────────────────┘
```

- **You decide what to build.** Agents propose features; nothing enters the locked spec until you approve it.
- **The coder cannot pass its own work.** It only *claims*; an independent, read-only tester gives the verdict, with evidence.
- **The loop stops for a reason:** everything passes, a budget or session cap is reached, it is stuck, or it needs your answer.

It builds on Anthropic's [long-running agent harness](https://www.anthropic.com/research/effective-harnesses-for-long-running-agents) and Geoffrey Huntley's Ralph loop.

## Install

You need Claude Code, `bash`, `git` (with `user.name` and `user.email` set) and `jq`, on macOS or Linux.

```bash
claude plugin install wreck-it-ralph --marketplace hllj/wreck-it-ralph
```

This one-step form needs Claude Code 2.1.275 or later. Older versions, local checkouts and install scopes are in the [reference](docs/reference.md#installing-and-upgrading). Check the install with `/wreck-it-ralph:help`.

To update, run `claude plugin update wreck-it-ralph@wreck-it-ralph`, then `/wreck-it-ralph:setup --refresh` in each project.

## Quick start

Run these inside Claude Code, in your project folder.

### 1. Set up the project

```
/wreck-it-ralph:init "A todo web app with auth and lists"
```

It asks a few questions, writes `.harness/GOAL.md` and drafts the first features. A new project starts with the groundwork. **Read `.harness/feature_list.json` before you choose "Finalize"**: that locks it. For an existing codebase add `--brownfield`.

### 2. Add features

```
/wreck-it-ralph:add "Export a list as CSV"
```

The planner drafts the feature and asks about whatever would change a result. Before you approve, you see:

| You see | Meaning |
|---|---|
| **Examples** | input and expected output, replayed against the running app |
| **Assumptions** | choices nobody asked you about; the coder builds to them |
| **Verify commands** | shell commands the harness will run |

Choose "Change something" to correct any of them.

### 3. Run the loop

```
/wreck-it-ralph:run              # in this session
/wreck-it-ralph:run-headless     # unattended
```

Unattended runs edit files and run commands without asking each time. Set a budget (`budget` in `.harness/config.json`) and use a sandbox or a throwaway checkout.

### 4. Check in

```
/wreck-it-ralph:status                      # progress, questions, proposals
/wreck-it-ralph:backlog                     # approve, reject, reprioritize
/wreck-it-ralph:backlog answer F012 "..."   # answer a question from the loop
/wreck-it-ralph:cancel                      # stop after the current session
```

If an answer contradicts a locked assumption, approve the proposal that changes it first, then answer.

## More commands

All are prefixed `/wreck-it-ralph:`. Options are in the [reference](docs/reference.md#commands).

| Command | Use it to |
|---|---|
| `doctor` | check tools, config and wrappers when something looks wrong |
| `trust` | review the commands and permissions a repository's config brings, before a loop runs them |
| `demo <ID>` | replay a feature's examples and compare expected with actual |
| `example <ID> "<case>"` | propose one more example for a feature |
| `intake` | turn labelled GitHub issues into proposals |
| `trigger` | start runs on a schedule or when CI fails |
| `ralph "<prompt>"` | repeat one task in the current session until its check passes (`cancel-ralph` stops it) |

## Safety

- `init` refuses a git project with uncommitted changes, because harness commits include everything in the tree.
- A loop will not start until you have trusted the config and its commands.
- Approvals are yours. Text from issues and other outside sources is treated as untrusted.

## Known limits

- **Pre-release**, exercised on small projects only. Parts of the coverage support (Node runners, Go) have not run against real projects.
- **`/init` is less careful than `/add`:** its features carry no assumptions, and its "Finalize" question shortens what it locks.
- **Testing:** replay supports `http` and `cli` only (no browser adapter); mutation testing is not implemented.
- **Sprint contracts** are experimental and off by default: much more expensive in the one measurement, and an approved one cannot be reopened.

The full list is in the [reference](docs/reference.md#known-limits) and [CHANGELOG.md](CHANGELOG.md).

## Documentation

| Document | Contents |
|---|---|
| [docs/reference.md](docs/reference.md) | commands, sessions, backlog, budgets, parallel coders, rollout, extensions, configuration, safety |
| [docs/testing-and-verification.md](docs/testing-and-verification.md) | testing ideas in plain words |
| [docs/guide.html](docs/guide.html) | a visual walkthrough (open it in a browser) |
| [CHANGELOG.md](CHANGELOG.md) | what changed in each version |

## License and credits

Apache-2.0 (see [LICENSE](LICENSE) and [NOTICE](NOTICE)). Derived from Anthropic's Ralph Loop plugin. The Ralph Wiggum technique is credited to Geoffrey Huntley, and the harness design to Anthropic's long-running agents article.
