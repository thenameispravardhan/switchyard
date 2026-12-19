#!/usr/bin/env bash
# Run one job: drive.sh <slot> <branch> <prompt-file> [job-id]
# Checks out <branch> in the slot's own worktree, pipes the prompt to the slot's engine CLI with only that engine's
# keys in its environment, commits and pushes any changes, then writes results/<slot>-<time>.md to the state branch.
# Run from inside the project repo.
set -uo pipefail
SLOT="$1"; BRANCH="$2"; PROMPT="$3"; JOB="${4:-${PROMPT%.md}}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(git rev-parse --show-toplevel)" || exit 2
cd "$ROOT"
STATE="$(node "$HERE/orch.js" ensure-state)" || exit 2
cfg() { node -e 'const L=require(process.argv[1]);const c=L.loadConfig();const n=L.slots(c)[process.argv[2]];const e=c.engines[n];if(!e){process.exit(3)}
  const v={engine:n,cmd:e.cmd.replace("{model}",e.model||"").replace("{effort}",e.effort||""),setup:e.setup||"",env:(e.env||[]).join(" "),
    remote:c.remote,timeout:c.jobTimeoutMin,limits:c.limitPatterns.join("|"),build:c.build||""};
  console.log(v[process.argv[3]])' "$HERE/lib.js" "$SLOT" "$1"; }
ENGINE="$(cfg engine)" || { echo "unknown slot $SLOT" >&2; exit 2; }
CMD="$(cfg cmd)"; SETUP="$(cfg setup)"; KEYS="$(cfg env)"

# Keys: from the cloud environment, or locally from ~/.switchyard/.env (outside every worktree, so agents can't read it).
ENVF="${SWITCHYARD_ENV:-$HOME/.switchyard/.env}"
[ -f "$ENVF" ] && { set -a; eval "$(tr -d '\r' < "$ENVF")"; set +a; }
# The engine starts with a clean environment: OS basics plus its own keys only, never another engine's.
BASE=(); for v in PATH HOME USER LOGNAME LANG LC_ALL TERM SHELL TMPDIR TEMP TMP SYSTEMROOT WINDIR COMSPEC PATHEXT APPDATA LOCALAPPDATA USERPROFILE PROGRAMDATA HOMEDRIVE HOMEPATH; do
  [ -n "${!v:-}" ] && BASE+=("$v=${!v}"); done
OWN=(); for v in $KEYS; do [ -n "${!v:-}" ] && OWN+=("$v=${!v}"); done
REMOTE="$(cfg remote)"; TIMEOUT="$(cfg timeout)"; LIMITS="$(cfg limits)"
HAS_REMOTE=0; git remote get-url "$REMOTE" >/dev/null 2>&1 && HAS_REMOTE=1
mkdir -p .switchyard/wt .switchyard/logs
WT=".switchyard/wt/$SLOT"; LOG="$ROOT/.switchyard/logs/$SLOT-$(date -u +%m%d-%H%M%S).log"
PFILE="$STATE/prompts/$PROMPT"
[ -f "$PFILE" ] || { echo "no prompt $PFILE" >&2; exit 2; }

# Branch checkout in the slot's own worktree.
[ -d "$WT/.git" ] || [ -f "$WT/.git" ] || git worktree add -q --detach "$WT" >/dev/null
if [ $HAS_REMOTE = 1 ]; then git -C "$WT" fetch -q "$REMOTE" "$BRANCH" && START="$REMOTE/$BRANCH"; else START="$BRANCH"; fi
git -C "$WT" checkout -q -B "$BRANCH" "$START" && git -C "$WT" reset -q --hard && git -C "$WT" clean -qfd || { echo "cannot check out $BRANCH" >&2; exit 2; }

# Run the engine. The prompt goes in on stdin; "setup" (e.g. writing a CLI's login file from its key) runs first.
( cd "$WT" && timeout "${TIMEOUT}m" env -i "${BASE[@]}" ${OWN[@]+"${OWN[@]}"} bash -c "${SETUP:+$SETUP && }$CMD" < "$PFILE" ) > "$LOG" 2>&1; RC=$?
# Never write tokens into results: the engine's own key values, then common token shapes.
node -e 'const fs=require("fs");let t=fs.readFileSync(process.argv[1],"utf8");for(const k of process.argv.slice(2)){const v=process.env[k];if(v&&v.length>5)t=t.split(v).join("[redacted]")}fs.writeFileSync(process.argv[1],t)' "$LOG" $KEYS
sed -i -E 's/(sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{20,}|ya29\.[A-Za-z0-9._-]+|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9._-]+)/[redacted]/g' "$LOG"

STATUS=done
if grep -Eqi "$LIMITS" "$LOG"; then STATUS=limited; elif [ $RC -ne 0 ]; then STATUS=failed; fi
VERDICT="$(grep -E '^VERDICT:' "$LOG" | tail -1 | sed 's/^VERDICT:[[:space:]]*//')"

# Commit and push whatever the engine changed (a limited run is saved as WIP).
if [ -n "$(git -C "$WT" status --porcelain)" ]; then
  MSG="$SLOT: ${PROMPT%.md}"; [ $STATUS = done ] || MSG="WIP ($STATUS): $MSG"
  git -C "$WT" add -A && git -C "$WT" -c user.name="$SLOT" -c user.email="$SLOT@switchyard.local" commit -qm "$MSG"
fi
if [ $HAS_REMOTE = 1 ] && [ "$(git -C "$WT" rev-parse HEAD)" != "$(git -C "$WT" rev-parse "$START")" ]; then
  for i in 1 2 3 4; do git -C "$WT" push -q "$REMOTE" "HEAD:$BRANCH" && break; sleep $((i * 5)); done
fi
HEAD="$(git -C "$WT" rev-parse --short=8 HEAD)"
git -C "$WT" checkout -q --detach  # release the branch so the next engine can check it out

# Build step: after code and fix jobs, run the project's build/test command if one is configured.
KIND="$(sed -E 's/^[0-9]+-(split|plan|code|review|write-fix|fix)-.*/\1/' <<<"$JOB")"; BUILD=skipped; BLOG="$ROOT/.switchyard/logs/build-$SLOT.log"
BCMD="$(cfg build)"
if [ $STATUS = done ] && [ -n "$BCMD" ] && { [ "$KIND" = code ] || [ "$KIND" = fix ]; }; then
  if ( cd "$WT" && timeout "${TIMEOUT}m" env -i "${BASE[@]}" bash -c "$BCMD" ) > "$BLOG" 2>&1; then BUILD=pass; else BUILD=fail; fi
fi

# Result file on the state branch (locked: jobs and the planner share one state worktree locally).
LOCK="$ROOT/.switchyard/state.lock"
if command -v flock >/dev/null; then exec 9>"$LOCK"; flock 9
else # ponytail: Git Bash has no flock; a mkdir lock left by a killed job needs a manual rmdir of state.lock.d
  until mkdir "$LOCK.d" 2>/dev/null; do sleep 1; done; trap 'rmdir "$LOCK.d" 2>/dev/null' EXIT; fi
TS="$(date -u +%m%d-%H%M%S)"; R="results/$SLOT-$TS-${JOB%%-*}.md"; mkdir -p "$STATE/results"
{ echo "slot: $SLOT"; echo "engine: $ENGINE"; echo "branch: $BRANCH"; echo "prompt: $PROMPT"; echo "job: $JOB"
  echo "status: $STATUS"; echo "verdict: $VERDICT"; echo "head: $HEAD"; echo "exit: $RC"; echo "build: $BUILD"
  echo "finished: $(date -u +%Y-%m-%dT%H:%MZ)"; echo "---"; tail -n 400 "$LOG"; [ $BUILD = fail ] && { echo; echo "### Build output"; tail -n 120 "$BLOG"; }; } > "$STATE/$R"
cp "$STATE/$R" "$ROOT/.switchyard/summary.md"
git -C "$STATE" add "$R" && git -C "$STATE" -c user.name=switchyard -c user.email=switchyard@localhost commit -qm "switchyard: result $R"
if [ $HAS_REMOTE = 1 ]; then
  SB="$(git -C "$STATE" rev-parse --abbrev-ref HEAD)"
  for i in 1 2 3 4 5 6; do git -C "$STATE" push -q "$REMOTE" "HEAD:$SB" && break; git -C "$STATE" pull -q --rebase "$REMOTE" "$SB"; sleep $((i * 3)); done
fi
echo "$STATUS $SLOT $BRANCH $HEAD ${VERDICT:-no-verdict} build=$BUILD -> $R"
