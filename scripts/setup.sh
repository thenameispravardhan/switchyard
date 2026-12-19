#!/usr/bin/env bash
# One-time setup, run inside your project: asks which AI tools you use and how many parallel sessions each,
# writes config.json, prepares git, then signs you in.
#   setup.sh                          asks you
#   setup.sh claude=2 codex=1 ...     no questions (Claude runs this after asking you in chat); add --force to replace config.json
#   setup.sh add [copilot=2 ...]      add a tool or more sessions while work is running; the next planning round uses them
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Run this inside your project's git repository."; exit 2; }
cd "$ROOT"
git rev-parse -q --verify HEAD >/dev/null || { echo "Make a first commit in this repository, then run setup again."; exit 2; }
ASK=1; FORCE=0; ADD=0
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    add) ADD=1 ;;
    claude=*|codex=*|antigravity=*|copilot=*) ASK=0; printf -v "N_${a%%=*}" %s "${a#*=}" ;;
    *) sed -n '2,6p' "$0"; exit 2 ;;
  esac
done
TTY=/dev/tty; (exec </dev/tty) 2>/dev/null || TTY=/dev/stdin  # no /dev/tty when started from PowerShell
ask() { local r=""; read -rp "$1 " r <"$TTY" || true; echo "${r:-$2}"; }

# Sessions an engine has now (0 = not in config.json).
cur() { node -e 'try{const e=JSON.parse(require("fs").readFileSync("config.json","utf8")).engines[process.argv[1]];console.log(e?(e.slots?e.slots.length:e.sessions||1):0)}catch(x){console.log(0)}' "$1"; }
if [ $ADD = 1 ]; then [ -f config.json ] || { echo "No config.json yet: run setup.sh first."; exit 2; }
elif [ -f config.json ] && [ $FORCE = 0 ]; then
  [ $ASK = 1 ] && [[ "$(ask 'config.json exists. Replace it? [y/N]' n)" =~ ^[Yy] ]] || { echo "Kept config.json (use --force to replace)."; exit 0; }
fi

# 1. Tools and sessions. One account per tool; sessions are parallel runs of that account and share its limit.
bin() { [ "$1" = antigravity ] && echo agy || echo "$1"; }
def() { [ "$1" = codex ] && echo 1 || echo 2; }  # codex: parallel runs on one login can race its token refresh
[ $ASK = 1 ] && [ $ADD = 0 ] && echo "Which AI coding tools do you use? Sessions = how many jobs one account runs at once (0 = don't use it)."
[ $ASK = 1 ] && [ $ADD = 1 ] && echo "Add a tool or more sessions (Enter keeps the current number; sessions are never removed here)."
PICK=(); NEW=()
for p in claude codex antigravity copilot; do
  if [ $ASK = 1 ]; then
    command -v "$(bin $p)" >/dev/null || { echo "  $p: not installed ($(bin $p) not found), skipped"; continue; }
    d="$(def $p)"; [ $ADD = 1 ] && d="$(cur $p)"
    printf -v "N_$p" %s "$(ask "  $p sessions [$d]:" "$d")"
  fi
  v="N_$p"; n="${!v:-0}"
  [[ "$n" =~ ^([0-9]|1[0-6])$ ]] || { echo "$p: sessions must be 0 to 16"; exit 2; }
  [ "$n" -gt 0 ] && PICK+=("$p=$n")
  [ "$n" -gt 0 ] && [ $ADD = 1 ] && [ "$(cur $p)" = 0 ] && NEW+=("$p")
  [ "$n" -gt 0 ] && ! command -v "$(bin $p)" >/dev/null && echo "  note: $p is not installed yet ($(bin $p) not on PATH)"
done
[ ${#PICK[@]} -gt 0 ] || { echo "Pick at least one tool."; exit 2; }

# 2. Build command and integration branch (first setup only).
BUILD=""; INTEG=integration
if [ $ADD = 0 ]; then
[ -f package.json ] && BUILD="npm test"; [ -f Cargo.toml ] && BUILD="cargo test"; [ -f go.mod ] && BUILD="go test ./..."
{ [ -f pyproject.toml ] || [ -f pytest.ini ]; } && BUILD="pytest"
if [ $ASK = 1 ]; then
  BUILD="$(ask "Build/test command run after every change [${BUILD:-none}]:" "$BUILD")"; [ "$BUILD" = none ] && BUILD=""
  INTEG="$(ask "Branch where finished work is merged [integration]:" integration)"
fi
if ! git rev-parse -q --verify "refs/heads/$INTEG" >/dev/null; then
  git branch "$INTEG" && echo "Created branch $INTEG from $(git rev-parse --abbrev-ref HEAD)."
fi
if git remote get-url origin >/dev/null 2>&1 && ! git ls-remote --exit-code -q origin "refs/heads/$INTEG" >/dev/null; then
  git push -q origin "$INTEG:refs/heads/$INTEG" && echo "Pushed $INTEG to origin."
fi
fi

# 3. config.json: new tools come from the example; "add" only grows what is there, so running jobs keep their slots.
node -e '
const fs = require("fs"); const [ex, add, build, integ, ...pick] = process.argv.slice(1);
const example = JSON.parse(fs.readFileSync(ex, "utf8"));
const c = add === "1" ? JSON.parse(fs.readFileSync("config.json", "utf8")) : example;
const engines = add === "1" ? c.engines : {};
const count = () => Object.values(engines).reduce((a, e) => a + (e.slots ? e.slots.length : e.sessions || 1), 0);
const before = count();
for (const p of pick) {
  const [n, k] = [p.split("=")[0], +p.split("=")[1]]; const e = engines[n];
  if (!e) { const t = example.engines[n]; delete t.slots; t.sessions = k; engines[n] = t; }
  else if (e.slots) { for (let i = e.slots.length + 1; e.slots.length < k; i++) if (!e.slots.includes(`${n}-${i}`)) e.slots.push(`${n}-${i}`); }
  else e.sessions = Math.max(e.sessions || 1, k);
}
c.engines = engines;
if (add !== "1") { c.build = build; c.integrationBranch = integ; }
if (count() < 2) c.independentReview = false; // a single session has to review its own work
else if (add === "1" && before < 2) c.independentReview = true;
fs.writeFileSync("config.json", JSON.stringify(c, null, 2) + "\n");
' "$HERE/../examples/config.example.json" "$ADD" "$BUILD" "$INTEG" "${PICK[@]}"
grep -qxF '.switchyard/' .gitignore 2>/dev/null || echo '.switchyard/' >> .gitignore
node "$HERE/orch.js" check >/dev/null
node -e 'const L=require(process.argv[1]);const c=L.loadConfig();const sl=L.slots(c);console.log("Your tools (one sign-in each; sessions run in parallel on that account and share its limit):");
for(const n of Object.keys(c.engines)){const k=Object.keys(sl).filter(x=>sl[x]===n);console.log(`  ${n.padEnd(12)} ${k.length} session${k.length>1?"s":" "}  ${k.join(" ")}`)}' "$HERE/lib.js"
if [ $ADD = 1 ]; then
  echo "Added. The next planning round uses the new slots; nothing needs a restart."
  if [ ${#NEW[@]} -gt 0 ]; then
    if [ $ASK = 1 ] && [[ "$(ask "Sign in to ${NEW[*]} now? [Y/n]" y)" =~ ^[Yy] ]]; then bash "$HERE/login.sh" login "${NEW[@]}"
    else echo "Next: sign in with   sy login ${NEW[*]}"; fi
  fi
  exit 0
fi
node "$HERE/orch.js" init >/dev/null && echo "State branch ready."
[ ${#PICK[@]} = 1 ] && echo "Note: with one tool, reviews come from the same model. A second tool gives a second point of view."

# 4. Sign in.
if [ $ASK = 1 ] && [[ "$(ask 'Sign in to each tool now? [Y/n]' y)" =~ ^[Yy] ]]; then bash "$HERE/login.sh"
else echo "Next: sign in with   sy login"; fi
echo "Then ask Claude: \"use switchyard\" and describe the work."
