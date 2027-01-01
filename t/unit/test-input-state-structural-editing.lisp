(in-package #:nshell/test)

(describe "Structural list transformations"
  (it "wraps, splices, slurps and barfs whole forms"
    (dolist (atom '("alpha" "日本語" "\"a b\"" "'abc" "(list 1 2)"))
      (let* ((flat (format nil "(list ~a beta)" atom))
             (wrapped (format nil "(list (~a) beta)" atom))
             (nested (format nil "(list (~a beta))" atom)))
        (dolist (row (list (list flat 6 :alt-ctrl-down wrapped)
                           (list wrapped 7 :alt-ctrl-up flat)
                           (list wrapped 7 :alt-ctrl-right nested)
                           (list nested 7 :alt-ctrl-left wrapped)))
          (destructuring-bind (before pos key after) row
            (multiple-value-bind (result action)
                (reduce-once (input-state :buffer before :cursor-pos pos) key)
              (expect :suggest-update :to-be action)
              (expect after :to-equal (nshell.presentation:input-state-buffer result))
              (let ((undone (nshell.presentation::undo-input-state result)))
                (is-input-state undone :buffer before :cursor-pos pos))))))))
  (it "supports both normal mode bindings and undoes each edit in one step"
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t)
            (flat "(list alpha beta)")
            (wrapped "(list (alpha) beta)")
            (nested "(list (alpha beta))"))
        (dolist (row (list (list flat 6 :alt-ctrl-down #\j wrapped 7)
                           (list wrapped 7 :alt-ctrl-up #\k flat 6)
                           (list wrapped 7 :alt-ctrl-right #\l nested 7)
                           (list nested 7 :alt-ctrl-left #\h wrapped 7)))
          (destructuring-bind (before pos arrow letter after point) row
            (let ((state (input-state :buffer before :cursor-pos pos :mode :vi-command)))
              (dolist (result (list (reduce-once-state state arrow)
                                    (reduce-once-state (reduce-once-state state :char #\g)
                                                       :char letter)))
                (is-input-state result :buffer after :cursor-pos point :mode :vi-command)
                (is-input-state (reduce-once-state result :char #\u)
                                :buffer before :cursor-pos pos :mode :vi-command))))))))
  (it "keeps g motions on shell commands and consumes g after a refused edit"
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (dolist (text '("echo alpha" "(list alpha" "(list \"abc\")"))
          (let* ((state (input-state :buffer text :cursor-pos 8 :mode :vi-command))
                 (pending (reduce-once-state state :char #\g))
                 (result (reduce-once-state pending :char #\h)))
            (is-input-state result :buffer text :mode :vi-command
                            :cursor-pos (if (char= (char text 0) #\() 8 7))
            (expect nil :to-be (nshell.presentation::%vi-pending-kind result)))))))
  (it "preserves token boundaries when moving a closing parenthesis"
    (dolist (row '(("((a)b)" :alt-ctrl-right "((a b))")
                   ("((a b)c)" :alt-ctrl-left "((a) b c)")
                   ("((a))" :alt-ctrl-left "(() a)")))
      (destructuring-bind (before key after) row
        (let ((result (reduce-once (input-state :buffer before :cursor-pos 2) key)))
          (is-input-state result :buffer after :cursor-pos 2)))))
  (it "leaves strings and comments alone when editing their contents"
    (dolist (buffer '("(list (\"abc\") beta)" "(list (;abc
a) beta)" "(list (#|abc|# a) beta)"))
      (dolist (key '(:alt-ctrl-up :alt-ctrl-down :alt-ctrl-left :alt-ctrl-right))
        (let* ((pos (position #\b buffer))
               (result (reduce-once (input-state :buffer buffer :cursor-pos pos) key)))
          (is-input-state result :buffer buffer :cursor-pos pos)))))
  (it "preserves incomplete forms and leaves bare commands untouched"
    (dolist (buffer '("(list alpha" "echo hello" ")"))
      (dolist (key '(:alt-ctrl-up :alt-ctrl-down :alt-ctrl-left :alt-ctrl-right))
        (let ((result (reduce-once (input-state :buffer buffer :cursor-pos 1) key)))
          (is-input-state result :buffer buffer :cursor-pos 1))))))

(describe "input-state-structural-editing-tests"
  ;; Property: Moving forward and backward restores the symbol start.
  (it "pbt-sexp-navigation-round-trip"
    (check-property (:trials 50)
        ((first-length (gen-in-range 1 16))
         (second-length (gen-in-range 1 16)))
      (let* ((first (make-string first-length :initial-element #\a))
             (second (make-string second-length :initial-element #\b))
             (buffer (format nil "(list ~a ~a)" first second))
             (state (input-state :buffer buffer :cursor-pos 6)))
        (multiple-value-bind (forward forward-output) (reduce-once state :alt-ctrl-f)
          (multiple-value-bind (backward backward-output) (reduce-once forward :alt-ctrl-b)
            (and (eq forward-output :redraw)
                 (eq backward-output :redraw)
                 (= (+ 6 first-length) (nshell.presentation:input-state-cursor-pos forward))
                 (= 6 (nshell.presentation:input-state-cursor-pos backward))
                 (string= buffer (nshell.presentation:input-state-buffer backward))))))))

  ;; Property: navigation enters and exits generated and fixed list forms.
  (it "sexp-navigation-moves-forward-backward-and-between-list-levels"
    (flet ((valid-p (first second)
             (let* ((buffer (format nil "(list ~a ~a)" first second))
                    (state (input-state :buffer buffer :cursor-pos 6)))
               (multiple-value-bind (forward forward-output) (reduce-once state :alt-ctrl-f)
                 (multiple-value-bind (backward backward-output) (reduce-once forward :alt-ctrl-b)
                   (multiple-value-bind (entered enter-output)
                       (reduce-once (input-state :buffer buffer :cursor-pos 0) :alt-ctrl-d)
                     (multiple-value-bind (exited exit-output) (reduce-once entered :alt-ctrl-u)
                       (and (eq forward-output :redraw)
                            (eq backward-output :redraw)
                            (eq enter-output :redraw)
                            (eq exit-output :redraw)
                            (string= buffer (nshell.presentation:input-state-buffer forward))
                            (string= buffer (nshell.presentation:input-state-buffer backward))
                            (= (+ 6 (length first)) (nshell.presentation:input-state-cursor-pos forward))
                            (= 6 (nshell.presentation:input-state-cursor-pos backward))
                            (= 1 (nshell.presentation:input-state-cursor-pos entered))
                            (= (length buffer) (nshell.presentation:input-state-cursor-pos exited))))))))))
      (expect (valid-p "alpha" "beta") :to-be-truthy)
      (check-property (:trials 50)
          ((first-length (gen-in-range 1 16))
           (second-length (gen-in-range 1 16)))
        (valid-p (make-string first-length :initial-element #\a)
                 (make-string second-length :initial-element #\b)))))

  ;; Retained: reader-form parens plus the external marker cell; gen-prompt-text excludes parens.
  (it "sexp-navigation-scans-without-evaluating-reader-forms"
    (let ((marker nil)
          (state (input-state :buffer "(progn (setq marker t))"
                              :cursor-pos 1)))
      (with-reduced-input-state (moved output)
          (reduce-once state :alt-ctrl-f)
        (is-input-state moved :buffer "(progn (setq marker t))" :cursor-pos 6)
        (expect :redraw :to-be output)
        (expect marker :to-be-null))))

  ;; Property: Deleting and yanking a generated symbol restores the input.
  (it "pbt-delete-sexp-and-yank-round-trip"
    (check-property (:trials 50)
        ((first-length (gen-in-range 1 16))
         (second-length (gen-in-range 1 16)))
      (let* ((first (make-string first-length :initial-element #\a))
             (second (make-string second-length :initial-element #\b))
             (buffer (format nil "~a ~a" first second))
             (state (input-state :buffer buffer :cursor-pos 0)))
        (multiple-value-bind (deleted delete-output) (reduce-once state :alt-ctrl-k)
          (multiple-value-bind (restored yank-output) (reduce-once deleted :ctrl-y)
            (and (eq delete-output :suggest-update)
                 (string= (format nil " ~a" second)
                          (nshell.presentation:input-state-buffer deleted))
                 (eq yank-output :suggest-update)
                 (string= buffer (nshell.presentation:input-state-buffer restored))
                 (= first-length (nshell.presentation:input-state-cursor-pos restored))))))))

  ;; Retained: :kill-ring "alpha" is linked to the deleted span; gen-input-state's ring is random.
  (it "delete-sexp-kills-the-selected-expression-and-yank-restores-it"
    (let ((state (input-state :buffer "alpha beta" :cursor-pos 0)))
      (with-reduced-input-state (deleted delete-output)
          (reduce-once state :alt-ctrl-k)
        (is-input-state deleted
                        :buffer " beta"
                        :cursor-pos 0
                        :kill-ring '("alpha"))
        (expect :suggest-update :to-be delete-output)
        (with-reduced-input-state (yanked yank-output)
            (reduce-once deleted :ctrl-y)
          (is-input-state yanked
                          :buffer "alpha beta"
                          :cursor-pos 5
                          :kill-ring '("alpha"))
          (expect :suggest-update :to-be yank-output)))
      (with-reduced-input-state (deleted delete-output)
          (reduce-once (input-state :buffer "alpha beta" :cursor-pos 5)
                       :alt-ctrl-delete)
        (is-input-state deleted
                        :buffer " beta"
                        :cursor-pos 0
                        :kill-ring '("alpha"))
        (expect :suggest-update :to-be delete-output))))

  ;; Retained: needs string/comment parens, ; and newline; gen-prompt-text excludes them.
  (it "sexp-scanning-keeps-string-and-comment-delimiters-opaque"
    (let* ((buffer (concatenate 'string
                                "(list \"(fake)\" ; ) ignored"
                                (string #\Newline)
                                " tail)"))
           (literal-start (search "\"(fake)\"" buffer))
           (comment-start (search ";" buffer))
           (comment-paren (search ")" buffer :start2 comment-start))
           (tail-start (search "tail" buffer)))
      (with-reduced-input-state (after-string string-output)
          (reduce-once (input-state :buffer buffer
                                    :cursor-pos (1+ literal-start))
                       :alt-ctrl-f)
        (is-input-state after-string
                        :buffer buffer
                        :cursor-pos (+ literal-start (length "\"(fake)\"")))
        (expect :redraw :to-be string-output))
      (with-reduced-input-state (after-comment comment-output)
          (reduce-once (input-state :buffer buffer
                                    :cursor-pos comment-paren)
                       :alt-ctrl-f)
        (is-input-state after-comment
                        :buffer buffer
                        :cursor-pos (+ tail-start (length "tail")))
        (expect :redraw :to-be comment-output))))

  ;; Retained: needs the "|symbol(paren)|" escaped symbol; gen-prompt-text excludes | and parens.
  (it "sexp-scanning-keeps-parentheses-inside-escaped-symbols-opaque"
    (let* ((buffer "|symbol(paren)| tail")
           (cursor (search "(" buffer))
           (escaped-end (1+ (search "|" buffer :start2 1))))
      (with-reduced-input-state (moved output)
          (reduce-once (input-state :buffer buffer :cursor-pos cursor)
                       :alt-ctrl-f)
        (is-input-state moved :buffer buffer :cursor-pos escaped-end)
        (expect :redraw :to-be output))))

  ;; Retained: "(echo (inner))" with cursors in/outside the island; gen-prompt-text has no parens.
  (it "command-island-delimiters-do-not-produce-host-structure-actions"
    (let* ((buffer "(echo (inner))")
           (cursor (search "inner" buffer))
           (state (input-state :buffer buffer :cursor-pos cursor)))
      (with-reduced-input-state (unchanged output)
          (reduce-once state :alt-ctrl-f)
        (is-input-state unchanged :buffer buffer :cursor-pos cursor)
        (expect :none :to-be output)))
    (let ((buffer "(echo (inner))"))
      (with-reduced-input-state (outside output)
          (reduce-once (input-state :buffer buffer :cursor-pos 0) :alt-ctrl-f)
        (is-input-state outside :buffer buffer :cursor-pos (length buffer))
        (expect :redraw :to-be output))))

  ;; Retained: needs incomplete "(list alpha" and stray ")" inputs; gen-prompt-text excludes parens.
  (it "incomplete-and-invalid-inputs-do-not-change"
    (with-reduced-input-state (incomplete incomplete-output)
        (reduce-once (input-state :buffer "(list alpha" :cursor-pos 6)
                     :alt-ctrl-f)
      (is-input-state incomplete :buffer "(list alpha" :cursor-pos 6)
      (expect :none :to-be incomplete-output))
    (with-reduced-input-state (invalid invalid-output)
        (reduce-once (input-state :buffer ")" :cursor-pos 0)
                     :alt-ctrl-f)
      (is-input-state invalid :buffer ")" :cursor-pos 0)
      (expect :none :to-be invalid-output)))

  ;; Retained: alt-ctrl-f/b/u/d/k/delete form a dispatch-table literal; not an input relation.
  (it "structural-action-bindings-are-valid-and-match-terminal-keys"
    (let ((valid-keys (nshell.presentation::input-dispatch-valid-key-names))
          (valid-actions (nshell.presentation::input-dispatch-valid-action-names)))
      (expect :forward-sexp :to-be
              (nshell.presentation::input-dispatch-binding-action-name :alt-ctrl-f))
      (expect :backward-sexp :to-be
              (nshell.presentation::input-dispatch-binding-action-name :alt-ctrl-b))
      (expect :up-list :to-be
              (nshell.presentation::input-dispatch-binding-action-name :alt-ctrl-u))
      (expect :down-list :to-be
              (nshell.presentation::input-dispatch-binding-action-name :alt-ctrl-d))
      (expect :delete-forward-sexp :to-be
              (nshell.presentation::input-dispatch-binding-action-name :alt-ctrl-k))
      (expect :delete-backward-sexp :to-be
              (nshell.presentation::input-dispatch-binding-action-name :alt-ctrl-delete))
      (expect (member "alt-ctrl-delete" valid-keys :test #'string=) :to-be-truthy)
      (expect (member "shift-alt-ctrl-right" valid-keys :test #'string=) :to-be-truthy)
      (expect (member "forward-sexp" valid-actions :test #'string=) :to-be-truthy)
      (expect (member "delete-backward-sexp" valid-actions :test #'string=) :to-be-truthy)))

  ;; Retained: The literal terminal escape sequences must decode to their specified keys.
  (it "terminal-decoder-recognizes-meta-control-letter-and-delete-chords"
    (dolist (case '((2 :alt-ctrl-b)
                    (4 :alt-ctrl-d)
                    (6 :alt-ctrl-f)
                    (11 :alt-ctrl-k)
                    (21 :alt-ctrl-u)))
      (let ((event
              (single-key-event-from-string
               (esc-sequence (string (code-char (first case)))))))
        (expect (second case) :to-be
                (nshell.domain.input:key-event-type event))))
    (let ((event (single-key-event-from-string (esc-sequence "[3;7~"))))
      (expect :alt-ctrl-delete :to-be
              (nshell.domain.input:key-event-type event))))

  ;; Retained: literal "[1;7C", "[1;7D", "[1;8C", "[1;8D" fix the four arrow key names.
  (it "terminal-decoder-preserves-modified-arrow-key-names"
    (dolist (case '(("[1;7C" :alt-ctrl-right)
                    ("[1;7D" :alt-ctrl-left)
                    ("[1;8C" :shift-alt-ctrl-right)
                    ("[1;8D" :shift-alt-ctrl-left)))
      (let ((event (single-key-event-from-string (esc-sequence (first case)))))
        (expect (second case) :to-be
                (nshell.domain.input:key-event-type event))))))

(it "G08 nested structural editing restores killed expressions"
  (flet ((apply-types (state types)
           (apply-key-events-to-input-state state (mapcar #'input-key-event types)))
         (type-text (state text)
           (apply-key-events-to-input-state state (map 'list (lambda (char) (input-key-event :char char)) text))))
    (let* ((first (apply-types (input-state :buffer "(list (list G08_CHILD G08_TARGET) G08_AFTER)" :cursor-pos 44)
                               '(:ctrl-a :alt-ctrl-d :alt-ctrl-f :alt-ctrl-f :alt-ctrl-b :alt-ctrl-d :alt-ctrl-f :alt-ctrl-f :alt-ctrl-k :ctrl-e)))
           (second (apply-types first '(:ctrl-a :alt-ctrl-d :alt-ctrl-f :alt-ctrl-f :alt-ctrl-b :alt-ctrl-d :alt-ctrl-f :alt-ctrl-f :ctrl-f :ctrl-y :alt-ctrl-u :alt-ctrl-f :alt-ctrl-b)))
           (intermediate second)
           (second (apply-types second '(:ctrl-e :ctrl-b)))
           (second (apply-types (type-text second " G08_NEW") '(:ctrl-e)))
           (third-killed (apply-types (input-state :buffer "(+ G08_BW_LEFT G08_BW_KILL G08_BW_RIGHT)" :cursor-pos 40)
                                     '(:ctrl-a :alt-ctrl-d :alt-ctrl-f :alt-ctrl-f :alt-ctrl-f :alt-ctrl-delete)))
           (third (apply-types third-killed '(:ctrl-y :ctrl-e :ctrl-b)))
           (third (apply-types (type-text third " G08_BW_NEW") '(:ctrl-e))))
      (expect (nshell.presentation:input-state-cursor-pos intermediate) :to-equal 0)
      (expect "(list (list G08_CHILD ) G08_AFTER)" :to-equal (nshell.presentation:input-state-buffer first))
      (expect "(list (list G08_CHILD G08_TARGET) G08_AFTER G08_NEW)" :to-equal (nshell.presentation:input-state-buffer second))
      (expect "(+ G08_BW_LEFT  G08_BW_RIGHT)" :to-equal (nshell.presentation:input-state-buffer third-killed))
      (expect "(+ G08_BW_LEFT G08_BW_KILL G08_BW_RIGHT G08_BW_NEW)" :to-equal (nshell.presentation:input-state-buffer third)))))

(describe "sexp-structural-editing-list-ownership"
  (it "keeps every expression after finding the innermost list"
    ;; "(((())))" with the cursor inside all four lists: every expression matches,
    ;; so the filtered list shares all of its conses with EXPRESSIONS. SBCL only
    ;; drops elements from four on; shorter lists are reordered in place.
    (let* ((expressions
             (loop for depth below 4
                   collect (nshell.presentation::%make-sexp-structural-expression
                            depth (- 8 depth) :list depth (1+ depth)
                            (- 7 depth) (- 8 depth))))
           (before (copy-list expressions)))
      (expect (nshell.presentation::%sexp-innermost-list-containing expressions 4)
              :to-be (fourth before))
      (expect expressions :to-equal before))))
