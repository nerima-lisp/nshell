(in-package #:nshell/test)

(defmacro with-screen-repl ((&key (buffer "") (cursor 0) (columns 10)) &body body)
  `(with-repl-test-state
     (with-stable-repl-prompt ()
       (with-fixed-terminal-size (24 ,columns)
         (with-repl-render-state (:buffer ,buffer :cursor-pos ,cursor)
           (with-temporary-functions
               (('nshell.infrastructure.terminal:terminal-control-sequences-supported-p
                 (lambda () t)))
             (let ((nshell.presentation::*interactive-terminal-installed-p* t))
               ,@body)))))))

(defun %screen-after-command (output columns)
  "The rows on screen once a command that wrote OUTPUT has run and the next
prompt is drawn."
  (with-screen-repl (:columns columns)
    (%screen-replay
     (capture-standard-output
       (nshell.presentation::render-prompt-cont)
       (nshell.presentation::%execute-complete-command
        nil "cmd" (lambda () (write-string output) 0))
       (nshell.presentation::render-prompt-cont))
     columns)))

(defun %screen-after-enter (buffer cursor submit)
  "The rows on screen once SUBMIT ran with the cursor at CURSOR in BUFFER."
  (with-screen-repl (:buffer buffer :cursor cursor :columns 40)
    (%screen-replay
     (capture-standard-output
       (nshell.presentation::render-prompt-cont)
       (funcall submit))
     40)))

(describe "repl-output-screen"
  (it "keeps output that does not end with a newline and marks it"
    (expect '("ns>" "abc⏎" "ns>") :to-equal (%screen-after-command "abc" 10)))
  (it "keeps the unterminated last line of multi-line output"
    (expect '("ns>" "l1" "l2⏎" "ns>")
            :to-equal (%screen-after-command (format nil "l1~%l2") 10)))
  (it "keeps output exactly as wide as the terminal"
    ;; The marker wraps to the next row and the prompt replaces it, as in fish.
    (expect '("ns>" "0123456789" "ns>")
            :to-equal (%screen-after-command "0123456789" 10)))
  (it "draws no marker after terminated or empty output"
    (expect '("ns>" "abc" "ns>")
            :to-equal (%screen-after-command (format nil "abc~%") 10))
    (expect '("ns>" "0123456789" "ns>")
            :to-equal (%screen-after-command (format nil "0123456789~%") 10))
    (expect '("ns>" "ns>") :to-equal (%screen-after-command "" 10)))
  (it "runs multi-line input from an inner line below the whole input"
    (let ((buffer (format nil "echo 1~%echo 2~%echo 3")))
      (dolist (cursor (list 0 9 (length buffer)))
        (expect '("ns> echo 1" "> echo 2" "> echo 3" "out")
                :to-equal
                (%screen-after-enter
                 buffer cursor
                 (lambda ()
                   (nshell.presentation::%execute-complete-command
                    nil buffer (lambda () (format t "out~%") 0))))))))
  (it "submits blank multi-line input below the whole input"
    (expect '("ns>" ">" ">" "x")
            :to-equal
            (%screen-after-enter
             (format nil "~%~%") 0
             (lambda ()
               (nshell.presentation::%execute-empty-input)
               (write-string "x")))))
  (it "reports a history expansion error below the whole input"
    (let ((buffer (format nil "!nosuch~%second")))
      (let ((rows (%screen-after-enter
                   buffer 0
                   (lambda ()
                     (nshell.presentation::%execute-new-reader-command-line buffer)))))
        (expect '("ns> !nosuch" "> second") :to-equal (subseq rows 0 2))
        (expect (uiop:string-prefix-p "nshell: " (third rows)) :to-be-truthy)))))
