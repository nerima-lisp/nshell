(in-package #:nshell.presentation)

(defun %reset-repl-state-tables ()
  (multiple-value-setq (*aliases*
                        *abbreviations*
                        *functions*
                        *function-sources*
                        *proc-registry*)
    (%make-repl-state-tables))
  (clrhash *completion-help-cache*)
  (values))
