(in-package #:nshell.presentation)

(defun %reset-repl-state-tables ()
  (multiple-value-setq (*aliases*
                        *abbreviations*
                        *function-registry*
                        *migration-warning-state*
                        *proc-registry*)
    (%make-repl-state-tables))
  (clrhash *completion-help-cache*)
  (values))
