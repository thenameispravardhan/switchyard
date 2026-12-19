# Sourced by drive.sh and login.sh.
# Keys come from the cloud environment, or locally from ~/.switchyard/.env (outside every worktree, so agents can't
# read it). An engine starts with a clean environment: OS basics (BASE) plus its own keys only (OWN, from `own`).
ENVF="${SWITCHYARD_ENV:-$HOME/.switchyard/.env}"
[ -f "$ENVF" ] && { set -a; eval "$(tr -d '\r' < "$ENVF")"; set +a; }
BASE=(); for v in PATH HOME USER LOGNAME LANG LC_ALL TERM SHELL TMPDIR TEMP TMP SYSTEMROOT WINDIR COMSPEC PATHEXT APPDATA LOCALAPPDATA USERPROFILE PROGRAMDATA HOMEDRIVE HOMEPATH; do
  if [ -n "${!v:-}" ]; then BASE+=("$v=${!v}"); fi; done
own() { OWN=(); for v in $1; do if [ -n "${!v:-}" ]; then OWN+=("$v=${!v}"); fi; done; }
