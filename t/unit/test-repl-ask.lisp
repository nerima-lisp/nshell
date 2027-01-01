(in-package #:nshell/test)

(describe "Structured provider explanations"
  (it "separates diagnosis labels without changing other responses or literal paths"
    (dolist (reason (list "原因: C:\\new\\name\\n確認：パス"
                          "原因: C:\\new\\name確認：パス"
                          "原因: C:\\new\\name 確認：パス"
                          (format nil "原因: C:\\new\\name~%確認：パス")))
      (let* ((payload (nshell.feature.assistant::assistant-proposal-result-payload
                       (list (cons "reason" reason))))
             (nshell.presentation::*assistant-request-kind* :why))
        (expect (nshell.presentation::%assistant-explain-text payload)
                :to-equal (format nil "原因: C:\\new\\name~%確認：パス"))
        (let ((nshell.presentation::*assistant-request-kind* :ask))
          (expect (nshell.presentation::%assistant-explain-text payload) :to-equal reason)))))
  (it "displays the reason without accepting the proposed command"
    (check-property (:trials 30) ((length (gen-in-range 1 80)))
      (let* ((reason (make-string length :initial-element #\a))
             (payload (nshell.feature.assistant::assistant-proposal-result-payload
                       (list (cons "reason" reason) (cons "command" "false")
                             (cons "risk" "low")))))
        (and (equal reason (nshell.presentation::%assistant-explain-text payload))
             (null (nshell.presentation::%assistant-explain-candidates payload)))))))

(describe "AI panel explanation integration" (it "opens the suggested next step in the panel"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "question" :cursor-pos 8)
        (let ((event (nshell.feature.assistant::make-assistant-model-event
                      1 :result (quote (("explanation" . "A diagnostic") ("structured_output" . (("next_steps" . ("echo panel-test")))))))))
          (with-temporary-functions
              (((quote nshell.presentation::render-transient-panel) (lambda (&rest args) (declare (ignore args))))
               ((quote nshell.presentation::render-prompt-cont) (lambda () nil)))
            (nshell.presentation::%handle-explain-result event))
          (expect :ai-panel :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
          (progn (expect "question" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)) (expect "echo panel-test" :to-equal (nshell.presentation::input-state-panel-proposal nshell.presentation::*input-state*)))))))
  (it "routes ai why and ai explain to their entry handlers"
    (dolist (case (list (list "ai why" :why) (list "ai why " :why) (list "ai explain" :explain) (list "ai explain echo hi" :explain)))
      (with-repl-test-state
        (with-repl-input-state (:mode :insert :buffer (first case) :cursor-pos (length (first case)))
          (let ((entry nil))
            (with-temporary-functions
                (((quote nshell.presentation::clear-rendered-completions) (lambda () nil))
                 ((quote nshell.presentation::clear-rendered-search-results) (lambda () nil))
                 ((quote nshell.presentation::%start-ai-why) (lambda () (setf entry :why)))
                 ((quote nshell.presentation::%start-ai-explain) (lambda (text) (declare (ignore text)) (setf entry :explain))))
              (nshell.presentation::%process-execute-output-event))
            (expect (second case) :to-be entry))))))
  (it "shows a local diagnosis before calling a provider"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
        (let ((panel nil) (submitted nil) (nshell.presentation::*last-exit-code* 127))
          (with-temporary-functions
              (((quote nshell.presentation::%open-ai-panel) (lambda (text &key context) (declare (ignore text)) (setf panel context)))
               ((quote nshell.presentation::process-output-event) (lambda (event) (setf submitted event))))
            (expect (functionp (nshell.presentation::%start-ai-why)) :to-be-truthy))
          (expect nil :to-be submitted)
          (expect (search "diagnose/not-found" panel) :to-be-truthy)))))
  (progn
  (it "sends unmatched failures to the provider"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
        (let ((submitted nil) (nshell.presentation::*last-exit-code* 1)
              (nshell.presentation::*last-command-text* "false"))
          (with-temporary-functions (((quote nshell.presentation::process-output-event) (lambda (event) (setf submitted event))))
            (nshell.presentation::%start-ai-why))
          (expect :ask-submit :to-be submitted)))))
  (it "reports no failure without contacting the provider"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
        (let ((panel nil) (submitted nil) (nshell.presentation::*last-exit-code* 0)
              (nshell.presentation::*last-command-text* "true"))
          (with-temporary-functions (((quote nshell.presentation::%open-ai-panel) (lambda (text &key context) (declare (ignore text)) (setf panel context)))
                                     ((quote nshell.presentation::process-output-event) (lambda (event) (setf submitted event))))
            (nshell.presentation::%start-ai-why))
          (expect nil :to-be submitted)
          (expect (search "直前の失敗がありません" panel) :to-be-truthy))))))
  (it "offers the typo fix as a panel proposal"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
        (let ((proposal nil) (panel nil) (nshell.presentation::*last-exit-code* 127)
              (nshell.presentation::*last-command-text* "gti status"))
          (with-temporary-functions
              (((quote nshell.presentation::%repl-known-command-names) (lambda () (list "git")))
               ((quote nshell.presentation::%open-ai-panel) (lambda (text &key context) (setf proposal text panel context))))
            (nshell.presentation::%start-ai-why))
          (expect "git status" :to-equal proposal)
          (expect (search "diagnose/typo" panel) :to-be-truthy)))))
  (it "does not suggest a typo for known commands or compound input"
    (with-temporary-functions
        (((quote nshell.presentation::%repl-known-command-names) (lambda () (list "git" "gti"))))
      (expect nil :to-be (nshell.presentation::%diagnose-repl-typo "git status" 127))
      (expect nil :to-be (nshell.presentation::%diagnose-repl-typo "gto | git status" 127))))
  (it "diagnoses a syntax error in the previous input"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
        (let ((panel nil) (nshell.presentation::*last-exit-code* 2)
              (nshell.presentation::*last-command-text* "echo && ; next"))
          (with-temporary-functions
              (((quote nshell.presentation::%open-ai-panel) (lambda (text &key context) (declare (ignore text)) (setf panel context))))
            (nshell.presentation::%start-ai-why))
          (expect (search "diagnose/syntax" panel) :to-be-truthy)))))
  (it "diagnoses a missing command path without captured output"
    (host-kit:with-temporary-directory (directory)
      (with-repl-test-state
        (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
          (let ((panel nil) (nshell.presentation::*last-exit-code* 127)
                (nshell.presentation::*last-command-text* (namestring (merge-pathnames "missing-command" directory))))
            (with-temporary-functions
                (((quote nshell.presentation::%open-ai-panel) (lambda (text &key context) (declare (ignore text)) (setf panel context))))
              (nshell.presentation::%start-ai-why))
            (expect (search "diagnose/missing-path" panel) :to-be-truthy))))))
  (it "shows parsed forms effects and risk in local explanations"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "ai explain echo hi" :cursor-pos 18)
        (let ((panel nil))
          (with-temporary-functions
              (((quote nshell.presentation::%open-ai-panel) (lambda (text &key context) (declare (ignore text)) (setf panel context))))
            (expect (functionp (nshell.presentation::%start-ai-explain "echo hi")) :to-be-truthy))
          (dolist (label (list "Forms:" "Effects:" "Risk:" "Rule:"))
            (expect (search label panel) :to-be-truthy))))))
  (it "routes question prefixes and leaves glob input to the shell"
    (dolist (case (list (list "? list files" :ask-submit "list files") (list "?foo" :execute "?foo")))
      (with-repl-test-state
        (with-repl-input-state (:mode :insert :buffer (first case) :cursor-pos (length (first case)))
          (let ((kind nil) (value nil))
            (with-temporary-functions
                (((quote nshell.presentation::clear-rendered-completions) (lambda () nil))
                 ((quote nshell.presentation::clear-rendered-search-results) (lambda () nil))
                 ((quote nshell.presentation::process-output-event) (lambda (event) (setf kind event value (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))))
                 ((quote nshell.presentation::%execute-command-line) (lambda (text) (setf kind :execute value text))))
              (nshell.presentation::%process-execute-output-event))
            (expect (second case) :to-be kind)
            (expect (third case) :to-equal value))))))
  (progn
  (it "decodes Alt-W"
    (expect :alt-w :to-be (nshell.domain.input:key-event-type (nshell.infrastructure.terminal::decode-meta-key #\w))))
  (it "decodes Alt-P for command palette" (expect :alt-p :to-be (nshell.domain.input:key-event-type (nshell.infrastructure.terminal::decode-meta-key #\p))))
  (it "ignores Alt-W while an agent request is active"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "" :cursor-pos 0)
        (let ((called nil) (events (list (input-key-event :alt-w)))
              (handler (lambda (event) (declare (ignore event)))))
          (setf nshell.presentation::*running* t
                nshell.presentation::*assistant-request-kind* :agent
                nshell.presentation::*assistant-model-event-handler* handler)
          (with-temporary-functions (((quote nshell.infrastructure.acl:consume-terminal-resize-p) (lambda () nil))
                                     ((quote nshell.presentation::%read-key-event-for-current-mode) (lambda (&rest args) (declare (ignore args)) (pop events)))
                                     ((quote nshell.presentation::%start-ai-why) (lambda () (setf called t))))
            (funcall (nshell.presentation::read-key-cont)))
          (expect nil :to-be called)
          (expect :agent :to-be nshell.presentation::*assistant-request-kind*)
          (expect handler :to-be nshell.presentation::*assistant-model-event-handler*)))))))

(describe "AI panel actions"
  (it "moves a proposal to the editable input on Alt-E"
    (with-repl-test-state
      (with-repl-input-state (:mode :ai-panel :buffer "original" :cursor-pos 8 :panel-proposal "echo panel-test")
        (with-temporary-functions
            (((quote nshell.presentation::clear-rendered-transient-panel) (lambda () nil))
             ((quote nshell.presentation::render-prompt-cont) (lambda () nil)))
          (nshell.presentation::%process-ai-panel-output-event :panel-edit))
        (expect :insert :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
        (expect "echo panel-test" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)))))
  (it "executes the displayed proposal on Enter"
    (with-repl-test-state
      (with-repl-input-state (:mode :ai-panel :buffer "original" :cursor-pos 8 :panel-proposal "echo panel-test")
        (let ((executed nil)
              (nshell.presentation::*ai-panel-snapshot*
                (nshell.presentation::%ai-panel-assessment-snapshot "echo panel-test")))
          (with-temporary-functions
              (((quote nshell.presentation::clear-rendered-transient-panel) (lambda () nil))
               ((quote nshell.presentation::%execute-command-line) (lambda (text) (setf executed text))))
            (nshell.presentation::%process-ai-panel-output-event :panel-execute))
          (expect "echo panel-test" :to-equal executed)))))
  (it "redisplays a proposal when its assessment changed"
    (with-repl-test-state
      (with-repl-input-state (:mode :ai-panel :buffer "original" :cursor-pos 8 :panel-proposal "echo panel-test")
        (let ((executed nil) (redrawn nil) (nshell.presentation::*ai-panel-snapshot* (list :outdated)))
          (with-temporary-functions
              (((quote nshell.presentation::%render-ai-panel) (lambda () (setf redrawn t)))
               ((quote nshell.presentation::%execute-command-line) (lambda (text) (declare (ignore text)) (setf executed t))))
            (nshell.presentation::%process-ai-panel-output-event :panel-execute))
          (expect nil :to-be executed)
          (expect t :to-be redrawn)))))
  (it "keeps blocked explanation candidates out of the input on Alt-E"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "keep" :cursor-pos 4)
        (let ((redraws 0))
          (with-temporary-functions
              (((quote nshell.presentation::render-transient-panel)
                (lambda (&rest args) (declare (ignore args)) (incf redraws)))
               ((quote nshell.presentation::render-prompt-cont) (lambda () nil)))
            (nshell.presentation::%handle-explain-result
             (nshell.feature.assistant::make-assistant-model-event
              1 :result (quote (("explanation" . "diagnostic")
                                ("structured_output" . (("next_steps" . ("("))))))))
            (expect :block :to-be
                    (second (nshell.presentation::%ai-panel-assessment-snapshot
                             (nshell.presentation::input-state-panel-proposal
                              nshell.presentation::*input-state*))))
            (nshell.presentation::%process-ai-panel-output-event :panel-edit)
            (expect :ai-panel :to-be
                    (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
            (expect "keep" :to-equal
                    (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
            (expect 2 :to-equal redraws)))))))

(describe "AI panel proposal integration"
  (it "opens a modal panel without replacing the input"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "question" :cursor-pos 8 :ask-original-buffer "unfinished" :ask-original-cursor 10)
        (let ((event (nshell.feature.assistant::make-assistant-model-event
                      1 :result (quote (("structured_output" . (("command" . "echo panel-test"))))))))
          (with-temporary-functions
              (((quote nshell.presentation::render-transient-panel) (lambda (&rest args) (declare (ignore args))))
               ((quote nshell.presentation::render-prompt-cont) (lambda () nil)))
            (nshell.presentation::%handle-ask-model-event event))
          (expect :ai-panel :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
          (expect "unfinished" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
          (expect "echo panel-test" :to-equal (nshell.presentation::input-state-panel-proposal nshell.presentation::*input-state*)))))))

(describe "repl-proposal-edit-regressions"
  (it "invalidates-approval-when-the-command-buffer-changes"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "rm file" :cursor-pos 7
                              :proposal-origin t)
        (let ((nshell.presentation::*assistant-command-approval*
                (cons "rm file" :pending)))
          (with-temporary-function
              ('nshell.presentation::process-output-event
               (lambda (event) (declare (ignore event)) nil))
            (nshell.presentation::%process-input-event (input-key-event :char #\x)))
          (expect "rm filex" :to-equal
                  (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
          (expect nil :to-be nshell.presentation::*assistant-command-approval*)))))
  (it "preserves-approval-when-only-the-cursor-moves"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "rm file" :cursor-pos 7
                              :proposal-origin t)
        (let ((nshell.presentation::*assistant-command-approval*
                (cons "rm file" :pending)))
          (with-temporary-function
              ('nshell.presentation::process-output-event
               (lambda (event) (declare (ignore event)) nil))
            (nshell.presentation::%process-input-event (input-key-event :left)))
          (expect 6 :to-be
                  (nshell.presentation:input-state-cursor-pos nshell.presentation::*input-state*))
          (expect '("rm file" . :pending) :to-equal
                  nshell.presentation::*assistant-command-approval*))))))

(describe "repl-rate-limit-regressions"
  (dolist (request-kind '(:ask :explain :agent))
    (dolist (status '("allowed" "allowed_warning"))
      (it (format nil "keeps-~A-waiting-after-~A" request-kind status)
        (with-repl-test-state
          (with-repl-input-state (:mode :ask-waiting :buffer "question" :cursor-pos 8)
            (let* ((nshell.presentation::*assistant-request-kind* request-kind)
                   (handler #'nshell.presentation::%handle-ask-model-event)
                   (event (nshell.feature.assistant::make-assistant-model-event
                           1 :rate-limit-event
                           `(("rate_limit_info" . (("status" . ,status)))))))
              (setf nshell.presentation::*assistant-model-event-handler* handler)
              (expect nil :to-be (nshell.presentation::%ask-model-terminal-event-p event))
              (funcall handler event)
              (expect :ask-waiting :to-be
                      (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
              (expect handler :to-be nshell.presentation::*assistant-model-event-handler*)
              (expect request-kind :to-be nshell.presentation::*assistant-request-kind*)))))))
  (it "treats-rejected-rate-limits-as-terminal"
    (expect (nshell.presentation::%ask-model-terminal-event-p
             (nshell.feature.assistant::make-assistant-model-event
              1 :rate-limit-event
              '(("rate_limit_info" . (("status" . "rejected"))))))
            :to-be-truthy)))

(describe "repl-ask-request-tests"
  (it "starts-the-model-and-sends-the-natural-language-payload"
    (with-repl-test-state
      (setf nshell.presentation::*assistant-session-id* "test-session")
      (repl-test-set-env "API_TOKEN" "secret-value" t)
      (add-history-record nshell.presentation::*history*
                          "printf sk-12345678901234567890"
                          :exit-code 0
                          :duration-ms 37)
        (with-repl-input-state (:mode :ask-waiting
                              :buffer "show secret-value"
                              :cursor-pos 17)
        (host-kit:with-temporary-directory (audit-directory)
          (let* ((audit-path (merge-pathnames "ai-audit.jsonl" audit-directory))
                 (start-count 0)
                 (request-generation nil)
                 (request-payload nil)
                 (boundary
                   (nshell.feature.assistant:make-assistant-model-boundary
                    :start-fn (lambda ()
                                (incf start-count)
                                t)
                    :request-fn (lambda (generation payload)
                                  (setf request-generation generation
                                        request-payload payload)
                                  t)
                    :poll-fn (lambda (generation)
                               (declare (ignore generation))
                               (values nil nil))
                    :stop-fn (lambda ()
                               t))))
            (setf nshell.feature.assistant:*assistant-boundaries*
                  (nshell.feature.assistant:make-assistant-boundary-context
                   boundary))
            (let ((nshell.feature.assistant:*assistant-audit-file-path-override*
                    audit-path))
              (with-temporary-functions
                  (('nshell.infrastructure.acl:get-git-status
                    (lambda (directory)
                      (declare (ignore directory))
                      (values "main" nil)))
                   ('nshell.presentation::render-prompt-cont
                    (lambda () nil))
                   ('nshell.presentation::render-assistant-progress-panel
                    (lambda (started-at)
                      (declare (ignore started-at))
                      nil)))
                (let ((continuation
                        (nshell.presentation::process-output-event :ask-submit)))
                  (expect (functionp continuation) :to-be-truthy)
                  (expect 1 :to-be start-count)
                  (expect 1 :to-be request-generation)
                  (expect "user" :to-equal
                          (cdr (assoc "type" request-payload :test #'string=)))
                  (let ((message (cdr (assoc "message" request-payload
                                              :test #'string=))))
                    (expect "user" :to-equal
                            (cdr (assoc "role" message :test #'string=)))
                            (expect "show [REDACTED]" :to-equal
                                    (cdr (assoc "content" message :test #'string=))))
                  (let* ((context (cdr (assoc "context" request-payload
                                              :test #'string=)))
                         (environment-names
                           (cdr (assoc "environment-names" context
                                       :test #'string=)))
                         (printed (with-output-to-string (stream)
                                    (write request-payload :stream stream)))
                         (audit (host-kit:read-file-string audit-path)))
                    (expect (find "API_TOKEN" environment-names
                                  :test #'string=)
                            :to-be-truthy)
                    (expect nil :to-be (search "secret-value" printed))
                    (expect nil :to-be
                            (search "sk-12345678901234567890" printed))
                    (expect nil :to-be (search "secret-value" audit))
                    (expect nil :to-be
                            (search "sk-12345678901234567890" audit)))
                  (expect :ask-waiting :to-be
                          (nshell.presentation:input-state-mode
                           nshell.presentation::*input-state*))))))))))

  (it "renders-the-ask-suffix-and-includes-it-in-prompt-geometry"
    (with-repl-test-state
      (with-stable-repl-prompt (:text "PROMPT> " :width 8)
        (with-fixed-terminal-size (24 80)
          (with-repl-input-state (:mode :ask
                                  :buffer "hello"
                                  :cursor-pos 5)
            (let ((output
                    (capture-standard-output
                      (nshell.presentation::render-prompt-cont))))
              (expect (search "ask>" output) :to-be-truthy)
              (expect 13 :to-be
                      nshell.presentation::*prompt-rendered-prompt-width*)))))))

  (it "returns-to-insert-mode-after-a-terminal-model-event"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting
                              :buffer "question"
                              :cursor-pos 8)
        (let ((event
                (nshell.feature.assistant::make-assistant-model-event
                 1 :result nil)))
          (setf nshell.presentation::*assistant-turn-generation* 1
                nshell.presentation::*assistant-turn-started-at* 0
                nshell.presentation::*assistant-model-event-handler*
                  #'nshell.presentation::%handle-ask-model-event)
          (with-temporary-function
              ('nshell.presentation::render-prompt-cont
               (lambda () nil))
            (funcall nshell.presentation::*assistant-model-event-handler* event))
          (expect :insert :to-be
                  (nshell.presentation:input-state-mode
                   nshell.presentation::*input-state*))
          (expect nil :to-be
                  nshell.presentation::*assistant-model-event-handler*)
          (expect nil :to-be
                  nshell.presentation::*assistant-turn-started-at*))))))

(describe "repl-ask-proposal-tests"
  (it "moves-a-safe-result-and-keeps-one-undo-step" (with-repl-test-state (with-repl-input-state (:mode :ask-waiting :buffer "question" :cursor-pos 8) (let ((event (nshell.feature.assistant::make-assistant-model-event 1 :result (quote (("structured_output" . (("command" . "ls")))))))) (with-temporary-functions (((quote nshell.presentation::render-transient-panel) (lambda (&rest args) (declare (ignore args)))) ((quote nshell.presentation::render-prompt-cont) (lambda () nil)) ((quote nshell.presentation::clear-rendered-transient-panel) (lambda () nil))) (nshell.presentation::%handle-ask-model-event event) (expect "question" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)) (nshell.presentation::%process-ai-panel-output-event :panel-edit)) (expect "ls" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)) (expect t :to-be (nshell.presentation::input-state-proposal-origin nshell.presentation::*input-state*)) (multiple-value-bind (restored output) (nshell.presentation::undo-input-state nshell.presentation::*input-state*) (declare (ignore output)) (expect "question" :to-equal (nshell.presentation:input-state-buffer restored)))))))

  (it "shows-a-confirm-result-without-marking-it-confirmed"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "question" :cursor-pos 8)
        (let ((panel nil)
              (event (nshell.feature.assistant::make-assistant-model-event
                      1 :result (quote (("structured_output" . (("command" . "rm file"))))))))
          (with-temporary-functions
              (((quote nshell.presentation::render-transient-panel)
                (lambda (content &rest args) (declare (ignore args)) (setf panel content)))
               ((quote nshell.presentation::render-prompt-cont) (lambda () nil)))
            (nshell.presentation::%handle-ask-model-event event))
          (expect "question" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
          (expect "rm file" :to-equal (nshell.presentation::input-state-panel-proposal nshell.presentation::*input-state*))
          (expect nil :to-be nshell.presentation::*assistant-command-approval*)
          (expect (search "confirm" (first panel)) :to-be-truthy)))))

  (it "does-not-install-a-blocked-result-in-the-buffer"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting
                              :buffer "question"
                              :cursor-pos 8)
        (let ((event
                (nshell.feature.assistant::make-assistant-model-event
                 1 :result
                  '(("structured_output" .
                     (("command" . "rm -rf /"))))))
              (panel nil))
          (with-temporary-functions
              (('nshell.presentation::render-transient-panel
                (lambda (content &rest arguments)
                  (declare (ignore arguments))
                  (setf panel content)))
               ('nshell.presentation::render-prompt-cont
                (lambda () nil)))
            (nshell.presentation::%handle-ask-model-event event))
          (expect "" :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))
          (expect nil :to-be
                  (nshell.presentation::input-state-proposal-origin
                   nshell.presentation::*input-state*))
          (expect (search "block" (first panel)) :to-be-truthy)))))

  (it "does-not-install-a-parse-error-result-in-the-buffer"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting
                              :buffer "question"
                              :cursor-pos 8)
        (let ((event
                (nshell.feature.assistant::make-assistant-model-event
                 1 :result
                  '(("structured_output" .
                     (("command" . "unterminated '"))))))
              (panel nil))
          (with-temporary-functions
              (('nshell.presentation::render-transient-panel
                (lambda (content &rest arguments)
                  (declare (ignore arguments))
                  (setf panel content)))
               ('nshell.presentation::render-prompt-cont
                (lambda () nil)))
            (nshell.presentation::%handle-ask-model-event event))
          (expect "" :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))
          (expect (search "解釈できない提案" (first panel)) :to-be-truthy))))))

(describe "fr-004-explain-panel-contracts"
  (it "shows-explain-result-in-a-panel-without-replacing-the-edit-buffer"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting
                              :buffer "keep this input"
                              :cursor-pos 15)
        (let ((panel nil))
          (setf nshell.presentation::*assistant-request-kind* :explain)
          (with-temporary-functions
              (('nshell.presentation::render-transient-panel
                (lambda (content &rest arguments)
                  (declare (ignore arguments))
                  (setf panel content)))
               ('nshell.presentation::render-prompt-cont
                (lambda () nil)))
            (nshell.presentation::%handle-ask-model-event
             (nshell.feature.assistant::make-assistant-model-event
              1 :result
              '(("explanation" . "説明本文をここに表示")
                ("structured_output" .
                 (("next_steps" . ("ls"))))))))
          (expect (search "説明本文をここに表示" nshell.presentation::*ai-panel-context*) :to-be-truthy)
          (expect "keep this input"
                  :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))
          (expect nil :to-be
                  (search "説明本文をここに表示"
                          (nshell.presentation:input-state-buffer
                           nshell.presentation::*input-state*)))))))

  (it "shows-details-and-edits-only-on-Alt-E" (with-repl-test-state (with-repl-input-state (:mode :ask-waiting :buffer "original input" :cursor-pos 14) (let ((panel nil)) (setf nshell.presentation::*assistant-request-kind* :explain) (with-temporary-functions (((quote nshell.presentation::render-transient-panel) (lambda (lines &rest args) (declare (ignore args)) (setf panel lines))) ((quote nshell.presentation::render-prompt-cont) (lambda () nil)) ((quote nshell.presentation::clear-rendered-transient-panel) (lambda () nil))) (nshell.presentation::%handle-ask-model-event (nshell.feature.assistant::make-assistant-model-event 1 :result (quote (("explanation" . "diagnostic") ("structured_output" . (("next_steps" . ("echo panel-test" "echo alternative")))))))) (multiple-value-bind (state output) (nshell.presentation:reduce-input-state nshell.presentation::*input-state* (input-key-event :tab)) (setf nshell.presentation::*input-state* state) (nshell.presentation::%process-ai-panel-output-event output)) (expect (some (lambda (line) (search "diagnostic" line)) panel) :to-be-truthy) (expect "original input" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)) (nshell.presentation::%process-ai-panel-output-event :panel-edit) (expect "echo panel-test" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)) (expect t :to-be (nshell.presentation::input-state-proposal-origin nshell.presentation::*input-state*))))))))

(describe "repl-ask-confirmation-tests"
  (it "does-not-execute-a-confirm-proposal-before-the-second-enter"
    (with-repl-test-state
      (let ((nshell.presentation::*history-persistence-enabled-p* nil)
            (execute-count 0)
            (panel nil))
        (with-repl-input-state (:mode :insert
                                :buffer "rm file"
                                :cursor-pos 7
                                :proposal-origin t)
          (with-temporary-functions
              (('nshell.application:evaluate-reader-result-in-context
                (lambda (context reader-result)
                  (declare (ignore context reader-result))
                  (incf execute-count)
                  0))
               ('nshell.presentation::render-transient-panel
                (lambda (content &rest arguments)
                  (declare (ignore arguments))
                  (setf panel content)))
               ('nshell.presentation::render-prompt-cont
                (lambda () nil)))
            (capture-standard-output (nshell.presentation::process-output-event :execute))
            (expect 0 :to-be execute-count)
            (expect '("rm file" . :pending) :to-equal
                    nshell.presentation::*assistant-command-approval*)
            (expect (search "confirm" (first panel)) :to-be-truthy)
            (capture-standard-output (nshell.presentation::%process-ai-panel-output-event :panel-execute))
            (expect 1 :to-be execute-count)))))))

(defun %send-proposal-test-keys (&rest events)
  (with-temporary-function
      ('nshell.presentation::process-output-event
       (lambda (event) (declare (ignore event)) nil))
    (dolist (event events)
      (nshell.presentation::%process-input-event event))))

(describe "repl-proposal-cancel-regressions"
  (it "runs-a-typed-command-with-one-enter-after-ctrl-c-cancels-a-confirm-proposal"
    (with-repl-test-state
      (let ((nshell.presentation::*history-persistence-enabled-p* nil)
            (execute-count 0)
            (execution-origin nil)
            (panel nil))
        (with-repl-input-state (:mode :insert
                                :buffer "rm -rf target"
                                :cursor-pos 13
                                :proposal-origin t)
          (%send-proposal-test-keys (input-key-event :ctrl-c)
                                    (input-key-event :char #\l)
                                    (input-key-event :char #\s))
          (expect "ls" :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))
          (expect nil :to-be
                  (nshell.presentation::input-state-proposal-origin
                   nshell.presentation::*input-state*))
          (with-temporary-functions
              (('nshell.application:evaluate-reader-result-in-context
                (lambda (context reader-result)
                  (declare (ignore context reader-result))
                  (incf execute-count)
                  (setf execution-origin nshell.application:*execution-origin*)
                  0))
               ('nshell.presentation::render-transient-panel
                (lambda (content &rest arguments)
                  (declare (ignore arguments))
                  (setf panel content)))
               ('nshell.presentation::render-prompt-cont
                (lambda () nil)))
            (capture-process-output-event :execute)
            (expect 1 :to-be execute-count)
            (expect :typed :to-be execution-origin)
            (expect nil :to-be panel))))))
  (it "s02-proposal-awaits-approval-and-cancels"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "question")
        (let ((panel nil) (execute-count 0))
          (with-temporary-functions
              (((quote nshell.application:evaluate-reader-result-in-context)
                (lambda (context result) (declare (ignore context result)) (incf execute-count) 0))
               ((quote nshell.presentation::render-transient-panel)
                (lambda (content &rest args) (declare (ignore args)) (setf panel content)))
               ((quote nshell.presentation::render-prompt-cont) (lambda () nil)))
            (nshell.presentation::%handle-ask-model-event
             (nshell.feature.assistant::make-assistant-model-event
              1 :result (quote (("structured_output" . (("command" . "echo panel-test")))))))
            (expect (search "proposal" (first panel)) :to-be-truthy)
            (expect "echo panel-test" :to-equal (nshell.presentation::input-state-panel-proposal nshell.presentation::*input-state*))
            (expect 0 :to-be execute-count)
            (let ((continuation (nshell.presentation::%process-input-event (input-key-event :ctrl-c))))
              (when (functionp continuation) (funcall continuation)))
            (expect "question" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
            (expect 0 :to-be execute-count))))))
  (it "resets-the-proposal-origin-when-ctrl-c-clears-in-vi-command-mode"
    (with-repl-test-state
      (with-repl-input-state (:mode :vi-command
                              :buffer "rm -rf target"
                              :cursor-pos 12
                              :proposal-origin t)
        (%send-proposal-test-keys (input-key-event :ctrl-c))
        (expect "" :to-equal
                (nshell.presentation:input-state-buffer
                 nshell.presentation::*input-state*))
        (expect nil :to-be
                (nshell.presentation::input-state-proposal-origin
                 nshell.presentation::*input-state*)))))

  (it "restores-the-proposal-origin-when-undo-follows-ctrl-c"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert
                              :buffer "rm -rf target"
                              :cursor-pos 13
                              :proposal-origin t)
        (%send-proposal-test-keys (input-key-event :char #\x)
                                  (input-key-event :ctrl-c)
                                  (input-key-event :ctrl-underscore))
        (expect "rm -rf target" :to-equal
                (nshell.presentation:input-state-buffer
                 nshell.presentation::*input-state*))
        (expect t :to-be
                (nshell.presentation::input-state-proposal-origin
                 nshell.presentation::*input-state*)))))

  (it "clears-the-proposal-origin-when-ctrl-u-empties-the-buffer"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert
                              :buffer "rm -rf target"
                              :cursor-pos 13
                              :proposal-origin t)
        (let ((nshell.presentation::*assistant-command-approval*
                (cons "rm -rf target" :pending)))
          (%send-proposal-test-keys (input-key-event :ctrl-u))
          (expect "" :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))
          (expect nil :to-be
                  (nshell.presentation::input-state-proposal-origin
                   nshell.presentation::*input-state*))
          (%send-proposal-test-keys (input-key-event :ctrl-y))
          (expect "rm -rf target" :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))
          (expect t :to-be
                  (nshell.presentation::input-state-proposal-origin
                   nshell.presentation::*input-state*))
          (expect nil :to-be nshell.presentation::*assistant-command-approval*)))))

  (it "drops-the-proposal-on-the-first-enter-of-an-emptied-buffer"
    (with-repl-test-state
      (let ((nshell.presentation::*history-persistence-enabled-p* nil)
            (panel nil))
        (with-repl-input-state (:mode :insert
                                :buffer "rm -rf target"
                                :cursor-pos 13
                                :proposal-origin t)
          (%send-proposal-test-keys (input-key-event :ctrl-u))
          (with-temporary-functions
              (('nshell.presentation::render-transient-panel
                (lambda (content &rest arguments)
                  (declare (ignore arguments))
                  (setf panel content)))
               ('nshell.presentation::render-prompt-cont
                (lambda () nil)))
            (capture-standard-output
              (let ((continuation
                      (nshell.presentation::%process-input-event
                       (input-key-event :enter))))
                (when (functionp continuation)
                  (funcall continuation)))))
          (expect nil :to-be panel)
          (expect nil :to-be
                  (nshell.presentation::input-state-proposal-origin
                   nshell.presentation::*input-state*))
          (expect nil :to-be
                  (nshell.presentation::input-state-kill-ring
                   nshell.presentation::*input-state*)))))))

(describe "command-not-found-fallback-tests"
  (it "clears the saved ask mode when installing a proposal"
    (with-repl-test-state
      (setf nshell.presentation::*input-state*
            (nshell.presentation:make-input-state :mode :ask-waiting
                                                   :ask-original-mode :vi-command))
      (nshell.presentation::%install-assistant-proposal "echo hello")
      (expect :insert :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
      (expect :insert :to-be
              (nshell.presentation::input-state-ask-original-mode nshell.presentation::*input-state*))))
  (it "sends-the-missing-command-line-to-ask-with-one-key"
    (with-repl-test-state
      (with-temporary-output-file (audit-path)
        (let* ((start-count 0)
               (request-payload nil)
               (boundary
                 (nshell.feature.assistant:make-assistant-model-boundary
                  :start-fn (lambda () (incf start-count) t)
                  :request-fn (lambda (generation payload)
                                (declare (ignore generation))
                                (setf request-payload payload)
                                t)
                  :poll-fn (lambda (generation)
                             (declare (ignore generation))
                             (values nil nil))
                  :stop-fn (lambda () t))))
          (setf nshell.feature.assistant:*assistant-boundaries*
                (nshell.feature.assistant:make-assistant-boundary-context
                 boundary)
                nshell.presentation::*command-not-found-fallback-text*
                  "mystery command")
          (let ((nshell.feature.assistant:*assistant-audit-file-path-override*
                  audit-path))
            (with-temporary-functions
                (('nshell.infrastructure.acl:get-git-status
                  (lambda (directory)
                    (declare (ignore directory))
                    (values nil nil)))
                 ('nshell.presentation::render-prompt-cont
                  (lambda () nil))
                 ('nshell.presentation::render-assistant-progress-panel
                 (lambda (started-at)
                    (declare (ignore started-at))
                    nil)))
              (let ((event (input-key-event :ctrl-right-bracket)))
                (nshell.presentation::%process-command-not-found-fallback-event event)))
            (let ((message (cdr (assoc "message" request-payload
                                       :test #'string=))))
              (expect "mystery command" :to-equal
                      (cdr (assoc "content" message :test #'string=))))
            (expect nil :to-be
                    nshell.presentation::*command-not-found-fallback-text*)
            (expect :ask-waiting :to-be
                    (nshell.presentation:input-state-mode
                     nshell.presentation::*input-state*)) )))))

  (it "clears-the-fallback-for-other-keys-without-recording-again"
    (with-repl-test-state
      (setf nshell.presentation::*command-not-found-fallback-text*
              "mystery command")
      (with-repl-input-state (:buffer "" :cursor-pos 0)
        (with-temporary-functions
            (('nshell.presentation::refresh-current-input-state-suggestion
              (lambda (&optional text)
                (declare (ignore text))
                nil)))
          (nshell.presentation::%process-command-not-found-fallback-event
           (input-key-event :char #\x))
        (expect nil :to-be
                nshell.presentation::*command-not-found-fallback-text*)
        (expect "x" :to-equal
                (nshell.presentation:input-state-buffer
                 nshell.presentation::*input-state*))
        (expect nil :to-be
                (history-kit:history-entries nshell.presentation::*history*)))))))

(describe "repl-explain-tests"
  (it "uses-one-key-to-submit-explain-and-routes-other-keys-to-editing"
    (with-repl-test-state
      (let ((submitted-p nil))
        (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
          (setf nshell.presentation::*failure-explain-available-p* t)
          (with-temporary-functions
              (('nshell.presentation::%process-ask-submit-output-event
                (lambda () (setf submitted-p t))))
            (nshell.presentation::%process-failure-explain-event
             (input-key-event :ctrl-right-bracket)))
          (expect t :to-be submitted-p)
          (expect :explain :to-be nshell.presentation::*assistant-request-kind*)
          (expect :ask-waiting :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*)))
        (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
          (setf nshell.presentation::*failure-explain-available-p* t)
          (nshell.presentation::%process-failure-explain-event
           (input-key-event :char #\x))
          (expect nil :to-be
                  nshell.presentation::*failure-explain-available-p*)
          (expect "x" :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))))))

  (it "renders-explain-text-without-replacing-the-edit-buffer" (with-repl-test-state (with-repl-input-state (:mode :ask-waiting :buffer "keep this" :cursor-pos 9) (let ((event (nshell.feature.assistant::make-assistant-model-event 1 :result (quote (("text" . "The command failed because the file is missing.") ("next_steps" . ((("command" . "ls")) (("command" . "echo alternative"))))))))) (setf nshell.presentation::*assistant-request-kind* :explain) (with-temporary-functions (((quote nshell.presentation::render-prompt-cont) (lambda () nil)) ((quote nshell.presentation::render-transient-panel) (lambda (&rest args) (declare (ignore args))))) (nshell.presentation::%handle-ask-model-event event)) (expect "keep this" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)) (expect :ai-panel :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*)) (expect "ls" :to-equal (nshell.presentation::input-state-panel-proposal nshell.presentation::*input-state*)) (expect (search "The command failed" nshell.presentation::*ai-panel-context*) :to-be-truthy) (expect (search "echo alternative" nshell.presentation::*ai-panel-context*) :to-be-truthy)))))
  (it "s03-explain-cancel-keeps-shell-usable"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "" :cursor-pos 0)
        (let ((panel nil)
              (executed nil)
              (nshell.presentation::*running* t)
              (nshell.presentation::*history-persistence-enabled-p* nil))
          (setf nshell.presentation::*assistant-request-kind* :explain)
          (with-temporary-functions
              (('nshell.application:evaluate-reader-result-in-context
                (lambda (context result)
                  (declare (ignore context))
                  (push (nshell.domain.parsing:reader-result-source result) executed)
                  (values nil 0)))
               ('nshell.presentation::render-transient-panel
                (lambda (content &rest args) (declare (ignore args)) (setf panel content)))
               ('nshell.presentation::render-prompt-cont (lambda () nil))
               ('nshell.presentation::%read-key-event-for-current-mode
                (lambda (&rest args) (declare (ignore args)) (input-key-event :ctrl-c))))
            (nshell.presentation::%handle-ask-model-event
             (nshell.feature.assistant::make-assistant-model-event
              1 :result '(("explanation" . "The last command was false; it exited with status 1.")
                           ("structured_output" . (("next_steps" . ((("command" . "touch S03_UNAPPROVED")))))))))
            (expect (search "The last command was false; it exited with status 1." nshell.presentation::*ai-panel-context*) :to-be-truthy)
            (expect (some (lambda (line) (search "touch S03_UNAPPROVED" line)) panel) :to-be-truthy)
            (funcall (nshell.presentation::read-key-cont))
            (expect :insert :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
            (expect nil :to-be executed)
            (loop for char across "printf S03_SHELL_ALIVE"
                  do (nshell.presentation::%process-input-event (input-key-event :char char)))
            (let ((continuation
                    (nshell.presentation::%process-input-event
                     (input-key-event :enter))))
              (when (functionp continuation)
                (funcall continuation)))
            (expect '("printf S03_SHELL_ALIVE") :to-equal executed))))))

  (it "reads-explain-text-from-content-blocks"
    (with-repl-test-state
      (with-repl-input-state (:mode :ask-waiting :buffer "keep" :cursor-pos 4)
        (let ((panel nil))
          (setf nshell.presentation::*assistant-request-kind* :explain)
          (with-temporary-functions
              (('nshell.presentation::render-prompt-cont
                (lambda () nil))
               ('nshell.presentation::render-transient-panel
                (lambda (content &rest arguments)
                  (declare (ignore arguments))
                  (setf panel content))))
            (nshell.presentation::%handle-ask-model-event
             (nshell.feature.assistant::make-assistant-model-event
              1 :result
              '(("content" . ((("text" . "content block explanation"))))))))
          (expect (some (lambda (line) (search "content block explanation" line)) panel) :to-be-truthy)))))

  (it "sends-only-redacted-explain-context-to-the-model-and-audit"
    (with-repl-test-state
      (setf nshell.presentation::*assistant-session-id* "test-session")
      (repl-test-set-env "API_TOKEN" "secret-value" t)
      (setf nshell.presentation::*last-exit-code* 7
            nshell.presentation::*last-command-duration-ms* 42
            nshell.presentation::*last-command-output*
              (format nil
                      "failed sk-12345678901234567890 secret-value~%cat /tmp/private.env~%visible"))
      (add-history-record nshell.presentation::*history*
                          "deploy sk-12345678901234567890"
                          :exit-code 7
                          :duration-ms 42)
      (with-repl-input-state (:mode :ask-waiting :buffer "" :cursor-pos 0)
        (host-kit:with-temporary-directory (audit-directory)
          (let* ((audit-path (merge-pathnames "ai-audit.jsonl" audit-directory))
                 (request-payload nil)
                (boundary
                  (nshell.feature.assistant:make-assistant-model-boundary
                   :start-fn (lambda () t)
                   :request-fn (lambda (generation payload)
                                 (declare (ignore generation))
                                 (setf request-payload payload)
                                 t)
                   :poll-fn (lambda (generation)
                              (declare (ignore generation))
                              (values nil nil))
                   :stop-fn (lambda () t))))
            (setf nshell.presentation::*assistant-request-kind* :explain
                  nshell.feature.assistant:*assistant-boundaries*
                    (nshell.feature.assistant:make-assistant-boundary-context
                     boundary))
            (let ((nshell.feature.assistant:*assistant-audit-file-path-override*
                    audit-path))
              (with-temporary-functions
                  (('nshell.infrastructure.acl:get-git-status
                    (lambda (directory)
                      (declare (ignore directory))
                      (values "main" nil)))
                   ('nshell.presentation::render-prompt-cont
                    (lambda () nil))
                   ('nshell.presentation::render-assistant-progress-panel
                    (lambda (started-at)
                      (declare (ignore started-at))
                      nil)))
                (nshell.presentation::process-output-event :ask-submit))
              (let* ((context (cdr (assoc "context" request-payload
                                           :test #'string=)))
                     (last-output (cdr (assoc "last-output" context
                                               :test #'string=)))
                     (printed (with-output-to-string (stream)
                                (write request-payload :stream stream)))
                     (audit (host-kit:read-file-string audit-path)))
                (expect (format nil "failed [REDACTED] [REDACTED]~%visible")
                        :to-equal last-output)
                (expect nil :to-be (search "secret-value" printed))
                (expect nil :to-be
                        (search "sk-12345678901234567890" printed))
                (expect nil :to-be (search "/tmp/private.env" printed))
                (expect nil :to-be (search "secret-value" audit))
                (expect nil :to-be
                        (search "sk-12345678901234567890" audit)))))))))

  (it "does-not-execute-a-blocked-panel-proposal"
    (with-repl-test-state
      (with-repl-input-state (:mode :ai-panel :buffer "keep" :cursor-pos 4
                              :panel-proposal "echo panel-test")
        (let ((executed nil)
              (redrawn nil)
              (nshell.presentation::*ai-panel-snapshot*
                (list "echo panel-test" :block "test-rule" "test" nil)))
          (with-temporary-functions
              (((quote nshell.presentation::%ai-panel-assessment-snapshot)
                (lambda (text) (list text :block "test-rule" "test" nil)))
               ((quote nshell.presentation::%render-ai-panel) (lambda () (setf redrawn t)))
               ((quote nshell.presentation::%execute-command-line)
                (lambda (text) (declare (ignore text)) (setf executed t))))
            (nshell.presentation::%process-ai-panel-output-event :panel-execute))
          (expect nil :to-be executed)
          (expect t :to-be redrawn)
          (expect "keep" :to-equal
                  (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)))))))
