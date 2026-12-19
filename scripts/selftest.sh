#!/usr/bin/env bash
# Self-test with fake engines, no real CLIs or accounts.
#  3-level: L1 makes a team (lead codex-1, members antigravity-1 + claude-1); the lead splits an epic and picks
#           each task's coder; A codes, B (other product) reviews, A fixes, B re-reviews; EPIC DONE; codex-2 untouched.
#  2-level: L1 disbands the team and adds a small task itself; claude hits a usage limit mid-code, so claude parks
#           for the 2 hours it reported and another product resumes; it is then reviewed by a third product.
#  Limits:  words like "deliberate limitations" and prompts echoed back by a CLI never count as a limit.
#  Keys:    each engine sees only its own key, and key values never reach the result files.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# Reset times read from real limit messages (Antigravity, Codex-style, Claude-style absolute time = fallback).
(cd "$HERE" && node -e '
const { resetMin } = require(process.argv[1]); const eq = (a, b) => { if (a !== b) { console.error(`FAIL resetMin: ${a} != ${b}`); process.exit(1); } };
eq(resetMin("Individual quota reached. Please upgrade. Resets in 109h47m0s. AGY_ERROR"), 6587);
eq(resetMin("You have hit your usage limit. Try again in 2 hours 13 minutes."), 133);
eq(resetMin("5-hour limit reached - resets at 5pm (Asia/Kolkata)"), 0);
eq(resetMin("rate limit, 429"), 0);
' "$HERE/lib.js")
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

cat > "$T/fake.sh" <<'EOF'
p="$(cat)"; d="$2"
printf '%s\n' "$p"   # echo the prompt first, like codex exec does
echo "SEEN[$1] $(env | grep -o '^FAKE_[A-Z_]*' | sort | tr '\n' ' ')VAL ${FAKE_CLAUDE_KEY:-}${FAKE_CODEX_KEY:-}"
case "$p" in
  *"Below is a review"*) echo 'FAKEFIX: make alpha right' ;;
  *"Split this chunk"*) printf 'TASK alpha @antigravity-1: add alpha. Reviewer @claude-1\nTASK beta @claude-1: add beta\nVERDICT: SPLIT 2\n' ;;
  *"Implement this task on branch t2"*) if [ "$1" = claude ] && [ ! -e "$d/limited" ]; then touch "$d/limited"; echo "You've hit your usage limit. Try again in 2 hours."; exit 1; fi
    echo "$1" > "code-$1.txt"; echo 'VERDICT: CODED' ;;
  *"Plan this task"*) printf 'one file; deliberate limitations of a rate limiter apply\nVERDICT: PLANNED\n' ;;
  *"Implement this task"*) echo "$1" > "code-$1.txt"; echo 'VERDICT: CODED' ;;
  *FAKEFIX*) echo "$1" >> fix.txt; echo 'VERDICT: FIXED 1' ;;
  *"Review branch e1-alpha"*) if [ -e "$d/blocked" ]; then echo 'VERDICT: CLEAN'; else touch "$d/blocked"; printf '### Blockers\n- bad\nVERDICT: BLOCKERS 1\n'; fi ;;
  *"Review branch"*) echo 'VERDICT: CLEAN' ;;
esac
EOF
printf 'FAKE_CLAUDE_KEY=claudesecret123\nFAKE_CODEX_KEY=codexsecret456\n' > "$T/keys.env"
export SWITCHYARD_ENV="$T/keys.env"

R="$T/repo"; mkdir "$R"; cd "$R"
git init -q -b integration && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
# Three products; each needs its own CLI, so the fakes start through bash, sh and env. codex runs two sessions.
cat > config.json <<EOF
{ "integrationBranch": "integration", "build": "true",
  "engines": { "claude": {"cmd": "bash $T/fake.sh claude $T", "env": ["FAKE_CLAUDE_KEY"]},
               "codex": {"cmd": "sh $T/fake.sh codex $T", "env": ["FAKE_CODEX_KEY"], "sessions": 2},
               "antigravity": {"cmd": "env bash $T/fake.sh antigravity $T"} } }
EOF
node "$HERE/orch.js" init >/dev/null

ALL=""
work() { # plan rounds until $1 shows up
  for _ in $(seq 1 25); do
    REP="$(node "$HERE/plan.js")"; ALL+="$REP"$'\n'
    grep -Eq "$1" <<<"$REP" && return 0
    while read -r _ X B P J; do bash "$HERE/drive.sh" "$X" "$B" "$P" "$J" >/dev/null; done < <(grep '^LAUNCH ' <<<"$REP" || true)
  done
  echo "FAIL: never saw '$1' in:"; echo "$ALL"; exit 1
}
check() { grep -Eq "$1" <<<"$ALL" || { echo "FAIL: no '$1' in:"; echo "$ALL"; exit 1; }; }
fail() { echo "FAIL: $1"; echo "$ALL"; exit 1; }

node "$HERE/orch.js" team codex-1 antigravity-1 claude-1 >/dev/null
node "$HERE/orch.js" add-epic --lead codex-1 e1 "add alpha and beta" >/dev/null
work '^EPIC DONE e1 \(lead codex-1\)'
node "$HERE/orch.js" status | grep -q "L3 antigravity-1" || fail "status tree missing the team"
check '^LAUNCH codex-1 e1 [0-9]+-split'
check '^LAUNCH antigravity-1 e1-alpha [0-9]+-code-'
check '^LAUNCH claude-1 e1-beta [0-9]+-code-'
check '^FIX PROMPT .* written by codex-1; fix goes to antigravity-1'
check '^LAUNCH antigravity-1 e1-alpha [0-9]+-fix-'
[ "$(grep -Ec '^LAUNCH claude-1 e1-alpha [0-9]+-review-' <<<"$ALL")" = 2 ] || fail 'e1-alpha was not reviewed twice by its pair partner claude-1'
grep -Eq '^LAUNCH codex-1 [^ ]+ [0-9]+-(code|review|fix)-' <<<"$ALL" && fail 'the lead did a worker job'
grep -q '^LAUNCH codex-2 ' <<<"$ALL" && fail 'codex-2 (outside the team) touched the epic'

node "$HERE/orch.js" team codex-1 >/dev/null
node "$HERE/orch.js" add-task t2 "small fix" >/dev/null
work '^CLEAN t2 '
check '^PARKED claude \(all its slots\) until .* \(usage limit\); [0-9]+-code-t2'
[ "$(grep -c '(usage limit)' <<<"$ALL")" = 1 ] || fail 'something besides the one real limit was parked'
node -e 'const s=require(process.argv[1]+"/.switchyard/state/state.json");const m=(Date.parse(s.parked.claude)-Date.now())/60000;if(m<100||m>125)process.exit(1)' "$R" || fail 'claude was not parked for the 2 hours it reported'
grep -q 'Continue from it' "$R/.switchyard/state/prompts/"*code-t2.md || fail 'no resume note on the handed-off job'
line="$(grep '^CLEAN t2 ' <<<"$ALL")"
[[ "$line" =~ coded\ by\ ([a-z]+)-[^,]*,\ reviewed\ by\ ([a-z]+)- ]] && [ "${BASH_REMATCH[1]}" != "${BASH_REMATCH[2]}" ] || fail "t2 not reviewed by another product: $line"

RES="$R/.switchyard/state/results"
grep -rlE 'claudesecret123|codexsecret456' "$RES" && fail 'a key value reached a result file'
grep -rqE '^SEEN\[codex\].*FAKE_CLAUDE_KEY' "$RES" && fail 'codex saw the claude key'
grep -rqE '^SEEN\[claude\].*FAKE_CODEX_KEY' "$RES" && fail 'claude saw the codex key'
grep -rqE '^SEEN\[antigravity\] FAKE_' "$RES" && fail 'antigravity saw a key'
grep -rqE '^SEEN\[codex\] FAKE_CODEX_KEY' "$RES" || fail 'codex did not get its own key'
[ -n "${VERBOSE:-}" ] && echo "$ALL"
echo "selftest ok"
