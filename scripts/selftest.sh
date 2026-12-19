#!/usr/bin/env bash
# Self-test with fake engines, no real CLIs or accounts.
#  3-level: L1 makes a team (lead codex-1, members antigravity-1 + claude-1); the lead splits an epic and picks
#           each task's coder; A codes, B (other product) reviews, A fixes, B re-reviews; EPIC DONE; codex-2 untouched.
#  2-level: L1 disbands the team and adds a small task itself; it is coded and reviewed by different products.
#  Keys:    each engine sees only its own key, and key values never reach the result files.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
command -v flock >/dev/null || { mkdir -p "$T/bin"; printf '#!/bin/sh\n[ $# -gt 1 ] && { shift; exec "$@"; }\nexit 0\n' > "$T/bin/flock"; chmod +x "$T/bin/flock"; PATH="$T/bin:$PATH"; }

cat > "$T/fake.sh" <<'EOF'
p="$(cat)"; d="$2"
echo "SEEN $(env | grep -o '^FAKE_[A-Z_]*' | sort | tr '\n' ' ')VAL ${FAKE_CLAUDE_KEY:-}${FAKE_CODEX_KEY:-}"
case "$p" in
  *"Below is a review"*) echo 'FAKEFIX: make alpha right' ;;
  *"Split this chunk"*) printf 'TASK alpha @antigravity-1: add alpha\nTASK beta @claude-1: add beta\nVERDICT: SPLIT 2\n' ;;
  *"Plan this task"*) printf 'one file\nVERDICT: PLANNED\n' ;;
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
line="$(grep '^CLEAN t2 ' <<<"$ALL")"
[[ "$line" =~ coded\ by\ ([a-z]+)-[^,]*,\ reviewed\ by\ ([a-z]+)- ]] && [ "${BASH_REMATCH[1]}" != "${BASH_REMATCH[2]}" ] || fail "t2 not reviewed by another product: $line"

RES="$R/.switchyard/state/results"
grep -rlE 'claudesecret123|codexsecret456' "$RES" && fail 'a key value reached a result file'
grep -l '^slot: codex' "$RES"/* | xargs grep -l 'FAKE_CLAUDE_KEY' && fail 'codex saw the claude key'
grep -l '^slot: claude' "$RES"/* | xargs grep -l 'FAKE_CODEX_KEY' && fail 'claude saw the codex key'
grep -l '^slot: antigravity' "$RES"/* | xargs grep -l 'SEEN FAKE_' && fail 'antigravity saw a key'
grep -l '^slot: codex' "$RES"/* | xargs grep -q 'SEEN FAKE_CODEX_KEY' || fail 'codex did not get its own key'
[ -n "${VERBOSE:-}" ] && echo "$ALL"
echo "selftest ok"
