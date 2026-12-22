(in-package #:nshell/test)

(describe "transient clearing at the bottom of the terminal"
  (it "preserves the prompt when the status line is disabled"
    (:tags '(:ui2-clear))
    (with-repl-test-state
      (with-prompt-format-environment '(("NSHELL_STATUS_LINE" . "off"))
        (setf nshell.presentation::*prompt-rendered-lines* 1
              nshell.presentation::*prompt-rendered-cursor-row* 0
              nshell.presentation::*status-line-rendered-p* nil
              nshell.presentation::*transient-panel-rendered-lines* 1)
        (let ((output (capture-standard-output
                        (nshell.presentation:clear-rendered-transient-panel))))
          (expect (search (esc-sequence "[1B") output) :to-be-truthy)
          (expect (search (esc-sequence "[A") output) :to-be-null)
          (let ((screen (make-array 8 :initial-element ""))
                (row 6)
                (index 0))
            (setf (aref screen 6) "prompt true"
                  (aref screen 7) "indicator")
            (loop while (< index (length output))
                  do (cond
                       ((char= (char output index) #\Return) (incf index))
                       ((and (char= (char output index) #\Esc)
                             (< (1+ index) (length output)))
                        (cond
                          ((find (char output (1+ index)) "78") (incf index 2))
                          ((and (<= (+ index 4) (length output))
                                (string= output (esc-sequence "[1B")
                                         :start1 index :end1 (+ index 4)))
                           (setf row (min 7 (1+ row))) (incf index 4))
                          ((and (<= (+ index 4) (length output))
                                (string= output (esc-sequence "[2K")
                                         :start1 index :end1 (+ index 4)))
                           (setf (aref screen row) "") (incf index 4))
                          ((and (<= (+ index 3) (length output))
                                (string= output (esc-sequence "[A")
                                         :start1 index :end1 (+ index 3)))
                           (setf row (max 0 (1- row))) (incf index 3))
                          (t (error "Unexpected terminal sequence at ~D" index))))
                       (t (error "Unexpected terminal character at ~D" index))))
            (expect "prompt true" :to-equal (aref screen 6))
            (expect "" :to-equal (aref screen 7)))
          (expect 0 :to-equal nshell.presentation::*transient-panel-rendered-lines*)))))
  (it "keeps the extra clearing row when the status line is enabled"
    (:tags '(:ui2-clear))
    (with-repl-test-state
      (with-temporary-function
          ('nshell.presentation::%status-line-enabled-p (lambda () t))
        (setf nshell.presentation::*prompt-rendered-lines* 1
              nshell.presentation::*prompt-rendered-cursor-row* 0
              nshell.presentation::*status-line-rendered-p* nil
              nshell.presentation::*transient-panel-rendered-lines* 1)
        (let ((output (capture-standard-output
                        (nshell.presentation:clear-rendered-transient-panel))))
          (expect (search (esc-sequence "[2B") output) :to-be-truthy)
          (expect (search (esc-sequence "[A") output) :to-be-truthy))))))

(describe "AI panel lines"
  (it "wraps the proposal without losing characters"
    (dolist (width (list 1 2 3 5))
      (let ((lines (nshell.presentation::%ai-panel-wrap-line "abcdef" width)))
        (expect "abcdef" :to-equal (apply (function concatenate) (quote string) lines))
        (expect t :to-be (every (lambda (line) (<= (length line) width)) lines)))))
  (it "renders control characters visibly"
    (let* ((proposal (coerce (list #\e #\c #\h #\o #\Space
                                   (code-char 27) (code-char 13)
                                   (code-char 9) (code-char 155))
                             (quote string)))
           (lines (nshell.presentation::ai-panel-lines
                   "proposal" proposal :confirm "none" "rule" proposal t 100)))
      (expect t :to-be
              (every (lambda (line)
                       (every (lambda (char)
                                (let ((code (char-code char)))
                                  (and (>= code 32) (not (<= 127 code 159)))))
                              line))
                     lines))
      (expect (search "␛␍␉" (second lines)) :to-be-truthy)))
  (it "keeps the title and beginning when the panel exceeds the height"
    (with-repl-test-state
      (with-repl-input-state (:mode :ai-panel :buffer "keep" :cursor-pos 4
                              :panel-proposal "echo panel-test")
        (with-stable-repl-prompt (:text "PROMPT> " :width 8)
          (with-fixed-terminal-size (6 40)
            (setf nshell.presentation::*prompt-rendered-lines* 1)
            (let* ((lines (nshell.presentation::ai-panel-lines
                           "proposal" (format nil "echo first~%echo second~%echo third~%echo fourth")
                           :confirm "none" "example" "reason" nil 36))
                   (output (capture-standard-output
                             (nshell.presentation:render-transient-panel lines))))
              (expect (search "proposal · confirm" output) :to-be-truthy)
              (expect (search "echo first" output) :to-be-truthy)
              (expect nil :to-be (search "echo fourth" output)))))))))

(describe "repl-output-transient-panel-tests"
  (it "renders-a-value-panel-with-terminal-bounded-height"
    (with-repl-test-state
      (with-stable-repl-prompt (:text "PROMPT> " :width 8)
        (with-fixed-terminal-size (6 24)
          (let ((output
                  (capture-standard-output
                    (setf nshell.presentation::*prompt-rendered-lines* 1)
                    (nshell.presentation:render-transient-panel
                     '("first" "second" "third" "fourth"))))
                (lines 0))
            (loop for character across output
                  when (char= character #\Newline)
                    do (incf lines))
            (expect 5 :to-equal lines)
            (expect (search "┌──────────────────────┐" output)
                    :to-be-truthy)
            (expect (search "│ …" output)
                    :to-be-truthy)
            (expect (search "fourth" output)
                    :to-be-truthy)
            (expect 4 :to-equal
                    nshell.presentation::*transient-panel-rendered-lines*))))))

  (it "updates-and-clears-the-rendered-panel"
    (with-repl-test-state
      (with-stable-repl-prompt (:text "PROMPT> " :width 8)
        (with-fixed-terminal-size (24 30)
          (setf nshell.presentation::*prompt-rendered-lines* 1)
          (capture-standard-output
            (nshell.presentation:render-transient-panel '("old")))
          (let ((output
                  (capture-standard-output
                    (nshell.presentation:update-transient-panel '("new")))))
            (expect (search "old" output) :to-be-null)
            (expect (search "new" output) :to-be-truthy)
            (expect 3 :to-equal
                    nshell.presentation::*transient-panel-rendered-lines*)
            (let ((clear-output
                    (capture-standard-output
                      (nshell.presentation:clear-rendered-transient-panel))))
              (expect (search "new" clear-output) :to-be-null)
              (expect 0 :to-equal
                      nshell.presentation::*transient-panel-rendered-lines*)))))))

  (it "leaves-no-panel-when-the-prompt-consumes-the-terminal-height"
    (with-repl-test-state
      (with-fixed-terminal-size (2 20)
        (setf nshell.presentation::*prompt-rendered-lines* 1)
        (let ((output
                (capture-standard-output
                  (nshell.presentation:render-transient-panel '("hidden")))))
          (expect "" :to-equal output)
          (expect 0 :to-equal
                  nshell.presentation::*transient-panel-rendered-lines*)))))

  (it "clears-the-panel-before-redrawing-the-prompt"
    (with-repl-test-state
      (with-stable-repl-prompt (:text "PROMPT> " :width 8)
        (with-fixed-terminal-size (24 30)
          (with-repl-input-state (:buffer "" :cursor-pos 0)
            (setf nshell.presentation::*prompt-rendered-lines* 1)
            (capture-standard-output
              (nshell.presentation:render-transient-panel '("stale")))
            (let ((output
                    (capture-standard-output
                      (nshell.presentation::render-prompt-cont))))
              (expect (search "PROMPT> " output) :to-be-truthy)
              (expect 0 :to-equal
                      nshell.presentation::*transient-panel-rendered-lines*)))))))

  (it "redraws-the-panel-after-a-terminal-resize"
    (with-repl-test-state
      (with-stable-repl-prompt (:text "PROMPT> " :width 8)
        (with-fixed-terminal-size (24 30)
          (with-repl-input-state (:buffer "" :cursor-pos 0)
            (setf nshell.presentation::*prompt-rendered-lines* 1)
            (capture-standard-output
              (nshell.presentation:render-transient-panel '("resized")))
            (let ((output
                    (with-temporary-function
                        ('nshell.infrastructure.acl:consume-terminal-resize-p
                         (lambda () t))
                      (capture-standard-output
                        (let ((continuation
                                (nshell.presentation::read-key-cont)))
                          (funcall continuation))))))
              (expect (search "PROMPT> " output) :to-be-truthy)
              (expect (search "resized" output) :to-be-truthy)
              (expect 3 :to-equal
                      nshell.presentation::*transient-panel-rendered-lines*))))))))

  (it "commits-the-complete-panel-to-scrollback"
    (with-repl-test-state
      (with-stable-repl-prompt (:text "PROMPT> " :width 8)
        (with-fixed-terminal-size (5 30)
          (setf nshell.presentation::*prompt-rendered-lines* 1)
          (capture-standard-output
            (nshell.presentation:render-transient-panel
             '("first" "second" "third" "fourth")))
          (let ((output
                  (capture-standard-output
                    (expect (nshell.presentation::transient-panel-displayed-p)
                            :to-be-truthy)
                    (expect (nshell.presentation::commit-transient-panel-to-scrollback
                             :terminal-width 30)
                            :to-be-truthy))))
            (expect (search "first" output) :to-be-truthy)
            (expect (search "second" output) :to-be-truthy)
            (expect (search "third" output) :to-be-truthy)
            (expect (search "fourth" output) :to-be-truthy)
            (expect 0 :to-equal
                    nshell.presentation::*transient-panel-rendered-lines*)
            (expect nil :to-be
                    nshell.presentation::*transient-panel-content*)))))

  (it "resets-transient-panel-state-on-commit-only-once"
    (with-repl-test-state
      (with-stable-repl-prompt (:text "PROMPT> " :width 8)
        (with-fixed-terminal-size (5 30)
          (setf nshell.presentation::*prompt-rendered-lines* 1)
          (capture-standard-output
            (nshell.presentation:render-transient-panel '("first")))
          (let ((reset-count 0))
            (with-temporary-function
                ('nshell.presentation::reset-rendered-transient-panel-state
                 (lambda ()
                   (incf reset-count)
                   (setf nshell.presentation::*transient-panel-rendered-lines* 0
                         nshell.presentation::*transient-panel-content* nil)))
              (capture-standard-output
                (nshell.presentation::commit-transient-panel-to-scrollback
                 :terminal-width 30)))
            (expect 1 :to-equal reset-count))))))

  (it "does-not-commit-when-the-panel-is-not-displayed"
    (with-repl-test-state
      (let ((output
              (capture-standard-output
                (expect (nshell.presentation::commit-transient-panel-to-scrollback)
                        :to-be-falsy))))
        (expect "" :to-equal output)
        (expect 0 :to-equal
                nshell.presentation::*transient-panel-rendered-lines*)))))
