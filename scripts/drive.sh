#!/usr/bin/env bash
# Run one job: drive.sh <engine> <branch> <prompt-file> [job-id]
# Checks out <branch> in its own worktree, pipes the prompt to the engine CLI, commits and pushes any
# changes, then writes results/<engine>-<time>.md to the state branch. Run from inside the project repo.
set -uo pipefail
ENGINE="$1"; BRANCH="$2"; PROMPT="$3"; JOB="${4:-${PROMPT%.md}}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(git rev-parse --show-toplevel)" || exit 2
cd "$ROOT"
STATE="$(node "$HERE/orch.js" ensure-state)" || exit 2
cfg() { node -e 'const L=require(process.argv[1]);const c=L.loadConfig();const e=c.engines[process.argv[2]];if(!e){process.exit(3)}
  const v={cmd:e.cmd.replace("{model}",e.model||"").replace("{effort}",e.effort||""),remote:c.remote,timeout:c.jobTimeoutMin,limits:c.limitPatterns.join("|"),build:c.build||""};
  console.log(v[process.argv[3]])' "$HERE/lib.js" "$ENGINE" "$1"; }
CMD="$(cfg cmd)" || { echo "unknown engine $ENGINE" >&2; exit 2; }
REMOTE="$(cfg remote)"; TIMEOUT="$(cfg timeout)"; LIMITS="$(cfg limits)"
HAS_REMOTE=0; git remote get-url "$REMOTE" >/dev/null 2>&1 && HAS_REMOTE=1
mkdir -p .switchyard/wt .switchyard/logs
WT=".switchyard/wt/$ENGINE"; LOG="$ROOT/.switchyard/logs/$ENGINE-$(date -u +%m%d-%H%M%S).log"
PFILE="$STATE/prompts/$PROMPT"
[ -f "$PFILE" ] || { echo "no prompt $PFILE" >&2; exit 2; }

# Branch checkout in the engine's own worktree.
[ -d "$WT/.git" ] || [ -f "$WT/.git" ] || git worktree add -q --detach "$WT" >/dev/null
if [ $HAS_REMOTE = 1 ]; then git -C "$WT" fetch -q "$REMOTE" "$BRANCH" && START="$REMOTE/$BRANCH"; else START="$BRANCH"; fi
git -C "$WT" checkout -q -B "$BRANCH" "$START" && git -C "$WT" reset -q --hard && git -C "$WT" clean -qfd || { echo "cannot check out $BRANCH" >&2; exit 2; }

# Run the engine. The prompt goes in on stdin; the engine's own CLI login is used.
( cd "$WT" && timeout "${TIMEOUT}m" bash -c "$CMD" < "$PFILE" ) > "$LOG" 2>&1; RC=$?
# Never write tokens into results.
sed -i -E 's/(sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{20,}|ya29\.[A-Za-z0-9._-]+|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9._-]+)/[redacted]/g' "$LOG"

STATUS=done
if grep -Eqi "$LIMITS" "$LOG"; then STATUS=limited; elif [ $RC -ne 0 ]; then STATUS=failed; fi
VERDICT="$(grep -E '^VERDICT:' "$LOG" | tail -1 | sed 's/^VERDICT:[[:space:]]*//')"

# Commit and push whatever the engine changed (a limited run is saved as WIP).
if [ -n "$(git -C "$WT" status --porcelain)" ]; then
  MSG="$ENGINE: ${PROMPT%.md}"; [ $STATUS = done ] || MSG="WIP ($STATUS): $MSG"
  git -C "$WT" add -A && git -C "$WT" -c user.name="$ENGINE" -c user.email="$ENGINE@switchyard.local" commit -qm "$MSG"
fi
if [ $HAS_REMOTE = 1 ] && [ "$(git -C "$WT" rev-parse HEAD)" != "$(git -C "$WT" rev-parse "$START")" ]; then
  for i in 1 2 3 4; do git -C "$WT" push -q "$REMOTE" "HEAD:$BRANCH" && break; sleep $((i * 5)); done
fi
HEAD="$(git -C "$WT" rev-parse --short=8 HEAD)"

# Build step: after code and fix jobs, run the project's build/test command if one is configured.
KIND="$(sed -E 's/^[0-9]+-(plan|code|review|write-fix|fix)-.*/\1/' <<<"$JOB")"; BUILD=skipped; BLOG="$ROOT/.switchyard/logs/build-$ENGINE.log"
BCMD="$(cfg build)"
if [ $STATUS = done ] && [ -n "$BCMD" ] && { [ "$KIND" = code ] || [ "$KIND" = fix ]; }; then
  if ( cd "$WT" && timeout "${TIMEOUT}m" bash -c "$BCMD" ) > "$BLOG" 2>&1; then BUILD=pass; else BUILD=fail; fi
fi

# Result file on the state branch (locked: jobs and the planner share one state worktree locally).
exec 9>"$ROOT/.switchyard/state.lock"; flock 9
TS="$(date -u +%m%d-%H%M%S)"; R="results/$ENGINE-$TS.md"; mkdir -p "$STATE/results"
{ echo "engine: $ENGINE"; echo "branch: $BRANCH"; echo "prompt: $PROMPT"; echo "job: $JOB"
  echo "status: $STATUS"; echo "verdict: $VERDICT"; echo "head: $HEAD"; echo "exit: $RC"; echo "build: $BUILD"
  echo "finished: $(date -u +%Y-%m-%dT%H:%MZ)"; echo "---"; tail -n 400 "$LOG"; [ $BUILD = fail ] && { echo; echo "### Build output"; tail -n 120 "$BLOG"; }; } > "$STATE/$R"
cp "$STATE/$R" "$ROOT/.switchyard/summary.md"
git -C "$STATE" add "$R" && git -C "$STATE" -c user.name=switchyard -c user.email=switchyard@localhost commit -qm "switchyard: result $R"
if [ $HAS_REMOTE = 1 ]; then
  SB="$(git -C "$STATE" rev-parse --abbrev-ref HEAD)"
  for i in 1 2 3 4 5 6; do git -C "$STATE" push -q "$REMOTE" "HEAD:$SB" && break; git -C "$STATE" pull -q --rebase "$REMOTE" "$SB"; sleep $((i * 3)); done
fi
echo "$STATUS $ENGINE $BRANCH $HEAD ${VERDICT:-no-verdict} build=$BUILD -> $R"
