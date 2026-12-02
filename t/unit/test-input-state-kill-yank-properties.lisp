(in-package #:nshell/test)

(defun %kill-yank-model-case-p (line cursor kill-type start end)
  (let* ((killed-text (subseq line start end))
         (expected-buffer (concatenate (quote string) (subseq line 0 start) (subseq line end)))
         (empty-p (= start end))
         (state (input-state :buffer line :cursor-pos cursor)))
    (with-kill-then-yank (killed yanked kill-output yank-output) state kill-type
      (if empty-p
          (and (eq :none kill-output)
               (string= line (nshell.presentation:input-state-buffer killed))
               (= cursor (nshell.presentation:input-state-cursor-pos killed))
               (null (nshell.presentation:input-state-kill-ring killed))
               (eq :none yank-output)
               (string= line (nshell.presentation:input-state-buffer yanked))
               (= cursor (nshell.presentation:input-state-cursor-pos yanked)))
          (and (eq :suggest-update kill-output)
               (equal (list killed-text) (nshell.presentation:input-state-kill-ring killed))
               (string= expected-buffer (nshell.presentation:input-state-buffer killed))
               (= start (nshell.presentation:input-state-cursor-pos killed))
               (eq :suggest-update yank-output)
               (string= line (nshell.presentation:input-state-buffer yanked))
               (= end (nshell.presentation:input-state-cursor-pos yanked)))))))

(describe "input-state-tests"
  ;; Property: generated inputs check ctrl u then yank restores buffer.
  (it "pbt-input-state-ctrl-u-then-yank-restores-buffer"
    "Killing the prefix and yanking it back preserves generated line text."
    (check-property (:trials 50)
        ((line (gen-prompt-text :max-length 24))
         (cursor-seed (gen-in-range 0 24) nil))
      (let* ((cursor (min cursor-seed (length line)))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor)))
        (with-kill-then-yank (killed yanked) state :ctrl-u
          (let ((killed-text
                  (first (nshell.presentation:input-state-kill-ring killed))))
            (and (string= line (nshell.presentation:input-state-buffer yanked))
                 (= cursor
                    (nshell.presentation:input-state-cursor-pos yanked))
                 (string= (subseq line 0 cursor)
                          (or killed-text ""))))))))

  ;; Property: generated inputs check ctrl k then yank restores buffer.
  (it "pbt-input-state-ctrl-k-then-yank-restores-buffer"
    "Killing the suffix and yanking it back preserves generated line text."
    (check-property (:trials 50)
        ((line (gen-prompt-text :max-length 24))
         (cursor-seed (gen-in-range 0 24) nil))
      (let* ((cursor (min cursor-seed (length line)))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor)))
        (with-kill-then-yank (killed yanked) state :ctrl-k
          (let ((killed-text
                  (first (nshell.presentation:input-state-kill-ring killed))))
            (and (string= line (nshell.presentation:input-state-buffer yanked))
                 (= (+ cursor (length (or killed-text "")))
                    (nshell.presentation:input-state-cursor-pos yanked))
                 (string= (subseq line cursor)
                          (or killed-text ""))))))))

  ;; Property: generated inputs check alt backspace then yank restores buffer.
  (it "pbt-input-state-alt-backspace-then-yank-restores-buffer"
    "Meta-backspace kills a suffix of the prefix and yank restores it."
    (check-property (:trials 50)
        ((line (gen-prompt-text :max-length 24))
         (cursor-seed (gen-in-range 0 24) nil))
      (let* ((cursor (min cursor-seed (length line)))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor)))
        (with-kill-then-yank (killed yanked) state :alt-backspace
          (declare (ignore killed))
          (and (string= line (nshell.presentation:input-state-buffer yanked))
               (= cursor
                  (nshell.presentation:input-state-cursor-pos yanked)))))))

  ;; Property: fixed cases and generated word/space runs check the alt-backspace kill range.
  (it "pbt-input-state-alt-backspace-kill-range-model"
    "Meta-backspace kills the preceding word and spaces, and yank restores them."
    (dolist (case (quote (("echo foo" 8 5 8) ("echo foo" 5 0 5)
                          ("echo foo" 7 5 7) ("echo   foo" 7 0 7)
                          ("echo   foo" 6 0 6) ("" 0 0 0))))
      (destructuring-bind (line cursor start end) case
        (expect t :to-be (%kill-yank-model-case-p line cursor :alt-backspace start end))))
    (check-property (:trials 50)
        ((word-length (gen-in-range 1 12) nil)
         (space-length (gen-in-range 0 6) nil)
         (prefix-seed (gen-in-range 0 1) nil)
         (separator-seed (gen-in-range 0 2) nil))
      (let* ((prefix (if (zerop prefix-seed) "" "p "))
             (word (make-string word-length :initial-element #\a))
             (spaces (make-string space-length
                       :initial-element (nth separator-seed (list #\Space #\Tab #\Newline))))
             (line (concatenate (quote string) prefix word spaces " z"))
             (cursor (+ (length prefix) word-length space-length)))
        (%kill-yank-model-case-p line cursor :alt-backspace (length prefix) cursor))))

  ;; Property: generated inputs check alt d then yank restores buffer.
  (it "pbt-input-state-alt-d-then-yank-restores-buffer"
    "Meta-D kills a prefix of the suffix and yank restores it."
    (check-property (:trials 50)
        ((line (gen-prompt-text :max-length 24))
         (cursor-seed (gen-in-range 0 24) nil))
      (let* ((cursor (min cursor-seed (length line)))
             (state (input-state
                     :buffer line
                     :cursor-pos cursor)))
        (with-kill-then-yank (killed yanked) state :alt-d
          (let ((killed-text
                  (first (nshell.presentation:input-state-kill-ring killed))))
            (and (string= line (nshell.presentation:input-state-buffer yanked))
                 (= (+ cursor (length (or killed-text "")))
                    (nshell.presentation:input-state-cursor-pos yanked))))))))

  ;; Property: fixed cases and generated word/space runs check the alt-D kill range.
  (it "pbt-input-state-alt-d-kill-range-model"
    "Meta-D kills the following spaces and word, and yank restores them."
    (dolist (case (quote (("echo foo" 5 5 8) ("echo foo" 7 7 8)
                          ("echo   foo" 4 4 10) ("echo   " 4 4 7)
                          ("echo foo" 8 8 8) ("" 0 0 0))))
      (destructuring-bind (line cursor start end) case
        (expect t :to-be (%kill-yank-model-case-p line cursor :alt-d start end))))
    (check-property (:trials 50)
        ((word-length (gen-in-range 1 12) nil)
         (space-length (gen-in-range 0 6) nil)
         (prefix-seed (gen-in-range 0 1) nil)
         (separator-seed (gen-in-range 0 2) nil))
      (let* ((prefix (if (zerop prefix-seed) "" "p "))
             (word (make-string word-length :initial-element #\a))
             (spaces (make-string space-length
                       :initial-element (nth separator-seed (list #\Space #\Tab #\Newline))))
             (line (concatenate (quote string) prefix spaces word " z"))
             (cursor (length prefix)))
        (%kill-yank-model-case-p line cursor :alt-d cursor
                                 (+ cursor space-length word-length)))))

  ;; Property: generated inputs check alt d kills one escaped space token.
  (it "pbt-input-state-alt-d-kills-one-escaped-space-token"
    "Meta-D treats an escaped space as token content instead of splitting the token."
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 1 :max-length 8))
         (right (gen-shell-word :min-length 1 :max-length 8))
         (tail (gen-shell-word :min-length 1 :max-length 8)))
      (let* ((token (format nil "~a\\ ~a" left right))
             (line (format nil "echo ~a ~a" token tail))
             (state (input-state :buffer line :cursor-pos 4)))
        (multiple-value-bind (killed output) (reduce-once state :alt-d)
          (and (eq :suggest-update output)
               (string= (format nil "echo ~a" tail)
                        (nshell.presentation:input-state-buffer killed))
               (equal (list (format nil " ~a" token))
                      (nshell.presentation:input-state-kill-ring killed)))))))

  ;; Property: generated inputs check alt d then yank restores operator token.
  (it "pbt-input-state-alt-d-then-yank-restores-operator-token"
    "Meta-D at a shell operator kills through the following token and yank restores it."
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 1 :max-length 8))
         (right (gen-shell-word :min-length 1 :max-length 8))
         (operator-seed (gen-in-range 0 4) nil))
      (let* ((operators "|;&<>")
             (operator (char operators operator-seed))
             (line (format nil "~a~a~a" left operator right))
             (cursor (length left))
             (state (input-state :buffer line :cursor-pos cursor)))
        (with-kill-then-yank (killed yanked output yank-output) state :alt-d
          (let ((killed-text
                  (first (nshell.presentation:input-state-kill-ring killed))))
            (and (eq :suggest-update output)
                 (eq :suggest-update yank-output)
                 (string= (format nil "~a~a" operator right)
                          killed-text)
                 (string= line
                          (nshell.presentation:input-state-buffer yanked))
                 (= (+ cursor (length killed-text))
                    (nshell.presentation:input-state-cursor-pos yanked))))))))

  ;; Property: generated inputs check alt y replaces last yank with next kill.
  (it "pbt-input-state-alt-y-replaces-last-yank-with-next-kill"
    "Yank-pop replaces the recorded yank range with the next kill-ring entry."
    (check-property (:trials 50)
        ((prefix (gen-prompt-text :min-length 0 :max-length 12))
         (first-kill (gen-shell-word :min-length 1 :max-length 10))
         (second-kill (gen-shell-word :min-length 1 :max-length 10)))
      (let ((state (input-state
                    :buffer prefix
                    :cursor-pos (length prefix)
                    :kill-ring (list first-kill second-kill))))
        (multiple-value-bind (yanked) (reduce-once state :ctrl-y)
          (multiple-value-bind (popped output) (reduce-once yanked :alt-y)
            (and (eq :suggest-update output)
                 (string= (concatenate 'string prefix second-kill)
                          (nshell.presentation:input-state-buffer popped))
                 (= (+ (length prefix) (length second-kill))
                    (nshell.presentation:input-state-cursor-pos popped)))))))))
