(in-package #:nshell/test)

(describe "input-state-tests"
  ;; Property: Toggling sudo twice restores an unprefixed command and cursor.
  (it "pbt-sudo-prefix-round-trip"
    (check-property (:trials 50)
        ((word (gen-shell-word :min-length 1 :max-length 12)))
      (let* ((buffer (concatenate (quote string) "echo " word))
             (cursor (length buffer))
             (state (input-state :buffer buffer :cursor-pos cursor)))
        (multiple-value-bind (prefixed first-output) (reduce-once state :alt-s)
          (multiple-value-bind (restored second-output) (reduce-once prefixed :alt-s)
            (and (eq :suggest-update first-output)
                 (eq :suggest-update second-output)
                 (string= (concatenate (quote string) "sudo " buffer)
                          (nshell.presentation:input-state-buffer prefixed))
                 (string= buffer (nshell.presentation:input-state-buffer restored))
                 (= cursor (nshell.presentation:input-state-cursor-pos restored))))))))

  ;; Property: Backspace and delete remove the character on the selected side.
  (it "pbt-input-state-backspace-removes-character-before-cursor-and-delete"
    (flet ((check-deletion (left before after right)
             (let* ((buffer (concatenate (quote string) left before after right))
                    (cursor (+ (length left) (length before)))
                    (state (input-state :buffer buffer :cursor-pos cursor)))
               (multiple-value-bind (back back-output) (reduce-once state :backspace)
                 (multiple-value-bind (forward forward-output) (reduce-once state :delete)
                   (and (eq :suggest-update back-output)
                        (eq :suggest-update forward-output)
                        (string= (concatenate (quote string) left after right)
                                 (nshell.presentation:input-state-buffer back))
                        (= (length left) (nshell.presentation:input-state-cursor-pos back))
                        (string= (concatenate (quote string) left before right)
                                 (nshell.presentation:input-state-buffer forward))
                        (= cursor (nshell.presentation:input-state-cursor-pos forward))))))))
      (expect (check-deletion "a" "b" "c" "") :to-be-truthy)
      (check-property (:trials 50)
          ((left (gen-shell-word :min-length 1 :max-length 10))
           (right (gen-shell-word :min-length 1 :max-length 10)))
        (check-deletion left "X" "Y" right))))

  ;; Property: Enter executes nonempty plain input without changing its text.
  (it "pbt-enter-executes-plain-input"
    (check-property (:trials 50)
        ((word (gen-shell-word :min-length 1 :max-length 10)))
      (let* ((buffer (concatenate (quote string) "echo " word))
             (state (input-state :buffer buffer :cursor-pos (length buffer))))
        (multiple-value-bind (next output) (reduce-once state :enter)
          (and (eq :execute output)
               (string= buffer (nshell.presentation:input-state-buffer next))
               (= (length buffer) (nshell.presentation:input-state-cursor-pos next)))))))

  ;; Retained: alt-s toggles sudo, clears it; gen-input-state has no non-EOL suggestion or index.
  (it "input-state-alt-s-toggles-sudo-prefix"
    (let ((state (completion-session-state
                  :buffer "apt update"
                  :cursor-pos 3
                  :completion-index 2
                  :suggestion " && apt upgrade")))
      (with-expected-input-state-reduction (prefixed prefixed-output)
          state
          (reduce-once state :alt-s)
          :suggest-update
          (:buffer "sudo apt update"
           :cursor-pos 8
           :completion-index -1
           :suggestion nil)
        (with-expected-input-state-reduction (unprefixed unprefixed-output)
            prefixed
            (reduce-once prefixed :alt-s)
            :suggest-update
            (:buffer "apt update" :cursor-pos 3)))))

  ;; Retained: pins the literal :paste data (:TEXT "XY") and results "axb"/2 and "aXYb"/3.
  (it "input-state-public-dispatch-inserts-char-and-paste"
    (let ((state (input-state :buffer "ab" :cursor-pos 1)))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :char #\x)
          :suggest-update
          (:buffer "axb" :cursor-pos 2)))
    (let ((state (input-state :buffer "ab" :cursor-pos 1)))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :paste nil nil (list :text "XY"))
          :suggest-update
          (:buffer "aXYb" :cursor-pos 3))))

  ;; Retained: ctrl-e keeps session at EOL; gen-input-state has no non-EOL suggestion or index.
  (it "input-state-public-dispatch-moves-to-eol"
    (let ((state (completion-session-state
                  :buffer "git"
                  :cursor-pos 1
                  :completion-index 1
                  :suggestion " status")))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :ctrl-e)
          :redraw
          (:buffer "git"
           :cursor-pos 3
           :completion-index 1
           :suggestion " status"))))

  ;; Retained: ctrl-l keeps the whole state; gen-input-state has no non-EOL suggestion or index.
  (it "input-state-ctrl-l-emits-clear-screen-without-state-change"
    (let ((state (completion-session-state
                  :buffer "git"
                  :cursor-pos 2
                  :completion-index 1
                  :suggestion " status")))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :ctrl-l)
          :clear-screen
          (:buffer "git"
           :cursor-pos 2
           :completion-index 1
           :suggestion " status"))))

  ;; Retained: unknown key no-ops the state; gen-input-state has no non-EOL suggestion or index.
  (it "input-state-unknown-key-event-noops-through-reducer"
    (let ((state (completion-session-state
                  :buffer "git"
                  :cursor-pos 2
                  :completion-index 1
                  :suggestion " status")))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :unknown)
          :none
          (:buffer "git"
           :cursor-pos 2
           :completion-index 1
           :suggestion " status"))))

  ;; Retained: ctrl-p/ctrl-n request history; gen-input-state has no non-EOL suggestion or index.
  (it "input-state-ctrl-p-and-ctrl-n-request-history-navigation"
    (let ((state (completion-session-state
                  :buffer "git"
                  :cursor-pos 2
                  :completion-index 1
                  :suggestion " status")))
      (with-expected-input-state-reduction (prev-state prev-output)
          state
          (reduce-once state :ctrl-p)
          :history-prev
          (:buffer "git"
           :cursor-pos 2
           :completion-index 1
           :suggestion " status"))
      (with-expected-input-state-reduction (next-state next-output)
          state
          (reduce-once state :ctrl-n)
          :history-next
          (:buffer "git" :cursor-pos 2))))

  ;; Retained: the nil :char event is outside gen-key-event, which always carries a character.
  (it "input-state-dispatches-delete-and-ignores-nil-char"
    (let ((state (input-state :buffer "abc" :cursor-pos 1)))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :char nil)
          :none
          (:buffer "abc" :cursor-pos 1))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :delete)
          :suggest-update
          (:buffer "ac" :cursor-pos 1)))))

  ;; Retained: gen-input-state never sets :completion-index; "tail" pins alt-dot recovery.
  (it "input-state-alt-dot-requests-last-history-argument"
    (let ((state (completion-session-state
                  :buffer "echo "
                  :cursor-pos 5
                  :completion-index 1
                  :suggestion "tail")))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :alt-dot)
          :insert-last-argument
          (:buffer "echo "
           :cursor-pos 5
           :completion-index 1
           :suggestion "tail"))))

  ;; Retained: pins the :edit-command dispatch output and the unchanged "echo before"/11 state.
  (it "input-state-alt-e-requests-external-command-edit"
    (let ((state (input-state :buffer "echo before" :cursor-pos 11)))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :alt-e)
          :edit-command
          (:buffer "echo before"
           :cursor-pos 11))))


  ;; Retained: gen-input-state never sets :completion-index; " hello" pins Enter invalidation.
  (it "input-state-enter-does-not-accept-suggestion-at-eol"
    (let ((state (completion-session-state
                  :buffer "echo"
                  :cursor-pos 4
                  :completion-index 1
                  :suggestion " hello")))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :enter)
          :execute
          (:buffer "echo"
           :cursor-pos 4
           :completion-index -1
           :suggestion nil))))

  ;; Retained: fixes :completion-index 2, a non-nil :abbreviation-expander and :suggestion on Enter.
  (it "input-state-enter-expands-abbreviation-without-accepting-suggestion"
    (let ((state (completion-session-state
                  :buffer "gco"
                  :cursor-pos 3
                  :completion-index 2
                  :suggestion " ignored"
                  :abbreviation-expander
                  (lambda (token)
                    (when (string= token "gco")
                      "git checkout")))))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :enter)
          :execute
          (:buffer "git checkout"
           :cursor-pos 12
           :completion-index -1
           :suggestion nil))))

  ;; Retained: expected buffer fixes a literal newline at cursor 5; gen-prompt-text yields none.
  (it "input-state-inserts-continuation-newline-at-cursor"
    (let ((state (input-state :buffer "echo \"hi\"" :cursor-pos 5)))
      (with-expected-input-state-reduction (new-state output)
          state
          (nshell.presentation:insert-newline-at-cursor state)
          :suggest-update
          (:buffer (format nil "echo ~%\"hi\"")
           :cursor-pos 6))))

  ;; Retained: expected buffer fixes the two-space indent after a newline; gen-prompt-text has none.
  (it "input-state-inserts-indented-continuation-newline-at-cursor"
    (let ((state (input-state :buffer "echo |" :cursor-pos 6)))
      (with-expected-input-state-reduction (new-state output)
          state
          (nshell.presentation:insert-newline-at-cursor state :indent 2)
          :suggest-update
          (:buffer (format nil "echo |~%  ")
           :cursor-pos 9))))

  ;; Retained: the empty-buffer branch pins the literal :quit output before any deletion path.
  (it "input-state-ctrl-d-empty-quits-but-non-empty-deletes"
    (multiple-value-bind (empty-state empty-output)
        (reduce-once (input-state) :ctrl-d)
      (declare (ignore empty-state))
      (expect :quit :to-be empty-output))
    (let ((state (input-state :buffer "ab" :cursor-pos 1)))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :ctrl-d)
          :suggest-update
          (:buffer "a" :cursor-pos 1))))

  ;; Retained: :completion-index 3 and :suggestion invalidated by Ctrl-T; the generator resets them.
  (it "input-state-ctrl-t-transposes-chars-around-cursor"
  (with-fresh-input-dispatch-bindings
    (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "ctrl-t" "transpose-chars"))
    (let ((state (completion-session-state
                  :buffer "abcd"
                  :cursor-pos 2
                  :completion-index 3
                  :suggestion " ignored")))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :ctrl-t)
          :suggest-update
          (:buffer "acbd"
           :cursor-pos 3
           :completion-index -1
           :suggestion nil)))))

  ;; Retained: fixes buffer "abcd" with cursor at EOL, the last-two-chars branch.
  (it "input-state-ctrl-t-at-eol-transposes-last-two-chars"
  (with-fresh-input-dispatch-bindings
    (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "ctrl-t" "transpose-chars"))
    (let ((state (input-state
                  :buffer "abcd"
                  :cursor-pos 4)))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :ctrl-t)
          :suggest-update
          (:buffer "abdc" :cursor-pos 4)))))

  ;; Without vi mode, fzf, or a user binding, Ctrl-T keeps the transpose default.
  (it "input-state-ctrl-t-transposes-by-default-without-vi-mode-or-fzf"
    (with-fresh-input-dispatch-bindings
      (let ((nshell.presentation::*vi-mode-enabled* nil)
            (nshell.presentation::*fzf-available-p* nil))
        (loop for (buffer cursor expected expected-cursor)
                in '(("abcd" 2 "acbd" 3)
                     ("abcd" 4 "abdc" 4))
              do (with-reduced-input-state (transposed output)
                     (reduce-once (input-state :buffer buffer :cursor-pos cursor) :ctrl-t)
                   (expect :suggest-update :to-be output)
                   (is-input-state transposed :buffer expected :cursor-pos expected-cursor)))
        (with-expected-noop-input-state-reductions (new-state output)
            :ctrl-t
            (list (input-state :buffer "" :cursor-pos 0)
                  (input-state :buffer "a" :cursor-pos 1)
                  (input-state :buffer "ab" :cursor-pos 0))))))

  ;; Retained: fixes three ctrl-t no-op cursor boundaries: empty, "a"/1, and "ab"/0.
  (it "input-state-ctrl-t-noops-without-left-char"
  (with-fresh-input-dispatch-bindings
    (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "ctrl-t" "transpose-chars"))
    (with-expected-noop-input-state-reductions (new-state output)
        :ctrl-t
        (list (input-state :buffer "" :cursor-pos 0)
              (input-state :buffer "a" :cursor-pos 1)
              (input-state :buffer "ab" :cursor-pos 0)))))

  ;; Retained: asserts public char-transposition constructors absent; an API visibility contract.
  (it "input-state-char-transposition-projects-buffer-and-cursor"
    (let ((transposition (nshell.presentation::char-transposition-at-cursor
                          "abcd" 2)))
      (expect (nshell.presentation::%char-transposition-p transposition) :to-be-truthy)
      (expect (nshell.presentation::%char-transposition-plan-p
           (nshell.presentation::char-transposition-plan transposition)) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::char-transposition-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::char-transposition-plan-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-char-transposition) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-char-transposition-plan) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::char-transposition-left) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::char-transposition-right) :to-be-falsy)
      (expect "acbd" :to-equal (nshell.presentation::char-transposition-buffer
                    transposition
                    "abcd"))
      (expect 3 :to-equal (nshell.presentation::char-transposition-cursor-pos
                transposition)))
    (let ((transposition (nshell.presentation::char-transposition-at-cursor
                          "abcd" 4)))
      (expect "abdc" :to-equal (nshell.presentation::char-transposition-buffer
                    transposition
                    "abcd"))
      (expect 4 :to-equal (nshell.presentation::char-transposition-cursor-pos
                transposition)))
    (expect (nshell.presentation::char-transposition-at-cursor "a" 1) :to-be-null)
    (expect (nshell.presentation::char-transposition-at-cursor "ab" 0) :to-be-null))

  ;; Retained: asserts public word-transform-edit constructors absent; an API visibility contract.
  (it "input-state-word-transform-edit-projects-token-replacement"
    (let* ((edit (nshell.presentation::word-transform-edit-at-cursor
                  "echo hello tail"
                  5
                  #'string-upcase))
           (plan (nshell.presentation::word-transform-edit-plan edit)))
      (expect (nshell.presentation::%word-transform-edit-p edit) :to-be-truthy)
      (expect (nshell.presentation::%word-transform-plan-p plan) :to-be-truthy)
      (expect plan :to-be (nshell.presentation::word-transform-edit-plan edit))
      (expect (fboundp 'nshell.presentation::%make-word-transform-edit) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%make-word-transform-plan) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::word-transform-edit-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transform-plan-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-word-transform-edit) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-word-transform-plan) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transform-edit-start) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transform-edit-end) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transform-edit-replacement) :to-be-falsy)
      (expect 5 :to-equal (nshell.presentation::word-transform-plan-start plan))
      (expect 10 :to-equal (nshell.presentation::word-transform-plan-end plan))
      (expect "HELLO" :to-equal (nshell.presentation::word-transform-plan-replacement plan))
      (expect "echo HELLO tail" :to-equal (nshell.presentation::word-transform-edit-buffer
                    edit
                    "echo hello tail"))
      (expect 10 :to-equal (nshell.presentation::word-transform-edit-cursor-pos edit)))
    (let ((edit (nshell.presentation::word-transform-edit-at-cursor
                 "echo hello"
                 0
                 (lambda (word)
                   (concatenate 'string word "-suffix")))))
      (expect "echo-suffix hello" :to-equal (nshell.presentation::word-transform-edit-buffer
                    edit
                    "echo hello"))
      (expect 11 :to-equal (nshell.presentation::word-transform-edit-cursor-pos edit)))
    (expect (nshell.presentation::word-transform-edit-at-cursor
               "   "
               0
               #'string-upcase) :to-be-null))

  ;; Retained: asserts public word-transposition constructors absent; an API visibility contract.
  (it "input-state-word-transposition-projects-token-swap"
    (let* ((transposition (nshell.presentation::word-transposition-at-cursor
                           "echo one two" 9))
           (plan (nshell.presentation::word-transposition-plan transposition)))
      (expect (nshell.presentation::%word-transposition-p transposition) :to-be-truthy)
      (expect (nshell.presentation::%word-transposition-plan-p plan) :to-be-truthy)
      (expect plan :to-be (nshell.presentation::word-transposition-plan transposition))
      (expect (fboundp 'nshell.presentation::%make-word-transposition) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%make-word-transposition-plan) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::word-transposition-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transposition-plan-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-word-transposition) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-word-transposition-plan) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transposition-left-start) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transposition-left-end) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transposition-middle-start) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transposition-middle-end) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transposition-right-start) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::word-transposition-right-end) :to-be-falsy)
      (expect 5 :to-equal (nshell.presentation::word-transposition-plan-left-start plan))
      (expect 8 :to-equal (nshell.presentation::word-transposition-plan-left-end plan))
      (expect 8 :to-equal (nshell.presentation::word-transposition-plan-middle-start plan))
      (expect 9 :to-equal (nshell.presentation::word-transposition-plan-middle-end plan))
      (expect 9 :to-equal (nshell.presentation::word-transposition-plan-right-start plan))
      (expect 12 :to-equal (nshell.presentation::word-transposition-plan-right-end plan))
      (expect "echo two one" :to-equal (nshell.presentation::word-transposition-buffer
                    transposition
                    "echo one two"))
      (expect 12 :to-equal (nshell.presentation::word-transposition-cursor-pos
                 transposition)))
    (expect (nshell.presentation::word-transposition-at-cursor "one" 3) :to-be-null))

  ;; Retained: gen-input-state never sets :completion-index; " ignored" pins alt-t invalidation.
  (it "input-state-alt-t-transposes-last-two-words-at-eol" (with-fresh-input-dispatch-bindings (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-t" "transpose-words")) (let ((state (completion-session-state
                  :buffer "echo one two"
                  :cursor-pos 12
                  :completion-index 3
                  :suggestion " ignored")))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :alt-t)
          :suggest-update
          (:buffer "echo two one"
           :cursor-pos 12
           :completion-index -1
           :suggestion nil)))))

  ;; Every case here transposes the two words around $cursor-pos via :alt-t and
  ;; checks the resulting buffer/cursor; only what counts as a "word" boundary
  ;; and where the cursor lands differ per case.
  ;; Retained: rows need quoted/escaped/operator tokens; gen-prompt-text excludes ", \ and |.
  (it-each (("word at cursor with previous word"
             "echo one two" 9
             "echo two one" 12)
            ("an escaped space as token content"
             "echo my\\ file.txt tail" 22
             "echo tail my\\ file.txt" 22)
            ("a quoted space as token content"
             "echo \"hello world\" tail" 23
             "echo tail \"hello world\"" 23)
            ("shell operators as word boundaries"
             "echo one|two" 12
             "echo two|one" 12))
      "input-state-alt-t transposes ~A"
      (description buffer cursor expected-buffer expected-cursor)
    (declare (ignore description))
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-be
              (nshell.presentation::input-dispatch-set-binding
               "alt-t" "transpose-words"))
      (let ((state (input-state :buffer buffer :cursor-pos cursor)))
        (with-expected-input-state-reduction (new-state output)
            state
            (reduce-once state :alt-t)
            :suggest-update
            (:buffer expected-buffer :cursor-pos expected-cursor)))))

  ;; Retained: fixes three no-op states: empty, "one"/3, and "one "/4 (fewer than two words).
  (it "input-state-alt-t-noops-without-two-words" (with-fresh-input-dispatch-bindings (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-t" "transpose-words")) (with-expected-noop-input-state-reductions (new-state output)
        :alt-t
        (list (input-state :buffer "" :cursor-pos 0)
              (input-state :buffer "one" :cursor-pos 3)
              (input-state :buffer "one " :cursor-pos 4)))))

  ;; Retained: five removed keys default to :none and stay bindable; a dispatch-table contract.
  (it-each (("ctrl-x" :ctrl-x)
            ("alt-ctrl-right" :alt-ctrl-right)
            ("alt-ctrl-left" :alt-ctrl-left)
            ("shift-alt-ctrl-right" :shift-alt-ctrl-right)
            ("shift-alt-ctrl-left" :shift-alt-ctrl-left))
    "input-state-removed-default-binding-~A-stays-bindable"
    (key-name key-event)
  (with-fresh-input-dispatch-bindings
    (expect :none :to-be
            (gethash key-event nshell.presentation::*input-dispatch-bindings*))
    (expect :ok :to-be
            (nshell.presentation::input-dispatch-set-binding
             key-name "clear-input"))))
(it "G01 transpose at end of line"
  (with-fresh-input-dispatch-bindings
    (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "ctrl-t" "transpose-chars"))
    (let ((state (input-state :buffer "echo ab" :cursor-pos 7)))
      (with-reduced-input-state (transposed) (reduce-once state :ctrl-t)
                                (is-input-state transposed :buffer "echo ba" :cursor-pos 7)))))
(it "command palette preserves input while searching and cancelling"
  (let ((state (input-state :buffer "echo keep" :cursor-pos 5)))
    (multiple-value-bind (opened output) (reduce-once state :alt-p)
      (expect :palette :to-be (nshell.presentation:input-state-mode opened))
      (expect :palette-start :to-be output)
      (expect "echo keep" :to-equal (nshell.presentation:input-state-buffer opened))
      (multiple-value-bind (searched search-output) (reduce-once opened :char #\h)
        (expect :palette-update :to-be search-output)
        (expect "h" :to-equal (nshell.presentation:input-state-search-query searched))
        (multiple-value-bind (cancelled cancel-output) (reduce-once searched :escape)
          (expect :insert :to-be (nshell.presentation:input-state-mode cancelled))
          (expect :palette-close :to-be cancel-output)
          (expect "echo keep" :to-equal (nshell.presentation:input-state-buffer cancelled))
          (expect 5 :to-equal (nshell.presentation:input-state-cursor-pos cancelled)))))))
(it "command palette matches ordered characters without changing candidate order"
  (let ((entries (list (list :text "git switch") (list :text "git status")
                       (list :text "history") (list :text "Git show"))))
    (expect (list "git switch" "Git show") :to-equal
            (mapcar (lambda (entry) (getf entry :text))
                    (nshell.presentation::%command-palette-filter entries "GsW")))
    (expect entries :to-equal (nshell.presentation::%command-palette-filter entries ""))
    (expect nil :to-equal (nshell.presentation::%command-palette-filter nil "x"))
    (expect nil :to-equal (nshell.presentation::%command-palette-filter entries "zzz"))))
(it "command palette ctrl-c restores vi command input"
  (let ((state (input-state :buffer "git status" :cursor-pos 2 :mode :vi-command)))
    (multiple-value-bind (opened output) (reduce-once state :alt-p)
      (expect :palette-start :to-be output)
      (expect :vi-palette :to-be (nshell.presentation:input-state-mode opened))
      (multiple-value-bind (closed close-output) (reduce-once opened :ctrl-c)
        (expect :palette-close :to-be close-output)
        (expect :vi-command :to-be (nshell.presentation:input-state-mode closed))
        (expect "git status" :to-equal (nshell.presentation:input-state-buffer closed))
        (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos closed))))))
