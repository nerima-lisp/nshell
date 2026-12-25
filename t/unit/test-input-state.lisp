(in-package #:nshell/test)

(describe "key-event-value-tests"
  ;; Retained: asserts make-key-event's :char default and :paste payload; a constructor contract.
  (it "constructs decoded events with defaults and structured payloads"
    (let ((default (nshell.domain.input:make-key-event :char))
          (character (nshell.domain.input:make-key-event :char #\x))
          (event (nshell.domain.input:make-key-event
                  :paste nil 7 '(:text "pasted"))))
      (expect :char :to-be
              (nshell.domain.input:key-event-type default))
      (expect (nshell.domain.input:key-event-data default)
              :to-be-null)
      (expect #\x :to-equal
              (nshell.domain.input:key-event-char character))
      (expect :paste :to-be
              (nshell.domain.input:key-event-type event))
      (expect 7 :to-equal
              (nshell.domain.input:key-event-number event))
      (expect '(:text "pasted") :to-equal
              (nshell.domain.input:key-event-data event))))

  ;; Retained: make-key-event must signal type-error for a non-character :char payload.
  (it "rejects non-character key payloads"
    (let ((invalid-value (read-from-string "\"x\"")))
      (expect (lambda ()
                (nshell.domain.input:make-key-event :char invalid-value))
              :to-throw 'type-error))))

(describe "input-state-tests"
  ;; Retained: pins 25 make-input-state fields and their accessors; gen-input-state sets four.
  (it "input-state-constructor-preserves-the-complete-data-record"
    (let ((expander (lambda (text) (concatenate 'string text "!")))
          (values '((:buffer . "line")
                    (:cursor-pos . 2)
                    (:completion-index . 4)
                    (:completion-base-buffer . "prefix")
                    (:completion-base-cursor . 1)
                    (:last-candidates . ("one" "two"))
                    (:suggestion . "suggested")
                    (:mode . :vi-c)
                    (:vi-count . 3)
                    (:vi-visual-anchor . 1)
                    (:abbreviation-expander . :expander)
                    (:kill-ring . ("cut"))
                    (:last-yank-start . 1)
                    (:last-yank-end . 2)
                    (:last-yank-index . 0)
                    (:last-argument-start . 3)
                    (:last-argument-end . 4)
                    (:last-argument-index . 1)
                    (:search-query . "query")
                    (:search-original-buffer . "origin")
                    (:search-original-cursor . 5)
                    (:ask-original-mode . :vi-visual)
                    (:search-index . 6)
                    (:undo-stack . (:undo))
                    (:redo-stack . (:redo)))))
      (let ((state (apply #'nshell.presentation:make-input-state
                          (loop for (key . value) in values
                                append (list key (if (eq value :expander)
                                                     expander
                                                     value))))))
        (dolist (entry values)
          (let* ((key (car entry))
                 (expected (if (eq (cdr entry) :expander)
                               expander
                               (cdr entry)))
                 (accessor (find-symbol
                            (format nil "INPUT-STATE-~A"
                                    (substitute #\- #\_ (symbol-name key)))
                            '#:nshell.presentation)))
            (expect expected :to-equal (funcall accessor state)))))
      (let ((defaults (nshell.presentation:make-input-state)))
        (expect "" :to-equal (nshell.presentation:input-state-buffer defaults))
        (expect 0 :to-equal (nshell.presentation:input-state-cursor-pos defaults))
        (expect -1 :to-equal (nshell.presentation:input-state-completion-index defaults))
        (expect :insert :to-be (nshell.presentation:input-state-mode defaults))
        (expect "" :to-equal (nshell.presentation:input-state-search-query defaults))
        (expect 0 :to-equal (nshell.presentation:input-state-search-index defaults)))))

  ;; Property: Normalization maps positions outside either edge to that edge.
  (it "pbt-input-state-normalization-clamps-cursor-to-buffer"
    (flet ((check-normalization (buffer cursor)
             (let ((normalized (nshell.presentation::normalize-input-state
                                (nshell.presentation:make-input-state
                                 :buffer buffer :cursor-pos cursor))))
               (and (string= buffer (nshell.presentation:input-state-buffer normalized))
                    (= (max 0 (min cursor (length buffer)))
                       (nshell.presentation:input-state-cursor-pos normalized))))))
      (dolist (case (quote (("abc" . -1) ("abc" . 99) ("" . 4))))
        (expect (check-normalization (car case) (cdr case)) :to-be-truthy))
      (check-property (:trials 50)
          ((buffer (gen-prompt-text :max-length 32))
           (distance (gen-in-range 1 32)))
        (and (check-normalization buffer (- distance))
             (check-normalization buffer (+ (length buffer) distance))))))

  ;; Retained: the omitted/value/NIL/:CLEAR result of every field, written out
  ;; here so that it does not follow +INPUT-STATE-FIELDS+ when the table drifts.
  (it "input-state-copy-resolves-omitted-value-nil-and-clear-for-every-field"
    (let* ((old-pager (nshell.presentation::make-completion-pager :tab))
           (new-pager (nshell.presentation::make-completion-pager :file-picker))
           (old-expander #'identity)
           (new-expander #'string-upcase)
           ;; (field current new-value result-for-nil result-for-:clear)
           (cases
             `((:buffer "echo one" "echo two!" "echo one" :type-error)
               (:cursor-pos 4 2 4 :type-error)
               (:preferred-visual-column 7 9 nil :type-error)
               (:completion-index 2 3 :type-error :type-error)
               (:completion-base-buffer "echo " "ec" "echo " nil)
               (:completion-base-cursor 5 2 5 nil)
               (:last-candidates ("a") ("b") nil nil)
               (:completion-pager ,old-pager ,new-pager nil nil)
               (:suggestion "one" "two" nil nil)
               (:mode :vi-command :search :vi-command :type-error)
               (:vi-count 3 4 nil nil)
               (:vi-visual-anchor 2 3 nil nil)
               (:abbreviation-expander ,old-expander ,new-expander
                ,old-expander :type-error)
               (:kill-ring ("k") ("l") ("k") nil)
               (:last-yank-start 1 2 nil nil)
               (:last-yank-end 2 3 nil nil)
               (:last-yank-index 0 1 nil nil)
               (:last-argument-start 1 2 nil nil)
               (:last-argument-end 2 3 nil nil)
               (:last-argument-index 0 1 nil nil)
               (:search-query "q" "r" "q" "")
               (:search-literal-length 1 2 :type-error :type-error)
               (:search-original-buffer "o" "p" "o" "")
               (:search-original-cursor 1 2 1 nil)
               (:search-original-mode :vi-command :insert :vi-command :insert)
               (:search-index 2 3 :type-error :type-error)
               (:search-match-count 4 5 :type-error :type-error)
               (:ask-original-buffer "a" "b" "a" "")
               (:ask-original-cursor 1 2 1 nil)
               (:ask-original-mode :vi-command :search :vi-command :insert)
               (:undo-stack (:u) (:v) nil :type-error)
               (:redo-stack (:r) (:s) nil :type-error)
               (:vi-session (:s) (:t) nil nil)
               (:proposal-origin t t nil t)
               (:proposal-kills ("k") ("l") nil :type-error)
               (:panel-proposal "p" "q" nil :type-error)
               (:pending-fix "f" "g" nil :type-error)))
           (state (apply #'nshell.presentation:make-input-state
                         (loop for (key current) in cases
                               append (list key current)))))
      (dolist (case cases)
        (destructuring-bind (key current new for-nil for-clear) case
          (let ((accessor (find-symbol (format nil "INPUT-STATE-~A" (symbol-name key))
                                       '#:nshell.presentation)))
            (flet ((copied (&rest arguments)
                     (handler-case
                         (funcall accessor
                                  (apply #'nshell.presentation::copy-input-state-with
                                         state arguments))
                       (type-error () :type-error))))
              (expect (list key (copied)) :to-equal (list key current))
              (expect (list key (copied key new)) :to-equal (list key new))
              (expect (list key (copied key nil)) :to-equal (list key for-nil))
              (expect (list key (copied key :clear))
                      :to-equal (list key for-clear))))))
      ;; The two fields that an omitted argument does not always keep.
      (let ((edited (nshell.presentation::copy-input-state-with state :buffer "x")))
        (expect (nshell.presentation::input-state-pending-fix edited) :to-be-null)
        (expect (nshell.presentation::input-state-preferred-visual-column edited)
                :to-be-null))))

  ;; Retained: pins 24 overridable fields in one copy; gen-input-state sets only four.
  (it "input-state-copy-with-assembles-all-overridable-fields"
    "Every overridable field handed to COPY-INPUT-STATE-WITH flows through to the
rebuilt state, so the completion, transient, and session groups each assemble.
(VI-VISUAL-ANCHOR is clamped to the new buffer, unlike the raw internal record.)"
    (let* ((expander (lambda (value) value))
           (copy (nshell.presentation::copy-input-state-with
                  (input-state :buffer "abc" :cursor-pos 1)
                  :buffer "text"
                  :cursor-pos 2
                  :completion-index 3
                  :completion-base-buffer "base"
                  :completion-base-cursor 4
                  :last-candidates '("one" "two")
                  :suggestion "suggest"
                  :mode :vi-c
                  :vi-count 9
                  :vi-visual-anchor 3
                  :abbreviation-expander expander
                  :kill-ring '("kill")
                  :last-yank-start 1
                  :last-yank-end 2
                  :last-yank-index 3
                  :last-argument-start 4
                  :last-argument-end 5
                  :last-argument-index 6
                  :search-query "query"
                  :search-original-buffer "original"
                  :search-original-cursor 8
                  :search-index 11
                  :undo-stack '(:undo)
                  :redo-stack '(:redo))))
      (is-input-state copy
                      :buffer "text"
                      :cursor-pos 2
                      :completion-index 3
                      :completion-base-buffer "base"
                      :completion-base-cursor 4
                      :last-candidates '("one" "two")
                      :suggestion "suggest"
                      :mode :vi-c
                      :vi-visual-anchor 3
                      :kill-ring '("kill")
                      :last-argument-start 4
                      :last-argument-end 5
                      :last-argument-index 6
                      :search-query "query"
                      :search-original-buffer "original"
                      :search-original-cursor 8
                      :search-index 11)
      (expect 9 :to-equal (nshell.presentation::input-state-vi-count copy))
      (expect expander :to-equal
              (nshell.presentation::input-state-abbreviation-expander copy))
      (expect 1 :to-equal (nshell.presentation::input-state-last-yank-start copy))
      (expect 2 :to-equal (nshell.presentation::input-state-last-yank-end copy))
      (expect 3 :to-equal (nshell.presentation::input-state-last-yank-index copy))
      (expect '(:undo) :to-equal (nshell.presentation::input-state-undo-stack copy))
      (expect '(:redo) :to-equal (nshell.presentation::input-state-redo-stack copy))))

  ;; Property: Copying preserves the buffer while clearing only the suggestion.
  (it "pbt-input-state-copy-clears-suggestion"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 16))
         (suggestion (gen-prompt-text :min-length 1 :max-length 16)))
      (let* ((cursor (length buffer))
             (state (input-state :buffer buffer :cursor-pos cursor :suggestion suggestion))
             (copy (nshell.presentation::copy-input-state-with state :suggestion :clear)))
        (and (string= buffer (nshell.presentation:input-state-buffer copy))
             (= cursor (nshell.presentation:input-state-cursor-pos copy))
             (null (nshell.presentation:input-state-suggestion copy))
             (string= suggestion (nshell.presentation:input-state-suggestion state))))))

  ;; Retained: pins ten :clear overrides and preserved values together; gen never sends :clear.
  (it "input-state-copy-with-preserves-and-clears-optional-fields"
    (let ((state (input-state
                  :buffer "abc"
                  :cursor-pos 1
                  :completion-index 2
                  :completion-base-buffer "base"
                  :completion-base-cursor 2
                  :last-candidates '("one" "two")
                  :suggestion "hint"
                  :mode :search
                  :vi-visual-anchor 3
                  :kill-ring '("kill")
                  :search-query "query"
                  :search-original-buffer "origin"
                  :search-original-cursor 4
                  :ask-original-mode :vi-command
                  :search-index 9)))
      (let ((preserved (nshell.presentation::copy-input-state-with
                        state
                        :search-index 10))
            (cleared (nshell.presentation::copy-input-state-with
                      state
                      :completion-base-buffer :clear
                      :completion-base-cursor :clear
                      :last-candidates :clear
                      :suggestion :clear
                      :vi-visual-anchor :clear
                      :kill-ring :clear
                      :search-query :clear
                      :search-original-buffer :clear
                      :search-original-cursor :clear
                      :ask-original-mode :clear)))
        (expect :vi-command :to-be (nshell.presentation::input-state-ask-original-mode preserved))
        (expect :insert :to-be (nshell.presentation::input-state-ask-original-mode cleared))
        (is-input-state preserved
                        :buffer "abc"
                        :cursor-pos 1
                        :completion-index 2
                        :completion-base-buffer "base"
                        :completion-base-cursor 2
                        :last-candidates '("one" "two")
                        :suggestion "hint"
                        :mode :search
                        :vi-visual-anchor 3
                        :kill-ring '("kill")
                        :search-query "query"
                        :search-original-buffer "origin"
                        :search-original-cursor 4
                        :search-index 10)
        (is-input-state cleared
                        :buffer "abc"
                        :cursor-pos 1
                        :completion-index 2
                        :completion-base-buffer nil
                        :completion-base-cursor nil
                        :last-candidates nil
                        :suggestion nil
                        :mode :search
                        :vi-visual-anchor nil
                        :kill-ring nil
                        :search-query ""
                        :search-original-buffer ""
                        :search-original-cursor nil
                        :search-index 9))))

  ;; Retained: :completion-index -1 clears base-buffer/base-cursor; gen-input-state resets them.
  (it "input-state-copy-with-resets-completion-state"
    (let* ((expander (lambda (text) text))
           (state (input-state
                   :buffer "abcdef"
                   :cursor-pos 6
                   :completion-index 2
                   :completion-base-buffer "prefix"
                   :completion-base-cursor 3
                   :abbreviation-expander expander))
           (copy (nshell.presentation::copy-input-state-with
                  state
                  :buffer "xy"
                  :completion-index -1)))
      (expect -1 :to-equal
              (nshell.presentation::input-state-completion-index copy))
      (expect nil :to-be
              (nshell.presentation::input-state-completion-base-buffer copy))
      (expect nil :to-be
              (nshell.presentation::input-state-completion-base-cursor copy))
      (expect expander :to-be
              (nshell.presentation::input-state-abbreviation-expander copy))))

  ;; Retained: mistyped overrides fall back to the old value; gen-input-state never mistypes a slot.
  (it "input-state-copy-with-rejects-invalid-typed-overrides"
    (let* ((expander (lambda (text) text))
           (state (input-state
                   :buffer "abc"
                   :cursor-pos 1
                   :completion-base-buffer "base"
                   :completion-base-cursor 2
                   :mode :vi-c
                   :vi-visual-anchor 2
                   :abbreviation-expander expander))
           (copy (nshell.presentation::copy-input-state-with
                  state
                  :completion-base-buffer 7
                  :completion-base-cursor "not-an-integer"
                  :mode nil
                  :vi-visual-anchor nil
                  :abbreviation-expander nil)))
      (is-input-state copy
                      :completion-base-buffer "base"
                      :completion-base-cursor 2
                      :mode :vi-c
                      :vi-visual-anchor nil)
      (expect expander :to-be
              (nshell.presentation::input-state-abbreviation-expander copy))))

  ;; Retained: input-edit-snapshot is private, not a list, read by %-accessors; an API boundary.
  (it "input-edit-snapshot-is-private-value"
    (let* ((state (nshell.presentation:make-input-state :buffer "abc"
                                                        :cursor-pos 2))
           (snapshot (nshell.presentation::input-edit-snapshot state)))
      (expect (nshell.presentation::%input-edit-snapshot-p snapshot) :to-be-truthy)
      (expect (listp snapshot) :to-be-falsy)
      (expect "abc" :to-equal (nshell.presentation::%input-edit-snapshot-buffer snapshot))
      (expect 2 :to-equal (nshell.presentation::%input-edit-snapshot-cursor-pos snapshot))))

  ;; Retained: %undo-stack-step is a private struct, not a list; asserts its stack push contract.
  (it "input-undo-stack-step-is-private-value"
    (let* ((base (nshell.presentation:make-input-state :buffer "ab"
                                                       :cursor-pos 2))
           (previous-state (nshell.presentation:make-input-state :buffer "a"
                                                                 :cursor-pos 1))
           (next-state (nshell.presentation:make-input-state :buffer "abc"
                                                             :cursor-pos 3))
           (previous (nshell.presentation::input-edit-snapshot previous-state))
           (next (nshell.presentation::input-edit-snapshot next-state))
           (undo-state (nshell.presentation::copy-input-state-with
                        base
                        :undo-stack (list previous)
                        :redo-stack nil))
           (redo-state (nshell.presentation::copy-input-state-with
                        base
                        :undo-stack nil
                        :redo-stack (list next)))
           (undo-step (nshell.presentation::undo-stack-step-for-direction
                       undo-state
                       :undo))
           (redo-step (nshell.presentation::undo-stack-step-for-direction
                       redo-state
                       :redo)))
      (expect (nshell.presentation::%undo-stack-step-p undo-step) :to-be-truthy)
      (expect (listp undo-step) :to-be-falsy)
      (expect previous :to-be (nshell.presentation::%undo-stack-step-snapshot undo-step))
      (expect (nshell.presentation::%undo-stack-step-undo-stack undo-step) :to-be-null)
      (expect 1 :to-equal (length (nshell.presentation::%undo-stack-step-redo-stack
                      undo-step)))
      (expect (nshell.presentation::%input-edit-snapshot-p
           (first (nshell.presentation::%undo-stack-step-redo-stack
                   undo-step))) :to-be-truthy)
      (expect (nshell.presentation::%undo-stack-step-p redo-step) :to-be-truthy)
      (expect (listp redo-step) :to-be-falsy)
      (expect next :to-be (nshell.presentation::%undo-stack-step-snapshot redo-step))
      (expect 1 :to-equal (length (nshell.presentation::%undo-stack-step-undo-stack
                      redo-step)))
      (expect (nshell.presentation::%undo-stack-step-redo-stack redo-step) :to-be-null)
      (expect (fboundp 'nshell.presentation::make-undo-stack-step) :to-be-falsy)))

  ;; Retained: %undo-recording-transition/-step are private structs; asserts two stack pushes.
  (it "input-undo-recording-step-is-private-value"
    (let* ((old-state (nshell.presentation:make-input-state :buffer "ab"
                                                            :cursor-pos 2))
           (new-state (nshell.presentation:make-input-state :buffer "abc"
                                                            :cursor-pos 3))
           (existing-state (nshell.presentation:make-input-state :buffer "a"
                                                                 :cursor-pos 1))
           (redo-state (nshell.presentation:make-input-state :buffer "abcd"
                                                             :cursor-pos 4))
           (existing (nshell.presentation::input-edit-snapshot existing-state))
           (redo (nshell.presentation::input-edit-snapshot redo-state))
           (new-state-with-history
             (nshell.presentation::copy-input-state-with
              new-state
              :undo-stack (list existing)
              :redo-stack (list redo)))
           (recorded-transition
             (nshell.presentation::undo-recording-transition
              old-state
              new-state-with-history
              :suggest-update
              (input-key-event :char #\c)))
           (ignored-transition
             (nshell.presentation::undo-recording-transition
              old-state
              new-state-with-history
              :suggest-update
              (input-key-event :ctrl-underscore)))
           (step (nshell.presentation::undo-recording-step-for-transition
                  recorded-transition))
           (recorded (nshell.presentation::apply-undo-recording-step
                       new-state-with-history
                       step))
           (ignored (nshell.presentation::undo-recording-step-for-transition
                     ignored-transition)))
      (expect (nshell.presentation::%undo-recording-transition-p
           recorded-transition) :to-be-truthy)
      (expect (listp recorded-transition) :to-be-falsy)
      (expect (nshell.presentation::%undo-recording-step-p step) :to-be-truthy)
      (expect (listp step) :to-be-falsy)
      (expect 2 :to-equal (length (nshell.presentation::%undo-recording-step-undo-stack
                      step)))
      (expect "ab" :to-equal (nshell.presentation::%input-edit-snapshot-buffer
                    (first (nshell.presentation::%undo-recording-step-undo-stack
                            step))))
      (expect existing :to-be (second (nshell.presentation::%undo-recording-step-undo-stack
                       step)))
      (expect (nshell.presentation::%undo-recording-step-redo-stack step) :to-be-null)
      (expect 2 :to-equal (length (nshell.presentation::input-state-undo-stack recorded)))
      (expect (nshell.presentation::input-state-redo-stack recorded) :to-be-null)
      (expect ignored :to-be-null)
      (expect (fboundp 'nshell.presentation::make-undo-recording-transition) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-undo-recording-step) :to-be-falsy)))
  ;; Retained: pins make-input-state's literal defaults (:insert, -1, "") and a fresh copy.
  (it "input-state-defaults-are-stable"
    "Calling the public constructor and copy operation without overrides supplies a usable empty editing state."
    (let* ((state (nshell.presentation:make-input-state))
           (copy (nshell.presentation::copy-input-state-with state)))
      (expect "" :to-equal
              (nshell.presentation:input-state-buffer state))
      (expect 0 :to-equal
              (nshell.presentation:input-state-cursor-pos state))
      (expect -1 :to-equal
              (nshell.presentation::input-state-completion-index state))
      (expect :insert :to-be
              (nshell.presentation:input-state-mode state))
      (expect "" :to-equal
              (nshell.presentation::input-state-search-query state))
      (expect "" :to-equal
              (nshell.presentation::input-state-search-original-buffer state))
      (expect 0 :to-equal
              (nshell.presentation::input-state-search-index state))
      (expect (eq state copy) :to-be-falsy)
      (expect "" :to-equal
              (nshell.presentation:input-state-buffer copy))
      (expect 0 :to-equal
              (nshell.presentation:input-state-cursor-pos copy))
      (expect :insert :to-be
              (nshell.presentation:input-state-mode copy)))))
