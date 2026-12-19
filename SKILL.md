---
name: switchyard
description: Orchestrate review, fix and re-review work on git branches across the AI coding CLIs you already pay for (one seat each of Claude Code, Codex, Antigravity/Gemini, Copilot). Use when the user wants several coding agents to work a queue of branch reviews and fixes in parallel, with Claude as the orchestrator, in 2-level or 3-level mode, locally or in cloud sessions.
---

# Switchyard: multi-engine review/fix orchestration

You (Claude) are **Level 1**. You assign and track work. You do not write or review the project's code yourself.

```
L1  Claude (you)          plans, launches, merges clean branches, reports
L2  lead engine (3-level) turns review findings into fix prompts
L3  worker engines        run one review or fix each, commit, push, write a result
```

In **2-level** mode there is no lead: `plan.js` writes fix prompts from `templates/fix.md` and workers are Level 2.

## Ground rules (enforced by the scripts)

- **One seat per engine product.** `config.json` takes one entry per engine type. Switchyard never rotates several accounts of the same product to get around a usage limit; when an engine reports a limit it is parked until its reset time.
- One job per engine at a time.
- A reviewer never reviews a branch it fixed or already reviewed (`notBy`).
- Fixes on one branch run one at a time (`chains`).
- A branch is merge-ready only when its latest review reports `VERDICT: CLEAN`. Switchyard never pushes to the default branch and never deploys; you merge into the integration branch named in config, and only when the user allows it.
- No secrets in prompts, logs, results or commits. Engines use their own CLI login.

## Files

| Path | What |
|---|---|
| `config.json` | Engines, levels (2 or 3), mode (local or cloud), state branch, integration branch |
| `scripts/drive.sh` | Runs one job: checks out the branch, pipes the prompt to the engine CLI, commits, pushes, writes `results/<engine>-<time>.md` |
| `scripts/plan.js` | Reads new results, queues re-reviews and fixes, assigns free engines, prints `LAUNCH` lines |
| `scripts/run.sh` | Local loop: plan, launch in the background, sleep, repeat |
| `scripts/orch.js` | Queue helpers: `init`, `add-review`, `status`, `release` |
| `templates/` | Review, fix and write-fix prompt templates |

State lives on a git branch (default `orch/state`): `state.json`, `prompts/`, `results/`. Git is the message bus in both modes, so every prompt and result is logged and any session can resume from it.

## Setup

1. Copy `examples/config.example.json` to `config.json` and list only engines the user is signed in to. Run `node scripts/orch.js check` to validate it.
2. `node scripts/orch.js init` creates the state branch.
3. Queue work: `node scripts/orch.js add-review <branch> [focus text]`.

## Running

**Local mode:** `bash scripts/run.sh` (add `--once` for a single round). Each job runs as a background process in its own worktree under `.switchyard/wt/`.

**Cloud mode** (Claude Code on the web): run `node scripts/plan.js`. For every `LAUNCH <engine> <branch> <prompt>` line, create one cloud session whose prompt runs exactly:

```
bash scripts/drive.sh <engine> <branch> <prompt>
```

then reply with `cat .switchyard/summary.md`. Record nothing else by hand: `plan.js` reads results from the state branch on its next round. Poll every 15–30 minutes, or when a session finishes.

## Each round (you, L1)

1. Run `node scripts/plan.js`. Read its report.
2. Launch each `LAUNCH` line (local: `run.sh` does it; cloud: one session each).
3. For each `CLEAN` line, merge that branch into the integration branch if the user allowed merges, then run their CI.
4. `PARKED` lines name engines at a usage limit and when they return. Do not substitute another account of the same product.
5. Report briefly as a tree: engine → job → since when.

Stop launching when the user says so: `node scripts/orch.js drain on`.
