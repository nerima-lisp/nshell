(in-package #:nshell.presentation)

(defun %nix-index-command-not-found-hook (command)
  (let ((program (%repl-external-command-available-p "command-not-found")))
    (when program
      (sync-exported-environment)
      (let ((nshell.infrastructure.acl::*redirected-stderr* *error-output*))
        (multiple-value-bind (output status truncated-p)
            (nshell.infrastructure.acl:run-external-capture
             (namestring program) (list command) :max-output-chars 1048576)
          (declare (ignore status))
          (write-string output *error-output*)
          (when truncated-p
            (error "command-not-found output exceeded the output limit")))))))
