(in-package #:nshell/test)

(defun %test-repl-poll-delivery (turn-generation event-generation kind payload)
  (with-repl-test-state
    (with-repl-input-state (:buffer "" :cursor-pos 0)
      (let ((polled-event (nshell.feature.assistant::make-assistant-model-event
                           event-generation kind payload))
            (polled-generation nil)
            (handled-event nil)
            (reduced-event nil)
            (processed-output nil)
            (poll-count 0))
        (setf nshell.presentation::*assistant-turn-generation* turn-generation
              nshell.presentation::*assistant-model-event-handler*
              (lambda (handled) (setf handled-event handled)))
        (with-temporary-functions
            (('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
             ('nshell.infrastructure.acl:consume-git-status-update-p (lambda () nil))
             ('nshell.feature.assistant:assistant-model-poll
              (lambda (generation)
                (setf polled-generation generation)
                (if (= 1 (incf poll-count))
                    (list :status :event :value polled-event)
                    (list :status :empty))))
             ('nshell.infrastructure.terminal:read-key-event
              (lambda (&key interrupt-predicate)
                (or (funcall interrupt-predicate)
                    (input-key-event :char #\x))))
             ('nshell.presentation:reduce-input-state
              (lambda (state event)
                (declare (ignore state))
                (setf reduced-event event)
                (values (input-state :buffer "x" :cursor-pos 1) :redraw)))
             ('nshell.presentation::process-output-event
              (lambda (event) (setf processed-output event)))
             ('nshell.presentation::render-prompt-cont (lambda () nil)))
          (let* ((continuation (nshell.presentation::read-key-cont))
                 (next (when (functionp continuation) (funcall continuation))))
            (when (functionp next) (funcall next)))
          (let ((delivered-event (and (eql turn-generation event-generation)
                                      polled-event)))
            (and (eql turn-generation polled-generation)
                 (eq delivered-event handled-event)
                 (eq delivered-event nshell.presentation::*last-assistant-model-event*)
                 (nshell.domain.input:key-event-p reduced-event)
                 (eq :char (nshell.domain.input:key-event-type reduced-event))
                 (eq :redraw processed-output))))))))

(describe "repl-assistant-poll-tests"
  ;; Fixed empty and generated buffers share the panel-preservation check.
  (it "preserves-the-panel-when-git-status-arrives"
    (flet ((preserved-p (buffer)
             (with-repl-test-state
               (with-repl-input-state (:buffer buffer :cursor-pos 0)
                 (let ((preserved nil))
                   (with-temporary-functions
                       (('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
                        ('nshell.infrastructure.terminal:read-key-event
                         (lambda (&key interrupt-predicate)
                           (declare (ignore interrupt-predicate))
                           (nshell.domain.input:make-key-event
                            :ignore nil nil '(:git-status-update t))))
                        ('nshell.presentation::render-prompt-cont
                         (lambda ()
                           (setf preserved
                                 nshell.presentation::*preserve-transient-panel-on-next-prompt-p*))))
                     (let ((continuation (nshell.presentation::read-key-cont)))
                       (and (functionp continuation)
                            (progn (funcall continuation) (eq t preserved))))))))))
      (expect t :to-be (preserved-p ""))
      (check-property (:trials 50)
          ((buffer (gen-shell-variable-name)))
        (preserved-p buffer))))

  ;; Fixed and generated generations check both current and stale results.
  (it "redraws-current-suggestions-and-skips-stale-ones"
    (flet ((check-suggestion (generation current-p)
             (with-repl-test-state
               (let* ((worker (nshell.presentation::%make-suggestion-worker-state))
                      (nshell.presentation::*suggestion-worker-state* worker)
                      (nshell.presentation::*suggestion-shown-full-text* nil)
                      (result (nshell.presentation::%make-suggestion-worker-result
                               :generation (if current-p generation (1- generation))
                               :text "dock" :suggestion "er"))
                      (reads 0)
                      (renders 0)
                      (preserved nil))
                 (setf (nshell.presentation::%suggestion-worker-state-generation worker) generation
                       nshell.presentation::*input-state*
                       (input-state :buffer "dock" :cursor-pos 4))
                 (with-temporary-functions
                     (('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
                      ('nshell.infrastructure.terminal:read-key-event
                       (lambda (&key interrupt-predicate)
                         (declare (ignore interrupt-predicate))
                         (when (= 1 (incf reads))
                           (nshell.domain.input:make-key-event
                            :ignore nil nil (list :suggestion-worker-result result)))))
                      ('nshell.presentation::render-prompt-cont
                       (lambda ()
                         (incf renders)
                         (setf preserved
                               nshell.presentation::*preserve-transient-panel-on-next-prompt-p*))))
                   (let ((continuation (nshell.presentation::read-key-cont)))
                     (and (functionp continuation)
                          (progn (funcall continuation)
                                 (and (= (if current-p 1 2) reads)
                                      (= (if current-p 1 0) renders)
                                      (eq current-p preserved))))))))))
      (expect t :to-be (check-suggestion 2 t))
      (expect t :to-be (check-suggestion 2 nil))
      (check-property (:trials 50)
          ((generation (gen-in-range 1 1000)))
        (and (check-suggestion generation t)
             (check-suggestion generation nil)))))

  ;; Fixed keys and generated navigation keys share the cancellation check.
  (it "only-cancels-an-active-agent-on-control-c"
    (flet ((check-key (key)
             (with-repl-test-state
               (let ((reads 0) (output nil))
                 (setf nshell.presentation::*assistant-request-kind* :agent
                       nshell.presentation::*assistant-model-event-handler*
                       (lambda (event) (declare (ignore event))))
                 (with-temporary-functions
                     (('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
                      ('nshell.infrastructure.terminal:read-key-event
                       (lambda (&key interrupt-predicate)
                         (declare (ignore interrupt-predicate))
                         (when (= 1 (incf reads)) (input-key-event key))))
                      ('nshell.presentation::process-output-event
                       (lambda (event) (setf output event))))
                   (let ((continuation (nshell.presentation::read-key-cont)))
                     (and (functionp continuation)
                          (progn (funcall continuation)
                                 (and (eq (if (eq key :ctrl-c) :ask-cancel-turn nil) output)
                                      (= (if (eq key :ctrl-c) 1 2) reads))))))))))
      (expect t :to-be (check-key :ctrl-c))
      (expect t :to-be (check-key :left))
      (check-property (:trials 50)
          ((index (gen-in-range 0 4)))
        (check-key (nth index '(:ctrl-c :left :right :up :down))))))

  ;; Fixed recovery decisions and generated buffers share the crash check.
  (it "ends-input-processing-only-when-crash-recovery-requests-it"
    (flet ((check-crash (buffer end-p)
             (with-repl-test-state
               (let ((ended 0) (valid-result nil))
                 (setf nshell.presentation::*input-state* (input-state :buffer buffer))
                 (with-temporary-functions
                     (('nshell.presentation:reduce-input-state
                       (lambda (state event)
                         (declare (ignore state event))
                         (error "fixture failure")))
                      ('nshell.presentation::%record-crash-log
                       (lambda (crash stream) (declare (ignore crash stream))))
                      ('nshell.presentation::%note-interactive-crash
                       (lambda (crash) (declare (ignore crash)) end-p))
                      ('nshell.presentation::%end-session-after-crash
                       (lambda () (incf ended) :ended)))
                   (let ((output
                           (capture-standard-output
                             (let ((continuation
                                     (nshell.presentation::%process-input-event
                                      (input-key-event :ctrl-f))))
                               (setf valid-result
                                     (if end-p (eq :ended continuation)
                                         (functionp continuation)))))))
                     (and valid-result
                          (search "input processing failed; input was preserved" output)
                          (= (if end-p 1 0) ended))))))))
      (expect t :to-be (not (null (check-crash "kept" nil))))
      (expect t :to-be (not (null (check-crash "kept" t))))
      (check-property (:trials 50)
          ((buffer (gen-shell-variable-name)))
        (and (check-crash buffer nil) (check-crash buffer t)))))

  ;; Fixed and generated Vi settings share the reader argument checks.
  (it "passes-vi-mode-to-the-terminal-reader"
    (flet ((check-reader (vi-mode-p)
             (with-repl-test-state
               (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
                 (let ((nshell.presentation::*vi-mode-enabled* vi-mode-p)
                       (idle (lambda () nil))
                       (calls nil))
                   (with-temporary-function
                       ('nshell.infrastructure.terminal:read-key-event
                        (lambda (&key interrupt-predicate idle-predicate vi-mode-p)
                          (push (list interrupt-predicate idle-predicate vi-mode-p) calls)
                          :fixture))
                     (and (eq :fixture
                              (nshell.presentation::%read-key-event-for-current-mode nil))
                          (eq :fixture
                              (nshell.presentation::%read-key-event-for-current-mode nil idle))
                          (equal (list (list nil idle vi-mode-p) (list nil nil vi-mode-p))
                                 calls))))))))
      (expect t :to-be (check-reader t))
      (check-property (:trials 50)
          ((index (gen-in-range 0 1)))
        (check-reader (zerop index)))))

  ;; Fixed and generated interrupt kinds share the event tag checks.
  (it "tags-interrupt-events-while-reading"
    (flet ((check-interrupt (kind)
             (with-repl-test-state
               (let ((resize-count 0) (captured nil))
                 (with-temporary-functions
                     (('nshell.infrastructure.acl:consume-shell-termination-status
                       (lambda () nil))
                      ('nshell.infrastructure.acl:consume-terminal-resize-p
                       (lambda () (and (eq kind :terminal-resize)
                                       (> (incf resize-count) 1))))
                      ('nshell.infrastructure.acl:consume-sigint-received-p
                       (lambda () (eq kind :sigint)))
                      ('nshell.infrastructure.acl:consume-git-status-update-p
                       (lambda () (eq kind :git-status-update)))
                      ('nshell.infrastructure.terminal:read-key-event
                       (lambda (&key interrupt-predicate)
                         (setf captured (funcall interrupt-predicate))
                         (input-key-event :char #\x))))
                   (nshell.presentation::read-key-cont)
                   (if (eq kind :sigint)
                       (eq t captured)
                       (and (nshell.domain.input:key-event-p captured)
                            (eq :ignore (nshell.domain.input:key-event-type captured))
                            (eq t (getf (nshell.domain.input:key-event-data captured) kind)))))))))
      (dolist (kind '(:terminal-resize :git-status-update :sigint))
        (expect t :to-be (check-interrupt kind)))
      (check-property (:trials 50)
          ((index (gen-in-range 0 2)))
        (check-interrupt (nth index '(:terminal-resize :git-status-update :sigint))))))

  ;; Fixed input: four consecutive events, 500 ms apart, refresh the deadline.
  ;; Property: four events at generated intervals below the timeout refresh it.
  (it "does-not-time-out-while-response-events-continue"
    (flet ((continues-p (interval-ms)
             (with-repl-test-state
               (let ((clock 0) (stop-count 0) (poll-count 0))
                 (setf nshell.presentation::*assistant-turn-generation* 7
                       nshell.presentation::*assistant-turn-started-at* 0
                       nshell.presentation::*assistant-last-event-at* 0
                       nshell.feature.assistant:*assistant-boundaries*
                       (nshell.feature.assistant:make-assistant-boundary-context
                        (nshell.feature.assistant:make-assistant-model-boundary
                         :start-fn (lambda () t)
                         :request-fn (lambda (generation payload)
                                       (declare (ignore generation payload)) t)
                         :poll-fn (lambda (generation)
                                    (declare (ignore generation))
                                    (incf poll-count)
                                    (values (nshell.feature.assistant::make-assistant-model-event
                                             7 :assistant nil) t))
                         :stop-fn (lambda () (incf stop-count) t)
                         :status-fn (lambda () '(:state :ready)))))
                 (let ((nshell.feature.assistant:+assistant-sidecar-response-timeout-seconds+ 1))
                   (with-temporary-function
                       ('nshell.presentation::boundary-monotonic (lambda () clock))
                     (and (loop for index below 4
                                for now = (round (* index interval-ms
                                                    internal-time-units-per-second) 1000)
                                always (progn
                                         (setf clock now)
                                         (and (nshell.feature.assistant:assistant-model-event-p
                                               (nshell.presentation::%poll-assistant-model-event))
                                              (eql now nshell.presentation::*assistant-last-event-at*))))
                          (= stop-count 0)
                          (= poll-count 4))))))))
      (expect t :to-be (continues-p 500))
      (check-property (:trials 50)
          ((interval-ms (gen-in-range 100 500)))
        (continues-p interval-ms))))

  ;; Each trial polls once at its generated time; the fixed sequence above
  ;; checks successive deadline refreshes.
  ;; Property: with *assistant-last-event-at* not after now, the poll expires
  ;; exactly when the gap reaches timeout-seconds * internal-time-units-per-second.
  (it "stops-at-the-response-deadline-and-delivers-events-before-it"
    (with-repl-test-state
      (let ((clock 0) (stop-count 0) (poll-count 0) (polled-generation nil))
        (with-temporary-function
            ('nshell.presentation::boundary-monotonic (lambda () clock))
          (check-property (:trials 100)
              ((generation (gen-in-range 1 50))
               (last-event-at (gen-in-range 0 (* 10 internal-time-units-per-second)))
               (timeout-seconds (gen-in-range 1 10))
               (elapsed-milliseconds (gen-in-range 0 20000)))
            (let* ((now (+ last-event-at
                           (round (* elapsed-milliseconds
                                     internal-time-units-per-second)
                                  1000)))
                   (expired-p (>= elapsed-milliseconds (* 1000 timeout-seconds))))
              (setf clock now
                    nshell.presentation::*assistant-turn-generation* generation
                    nshell.presentation::*assistant-last-event-at* last-event-at
                    stop-count 0
                    poll-count 0
                    polled-generation nil
                    nshell.feature.assistant:*assistant-boundaries*
                    (nshell.feature.assistant:make-assistant-boundary-context
                     (nshell.feature.assistant:make-assistant-model-boundary
                      :start-fn (lambda () t)
                      :request-fn (lambda (polled payload)
                                    (declare (ignore polled payload))
                                    t)
                      :poll-fn (lambda (polled)
                                 (setf polled-generation polled)
                                 (incf poll-count)
                                 (values
                                  (nshell.feature.assistant::make-assistant-model-event
                                   generation :assistant '("text" . "continued"))
                                  t))
                      :stop-fn (lambda () (incf stop-count) t)
                      :status-fn (lambda () '(:state :ready)))))
              (let ((nshell.feature.assistant:+assistant-sidecar-response-timeout-seconds+
                      timeout-seconds))
                (let ((event (nshell.presentation::%poll-assistant-model-event)))
                  (and (nshell.feature.assistant:assistant-model-event-p event)
                       (eql now nshell.presentation::*assistant-last-event-at*)
                       (if expired-p
                           (and (= 0 poll-count)
                                (= 1 stop-count)
                                (eq :stream-error
                                    (nshell.feature.assistant:assistant-model-event-kind event)))
                           (and (= 1 poll-count)
                                (= 0 stop-count)
                                (eql generation polled-generation)
                                (eql generation
                                     (nshell.feature.assistant:assistant-model-event-generation
                                      event))
                                (eq :assistant
                                    (nshell.feature.assistant:assistant-model-event-kind
                                     event)))))))))))))

  ;; Retained: the exact localized timeout message is a fixed output contract.
  ;; A silent sidecar past the deadline stops once and delivers the
  ;; exact "AI 応答がタイムアウトしました（1 秒）" stream error without polling.
  (it "stops-and-delivers-a-terminal-event-after-response-silence"
    (with-repl-test-state
      (let ((clock internal-time-units-per-second)
            (stop-count 0)
            (poll-count 0))
        (setf nshell.presentation::*assistant-turn-generation* 7
              nshell.presentation::*assistant-turn-started-at* 0
              nshell.presentation::*assistant-last-event-at* 0
              nshell.feature.assistant:*assistant-boundaries*
                (nshell.feature.assistant:make-assistant-boundary-context
                 (nshell.feature.assistant:make-assistant-model-boundary
                  :start-fn (lambda () t)
                  :request-fn (lambda (generation payload)
                                (declare (ignore generation payload)) t)
                  :poll-fn (lambda (generation)
                             (declare (ignore generation))
                             (incf poll-count)
                             (values nil nil))
                  :stop-fn (lambda () (incf stop-count) t)
                  :status-fn (lambda () '(:state :ready)))))
        (let ((nshell.feature.assistant:+assistant-sidecar-response-timeout-seconds+ 1))
          (with-temporary-functions
              (('nshell.presentation::boundary-monotonic (lambda () clock)))
            (let ((event (nshell.presentation::%poll-assistant-model-event)))
              (expect poll-count :to-be 0)
              (expect stop-count :to-be 1)
              (expect (nshell.feature.assistant:assistant-model-event-kind event)
                      :to-be :stream-error)
              (expect (cdr (assoc "message"
                                  (nshell.feature.assistant:assistant-model-event-payload event)
                                  :test #'string=))
                      :to-equal "AI 応答がタイムアウトしました（1 秒）")))))))

  ;; Fixed input: generation 1 is stale when the current generation is 2.
  ;; Property: the immediately preceding generation is discarded for any generated turn.
  (it "returns nil for a stale model event"
    (flet ((stale-discarded-p (generation)
             (with-repl-test-state
               (let ((poll-count 0) (polled-generation nil))
                 (setf nshell.presentation::*assistant-turn-generation* generation
                       nshell.presentation::*assistant-last-event-at* nil)
                 (with-temporary-functions
                     (('nshell.presentation::boundary-monotonic (lambda () 100))
                      ('nshell.feature.assistant:assistant-model-poll
                       (lambda (polled)
                         (setf polled-generation polled)
                         (incf poll-count)
                         (list :status :event
                               :value (nshell.feature.assistant::make-assistant-model-event
                                       (1- generation) :assistant '("text" . "stale"))))))
                   (and (null (nshell.presentation::%poll-assistant-model-event))
                        (eql generation polled-generation)
                        (= 1 poll-count)
                        (null nshell.presentation::*assistant-last-event-at*)))))))
      (expect t :to-be (stale-discarded-p 2))
      (check-property (:trials 50)
          ((generation (gen-in-range 1 1000)))
        (stale-discarded-p generation))))

  ;; Fixed cases cover matching and stale generations with the same checks.
  ;; Property: read-key-cont delivers a polled model event exactly when its
  ;; generation equals *assistant-turn-generation*, and otherwise processes the
  ;; following key.
  ;; Retained: the property did not demonstrate detection in mutation comparison.
  (it "delivers-a-current-generation-model-event-through-the-repl-loop"
    (expect t :to-be
            (%test-repl-poll-delivery 7 7 :assistant '("text" . "current")))
    (check-property (:trials 50)
        ((turn-generation (gen-in-range 0 1000))
         (event-generation (gen-in-range 0 1000)))
      (%test-repl-poll-delivery turn-generation event-generation
                                :assistant '("text" . "generated"))))

  ;; Fixed stale input uses the same delivery check as the generated property above.
  (it "discards-a-stale-model-event-before-processing-the-next-key"
    (expect t :to-be
            (%test-repl-poll-delivery 2 1 :result '("command" . "old"))))

  ;; Fixed input: an interrupt predicate result that is not a signal is forwarded as
  ;; the read event instead of entering signal handling.
  (it "forwards-a-non-signal-interrupt-event-without-changing-signal-input"
    (flet ((forwards-p (generation)
             (let ((event (nshell.feature.assistant::make-assistant-model-event
                           generation :assistant nil)))
               (with-input-from-string (*standard-input* "x")
                 (let ((first-p t))
                   (eq event
                       (nshell.infrastructure.terminal:read-key-event
                        :interrupt-predicate
                        (lambda ()
                          (when first-p
                            (setf first-p nil)
                            event)))))))))
      (expect t :to-be (forwards-p 4))
      (check-property (:trials 50)
          ((generation (gen-in-range 0 1000)))
        (forwards-p generation)))))

(describe "repl-assistant-cancel-tests"
  ;; Fixed input: Ctrl-C while the sidecar reports :starting stops it exactly
  ;; once through the read-key path; the test checks the continuation is callable
  ;; and that calling it stops the sidecar the expected number of times.
  (it "cancels-a-starting-sidecar-through-the-read-key-path"
    (flet ((check-cancel (status expected-stops)
             (with-repl-test-state
               (with-repl-input-state (:mode :ask-waiting :buffer "question" :cursor-pos 8)
                 (let* ((stop-count 0)
                        (boundary
                          (nshell.feature.assistant:make-assistant-model-boundary
                           :start-fn (lambda () t)
                           :request-fn (lambda (generation payload)
                                         (declare (ignore generation payload)) t)
                           :poll-fn (lambda (generation)
                                      (declare (ignore generation)) (values nil nil))
                           :stop-fn (lambda () (incf stop-count) t)
                           :status-fn (lambda () (list :state status)))))
                   (setf nshell.feature.assistant:*assistant-boundaries*
                         (nshell.feature.assistant:make-assistant-boundary-context boundary)
                         nshell.presentation::*assistant-request-kind* :ask
                         nshell.presentation::*assistant-model-event-handler*
                         (lambda (event) (declare (ignore event))))
                   (with-temporary-functions
                       (('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
                        ('nshell.infrastructure.terminal:read-key-event
                         (lambda (&key interrupt-predicate)
                           (declare (ignore interrupt-predicate))
                           (input-key-event :ctrl-c)))
                        ('nshell.presentation::render-prompt-cont (lambda () nil)))
                     (let ((continuation (nshell.presentation::read-key-cont)))
                       (and (functionp continuation)
                            (progn (funcall continuation) (= expected-stops stop-count))))))))))
      (expect t :to-be (check-cancel :starting 1))
      (check-property (:trials 50)
          ((starting-p (gen-in-range 0 1)))
        (check-cancel (if (zerop starting-p) :ready :starting) starting-p))))
  (it "s07-agent-cancel-startup-and-new-proposal"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "first delayed startup")
        (let* ((stop-count 0) (panel nil)
               (boundary (nshell.feature.assistant:make-assistant-model-boundary
                          :start-fn (lambda () t)
                          :request-fn (lambda (generation payload) (declare (ignore generation payload)) t)
                          :poll-fn (lambda (generation) (declare (ignore generation)) (values nil nil))
                          :stop-fn (lambda () (incf stop-count) t)
                          :status-fn (lambda () (list :state :starting)))))
          (setf nshell.feature.assistant:*assistant-boundaries*
                (nshell.feature.assistant:make-assistant-boundary-context boundary)
                nshell.presentation::*agent-session* (nshell.application:make-agent-session "first delayed startup")
                nshell.presentation::*assistant-request-kind* :agent
                nshell.presentation::*assistant-model-event-handler* #'nshell.presentation::%handle-agent-model-event)
          (with-temporary-functions
              (('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
               ('nshell.infrastructure.terminal:read-key-event
                (lambda (&key interrupt-predicate) (declare (ignore interrupt-predicate)) (input-key-event :ctrl-c)))
               ('nshell.presentation::render-transient-panel
                (lambda (content &rest args) (declare (ignore args)) (setf panel content)))
               ('nshell.presentation::render-prompt-cont (lambda () nil)))
            (let ((continuation (nshell.presentation::read-key-cont)))
              (expect (functionp continuation) :to-be-truthy)
              (funcall continuation))
            (expect 1 :to-be stop-count)
            (expect (some (lambda (line) (search "agent: canceled" line)) panel) :to-be-truthy)
            (expect nil :to-be nshell.presentation::*agent-session*)
            (setf nshell.presentation::*agent-session* (nshell.application:make-agent-session "new request"))
            (nshell.presentation::%handle-agent-model-event
             (nshell.feature.assistant::make-assistant-model-event
              2 :result '(("command" . "echo S07_CANCEL_RECOVERY_RESULT"))))
            (expect (some (lambda (line) (search "echo S07_CANCEL_RECOVERY_RESULT" line)) panel) :to-be-truthy))))))

  ;; A second cancel inside the window stops and restarts the sidecar.
  ;; The fixed zero-based clock and generated clock offsets use the same checks.
  (it "keeps-the-sidecar-on-the-first-cancel-and-restarts-it-on-the-second"
    (flet ((check-window (started-at)
             (with-repl-test-state
               (with-repl-input-state (:mode :ask-waiting :buffer "question" :cursor-pos 8)
                 (let* ((clock started-at) (start-count 0) (stop-count 0)
                        (boundary
                          (nshell.feature.assistant:make-assistant-model-boundary
                           :start-fn (lambda () (incf start-count) t)
                           :request-fn (lambda (generation payload)
                                         (declare (ignore generation payload)) t)
                           :poll-fn (lambda (generation)
                                      (declare (ignore generation)) (values nil nil))
                           :stop-fn (lambda () (incf stop-count) t))))
                   (setf nshell.feature.assistant:*assistant-boundaries*
                         (nshell.feature.assistant:make-assistant-boundary-context boundary))
                   (with-temporary-functions
                       (('nshell.presentation::boundary-monotonic (lambda () clock))
                        ('nshell.presentation::render-prompt-cont (lambda () nil)))
                     (let ((continuation (nshell.presentation::process-output-event :ask-cancel-turn)))
                       (when continuation (funcall continuation)))
                     (let ((first-ok (and (= stop-count 0) (= start-count 0)
                                          (= nshell.presentation::*assistant-turn-generation* 1)
                                          (eql started-at nshell.presentation::*assistant-last-cancel-at*))))
                       (setf clock (+ started-at internal-time-units-per-second))
                       (let ((continuation (nshell.presentation::process-output-event :ask-cancel-turn)))
                         (when continuation (funcall continuation)))
                       (and first-ok
                            (= stop-count 1) (= start-count 1)
                            (= nshell.presentation::*assistant-turn-generation* 2)
                            (eq :insert (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
                            (null nshell.presentation::*assistant-last-cancel-at*)))))))))
      (expect t :to-be (check-window 0))
      (check-property (:trials 50)
          ((started-at (gen-in-range 0 (* 10 internal-time-units-per-second))))
        (check-window started-at))))

  ;; Fixed and generated start times share the second Ctrl-C event check.
  (it "recognizes-the-second-control-c-as-a-cancel-turn-event"
    (flet ((check-event (started-at)
             (with-repl-test-state
               (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
                 (let ((output-event nil))
                   (setf nshell.presentation::*assistant-last-cancel-at* started-at)
                   (with-temporary-functions
                       (('nshell.presentation::boundary-monotonic
                         (lambda () (+ started-at internal-time-units-per-second)))
                        ('nshell.infrastructure.acl:consume-terminal-resize-p
                         (lambda () nil))
                        ('nshell.feature.assistant:assistant-model-poll
                         (lambda (generation)
                           (declare (ignore generation))
                           (list :status :empty)))
                        ('nshell.infrastructure.terminal:read-key-event
                         (lambda (&key interrupt-predicate)
                           (declare (ignore interrupt-predicate))
                           (input-key-event :ctrl-c)))
                        ('nshell.presentation::process-output-event
                         (lambda (event) (setf output-event event)))
                        ('nshell.presentation::render-prompt-cont
                         (lambda () nil)))
                     (let ((continuation (nshell.presentation::read-key-cont)))
                       (and (functionp continuation)
                            (progn (funcall continuation)
                                   (eq :ask-cancel-turn output-event))))))))))
      (expect t :to-be (check-event 0))
      (check-property (:trials 50)
          ((started-at (gen-in-range 0 (* 10 internal-time-units-per-second))))
        (check-event started-at)))))
