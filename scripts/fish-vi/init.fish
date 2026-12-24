# Driver config for scripts/fish-vi-table.sh. FV_DIR holds the case files.
set -g fish_greeting
function fish_prompt; echo -n '> '; end
set -g fish_escape_delay_ms 50
# dump mode: suggestions from PATH and files would depend on the machine.
set -q FV_NO_SUGGEST; and set -g fish_autosuggestion_enabled 0
function __fv_set
    commandline -r -- (string collect -N < $FV_DIR/buffer)
    commandline -C (cat $FV_DIR/cursor)
end
function __fv_dump
    # Raw output: commandline ends it with one newline, which the driver drops.
    commandline > $FV_DIR/out.buffer
    echo (commandline -C) > $FV_DIR/out.cursor
    echo $fish_bind_mode > $FV_DIR/out.mode
    touch $FV_DIR/out.done
end
fish_vi_key_bindings insert
for m in default insert visual replace replace_one operator f F t T
    bind -M $m f12 __fv_dump
    bind -M $m f11 __fv_set
end
