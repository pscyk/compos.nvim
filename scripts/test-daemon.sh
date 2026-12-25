#!/bin/sh
# Run the full suite against a new local daemon, never a user socket.
set -eu
umask 077
test_file=${1:-}
case "$test_file" in
  ''|tests/workspace_events_daemon.lua|tests/catalog_daemon.lua|tests/live_example.lua|tests/live_daemon.lua|tests/app_edit_daemon.lua|tests/app_controls_daemon.lua|tests/app_lifetime_daemon.lua|scripts/benchmark-events.lua) ;;
  *) echo "Unknown daemon test" >&2; exit 2 ;;
esac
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
export COMPOS_TEST_DAEMON_PID="$pid"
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
if [ "$test_file" = tests/live_daemon.lua ] || [ "$test_file" = tests/app_edit_daemon.lua ] || [ "$test_file" = tests/app_controls_daemon.lua ]; then
  nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' \
    -c "lua local ok, err = xpcall(function() dofile('$test_file') end, debug.traceback) if not ok then print(err); vim.cmd('cquit 1') end" -c 'qa!'
elif [ -n "$test_file" ]; then
  nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' -l "$test_file"
else
  ./tests/run.sh
fi
