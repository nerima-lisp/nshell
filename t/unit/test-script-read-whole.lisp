(in-package #:nshell/test)

(describe "script whole reading"
  (it "reports an unclosed form before running earlier commands"
    (multiple-value-bind (status output errors logs)
        (%crash-cause-run-script (format nil "(echo FIRST)~%(echo broken~%"))
      (expect 2 :to-equal status)
      (expect "" :to-equal output)
      (expect 0 :to-equal logs)
      (expect (search "case.nsh:2:1: syntax error" errors) :to-be-truthy)
      (expect 1 :to-equal (count #\Newline errors))))
  (it "classifies a later call using an earlier definition"
    (dolist (name (list "p2-read-whole" "|p2-Mixed|"))
      (dolist (separator (list (format nil "~%") " "))
        (multiple-value-bind (status output errors logs)
            (%crash-cause-run-script
             (format nil "(defun ~a (x) x)~a(let ((< 3)) (progn (~a <) (format t \"~~a~~%\" <)))~%" name separator name))
          (expect 0 :to-equal status)
          (expect (format nil "3~%") :to-equal output)
          (expect (search "W_DEFUN_WORD_ARGS" errors) :to-be-truthy)
          (expect 0 :to-equal logs)))))
  (it "source reports a later syntax error without running earlier commands"
    (host-kit:with-temporary-directory (root)
      (let ((path (namestring (merge-pathnames "inner.nsh" root))))
        (with-open-file (stream path :direction :output)
          (format stream "(echo FIRST)~%(echo broken~%"))
        (multiple-value-bind (status output errors logs)
            (%crash-cause-run-script (format nil "(source \"~a\")~%" path))
          (expect 2 :to-equal status)
          (expect "" :to-equal output)
          (expect 0 :to-equal logs)
          (expect (search (format nil "~a:2:1: syntax error" path) errors) :to-be-truthy)
          (expect 1 :to-equal (count #\Newline errors))))))
  (it "uses a bare alias when checking a later command"
    (multiple-value-bind (status output errors logs)
        (%crash-cause-run-script
         (format nil "(echo FIRST)~%alias reverse echo~%(reverse <)~%"))
      (expect 2 :to-equal status)
      (expect "" :to-equal output)
      (expect 0 :to-equal logs)
      (expect (search "case.nsh:3:" errors) :to-be-truthy)))
  (it "checks again after a dynamic alias changes classification"
    (multiple-value-bind (status output errors logs)
        (%crash-cause-run-script
         (format nil "(progn (alias reverse echo))~%(reverse <)~%"))
      (expect 2 :to-equal status)
      (expect "" :to-equal output)
      (expect 0 :to-equal logs)
      (expect (search "case.nsh:2:11: syntax error" errors) :to-be-truthy)
      (expect 1 :to-equal (count #\Newline errors))))
  (it "reports a REPL error once with its location"
    (with-repl-test-state
      (let ((errors (with-output-to-string (*error-output*)
                      (nshell.presentation::%execute-command-line "(echo hi) )"))))
        (expect (search "<input>:1:11: syntax error" errors) :to-be-truthy)
        (expect 1 :to-equal (count #\Newline errors))))))
