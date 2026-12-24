#!/bin/sh
# Optional lazy.nvim build hook for the macOS WebKit renderer.
set -eu
if [ "$(uname -s)" != Darwin ] || ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
  echo 'Skipping WebKit preview. It requires macOS and the Swift developer tools.'
  exit 0
fi
cd "${1:-$(dirname "$0")/../lua/compos/support}"
xcrun swiftc -O html-preview.swift -o html-preview
