#!/bin/sh
# Read-only copy from an existing clean checkout. Link only the files owned by
# this client, so Lazy.nvim's reset of packpath cannot hide the plugin.
set -eu
umask 077
cd "$(dirname "$0")/.."
if [ -n "$(git status --porcelain)" ]; then
  echo 'Install from a clean release checkout.' >&2
  exit 1
fi
sha=$(git rev-parse HEAD)
share=${XDG_DATA_HOME:-"$HOME/.local/share"}
base="$share/compos.nvim"
site="$share/${NVIM_APPNAME:-nvim}/site"
bin=${COMPOS_NVIM_BIN:-"$HOME/.local/bin"}
dest="$base/releases/$sha"
mkdir -p "$site/lua" "$site/plugin" "$bin" "$base/releases"
check_target() {
  if [ -L "$1" ]; then
    [ "$(readlink "$1")" = "$base/current/$2" ] && return 0
  elif [ ! -e "$1" ]; then
    return 0
  fi
  printf 'Existing entry is not managed by this installer: %s\n' "$1" >&2
  exit 1
}
check_target "$site/lua/compos" lua/compos
check_target "$site/plugin/compos.lua" plugin/compos.lua
check_target "$bin/compos-nvim" bin/compos-nvim
if [ ! -d "$dest" ]; then
  tmp=$(mktemp -d "$base/releases/.install.XXXXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  cp -R lua plugin bin docs README.md "$tmp/"
  # Never ship a local build or symlink copied from the source directory.
  rm -f "$tmp/lua/compos/support/html-preview"
  if [ "$(uname -s)" = Darwin ] && xcode-select -p >/dev/null 2>&1; then
    xcrun swiftc -O "$tmp/lua/compos/support/html-preview.swift" -o "$tmp/lua/compos/support/html-preview"
  fi
  mv "$tmp" "$dest"
  trap - EXIT
fi
python3 - "$base" "$dest" <<'PY'
import os,sys
from pathlib import Path
base,release=map(Path, sys.argv[1:])
current=base/'current'
if current.is_symlink():
    if current.resolve().parent != (base/'releases').resolve():
        sys.exit('Refusing to replace an unrelated symlink')
elif current.exists():
    sys.exit('Refusing to replace a non-symlink installation')
link=base/('.current.'+str(os.getpid()))
link.symlink_to(release)
os.replace(link,current)
PY
link_target() {
  [ -L "$1" ] || ln -s "$base/current/$2" "$1"
}
link_target "$site/lua/compos" lua/compos
link_target "$site/plugin/compos.lua" plugin/compos.lua
link_target "$bin/compos-nvim" bin/compos-nvim
printf 'Installed compos.nvim %s\n' "$sha"
