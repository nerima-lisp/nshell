(in-package #:nshell.presentation)

(defun %reap-background-jobs-for-command (cmd)
  (when (member cmd '("fg" "bg" "jobs" "disown" "exit" "kill")
                :test #'string=)
    (reap-background-jobs)))

(defun execute-command-node (ast)
  (let* ((expanded-ast (nshell.application:expand-command-alias-node
                        ast
                        *aliases*))
         (cmd (nshell.domain.parsing:command-node-command expanded-ast)))
    (%reap-background-jobs-for-command cmd)
    (%with-repl-shell-context (context)
      (nshell.application:execute-ast-in-context
       context
       expanded-ast))))
