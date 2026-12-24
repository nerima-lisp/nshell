(in-package #:nshell/test)

(describe "input-state-tests"
  ;; Retained: the left/left and right/end/right sequence pins cursor clamping at 0 and 3.
  (it "input-state-cursor-moves-with-arrow-keys-within-bounds"
    (let ((state (input-state :buffer "abc" :cursor-pos 1)))
      (with-expected-input-state-reduction (left-state left-output)
          state
          (reduce-once state :left)
          :redraw
          (:cursor-pos 0)
        (with-reduced-input-state (bounded-left-state) (reduce-once left-state :left)
          (is-input-state bounded-left-state :cursor-pos 0)))
      (with-expected-input-state-reduction (right-state right-output)
          state
          (reduce-once state :right)
          :redraw
          (:cursor-pos 2)
        (with-reduced-input-state (end-state) (reduce-once right-state :end)
          (is-input-state end-state :cursor-pos 3)
          (with-reduced-input-state (bounded-right-state) (reduce-once end-state :right)
            (is-input-state bounded-right-state :cursor-pos 3))))))

  ;; Retained: asserts the exact :history-prev and :history-next request keywords; literal output.
  (it "input-state-page-navigation-requests-history-traversal"
    (let ((state (input-state :buffer "git" :cursor-pos 3)))
      (with-reduced-input-state (prev-state prev-output) (reduce-once state :page-up)
        (is-input-state prev-state :buffer "git" :cursor-pos 3)
        (expect :history-prev :to-be prev-output))
      (with-reduced-input-state (next-state next-output) (reduce-once state :page-down)
        (is-input-state next-state :buffer "git" :cursor-pos 3)
        (expect :history-next :to-be next-output))))

  ;; Measured on fish 4.9.3: moving the cursor keeps the suggestion.
  (it "input-state-cursor-moves-keep-autosuggestion"
    (let ((state (input-state
                  :buffer "git status"
                  :cursor-pos 10
                  :suggestion " && apt upgrade")))
      (with-expected-input-state-reduction (left-state left-output)
          state
          (reduce-once state :left)
          :redraw
          (:buffer "git status" :cursor-pos 9 :suggestion " && apt upgrade")
        (with-expected-input-state-reduction (home-state home-output)
            state
            (reduce-once state :home)
            :redraw
            (:buffer "git status" :cursor-pos 0 :suggestion " && apt upgrade")))
      (with-expected-input-state-reduction (ctrl-b-state ctrl-b-output)
          state
          (reduce-once state :ctrl-b)
          :redraw
          (:buffer "git status" :cursor-pos 9 :suggestion " && apt upgrade"))
      (with-expected-input-state-reduction (ctrl-a-state ctrl-a-output)
          state
          (reduce-once state :ctrl-a)
          :redraw
          (:buffer "git status" :cursor-pos 0 :suggestion " && apt upgrade"))))

  ;; Retained: the fixed suggestion " --short" pins right-arrow movement at cursor 3; input fixed.
  (it "input-state-right-arrow-before-eol-keeps-autosuggestion"
    (let ((state (input-state
                  :buffer "git status"
                  :cursor-pos 3
                  :suggestion " --short")))
      (with-expected-input-state-reduction (right-state right-output)
          state
          (reduce-once state :right)
          :redraw
          (:buffer "git status" :cursor-pos 4 :suggestion " --short"))))

  ;; Retained: pins cursor 17->13->4 and 0->4->13 for ctrl/alt arrows; inputs are fixed.
  (it "input-state-modified-arrows-move-by-word"
    (let ((state (input-state
                  :buffer "git checkout main"
                  :cursor-pos 17)))
      (with-expected-input-state-reduction (main-state main-output)
          state
          (reduce-once state :ctrl-left)
          :redraw
          (:cursor-pos 13)
        (with-reduced-input-state (checkout-state)
            (reduce-once main-state :alt-left)
          (is-input-state checkout-state :cursor-pos 4))))
    (let ((state (input-state
                  :buffer "git checkout main"
                  :cursor-pos 0)))
      (with-expected-input-state-reduction (git-state git-output)
          state
          (reduce-once state :alt-right)
          :redraw
          (:cursor-pos 4)
        (with-reduced-input-state (checkout-state)
            (reduce-once git-state :ctrl-right)
          (is-input-state checkout-state :cursor-pos 13)))))

  ;; Retained: alt-b then alt-f on the fixed "git checkout main" pins 17->13->17; input fixed.
  (it "input-state-meta-b-and-f-move-by-word"
    (let ((state (input-state
                  :buffer "git checkout main"
                  :cursor-pos 17)))
      (with-expected-input-state-reduction (left-state left-output)
          state
          (reduce-once state :alt-b)
          :redraw
          (:cursor-pos 13)
        (with-reduced-input-state (right-state) (reduce-once left-state :alt-f)
          (is-input-state right-state :cursor-pos 17)))))

  ;; Retained: "cat my\\ file.txt next" at 4 and 8 pins alt-right over the escaped space.
  (it "input-state-word-navigation-treats-escaped-space-as-token-content"
    (let ((state (input-state
                  :buffer "cat my\\ file.txt next"
                  :cursor-pos 4)))
      (with-expected-input-state-reduction (right-state right-output)
          state
          (reduce-once state :alt-right)
          :redraw
          (:cursor-pos 17)
        (with-reduced-input-state (left-state left-output) (reduce-once right-state :alt-left)
          (is-input-state left-state :cursor-pos 4)
          (expect :redraw :to-be left-output))))
    (let ((state (input-state
                  :buffer "cat my\\ file.txt next"
                  :cursor-pos 8)))
      (with-expected-input-state-reduction (right-state right-output)
          state
          (reduce-once state :alt-right)
          :redraw
          (:cursor-pos 17))))

  ;; Retained: "echo \"hello world\" tail" at 5 and 8 pins ctrl-right over the quoted space.
  (it "input-state-word-navigation-treats-quoted-space-as-token-content"
    (let ((state (input-state
                  :buffer "echo \"hello world\" tail"
                  :cursor-pos 5)))
      (with-expected-input-state-reduction (right-state right-output)
          state
          (reduce-once state :ctrl-right)
          :redraw
          (:cursor-pos 19)
        (with-reduced-input-state (left-state left-output) (reduce-once right-state :ctrl-left)
          (is-input-state left-state :cursor-pos 5)
          (expect :redraw :to-be left-output))))
    (let ((state (input-state
                  :buffer "echo \"hello world\" tail"
                  :cursor-pos 8)))
      (with-expected-input-state-reduction (right-state right-output)
          state
          (reduce-once state :ctrl-right)
          :redraw
          (:cursor-pos 19))))


  ;; Retained: pipe word-motion mutants did not establish detection; see c/candidate-results.txt.
  (it "input-state-word-navigation-treats-shell-operators-as-boundaries"
    (let ((state (input-state
                  :buffer "echo one|two"
                  :cursor-pos 5)))
      (with-expected-input-state-reduction (two-start-state two-start-output)
          state
          (reduce-once state :alt-right)
          :redraw
          (:cursor-pos 9)
        (with-reduced-input-state (one-start-state one-start-output)
            (reduce-once two-start-state :alt-left)
          (is-input-state one-start-state :cursor-pos 5)
          (expect :redraw :to-be one-start-output)))))
  ;; Retained: fboundp pins %make-shell-token-range privacy; an API boundary plus end-of-input case.
  (it "shell-token-range-lookups-return-range-objects"
    (let ((inside (nshell.presentation::shell-token-range-at-position "echo foo" 5))
          (after (nshell.presentation::shell-token-range-at-or-after-cursor "echo foo" 4))
          (at-end (nshell.presentation::shell-token-range-at-or-after-cursor "echo foo" 8))
          (before (nshell.presentation::shell-token-range-before-position "echo foo" 4)))
      (expect (fboundp 'nshell.presentation::shell-token-range-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-shell-token-range) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::%make-shell-token-range) :to-be-truthy)
      (expect (nshell.presentation::%shell-token-range-p inside) :to-be-truthy)
      (expect 5 :to-equal (nshell.presentation::shell-token-range-start inside))
      (expect 8 :to-equal (nshell.presentation::shell-token-range-end inside))
      (expect (nshell.presentation::%shell-token-range-p after) :to-be-truthy)
      (expect 5 :to-equal (nshell.presentation::shell-token-range-start after))
      (expect 8 :to-equal (nshell.presentation::shell-token-range-end after))
      (expect (nshell.presentation::%shell-token-range-p at-end) :to-be-truthy)
      (expect 5 :to-equal (nshell.presentation::shell-token-range-start at-end))
      (expect 8 :to-equal (nshell.presentation::shell-token-range-end at-end))
      (expect (nshell.presentation::%shell-token-range-p before) :to-be-truthy)
      (expect 0 :to-equal (nshell.presentation::shell-token-range-start before))
      (expect 4 :to-equal (nshell.presentation::shell-token-range-end before))
      (expect (nshell.presentation::shell-token-range-at-position "echo foo" 4) :to-be-null)))

  ;; Retained: fboundp pins %make-shell-token-range-set privacy; API boundary, not input relation.
  (it "shell-token-range-set-stays-private-scan-boundary"
    (let ((range-set (nshell.presentation::shell-token-range-set-before
                      "echo foo"
                      8)))
      (expect (fboundp 'nshell.presentation::shell-token-range-set-p) :to-be-falsy)
      (expect (nshell.presentation::%shell-token-range-set-p range-set) :to-be-truthy)
      (expect (listp range-set) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-shell-token-range-set) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::%make-shell-token-range-set) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%shell-token-range-set-ranges) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::shell-token-range-set-ranges) :to-be-falsy)
      (let ((last-range (nshell.presentation::shell-token-range-set-last range-set)))
        (expect (nshell.presentation::%shell-token-range-p last-range) :to-be-truthy)
        (expect 5 :to-equal (nshell.presentation::shell-token-range-start last-range))
        (expect 8 :to-equal (nshell.presentation::shell-token-range-end last-range)))))

  ;; Retained: %with-shell-token-range-set evaluates each input once; a macro-expansion contract.
  (it "shell-token-range-set-binding-evaluates-inputs-once"
    "The range-set binding macro evaluates each input expression once."
    (let ((text-evaluations 0)
          (limit-evaluations 0)
          (range-set nil))
      (nshell.presentation::%with-shell-token-range-set
          (bound-range
           (progn (incf text-evaluations) "echo foo")
           (progn (incf limit-evaluations) 8))
        (setf range-set bound-range))
      (expect 1 :to-equal text-evaluations)
      (expect 1 :to-equal limit-evaluations)
      (expect 2 :to-equal
              (length (nshell.presentation::%shell-token-range-set-ranges range-set)))))

  ;; Retained: asserts shell-token-range-start differs from %-start; a raw accessor API boundary.
  (it "shell-token-range-raw-accessors-stay-internal"
    "shell-token-range exposes explicit readers; generated slot readers remain internal."
    (let ((range (nshell.presentation::shell-token-range-at-position "echo foo" 5)))
      (expect (fboundp 'nshell.presentation::%shell-token-range-start) :to-be-truthy)
      (expect (eq (symbol-function
                    'nshell.presentation::shell-token-range-start)
                   (symbol-function
                    'nshell.presentation::%shell-token-range-start)) :to-be-falsy)
      (expect 5 :to-equal (nshell.presentation::shell-token-range-start range))
      (expect 8 :to-equal (nshell.presentation::shell-token-range-end range))))

  ;; Retained: empty input and trailing-space lookups pin %word-motion-target-p and cursor 0/13.
  (it "word-motion-targets-are-value-objects"
    (let ((left (nshell.presentation::word-motion-target-left "git checkout main" 17))
          (left-after-spaces (nshell.presentation::word-motion-target-left "git checkout main   " 20))
          (right (nshell.presentation::word-motion-target-right "git checkout main" 4))
          (empty-left (nshell.presentation::word-motion-target-left "" 0))
          (empty-right (nshell.presentation::word-motion-target-right "" 0)))
      (expect (nshell.presentation::%word-motion-target-p left) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::word-motion-target-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-word-motion-target) :to-be-falsy)
      (expect 13 :to-equal (nshell.presentation::word-motion-target-cursor-pos left))
      (expect (nshell.presentation::%word-motion-target-p left-after-spaces) :to-be-truthy)
      (expect 13 :to-equal (nshell.presentation::word-motion-target-cursor-pos left-after-spaces))
      (expect (nshell.presentation::%word-motion-target-p right) :to-be-truthy)
      (expect 13 :to-equal (nshell.presentation::word-motion-target-cursor-pos right))
      (expect 0 :to-equal (nshell.presentation::word-motion-target-cursor-pos empty-left))
      (expect 0 :to-equal (nshell.presentation::word-motion-target-cursor-pos empty-right))))

  ;; Retained: asserts word-motion-target-cursor-pos differs from %-cursor-pos; accessor boundary.
  (it "word-motion-target-raw-accessors-stay-internal"
    "word-motion-target exposes explicit readers; generated slot readers remain internal."
    (let ((target (nshell.presentation::word-motion-target-right "echo foo" 0)))
      (expect (fboundp 'nshell.presentation::%word-motion-target-cursor-pos) :to-be-truthy)
      (expect (eq (symbol-function
                    'nshell.presentation::word-motion-target-cursor-pos)
                   (symbol-function
                    'nshell.presentation::%word-motion-target-cursor-pos)) :to-be-falsy)
      (expect 5 :to-equal (nshell.presentation::word-motion-target-cursor-pos target))))

  ;; Retained: pins buffer, cursor, kept suggestion and :redraw for alt-right and ctrl-right.
  (it "input-state-word-navigation-keeps-visible-suggestion-when-moving"
    (let ((state (input-state
                  :buffer "git checkout main"
                  :cursor-pos 0
                  :suggestion " --branch")))
      (with-expected-input-state-reduction (alt-right-state alt-right-output)
          state
          (reduce-once state :alt-right)
          :redraw
          (:buffer "git checkout main" :cursor-pos 4 :suggestion " --branch"))
      (with-expected-input-state-reduction (ctrl-right-state ctrl-right-output)
          state
          (reduce-once state :ctrl-right)
          :redraw
          (:buffer "git checkout main" :cursor-pos 4 :suggestion " --branch")))))

(describe "input-state-arrow-properties"
  ;; Property: Arrow movement across a generated ASCII character is reversible.
  (it "pbt-arrow-movement-roundtrips-inside-buffer"
    (check-property (:trials 50)
        ((prefix (gen-shell-word :min-length 1 :max-length 12))
         (suffix (gen-shell-word :min-length 1 :max-length 12)))
      (let* ((buffer (concatenate 'string prefix suffix))
             (cursor (length prefix))
             (state (input-state :buffer buffer :cursor-pos cursor)))
        (multiple-value-bind (right right-output) (reduce-once state :right)
          (multiple-value-bind (restored left-output) (reduce-once right :left)
            (and (eq :redraw right-output)
                 (eq :redraw left-output)
                 (string= buffer (nshell.presentation:input-state-buffer right))
                 (string= buffer (nshell.presentation:input-state-buffer restored))
                 (= (1+ cursor) (nshell.presentation:input-state-cursor-pos right))
                 (= cursor (nshell.presentation:input-state-cursor-pos restored)))))))))

(describe "input-state-arrow-boundary-properties"
  ;; Property: Arrow keys clamp at both ends of generated lines.
  (it "pbt-arrow-keys-clamp-at-buffer-boundaries"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 24)))
      (let ((start (input-state :buffer buffer :cursor-pos 0))
            (end (input-state :buffer buffer :cursor-pos (length buffer))))
        (multiple-value-bind (left) (reduce-once start :left)
          (multiple-value-bind (right) (reduce-once end :right)
            (and (string= buffer (nshell.presentation:input-state-buffer left))
                 (string= buffer (nshell.presentation:input-state-buffer right))
                 (zerop (nshell.presentation:input-state-cursor-pos left))
                 (= (length buffer)
                    (nshell.presentation:input-state-cursor-pos right)))))))))
(it "G01 word forward motion and kill"
    (let ((state (input-state :buffer "sh checker.sh wrong proof" :cursor-pos 25)))
      (with-reduced-input-states state (((back1) :alt-b) ((back2) :alt-b)
                                        ((forward) :alt-f) ((killed) :ctrl-k))
                                 (is-input-state back1 :buffer "sh checker.sh wrong proof" :cursor-pos 20)
                                 (is-input-state back2 :buffer "sh checker.sh wrong proof" :cursor-pos 14)
                                 (is-input-state forward :buffer "sh checker.sh wrong proof" :cursor-pos 20)
                                 (is-input-state killed :buffer "sh checker.sh wrong " :cursor-pos 20)
                                 (let ((final (apply-key-events-to-input-state killed (read-key-events-from-string " proof"))))
                                   (is-input-state final :buffer "sh checker.sh wrong  proof" :cursor-pos 26)))))
(describe "scenario-narrow-redraw-tests"
  (it "L06 moves across and redraws a long input at width 20"
    (let* ((input "echo \"$SCENARIO_VALUE\"")
           (state (input-state :buffer input :cursor-pos (length input))))
      (multiple-value-bind (home home-output) (reduce-once state :home)
        (expect :redraw :to-be home-output)
        (is-input-state home :buffer input :cursor-pos 0)
        (multiple-value-bind (end end-output) (reduce-once home :end)
          (expect :redraw :to-be end-output)
          (is-input-state end :buffer input :cursor-pos (length input))
          (multiple-value-bind (submitted output) (reduce-once end :enter)
            (declare (ignore submitted))
            (expect :execute :to-be output))))
      (with-repl-test-state
        (with-stable-repl-prompt (:width 4 :text "ns> ")
          (with-repl-render-state (:buffer input :cursor-pos 0)
            (with-fixed-terminal-size (24 20)
              (capture-standard-output (nshell.presentation::render-prompt-cont))
              (expect 2 :to-equal nshell.presentation::*prompt-rendered-lines*)
              (expect 0 :to-equal nshell.presentation::*prompt-rendered-cursor-row*))
            (with-repl-render-state (:buffer input :cursor-pos (length input))
              (with-fixed-terminal-size (24 20)
                (capture-standard-output (nshell.presentation::render-prompt-cont))
                (expect 2 :to-equal nshell.presentation::*prompt-rendered-lines*)
                (expect 1 :to-equal nshell.presentation::*prompt-rendered-cursor-row*))
              (with-fixed-terminal-size (24 80)
                (capture-standard-output (nshell.presentation::render-prompt-cont))
                (expect 1 :to-equal nshell.presentation::*prompt-rendered-lines*)))))))))
