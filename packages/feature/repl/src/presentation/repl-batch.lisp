;;; Batch REPL execution
(in-package #:nshell.presentation)

(defvar *noninteractive-batch-p* nil
  "True when a batch run follows ux/U6 for machine callers: --json binds it,
and so does NSHELL_AGENT=1 for every batch entry point. Its children start
from +NONINTERACTIVE-CHILD-ENVIRONMENT+ with /dev/null as standard input, and
nshell's own output has no color. The interactive shell never reads it.")

(defun %noninteractive-child-environment (environment)
  (reduce (lambda (environment entry)
            (nshell.domain.environment:env-set environment (car entry) (cdr entry) t))
          nshell.feature.machine:+noninteractive-child-environment+
          :initial-value environment))

(defun %initialize-batch-state ()
  "Reset the global shell state for a non-interactive (batch or script) run."
  (setf *repl-filesystem* (nshell.infrastructure.acl:make-host-filesystem)
        *running* t
        *last-exit-code* 0
        *pipefail* nil
        *last-command-duration-ms* nil
        *last-command-output* nil
        *last-command-text* nil
        *history* (history-kit:make-history)
        *history-persistence-enabled-p* nil
        *failure-explain-available-p* nil
        *agent-session* nil
        *assistant-session-id* nil
        *assistant-pending-transcript* nil
        nshell.application:*agent-start-handler* nil
        nshell.application:*ai-reset-handler* nil
        ;; A script inspects and sets the same shell state an interactive
        ;; session does, so the handlers the builtins reach through are
        ;; installed here too.
        nshell.application:*theme-apply-handler* (function apply-repl-theme)
        nshell.application:*bind-table-handler* (function bind-dispatch-handler)
        nshell.application:*prompt-format-apply-handler* (function apply-prompt-format)
        nshell.application:*prompt-format-query-handler* (function current-prompt-format)
        nshell.application:*prompt-preview-handler* (function preview-prompt-format)
        *prompt-rendered-terminal-width* +default-terminal-width+
        *prompt-rendered-prompt-width* 0
        *interactive-terminal-installed-p* nil
        *config* (nshell.domain.configuration:default-config)
        *kb* (seed-repl-completion-knowledge-base
              (nshell.domain.completion:make-empty-knowledge-base))
        *environment* (nshell.application:seed-shell-status-environment
                       (nshell.domain.environment:inject-os-environment
                        (nshell.domain.environment:make-default-environment)
                        (nshell.infrastructure.acl:current-environment-entries)
                        (function nshell.infrastructure.acl:current-working-directory))))
  ;; Batch and -c never issue terminal probes, but explicit configuration and
  ;; the locale fallback still apply.
  (when *noninteractive-batch-p*
    (setf *environment* (%noninteractive-child-environment *environment*)
          nshell.infrastructure.acl:*detach-child-standard-input* t
          nshell.infrastructure.terminal:*terminal-color-depth* :none))
  (%apply-east-asian-ambiguous-width)
  (nshell.feature.assistant:reset-assistant-usage)
  (nshell.feature.assistant:reset-assistant-settings)
  (%reset-repl-state-tables))

;;; RUN-REPL-BATCH-OBSERVED binds this to a function of (KIND VALUE &rest
;;; DETAILS) so a caller learns why a run ended without parsing its stderr.
(defvar *batch-outcome-observer* nil)

(defun %observe-batch-outcome (kind value &rest details)
  (when *batch-outcome-observer*
    (apply *batch-outcome-observer* kind value details)))

(defun %run-batch-source-lines (lines)
  (let ((command-not-found-command nil)
        (json-output-p (not (null *batch-outcome-observer*)))
        (command-not-found-span nil))
    (call-with-crash-capture
     (lambda ()
        (multiple-value-bind (output code)
            (let ((nshell.infrastructure.acl:*command-not-found-hook*
                    (lambda (command) (setf command-not-found-command command command-not-found-span nshell.infrastructure.acl:*external-command-span*) (unless json-output-p (values (noninteractive-missing-command-message command command-not-found-span) t)))))
              (%with-repl-shell-context (context)
                (handler-case
                    (nshell.application:source-lines-to-stream context lines)
                  (nshell.domain.parsing:sexp-reader-error (condition)
                    (%observe-batch-outcome :reader-error condition)
                    (format *error-output* "~a~%"
                            (if *batch-outcome-observer* (format-sexpr-source-diagnostic-for-input condition (format nil "~{~a~^~%~}" lines)) (format nil "~{~a~^~%~}" (format-condition-diagnostic-lines condition (format nil "~{~a~^~%~}" lines) (terminal-width) nil nil))))
                    (values nil 2))
                  ((or nshell.application:sexp-evaluation-syntax-error
                       nshell.application:lisp-evaluation-error
                       nshell.application:command-macro-expansion-error)
                      (condition)
                    (%observe-batch-outcome :source-error condition)
                    (format *error-output* "~a~%"
                            (if *batch-outcome-observer* (format-sexpr-source-diagnostic-for-input condition (format nil "~{~a~^~%~}" lines)) (format nil "~{~a~^~%~}" (format-condition-diagnostic-lines condition (format nil "~{~a~^~%~}" lines) (terminal-width) nil nil))))
                    (values nil (%source-diagnostic-exit-code condition)))
                  (nshell.application:command-failed (condition)
                    (%observe-batch-outcome :command-failed condition)
                    (values
                     nil
                     (or
                      (nshell.application::command-failed-pipeline-status
                       condition)
                      (nshell.application:command-failed-status
                       condition)))))))
          (declare (ignore output))
          (setf *last-exit-code* (or code 0))
          (when command-not-found-command
            (%observe-batch-outcome :missing-command command-not-found-command
                                   command-not-found-span))
          (when (and json-output-p (= *last-exit-code* 127) command-not-found-command)
            (let ((corrections
                    (%repl-command-corrections command-not-found-command)))
              (when corrections
                (format *error-output* "nshell: did you mean: ~{~a~^, ~}?~%" corrections))))
          *last-exit-code*))
     (lambda (crash)
       (%observe-batch-outcome
        :crash
        (nshell.infrastructure.persistence:crash-record-condition crash)
        (%crash-in-user-code-p crash))
       (format *error-output* "nshell error: ~a~%"
               (if (%crash-storage-p crash) "storage exhausted" (%crash-message crash)))
       (%record-crash-log crash *error-output*)
       (setf *last-exit-code* 1)))))

(defun run-repl-batch (&key line script-args (errexit-p nil) (reset-state-p t))
  "Batch mode for stdin or the nshell-specific --command option.
SCRIPT-ARGS are exposed as $argv for --command. RESET-STATE-P false runs LINE
in the shell state the previous batch run left."
  (when reset-state-p
    (%initialize-batch-state))
  (let ((nshell.domain.expansion:*positional-args* script-args)
        (nshell.application:*errexit-p* errexit-p))
    (if line
        (%run-batch-source-lines (list line))
        (%run-batch-source-lines
         (nshell.application:collect-source-lines *standard-input*))))
  *last-exit-code*)

(defun run-repl-batch-observed (line observer &key script-args errexit-p
                                                   (reset-state-p t))
  "Run LINE as RUN-REPL-BATCH does and return its exit status. OBSERVER is
called with :MISSING-COMMAND, the last command name that was not found and its
source span (NIL when unknown),
:COMMAND-FAILED, :READER-ERROR or :SOURCE-ERROR (an evaluation syntax or
macro-expansion error) and the condition that ended the run, or :CRASH, the
condition and whether the user's own Lisp code signalled it."
  (let ((*batch-outcome-observer* observer))
    (run-repl-batch :line line :script-args script-args :errexit-p errexit-p
                    :reset-state-p reset-state-p)))
(defun run-repl-shell-command (command arguments
                              &key (load-config-p t) config-path)
  "Load the interactive startup configuration and delegate COMMAND to /bin/sh."
  (let ((*vi-mode-enabled* nil)
        (*standard-output* (make-broadcast-stream))
        (*error-output* (make-broadcast-stream)))
    (initialize-repl-state :load-config-p load-config-p
                           :config-path config-path
                           :history-p nil))
  (sync-exported-environment)
  (nshell.infrastructure.acl:run-shell-command
   command arguments (exported-environment-strings)))

(defun %read-repl-script-source-text (path)
  (with-open-file (stream (nshell.application::source-file-location path) :direction :input)
    (format nil "~{~a~^~%~}"
            (nshell.application:collect-source-lines stream))))

(defun %source-diagnostic-exit-code (condition)
  "The exit status the error-code table (L6 6.4) gives CONDITION's code, 1 when
the code has no fixed status."
  (let* ((entry (nshell.domain.error-codes:find-error-code
                 (nshell.domain.error-codes:condition-error-code condition)))
         (status (and entry (nshell.domain.error-codes:error-code-exit-code entry))))
    (if (integerp status) status 1)))

(defun %report-repl-script-source-diagnostic (condition path)
  ;; The condition can come from another file, such as an autoloaded
  ;; function file; locate it in the text of the file it names.
  (format *error-output* "~a~%"
          (format nil "~{~a~^~%~}" (format-condition-diagnostic-lines condition (%read-repl-script-source-text path) (terminal-width) path nil)))
  (setf *last-exit-code* (%source-diagnostic-exit-code condition)))

(deftype repl-script-diagnostic-condition ()
  "Source errors that RUN-REPL-SCRIPT reports with their location. They are
diagnostics of the script, not crashes, so no crash log is written for them."
  '(or nshell.domain.parsing:sexp-reader-error
       nshell.application:sexp-evaluation-syntax-error
       nshell.application:lisp-evaluation-error
       nshell.application:command-macro-expansion-error))

(defun run-repl-script (path &optional script-args)
  "Execute the script file at PATH (multiline blocks supported, via the same
block-aware reader as the source builtin). SCRIPT-ARGS are exposed to the
script as $argv. Returns the exit status of the last command, or 127 when
PATH does not exist."
  (unless (ignore-errors (sb-posix:stat path))
    (format *error-output* "nshell: ~a: no such file~%" path)
    (return-from run-repl-script (setf *last-exit-code* 127)))
  (%initialize-batch-state)
  (handler-case
      (call-with-crash-capture
       (lambda ()
         (let ((nshell.domain.expansion:*positional-args* script-args) (nshell.infrastructure.acl:*command-not-found-hook* (lambda (command) (values (noninteractive-missing-command-message command nshell.infrastructure.acl:*external-command-span* path) t))))
           (multiple-value-bind (output code)
               (%with-repl-shell-context (context)
                 (call-with-crash-capture
                  (lambda ()
                    (with-open-file (stream path :direction :input)
                      (nshell.application::note-source-file path)
                      (nshell.application:source-lines-to-stream
                       context
                       (nshell.application:collect-source-lines stream)
                       path)))
                  (lambda (crash)
                    (%record-crash-log crash *error-output*)
                    (values (format nil "source: ~a: ~a~%" path (%crash-message crash))
                            1))
                  :pass-through 'repl-script-diagnostic-condition))
             (when output (nshell.infrastructure.acl:write-string-with-raw-bytes output *standard-output*))
             (setf *last-exit-code* (or code 0)))))
       (lambda (crash)
         (format *error-output* "nshell: ~a~%" (%crash-message crash))
         (%record-crash-log crash *error-output*)
         (setf *last-exit-code* 1))
       :pass-through 'repl-script-diagnostic-condition)
    (nshell.domain.parsing:sexp-reader-error (condition)
      (%report-repl-script-source-diagnostic condition path))
    (nshell.application:sexp-evaluation-syntax-error (condition)
      (%report-repl-script-source-diagnostic condition path))
    (nshell.application:lisp-evaluation-error (condition)
      (%report-repl-script-source-diagnostic condition path))
    (nshell.application:command-macro-expansion-error (condition)
      (%report-repl-script-source-diagnostic condition path)))
  *last-exit-code*)
