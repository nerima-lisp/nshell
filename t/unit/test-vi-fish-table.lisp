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
    (dolist (token (fish-vi-field row "keys"))
      (setf state (reduce-once-state-for-event state (fish-vi-key-event token))))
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
  '(("word class: fish ends a word at punctuation and _"
     "w-underscore" "w-punct" "w-sexp" "b-underscore" "e-count" "e-at-end-of-word" "e-punct" "dw-basic" "dw-count" "dw-on-space" "dw-punct" "db-basic" "cb-basic" "multi-e" "wide-dw")
    ("bigword motions and backward word-end (W B E ge gE)"
     "W-basic" "W-count" "B-basic" "B-from-mid" "E-basic" "E-second" "ge-basic" "ge-count" "gE-basic" "dW-basic" "dE-basic" "dge-basic" "dgE-basic" "diW" "daW")
    ("line motions: ^, $ and l at a line end, and j/k by line"
     "dollar-multiline" "multi-l-eol" "multi-j" "multi-k" "multi-dj" "multi-dk")
    ("% jumps to the matching bracket"
     "percent-paren" "percent-inner" "percent-bracket" "v-percent")
    ("operators with h, l, ^, and find motions"
     "dh-basic" "dl-basic" "dl-last" "wide-dl" "d-t" "d-F" "d-T" "d-comma" "v-f-d")
    ("cursor clamp after x, X, and the Home/End/BSpace/Delete keys in normal mode"
     "x-last" "X-basic" "n-home" "n-end" "n-bspace" "n-delete" "n-ctrl-h")
    ("linewise delete, yank and put; S and Y"
     "S-basic" "multi-S" "Y-then-p" "yy-p" "multi-dd" "multi-yyp" "yw-p" "yb-P" "p-empty-register")
    ("o, O and J"
     "o-basic" "O-basic" "multi-o" "multi-O" "J-basic" "multi-J")
    ("text objects ib, ab and i/a with an arbitrary character"
     "dib-paren" "dab-paren" "dib-inner" "cib-paren" "dib-bracket" "di-comma" "da-comma" "ci-comma" "di-paren-char" "di-slash" "multi-diw")
    ("replace mode R and r followed by Enter"
     "r-enter" "R-basic" "R-backspace" "R-escape" "R-past-end")
    ("case toggling: ~, g~, gu, gU and the visual forms"
     "tilde-basic" "tilde-end" "gtilde-w" "gu-w" "gU-w" "wide-tilde" "v-tilde" "v-gu" "v-gU")
    ("Ctrl-A and Ctrl-X change the number under the cursor"
     "ctrl-a" "ctrl-a-on-num" "ctrl-x" "ctrl-x-negative")
    ("visual mode X, I, s and Ctrl-C"
     "v-s" "v-X" "v-I" "v-ctrl-c")
    ("insert-mode word keys use the fish word class"
     "ins-alt-f" "ins-ctrl-right")
)
  "Rows the reducer does not match yet, grouped as (REASON ID...). A row that starts passing fails its test until it is removed here.")

(defparameter +fish-vi-divergent+
  '(("fish ignores the count here; nshell keeps the vim count"
     "f-count" "r-count" "p-count" "ctrl-a-count")
    ("nshell keeps the Emacs-style insert keys (checked separately below)"
     "ins-ctrl-a" "ins-ctrl-e" "ins-ctrl-b" "ins-ctrl-t" "ins-ctrl-r")
    ("^ and d^ go to the first non-blank character, as in vim; fish goes to column 0"
     "caret-motion" "dcaret")
    ("# toggles a comment and keeps the line in the history (07); fish executes the line"
     "hash-comment" "hash-uncomment" "multi-hash" "v-hash" "ins-alt-hash")
    ("; after f repeats the find from the next character, as in vim; fish stays on the match"
     "semicolon-repeat")
    ("P after yy puts the line above the cursor line, as in vim; fish ends on the last character"
     "yy-P" "multi-yyP")
    ("nshell moves by grapheme cluster, fish by code point"
     "combining-l" "combining-x"))
  "Rows where nshell deliberately differs from fish, grouped as (REASON ID...).")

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

  (it "lists only rows that exist in the table"
    (let ((ids (mapcar (lambda (row) (fish-vi-field row "id"))
                       (fish-vi-field (fish-vi-table) "cases"))))
      (dolist (group (append +fish-vi-pending+ +fish-vi-divergent+))
        (dolist (id (rest group))
          (expect (member id ids :test #'string=) :to-be-truthy)))))

  (dolist (row (fish-vi-field (fish-vi-table) "cases"))
    (let* ((id (fish-vi-field row "id"))
           (pending (fish-vi-listed-p id +fish-vi-pending+))
           (divergent (fish-vi-listed-p id +fish-vi-divergent+)))
      (it (format nil "fish-vi-~A" id)
        (let ((actual (fish-vi-run-row row))
              (expected (fish-vi-row-expected row)))
          (cond
            ((or pending divergent)
             (expect (equal actual expected) :to-be nil))
            (t (expect actual :to-equal expected))))))))

;;; D18: nshell keeps these insert-mode keys although fish's vi insert mode
;;; leaves them unbound.
(describe "fish-vi-nshell-insert-keys"
  (dolist (spec '(("ctrl-a-moves-to-line-start" :ctrl-a 0)
                  ("ctrl-e-moves-to-line-end" :ctrl-e 6)
                  ("ctrl-b-moves-back-one-character" :ctrl-b 2)))
    (destructuring-bind (name type cursor) spec
      (it name
        (let ((nshell.presentation::*vi-mode-enabled* t))
          (is-input-state (reduce-once-state
                           (input-state :buffer "abcdef" :cursor-pos 3)
                           type)
                          :mode :insert :cursor-pos cursor)))))
  (it "ctrl-t-transposes-the-characters-around-the-cursor"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (is-input-state (reduce-once-state
                       (input-state :buffer "abcdef" :cursor-pos 3)
                       :ctrl-t)
                      :mode :insert :buffer "abdcef" :cursor-pos 4)))
  (it "ctrl-r-starts-history-search"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (is-input-state (reduce-once-state
                       (input-state :buffer "abcdef" :cursor-pos 3)
                       :ctrl-r)
                      :mode :search))))

