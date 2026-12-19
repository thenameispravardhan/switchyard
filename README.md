# Switchyard

A Claude Code skill that takes a coding task from plan to merge across the AI coding CLIs you already pay for: one seat each of Claude Code, Codex, Antigravity (Gemini), Copilot, or any CLI that reads a prompt. Claude orchestrates; the other engines do the work.

## The workflow

**Plan → Code → Build → Review → Fix → Re-review → Merge**

```mermaid
flowchart LR
  P[Plan] --> C[Code]
  C --> B{Build + tests}
  B -->|fail| BF[Fix the build] --> B
  B -->|pass| R{Review}
  R -->|blockers| F[Fix] --> B2{Build + tests}
  B2 -->|fail| BF
  B2 -->|pass| RR{Re-review by a different engine}
  RR -->|blockers| F
  R -->|clean| M[Merge]
  RR -->|clean| M
```

| Stage | Who | What happens |
|---|---|---|
| **Plan** | Lead engine (3-level) or any engine | Reads the code and writes a plan: files, approach, edge cases, tests. No code changes. |
| **Code** | Any engine | Implements the plan on the task branch and commits |
| **Build** | `drive.sh` | Runs your `build` command (e.g. `npm test`) after every code or fix job. A failure goes straight to a build fix (at most 3 in a row) before anyone reviews. |
| **Review** | A different engine from the author | Reports blockers, should-fixes and notes, and ends with `VERDICT: CLEAN` or `VERDICT: BLOCKERS n` |
| **Fix** | Any engine; one fix at a time per branch | Fixes the root cause and adds a regression test per blocker. In 3-level mode the lead writes the fix prompt from the review. |
| **Re-review** | An engine that has not coded, fixed or reviewed this branch | Confirms the blockers are gone and looks for regressions |
| **Merge** | Claude (L1), with your permission | `orch.js merge <branch>` merges into the integration branch only if the branch has not moved since its clean review |

You can also start at Review for an existing branch (`add-review`).

## Levels

```mermaid
flowchart TD
  L1["L1 · Claude: plans rounds, launches, merges clean branches, reports"]
  L2["L2 · lead engine (3-level only): writes plans and fix prompts"]
  W1["worker · codex"]
  W2["worker · antigravity"]
  W3["worker · copilot"]
  S[("git branch orch/state: state.json, prompts/, results/")]
  L1 --> L2 --> W1 & W2 & W3
  W1 & W2 & W3 -->|result files| S
  S -->|plan.js reads| L1
```

| Levels | Who writes plans and fix prompts |
|---|---|
| `2` | `plan.js` from the templates; any engine plans |
| `3` | The `lead` engine |

| Mode | How jobs run |
|---|---|
| `local` | `scripts/run.sh` launches each job as a background process in its own git worktree under `.switchyard/wt/` |
| `cloud` | Claude starts one Claude Code cloud session per job, each running `scripts/drive.sh` |

Every prompt and result is a file on the `orch/state` branch, so the levels talk through git, the whole run is logged, and any session can pick up where another stopped.

## Why

| Problem | What Switchyard does |
|---|---|
| Subagents inherit a large context window on every launch | Each job gets only its prompt file; the engine reads the repo itself |
| You pay for several tools and use one at a time | Each tool takes one job at a time, in parallel with the others |
| Agents approve their own work | A branch never goes to review by the engine that coded or fixed it |
| Parallel fixes on one branch conflict | Fixes on a branch run one at a time |
| Broken code reaches review | The build runs after every code and fix job; failures are fixed first |
| Work is lost when a session ends | State, prompts and results are committed to a git branch |

## Usage limits

When an engine reports a usage limit (`usage limit`, `out of credits`, `quota reached`, HTTP 429), Switchyard:

1. saves any partial work as a `WIP` commit on the branch,
2. puts the job back at the front of the queue,
3. parks that engine until its reset (`defaultParkMin`, 5 hours by default),
4. gives the job to another engine product if one is free.

Switchyard runs **one seat per product**. The config check rejects two entries that use the same CLI, and commands that switch accounts or profiles. If you need more capacity than your plans give, use that provider's own option for it: a higher plan, or its pay-as-you-go API with your own key. Splitting one person's work across several accounts of the same product is against most providers' terms and can get every one of those accounts suspended, so Switchyard does not support it.

## Safety

- No pushes to your default branch: `merge` refuses it unless you set `"allowDefaultBranchMerge": true`. No deploys.
- `merge` refuses a branch that moved after its clean review.
- No secrets in prompts, results or commits. Engines use their own CLI login, and `drive.sh` redacts common token formats from logs.

## Install

```bash
git clone https://github.com/thenameispravardhan/switchyard ~/.claude/skills/switchyard
```

In your project:

```bash
cp ~/.claude/skills/switchyard/examples/config.example.json config.json
```

Edit `config.json`: keep only the engines you are signed in to, and set `build` and `integrationBranch`. Then:

```bash
node ~/.claude/skills/switchyard/scripts/orch.js check
```

```bash
node ~/.claude/skills/switchyard/scripts/orch.js init
```

Add `.switchyard/` and `config.json` to your `.gitignore`.

## Use

Start a task (creates the branch from the integration branch, then plans, codes, builds and reviews it):

```bash
node ~/.claude/skills/switchyard/scripts/orch.js add-task feat-login "Add email login with rate limiting"
```

Or review an existing branch:

```bash
node ~/.claude/skills/switchyard/scripts/orch.js add-review feature/payments "refund edge cases"
```

Then ask Claude: *"Use switchyard to work the queue."* Or run the local loop yourself:

```bash
bash ~/.claude/skills/switchyard/scripts/run.sh
```

## Commands

| Command | What |
|---|---|
| `orch.js check` | Validate `config.json` |
| `orch.js init` | Create the state branch |
| `orch.js add-task <branch> <task>` | Full workflow: plan, code, build, review, fix, re-review |
| `orch.js add-review <branch> [focus]` | Review an existing branch |
| `orch.js status` | Tree of engines, jobs, queue and merge-ready branches |
| `orch.js merge <branch>` | Merge a clean branch into the integration branch |
| `orch.js drain on\|off` | Stop or resume launching |
| `orch.js release <engine>` | Put a stuck job back in the queue |
| `plan.js` | One planning round |
| `run.sh [--once]` | Local loop |
| `drive.sh <engine> <branch> <prompt> [job]` | Run one job |

## Config

| Key | Default | What |
|---|---|---|
| `levels` | `2` | `2` or `3` |
| `lead` | — | Engine that writes plans and fix prompts in 3-level mode |
| `mode` | `local` | `local` or `cloud` |
| `build` | none | Build/test command run after code and fix jobs |
| `integrationBranch` | `integration` | Where clean branches merge |
| `independentReview` | `true` | Set `false` only with a single engine, so it may review its own work |
| `jobTimeoutMin` | `120` | Per-job timeout |
| `defaultParkMin` | `300` | How long an engine is parked after a usage limit |
| `engines.<name>.cmd` | — | Command that reads the prompt on stdin; `{model}` and `{effort}` are filled in |

## Tested

| Test | Engines | Result |
|---|---|---|
| Plan → code → build fail → build fix → review → blockers → lead fix prompt → fix → re-review → clean → merge | Scripted fake engines | Passed |
| Usage limit → engine parked → job moved to another engine | Scripted fake engines | Passed |
| Plan → code → build → review → merge (`isLeapYear` task) | Real Claude Code | Passed: build green, review clean, merged |
| Review of a branch with a planted century-year bug → fix → re-review → merge | Real Claude Code | Passed: the reviewer found the bug, the fix added tests, the re-review came back clean |

## Requirements

git, bash, Node 18+, `flock`, `timeout`, and the CLIs you list in `config.json`, each signed in to your own account.

## License

MIT
