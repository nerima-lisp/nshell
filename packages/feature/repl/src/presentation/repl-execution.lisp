(in-package #:nshell.presentation)
(progn
  (defun %repl-reader-context-for-source (source)
    (nshell.domain.parsing:submission-reader-context source))
  (defun %repl-input-scan-result (source cursor reader-context
                                     &key head-classifier)
    (let* ((context
             (and (null head-classifier)
                  (eq reader-context :sexp)
                  (%make-repl-shell-context)))
           (classifier
             (or head-classifier
                 (and context
                      (lambda (head-source)
                        (nshell.application:classify-sexp-head
                         context head-source))))))
      (nshell.domain.parsing:scan-input
       source
       :cursor cursor
       :reader-context reader-context
       :indent-width +editor-indent-width+
       :head-classifier classifier)))
  (defun %evaluate-repl-reader-submission (source reader-context)
  (multiple-value-bind (output status)
      (%execute-with-repl-shell-context
       (lambda (context)
         (let ((reader-results
                 (nshell.domain.parsing:read-submission
                  source
                  :reader-context reader-context)))
           (loop with last-status = 0
                 for reader-result in reader-results
                 do (multiple-value-bind (value result-status)
                        (call-with-command-failure-restarts
                         (lambda ()
                           (handler-case (nshell.application:evaluate-reader-result-with-diagnostics context reader-result) (nshell.application:command-argument-type-error (condition) (error (nshell.application::%command-argument-source-condition condition source nil nil))))))
                      (when (and value
                                 (eq :lisp (nshell.application:reader-result-form-kind
                                            context reader-result)))
                        (let ((*print-case* :downcase)
                              (*package* (find-package "NSHELL.USER")))
                          (unless (and *interactive-terminal-installed-p*
                                       (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
                                       (or (%render-record-value value (terminal-width)) (%render-record-value (list value) (terminal-width))))
                            (format t "⇒ ~s~%" value))))
                      (setf last-status result-status))
                 finally (return (values nil last-status))))))
    (declare (ignore output))
    status)))

(defun execute-ast (ast)
  (multiple-value-bind (output code)
      (cond
        ((nshell.domain.parsing:command-node-p ast)
         (execute-command-node ast))
        ((or (nshell.domain.parsing:sequence-node-p ast)
             (nshell.domain.parsing:pipeline-node-p ast)
             (nshell.domain.parsing:if-node-p ast)
             (nshell.domain.parsing:for-node-p ast)
             (nshell.domain.parsing:while-node-p ast)
             (nshell.domain.parsing:case-node-p ast)
             (nshell.domain.parsing:begin-end-node-p ast))
         (%with-repl-shell-context (context)
           (nshell.application:execute-ast-in-context context ast)))
        (t
         (format t "nshell: cannot execute~%")
         (values nil 1)))
    (setf *last-command-output* output)
    code))
