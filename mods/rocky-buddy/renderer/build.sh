#!/bin/bash
# Builds the renderer into the path given as $1. Needs only the Swift compiler, no network.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: build.sh <output path>" >&2
  exit 64
fi
# Apple's own tools, whatever comes first in the caller's PATH. Nobody else needs to read the program.
PATH=/usr/bin:/bin
umask 077
here="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
# Builds beside the target and swaps it in when it is complete: a helper that starts meanwhile finds either the
# old program or the new one.
new="$1.new.$$"
trap 'rm -f -- "$new"' EXIT
swiftc -O -whole-module-optimization "$here"/*.swift -o "$new"
mv -f -- "$new" "$1"
