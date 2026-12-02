(in-package #:nshell/test)

(defun check-redo-typed-line (line)
  (let ((state (apply-key-events-to-input-state
                (input-state)
                (loop for char across line collect (input-key-event :char char)))))
    (multiple-value-bind (undone undo-output) (reduce-once state :ctrl-underscore)
      (and (eq :suggest-update undo-output)
           (string= (subseq line 0 (1- (length line)))
                    (nshell.presentation:input-state-buffer undone))
           (= (1- (length line)) (nshell.presentation:input-state-cursor-pos undone))
           (multiple-value-bind (redone redo-output) (reduce-once undone :alt-r)
             (and (eq :suggest-update redo-output)
                  (string= line (nshell.presentation:input-state-buffer redone))
                  (= (length line) (nshell.presentation:input-state-cursor-pos redone))))))))
(describe "input-state-tests"
  ;; Property: Undo restores the buffer and cursor before a character insertion.
  (it "pbt-insertion-undo-restores-state"
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 1 :max-length 10))
         (right (gen-shell-word :min-length 1 :max-length 10)))
      (let* ((buffer (concatenate (quote string) left right))
             (cursor (length left))
             (state (input-state :buffer buffer :cursor-pos cursor)))
        (multiple-value-bind (edited output) (reduce-once state :char #\X)
          (multiple-value-bind (undone undo-output) (reduce-once edited :ctrl-underscore)
            (and (eq :suggest-update output)
                 (eq :suggest-update undo-output)
                 (string= (concatenate (quote string) left "X" right)
                          (nshell.presentation:input-state-buffer edited))
                 (= (1+ cursor) (nshell.presentation:input-state-cursor-pos edited))
                 (string= buffer (nshell.presentation:input-state-buffer undone))
                 (= cursor (nshell.presentation:input-state-cursor-pos undone))))))))

  ;; Property: Undo restores an arbitrary lowercase word after upcasing it.
  (it "pbt-upcase-word-undo"
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-be
              (nshell.presentation::input-dispatch-set-binding "alt-u" "upcase-word"))
      (flet ((check-word (word)
               (let* ((buffer (concatenate (quote string) "echo " word))
                      (state (input-state :buffer buffer :cursor-pos 5)))
                 (multiple-value-bind (upcased output) (reduce-once state :alt-u)
                   (multiple-value-bind (undone undo-output) (reduce-once upcased :ctrl-underscore)
                     (and (eq :suggest-update output)
                          (eq :suggest-update undo-output)
                          (string= (concatenate (quote string) "echo "
                                                (map (quote string)
                                                     (lambda (char)
                                                       (code-char (- (char-code char) 32)))
                                                     word))
                                   (nshell.presentation:input-state-buffer upcased))
                          (string= buffer (nshell.presentation:input-state-buffer undone))
                          (= 5 (nshell.presentation:input-state-cursor-pos undone))))))))
        (expect t :to-be (check-word "hello"))
        (check-property (:trials 50)
            ((word (gen-string :min-length 1 :max-length 10
                               :characters "abcdefghijklmnopqrstuvwxyz")))
          (check-word word)))))

  ;; Property: A new insertion after undo clears redo and leaves the new edit intact.
  (it "pbt-insertion-after-undo-clears-redo"
    (check-property (:trials 50)
        ((word (gen-shell-word :min-length 1 :max-length 10)))
      (let ((state (input-state :buffer word :cursor-pos (length word))))
        (multiple-value-bind (edited edit-output) (reduce-once state :char #\X)
          (multiple-value-bind (undone undo-output) (reduce-once edited :ctrl-underscore)
            (multiple-value-bind (changed changed-output) (reduce-once undone :char #\Y)
              (multiple-value-bind (redone redo-output) (reduce-once changed :alt-r)
                (and (eq :suggest-update edit-output)
                     (string= (concatenate (quote string) word "X")
                              (nshell.presentation:input-state-buffer edited))
                     (= (1+ (length word))
                        (nshell.presentation:input-state-cursor-pos edited))
                     (eq :suggest-update undo-output)
                     (string= word (nshell.presentation:input-state-buffer undone))
                     (= (length word) (nshell.presentation:input-state-cursor-pos undone))
                     (consp (nshell.presentation::input-state-redo-stack undone))
                     (eq :suggest-update changed-output)
                     (null (nshell.presentation::input-state-redo-stack changed))
                     (eq :none redo-output)
                     (string= (concatenate (quote string) word "Y")
                              (nshell.presentation:input-state-buffer redone))
                     (= (1+ (length word))
                        (nshell.presentation:input-state-cursor-pos redone))))))))))

  ;; Retained: transpose-words records the :undo-stack; gen-input-state leaves :undo-stack nil.
  (it "input-state-alt-t-participates-in-undo"
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-t" "transpose-words"))
      (let ((state (input-state :buffer "echo one two" :cursor-pos 12)))
        (with-reduced-input-state (transposed) (reduce-once state :alt-t)
          (with-reduced-input-state (undone output) (reduce-once transposed :ctrl-underscore)
            (is-input-state undone :buffer "echo one two" :cursor-pos 12)
            (expect :suggest-update :to-be output))))))

  ;; Retained: fixes :completion-index 2 and a non-EOL :suggestion; gen-input-state resets both.
  (it "input-state-alt-u-upcases-word-at-cursor"
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-u" "upcase-word"))
      (let ((state (completion-session-state
                  :buffer "echo hello world"
                  :cursor-pos 5
                  :completion-index 2
                  :suggestion " ignored")))
        (with-expected-input-state-reduction (new-state output)
            state
            (reduce-once state :alt-u)
            :suggest-update
            (:buffer "echo HELLO world"
             :cursor-pos 10
             :completion-index -1
             :suggestion nil)))))

  ;; Every case here applies a single alt-case reduction and checks the
  ;; resulting buffer/cursor; only which key, which case transform, and what
  ;; counts as a word boundary differ per case.
  ;; Retained: rows pin quoted/operator text; gen-prompt-text excludes " and |.
  (it-each (("downcases the next word after the cursor"
             "echo   WORLD tail" 4 :alt-l
             "echo   world tail" 12)
            ("capitalizes a quoted token"
             "echo \"HELLO world\" tail" 5 :alt-c
             "echo \"Hello world\" tail" 18)
            ("treats shell operators as word boundaries"
             "echo one|two" 8 :alt-u
             "echo one|TWO" 12)) "input-state-alt-case ~A" (description buffer cursor key expected-buffer expected-cursor) (declare (ignore description)) (with-fresh-input-dispatch-bindings (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-u" "upcase-word")) (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-l" "downcase-word")) (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-c" "capitalize-word")) (let ((state (input-state :buffer buffer :cursor-pos cursor)))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state key)
          :suggest-update
          (:buffer expected-buffer :cursor-pos expected-cursor)))))

  ;; Retained: the literal "   |" is outside gen-prompt-text's alphabet; the no-op inputs are fixed.
  (it "input-state-alt-case-noops-without-word" (with-fresh-input-dispatch-bindings (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-u" "upcase-word")) (with-expected-noop-input-state-reductions (new-state output)
        :alt-u
        (list (input-state :buffer "" :cursor-pos 0)
              (input-state :buffer "   |" :cursor-pos 4)))))

  ;; Retained: builds :undo-stack from three :char edits; gen-input-state leaves :undo-stack nil.
  (it "input-state-ctrl-underscore-undoes-last-edit"
    (let ((state (apply-key-events-to-input-state
                  (input-state)
                  (list (input-key-event :char #\a)
                        (input-key-event :char #\b)
                        (input-key-event :char #\c)))))
      (with-expected-input-state-reduction (new-state output)
          state
          (reduce-once state :ctrl-underscore)
          :suggest-update
          (:buffer "ab" :cursor-pos 2))))

  ;; Property: Redo restores a typed line after undoing its last character.
  (it "input-state-alt-r-redoes-undone-edit"
    (expect t :to-be (check-redo-typed-line "abc")))

  (it "pbt-redo-restores-typed-line"
    (check-property (:trials 50)
        ((line (gen-shell-word :min-length 1 :max-length 10)))
      (check-redo-typed-line line)))

  ;; Retained: the a,b,c then Ctrl-B sequence needs :undo-stack; gen-input-state leaves it nil.
  (it "input-state-navigation-is-not-an-undo-step"
    (let ((typed (apply-key-events-to-input-state
                  (input-state)
                  (list (input-key-event :char #\a)
                        (input-key-event :char #\b)
                        (input-key-event :char #\c)))))
      (with-reduced-input-state (moved) (reduce-once typed :ctrl-b)
        (with-reduced-input-state (edited) (reduce-once moved :char #\X)
          (with-reduced-input-state (undone output) (reduce-once edited :ctrl-underscore)
            (is-input-state undone :buffer "abc" :cursor-pos 2)
            (expect :suggest-update :to-be output))))))

  ;; Retained: redo invalidation needs :undo-stack and :redo-stack; gen-input-state leaves both nil.
  (it "input-state-new-edit-clears-redo-stack"
    (let ((state (apply-key-events-to-input-state
                  (input-state)
                  (list (input-key-event :char #\a)
                        (input-key-event :char #\b)))))
      (with-reduced-input-state (undone) (reduce-once state :ctrl-underscore)
        (with-reduced-input-state (edited) (reduce-once undone :char #\X)
          (with-reduced-input-state (redone output) (reduce-once edited :alt-r)
            (is-input-state redone :buffer "aX" :cursor-pos 2)
            (expect :none :to-be output))))))

  ;; Retained: kill then undo/redo needs :undo-stack/:redo-stack; gen-input-state leaves both nil.
  (it "input-state-kill-and-yank-participate-in-undo-redo"
    (let ((state (input-state :buffer "echo one two" :cursor-pos 12)))
      (with-reduced-input-state (killed) (reduce-once state :ctrl-w)
        (with-reduced-input-state (undone undo-output) (reduce-once killed :ctrl-underscore)
          (is-input-state undone :buffer "echo one two" :cursor-pos 12)
          (expect :suggest-update :to-be undo-output)
          (with-reduced-input-state (redone redo-output) (reduce-once undone :alt-r)
            (is-input-state redone :buffer "echo one " :cursor-pos 9)
            (expect :suggest-update :to-be redo-output)))))))
