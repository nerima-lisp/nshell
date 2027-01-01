(in-package #:nshell/test)

;;; Vi behaviour that depends on the REPL around the pure reducer: history
;;; recall, the external editor, and what a redraw shows for each mode.

(defun %vi-parity-run (state keys)
  "Feed KEYS to STATE, running the history handlers the REPL runs for them."
  (setf nshell.presentation::*input-state* state)
  (dolist (key keys nshell.presentation::*input-state*)
    (multiple-value-bind (next output)
        (if (characterp key)
            (reduce-once nshell.presentation::*input-state* :char key)
            (reduce-once nshell.presentation::*input-state* key))
      (setf nshell.presentation::*input-state* next)
      (capture-standard-output
        (case output
          (:history-prev (nshell.presentation::%process-history-prev-output-event))
          (:history-next (nshell.presentation::%process-history-next-output-event)))))))

(defmacro with-vi-parity-history ((&rest lines) &body body)
  `(with-repl-test-state
     (let ((nshell.presentation::*vi-mode-enabled* t)
           (nshell.presentation::*history-loading-enabled-p* nil)
           (nshell.presentation::*history* (history-with-lines ,@lines)))
       (with-temporary-function
           ('nshell.presentation::render-prompt-cont (lambda () nil))
         ,@body))))

(defun %vi-parity-summary (state)
  (list (nshell.presentation:input-state-buffer state)
        (nshell.presentation:input-state-cursor-pos state)
        (nshell.presentation:input-state-mode state)))

(defun %vi-parity-redraw (&rest initargs)
  (with-stable-repl-prompt ()
    (with-fixed-terminal-size (24 80)
      (with-repl-render-state ()
        (let ((nshell.presentation::*input-state* (apply #'input-state initargs))
              (nshell.presentation::*interactive-terminal-installed-p* t))
          (capture-standard-output
            (nshell.presentation::render-prompt-cont)))))))

(defun %vi-parity-selection (text)
  (with-output-to-string (*standard-output*)
    (nshell.presentation::%write-styled
     text :selection (nshell.domain.configuration:default-theme))))

(describe "vi history recall keeps normal mode"
  (it "k walks further back and j returns, without typing into the line"
    (with-vi-parity-history ("echo one" "cat two")
      (let ((start (input-state :buffer "" :cursor-pos 0 :mode :vi-command)))
        (expect '("cat two" 6 :vi-command)
                :to-equal (%vi-parity-summary (%vi-parity-run start '(#\k))))
        (expect '("echo one" 7 :vi-command)
                :to-equal (%vi-parity-summary (%vi-parity-run start '(#\k #\k))))
        (expect '("cat two" 6 :vi-command)
                :to-equal (%vi-parity-summary (%vi-parity-run start '(#\k #\k #\j)))))))
  (it "arrow recall in insert mode stays in insert mode with the cursor at the end"
    (with-vi-parity-history ("echo one")
      (expect '("echo one" 8 :insert)
              :to-equal (%vi-parity-summary
                         (%vi-parity-run (input-state :buffer "" :cursor-pos 0)
                                         '(:up)))))))

(describe "vi external editor keeps normal mode"
  (it "returns to normal mode on the last character of the edited line"
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t)
            (nshell.presentation::*input-state*
              (input-state :buffer "echo foo" :cursor-pos 7 :mode :vi-command)))
        (with-temporary-functions
            (('nshell.presentation::%run-external-editor
              (lambda (argv path) (declare (ignore argv path)) 0))
             ('nshell.presentation::%read-editor-buffer
              (lambda (path) (declare (ignore path)) "echo edited"))
             ('nshell.presentation::render-prompt-cont (lambda () nil)))
          (capture-standard-output
            (nshell.presentation::%process-edit-command-output-event)))
        (expect '("echo edited" 10 :vi-command)
                :to-equal (%vi-parity-summary
                           nshell.presentation::*input-state*))))))

(describe "vi prompt mode colors"
  (it "uses fish roles for pending and continuous edits"
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (dolist (row '((#\r :prompt-mode-insert) (#\R :prompt-mode-replace)
                       (#\f :prompt-mode-replace) (#\d :prompt-mode-replace)
                       (#\h :prompt-mode-normal)))
          (let ((nshell.presentation::*input-state*
                  (reduce-once-state (input-state :buffer "abc" :cursor-pos 1 :mode :vi-command)
                                     :char (first row))))
            (expect (second row) :to-be
                    (nshell.presentation::%vi-mode-segment-role
                     (nshell.presentation::%vi-mode-prompt-text)))))))))

(describe "vi pending replace shows replace mode"
  (it "shows the [R] mark and the underline cursor until the character arrives"
    (with-repl-test-state
      (let* ((nshell.presentation::*vi-mode-enabled* t)
             (pending (reduce-once-state
                       (input-state :buffer "echo foo" :cursor-pos 0 :mode :vi-command)
                       :char #\r))
             (done (reduce-once-state pending :char #\z))
             (cancelled (reduce-once-state pending :escape))
             (underline (%capture-vi-cursor-shape :replace))
             (block-shape (%capture-vi-cursor-shape :normal)))
        (flet ((mark (state)
                 (let ((nshell.presentation::*input-state* state))
                   (nshell.presentation::%vi-mode-prompt-text))))
          (expect "[R]" :to-equal (mark pending))
          (expect "[N]" :to-equal (mark done))
          (expect "[N]" :to-equal (mark cancelled)))
        (expect (search underline
                        (%vi-parity-redraw :buffer "echo foo" :cursor-pos 0
                                           :mode :vi-command
                                           :vi-session (nshell.presentation::input-state-vi-session
                                                        pending)))
                :to-be-truthy)
        (expect (search block-shape
                        (%vi-parity-redraw :buffer "echo foo" :cursor-pos 0
                                           :mode :vi-command))
                :to-be-truthy)))))

(defun %capture-vi-cursor-shape (shape)
  (capture-standard-output
    (nshell.infrastructure.terminal:ansi-set-vi-mode-cursor-shape shape)))

(describe "vi visual selection highlight"
  (it "highlights the selected characters in either direction and only in visual mode"
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (loop for (anchor cursor) in '((5 7) (7 5))
              do (expect (search (%vi-parity-selection "foo")
                                 (%vi-parity-redraw :buffer "echo foo bar"
                                                    :cursor-pos cursor
                                                    :mode :vi-visual
                                                    :vi-visual-anchor anchor))
                         :to-be-truthy))
        (expect (search (%vi-parity-selection "foo")
                        (%vi-parity-redraw :buffer "echo foo bar" :cursor-pos 7
                                           :mode :vi-command))
                :to-be nil))))
  (it "keeps the syntax colours of the text around the selection"
    (let* ((theme (nshell.domain.configuration:default-theme))
           (text "echo foo bar")
           (argument (with-output-to-string (*standard-output*)
                       (nshell.presentation::%write-styled "bar" :argument theme)))
           (output (with-output-to-string (*standard-output*)
                     (nshell.presentation::render-edit-buffer
                      text theme :selection-start 5 :selection-end 8))))
      (expect (search argument output) :to-be-truthy))))

(defparameter +vi-parity-visual-yank-rows+
  ;; (start-cursor keys cursor-after), measured on fish 4.9.3.
  '((15 "vby" 15) (12 "vby" 13) (5 "vey" 8) (13 "vey" 15)
    (6 "vy" 7) (0 "vy" 1) (5 "veoy" 8)))

(describe "vi visual yank clipboard"
  (it "copies the selected word once and keeps it available for put"
    (with-repl-test-state
      (let* ((nshell.presentation::*vi-mode-enabled* t)
             (copied nil)
             (nshell.infrastructure.terminal::*clipboard-host-writer*
               (lambda (text) (push text copied)))
             (state (input-state :buffer "echo foo bar" :cursor-pos 5 :mode :vi-command)))
        (loop for ch across "vey"
              do (multiple-value-bind (next output) (reduce-once state :char ch)
                   (setf state next)
                   (when (eq output :copy)
                     (let ((nshell.presentation::*input-state* next))
                       (with-stable-repl-prompt (:text "PROMPT> ")
                         (with-fixed-terminal-size (24 80)
                           (capture-process-output-event output)))))))
        (expect '("foo") :to-equal copied)
        (is-input-state state :buffer "echo foo bar" :cursor-pos 8
                        :mode :vi-command :kill-ring '("foo"))))))

(describe "vi visual yank cursor"
  (it "lands just past the selection as fish does"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (loop for (start keys expected) in +vi-parity-visual-yank-rows+
            do (let ((state (input-state :buffer "echo foo bar baz"
                                         :cursor-pos start :mode :vi-command)))
                 (loop for key across keys
                       do (setf state (reduce-once-state state :char key)))
                 (expect (list start keys expected :vi-command)
                         :to-equal (list start keys
                                         (nshell.presentation:input-state-cursor-pos state)
                                         (nshell.presentation:input-state-mode state)))))))
  (it "pastes where fish pastes after a backward selection"
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (state (input-state :buffer "echo foo bar baz" :cursor-pos 15
                              :mode :vi-command)))
      (dolist (key '(#\v #\b #\y #\p))
        (setf state (reduce-once-state state :char key)))
      (expect "echo foo bar bazbaz"
              :to-equal (nshell.presentation:input-state-buffer state)))))

(defun %vi-parity-suggested (keys)
  "Press Escape on `echo al' with its suggestion showing, then KEYS."
  (let ((state (input-state :buffer "echo al" :cursor-pos 7
                            :suggestion "pha beta gamma")))
    (dolist (key (cons :escape keys) state)
      (setf state (if (characterp key)
                      (reduce-once-state state :char key)
                      (reduce-once-state state key))))))

(defparameter +vi-parity-suggestion-rows+
  ;; (keys buffer cursor mode), measured on fish 4.9.3 from `echo al'.
  '(((#\l) "echo alpha beta gamma" 20 :vi-command)
    ((:right) "echo alpha beta gamma" 20 :vi-command)
    ((:end) "echo alpha beta gamma" 20 :vi-command)
    ((#\$) "echo alpha beta gamma" 20 :vi-command)
    ((#\0 #\$) "echo al" 6 :vi-command)
    ((#\0 #\$ #\$) "echo alpha beta gamma" 20 :vi-command)
    ((#\h #\l) "echo al" 6 :vi-command)
    ((#\e) "echo alpha" 9 :vi-command)
    ((#\E) "echo alpha" 9 :vi-command)
    ((#\w) "echo alpha " 10 :vi-command)
    ((#\W) "echo alpha " 10 :vi-command)
    ((#\e #\e) "echo alpha beta" 14 :vi-command)
    ((#\w #\w) "echo alpha beta " 15 :vi-command)
    ((#\2 #\e) "echo alpha beta" 14 :vi-command)
    ((#\b #\e) "echo al" 6 :vi-command)
    ((#\b #\e #\e) "echo alpha" 9 :vi-command)
    ((#\v #\l) "echo alpha beta gamma" 20 :vi-visual)
    ((#\v #\e) "echo alpha" 9 :vi-visual)))

(describe "vi normal mode keeps the autosuggestion"
  (it "accepts it from the last character as fish does"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (loop for (keys buffer cursor mode) in +vi-parity-suggestion-rows+
            do (expect (list keys buffer cursor mode)
                       :to-equal (cons keys (%vi-parity-summary
                                             (%vi-parity-suggested keys)))))))
  (it "keeps showing it across Escape and motions, and drops it on an edit"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (dolist (keys '(() (#\h) (#\0) (#\b) (#\v) (#\v #\h #\v)))
        (expect "pha beta gamma"
                :to-equal (nshell.presentation:input-state-suggestion
                           (%vi-parity-suggested keys))))
      (expect (nshell.presentation:input-state-suggestion
               (%vi-parity-suggested '(#\x)))
              :to-be nil)))
  (it "asks the REPL for a new suggestion after a normal-mode edit"
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t)
            (nshell.presentation::*input-state*
              (input-state :buffer "echo al" :cursor-pos 6 :mode :vi-command))
            (events nil))
        (with-temporary-function
            ('nshell.presentation::process-output-event
             (lambda (event) (push event events) nil))
          (nshell.presentation::%process-input-event (input-key-event :char #\x)))
        (expect '(:suggest-update) :to-equal events)))))

(describe "vi normal mode shows recomputed suggestions"
  (it "applies a worker result that arrives in normal, visual or replace mode"
    (with-repl-test-state
      (let ((nshell.presentation::*suggestion-worker-state*
              (nshell.presentation::%make-suggestion-worker-state)))
        (dolist (mode '(:vi-command :vi-visual :vi-replace))
          (let ((nshell.presentation::*input-state*
                  (input-state :buffer "git comm" :cursor-pos 7 :mode mode)))
            (expect (nshell.presentation::%current-suggestion-worker-result-p
                     (nshell.presentation::%make-suggestion-worker-result
                      :generation 0 :text "git comm" :suggestion "it"))
                    :to-be-truthy))))))
  (it "keeps it through replace mode until the line changes"
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (expect "pha beta gamma"
              :to-equal (nshell.presentation:input-state-suggestion
                         (%vi-parity-suggested '(#\R :escape))))))
  (it "asks for a new one after a clipboard paste"
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t)
            (nshell.presentation::*input-state*
              (input-state :buffer "ab" :cursor-pos 1 :mode :vi-command))
            (requests 0))
        (with-temporary-functions
            (('nshell.infrastructure.terminal:read-host-clipboard (lambda () "XY"))
             ('nshell.presentation::%request-current-input-state-suggestion
              (lambda (&optional text) (declare (ignore text)) (incf requests))))
          (nshell.presentation::vi-put-from-clipboard t))
        (expect 1 :to-equal requests)))))

(defun %vi-parity-keys (buffer cursor keys)
  "Press KEYS in normal mode; return the state and the outputs they produced.
A string is typed as characters, a keyword is a named key and (:paste TEXT) is
a bracketed paste."
  (let ((nshell.presentation::*vi-mode-enabled* t)
        (state (input-state :buffer buffer :cursor-pos cursor :mode :vi-command))
        (outputs '()))
    (flet ((press (type &optional char)
             (multiple-value-bind (next output) (reduce-once state type char)
               (setf state next)
               (push output outputs))))
      (dolist (key keys)
        (cond ((stringp key) (loop for char across key do (press :char char)))
              ((consp key)
               (multiple-value-bind (next output)
                   (reduce-once state :paste nil nil
                                (list :protocol :bracketed :text (second key)))
                 (setf state next)
                 (push output outputs)))
              (t (press key)))))
    (values state (nreverse outputs))))

(defun %vi-parity-line (state)
  (list (nshell.presentation:input-state-buffer state)
        (nshell.presentation:input-state-cursor-pos state)
        (nshell.presentation:input-state-mode state)))

(describe "vi unfinished commands keep the line"
  (it "does not run it on Enter"
    (dolist (keys '(("d") ("c") ("y") ("f") ("di") ("v") ("vl")))
      (multiple-value-bind (state outputs)
          (%vi-parity-keys "rm -i old.log" 0 (append keys '(:enter)))
        (expect (list keys (member :execute outputs)) :to-equal (list keys nil))
        (expect "rm -i old.log"
                :to-equal (nshell.presentation:input-state-buffer state)))))
  (it "does not clear it on Ctrl-C"
    (dolist (keys '(("d") ("c") ("y") ("f") ("di") ("v")))
      (expect "rm -i old.log"
              :to-equal (nshell.presentation:input-state-buffer
                         (%vi-parity-keys "rm -i old.log" 0
                                          (append keys '(:ctrl-c)))))))
  (it "deletes only the character under the cursor on Ctrl-C while replacing"
    (expect '("cho old.log" 0 :vi-command)
            :to-equal (%vi-parity-line
                       (%vi-parity-keys "echo old.log" 0 '("r" :ctrl-c))))
    (expect '("Zho old.log" 1 :vi-replace)
            :to-equal (%vi-parity-line
                       (%vi-parity-keys "echo old.log" 0 '("RZ" :ctrl-c))))))

(describe "vi undo"
  (it "restores the line after every kind of change"
    (dolist (keys '(("vld") ("vlx") ("~") ("Sabc" :escape) ("oz" :escape)
                    ("Oz" :escape) ("gUw") ("J") ("vl~")
                    ("vlcZ" :escape) ("iabc" :escape) ("dw") ("x")))
      (let ((state (%vi-parity-keys (format nil "make all~%make test") 12
                                    (append keys '("u")))))
        (expect (list keys (nshell.presentation:input-state-buffer state))
                :to-equal (list keys (format nil "make all~%make test")))))))

(describe "vi history recall in normal mode"
  (it "keeps the kill ring and lets u restore the draft"
    (let* ((previous (%vi-parity-keys "echo" 0 '("yw")))
           (recalled (nshell.presentation::make-replacement-input-state
                      previous "echo bbb")))
      (expect '("echo bbb" 7 :vi-command)
              :to-equal (%vi-parity-line recalled))
      (expect '("echo")
              :to-equal (nshell.presentation::input-state-kill-ring recalled))
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (expect "echo"
                :to-equal (nshell.presentation:input-state-buffer
                           (reduce-once-state recalled :char #\u)))))))

(describe "vi Ctrl-C can be undone"
  (it "brings the line back as fish does"
    (expect "echo hello"
            :to-equal (nshell.presentation:input-state-buffer
                       (%vi-parity-keys "echo hello" 9 '(:ctrl-c :escape "u"))))
    (expect "echo hell"
            :to-equal (nshell.presentation:input-state-buffer
                       (%vi-parity-keys "echo hello" 9 '("x" :ctrl-c :escape "u"))))
    (expect '("echo hello" 9 :vi-command)
            :to-equal (%vi-parity-line
                       (%vi-parity-keys "echo hello" 9
                                        '("A" :ctrl-c :escape "u"))))))

(defun %vi-parity-recalled (keys text)
  "Press KEYS on `echo' in normal mode, recall TEXT as the REPL does."
  (let ((nshell.presentation::*vi-mode-enabled* t))
    (nshell.presentation::make-replacement-input-state
     (%vi-parity-keys "echo" 3 keys) text)))

(defun %vi-parity-press (state type &optional char)
  (let ((nshell.presentation::*vi-mode-enabled* t))
    (multiple-value-list (reduce-once state type char))))

(describe "vi history recall across modes"
  (it "stays visual and keeps the selection anchor"
    (let ((recalled (%vi-parity-recalled '("v") "echo aaa")))
      (expect '("echo aaa" 7 :vi-visual) :to-equal (%vi-parity-line recalled))
      (expect 3 :to-equal (nshell.presentation::input-state-vi-visual-anchor recalled))))
  (it "does nothing on Up while an operator waits"
    (multiple-value-bind (state outputs) (%vi-parity-keys "echo" 3 '("d" :up))
      (expect '("echo" 3 :vi-d) :to-equal (%vi-parity-line state))
      (expect (member :history-prev outputs) :to-be nil)))
  (it "walks on with k over a recalled multiline command, then moves lines"
    (let* ((recalled (%vi-parity-recalled '() (format nil "line1~%line2")))
           (again (%vi-parity-press recalled :char #\k))
           (moved (%vi-parity-press
                   (first (%vi-parity-press recalled :char #\h)) :char #\k)))
      (expect :history-prev :to-be (second again))
      (expect :redraw :to-be (second moved))
      (expect 3 :to-equal (nshell.presentation:input-state-cursor-pos (first moved)))))
  (it "deletes the character instead of recalling while r waits"
    (dolist (key '(:up :down :left :right))
      (multiple-value-bind (state outputs) (%vi-parity-keys "echo" 3 (list "r" key))
        (expect (list key "ech" 2 :vi-command)
                :to-equal (cons key (%vi-parity-line state)))
        (expect (member :history-prev outputs) :to-be nil)))))

(describe "vi arrows while a target character is awaited"
  (it "keeps f, F, t and T waiting and runs the arrow after the find"
    (loop for (keys cursor history . expected)
            in '((("f" :up "b") 0 :history-prev "echo abc xbz" 6 :vi-command)
                 (("t" :down "b") 0 :history-next "echo abc xbz" 5 :vi-command)
                 (("F" :up "e") 11 :history-prev "echo abc xbz" 0 :vi-command)
                 (("T" :up "k") 11 :history-prev "echo abc xbz" 11 :vi-command)
                 (("v" "f" :up "c") 0 :history-prev "echo abc xbz" 1 :vi-visual))
          do (multiple-value-bind (state outputs)
                 (%vi-parity-keys "echo abc xbz" cursor keys)
               (expect (list keys (%vi-parity-line state))
                       :to-equal (list keys expected))
               (expect (list keys (find-if (lambda (output)
                                             (member output '(:history-prev
                                                              :history-next)))
                                           outputs))
                       :to-equal (list keys history)))))
  (it "moves between the lines of a buffer with Up and Down in normal mode"
    (loop for (keys cursor expected) in '(((:up) 16 7)
                                          ((:up :down) 16 15)
                                          ((:down) 6 14))
          do (multiple-value-bind (state outputs)
                 (%vi-parity-keys (format nil "one two~%three four") cursor keys)
               (expect (list keys (nshell.presentation:input-state-cursor-pos state))
                       :to-equal (list keys expected))
               (expect (member :history-prev outputs) :to-be nil))))
  (it "deletes nothing for a word object named after an arrow"
    (loop for (keys mode) in '((("di" :up "w") :vi-command)
                               (("da" :down "W") :vi-command)
                               (("ci" :up "w") :insert)
                               (("ca" :up "w") :insert))
          do (multiple-value-bind (state outputs)
                 (%vi-parity-keys "echo abc" 0 keys)
               (expect (list keys (%vi-parity-line state))
                       :to-equal (list keys (list "echo abc" 0 mode)))
               (expect (member :history-prev outputs) :to-be nil))))
  (it "cancels an operator waiting for its target"
    (dolist (keys '(("df" :up "b") ("df" :left "b") ("cf" :right "b")
                    ("yt" :down "b")))
      (expect (list keys (%vi-parity-line (%vi-parity-keys "echo abc xbz" 0 keys)))
              :to-equal (list keys '("echo abc xbz" 0 :vi-command)))))
  (it "runs left and right after the target is found or missed"
    (loop for (keys cursor . expected)
            in '((("f" :left "b") 0 "echo abc xbz" 5 :vi-command)
                 (("f" :right "b") 0 "echo abc xbz" 7 :vi-command)
                 (("t" :left "b") 0 "echo abc xbz" 4 :vi-command)
                 (("f" :left :left "b") 0 "echo abc xbz" 4 :vi-command)
                 (("f" :left "q") 4 "echo abc xbz" 3 :vi-command)
                 (("F" :right "e") 11 "echo abc xbz" 1 :vi-command)
                 (("v" "f" :left "x") 0 "echo abc xbz" 8 :vi-visual))
          do (expect (list keys (%vi-parity-line
                                 (%vi-parity-keys "echo abc xbz" cursor keys)))
                     :to-equal (list keys expected))))
  (it "still applies a delimiter object named after an arrow"
    (multiple-value-bind (state outputs)
        (%vi-parity-keys "a \"bc\"" 3 '("di" :up "\""))
      (declare (ignore outputs))
      (expect "a \"\"" :to-equal (nshell.presentation:input-state-buffer state)))))

(defun %vi-parity-table (rows)
  "Each row is (buffer cursor keys buffer-after cursor-after mode), as fish 4.9.3
does it."
  (loop for (buffer cursor keys . expected) in rows
        do (expect (list* buffer cursor keys expected)
                   :to-equal
                   (list* buffer cursor keys
                          (%vi-parity-line
                           (%vi-parity-keys buffer cursor keys))))))

(describe "vi operations measured in fish"
  (it "leaves the cursor where fish does after a delete"
    (%vi-parity-table
     (list
      (list "git push" 0 '("lvldp") "git push" 2 :vi-command)
      (list "git push" 7 '("vbd") "git " 2 :vi-command)
      (list "git push" 7 '("db") "git " 3 :vi-command)
      (list "git push" 7 '("dbx") "git" 2 :vi-command)
      (list "git push" 7 '("vbdx") "gi " 2 :vi-command)
      (list "git push" 7 '("vhhhdp") "gitpush " 6 :vi-command)
      (list "git push" 3 '("vld") "gitush" 2 :vi-command)
      (list "git push -f" 4 '("dB") "ush -f" 0 :vi-command)
      (list "git push -f" 4 '("cBZ") "Zush -f" 1 :insert)
      (list "cat /tmp/a.txt" 8 '("dB") "cat a.txt" 4 :vi-command)
      (list "foo bar baz" 5 '("vldp") "foo bar baz" 6 :vi-command)
      (list "foo bar baz" 5 '("vlxp") "foo b arbaz" 7 :vi-command)
      (list "foo bar baz" 10 '("vldp") "foo bar bza" 9 :vi-command)
      (list "foo bar baz" 10 '("vhdp") "foo bar azb" 9 :vi-command))))
  (it "moves a visual selection with j and k"
    (%vi-parity-table
     (list
      (list "make all
make test
make xy" 3 '("vj") "make all
make test
make xy" 12 :vi-visual)
      (list "make all
make test
make xy" 22 '("vkk") "make all
make test
make xy" 3 :vi-visual)
      (list "make all
make test
make xy" 3 '("vjdp") "make all
make test
make xy" 12 :vi-command)
      (list "make all
make test
make xy" 3 '("vjyp") "make all
make e all
maketest
make xy" 23 :vi-command)
      (list "make all
make test
make xy" 3 '("vjjdp") "make all
make test
make xy" 22 :vi-command)
      (list "make all
make test
make xy" 12 '("vkdp") "make all
make test
make xy" 12 :vi-command)
      (list "foo bar" 2 '("vkd") "fo bar" 1 :vi-command))))
  (it "keeps the operator waiting on G and gg"
    (%vi-parity-table
     (list
      (list "make all
make test
make xy" 0 '("dG") "make all
make test
make xy" 0 :vi-d)
      (list "make all
make test
make xy" 0 '("dgg") "make all
make test
make xy" 0 :vi-d)
      (list "make all
make test
make xy" 0 '("cG") "make all
make test
make xy" 0 :vi-c)
      (list "make all
make test
make xy" 0 '("cgg") "make all
make test
make xy" 0 :vi-c)
      (list "make all
make test
make xy" 0 '("yG") "make all
make test
make xy" 0 :vi-d)
      (list "make all
make test
make xy" 12 '("dG") "make all
make test
make xy" 12 :vi-d)
      (list "make all
make test
make xy" 12 '("dgg") "make all
make test
make xy" 12 :vi-d)
      (list "make all
make test
make xy" 12 '("cG") "make all
make test
make xy" 12 :vi-c)
      (list "make all
make test
make xy" 12 '("cgg") "make all
make test
make xy" 12 :vi-c)
      (list "make all
make test
make xy" 12 '("yG") "make all
make test
make xy" 12 :vi-d)
      (list "make all
make test
make xy" 25 '("dG") "make all
make test
make xy" 25 :vi-d)
      (list "make all
make test
make xy" 25 '("dgg") "make all
make test
make xy" 25 :vi-d)
      (list "make all
make test
make xy" 25 '("cG") "make all
make test
make xy" 25 :vi-c)
      (list "make all
make test
make xy" 25 '("cgg") "make all
make test
make xy" 25 :vi-c)
      (list "make all
make test
make xy" 25 '("yG") "make all
make test
make xy" 25 :vi-d)
      (list "foo bar baz" 0 '("dGw") "bar baz" 0 :vi-command)
      (list "foo bar baz" 4 '("dggw") "foo baz" 4 :vi-command))))
  (it "joins lines with x on a newline"
    (%vi-parity-table
     (list
      (list "make all
make test
make xy" 8 '("x") "make allmake test
make xy" 8 :vi-command)
      (list "make all
make test
make xy" 8 '(:delete) "make allmake test
make xy" 8 :vi-command)
      (list "make all
make test
make xy" 7 '("x") "make al
make test
make xy" 7 :vi-command))))
  (it "puts the cursor on the last character after J on the last line"
    (%vi-parity-table
     (list
      (list "foo bar baz" 0 '("J") "foo bar ba" 9 :vi-command)
      (list "foo bar baz" 0 '("2J") "foo bar ba" 9 :vi-command)
      (list "make all
make test
make xy" 22 '("J") "make all
make test
make x" 24 :vi-command))))
  (it "ignores y _"
    (%vi-parity-table
     (list
      (list "foo bar baz" 5 '("y_") "foo bar baz" 5 :vi-d))))
  (it "yanks down with y j as fish does"
    (%vi-parity-table
     (list
      (list "foo bar baz" 0 '("yj") "foo bar baz" 0 :vi-command)
      (list "foo bar baz" 5 '("yj") "foo bar baz" 5 :vi-command)
      (list "foo bar baz" 10 '("yj") "foo bar bza" 9 :vi-command)
      (list "foo bar baz" 0 '("yjP") "ffoo bar baz" 0 :vi-command)
      (list "foo bar baz" 10 '("yjP") "foo bar bzza" 9 :vi-command)
      (list "make all
make test
make xy" 3 '("yj") "make all
make test
make xy" 12 :vi-command)
      (list "make all
make test
make xy" 3 '("2yj") "make all
make test
make xy" 22 :vi-command)
      (list "make all
make test
make xy" 3 '("yjP") "make all
make all
makee test
make xy" 21 :vi-command)
      (list "make all
make test
make xy" 17 '("yj") "make all
make tet
make xys" 24 :vi-command)
      (list "make all
make test
make xy" 22 '("yj") "make all
make test
make xy" 22 :vi-command)
      (list "make all
make test
make xy" 25 '("yj") "make all
make test
make yx" 24 :vi-command))))
  (it "yanks the next bracket pair with y i b"
    (%vi-parity-table
     (list
      (list "echo (foo bar) baz" 0 '("yib") "echo (foo bar) baz" 13 :vi-command)
      (list "echo (foo bar) baz" 6 '("yib") "echo (foo bar) baz" 13 :vi-command)
      (list "echo (foo bar) baz" 13 '("yib") "echo (foo bar) baz" 13 :vi-command)
      (list "echo (foo bar) baz" 15 '("yib") "echo (foo bar) baz" 15 :vi-command)
      (list "a (bb) c (dd) e" 3 '("yib") "a (bb) c (dd) e" 5 :vi-command)
      (list "a (bb) c (dd) e" 7 '("yib") "a (bb) c (dd) e" 12 :vi-command)
      (list "x [ab] {cd}" 0 '("yib") "x [ab] {cd}" 5 :vi-command)
      (list "echo (foo bar) baz" 0 '("yibP") "echo (foo barfoo bar) baz" 19 :vi-command)
      (list "foo bar baz" 5 '("yib") "foo bar baz" 5 :vi-command))))
  (it "enters insert on c i ( and c a ( outside brackets"
    (%vi-parity-table
     (list
      (list "foo bar baz" 5 '("ci(") "foo bar baz" 5 :insert)
      (list "foo bar baz" 5 '("ca(") "foo bar baz" 5 :insert)
      (list "echo (foo bar) baz" 0 '("ci(") "echo (foo bar) baz" 0 :insert)
      (list "echo (foo bar) baz" 0 '("ca)") "echo (foo bar) baz" 0 :insert)
      (list "echo (foo bar) baz" 15 '("ci(") "echo (foo bar) baz" 6 :insert)
      (list "echo (foo bar) baz" 15 '("ca(") "echo (foo bar) baz" 5 :insert)
      (list "echo (foo bar) baz" 15 '("ci)") "echo (foo bar) baz" 14 :insert)
      (list "a (bb) c (dd) e" 14 '("ca(") "a (bb) c (dd) e" 9 :insert))))
  (it "runs gu and gU on the word at once"
    (%vi-parity-table
     (list
      (list "Foo BAr baz" 0 '("gu") "foo BAr baz" 4 :vi-command)
      (list "Foo BAr baz" 2 '("gU") "FoO BAr baz" 4 :vi-command)
      (list "Foo BAr baz" 5 '("gu") "Foo Bar baz" 8 :vi-command)
      (list "Foo BAr baz" 10 '("gU") "Foo BAr baZ" 10 :vi-command)
      (list "Foo Bar Baz" 0 '("guw") "foo Bar Baz" 8 :vi-command)
      (list "Foo Bar Baz" 5 '("guw") "Foo Bar Baz" 10 :vi-command)
      (list "Foo Bar Baz" 0 '("g~w") "fOO Bar Baz" 4 :vi-command)
      (list "Foo Bar Baz" 5 '("g~w") "Foo BAR Baz" 8 :vi-command)
      (list "Foo BAr baz" 0 '("guu") "Foo BAr baz" 4 :vi-command))))
  (it "undoes replace mode one step at a time"
    (%vi-parity-table
     (list
      (list "foo 41 baz" 4 '("Rxy" :escape "u") "foo x baz" 5 :vi-command)
      (list "foo 41 baz" 4 '("Rxy" :escape "uu") "foo x1 baz" 5 :vi-command)
      (list "foo 41 baz" 4 '("Rxyz" :escape "u") "foo xybaz" 6 :vi-command)
      (list "foo 41 baz" 4 '("Rx" :escape "u") "foo 1 baz" 4 :vi-command)
      (list "abcdef" 0 '("R123" :escape "u") "12def" 2 :vi-command)
      (list "abc" 2 '("R123" :escape "u") "ab" 1 :vi-command)
      (list "" 0 '("Rabc" :escape "u") "" 0 :vi-command)
      (list "make all
make test
make xy" 12 '("Rxy" :escape "u") "make all
makxtest
make xy" 13 :vi-command)))))

(describe "vi J on graphemes"
  (it "rests on the start of the last grapheme of the joined line"
    (expect 0 :to-equal
            (nshell.presentation:input-state-cursor-pos
             (%vi-parity-keys (format nil "e~Cx" (code-char #x301)) 0 '("J"))))))

(describe "vi ; and , repeat the last f, F, t or T"
  (it "repeats a find that found nothing"
    (%vi-parity-table
     '(("ab.cd.ef.gh" 0 ("f.fz;") "ab.cd.ef.gh" 2 :vi-command)
       ("ab.cd.ef.gh" 10 ("f.v,d") "ab.cd.ef" 6 :vi-command))))
  (it "moves to the next match and stops at the last one"
    (%vi-parity-table
     '(("ab.cd.ef.gh" 0 ("f.;") "ab.cd.ef.gh" 5 :vi-command)
       ("ab.cd.ef.gh" 0 ("f.;;;") "ab.cd.ef.gh" 8 :vi-command)
       ("ab.cd.ef.gh" 0 ("f.;,") "ab.cd.ef.gh" 2 :vi-command)
       ("ab.cd.ef.gh" 10 ("F.;") "ab.cd.ef.gh" 5 :vi-command)
       ("ab.cd.ef.gh" 10 ("F.,") "ab.cd.ef.gh" 8 :vi-command)
       ("ab.cd.ef.gh" 0 ("fz;") "ab.cd.ef.gh" 0 :vi-command))))
  (it "skips the neighbouring match after t and T"
    (%vi-parity-table
     '(("ab.cd.ef.gh" 0 ("t.;") "ab.cd.ef.gh" 4 :vi-command)
       ("ab.cd.ef.gh" 0 ("t.;;") "ab.cd.ef.gh" 7 :vi-command)
       ("ab.cd.ef.gh" 0 ("t.;,") "ab.cd.ef.gh" 3 :vi-command)
       ("ab.cd.ef.gh" 10 ("T.;") "ab.cd.ef.gh" 6 :vi-command)
       ("ab.cd.ef.gh" 10 ("T.,") "ab.cd.ef.gh" 9 :vi-command))))
  (it "ignores a count"
    (%vi-parity-table
     '(("ab.cd.ef.gh" 0 ("f.2;") "ab.cd.ef.gh" 5 :vi-command)
       ("ab.cd.ef.gh" 0 ("2d;") "b.cd.ef.gh" 0 :vi-command))))
  (it "crosses lines as f does"
    (let ((text (format nil "ab.cd~%ef.gh")))
      (%vi-parity-table
       (list (list text 0 '("fg") text 9 :vi-command)
             (list text 0 '("f.;") text 8 :vi-command)
             (list text 10 '("Fb") text 1 :vi-command)))))
  (it "takes both ends for d, c and y"
    (%vi-parity-table
     '(("ab.cd.ef.gh" 0 ("f.d;") "abef.gh" 2 :vi-command)
       ("ab.cd.ef.gh" 0 ("f.d,") "abcd.ef.gh" 2 :vi-command)
       ("ab.cd.ef.gh" 0 ("t.d;") "a.ef.gh" 1 :vi-command)
       ("ab.cd.ef.gh" 10 ("F.d;") "ab.cdgh" 5 :vi-command)
       ("ab.cd.ef.gh" 10 ("T.d;") "ab.cd.h" 6 :vi-command)
       ("ab.cd.ef.gh" 0 ("f.c;X") "abXef.gh" 3 :insert)
       ("ab.cd.ef.gh" 0 ("t.c;X") "aX.ef.gh" 2 :insert)
       ("ab.cd.ef.gh" 0 ("f.y;P") "ab.cd.cd..ef.gh" 8 :vi-command)
       ("ab.cd.ef.gh" 10 ("F.y;P") "ab.cd.ef.ef..gh" 11 :vi-command))))
  (it "takes the character under the cursor when there is no match"
    (%vi-parity-table
     '(("ab.cd.ef.gh" 0 ("d;") "b.cd.ef.gh" 0 :vi-command)
       ("ab.cd.ef.gh" 0 ("d,") "b.cd.ef.gh" 0 :vi-command)
       ("ab.cd.ef.gh" 0 ("c;X") "Xb.cd.ef.gh" 1 :insert)
       ("ab.cd.ef.gh" 0 ("y;P") "aab.cd.ef.gh" 0 :vi-command))))
  (it "extends a visual selection"
    (%vi-parity-table
     '(("ab.cd.ef.gh" 0 ("vf.;d") "ef.gh" 0 :vi-command)
       ("ab.cd.ef.gh" 0 ("f.v;,d") "abcd.ef.gh" 1 :vi-command)
       ("ab.cd.ef.gh" 10 ("vF.;d") "ab.cd" 3 :vi-command))))
  (it "returns to the target when u undoes a repeated delete"
    (%vi-parity-table
     '(("ab.cd.ef.gh" 0 ("f.d;u") "ab.cd.ef.gh" 5 :vi-command)
       ("ab.cd.ef.gh" 10 ("F.d;u") "ab.cd.ef.gh" 5 :vi-command)))))

(describe "vi arrows in replace mode delete as fish does"
  (it "removes the character under the cursor without moving"
    (dolist (key '(:left :right :up :down :home :end :delete))
      (expect (list key '("echo bcdef" 5 :vi-replace))
              :to-equal (list key (%vi-parity-line
                                   (%vi-parity-keys "echo abcdef" 5 (list "R" key)))))))
  (it "keeps u on one deletion or one run of insertions"
    (%vi-parity-table
     '(("echo abz" 7 ("Rqw" :left :left "z" :escape "uu") "echo abz" 7 :vi-command)
       ("echo abz" 7 ("Rq" :right "w" :escape "u") "echo ab" 6 :vi-command)
       ("echo abz" 7 ("Rq" :right "w" :escape "uu") "echo abz" 7 :vi-command)
       ("echo abcdef" 5 ("Rq" :up :escape "u") "echo qbcdef" 6 :vi-command)))))

(describe "vi counted history recall"
  (it "walks as many entries as the count before k and j"
    (loop for (keys line) in '(((#\2 #\k) "echo b2")
                               ((#\k #\2 #\k) "echo a1")
                               ((#\9 #\k) "echo a1")
                               ((#\k #\k #\2 #\j) ""))
          do (with-vi-parity-history ("echo a1" "echo b2" "echo c3")
               (expect (list keys line)
                       :to-equal
                       (list keys (nshell.presentation:input-state-buffer
                                   (%vi-parity-run
                                    (input-state :buffer "" :cursor-pos 0
                                                 :mode :vi-command)
                                    keys))))))))

(describe "vi d on a selection ending in a combining mark"
  (it "keeps the put order fish has"
    (let ((text (format nil "e~Cx a~C" (code-char #x301) (code-char #x301))))
      (expect text
              :to-equal (nshell.presentation:input-state-buffer
                         (%vi-parity-keys text 3 '("vldp")))))))

(describe "vi c on an empty line"
  (it "changes nothing"
    (dolist (keys '(("cw") ("cW") ("ce") ("c" :up) ("c" :down)))
      (expect (list keys "")
              :to-equal (list keys (nshell.presentation:input-state-buffer
                                    (%vi-parity-keys "" 0 keys)))))))

(describe "vi arrows keep a visual selection"
  (it "moves the end of the selection with left and right"
    (%vi-parity-table
     (list
      (list "one two three four five six seven" 8 '("v" :left "d")
            "one twohree four five six seven" 6 :vi-command)
      (list "one two three four five six seven" 8 '("v" :left :left "d")
            "one twhree four five six seven" 5 :vi-command)
      (list "one two three four five six seven" 8 '("v" :right :right "d")
            "one two ee four five six seven" 7 :vi-command)
      (list "one two three four five six seven" 8 '("v2" :left "d")
            "one twohree four five six seven" 6 :vi-command)
      (list "abc" 0 '("v" :left "d") "bc" 0 :vi-command))))
  (it "moves by line with up and down while the line has one that way"
    (%vi-parity-table
     (list
      (list (format nil "aa bb~%cc dd~%ee ff~%gg hh") 8 '("v" :up "d")
            (format nil "aadd~%ee ff~%gg hh") 1 :vi-command)
      (list (format nil "aa bb~%cc dd~%ee ff~%gg hh") 8 '("v" :down "d")
            (format nil "aa bb~%ccff~%gg hh") 7 :vi-command)
      (list "echo abc" 4 '("v" :up) "echo abc" 4 :vi-visual)
      (list "echo abc" 4 '("v" :down "d") "echoabc" 3 :vi-command)))))

(describe "vi counts after an operator"
  (it "multiplies them with the count before it"
    (%vi-parity-table
     '(("one two three four five six seven" 0 ("d2w")
        "three four five six seven" 0 :vi-command)
       ("one two three four five six seven" 0 ("2d3w") "seven" 0 :vi-command)
       ("one two three four five six seven" 0 ("d12l")
        "e four five six seven" 0 :vi-command)
       ("one two three four five six seven" 0 ("d2e")
        " three four five six seven" 0 :vi-command)
       ("one two three four five six seven" 19 ("d2b")
        "one two ive six seven" 8 :vi-command)
       ("one two three four five six seven" 19 ("d2h")
        "one two three foufive six seven" 17 :vi-command)
       ("one two three four five six seven" 0 ("c2wX")
        "X three four five six seven" 1 :insert)
       ("one two three four five six seven" 0 ("d2wu")
        "one two three four five six seven" 0 :vi-command))))
  (it "applies to f, F, t, T, ; and ,"
    (%vi-parity-table
     '(("one two three four five six seven" 0 ("d2fo")
        "ur five six seven" 0 :vi-command)
       ("one two three four five six seven" 0 ("2dfo")
        "ur five six seven" 0 :vi-command)
       ("one two three four five six seven" 0 ("d2to")
        "o three four five six seven" 0 :vi-command)
       ("one two three four five six seven" 19 ("d2Fo")
        "one twfive six seven" 6 :vi-command)
       ("one two three four five six seven" 19 ("d2To")
        "one two three fofive six seven" 16 :vi-command)
       ("one two three four five six seven" 0 ("fod2;")
        "one twur five six seven" 6 :vi-command)
       ("ab.cd.ef.gh" 0 ("t.d2;") "a.gh" 1 :vi-command))))
  (it "only moves when f has fewer targets than the count"
    (%vi-parity-table
     '(("one two three four five six seven" 0 ("d3fo")
        "one two three four five six seven" 15 :vi-command)
       ("one two three four five six seven" 0 ("d3to")
        "o three four five six seven" 0 :vi-command)
       ("one two three four five six seven" 19 ("d3Fo")
        "five six seven" 0 :vi-command))))
  (it "never reads 0 as a digit and then takes the cursor character"
    (%vi-parity-table
     '(("one two three four five six seven" 19 ("d20") "ive six seven" 0 :vi-command)
       ("one two three four five six seven" 19 ("d0") "five six seven" 0 :vi-command))))
  (it "runs a counted word object as a word motion from the cursor"
    (%vi-parity-table
     '(("one two three four five six seven" 5 ("d2iw")
        "one tfour five six seven" 5 :vi-command)
       ("one two three four five six seven" 5 ("d2aw")
        "one tfour five six seven" 5 :vi-command)
       ("one two three four five six seven" 5 ("d1iw")
        "one tthree four five six seven" 5 :vi-command)
       ("one two three four five six seven" 5 ("c2iwX")
        "one tX four five six seven" 6 :insert)
       ("one two three four five six seven" 5 ("d1$") "one t" 4 :vi-command)
       ("one two three four five six seven" 0 ("2diw")
        " two three four five six seven" 0 :vi-command))))
  (it "works on lines"
    (let ((lines (format nil "aa bb~%cc dd~%ee ff~%gg hh")))
      (%vi-parity-table
       (list
        (list lines 0 '("d2d") (format nil "ee ff~%gg hh") 0 :vi-command)
        (list lines 0 '("d2j") (format nil "e ff~%gg hh") 0 :vi-command)
        (list lines 13 '("d2k") (format nil "a ff~%gg hh") 1 :vi-command)
        (list lines 0 '("d2$") (format nil "cc dd~%ee ff~%gg hh") 0 :vi-command)
        (list lines 0 '("c2cX") (format nil "X~%cc dd~%ee ff~%gg hh") 1 :insert)))))
  (it "keeps the operator waiting where fish does"
    (dolist (keys '(("d2G") ("d2gg") ("d2%") ("d2i\"")))
      (expect (list keys (%vi-parity-line
                          (%vi-parity-keys "a \"bc\" d" 0 keys)))
              :to-equal (list keys '("a \"bc\" d" 0 :vi-d))))))

(defun %vi-parity-counted (count keys &key (buffer "foo bar baz") (cursor 4) before)
  "Press BEFORE, COUNT and KEYS within a second; return the line and the kills."
  (let ((state (sb-ext:with-timeout 1
                 (%vi-parity-keys buffer cursor
                                  (append before
                                          (list (princ-to-string count))
                                          keys)))))
    (list (%vi-parity-line state)
          (nshell.presentation::input-state-kill-ring state))))

(defparameter +vi-parity-huge-counts+
  (list 999999999 (1- (expt 10 25))))

(defun %vi-parity-expect-huge-counts-match (count keys &rest options)
  "Every huge count before KEYS does what COUNT does."
  (let ((expected (apply #'%vi-parity-counted count keys options)))
    (dolist (huge +vi-parity-huge-counts+)
      (expect (list huge keys (apply #'%vi-parity-counted huge keys options))
              :to-equal (list huge keys expected)))))

(describe "vi counts far beyond the line"
  (it "finishes a motion or an edit as a count of the line length does"
    (dolist (keys '("x" "X" "l" "h" "w" "b" "e" "W" "B" "E" "ge" "gE" "s" "~"
                    "S" "dw" "dW" "cw" "cW" "yw" "db" "de" "dge" "dl" "dh"))
      (%vi-parity-expect-huge-counts-match 11 (list keys)))
    (dolist (keys '("l" "h" "w" "b" "e" "ge"))
      (%vi-parity-expect-huge-counts-match 11 (list keys) :before '("v"))))
  (it "finishes at either end of the line and on an empty line"
    (dolist (keys '("x" "X" "l" "h" "w" "b" "e" "ge" "s" "~" "S" "dw" "cw"))
      (dolist (cursor '(0 10))
        (%vi-parity-expect-huge-counts-match 11 (list keys) :cursor cursor))
      (%vi-parity-expect-huge-counts-match 1 (list keys) :buffer "" :cursor 0)))
  (it "finishes over several lines and on a blank"
    (let ((lines (format nil "aa  bb~%~%cc dd~%ee")))
      (dolist (keys '("x" "w" "b" "e" "ge" "S" "dw" "cw" "de" "dd" "gg"))
        (dolist (cursor '(0 2 9))
          (%vi-parity-expect-huge-counts-match
           (length lines) (list keys) :buffer lines :cursor cursor)))))
  (it "finishes with the count after the operator or on both sides"
    (dolist (keys '("w" "b" "e" "l" "h" "iw" "aw"))
      (dolist (operator '("d" "c" "y"))
        (%vi-parity-expect-huge-counts-match 11 (list keys)
                                             :before (list operator))))
    (dolist (before '("2d" "11d" "999999999d"))
      (%vi-parity-expect-huge-counts-match 11 '("w") :before (list before)))))

(defparameter +vi-parity-repeat-limit+
  nshell.presentation::+vi-repeat-change-limit+)

(describe "vi . with a huge count"
  (it "stops once the change no longer does anything"
    (dolist (change '("x" "X" "dw" "db" "D"))
      (dolist (cursor '(0 4 10))
        (%vi-parity-expect-huge-counts-match
         11 '(".") :cursor cursor :before (list change)))))
  (it "repeats a change that keeps growing the line up to the limit"
    (%vi-parity-expect-huge-counts-match
     +vi-parity-repeat-limit+ '(".")
     :buffer "" :cursor 0 :before '("iab" :escape))
    (flet ((typed (count)
             (length (first (first (%vi-parity-counted
                                    count '(".") :buffer "" :cursor 0
                                    :before '("iab" :escape)))))))
      (expect (* 2 +vi-parity-repeat-limit+)
              :to-equal (typed (1- +vi-parity-repeat-limit+)))
      (expect (* 2 (1+ +vi-parity-repeat-limit+))
              :to-equal (typed (1+ +vi-parity-repeat-limit+)))))
  (it "keeps every kill of a change that leaves the line as it was"
    (expect (mapcar (lambda (line) (format nil "~a~%" line))
                    '("abc" "abc" "abc" "foo bar baz"))
            :to-equal
            (second (%vi-parity-counted 3 '(".") :before '("ccabc" :escape)))))
  (it "undoes all the repeats in one step"
    (expect '("oo bar baz" 0 :vi-command)
            :to-equal (%vi-parity-line
                       (sb-ext:with-timeout 1
                         (%vi-parity-keys "foo bar baz" 0
                                          '("x" "999999999." "u"))))))
  (it "keeps one undo step however many times it repeats"
    (let ((typed (list (format nil "i~a" (make-string 70 :initial-element #\a))
                       :escape)))
      (flet ((steps (keys)
               (length (nshell.presentation::input-state-undo-stack
                        (%vi-parity-keys "" 0 (append typed keys))))))
        (expect (1+ (steps '())) :to-equal (steps '("1.")))
        (expect (1+ (steps '())) :to-equal (steps '("50.")))))))

(describe "vi g in visual mode"
  (it "keeps visual mode and its anchor for motions"
    (loop for (keys cursor) in '(("vgg" 9) ("vge" 3) ("vgE" 3) ("vg0" 0)
                                 ("vg^" 0) ("vg$" 9) ("vgz" 9) ("vgh" 8)
                                 ("vgb" 5) ("vggh" 8) ("vgge" 3))
          do (let ((state (%vi-parity-keys "echo hello" 9 (list keys))))
               (expect (list keys (%vi-parity-line state))
                       :to-equal (list keys (list "echo hello" cursor :vi-visual)))
               (expect 9 :to-equal
                       (nshell.presentation::input-state-vi-visual-anchor state)))))
  (it "runs a key that has no g binding on its own"
    (%vi-parity-table
     '(("echo hello" 9 ("vgd") "echo hell" 7 :vi-command)
       ("echo hello" 9 ("vgx") "echo hell" 8 :vi-command)
       ("echo hello" 9 ("vgy") "echo hello" 9 :vi-command)
       ("echo hello" 9 ("vgv") "echo hello" 9 :vi-command)
       ("echo hello" 9 ("vgged") "ech" 1 :vi-command)
       ("echo hello" 5 ("vgfl") "echo hello" 7 :vi-visual)
       ("echo hello" 4 ("vg$d") "echo" 2 :vi-command))))
  (it "drops a count typed before or after g"
    (%vi-parity-table
     '(("foo bar baz" 10 ("v2ge") "foo bar baz" 6 :vi-visual)
       ("foo bar baz" 10 ("v2gE") "foo bar baz" 6 :vi-visual)
       ("echo hello" 9 ("v3gh") "echo hello" 8 :vi-visual)
       ("echo hello" 9 ("v3ggh") "echo hello" 8 :vi-visual)
       ("echo hello" 9 ("vg2h") "echo hello" 8 :vi-visual)))))

(describe "vi editing keys while a target character is awaited"
  (it "runs Home, Ctrl-Left and Ctrl-W after the find"
    (loop for (buffer cursor keys expected)
            in `((,(format nil "one two~%three four") 5 ("t" :home "g")
                  (,(format nil "one two~%three four") 0 :vi-command))
                 ("foo bar baz" 8 ("f" :ctrl-left "y")
                  ("foo bar baz" 4 :vi-command))
                 (,(format nil "one two~%three four") 14 ("T" :ctrl-w "j")
                  (,(format nil "one two~%four") 8 :vi-command)))
          do (expect (list keys (%vi-parity-line
                                 (%vi-parity-keys buffer cursor keys)))
                     :to-equal (list keys expected)))))

(describe "vi # after an unbound g"
  (it "comments and runs the line, as # does"
    (multiple-value-bind (state outputs) (%vi-parity-keys "echo" 0 '("g#"))
      (expect (%vi-parity-line (%vi-parity-keys "echo" 0 '("#")))
              :to-equal (%vi-parity-line state))
      (expect "#echo" :to-equal (nshell.presentation:input-state-buffer state))
      (expect (member :execute outputs) :to-be-truthy))))

(describe "vi Alt-# while a find waits for its target"
  (it "runs the commented line when the target arrives"
    (multiple-value-bind (state outputs)
        (%vi-parity-keys "abc2def" 0 '("f" :alt-hash "2"))
      (expect "#abc2def" :to-equal (nshell.presentation:input-state-buffer state))
      (expect (member :execute outputs) :to-be-truthy)))
  (it "drops it with the operator that waits"
    (multiple-value-bind (state outputs)
        (%vi-parity-keys "abc2def" 0 '("df" :alt-hash "2"))
      (expect "abc2def" :to-equal (nshell.presentation:input-state-buffer state))
      (expect (member :execute outputs) :to-be nil))))

(defun %vi-parity-expect-rows (rows)
  "Each row is (KEYS BUFFER CURSOR EXPECTED), observed in fish 4.9.3."
  (loop for (keys buffer cursor expected) in rows
        do (expect (list keys cursor
                         (%vi-parity-line (%vi-parity-keys buffer cursor keys)))
                   :to-equal (list keys cursor expected))))

(describe "vi replace mode Tab"
  (it "puts a tab over the character, as fish does"
    (%vi-parity-expect-rows
     `((("R" :tab) "foo bar baz" 4
        (,(format nil "foo ~Car baz" #\Tab) 5 :vi-replace))
       (("R" :tab) "foo bar baz" 10
        (,(format nil "foo bar ba~C" #\Tab) 11 :vi-replace))
       (("r" :tab) "foo bar baz" 4
        (,(format nil "foo ~Car baz" #\Tab) 4 :vi-command))
       (("R" :tab :escape "u") "foo bar baz" 4 ("foo ar baz" 4 :vi-command))))))

(describe "vi paste outside insert mode"
  (it "inserts in normal mode and keeps a waiting count, as fish does"
    (%vi-parity-expect-rows
     `((((:paste "XY")) "foo bar baz" 4 ("foo XYbar baz" 6 :vi-command))
       (((:paste "XY")) "foo bar baz" 10 ("foo bar baXYz" 12 :vi-command))
       (((:paste "XY")) "" 0 ("XY" 1 :vi-command))
       (((:paste ,(format nil "a~%b"))) "foo bar baz" 4
        (,(format nil "foo a~%bbar baz") 7 :vi-command))
       (((:paste "XY") "u") "foo bar baz" 4 ("foo bar baz" 4 :vi-command))
       (("3" (:paste "XY") "l") "foo bar baz" 4
        ("foo XYbar baz" 9 :vi-command)))))
  (it "inserts in visual and operator modes and keeps them, as fish does"
    (%vi-parity-expect-rows
     '((("vl" (:paste "XY")) "foo bar baz" 4 ("foo bXYar baz" 7 :vi-visual))
       (("d" (:paste "XY")) "foo bar baz" 4 ("foo XYbar baz" 6 :vi-d))
       (("d" (:paste "XY") "w") "foo bar baz" 4 ("foo XYbaz" 6 :vi-command))
       (("c" (:paste "XY")) "foo bar baz" 4 ("foo XYbar baz" 6 :vi-c)))))
  (it "inserts without overwriting in replace mode, as fish does"
    (%vi-parity-expect-rows
     '((("R" (:paste "XY")) "foo bar baz" 4 ("foo XYbar baz" 6 :vi-replace))
       (("R" (:paste "XY")) "foo bar baz" 10 ("foo bar baXYz" 12 :vi-replace))
       (("R" (:paste "XY") :escape "u") "foo bar baz" 4
        ("foo bar baz" 4 :vi-command))
       (("RQ" (:paste "XY") "Z") "foo bar baz" 4
        ("foo QXYZr baz" 8 :vi-replace)))))
  (it "keeps a paste when the find holding it is abandoned, as fish does"
    (%vi-parity-expect-rows
     (append
      (loop for key in '(:escape :left :right :enter :ctrl-c :ctrl-w)
            collect `(("df" (:paste "ab") ,key) "foo bar baz" 4
                      ("foo abbar baz" 6 :vi-command)))
      '((("cf" (:paste "ab") :escape) "foo bar baz" 4
         ("foo abbar baz" 6 :vi-command))
        (("f" (:paste "ab") :enter) "foo bar baz" 0
         ("abfoo bar baz" 2 :vi-command))
        (("t" (:paste "ab") :enter) "foo bar baz" 0
         ("abfoo bar baz" 2 :vi-command))
        (("vf" (:paste "ab") :enter) "foo bar baz" 0
         ("abfoo bar baz" 2 :vi-visual))))))
  (it "inserts while r or g waits, and after the target of a find, as fish does"
    (%vi-parity-expect-rows
     '((("r" (:paste "XY") "Q") "foo bar baz" 4 ("foo XYQar baz" 6 :vi-command))
       (("g" (:paste "XY") "e") "foo bar baz" 0 ("XYfoo bar baz" 0 :vi-command))
       (("f" (:paste "ab") "r") "foo bar baz" 0 ("foo baabr baz" 8 :vi-command))
       (("f" (:paste "ab") "ox") "foo bar baz" 0 ("fabo bar baz" 3 :vi-command))
       (("df" (:paste "ab") "r") "foo bar baz" 4
        ("foo ab baz" 6 :vi-command))))))
