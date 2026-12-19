---
name: switchyard
description: Take coding work from plan to merge across the AI coding CLIs the user already pays for (one account each of Claude Code, Codex, Antigravity/Gemini, Copilot, each able to run several parallel sessions). Claude is Level 1; it runs small work in 2 levels (it splits tasks itself) and big work in 3 levels (leads it assigns split epics for their own teams). Workflow is plan, code, build, review, fix, re-review, merge, on a laptop or in a cloud routine.
---

# Switchyard: plan → code → build → review → fix → re-review → merge

You (Claude) are **Level 1**. The user talks only to you. You assign and track work; you do not write or review the project's code yourself.

```
L1  Claude (you)   sees everything: sets teams, hands out tasks and epics, merges clean branches, reports
L2  a lead slot    only its own team: splits an epic, picks who codes each task, writes fix prompts; never codes
L3  worker slots   code, review, test, fix: one job each, commit, push, write a result
```

**Slots.** Each engine is one account. It runs `sessions` parallel slots (`claude-1`, `claude-2`...) or the names in its `slots` list. All slots of an engine share its usage limit. `node scripts/orch.js check` lists them.

## Pick the depth (you decide, per piece of work)

| Work | Depth | What you do |
|---|---|---|
| Small, or few slots | **2 levels** | Split it yourself into independent tasks and run `orch.js add-task <branch> <task>` for each. Slots outside every team pick them up. |
| Big | **3 levels** | Give leads their teams, `orch.js team <lead> <slot> <slot>...` (a lead reaches only its own team), then `orch.js add-epic --lead <lead> <name> <chunk>`. The lead splits it and assigns coders. |

Choose leads and team sizes from the slots you have; keep at least one other product in each team so reviews come from a different model. `orch.js team <lead>` with no slots disbands a team; its unfinished branches go to the 2-level pool. Use that to rebalance, or when a lead's account is parked for hours.

## The review pair

Per branch: **A codes → B reviews (another product when the team has one) → A fixes → B re-reviews**, until `VERDICT: CLEAN`. After 3 fix rounds it stops with `STUCK`. If A's or B's account hits its limit, another slot in the same pool takes over from the WIP commit, with a resume note in the prompt.

## Ground rules (enforced by the scripts)

- **One account per product.** The config check rejects two engines on the same CLI and commands that switch accounts. Do not add, rotate or substitute other accounts of the same product to get around a limit; for more capacity point the user to that provider's higher plan or API.
- One job per slot; one fix at a time per branch.
- A branch is merge-ready only when its latest review says `VERDICT: CLEAN`. Never push to the default branch, never deploy; merge into the integration branch only when the user allows it.
- **Keys:** config lists variable names only. Values live in the cloud environment or in `~/.switchyard/.env` (outside every worktree). `drive.sh` starts each engine with only its own keys and redacts them from logs. Never put a key in a prompt, commit or message.

## First use (no `config.json` in the project)

1. Ask the user in one question which AI coding tools they use (Claude Code, Codex, Antigravity, Copilot) and how many jobs each should run at once (defaults: Claude 2, Codex 1, the others 2). If they say they have several accounts of one tool, say in one line that switchyard uses one account per tool, and offer that many parallel sessions on one account instead.
2. Run `bash <this skill>/scripts/sy setup claude=N codex=N antigravity=N copilot=N` (0 or left out = not used). It writes `config.json`, creates the integration branch, and creates the state branch (`orch/state`: `state.json`, `prompts/`, `results/`; git is the message bus, so any session can resume).
3. Later, when the user wants another tool or more sessions, run `sy add <tool>=N` (works while jobs run; the next planning round uses the new slots), then ask them to run `sy login <tool>` for a new tool.
4. Sign-ins open a browser, so ask the user to run `sy login` in their own terminal (after `bash <this skill>/scripts/sy install` once; on Windows that also makes `sy` work in PowerShell), then `sy test`, which sends one tiny prompt through each tool. Never ask for, read or type a key yourself. `sy doctor` shows ✓/✗ per tool installed.

## Running

- **Laptop:** `bash scripts/run.sh` plans, launches each job in its own worktree (`.switchyard/wt/<slot>`), replans as jobs finish, and exits when the queue is empty.
- **Cloud (L1 routine):** a Claude Code cloud routine in an environment holding the keys runs this skill: install the CLIs, then `bash scripts/run.sh`, then the round steps below. Each scheduled run picks up from git where the last stopped.

## Each round

1. Read the `plan.js` report (`run.sh` prints it).
2. `CLEAN`: if the user allowed merges, `node scripts/orch.js merge <branch>` (refuses the default branch and branches that moved since review), then run their CI.
3. `EPIC DONE`: the lead's tasks are all clean; merge them and tell the user.
4. `PARKED <engine>`: all its slots wait until the reset time the tool reported. `STUCK`, `UNCLEAR`, `BUILD FAIL ... three times`: read the result file and tell the user.
5. Report with `node scripts/orch.js status` (tree: L1 → leads → their slots → job).

Stop launching when the user says so: `node scripts/orch.js drain on`.
