#!/usr/bin/env bash
# Local mode loop: plan, launch each job in the background, wait, repeat.
#   run.sh          loop until nothing is queued or running
#   run.sh --once   one planning round, then exit (jobs keep running)
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$(git rev-parse --show-toplevel)" || exit 2
POLL="$(node -e 'console.log(require(process.argv[1]).loadConfig().pollMin)' "$HERE/lib.js")"
mkdir -p .switchyard/logs
while true; do
  REPORT="$(flock .switchyard/state.lock node "$HERE/plan.js")" || exit 2
  echo "== $(date -u +%H:%MZ)"; echo "$REPORT"
  while read -r _ ENGINE BRANCH PROMPT JOB; do
    nohup bash "$HERE/drive.sh" "$ENGINE" "$BRANCH" "$PROMPT" "$JOB" >> ".switchyard/logs/drive-$ENGINE.out" 2>&1 &
  done < <(echo "$REPORT" | grep '^LAUNCH ')
  [ "${1:-}" = "--once" ] && exit 0
  echo "$REPORT" | grep -q '^STATUS inflight 0, waiting 0' && { echo "queue empty, nothing running: done"; exit 0; }
  sleep $(( POLL * 60 ))
done
