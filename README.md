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

When an engine hits a usage limit: its partial work is committed as `WIP`, all its slots park until the reset time the tool reports ("Resets in 109h47m", "try again in 2 hours"; else `defaultParkMin`), and another slot in the same pool continues from the WIP commit with a resume note in the prompt. The slot that wrote the partial work never reviews it.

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

```bash
bash ~/.claude/skills/switchyard/scripts/sy install
```

`sy install` puts one short command, `sy`, on your PATH. On Windows it also adds `sy.cmd`, so `sy` works in PowerShell. Run that first line in Git Bash: in PowerShell, `~` isn't expanded and `bash` is often WSL, which can't see your Windows files.

## Set up a project (once)

Open Claude in your project and say **"use switchyard"**. It asks which tools you use and how many jobs each should run at once, and sets everything up. Or, in your project folder:

```bash
sy setup
```

It asks per installed tool how many sessions to run (0 = don't use it), your build command and your integration branch. Then it writes `config.json`, creates the branches, and signs you in once per tool. `config.json` holds no secrets, so commit it if L1 runs in the cloud. One-line form: `sy setup claude=2 codex=1 copilot=3`.

Then check every tool really answers (one tiny prompt each, sent exactly the way jobs send it):

```bash
sy test
```

```
✓ claude works (4s)
✓ codex works (8s)
⚠ antigravity is signed in but at its usage limit: Resets in 109h47m0s. Switchyard parks it until then.
✓ copilot works (11s)
```

Add a tool or more sessions at any time, even while work runs (the next planning round uses them; nothing restarts):

```bash
sy add copilot=2 claude=3
```

Codex keeps its login in `~/.codex/auth.json`; for the cloud, store it base64-encoded as `CODEX_AUTH_B64` and the example `setup` writes it back. Don't use the same Codex login on your laptop at the same time: a refresh on one side signs the other out.

## Use

| Command | What |
|---|---|
| `sy task <branch> <what to do>` | Small work, 2 levels: plan, code, build, review, fix, re-review |
| `sy team <lead> <slot...>` | Big work: give a lead its team (`sy team <lead>` disbands it) |
| `sy epic <lead> <name> <what>` | The lead splits it into tasks for its team |
| `sy run` | Work the queue until it's empty (replans as each job finishes) |
| `sy status` | Tree: L1 → leads → their slots → job |
| `sy merge <branch>` | Merge a clean branch into the integration branch |
| `sy stop` / `sy go` | Pause / resume launching |
| `sy unpark <tool>` | Bring a tool back before its reported reset (e.g. after upgrading its plan) |
| `sy setup` / `sy add` | First-time setup / add tools or sessions |
| `sy login [tool...]` / `sy doctor` / `sy test` | Sign in / check installs / prove each tool answers |
| `sy set VAR` / `sy export` | Save a token hidden in `~/.switchyard/.env` / copy saved keys for the cloud environment |
| `sy review <branch> [focus]` / `sy release <slot>` | Review an existing branch / requeue a stuck job |

Or just ask Claude: *"use switchyard to build X"*.

## L1 in the cloud

Create a Claude Code cloud routine (scheduled, e.g. hourly, or run on demand) on your project's repository, in a cloud environment that holds the keys under the names in `config.json`. Its prompt:

> Install the engine CLIs listed in config.json (for example `npm i -g @openai/codex @github/copilot`), then `git clone https://github.com/thenameispravardhan/switchyard ~/.claude/skills/switchyard`. Use the switchyard skill as Level 1: run `bash ~/.claude/skills/switchyard/scripts/run.sh`, merge CLEAN branches into the integration branch, and report `orch.js status`.

Each run plans, runs that round's jobs in parallel in its own VM (one worktree per slot, scoped keys), and exits when the queue is empty; the next run resumes from the state branch.

## Scripts behind `sy`

| Script | What |
|---|---|
| `orch.js` | Queue, teams, status, merge |
| `plan.js` | One planning round: reads results, queues follow-ups, assigns free slots |
| `run.sh` | The L1 loop (laptop or cloud routine) |
| `drive.sh <slot> <branch> <prompt> [job]` | Runs one job with the slot's engine and only its keys |
| `setup.sh`, `login.sh`, `keys.sh` | Setup, sign-in, key handling |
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
| `defaultParkMin` | `300` | How long an engine's slots park after a usage limit when the tool doesn't say when it resets |

## Safety

- No pushes to your default branch: `merge` refuses it unless `"allowDefaultBranchMerge": true`. No deploys.
- `merge` refuses a branch that moved after its clean review.
- Keys stay out of prompts, results, commits and the project folder; each engine sees only its own.

## Tested

| Test | Engines | Result |
|---|---|---|
| `sy test` on a Windows laptop | Real Claude Code, Codex, Copilot, Antigravity | Claude 4 s, Codex 8 s, Copilot 11 s answered; Antigravity reported its quota ("Resets in 109h47m") and was parked for exactly that long |
| 2 levels: two tasks (`isLeapYear`, `slugify`) through plan → code → build → cross-product review → merge | Real Claude Code, Codex, Copilot | Both clean in 2.5 min; 9/9 merged tests pass |
| 3 levels: lead codex-1 split an epic for its team (claude-1, claude-2, copilot-1, copilot-2), picked coders, team cross-reviewed | Real Codex (lead), Claude Code, Copilot | `EPIC DONE` in 2.4 min; 18/18 tests pass on the integration branch with all four branches merged |
| `selftest.sh`: teams, lead-picked coder and reviewer, fixed A↔B pair through blockers → fix → re-review, 2-level task, usage limit mid-job → park for the reported 2 h → another product resumes, no false limits from wording or echoed prompts, key isolation and redaction | Scripted fake engines | Passed |

## Requirements

git, bash, Node 18+, `timeout`, and the CLIs you list in `config.json`. Works in Git Bash on Windows (it uses a mkdir lock where `flock` is missing).

## License

MIT
