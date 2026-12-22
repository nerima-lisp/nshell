#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT HUP INT TERM
cp "$root/docs/design/ux/Completion.tla" "$root/docs/design/ux/Completion.cfg" "$work/"
cd "$work"
tlc -workers 1 -config Completion.cfg Completion.tla
