(in-package #:nshell/test)

(describe "human danger confirmation"
  (it "requires two consecutive Enter presses for the same blocked input"
              (let ((nshell.presentation::*human-block-confirmation* nil))
                (with-temporary-functions
                    (((quote nshell.presentation::%human-danger-assessment)
                      (lambda (text)
                        (declare (ignore text))
                        (values :block "test rule"))))
                  (expect
                   (nshell.presentation::%human-block-confirmation-required-p
                    "echo panel-test")
                   :to-be-truthy)
                  (expect
                   (nshell.presentation::%human-block-confirmation-required-p
                    "echo panel-test")
                   :to-be-null)
                  (expect
                   (nshell.presentation::%human-block-confirmation-required-p
                    "echo panel-test")
                   :to-be-truthy))))
          (it "never requires another Enter for safe or confirm input"
              (dolist (level (list :safe :confirm))
                (let ((nshell.presentation::*human-block-confirmation* nil))
                  (with-temporary-functions
                      (((quote nshell.presentation::%human-danger-assessment)
                        (lambda (text)
                          (declare (ignore text))
                          (values level "test rule"))))
                    (expect
                     (nshell.presentation::%human-block-confirmation-required-p
                      "echo panel-test")
                     :to-be-null)))))
          (it "shows the classification and sanitizes the reason at narrow widths"
              (dolist (level (list :safe :confirm :block))
                (with-temporary-functions
                    (((quote nshell.presentation::%human-danger-assessment)
                      (lambda (text)
                        (declare (ignore text))
                        (values level (format nil "reason~cremote" #\Esc)))))
                  (let ((lines
                         (nshell.presentation::%human-danger-lines "echo panel-test" 12)))
                    (expect
                     (every
                      (lambda (line)
                        (<= (nshell.presentation::%string-visible-width line) 12))
                      lines)
                     :to-be-truthy)
                    (expect (search (string #\Esc) (format nil "~{~a~}" lines))
                            :to-be-null)
                    (expect
                     (search (string-downcase (symbol-name level))
                             (format nil "~{~a~}" lines))
                     :to-be-truthy)))))
          (it "does not reuse a confirmation for different input"
              (let ((nshell.presentation::*human-block-confirmation* nil))
                (with-temporary-functions
                    (((quote nshell.presentation::%human-danger-assessment)
                      (lambda (text)
                        (declare (ignore text))
                        (values :block "rule"))))
                  (expect
                   (nshell.presentation::%human-block-confirmation-required-p
                    "echo first")
                   :to-be-truthy)
                  (expect
                   (nshell.presentation::%human-block-confirmation-required-p
                    "echo second")
                   :to-be-truthy)
                  (expect
                   (nshell.presentation::%human-block-confirmation-required-p
                    "echo second")
                   :to-be-null))))
          (it "executes blocked typed input only after the second Enter"
              (nshell/test::with-repl-test-state
                  (let ((nshell.presentation::*human-block-confirmation* nil)
                        (executions 0)
                        (text "echo panel-test"))
                    (setf nshell.presentation::*input-state* (nshell.presentation::copy-input-state-with
               (nshell.presentation::make-repl-input-state) :buffer text))
                    (with-temporary-functions
                        (((quote nshell.presentation::%human-danger-assessment)
                          (lambda (input)
                            (declare (ignore input))
                            (values :block "rule")))
                         ((quote nshell.presentation::%execute-new-reader-command-line)
                          (lambda (input)
                            (declare (ignore input))
                            (incf executions))))
                      (nshell.presentation::%execute-command-line text)
                      (expect 0 :to-equal executions)
                      (nshell.presentation::%execute-command-line text)
                      (expect 1 :to-equal executions)))))
          (it "caches an unchanged input and rechecks a changed input"
              (let ((nshell.presentation::*human-danger-cache* nil)
                    (calls 0))
                (with-temporary-functions
                    (((quote nshell.presentation::%assistant-proposal-assessment)
                      (lambda (text)
                        (declare (ignore text))
                        (incf calls)
                        (values :parse-error nil "incomplete"))))
                  (expect (nshell.presentation::%human-danger-assessment "(")
                          :to-be-null)
                  (expect (nshell.presentation::%human-danger-assessment "(")
                          :to-be-null)
                  (expect 1 :to-equal calls)
                  (expect (nshell.presentation::%human-danger-assessment "((")
                          :to-be-null)
                  (expect 2 :to-equal calls))))
  (it "uses the existing classifier for typed commands"
    (with-repl-test-state
      (let ((nshell.presentation::*human-danger-cache* nil))
        (expect :safe :to-be
                (nshell.presentation::%human-danger-assessment "echo panel-test"))
        (expect :confirm :to-be
                (nshell.presentation::%human-danger-assessment "git push --force"))
        (expect (nshell.presentation::%human-danger-assessment "(") :to-be-null))))
  (it "reassesses the input at Enter instead of using the display cache"
    (let ((nshell.presentation::*human-danger-cache*
            (list "echo panel-test" :safe nil))
          (nshell.presentation::*human-block-confirmation* nil)
          (cache-seen :unset))
      (with-temporary-functions
          (((quote nshell.presentation::%human-danger-assessment)
            (lambda (text)
              (declare (ignore text))
              (setf cache-seen nshell.presentation::*human-danger-cache*)
              (values :block "rule"))))
        (expect
         (nshell.presentation::%human-block-confirmation-required-p
          "echo panel-test")
         :to-be-truthy)
        (expect cache-seen :to-be-null)))))
