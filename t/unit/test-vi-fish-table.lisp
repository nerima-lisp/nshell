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

(defparameter +fish-vi-row-events+
  '(("hash-comment" :execute) ("v-hash" :execute) ("multi-hash" :execute)
    ("ins-alt-hash" :execute)
    ("n-up" :history-prev) ("n-k" :history-prev) ("n-j" :history-next))
  "The rows whose keys run the line or walk the history, with those outputs in
order. Every other row must do neither.")

(defun fish-vi-run-row (row)
  "Return the (BUFFER CURSOR MODE) the reducer reaches for ROW, and the execute
and history outputs it produced on the way."
  (let ((nshell.presentation::*vi-mode-enabled* t)
        (state (input-state
                :buffer (fish-vi-field row "buffer")
                :cursor-pos (fish-vi-field row "cursor")
                :mode (if (string= "normal" (fish-vi-field row "mode"))
                          :vi-command
                          :insert))))
    (let ((history (apply #'history-with-lines
                          (fish-vi-field row "history")))
          (events '()))
      (dolist (token (fish-vi-field row "keys"))
        (multiple-value-bind (next output)
            (nshell.presentation:reduce-input-state
             state (fish-vi-key-event token))
          (when (member output '(:execute :history-prev :history-next))
            (push output events))
          (setf state
                ;; The REPL runs the history word search; do the same here.
                (case output
                  (:history-token-older
                   (nth-value 0 (nshell.presentation::history-token-search-state
                                 next history :older)))
                  (:history-token-newer
                   (nth-value 0 (nshell.presentation::history-token-search-state
                                 next history :newer)))
                  (otherwise next)))))
      (values (list (nshell.presentation:input-state-buffer state)
                    (nshell.presentation:input-state-cursor-pos state)
                    (fish-vi-state-mode state))
              (nreverse events)))))

(defun reduce-once-state-for-event (state event)
  (nth-value 0 (nshell.presentation:reduce-input-state state event)))

(defun fish-vi-row-expected (row)
  (list (fish-vi-field row "buffer_after")
        (fish-vi-field row "cursor_after")
        (fish-vi-field row "mode_after")))

(defparameter +fish-vi-pending+
  '(("A key that is no motion ends a waiting operator; fish keeps it waiting"
     "kd-d-right-w" "kd-d-r-w")
    ("Alt and Ctrl editing chords do nothing in normal mode"
     "kd-n-alt-d" "kd-n-alt-b" "kd-n-ctrl-u" "kd-n-ctrl-w" "kd-n-ctrl-k-multi"
     "kd-n-ctrl-left")
    ("Home and Ctrl-U work on the whole buffer, not on the current line"
     "kd-multi-ins-home" "kd-multi-ins-ctrl-u")
    ("g followed by an unbound key swallows that key" "kd-g-i")
    ("Cursor or text differs after a vi command"
     "kd-multi-0-x-caps" "kd-multi-e-k" "kd-n-3-caps-g" "kd-y-0" "kd-d-e-caps"
     "kd-replace-ctrl-e" "kd-multi-d-c"))
  "Rows the reducer does not match yet, grouped as (REASON ID...). A row that starts passing fails its test until it is removed here.")

(defun fish-vi-nshell-row (id buffer cursor mode &optional pending)
  "What nshell must reach for row ID where it differs from fish. PENDING marks
a row nshell does not reach yet."
  (list id (list buffer cursor mode) pending))

(defparameter +fish-vi-divergent+
  (flet ((row (&rest arguments) (apply #'fish-vi-nshell-row arguments)))
    (list
     (list "User history and forward bindings override fish vi keys"
           (row "redo" "abc" 0 "search")
           (row "ins-ctrl-r" "abcdef" 3 "search")
           (row "ins-ctrl-f" "abcdef" 4 "insert"))
     (list "nshell moves by grapheme cluster, fish by code point"
           (row "combining-l" (format nil "e~Ca" (code-char #x301)) 2 "default")
           (row "combining-x" "a" 0 "default")
           (row "wide-tilde" (format nil "E~CA" (code-char #x301)) 2 "default"))
     (list "nshell preserves its language comment rules"
           (row "hash-comment" "#echo hi" 8 "insert")
           (row "multi-hash" (format nil "#abc~%#def") 9 "insert")
           (row "v-hash" "#echo hi" 8 "insert")
           (row "ins-alt-hash" "#echo hi" 8 "insert"))))
  "Rows where nshell deliberately differs from fish, grouped as (REASON ROW...).")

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
        (multiple-value-bind (actual events) (fish-vi-run-row row)
          (expect (cons id events)
                  :to-equal
                  (cons id (rest (assoc id +fish-vi-row-events+
                                        :test #'string=))))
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

(describe "fish-vi-mode-parity exceptions"
  (it "keeps exactly the ten contract exceptions"
    (:tags (quote (:fish-vi-mode-parity)))
    (expect (sort (list "redo" "ins-ctrl-r" "ins-ctrl-f" "combining-l" "combining-x" "wide-tilde"
                        "hash-comment" "multi-hash" "v-hash" "ins-alt-hash") (function string<))
            :to-equal
            (sort (mapcar (function first) (fish-vi-divergent-rows)) (function string<)))))
