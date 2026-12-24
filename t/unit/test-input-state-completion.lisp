(in-package #:nshell/test)

(defmacro with-explicit-completion-cycle-bindings (&body body)
  `(with-fresh-input-dispatch-bindings
     (nshell.presentation::input-dispatch-set-binding "tab" "cycle-completion-next")
     (nshell.presentation::input-dispatch-set-binding "shift-tab" "cycle-completion-prev")
     ,@body))

(describe "file insertion"
  (it "filters filenames fuzzily and inserts the selected file"
    (with-fresh-input-dispatch-bindings
      (let ((initial (input-state :buffer "cat " :cursor-pos 4)))
        (multiple-value-bind (state event) (reduce-once initial :alt-t)
          (expect :file-picker :to-be event)
          (let* ((picker (nshell.presentation::start-file-picker
                          state '("alpha" "beta")))
                 (first (nth-value 0 (reduce-once picker :char #\b)))
                 (second (nth-value 0 (reduce-once first :char #\t)))
                 (selected (nth-value 0 (reduce-once second :enter))))
            (expect "cat 'beta'" :to-equal
                    (nshell.presentation:input-state-buffer selected))))))))

(defun %fresh-shift-tab-wraps-p (state)
  (let ((candidates (nshell.presentation:input-state-last-candidates state)))
    (multiple-value-bind (next-state next-output) (reduce-once state :shift-tab)
      (and (eq :complete next-output)
           (string= (%fish-completed-word (car (last candidates)))
                    (nshell.presentation:input-state-buffer next-state))
           (= (1- (length candidates))
              (nshell.presentation:input-state-completion-index next-state))
           (string= (nshell.presentation:input-state-buffer state)
                    (nshell.presentation:input-state-completion-base-buffer next-state))
           (= (nshell.presentation:input-state-cursor-pos state)
              (nshell.presentation:input-state-completion-base-cursor next-state))))))

(describe "input-state-tests"
  ;; Retained: fboundp of %make-completion-cycle-selection/-edit and slot readers; an API boundary.
  (it "input-state-completion-cycle-edit-stays-behind-public-projections"
    "Completion cycling should commit an edit value, not raw apply-completion values."
    (let* ((state (input-state
                    :buffer "git ch --dry-run"
                    :cursor-pos 6
                    :suggestion " ignored"
                    :completion-index -1
                    :last-candidates '("checkout" "cherry-pick")))
           (selection (nshell.presentation::completion-cycle-selection-for-state
                       state
                       1
                       '("checkout" "cherry-pick")))
           (edit (nshell.presentation::completion-cycle-edit-for-selection selection))
           (committed (nshell.presentation::commit-completion-cycle-edit
                        state
                        edit)))
      (expect (fboundp 'nshell.presentation::%make-completion-cycle-selection) :to-be-truthy)
      (expect (nshell.presentation::%completion-cycle-selection-p selection) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%completion-cycle-selection-base-buffer) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::make-completion-cycle-selection) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::completion-cycle-selection-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::%completion-cycle-selection) :to-be-falsy)
      (expect "git ch --dry-run" :to-equal (nshell.presentation::completion-cycle-selection-base-buffer
                    selection))
      (expect 6 :to-equal (nshell.presentation::completion-cycle-selection-base-cursor
              selection))
      (expect 0 :to-equal (nshell.presentation::completion-cycle-selection-index selection))
      (expect "checkout" :to-equal (nshell.presentation::completion-cycle-selection-candidate
                    selection))
      (expect (fboundp 'nshell.presentation::%make-completion-cycle-edit) :to-be-truthy)
      (expect (nshell.presentation::%completion-cycle-edit-p edit) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%completion-cycle-edit-buffer) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::make-completion-cycle-edit) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::completion-cycle-edit-p) :to-be-falsy)
      (expect "git checkout --dry-run" :to-equal (nshell.presentation::completion-cycle-edit-buffer edit))
      (expect 13 :to-equal (nshell.presentation::completion-cycle-edit-cursor-pos edit))
      (expect 0 :to-equal (nshell.presentation::completion-cycle-edit-index edit))
      (expect "git ch --dry-run" :to-equal (nshell.presentation::completion-cycle-edit-base-buffer edit))
      (expect 6 :to-equal (nshell.presentation::completion-cycle-edit-base-cursor edit))
      (is-input-state committed
                      :buffer "git checkout --dry-run"
                      :cursor-pos 13
                      :suggestion nil
                      :completion-index 0
                      :completion-base-buffer "git ch --dry-run"
                      :completion-base-cursor 6)))

  ;; Retained: pins tab/tab/shift-tab over three candidates; gen-input-state leaves them nil.
  (it "input-state-tab-cycles-through-completion-candidates" (with-explicit-completion-cycle-bindings (let ((state (input-state
                    :buffer "g"
                    :cursor-pos 1
                    :completion-index -1
                    :last-candidates '("git" "grep" "go"))))
        (with-reduced-input-states state
            (((first-state first-output) :tab)
             ((second-state) :tab)
             ((reverse-state reverse-output) :shift-tab))
          (is-input-state first-state
                          :buffer "git "
                          :completion-index 0)
          (expect :complete :to-be first-output)
          (is-input-state second-state
                          :buffer "grep "
                          :completion-index 1)
          (is-input-state reverse-state
                          :buffer "git "
                          :completion-index 0)
          (expect :complete :to-be reverse-output)))))

  ;; Property: Repeated completion preserves its original buffer and cursor.
  (it "pbt-completion-cycle-retains-original-base" (with-explicit-completion-cycle-bindings (check-property (:trials 50)
        ((prefix (gen-shell-word :max-length 6))
         (tail (gen-shell-word :max-length 8)))
      (let* ((first-candidate (concatenate (quote string) prefix "a" tail))
             (second-candidate (concatenate (quote string) prefix "b" tail))
             (cursor (length prefix))
             (state (input-state :buffer prefix :cursor-pos cursor :completion-index -1
                                 :last-candidates (list first-candidate second-candidate))))
        (with-reduced-input-states state
            (((first-state) :tab)
             ((second-state) :tab))
          (and (string= (%fish-completed-word first-candidate)
                        (nshell.presentation:input-state-buffer first-state))
               (string= (%fish-completed-word second-candidate)
                        (nshell.presentation:input-state-buffer second-state))
               (string= prefix (nshell.presentation:input-state-completion-base-buffer first-state))
               (string= prefix
                        (nshell.presentation:input-state-completion-base-buffer
                         second-state))
               (= cursor (nshell.presentation:input-state-completion-base-cursor first-state))
               (= cursor (nshell.presentation:input-state-completion-base-cursor second-state))))))))

  ;; Property: Generated candidates cover reverse selection, base state and forward wrap.
  (it "pbt-input-state-reverse-completion-wraps" (with-explicit-completion-cycle-bindings (check-property (:trials 50)
        ((prefix (gen-shell-word :max-length 6))
         (first-candidate (gen-shell-word :max-length 10))
         (middle-candidate (gen-shell-word :max-length 10))
         (last-candidate (gen-shell-word :max-length 10)))
      (let* ((candidates (list first-candidate middle-candidate last-candidate))
             (state (input-state :buffer prefix :cursor-pos (length prefix)
                                 :completion-index -1
                                 :last-candidates candidates)))
        (and (%fresh-shift-tab-wraps-p state)
             (with-reduced-input-state (forward-state forward-output)
                 (reduce-once state :tab)
               (and (eq forward-output :complete)
                    (string= (%fish-completed-word first-candidate)
                             (nshell.presentation:input-state-buffer forward-state))
                    (= 0 (nshell.presentation:input-state-completion-index
                          forward-state)))))))))

  ;; Retained: fixed input for the fresh-cycle wrap regression; the selection mutation check
  ;; kills 6 mutants (old 5K/1S, new 6K).
  (it "input-state-shift-tab-wraps-to-last-candidate-on-fresh-cycle" (with-explicit-completion-cycle-bindings (expect t :to-be
            (%fresh-shift-tab-wraps-p
             (input-state
              :buffer "g"
              :cursor-pos 1
              :completion-index -1
              :last-candidates '("git" "grep" "go"))))))

  ;; Retained: pins completion-base-buffer 'git ch' across tab/tab/shift-tab; no base slot.
  (it "input-state-tab-completes-current-token-without-dropping-prefix" (with-explicit-completion-cycle-bindings (let ((state (input-state
                    :buffer "git ch"
                    :cursor-pos 6
                    :completion-index -1
                    :last-candidates '("checkout" "cherry-pick"))))
        (with-reduced-input-states state
            (((first-state first-output) :tab)
             ((second-state) :tab)
             ((reverse-state reverse-output) :shift-tab))
          (is-input-state first-state
                          :buffer "git checkout "
                          :cursor-pos 13
                          :completion-base-buffer "git ch")
          (expect :complete :to-be first-output)
          (is-input-state second-state
                          :buffer "git cherry-pick "
                          :cursor-pos 16)
          (is-input-state reverse-state
                          :buffer "git checkout "
                          :completion-index 0)
          (expect :complete :to-be reverse-output)))))

  ;; Retained: pins mid-line cursor 6 and suffix ' --dry-run'; gen-input-state has no base slot.
  (it "input-state-tab-completes-token-at-cursor-without-dropping-suffix" (with-explicit-completion-cycle-bindings (let ((state (input-state
                    :buffer "git ch --dry-run"
                    :cursor-pos 6
                    :completion-index -1
                    :last-candidates '("checkout" "cherry-pick"))))
        (with-reduced-input-states state
            (((first-state first-output) :tab)
             ((second-state) :tab))
          (is-input-state first-state
                          :buffer "git checkout --dry-run"
                          :cursor-pos 13
                          :completion-base-buffer "git ch --dry-run"
                          :completion-base-cursor 6)
          (expect :complete :to-be first-output)
          (is-input-state second-state
                          :buffer "git cherry-pick --dry-run"
                          :cursor-pos 16)))))

  ;; Property: Quoted completion preserves the delimiter and inserts spaces literally.
  (it "pbt-input-state-completion-preserves-opening-quotes" (with-explicit-completion-cycle-bindings (check-property (:trials 50)
        ((command (gen-shell-word :max-length 8))
         (prefix (gen-shell-word :max-length 6))
         (left (gen-shell-word :max-length 8))
         (right (gen-shell-word :max-length 8)))
      (let ((candidate (format nil "~a ~a" left right)))
        (every (lambda (quote-char)
                 (let* ((buffer (format nil "~a ~c~a" command quote-char prefix))
                        (expected (let ((word (format nil "~a ~c~a" command quote-char candidate)))
                                    (if (string= candidate (%fish-completed-word candidate))
                                        word
                                        (format nil "~a~c " word quote-char))))
                        (state (input-state :buffer buffer :cursor-pos (length buffer)
                                            :completion-index -1
                                            :last-candidates (list candidate))))
                   (multiple-value-bind (next output) (reduce-once state :tab)
                     (and (eq output :complete)
                          (string= expected (nshell.presentation:input-state-buffer next))
                          (= (length expected) (nshell.presentation:input-state-cursor-pos next))
                          (equal buffer
                                 (nshell.presentation:input-state-completion-base-buffer
                                  next))))))
               (list #\" #\'))))))

  ;; Retained: fixes last-candidates and completion-base-*; gen-input-state never creates a session.
  (it "input-state-tab-completes-quoted-token-without-dropping-opening-quote" (with-explicit-completion-cycle-bindings (let ((state (input-state
                  :buffer "echo \"he"
                  :cursor-pos 8
                  :completion-index -1
                  :last-candidates '("hello world" "hello there"))))
      (multiple-value-bind (new-state output) (reduce-once state :tab)
        (is-input-state new-state
                        :buffer "echo \"hello world\" "
                        :cursor-pos 19
                        :completion-base-buffer "echo \"he"
                        :completion-base-cursor 8)
        (expect :complete :to-be output)))))

  ;; Retained: fixes the closing-quote buffer and completion-base-cursor; no generated session.
  (it "input-state-tab-completes-closed-quoted-token-without-dropping-closing-quote" (with-explicit-completion-cycle-bindings (let ((state (input-state
                  :buffer "echo \"he\""
                  :cursor-pos 9
                  :completion-index -1
                  :last-candidates '("hello world" "hello there"))))
      (multiple-value-bind (new-state output) (reduce-once state :tab)
        (is-input-state new-state
                        :buffer "echo \"hello world\" "
                        :cursor-pos 19
                        :completion-base-buffer "echo \"he\""
                        :completion-base-cursor 9)
        (expect :complete :to-be output)))))

  ;; Retained: fixes the single-quote context and raw-space buffer; no generated session.
  (it "input-state-tab-completes-single-quoted-token-without-escaping-spaces" (with-explicit-completion-cycle-bindings (let ((state (input-state
                  :buffer "echo 'he"
                  :cursor-pos 8
                  :completion-index -1
                  :last-candidates '("hello world" "hello there"))))
      (multiple-value-bind (new-state output) (reduce-once state :tab)
        (is-input-state new-state
                        :buffer "echo 'hello world' "
                        :cursor-pos 19
                        :completion-base-buffer "echo 'he"
                        :completion-base-cursor 8)
        (expect :complete :to-be output)))))

  ;; Retained: pins make-candidate identity and descriptions; gen-shell-word yields plain strings.
  (it "input-state-tab-cycles-structured-completion-candidates" (with-explicit-completion-cycle-bindings (let* ((status (nshell.domain.completion:make-candidate
                    "status"
                    :kind :command
                    :description "show working tree status"
                    :score 10))
           (stash (nshell.domain.completion:make-candidate
                   "stash"
                   :kind :command
                   :description "store local modifications"
                   :score 9))
           (candidates (list status stash))
             (state (input-state
                     :buffer "git st"
                     :cursor-pos 6
                     :completion-index -1
                     :last-candidates candidates)))
        (with-reduced-input-states state
            (((first-state first-output) :tab)
             ((second-state second-output) :tab)
             ((reverse-state reverse-output) :shift-tab))
          (is-input-state first-state
                          :buffer "git status "
                          :cursor-pos 11)
          (expect :complete :to-be first-output)
          (expect candidates :to-be (nshell.presentation:input-state-last-candidates first-state))
          (expect "show working tree status" :to-equal (nshell.domain.completion:candidate-description
                        (first (nshell.presentation:input-state-last-candidates first-state))))
          (is-input-state second-state
                          :buffer "git stash "
                          :cursor-pos 10)
          (expect :complete :to-be second-output)
          (expect candidates :to-be (nshell.presentation:input-state-last-candidates second-state))
          (is-input-state reverse-state
                          :buffer "git status "
                          :completion-index 0)
          (expect :complete :to-be reverse-output)))))

  ;; Retained: pins the literal escapes '\ ' and '\#'; gen-shell-word excludes space and #.
  (it "input-state-tab-shell-escapes-completion-candidate" (with-explicit-completion-cycle-bindings (let ((state (input-state
                  :buffer "cat my"
                  :cursor-pos 6
                  :completion-index -1
                  :last-candidates '("my file.txt" "my#script"))))
      (multiple-value-bind (first-state first-output) (reduce-once state :tab)
        (is-input-state first-state
                        :buffer "cat my\\ file.txt "
                        :cursor-pos 17
                        :completion-base-buffer "cat my"
                        :completion-base-cursor 6)
        (expect :complete :to-be first-output)
        (multiple-value-bind (second-state) (reduce-once first-state :tab)
          (is-input-state second-state
                          :buffer "cat my\\#script "
                          :cursor-pos 15))))))

  ;; Retained: pins a pre-escaped '\ ' in the token; gen-prompt-text's alphabet excludes backslash.
  (it "input-state-tab-replaces-token-with-escaped-space" (with-explicit-completion-cycle-bindings (let ((state (input-state
                  :buffer "cat my\\ file"
                  :cursor-pos 12
                  :completion-index -1
                  :last-candidates '("my file.txt" "my file.md"))))
      (multiple-value-bind (new-state output) (reduce-once state :tab)
        (is-input-state new-state
                        :buffer "cat my\\ file.txt "
                        :cursor-pos 17
                        :completion-base-buffer "cat my\\ file"
                        :completion-base-cursor 12)
        (expect :complete :to-be output))))))
