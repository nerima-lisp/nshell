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
                :to-equal (%vi-parity-summary (%vi-parity-run start '(#\j)))))))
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
A string is typed as characters, a keyword is a named key."
  (let ((nshell.presentation::*vi-mode-enabled* t)
        (state (input-state :buffer buffer :cursor-pos cursor :mode :vi-command))
        (outputs '()))
    (flet ((press (type &optional char)
             (multiple-value-bind (next output) (reduce-once state type char)
               (setf state next)
               (push output outputs))))
      (dolist (key keys)
        (if (stringp key)
            (loop for char across key do (press :char char))
            (press key))))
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
                    ("Oz" :escape) ("gUw") ("Rxy" :escape) ("J") ("vl~")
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
