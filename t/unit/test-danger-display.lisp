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
                    (expect (null lines) :to-be (eq level :safe))
                    (expect
                     (every
                      (lambda (line)
                        (<= (nshell.infrastructure.terminal:string-display-width line) 12))
                      lines)
                     :to-be-truthy)
                    (expect (search (string #\Esc) (format nil "~{~a~}" lines))
                            :to-be-null)
                    (expect
                     (not (null (search (string-downcase (symbol-name level))
                                        (format nil "~{~a~}" lines))))
                     :to-be (not (eq level :safe)))))))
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
                         ((quote nshell.presentation::%execute-complete-command)
                          (lambda (ast input &optional evaluator)
                            (declare (ignore ast input evaluator))
                            (incf executions))))
                      (nshell.presentation::%execute-command-line text)
                      (expect 0 :to-equal executions)
                      (nshell.presentation::%execute-command-line text)
                      (expect 1 :to-equal executions)))))
          (it "clears the danger display before command output"
    (nshell/test::with-repl-test-state
      (let ((nshell.presentation::*transient-panel-rendered-lines* 2)
            (nshell.presentation::*completion-rendered-lines* 1)
            (observed nil))
        (with-output-to-string (*standard-output*)
          (nshell.presentation::%execute-complete-command
           nil "echo output"
           (lambda ()
             (setf observed
                   (list nshell.presentation::*transient-panel-rendered-lines*
                         nshell.presentation::*completion-rendered-lines*))
             0)))
        (expect (list 0 0) :to-equal observed))))
  (it "confirms expanded history commands before execution"
    (let ((blocked (format nil "~a ~a ~a" "rm" "-rf" "/")))
      (dolist (case (list (list "!!" blocked)
                          (list "!rm" blocked)
                          (list (format nil "~a ~a !$" "rm" "-rf") "ls /")))
        (with-repl-test-state
          (let ((input (first case))
                (executed nil))
            (history-kit:history-add nshell.presentation::*history* (second case))
            (setf nshell.presentation::*input-state*
                  (nshell.presentation::make-repl-input-state :buffer input))
            (with-temporary-functions
                (((quote nshell.presentation::%execute-complete-command)
                  (lambda (ast text &optional evaluator)
                    (declare (ignore ast evaluator))
                    (push text executed))))
              (nshell.presentation::%execute-command-line input)
              (expect executed :to-be-null)
              (expect blocked :to-equal
                      (car nshell.presentation::*human-block-confirmation*))
              (multiple-value-bind (lines level)
                  (nshell.presentation::%human-danger-lines input 80)
                (expect :block :to-be level)
                (expect (search "もう一度 Enter" (format nil "~{~a~}" lines))
                        :to-be-truthy))
              (nshell.presentation::%execute-command-line input)
              (expect (list blocked) :to-equal executed)))))))
  (it "requires another confirmation when history expansion changes"
    (with-repl-test-state
      (let ((first-command (format nil "~a ~a ~a" "rm" "-rf" "/"))
            (second-command (format nil "~a  ~a ~a" "rm" "-rf" "/"))
            (executed nil))
        (history-kit:history-add nshell.presentation::*history* first-command)
        (setf nshell.presentation::*input-state*
              (nshell.presentation::make-repl-input-state :buffer "!!"))
        (with-temporary-functions
            (((quote nshell.presentation::%execute-complete-command)
              (lambda (ast text &optional evaluator)
                (declare (ignore ast evaluator))
                (push text executed))))
          (nshell.presentation::%execute-command-line "!!")
          (history-kit:history-add nshell.presentation::*history* second-command)
          (nshell.presentation::%execute-command-line "!!")
          (expect executed :to-be-null)
          (expect second-command :to-equal
                  (car nshell.presentation::*human-block-confirmation*))
          (nshell.presentation::%execute-command-line "!!")
          (expect (list second-command) :to-equal executed)))))
  (it "classifies the interactive child probe before execution"
    (nshell/test::with-repl-test-state
      (multiple-value-bind (status result)
          (nshell.presentation::%assistant-proposal-assessment
           "sh -c 'test -t 0 && test -t 1 && test -t 2 || exit 91; printf \"tty-%s>\" read-ready; IFS= read -r value || exit 92; printf \"tty-input:<%s>\\n\" \"$value\"; printf \"tty-%s\\n\" stderr-ok >&2'")
        (expect :classified :to-be status)
        (expect :block :to-be
                (nshell.feature.assistant:assistant-safety-result-classification result))
        (expect "classify/unparsable" :to-equal
                (nshell.feature.assistant:assistant-safety-result-rule-name result)))))
          (it "caches an unchanged input and rechecks a changed input"
              (let ((nshell.presentation::*human-danger-cache* nil)
                    (calls 0))
                (with-temporary-functions
                    (((quote nshell.presentation::%human-display-assessment)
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
        (expect cache-seen :to-be-null))))
  (it "classifies typed input without the filesystem-aware resolver"
    (with-repl-test-state
      (let ((nshell.presentation::*human-danger-cache* nil))
        (with-temporary-functions
            (((quote nshell.application:assistant-command-resolver)
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (error "filesystem-aware resolver called"))))
          (expect :safe :to-be
                  (nshell.presentation::%human-danger-assessment "echo panel-test"))))))
  (it "rechecks the actual classification on every Enter"
    (with-repl-test-state
      (let ((nshell.presentation::*human-danger-cache* nil)
            (nshell.presentation::*human-block-confirmation* nil)
            (final-calls 0))
        (with-temporary-functions
            (((quote nshell.presentation::%human-display-assessment)
              (lambda (text)
                (declare (ignore text))
                (values :classified
                        (nshell.feature.assistant::make-assistant-safety-result
                         :classification :safe)
                        nil)))
             ((quote nshell.presentation::%assistant-proposal-assessment)
              (lambda (text)
                (declare (ignore text))
                (incf final-calls)
                (values :classified
                        (nshell.feature.assistant::make-assistant-safety-result
                         :classification :block)
                        nil))))
          (expect :safe :to-be
                  (nshell.presentation::%human-danger-assessment "echo panel-test"))
          (expect (nshell.presentation::%human-block-confirmation-required-p
                   "echo panel-test")
                  :to-be-truthy)
          (expect (nshell.presentation::%human-block-confirmation-required-p
                   "echo panel-test")
                  :to-be-null)
          (expect 2 :to-equal final-calls)))))
  (it "documents the display resolver approximation for a collision name"
    (with-repl-test-state
      (let ((node (nshell.domain.parsing:make-command-node "find" nil)))
        (expect :host-form :to-be
                (nshell.presentation::%human-display-resolve node :sexp-head))
        (expect :command-island :to-be
                (nshell.application::classify-sexp-head-v09
                 (nshell.presentation::%make-repl-shell-context) "find")))))
  (it "classifies an in-memory alias using its expanded command"
    (with-repl-test-state
      (let ((nshell.presentation::*human-danger-cache* nil))
        (setf (gethash "review-alias" nshell.presentation::*aliases*)
              "echo panel-test")
        (expect :safe :to-be
                (nshell.presentation::%human-danger-assessment "review-alias"))
        (expect :confirm :to-be
                (nshell.presentation::%human-danger-assessment
                 "(^review-alias)")))))
  (it "renders the danger indicator below the prompt without a panel border"
    (let ((nshell.presentation::*prompt-rendered-lines* 1)
          (nshell.presentation::*transient-panel-rendered-lines* 0))
      (with-temporary-functions
          (((quote nshell.presentation::%transient-panel-terminal-rows)
            (lambda () 24))
           ((quote nshell.presentation::%render-transient-output-below-prompt)
            (lambda (renderer) (funcall renderer)))
           ((quote nshell.presentation::%write-styled)
            (lambda (text role theme)
              (declare (ignore role theme))
              (write-string text))))
        (let ((output
                (with-output-to-string (*standard-output*)
                  (nshell.presentation::%render-human-danger-lines
                   (list "● confirm  allowed") :confirm nil))))
          (expect output :to-equal (format nil "~c~%~c[1A~c[1G~c~%  ● confirm  allowed" #\Return #\Esc #\Esc #\Return))
          (expect 1 :to-equal nshell.presentation::*transient-panel-rendered-lines*)))))
  (it "does not indent the indicator past a one-column terminal"
    (let ((nshell.presentation::*prompt-rendered-lines* 1)
          (nshell.presentation::*transient-panel-rendered-lines* 0))
      (with-temporary-functions
          (((quote nshell.presentation::%transient-panel-terminal-rows)
            (lambda () 24))
           ((quote nshell.presentation::terminal-width)
            (lambda () 1))
           ((quote nshell.presentation::%render-transient-output-below-prompt)
            (lambda (renderer) (funcall renderer)))
           ((quote nshell.presentation::%write-styled)
            (lambda (text role theme)
              (declare (ignore role theme))
              (write-string text))))
        (let ((output
                (with-output-to-string (*standard-output*)
                  (nshell.presentation::%render-human-danger-lines
                   (list "●") :confirm nil))))
          (expect output :to-equal (format nil "~c~%~c[1A~c[1G~c~%●" #\Return #\Esc #\Esc #\Return))))))
  (it "does not require a second Enter for an eval with a variable"
    (with-repl-test-state
      (multiple-value-bind (status classification)
          (nshell.presentation::%assistant-proposal-assessment
           "eval \"$SCENARIO_COMMAND\"")
        (expect status :to-be :classified)
        (expect (nshell.feature.assistant:assistant-safety-result-classification
                 classification)
                :to-be :confirm))))
  (it "shows the final block reason when the display estimate was safe"
    (with-repl-test-state
      (let ((nshell.presentation::*human-danger-cache* nil)
            (nshell.presentation::*human-block-confirmation* nil))
        (with-temporary-functions
            (((quote nshell.presentation::%human-display-assessment)
              (lambda (text)
                (declare (ignore text))
                (values :classified
                        (nshell.feature.assistant::make-assistant-safety-result
                         :classification :safe)
                        nil)))
             ((quote nshell.presentation::%assistant-proposal-assessment)
              (lambda (text)
                (declare (ignore text))
                (values :classified
                        (nshell.feature.assistant::make-assistant-safety-result
                         :classification :block :reason "blocked by final check")
                        nil))))
          (expect :safe :to-be
                  (nshell.presentation::%human-danger-assessment "echo panel-test"))
          (expect (nshell.presentation::%human-block-confirmation-required-p
                   "echo panel-test")
                  :to-be-truthy)
          (multiple-value-bind (lines level)
              (nshell.presentation::%human-danger-lines "echo panel-test" 80)
            (expect level :to-be :block)
            (expect (search "blocked by final check" (format nil "~{~a~}" lines))
                    :to-be-truthy)
            (expect (search "もう一度 Enter" (format nil "~{~a~}" lines))
                    :to-be-truthy))))))
  (it "draws the indicator for confirm and block but not for safe"
    (:tags (quote (:fish-safe-row)))
    (with-repl-test-state
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (dolist (level (list :safe :confirm :block))
            (with-displayed-safety-level (level)
              (with-repl-input-state (:buffer "echo panel-test"
                                      :cursor-pos 15
                                      :completion-index 0
                                      :last-candidates (list "panel-test" "panel-two")
                                      :completion-pager (nshell.presentation::make-completion-pager :tab :index 0))
                (let ((output
                        (%strip-sgr-sequences
                         (capture-standard-output
                           (nshell.presentation::render-prompt-cont)))))
                  (expect (not (null (search (format nil "● ~(~a~)" level) output)))
                          :to-be (not (eq level :safe)))
                  (expect (not (null (search "●" output)))
                          :to-be (not (eq level :safe)))
                  (expect (search "panel-two" output) :to-be-truthy)))))))))
  (it "draws no row for a typed line whose only reason is an unknown command"
    (dolist (line (list "frobnicate --all" "frobnicate | frobnicate-too"))
      (with-repl-test-state
        (with-repl-input-state (:buffer line)
          (expect :confirm :to-be
                  (nshell.presentation::%human-danger-assessment line))
          (expect (nshell.presentation::%human-danger-lines line 80)
                  :to-be-null)))))
  (it "keeps the row and names the notable reason when another rule matches"
    (dolist (line (list "rm x" "frobnicate | rm x" "frobnicate > log"))
      (with-repl-test-state
        (with-repl-input-state (:buffer line)
          (multiple-value-bind (lines level)
              (nshell.presentation::%human-danger-lines line 80)
            (expect :confirm :to-be level)
            (expect (search "●" (format nil "~{~a~}" lines)) :to-be-truthy)
            (expect (search "unknown command" (format nil "~{~a~}" lines))
                    :to-be-null))))))
  (it "keeps a block row whatever its reason says"
    (with-repl-test-state
      (with-temporary-functions
          (((quote nshell.presentation::%human-danger-assessment)
            (lambda (text)
              (declare (ignore text))
              (values :block "unknown command"
                      (list (cons "classify/unknown-command" "unknown command"))))))
        (multiple-value-bind (lines level)
            (nshell.presentation::%human-danger-lines "echo panel-test" 80)
          (expect :block :to-be level)
          (expect (search "unknown command" (format nil "~{~a~}" lines))
                  :to-be-truthy)))))
  (it "keeps the row for an unknown command an assistant proposed"
    (with-repl-test-state
      (with-repl-input-state (:buffer "frobnicate --all" :proposal-origin t)
        (multiple-value-bind (lines level)
            (nshell.presentation::%human-danger-lines "frobnicate --all" 80)
          (expect :confirm :to-be level)
          (expect lines :to-be-truthy))))))
