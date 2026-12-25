(in-package #:nshell/test)

(describe "input-state-tests"
  ;; Property: Either search key saves the input and begins with it as the query.
  (it "pbt-search-start-preserves-input"
    (flet ((check-input (left right)
             (let* ((buffer (concatenate (quote string) left right))
                    (cursor (length left))
                    (state (input-state :buffer buffer :cursor-pos cursor)))
               (every (lambda (key)
                        (multiple-value-bind (next output) (reduce-once state key)
                          (and (eq :search-start output)
                               (eq :search (nshell.presentation:input-state-mode next))
                               (string= buffer (nshell.presentation:input-state-search-query next))
                               (string= buffer
                                        (nshell.presentation:input-state-search-original-buffer next))
                               (= cursor
                                  (nshell.presentation:input-state-search-original-cursor next))
                               (= 0 (nshell.presentation:input-state-search-index next)))))
                      (quote (:ctrl-r :ctrl-s))))))
      (expect t :to-be (check-input "abc" ""))
      (expect t :to-be (check-input "" ""))
      (check-property (:trials 50)
          ((left (gen-prompt-text :max-length 12))
           (right (gen-prompt-text :max-length 12)))
        (check-input left right))))

  ;; Property: Typing extends the query and preserves the selected input buffer.
  (it "pbt-search-typing-extends-query"
    (check-property (:trials 50)
        ((query (gen-shell-word :min-length 1 :max-length 10))
         (buffer (gen-prompt-text :max-length 24)))
      (let ((state (history-search-state :buffer buffer :query query
                                         :original-buffer buffer :index 2)))
        (multiple-value-bind (next output) (reduce-once state :char #\X)
          (and (eq :search-update output)
               (eq :search (nshell.presentation:input-state-mode next))
               (string= (concatenate (quote string) query "X")
                        (nshell.presentation:input-state-search-query next))
               (string= buffer (nshell.presentation:input-state-buffer next))
               (= 0 (nshell.presentation:input-state-search-index next)))))))

  ;; Retained: needs completion-index/last-candidates; gen-input-state resets them before search.
  (it "input-state-ctrl-r-clears-completion-session"
    (let ((state (input-state
                  :buffer "g"
                  :cursor-pos 1
                  :completion-index 0
                  :completion-base-buffer "g"
                  :completion-base-cursor 1
                  :last-candidates '("git" "grep"))))
      (with-reduced-input-state (new-state output) (reduce-once state :ctrl-r)
        (is-search-state-with-completion-cleared new-state
                                                 :mode :search)
        (expect :search-start :to-be output))))

  ;; Retained: zero completion-index/base-cursor differ from defaults; gen-input-state resets them.
  (it "input-state-history-search-state-preserves-zero-completion-metadata"
    (let ((state (history-search-state
                  :buffer "g"
                  :query "g"
                  :original-buffer "g"
                  :index 0
                  :completion-index 0
                  :completion-base-buffer ""
                  :completion-base-cursor 0
                  :last-candidates '("git"))))
      (is-search-state state
                       :mode :search
                       :query "g"
                       :original-buffer "g"
                       :index 0)
      (is-input-state state
                      :completion-index 0
                      :completion-base-buffer ""
                      :completion-base-cursor 0
                      :last-candidates '("git"))))

  ;; Retained: fboundp pins make-input-session-clear privacy; API boundary over completion metadata.
  (it "input-history-search-session-clear-is-private-value"
    (let* ((state (input-state
                   :buffer "git"
                   :cursor-pos 2
                   :search-query "g"
                   :search-original-buffer "git"
                   :search-original-cursor 3
                   :search-index 4
                   :completion-index 0
                   :completion-base-buffer "g"
                   :completion-base-cursor 1
                   :last-candidates '("git" "grep")))
           (clear (nshell.presentation::history-search-session-clear))
           (cleared (nshell.presentation::apply-history-search-session-clear
                     state clear)))
      (expect (nshell.presentation::%input-session-clear-p clear) :to-be-truthy)
      (expect :history-search :to-be (nshell.presentation::%input-session-clear-kind clear))
      (expect (listp clear) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-input-session-clear) :to-be-falsy)
      (is-input-state cleared
                      :buffer "git"
                      :cursor-pos 2
                      :completion-index 0
                      :completion-base-buffer "g"
                      :completion-base-cursor 1
                      :last-candidates '("git" "grep"))
      (expect "" :to-equal (nshell.presentation:input-state-search-query cleared))
      (expect "" :to-equal (nshell.presentation:input-state-search-original-buffer cleared))
      (expect (nshell.presentation:input-state-search-original-cursor cleared) :to-be-null)
      (expect 0 :to-equal (nshell.presentation:input-state-search-index cleared))))

  ;; Retained: asserts a completion clear raises an error at the history-search clear boundary.
  (it "input-history-search-session-clear-rejects-completion-clear"
    (expect (lambda () (nshell.presentation::apply-history-search-session-clear
       (input-state)
       (nshell.presentation::completion-session-clear))) :to-throw 'error))

  ;; Retained: needs completion-index, base-buffer and last-candidates; gen-input-state resets them.
  (it "input-state-history-search-input-clears-stale-completion-session"
    (let ((state (history-search-state
                  :buffer "git"
                  :query ""
                  :original-buffer "git"
                  :completion-index 0
                  :completion-base-buffer "g"
                  :completion-base-cursor 1
                  :last-candidates '("git" "grep"))))
      (with-reduced-input-state (new-state output) (reduce-once state :char #\s)
        (is-search-state-with-completion-cleared new-state
                                                 :mode :search
                                                 :query "s"
                                                 :original-buffer "git"
                                                 :index 0)
        (expect :search-update :to-be output))))

  ;; Retained: pins %history-search-edit-plan kinds :query/:selection/:backspace and their deltas.
  (it "input-state-history-search-edit-boundary-commits-session-intent"
    (let ((state (history-search-state
                  :buffer "git"
                  :query "st"
                  :original-buffer "git"
                  :index 2
                  :completion-index 0
                  :completion-base-buffer "g"
                  :completion-base-cursor 1
                  :last-candidates '("git" "grep"))))
      (let* ((query-edit
               (nshell.presentation::make-history-search-query-edit "atus"))
             (query-plan (nshell.presentation::history-search-edit-plan
                          query-edit)))
        (expect (nshell.presentation::%history-search-edit-p query-edit) :to-be-truthy)
        (expect (nshell.presentation::%history-search-edit-plan-p query-plan) :to-be-truthy)
        (expect :query :to-be (nshell.presentation::history-search-edit-plan-kind query-plan))
        (expect "atus" :to-equal (nshell.presentation::history-search-edit-plan-text
                      query-plan))
        (expect (nshell.presentation::history-search-edit-plan-motion query-plan)
                :to-be-null)
        (expect (fboundp 'nshell.presentation::history-search-edit-p) :to-be-falsy)
        (expect (fboundp 'nshell.presentation::history-search-edit-plan-p) :to-be-falsy)
        (expect (fboundp 'nshell.presentation::make-history-search-edit-plan) :to-be-falsy))
      (with-reduced-input-state (query-state query-output)
          (nshell.presentation::commit-history-search-edit
           state
           (nshell.presentation::make-history-search-query-edit "atus"))
        (is-search-state-with-completion-cleared query-state
                                                 :mode :search
                                                 :query "status"
                                                 :original-buffer "git"
                                                 :index 0)
        (expect :search-update :to-be query-output)
        (let* ((selection-edit
                 (nshell.presentation::make-history-search-selection-edit :forward))
               (selection-plan (nshell.presentation::history-search-edit-plan
                                selection-edit)))
          (expect :selection :to-be (nshell.presentation::history-search-edit-plan-kind
                   selection-plan))
          (expect :forward :to-be (nshell.presentation::history-search-edit-plan-motion
                  selection-plan))
          (with-reduced-input-state (selection-state selection-output)
              (nshell.presentation::commit-history-search-edit
               (nshell.presentation:apply-history-search-results-to-input-state
                query-state '("git status" "git stash"))
               selection-edit)
            (expect 1 :to-equal (nshell.presentation:input-state-search-index
                      selection-state))
            (expect :search-update :to-be selection-output)))
        (let* ((backspace-edit
                 (nshell.presentation::make-history-search-backspace-edit))
               (backspace-plan (nshell.presentation::history-search-edit-plan
                                backspace-edit)))
          (expect :backspace :to-be (nshell.presentation::history-search-edit-plan-kind
                   backspace-plan))
          (with-reduced-input-state (backspace-state backspace-output)
              (nshell.presentation::commit-history-search-edit
               query-state
               backspace-edit)
            (is-search-state-with-completion-cleared backspace-state
                                                     :mode :search
                                                     :query "statu"
                                                     :original-buffer "git"
                                                     :index 0)
            (expect :search-update :to-be backspace-output))))))

  ;; Retained: the 65535-char query pins +max-input-buffer-size+; shared gen default 24.
  (it "input-state-history-search-query-insertion-truncates-to-buffer-limit"
    (let* ((limit nshell.presentation::+max-input-buffer-size+)
           (query (make-string (1- limit) :initial-element #\a))
           (insertion
             (nshell.presentation::history-search-query-insertion-for-text
              query
              "bcd")))
      (expect (nshell.presentation::%history-search-query-insertion-p insertion) :to-be-truthy)
      (expect (nshell.presentation::history-search-query-insertion-ignored-p
                insertion) :to-be-falsy)
      (expect "b" :to-equal (nshell.presentation::history-search-query-insertion-accepted-text
                    insertion))
      (expect limit :to-equal (length
              (nshell.presentation::history-search-query-insertion-query insertion)))
      (expect (concatenate 'string query "b") :to-equal (nshell.presentation::history-search-query-insertion-query
                    insertion))
      (expect (fboundp 'nshell.presentation::history-search-query-insertion-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-history-search-query-insertion) :to-be-falsy)))

  ;; Retained: nil, "" and a 65536-char query exercise +max-input-buffer-size+; gen default 24.
  (it "input-state-history-search-query-insertion-ignores-invalid-or-full-input"
    (let* ((limit nshell.presentation::+max-input-buffer-size+)
           (full-query (make-string limit :initial-element #\q)))
      (dolist (case `(("git" nil)
                      ("git" "")
                      (,full-query "x")))
        (destructuring-bind (query text) case
          (let ((insertion
                  (nshell.presentation::history-search-query-insertion-for-text
                   query
                   text)))
            (expect (nshell.presentation::history-search-query-insertion-ignored-p
                 insertion) :to-be-truthy)
            (expect "" :to-equal (nshell.presentation::history-search-query-insertion-accepted-text
                          insertion))
            (expect query :to-equal (nshell.presentation::history-search-query-insertion-query
                          insertion)))))))

  ;; Retained: pins :execute and :suggest-update transition outputs plus their commit effects.
  (it "input-state-history-search-transition-commits-finish-and-cancel"
    "History-search finish/cancel output should pass through a typed transition boundary."
    (let ((state (history-search-state
                  :buffer "git status"
                  :cursor-pos 10
                  :query "st"
                  :original-buffer "git"
                  :original-cursor 3
                  :index 1)))
      (let ((finished (nshell.presentation::history-search-finished-transition
                       state :execute)))
        (expect (nshell.presentation::%history-search-transition-p finished) :to-be-truthy)
        (expect (fboundp 'nshell.presentation::%make-history-search-transition) :to-be-truthy)
        (expect (fboundp 'nshell.presentation::history-search-transition-p) :to-be-falsy)
        (expect (fboundp 'nshell.presentation::make-history-search-transition) :to-be-falsy)
        (expect :execute :to-be (nshell.presentation::history-search-transition-output finished))
        (expect :insert :to-be (nshell.presentation:input-state-mode
                 (nshell.presentation::history-search-transition-state finished)))
        (multiple-value-bind (finished-state finished-output)
            (nshell.presentation::commit-history-search-transition finished)
          (expect :execute :to-be finished-output)
          (is-input-state finished-state
                          :mode :insert
                          :buffer "git status"
                          :cursor-pos 10)
          (expect "" :to-equal (nshell.presentation:input-state-search-query
                        finished-state))))
      (let ((cancelled (nshell.presentation::history-search-cancelled-transition
                        state)))
        (expect (nshell.presentation::%history-search-transition-p cancelled) :to-be-truthy)
        (expect :suggest-update :to-be (nshell.presentation::history-search-transition-output
                 cancelled))
        (multiple-value-bind (cancelled-state cancelled-output)
            (nshell.presentation::commit-history-search-transition cancelled)
          (expect :suggest-update :to-be cancelled-output)
          (is-input-state cancelled-state
                          :mode :insert
                          :buffer "git"
                          :cursor-pos 3)
          (expect "" :to-equal (nshell.presentation:input-state-search-query
                        cancelled-state))))))

  ;; Retained: fboundp pins make-history-search-key-command privacy; query/paste/enter are fixed.
  (it "input-state-history-search-key-command-is-private-value"
    "History-search key events should translate to typed commands before mutation."
    (let ((typed (nshell.presentation::history-search-key-command-for-event
                  (input-key-event :char #\s)))
          (pasted (nshell.presentation::history-search-key-command-for-event
                   (input-key-event :paste nil nil
                                    '(:protocol :bracketed :text "ta"))))
          (older (nshell.presentation::history-search-key-command-for-event
                  (input-key-event :ctrl-r)))
          (execute (nshell.presentation::history-search-key-command-for-event
                    (input-key-event :enter))))
      (expect (nshell.presentation::%history-search-key-command-p typed) :to-be-truthy)
      (expect (listp typed) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::history-search-key-command-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-history-search-key-command) :to-be-falsy)
      (expect :query :to-be (nshell.presentation::history-search-key-command-kind typed))
      (expect "s" :to-equal (nshell.presentation::history-search-key-command-text typed))
      (expect :query :to-be (nshell.presentation::history-search-key-command-kind pasted))
      (expect "ta" :to-equal (nshell.presentation::history-search-key-command-text
                    pasted))
      (expect :selection :to-be (nshell.presentation::history-search-key-command-kind older))
      (expect :next-page :to-be (nshell.presentation::history-search-key-command-motion older))
      (expect :finish :to-be (nshell.presentation::history-search-key-command-kind execute))
      (expect :suggest-update :to-be (nshell.presentation::history-search-key-command-output execute))))

  ;; Retained: the ctrl-r, s, t, backspace sequence edits the query, seeded from
  ;; buffer "git", and leaves the buffer unchanged.
  (it "input-state-history-search-edits-query-not-buffer"
    (with-reduced-input-state (search-state)
        (reduce-once (input-state :buffer "git" :cursor-pos 3)
                     :ctrl-r)
      (with-reduced-input-state (s-state s-output)
          (reduce-once search-state :char #\s)
        (expect "git" :to-equal (nshell.presentation:input-state-buffer s-state))
        (is-search-state s-state :mode :search :query "gits")
        (expect :search-update :to-be s-output)
        (with-reduced-input-state (t-state)
            (reduce-once s-state :char #\t)
          (expect "gitst" :to-equal (nshell.presentation:input-state-search-query t-state))
          (with-reduced-input-state (back-state back-output)
              (reduce-once t-state :backspace)
            (expect "gits" :to-equal (nshell.presentation:input-state-search-query back-state))
            (expect :search-update :to-be back-output))))))

  ;; Retained: insert-only generator; :search paste edits query, not buffer, clears completion.
  (it "input-state-history-search-paste-edits-query-not-buffer"
    (let ((state (history-search-state
                  :buffer "git"
                  :query "st"
                  :original-buffer "git"
                  :index 2
                  :completion-index 0
                  :completion-base-buffer "g"
                  :completion-base-cursor 1
                  :last-candidates '("git" "grep")
                  :suggestion " ignored")))
      (with-reduced-input-state (new-state output)
          (reduce-once state :paste nil nil
                       '(:protocol :bracketed :text "atus --short"))
        (is-search-state-with-completion-cleared new-state
                                                 :mode :search
                                                 :query "status --short"
                                                 :original-buffer "git"
                                                 :index 0)
        (expect "git" :to-equal (nshell.presentation:input-state-buffer new-state))
        (expect :search-update :to-be output))))

  ;; Retained: the fixed matches list pins ctrl-r clamping at index 2 without wrapping to newest.
  (it "input-state-history-search-selection-clamps-at-oldest-match"
    "Repeated Ctrl-R past the oldest match holds the selection there instead of wrapping to the newest."
    (let* ((state (history-search-state
                   :query "git"
                   :original-buffer "g"
                   :index 1
                   :completion-index 0
                   :completion-base-buffer "gi"
                   :completion-base-cursor 2
                   :last-candidates '("git" "grep")))
           (matches '("git status" "git log"))
           (applied
             (nshell.presentation:apply-history-search-results-to-input-state
              state matches)))
      (expect "git log" :to-equal (nshell.presentation:input-state-buffer applied))
      (expect 7 :to-equal (nshell.presentation:input-state-cursor-pos applied))
      (is-completion-session-cleared applied)
      (with-reduced-input-state (older older-output) (reduce-once applied :ctrl-r)
        (expect 1 :to-equal (nshell.presentation:input-state-search-index older))
        (expect :search-update :to-be older-output)
        (let ((clamped
                (nshell.presentation:apply-history-search-results-to-input-state
                 older matches)))
          (expect "git log" :to-equal (nshell.presentation:input-state-buffer clamped))
          (expect 1 :to-equal (nshell.presentation:input-state-search-index clamped))))
      (with-reduced-input-state (older older-output) (reduce-once applied :ctrl-n)
        (expect 0 :to-equal (nshell.presentation:input-state-search-index older))
        (expect :search-update :to-be older-output))
      (with-reduced-input-state (newer newer-output) (reduce-once applied :ctrl-p)
        (expect 0 :to-equal (nshell.presentation:input-state-search-index newer))
        (expect :search-update :to-be newer-output))))

  (it "input-state-history-search-arrows-follow-the-list-order"
    "The list shows the newest match at the top, so Down moves to an older match and Up to a newer one."
    (let ((matches '("echo n1" "echo n2" "echo n3")))
      (dolist (row '(((:down) "echo n2")
                     ((:down :down) "echo n3")
                     ((:down :down :up) "echo n2")
                     ((:ctrl-n) "echo n2")
                     ((:ctrl-n :ctrl-n :ctrl-p) "echo n2")))
        (destructuring-bind (keys expected) row
          (let ((state (nshell.presentation:apply-history-search-results-to-input-state
                        (history-search-state :query "echo" :original-buffer "" :index 0)
                        matches)))
            (dolist (key keys)
              (setf state (nshell.presentation:apply-history-search-results-to-input-state
                           (nth-value 0 (reduce-once state key))
                           matches)))
            (expect (list keys (nshell.presentation:input-state-buffer state))
                    :to-equal (list keys expected)))))))

  ;; Retained: the fixed matches list pins ctrl-s clamping at -1 without wrapping to oldest.
  (it "input-state-history-search-selection-clamps-at-newest-match"
    "Repeated Ctrl-S past the newest match holds the selection at the first match instead of wrapping to the oldest."
    (let* ((state (history-search-state
                   :query "git"
                   :original-buffer "g"
                   :index 0))
           (matches '("git status" "git log" "git commit")))
      (with-reduced-input-state (newer newer-output) (reduce-once state :ctrl-s)
        (expect 0 :to-equal (nshell.presentation:input-state-search-index newer))
        (expect :search-update :to-be newer-output)
        (let ((clamped
                (nshell.presentation:apply-history-search-results-to-input-state
                 newer matches)))
          (expect "git status" :to-equal (nshell.presentation:input-state-buffer clamped))
          (expect 0 :to-equal (nshell.presentation:input-state-search-index clamped))
          (with-reduced-input-state (newer-again newer-again-output)
              (reduce-once clamped :ctrl-s)
            (expect 0 :to-equal (nshell.presentation:input-state-search-index newer-again))
            (expect :search-update :to-be newer-again-output)
            (let ((clamped-again
                    (nshell.presentation:apply-history-search-results-to-input-state
                     newer-again matches)))
              (expect "git status" :to-equal
                      (nshell.presentation:input-state-buffer clamped-again))
              (expect 0 :to-equal
                      (nshell.presentation:input-state-search-index clamped-again))))))))

  ;; Retained: the mixed '(42 "git status" :ignored "git log") list is the non-string filter input.
  (it "input-state-history-search-ignores-non-string-results"
    (let ((state (history-search-state
                  :query "git"
                  :original-buffer "g"
                  :index 1)))
      (let ((applied
              (nshell.presentation:apply-history-search-results-to-input-state
               state '(42 "git status" :ignored "git log"))))
        (expect "git log" :to-equal (nshell.presentation:input-state-buffer applied))
        (expect 7 :to-equal (nshell.presentation:input-state-cursor-pos applied))
        (is-search-state applied
                         :mode :search
                         :query "git"
                         :original-buffer "g"
                         :index 1))))

  ;; Retained: pins the insert-mode no-op with buffer "git" and cursor 3; input is fixed.
  (it "input-state-history-search-leaves-non-search-state-unchanged"
    (let ((state (input-state :buffer "git" :cursor-pos 3)))
      (let ((applied
              (nshell.presentation:apply-history-search-results-to-input-state
               state '("git status" "git log"))))
        (expect state :to-equalp applied)
        (expect "git" :to-equal (nshell.presentation:input-state-buffer applied))
        (expect 3 :to-equal (nshell.presentation:input-state-cursor-pos applied)))))

  ;; Retained: index 2 -> 1 on ctrl-s pins the decrement; gen-input-state never sets search-index.
  (it "input-state-history-search-ctrl-s-moves-to-newer-result"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query "git"
                  :original-buffer "g"
                  :index 2)))
      (with-reduced-input-state (newer output)
          (reduce-once (nshell.presentation:apply-history-search-results-to-input-state
                        state '("git status" "git log" "git commit"))
                       :ctrl-s)
        (expect 1 :to-equal (nshell.presentation:input-state-search-index newer))
        (expect :search-update :to-be output))))

  ;; Retained: empty results with original-cursor 4 pin the restore path; gen sets no search fields.
  (it "input-state-history-search-empty-results-restore-original-cursor"
    (let ((state (history-search-state
                  :buffer "git status"
                  :query "nomatch"
                  :original-buffer "git status"
                  :original-cursor 4
                  :index 2)))
      (let ((restored
              (nshell.presentation:apply-history-search-results-to-input-state
               state '())))
        (expect "git status" :to-equal (nshell.presentation:input-state-buffer restored))
        (expect 4 :to-equal (nshell.presentation:input-state-cursor-pos restored))
        (is-search-state restored
                         :mode :search
                         :query "nomatch"
                         :original-buffer "git status"
                         :original-cursor 4
                         :index -1)))))

(defun %history-pager-state (matches &rest keys)
  "The search state after KEYS, with MATCHES applied before the first key and
after each one, as the REPL does."
  (flet ((applied (state)
           (nshell.presentation:apply-history-search-results-to-input-state
            state matches)))
    (let ((state (applied (history-search-state :query "n"
                                                :original-buffer "orig"
                                                :index 0))))
      (dolist (key keys state)
        (setf state (applied (nth-value 0 (reduce-once state key))))))))

(describe "history search pager keys"
  (flet ((matches (count)
           (loop for number from count downto 1
                 collect (format nil "n~2,'0d" number))))
    (it "moves by pages and wraps at the list ends like fish"
      (loop for (keys expected)
              in '(((:ctrl-r) "n18")
                   ((:ctrl-r :ctrl-r) "n06")
                   ((:ctrl-r :ctrl-r :ctrl-r) "n06")
                   ((:down :down :ctrl-r) "n18")
                   ((:page-down) "n19")
                   ((:ctrl-r :page-down) "n07")
                   ((:down :down :page-up) "n30")
                   ((:ctrl-r :ctrl-s) "n19")
                   ((:ctrl-s) "n30")
                   ((:up) "orig")
                   ((:up :down) "n30")
                   ((:left) "n19")
                   ((:shift-tab) "n19")
                   ((:down :down :shift-tab) "n29"))
            do (let ((state (apply #'%history-pager-state (matches 30) keys)))
                 (expect (list keys (nshell.presentation:input-state-buffer state))
                         :to-equal (list keys expected))
                 (expect (length expected) :to-equal
                         (nshell.presentation:input-state-cursor-pos state)))))

    (it "wraps a short list to its start and keeps it on Ctrl-R"
      (expect "n03" :to-equal
              (nshell.presentation:input-state-buffer
               (%history-pager-state (matches 3) :down :down :down)))
      (expect "n03" :to-equal
              (nshell.presentation:input-state-buffer
               (%history-pager-state (matches 3) :ctrl-r))))

    (it "selects nothing above the newest match"
      (let ((state (%history-pager-state (matches 3) :up :up)))
        (expect -1 :to-equal
                (nshell.presentation:input-state-search-index state))
        (expect "orig" :to-equal (nshell.presentation:input-state-buffer state))))))

(describe "history search editing keys"
  (let ((matches '("git log" "git status")))
    (it "takes the next match on Tab and keeps the search term"
      (let ((state (%history-pager-state matches :tab)))
        (expect "git status" :to-equal
                (nshell.presentation:input-state-buffer state))
        (expect "n" :to-equal
                (nshell.presentation:input-state-search-query state))))

    (it "takes the selection and closes on Ctrl-D"
      (let ((state (%history-pager-state matches)))
        (multiple-value-bind (next output) (reduce-once state :ctrl-d)
          (expect :suggest-update :to-be output)
          (expect :insert :to-be (nshell.presentation:input-state-mode next))
          (expect "git log" :to-equal
                  (nshell.presentation:input-state-buffer next)))))

    (it "clears the search term on Ctrl-U"
      (let ((state (history-search-state :query "git" :index 1)))
        (multiple-value-bind (next output) (reduce-once state :ctrl-u)
          (expect :search-update :to-be output)
          (expect "" :to-equal
                  (nshell.presentation:input-state-search-query next))
          (expect 0 :to-equal
                  (nshell.presentation:input-state-search-index next)))))

    (it "deletes the last path component of the search term on Ctrl-W"
      (flet ((after-ctrl-w (query)
               (nshell.presentation:input-state-search-query
                (reduce-once (history-search-state :query query :index 0)
                             :ctrl-w))))
        (expect "echo " :to-equal (after-ctrl-w "echo b"))
        (expect "cat a/" :to-equal (after-ctrl-w "cat a/b"))))

    (it "stays open on Backspace with an empty search term"
      (let ((state (history-search-state :query "" :original-buffer "")))
        (expect :search :to-be
                (nshell.presentation:input-state-mode
                 (reduce-once state :backspace)))))))

(describe "history-search-term-cursor"
  (labels ((press (state &rest keys)
             (dolist (key keys state)
               (setf state (nth-value 0 (if (characterp key)
                                            (reduce-once state :char key)
                                            (reduce-once state key))))))
           (query (state)
             (nshell.presentation:input-state-search-query state))
           (search-of (buffer)
             (press (input-state :buffer buffer :cursor-pos (length buffer)) :ctrl-r)))
    (it "moves to the start of the term on Home, as fish does, and back on End"
      (let ((state (press (search-of "ec") :home #\x)))
        (expect "xec" :to-equal (query state))
        (expect "xyec" :to-equal (query (press state #\y)))
        (expect "ec" :to-equal (query (press state :backspace)))
        (expect "xecz" :to-equal (query (press state :end #\z)))
        (expect "ec" :to-equal (query (press state :ctrl-u)))
        (expect "ec" :to-equal (query (press state :ctrl-w)))))

    (it "deletes nothing before the start of the term"
      (let ((state (press (search-of "ec") :home)))
        (dolist (key '(:backspace :ctrl-u :ctrl-w))
          (multiple-value-bind (next output) (reduce-once state key)
            (expect (list key "ec" :none) :to-equal (list key (query next) output))))))

    (it "keeps the typed line verbatim when text is inserted before it"
      (let ((state (press (search-of "ec") :home #\x)))
        (expect 3 :to-equal (nshell.presentation::input-state-search-literal-length state))
        (expect 2 :to-equal
                (nshell.presentation::input-state-search-literal-length
                 (press state :backspace)))))

    (it "starts the next search at the end of the term"
      (let ((cancelled (press (search-of "ec") :home :escape)))
        (expect "ecx" :to-equal (query (press cancelled :ctrl-r #\x)))))))
