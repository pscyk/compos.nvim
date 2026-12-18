#!/bin/sh
# Mac companion for :ComposInbox. Run from a trusted clean checkout.
set -eu
umask 077
[ "$(uname -s)" = Darwin ] || { echo 'The menu bar indicator needs macOS.' >&2; exit 1; }
cd "$(dirname "$0")/.."
target=${COMPOS_HOME:-"$HOME/.compos"}/inbox
src=lua/compos/support
test ! -L "$target"
mkdir -p "$target"
test "$(stat -f %u "$target")" = "$(id -u)"
test "$(stat -f %Lp "$target")" = 700 || { echo 'Expected a private inbox directory' >&2; exit 1; }
staging=$(mktemp -d "$target/.build.XXXXXXXX")
trap 'rm -r "$staging"' EXIT
xcrun swiftc -O -warnings-as-errors "$src/attention.swift" -o "$staging/indicator"
"$staging/indicator" --self-test
cp "$src/alerts.scm" "$src/inbox.scm" "$staging/"
for file in indicator inbox.scm alerts.scm; do
  test ! -L "$target/$file"
  test ! -d "$target/$file"
  mv "$staging/$file" "$target/$file"
done
echo 'Load (load "inbox/alerts.scm") after the Compos packages in init.scm.'
