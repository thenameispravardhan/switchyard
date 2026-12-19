#!/usr/bin/env bash
# Sign in to every engine in config.json without remembering each CLI's commands.
#   login.sh [login [engine...]]   run each engine's (or just the named engines') own sign-in, then doctor
#   login.sh doctor     per engine: CLI installed? its keys set?
#   login.sh test       send one tiny prompt through each engine exactly as jobs run it: proves sign-in and the command
#   login.sh set VAR    save a key (typed hidden) to ~/.switchyard/.env, e.g. the token `claude setup-token` prints
#   login.sh export     copy each saved key to the clipboard, one at a time, to paste into the cloud environment
# Keys never go into the project or its worktrees; values are never printed.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$(git rev-parse --show-toplevel)" || exit 2
. "$HERE/keys.sh"
exec 3<&0; TTY=/dev/tty; (exec </dev/tty) 2>/dev/null || TTY=/dev/fd/3  # no /dev/tty from PowerShell: use our own stdin, not the loop's
# One line per engine: name, CLI, sign-in command, key names, its slots.
engines() { node -e 'const L=require(process.argv[1]);const c=L.loadConfig();const sl=L.slots(c);for(const[n,e]of Object.entries(c.engines))
  console.log([n,e.cmd.trim().split(/\s+/)[0],e.login||"",(e.env||[]).join(" "),Object.keys(sl).filter(x=>sl[x]===n).join(" ")].join("|"))' "$HERE/lib.js"; }
uses() { local k=($1); [ ${#k[@]} = 1 ] && echo "1 session: $1" || echo "one sign-in, shared by ${#k[@]} parallel sessions: $1"; }

doctor() {
  while IFS="|" read -r n bin login keys slots; do
    local ok="✓" why="signed in through its own CLI login"
    command -v "$bin" >/dev/null || { ok="✗"; why="$bin not installed"; }
    for k in $keys; do [ -n "${!k:-}" ] && why="key $k set" || { [ "$ok" = "✓" ] && why="key $k not set (fine locally if '$login' was run)"; }; done
    echo "$ok $n: $why  ($(uses "$slots"))"
  done < <(engines)
}

case "${1:-login}" in
  login)
    ONLY=" ${*:2} "
    while IFS="|" read -r n bin login keys slots; do
      [ "$ONLY" != "  " ] && [[ "$ONLY" != *" $n "* ]] && continue
      [ -z "$login" ] && { echo "== $n: no login command in config.json, skipped"; continue; }
      echo "== $n: $login   ($(uses "$slots"))"; bash -c "$login" <"$TTY"
      for k in $keys; do [ -z "${!k:-}" ] && echo "   If it printed a token for $k, save it with: login.sh set $k"; done
    done < <(engines)
    doctor ;;
  doctor) doctor ;;
  test)
    T="$(mktemp -d)"; git -C "$T" init -q; trap 'rm -rf "$T"' EXIT
    ecfg() { node -e 'const L=require(process.argv[1]);const e=L.loadConfig().engines[process.argv[2]];
      console.log(process.argv[3]==="cmd"?e.cmd.replace("{model}",e.model||"").replace("{effort}",e.effort||""):e.setup||"")' "$HERE/lib.js" "$1" "$2"; }
    FAIL=0; LIMITS="$(node -e 'console.log(require(process.argv[1]).loadConfig().limitPatterns.join("|"))' "$HERE/lib.js")"
    while IFS="|" read -r n bin login keys slots; do
      cmd="$(ecfg "$n" cmd)"; setup="$(ecfg "$n" setup)"; own "$keys"; t0=$(date +%s)
      out="$(cd "$T" && echo 'Reply with the word pong in capital letters and nothing else.' | timeout 300 env -i "${BASE[@]}" ${OWN[@]+"${OWN[@]}"} bash -c "${setup:+$setup && }$cmd" 2>&1)"; rc=$?
      if grep -q PONG <<<"$out"; then echo "✓ $n works ($(( $(date +%s) - t0 ))s)"
      elif tail -n 40 <<<"$out" | grep -Eqiw "$LIMITS"; then
        echo "⚠ $n is signed in but at its usage limit$(grep -oiE '(resets?|try again)[^.,"]{0,40}' <<<"$out" | head -1 | sed 's/^/: /'). Switchyard parks it until then."
      else FAIL=1; echo "✗ $n failed (exit $rc, $(( $(date +%s) - t0 ))s): $(tail -4 <<<"$out" | tr '\n' ' ' | cut -c1-400)"
        [ -n "$login" ] && echo "    sign in again: login.sh login $n"; fi
    done < <(engines)
    exit $FAIL ;;
  set)
    k="${2:?usage: login.sh set VAR}"; [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] || { echo "variable names: A-Z 0-9 _"; exit 2; }
    read -rsp "Paste $k (hidden): " val <"$TTY"; echo
    mkdir -p "$(dirname "$ENVF")"; touch "$ENVF"; chmod 600 "$ENVF"
    grep -v "^$k=" "$ENVF" > "$ENVF.tmp"; printf "%s=%q\n" "$k" "$val" >> "$ENVF.tmp"; mv "$ENVF.tmp" "$ENVF"; chmod 600 "$ENVF"
    echo "saved $k to $ENVF" ;;
  export)
    clip() { if command -v pbcopy >/dev/null; then pbcopy; elif command -v clip.exe >/dev/null; then clip.exe; elif command -v wl-copy >/dev/null; then wl-copy; else xclip -selection clipboard; fi; }
    while IFS="|" read -r n bin login keys slots; do for k in $keys; do
      [ -z "${!k:-}" ] && { echo "$k: not saved, skipped"; continue; }
      printf %s "${!k}" | clip && read -rp "Copied $k ($n). Paste it into the cloud environment as $k, then press Enter. " <"$TTY"
    done; done < <(engines)
    printf '' | clip; echo "clipboard cleared" ;;
  *) sed -n '2,7p' "$0"; exit 2 ;;
esac
