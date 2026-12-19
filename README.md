# Switchyard

A Claude Code skill that takes coding work from plan to merge across the AI coding CLIs you already pay for: Claude Code, Codex, Antigravity (Gemini), Copilot, or any CLI that reads a prompt. You talk to Claude (Level 1); it hands the work out, other engines do it, and every engine's code is reviewed by a different one.

## Levels

```mermaid
flowchart TD
  U([You]) --> L1["L1 · Claude: sees everything, sets teams, merges, reports"]
  L1 --> A["L2 · lead codex-1"] & B["L2 · lead codex-2"]
  A --> a1["L3 · agy-a"] & a2["L3 · agy-b"] & a3["L3 · claude-2"]
  B --> b1["L3 · copilot-1"] & b2["L3 · claude-3"]
  L1 -. small work, 2 levels .-> P["slots outside any team"]
```

| Level | Who | Reaches | Does |
|---|---|---|---|
| L1 | Claude | Everything | Decides depth, sets teams (`team`), adds tasks and epics, merges clean branches, reports to you |
| L2 | A lead slot | Only its own team | Splits an epic into tasks, picks who codes each, writes fix prompts; never codes |
| L3 | Worker slots | Only its task branch | Codes, reviews, tests, fixes |

**Depth is L1's call, per piece of work.** Small work runs in 2 levels: L1 splits it itself (`add-task`), and slots outside every team do it. Big work runs in 3 levels: L1 gives leads their teams and hands each an epic (`add-epic --lead`).

## Accounts, sessions and slots

| Term | Meaning | Config |
|---|---|---|
| Engine | One account of one product | `"engines": { "codex": {...} }` |
| Sessions | Parallel runs of that account | `"sessions": 3` gives `codex-1`, `codex-2`, `codex-3` |
| Slot names | Your own names instead | `"slots": ["agy-a", "agy-b"]` |
| Usage limit | Shared by all slots of an engine | One limit hit parks all of that engine's slots |

Switchyard runs **one account per product**. The config check rejects two engines on the same CLI and commands that switch accounts or profiles. Splitting one person's work across several accounts of the same product to get past usage limits is against the providers' terms and can get every one of those accounts suspended. For more capacity, use more sessions on your plan, a higher plan, or the provider's API.

## Workflow

**Split → Plan → Code → Build → Review → Fix → Re-review → Merge**

| Stage | Who | What happens |
|---|---|---|
| Split | The lead (3 levels) or L1 itself (2 levels) | Up to 20 independent tasks, one branch each (`<epic>-<slug>`); a lead writes `TASK <slug> @<slot>: ...` to pick the coder |
| Plan | The branch's lead, or any pool slot | Files, approach, edge cases, tests. No code |
| Code | A | Implements the plan, commits |
| Build | `drive.sh` | Runs your `build` command; a failure goes back to the author (at most 3 in a row) before review |
| Review | B, another product when the pool has one | Blockers, should-fixes, `VERDICT: CLEAN` or `VERDICT: BLOCKERS n` |
| Fix | A, from the lead's fix prompt (3 levels) or the fix template (2 levels) | Root cause plus a regression test per blocker |
| Re-review | B again | Same pair until clean; `STUCK` to L1 after 3 fix rounds |
| Merge | L1, with your permission | `orch.js merge <branch>`, only if the branch has not moved since its clean review |

When an engine hits a usage limit: its partial work is committed as `WIP`, all its slots park until the reset (`defaultParkMin`), and another slot in the same pool continues from the WIP commit with a resume note in the prompt. The slot that wrote the partial work never reviews it.

Every prompt and result is a file on the `orch/state` branch, so the levels talk only through git, the whole run is logged, and any session can pick up where another stopped.

## Keys

| Where | Values live in | Who sees a value |
|---|---|---|
| `config.json` | Nowhere: only variable names (`"env": ["CODEX_AUTH_B64"]`) | Nobody |
| Laptop | `~/.switchyard/.env` (mode 600), outside every worktree | `drive.sh`, which starts each engine with only its own keys |
| Cloud | The cloud environment's variables | Same: each engine gets only its own |
| Logs and results | Redacted (the engine's key values, then common token shapes) | Nobody |

Engines with no `env` use their CLI's own login on that machine.

## Install

```bash
git clone https://github.com/thenameispravardhan/switchyard ~/.claude/skills/switchyard
```

## Set up a project (once)

Open Claude in your project and say **"use switchyard"**. It asks which tools you use and how many jobs each should run at once, then sets everything up. Or run the same setup yourself, in your project, from Git Bash on Windows or any terminal on macOS/Linux:

```bash
bash ~/.claude/skills/switchyard/scripts/setup.sh
```

It asks for each installed tool how many sessions to run (0 = don't use it), your build command and your integration branch. Then it writes `config.json`, creates the branches, and signs you in to each tool. `config.json` holds no secrets, so commit it if L1 runs in the cloud.

Add a tool or more sessions at any time, even while work is running (the next planning round uses them; nothing restarts, and sessions are never removed this way):

```bash
bash ~/.claude/skills/switchyard/scripts/setup.sh add copilot=2 claude=3
```

Sign-in helpers for later:

| Command | Does |
|---|---|
| `login.sh login [tool...]` | Signs in to just the named tools |
| `login.sh` | Runs each tool's own sign-in (`claude setup-token`, `codex login`, `agy login`, `copilot login`), then `doctor` |
| `login.sh doctor` | ✓/✗ per tool: CLI installed, keys set |
| `login.sh set VAR` | Saves a token typed hidden into `~/.switchyard/.env` (e.g. the one `claude setup-token` prints) |
| `login.sh export` | Copies each saved key to the clipboard, one at a time, to paste into the cloud environment |

Codex keeps its login in `~/.codex/auth.json`; for the cloud, store it base64-encoded as `CODEX_AUTH_B64` and the example `setup` writes it back. Don't use the same Codex login on your laptop at the same time: a refresh on one side signs the other out.

## Use

Small work, 2 levels (L1 splits it):

```bash
node ~/.claude/skills/switchyard/scripts/orch.js add-task fix-login "Rate-limit the login endpoint"
```

Big work, 3 levels (L1 picks the team, the lead splits it):

```bash
node ~/.claude/skills/switchyard/scripts/orch.js team codex-1 agy-a agy-b claude-2
```

```bash
node ~/.claude/skills/switchyard/scripts/orch.js add-epic --lead codex-1 auth "Email login, password reset and session expiry, with tests"
```

Then ask Claude: *"Use switchyard to work the queue."* Or run the loop yourself:

```bash
bash ~/.claude/skills/switchyard/scripts/run.sh
```

## L1 in the cloud

Create a Claude Code cloud routine (scheduled, e.g. hourly, or run on demand) on your project's repository, in a cloud environment that holds the keys under the names in `config.json`. Its prompt:

> Install the engine CLIs listed in config.json (for example `npm i -g @openai/codex @github/copilot`), then `git clone https://github.com/thenameispravardhan/switchyard ~/.claude/skills/switchyard`. Use the switchyard skill as Level 1: run `bash ~/.claude/skills/switchyard/scripts/run.sh`, merge CLEAN branches into the integration branch, and report `orch.js status`.

Each run plans, runs that round's jobs in parallel in its own VM (one worktree per slot, scoped keys), and exits when the queue is empty; the next run resumes from the state branch.

## Commands

| Command | What |
|---|---|
| `setup.sh [claude=N codex=N ...]` | One-time project setup (asks, or takes the counts) |
| `setup.sh add [tool=N ...]` | Add a tool or more sessions while running |
| `orch.js check` | Validate `config.json` and list the slots |
| `orch.js init` | Create the state branch |
| `orch.js team <lead> [slots...]` | Give a lead its team; no slots disbands it (its branches go 2-level) |
| `orch.js add-task [--lead <slot>] <branch> <task>` | One task through the full workflow |
| `orch.js add-epic --lead <slot> <name> <chunk>` | The lead splits the chunk into tasks for its team |
| `orch.js add-review <branch> [focus]` | Review an existing branch |
| `orch.js status` | Tree: L1 → leads → their slots → job |
| `orch.js merge <branch>` | Merge a clean branch into the integration branch |
| `orch.js drain on\|off` | Stop or resume launching |
| `orch.js release <slot>` | Put a stuck job back in the queue |
| `plan.js` | One planning round |
| `run.sh [--once]` | The L1 loop (laptop or cloud routine) |
| `drive.sh <slot> <branch> <prompt> [job]` | Run one job |
| `login.sh [doctor\|set VAR\|export]` | Sign in and manage keys |
| `selftest.sh` | End-to-end test with fake engines (`VERBOSE=1` prints the rounds) |

## Config

| Key | Default | What |
|---|---|---|
| `engines.<name>.cmd` | — | Command that reads the prompt on stdin; `{model}` and `{effort}` are filled in |
| `engines.<name>.sessions` | `1` | Parallel slots for this account (1–16) |
| `engines.<name>.slots` | — | Slot names, instead of `<name>-1`, `<name>-2`... |
| `engines.<name>.env` | `[]` | Names of the key variables this engine may see |
| `engines.<name>.setup` | — | Runs before `cmd` with the same keys (e.g. write a CLI's login file) |
| `engines.<name>.login` | — | Sign-in command for `login.sh` |
| `build` | none | Build/test command after code and fix jobs (runs with no keys) |
| `integrationBranch` | `integration` | Where clean branches merge |
| `independentReview` | `true` | Set `false` only with a single slot, so it may review its own work |
| `jobTimeoutMin` | `120` | Per-job timeout |
| `defaultParkMin` | `300` | How long an engine's slots park after a usage limit |

## Safety

- No pushes to your default branch: `merge` refuses it unless `"allowDefaultBranchMerge": true`. No deploys.
- `merge` refuses a branch that moved after its clean review.
- Keys stay out of prompts, results, commits and the project folder; each engine sees only its own.

## Tested

| Test | Engines | Result |
|---|---|---|
| `selftest.sh`: L1 team → lead splits an epic and picks coders → A codes, B (other product) reviews → blockers → lead fix prompt → A fixes → B re-reviews → `EPIC DONE`; a slot outside the team never touched it; the team is disbanded and a 2-level task is coded and reviewed by different products; each engine saw only its own key, and key values never reached results | Scripted fake engines | Passed |
| Usage limit → engine parked → job moved to another engine | Scripted fake engines | Passed (earlier version) |
| Plan → code → build → review → merge; planted century-year bug found, fixed with tests, re-review clean | Real Claude Code | Passed (earlier version) |

## Requirements

git, bash, Node 18+, `timeout`, and the CLIs you list in `config.json`. Works in Git Bash on Windows (it uses a mkdir lock where `flock` is missing).

## License

MIT
