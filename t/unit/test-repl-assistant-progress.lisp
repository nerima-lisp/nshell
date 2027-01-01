(in-package #:nshell/test)

(defun %test-assistant-progress-line-p (started-at elapsed-seconds elapsed-milliseconds)
  (let* ((current-time (+ started-at
                          (* elapsed-seconds internal-time-units-per-second)
                          (round (* elapsed-milliseconds internal-time-units-per-second) 1000)))
         (elapsed-ms (+ (* 1000 elapsed-seconds) elapsed-milliseconds))
         (expected (format nil "thinking… ~Ds · ⌃C cancel~a · AI usage: 0t 0/0 tokens"
                           elapsed-seconds
                           (if (>= elapsed-ms 15000) " · まだ待つ / 諦める" ""))))
    (equal (list expected)
           (nshell.presentation:assistant-progress-lines
            started-at :current-time current-time))))

(describe "repl-assistant-progress-tests"
  ;; Fixed inputs: exact Unicode status strings (thinking…, ⌃C cancel,
  ;; まだ待つ / 諦める), the 15 s choice boundary, and the floor-to-whole-seconds
  ;; display at 1.5 s.
  ;; Property: for started-at <= current-time the status line shows the elapsed
  ;; whole seconds and appends the wait/abandon choice exactly when the elapsed
  ;; time reaches the documented 15 s threshold.
  (it "shows-elapsed-seconds-while-the-model-is-thinking"
    (with-repl-test-state
      (expect t :to-be (%test-assistant-progress-line-p 0 1 500))
      (check-property (:trials 100)
          ((started-at (gen-in-range 0 (* 10 internal-time-units-per-second)))
           (elapsed-seconds (gen-in-range 0 60))
           (elapsed-milliseconds (gen-in-range 0 999)))
        (%test-assistant-progress-line-p started-at elapsed-seconds elapsed-milliseconds))))

  (it "offers-a-wait-or-abandon-choice-after-the-observed-delay-window"
    (with-repl-test-state
      (expect t :to-be (%test-assistant-progress-line-p 0 15 0))
      (let ((nshell.presentation::*assistant-request-kind* :why))
        (expect (nshell.presentation:assistant-progress-lines 0 :current-time 0)
                :to-equal '("原因を確認中… · Ctrl-C 中断")))))

  ;; Retained: this fixes the terminal rendering and process-global line count.
  ;; render-assistant-progress-panel writes the exact
  ;; "thinking… 2s · ⌃C cancel" line and records 3 transient rendered lines in
  ;; the process-global *transient-panel-rendered-lines*.
  (it "renders-progress-as-a-value-driven-transient-panel"
    (with-repl-test-state
      (with-fixed-terminal-size (12 60)
        (setf nshell.presentation::*prompt-rendered-lines* 1)
        (let ((output
                (capture-standard-output
                  (nshell.presentation:render-assistant-progress-panel
                   0
                   :current-time (* 2 internal-time-units-per-second)
                   :terminal-width 60
                   :notice nil))))
          (expect (search "thinking… 2s · ⌃C cancel" output)
                  :to-be-truthy)
          (expect 3 :to-equal
                  nshell.presentation::*transient-panel-rendered-lines*)))))

  ;; The destination line sits above the status line until the provider has
  ;; finished a turn in this session.
  (it "shows-the-provider-destination-above-the-first-turn-only"
    (with-repl-test-state
      (with-fixed-terminal-size (12 60)
        (let ((nshell.feature.assistant:*assistant-announced-providers* nil))
          (let ((output (capture-standard-output
                          (nshell.presentation:render-assistant-progress-panel
                           0 :current-time 0 :terminal-width 60))))
            (expect (search "AI: claude-code → Anthropic" output) :to-be-truthy)
            (expect 4 :to-equal
                    nshell.presentation::*transient-panel-rendered-lines*))
          (push :claude-code nshell.feature.assistant:*assistant-announced-providers*)
          (let ((output (capture-standard-output
                          (nshell.presentation:render-assistant-progress-panel
                           0 :current-time 0 :terminal-width 60))))
            (expect nil :to-be (search "AI: claude-code" output))))))))
