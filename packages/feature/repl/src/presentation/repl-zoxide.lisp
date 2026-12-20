(in-package #:nshell.presentation)

(defun %zoxide-call (program arguments)
  (sync-exported-environment)
  (let ((nshell.infrastructure.acl::*redirected-stderr* *error-output*))
    (nshell.infrastructure.acl:run-external-capture
     (namestring program) arguments :max-output-chars 1048576)))

(defun %zoxide-cd-hook (old-directory new-directory)
  (declare (ignore old-directory))
  (let ((program (%repl-external-command-available-p "zoxide")))
    (when program
      (multiple-value-bind (output status truncated-p)
          (%zoxide-call program (list "add" new-directory))
        (declare (ignore output))
        (unless (and (zerop status) (not truncated-p))
          (error "zoxide add failed"))))))

(defun %zoxide-command (context arguments position)
  (declare (ignore position))
  (let ((program (%repl-external-command-available-p "zoxide")))
    (unless program
      (return-from %zoxide-command (values "zoxide is unavailable~%" 127)))
    (multiple-value-bind (output status truncated-p)
        (%zoxide-call program
                      (append '("query" "--")
                              (mapcar #'nshell.domain.parsing:evaluated-command-arg-value
                                      arguments)))
      (if (or (not (zerop status)) truncated-p (zerop (length output)))
          (values nil (if (zerop status) 1 status))
          (let ((target (if (char= (char output (1- (length output))) #\Newline)
                            (subseq output 0 (1- (length output)))
                            output)))
            (nshell.application::%builtin-cd context (list target)))))))

(defparameter *zoxide-command-binding*
  (nshell.application:make-shell-function-binding
   #'%zoxide-command '(&rest arguments) "z" nil nil))

(defun %zoxide-prompt-hook (directory status)
  (declare (ignore directory status))
  (let* ((registry (%repl-shell-function-registry))
         (binding (nshell.application:peek-shell-function registry "z"))
         (available (%repl-external-command-available-p "zoxide")))
    (cond
      ((and available (null binding))
       (nshell.application:register-shell-function registry "z" *zoxide-command-binding*))
      ((and (null available) (eq binding *zoxide-command-binding*))
       (remhash (nshell.application::%shell-function-canonical-key "z" nil)
                (nshell.application:shell-function-registry-global-table registry))))))
