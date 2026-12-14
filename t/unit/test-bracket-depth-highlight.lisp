(in-package #:nshell/test)

(defun bracket-spans (input &key cursor)
  (let ((scan (nshell.domain.parsing:scan-input
               input :reader-context :sexp
                     :cursor (or cursor (length input))
                     :head-classifier (lambda (head)
                                        (declare (ignore head))
                                        :host-form))))
    (nshell.presentation:highlight-line
     input :scan-result scan :cursor-position cursor)))

(defun bracket-role-at (spans position)
  (let ((span (find position spans
                    :key #'nshell.presentation:highlight-span-start)))
    (and span (nshell.presentation:highlight-span-role span))))

(describe "bracket-depth-highlight"
  (it "colours each nesting level and cycles after three"
    (let ((spans (bracket-spans "(a (b (c (d))))")))
      (expect (bracket-role-at spans 0) :to-be :bracket-1)
      (expect (bracket-role-at spans 3) :to-be :bracket-2)
      (expect (bracket-role-at spans 6) :to-be :bracket-3)
      (expect (bracket-role-at spans 9) :to-be :bracket-1)))

  (it "gives a closing parenthesis the colour of its opener"
    (let ((spans (bracket-spans "(a (b (c (d))))")))
      (expect (bracket-role-at spans 14) :to-be :bracket-1)
      (expect (bracket-role-at spans 13) :to-be :bracket-2)
      (expect (bracket-role-at spans 12) :to-be :bracket-3)
      (expect (bracket-role-at spans 11) :to-be :bracket-1)))

  (it "restarts the cycle for a sibling form"
    (let ((spans (bracket-spans "(a (b) (c))")))
      (expect (bracket-role-at spans 3) :to-be :bracket-2)
      (expect (bracket-role-at spans 7) :to-be :bracket-2)))

  (it "ignores parentheses inside strings"
    (let ((spans (bracket-spans "(a \"(\" (b))")))
      (expect (bracket-role-at spans 7) :to-be :bracket-2)))

  (it "keeps the error role for an unmatched opener"
    (let ((spans (bracket-spans "(a (b")))
      (expect (bracket-role-at spans 3) :to-be :error)))

  (it "lets the cursor pair win over the depth colour"
    (let ((spans (bracket-spans "(a (b))" :cursor 3)))
      (expect (bracket-role-at spans 3) :to-be :matching-delimiter)
      (expect (bracket-role-at spans 5) :to-be :matching-delimiter)
      (expect (bracket-role-at spans 0) :to-be :bracket-1)))

  (it "pairs the delimiters when the cursor just passed the closer"
    (let ((spans (bracket-spans "(a (b))" :cursor 6)))
      (expect (bracket-role-at spans 3) :to-be :matching-delimiter)
      (expect (bracket-role-at spans 5) :to-be :matching-delimiter))))
