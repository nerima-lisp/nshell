(in-package #:nshell/test)

(defparameter +prompt-format-segment-names+
  '("path" "git" "host" "user" "status" "exit" "duration" "time" "jobs" "ai" "vi-mode")
  "Every segment name PARSE-PROMPT-FORMAT must recognize.")

(defun %make-prompt-format-test-model (&key (exit-code 0) user)
  "A model over a directory the default *GIT-STATUS-RESOLVER* (no branch)
covers. %GIT-STATUS-SEGMENT resolves lazily at render time, so a test that
needs a branch must bind *GIT-STATUS-RESOLVER* itself around its render
call, not just around this constructor."
  (nshell.domain.prompting:make-prompt-model
   :hostname "host1" :cwd "/repo" :directory "/repo/"
   :exit-code exit-code :user user))

(describe "prompt-format-tests"
  ;; Retained: this fixed syntax example specifies token order.
  (it "parses-literal-text-and-segments-in-order"
    (expect '((:literal "a/") (:segment "path") (:literal " ") (:segment "git"))
            :to-equal
            (nshell.domain.prompting:parse-prompt-format "a/{path} {git}")))

  ;; Property: literal words remain one literal token for every generated input.
  (it "parses-literal-text-without-segments"
    ;; The former example keeps its embedded space as a fixed regression input.
    (flet ((literal-p (text)
             (equal (list (list :literal text))
                    (nshell.domain.prompting:parse-prompt-format text))))
      (expect (literal-p "just text") :to-be-truthy)
      (check-property (:trials 50) ((text (gen-shell-word)))
        (literal-p text))))

  ;; Retained: the empty input specifies the parser boundary.
  (it "parses-an-empty-format-as-no-tokens"
    (expect nil :to-equal (nshell.domain.prompting:parse-prompt-format "")))

  ;; Property: escaping braces works around any generated literal word.
  (it "treats-doubled-braces-as-literal-braces"
    ;; Preserve the adjacent and interleaved brace regressions.
    (expect (quote ((:literal "{}"))) :to-equal
            (nshell.domain.prompting:parse-prompt-format "{{}}"))
    (expect (quote ((:literal "a{b") (:segment "path") (:literal "c}d")))
            :to-equal (nshell.domain.prompting:parse-prompt-format "a{{b{path}c}}d"))
    (check-property (:trials 50) ((text (gen-shell-word)))
      (equal (list (list :literal (concatenate (quote string) "{" text "}")))
             (nshell.domain.prompting:parse-prompt-format
              (concatenate (quote string) "{{" text "}}")))))

  ;; Retained: the finite table is the documented language contract.
  (it "recognizes-every-documented-segment-name"
    (dolist (name +prompt-format-segment-names+)
      (expect (list (list :segment name))
              :to-equal (nshell.domain.prompting:parse-prompt-format
                         (format nil "{~a}" name)))))

  ;; Retained: the condition includes the exact unknown name.
  (it "signals-invalid-prompt-format-naming-the-unknown-segment"
    (handler-case
        (progn (nshell.domain.prompting:parse-prompt-format "{nope}")
               (expect nil :to-be-truthy))
      (nshell.domain.prompting:invalid-prompt-format (condition)
        (expect "nope" :to-equal
                (nshell.domain.prompting:invalid-prompt-format-segment condition)))))

  ;; Retained: the incomplete syntax specifies an error boundary.
  (it "signals-invalid-prompt-format-for-an-unterminated-segment"
    (expect (lambda () (nshell.domain.prompting:parse-prompt-format "{path"))
            :to-throw 'nshell.domain.prompting:invalid-prompt-format))

  ;; Retained: the exact spacing between adjacent segments is a regression case.
  (it "collapses-one-adjacent-space-run-around-an-empty-segment"
    "An absent git segment drops one flanking space, not both, so path and
status stay separated by exactly one space."
    (let* ((pm (%make-prompt-format-test-model))
           (result (nshell.domain.prompting:render-prompt-format
                    "{path} {git} {status}" pm)))
      (expect '(:path :literal :exit)
              :to-equal (mapcar #'nshell.domain.prompting:prompt-segment-kind result))
      (expect " " :to-equal (nshell.domain.prompting:prompt-segment-text (second result)))))

  ;; Retained: the all-absent combination specifies whitespace behavior.
  (it "collapses-every-flanking-space-when-every-optional-segment-is-empty"
    (let* ((pm (%make-prompt-format-test-model))
           (nshell.domain.prompting:*prompt-time-resolver* (lambda () nil))
           (result (nshell.domain.prompting:render-prompt-format
                    "{exit} {duration} {time} {ai}" pm)))
      (expect nil :to-equal result)))

  ;; Retained: the exact default prompt characters and kinds are a contract.
  (it "renders-path-and-status-like-the-built-in-left-prompt"
    (let* ((pm (%make-prompt-format-test-model :exit-code 0))
           (result (nshell.domain.prompting:render-prompt-format "{path}{status}" pm)))
      (expect "/repo" :to-equal (nshell.domain.prompting:prompt-segment-text (first result)))
      (expect :path :to-be (nshell.domain.prompting:prompt-segment-kind (first result)))
      (expect "(*´ω｀*) < " :to-equal (nshell.domain.prompting:prompt-segment-text (second result)))
      (expect :exit :to-be (nshell.domain.prompting:prompt-segment-kind (second result)))))

  ;; Property: positive exit codes select the error segment kind.
  (it "renders-the-error-prompt-character-for-a-nonzero-exit-code"
    ;; Exit code 7 is the original regression input.
    (flet ((error-status-p (code)
             (let* ((pm (%make-prompt-format-test-model :exit-code code))
                    (result (nshell.domain.prompting:render-prompt-format "{status}" pm)))
               (and (= 1 (length result))
                    (eq :exit-error (nshell.domain.prompting:prompt-segment-kind (first result)))))))
      (expect (error-status-p 7) :to-be-truthy)
      (check-property (:trials 50) ((code (gen-in-range 1 255)))
        (error-status-p code))))

  ;; Property: a dirty branch preserves its name and appends the marker.
  (it "renders-git-with-a-dirty-marker-when-the-resolver-reports-one"
    ;; Keep main as the fixed branch input.
    (flet ((matches-p (branch)
             (let ((nshell.domain.prompting:*git-status-resolver*
                     (lambda (dir) (declare (ignore dir)) (values branch t))))
               (let ((result (nshell.domain.prompting:render-prompt-format
                              "{git}" (%make-prompt-format-test-model))))
                 (and (= 1 (length result))
                      (let ((text (nshell.domain.prompting:prompt-segment-text (first result))))
                        (when (string= branch "main")
                          (expect "main*" :to-equal text))
                        (and (= (length text) (1+ (length branch)))
                             (string= branch text :end2 (length branch))
                             (char= #\* (char text (length branch)))))
                      (eq :git-dirty (nshell.domain.prompting:prompt-segment-kind (first result))))))))
      (expect (matches-p "main") :to-be-truthy)
      (check-property (:trials 50) ((branch (gen-shell-word)))
        (matches-p branch))))

  ;; Property: generated user names retain their text and segment order.
  (it "renders-host-and-user-independently-of-remote-session-state"
    ;; Keep the original user as a fixed input.
    (flet ((matches-p (user)
             (let* ((pm (%make-prompt-format-test-model :user user))
                    (result (nshell.domain.prompting:render-prompt-format "{user}@{host}" pm)))
               (and (equal (list user "@" "host1")
                           (mapcar (function nshell.domain.prompting:prompt-segment-text) result))
                    (eq :user (nshell.domain.prompting:prompt-segment-kind (first result)))
                    (eq :host (nshell.domain.prompting:prompt-segment-kind (third result)))))))
      (expect (matches-p "alice") :to-be-truthy)
      (check-property (:trials 50) ((user (gen-shell-word)))
        (matches-p user))))

  ;; Retained: the missing-user boundary preserves adjacent literal text.
  (it "omits-the-user-segment-when-no-user-resolves"
    (let* ((pm (%make-prompt-format-test-model))
           (result (nshell.domain.prompting:render-prompt-format "{user}x" pm)))
      (expect '("x") :to-equal (mapcar #'nshell.domain.prompting:prompt-segment-text result))))

  ;; Retained: the segment shows the model's mode text and vanishes without one.
  (it "renders-the-vi-mode-segment-only-when-the-model-has-a-mode"
    (flet ((texts (vi-mode)
             (mapcar #'nshell.domain.prompting:prompt-segment-text
                     (nshell.domain.prompting:render-prompt-format
                      "{vi-mode}>"
                      (nshell.domain.prompting:make-prompt-model
                       :hostname "h" :cwd "/repo" :directory "/repo/"
                       :exit-code 0 :vi-mode vi-mode)))))
      (expect '("[N]" ">") :to-equal (texts "[N]"))
      (expect '(">") :to-equal (texts nil))))

  ;; Retained: the exact failure explanation text is a contract.
  (it "keeps-the-failure-explain-form-for-the-exit-segment"
    (let ((pm (%make-prompt-format-test-model :exit-code 3)))
      (expect "[3 · ?]"
              :to-equal
              (nshell.domain.prompting:prompt-segment-text
               (first (nshell.domain.prompting:render-prompt-format
                       "{exit}" pm :failure-explain-p t))))
      (expect "[3]"
              :to-equal
              (nshell.domain.prompting:prompt-segment-text
               (first (nshell.domain.prompting:render-prompt-format
                       "{exit}" pm :failure-explain-p nil))))))

  ;; Property: counts determine whether a jobs segment is rendered.
  (it "renders-the-jobs-segment-only-when-the-count-is-positive"
    ;; Zero and two retain the original absent/present examples.
    (flet ((jobs-match-p (count)
             (let* ((pm (%make-prompt-format-test-model))
                    (result (nshell.domain.prompting:render-prompt-format "{jobs}" pm :jobs-count count)))
               (if (zerop count)
                   (null result)
                   (and (= 1 (length result))
                        (eq :jobs (nshell.domain.prompting:prompt-segment-kind (first result)))
                        (string= (write-to-string count)
                                 (nshell.domain.prompting:prompt-segment-text (first result))))))))
      (expect (jobs-match-p 0) :to-be-truthy)
      (expect (jobs-match-p 2) :to-be-truthy)
      (check-property (:trials 50) ((count (gen-in-range 0 1000)))
        (jobs-match-p count))))

  ;; Property: supplied text is preserved in an assistant segment.
  (it "renders-the-ai-segment-only-when-assistant-text-is-supplied"
    ;; Preserve the absent value and original supplied text as fixed inputs.
    (flet ((matches-p (text)
             (let ((result (nshell.domain.prompting:render-prompt-format
                            "{ai}" (%make-prompt-format-test-model) :assistant-text text)))
               (if text
                   (and (= 1 (length result))
                        (string= text (nshell.domain.prompting:prompt-segment-text (first result)))
                        (eq :assistant (nshell.domain.prompting:prompt-segment-kind (first result))))
                   (null result)))))
      (expect (matches-p nil) :to-be-truthy)
      (expect (matches-p "AI 12s") :to-be-truthy)
      (check-property (:trials 50) ((text (gen-shell-word)))
        (matches-p text)))))

(describe "prompt-builtin-tests"
  ;; Retained: the builtin output must include both documented defaults.
  (it "prompt-with-no-args-shows-the-documented-defaults-with-no-handler-installed"
    (let ((nshell.application:*prompt-format-query-handler* nil))
      (with-builtins-context (context)
        (multiple-value-bind (output code) (call-builtin context "prompt" nil)
          (expect 0 :to-equal code)
          (expect (search nshell.domain.prompting:+default-left-prompt-format+ output)
                  :to-be-truthy)
          (expect (search nshell.domain.prompting:+default-right-prompt-format+ output)
                  :to-be-truthy)))))

  ;; Retained: the handler integration specifies exact output values.
  (it "prompt-show-reads-the-live-formats-through-the-query-handler"
    (let ((nshell.application:*prompt-format-query-handler*
            (lambda () (values "{user}$ " "{time}"))))
      (with-builtins-context (context)
        (assert-builtin-call (context "prompt" '("show"))
          :code 0
          :contains '("{user}$ " "{time}")))))

  ;; Retained: the handler call specifies the left side and format.
  (it "prompt-left-installs-the-format-through-the-apply-handler"
    (let ((installed nil))
      (let ((nshell.application:*prompt-format-apply-handler*
              (lambda (side value) (push (cons side value) installed))))
        (with-builtins-context (context)
          (multiple-value-bind (output code)
              (call-builtin context "prompt" '("left" "{user}@{host} $ "))
            (declare (ignore output))
            (expect 0 :to-equal code)
            (expect '((:left . "{user}@{host} $ ")) :to-equal installed))))))

  ;; Retained: the handler call specifies the right side and format.
  (it "prompt-right-installs-the-format-through-the-apply-handler"
    (let ((installed nil))
      (let ((nshell.application:*prompt-format-apply-handler*
              (lambda (side value) (push (cons side value) installed))))
        (with-builtins-context (context)
          (multiple-value-bind (output code)
              (call-builtin context "prompt" '("right" "{time}"))
            (declare (ignore output))
            (expect 0 :to-equal code)
            (expect '((:right . "{time}")) :to-equal installed))))))

  ;; Retained: the handler call order and both reset values are observable.
  (it "prompt-reset-clears-both-sides-through-the-apply-handler"
    (let ((installed nil))
      (let ((nshell.application:*prompt-format-apply-handler*
              (lambda (side value) (push (cons side value) installed))))
        (with-builtins-context (context)
          (assert-builtin-call (context "prompt" '("reset"))
            :code 0 :output-null t)
          (expect '((:right . nil) (:left . nil)) :to-equal installed)))))

  ;; Retained: the invalid input must not invoke the handler.
  (it "prompt-left-rejects-an-invalid-format-without-calling-the-apply-handler"
    (let ((installed nil))
      (let ((nshell.application:*prompt-format-apply-handler*
              (lambda (side value) (push (cons side value) installed))))
        (with-builtins-context (context)
          (assert-builtin-call (context "prompt" '("left" "{nope}"))
            :code 2 :contains '("nope"))
          (expect nil :to-equal installed)))))

  ;; Retained: the preview handler call and absence of installation are observable.
  (it "prompt-preview-renders-through-the-preview-handler-without-installing"
    (let ((apply-calls 0)
          (preview-argument nil))
      (let ((nshell.application:*prompt-format-apply-handler*
              (lambda (side value) (declare (ignore side value)) (incf apply-calls)))
            (nshell.application:*prompt-preview-handler*
              (lambda (format) (setf preview-argument format) "PREVIEW-TEXT")))
        (with-builtins-context (context)
          (assert-builtin-call (context "prompt" '("preview" "{path}$"))
            :code 0 :contains '("PREVIEW-TEXT"))
          (expect "{path}$" :to-equal preview-argument)
          (expect 0 :to-equal apply-calls)))))

  ;; Retained: the builtin error and exact invalid name are observable.
  (it "prompt-preview-rejects-an-invalid-format"
    (with-builtins-context (context)
      (assert-builtin-call (context "prompt" '("preview" "{nope}"))
        :code 2 :contains '("nope"))))

  ;; Retained: the usage text and exit code are observable.
  (it "prompt-with-an-unrecognized-subcommand-prints-usage-and-exits-1"
    (with-builtins-context (context)
      (assert-builtin-call (context "prompt" '("frobnicate"))
        :code 1 :contains '("usage"))))

  ;; Retained: the missing argument specifies a usage boundary.
  (it "prompt-left-with-no-format-is-a-usage-error"
    (with-builtins-context (context)
      (assert-builtin-call (context "prompt" '("left"))
        :code 1 :contains '("usage")))))

(describe "prompt-format-error-reporting-tests"
  ;; Retained: condition details distinguish syntax errors from unknown names.
  (it "an-unterminated-brace-reports-a-syntax-error-not-an-unknown-segment"
    (expect :unterminated
            :to-be
            (handler-case
                (progn (nshell.domain.prompting:parse-prompt-format "{path") :none)
              (nshell.domain.prompting:invalid-prompt-format (condition)
                (nshell.domain.prompting:invalid-prompt-format-segment condition))))
    (expect "bogus"
            :to-equal
            (handler-case
                (progn (nshell.domain.prompting:parse-prompt-format "{bogus}") :none)
              (nshell.domain.prompting:invalid-prompt-format (condition)
                (nshell.domain.prompting:invalid-prompt-format-segment condition)))))

  ;; Retained: the exact quoting makes trailing spaces visible.
  (it "prompt-show-quotes-each-format-so-a-trailing-space-is-visible"
    (with-builtins-context (context)
      (let ((nshell.application:*prompt-format-query-handler*
              (lambda () (values "{path} " "{time}"))))
        (assert-builtin-call (context "prompt" nil)
          :code 0
          :contains (list "left:  '{path} '" "right: '{time}'"))))))
(describe "p08-prompt-scenario-tests"
  (it "P08 applies and renders an expanded prompt format"
    (with-repl-test-state
      (repl-test-set-env "SCENARIO_MARKER" "P08_CUSTOM_PROMPT_OK" t)
      (let ((nshell.application:*prompt-format-apply-handler* #'nshell.presentation::apply-prompt-format)
            (nshell.presentation::*prompt-left-format* nil))
        (nshell.presentation::%execute-command-line "prompt left \"$SCENARIO_MARKER\"")
        (expect "P08_CUSTOM_PROMPT_OK" :to-equal nshell.presentation::*prompt-left-format*)
        (multiple-value-bind (output results)
            (call-render-prompt :left-format nshell.presentation::*prompt-left-format*)
          (declare (ignore results))
          (expect (search "P08_CUSTOM_PROMPT_OK" output) :to-be-truthy))))))
