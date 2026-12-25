(in-package #:nshell/test)

;;; Expected values measured on fish 4.9.3 with this history and fish's vi
;;; bindings: the line, the cursor and the autosuggestion after the keys.

(defparameter +fish-suggestion-history+
  '("echo first one" "ls docs" "echo second two" "git status --short"
    "echo third three"))

(defun %fish-suggestion-after (keys &optional (history +fish-suggestion-history+))
  "Type KEYS into an empty line through the REPL's own key handler, with the
lines of HISTORY oldest first. A string is typed as characters, a keyword is a
named key."
  (with-repl-test-state
    (let ((nshell.presentation::*vi-mode-enabled* t)
          (nshell.presentation::*history*
            (apply #'history-with-lines history))
          (nshell.presentation::*input-state* (input-state)))
      (with-temporary-function
          ('nshell.presentation::render-prompt-cont (lambda () nil))
        (flet ((press (event)
                 (capture-standard-output
                   (nshell.presentation::%process-input-event event))))
          (dolist (key keys)
            (if (stringp key)
                (loop for character across key
                      do (press (input-key-event :char character)))
                (press (input-key-event key))))))
      (let ((state nshell.presentation::*input-state*))
        (list (nshell.presentation:input-state-buffer state)
              (nshell.presentation:input-state-cursor-pos state)
              (nshell.presentation:input-state-suggestion state))))))

(defmacro expect-fish-suggestions (&rest rows)
  "Each row is (KEYS BUFFER CURSOR SUGGESTION)."
  `(loop for (keys . expected) in ',rows
         do (expect (cons keys expected)
                    :to-equal (cons keys (%fish-suggestion-after keys)))))

(describe "fish-suggestion-and-history"
  (it "up skips the line the suggestion already shows"
    (expect-fish-suggestions
     (("ec" :up) "echo second two" 15 nil)
     (("ec" :up :up) "echo first one" 14 nil)
     (("ec" :up :up :up) "echo first one" 14 nil)
     (("ec" :up :down) "ec" 2 "ho third three")
     (("ec" :escape "k") "echo second two" 14 nil)))
  (it "up leaves the line alone when only the suggestion matches"
    (expect-fish-suggestions
     (("echo fi" :up) "echo fi" 7 "rst one")
     (("gi" :up :up) "gi" 2 "t status --short")
     (("echo fi" :up :right) "echo first one" 14 nil)))
  (it "up skips the suggested line whatever its letter case"
    (with-repl-test-state
      (let ((nshell.presentation::*history* (history-with-lines "echo Capital"))
            (nshell.presentation::*input-state*
              (input-state :buffer "echo c" :cursor-pos 6 :suggestion "apital")))
        (nshell.presentation::%process-history-prev-output-event)
        (expect "echo c" :to-equal
                (nshell.presentation:input-state-buffer
                 nshell.presentation::*input-state*)))))
  (it "up skips only the suggested line among lines that differ in letter case"
    (dolist (history '(("echo Capital" "echo capital")
                       ("echo capital" "echo Capital")))
      (expect (list history "echo Capital" 12 nil) :to-equal
              (cons history (%fish-suggestion-after '("echo c" :up) history)))))
  (it "keeps the suggestion at the end of a line but not on another line"
    (let ((state (input-state :buffer (format nil "ls a~%echo f") :cursor-pos 9
                              :suggestion "irst one")))
      (loop for (key suggestion) in '((:end "irst one") (:right "irst one")
                                      (:up nil))
            do (expect (list key suggestion) :to-equal
                       (list key (nshell.presentation:input-state-suggestion
                                  (reduce-once-state state key)))))))
  (it "keeps the suggestion while the cursor moves"
    (expect-fish-suggestions
     (("echo f" :left) "echo f" 5 "irst one")
     (("echo f" :home) "echo f" 0 "irst one")
     (("echo f" :alt-b) "echo f" 5 "irst one")
     (("echo f" :left :right) "echo f" 6 "irst one")
     (("echo f" :left :right :right) "echo first one" 14 nil)))
  (it "keeps the suggestion from normal mode back to insert mode"
    (expect-fish-suggestions
     (("echo f" :escape "A") "echo f" 6 "irst one")
     (("echo f" :escape "A" :right) "echo first one" 14 nil)
     (("echo f" :escape "i") "echo f" 5 "irst one")
     (("echo f" :escape "i" :right :right) "echo first one" 14 nil)))
  (it "keeps the suggestion when a kill has nothing to delete"
    (expect-fish-suggestions
     (("echo f" :ctrl-k) "echo f" 6 "irst one")
     (("echo f" :ctrl-k :right) "echo first one" 14 nil)))
  (it "suggests nothing after a deletion until the line changes again"
    (expect-fish-suggestions
     (("echo fi" :backspace) "echo f" 6 nil)
     (("echo fi" :backspace :right) "echo f" 6 nil)
     (("echo fi" :backspace :left :right :right) "echo f" 6 nil)
     (("echo fi" :backspace :escape "A" :right) "echo f" 6 nil)
     (("echo fi" :backspace :ctrl-r :escape) "echo f" 6 nil)
     (("echo fx" :left :delete) "echo f" 6 nil)
     (("echo first o" :ctrl-w) "echo first " 11 nil)
     (("echo first o" :ctrl-w :right) "echo first " 11 nil)
     (("echo fx" :left :ctrl-d) "echo f" 6 nil)
     (("echo fix" :escape :ctrl-d) "echo fi" 6 nil)
     (("echo fix" :escape "s") "echo fi" 7 nil)
     (("echo fi" :escape :delete) "echo f" 5 nil)
     (("echo first" :left :left :alt-d) "echo fir" 8 nil)
     (("echo first zz" :escape "bdwA") "echo first " 11 nil)
     (("echo fir" :backspace :escape "x") "echo f" 5 nil)
     (("echo fi" :backspace :up) "echo first one" 14 nil)
     (("echo fi" :backspace "i") "echo fi" 7 "rst one")))
  (it "suggests nothing after Ctrl-W in normal and visual mode"
    (expect-fish-suggestions
     (("echo first xxo" :escape :ctrl-w) "echo first o" 11 nil)
     (("echo first xxo" :escape :ctrl-w "A" :right) "echo first o" 12 nil)
     (("echo first xxo" :escape "v" :ctrl-w) "echo first o" 11 nil)))
  (it "suggests nothing after Alt-D in normal and visual mode"
    (expect-fish-suggestions
     (("echo first zz" :escape "b" :alt-d "A") "echo first " 11 nil)
     (("echo first zz" :escape "bv" :alt-d :escape "A") "echo first " 11 nil)))
  (it "suggests nothing after Ctrl-U in insert mode"
    (expect-fish-suggestions
     (("zz echo f" :left :left :left :left :left :left :ctrl-u) "echo f" 0 nil)
     (("zz echo f" :left :left :left :left :left :left :ctrl-u :end :right)
      "echo f" 6 nil)))
  (it "suggests nothing after Ctrl-U in normal and visual mode"
    (expect-fish-suggestions
     (("zz echo f" :escape "0w" :ctrl-u) "echo f" 0 nil)
     (("zz echo f" :escape "0w" :ctrl-u "A" :right) "echo f" 6 nil)
     (("zz echo f" :escape "0wv" :ctrl-u) "echo f" 0 nil)))
  (it "suggests again after Ctrl-K in normal and visual mode"
    (expect-fish-suggestions
     (("echo fzz" :escape :left :ctrl-k) "echo f" 6 "irst one")
     (("echo fzz" :escape :left "v" :ctrl-k) "echo f" 6 "irst one")))
  (it "suggests nothing after a key that only deletes in replace mode"
    (dolist (key '(:delete :ctrl-w :ctrl-u :ctrl-k :ctrl-d :ctrl-a :ctrl-y :ctrl-c
                   :alt-d :alt-b :alt-f :alt-backspace :left :right :home :end
                   :up :down :ctrl-left :ctrl-right))
      (expect (list key "echo fi" 6 nil) :to-equal
              (cons key (%fish-suggestion-after
                         (list "echo fxi" :escape "hR" key)))))
    (expect-fish-suggestions
     (("echo fxi" :escape "hR" :delete :escape "A" :right) "echo fi" 7 nil)))
  (it "suggests again after a character typed over another in replace mode"
    (expect-fish-suggestions
     (("echo fxr" :escape "hRi") "echo fir" 7 "st one")))
  (it "suggests nothing after dW"
    (expect-fish-suggestions
     (("echo first zz" :escape "bdWA") "echo first " 11 nil)))
  (it "suggests nothing after diw"
    (expect-fish-suggestions
     (("echo first zz" :escape "bdiwA") "echo first " 11 nil)))
  (it "suggests nothing after diW"
    (expect-fish-suggestions
     (("echo first zz" :escape "bdiWA") "echo first " 11 nil)))
  (it "suggests nothing when Up and Down return to the line a deletion left"
    (expect-fish-suggestions
     (("echo fi" :backspace :up :down) "echo f" 6 nil)
     (("echo fi" :backspace :up :down :right) "echo f" 6 nil)))
  (it "suggests again when Up and Down return to a line without a deletion"
    (expect-fish-suggestions
     (("echo f" :up :down) "echo f" 6 "irst one")))
  (it "suggests again after the other deletions"
    (expect-fish-suggestions
     (("echo first zz" :escape "bdeA") "echo first " 11 "one")
     (("zz echo f" :escape "0eldbA") "echo f" 6 "irst one")
     (("zz echo f" :escape "0dawA") "echo f" 6 "irst one")
     (("echo fi" :escape "x") "echo f" 5 "irst one")
     (("echo first" :left :left :ctrl-k) "echo fir" 8 "st one")
     (("echo fxi" :escape "X") "echo fi" 6 "rst one"))
    (expect "one" :to-equal
            (third (%fish-suggestion-after '("echo first zz" :escape "bd$")))))
  (it "keeps a pending suggestion while the cursor moves in insert mode"
    (let ((before (input-state :buffer "mkfi" :cursor-pos 4)))
      (dolist (key '(:left :home :ctrl-k))
        (multiple-value-bind (after output) (reduce-once before key)
          (expect (nshell.presentation::%redraw-keeps-pending-suggestion-p
                   before after output)
                  :to-be-truthy))))))

(defun %fish-clipboard-after (keys &optional (clipboard ""))
  "Type KEYS as %FISH-SUGGESTION-AFTER does, with the clipboard holding
CLIPBOARD. Returns the line, the cursor, the mode, the search query and the
texts copied, oldest first."
  (let ((copies '()))
    (let ((nshell.infrastructure.terminal::*clipboard-host-reader*
            (lambda () clipboard))
          (nshell.infrastructure.terminal::*clipboard-host-writer*
            (lambda (text) (push text copies) t)))
      (destructuring-bind (buffer cursor suggestion)
          (%fish-suggestion-after keys)
        (declare (ignore suggestion))
        (list buffer cursor (nreverse copies))))))

(describe "vi comment execution"
  (it "draws the commented line before running it and keeps the mode"
    (loop for (mode keys)
            in (list (list :vi-command (list (input-key-event :char #\#)))
                     (list :vi-visual (list (input-key-event :char #\v)
                                            (input-key-event :char #\#))))
          do (with-repl-test-state
               (let ((nshell.presentation::*vi-mode-enabled* t)
                     (nshell.presentation::*history* (history-with-lines))
                     (nshell.presentation::*input-state*
                       (input-state :buffer "echo hi" :cursor-pos 2
                                    :mode :vi-command))
                     (drawn '()))
                 (with-temporary-function
                     ('nshell.presentation::render-prompt-cont
                      (lambda ()
                        (push (nshell.presentation:input-state-buffer
                               nshell.presentation::*input-state*)
                              drawn)
                        nil))
                   (dolist (key keys)
                     (capture-standard-output
                       (nshell.presentation::%process-input-event key))))
                 (expect (list mode t "" mode)
                         :to-equal
                         (list mode
                               (and (member "#echo hi" drawn :test #'string=) t)
                               (nshell.presentation:input-state-buffer
                                nshell.presentation::*input-state*)
                               (nshell.presentation:input-state-mode
                                nshell.presentation::*input-state*))))))))

(describe "fish suggestion differences left after the landing"
  (it "takes the suggestion with A past the last character only"
    (expect-fish-suggestions
     (("echo fzz" :escape :left :ctrl-k "A") "echo first one" 14 nil)
     (("echo f" :escape "A") "echo f" 6 "irst one")))
  (it "suggests nothing after a named key ends the wait of r"
    (dolist (key '(:left :ctrl-c))
      (destructuring-bind (buffer cursor suggestion)
          (%fish-suggestion-after (list "echo fxi" :escape "hr" key))
        (declare (ignore cursor))
        (expect (list key "echo fi" nil)
                :to-equal (list key buffer suggestion)))))
  (it "suggests nothing after a paste that follows a deletion"
    (let ((nshell.infrastructure.terminal::*clipboard-host-reader*
            (lambda () "r")))
      (expect-fish-suggestions
       (("echo fiz" :backspace :ctrl-v) "echo fir" 8 nil))))
  (it "judges a rebound Ctrl-U by what it now does"
    (let ((nshell.presentation::*input-dispatch-bindings*
            (make-hash-table :test 'eq))
          (nshell.presentation::*input-dispatch-user-keys*
            (make-hash-table :test 'eq)))
      (setf (gethash :ctrl-u nshell.presentation::*input-dispatch-bindings*)
            :yank-last-kill
            (gethash :ctrl-u nshell.presentation::*input-dispatch-user-keys*) t)
      (expect (nshell.presentation::%suggestion-suppressing-key-p
               (input-key-event :ctrl-u)
               (input-state :buffer "echo f" :cursor-pos 6)
               (input-state :buffer "echo " :cursor-pos 5))
              :to-be-falsy)))
  (it "leaves the line alone on Alt-Backspace in normal and visual mode"
    (expect-fish-suggestions
     (("echo one two" :escape :alt-backspace) "echo one two" 11 nil)
     (("echo one two" :escape "v" :alt-backspace) "echo one two" 11 nil))))

(describe "fish Alt-S on an empty line"
  (it "toggles sudo on the newest history line"
    (loop for (history keys line cursor)
            in '((("ls -l") (:alt-s) "sudo ls -l" 10)
                 (("ls -l") (:alt-s :alt-s) "ls -l" 5)
                 (("sudo ls") (:alt-s) "ls" 2)
                 (() (:alt-s) "sudo " 5)
                 (("ls -l") (:escape :alt-s) "sudo ls -l" 9))
          do (destructuring-bind (buffer position suggestion)
                 (%fish-suggestion-after keys history)
               (declare (ignore suggestion))
               (expect (list history keys line cursor)
                       :to-equal
                       (list history keys buffer position))))))

(describe "fish Shift-Right"
  (it "takes the suggestion up to the end of its next word"
    (loop for (mode cursor after) in '((:insert 6 10) (:vi-command 5 9))
          do (let ((nshell.presentation::*vi-mode-enabled* t))
               (let ((result (reduce-once-state
                              (input-state :buffer "echo f" :cursor-pos cursor
                                           :mode mode :suggestion "irst one")
                              :shift-right)))
                 (expect (list mode "echo first" after " one")
                         :to-equal
                         (list mode
                               (nshell.presentation:input-state-buffer result)
                               (nshell.presentation:input-state-cursor-pos result)
                               (nshell.presentation:input-state-suggestion result))))))))

(describe "fish clipboard keys"
  (it "pastes the clipboard before the cursor with Ctrl-V"
    (loop for (keys clipboard line cursor)
            in '((("echo hi" :left :left :ctrl-v) "XY" "echo XYhi" 7)
                 (("echo hi" :escape "0" :ctrl-v) "XY" "XYecho hi" 2)
                 (("echo hi" :escape "0vl" :ctrl-v) "XY" "eXYcho hi" 3)
                 (("echo hi" :escape :ctrl-v "u") "XY" "echo hi" 6)
                 (("echo hi" :escape "0d" :ctrl-v "w") "XY" "hi" 0))
          do (expect (list keys line cursor nil)
                     :to-equal
                     (cons keys (%fish-clipboard-after keys clipboard)))))
  (it "drops the final newline of the clipboard"
    (expect '("echo abc" 8 nil)
            :to-equal
            (%fish-clipboard-after '("echo " :ctrl-v) (format nil "abc~%"))))
  (it "adds the clipboard to the history search"
    (expect "echo second two"
            :to-equal
            (first (%fish-clipboard-after '(:ctrl-r "ec" :ctrl-v) "ho s"))))
  (it "copies the line or the selection with Ctrl-X"
    (loop for (keys line cursor copies)
            in '((("echo hi" :left :ctrl-x) "echo hi" 6 ("echo hi"))
                 (("echo hi" :escape "0vll" :ctrl-x) "echo hi" 2 ("ech"))
                 ((:ctrl-x) "" 0 nil)
                 (("echo 7" :escape :ctrl-x) "echo 6" 5 nil))
          do (expect (list keys line cursor copies)
                     :to-equal
                     (cons keys (%fish-clipboard-after keys))))))
