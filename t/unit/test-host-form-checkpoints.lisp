(in-package #:nshell/test)

(describe "host-form-binding-tests"
  (it "a compiled form reads a list or a symbol bound outside it"
    (dolist (case '(("(let ((l (list 1 2))) (unwind-protect (length l)))" 2)
                    ("(let ((l (list 'car 1))) (unwind-protect (first l)))" car)
                    ("(let ((s 'car)) (unwind-protect s))" car)))
      (destructuring-bind (source value) case
        (expect (list source value)
                :to-equal
                (list source (%query-evaluate (make-test-shell-context) source)))))))
