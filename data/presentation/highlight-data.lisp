;;; Highlight data tables: builtin names, operator token types, and the
;;; fallback (theme-less) ANSI role palette used by highlight.lisp.
(in-package #:nshell.presentation)

(defvar *builtin-commands*
  '("echo" "printf" "pwd" "cd" "exit" "fg" "bg" "jobs" "disown" "agent" "ai" "ai-provider"
    "set" "export" "unset" "alias" "abbr" "source" "exec"
    "true" "false" "test" "type" "which" "history" "help")
  "Commands built into nshell that get distinct highlighting.")

(defparameter +operator-token-types+
  '(:pipe :and :or :semicolon :ampersand :redirect))

(defparameter +fallback-highlight-ansi+
  '((:command . "~C[34m")
    (:builtin . "~C[34;1m")
    (:function . "~C[34;1m")
    (:keyword . "~C[35;1m")
    (:argument . "~C[37m")
    (:option . "~C[36m")
    (:operator . "~C[33m")
    (:error . "~C[31m")
    (:comment . "~C[2;37m")
    (:quote . "~C[33m")
    (:variable . "~C[32m")
    (:path . "~C[4m")
    (:bracket-1 . "~C[33m")
    (:bracket-2 . "~C[35m")
    (:bracket-3 . "~C[36m")
    (:normal . "~C[0m")))
