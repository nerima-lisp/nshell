#!/usr/bin/env bash
# Drive a real fish in tmux over the key sequences in t/unit/data/fish-vi-table.json.
#   scripts/fish-vi-table.sh check   [TABLE]  compare fish with the recorded expectations
#   scripts/fish-vi-table.sh record  [TABLE]  rewrite the expectations from fish
#   scripts/fish-vi-table.sh dump    TABLE OUT  write what fish did for every case to OUT,
#                                               with autosuggestion off
# fish gets its own HOME and XDG directories and a fake clipboard.
# All modes first check that every key in TABLE reaches a terminal program as the expected bytes.
# Requires fish 4.9.3, tmux and jq.
set -euo pipefail

mode="${1:-check}"
case "$mode" in
  check | record) ;;
  dump) [ -n "${3:-}" ] || { echo "dump needs a table and an output file" >&2; exit 2; } ;;
  *) echo "unknown mode: $mode (use check, record or dump)" >&2; exit 2 ;;
esac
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

mkdir -p "$work/bin" "$work/home" "$work/xdg/config" "$work/xdg/data" "$work/xdg/state" "$work/xdg/cache"
export HOME="$work/home" XDG_CONFIG_HOME="$work/xdg/config" XDG_DATA_HOME="$work/xdg/data" \
  XDG_STATE_HOME="$work/xdg/state" XDG_CACHE_HOME="$work/xdg/cache"
printf '#!/bin/sh\nexec cat >"%s"\n' "$work/clipboard" >"$work/bin/pbcopy"
printf '#!/bin/sh\nexec cat "%s" 2>/dev/null\n' "$work/clipboard" >"$work/bin/pbpaste"
chmod +x "$work/bin/pbcopy" "$work/bin/pbpaste"
export PATH="$work/bin:$PATH"
unset DISPLAY WAYLAND_DISPLAY

# A case started the way the others are must reach the fake clipboard, not the real one.
check_clipboard() {
  local sock="$prefix-clip" marker="fish-vi-table-$$" tries=0
  tmux -L "$sock" new-session -d -x 120 -y 30 -s t \
    "exec fish --no-config -c 'command -s pbcopy pbpaste >$work/clip.paths; printf %s $marker | pbcopy; pbpaste >$work/clip.read; touch $work/clip.done; sleep 5'"
  until [ -e "$work/clip.done" ]; do
    [ "$tries" -lt 100 ] || break
    sleep 0.1; tries=$((tries + 1))
  done
  tmux -L "$sock" kill-server 2>/dev/null || true
  [ "$(cat "$work/clip.paths" 2>/dev/null)" = "$(printf '%s\n%s' "$work/bin/pbcopy" "$work/bin/pbpaste")" ] &&
    [ "$(cat "$work/clip.read" 2>/dev/null)" = "$marker" ] &&
    [ "$(cat "$work/clipboard" 2>/dev/null)" = "$marker" ]
}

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

# Print the bytes a terminal program must read for a key token, in hex.
key_bytes() {
  local tok="$1"
  case "$tok" in
    Escape) printf 1b ;;
    Enter) printf 0d ;;
    BSpace) printf 7f ;;
    DC) printf 1b5b337e ;;
    Home) printf 1b5b317e ;;
    End) printf 1b5b347e ;;
    Up) printf 1b5b41 ;;
    Down) printf 1b5b42 ;;
    Right) printf 1b5b43 ;;
    Left) printf 1b5b44 ;;
    M-Up) printf 1b5b313b3341 ;;
    M-Down) printf 1b5b313b3342 ;;
    M-Right) printf 1b5b313b3343 ;;
    M-Left) printf 1b5b313b3344 ;;
    C-Right) printf 1b5b313b3543 ;;
    C-Left) printf 1b5b313b3544 ;;
    f11) printf 1b5b32337e ;;
    f12) printf 1b5b32347e ;;
    C-?) printf '%02x' "$(($(printf '%d' "'${tok#C-}") & 31))" ;;
    M-?) printf '1b%02x' "'${tok#M-}" ;;
    [A-Za-z]?*) return 1 ;;
    *) printf %s "$tok" | od -An -tx1 | tr -d ' \n' ;;
  esac
}

# Send every key the cases use to a program that saves its raw input, and compare the bytes.
check_keys() {
  local dir="$work/case-keys" sock="$prefix-keys" toks tok want got tries=0 size=0 seen=0 bad=0
  toks="$(jq -r '[.cases[].keys[], "Escape", "f11", "f12"] | unique[]' "$table")" || return 1
  mkdir "$dir"
  tmux -L "$sock" new-session -d -x 120 -y 30 -s t \
    "exec sh -c 'stty raw -iexten -echo && : >$dir/keys && exec cat >>$dir/keys'" || return 1
  until [ -e "$dir/keys" ]; do
    [ "$tries" -lt 100 ] || { echo "key check: the receiving program did not start" >&2; return 1; }
    sleep 0.1; tries=$((tries + 1))
  done
  while IFS= read -r tok; do
    seen=$((seen + 1))
    if ! want="$(key_bytes "$tok")"; then
      echo "KEY $tok: no expected bytes, add it to key_bytes" >&2
      bad=1
      continue
    fi
    send_key "$sock" "$tok"
    tries=0
    while :; do
      got="$(tail -c "+$((size + 1))" "$dir/keys" | od -An -tx1 | tr -d ' \n')"
      [ "${#got}" -lt "${#want}" ] && [ "$tries" -lt 100 ] || break
      sleep 0.1; tries=$((tries + 1))
    done
    size=$((size + ${#got} / 2))
    if [ "$got" != "$want" ]; then
      echo "KEY $tok: expected bytes $want, got ${got:-none}" >&2
      bad=1
    fi
  done <<<"$toks"
  stop_case "$sock" "$dir"
  [ "$bad" -eq 0 ] || return 1
  echo "all $seen kinds of key arrived as expected" >&2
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
  tmux -L "$sock" new-session -d -x 120 -y 30 -s t ${case_cwd:+-c "$case_cwd"} \
    "exec env FV_DIR=$dir XDG_DATA_HOME=$dir/data XDG_CONFIG_HOME=$dir/config fish --no-config $fish_args -C 'source $init'"
  tmux -L "$sock" display-message -p -t t '#{pane_pid}' >"$dir/pid"
  local tries=0
  until tmux -L "$sock" capture-pane -p -t t | grep -q "$prompt_pattern"; do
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
case_cwd=""
# The prompt is "[I] >" and capture-pane drops trailing blanks, so "> " waits
# out its limit on an empty line.  check and record keep that wait.
prompt_pattern='> '
# Generated cases must not depend on the files of the directory the caller is in.
if [ "$mode" = dump ]; then
  mkdir "$work/cwd"
  case_cwd="$work/cwd"
  prompt_pattern='\] >'
  export FV_NO_SUGGEST=1
fi
export work table init prefix case_cwd prompt_pattern

check_clipboard || { echo "the fake clipboard is not the one fish uses, no case was run" >&2; exit 1; }

check_keys || { echo "key check failed, no case was run" >&2; exit 1; }

count="$(jq '.cases | length' "$table")"
# record fills in only the cases that have no expectation yet; FISH_VI_ALL=1 redoes them all.
if [ "$mode" = record ] && [ -z "${FISH_VI_ALL:-}" ]; then
  todo="$(jq -r '.cases | to_entries[] | select(.value.buffer_after == null) | .key' "$table")"
else
  todo="$(seq 0 $((count - 1)))"
fi
[ -z "$todo" ] || printf '%s\n' $todo | xargs -P "$jobs" -I{} bash -c 'run_case {}'

if [ "$mode" = dump ]; then
  for idx in $todo; do cat "$work/case-$idx/result.json"; done | jq -s . >"$3"
  exit 0
fi

matches() {
  jq -e --slurpfile a "$work/case-$1/result.json" \
    ".cases[$1] | .buffer_after != null and .buffer_after == \$a[0].buffer_after and .cursor_after == \$a[0].cursor_after and .mode_after == \$a[0].mode_after" \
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
  for idx in $todo; do
    if ! jq -e 'has("buffer_after")' "$work/case-$idx/result.json" >/dev/null; then
      echo "NO RESULT $(jq -r ".cases[$idx].id" "$table"): $(cat "$work/case-$idx/result.json")" >&2
      fail=1
    fi
  done
  [ "$fail" -eq 0 ] || { echo "table left unchanged" >&2; exit 1; }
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
