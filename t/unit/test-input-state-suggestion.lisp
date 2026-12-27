(in-package #:nshell/test)

(defun check-entire-suggestion (buffer suggestion key)
  (let ((state (input-state :buffer buffer :cursor-pos (length buffer)
                            :suggestion suggestion))
        (expected (concatenate (quote string) buffer suggestion)))
    (multiple-value-bind (next output) (reduce-once state key)
      (and (eq output :suggest-update)
           (string= expected (nshell.presentation:input-state-buffer next))
           (= (length expected) (nshell.presentation:input-state-cursor-pos next))
           (null (nshell.presentation:input-state-suggestion next))))))

(describe "input-state-tests"
  ;; Property: All three end-of-line keys append and consume the suggestion.
  (it "pbt-end-keys-accept-entire-suggestion"
    (check-property (:trials 50)
        ((buffer (gen-shell-word :min-length 0 :max-length 16))
         (word (gen-shell-word :max-length 16))
         (spaces (gen-integer :min 0 :max 1)))
      (every (lambda (key)
               (check-entire-suggestion buffer
                                        (concatenate (quote string) (if (zerop spaces) "" " ") word)
                                        key))
             (list :right :end :ctrl-e))))

  ;; Regression: a leading space is part of the accepted suggestion.
  (it "input-state-right-arrow-at-eol-accepts-suggestion"
    (expect t :to-be (check-entire-suggestion "git" " status" :right)))

  (it "input-state-end-at-eol-accepts-suggestion"
    (expect t :to-be (check-entire-suggestion "git" " status" :end)))
  (it "input-state-case-insensitive-history-acceptance"
    (let* ((state (input-state :buffer "ECHO f" :cursor-pos 6
                               :suggestion "irst one"
                               :suggestion-replacement "echo first one"))
           (partial (nth-value 0 (reduce-once state :alt-right)))
           (whole (nth-value 0 (reduce-once state :right)))
           (after-partial (nth-value 0 (reduce-once partial :right)))
           (words-only (nth-value 0 (reduce-once partial :alt-right)))
           (undone (nth-value 0 (reduce-once whole :ctrl-underscore)))
           (edited (nth-value 0 (reduce-once state :char #\x)))
           (cleared (nshell.presentation::copy-input-state-with
                     state :suggestion :clear)))
      (expect "ECHO first" :to-equal (nshell.presentation:input-state-buffer partial))
      (expect "echo first one" :to-equal (nshell.presentation:input-state-buffer whole))
      (expect "echo first one" :to-equal (nshell.presentation:input-state-buffer after-partial))
      (expect "ECHO first one" :to-equal (nshell.presentation:input-state-buffer words-only))
      (expect "ECHO f" :to-equal (nshell.presentation:input-state-buffer undone))
      (dolist (result (list whole words-only edited cleared))
        (expect (nshell.presentation::input-state-suggestion-replacement result)
                :to-be-null))))

  (it "input-state-ctrl-e-at-eol-accepts-suggestion"
    (expect t :to-be (check-entire-suggestion "git" " status" :ctrl-e)))

  ;; Property: End before the line end moves without consuming the suggestion.
  (it "pbt-end-before-eol-preserves-suggestion"
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 0 :max-length 8))
         (right (gen-shell-word :max-length 8))
         (suggestion (gen-shell-word :max-length 8)))
      (let* ((buffer (concatenate (quote string) left right))
             (state (input-state :buffer buffer :cursor-pos (length left)
                                 :suggestion suggestion)))
        (every (lambda (key)
                 (multiple-value-bind (next output) (reduce-once state key)
                   (and (eq output :redraw)
                        (string= buffer (nshell.presentation:input-state-buffer next))
                        (= (length buffer) (nshell.presentation:input-state-cursor-pos next))
                        (equal suggestion (nshell.presentation:input-state-suggestion next)))))
               (list :end :ctrl-e)))))

  ;; Retained: end before EOL moves to EOL, keeping " --short"; gen-shell-word has no space.
  (it "input-state-end-before-eol-moves-to-line-end-without-accepting-suggestion"
    (with-expected-suggestion-reduction (new-state output)
        ("git status" 3 " --short" :end)
        "git status"
        10
        " --short"
        :redraw))

  ;; Retained: ctrl-e's own binding moves to EOL, keeping " --short"; gen-shell-word has no space.
  (it "input-state-ctrl-e-before-eol-moves-to-line-end-without-accepting-suggestion"
    (with-expected-suggestion-reduction (new-state output)
        ("git status" 3 " --short" :ctrl-e)
        "git status"
        10
        " --short"
        :redraw))

  ;; Retained: alt-right accepts one word of " status --short"; gen-shell-word has no space.
  (it "input-state-alt-right-at-eol-accepts-one-suggestion-word"
    (with-expected-suggestion-reduction (first-state first-output)
        ("git" 3 " status --short" :alt-right)
        "git status"
        10
        " --short"
        :suggest-update
      (with-reduced-input-state (second-state second-output)
          (reduce-once first-state :alt-right)
        (is-input-state second-state
                        :buffer "git status --short"
                        :cursor-pos 18
                        :suggestion nil)
        (expect :suggest-update :to-be second-output))))

  ;; Retained: ctrl-right accepts one word via a separate binding; gen-shell-word has no space.
  (it "input-state-ctrl-right-at-eol-accepts-one-suggestion-word"
    (with-expected-suggestion-reduction (new-state output)
        ("git" 3 " status --short" :ctrl-right)
        "git status"
        10
        " --short"
        :suggest-update))

  ;; Retained: needs a quoted token with a space; gen-shell-word has neither quotes nor spaces.
  (it "input-state-alt-right-at-eol-accepts-one-quoted-suggestion-token"
    (with-expected-suggestion-reduction (new-state output)
        ("git commit -m" 13 " \"hello world\" --amend" :alt-right)
        "git commit -m \"hello world\""
        27
        " --amend"
        :suggest-update))
  (it "input-state-alt-right-stops-before-suggested-command-separator"
    (with-expected-suggestion-reduction (new-state output)
        ("touch" 5 " \"$SCENARIO_ALPHA\"; echo I03_$((1+1))" :alt-right)
        "touch \"$SCENARIO_ALPHA\""
        23
        "; echo I03_$((1+1))"
        :suggest-update
      (with-reduced-input-state (submitted result) (reduce-once new-state :enter)
        (expect :execute :to-be result)
        (expect "touch \"$SCENARIO_ALPHA\"" :to-equal
                (nshell.presentation:input-state-buffer submitted)))))

  ;; Retained: alt-right keeps the "my\ file.txt" token whole; gen-shell-word has no backslash.
  (it "input-state-alt-right-at-eol-keeps-escaped-space-in-suggestion-token"
    (with-expected-suggestion-reduction (new-state output)
        ("cat" 3 " my\\ file.txt tail" :alt-right)
        "cat my\\ file.txt"
        16
        " tail"
        :suggest-update))

  ;; Retained: ctrl-right's own binding keeps that token whole; gen-shell-word has no backslash.
  (it "input-state-ctrl-right-at-eol-keeps-escaped-space-in-suggestion-token"
    (with-expected-suggestion-reduction (new-state output)
        ("cat" 3 " my\\ file.txt tail" :ctrl-right)
        "cat my\\ file.txt"
        16
        " tail"
        :suggest-update))

  ;; Retained: " | grep modified" needs a space and |, which gen-shell-word excludes.
  (it "input-state-alt-right-at-eol-accepts-pipeline-operator-before-next-command"
    (let ((state (input-state
                  :buffer "git status"
                  :cursor-pos 10
                  :suggestion " | grep modified")))
      (with-reduced-input-state (pipe-state pipe-output) (reduce-once state :alt-right)
        (is-input-state pipe-state
                        :buffer "git status |"
                        :cursor-pos 12
                        :suggestion " grep modified")
        (expect :suggest-update :to-be pipe-output)
        (with-reduced-input-state (grep-state grep-output)
            (reduce-once pipe-state :alt-right)
          (is-input-state grep-state
                          :buffer "git status | grep"
                          :cursor-pos 17
                          :suggestion " modified")
          (expect :suggest-update :to-be grep-output)))))

  ;; Retained: " > out.txt" needs a space and >, which gen-shell-word excludes.
  (it "input-state-alt-right-at-eol-accepts-redirection-operator-before-target"
    (let ((state (input-state
                  :buffer "echo hi"
                  :cursor-pos 7
                  :suggestion " > out.txt")))
      (with-reduced-input-state (redirect-state redirect-output)
          (reduce-once state :alt-right)
        (is-input-state redirect-state
                        :buffer "echo hi >"
                        :cursor-pos 9
                        :suggestion " out.txt")
        (expect :suggest-update :to-be redirect-output)
        (with-reduced-input-state (target-state target-output)
            (reduce-once redirect-state :alt-right)
          (is-input-state target-state
                          :buffer "echo hi > out.txt"
                          :cursor-pos 17
                          :suggestion nil)
          (expect :suggest-update :to-be target-output)))))

  ;; Retained: " 2>&1 | less" needs &, >, | and spaces; gen-shell-word excludes them.
  (it "input-state-alt-right-at-eol-accepts-compact-fd-redirection"
    (with-expected-suggestion-reduction (new-state output)
        ("grep error log" 14 " 2>&1 | less" :alt-right)
        "grep error log 2>&1"
        19
        " | less"
        :suggest-update))
  ;; Retained: alt-right takes fd-file redirection "3>target" whole; gen-shell-word has no >.
  (it "input-state-alt-right-at-eol-accepts-compact-fd-file-redirection"
    (with-expected-suggestion-reduction (new-state output)
        ("grep error log" 14 " 3>target | less" :alt-right)
        "grep error log 3>target"
        23
        " | less"
        :suggest-update))

  ;; Retained: alt-right takes "2>&10" fd duplication as one segment; gen-shell-word has no &.
  (it "input-state-alt-right-at-eol-accepts-multi-digit-fd-redirection"
    (with-expected-suggestion-reduction (new-state output)
        ("grep error log" 14 " 2>&10 | less" :alt-right)
        "grep error log 2>&10"
        20
        " | less"
        :suggest-update))

  ;; Retained: alt-right takes "2>&-" fd close as one segment; gen-shell-word has no &.
  (it "input-state-alt-right-at-eol-accepts-closed-fd-redirection"
    (with-expected-suggestion-reduction (new-state output)
        ("grep error log" 14 " 2>&- | less" :alt-right)
        "grep error log 2>&-"
        19
        " | less"
        :suggest-update))

  ;; Retained: " >out.txt && cat out.txt" needs >, & and spaces; gen-shell-word excludes them.
  (it "input-state-alt-right-at-eol-accepts-attached-redirection-target"
    (with-expected-suggestion-reduction (new-state output)
        ("echo hi" 7 " >out.txt && cat out.txt" :alt-right)
        "echo hi >out.txt"
        16
        " && cat out.txt"
        :suggest-update))
  ;; Retained: " $(echo hi) | cat" needs $, (, ), | and spaces; gen-shell-word excludes them.
  (it "input-state-suggestion-accepts-command-substitution-as-one-scanner-segment"
    "Acceptance includes a command substitution through its scanner delimiter pair."
    (let ((acceptance
            (nshell.presentation::next-suggestion-acceptance
             " $(echo hi) | cat")))
      (expect " $(echo hi)" :to-equal
              (nshell.presentation::suggestion-acceptance-accepted acceptance))
      (expect " | cat" :to-equal
              (nshell.presentation::suggestion-acceptance-remaining acceptance))))

  ;; Retained: copy-input-state-with's :suggestion supplied-p distinction; a copy-function contract.
  (it "input-state-copy-explicit-nil-clears-suggestion"
    (let* ((state (input-state
                   :buffer "git"
                   :cursor-pos 3
                   :suggestion " status"))
           (new-state (nshell.presentation::copy-input-state-with
                       state
                       :suggestion nil)))
      (is-input-state new-state :suggestion nil)))

  ;; Retained: :clear handling across completion, search and kill-ring in copy-input-state-with.
  (it "input-state-copy-clear-overrides-reset-optional-session-values"
    (let* ((state (input-state
                   :buffer "git status"
                   :cursor-pos 10
                   :completion-index 1
                   :completion-base-buffer "git st"
                   :completion-base-cursor 6
                   :last-candidates '("status")
                   :search-query "git"
                   :search-original-buffer "git status"
                   :search-original-cursor 10
                   :search-index 2
                   :kill-ring '("git status")))
           (new-state (nshell.presentation::copy-input-state-with
                       state
                       :completion-index -1
                       :search-query :clear
                       :search-original-buffer :clear
                       :kill-ring :clear)))
      (is-input-state new-state
                      :completion-index -1
                      :completion-base-buffer nil
                      :completion-base-cursor nil
                      :search-query ""
                      :search-original-buffer ""
                      :kill-ring nil)
      (expect 2 :to-equal (nshell.presentation:input-state-search-index new-state))))

  ;; Retained: cursor 99, suggestion and completion-index; gen-input-state keeps cursor in range.
  (it "input-state-normalize-clamps-cursor-and-keeps-other-slots"
    (let ((state (input-state
                  :buffer "git"
                  :cursor-pos 99
                  :suggestion " status"
                  :search-query "g"
                  :completion-index 2)))
      (nshell.presentation:with-normalized-input-state (normalized state)
        (is-input-state normalized
                        :buffer "git"
                        :cursor-pos 3
                        :suggestion " status"
                        :completion-index 2)
        (expect "g" :to-equal (nshell.presentation:input-state-search-query normalized)))))

  ;; Retained: a suggestion with the cursor at 2 of 3 chars; gen-input-state only suggests at eol.
  (it "input-state-ctrl-g-cancels-visible-suggestion-without-editing"
    (with-expected-suggestion-reduction (new-state output)
        ("git" 2 " status" :ctrl-g)
        "git"
        2
        nil
        :redraw))

  ;; Retained: asserts %make-suggestion-acceptance private and projections public; an API boundary.
  (it "input-state-suggestion-acceptance-stays-behind-public-projections"
    "Autosuggestion acceptance should expose value objects, not raw split indexes."
    (let* ((suggestion " status --short")
           (segment (nshell.presentation::suggestion-next-acceptance-segment
                     suggestion))
           (acceptance (nshell.presentation::next-suggestion-acceptance
                        suggestion)))
      (expect (fboundp 'nshell.presentation::%make-suggestion-acceptance-segment) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%suggestion-acceptance-segment-end) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::suggestion-acceptance-segment-end) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::suggestion-next-acceptance-segment) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::make-suggestion-acceptance-segment) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::%suggestion-next-word-end) :to-be-falsy)
      (expect (nshell.presentation::%suggestion-acceptance-segment-p segment) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::suggestion-acceptance-segment-p) :to-be-falsy)
      (expect 7 :to-equal (nshell.presentation::suggestion-acceptance-segment-end segment))
      (expect (fboundp 'nshell.presentation::%make-suggestion-acceptance) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%suggestion-acceptance-accepted) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%suggestion-acceptance-remaining) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::make-suggestion-acceptance) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::suggestion-acceptance-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::suggestion-next-word-end) :to-be-falsy)
      (expect " status" :to-equal (nshell.presentation::suggestion-acceptance-accepted acceptance))
      (expect " --short" :to-equal (nshell.presentation::suggestion-acceptance-remaining acceptance))
      (expect (nshell.presentation::%suggestion-acceptance-accepted acceptance) :to-equal (nshell.presentation::suggestion-acceptance-accepted acceptance))
      (expect (nshell.presentation::%suggestion-acceptance-remaining acceptance) :to-equal (nshell.presentation::suggestion-acceptance-remaining acceptance))))

  ;; Retained: asserts %suggestion-append-edit/plan constructors are private; an API boundary.
  (it "input-state-suggestion-append-edit-stays-behind-public-projections"
    "Autosuggestion insertion should expose buffer, cursor, and remaining projections."
    (let* ((state (input-state
                   :buffer "git"
                   :cursor-pos 3
                   :suggestion " status --short"))
           (acceptance (nshell.presentation::next-suggestion-acceptance
                        (nshell.presentation:input-state-suggestion state)))
           (edit (nshell.presentation::suggestion-append-edit-for-state
                  state
                  (nshell.presentation::suggestion-acceptance-accepted acceptance)
                  (nshell.presentation::suggestion-acceptance-remaining acceptance))))
      (expect (fboundp 'nshell.presentation::%make-suggestion-append-plan) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%suggestion-append-plan-splice) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%make-suggestion-append-edit) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%suggestion-append-edit-plan) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::make-suggestion-append-plan) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::make-suggestion-append-edit) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::suggestion-append-edit-splice) :to-be-falsy)
      (let ((plan (nshell.presentation::suggestion-append-edit-plan edit)))
        (expect (nshell.presentation::%suggestion-append-plan-p plan) :to-be-truthy)
        (expect (fboundp 'nshell.presentation::suggestion-append-plan-p) :to-be-falsy)
        (expect (fboundp 'nshell.presentation::suggestion-append-edit-p) :to-be-falsy)
        (expect (nshell.presentation::%buffer-splice-p
             (nshell.presentation::suggestion-append-plan-splice plan)) :to-be-truthy))
      (expect (fboundp 'nshell.presentation::buffer-splice-p) :to-be-falsy)
      (expect "git status" :to-equal (nshell.presentation::suggestion-append-edit-buffer
                    edit
                    (nshell.presentation:input-state-buffer state)))
      (expect 10 :to-equal (nshell.presentation::suggestion-append-edit-cursor-pos edit))
      (expect " --short" :to-equal (nshell.presentation::suggestion-append-edit-remaining edit))
      (let ((finished-edit
              (nshell.presentation::suggestion-append-edit-for-state
               state
               (nshell.presentation:input-state-suggestion state)
               "")))
        (expect (nshell.presentation::suggestion-append-edit-remaining
                   finished-edit) :to-be-null))))

  ;; Retained: buffer, cursor, suggestion and completion slots; gen-input-state resets completion.
  (it "input-state-suggestion-acceptance-commit-applies-state-transition"
    "Reducers should commit suggestion acceptance rather than assembling append edits inline."
    (let* ((state (completion-session-state
                   :buffer "git"
                   :cursor-pos 3
                   :suggestion " status --short"
                   :completion-index 0
                   :completion-base-buffer "git"
                   :completion-base-cursor 3
                   :last-candidates '("status")))
           (acceptance (nshell.presentation::next-suggestion-acceptance
                        (nshell.presentation:input-state-suggestion state)))
           (new-state (nshell.presentation::commit-suggestion-acceptance
                       state
                       acceptance)))
      (expect (fboundp 'nshell.presentation::commit-suggestion-acceptance) :to-be-truthy)
      (is-input-state new-state
                      :buffer "git status"
                      :cursor-pos 10
                      :suggestion " --short"
                      :completion-index -1
                      :completion-base-buffer nil
                      :completion-base-cursor nil
                      :last-candidates nil)))

  ;; Retained: " $HOME/path tail" needs $ and spaces; gen-shell-word excludes them.
  (it "input-state-suggestion-accepts-dollar-prefix-with-contiguous-scanner-words"
    (let ((acceptance
            (nshell.presentation::next-suggestion-acceptance
             " $HOME/path tail")))
      (expect " $HOME/path" :to-equal
              (nshell.presentation::suggestion-acceptance-accepted acceptance))
      (expect " tail" :to-equal
              (nshell.presentation::suggestion-acceptance-remaining acceptance))))

  ;; Retained: needs :string and :pipeline scan tokens; no shared generator produces scan tokens.
  (it "input-state-suggestion-word-like-token-p-uses-scanner-kinds"
    (let* ((tokens
             (nshell.domain.parsing:scan-result-tokens
              (nshell.domain.parsing:scan-input
               "git \"hello world\" | cat"
               :reader-context :bare-line)))
           (command-token (first tokens))
           (string-token
             (find :string tokens
                   :key #'nshell.domain.parsing:scan-token-kind))
           (pipeline-token
             (find :pipeline tokens
                   :key #'nshell.domain.parsing:scan-token-kind)))
      (expect t :to-be
              (nshell.presentation::suggestion-word-like-token-p command-token))
      (expect t :to-be
              (nshell.presentation::suggestion-word-like-token-p string-token))
      (expect (nshell.presentation::suggestion-word-like-token-p pipeline-token)
              :to-be-null))))
