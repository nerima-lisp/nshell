(in-package #:nshell/test)

;;; Vi-mode reducer behavior. ESC only enters vi normal mode when
;;; *VI-MODE-ENABLED* is true. Most tests start from a command-mode fixture.

(describe "input-state-tests"
  ;; Property: Escape enters command mode at the preceding character.
  (it "pbt-vi-escape-enters-command-mode"
    (check-property (:trials 50)
        ((buffer (gen-shell-word :max-length 16)))
      (with-vi-command-state (next (input-state :buffer buffer :cursor-pos (length buffer)))
        (and (eq :vi-command (nshell.presentation:input-state-mode next))
             (string= buffer (nshell.presentation:input-state-buffer next))
             (= (1- (length buffer)) (nshell.presentation:input-state-cursor-pos next))))))

  ;; Retained: fixed "echo hi" at cursor 7; ESC enters :vi-command mode at cursor 6.
  (it "vi-escape-enters-command-mode-and-moves-left"
    (with-vi-command-state (cmd (input-state :buffer "echo hi" :cursor-pos 7))
      (is-vi-command-state cmd :cursor-pos 6)))
  (it "vi-escape-l-accepts-case-insensitive-history-suggestion"
    (with-vi-command-state
        (command (input-state :buffer "ECHO f" :cursor-pos 6
                              :suggestion "irst one"
                              :suggestion-replacement "echo first one"))
      (with-reduced-input-state (accepted) (reduce-once command :char #\l)
        (expect "echo first one" :to-equal
                (nshell.presentation:input-state-buffer accepted)))))

  ;; Retained: pins *vi-mode-enabled* NIL; gen-input-state never binds that global flag.
  (it "vi-escape-is-inert-without-vi-mode"
    (let ((state (input-state :buffer "echo hi" :cursor-pos 7)))
      (with-reduced-input-state (after) (reduce-once state :escape)
        (is-input-state after :mode :insert :cursor-pos 7))))

  ;; Property: Right then left returns to the first character for nontrivial lines.
  (it "pbt-vi-hl-round-trip"
    (check-property (:trials 50)
        ((buffer (gen-shell-word :min-length 2 :max-length 16)))
      (with-vi-command-state (command (input-state :buffer buffer :cursor-pos 1))
        (multiple-value-bind (right right-output) (reduce-once command :char #\l)
          (multiple-value-bind (left left-output) (reduce-once right :char #\h)
            (and (eq right-output :redraw)
                 (eq left-output :redraw)
                 (= 1 (nshell.presentation:input-state-cursor-pos right))
                 (= 0 (nshell.presentation:input-state-cursor-pos left))
                 (string= buffer (nshell.presentation:input-state-buffer left))))))))

  ;; Retained: :vi-command plus clamping at the last column; gen-input-state is insert-only.
  (it "vi-hl-motion-and-bounds"
    (with-vi-command-state (cmd (input-state :buffer "abc" :cursor-pos 1))
      ;; ESC moved cursor 1 -> 0; l advances, h retreats, both clamped.
      (with-reduced-input-state (r1) (reduce-once cmd :char #\l)
        (is-input-state r1 :cursor-pos 1)
        (with-reduced-input-state (r2) (reduce-once r1 :char #\l)
          (is-input-state r2 :cursor-pos 2)
          ;; last column for "abc" in command mode is 2; cannot pass it.
          (with-reduced-input-state (r3) (reduce-once r2 :char #\l)
            (is-input-state r3 :cursor-pos 2)
            (with-reduced-input-state (r4) (reduce-once r3 :char #\h)
              (is-input-state r4 :cursor-pos 1)))))))

  ;; Retained: 2 then 0 builds count 20; gen-input-state never produces :vi-count or :vi-command.
  (it "vi-line-jumps-0-and-dollar"
    (with-vi-command-state (cmd (input-state :buffer "hello" :cursor-pos 2))
      (with-reduced-input-state (s0) (reduce-once cmd :char #\0)
        (is-input-state s0 :cursor-pos 0))
      (with-reduced-input-state (counted) (reduce-once cmd :char #\2)
        (with-reduced-input-state (counted-and-zero)
          (reduce-once counted :char #\0)
          (expect 1 :to-equal
                  (nshell.presentation:input-state-cursor-pos counted-and-zero))))
      (with-reduced-input-state (se) (reduce-once cmd :char #\$)
        (is-input-state se :cursor-pos 4))))

  ;; Retained: i inserts at the cursor, A appends at line end; :vi-command is not generated.
  (it "vi-i-returns-to-insert-mode"
    (with-vi-command-state (cmd (input-state :buffer "abc" :cursor-pos 0))
      (with-reduced-input-state (ins) (reduce-once cmd :char #\i)
        (is-input-state ins :mode :insert))
      ;; A enters insert at end of line.
      (with-reduced-input-state (app) (reduce-once cmd :char #\A)
        (is-input-state app :mode :insert :cursor-pos 3))))

  ;; Property: Vi x removes the leading character and keeps the remaining text.
  (it "pbt-vi-x-deletes-leading-character"
    (check-property (:trials 50)
        ((buffer (gen-shell-word :min-length 2 :max-length 16)))
      (with-vi-command-state (command (input-state :buffer buffer :cursor-pos 0))
        (multiple-value-bind (next output) (reduce-once command :char #\x)
          (declare (ignore output))
          (and (eq :vi-command (nshell.presentation:input-state-mode next))
               (string= (subseq buffer 1) (nshell.presentation:input-state-buffer next))
               (= 0 (nshell.presentation:input-state-cursor-pos next)))))))

  ;; Retained: pins exact "abc" at cursor 0 -> "bc" in :vi-command mode.
  (it "vi-x-deletes-character-under-cursor"
    (with-vi-command-state (cmd (input-state :buffer "abc" :cursor-pos 0))
      (with-reduced-input-state (del) (reduce-once cmd :char #\x)
        (is-input-state del :buffer "bc" :mode :vi-command))))

  ;; Retained: 3l, 2h and 3x need :vi-count; gen-input-state resets vi-count and mode.
  (it "vi-counted-motion-and-delete"
    (with-vi-command-state (cmd (input-state :buffer "abcdef" :cursor-pos 1))
      ;; ESC moved cursor 1 -> 0; 3l advances three columns and 2h retreats two.
      (with-reduced-input-states cmd (((right) :char #\3)
                                      ((right) :char #\l)
                                      ((left) :char #\2)
                                      ((left) :char #\h))
        (is-vi-command-state right :cursor-pos 3)
        (is-vi-command-state left :cursor-pos 1))
      (with-reduced-input-states cmd (((counted) :char #\3)
                                      ((deleted) :char #\x))
        (is-input-state deleted
                        :buffer "def"
                        :cursor-pos 0
                        :mode :vi-command))))

  ;; Retained: 2w and 2dw need :vi-count and the :vi-d pending mode; gen-input-state resets both.
  (it "vi-counted-word-motion-and-operator"
    (with-vi-command-state (cmd (input-state :buffer "one two three four"
                                              :cursor-pos 1))
      (with-reduced-input-states cmd (((counted) :char #\2)
                                      ((moved) :char #\w))
        (is-vi-command-state moved :cursor-pos 8))
      (with-reduced-input-states cmd (((counted) :char #\2)
                                      ((pending) :char #\d)
                                      ((deleted) :char #\w))
        (is-input-state deleted
                        :buffer "three four"
                        :cursor-pos 0
                        :mode :vi-command))))

  (it "vi-d-percent-keeps-the-operator-waiting"
    (with-vi-command-state (cmd (input-state :buffer "x(a b)y" :cursor-pos 2))
      (with-reduced-input-states cmd (((pending) :char #\d)
                                      ((waiting) :char #\%))
        (is-input-state waiting :buffer "x(a b)y" :cursor-pos 1 :mode :vi-d))))

  (it "vi-cc-keeps-the-line-break-and-counted-J-joins-once"
    (with-vi-command-state (cmd (input-state :buffer (format nil "abc~%def~%ghi")
                                              :cursor-pos 5))
      (with-reduced-input-states cmd (((pending) :char #\c)
                                      ((changed) :char #\c))
        (is-input-state changed :buffer (format nil "abc~%~%ghi") :cursor-pos 4
                                :mode :insert)))
    (with-vi-command-state (cmd (input-state :buffer (format nil "abc~%  def~%ghi")
                                              :cursor-pos 1))
      (with-reduced-input-states cmd (((counted) :char #\3)
                                      ((joined) :char #\J))
        (is-input-state joined :buffer (format nil "abc  def~%ghi") :cursor-pos 3
                               :mode :vi-command))))

  (it "vi-cW-changes-up-to-the-end-of-a-bigword"
    (with-vi-command-state (cmd (input-state :buffer "a.b c" :cursor-pos 0))
      (with-reduced-input-states cmd (((pending) :char #\c)
                                      ((changed) :char #\W))
        (is-input-state changed :buffer " c" :cursor-pos 0 :mode :insert))))

  ;; Retained: dd ends in :vi-command, cc in :insert; both need :vi-d/:vi-c pending modes.
  (it "vi-dd-clears-line-and-cc-enters-insert"
    (with-vi-command-state (cmd (input-state :buffer "hello world" :cursor-pos 3))
      ;; dd : two keystrokes delete the whole line.
      (with-reduced-input-state (pend) (reduce-once cmd :char #\d)
        (is-input-state pend :mode :vi-d)
        (with-reduced-input-state (cleared) (reduce-once pend :char #\d)
          (is-vi-command-state cleared :buffer "")))
      ;; cc : clear line and drop into insert mode.
      (with-reduced-input-state (cpend) (reduce-once cmd :char #\c)
        (with-reduced-input-state (changed) (reduce-once cpend :char #\c)
          (is-input-state changed :buffer "" :mode :insert)))))

  ;; Retained: asserts %make-vi-operator-edit private, plain constructor absent; an API boundary.
  (it "vi-operator-edit-projects-motion-plan"
    (let* ((state (nshell.presentation::copy-input-state-with
                   (input-state :buffer "one two three" :cursor-pos 4)
                   :mode :vi-d))
           (edit (nshell.presentation::vi-operator-edit-for-motion
                  state #\w :d)))
      (assert-symbol-boundaries
          :present (nshell.presentation::%make-vi-operator-edit)
          :absent (nshell.presentation::make-vi-operator-edit))
      (expect (nshell.presentation::vi-operator-edit-p edit) :to-be-truthy)
      (expect 4 :to-equal (nshell.presentation::vi-operator-edit-start edit))
      (expect 8 :to-equal (nshell.presentation::vi-operator-edit-end edit))
      (expect 4 :to-equal (nshell.presentation::vi-operator-edit-cursor edit))
      (expect :vi-command :to-be (nshell.presentation::vi-operator-edit-end-mode edit))))

  (it "vi-c-dollar-enters-insert-with-the-tail-on-the-kill-ring"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (is-input-state (%vi-type-keys
                       (input-state :buffer "one two" :cursor-pos 4 :mode :vi-command)
                       "c$")
                      :buffer "one "
                      :cursor-pos 4
                      :mode :insert
                      :kill-ring '("two"))))

  ;; Retained: D needs :vi-command and a kill-ring write; gen-input-state never produces vi mode.
  (it "vi-D-kills-to-end-of-line"
    (let* ((base (input-state :buffer "hello world" :cursor-pos 6))
           ;; ESC moves cursor 6 -> 5 (the space); place it on 'w' via l.
           (on-w nil))
      (with-vi-command-state (cmd base)
        (setf on-w (reduce-once-state cmd :char #\l))
        (with-reduced-input-state (killed) (reduce-once on-w :char #\D)
          (is-vi-command-state killed :buffer "hello ")))))

  ;; Retained: j and k emit :history-prev/:history-next in :vi-command, not in insert mode.
  (it "vi-j-k-emit-history-navigation"
    (with-vi-command-state (cmd (input-state :buffer "x" :cursor-pos 0))
      (multiple-value-bind (s out) (reduce-once cmd :char #\k)
        (declare (ignore s))
        (expect :history-prev :to-be out))
      (multiple-value-bind (s out) (reduce-once cmd :char #\j)
        (declare (ignore s))
        (expect :history-next :to-be out))))

  ;; Retained: v must set :vi-visual-anchor; gen-input-state has no :vi-visual mode or anchor.
  (it "vi-v-enters-visual-mode-with-anchor"
    (with-vi-visual-state (cmd (input-state :buffer "abcdef" :cursor-pos 1) visual)
      (is-vi-visual-state visual
                          :cursor-pos 0
                          :vi-visual-anchor 0)))

  ;; Retained: escape must nil :vi-visual-anchor; gen-input-state never produces visual state.
  (it "vi-visual-motion-and-escape-clears-anchor"
    (with-vi-visual-state (cmd (input-state :buffer "abcdef" :cursor-pos 1) visual)
      (with-reduced-input-states visual (((counted) :char #\2)
                                         ((moved) :char #\l)
                                         ((escaped) :escape))
        (is-vi-visual-state moved
                            :cursor-pos 2
                            :vi-visual-anchor 0)
        (is-vi-command-state escaped
                             :cursor-pos 2
                             :vi-visual-anchor nil))))

  ;; Retained: visual d kills both endpoints into kill-ring; gen-input-state has no visual anchor.
  (it "vi-visual-delete-is-inclusive-and-populates-kill-ring"
    (with-vi-visual-state (cmd (input-state :buffer "abcdef" :cursor-pos 1) visual)
      (with-reduced-input-states visual (((counted) :char #\2)
                                         ((moved) :char #\l)
                                         ((deleted) :char #\d))
        (is-input-state deleted
                        :buffer "def"
                        :cursor-pos 0
                        :mode :vi-command
                        :vi-visual-anchor nil
                        :kill-ring '("abc")))))

  ;; Retained: visual c deletes selection into kill-ring, enters :insert; gen has no visual mode.
  (it "vi-visual-change-enters-insert-mode"
    (with-vi-visual-state (cmd (input-state :buffer "abcdef" :cursor-pos 1) visual)
      (with-reduced-input-states visual (((moved) :char #\l)
                                         ((changed) :char #\c))
        (is-input-state changed
                        :buffer "cdef"
                        :cursor-pos 0
                        :mode :insert
                        :vi-visual-anchor nil
                        :kill-ring '("ab")))))

  ;; Retained: visual y keeps the buffer, fills kill-ring, exits visual; gen has no visual mode.
  (it "vi-visual-yank-preserves-buffer-and-exits"
    (with-vi-visual-state (cmd (input-state :buffer "abcdef" :cursor-pos 1) visual)
      (with-reduced-input-states visual (((counted) :char #\2)
                                         ((moved) :char #\l)
                                         ((yanked copy-output) :char #\y))
        (expect :redraw :to-be copy-output)
        (is-input-state yanked
                        :buffer "abcdef"
                        :cursor-pos 3
                        :mode :vi-command
                        :vi-visual-anchor nil
                        :kill-ring '("abc")))))

  ;; Retained: 2l then o swaps cursor and anchor; gen-input-state never produces vi-count or anchor.
  (it "vi-visual-o-swaps-anchor-and-cursor"
    (with-vi-visual-state (cmd (input-state :buffer "abcdef" :cursor-pos 1) visual)
      (with-reduced-input-states visual (((counted) :char #\2)
                                         ((moved) :char #\l)
                                         ((swapped) :char #\o))
        (is-vi-visual-state swapped
                            :cursor-pos 0
                            :vi-visual-anchor 2))))

  ;; Retained: a, I, C and s pin four boundaries in :vi-command; gen-input-state has no vi mode.
  (it "vi-a-I-C-s-enter-insert-or-change"
    "a appends after cursor, I inserts at line start, C changes to end, s substitutes."
    ;; ESC on cursor-pos 2 moves it to 1 (pos=1 throughout this test).
    (with-vi-command-state (cmd (input-state :buffer "abcdef" :cursor-pos 2))
      ;; a: insert at pos+1 = 2 (one past the char under cursor).
      (with-reduced-input-state (app) (reduce-once cmd :char #\a)
        (is-input-state app :mode :insert :cursor-pos 2))
      ;; I: insert at line start (always column 0).
      (with-reduced-input-state (ins) (reduce-once cmd :char #\I)
        (is-input-state ins :mode :insert :cursor-pos 0))
      ;; C: kill from pos=1 to end, leaving "a", cursor stays at 1.
      (with-reduced-input-state (changed) (reduce-once cmd :char #\C)
        (is-input-state changed :buffer "a" :mode :insert :cursor-pos 1))
      ;; s: kill one char at pos=1 ("b"), leaving "acdef", cursor at 1.
      (with-reduced-input-state (sub) (reduce-once cmd :char #\s)
        (is-input-state sub :buffer "acdef" :mode :insert :cursor-pos 1))))

  ;; Retained: e and ^ plus NFD marks in :vi-command; gen-prompt-text has no combining chars.
  (it "vi-e-and-caret-motions"
    "e moves to word ends on grapheme boundaries; ^ moves to column 0."
    (with-vi-command-state (cmd (input-state :buffer "one two three" :cursor-pos 0))
      ;; e: advance to last char of first word (index 2).
      (with-reduced-input-state (end1) (reduce-once cmd :char #\e)
        (is-vi-command-state end1 :cursor-pos 2))
      ;; ^ is always line-start (contrast with 0, which accumulates count when active).
      (with-vi-command-state (mid (input-state :buffer "hello" :cursor-pos 4))
        (with-reduced-input-state (start) (reduce-once mid :char #\^)
          (is-vi-command-state start :cursor-pos 0))))
    (with-vi-command-state
        (nfd-command (input-state :buffer "echo é" :cursor-pos 7))
      (with-reduced-input-states nfd-command
          (((end) :char #\e)
           ((deleted) :char #\x))
        (expect 5 :to-equal
                (nshell.presentation:input-state-cursor-pos end))
        (expect "echo " :to-equal
                (nshell.presentation:input-state-buffer deleted))))
    (with-vi-command-state
        (word-motion (input-state :buffer "é one" :cursor-pos 0))
      (with-reduced-input-states word-motion
          (((forward) :char #\w)
           ((backward) :char #\b))
        (expect 3 :to-equal
                (nshell.presentation:input-state-cursor-pos forward))
        (expect 0 :to-equal
                (nshell.presentation:input-state-cursor-pos backward)))))

  ;; Retained: i/a in visual mode clear the anchor then enter :insert; gen has no visual mode.
  (it "vi-visual-insert-exits-visual-before-entering-insert"
    "i and a in visual mode cancel the selection and enter insert mode."
    (with-vi-visual-state (cmd (input-state :buffer "abcdef" :cursor-pos 1) visual)
      ;; Move right to select "ab" then press i to cancel visual and insert.
      (with-reduced-input-states visual (((moved) :char #\l)
                                         ((inserted) :char #\i))
        (is-input-state inserted :mode :insert :vi-visual-anchor nil))
      ;; a in visual: same cancel, cursor advances by 1.
      (with-reduced-input-states visual (((moved) :char #\l)
                                         ((appended) :char #\a))
        (is-input-state appended :mode :insert :vi-visual-anchor nil))))

  ;; Property: each fixed or generated step is applied exactly COUNT times.
  (it "vi-counted-position-applies-step-n-times"
    (flet ((valid-p (pos count delta)
             (= (+ pos (* count delta))
                (nshell.presentation::%vi-counted-position
                 pos count (lambda (p) (+ p delta))))))
      (dolist (case '((0 5 1) (5 5 -1) (3 0 1) (3 2 2)))
        (expect (apply #'valid-p case) :to-be-truthy))
      (check-property (:trials 50)
          ((pos (gen-in-range 0 30))
           (count (gen-in-range 0 20))
           (delta (gen-in-range -2 2)))
        (valid-p pos count delta))))

  ;; Property: every digit extends the decimal repeat count.
  (it "vi-accumulate-count-builds-multi-digit-repeat-count"
    (flet ((valid-p (digits)
             (loop with state = (input-state :buffer "")
                   with expected = 0
                   for digit across digits
                   do (setf expected (+ (* 10 expected) (digit-char-p digit))
                            state (nshell.presentation::%vi-accumulate-count state digit))
                   always (= expected (nshell.presentation::input-state-vi-count state)))))
      (expect (valid-p "312") :to-be-truthy)
      (check-property (:trials 50)
          ((first (gen-in-range 1 9))
           (second (gen-in-range 0 9))
           (third (gen-in-range 0 9)))
        (valid-p (format nil "~d~d~d" first second third)))))

  ;; Retained: %make-vi-input-transition is private, plain constructor absent; an API boundary.
  (it "vi-input-transition-clears-count-before-commit"
    "Vi reducer output should pass through a typed transition boundary before multiple values."
    (let* ((state (input-state :buffer "abcdef"
                               :cursor-pos 3
                               :mode :vi-command
                               :vi-count 12))
           (transition (nshell.presentation::vi-input-transition-clearing-count
                        state :history-prev)))
      (assert-symbol-boundaries
          :present (nshell.presentation::%make-vi-input-transition)
          :absent (nshell.presentation::make-vi-input-transition))
      (expect (nshell.presentation::vi-input-transition-p transition) :to-be-truthy)
      (expect :history-prev :to-be (nshell.presentation::vi-input-transition-output transition))
      (expect (nshell.presentation::input-state-vi-count
                 (nshell.presentation::vi-input-transition-state transition)) :to-be-null)
      (multiple-value-bind (committed output)
          (nshell.presentation::commit-vi-input-transition transition)
        (expect :history-prev :to-be output)
        (is-vi-command-state committed
                             :buffer "abcdef"
                             :cursor-pos 3)
        (expect (nshell.presentation::input-state-vi-count committed) :to-be-null))))

  (it "vi-visual-x-kills-the-inclusive-range-and-clears-completion"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (let ((killed (%vi-type-keys
                     (input-state :buffer "abcdef"
                                  :cursor-pos 4
                                  :mode :vi-visual
                                  :vi-visual-anchor 1
                                  :kill-ring '("old")
                                  :completion-index 1
                                  :completion-base-buffer "abcdef"
                                  :completion-base-cursor 4
                                  :last-candidates '("alpha")
                                  :suggestion "tail")
                     "x")))
        (is-vi-command-state killed
                             :buffer "af"
                             :cursor-pos 1
                             :kill-ring '("bcde" "old"))
        (is-completion-session-cleared killed))))

  (it "vi-visual-y-yanks-the-inclusive-range-and-keeps-the-line"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (is-vi-command-state (%vi-type-keys
                            (input-state :buffer "abcdef"
                                         :cursor-pos 2
                                         :mode :vi-visual
                                         :vi-visual-anchor 0
                                         :kill-ring '("old"))
                            "y")
                           :buffer "abcdef"
                           :cursor-pos 3
                           :kill-ring '("abc" "old"))))

  ;; Retained: %make-vi-visual-anchor-swap-edit private, plain constructor absent; an API boundary.
  (it "vi-visual-anchor-swap-edit-projects-cursor-and-anchor-through-commit"
    (let* ((state (input-state :buffer "abcdef"
                               :cursor-pos 4
                               :mode :vi-visual
                               :vi-count 2
                               :vi-visual-anchor 1))
           (edit (nshell.presentation::vi-visual-anchor-swap-edit-for-state state)))
      (assert-symbol-boundaries
          :present (nshell.presentation::%make-vi-visual-anchor-swap-edit)
          :absent (nshell.presentation::make-vi-visual-anchor-swap-edit))
      (expect (nshell.presentation::vi-visual-anchor-swap-edit-p edit) :to-be-truthy)
      (expect 4 :to-equal (nshell.presentation::vi-visual-anchor-swap-edit-cursor edit))
      (expect 1 :to-equal (nshell.presentation::vi-visual-anchor-swap-edit-anchor edit))
      (multiple-value-bind (committed output)
          (nshell.presentation::commit-vi-visual-anchor-swap-edit state edit)
        (expect :redraw :to-be output)
        (is-vi-visual-state committed
                            :buffer "abcdef"
                            :cursor-pos 1
                            :vi-visual-anchor 4)
        (expect (nshell.presentation::input-state-vi-count committed) :to-be-null))))

  ;; Retained: nil :vi-visual-anchor falls back to the cursor; gen-input-state has no anchor.
  (it "vi-visual-anchor-swap-edit-uses-cursor-when-anchor-is-missing"
    (let* ((state (input-state :buffer "abcdef"
                               :cursor-pos 3
                               :mode :vi-visual
                               :vi-visual-anchor nil))
           (edit (nshell.presentation::vi-visual-anchor-swap-edit-for-state state)))
      (expect 3 :to-equal (nshell.presentation::vi-visual-anchor-swap-edit-cursor edit))
      (expect 3 :to-equal (nshell.presentation::vi-visual-anchor-swap-edit-anchor edit))
      (multiple-value-bind (committed output)
          (nshell.presentation::commit-vi-visual-anchor-swap-edit state edit)
        (expect :redraw :to-be output)
        (is-vi-visual-state committed
                            :buffer "abcdef"
                            :cursor-pos 3
                            :vi-visual-anchor 3)))))
(describe "vi G02 behavior"
  ;; Retained: 2f, ;, , T and F need :vi-count and :vi-command; gen-input-state resets both.
  (it "repeats counted character-find motions and their reverse"
    (let ((state (input-state :buffer "abacaba"
                              :cursor-pos 0
                              :mode :vi-command)))
      (with-reduced-input-states state (((count) :char #\2)
                                        ((pending) :char #\f)
                                        ((found) :char #\a)
                                        ((repeated) :char #\;)
                                        ((reversed) :char #\,)
                                        ((t-pending) :char #\T)
                                        ((t-found) :char #\a))
        (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos found))
        (expect 4 :to-equal (nshell.presentation:input-state-cursor-pos repeated))
        (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos reversed))
        (expect 1 :to-equal (nshell.presentation:input-state-cursor-pos t-found))))
    (let ((state (input-state :buffer "abacaba"
                              :cursor-pos 0
                              :mode :vi-command)))
      (with-reduced-input-states state (((pending) :char #\t)
                                        ((found) :char #\a)
                                        ((back-pending) :char #\F)
                                        ((back-found) :char #\a))
        (expect 1 :to-equal (nshell.presentation:input-state-cursor-pos found))
        (expect 0 :to-equal (nshell.presentation:input-state-cursor-pos back-found)))))

  ;; Retained: needs :vi-command and newline; gen-input-state makes newlines only with multiline-p.
  (it "finds a target on a later line"
    (let ((state (input-state :buffer "abc
def"
                              :cursor-pos 0
                              :mode :vi-command)))
      (with-reduced-input-states state (((pending) :char #\f)
                                        ((found) :char #\d))
        (expect 4 :to-equal (nshell.presentation:input-state-cursor-pos found))
        (expect :vi-command :to-be (nshell.presentation:input-state-mode found)))))

  ;; Retained: 2gg and G on a 3-line buffer need :vi-count, :vi-command and multiline input.
  (it "moves to counted and default physical lines with gg and G"
    (let ((state (input-state :buffer "one
two
three"
                              :cursor-pos 6
                              :mode :vi-command)))
      (with-reduced-input-states state (((pending) :char #\g)
                                        ((top) :char #\g)
                                        ((last) :char #\G))
        (expect 0 :to-equal (nshell.presentation:input-state-cursor-pos top))
        (expect 12 :to-equal (nshell.presentation:input-state-cursor-pos last)))
      (with-reduced-input-states state (((count) :char #\2)
                                        ((pending) :char #\g)
                                        ((second) :char #\g))
        (expect 4 :to-equal (nshell.presentation:input-state-cursor-pos second)))))


  (it "yanks, deletes, and puts characterwise and linewise text"
    (let ((state (input-state :buffer "one two"
                              :cursor-pos 1
                              :mode :vi-command)))
      (with-reduced-input-states state (((pending) :char #\y)
                                        ((yanked) :char #\w))
        (expect "one two" :to-equal (nshell.presentation:input-state-buffer yanked))
        (expect "ne " :to-equal (first (nshell.presentation:input-state-kill-ring yanked))))
      (with-reduced-input-states state (((pending) :char #\y)
                                        ((line-yanked) :char #\y)
                                        ((pasted) :char #\p))
        (expect "one twoone two" :to-equal (nshell.presentation:input-state-buffer pasted)))
      (with-reduced-input-states state (((pending) :char #\y)
                                        ((line-yanked) :char #\y)
                                        ((before) :char #\P))
        (expect "one twone twoo" :to-equal (nshell.presentation:input-state-buffer before))))
    (let ((state (input-state :buffer "ab"
                              :cursor-pos 0
                              :mode :vi-command
                              :kill-ring '("X"))))
      (with-reduced-input-state (pasted) (reduce-once state :char #\p)
        (expect "aXb" :to-equal (nshell.presentation:input-state-buffer pasted)))
      (with-reduced-input-state (pasted) (reduce-once state :char #\P)
        (expect "Xab" :to-equal (nshell.presentation:input-state-buffer pasted)))))


  (it "applies inner and around word and paired text objects"
    (let ((state (input-state :buffer "one two"
                              :cursor-pos 1
                              :mode :vi-command)))
      (with-reduced-input-states state (((operator) :char #\d)
                                        ((object) :char #\i)
                                        ((deleted) :char #\w))
        (expect " two" :to-equal (nshell.presentation:input-state-buffer deleted)))
      (with-reduced-input-states state (((operator) :char #\d)
                                        ((object) :char #\a)
                                        ((deleted) :char #\w))
        (expect "two" :to-equal (nshell.presentation:input-state-buffer deleted))))
    (let ((state (input-state :buffer "say (hi) now"
                              :cursor-pos 6
                              :mode :vi-command)))
      (with-reduced-input-states state (((operator) :char #\c)
                                        ((object) :char #\i)
                                        ((pair) :char #\b)
                                        ((inserted) :char #\X))
        (expect "say (X) now" :to-equal (nshell.presentation:input-state-buffer inserted))
        (expect :insert :to-be (nshell.presentation:input-state-mode inserted)))))

  ;; Retained: ZWJ family emoji and NFD marks are absent from gen-prompt-text's alphabet.
  (it "replaces whole graphemes and keeps vi cursors on grapheme boundaries"
    (let* ((family "👨‍👩‍👧‍👦")
           (buffer (concatenate 'string "a" family "b"))
           (state (input-state :buffer buffer :cursor-pos 1 :mode :vi-command)))
      (with-reduced-input-state (moved) (reduce-once state :char #\l)
        (expect (+ 1 (length family))
                :to-equal (nshell.presentation:input-state-cursor-pos moved))
        (with-reduced-input-state (deleted) (reduce-once state :char #\x)
          (expect "ab" :to-equal (nshell.presentation:input-state-buffer deleted)))))
    (let ((state (input-state :buffer "éx" :cursor-pos 0 :mode :vi-command)))
      (with-reduced-input-states state (((pending) :char #\r)
                                        ((replaced) :char #\X))
        (expect "Xx" :to-equal (nshell.presentation:input-state-buffer replaced)))))

  ;; Retained: undo and dot repeat need :vi-command and a *vi-mode-enabled* binding.
  (it "groups insert changes for undo and dot repeat"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (input-state :buffer "ab" :cursor-pos 0 :mode :vi-command)))
      (with-reduced-input-states state (((insert-mode) :char #\i)
                                        ((first) :char #\X)
                                        ((second) :char #\Y)
                                        ((command) :escape)
                                        ((undone) :char #\u))
        (let ((repeated (reduce-once-state command :char #\.)))
          (expect "XYab" :to-equal (nshell.presentation:input-state-buffer command))
          (expect "ab" :to-equal (nshell.presentation:input-state-buffer undone))
          (expect "XXYYab" :to-equal (nshell.presentation:input-state-buffer repeated)))))
    (let ((state (input-state :buffer "abc" :cursor-pos 0 :mode :vi-command)))
      (with-reduced-input-states state (((deleted) :char #\x)
                                        ((repeated) :char #\.)
                                        ((undone) :char #\u))
        (expect "c" :to-equal (nshell.presentation:input-state-buffer repeated))
        (expect "bc" :to-equal (nshell.presentation:input-state-buffer undone)))))

  ;; Retained: binds *vi-mode-handler* and asserts its (nil t) calls; an external callback.
  (it "routes runtime vi mode toggles through the registered application callback"
    (let* ((context (nshell.application:make-shell-context))
          (calls nil)
          (nshell.application::*vi-mode-handler* (lambda (enabled) (push enabled calls))))
      (multiple-value-bind (output status)
          (nshell.application::%builtin-set context '("-o" "vi"))
        (expect output :to-be-null)
        (expect 0 :to-equal status))
      (multiple-value-bind (output status)
          (nshell.application::%builtin-set context '("+o" "vi"))
        (expect output :to-be-null)
        (expect 0 :to-equal status))
      (expect '(nil t) :to-equal calls)))

  ;; Retained: the exact ANSI cursor-shape sequences are literals, not a function of input.
  (it "emits mode cursor shapes and a terminal default reset"
    (let ((bar (with-output-to-string (stream)
                 (nshell.infrastructure.terminal:ansi-set-vi-mode-cursor-shape :insert stream)))
          (underline (with-output-to-string (stream)
                       (nshell.infrastructure.terminal:ansi-set-vi-mode-cursor-shape :replace stream)))
          (block (with-output-to-string (stream)
                   (nshell.infrastructure.terminal:ansi-set-vi-mode-cursor-shape :normal stream)))
          (default (cl-tty-kit:ansi-set-cursor-style :default)))
      (expect (cl-tty-kit:ansi-set-cursor-style :steady-bar) :to-equal bar)
      (expect (cl-tty-kit:ansi-set-cursor-style :steady-underline) :to-equal underline)
      (expect (cl-tty-kit:ansi-set-cursor-style :steady-block) :to-equal block)
      (expect (format nil "~c[0 q" #\Esc) :to-equal default))))

  ;; Retained: the 4/8, 0/8, 0 range table and NIL for ? are a dispatch contract, not input.
  (it "vi-operator-motions-cover-word-back-line-start-and-unknown"
    (let* ((state (input-state :buffer "one two three"
                               :cursor-pos 8
                               :mode :vi-command))
           (backward (nshell.presentation::vi-operator-edit-for-motion
                      state #\b :d))
           (line-start (nshell.presentation::vi-operator-edit-for-motion
                        state #\0 :d))
           (dollar (nshell.presentation::vi-operator-edit-for-motion
                    (nshell.presentation::copy-input-state-with state :cursor-pos 0)
                    #\$ :d)))
      (expect 4 :to-equal
              (nshell.presentation::vi-operator-edit-start backward))
      (expect 9 :to-equal
              (nshell.presentation::vi-operator-edit-end backward))
      (expect 0 :to-equal
              (nshell.presentation::vi-operator-edit-start line-start))
      (expect 8 :to-equal
              (nshell.presentation::vi-operator-edit-end line-start))
      (expect 0 :to-equal
              (nshell.presentation::vi-operator-edit-cursor dollar))
      (expect (nshell.presentation::vi-operator-edit-for-motion
               state #\? :d)
              :to-be-null)))

  ;; Retained: nil-char and :unknown events are absent from gen-key-event; no visual mode either.
  (it "vi-reducer-covers-visual-exit-eol-edit-and-unknown-events"
    (let ((command-state (input-state :buffer "abc"
                                      :cursor-pos 0
                                      :mode :vi-command))
          (visual-state (input-state :buffer "abc"
                                     :cursor-pos 1
                                     :mode :vi-visual
                                     :vi-visual-anchor 0)))
      (multiple-value-bind (state output)
          (reduce-once command-state :char #\x)
        (is-vi-command-state state :buffer "bc" :cursor-pos 0)
        (expect :redraw :to-be output))
      (multiple-value-bind (state output)
          (reduce-once command-state :char #\?)
        (is-vi-command-state state :buffer "abc" :cursor-pos 0)
        (expect :none :to-be output))
      (let ((eol-state (nshell.presentation::copy-input-state-with
                        command-state :cursor-pos 3)))
        (multiple-value-bind (state output)
            (reduce-once eol-state :char #\x)
          (is-vi-command-state state :buffer "abc" :cursor-pos 3)
          (expect :none :to-be output)))
      (multiple-value-bind (state output)
          (reduce-once visual-state :char #\v)
        (is-vi-command-state state :buffer "abc" :cursor-pos 1)
        (expect :redraw :to-be output))
      (multiple-value-bind (state output)
          (reduce-once visual-state :char #\?)
        (is-vi-visual-state state :buffer "abc" :cursor-pos 1
                            :vi-visual-anchor 0)
        (expect :none :to-be output))
      (multiple-value-bind (state output)
          (nshell.presentation::reduce-vi-input-state
           command-state (input-key-event :char nil))
        (is-vi-command-state state :buffer "abc" :cursor-pos 0)
        (expect :none :to-be output))
      (multiple-value-bind (state output)
          (nshell.presentation::reduce-vi-input-state
           command-state (input-key-event :unknown))
        (is-vi-command-state state :buffer "abc" :cursor-pos 0)
        (expect :none :to-be output))))

  ;; Retained: :vi-d pending plus ? cancel to :vi-command; gen-input-state never produces :vi-d.
  (it "vi-operator-unknown-motion-keeps-waiting"
    (let ((state (input-state :buffer "abc"
                              :cursor-pos 1
                              :mode :vi-d)))
      (multiple-value-bind (new-state output)
          (nshell.presentation::reduce-vi-input-state
           state (input-key-event :char #\?))
        (expect :vi-d :to-be
                (nshell.presentation:input-state-mode new-state))
        (expect :none :to-be output))))
(it "G02 vi repeat after undo"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (input-state :buffer "sh checker.sh prxof prxof" :cursor-pos 0 :mode :vi-command)))
      (with-reduced-input-states state (((w1) :char #\w) ((w2) :char #\w)
                                        ((f1) :char #\f) ((x1) :char #\x)
                                        ((r) :char #\r) ((replaced) :char #\o)
                                        ((w3) :char #\w) ((f2) :char #\f)
                                        ((x2) :char #\x) ((repeated) :char #\.)
                                        ((undone) :char #\u) ((again) :char #\.))
                                 (expect "sh checker.sh proof prxof" :to-equal (nshell.presentation:input-state-buffer replaced))
                                 (expect "sh checker.sh proof proof" :to-equal (nshell.presentation:input-state-buffer repeated))
                                 (expect "sh checker.sh proof prxof" :to-equal (nshell.presentation:input-state-buffer undone))
                                 (expect "sh checker.sh proof proof" :to-equal (nshell.presentation:input-state-buffer again)))))
(it "G02 vi yank inner word and put"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (input-state :buffer "sh checker.sh a" :cursor-pos 15)))
      (with-reduced-input-states state (((command) :escape) ((y) :char #\y)
                                        ((i) :char #\i) ((yanked) :char #\w)
                                        ((pasted) :char #\p))
                                 (expect :vi-command :to-be (nshell.presentation:input-state-mode command))
                                 (expect 14 :to-equal (nshell.presentation:input-state-cursor-pos command))
                                 (expect "a" :to-equal (first (nshell.presentation:input-state-kill-ring yanked)))
                                 (expect "sh checker.sh a" :to-equal (nshell.presentation:input-state-buffer yanked))
                                 (expect "sh checker.sh aa" :to-equal (nshell.presentation:input-state-buffer pasted)))))

(describe "vi comment toggle and assistant key"
  (flet ((press-hash (buffer)
           (let ((nshell.presentation::*vi-mode-enabled* t))
             (nshell.presentation:reduce-input-state
              (input-state :buffer buffer :cursor-pos 0 :mode :vi-command)
              (input-key-event :char #\#)))))
    (it "vi-hash-comments-a-bare-line-with-hash-and-executes"
      (multiple-value-bind (state output) (press-hash "echo hi")
        (expect "#echo hi" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :execute :to-be output)))
    (it "vi-hash-comments-an-sexp-line-with-semicolon-and-executes"
      (multiple-value-bind (state output) (press-hash "(+ 1 2)")
        (expect ";(+ 1 2)" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :execute :to-be output)))
    (it "vi-hash-comments-every-line-of-a-multiline-sexp-with-semicolon"
      (multiple-value-bind (state output)
          (press-hash (format nil "(progn~%  (foo))"))
        (expect (format nil ";(progn~%;  (foo))")
                :to-equal (nshell.presentation:input-state-buffer state))
        (expect :execute :to-be output)))
    (it "vi-hash-comments-every-line-of-a-multiline-bare-line-with-hash"
      (multiple-value-bind (state output) (press-hash (format nil "echo a~%echo b"))
        (expect (format nil "#echo a~%#echo b")
                :to-equal (nshell.presentation:input-state-buffer state))
        (expect :execute :to-be output)))
    (it "vi-hash-uncomments-semicolon-lines-without-executing"
      (multiple-value-bind (state output) (press-hash ";(+ 1 2)")
        (expect "(+ 1 2)" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :redraw :to-be output)))
    (it "vi-hash-uncomments-multiline-semicolon-lines-without-executing"
      (multiple-value-bind (state output)
          (press-hash (format nil ";(progn~%;  (foo))"))
        (expect (format nil "(progn~%  (foo))")
                :to-equal (nshell.presentation:input-state-buffer state))
        (expect :redraw :to-be output)))
    (it "vi-hash-uncomments-hash-lines-without-executing"
      (multiple-value-bind (state output) (press-hash (format nil "#echo a~%#echo b"))
        (expect (format nil "echo a~%echo b")
                :to-equal (nshell.presentation:input-state-buffer state))
        (expect :redraw :to-be output))))

  (it "ctrl-right-bracket-starts-the-assistant-from-every-vi-mode"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (dolist (mode '(:vi-command :insert :vi-visual :vi-replace))
        (multiple-value-bind (state output)
            (nshell.presentation:reduce-input-state
             (input-state :buffer "echo hi" :cursor-pos 2 :mode mode)
             (input-key-event :ctrl-right-bracket))
          (expect :ask :to-be (nshell.presentation:input-state-mode state))
          (expect :ask-start :to-be output))))))

(describe "insert-mode comment toggle (M-#)"
  (flet ((press-alt-hash (buffer)
           (nshell.presentation:reduce-input-state
            (input-state :buffer buffer :cursor-pos 2 :mode :insert)
            (input-key-event :alt-hash))))
    (it "alt-hash-comments-a-bare-line-and-executes-it"
      (multiple-value-bind (state output) (press-alt-hash "echo hi")
        (expect "#echo hi" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :insert :to-be (nshell.presentation:input-state-mode state))
        (expect :execute :to-be output)))
    (it "alt-hash-comments-an-sexp-line-with-a-semicolon"
      (multiple-value-bind (state output) (press-alt-hash "(+ 1 2)")
        (expect ";(+ 1 2)" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :execute :to-be output)))
    (it "alt-hash-uncomments-without-executing-and-stays-in-insert-mode"
      (multiple-value-bind (state output) (press-alt-hash "#echo hi")
        (expect "echo hi" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :insert :to-be (nshell.presentation:input-state-mode state))
        (expect 7 :to-be (nshell.presentation:input-state-cursor-pos state))
        (expect :redraw :to-be output)))
    (it "alt-hash-does-nothing-on-an-empty-line"
      (multiple-value-bind (state output) (press-alt-hash "")
        (expect "" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :none :to-be output)))))

(describe "vi insert-mode shared keys"
  (flet ((press (vi-p key &key (buffer "ec") (suggestion " ho"))
           (let ((nshell.presentation::*vi-mode-enabled* vi-p))
             (nshell.presentation:reduce-input-state
              (input-state :buffer buffer :cursor-pos (length buffer)
                           :suggestion suggestion :mode :insert)
              (input-key-event key)))))
    (it "ctrl-n-accepts-the-suggestion-in-vi-insert-mode"
      (multiple-value-bind (state output) (press t :ctrl-n)
        (expect "ec ho" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :suggest-update :to-be output)))
    (it "ctrl-n-keeps-history-navigation-outside-vi-mode"
      (multiple-value-bind (state output) (press nil :ctrl-n)
        (expect "ec" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :history-next :to-be output)))
    (it "ctrl-underscore-is-unbound-in-vi-insert-mode"
      (multiple-value-bind (state output) (press t :ctrl-underscore)
        (expect "ec" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :none :to-be output)))
    (it "ctrl-underscore-undoes-outside-vi-mode"
      (multiple-value-bind (state output) (press nil :ctrl-underscore)
        (declare (ignore state))
        (expect :edit-command :not :to-be output)))
    (it "ctrl-g-does-nothing-in-vi-insert-mode"
      (multiple-value-bind (state output) (press t :ctrl-g)
        (expect "ec" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :none :to-be output)))
    (it "ctrl-f-moves-one-character-forward-in-vi-insert-mode"
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (multiple-value-bind (state output)
            (nshell.presentation:reduce-input-state
             (input-state :buffer "abcdef" :cursor-pos 3 :mode :insert)
             (input-key-event :ctrl-f))
          (expect 4 :to-be (nshell.presentation:input-state-cursor-pos state))
          (expect :redraw :to-be output))))
    (it "ctrl-r-starts-the-history-search-in-vi-insert-mode"
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (expect :search :to-be
                (nshell.presentation:input-state-mode
                 (nth-value 0 (press t :ctrl-r))))))))

(describe "Alt-Up and Alt-Down search the history for the word at the cursor"
  (labels ((history ()
             (history-with-lines "ls foo bar" "echo one two" "git status"))
           (search-keys (buffer cursor &rest directions)
             "Press the keys in DIRECTIONS and return the final buffer and cursor."
             (let ((state (input-state :buffer buffer :cursor-pos cursor :mode :insert)))
               (dolist (direction directions)
                 (setf state (nth-value 0 (nshell.presentation::history-token-search-state
                                           state (history) direction))))
               (list (nshell.presentation:input-state-buffer state)
                     (nshell.presentation:input-state-cursor-pos state)))))
    (it "alt-up-replaces-the-word-with-the-newest-history-word-containing-it"
      (expect '("one" 3) :to-equal (search-keys "on" 2 :older))
      (expect '("one" 3) :to-equal (search-keys "ne" 2 :older))
      (expect '("echo" 4) :to-equal (search-keys "ec" 2 :older)))
    (it "alt-up-walks-the-history-words-newest-first-and-alt-down-walks-back"
      (expect '("two" 3) :to-equal (search-keys "o" 1 :older))
      (expect '("one" 3) :to-equal (search-keys "o" 1 :older :older))
      (expect '("echo" 4) :to-equal (search-keys "o" 1 :older :older :older))
      (expect '("two" 3) :to-equal (search-keys "o" 1 :older :older :newer))
      (expect '("o" 1) :to-equal (search-keys "o" 1 :older :newer)))
    (it "alt-up-replaces-only-the-word-at-the-cursor"
      (expect '("x echo" 6) :to-equal (search-keys "x ec" 4 :older))
      (expect '("echo x" 4) :to-equal (search-keys "ec x" 2 :older))
      (expect '("x  status" 9) :to-equal (search-keys "x  " 3 :older)))
    (it "alt-up-leaves-the-line-alone-when-nothing-else-matches"
      (expect '("ec x" 4) :to-equal (search-keys "ec x" 4 :older))
      (expect '("echo x" 2) :to-equal (search-keys "echo x" 2 :older))
      (expect '("abc" 1) :to-equal (search-keys "abc" 1 :older)))
    (it "alt-down-without-an-earlier-alt-up-does-nothing"
      (expect '("ec" 2) :to-equal (search-keys "ec" 2 :newer)))
    (it "alt-up-on-an-empty-line-is-left-to-block-navigation"
      (expect '("" 0) :to-equal (search-keys "" 0 :older)))
    (it "moving-the-cursor-to-another-word-starts-a-new-search-there"
      (let ((state (input-state :buffer "o ec" :cursor-pos 4 :mode :insert)))
        (setf state (nth-value 0 (nshell.presentation::history-token-search-state
                                  state (history) :older)))
        (expect "o echo" :to-equal (nshell.presentation:input-state-buffer state))
        (setf state (nth-value 0 (nshell.presentation:reduce-input-state
                                  state (input-key-event :home))))
        (expect 0 :to-be (nshell.presentation:input-state-cursor-pos state))
        (setf state (nth-value 0 (nshell.presentation::history-token-search-state
                                  state (history) :older)))
        (expect "two echo" :to-equal (nshell.presentation:input-state-buffer state))))
    (it "pressing-again-from-the-replaced-word-continues-its-search-in-both-modes"
      (dolist (mode '(:insert :vi-command))
        (let ((state (input-state :buffer "o" :cursor-pos 0 :mode mode)))
          (dolist (direction '(:older :older :newer))
            (setf state (nth-value 0 (nshell.presentation::history-token-search-state
                                      state (history) direction))))
          (expect "two" :to-equal (nshell.presentation:input-state-buffer state)))))
    (it "alt-up-and-alt-down-ask-the-repl-for-the-history-search"
      (dolist (case '((:alt-up . :history-token-older) (:alt-down . :history-token-newer)))
        (expect (cdr case) :to-be
                (nth-value 1 (nshell.presentation:reduce-input-state
                              (input-state :buffer "ec" :cursor-pos 2 :mode :insert)
                              (input-key-event (car case)))))))))

(describe "system clipboard registers (\"* and \"+)"
  (flet ((keys (state &rest chars)
           (let ((output nil))
             (dolist (ch chars)
               (multiple-value-setq (state output)
                 (reduce-once state :char ch)))
             (values state output))))
    (it "star-register-yank-asks-the-repl-to-copy-the-yanked-text"
      (with-vi-command-state (state (input-state :buffer "echo hi" :cursor-pos 7))
        (multiple-value-bind (next output) (keys state #\0 #\" #\* #\y #\y)
          (expect :copy :to-be output)
          (expect "echo hi" :to-equal (first (nshell.presentation:input-state-kill-ring next))))))
    (it "plus-register-yank-works-with-a-motion"
      (with-vi-command-state (state (input-state :buffer "echo hi" :cursor-pos 7))
        (multiple-value-bind (next output) (keys state #\0 #\" #\+ #\y #\w)
          (expect :copy :to-be output)
          (expect "echo " :to-equal (first (nshell.presentation:input-state-kill-ring next))))))
    (it "a-plain-yank-does-not-copy-and-the-register-applies-once"
      (with-vi-command-state (state (input-state :buffer "echo hi" :cursor-pos 7))
        (multiple-value-bind (next output) (keys state #\0 #\" #\* #\y #\y #\y #\y)
          (declare (ignore next))
          (expect :redraw :to-be output))))
    (it "star-register-put-defers-to-the-host-clipboard"
      (with-vi-command-state (state (input-state :buffer "ab" :cursor-pos 2))
        (expect :clipboard-put-after :to-be (nth-value 1 (keys state #\" #\* #\p)))
        (expect :clipboard-put-before :to-be (nth-value 1 (keys state #\" #\+ #\P)))))
    (it "put-text-inserts-after-the-cursor-and-keeps-the-kill-ring"
      (with-vi-command-state (state (input-state :buffer "ab" :cursor-pos 2 :kill-ring (list "keep")))
        (let ((pending (keys state #\0 #\" #\* #\p)))
          (let ((next (nshell.presentation::%vi-put-text pending "XY" t)))
            (expect "aXYb" :to-equal (nshell.presentation:input-state-buffer next))
            (expect '("keep") :to-equal (nshell.presentation:input-state-kill-ring next))))))
    (it "an-unknown-register-name-is-ignored"
      (with-vi-command-state (state (input-state :buffer "ab" :cursor-pos 2 :kill-ring (list "z")))
        (expect :redraw :to-be (nth-value 1 (keys state #\" #\a #\p)))))))

(describe "vi mode starts in insert mode"
  (it "a fresh REPL input state is in insert mode and types characters"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (nshell.presentation::make-repl-input-state)))
      (expect :insert :to-be (nshell.presentation:input-state-mode state))
      (let ((next (reduce-once-state state :char #\a)))
        (expect "a" :to-equal (nshell.presentation:input-state-buffer next))
        (expect :insert :to-be (nshell.presentation:input-state-mode next))))))

(describe "vi normal-mode history keys and gp"
  (it "k-on-a-single-line-walks-the-matching-history-newest-first"
    (let ((history (history-with-lines "ls one" "echo two" "ls three")))
      (expect (list "ls three" "ls one")
              :to-equal (%fish-walk history "ls" :up :up))))
  (it "bracket-keys-ask-the-repl-for-the-word-search"
    (with-vi-command-state (state (input-state :buffer "ec" :cursor-pos 2))
      (expect :history-token-older :to-be (nth-value 1 (reduce-once state :char #\[)))
      (expect :history-token-newer :to-be (nth-value 1 (reduce-once state :char #\])))))
  (it "gP leaves the line unchanged when fish has no binding"
    (with-vi-command-state (state (input-state :buffer "abc def" :cursor-pos 5))
      (let ((next state))
        (dolist (ch '(#\y #\w #\g #\P))
          (setf next (reduce-once-state next :char ch)))
        (expect "abc def" :to-equal (nshell.presentation:input-state-buffer next))
        (expect 6 :to-be (nshell.presentation:input-state-cursor-pos next)))))
  (it "gp cycles the previously pasted text through the kill ring"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (input-state :buffer "abc def" :cursor-pos 0 :mode :vi-command)))
      (dolist (ch '(#\y #\w #\w #\y #\w #\p #\g #\p))
        (setf state (reduce-once-state state :char ch)))
      (expect "abc defabc " :to-equal (nshell.presentation:input-state-buffer state))
      (expect 10 :to-equal (nshell.presentation:input-state-cursor-pos state))))
  (it "gp leaves the cursor after the pasted text when space remains"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (input-state :buffer "abc def" :cursor-pos 0 :mode :vi-command)))
      (dolist (ch '(#\y #\w #\p #\g #\p))
        (setf state (reduce-once-state state :char ch)))
      (expect "abc abc def" :to-equal (nshell.presentation:input-state-buffer state))
      (expect 8 :to-equal (nshell.presentation:input-state-cursor-pos state))))
  (it "repeated gp cycles only the last pasted span in the middle of a line"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (input-state :buffer "abc def tail" :cursor-pos 0 :mode :vi-command)))
      (dolist (ch '(#\y #\w #\w #\y #\w #\p #\g #\p #\g #\p))
        (setf state (reduce-once-state state :char ch)))
      (expect "abc def def tail" :to-equal (nshell.presentation:input-state-buffer state))
      (expect 12 :to-equal (nshell.presentation:input-state-cursor-pos state))))
  (it "redraws when visual case conversion leaves the text unchanged"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (input-state :buffer "A" :cursor-pos 0 :mode :vi-command))
          (output nil))
      (dolist (ch '(#\v #\g #\U))
        (multiple-value-setq (state output) (reduce-once state :char ch)))
      (expect :vi-command :to-be (nshell.presentation:input-state-mode state))
      (expect :redraw :to-be output))))

(defun %vi-replay-keys (buffer keys)
  "Type KEYS from the start of BUFFER in normal mode and return the final state.
:ESCAPE leaves insert mode. A replay that never ends fails after ten seconds."
  (let ((nshell.presentation::*vi-mode-enabled* t)
        (state (input-state :buffer buffer :cursor-pos 0 :mode :vi-command)))
    (handler-case
        (sb-ext:with-timeout 10
          (dolist (key keys state)
            (setf state (if (characterp key)
                            (reduce-once-state state :char key)
                            (reduce-once-state state key)))))
      (sb-ext:timeout () (error "Typing ~s in ~s did not finish." keys buffer))
      (storage-condition () (error "Typing ~s in ~s recursed without end." keys buffer)))))

(defun %vi-replay-summary (buffer &rest keys)
  (let ((state (%vi-replay-keys buffer keys)))
    (list (nshell.presentation:input-state-buffer state)
          (nshell.presentation:input-state-cursor-pos state)
          (nshell.presentation:input-state-mode state))))

(describe "vi dot when the recorded change no longer applies"
  (it "does nothing when the find target is gone and the inserted text is a dot"
    (expect '(".b" 0 :vi-command)
            :to-equal (%vi-replay-summary "axb" #\c #\f #\x #\. :escape #\.))
    (expect '(".b" 0 :vi-command)
            :to-equal (%vi-replay-summary "axb" #\c #\f #\x #\. :escape #\. #\.)))
  (it "never runs the inserted text as commands"
    ;; Each row: buffer, keys before the change, the change, keys to a place
    ;; where its target is out of reach.
    (dolist (case '(("axbcd" () (#\c #\f #\x) (#\$))
                    ("axbcd" () (#\c #\t #\x) (#\$))
                    ("abxcd" (#\$) (#\c #\F #\x) (#\0))
                    ("abxcd" (#\$) (#\c #\T #\x) (#\0))
                    ("axbxcd" () (#\2 #\c #\f #\x) (#\$))))
      (destructuring-bind (buffer before change away) case
        (dolist (text '((#\.) (#\x) (#\D) (#\d #\d) (#\i #\Z) (#\u) (#\p)))
          (let* ((keys (append before change text '(:escape) away))
                 (reached (%vi-replay-keys buffer keys))
                 (again (%vi-replay-keys buffer (append keys '(#\.)))))
            (expect (search (coerce text 'string)
                            (nshell.presentation:input-state-buffer reached))
                    :to-be-truthy)
            (expect (nshell.presentation:input-state-buffer reached)
                    :to-equal (nshell.presentation:input-state-buffer again))
            (expect (nshell.presentation:input-state-cursor-pos reached)
                    :to-equal (nshell.presentation:input-state-cursor-pos again))
            (expect :vi-command :to-be (nshell.presentation:input-state-mode again)))))))
  (it "types the text again when the repeated c a ( only enters insert"
    (dolist (text '((#\.) (#\x) (#\D) (#\d #\d) (#\i #\Z) (#\u) (#\p)))
      (let ((typed (coerce text 'string))
            (keys (append '(#\c #\a #\() text '(:escape #\$))))
        (expect (concatenate 'string typed "(a)bcd")
                :to-equal (nshell.presentation:input-state-buffer
                           (%vi-replay-keys "(a)bcd" keys)))
        (let ((again (%vi-replay-keys "(a)bcd" (append keys '(#\.)))))
          (expect (concatenate 'string typed typed "(a)bcd")
                  :to-equal (nshell.presentation:input-state-buffer again))
          (expect :vi-command
                  :to-be (nshell.presentation:input-state-mode again))))))
  (it "changes nothing when a counted repeat falls short of its target"
    (expect '(".bxc" 1 :vi-command)
            :to-equal (%vi-replay-summary "axbxc" #\c #\f #\x #\. :escape #\l #\5 #\.)))
  (it "leaves undo pointing at the change before the failed repeat"
    (expect '("axb" 0 :vi-command)
            :to-equal (%vi-replay-summary "axb" #\c #\f #\x #\. :escape #\. #\u)))
  (it "repeats typed text when Escape first closed a completion list"
    (let* ((nshell.presentation::*vi-mode-enabled* t)
           (typed (%vi-replay-keys "b" '(#\i #\a :tab)))
           (listed (nshell.presentation::copy-input-state-with
                    typed
                    :completion-base-buffer (nshell.presentation:input-state-buffer typed)
                    :completion-base-cursor (nshell.presentation:input-state-cursor-pos typed)
                    :last-candidates (list "aa1" "ab2")
                    :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1)))
           (closed (reduce-once-state listed :escape))
           (normal (reduce-once-state closed :escape))
           (repeated (reduce-once-state normal :char #\.)))
      (expect :insert :to-be (nshell.presentation:input-state-mode closed))
      (expect "ab" :to-equal (nshell.presentation:input-state-buffer normal))
      (expect "aab" :to-equal (nshell.presentation:input-state-buffer repeated))
      (expect :vi-command :to-be (nshell.presentation:input-state-mode repeated))))
  (it "still repeats a find that applies"
    (expect '("..c" 1 :vi-command)
            :to-equal (%vi-replay-summary "axbxc" #\c #\f #\x #\. :escape #\l #\.))))

(defparameter +vi-repeatable-buffer+
  (format nil "ab (cd) ef xxc cc xx gh~%ij \"kl\" xy mn~%op qr"))

(defparameter +vi-repeatable-changes+
  '((0 "dfx" "cfxZ!" "dtx" "ctxZ!")
    (22 "dFc" "cFcZ!" "dTc" "cTcZ!")
    (5 "ci(Z!" "ca(Z!")
    (28 "di\"" "ci\"Z!" "da\"" "ca\"Z!")
    (33 "x" "X" "D" "CZ!" "sZ!" "rZ" "p" "P" "iZ!" "aZ!" "IZ!" "AZ!"
     "dd" "ccZ!" "dh" "chZ!" "dl" "clZ!" "dw" "cwZ!" "db" "cbZ!" "de" "ceZ!"
     "dW" "cWZ!" "dB" "cBZ!" "dE" "cEZ!" "d0" "c0Z!" "d^" "c^Z!" "d$" "c$Z!"
     "dj" "cjZ!" "dk" "ckZ!" "d;" "c;Z!" "d," "c,Z!" "diw" "ciwZ!" "daw" "cawZ!"
     "dge" "cgeZ!" "dgE" "cgEZ!" "d2w" "c2wZ!" "d2$" "d20"))
  "Rows of a cursor in +VI-REPEATABLE-BUFFER+ and the changes . records there.
! stands for Escape.")

(defparameter +vi-repeat-targets+
  (list '("" 0 ("K")) '("(" 0 ("K")) '("abc" 0 ("K")) '("abc" 2 ("K"))
        '("abc" 1 nil) (list (format nil "a~%~%b") 2 '("K")))
  "Buffer, cursor and kill ring of the places where a change is repeated. Most
changes find nothing to do in at least one of them.")

(defun %vi-type-keys (state keys)
  (reduce (lambda (state key)
            (cond ((keywordp key) (reduce-once-state state key))
                  ((char= key #\!) (reduce-once-state state :escape))
                  (t (reduce-once-state state :char key))))
          keys :initial-value state))

(defun %vi-type-within (state keys max-steps max-count)
  "Type KEYS and return the state. More than MAX-STEPS reductions, or a pending
count above MAX-COUNT, is an error, so a repeat that never ends fails at once."
  (let ((steps 0)
        (reduce-input-state #'nshell.presentation:reduce-input-state))
    (with-temporary-function
        ('nshell.presentation:reduce-input-state
         (lambda (state key-event)
           (when (> (incf steps) max-steps)
             (error "~s took more than ~d steps." keys max-steps))
           (multiple-value-bind (next output)
               (funcall reduce-input-state state key-event)
             (let ((count (nshell.presentation::input-state-vi-count next)))
               (when (and count (> count max-count))
                 (error "~s built up the count ~d." keys count)))
             (values next output))))
      (%vi-type-keys state keys))))

(describe "vi dot repeats a change a bounded number of times"
  (it "ends when a counted X finds nothing before the cursor"
    (let* ((nshell.presentation::*vi-mode-enabled* t)
           (state (input-state :buffer "(" :cursor-pos 1 :mode :vi-command))
           (repeated (%vi-type-within
                      state '(#\3 #\X :ctrl-k :escape #\1 #\0 #\.) 27 10)))
      (expect "" :to-equal (nshell.presentation:input-state-buffer repeated))
      (expect :vi-command
              :to-be (nshell.presentation:input-state-mode repeated))))
  (it "keeps every recorded change within the typed count times its length"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (loop for (cursor . changes) in +vi-repeatable-changes+
            do (dolist (change changes)
                 (dolist (count '("" "3"))
                   (let* ((keys (concatenate 'string count change))
                          (changed (%vi-type-keys
                                    (input-state :buffer +vi-repeatable-buffer+
                                                 :cursor-pos cursor
                                                 :mode :vi-command
                                                 :kill-ring (list "K"))
                                    keys)))
                     (expect (length keys)
                             :to-equal (length (nshell.presentation::%vi-session-value
                                                changed :last-change)))
                     (loop for (buffer position kill-ring) in +vi-repeat-targets+
                           for state = (nshell.presentation::copy-input-state-with
                                        changed
                                        :buffer buffer
                                        :cursor-pos position
                                        :kill-ring kill-ring)
                           for repeated = (%vi-type-within
                                           state "10." (+ 3 (* 10 (length keys))) 10)
                           do (expect :vi-command
                                      :to-be (nshell.presentation:input-state-mode
                                              repeated))
                              (expect (nshell.presentation::input-state-vi-count
                                       repeated)
                                      :to-be nil))))))))
  (it "hands no pending count to the next replay when the change did nothing"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (dolist (keys '("x" "X" "D" "3x" "3X" "3D"))
        (let* ((changed (%vi-type-keys
                         (input-state :buffer "abcdef" :cursor-pos 3
                                      :mode :vi-command)
                         keys))
               (events (nshell.presentation::%vi-session-value changed :last-change))
               (counted (%vi-type-keys (nshell.presentation::copy-input-state-with
                                        changed :buffer "" :cursor-pos 0)
                                       "10"))
               (replayed (nshell.presentation::%vi-replay-change counted events)))
          (expect 10 :to-equal (nshell.presentation::input-state-vi-count counted))
          (expect "" :to-equal (nshell.presentation:input-state-buffer replayed))
          (expect (nshell.presentation::input-state-vi-count replayed) :to-be nil)))))
  (it "never joins the typed count to the recorded one"
    (expect '("jkl" 0 :vi-command)
            :to-equal (%vi-replay-summary "abcdefghijkl" #\3 #\x #\2 #\.))))

(defun %vi-press-from-insert (buffer keys)
  "Press KEYS on BUFFER with the cursor at its end in vi insert mode. A string is
typed as characters, a keyword is a named key. Returns the state and the last
output."
  (let ((nshell.presentation::*vi-mode-enabled* t)
        (state (input-state :buffer buffer :cursor-pos (length buffer) :mode :insert))
        (output nil))
    (flet ((press (event)
             (multiple-value-setq (state output)
               (nshell.presentation:reduce-input-state state event))))
      (dolist (key keys)
        (if (stringp key)
            (loop for character across key
                  do (press (input-key-event :char character)))
            (press (input-key-event key)))))
    (values state output)))

(defmacro expect-vi-presses (&rest rows)
  "Each row is (BUFFER KEYS NEW-BUFFER CURSOR MODE OUTPUT). An OUTPUT of :ANY
is not checked."
  `(loop for (buffer keys new-buffer cursor mode output) in ',rows
         do (multiple-value-bind (state actual) (%vi-press-from-insert buffer keys)
              (expect (list buffer keys new-buffer cursor mode output)
                      :to-equal
                      (list buffer keys
                            (nshell.presentation:input-state-buffer state)
                            (nshell.presentation:input-state-cursor-pos state)
                            (nshell.presentation:input-state-mode state)
                            (if (eq output :any) :any actual))))))

(describe "vi normal and visual keys shared with insert mode"
  (it "deletes with Ctrl-D and quits on an empty line"
    (expect-vi-presses
     ("echo abc" (:escape :ctrl-d) "echo ab" 6 :vi-command :any)
     ("echo abc" (:escape "0" :ctrl-d :ctrl-d "u") "cho abc" 0 :vi-command :any)
     ("echo abc" (:escape "0vll" :ctrl-d) "eco abc" 2 :vi-visual :any)
     ("" (:escape :ctrl-d) "" 0 :vi-command :quit)
     ("echo abc" (:escape "0r" :ctrl-d) "cho abc" 0 :vi-command :any)
     ("echo abc" (:escape "0d" :ctrl-d "w") "abc" 0 :vi-command :any)))
  (it "prefixes sudo with Alt-S and opens the editor with Alt-E"
    (expect-vi-presses
     ("echo ab" (:escape :alt-s) "sudo echo ab" 11 :vi-command :any)
     ("echo ab" (:escape "0vl" :alt-s) "sudo echo ab" 6 :vi-visual :any)
     ("echo ab" (:escape :alt-e) "echo ab" 6 :vi-command :edit-command)))
  (it "moves by blank-delimited words with Shift-arrows"
    (expect-vi-presses
     ("echo a/b c.d" (:shift-left) "echo a/b c.d" 9 :insert :any)
     ("echo a/b c.d" (:shift-left :shift-left) "echo a/b c.d" 5 :insert :any)
     ("echo a/b c.d" (:home :shift-right) "echo a/b c.d" 4 :insert :any)
     ("cd  x  y" (:home :shift-right :shift-right) "cd  x  y" 5 :insert :any)
     ("echo a/b c.d" (:escape :shift-left) "echo a/b c.d" 9 :vi-command :any)
     ("echo a/b c.d" (:escape "0" :shift-right) "echo a/b c.d" 4 :vi-command :any)))
  (it "moves with Home and End in visual mode and stops on the line's last character"
    (expect-vi-presses
     ("ab cd" (:escape "hv" :home "d") "d" 0 :vi-command :any)
     ("ab cd" (:escape "0lv" :end "d") "a" 0 :vi-command :any)))
  (it "searches the history with / in normal mode only"
    (expect-vi-presses
     ("ls" (:escape "/") "ls" 1 :search :search-start)
     ("" (:escape "/") "" 0 :search :search-start)
     ("ls" (:escape "v/") "ls" 1 :vi-visual :any)))
  (it "toggles the comment with Alt-#"
    (expect-vi-presses
     ("echo hi" (:escape :alt-hash) "#echo hi" 8 :vi-command :execute)
     ("#echo hi" (:escape "0" :alt-hash) "echo hi" 6 :vi-command :redraw))))

(describe "vi differences found against fish"
  (it "keeps the cursor after the last character when a motion cannot move"
    (expect-vi-presses
     ("foo bar" (:escape "0fbDl") "foo " 4 :vi-command :any)
     ("foo bar" (:escape "0fbD$") "foo " 4 :vi-command :any)
     ("foo bar" (:escape "0fbD" :right) "foo " 4 :vi-command :any)
     ("foo bar" (:escape "0fbDv" :right) "foo " 4 :vi-visual :any)
     ("foo bar" (:escape "0fbD" :end) "foo " 4 :vi-command :any)
     ("foo bar" (:escape "0fbD" :alt-f) "foo " 4 :vi-command :any)
     ("foo bar" (:escape "0fbDh") "foo " 3 :vi-command :any)))
  (it "ignores the count of s and ~"
    (expect-vi-presses
     ("abcd" (:escape "03s") "bcd" 0 :insert :any)
     ("abcd" (:escape "03~") "Abcd" 1 :vi-command :any)))
  (it "inserts with r where there is no character"
    (expect-vi-presses
     ("" (:escape "rq") "q" 0 :vi-command :any)))
  (it "enters insert mode for c with a missing text object"
    (expect-vi-presses
     ("abc" (:escape "0ci\"") "abc" 0 :insert :any)))
  (it "leaves the cursor on the last character a forward y took"
    (expect-vi-presses
     ("ab_c d.e  fg/h" (:escape "0yw") "ab_c d.e  fg/h" 1 :vi-command :any)
     ("ab_c d.e  fg/h" (:escape "0ye") "ab_c d.e  fg/h" 1 :vi-command :any)
     ("ab_c d.e  fg/h" (:escape "0yW") "ab_c d.e  fg/h" 4 :vi-command :any)
     ("ab_c d.e  fg/h" (:escape "0yE") "ab_c d.e  fg/h" 3 :vi-command :any)
     ("ab_c d.e  fg/h" (:escape "0y$") "ab_c d.e  fg/h" 13 :vi-command :any)))
  (it "deletes with Delete without filling the kill ring"
    (expect-vi-presses
     ("abc" (:escape "0" :delete "P") "bc" 0 :vi-command :any)))
  (it "puts a deleted line back characterwise"
    (expect-vi-presses
     ("echo one" (:escape "ddp") "echo one" 7 :vi-command :any)
     ("echo one
ls" (:escape "ggddp") "lecho one
s" 9 :vi-command :any)
     ("echo one
ls" (:escape "ddp") "echo one
ls" 10 :vi-command :any)))
  (it "undoes a deletion with the cursor where it started"
    (expect-vi-presses
     ("echo one two" (:escape "dbu") "echo one two" 9 :vi-command :any)
     ("echo one two three" (:escape "bvbdu") "echo one two three" 9 :vi-command :any)
     ("echo abc" (:escape "Du") "echo abc" 7 :vi-command :any)
     ("xaaa" (:escape "Xu") "xaaa" 2 :vi-command :any)))
  (it "reads the key after an unbound g as the operator's motion"
    (expect-vi-presses
     ("echo abc xbz" (:escape "04ldg;") "echoabc xbz" 4 :vi-command :any)
     ("echo abc xbz" (:escape "04ld g;") "echoabc xbz" 4 :vi-command :any)
     ("echo abc xbz" (:escape "04ldgd") "" 0 :vi-command :any)
     ("echo abc xbz" (:escape "04ld2gl") "echobc xbz" 4 :vi-command :any)
     ("echo abc xbz" (:escape "04ld2gxl") "echobc xbz" 4 :vi-command :any)))
  (it "stays after the last character in visual mode too"
    (expect-vi-presses
     ("foo bar" (:escape "0fbDvl") "foo " 4 :vi-visual :any)
     ("foo bar" (:escape "0fbDv$") "foo " 4 :vi-visual :any)))
  (it "moves with Home while a count is waiting"
    (expect-vi-presses
     ("abc" (:escape "3" :home) "abc" 0 :vi-command :any)))
  (it "repeats a backward find from after the last character"
    (expect-vi-presses
     ("axy" (:escape "FxlD;") "ax" 1 :vi-command :any)))
  (it "handles g e from after the last character"
    (expect-vi-presses
     ("foo bar baz" (:escape "08lDdge") "foo ba" 5 :vi-command :any)
     ("foo bar baz" (:escape "08lDcge") "foo ba" 5 :insert :any)
     ("foo bar baz" (:escape "08lDyge") "foo bar " 7 :vi-command :any))))

(describe "vi history search keys"
  (flet ((listed (open-key &optional char (mode :vi-command))
           (nshell.presentation:apply-history-search-results-to-input-state
            (reduce-once-state (input-state :mode mode) open-key char)
            (list "echo three" "echo two" "echo one")))
         (expect-ignored (state key)
           (with-reduced-input-state (kept output) (reduce-once state key)
             (expect :none :to-be output)
             (expect :search :to-be (nshell.presentation:input-state-mode kept))
             (expect (nshell.presentation::input-state-search-index state)
                     :to-equal
                     (nshell.presentation::input-state-search-index kept))))
         (expect-accepted (state)
           (with-reduced-input-state (accepted output) (reduce-once state :ctrl-n)
             (expect :suggest-update :to-be output)
             (expect :insert :to-be (nshell.presentation:input-state-mode accepted))
             (expect "echo three"
                     :to-equal (nshell.presentation:input-state-buffer accepted)))))
    (it "accepts with C-n, moves with C-f and ignores C-p, opened from insert mode or with /"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (dolist (state (list (listed :ctrl-r nil :insert) (listed :char #\/)))
            (expect-ignored state :ctrl-p)
            (with-reduced-input-state (moved) (reduce-once state :ctrl-f)
              (expect :search :to-be (nshell.presentation:input-state-mode moved))
              (expect (nshell.presentation::input-state-search-index state)
                      :not :to-equal
                      (nshell.presentation::input-state-search-index moved)))
            (expect-accepted state)))))
    (it "ignores C-n, C-f and C-p when C-r opened it from normal mode"
      (with-repl-test-state
        (let* ((nshell.presentation::*vi-mode-enabled* t)
               (state (listed :ctrl-r)))
          (dolist (key '(:ctrl-n :ctrl-f :ctrl-p))
            (expect-ignored state key))))))
  (it "keeps C-n moving through the list without vi bindings"
    (with-repl-test-state
      (let* ((nshell.presentation::*vi-mode-enabled* nil)
             (search (reduce-once-state (input-state) :ctrl-r))
             (listed (nshell.presentation:apply-history-search-results-to-input-state
                      search (list "echo three" "echo two"))))
        (with-reduced-input-state (moved) (reduce-once listed :ctrl-n)
          (expect :search :to-be (nshell.presentation:input-state-mode moved))
          (expect (nshell.presentation::input-state-search-index listed)
                  :not :to-equal (nshell.presentation::input-state-search-index moved)))))))
