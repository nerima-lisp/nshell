(in-package #:nshell/test)

(describe "input-state-tests"
  ;; Property: Clear-screen finalization preserves the exact resulting state.
  (it "pbt-clear-screen-finalization-preserves-state"
    "Ctrl-L requests a screen clear and keeps every transient session slot."
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 24))
         (cursor-seed (gen-in-range 0 24) nil)
         (completion-index (gen-in-range 0 5))
         (base-buffer (gen-prompt-text :min-length 1 :max-length 24))
         (base-cursor (gen-in-range 0 24) nil)
         (first-candidate (gen-prompt-text :min-length 1 :max-length 8))
         (second-candidate (gen-prompt-text :min-length 1 :max-length 8))
         (suggestion (gen-prompt-text :min-length 1 :max-length 8))
         (yank-start (gen-in-range 0 24) nil)
         (yank-end (gen-in-range 0 24) nil)
         (yank-index (gen-in-range 0 3) nil)
         (argument-start (gen-in-range 0 24) nil)
         (argument-end (gen-in-range 0 24) nil)
         (argument-index (gen-in-range 0 3) nil))
      (let* ((cursor (min cursor-seed (length buffer)))
             (state (input-state
                     :buffer buffer
                     :cursor-pos cursor
                     :completion-index completion-index
                     :completion-base-buffer base-buffer
                     :completion-base-cursor base-cursor
                     :last-candidates (list first-candidate second-candidate)
                     :suggestion suggestion
                     :last-yank-start yank-start
                     :last-yank-end yank-end
                     :last-yank-index yank-index
                     :last-argument-start argument-start
                     :last-argument-end argument-end
                     :last-argument-index argument-index)))
        (multiple-value-bind (next output)
            (nshell.presentation:reduce-input-state state (input-key-event :ctrl-l))
          (and (eq :clear-screen output)
               (string= buffer (nshell.presentation:input-state-buffer next))
               (= cursor (nshell.presentation:input-state-cursor-pos next))
               (= completion-index
                  (nshell.presentation:input-state-completion-index next))
               (string= base-buffer
                        (nshell.presentation:input-state-completion-base-buffer next))
               (= base-cursor
                  (nshell.presentation:input-state-completion-base-cursor next))
               (equal (list first-candidate second-candidate)
                      (nshell.presentation:input-state-last-candidates next))
               (string= suggestion (nshell.presentation:input-state-suggestion next))
               (= yank-start (nshell.presentation::input-state-last-yank-start next))
               (= yank-end (nshell.presentation::input-state-last-yank-end next))
               (= yank-index (nshell.presentation::input-state-last-yank-index next))
               (= argument-start
                  (nshell.presentation:input-state-last-argument-start next))
               (= argument-end
                  (nshell.presentation:input-state-last-argument-end next))
               (= argument-index
                  (nshell.presentation:input-state-last-argument-index next)))))))

  ;; Property: A character edit clears transient sessions without changing the buffer.
  (it "pbt-edit-finalization-clears-transient-sessions"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :min-length 1 :max-length 24)))
      (let* ((cursor (length buffer))
             (state (input-state :buffer buffer :cursor-pos cursor
                                 :completion-index 0 :completion-base-buffer buffer
                                 :completion-base-cursor cursor :last-candidates (list buffer)
                                 :last-yank-start 0 :last-yank-end 1 :last-yank-index 0
                                 :last-argument-start 0 :last-argument-end 1
                                 :last-argument-index 0))
             (next (nshell.presentation::finalize-input-state-transition
                    state state (input-key-event :char #\x))))
        (and (string= buffer (nshell.presentation:input-state-buffer next))
             (= cursor (nshell.presentation:input-state-cursor-pos next))
             (= -1 (nshell.presentation:input-state-completion-index next))
             (null (nshell.presentation:input-state-completion-base-buffer next))
             (null (nshell.presentation:input-state-completion-base-cursor next))
             (null (nshell.presentation:input-state-last-candidates next))
             (null (nshell.presentation::input-state-last-yank-start next))
             (null (nshell.presentation::input-state-last-yank-end next))
             (null (nshell.presentation::input-state-last-yank-index next))
             (null (nshell.presentation:input-state-last-argument-start next))
             (null (nshell.presentation:input-state-last-argument-end next))
             (null (nshell.presentation:input-state-last-argument-index next))))))

  ;; Retained: completion, yank and argument session slots together; gen-input-state resets them.
  (it "input-state-finalize-transition-keeps-ctrl-l-session-state"
    (let ((state (input-state
                  :buffer "git st"
                  :cursor-pos 6
                  :completion-index 2
                  :completion-base-buffer "git st"
                  :completion-base-cursor 6
                  :last-candidates '("status" "stash")
                  :suggestion "status"
                  :last-yank-start 1
                  :last-yank-end 2
                  :last-yank-index 3
                  :last-argument-start 4
                  :last-argument-end 5
                  :last-argument-index 6)))
      (let ((finalized (nshell.presentation::finalize-input-state-transition
                        state
                        state
                        (input-key-event :ctrl-l))))
        (expect state :to-be finalized)
        (is-input-state finalized
                        :buffer "git st"
                        :cursor-pos 6
                        :completion-index 2
                        :completion-base-buffer "git st"
                        :completion-base-cursor 6
                        :last-candidates '("status" "stash")
                        :suggestion "status")
        (expect 1 :to-equal (nshell.presentation::input-state-last-yank-start finalized))
        (expect 2 :to-equal (nshell.presentation::input-state-last-yank-end finalized))
        (expect 3 :to-equal (nshell.presentation::input-state-last-yank-index finalized))
        (expect 4 :to-equal (nshell.presentation:input-state-last-argument-start finalized))
        (expect 5 :to-equal (nshell.presentation:input-state-last-argument-end finalized))
        (expect 6 :to-equal (nshell.presentation:input-state-last-argument-index finalized)))))

  ;; Retained: pins the transition-policy accessors and absent private constructor; an API boundary.
  (it "input-state-session-transition-policy-classifies-control-l"
    (let* ((state (input-state
                   :buffer "git st"
                   :cursor-pos 6
                   :completion-index 2
                   :completion-base-buffer "git st"
                   :completion-base-cursor 6
                   :last-candidates '("status" "stash")))
           (policy (nshell.presentation::input-session-transition-policy-for-key-event
                    state
                    state
                    (input-key-event :ctrl-l))))
      (expect (nshell.presentation::%input-session-transition-policy-p policy) :to-be-truthy)
      (expect (nshell.presentation::input-session-transition-policy-preserve-all-p policy) :to-be-truthy)
      (expect (nshell.presentation::input-session-transition-policy-preserve-completion-p policy) :to-be-truthy)
      (expect (nshell.presentation::input-session-transition-policy-preserve-yank-session-p policy) :to-be-falsy)
      (expect (nshell.presentation::input-session-transition-policy-preserve-argument-session-p policy) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::input-session-transition-policy-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-input-session-transition-policy) :to-be-falsy)))

  ;; Retained: pins the input-session-reduction value type and private constructor; an API boundary.
  (it "input-state-session-reduction-is-private-value"
    (let* ((state (input-state :buffer "ab" :cursor-pos 2))
           (reduction (nshell.presentation::input-session-reduction-for-key-event
                       state
                       (input-key-event :char #\c))))
      (expect (nshell.presentation::%input-session-reduction-p reduction) :to-be-truthy)
      (expect (listp reduction) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::input-session-reduction-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-input-session-reduction) :to-be-falsy)
      (expect :suggest-update :to-be (nshell.presentation::input-session-reduction-output reduction))
      (is-input-state (nshell.presentation::input-session-reduction-state reduction)
                      :buffer "abc"
                      :cursor-pos 3)))

  ;; Retained: pins input-session-reduction's identity and output projection; a wrapper contract.
  (it "input-state-session-reduction-preserves-state-and-output"
    (let* ((state (input-state :buffer "ready" :cursor-pos 5))
           (reduction (nshell.presentation::input-session-reduction state :redraw)))
      (expect state :to-be (nshell.presentation::input-session-reduction-state reduction))
      (expect :redraw :to-be (nshell.presentation::input-session-reduction-output reduction))))

  ;; Retained: pins yank-session-clear's private type and yank-only clearing; an API boundary.
  (it "input-state-yank-session-clear-is-private-value"
    (let* ((state (input-state
                   :buffer "git st"
                   :cursor-pos 6
                   :last-yank-start 1
                   :last-yank-end 2
                   :last-yank-index 3
                   :last-argument-start 4
                   :last-argument-end 5
                   :last-argument-index 6))
           (clear (nshell.presentation::yank-session-clear))
           (cleared (nshell.presentation::apply-yank-session-clear state clear)))
      (expect (nshell.presentation::%transient-session-clear-p clear) :to-be-truthy)
      (expect :yank :to-be (nshell.presentation::%transient-session-clear-kind clear))
      (expect (listp clear) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-transient-session-clear) :to-be-falsy)
      (is-input-state cleared
                      :buffer "git st"
                      :cursor-pos 6
                      :last-argument-start 4
                      :last-argument-end 5
                      :last-argument-index 6)
      (expect (nshell.presentation::input-state-last-yank-start cleared) :to-be-null)
      (expect (nshell.presentation::input-state-last-yank-end cleared) :to-be-null)
      (expect (nshell.presentation::input-state-last-yank-index cleared) :to-be-null)))

  ;; Retained: argument-session-clear's private type and argument-only clearing; an API boundary.
  (it "input-state-argument-session-clear-is-private-value"
    (let* ((state (input-state
                   :buffer "git st"
                   :cursor-pos 6
                   :last-yank-start 1
                   :last-yank-end 2
                   :last-yank-index 3
                   :last-argument-start 4
                   :last-argument-end 5
                   :last-argument-index 6))
           (clear (nshell.presentation::argument-session-clear))
           (cleared (nshell.presentation::apply-argument-session-clear state clear)))
      (expect (nshell.presentation::%transient-session-clear-p clear) :to-be-truthy)
      (expect :argument :to-be (nshell.presentation::%transient-session-clear-kind clear))
      (expect (listp clear) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-transient-session-clear) :to-be-falsy)
      (is-input-state cleared
                      :buffer "git st"
                      :cursor-pos 6)
      (expect 1 :to-equal (nshell.presentation::input-state-last-yank-start cleared))
      (expect 2 :to-equal (nshell.presentation::input-state-last-yank-end cleared))
      (expect 3 :to-equal (nshell.presentation::input-state-last-yank-index cleared))
      (expect (nshell.presentation:input-state-last-argument-start cleared) :to-be-null)
      (expect (nshell.presentation:input-state-last-argument-end cleared) :to-be-null)
      (expect (nshell.presentation:input-state-last-argument-index cleared) :to-be-null)))

  ;; Retained: asserts applying the other clear kind signals an error; a runtime type contract.
  (it "input-state-transient-session-clear-rejects-wrong-kind"
    (expect (lambda () (nshell.presentation::apply-yank-session-clear
       (input-state)
       (nshell.presentation::argument-session-clear))) :to-throw 'error)
    (expect (lambda () (nshell.presentation::apply-argument-session-clear
       (input-state)
       (nshell.presentation::yank-session-clear))) :to-throw 'error))

  ;; Retained: pins completion, yank and argument slots together; gen-input-state resets them all.
  (it "input-state-finalize-transition-clears-transient-session-state-on-edit"
    (let ((state (input-state
                  :buffer "git st"
                  :cursor-pos 6
                  :completion-index 2
                  :completion-base-buffer "git st"
                  :completion-base-cursor 6
                  :last-candidates '("status" "stash")
                  :last-yank-start 1
                  :last-yank-end 2
                  :last-yank-index 3
                  :last-argument-start 4
                  :last-argument-end 5
                  :last-argument-index 6)))
      (let ((finalized (nshell.presentation::finalize-input-state-transition
                        state
                        state
                        (input-key-event :char #\x))))
        (is-input-state-with-completion-cleared finalized
                                                :buffer "git st"
                                                :cursor-pos 6)
        (expect (nshell.presentation::input-state-last-yank-start finalized) :to-be-null)
        (expect (nshell.presentation::input-state-last-yank-end finalized) :to-be-null)
        (expect (nshell.presentation::input-state-last-yank-index finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-start finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-end finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-index finalized) :to-be-null))))

  ;; Retained: populated yank and argument slots under alt-y; gen-input-state resets both sessions.
  (it "input-state-finalize-transition-preserves-yank-session-on-yank-cycle"
    (let ((state (input-state
                  :buffer "git st"
                  :cursor-pos 6
                  :completion-index 2
                  :completion-base-buffer "git st"
                  :completion-base-cursor 6
                  :last-candidates '("status" "stash")
                  :last-yank-start 1
                  :last-yank-end 2
                  :last-yank-index 3
                  :last-argument-start 4
                  :last-argument-end 5
                  :last-argument-index 6)))
      (let ((finalized (nshell.presentation::finalize-input-state-transition
                        state
                        state
                        (input-key-event :alt-y))))
        (is-input-state-with-completion-cleared finalized
                                                :buffer "git st"
                                                :cursor-pos 6)
        (expect 1 :to-equal (nshell.presentation::input-state-last-yank-start finalized))
        (expect 2 :to-equal (nshell.presentation::input-state-last-yank-end finalized))
        (expect 3 :to-equal (nshell.presentation::input-state-last-yank-index finalized))
        (expect (nshell.presentation:input-state-last-argument-start finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-end finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-index finalized) :to-be-null))))

  ;; Retained: yank and argument slots populated under alt-dot; gen-input-state resets the sessions.
  (it "input-state-finalize-transition-preserves-argument-session-on-last-argument-repeat"
    (let ((state (input-state
                  :buffer "git st"
                  :cursor-pos 6
                  :completion-index 2
                  :completion-base-buffer "git st"
                  :completion-base-cursor 6
                  :last-candidates '("status" "stash")
                  :last-yank-start 1
                  :last-yank-end 2
                  :last-yank-index 3
                  :last-argument-start 4
                  :last-argument-end 5
                  :last-argument-index 6)))
      (let ((finalized (nshell.presentation::finalize-input-state-transition
                        state
                        state
                        (input-key-event :alt-dot))))
        (is-input-state-with-completion-cleared finalized
                                                :buffer "git st"
                                                :cursor-pos 6)
        (expect (nshell.presentation::input-state-last-yank-start finalized) :to-be-null)
        (expect (nshell.presentation::input-state-last-yank-end finalized) :to-be-null)
        (expect (nshell.presentation::input-state-last-yank-index finalized) :to-be-null)
        (expect 4 :to-equal (nshell.presentation:input-state-last-argument-start finalized))
        (expect 5 :to-equal (nshell.presentation:input-state-last-argument-end finalized))
        (expect 6 :to-equal (nshell.presentation:input-state-last-argument-index finalized)))))

  ;; Retained: populated completion, yank and argument slots under tab; gen-input-state resets them.
  (it "input-state-finalize-transition-preserves-completion-session-on-tab"
    (let ((state (input-state
                  :buffer "git st"
                  :cursor-pos 6
                  :completion-index 2
                  :completion-base-buffer "git st"
                  :completion-base-cursor 6
                  :last-candidates '("status" "stash")
                  :last-yank-start 1
                  :last-yank-end 2
                  :last-yank-index 3
                  :last-argument-start 4
                  :last-argument-end 5
                  :last-argument-index 6)))
      (let ((finalized (nshell.presentation::finalize-input-state-transition
                        state
                        state
                        (input-key-event :tab))))
        (is-input-state finalized
                        :buffer "git st"
                        :cursor-pos 6
                        :completion-index 2
                        :completion-base-buffer "git st"
                        :completion-base-cursor 6
                        :last-candidates '("status" "stash"))
        (expect (nshell.presentation::input-state-last-yank-start finalized) :to-be-null)
        (expect (nshell.presentation::input-state-last-yank-end finalized) :to-be-null)
        (expect (nshell.presentation::input-state-last-yank-index finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-start finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-end finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-index finalized) :to-be-null))))

  ;; Retained: suggestion plus completion, yank and argument slots; gen-input-state resets sessions.
  (it "input-state-finalize-transition-preserves-suggestion-driven-completion-session"
    (let ((state (input-state
                  :buffer "git st"
                  :cursor-pos 6
                  :completion-index 2
                  :completion-base-buffer "git st"
                  :completion-base-cursor 6
                  :last-candidates '("status" "stash")
                  :suggestion "status"
                  :last-yank-start 1
                  :last-yank-end 2
                  :last-yank-index 3
                  :last-argument-start 4
                  :last-argument-end 5
                  :last-argument-index 6)))
      (let ((finalized (nshell.presentation::finalize-input-state-transition
                        state
                        state
                        (input-key-event :char #\x))))
        (is-input-state finalized
                        :buffer "git st"
                        :cursor-pos 6
                        :completion-index 2
                        :completion-base-buffer "git st"
                        :completion-base-cursor 6
                        :last-candidates '("status" "stash")
                        :suggestion "status")
        (expect (nshell.presentation::input-state-last-yank-start finalized) :to-be-null)
        (expect (nshell.presentation::input-state-last-yank-end finalized) :to-be-null)
        (expect (nshell.presentation::input-state-last-yank-index finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-start finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-end finalized) :to-be-null)
        (expect (nshell.presentation:input-state-last-argument-index finalized) :to-be-null)))))
