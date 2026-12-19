#!/usr/bin/env bash
# Sign in to every engine in config.json without remembering each CLI's commands.
#   login.sh [login [engine...]]   run each engine's (or just the named engines') own sign-in, then doctor
#   login.sh doctor     per engine: CLI installed? its keys set?
#   login.sh set VAR    save a key (typed hidden) to ~/.switchyard/.env, e.g. the token `claude setup-token` prints
#   login.sh export     copy each saved key to the clipboard, one at a time, to paste into the cloud environment
# Keys never go into the project or its worktrees; values are never printed.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$(git rev-parse --show-toplevel)" || exit 2
ENVF="${SWITCHYARD_ENV:-$HOME/.switchyard/.env}"
[ -f "$ENVF" ] && { set -a; eval "$(tr -d '\r' < "$ENVF")"; set +a; }
# One line per engine: name, CLI, sign-in command, key names.
engines() { node -e 'const L=require(process.argv[1]);const c=L.loadConfig();for(const[n,e]of Object.entries(c.engines))
  console.log([n,e.cmd.trim().split(/\s+/)[0],e.login||"",(e.env||[]).join(" ")].join("\t"))' "$HERE/lib.js"; }

doctor() {
  while IFS=$'\t' read -r n bin login keys; do
    local ok="✓" why="signed in through its own CLI login"
    command -v "$bin" >/dev/null || { ok="✗"; why="$bin not installed"; }
    for k in $keys; do [ -n "${!k:-}" ] && why="key $k set" || { [ "$ok" = "✓" ] && why="key $k not set (fine locally if '$login' was run)"; }; done
    echo "$ok $n: $why"
  done < <(engines)
}

case "${1:-login}" in
  login)
    ONLY=" ${*:2} "
    while IFS=$'\t' read -r n bin login keys; do
      [ "$ONLY" != "  " ] && [[ "$ONLY" != *" $n "* ]] && continue
      [ -z "$login" ] && { echo "== $n: no login command in config.json, skipped"; continue; }
      echo "== $n: $login"; bash -c "$login" </dev/tty
      for k in $keys; do [ -z "${!k:-}" ] && echo "   If it printed a token for $k, save it with: login.sh set $k"; done
    done < <(engines)
    doctor ;;
  doctor) doctor ;;
  set)
    k="${2:?usage: login.sh set VAR}"; [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] || { echo "variable names: A-Z 0-9 _"; exit 2; }
    read -rsp "Paste $k (hidden): " val; echo
    mkdir -p "$(dirname "$ENVF")"; touch "$ENVF"; chmod 600 "$ENVF"
    grep -v "^$k=" "$ENVF" > "$ENVF.tmp"; printf "%s=%q\n" "$k" "$val" >> "$ENVF.tmp"; mv "$ENVF.tmp" "$ENVF"; chmod 600 "$ENVF"
    echo "saved $k to $ENVF" ;;
  export)
    clip() { if command -v pbcopy >/dev/null; then pbcopy; elif command -v clip.exe >/dev/null; then clip.exe; elif command -v wl-copy >/dev/null; then wl-copy; else xclip -selection clipboard; fi; }
    while IFS=$'\t' read -r n bin login keys; do for k in $keys; do
      [ -z "${!k:-}" ] && { echo "$k: not saved, skipped"; continue; }
      printf %s "${!k}" | clip && read -rp "Copied $k ($n). Paste it into the cloud environment as $k, then press Enter. " </dev/tty
    done; done < <(engines)
    printf '' | clip; echo "clipboard cleared" ;;
  *) sed -n '2,7p' "$0"; exit 2 ;;
esac
