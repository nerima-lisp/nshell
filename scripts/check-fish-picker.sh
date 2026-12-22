#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT HUP INT TERM
cp "$root/docs/design/ux/Picker.tla" "$root/docs/design/ux/Picker.cfg" "$work/"
cd "$work"
tlc -workers 1 -config Picker.cfg Picker.tla
