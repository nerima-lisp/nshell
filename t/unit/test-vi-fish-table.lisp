(in-package #:nshell/test)

;;; Reference table of fish 4.9.3 vi key behaviour (t/unit/data/fish-vi-table.json).
;;; Each row is "start state + key sequence -> buffer, cursor, mode" as recorded
;;; from a real fish by scripts/fish-vi-table.sh. The reducer must agree with
;;; every row unless the row is listed below with a reason.

(defparameter +fish-vi-table-path+
  (asdf:system-relative-pathname "nshell" "t/unit/data/fish-vi-table.json"))

(defun fish-vi-table ()
  (with-open-file (in +fish-vi-table-path+ :external-format :utf-8)
    (let ((text (make-string (file-length in))))
      (json-kit:parse (subseq text 0 (read-sequence text in))
                      :object-type :alist :array-type :list))))

(defun fish-vi-field (row name)
  (cdr (assoc name row :test #'string=)))

(defun fish-vi-key-event (token)
  "Translate a tmux-style key TOKEN from the table into a key event."
  (flet ((named (keyword) (input-key-event keyword)))
    (cond
      ((= (length token) 1) (input-key-event :char (char token 0)))
      ((string= token "Escape") (named :escape))
      ((string= token "Enter") (named :enter))
      ((member token '("BSpace" "C-h") :test #'string=) (named :backspace))
      ((string= token "DC") (named :delete))
      ((member token '("Home" "End" "Left" "Right" "Up" "Down") :test #'string=)
       (named (intern (string-upcase token) :keyword)))
      ((and (> (length token) 2) (string= "C-" token :end2 2))
       (named (intern (format nil "CTRL-~:@(~A~)" (subseq token 2)) :keyword)))
      ((string= token "M-#") (named :alt-hash))
      ((and (> (length token) 2) (string= "M-" token :end2 2))
       (named (intern (format nil "ALT-~:@(~A~)" (subseq token 2)) :keyword)))
      (t (error "unknown key token ~S in fish-vi-table.json" token)))))

(defun fish-vi-state-mode (state)
  "Return the fish mode name that corresponds to STATE's reducer mode."
  (case (nshell.presentation:input-state-mode state)
    (:insert "insert")
    (:vi-visual "visual")
    (:vi-replace "replace")
    ((:vi-d :vi-c) "operator")
    (:search "search")
    (otherwise "default")))

(defun fish-vi-run-row (row)
  "Return the (BUFFER CURSOR MODE) the reducer reaches for ROW."
  (let ((nshell.presentation::*vi-mode-enabled* t)
        (state (input-state
                :buffer (fish-vi-field row "buffer")
                :cursor-pos (fish-vi-field row "cursor")
                :mode (if (string= "normal" (fish-vi-field row "mode"))
                          :vi-command
                          :insert))))
    (let ((history (apply #'history-with-lines
                          (fish-vi-field row "history"))))
      (dolist (token (fish-vi-field row "keys"))
        (multiple-value-bind (next output)
            (nshell.presentation:reduce-input-state
             state (fish-vi-key-event token))
          (setf state
                ;; The REPL runs the history word search; do the same here.
                (case output
                  (:history-token-older
                   (nth-value 0 (nshell.presentation::history-token-search-state
                                 next history :older)))
                  (:history-token-newer
                   (nth-value 0 (nshell.presentation::history-token-search-state
                                 next history :newer)))
                  (otherwise next))))))
    (list (nshell.presentation:input-state-buffer state)
          (nshell.presentation:input-state-cursor-pos state)
          (fish-vi-state-mode state))))

(defun reduce-once-state-for-event (state event)
  (nth-value 0 (nshell.presentation:reduce-input-state state event)))

(defun fish-vi-row-expected (row)
  (list (fish-vi-field row "buffer_after")
        (fish-vi-field row "cursor_after")
        (fish-vi-field row "mode_after")))

(defparameter +fish-vi-pending+
  '()
  "Rows the reducer does not match yet, grouped as (REASON ID...). A row that starts passing fails its test until it is removed here.")

(defun fish-vi-nshell-row (id buffer cursor mode &optional pending)
  "What nshell must reach for row ID where it differs from fish. PENDING marks
a row nshell does not reach yet."
  (list id (list buffer cursor mode) pending))

(defparameter +fish-vi-divergent+
  (flet ((row (&rest arguments) (apply #'fish-vi-nshell-row arguments)))
    (list
     (list "fish ignores the count here; nshell keeps the vim count"
           (row "f-count" "abcabc" 5 "default")
           (row "r-count" "xxxd" 2 "default")
           (row "p-count" "baaa" 3 "default")
           (row "ctrl-a-count" "a 17 b" 3 "default"))
     (list "nshell keeps the Emacs-style insert keys that fish leaves unbound"
           (row "ins-ctrl-a" "abcdef" 0 "insert")
           (row "ins-ctrl-e" "abcdef" 6 "insert")
           (row "ins-ctrl-b" "abcdef" 2 "insert")
           (row "ins-ctrl-t" "abdcef" 4 "insert")
           (row "ins-ctrl-r" "abcdef" 3 "search")
           (row "ins-ctrl-f" "abcdef" 4 "insert"))
     (list "nshell moves by grapheme cluster, fish by code point"
           (row "combining-l" (format nil "e~Ca" (code-char #x301)) 2 "default")
           (row "combining-x" "a" 0 "default")
           (row "wide-tilde" (format nil "E~CA" (code-char #x301)) 2 "default"))
     (list "^ and d^ go to the first non-blank character, as in vim; fish goes to column 0"
           (row "caret-motion" "  abc def" 2 "default")
           (row "dcaret" "  cdef" 2 "default"))
     (list "_ and g^ go to the first non-blank character, as in vim; fish goes to column 0"
           (row "underscore" "  abc def" 2 "default")
           (row "g-caret" "  abc def" 2 "default"))
     (list "g~g~ toggles the case of the whole line, as in vim; fish does nothing"
           (row "gtilde-gtilde" "FOO BAR" 0 "default"))
     (list "gp puts after the cursor and leaves the cursor after the text, as in vim; fish's gp is yank-pop and does nothing here"
           (row "gp-after-yank" "aabc bc def" 5 "default"))
     (list "d; deletes through the next match of the last f or t, as in vim; fish stays in operator mode and deletes nothing"
           (row "d-semicolon" "ac.d" 1 "default"))
     (list "[ and ] search the history for the word at the cursor; nshell leaves an empty line to block navigation (U9), fish inserts the last word of the previous command"
           (row "bracket-token-search-empty" "" 0 "default"))
     (list "; after f searches from the next character, as in vim; fish stays on the match"
           (row "semicolon-repeat" "a.b.c.d" 3 "default")
           (row "d-comma" "a.c.d" 1 "default"))
     (list "db and cb stop before the cursor character, as in vim; fish also removes it"
           (row "db-basic" "foo baz" 4 "default")
           (row "cb-basic" "foo xbaz" 5 "insert"))
     (list "cw on a blank changes only that blank, as in vim; fish also changes the next word"
           (row "cw-on-space" "fooxbar baz" 4 "insert"))
     (list "$ and l stop on the last character of a line, as in vim; fish moves onto the newline"
           (row "dollar-multiline" (format nil "abc~%def") 2 "default")
           (row "multi-l-eol" (format nil "abc~%def") 2 "default"))
     (list "dj, dk and dd on the last line delete whole lines, as in vim; fish deletes characters or leaves the newline"
           (row "multi-dj" "" 0 "default")
           (row "multi-dk" "" 0 "default")
           (row "multi-dd" "abc" 0 "default"))
     (list "yy and Y then p put the line below the cursor line, as in vim; fish appends the text"
           (row "Y-then-p" (format nil "abc~%abc") 4 "default")
           (row "yy-p" (format nil "abc~%abc") 4 "default")
           (row "multi-yyp" (format nil "abc~%abc~%def") 4 "default"))
     (list "p after yb and with an empty register acts as in vim; fish moves the cursor one further"
           (row "yb-P" "foo barfoo " 10 "default")
           (row "p-empty-register" "abc" 1 "default"))
     (list "J joins with one space and does nothing on the last line, as in vim; fish joins without a space and deletes a character"
           (row "J-basic" "abc" 1 "default")
           (row "multi-J" "abc def" 3 "default"))
     (list "i( and a( are paired objects, as in vim; fish treats ( as an arbitrary delimiter character"
           (row "di-paren-char" "a () d" 3 "default"))
     (list "Backspace in replace mode restores the replaced character, and Escape moves the cursor left, as in vim; r then Enter leaves the cursor after the break"
           (row "R-backspace" "xbcdef" 1 "replace")
           (row "R-escape" "xycdef" 1 "default")
           (row "r-enter" (format nil "a~%c") 2 "default"))
     (list "g~, gu and gU leave the cursor at the start of the range, and ~ in visual mode too, as in vim; fish moves it to the end"
           (row "gtilde-w" "FOO bar" 0 "default")
           (row "gu-w" "foo BAR" 0 "default")
           (row "gU-w" "FOO bar" 0 "default")
           (row "v-tilde" "ABcdef" 0 "default")
           (row "v-gu" "abCDEF" 0 "default")
           (row "v-gU" "ABcdef" 0 "default"))
     (list "# comments the lines and executes them, so the reducer ends in insert mode with the commented text; fish clears the buffer after executing"
           (row "hash-comment" "#echo hi" 8 "insert")
           (row "multi-hash" (format nil "#abc~%#def") 9 "insert")
           (row "v-hash" "#echo hi" 8 "insert")
           (row "ins-alt-hash" "#echo hi" 8 "insert"))
     (list "P after yy puts the line above the cursor line, as in vim; fish ends on the last character"
           (row "yy-P" (format nil "abc~%abc") 0 "default")
           (row "multi-yyP" (format nil "abc~%def~%def") 4 "default"))))
  "Rows where nshell deliberately differs from fish, grouped as (REASON ROW...),
each ROW being (ID (BUFFER CURSOR MODE) PENDING).")

(defun fish-vi-divergent-rows ()
  (loop for group in +fish-vi-divergent+ append (rest group)))

(defun fish-vi-listed-p (id groups)
  (some (lambda (group) (member id (rest group) :test #'string=)) groups))

(describe "fish-vi-table"
  (it "records the fish version and commit it came from"
    (let ((table (fish-vi-table)))
      (expect (fish-vi-field table "fish_version") :to-equal "4.9.3")
      (expect (length (fish-vi-field table "fish_commit")) :to-equal 40)))

  (it "has an expectation for every row"
    (dolist (row (fish-vi-field (fish-vi-table) "cases"))
      (expect (fish-vi-field row "mode_after") :to-be-truthy)))

  (it "lists only rows that exist in the table, each once"
    (let ((ids (mapcar (lambda (row) (fish-vi-field row "id"))
                       (fish-vi-field (fish-vi-table) "cases")))
          (listed (append (loop for group in +fish-vi-pending+ append (rest group))
                          (mapcar #'first (fish-vi-divergent-rows)))))
      (dolist (id listed)
        (expect (member id ids :test #'string=) :to-be-truthy))
      (expect (length listed)
              :to-equal (length (remove-duplicates listed :test #'string=)))))

  (it "keeps every nshell expectation different from fish"
    (dolist (entry (fish-vi-divergent-rows))
      (let ((row (find (first entry) (fish-vi-field (fish-vi-table) "cases")
                       :key (lambda (row) (fish-vi-field row "id"))
                       :test #'string=)))
        (expect (equal (second entry) (fish-vi-row-expected row)) :to-be nil))))

  (dolist (row (fish-vi-field (fish-vi-table) "cases"))
    (let* ((id (fish-vi-field row "id"))
           (pending (fish-vi-listed-p id +fish-vi-pending+))
           (divergent (find id (fish-vi-divergent-rows)
                            :key #'first :test #'string=)))
      (it (format nil "fish-vi-~A" id)
        (let ((actual (fish-vi-run-row row)))
          (cond
            (divergent
             ;; Compare with what nshell should do. A row nshell does not reach
             ;; yet must still miss it; once it hits, drop the PENDING flag.
             (if (third divergent)
                 (expect (equal actual (second divergent)) :to-be nil)
                 (expect actual :to-equal (second divergent))))
            (pending
             (expect (equal actual (fish-vi-row-expected row)) :to-be nil))
            (t (expect actual :to-equal (fish-vi-row-expected row)))))))))
