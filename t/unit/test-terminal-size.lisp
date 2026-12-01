(in-package #:nshell/test)

(describe "terminal-width-tests"
  ;; Generated positive widths replace the 120-column examples for both entry points.
  (it "preserves positive widths"
    (flet ((preserves-width-p (width)
             (with-temporary-function
                 ((quote nshell.infrastructure.acl:get-terminal-size)
                  (lambda () (values 24 width)))
               (and (= width (nshell.presentation::%terminal-width-or-default width))
                    (= width (nshell.presentation::terminal-width))))))
      ;; Preserve the original width as a fixed input.
      (expect (preserves-width-p 120) :to-be-truthy)
      (check-property (:trials 50) ((width (gen-in-range 1 4096)))
        (preserves-width-p width))))

  ;; Generated negative widths replace the -1 example.
  (it "uses the fallback for negative widths"
    (flet ((fallback-p (width)
             (with-temporary-function
                 ((quote nshell.infrastructure.acl:get-terminal-size)
                  (lambda () (values 24 width)))
               (= 80 (nshell.presentation::terminal-width)))))
      ;; Preserve the original negative width as a fixed input.
      (expect (fallback-p -1) :to-be-truthy)
      (check-property (:trials 50) ((width (gen-in-range -4096 -1)))
        (fallback-p width))))

  ;; Retained: NIL is a non-numeric boundary outside the integer generators.
  (it "uses the fallback for a non-numeric width"
    (expect 80 :to-equal
            (nshell.presentation::%terminal-width-or-default nil)))

  ;; Retained: zero is the boundary between valid and invalid widths.
  (it "uses the fallback width for a zero size"
    (with-temporary-function
        ((quote nshell.infrastructure.acl:get-terminal-size)
         (lambda () (values 24 0)))
      (expect 80 :to-equal (nshell.presentation::terminal-width))))

  ;; Retained: a query error exercises the handler rather than a numeric input.
  (it "uses the fallback width when the size query fails"
    (with-temporary-function
        ((quote nshell.infrastructure.acl:get-terminal-size)
         (lambda () (error (quote simple-error) :format-control "no tty")))
      (expect 80 :to-equal (nshell.presentation::terminal-width)))))
