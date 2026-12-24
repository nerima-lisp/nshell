(in-package #:nshell/test)

(describe "input-state-tests"
  ;; Property: Cancelling a search restores its saved buffer and cursor.
  (it "pbt-search-cancel-restores-saved-input"
    (check-property (:trials 50)
        ((left (gen-prompt-text :max-length 12))
         (right (gen-prompt-text :max-length 12))
         (selected (gen-prompt-text :max-length 24)))
      (let* ((original (concatenate (quote string) left right))
             (state (history-search-state :buffer selected :query "query"
                                          :original-buffer original
                                          :original-cursor (length left))))
        (multiple-value-bind (restored output) (reduce-once state :ctrl-g)
          (and (eq :suggest-update output)
               (eq :insert (nshell.presentation:input-state-mode restored))
               (string= original (nshell.presentation:input-state-buffer restored))
               (= (length left) (nshell.presentation:input-state-cursor-pos restored)))))))
  (it "fish-history-vi-key-priority"
    (:tags (quote (:fish-history)))
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t)
            (nshell.presentation::*fzf-available-p* t)
            (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test (quote eq))))
        (dolist (key (quote (:ctrl-a :ctrl-e :ctrl-b :ctrl-t :ctrl-underscore :ctrl-g)))
          (multiple-value-bind (state output) (reduce-once (input-state :buffer "abc" :cursor-pos 1) key)
            (expect :none :to-be output)
            (expect "abc" :to-equal (nshell.presentation:input-state-buffer state))
            (expect 1 :to-equal (nshell.presentation:input-state-cursor-pos state))))
        (expect :edit-command :to-be (nth-value 1 (reduce-once (input-state :buffer "abc" :mode :vi-command) :ctrl-underscore)))
        (let ((normal (input-state :buffer "abc" :mode :vi-command)))
          (setf (gethash :ctrl-r nshell.presentation::*input-dispatch-user-keys*) t)
          (let ((nshell.presentation::*input-dispatch-bindings* (make-hash-table :test (quote eq))))
            (setf (gethash :ctrl-r nshell.presentation::*input-dispatch-bindings*) :redraw)
            (expect :redraw :to-be (nth-value 1 (reduce-once normal :ctrl-r))))))))
  (it "fish-history-accept-without-execution"
    (:tags (quote (:fish-history)))
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (dolist (mode (quote (:insert :vi-command)))
          (let ((original (input-state :buffer "draft" :cursor-pos 2 :mode mode)))
            (multiple-value-bind (search start-output) (reduce-once original :ctrl-r)
              (expect :search-start :to-be start-output)
              (let ((selected (nshell.presentation:apply-history-search-results-to-input-state search (list "echo chosen"))))
                (multiple-value-bind (accepted output) (reduce-once selected :enter)
                  (expect :suggest-update :to-be output)
                  (expect :insert :to-be (nshell.presentation:input-state-mode accepted))
                  (expect "echo chosen" :to-equal (nshell.presentation:input-state-buffer accepted))
                  (expect 11 :to-equal (nshell.presentation:input-state-cursor-pos accepted))
                  (expect :execute :to-be (nth-value 1 (reduce-once accepted :enter)))))
              (dolist (event (quote (:escape :enter)))
                (let ((empty (nshell.presentation:apply-history-search-results-to-input-state search nil)))
                  (multiple-value-bind (restored output) (reduce-once empty event)
                    (expect :suggest-update :to-be output)
                    (expect mode :to-be (nshell.presentation:input-state-mode restored))
                    (expect "draft" :to-equal (nshell.presentation:input-state-buffer restored))
                    (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos restored)))))))))))

  ;; Property: Accepting a selected result keeps its text for editing.
  (it "pbt-search-accept-preserves-selection"
    (check-property (:trials 50)
        ((selected (gen-shell-word :min-length 1 :max-length 16))
         (original (gen-prompt-text :max-length 12)))
      (let ((state (history-search-state :buffer selected :query "q"
                                         :original-buffer original :index 1)))
        (every (lambda (case)
                 (multiple-value-bind (accepted output) (reduce-once state (first case))
                   (and (eq (second case) output)
                        (eq :insert (nshell.presentation:input-state-mode accepted))
                        (string= selected (nshell.presentation:input-state-buffer accepted))
                        (= (length selected)
                           (nshell.presentation:input-state-cursor-pos accepted)))))
               (quote ((:enter :suggest-update)))))))

  ;; Measured on fish 4.9.3: the arrows and Ctrl-F never close the search.
  (it "input-state-history-search-arrows-move-the-selection"
    (let ((matches '("echo third three" "echo second two" "echo first one")))
      (loop for (key index buffer) in '((:right 2 "echo first one")
                                        (:ctrl-f 2 "echo first one")
                                        (:down 2 "echo first one")
                                        (:left 0 "echo third three")
                                        (:up 0 "echo third three"))
            do (multiple-value-bind (moved output)
                   (reduce-once (history-search-state :buffer "echo second two"
                                                      :query "ec"
                                                      :original-buffer "" :index 1)
                                key)
                 (expect :search-update :to-be output)
                 (let ((applied (nshell.presentation:apply-history-search-results-to-input-state
                                 moved matches)))
                   (expect :search :to-be (nshell.presentation:input-state-mode applied))
                   (expect "ec" :to-equal (nshell.presentation:input-state-search-query applied))
                   (expect index :to-be (nshell.presentation:input-state-search-index applied))
                   (expect buffer :to-equal (nshell.presentation:input-state-buffer applied)))))))

  ;; Property: Ctrl-C clears arbitrary input in both insert and search modes.
  (it "pbt-ctrl-c-clears-input-in-insert-and-search"
    (check-property (:trials 50)
        ((buffer (gen-prompt-text :max-length 24))
         (query (gen-prompt-text :min-length 1 :max-length 12)))
      (let ((states (list (input-state :buffer buffer :cursor-pos (length buffer))
                          (history-search-state :buffer buffer :query query
                                                :original-buffer buffer))))
        (every (lambda (state)
                 (multiple-value-bind (next output) (reduce-once state :ctrl-c)
                   (and (eq :redraw output)
                        (eq :insert (nshell.presentation:input-state-mode next))
                        (string= "" (nshell.presentation:input-state-buffer next))
                        (= 0 (nshell.presentation:input-state-cursor-pos next)))))
               states))))

  ;; Retained: ctrl-g cancel pins clearing search-query/original/index; gen sets no search fields.
  (it "input-state-history-search-escape-restores-original-buffer"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query "status"
                  :original-buffer "git"
                  :index 0)))
      (with-reduced-input-state (restored output) (reduce-once state :ctrl-g)
        (expect "git" :to-equal (nshell.presentation:input-state-buffer restored))
        (expect 3 :to-equal (nshell.presentation:input-state-cursor-pos restored))
        (is-search-session-cleared restored)
        (expect :suggest-update :to-be output))))

  ;; Retained: the interior original-cursor 4 case pins ctrl-g restore; gen sets no search fields.
  (it "input-state-history-search-escape-restores-original-cursor-position"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query "status"
                  :original-buffer "git status"
                  :original-cursor 4
                  :index 0)))
      (with-reduced-input-state (restored output) (reduce-once state :ctrl-g)
        (expect "git status" :to-equal (nshell.presentation:input-state-buffer restored))
        (expect 4 :to-equal (nshell.presentation:input-state-cursor-pos restored))
        (is-search-session-cleared restored)
        (expect :suggest-update :to-be output))))

  ;; Retained: needs an empty query plus completion-index/base/candidates; gen resets completion.
  (it "input-state-history-search-backspace-empty-query-restores-original-buffer"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query ""
                  :original-buffer "git"
                  :index 2
                  :completion-index 0
                  :completion-base-buffer "gi"
                  :completion-base-cursor 2
                  :last-candidates '("git" "grep")
                  :suggestion " --short")))
      (with-reduced-input-state (restored output) (reduce-once state :backspace)
        (expect "git" :to-equal (nshell.presentation:input-state-buffer restored))
        (expect 3 :to-equal (nshell.presentation:input-state-cursor-pos restored))
        (is-search-session-with-completion-cleared restored)
        (expect :suggest-update :to-be output))))

  ;; Retained: :enter on fixed "git status" pins the :suggest-update output and session clear; input fixed.
  (it "input-state-history-search-enter-accepts-selected-buffer"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query "status"
                  :original-buffer ""
                  :index 0)))
      (with-reduced-input-state (finished output) (reduce-once state :enter)
        (expect "git status" :to-equal (nshell.presentation:input-state-buffer finished))
        (is-search-session-cleared finished)
        (expect :suggest-update :to-be output))))

  ;; Retained: the fixed matches list pins ctrl-r moving to "git log" before :enter accepts it.
  (it "input-state-history-search-enter-accepts-navigated-selection-not-the-first-match"
    "Enter after moving the selection with Ctrl-R accepts the currently selected match, not the newest one."
    (let* ((state (history-search-state
                   :query "git"
                   :original-buffer "g"
                   :index 0))
           (matches '("git status" "git log" "git commit"))
           (selected (nshell.presentation:apply-history-search-results-to-input-state
                      state matches)))
      (expect "git status" :to-equal (nshell.presentation:input-state-buffer selected))
      (with-reduced-input-state (moved) (reduce-once selected :ctrl-r)
        (let ((applied (nshell.presentation:apply-history-search-results-to-input-state
                        moved matches)))
          (expect "git log" :to-equal (nshell.presentation:input-state-buffer applied))
          (with-reduced-input-state (finished output) (reduce-once applied :enter)
            (expect "git log" :to-equal (nshell.presentation:input-state-buffer finished))
            (is-search-session-cleared finished)
            (expect :suggest-update :to-be output))))))

  ;; Retained: pins ctrl-g restoring "git" after ctrl-r moved the selection to "git log".
  (it "input-state-history-search-escape-restores-original-buffer-after-navigating-selection"
    "Escape restores the pre-search buffer even after Ctrl-R moved the selection away from the newest match."
    (let* ((state (history-search-state
                   :buffer "git"
                   :query "git"
                   :original-buffer "git"
                   :index 0))
           (matches '("git status" "git log")))
      (with-reduced-input-state (moved) (reduce-once state :ctrl-r)
        (let ((applied (nshell.presentation:apply-history-search-results-to-input-state
                        moved matches)))
          (expect "git log" :to-equal (nshell.presentation:input-state-buffer applied))
          (with-reduced-input-state (restored output) (reduce-once applied :ctrl-g)
            (expect "git" :to-equal (nshell.presentation:input-state-buffer restored))
            (is-search-session-cleared restored)
            (expect :suggest-update :to-be output))))))

  ;; Retained: needs completion-index/base/candidates plus a following :char edit; gen resets them.
  (it "input-state-history-search-enter-accepts-selected-buffer-for-editing"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query "status"
                  :original-buffer "git"
                  :index 2
                  :completion-index 0
                  :completion-base-buffer "gi"
                  :completion-base-cursor 2
                  :last-candidates '("git" "grep")
                  :suggestion " --short")))
      (with-reduced-input-state (accepted output) (reduce-once state :enter)
        (expect "git status" :to-equal (nshell.presentation:input-state-buffer accepted))
        (expect 10 :to-equal (nshell.presentation:input-state-cursor-pos accepted))
        (is-search-session-with-completion-cleared accepted)
        (expect :suggest-update :to-be output)
        (with-reduced-input-state (edited edit-output) (reduce-once accepted :char #\!)
          (expect "git status!" :to-equal (nshell.presentation:input-state-buffer edited))
          (expect :suggest-update :to-be edit-output)))))

  ;; Retained: pins the -1/nil completion reset and :redraw; gen-input-state resets completion.
  (it "input-state-ctrl-c-clears-buffer"
    (let ((state (input-state
                  :buffer "abc"
                  :cursor-pos 2
                  :completion-index 1
                  :completion-base-buffer "a"
                  :completion-base-cursor 1
                  :last-candidates '("abc" "awk")
                  :suggestion "def")))
      (with-reduced-input-state (new-state output) (reduce-once state :ctrl-c)
        (expect "" :to-equal (nshell.presentation:input-state-buffer new-state))
        (expect 0 :to-equal (nshell.presentation:input-state-cursor-pos new-state))
        (expect -1 :to-equal (nshell.presentation:input-state-completion-index new-state))
        (expect (nshell.presentation:input-state-completion-base-buffer new-state) :to-be-null)
        (expect (nshell.presentation:input-state-completion-base-cursor new-state) :to-be-null)
        (expect (nshell.presentation:input-state-last-candidates new-state) :to-be-null)
        (expect (nshell.presentation:input-state-suggestion new-state) :to-be-null)
        (expect :redraw :to-be output))))

  ;; Retained: search-mode ctrl-c pins -1/nil completion plus search clear; gen resets both.
  (it "input-state-history-search-ctrl-c-clears-and-exits-search-mode"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query "status"
                  :original-buffer "git"
                  :index 2
                  :completion-index 0
                  :completion-base-buffer "gi"
                  :completion-base-cursor 2
                  :last-candidates '("git" "grep")
                  :suggestion " --short")))
      (with-reduced-input-state (new-state output) (reduce-once state :ctrl-c)
        (expect "" :to-equal (nshell.presentation:input-state-buffer new-state))
        (expect 0 :to-equal (nshell.presentation:input-state-cursor-pos new-state))
        (is-search-session-cleared new-state)
        (expect -1 :to-equal (nshell.presentation:input-state-completion-index new-state))
        (expect (nshell.presentation:input-state-completion-base-buffer new-state) :to-be-null)
        (expect (nshell.presentation:input-state-completion-base-cursor new-state) :to-be-null)
        (expect (nshell.presentation:input-state-last-candidates new-state) :to-be-null)
        (expect (nshell.presentation:input-state-suggestion new-state) :to-be-null)
        (expect :redraw :to-be output))))

  ;; Retained: ctrl-l keeps completion-index 1 and suggestion "def"; :clear-screen is literal.
  (it "input-state-ctrl-l-requests-screen-clear-without-editing"
    (let ((state (input-state
                  :buffer "abc"
                  :cursor-pos 2
                  :completion-index 1
                  :suggestion "def")))
      (with-reduced-input-state (new-state output) (reduce-once state :ctrl-l)
        (expect "abc" :to-equal (nshell.presentation:input-state-buffer new-state))
        (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos new-state))
        (expect 1 :to-equal (nshell.presentation:input-state-completion-index new-state))
        (expect "def" :to-equal (nshell.presentation:input-state-suggestion new-state))
        (expect :clear-screen :to-be output))))

  ;; Retained: search-mode ctrl-l pins query/original/index and suggestion " --short" unchanged.
  (it "input-state-history-search-ctrl-l-clears-screen-without-editing"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query "status"
                  :original-buffer "git"
                  :index 2
                  :suggestion " --short")))
      (with-reduced-input-state (new-state output) (reduce-once state :ctrl-l)
        (is-search-state new-state
                         :mode :search
                         :query "status"
                         :original-buffer "git"
                         :index 2)
        (expect "git status" :to-equal (nshell.presentation:input-state-buffer new-state))
        (expect 10 :to-equal (nshell.presentation:input-state-cursor-pos new-state))
        (expect " --short" :to-equal (nshell.presentation:input-state-suggestion new-state))
        (expect :clear-screen :to-be output)))))

(describe "fish-existing-worktree-selection"
  (it "emits selection only in normal mode and respects explicit bindings"
    (:tags (quote (:fish-worktree)))
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t)
            (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test 'eq))
            (nshell.presentation::*input-dispatch-bindings* (make-hash-table :test 'eq)))
        (let ((normal (input-state :buffer "unfinished" :cursor-pos 4 :mode :vi-command)))
          (multiple-value-bind (next output) (reduce-once normal :ctrl-o)
            (expect :existing-worktree-selection :to-be output)
            (expect "unfinished" :to-equal (nshell.presentation:input-state-buffer next))
            (expect 4 :to-equal (nshell.presentation:input-state-cursor-pos next))
            (expect :vi-command :to-be (nshell.presentation:input-state-mode next)))
          (setf (gethash :ctrl-o nshell.presentation::*input-dispatch-user-keys*) t
                (gethash :ctrl-o nshell.presentation::*input-dispatch-bindings*) :redraw)
          (expect :redraw :to-be (nth-value 1 (reduce-once normal :ctrl-o))))
        (progn
          (remhash :ctrl-o nshell.presentation::*input-dispatch-user-keys*)
          (remhash :ctrl-o nshell.presentation::*input-dispatch-bindings*))
        (expect :none :to-be (nth-value 1 (reduce-once (input-state :buffer "x" :mode :insert) :ctrl-o)))))))
