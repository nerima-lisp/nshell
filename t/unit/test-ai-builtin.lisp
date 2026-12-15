(in-package #:nshell/test)

(defun repl-ai-cents-text (cents)
  "Render CENTS as a two-decimal amount without using the implementation's ~,2F."
  (format nil "~d.~2,'0d" (floor cents 100) (mod cents 100)))

(describe "ai-builtin-and-usage-tests"
  ;; Fixed input: recorded 2/11/7 payload fields and reset to zero.
  ;; Property: generated turn and token deltas accumulate by addition and
  ;; reset-assistant-usage zeroes every counter.
  (it "accumulates-result-usage-and-resets-it"
    (flet ((check-usage (turns-1 turns-2 input-1 input-2 output-1 output-2 cost-1 cost-2)
             (with-repl-test-state
          (flet ((record (turns input output cost)
                   (nshell.feature.assistant:record-assistant-result-usage
                    `(("num_turns" . ,turns)
                      ("usage" . (("input_tokens" . ,input)
                                   ("output_tokens" . ,output)))
                      ("total_cost_usd" . ,cost)))))
            (record turns-1 input-1 output-1 cost-1)
            (record turns-2 input-2 output-2 cost-2)
            (let ((usage nshell.feature.assistant:*assistant-usage*))
              (and (= (+ turns-1 turns-2)
                      (nshell.feature.assistant:assistant-usage-turns usage))
                   (= (+ input-1 input-2)
                      (nshell.feature.assistant:assistant-usage-input-tokens usage))
                   (= (+ output-1 output-2)
                      (nshell.feature.assistant:assistant-usage-output-tokens usage))
                   (= (+ cost-1 cost-2)
                      (nshell.feature.assistant:assistant-usage-total-cost-usd usage))
                   (progn
                     (nshell.feature.assistant:reset-assistant-usage)
                     (let ((zeroed nshell.feature.assistant:*assistant-usage*))
                       (and (zerop (nshell.feature.assistant:assistant-usage-turns
                                    zeroed))
                            (zerop (nshell.feature.assistant:assistant-usage-input-tokens
                                    zeroed))
                            (zerop (nshell.feature.assistant:assistant-usage-output-tokens
                                    zeroed))
                            (zerop (nshell.feature.assistant:assistant-usage-total-cost-usd
                                    zeroed)))))))))))
      (expect t :to-be (check-usage 2 0 11 0 7 0 0.25 0))
      (check-property (:trials 50)
          ((turns-1 (gen-in-range 0 40))
           (turns-2 (gen-in-range 0 40))
           (input-1 (gen-in-range 0 100000))
           (input-2 (gen-in-range 0 100000))
           (output-1 (gen-in-range 0 100000))
           (output-2 (gen-in-range 0 100000))
           (cost-cents-1 (gen-in-range 0 100000))
           (cost-cents-2 (gen-in-range 0 100000)))
        (check-usage turns-1 turns-2 input-1 input-2 output-1 output-2 (/ cost-cents-1 100) (/ cost-cents-2 100)))))

  ;; Fixed input: generation 4 becomes 5, the usage counters are zeroed, and the
  ;; builtin prints "conversation reset".
  ;; Property: from any starting generation the reset handler advances it by
  ;; one and zeroes the recorded usage.
  (it "ai-reset-advances-generation-without-stopping-the-boundary"
    (flet ((check-reset (generation)
             (with-repl-test-state
          (setf nshell.presentation::*assistant-turn-generation* generation
                nshell.presentation::*assistant-turn-started-at* 123
                nshell.presentation::*assistant-last-event-at* 456
                nshell.presentation::*last-assistant-model-event* :stale
                nshell.presentation::*assistant-model-event-handler*
                (lambda (event) event)
                nshell.presentation::*assistant-request-kind* :ask
                nshell.presentation::*assistant-explain-candidates* '("stale")
                nshell.presentation::*assistant-command-approval* '("stale" . 2)
                nshell.presentation::*agent-session* :stale)
          (nshell.feature.assistant:record-assistant-result-usage
           '(("num_turns" . 1)))
          (let ((nshell.application:*ai-reset-handler*
                  #'nshell.presentation::reset-ai-session))
            (with-builtins-context (context)
              (multiple-value-bind (output code)
                  (call-builtin context "ai" '("reset"))
                (and (= 0 code)
                     (search "conversation reset" output)
                     (= (1+ generation)
                        nshell.presentation::*assistant-turn-generation*)
                     (zerop
                      (nshell.feature.assistant:assistant-usage-turns
                       nshell.feature.assistant:*assistant-usage*))
                     (null nshell.presentation::*assistant-turn-started-at*)
                     (null nshell.presentation::*assistant-last-event-at*)
                     (null nshell.presentation::*last-assistant-model-event*)
                     (null nshell.presentation::*assistant-model-event-handler*)
                     (null nshell.presentation::*assistant-request-kind*)
                     (null nshell.presentation::*assistant-explain-candidates*)
                     (null nshell.presentation::*assistant-command-approval*)
                     (null nshell.presentation::*agent-session*)
                     ;; The reset handler reports success with a true return.
                     (eq t (nshell.presentation::reset-ai-session)))))))))
      (expect t :to-be (check-reset 4))
      (check-property (:trials 50)
          ((generation (gen-in-range 0 1000)))
        (check-reset generation))))

  ;; Retained: this fixes the batch-only output and no-sidecar contract, not a variable input.
  ;; A non-interactive session prints the exact
  ;; "AI is disabled in non-interactive sessions" line and never starts the
  ;; sidecar.
  (it "ai-status-does-not-start-the-sidecar-in-a-batch-session"
    (with-repl-test-state
      ;; LET* so the start-fn closure captures this binding rather than a free
      ;; variable: with a parallel LET the assertion below could never fail.
      (let* ((started-p nil)
             (boundary
              (nshell.feature.assistant:make-assistant-model-boundary
               :start-fn (lambda () (setf started-p t) t)
               :request-fn (lambda (generation payload)
                             (declare (ignore generation payload))
                             t)
               :poll-fn (lambda (generation)
                          (declare (ignore generation))
                          (values nil nil))
               :stop-fn (lambda () t))))
        (setf nshell.feature.assistant:*assistant-boundaries*
              (nshell.feature.assistant:make-assistant-boundary-context
               boundary))
        (with-builtins-context (context)
          (with-temporary-function
              ('nshell.infrastructure.terminal:interactive-terminal-p
               (lambda (&optional fd)
                 (declare (ignore fd))
                 nil))
            (multiple-value-bind (output code)
                (call-builtin context "ai" '("status"))
              (expect 0 :to-equal code)
              (expect (format nil "AI is disabled in non-interactive sessions~%") :to-equal output)
              (expect nil :to-be started-p)))))))

  ;; Retained: this fixes the exact formatting of two provider status fields.
  ;; The interactive status output carries the mocked "Version:
  ;; test-version" and the exact "Reason: NSHELL_AI_DISABLE is set" fragment.
  (it "ai-status-uses-the-model-status-and-formats-environment-disablement"
    (with-repl-test-state
      (let ((status-called-p nil))
        (with-builtins-context (context)
          (with-temporary-functions
              (('nshell.infrastructure.terminal:interactive-terminal-p
                (lambda (&optional fd)
                  (declare (ignore fd))
                  t))
               ('nshell.feature.assistant:assistant-model-status
                (lambda ()
                  (setf status-called-p t)
                  '(:state :unavailable
                    :version "test-version"
                    :reason :disabled-by-environment))))
            (multiple-value-bind (output code)
                (call-builtin context "ai" '("status"))
              (expect 0 :to-equal code)
              (expect t :to-be status-called-p)
              (expect (search "Version: test-version" output)
                      :to-be-truthy)
              (expect (search "Reason: NSHELL_AI_DISABLE is set" output)
                      :to-be-truthy)))))))

  (it "ai-status-describes-the-isolation-of-the-selected-provider"
    (with-repl-test-state
      (with-builtins-context (context)
        (with-temporary-functions
            (('nshell.infrastructure.terminal:interactive-terminal-p
              (lambda (&optional fd) (declare (ignore fd)) t))
             ('nshell.feature.assistant:assistant-model-status
              (lambda () '(:state :ready :version "test-version"))))
          (nshell.feature.assistant:set-assistant-setting "provider" "codex")
          (let ((output (nth-value 0 (call-builtin context "ai" '("status")))))
            (expect (search "Isolation: read-only sandbox" output) :to-be-truthy)
            (expect nil :to-be (search "no tools, no MCP servers" output)))
          (nshell.feature.assistant:set-assistant-setting "provider" "ollama")
          (let ((output (nth-value 0 (call-builtin context "ai" '("status")))))
            (expect (search "Isolation: verified at startup: no tools, no MCP servers" output)
                    :to-be-truthy))))))

  ;; Retained: this fixes the string spelling accepted for a specific reason code.
  ;; A string reason ":DISABLED-BY-ENVIRONMENT" is normalized to the
  ;; exact "Reason: NSHELL_AI_DISABLE is set" line.
  (it "ai-status-formats-string-environment-disablement"
    (with-repl-test-state
      (with-builtins-context (context)
        (with-temporary-function
            ('nshell.infrastructure.terminal:interactive-terminal-p
             (lambda (&optional fd)
               (declare (ignore fd))
               t))
          (with-temporary-function
              ('nshell.feature.assistant:assistant-model-status
               (lambda ()
                 '(:state :unavailable
                   :version nil
                   :reason ":DISABLED-BY-ENVIRONMENT")))
            (multiple-value-bind (output code)
                (call-builtin context "ai" '("status"))
              (expect 0 :to-equal code)
              (expect (search "Reason: NSHELL_AI_DISABLE is set" output)
                      :to-be-truthy)))))))

  ;; Retained: this exercises the real process environment and its restoration.
  ;; The process environment NSHELL_AI_MAX_STEPS=2 is read as 2, the
  ;; builtin prints "max-steps set to 4", and the old environment value is
  ;; restored afterwards.
  (it "ai-set-overrides-the-effective-environment-setting"
    (with-repl-test-state
      (let* ((name "NSHELL_AI_MAX_STEPS")
             (old-value (host-kit:getenv name)))
        (unwind-protect
             (progn
               (sb-posix:setenv name "2" 1)
               (expect 2 :to-equal
                       (nshell.feature.assistant:assistant-setting-value
                        :max-steps))
               (with-builtins-context (context)
                 (multiple-value-bind (output code)
                     (call-builtin context "ai" '("set" "max-steps" "4"))
                   (expect 0 :to-equal code)
                   (expect (search "max-steps set to 4" output) :to-be-truthy))
                 (expect 4 :to-equal
                         (nshell.feature.assistant:assistant-setting-value
                          :max-steps)))))
          (if old-value
              (sb-posix:setenv name old-value 1)
              (sb-posix:unsetenv name)))))

  ;; Fixed input: one turn, zero tokens and a 0.25/1.50 budget render exactly
  ;; "1t 0/0 tokens budget $0.25/$1.50".
  ;; Property: generated turn, token and cent amounts render as
  ;; "<turns>t <input>/<output> tokens budget $<cost>/<budget>" with two decimals.
  (it "usage-segment-includes-the-configured-budget"
    (flet ((check-usage-text (turns input-tokens output-tokens cost cost-text budget-text
                              &optional omit-turns-p)
             (with-repl-test-state
               (nshell.feature.assistant:set-assistant-setting
                :budget budget-text)
               (nshell.feature.assistant:record-assistant-result-usage
                (append (unless omit-turns-p
                          (list (cons "num_turns" turns)
                                (cons "usage" (list (cons "input_tokens" input-tokens)
                                                   (cons "output_tokens" output-tokens)))))
                        (list (cons "total_cost_usd" cost))))
               (equal (nshell.feature.assistant:assistant-usage-short-text)
                      (format nil "~dt ~d/~d tokens budget $~a/$~a"
                              turns input-tokens output-tokens
                              cost-text
                              budget-text)))))
      (expect t :to-be (check-usage-text 1 0 0 0.25 "0.25" "1.50" t))
      (check-property (:trials 50)
          ((turns (gen-in-range 0 1000))
           (input-tokens (gen-in-range 0 1000000))
           (output-tokens (gen-in-range 0 1000000))
           (cost-cents (gen-in-range 0 1000000))
           (budget-cents (gen-in-range 1 1000000)))
        (check-usage-text turns input-tokens output-tokens (/ cost-cents 100) (repl-ai-cents-text cost-cents) (repl-ai-cents-text budget-cents)))))

  ;; Fixed input: `ai log 2` selects the last two lines of a three-line file.
  ;; Property: generated tail lengths select exactly that many final lines.
  (it "ai-log-prints-only-the-requested-audit-tail"
    (flet ((check-tail (count)
             (with-repl-test-state
               (with-temporary-output-file (path :prefix "nshell-ai-audit-")
                 (with-open-file (stream path :direction :output :if-does-not-exist :create)
                   (write-line "{\"payload\":1}" stream)
                   (write-line "{\"payload\":2}" stream)
                   (write-line "{\"payload\":3}" stream))
                 (let ((nshell.feature.assistant:*assistant-audit-file-path-override* path))
                   (with-builtins-context (context)
                     (multiple-value-bind (output code)
                         (call-builtin context "ai" (list "log" (write-to-string count)))
                       (and (= 0 code)
                            (loop for index from 1 to 3
                                  for present-p = (not (null (search (format nil "payload\":~D" index) output)))
                                  always (eq present-p (> index (- 3 count))))))))))))
      (expect t :to-be (check-tail 2))
      (check-property (:trials 50)
          ((count (gen-in-range 1 3)))
        (check-tail count))))

  ;; Fixed inputs cover an unknown subcommand and an extra argument.
  ;; Property: a generated extra argument is rejected with exit code 2.
  (it "ai-rejects-unknown-subcommands-and-extra-arguments"
    (flet ((rejected-p (arguments check-usage-p)
             (with-builtins-context (context)
               (multiple-value-bind (output code)
                   (call-builtin context "ai" arguments)
                 (and (= 2 code)
                      (or (not check-usage-p) (not (null (search "usage" output)))))))))
      (expect t :to-be (rejected-p '("unknown") t))
      (expect t :to-be (rejected-p '("status" "extra") nil))
      (check-property (:trials 50)
          ((extra (gen-shell-variable-name)))
        (rejected-p (list "status" extra) nil)))))
