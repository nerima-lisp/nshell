#!/usr/bin/env bash
# Drive a real fish in tmux over the key sequences in t/unit/data/fish-vi-table.json.
#   scripts/fish-vi-table.sh check   [TABLE]  compare fish with the recorded expectations
#   scripts/fish-vi-table.sh record  [TABLE]  rewrite the expectations from fish
# Requires fish 4.9.3, tmux and jq.
set -euo pipefail

mode="${1:-check}"
root="$(cd "$(dirname "$0")/.." && pwd)"
table="${2:-$root/t/unit/data/fish-vi-table.json}"
init="$root/scripts/fish-vi/init.fish"
want_version="$(jq -r .fish_version "$table")"
jobs="${FISH_VI_JOBS:-4}"

version="$(fish --version | awk '{print $NF}')"
if [ "$version" != "$want_version" ]; then
  echo "fish $version found, table is for $want_version" >&2
  exit 2
fi

work="$(mktemp -d)"
# Cases run in xargs subshells, so fix the socket prefix here.
prefix="fv-$$"

# fish can outlive its tmux server and spin on the closed pty, so stop it by PID.
stop_case() {
  local sock="$1" dir="$2" pid tries=0
  tmux -L "$sock" kill-server 2>/dev/null || true
  [ -s "$dir/pid" ] || return 0
  pid="$(cat "$dir/pid")"
  rm -f "$dir/pid"
  while ps -o command= -p "$pid" 2>/dev/null | grep -qF -- "$init"; do
    [ "$tries" -lt 10 ] || { kill -KILL "$pid" 2>/dev/null || true; break; }
    sleep 0.1; tries=$((tries + 1))
  done
}

cleanup() {
  local dir
  for dir in "$work"/case-*; do
    [ ! -d "$dir" ] || stop_case "$prefix-${dir##*/case-}" "$dir"
  done
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Send one key token: a single character is literal, a longer one is a tmux key name.
send_key() {
  local sock="$1" tok="$2" literal=()
  [ "${#tok}" -ne 1 ] || literal=(-l)
  # tmux reads a trailing ";" in an argument as a command separator and drops it.
  [[ $tok != *\; ]] || tok="${tok%;}\\;"
  tmux -L "$sock" send-keys -t t ${literal[@]+"${literal[@]}"} -- "$tok"
  # Longer than fish_escape_delay_ms (50), so ESC and the next key stay separate.
  sleep 0.12
}

run_case() {
  local idx="$1" dir="$work/case-$1" sock="$prefix-$1"
  mkdir -p "$dir"
  jq -j ".cases[$idx].buffer" "$table" >"$dir/buffer"
  jq -j ".cases[$idx].cursor" "$table" >"$dir/cursor"
  # A case with a "history" list (oldest first) runs against a seeded fish history file.
  local fish_args="--private"
  if [ "$(jq -r ".cases[$idx].history // empty | length" "$table")" != "" ]; then
    mkdir -p "$dir/data/fish" "$dir/config"
    jq -r ".cases[$idx].history | to_entries[] | \"- cmd: \(.value)\\n  when: \(1700000000 + .key + 1)\"" "$table" >"$dir/data/fish/fish_history"
    fish_args="-C 'set -g fish_history fish'"
  fi
  tmux -L "$sock" new-session -d -x 120 -y 30 -s t \
    "exec env FV_DIR=$dir XDG_DATA_HOME=$dir/data XDG_CONFIG_HOME=$dir/config fish --no-config $fish_args -C 'source $init'"
  tmux -L "$sock" display-message -p -t t '#{pane_pid}' >"$dir/pid"
  local tries=0
  until tmux -L "$sock" capture-pane -p -t t | grep -q '> '; do
    sleep 0.1; tries=$((tries + 1)); [ "$tries" -lt 100 ] || break
  done
  if [ "$(jq -r ".cases[$idx].mode" "$table")" = normal ]; then
    send_key "$sock" Escape
  fi
  send_key "$sock" f11
  while IFS= read -r tok; do send_key "$sock" "$tok"; done \
    < <(jq -r ".cases[$idx].keys[]" "$table")
  send_key "$sock" f12
  tries=0
  until [ -e "$dir/out.done" ]; do
    sleep 0.1; tries=$((tries + 1)); [ "$tries" -lt 50 ] || break
  done
  stop_case "$sock" "$dir"
  if [ -e "$dir/out.done" ]; then
    jq -n --rawfile b "$dir/out.buffer" --rawfile c "$dir/out.cursor" --rawfile m "$dir/out.mode" \
      '{buffer_after: ($b | rtrimstr("\n")), cursor_after: ($c | rtrimstr("\n") | tonumber),
        mode_after: ($m | rtrimstr("\n"))}' >"$dir/result.json"
  else
    echo '{"error":"no dump from fish"}' >"$dir/result.json"
  fi
}
export -f run_case send_key stop_case
export work table init prefix

count="$(jq '.cases | length' "$table")"
# record fills in only the cases that have no expectation yet; FISH_VI_ALL=1 redoes them all.
if [ "$mode" = record ] && [ -z "${FISH_VI_ALL:-}" ]; then
  todo="$(jq -r '.cases | to_entries[] | select(.value.buffer_after == null) | .key' "$table")"
else
  todo="$(seq 0 $((count - 1)))"
fi
[ -z "$todo" ] || printf '%s\n' $todo | xargs -P "$jobs" -I{} bash -c 'run_case {}'

matches() {
  jq -e --slurpfile a "$work/case-$1/result.json" \
    ".cases[$1] | .buffer_after == \$a[0].buffer_after and .cursor_after == \$a[0].cursor_after and .mode_after == \$a[0].mode_after" \
    "$table" >/dev/null
}

fail=0
if [ "$mode" = check ]; then
  for idx in $todo; do
    if ! matches "$idx"; then
      # A slow runner can drop a key; give the case one more run before reporting it.
      echo "RETRY $(jq -r ".cases[$idx].id" "$table")" >&2
      rm -rf "$work/case-$idx"
      run_case "$idx"
    fi
    if ! matches "$idx"; then
      id="$(jq -r ".cases[$idx].id" "$table")"
      echo "MISMATCH $id: fish gave $(cat "$work/case-$idx/result.json")" >&2
      fail=1
    fi
  done
fi

if [ "$mode" = record ]; then
  cp "$table" "$work/new.json"
  for idx in $todo; do
    jq --slurpfile a "$work/case-$idx/result.json" \
      ".cases[$idx] += \$a[0]" "$work/new.json" >"$work/new.tmp"
    mv "$work/new.tmp" "$work/new.json"
  done
  jq . "$work/new.json" >"$table"
  echo "recorded $(printf '%s\n' $todo | grep -c .) cases"
fi
if [ "$mode" = check ]; then
  echo "checked $count rows against fish $version" >&2
fi
exit "$fail"
