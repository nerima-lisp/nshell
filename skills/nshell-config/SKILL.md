---
name: nshell-config
description: Define nshell commands, interactive hooks, and key bindings in shell configuration.
---

# Configuring nshell

For a home-manager configuration, place function definitions under `home-manager/shell/nshell/functions/` and arrange for them to be installed in the nshell configuration's `functions/` directory. The function autoloader looks for a matching lowercase name with the `.nsh` extension. In interactive, `--command`, and script execution, `--safe` disables autoloading and user configuration. It has no effect on `--mcp` or `--serve`. Interactive startup reads `init.lisp` from the nshell configuration directory; batch commands do not load it.

The example below defines a command, registers an interactive pre-execution hook, binds Ctrl-O to the command, and calls the command. Put the definition in the matching function file and the hook and binding in interactive startup configuration. The final call is only for checking the example.

```nshell
(defcmd greet () (echo hello))
(nshell.application:register-shell-hook :PREEXEC (lambda (text) (format t "Running: ~a~%" text)))
(bind ctrl-o greet)
(greet)
```

`defcmd` receives shell command arguments. Hook keywords in S-expression source are uppercase; `:PREEXEC` receives the command text. Other hooks include `:POSTEXEC`, `:PROMPT`, `:CD`, and `:COMMAND-NOT-FOUND`. Hooks run in registration order, and a failing hook does not end the session.

`bind` accepts a key and either an editor action or a command line. A known editor action takes precedence; use its `--command` option when a command has the same name as an action. Binding changes apply to the interactive editor, so configure them at startup. Test the binding in the target terminal, including its modifier-key settings.
