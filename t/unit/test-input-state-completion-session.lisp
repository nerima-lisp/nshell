(in-package #:nshell/test)

(describe "input-state-tests"
  ;; Property: Escape and Ctrl-G clear completion while preserving text and cursor.
  (it "pbt-completion-session-cancellation-preserves-input"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 16))
         (cursor-seed (gen-in-range 0 16))
         (candidate (gen-shell-word :max-length 12))
         (suggestion (gen-prompt-text :min-length 1 :max-length 12)))
      (let* ((cursor (mod cursor-seed (1+ (length buffer))))
             (state (completion-session-state
                     :buffer buffer :cursor-pos cursor :completion-index 0
                     :completion-base-buffer buffer :completion-base-cursor cursor
                     :last-candidates (list candidate) :suggestion suggestion)))
        (every (lambda (key)
                 (multiple-value-bind (new-state output) (reduce-once state key)
                   (and (eq output :redraw)
                        (string= buffer (nshell.presentation:input-state-buffer new-state))
                        (= cursor (nshell.presentation:input-state-cursor-pos new-state))
                        (= -1 (nshell.presentation:input-state-completion-index new-state))
                        (null (nshell.presentation:input-state-completion-base-buffer new-state))
                        (null (nshell.presentation:input-state-completion-base-cursor new-state))
                        (null (nshell.presentation:input-state-last-candidates new-state))
                        (null (nshell.presentation:input-state-suggestion new-state)))))
               (list :escape :ctrl-g)))))

  ;; Retained: pins last-candidates '("git" "grep"); gen-input-state leaves last-candidates nil.
  (it "input-state-edit-after-completion-list-clears-stale-candidates"
    (let ((state (completion-session-state
                  :buffer "g"
                  :cursor-pos 1
                  :completion-index -1
                  :last-candidates '("git" "grep"))))
      (multiple-value-bind (edited edit-output) (reduce-once state :char #\x)
        (is-input-state-with-completion-cleared edited
                                                :buffer "gx"
                                                :cursor-pos 2)
        (expect :suggest-update :to-be edit-output)
        (multiple-value-bind (tabbed tab-output) (reduce-once edited :tab)
          (is-input-state-with-completion-cleared tabbed
                                                  :buffer "gx")
          (expect :complete :to-be tab-output)))))

  ;; Retained: copy replaces buffer/cursor, clears session; gen-input-state has no session slots.
  (it "input-state-copy-clearing-completion-with-buffer-replaces-buffer-and-clears-session"
    (let* ((state (completion-session-state
                   :buffer "g"
                   :cursor-pos 1
                   :completion-index 2
                   :completion-base-buffer "g"
                   :completion-base-cursor 1
                   :last-candidates '("git" "grep")
                   :suggestion "it"))
           (new-state (nshell.presentation::copy-input-state-clearing-completion
                       state
                       :buffer "git status"
                       :cursor-pos 4)))
      (is-input-state new-state
                      :buffer "git status"
                      :cursor-pos 4)
      (is-completion-session-cleared new-state)))

  ;; Retained: %input-session-clear-p exists, make-input-session-clear absent; an API boundary.
  (it "input-completion-session-clear-is-private-value"
    (let* ((state (input-state
                   :buffer "git"
                   :cursor-pos 2
                   :completion-index 1
                   :completion-base-buffer "g"
                   :completion-base-cursor 1
                   :last-candidates '("git" "grep")
                   :suggestion " status"
                   :search-query "g"
                   :search-original-buffer "git"
                   :search-original-cursor 3
                   :search-index 4))
           (clear (nshell.presentation::completion-session-clear))
           (cleared (nshell.presentation::apply-completion-session-clear state clear)))
      (expect (nshell.presentation::%input-session-clear-p clear) :to-be-truthy)
      (expect :completion :to-be (nshell.presentation::%input-session-clear-kind clear))
      (expect (listp clear) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-input-session-clear) :to-be-falsy)
      (is-input-state cleared
                      :buffer "git"
                      :cursor-pos 2)
      (is-completion-session-cleared cleared)
      (is-search-state cleared
                       :query "g"
                       :original-buffer "git"
                       :original-cursor 3
                       :index 4)))

  ;; Retained: apply-completion-session-clear rejects the history-search clear value with an error.
  (it "input-completion-session-clear-rejects-history-search-clear"
    (expect (lambda () (nshell.presentation::apply-completion-session-clear
       (input-state)
       (nshell.presentation::history-search-session-clear))) :to-throw 'error))

  ;; Retained: pins two candidates and base 'g'; gen-input-state leaves session slots nil.
  (it "input-state-escape-clears-completion-session-without-editing"
    (let ((state (completion-session-state
                  :buffer "g"
                  :cursor-pos 1
                  :completion-index 0
                  :completion-base-buffer "g"
                  :completion-base-cursor 1
                  :last-candidates '("git" "grep")
                  :suggestion "it status")))
      (multiple-value-bind (new-state output) (reduce-once state :escape)
        (is-input-state-with-completion-cleared new-state
                                                :buffer "g"
                                                :cursor-pos 1)
        (expect :redraw :to-be output))))

  ;; Retained: pins :ctrl-g with cursor inside 'git'; gen-input-state leaves completion fields nil.
  (it "input-state-ctrl-g-clears-completion-session-without-editing"
    (let ((state (completion-session-state
                  :buffer "git"
                  :cursor-pos 2
                  :completion-index 1
                  :completion-base-buffer "g"
                  :completion-base-cursor 1
                  :last-candidates '("git" "grep")
                  :suggestion " status")))
      (multiple-value-bind (new-state output) (reduce-once state :ctrl-g)
        (is-input-state-with-completion-cleared new-state
                                                :buffer "git"
                                                :cursor-pos 2)
        (expect :redraw :to-be output))))

  ;; Retained: pins :ctrl-c on an empty buffer; gen-input-state leaves last-candidates and base nil.
  (it "input-state-ctrl-c-clears-completion-session-on-empty-buffer"
    (let ((state (completion-session-state
                  :buffer ""
                  :cursor-pos 0
                  :completion-index 0
                  :completion-base-buffer ""
                  :completion-base-cursor 0
                  :last-candidates '("git"))))
      (multiple-value-bind (new-state output) (reduce-once state :ctrl-c)
        (is-input-state-with-completion-cleared new-state
                                                :buffer ""
                                                :cursor-pos 0)
        (expect :redraw :to-be output))))

  ;; Property: Clearing the display preserves each field of a completion session.
  (it "pbt-ctrl-l-preserves-completion-session"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 16))
         (candidate (gen-shell-word :max-length 12)))
      (let* ((cursor (length buffer))
             (candidates (list candidate))
             (state (completion-session-state
                     :buffer buffer :cursor-pos cursor :completion-index 0
                     :completion-base-buffer buffer :completion-base-cursor cursor
                     :last-candidates candidates)))
        (multiple-value-bind (next output) (reduce-once state :ctrl-l)
          (and (eq output :clear-screen)
               (string= buffer (nshell.presentation:input-state-buffer next))
               (= cursor (nshell.presentation:input-state-cursor-pos next))
               (= 0 (nshell.presentation:input-state-completion-index next))
               (equal buffer (nshell.presentation:input-state-completion-base-buffer next))
               (= cursor (nshell.presentation:input-state-completion-base-cursor next))
               (equal candidates (nshell.presentation:input-state-last-candidates next)))))))

  ;; Retained: pins two candidates and base 'g'/1; gen-input-state leaves those fields nil.
  (it "input-state-ctrl-l-preserves-completion-session"
    (let ((state (completion-session-state
                  :buffer "g"
                  :cursor-pos 1
                  :completion-index 0
                  :completion-base-buffer "g"
                  :completion-base-cursor 1
                  :last-candidates '("git" "grep"))))
      (multiple-value-bind (new-state output) (reduce-once state :ctrl-l)
        (is-input-state new-state
                        :buffer "g"
                        :cursor-pos 1
                        :completion-index 0
                        :completion-base-buffer "g"
                        :completion-base-cursor 1
                        :last-candidates '("git" "grep"))
        (expect :clear-screen :to-be output))))

  ;; Retained: valid-p true, then false after buffer replace; gen-input-state has no base slot.
  (it "completion-output-helper-validates-rendered-completion-session"
    (let ((state (completion-session-state
                  :buffer "git status "
                  :cursor-pos 11
                  :completion-index 0
                  :completion-base-buffer "git st"
                  :completion-base-cursor 6
                  :last-candidates '("status" "stash"))))
      (expect (nshell.presentation::%completion-session-valid-p state) :to-be-truthy)
      (expect (nshell.presentation::%completion-session-valid-p
                (nshell.presentation::copy-input-state-with
                 state :buffer "git stash")) :to-be-falsy)))
  ;; Retained: pins pager (:query "b" :index 1); escape restores input and nils pager/candidates.
  (it "completion-pager-reducer-escape-restores-original-input"
    (let ((state (input-state
                  :buffer "echo original "
                  :cursor-pos 15
                  :completion-base-buffer "echo original "
                  :completion-base-cursor 15
                  :last-candidates (quote ("alpha" "beta"))
                  :completion-pager (nshell.presentation::make-completion-pager :file-picker :query "b" :index 1))))
      (multiple-value-bind (new-state output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :escape))
        (expect "echo original " :to-equal
                (nshell.presentation:input-state-buffer new-state))
        (expect nil :to-be
                (nshell.presentation::input-state-completion-pager new-state))
        (expect nil :to-be
                (nshell.presentation:input-state-last-candidates new-state))
        (expect :redraw :to-be output))))

  ;; Retained: J17 pins :ctrl-c, paste and :enter; the exact pager key sequence is the regression.
  (it "completion-pager-reducer-ctrl-c-clears-input-before-next-command"
    (let ((state (input-state
                  :buffer "unknown-tool "
                  :cursor-pos 13
                  :completion-base-buffer "unknown-tool "
                  :completion-base-cursor 13
                  :last-candidates (list "tool")
                  :completion-pager (nshell.presentation::make-completion-pager :file-picker :query "" :index 0))))
      (multiple-value-bind (cleared-state clear-output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :ctrl-c))
        (expect "" :to-equal
                (nshell.presentation:input-state-buffer cleared-state))
        (expect nil :to-be
                (nshell.presentation::input-state-completion-pager cleared-state))
        (expect :redraw :to-be clear-output)
        (multiple-value-bind (typed-state type-output)
            (nshell.presentation:reduce-input-state
             cleared-state
             (input-key-event :paste nil nil
                              (quote (:protocol :bracketed :text "echo J17_NEXT_COMMAND"))))
          (expect "echo J17_NEXT_COMMAND" :to-equal
                  (nshell.presentation:input-state-buffer typed-state))
          (expect :suggest-update :to-be type-output)
          (multiple-value-bind (submitted-state submit-output)
              (nshell.presentation:reduce-input-state
               typed-state
               (input-key-event :enter))
            (expect "echo J17_NEXT_COMMAND" :to-equal
                    (nshell.presentation:input-state-buffer submitted-state))
            (expect :execute :to-be submit-output))))))
  ;; Retained: pins :down moving :index 0 to 1; gen-input-state has no completion-pager slot.
  (it "completion-pager-reducer-down-moves-selection"
    (let ((state (input-state
                  :buffer "echo "
                  :cursor-pos 5
                  :completion-base-buffer "echo "
                  :completion-base-cursor 5
                  :last-candidates '("alpha" "beta")
                  :completion-pager (nshell.presentation::make-completion-pager :file-picker :query "" :index 0))))
      (multiple-value-bind (new-state output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :down))
        (expect 1 :to-equal
                (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager new-state)))
        (expect "echo " :to-equal
                (nshell.presentation:input-state-buffer new-state))
        (expect :redraw :to-be output))))
  ;; Retained: pins 3-column motion at width 10 (0 to 3, clamp 4); terminal width is not generated.
  (it "completion-pager-reducer-moves-vertically-by-displayed-row"
    (let ((state (input-state
                  :buffer "echo "
                  :cursor-pos 5
                  :completion-base-buffer "echo "
                  :completion-base-cursor 5
                  :last-candidates
                    (list
                     (nshell.domain.completion:make-candidate "a" :kind :file)
                     (nshell.domain.completion:make-candidate "b" :kind :file)
                     (nshell.domain.completion:make-candidate "c" :kind :file)
                     (nshell.domain.completion:make-candidate "d" :kind :file))
                  :completion-pager (nshell.presentation::make-completion-pager :file-picker :query "" :index 0))))
      (with-fixed-terminal-size (24 10)
        (multiple-value-bind (down-state down-output)
            (nshell.presentation:reduce-input-state
             state
             (input-key-event :down))
          (expect 3 :to-equal
                  (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager down-state)))
          (expect :redraw :to-be down-output)
          (multiple-value-bind (up-state up-output)
              (nshell.presentation:reduce-input-state
               down-state
               (input-key-event :up))
            (expect 0 :to-equal
                    (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager up-state)))
            (expect :redraw :to-be up-output))))
      (with-fixed-terminal-size (24 10)
        (let ((partial-row-state
                (input-state
                 :buffer "echo "
                 :cursor-pos 5
                 :completion-base-buffer "echo "
                 :completion-base-cursor 5
                 :last-candidates
                   (list
                    (nshell.domain.completion:make-candidate "a" :kind :file)
                    (nshell.domain.completion:make-candidate "b" :kind :file)
                    (nshell.domain.completion:make-candidate "c" :kind :file)
                    (nshell.domain.completion:make-candidate "d" :kind :file)
                    (nshell.domain.completion:make-candidate "e" :kind :file))
                 :completion-pager (nshell.presentation::make-completion-pager :file-picker :query "" :index 4))))
          (multiple-value-bind (new-state output)
              (nshell.presentation:reduce-input-state
               partial-row-state
               (input-key-event :down))
            (expect 4 :to-equal
                    (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager new-state)))
            (expect :redraw :to-be output))))))
  ;; Property: A graphic character extends the pager query without editing the input.
  (it "pbt-completion-pager-character-extends-query"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 16))
         (query (gen-shell-word :max-length 8))
         (code (gen-in-range 97 122)))
      (let* ((cursor (length buffer))
             (character (code-char code))
             (state (input-state :buffer buffer :cursor-pos cursor
                                 :completion-base-buffer buffer
                                 :completion-base-cursor cursor
                                 :last-candidates (list "alpha" "beta")
                                 :completion-pager (nshell.presentation::make-completion-pager :file-picker :query query :index 1))))
        (multiple-value-bind (next output) (reduce-once state :char character)
          (and (eq output :redraw)
               (string= buffer (nshell.presentation:input-state-buffer next))
               (= cursor (nshell.presentation:input-state-cursor-pos next))
               (string= (concatenate (quote string) query (string character))
                        (nshell.presentation::completion-pager-query (nshell.presentation::input-state-completion-pager next)))
               (= 0 (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager next))))))))

  ;; Retained: query "" is outside gen-shell-word (min-length 1); the pager's first char.
  (it "completion-pager-reducer-character-filters-without-editing-input"
    (let ((state (input-state
                  :buffer "echo "
                  :cursor-pos 5
                  :completion-base-buffer "echo "
                  :completion-base-cursor 5
                  :last-candidates '("alpha" "beta")
                  :completion-pager (nshell.presentation::make-completion-pager :file-picker :query "" :index 0))))
      (multiple-value-bind (new-state output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :char #\b))
        (expect "b" :to-equal
                (nshell.presentation::completion-pager-query (nshell.presentation::input-state-completion-pager new-state)))
        (expect "echo " :to-equal
                (nshell.presentation:input-state-buffer new-state))
        (expect :redraw :to-be output)))))

(defun %uncached-pager (pager)
  "A pager equal to PAGER that has saved no filtering result."
  (let ((fresh (nshell.presentation::make-completion-pager
                (nshell.presentation::completion-pager-kind pager)
                :phase (nshell.presentation::completion-pager-phase pager)
                :query (nshell.presentation::completion-pager-query pager)
                :index (nshell.presentation::completion-pager-index pager))))
    (setf (nshell.presentation::completion-pager-scroll fresh)
          (nshell.presentation::completion-pager-scroll pager))
    fresh))

(defun %render-pager-state (state columns)
  (let ((nshell.presentation::*input-state* state))
    (with-temporary-functions
        (('nshell.presentation::%completion-pager-row-budget (lambda () 6))
         ('nshell.presentation::terminal-width (lambda () columns)))
      (capture-standard-output
        (nshell.presentation::%render-current-completion-results)))))

(defun %saved-filtering-matches-fresh-p (state columns)
  (let ((uncached (nshell.presentation::copy-input-state-with
                   state
                   :completion-pager
                   (%uncached-pager
                    (nshell.presentation::input-state-completion-pager state)))))
    (and (equal (nshell.presentation::completion-pager-filtered-candidates state)
                (nshell.presentation::completion-pager-filtered-candidates uncached))
         (equal (nshell.presentation::completion-pager-common-prefix state)
                (nshell.presentation::completion-pager-common-prefix uncached))
         (string= (%render-pager-state state columns)
                  (%render-pager-state uncached columns)))))

(describe "completion-pager-saved-filtering"
  (it "agrees with filtering afresh across query, candidate and width changes"
    (with-repl-test-state
      (check-property (:trials 40)
          ((seed (gen-in-range 1 100000)))
        (let* ((pool (list "alpha" "alpine" "alto" "beta" "bet" "gamma"))
               (random seed)
               (columns 80)
               (state (if (evenp seed)
                          (nshell.presentation::start-file-picker
                           (input-state :buffer "cat " :cursor-pos 4) pool)
                          (input-state
                           :buffer "cat " :cursor-pos 4
                           :completion-base-buffer "cat " :completion-base-cursor 4
                           :last-candidates pool
                           :completion-pager
                           (nshell.presentation::make-completion-pager
                            :tab :phase :search :index 0)))))
          (flet ((pick (limit)
                   (setf random (mod (+ (* random 1103515245) 12345) 2147483648))
                   (mod (floor random 65536) limit)))
            (loop repeat 24
                  always
                  (progn
                    (case (pick 4)
                      (0 (setf state (nth-value 0 (reduce-once
                                                   state :char
                                                   (char "alpbet" (pick 6))))))
                      (1 (setf state (nth-value 0 (reduce-once state :backspace))))
                      (2 (let ((pager (nshell.presentation::%copy-completion-pager
                                       (nshell.presentation::input-state-completion-pager
                                        state))))
                           (setf (nshell.presentation::completion-pager-index pager) 0
                                 state (nshell.presentation::copy-input-state-with
                                        state
                                        :completion-pager pager
                                        :last-candidates
                                        (nthcdr (pick (length pool))
                                                (copy-list pool))))))
                      (3 (setf columns (+ 20 (pick 60)))))
                    (%saved-filtering-matches-fresh-p state columns)))))))))

(describe "completion-pager-type"
  (it "rejects an unknown kind or phase when the pager is built"
    ;; Called through FDEFINITION: COMPILE-FILE warns on a constant of the wrong
    ;; type, and the coverage build fails on that warning.
    (let ((constructor
            (fdefinition 'nshell.presentation::make-completion-pager)))
      (expect (lambda () (funcall constructor :grid))
              :to-throw 'type-error)
      (expect (lambda () (funcall constructor :tab :phase :filter))
              :to-throw 'type-error))))

(describe "fish-completion-search"
  (it "opens the same unselected list for two candidates"
    (:tags (quote (:fish-completion-search)))
    (with-repl-test-state
      (let* ((base (input-state :buffer "echo " :cursor-pos 5))
             (nshell.presentation::*input-state* base))
        (with-temporary-functions
            (((quote nshell.presentation::%refresh-completion-session-state)
              (lambda (state) (values state (list "alpha" "beta"))))
             ((quote nshell.presentation::%completion-pager-row-budget) (lambda () 10))
             ((quote nshell.presentation::terminal-width) (lambda () 80)))
          (nshell.presentation::%process-complete-output-event)
          (let ((pager (nshell.presentation::input-state-completion-pager nshell.presentation::*input-state*)))
            (expect pager :to-be-truthy)
            (expect -1 :to-equal (nshell.presentation::completion-pager-index pager)))))))
  (it "searches a list and Ctrl-R restores the saved list then the base line"
    (:tags (quote (:fish-completion-search)))
    (let* ((base (input-state :buffer "echo " :cursor-pos 5 :mode :insert
                              :completion-base-buffer "echo " :completion-base-cursor 5
                              :last-candidates (list "alpha" "beta")
                              :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1))))
      (multiple-value-bind (search output) (reduce-once base :ctrl-s)
        (expect :redraw :to-be output)
        (expect :search :to-be (nshell.presentation::completion-pager-phase (nshell.presentation::input-state-completion-pager search)))
        (expect (search "alpha" (nshell.presentation:input-state-buffer search)) :to-be-truthy)
        (multiple-value-bind (listing back-output) (reduce-once search :ctrl-r)
          (expect :redraw :to-be back-output)
          (expect :list :to-be (nshell.presentation::completion-pager-phase (nshell.presentation::input-state-completion-pager listing)))
          (expect -1 :to-equal (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager listing)))
          (expect "echo " :to-equal (nshell.presentation:input-state-buffer listing))
          (multiple-value-bind (restored close-output) (reduce-once listing :ctrl-r)
            (expect :redraw :to-be close-output)
            (expect nil :to-be (nshell.presentation::input-state-completion-pager restored))
            (expect "echo " :to-equal (nshell.presentation:input-state-buffer restored)))))))
  (it "inserts an unmatched search query on Enter without execution"
    (:tags (quote (:fish-completion-search)))
    (let ((base (input-state :buffer "echo " :cursor-pos 5 :mode :insert
                             :completion-base-buffer "echo " :completion-base-cursor 5
                             :last-candidates (list "alpha" "beta")
                             :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1))))
      (let* ((search (nth-value 0 (reduce-once base :ctrl-s)))
             (z (nth-value 0 (reduce-once search :char #\z)))
             (zz (nth-value 0 (reduce-once z :char #\z))))
        (multiple-value-bind (accepted output) (reduce-once zz :enter)
          (expect :execute :not :to-be output)
          (expect "echo zz" :to-equal (nshell.presentation:input-state-buffer accepted)))))))
(describe "fish-completion-search enter never executes a selection"
  (it "accepts a selected list or search candidate without executing"
    (let* ((base (input-state :buffer "echo " :cursor-pos 5 :mode :insert
                              :completion-base-buffer "echo " :completion-base-cursor 5
                              :last-candidates (list "alpha" "beta")
                              :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1)))
           (selected (nth-value 0 (reduce-once base :tab)))
           (search (nth-value 0 (reduce-once base :ctrl-s))))
      (dolist (state (list selected search))
        (multiple-value-bind (accepted output) (reduce-once state :enter)
          (expect :suggest-update :to-be output)
          (expect "echo alpha " :to-equal (nshell.presentation:input-state-buffer accepted))
          (expect nil :to-be (nshell.presentation::input-state-completion-pager accepted)))))))

(describe "fish-completion-search selection"
  (it "cycles and restores a prior selection after filtering"
    (:tags (quote (:fish-completion-search)))
    (let* ((base (input-state :buffer "echo " :cursor-pos 5 :mode :insert
                              :completion-base-buffer "echo " :completion-base-cursor 5
                              :last-candidates (list "alpha" "beta")
                              :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1)))
           (first (nth-value 0 (reduce-once base :tab)))
           (second (nth-value 0 (reduce-once first :tab)))
           (search (nth-value 0 (reduce-once second :ctrl-s)))
           (filtered (nth-value 0 (reduce-once search :char #\a)))
           (back (nth-value 0 (reduce-once filtered :ctrl-r))))
      (expect (search "alpha" (nshell.presentation:input-state-buffer first)) :to-be-truthy)
      (expect (search "beta" (nshell.presentation:input-state-buffer second)) :to-be-truthy)
      (expect (nshell.presentation:input-state-buffer second) :to-equal (nshell.presentation:input-state-buffer back))
      (expect 1 :to-equal (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager back)))))
  (it "retains normal and visual mode on cancel"
    (:tags (quote (:fish-completion-search)))
    (dolist (mode (quote (:vi-command :vi-visual)))
      (let* ((base (input-state :buffer "echo " :cursor-pos 5 :mode mode :vi-visual-anchor 2
                                :completion-base-buffer "echo " :completion-base-cursor 5
                                :last-candidates (list "alpha" "beta")
                                :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1 :base-anchor 2)))
             (selected (nth-value 0 (reduce-once base :tab)))
             (restored (nth-value 0 (reduce-once selected :escape))))
        (expect mode :to-be (nshell.presentation:input-state-mode restored))
        (expect "echo " :to-equal (nshell.presentation:input-state-buffer restored))
        (expect 5 :to-equal (nshell.presentation:input-state-cursor-pos restored))
        (expect 2 :to-equal (nshell.presentation::input-state-vi-visual-anchor restored))))))

(describe "fish-completion-search priority"
  (it "opens from insert normal and visual only without a pending count"
    (:tags (quote (:fish-completion-search)))
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (dolist (mode (quote (:insert :vi-command :vi-visual)))
          (expect :complete :to-be (nth-value 1 (reduce-once (input-state :mode mode) :tab))))
        (expect :complete-search :to-be (nth-value 1 (reduce-once (input-state :mode :insert) :shift-tab)))
        (expect :none :to-be (nth-value 1 (reduce-once (input-state :mode :vi-command :vi-count 2) :tab))))))
  (it "obeys an explicit binding while the completion list is open"
    (:tags (quote (:fish-completion-search)))
    (with-repl-test-state
      (let ((nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test (quote eq)))
            (nshell.presentation::*input-dispatch-bindings* (make-hash-table :test (quote eq)))
            (base (input-state :buffer "echo " :cursor-pos 5
                               :completion-base-buffer "echo " :completion-base-cursor 5
                               :last-candidates (list "alpha" "beta")
                               :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1))))
        (setf (gethash :ctrl-r nshell.presentation::*input-dispatch-user-keys*) t
              (gethash :ctrl-r nshell.presentation::*input-dispatch-bindings*) :redraw)
        (expect :redraw :to-be (nth-value 1 (reduce-once base :ctrl-r)))))))

(describe "fish-completion-search visual single candidate"
  (it "selects the completed word in the original visual direction"
    (:tags (quote (:fish-completion-search)))
    (dolist (case (quote ((0 4 8) (6 8 4))))
      (destructuring-bind (original-anchor expected-anchor expected-cursor) case
        (with-repl-test-state
          (let* ((base (input-state :buffer "cat a end" :cursor-pos 4 :mode :vi-visual :vi-visual-anchor original-anchor))
                 (nshell.presentation::*input-state* base))
            (with-temporary-function ((quote nshell.presentation::%refresh-completion-session-state)
                                      (lambda (state)
                                        (values (nshell.presentation::copy-input-state-with state :buffer "cat alpha end" :cursor-pos 9)
                                                (list "alpha"))))
              (nshell.presentation::%process-complete-output-event)
              (expect :vi-visual :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
              (expect expected-anchor :to-equal (nshell.presentation::input-state-vi-visual-anchor nshell.presentation::*input-state*))
              (expect expected-cursor :to-equal (nshell.presentation:input-state-cursor-pos nshell.presentation::*input-state*)))))))))

(describe "fish-completion-search Ctrl-R"
  (it "returns from zero results to the list before opening history"
    (:tags (quote (:fish-completion-search)))
    (with-repl-test-state
      (let* ((base (input-state :buffer "echo " :cursor-pos 5
                                :completion-base-buffer "echo " :completion-base-cursor 5
                                :last-candidates (list "alpha" "beta")
                                :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1)))
             (search (nth-value 0 (reduce-once base :ctrl-s)))
             (empty (nth-value 0 (reduce-once search :char #\z)))
             (list-state (nth-value 0 (reduce-once empty :ctrl-r)))
             (edit-state (nth-value 0 (reduce-once list-state :ctrl-r))))
        (expect :list :to-be (nshell.presentation::completion-pager-phase (nshell.presentation::input-state-completion-pager list-state)))
        (expect "echo " :to-equal (nshell.presentation:input-state-buffer list-state))
        (expect nil :to-be (nshell.presentation::input-state-completion-pager edit-state))
        (expect :search-start :to-be (nth-value 1 (reduce-once edit-state :ctrl-r)))))))

(describe "fish-completion-search query and restoration"
  (it "filters names and descriptions with pasted case-insensitive subsequences and restores them on deletion"
    (:tags (quote (:fish-completion-search)))
    (let* ((first (nshell.domain.completion:make-candidate "alpha" :description "Print Information"))
           (second (nshell.domain.completion:make-candidate "pilot" :description "Other"))
           (base (input-state :buffer "echo " :cursor-pos 5 :mode :insert
                              :completion-base-buffer "echo " :completion-base-cursor 5
                              :last-candidates (list first second)
                              :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1)))
           (search (nth-value 0 (reduce-once base :ctrl-s)))
           (filtered (nth-value 0 (reduce-once search :paste nil nil (list :text "PIN"))))
           (remaining (nshell.presentation::completion-pager-filtered-candidates filtered))
           (shortened (nth-value 0 (reduce-once filtered :backspace))))
      (expect (list first) :to-equal remaining)
      (expect "PIN" :to-equal (nshell.presentation::completion-pager-query (nshell.presentation::input-state-completion-pager filtered)))
      (expect (list first second) :to-equal (nshell.presentation::completion-pager-filtered-candidates shortened))))
  (it "restores selection, scroll, line, cursor and visual direction after a search"
    (:tags (quote (:fish-completion-search)))
    (dolist (mode (quote (:insert :vi-command :vi-visual)))
      (let* ((base (input-state :buffer "cat " :cursor-pos 4 :mode mode
                                :vi-visual-anchor (and (eq mode :vi-visual) 0)
                                :completion-base-buffer "cat " :completion-base-cursor 4
                                :last-candidates (loop for i below 30 collect (format nil "file~2,'0d" i))
                                :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1 :scroll 3 :base-anchor (and (eq mode :vi-visual) 0))))
             (selected (nth-value 0 (reduce-once base :shift-tab)))
             (search (nth-value 0 (reduce-once selected :ctrl-s)))
             (filtered (nth-value 0 (reduce-once search :char #\0)))
             (back (nth-value 0 (reduce-once filtered :ctrl-r)))
             (closed (nth-value 0 (reduce-once back :ctrl-r))))
        (expect 29 :to-equal (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager back)))
        (expect 3 :to-equal (nshell.presentation::completion-pager-scroll (nshell.presentation::input-state-completion-pager back)))
        (expect (nshell.presentation:input-state-buffer selected) :to-equal (nshell.presentation:input-state-buffer back))
        (expect (nshell.presentation:input-state-cursor-pos selected) :to-equal (nshell.presentation:input-state-cursor-pos back))
        (expect (nshell.presentation::input-state-vi-visual-anchor selected) :to-equal (nshell.presentation::input-state-vi-visual-anchor back))
        (expect mode :to-be (nshell.presentation:input-state-mode closed))
        (expect "cat " :to-equal (nshell.presentation:input-state-buffer closed))
        (expect (and (eq mode :vi-visual) 0) :to-equal (nshell.presentation::input-state-vi-visual-anchor closed))))))

(describe "fish-completion-search direct reverse completion"
  (it "opens search from insert and returns to the unselected list without regenerating"
    (:tags (quote (:fish-completion-search)))
    (with-repl-test-state
      (let ((nshell.presentation::*input-state* (input-state :buffer "cat a" :cursor-pos 5 :mode :insert))
            (calls 0))
        (with-temporary-functions
            (((quote nshell.presentation::%refresh-completion-session-state)
              (lambda (state) (incf calls) (values state (list "alpha" "alpine"))))
             ((quote nshell.presentation::%completion-pager-row-budget) (lambda () 2))
             ((quote nshell.presentation::terminal-width) (lambda () 80)))
          (expect :complete-search :to-be (nth-value 1 (reduce-once nshell.presentation::*input-state* :shift-tab)))
          (let ((nshell.presentation::*completion-start-search-p* t))
            (nshell.presentation::%process-complete-output-event))
          (let* ((search nshell.presentation::*input-state*)
                 (listing (nth-value 0 (reduce-once search :ctrl-r)))
                 (closed (nth-value 0 (reduce-once listing :ctrl-r))))
            (expect :search :to-be (nshell.presentation::completion-pager-phase (nshell.presentation::input-state-completion-pager search)))
            (expect :list :to-be (nshell.presentation::completion-pager-phase (nshell.presentation::input-state-completion-pager listing)))
            (expect -1 :to-equal (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager listing)))
            (expect "cat a" :to-equal (nshell.presentation:input-state-buffer closed))
            (expect 1 :to-equal calls)))))))

(describe "fish-completion-search visual word boundary"
  (it "does not select a separating space after a completed file"
    (:tags (quote (:fish-completion-search)))
    (let ((base (input-state :buffer "cat a" :cursor-pos 4 :mode :vi-visual :vi-visual-anchor 0
                             :completion-base-buffer "cat a" :completion-base-cursor 4
                             :last-candidates (list "alpha")
                             :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1 :base-anchor 0))))
      (with-temporary-function ((quote nshell.presentation::apply-completion)
                                (lambda (&rest args) (declare (ignore args)) (values "cat alpha " 10)))
        (let ((selected (nth-value 0 (reduce-once base :tab))))
          (expect "cat alpha " :to-equal (nshell.presentation:input-state-buffer selected))
          (expect 4 :to-equal (nshell.presentation::input-state-vi-visual-anchor selected))
          (expect 8 :to-equal (nshell.presentation:input-state-cursor-pos selected))))))
  (it "keeps printable pasted characters after rejected controls at the query limit"
    (:tags (quote (:fish-completion-search)))
    (let* ((limit nshell.presentation::+max-input-buffer-size+)
           (query (make-string (1- limit) :initial-element #\a))
           (base (input-state :buffer "" :cursor-pos 0 :mode :insert
                              :completion-base-buffer "" :completion-base-cursor 0
                              :last-candidates nil
                              :completion-pager (nshell.presentation::make-completion-pager :tab :phase :search :query query :index -1)))
           (pasted (nth-value 0 (reduce-once base :paste nil nil (list :text (format nil "~cZ" (code-char 1))))))
           (result (nshell.presentation::completion-pager-query (nshell.presentation::input-state-completion-pager pasted))))
      (expect limit :to-equal (length result))
      (expect #\Z :to-be (char result (1- limit))))))
(describe "fish-completion-search forward visual prefix"
  (it "cancels to the inclusive end of the extended prefix"
    (dolist (key (list :ctrl-r :escape))
      (with-repl-test-state
        (let ((nshell.presentation::*input-state*
                (input-state :buffer "cat a" :cursor-pos 4 :mode :vi-visual :vi-visual-anchor 0)))
          (with-temporary-functions
              (((quote nshell.presentation::%refresh-completion-session-state)
                (lambda (state)
                  (values (nshell.presentation::copy-input-state-with state :buffer "cat alp" :cursor-pos 7)
                          (list "alpha" "alpine"))))
               ((quote nshell.presentation::%completion-pager-row-budget) (lambda () 10))
               ((quote nshell.presentation::terminal-width) (lambda () 80)))
            (nshell.presentation::%process-complete-output-event)
            (let ((restored (nth-value 0 (reduce-once nshell.presentation::*input-state* key))))
              (expect "cat alp" :to-equal (nshell.presentation:input-state-buffer restored))
              (expect 6 :to-equal (nshell.presentation:input-state-cursor-pos restored))
              (expect 0 :to-equal (nshell.presentation::input-state-vi-visual-anchor restored)))))))))
(describe "fish-completion-search backward visual prefix"
  (it "cancels to a selection that covers the extended prefix"
    (dolist (keys (list (list :ctrl-r) (list :escape)
                        (list :ctrl-s :ctrl-r :ctrl-r) (list :ctrl-s :escape)))
      (with-repl-test-state
        (let ((nshell.presentation::*input-state*
                (input-state :buffer "cat al zz" :cursor-pos 4 :mode :vi-visual :vi-visual-anchor 5)))
          (with-temporary-functions
              (((quote nshell.presentation::%refresh-completion-session-state)
                (lambda (state)
                  (values (nshell.presentation::copy-input-state-with state :buffer "cat alp zz" :cursor-pos 7)
                          (list "alpha" "alpine"))))
               ((quote nshell.presentation::%completion-pager-row-budget) (lambda () 10))
               ((quote nshell.presentation::terminal-width) (lambda () 80)))
            (nshell.presentation::%process-complete-output-event)
            (let ((restored nshell.presentation::*input-state*))
              (dolist (key keys)
                (setf restored (nth-value 0 (reduce-once restored key))))
              (expect "cat alp zz" :to-equal (nshell.presentation:input-state-buffer restored))
              (expect 4 :to-equal (nshell.presentation:input-state-cursor-pos restored))
              (expect 6 :to-equal (nshell.presentation::input-state-vi-visual-anchor restored))
              (expect "cat  zz" :to-equal
                      (nshell.presentation:input-state-buffer
                       (nth-value 0 (reduce-once restored :char #\d)))))))))))
(describe "fish-completion-search selected editing"
  (it "keeps the selected candidate when typing or pasting"
    (let* ((base (input-state :buffer "echo " :cursor-pos 5 :mode :insert
                              :completion-base-buffer "echo " :completion-base-cursor 5
                              :last-candidates (list "alpha" "beta")
                              :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1)))
           (selected (nth-value 0 (reduce-once (nth-value 0 (reduce-once base :tab)) :tab)))
           (before (nshell.presentation:input-state-buffer selected))
           (typed (nth-value 0 (reduce-once selected :char #\x)))
           (pasted (nth-value 0 (reduce-once selected :paste nil nil (list :text "xyz")))))
      (expect (concatenate (quote string) before "x") :to-equal (nshell.presentation:input-state-buffer typed))
      (expect (concatenate (quote string) before "xyz") :to-equal (nshell.presentation:input-state-buffer pasted))))
  (it "edits the selected candidate on Backspace, Ctrl-W and Ctrl-U"
    (let* ((base (input-state :buffer "echo " :cursor-pos 5 :mode :insert
                              :completion-base-buffer "echo " :completion-base-cursor 5
                              :last-candidates (list "alpha" "beta")
                              :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1)))
           (selected (nth-value 0 (reduce-once (nth-value 0 (reduce-once base :tab)) :tab)))
           (before (nshell.presentation:input-state-buffer selected))
           (deleted (nth-value 0 (reduce-once selected :backspace)))
           (word (nth-value 0 (reduce-once selected :ctrl-w)))
           (line (nth-value 0 (reduce-once selected :ctrl-u))))
      (expect (subseq before 0 (1- (length before))) :to-equal (nshell.presentation:input-state-buffer deleted))
      (expect "echo " :to-equal (nshell.presentation:input-state-buffer word))
      (expect "" :to-equal (nshell.presentation:input-state-buffer line)))))

(defun %fish-arrow-list (names &key (buffer "cat ") (cursor (length buffer))
                                 (mode :insert) anchor)
  (input-state :buffer buffer :cursor-pos cursor :mode mode :vi-visual-anchor anchor
               :completion-base-buffer buffer :completion-base-cursor cursor
               :last-candidates names
               :completion-pager (nshell.presentation::make-completion-pager :tab :phase :list :query "" :index -1 :base-anchor anchor)))

(defun %fish-arrow-names (count &optional (suffix ""))
  (loop for index below count
        for letter = (code-char (+ (char-code #\a) index))
        collect (format nil "~a~a~d~a" letter letter (1+ index) suffix)))

(defun %fish-arrow-keys (state &rest keys)
  (with-fixed-terminal-size (24 80)
    (dolist (key keys state)
      (setf state (if (characterp key)
                      (reduce-once-state state :char key)
                      (reduce-once-state state key))))))

(describe "incremental Tab search"
  (it "filters on the first character, cycles and commits without executing"
    (let* ((base (%fish-arrow-list '("alpha" "git-checkout-main" "git-commit" "gamma")))
           (found (%fish-arrow-keys base #\g #\c #\m))
           (next (%fish-arrow-keys found :tab)))
      (expect (nshell.presentation::completion-pager-filtered-candidates found)
              :to-equal '("git-checkout-main" "git-commit"))
      (expect (nshell.presentation:input-state-buffer found) :to-equal "cat git-checkout-main ")
      (expect (nshell.presentation:input-state-buffer (%fish-arrow-keys found :escape))
              :to-equal "cat ")
      (multiple-value-bind (accepted output) (reduce-once next :enter)
        (expect output :to-be :suggest-update)
        (expect (nshell.presentation:input-state-buffer accepted) :to-equal "cat git-commit "))))
  (it "matches pasted terms across name and description in either order"
    (let* ((item (nshell.domain.completion:make-candidate "checkout" :description "Switch branch"))
           (base (%fish-arrow-list (list "status" item)))
           (found (reduce-once base :paste nil nil (list :text "brch ckt"))))
      (expect (nshell.presentation::completion-pager-filtered-candidates found)
              :to-equal (list item))
      (expect (nshell.presentation:input-state-buffer (%fish-arrow-keys found :ctrl-r))
              :to-equal "cat "))))

(defun %fish-arrow-index (state)
  (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager state)))

(defun %fish-arrow-walk (names key presses)
  "The selected index after each of PRESSES presses of KEY."
  (let ((state (%fish-arrow-list names)))
    (loop repeat presses
          do (setf state (%fish-arrow-keys state key))
          collect (%fish-arrow-index state))))

(defun %fish-arrow-line (state)
  (list (nshell.presentation:input-state-buffer state)
        (nshell.presentation:input-state-cursor-pos state)))

(describe "fish-completion-search vertical arrows"
  (it "moves one candidate at a time in a single row of 4, 6 or 7"
    (:tags (quote (:fish-completion-search)))
    (dolist (count '(4 6 7))
      (let ((names (%fish-arrow-names count))
            (forward (loop for index below count collect index)))
        (expect (append forward (list 0 1))
                :to-equal (%fish-arrow-walk names :down (+ count 2)))
        (expect (append (reverse forward) (list -1 (1- count)))
                :to-equal (%fish-arrow-walk names :up (+ count 2))))))
  (it "continues in the next column past the edge of two full rows"
    (:tags (quote (:fish-completion-search)))
    (let ((names (%fish-arrow-names 10 "xxxxxxxxxx")))
      (expect '(0 5 1 6 2 7 3 8 4 9 0)
              :to-equal (%fish-arrow-walk names :down 11))
      (expect '(9 4 8 3 7 2 6 1 5 0 -1 9)
              :to-equal (%fish-arrow-walk names :up 12))))
  (it "reaches every candidate when the last row is short"
    (:tags (quote (:fish-completion-search)))
    (let ((names (%fish-arrow-names 8 "xxxxxxxxxxx")))
      (expect '(0 5 1 6 2 7 3 4 0) :to-equal (%fish-arrow-walk names :down 9))
      (expect '(4 3 7 2 6 1 5 0 -1) :to-equal (%fish-arrow-walk names :up 9))))
  (it "restores the line when Up leaves the first candidate"
    (:tags (quote (:fish-completion-search)))
    (let ((start (%fish-arrow-list (%fish-arrow-names 4))))
      (expect "aa1" :to-equal
              (string-trim " " (subseq (nshell.presentation:input-state-buffer
                                        (%fish-arrow-keys start :down))
                                       4)))
      (expect '("cat " 4) :to-equal
              (%fish-arrow-line (%fish-arrow-keys start :down :up))))))

(describe "fish-completion-search horizontal arrows without a selection"
  (it "moves only the cursor and keeps the list"
    (:tags (quote (:fish-completion-search)))
    (let ((start (%fish-arrow-list (%fish-arrow-names 4))))
      (loop for (keys cursor) in '(((:left) 3) ((:left :left) 2) ((:right) 4)
                                   ((:left :right :right) 4))
            for moved = (apply #'%fish-arrow-keys start keys)
            do (expect (list "cat " cursor) :to-equal (%fish-arrow-line moved))
               (expect -1 :to-equal (%fish-arrow-index moved)))))
  (it "edits and closes at the moved cursor"
    (:tags (quote (:fish-completion-search)))
    (let ((moved (%fish-arrow-keys (%fish-arrow-list (%fish-arrow-names 4)) :left :left)))
      (expect '("cazt " 3) :to-equal (%fish-arrow-line (%fish-arrow-keys moved #\z)))
      (expect '("ct " 1) :to-equal (%fish-arrow-line (%fish-arrow-keys moved :backspace)))
      (dolist (keys '((:escape) (:ctrl-r) (:down :escape) (:down :up) (:ctrl-s :escape)))
        (expect '("cat " 2) :to-equal
                (%fish-arrow-line (apply #'%fish-arrow-keys moved keys))))))
  (it "still completes where the list was opened"
    (:tags (quote (:fish-completion-search)))
    (let ((start (%fish-arrow-list (%fish-arrow-names 4))))
      (expect (%fish-arrow-line (%fish-arrow-keys start :down))
              :to-equal (%fish-arrow-line (%fish-arrow-keys start :left :down)))))
  (it "moves the selection sideways once there is one"
    (:tags (quote (:fish-completion-search)))
    (let ((selected (%fish-arrow-keys (%fish-arrow-list (%fish-arrow-names 4)) :down)))
      (expect 1 :to-equal (%fish-arrow-index (%fish-arrow-keys selected :right)))
      (expect 3 :to-equal (%fish-arrow-index (%fish-arrow-keys selected :left)))))
  (it "keeps the mode and the selection start in normal and visual mode"
    (:tags (quote (:fish-completion-search)))
    (loop for (mode anchor) in '((:vi-command nil) (:vi-visual 6))
          for start = (%fish-arrow-list (%fish-arrow-names 4)
                                        :buffer "cat  foo" :cursor 4 :mode mode :anchor anchor)
          do (loop for (keys cursor) in '(((:left :left) 2) ((:left :left :right :right :right) 5))
                   for moved = (apply #'%fish-arrow-keys start keys)
                   do (expect (list "cat  foo" cursor) :to-equal (%fish-arrow-line moved))
                      (expect mode :to-be (nshell.presentation:input-state-mode moved))
                      (expect anchor :to-equal
                              (nshell.presentation::input-state-vi-visual-anchor moved))
                      (expect -1 :to-equal (%fish-arrow-index moved))))))

(describe "fish-completion-search arrows while filtering"
  (it "returns the focus to the line when Up leaves the first match"
    (:tags (quote (:fish-completion-search)))
    (let ((left (%fish-arrow-keys (%fish-arrow-list (%fish-arrow-names 4))
                                  :ctrl-s #\a :up)))
      (expect -1 :to-equal (%fish-arrow-index left))
      (expect '("cat " 4) :to-equal (%fish-arrow-line left))
      (expect '("cat " 3) :to-equal (%fish-arrow-line (%fish-arrow-keys left :left)))
      (expect '("cat z" 5) :to-equal (%fish-arrow-line (%fish-arrow-keys left #\z)))
      (expect '("cat" 3) :to-equal (%fish-arrow-line (%fish-arrow-keys left :backspace)))
      (expect 0 :to-equal (%fish-arrow-index (%fish-arrow-keys left :down)))
      (multiple-value-bind (closed output) (reduce-once left :enter)
        (expect :execute :not :to-be output)
        (expect '("cat " 4) :to-equal (%fish-arrow-line closed))
        (expect nil :to-be (nshell.presentation::input-state-completion-pager closed)))))
  (it "forgets cursor moves made while filtering when Ctrl-R returns to the list"
    (:tags (quote (:fish-completion-search)))
    (loop for (before cursor line) in '((() 4 ("cat z" 5)) ((:left) 3 ("catz " 4)))
          for start = (apply #'%fish-arrow-keys
                             (%fish-arrow-list (%fish-arrow-names 4)) before)
          for back = (%fish-arrow-keys start :ctrl-s :up :left :left :ctrl-r)
          do (expect (list "cat " cursor) :to-equal (%fish-arrow-line back))
             (expect line :to-equal (%fish-arrow-line (%fish-arrow-keys back #\z)))
             (expect (list "cat " cursor)
                     :to-equal (%fish-arrow-line (%fish-arrow-keys back :escape)))))
  (it "ignores every arrow when nothing matches"
    (:tags (quote (:fish-completion-search)))
    (let ((none (%fish-arrow-keys (%fish-arrow-list (%fish-arrow-names 4)) :ctrl-s #\q)))
      (dolist (key '(:up :down :left :right))
        (let ((after (%fish-arrow-keys none key)))
          (expect -1 :to-equal (%fish-arrow-index after))
          (expect '("cat " 4) :to-equal (%fish-arrow-line after)))))))

(describe "completion-list-editing-keys"
  (flet ((open-list (&rest initargs)
           (apply #'input-state
                  (append initargs
                          (list :buffer "cat al" :cursor-pos 6
                                :completion-base-buffer "cat al" :completion-base-cursor 6
                                :last-candidates (list "alpha.txt" "alpine.txt")
                                :completion-pager
                                (nshell.presentation::make-completion-pager
                                 :tab :phase :list :query "" :index -1)))))
         (press (state &rest keys)
           (dolist (key keys state)
             (setf state (nth-value 0 (if (characterp key)
                                          (reduce-once state :char key)
                                          (reduce-once state key))))))
         (summary (state)
           (list (nshell.presentation:input-state-buffer state)
                 (nshell.presentation:input-state-cursor-pos state)
                 (not (null (nshell.presentation::input-state-completion-pager state))))))
    (it "closes the list and runs an editing key on the chosen candidate"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (loop for (keys expected)
                  in '(((:tab :home) ("cat alpha.txt " 0 nil))
                       ((:tab :home #\x) ("xcat alpha.txt " 1 nil))
                       ((:tab :ctrl-d) ("cat alpha.txt " 14 nil))
                       ((:tab :delete) ("cat alpha.txt " 14 nil))
                       ((:tab :ctrl-y) ("cat alpha.txt " 14 nil))
                       ((:tab :alt-f) ("cat alpha.txt " 14 nil))
                       ((:tab :ctrl-n) ("cat alpha.txt " 14 nil))
                       ((:home) ("cat al" 0 nil))
                       ((:ctrl-n) ("cat al" 6 nil)))
                do (expect expected :to-equal
                           (summary (apply #'press (open-list) keys)))))))
    (it "yanks after the chosen candidate"
      (with-repl-test-state
        (expect '("cat alpha.txt zz" 16 nil) :to-equal
                (summary (press (open-list :kill-ring (list "zz")) :tab :ctrl-y)))))
    (it "asks for a redraw when the key itself has nothing to do"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (dolist (key '(:ctrl-n :ctrl-y))
            (expect :redraw :to-be
                    (nth-value 1 (reduce-once (press (open-list) :tab) key)))))))
    (it "moves the choice with Ctrl-F"
      (with-repl-test-state
        (expect '("cat alpine.txt " 15 t) :to-equal
                (summary (press (open-list) :tab :ctrl-f)))))
    (it "keeps the list open for a key that insert mode leaves unassigned"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (dolist (key '(:ctrl-a :ctrl-e :ctrl-b :ctrl-t :ctrl-p :page-up :page-down))
            (expect '("cat alpha.txt " 14 t) :to-equal
                    (summary (press (open-list) :tab key)))
            (expect '("cat al" 6 t) :to-equal
                    (summary (press (open-list) key)))))))
    (it "closes a search with Ctrl-D and Ctrl-N and keeps it for the other keys"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (dolist (key '(:ctrl-d :ctrl-n))
            (expect '("cat alpha.txt " 14 nil) :to-equal
                    (summary (press (open-list) :ctrl-s #\p key))))
          (dolist (key '(:delete :ctrl-y :alt-f))
            (expect '("cat alpha.txt " 14 t) :to-equal
                    (summary (press (open-list) :ctrl-s #\p key)))))))
    (it "keeps the choice for Ctrl-F and Ctrl-N in normal mode"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (dolist (key '(:ctrl-f :ctrl-n))
            (let ((chosen (press (open-list :mode :vi-command) :tab)))
              (expect (summary chosen) :to-equal (summary (press chosen key))))))))
    (it "keeps the list open for a key that normal and visual mode leave unassigned"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (loop for (mode . keys)
                  in '((:vi-command :unknown :ctrl-t :ctrl-b :ctrl-e :shift-up :ctrl-a :ctrl-x
                        :ctrl-p :page-up :page-down)
                       (:vi-visual :unknown :ctrl-t :ctrl-b :ctrl-a :ctrl-x
                        :ctrl-f :ctrl-n :ctrl-p :page-up :page-down :delete))
                for chosen = (press (open-list :mode mode :vi-visual-anchor 4) :tab)
                do (expect (third (summary chosen)) :to-be-truthy)
                   (dolist (key keys)
                     (expect (list key (summary chosen)) :to-equal
                             (list key (summary (press chosen key)))))))))
    (it "closes the list in normal and visual mode for a key that fish binds"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (loop for (mode . keys)
                  in '((:vi-command :home :end :delete :ctrl-d :ctrl-y :ctrl-k :ctrl-left
                        :ctrl-right :alt-f :alt-b :alt-d)
                       (:vi-visual :home :end :ctrl-d :alt-f))
                for chosen = (press (open-list :mode mode :vi-visual-anchor 4) :tab)
                do (dolist (key keys)
                     (expect (list key nil) :to-equal
                             (list key (third (summary (press chosen key))))))))))
    (it "closes the list and changes the number under the cursor in normal mode"
      (with-repl-test-state
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (loop for (key line) in '((:ctrl-a "cat 8") (:ctrl-x "cat 6"))
                do (expect (list line 4 nil) :to-equal
                           (summary (press (open-list :mode :vi-command
                                                      :buffer "cat 7" :cursor-pos 4
                                                      :completion-base-buffer "cat 7"
                                                      :completion-base-cursor 4)
                                           key)))))))))
