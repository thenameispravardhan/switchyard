#!/usr/bin/env bash
# The L1 loop, on your laptop or inside the cloud L1 routine: plan, launch each job in the background, wait, repeat.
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
  while read -r _ SLOT BRANCH PROMPT JOB; do
    nohup bash "$HERE/drive.sh" "$SLOT" "$BRANCH" "$PROMPT" "$JOB" >> ".switchyard/logs/drive-$SLOT.out" 2>&1 &
  done < <(echo "$REPORT" | grep '^LAUNCH ')
  [ "${1:-}" = "--once" ] && exit 0
  echo "$REPORT" | grep -q '^STATUS inflight 0, waiting 0' && { echo "queue empty, nothing running: done"; exit 0; }
  # Plan again as soon as any job finishes; with none of ours running (all parked), poll.
  if [ -n "$(jobs -rp)" ]; then wait -n 2>/dev/null || sleep 60; else sleep $(( POLL * 60 )); fi
done
