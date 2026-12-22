#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
result=$(z3 "$root/docs/design/ux/fish-prompt-layout.smt2")
if [ "$result" != unsat ]; then
  printf 'layout model: expected unsat, got %s\n' "$result" >&2
  exit 1
fi
printf '%s\n' "$result"
