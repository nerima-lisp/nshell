(in-package #:nshell/test)

(describe "AI panel input" (it "routes panel keys without editing the proposal"
    (dolist (case (list (list :enter :panel-execute) (list :alt-e :panel-edit) (list :tab :panel-explain) (list :escape :panel-discard) (list :ctrl-c :panel-cancel) (list :char :none)))
      (let ((state (input-state :mode :ai-panel :buffer "echo hi" :cursor-pos 7)))
        (multiple-value-bind (next output) (reduce-once state (first case) (when (eq (first case) :char) #\q))
          (expect "echo hi" :to-equal (nshell.presentation:input-state-buffer next))
          (expect (second case) :to-be output)))))
  (it "toggles explanation on consecutive Tabs"
    (let ((state (input-state :mode :ai-panel :buffer "echo hi")))
      (multiple-value-bind (open event) (reduce-once state :tab)
        (expect :panel-explain :to-be event)
        (expect :ai-panel-details :to-be (nshell.presentation:input-state-mode open))
        (multiple-value-bind (closed next-event) (reduce-once open :tab)
          (expect :panel-explain :to-be next-event)
          (expect :ai-panel :to-be (nshell.presentation:input-state-mode closed)))))) (it "leaves the output tail unavailable until the output store is connected"
    (expect nil :to-be (nshell.application::last-command-output-tail)))
  (it "recognizes only a question mark followed by a space at the start"
    (expect t :to-be (nshell.presentation::%question-input-p "? count files"))
    (dolist (text (list "?foo" "?" " ? count" "echo ? value"))
      (expect nil :to-be (nshell.presentation::%question-input-p text))))
  (it "submits natural language even when its quotes are incomplete shell syntax"
    (let ((text "? explain the quote \""))
      (multiple-value-bind (state event)
          (reduce-once (input-state :buffer text :cursor-pos (length text)) :enter)
        (declare (ignore state))
        (expect :execute :to-be event)))))

(describe "input-state-ask-mode-tests"
  ;; Property: Entering ask mode preserves the editable buffer for arbitrary input.
  (it "pbt-ask-entry-preserves-buffer"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 24)))
      (let ((state (input-state :buffer buffer :cursor-pos (length buffer)
                                :suggestion " suggestion")))
        (multiple-value-bind (ask-state output)
            (reduce-once state :ctrl-right-bracket)
          (and (eq :ask (nshell.presentation:input-state-mode ask-state))
               (eq :ask-start output)
               (null (nshell.presentation:input-state-suggestion ask-state))
               (string= buffer (nshell.presentation:input-state-buffer ask-state)))))))

  ;; Property: Cancelling an ask edit restores the original input and position.
  (it "pbt-ask-cancel-restores-input"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 24)))
      (let* ((cursor (length buffer))
             (state (input-state :buffer buffer :cursor-pos cursor)))
        (multiple-value-bind (asking start-output) (reduce-once state :ctrl-right-bracket)
          (multiple-value-bind (edited edit-output) (reduce-once asking :char #\!)
            (multiple-value-bind (restored cancel-output) (reduce-once edited :ctrl-g)
              (and (eq :ask-start start-output)
                   (eq :redraw edit-output)
                   (string= (concatenate 'string buffer "!")
                            (nshell.presentation:input-state-buffer edited))
                   (= (1+ cursor)
                      (nshell.presentation:input-state-cursor-pos edited))
                   (eq :ask (nshell.presentation:input-state-mode edited))
                   (null (nshell.presentation:input-state-suggestion edited))
                   (eq :ask-cancel cancel-output)
                   (eq :insert (nshell.presentation:input-state-mode restored))
                   (string= buffer (nshell.presentation:input-state-buffer restored))
                   (= cursor (nshell.presentation:input-state-cursor-pos restored)))))))))

  ;; Property: Submission waits, and cancelling a waiting turn keeps its input.
  (it "pbt-ask-submit-and-cancel-turn"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 24)))
      (let ((state (input-state :mode :ask :buffer buffer :cursor-pos (length buffer))))
        (multiple-value-bind (waiting submit-output) (reduce-once state :enter)
          (multiple-value-bind (cancelled cancel-output) (reduce-once waiting :ctrl-c)
            (and (eq :ask-submit submit-output)
                 (eq :ask-cancel-turn cancel-output)
                 (eq :ask-waiting (nshell.presentation:input-state-mode cancelled))
                 (string= buffer (nshell.presentation:input-state-buffer cancelled))
                 (= (length buffer) (nshell.presentation:input-state-cursor-pos cancelled))))))))

  ;; Retained: "git status"+expander pin ask: buffer kept, nil suggestion, :ask-start, no expansion.
  (it "enters-ask-mode-with-the-unbound-control-right-bracket-chord"
    (let ((state (input-state :buffer "git status"
                              :cursor-pos 10
                              :suggestion " --short"
                              :abbreviation-expander (lambda (token)
                                                       (declare (ignore token))
                                                       "expanded"))))
      (multiple-value-bind (ask-state output)
          (reduce-once state :ctrl-right-bracket)
        (expect :ask :to-be (nshell.presentation:input-state-mode ask-state))
        (expect :ask-start :to-be output)
        (expect nil :to-be (nshell.presentation:input-state-suggestion ask-state))
        (expect "git status" :to-equal
                (nshell.presentation:input-state-buffer ask-state)))))
  (it "s01-ctrl-c-cancels-ask-and-next-command-executes"
    (let ((state (input-state :buffer "" :cursor-pos 0)))
      (multiple-value-bind (asking output) (reduce-once state :ctrl-right-bracket)
        (expect :ask-start :to-be output)
        (expect :ask :to-be (nshell.presentation:input-state-mode asking))
        (loop for char across "summarize the previous command"
              do (setf asking (nth-value 0 (reduce-once asking :char char))))
        (multiple-value-bind (cancelled cancel-output) (reduce-once asking :ctrl-c)
          (expect :ask-cancel :to-be cancel-output)
          (expect :insert :to-be (nshell.presentation:input-state-mode cancelled))
          (expect "" :to-equal (nshell.presentation:input-state-buffer cancelled))
          (expect 0 :to-equal (nshell.presentation:input-state-cursor-pos cancelled))
          (loop for char across "echo S01_AFTER_2"
                do (setf cancelled (nth-value 0 (reduce-once cancelled :char char))))
          (multiple-value-bind (submitted submit-output) (reduce-once cancelled :enter)
            (expect :execute :to-be submit-output)
            (expect "echo S01_AFTER_2" :to-equal
                    (nshell.presentation:input-state-buffer submitted)))))))

  ;; Retained: :ask mode and non-nil :abbreviation-expander are outside gen-input-state's defaults.
  (it "keeps-natural-language-editing-free-of-suggestions-abbreviations-and-history-expansion"
    (let ((state (input-state :mode :ask
                              :buffer "!!"
                              :cursor-pos 2
                              :suggestion " command"
                              :abbreviation-expander (lambda (token)
                                                       (declare (ignore token))
                                                       "expanded"))))
      (multiple-value-bind (edited output)
          (reduce-once state :char #\!)
        (expect :redraw :to-be output)
        (expect "!!!" :to-equal (nshell.presentation:input-state-buffer edited))
        (expect nil :to-be (nshell.presentation:input-state-suggestion edited)))
      (multiple-value-bind (waiting output)
          (reduce-once state :enter)
        (expect :ask-waiting :to-be (nshell.presentation:input-state-mode waiting))
        (expect :ask-submit :to-be output))))

  ;; Retained: constructs :mode :ask and :mode :ask-waiting; gen-input-state is insert-only.
  (it "cancels-ask-input-with-control-g-and-cancels-a-waiting-turn-with-control-c"
    (let ((ask-state (input-state :mode :ask :buffer "question" :cursor-pos 8)))
      (multiple-value-bind (normal output)
          (reduce-once ask-state :ctrl-g)
        (expect :insert :to-be (nshell.presentation:input-state-mode normal))
        (expect :ask-cancel :to-be output)))
    (let ((waiting-state (input-state :mode :ask-waiting
                                      :buffer "question"
                                      :cursor-pos 8)))
      (multiple-value-bind (waiting output)
          (reduce-once waiting-state :ctrl-c)
        (expect :ask-waiting :to-be (nshell.presentation:input-state-mode waiting))
        (expect :ask-cancel-turn :to-be output))))

  ;; Retained: needs *vi-mode-enabled* and ESC; gen-input-state never produces vi normal mode.
  (it "uses-the-same-chord-from-vi-normal-mode"
    (let ((*vi-mode-enabled* t))
      (let ((normal (reduce-once-state (input-state :buffer "echo hi"
                                                     :cursor-pos 7)
                                       :escape)))
        (multiple-value-bind (ask-state output)
            (reduce-once normal :ctrl-right-bracket)
          (expect :ask :to-be (nshell.presentation:input-state-mode ask-state))
          (expect :ask-start :to-be output))))))
