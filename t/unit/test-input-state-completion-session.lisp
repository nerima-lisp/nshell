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
                  :buffer "git status"
                  :cursor-pos 10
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
                  :completion-pager (list :query "b" :index 1))))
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
                  :completion-pager (list :query "" :index 0))))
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
                  :completion-pager (list :query "" :index 0))))
      (multiple-value-bind (new-state output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :down))
        (expect 1 :to-equal
                (getf (nshell.presentation::input-state-completion-pager new-state)
                      :index))
        (expect "echo " :to-equal
                (nshell.presentation:input-state-buffer new-state))
        (expect :redraw :to-be output))))
  ;; Retained: pins 2-column motion at width 10 (0 to 2, clamp 4); terminal width is not generated.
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
                  :completion-pager (list :query "" :index 0))))
      (with-fixed-terminal-size (24 10)
        (multiple-value-bind (down-state down-output)
            (nshell.presentation:reduce-input-state
             state
             (input-key-event :down))
          (expect 2 :to-equal
                  (getf (nshell.presentation::input-state-completion-pager down-state)
                        :index))
          (expect :redraw :to-be down-output)
          (multiple-value-bind (up-state up-output)
              (nshell.presentation:reduce-input-state
               down-state
               (input-key-event :up))
            (expect 0 :to-equal
                    (getf (nshell.presentation::input-state-completion-pager up-state)
                          :index))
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
                 :completion-pager (list :query "" :index 4))))
          (multiple-value-bind (new-state output)
              (nshell.presentation:reduce-input-state
               partial-row-state
               (input-key-event :down))
            (expect 4 :to-equal
                    (getf (nshell.presentation::input-state-completion-pager new-state)
                          :index))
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
                                 :completion-pager (list :query query :index 1))))
        (multiple-value-bind (next output) (reduce-once state :char character)
          (and (eq output :redraw)
               (string= buffer (nshell.presentation:input-state-buffer next))
               (= cursor (nshell.presentation:input-state-cursor-pos next))
               (string= (concatenate (quote string) query (string character))
                        (getf (nshell.presentation::input-state-completion-pager next) :query))
               (= 0 (getf (nshell.presentation::input-state-completion-pager next) :index)))))))

  ;; Retained: query "" is outside gen-shell-word (min-length 1); the pager's first char.
  (it "completion-pager-reducer-character-filters-without-editing-input"
    (let ((state (input-state
                  :buffer "echo "
                  :cursor-pos 5
                  :completion-base-buffer "echo "
                  :completion-base-cursor 5
                  :last-candidates '("alpha" "beta")
                  :completion-pager (list :query "" :index 0))))
      (multiple-value-bind (new-state output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :char #\b))
        (expect "b" :to-equal
                (getf (nshell.presentation::input-state-completion-pager new-state)
                      :query))
        (expect "echo " :to-equal
                (nshell.presentation:input-state-buffer new-state))
        (expect :redraw :to-be output)))))
