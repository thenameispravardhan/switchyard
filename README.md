# Switchyard

A Claude Code skill that runs a queue of branch reviews and fixes across the AI coding CLIs you already pay for: one seat each of Claude Code, Codex, Antigravity (Gemini), Copilot or any CLI that reads a prompt on stdin. Claude orchestrates; the other engines do the work.

```mermaid
flowchart TD
  L1["L1 · Claude: plans, launches, merges clean branches"]
  L2["L2 · lead engine (3-level only): writes fix prompts"]
  W1["worker · codex"]
  W2["worker · antigravity"]
  W3["worker · copilot"]
  S[("git branch orch/state: state.json, prompts/, results/")]
  L1 --> L2 --> W1 & W2 & W3
  W1 & W2 & W3 -->|result files| S
  S -->|plan.js reads| L1
```

## Why

| Problem | What Switchyard does |
|---|---|
| Subagents inherit a large context window on every launch | Each job gets only its prompt file; the engine reads the repo itself |
| You pay for several tools and use one at a time | Each tool takes one job at a time, in parallel with the others |
| Agents review their own fixes | `notBy` keeps a branch away from engines that fixed or reviewed it |
| Parallel fixes on one branch conflict | Fixes on a branch run one at a time |
| Work is lost when a session ends | Every prompt and result is committed to a git branch, so any session can resume |

## What it will not do

- **No account pooling.** One seat per product. The config check rejects two entries that use the same CLI, or commands that switch accounts. When an engine hits its usage limit, Switchyard parks it until its reset time; it does not reach for another account of the same product.
- No pushes to your default branch and no deploys. Clean branches are reported; Claude merges into your integration branch only when you allow it.
- No secrets in prompts, results or commits. Engines use their own CLI login, and the driver redacts common token formats from logs.

## Install

```bash
git clone https://github.com/thenameispravardhan/switchyard ~/.claude/skills/switchyard
```

In your project:

```bash
cp ~/.claude/skills/switchyard/examples/config.example.json config.json
```

```bash
node ~/.claude/skills/switchyard/scripts/orch.js check
```

```bash
node ~/.claude/skills/switchyard/scripts/orch.js init
```

## Use

Queue reviews:

```bash
node ~/.claude/skills/switchyard/scripts/orch.js add-review feature/login "auth and session handling"
```

Then ask Claude: *"Use switchyard to work the queue."*

| Mode | How jobs run |
|---|---|
| `local` | `scripts/run.sh` launches each job as a background process in its own worktree under `.switchyard/wt/` |
| `cloud` | Claude starts one Claude Code cloud session per job, each running `scripts/drive.sh` |

| Levels | Who writes fix prompts |
|---|---|
| `2` | `plan.js`, from `templates/fix.md` |
| `3` | The `lead` engine, from the review text |

## The loop

```mermaid
flowchart LR
  R[review] -->|VERDICT: CLEAN| M[merge-ready]
  R -->|VERDICT: BLOCKERS n| F[fix prompt]
  F --> X[fix, one at a time per branch]
  X --> RR[re-review by a different engine]
  RR --> M
  RR -->|blockers| F
```

## Commands

| Command | What |
|---|---|
| `orch.js check` | Validate `config.json` |
| `orch.js init` | Create the state branch |
| `orch.js add-review <branch> [focus]` | Queue a review |
| `orch.js status` | Tree of engines, jobs, queue and merge-ready branches |
| `orch.js drain on\|off` | Stop or resume launching |
| `orch.js release <engine>` | Put a stuck job back in the queue |
| `plan.js` | One planning round |
| `run.sh [--once]` | Local loop |
| `drive.sh <engine> <branch> <prompt> [job]` | Run one job |

## Requirements

git, bash, Node 18+, `flock`, `timeout`, and the CLIs you list in `config.json`, each signed in to your own account.

## License

MIT
