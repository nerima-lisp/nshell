(in-package #:nshell.presentation)

(defvar *repl-shell-function-registry-owner* nil)
  (defvar *repl-shell-function-registry* nil)
  (defvar *repl-migration-warning-state* nil)
  (defun %repl-shell-function-registry ()
    (unless (eq *repl-shell-function-registry-owner* *functions*)
      (setf *repl-shell-function-registry-owner* *functions*
            *repl-shell-function-registry*
            (nshell.application:make-shell-function-registry)
            *repl-migration-warning-state*
            (cons (sb-thread:make-mutex :name "migration warnings")
                  (make-hash-table :test (function equal)))))
    *repl-shell-function-registry*)
  (defun %make-repl-shell-context ()
    (let* ((registry (%repl-shell-function-registry))
           (context
             (nshell.application:make-shell-context
              :history *history*
              :config *config*
              :knowledge-base *kb*
              :environment (ensure-environment)
              :filesystem *repl-filesystem*
              :job-monitor nshell.application:*job-monitor*
              :alias-table *aliases*
              :abbreviation-table *abbreviations*
              :function-table *functions*
              :function-source-table *function-sources*
              :shell-function-registry registry
              :execution-strategy :os-pipes
              :running *running*
              :pipefail-p *pipefail*
              :last-exit-code *last-exit-code*
              :input-state *input-state*
              :process-registry *proc-registry*
              :migration-warning-state *repl-migration-warning-state*)))
      (setf (nshell.application:shell-function-registry-lookup-miss-hook
             registry)
            (lambda (ignored-registry canonical-key)
              (declare (ignore ignored-registry))
              (funcall
               (symbol-function
                (find-symbol "%AUTOLOAD-SHELL-FUNCTION-FROM-DIRECTORY"
                             "NSHELL.APPLICATION"))
               context canonical-key)))
      context))

(defun %repl-external-command-available-p (command)
  (multiple-value-bind (kind path)
      (nshell.application:resolve-command-path
       (%make-repl-shell-context) command)
    (and (eq kind :path) path)))

(defun %sync-repl-shell-context (context code)
  (setf *environment* (nshell.application:shell-context-environment context)
        *aliases* (nshell.application:shell-context-alias-table context)
        *abbreviations* (nshell.application:shell-context-abbreviation-table context)
        *functions* (nshell.application:shell-context-function-table context)
        *function-sources* (nshell.application:shell-context-function-source-table context)
        *running* (nshell.application:shell-context-running context)
        *pipefail* (nshell.application:shell-context-pipefail-p context)
        *last-exit-code* code
        *input-state* (nshell.application:shell-context-input-state context))
  code)

(defun %call-with-cooked-terminal (thunk)
  (when (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
    (nshell.infrastructure.terminal:ansi-disable-sgr-mouse)
    (nshell.infrastructure.terminal:ansi-disable-bracketed-paste)
    (nshell.infrastructure.terminal:ansi-disable-focus-reporting)
    (finish-output))
  (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t)
  (unwind-protect (funcall thunk)
    (nshell.infrastructure.terminal:restore-terminal-mode
     0 :preserve-snapshot-p t)
    (nshell.infrastructure.terminal:enable-raw-mode)
    (when (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
      (nshell.infrastructure.terminal:ansi-enable-bracketed-paste)
      (nshell.infrastructure.terminal:ansi-enable-focus-reporting)
      (nshell.infrastructure.terminal:ansi-disable-sgr-mouse)
      (finish-output))))

(defun %execute-with-repl-shell-context (thunk)
  (let ((context (%make-repl-shell-context))
        (nshell.application:*foreground-terminal-runner*
          (and *interactive-terminal-installed-p*
               (interactive-stream-p *standard-input*)
               (interactive-stream-p *standard-output*)
               #'%call-with-cooked-terminal)))
    (multiple-value-bind (output code)
        (funcall thunk context)
      (%sync-repl-shell-context context (or code 0))
      (when output
        (nshell.infrastructure.acl:write-string-with-raw-bytes output *standard-output*))
      (values output (or code 0)))))

(defmacro %with-repl-shell-context ((context) &body body)
  `(%execute-with-repl-shell-context
    (lambda (,context)
      ,@body)))
