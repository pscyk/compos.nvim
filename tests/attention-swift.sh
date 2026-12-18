#!/bin/sh
# Tests only the private state channel. No AppKit windows or fake user prompts.
set -eu
[ "$(uname -s)" = Darwin ] || exit 0
umask 077
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d /tmp/compos-attention.XXXXXXXX)
trap 'rm -r "$work"' EXIT
trap 'exit 1' HUP INT TERM
xcrun swiftc -O -warnings-as-errors "$root/lua/compos/support/attention.swift" -o "$work/indicator"
cd "$work"
./indicator --self-test
printf '%s\n' '{"questions":0,"permissions":0,"reviews":0,"revision":"none"}' > inbox
./indicator "$work/inbox"
[ "$(./indicator --launch "$work/inbox")" = started ]
reject() {
  if ./indicator "$1" 2>error; then
    echo "Accepted invalid inbox" >&2
    exit 1
  else
    [ "$?" -eq 2 ]
  fi
}
reject inbox
ln -s inbox linked
reject "$work/linked"
chmod 644 inbox
reject "$work/inbox"
chmod 600 inbox
printf '%s\n' '{"questions":-1,"permissions":0,"reviews":0,"revision":"invalid"}' > inbox
reject "$work/inbox"
printf '%s\n' '{"questions":0,"permissions":0,"reviews":0}' > inbox
reject "$work/inbox"
echo 'Inactive startup, malformed input, symlink and permissions checks passed'
