(in-package #:nshell/test)

(defun %sudo-toggle-case (kind tail cursor-seed)
  (let* ((line (ecase kind
                 (:command "sudo")
                 (:prefix (concatenate (quote string) "sudo " tail))
                 (:plain tail)))
         (cursor (min cursor-seed (length line)))
         (first-buffer (ecase kind
                         (:command "")
                         (:prefix tail)
                         (:plain (concatenate (quote string) "sudo " line))))
         (first-cursor (ecase kind
                         (:command 0)
                         (:prefix (max 0 (- cursor 5)))
                         (:plain (+ cursor 5))))
         (second-buffer (ecase kind
                          (:command "sudo ")
                          ((:prefix :plain) line)))
         (second-cursor (ecase kind
                          (:command 5)
                          (:prefix (+ first-cursor 5))
                          (:plain cursor)))
         (state (input-state :buffer line :cursor-pos cursor)))
    (with-reduced-input-state (first first-output) (reduce-once state :alt-s)
      (with-reduced-input-state (second second-output) (reduce-once first :alt-s)
        (and (eq :suggest-update first-output)
             (string= first-buffer (nshell.presentation:input-state-buffer first))
             (= first-cursor (nshell.presentation:input-state-cursor-pos first))
             (eq :suggest-update second-output)
             (string= second-buffer (nshell.presentation:input-state-buffer second))
             (= second-cursor (nshell.presentation:input-state-cursor-pos second)))))))

(describe "input-state-tests"
  ;; Property: generated inputs check end and ctrl e only accept suggestion at eol.
  (it "pbt-input-state-end-and-ctrl-e-only-accept-suggestion-at-eol"
    "End and Ctrl-E preserve autosuggestions until the cursor is already at EOL."
    (check-property (:trials 50)
        ((line (gen-prompt-text :min-length 1 :max-length 24))
         (cursor-seed (gen-in-range 0 24) nil)
         (suggestion (gen-prompt-text :min-length 1 :max-length 12)))
      (let* ((cursor (min cursor-seed (length line)))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor
                     :suggestion suggestion)))
        (with-reduced-input-state (end-state end-output) (reduce-once state :end)
          (with-reduced-input-state (ctrl-e-state ctrl-e-output)
              (reduce-once state :ctrl-e)
            (let ((at-eol (= cursor (length line))))
              (and (eq end-output ctrl-e-output)
                   (string= (nshell.presentation:input-state-buffer end-state)
                            (nshell.presentation:input-state-buffer ctrl-e-state))
                   (if at-eol
                       (and (= (length (concatenate 'string line suggestion))
                               (nshell.presentation:input-state-cursor-pos end-state))
                            (= (nshell.presentation:input-state-cursor-pos end-state)
                               (nshell.presentation:input-state-cursor-pos ctrl-e-state))
                            (null (nshell.presentation:input-state-suggestion end-state))
                            (null (nshell.presentation:input-state-suggestion ctrl-e-state))
                            (string= (concatenate 'string line suggestion)
                                     (nshell.presentation:input-state-buffer end-state)))
                       (and (= (length line)
                               (nshell.presentation:input-state-cursor-pos end-state))
                            (= (nshell.presentation:input-state-cursor-pos end-state)
                               (nshell.presentation:input-state-cursor-pos ctrl-e-state))
                            (string= line
                                     (nshell.presentation:input-state-buffer end-state))
                            (string= line
                                     (nshell.presentation:input-state-buffer ctrl-e-state))
                            (equal suggestion
                                   (nshell.presentation:input-state-suggestion end-state))
                            (equal suggestion
                                   (nshell.presentation:input-state-suggestion ctrl-e-state)))))))))))

  ;; Property: generated inputs check alt right accepts compact redirection.
  (it "pbt-input-state-alt-right-accepts-compact-redirection"
    "Autosuggestion word acceptance keeps compact redirections atomic."
    (check-property (:trials 50)
        ((prefix (gen-shell-command :min-words 1 :max-words 3
                                    :max-word-length 8))
         (fd (gen-in-range 0 9) nil)
         (target-fd (gen-in-range 0 9) nil)
         (target (gen-shell-word :min-length 1 :max-length 8))
         (style (gen-in-range 0 1) nil))
      (let* ((redirection
               (if (zerop style)
                   (format nil " ~d>&~d" fd target-fd)
                   (format nil " ~d>~a" fd target)))
             (tail " | cat")
             (suggestion (concatenate 'string redirection tail))
             (state (input-state
                     :buffer prefix
                     :cursor-pos (length prefix)
                     :suggestion suggestion)))
        (let ((expected (concatenate 'string prefix redirection)))
          (with-expected-input-state-reduction (new-state output)
              state
              (reduce-once state :alt-right)
              :suggest-update
              (:buffer expected
               :cursor-pos (length expected)
               :suggestion tail))))))

  ;; Property: generated inputs check alt s twice restores buffer.
  (it "pbt-input-state-alt-s-twice-restores-buffer"
    "Meta-S toggles the selected prefix kind with the expected cursor movement."
    (check-property (:trials 50)
        ((tail (gen-prompt-text :max-length 18))
         (cursor-seed (gen-in-range 0 24) nil)
         (kind-seed (gen-in-range 0 2) nil))
      (let ((kind (nth kind-seed (quote (:command :prefix :plain)))))
        (%sudo-toggle-case kind (concatenate (quote string) "x" tail) cursor-seed))))

  ;; Retained: fixed inputs for the bare-sudo projections at cursor 4 and 0. The property can draw
  ;; the :command kind, but its cursor seeds do not pin these two exact cases on every run.
  (it "input-state-alt-s-removes-bare-sudo-prefix"
    (expect t :to-be (%sudo-toggle-case :command "" 4))
    (expect t :to-be (%sudo-toggle-case :command "" 0)))

  ;; Retained: the property prefixes the generated tail with "x", so the exact lines "sudo ",
  ;; "sudo apt update" and "apt update" are outside its reach; these fixed inputs pin them.
  (it "input-state-alt-s-projects-prefix-cases-through-reducer"
    (expect t :to-be (%sudo-toggle-case :prefix "" 2))
    (expect t :to-be (%sudo-toggle-case :prefix "apt update" 3))
    (expect t :to-be (%sudo-toggle-case :plain "apt update" 3))
    (expect t :to-be (%sudo-toggle-case :plain "" 0)))

  ;; Property: generated inputs check ctrl t preserves length and characters.
  (it "pbt-input-state-ctrl-t-preserves-length-and-characters"
    "Transpose edits only character order and keeps the cursor within the line."
    (check-property (:trials 50)
        ((line (gen-prompt-text :min-length 2 :max-length 24
                                :cjk-probability 0.15))
         (cursor-seed (gen-in-range 0 24) nil))
      (let* ((cursor (max 1 (min cursor-seed (length line))))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor)))
        (with-reduced-input-state (new-state output)
            (reduce-once state :ctrl-t)
          (let ((new-line (nshell.presentation:input-state-buffer new-state)))
            (and (eq :suggest-update output)
                 (= (length line) (length new-line))
                 (string= (sort (copy-seq line) #'char<)
                          (sort (copy-seq new-line) #'char<))
                 (<= 0 (nshell.presentation:input-state-cursor-pos new-state))
                 (<= (nshell.presentation:input-state-cursor-pos new-state)
                     (length new-line))))))))

  ;; Property: generated inputs check alt t preserves length and characters.
  (it "pbt-input-state-alt-t-preserves-length-and-characters" "Word transpose reorders existing characters and keeps the cursor in bounds." (with-fresh-input-dispatch-bindings (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-t" "transpose-words")) (check-property (:trials 50)
        ((line (gen-shell-command :min-words 2 :max-words 5
                                  :max-word-length 8)))
      (let ((state (input-state
                    :buffer line
                    :cursor-pos (length line))))
        (with-reduced-input-state (new-state output)
            (reduce-once state :alt-t)
          (let ((new-line (nshell.presentation:input-state-buffer new-state)))
            (and (eq :suggest-update output)
                 (= (length line) (length new-line))
                 (string= (sort (copy-seq line) #'char<)
                          (sort (copy-seq new-line) #'char<))
                 (<= 0 (nshell.presentation:input-state-cursor-pos new-state))
                 (<= (nshell.presentation:input-state-cursor-pos new-state)
                     (length new-line)))))))))

  ;; Property: generated inputs check alt case preserves length and cursor bounds.
  (it "pbt-input-state-alt-case-preserves-length-and-cursor-bounds" "Word case transforms keep the line shape stable and the cursor in bounds." (with-fresh-input-dispatch-bindings (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-u" "upcase-word")) (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-l" "downcase-word")) (expect :ok :to-be (nshell.presentation::input-dispatch-set-binding "alt-c" "capitalize-word")) (check-property (:trials 50)
        ((line (gen-shell-command :min-words 1 :max-words 5
                                  :max-word-length 8))
         (cursor-seed (gen-in-range 0 64) nil))
      (let* ((cursor (min cursor-seed (length line)))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor)))
        (loop :for key :in '(:alt-u :alt-l :alt-c)
              :always
              (with-reduced-input-state (new-state output)
                  (reduce-once state key)
                (let ((new-line (nshell.presentation:input-state-buffer new-state))
                      (new-cursor
                        (nshell.presentation:input-state-cursor-pos new-state)))
                  (and (member output '(:suggest-update :none) :test #'eq)
                       (= (length line) (length new-line))
                       (<= 0 new-cursor)
                       (<= new-cursor (length new-line))))))))))

  ;; Property: generated inputs check undo redo roundtrips typed line.
  (it "pbt-input-state-undo-redo-roundtrips-typed-line"
    "Undo walks typed edits back to an empty line; redo restores the line."
    (check-property (:trials 50)
        ((line (gen-prompt-text :max-length 24
                                :cjk-probability 0.15)))
      (let* ((events (map 'list
                          (lambda (ch)
                            (input-key-event :char ch))
                          line))
             (typed (apply-key-events-to-input-state (input-state) events))
             (undone typed))
        (dotimes (_ (* 2 (length line)))
          (setf undone (reduce-once-state undone :ctrl-underscore)))
        (let ((redone undone))
          (dotimes (_ (* 2 (length line)))
            (setf redone (reduce-once-state redone :alt-r)))
          (and (string= "" (nshell.presentation:input-state-buffer undone))
               (= 0 (nshell.presentation:input-state-cursor-pos undone))
               (string= (nshell.presentation:input-state-buffer typed)
                        (nshell.presentation:input-state-buffer redone)))))))

  (it "undoes paired delimiters back to an empty line and redoes them"
    (dolist (line '("echo (a)" "(echo \"a\")" "echo [1] {2} '3'" "echo ()"
                    "a\"b" "(list 'x (y" "echo \"$(ls)\""))
      (let* ((typed (apply-key-events-to-input-state
                     (input-state)
                     (map 'list (lambda (ch) (input-key-event :char ch)) line)))
             (undone typed))
        (dotimes (_ (* 2 (length line)))
          (setf undone (reduce-once-state undone :ctrl-underscore)))
        (let ((redone undone))
          (dotimes (_ (* 2 (length line)))
            (setf redone (reduce-once-state redone :alt-r)))
          (expect (list line
                        (nshell.presentation:input-state-buffer undone)
                        (nshell.presentation:input-state-buffer redone))
                  :to-equal (list line "" (nshell.presentation:input-state-buffer
                                           typed)))))))

  ;; Property: generated inputs check control h matches backspace edit.
  (it "pbt-terminal-control-h-matches-backspace-edit"
    "ASCII BS decoded from terminal input behaves like the reducer backspace key."
    (check-property (:trials 50)
        ((line (gen-prompt-text :max-length 24
                                :cjk-probability 0.15))
         (cursor-seed (gen-in-range 0 24) nil))
      (let* ((cursor (min cursor-seed (length line)))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor))
             (event (first (read-key-events-from-string
                            (string (code-char 8))))))
        (with-reduced-input-state (expected-state expected-output)
            (reduce-once state :backspace)
          (with-reduced-input-state (actual-state actual-output)
              (nshell.presentation:reduce-input-state state event)
            (and (eq expected-output actual-output)
                 (string= (nshell.presentation:input-state-buffer expected-state)
                          (nshell.presentation:input-state-buffer actual-state))
                 (= (nshell.presentation:input-state-cursor-pos expected-state)
                    (nshell.presentation:input-state-cursor-pos actual-state))))))))

  ;; Property: generated inputs check ctrl d delete or quit contract.
  (it "pbt-terminal-ctrl-d-delete-or-quit-contract"
    "Ctrl-D quits an empty prompt, otherwise it deletes the character under the cursor."
    (check-property (:trials 50)
        ((line (gen-prompt-text :max-length 24
                                :cjk-probability 0.15))
         (cursor-seed (gen-in-range 0 24) nil))
      (let* ((cursor (min cursor-seed (length line)))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor))
             (event (first (read-key-events-from-string
                            (string (code-char 4))))))
        (with-reduced-input-state (new-state output)
            (nshell.presentation:reduce-input-state state event)
          (cond
            ((zerop (length line))
             (and (eq :quit output)
                  (string= "" (nshell.presentation:input-state-buffer new-state))
                  (= 0 (nshell.presentation:input-state-cursor-pos new-state))))
            ((< cursor (length line))
             (let ((expected (concatenate 'string
                                          (subseq line 0 cursor)
                                          (subseq line (1+ cursor)))))
               (and (eq :suggest-update output)
                    (string= expected
                             (nshell.presentation:input-state-buffer new-state))
                    (= cursor
                       (nshell.presentation:input-state-cursor-pos new-state)))))
            (t
             (and (eq :none output)
                   (string= line (nshell.presentation:input-state-buffer new-state))
                   (= cursor
                      (nshell.presentation:input-state-cursor-pos new-state))))))))))
