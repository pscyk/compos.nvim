#!/bin/sh
# Run the full suite against a new local daemon, never a user socket.
set -eu
umask 077
repo=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
exe=$(command -v "${COMPOS_BIN:-compos}") || { echo "Compos executable required" >&2; exit 1; }
work=$(mktemp -d /tmp/compos-nvim-test.XXXXXXXX)
export COMPOS_HOME="$work/home" COMPOS_STATE_DIR="$work/state"
export XDG_STATE_HOME="$work/xdg" XDG_CACHE_HOME="$work/cache"
export COMPOS_NVIM_SOCKET="$COMPOS_STATE_DIR/sock"
unset COMPOS_CONF COMPOS_CACHE_DIR
export HOME="$work/user" COMPOS_DAEMON_REGISTRY="$work/registry.json"
mkdir "$HOME" "$COMPOS_HOME"
printf 'bind = 127.0.0.1\n' >"$COMPOS_HOME/daemon.conf"
set -- $(python3 - <<'PY'
import socket
with socket.socket() as a, socket.socket() as b:
    for sock in (a,b): sock.bind(('127.0.0.1',0))
    print(a.getsockname()[1], b.getsockname()[1])
PY
)
export COMPOS_PORT="$1" COMPOS_APP_PORT="$2"
cd "$work"
"$exe" --no-halt > "$work/daemon.log" 2>&1 &
pid=$!
cleanup() {
  kill -TERM "$pid" 2>/dev/null || :
  wait "$pid" 2>/dev/null || :
  if [ "${KEEP_COMPOS_TEST:-0}" = 1 ]; then
    echo "Test directory $work"
  else
    python3 - "$work" <<'PY'
import shutil,sys
from pathlib import Path
root=Path(sys.argv[1])
assert root.parent==Path('/tmp') and root.name.startswith('compos-nvim-test.') and not root.is_symlink()
shutil.rmtree(root)
PY
  fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
n=0
until [ -S "$COMPOS_NVIM_SOCKET" ]; do
  if ! kill -0 "$pid" 2>/dev/null || [ "$n" -gt 179 ]; then
    tail -20 "$work/daemon.log" >&2
    exit 1
  fi
  n=$((n+1))
  sleep 1
done
cd "$repo"
./tests/run.sh
