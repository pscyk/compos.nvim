#!/bin/sh
# Load only this checkout in a new Neovim process, even with a site release
# on runtimepath and a plugin manager that resets that path at startup.
set -eu
COMPOS_PREVIEW_ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
export COMPOS_PREVIEW_ROOT
exec nvim --cmd 'let g:loaded_compos_nvim=1' -c 'lua dofile(vim.env.COMPOS_PREVIEW_ROOT.."/scripts/preview.lua")' "$@"
