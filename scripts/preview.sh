#!/bin/sh
# Load only this checkout in a new Neovim process, even with a site release
# on runtimepath and a plugin manager that resets that path at startup.
set -eu
COMPOS_PREVIEW_ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
export COMPOS_PREVIEW_ROOT

if [ -z "${COMPOS_HTML_PREVIEW:-}" ] && [ "$(uname -s)" = Darwin ]; then
  src="$COMPOS_PREVIEW_ROOT/lua/compos/support/html-preview.swift"
  cache_root=${XDG_CACHE_HOME:-"$HOME/.cache"}
  cache_dir="$cache_root/compos.nvim"
  cache_bin="$cache_dir/html-preview"
  if [ -f "$src" ] && [ ! -L "$cache_dir" ] && [ ! -L "$cache_bin" ] && command -v xcrun >/dev/null 2>&1; then
    if [ ! -x "$cache_bin" ] || [ "$src" -nt "$cache_bin" ]; then
      umask 077
      mkdir -p "$cache_dir"
      tmp_bin="$cache_bin.$$.tmp"
      if xcrun swiftc -O "$src" -o "$tmp_bin" >/dev/null 2>&1; then
        chmod 700 "$tmp_bin"
        mv -f "$tmp_bin" "$cache_bin"
      else
        rm -f "$tmp_bin"
      fi
    fi
    if [ -x "$cache_bin" ]; then
      COMPOS_HTML_PREVIEW="$cache_bin"
      export COMPOS_HTML_PREVIEW
    fi
  fi
fi

exec nvim --cmd 'let g:loaded_compos_nvim=1' -c 'lua dofile(vim.env.COMPOS_PREVIEW_ROOT.."/scripts/preview.lua")' "$@"
