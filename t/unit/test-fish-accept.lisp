(in-package #:nshell/test)

(defun %fish-walk-history (&rest oldest-first)
  (let ((history (history-kit:make-history)))
    (dolist (text oldest-first history)
      (history-kit:history-add history text))))

(defun %fish-walk (history typed &rest directions)
  "The line shown after each of DIRECTIONS, starting from TYPED."
  (with-repl-test-state
    (let ((nshell.presentation::*history* history)
          (nshell.presentation::*input-state*
            (input-state :buffer typed :cursor-pos (length typed))))
      (with-temporary-function ('nshell.presentation::%request-current-input-state-suggestion
                                (lambda () nil))
        (loop for direction in directions
              do (if (eq direction :up)
                     (nshell.presentation::%process-history-prev-output-event)
                     (nshell.presentation::%process-history-next-output-event))
              collect (nshell.presentation:input-state-buffer
                       nshell.presentation::*input-state*))))))

(describe "fish-history-walk"
  (it "matches anywhere in a line and returns to the typed text"
    (expect (list "echo two banana" "echo Banana SPLIT" "echo Banana SPLIT"
                  "echo two banana" "banana" "banana")
            :to-equal
            (%fish-walk (%fish-walk-history "echo two banana" "echo Banana SPLIT"
                                            "echo two banana")
                        "banana" :up :up :up :down :down :down)))
  (it "is case sensitive once the typed text has an uppercase letter"
    (expect (list "echo Banana SPLIT" "echo Banana SPLIT")
            :to-equal
            (%fish-walk (%fish-walk-history "echo two banana" "echo Banana SPLIT")
                        "Banana" :up :up)))
  (it "continues the search on the arrows while a multi-line entry is shown"
    (let ((multi (format nil "echo 'multi~%line'")))
      (with-repl-test-state
        (let ((nshell.presentation::*history*
                (%fish-walk-history "echo older line" multi))
              (nshell.presentation::*input-state*
                (input-state :buffer "line" :cursor-pos 4)))
          (with-temporary-function
              ('nshell.presentation::%request-current-input-state-suggestion
               (lambda () nil))
            (nshell.presentation::%process-history-prev-output-event)
            (expect :history-prev :to-be
                    (nshell.presentation::%history-walk-arrow-output
                     (nshell.domain.input:make-key-event :up nil nil nil))))))))
  (it "keeps the typed text when nothing matches"
    (expect (list "ech banan" "ech banan")
            :to-equal
            (%fish-walk (%fish-walk-history "echo two banana")
                        "ech banan" :up :down))))

(describe "fish-selector-screen-restore"
  (it "leaves the alternate screen and shows the cursor after every outcome"
    (host-kit:with-temporary-directory (root)
      (let ((selector (namestring (merge-pathnames "fzf" root)))
            (restore (format nil "~C[?1049h~C[?1049l~C[?25h" #\Esc #\Esc #\Esc)))
        (dolist (body '("exit 0" "exit 1" "exit 130" "exit 2" "kill -TERM $$"))
          (with-open-file (out selector :direction :output :if-exists :supersede
                                        :if-does-not-exist :create)
            (format out "#!/bin/sh~%~A~%" body))
          (sb-posix:chmod selector #o700)
          (with-repl-test-state
            (with-temporary-functions
                (('nshell.presentation::sync-exported-environment (lambda () nil))
                 ('nshell.infrastructure.terminal:restore-terminal-mode
                  (lambda (&rest arguments) (declare (ignore arguments)) nil))
                 ('nshell.infrastructure.terminal:enable-raw-mode (lambda () nil)))
              (let ((output (with-output-to-string (*standard-output*)
                              (nshell.presentation::%worktree-pick selector '("/a")))))
                (expect (search restore output) :to-be-truthy)))))))))

(describe "fish-quoted-indent"
  (it "does not indent inside an unclosed quoted string"
    (dolist (source '("echo 'abc" "echo \"abc"))
      (expect 0 :to-equal
              (nshell.domain.parsing:scan-result-next-indent
               (nshell.presentation::%repl-input-scan-result
                source (length source) :bare-line))))))

(describe "fish-no-color-selection"
  (it "keeps a blank between a full-width selected candidate and the next one"
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
           (output (with-output-to-string (*standard-output*)
                     (nshell.presentation::%write-selected-candidate
                      "src/macros.lisp" "src/macros.lisp" 17
                      (nshell.domain.configuration:theme-set-color
                       (nshell.domain.configuration:make-theme)
                       :completion-selected "--background=44475a")
                      "" t))))
      (expect "►src/macros.lisp " :to-equal output))))

(describe "fish-suggestion-unknown-command"
  (flet ((unknown-p (line)
           (nshell.presentation::%unknown-command-line-p
            line
            (lambda (word) (member word '("cd" "echo" "ls" "make") :test #'string=)))))
    (it "checks every command of a compound line"
      (dolist (line '("echo ok && nshell-no-such" "cd /tmp && gti status"
                      "ls | grpe x" "echo ok; gti"))
        (expect (unknown-p line) :to-be-truthy))
      (expect (unknown-p "cd /tmp && make check") :to-be-falsy))
    (it "takes the word after leading assignments as the command"
      (expect (unknown-p "LANG=C make check") :to-be-falsy)
      (expect (unknown-p "LANG=C mkae check") :to-be-truthy)
      (expect (unknown-p "LANG=C") :to-be-falsy))
    (it "looks up the name a quoted or escaped command word spells"
      (dolist (line '("\"nosuch\" x" "'nosuch' x" "no\\ such x" "no\"such\" x"
                      "\\make-no x" "\"no*such\" x" "'$CMD' x" "\"\\$CMD\" x"
                      "\\$CMD x" "LANG=C \"nosuch\" x"))
        (expect (list line t) :to-equal (list line (and (unknown-p line) t))))
      (dolist (line '("\"make\" x" "'make' x" "\\make x" "ma\"ke\" x"))
        (expect (list line nil) :to-equal (list line (unknown-p line)))))
    (it "never calls a word that needs expansion unknown"
      (dolist (line '("$CMD x" "\"$CMD\" x" "no\"$CMD\" x" "~/nosuch x"
                      "nosuch* x" "nosuch? x" "{no,such} x" "no$(nosuch) x"
                      "\"$(nosuch)\" x" "\"`nosuch`\" x" "\"\" x"))
        (expect (list line nil) :to-equal (list line (unknown-p line))))))
  (it "hides a quoted unknown command until the name resolves"
    (host-kit:with-temporary-directory (root)
      (flet ((suggest (line typed &rest arguments)
               (apply #'nshell.presentation:compute-suggestion
                      (add-history-record (history-with-lines) line :exit-code 127)
                      typed arguments))
             (table (name)
               (let ((table (make-hash-table :test #'equal)))
                 (setf (gethash name table) "true")
                 table)))
        (loop for (line typed rest name)
                in '(("\"nosuch\" x" "\"nosuch\"" " x" "nosuch")
                     ("'nosuch' x" "'nosuch'" " x" "nosuch")
                     ("no\\ such x" "no\\ such" " x" "no such"))
              do (expect (list line nil) :to-equal (list line (suggest line typed)))
                 (expect (list line rest) :to-equal
                         (list line (suggest line typed :alias-table (table name))))
                 (let ((program (concatenate 'string (namestring root) name)))
                   (with-open-file (out program :direction :output
                                                :if-exists :supersede)
                     (format out "#!/bin/sh~%"))
                   (sb-posix:chmod program #o700)
                   (expect (list line rest) :to-equal
                           (list line (suggest line typed
                                               :path (namestring root))))
                   (sb-posix:unlink program)))
        (expect " x" :to-equal (suggest "$CMD x" "$CMD"))))))

(describe "fish-history-walk after another key"
  (it "moves between the lines on up, KEY, up, even when KEY changes nothing"
    (dolist (middle '(:left :end :right :ctrl-e :ctrl-f :ctrl-k))
      (let ((multi (format nil "echo 'multi~%line'")))
        (with-repl-test-state
          (let ((nshell.presentation::*history*
                  (%fish-walk-history "echo older line" multi))
                (nshell.presentation::*input-state*
                  (input-state :buffer "line" :cursor-pos 4)))
            (with-temporary-function
                ('nshell.presentation::%request-current-input-state-suggestion
                 (lambda () nil))
              (dolist (key (list :up middle :up))
                (nshell.presentation::%process-input-event
                 (nshell.domain.input:make-key-event key nil nil nil))))
            (expect (list middle multi)
                    :to-equal
                    (list middle (nshell.presentation:input-state-buffer
                                  nshell.presentation::*input-state*)))
            (expect (< (nshell.presentation:input-state-cursor-pos
                        nshell.presentation::*input-state*)
                       (position #\Newline multi))
                    :to-be-truthy))))))
  (it "keeps vi history search through a count before k"
    (with-repl-test-state
      (let ((nshell.presentation::*vi-mode-enabled* t)
            (nshell.presentation::*history*
              (%fish-walk-history "echo a1" "echo b2" "echo c3"))
            (nshell.presentation::*input-state*
              (input-state :buffer "" :cursor-pos 0 :mode :vi-command)))
        (with-temporary-function
            ((quote nshell.presentation::%request-current-input-state-suggestion)
             (lambda () nil))
          (capture-standard-output
            (dolist (key (list #\k #\2 #\k))
              (nshell.presentation::%process-input-event
               (nshell.domain.input:make-key-event :char key nil nil)))))
        (expect "echo a1" :to-equal
                (nshell.presentation:input-state-buffer
                 nshell.presentation::*input-state*))))))

(describe "fish-search-panel window"
  (it "keeps the header and the selected row when the screen is short"
    (with-repl-test-state
      (with-fixed-terminal-size (6 80)
        (let ((nshell.presentation::*prompt-rendered-lines* 1)
              (matches (loop for index below 8
                             collect (format nil "item~D" index))))
          (dolist (selected '(0 5 7))
            (let ((output (with-output-to-string (*standard-output*)
                            (nshell.presentation::render-search-results-below-prompt
                             "item" matches selected))))
              (expect (search "search: item" output) :to-be-truthy)
              (expect (search (format nil "► item~D" selected) output)
                      :to-be-truthy)))))))
  (it "shows the whole selected multi-line match"
    (with-repl-test-state
      (with-fixed-terminal-size (6 80)
        (let* ((nshell.presentation::*prompt-rendered-lines* 1)
               (matches (loop for index below 4
                              collect (format nil "a~D~%b~D~%c~D" index index index)))
               (output (with-output-to-string (*standard-output*)
                         (nshell.presentation::render-search-results-below-prompt
                          "a" matches 2))))
          (expect (search "► a2" output) :to-be-truthy)
          (expect (search "c2" output) :to-be-truthy)))))
  (it "marks exactly the selected match for every count, selection and height"
    (with-repl-test-state
      (dolist (rows '(24 6))
        (with-fixed-terminal-size (rows 80)
          (dolist (count '(0 1 8 9 20))
            (dolist (selected (remove-duplicates
                               (remove-if-not (lambda (index) (< -1 index (max 1 count)))
                                              (list 0 7 8 (1- count)))))
              (let* ((nshell.presentation::*prompt-rendered-lines* 1)
                     (matches (loop for index below count
                                    collect (format nil "item~2,'0D" index)))
                     (output (with-output-to-string (*standard-output*)
                               (nshell.presentation::render-search-results-below-prompt
                                "item" matches selected))))
                (expect (list rows count selected (min count 1))
                        :to-equal
                        (list rows count selected (count #\► output)))
                (when (plusp count)
                  (expect (search (format nil "► item~2,'0D" selected) output)
                          :to-be-truthy)))))))))
  (it "shows the whole selected multi-line match beyond the first eight"
    (with-repl-test-state
      (with-fixed-terminal-size (6 80)
        (dolist (case '((1 0) (20 8) (20 19)))
          (destructuring-bind (count selected) case
            (let* ((nshell.presentation::*prompt-rendered-lines* 1)
                   (matches (loop for index below count
                                  collect (format nil "a~2,'0D~%b~2,'0D~%c~2,'0D"
                                                  index index index)))
                   (output (with-output-to-string (*standard-output*)
                             (nshell.presentation::render-search-results-below-prompt
                              "a" matches selected))))
              (expect 1 :to-equal (count #\► output))
              (expect (search (format nil "► a~2,'0D" selected) output) :to-be-truthy)
              (expect (search (format nil "c~2,'0D" selected) output)
                      :to-be-truthy))))))))
