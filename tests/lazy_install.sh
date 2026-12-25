#!/bin/sh
# Exercise the actual lazy.nvim package loader offline, including its warm cache.
set -eu
LAZY_PATH=${LAZY_PATH:-${XDG_DATA_HOME:-"$HOME/.local/share"}/${NVIM_APPNAME:-nvim}/lazy/lazy.nvim}
if [ ! -f "$LAZY_PATH/lua/lazy/init.lua" ]; then
  echo 'Set LAZY_PATH to a checkout of folke/lazy.nvim.' >&2
  exit 1
fi
LAZY_PATH=$(cd "$LAZY_PATH" && pwd)
export LAZY_PATH
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" NVIM_APPNAME=nvim COMPOS_NVIM_SOCKET="$tmp/absent.sock"
export XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache" XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state"
dest="$XDG_DATA_HOME/nvim/lazy/compos.nvim"
mkdir -p "$dest/examples"
cp -R lua plugin doc lazy.lua "$dest/"
cp -R examples/operations-preview "$dest/examples/"
for mode in minimal opts keys; do
  nvim --headless -u NONE -i NONE -n -l tests/lazy_install.lua "$mode"
done
