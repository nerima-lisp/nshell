;;; Examples exercise child processes, alternate-screen output, and specific option spellings; reasons appear with each test.
(in-package #:nshell/test)

;;; ux/U6: under --json a full-screen program stops the run with
;;; E_INTERACTIVE_PROGRAM and the fixes say how to get its output instead. The
;;; command-name table refuses a known program before anything starts.

(defun %full-screen-call-with-programs (names thunk)
  "Call THUNK with a directory holding a stand-in for each of NAMES first on
PATH, and the directory. Each stand-in prints `ran NAME` and creates the file
NAME.ran in the directory, so a test can tell whether it started."
  (host-kit:with-temporary-directory (directory)
    (let ((native (string-right-trim "/" (sb-ext:native-namestring directory))))
      (dolist (name names)
        (let ((path (format nil "~A/~A" native name)))
          (with-open-file (out path :direction :output)
            (format out "#!/bin/sh~%echo ran ~A~%touch '~A/~A.ran'~%" name native name))
          (sb-posix:chmod path #o755)))
      (%noninteractive-call-with-environment
       (list (cons "PATH" (format nil "~A:~A" native (host-kit:getenv "PATH"))))
       (lambda () (funcall thunk native))))))

(defun %full-screen-started-p (directory name)
  (probe-file (format nil "~A/~A.ran" directory name)))

(defparameter +full-screen-top-fix+
  #+darwin "top -l 1"
  #-darwin "top -b -n 1")

(describe "machine full-screen programs"
  ;; Retained: Checks child launch prevention and exact suggested commands.
  (it "refuses a full-screen program before it starts and suggests a fix"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("less" "vim")
       (lambda (directory)
         (loop for (input fix) in '(("less NOTES.txt" "cat NOTES.txt")
                                    ("(less NOTES.txt)" "(cat NOTES.txt)")
                                    ("vim NOTES.txt" "cat NOTES.txt"))
               do (let ((envelope (json-command input)))
                    (expect (json-at envelope "status") :to-equal 6)
                    (expect (json-at envelope "error" "code")
                            :to-equal "E_INTERACTIVE_PROGRAM")
                    (expect (json-at envelope "error" "span" "column")
                            :to-equal (if (char= #\( (char input 0)) 2 1))
                    (expect (json-at envelope "error" "fixes" 0 "input") :to-equal fix)
                    (expect (json-at envelope "error" "fixes" 0 "why") :to-be-truthy)))
         (expect (%full-screen-started-p directory "less") :to-be-falsy)
         (expect (%full-screen-started-p directory "vim") :to-be-falsy)))))

  ;; Retained: Checks that neither process in a real pipeline starts.
  (it "refuses a pipeline with a full-screen stage before any stage starts"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("less" "first")
       (lambda (directory)
         (loop for (input fix) in '(("first | less" "first | cat")
                                    ("(| (^first) (less))" "(| (^first) (cat))"))
               do (let ((envelope (json-command input)))
                    (expect (json-at envelope "status") :to-equal 6)
                    (expect (json-at envelope "error" "code")
                            :to-equal "E_INTERACTIVE_PROGRAM")
                    (expect (json-at envelope "error" "fixes" 0 "input") :to-equal fix)))
         (expect (%full-screen-started-p directory "first") :to-be-falsy)
         (expect (%full-screen-started-p directory "less") :to-be-falsy)))))

  ;; Retained: Checks that background child processes do not start.
  (it "refuses a full-screen program started in the background"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("less" "first")
       (lambda (directory)
         (loop for (input fix) in '(("less NOTES.txt &" "cat NOTES.txt &")
                                    ("first | less &" "first | cat &"))
               do (let ((envelope (json-command input)))
                    (expect (json-at envelope "status") :to-equal 6)
                    (expect (json-at envelope "error" "code")
                            :to-equal "E_INTERACTIVE_PROGRAM")
                    (expect (json-at envelope "error" "fixes" 0 "input") :to-equal fix)))
         ;; A background stand-in that did start has written its file by now.
         (sleep 0.5)
         (expect (%full-screen-started-p directory "first") :to-be-falsy)
         (expect (%full-screen-started-p directory "less") :to-be-falsy)))))

  ;; Retained: Keeps exact source positions and replacement strings.
  (it "points the span and the fix at the refused command, not an earlier word"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("less")
       (lambda (directory)
         (declare (ignore directory))
         (loop for (input fix line column)
                 in (list '("echo less; less NOTES.txt" "echo less; cat NOTES.txt" 1 12)
                          (list (format nil "echo less~%X=less less NOTES.txt")
                                (format nil "echo less~%X=less cat NOTES.txt")
                                2 8)
                          '("(echo \"less\") (less \"NOTES.txt\")"
                            "(echo \"less\") (cat \"NOTES.txt\")" 1 16))
               do (let ((envelope (json-command input)))
                    (expect (json-at envelope "error" "code")
                            :to-equal "E_INTERACTIVE_PROGRAM")
                    (expect (json-at envelope "error" "span" "line") :to-equal line)
                    (expect (json-at envelope "error" "span" "column") :to-equal column)
                    (expect (json-at envelope "error" "span" "end") :to-equal (+ column 4))
                    (expect (json-at envelope "error" "fixes" 0 "input") :to-equal fix)))))))

  ;; Retained: Keeps quoting and source-span replacement regressions.
  (it "replaces the command name as written, not a same-named argument"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("less")
       (lambda (directory)
         (declare (ignore directory))
         (loop for (input fix column end)
                 in '(("^less less" "^cat less" 1 6)
                      ("l\"ess\" less" "cat less" 1 7)
                      ("(^less \"less\")" "(^cat \"less\")" 2 7))
               do (let ((envelope (json-command input)))
                    (expect (json-at envelope "error" "code")
                            :to-equal "E_INTERACTIVE_PROGRAM")
                    (expect (list (json-at envelope "error" "span" "line")
                                  (json-at envelope "error" "span" "column")
                                  (json-at envelope "error" "span" "end"))
                            :to-equal (list 1 column end))
                    (expect (json-at envelope "error" "fixes" 0 "input") :to-equal fix)))))))

  ;; Retained: Keeps the alias source-span and absent-fix regression.
  (it "gives no fix for a program named through an alias, and spans the alias word"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("less")
       (lambda (directory)
         (declare (ignore directory))
         (let* ((input "alias ll 'less extra.txt'; ll file.txt")
                (envelope (json-command input)))
           (expect (json-at envelope "error" "code") :to-equal "E_INTERACTIVE_PROGRAM")
           (expect (list (json-at envelope "error" "span" "line")
                         (json-at envelope "error" "span" "column")
                         (json-at envelope "error" "span" "end"))
                   :to-equal (list 1 (1+ (search "ll file" input)) (+ 3 (search "ll file" input))))
           (expect (json-at envelope "error" "fixes") :to-be-null))))))

  ;; Retained: Checks diagnostics for a real sourced file.
  (it "gives no span or fix for a program refused in a sourced file"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("less")
       (lambda (directory)
         (let ((script (format nil "~A/script.nsh" directory)))
           (with-open-file (out script :direction :output)
             (format out "less NOTES.txt~%"))
           (let ((envelope (json-command (format nil "echo less; source ~A" script))))
             (expect (json-at envelope "error" "code") :to-equal "E_INTERACTIVE_PROGRAM")
             (expect (json-at envelope "error" "span") :to-be-null)
             (expect (json-at envelope "error" "fixes") :to-be-null)))))))

  ;; Retained: Checks the exact platform-specific suggested commands.
  (it "suggests the noninteractive form of man and top"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("man" "top")
       (lambda (directory)
         (declare (ignore directory))
         (loop for (input fix) in (list '("man ls" "man -P cat ls")
                                        (list "top" +full-screen-top-fix+))
               do (let ((envelope (json-command input)))
                    (expect (json-at envelope "error" "code")
                            :to-equal "E_INTERACTIVE_PROGRAM")
                    (expect (json-at envelope "error" "fixes" 0 "input")
                            :to-equal fix)))))))

  ;; Retained: Checks output from real stand-in child programs.
  (it "runs the noninteractive forms of programs in the table"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("man" "top" "emacs" "vim" "less")
       (lambda (directory)
         (declare (ignore directory))
         (loop for (input name) in (list (list "man -P cat ls" "man")
                                         (list +full-screen-top-fix+ "top")
                                         (list "emacs --batch --eval t" "emacs")
                                         (list "vim -es" "vim")
                                         (list "less --version" "less"))
               do (let ((envelope (json-command input)))
                    (expect (json-at envelope "status") :to-equal 0)
                    (expect (json-at envelope "stdout" "text")
                            :to-equal (format nil "ran ~A~%" name))))))))

  ;; Retained: Checks actual child execution outside machine mode.
  (it "leaves full-screen programs alone outside machine mode"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("less")
       (lambda (directory)
         (expect (%noninteractive-batch-output "less NOTES.txt")
                 :to-equal (format nil "ran less~%"))
         (expect (%full-screen-started-p directory "less") :to-be-truthy))))))

(defun %full-screen-alternate-screen-run (script &key (wrap "~A"))
  "Run the sh SCRIPT under --json with a 20 s deadline, after it records its
pid, as the command WRAP makes of `sh -c 'SCRIPT'`. Return the envelope, the
seconds the run took, and whether the sh process is gone afterwards."
  (host-kit:with-temporary-directory (directory)
    (let* ((pid-file (sb-ext:native-namestring (merge-pathnames "pid" directory)))
           (command (format nil "sh -c 'echo $$ > ~A; ~A'" pid-file script)))
      (multiple-value-bind (envelope status seconds)
          (json-command (format nil wrap command) :timeout 20)
        (declare (ignore status))
        (let ((pid (parse-integer (uiop:read-file-string pid-file) :junk-allowed t)))
          (values envelope seconds (null (json-wait-until-dead (list pid) 5))))))))

(describe "machine alternate screen"
  ;; Retained: Checks termination and output of real child processes.
  (it "stops a program that switches to the alternate screen, well before the deadline"
    (with-noninteractive-test-state ()
      (dolist (wrap '("~A" "~A | cat"))
        (multiple-value-bind (envelope seconds stopped-p)
            (%full-screen-alternate-screen-run
             "printf \"before\\n\"; printf \"\\033[?1049h\"; sleep 30" :wrap wrap)
          (expect (json-at envelope "status") :to-equal 6)
          (expect (json-at envelope "error" "code") :to-equal "E_INTERACTIVE_PROGRAM")
          (expect (json-at envelope "stdout" "text") :to-equal (format nil "before~%"))
          (expect seconds :to-be-less-than 5)
          (expect stopped-p :to-be-truthy)))))

  ;; Retained: Checks termination after an escape sequence on child stderr.
  (it "stops a program that switches on its standard error"
    (with-noninteractive-test-state ()
      (dolist (wrap '("~A" "~A | cat"))
        (multiple-value-bind (envelope seconds stopped-p)
            (%full-screen-alternate-screen-run
             "printf \"\\033[?1049h\" >&2; sleep 30" :wrap wrap)
          (expect (json-at envelope "error" "code") :to-equal "E_INTERACTIVE_PROGRAM")
          (expect seconds :to-be-less-than 5)
          (expect stopped-p :to-be-truthy)))))

  ;; Retained: Checks process termination for environment-prefixed commands.
  (it "stops a program run with an environment assignment, on either output"
    (with-noninteractive-test-state ()
      (dolist (script '("printf \"\\033[?1049h\"; sleep 30"
                        "printf \"\\033[?1049h\" >&2; sleep 30"))
        (multiple-value-bind (envelope seconds stopped-p)
            (%full-screen-alternate-screen-run script :wrap "X=1 ~A")
          (expect (json-at envelope "error" "code") :to-equal "E_INTERACTIVE_PROGRAM")
          (expect seconds :to-be-less-than 5)
          (expect stopped-p :to-be-truthy)))))

  ;; Retained: Checks escape detection across timed child writes.
  (it "finds the sequence when it arrives in two writes"
    (with-noninteractive-test-state ()
      (multiple-value-bind (envelope seconds stopped-p)
          (%full-screen-alternate-screen-run
           "printf \"\\033[?10\"; sleep 0.3; printf \"49h\"; sleep 30")
        (expect (json-at envelope "error" "code") :to-equal "E_INTERACTIVE_PROGRAM")
        (expect seconds :to-be-less-than 5)
        (expect stopped-p :to-be-truthy))))

  ;; Retained: Checks output from a child emitting other terminal escapes.
  (it "lets other escape sequences through"
    (with-noninteractive-test-state ()
      (multiple-value-bind (envelope seconds)
          (%full-screen-alternate-screen-run
           "printf \"\\033[?1049l\\033[?1000h\\033[31mred\\033[0m\\n\"")
        (expect (json-at envelope "status") :to-equal 0)
        (expect (json-at envelope "stdout" "text") :to-equal (format nil "red~%"))
        (expect seconds :to-be-less-than 5)))))

(describe "machine full-screen option spellings"
  ;; Retained: Checks a stand-in child for the separate-option regression.
  (it "runs vim with -e and -s as separate words"
    (with-noninteractive-test-state ()
      (%full-screen-call-with-programs
       '("vim")
       (lambda (directory)
         (declare (ignore directory))
         (let ((envelope (json-command "vim -u NONE -i NONE -e -s -c 'qa!'")))
           (expect (json-at envelope "status") :to-equal 0)
           (expect (json-at envelope "stdout" "text") :to-equal (format nil "ran vim~%")))))))

  ;; Retained: Keeps the explicit command-line option compatibility table.
  (it "takes each noninteractive spelling of an option as noninteractive"
    (dolist (command '(("vim" "-u" "NONE" "-e" "-s" "-c" "qa!")
                       ("vi" "-E" "-s")
                       ("nvim" "-e" "-c" "qa!" "-s")
                       ("nvim" "-u" "NONE" "--headless")
                       ("emacs" "-Q" "--batch" "--eval" "t")
                       ("emacs" "--script=build.el")
                       ("emacs" "-version")
                       ("man" "-Pcat" "ls")
                       ("man" "--pager=cat" "ls")
                       ("man" "--pager" "cat" "ls")
                       ("man" "--whatis" "ls")
                       ("man" "--apropos" "ls")
                       ("man" "--where" "ls")
                       ("man" "--path" "ls")
                       ("top" "-l1")
                       ("top" "-l" "1")
                       ("top" "-bn1")
                       ("top" "-n" "1" "-b")
                       ("top" "--batch-mode")
                       ("less" "-V")))
      (expect (cons command
                    (nshell.feature.machine:full-screen-program-kind
                     (first command) (rest command)))
              :to-equal (list command))))

  ;; Retained: Keeps explicit interactive option spelling regressions.
  (it "still refuses the interactive spellings"
    (dolist (command '(("vim" "-e" "NOTES.txt")
                       ("vim" "-s" "keys.vim" "NOTES.txt")
                       ("vim" "-s" "-e")
                       ("emacs" "-nw" "NOTES.txt")
                       ("emacs" "--batchless")
                       ("man" "ls")
                       ("top" "-o" "cpu")))
      (expect (nshell.feature.machine:full-screen-program-kind
               (first command) (rest command))
              :to-be-truthy)))

  ;; Retained: Checks every table entry and explicit option spelling regressions.
  (it "matches +full-screen-programs+ for every noninteractive and interactive spelling"
    (dolist (entry nshell.feature.machine::+full-screen-programs+)
      (destructuring-bind (name kind &rest patterns) entry
        ;; --version runs every program without a terminal.
        (expect (nshell.feature.machine:full-screen-program-kind name '("--version"))
                :to-be-null)
        ;; Each noninteractive spelling: a string is one whole argument; a list
        ;; is its argument strings in order.
        (dolist (pattern patterns)
          (let ((arguments (if (listp pattern) pattern (list pattern))))
            (expect (nshell.feature.machine:full-screen-program-kind name arguments)
                    :to-be-null)))
        ;; An argument no pattern matches, and no arguments at all, keep the
        ;; program interactive and return its KIND.
        (expect (nshell.feature.machine:full-screen-program-kind name '("NOTES.txt"))
                :to-equal kind)
        (expect (nshell.feature.machine:full-screen-program-kind name '())
                :to-equal kind)))
    ;; Names absent from the table are not full-screen programs.
    (dolist (name '("cat" "echo" "ls" "git" "sed" "awk"))
      (expect (nshell.feature.machine:full-screen-program-kind name '("NOTES.txt"))
              :to-be-null))
    ;; Regression spellings from the removed examples, each still interactive
    ;; and returning its program's KIND.
    (dolist (spelling '((("vim" "-e" "NOTES.txt") :editor)
                        (("vim" "-s" "keys.vim" "NOTES.txt") :editor)
                        (("vim" "-s" "-e") :editor)
                        (("emacs" "-nw" "NOTES.txt") :editor)
                        (("emacs" "--batchless") :editor)
                        (("man" "ls") :manual)
                        (("top" "-o" "cpu") :top)))
      (destructuring-bind (command kind) spelling
        (expect (nshell.feature.machine:full-screen-program-kind (first command) (rest command))
                :to-equal kind)))))

(defun %copy-failure-batch-run (line)
  "Run LINE through the --command batch path; return its standard output,
exit status and standard error."
  (let* ((err (make-string-output-stream))
         (status nil)
         (out (with-output-to-string (*standard-output*)
                (let ((*error-output* err))
                  (setf status (nshell.presentation:run-repl-batch :line line))))))
    (values out status (get-output-stream-string err))))

(describe "child output copy failures"
  ;; Retained: Checks decoding failures on actual child-output copy routes.
  (it "replaces child output that is not UTF-8 the same way on every copy route"
    (with-noninteractive-test-state ()
      (multiple-value-bind (plain-out plain-status plain-err)
          (%copy-failure-batch-run "sh -c 'printf \"\377after\"'")
        (expect plain-status :to-equal 0)
        (expect plain-err :to-equal "")
        (expect (search "after" plain-out) :to-be-truthy)
        (multiple-value-bind (out status)
            (%copy-failure-batch-run "X=1 sh -c 'printf \"\377after\"'")
          (expect out :to-equal plain-out)
          (expect status :to-equal 0))
        (multiple-value-bind (out status err)
            (%copy-failure-batch-run "sh -c 'printf \"\377after\" >&2'")
          (expect out :to-equal "")
          (expect status :to-equal 0)
          (expect (search "after" err) :to-be-truthy))))))

(defun machine-full-screen-argument-property (prefix suffix)
  (let ((match #'nshell.feature.machine::%argument-matches-p))
    (and (funcall match prefix prefix)
         (not (funcall match prefix (concatenate 'string prefix suffix)))
         (funcall match (concatenate 'string prefix "*") prefix)
         (funcall match (concatenate 'string prefix "*")
                  (concatenate 'string prefix suffix))
         (not (funcall match (concatenate 'string prefix "*") "")))))

(describe "machine full-screen argument matching properties"
  ;; Property: exact options match whole words; wildcard options match prefixes.
  (it "matches exact and prefix option spellings"
    (dolist (pair '(("-P" "cat") ("--batch" "less") ("-l" "1")))
      (expect (machine-full-screen-argument-property (first pair) (second pair)) :to-be t))
    (check-property (:trials 25)
        ((prefix (gen-string :characters "abcxyz" :min-length 1 :max-length 8))
         (suffix (gen-string :characters "012def" :min-length 1 :max-length 8)))
      (machine-full-screen-argument-property prefix suffix))))

(defun machine-full-screen-vim-options-property (operand)
  (let ((ordered (list "-e" operand "-s"))
        (reversed (list "-s" operand "-e")))
    (and (null (nshell.feature.machine:full-screen-program-kind "vim" ordered))
         (eq :editor (nshell.feature.machine:full-screen-program-kind "vim" reversed))
         (null (nshell.feature.machine:full-screen-program-kind "/usr/bin/vim" ordered))
         (eq :editor (nshell.feature.machine:full-screen-program-kind "/usr/bin/vim" reversed)))))

(describe "machine full-screen option order properties"
  ;; Property: vim's silent option is recognized only after the ex-mode option.
  (it "respects vim option order with intervening operands and paths"
    (dolist (operand '("NOTES.txt" "NONE" "keys.vim"))
      (expect (machine-full-screen-vim-options-property operand) :to-be t))
    (check-property (:trials 20)
        ((suffix (gen-string :characters "abc012" :min-length 1 :max-length 8)))
      (machine-full-screen-vim-options-property (concatenate 'string "file-" suffix)))))

(defun machine-full-screen-span-property (prefix width)
  (let* ((input (concatenate 'string prefix (make-string width :initial-element #\x)))
         (span (nshell.feature.machine::%input-span input (length prefix) width))
         (line 1)
         (column 1))
    (loop for character across prefix
          do (if (char= character #\Newline)
                 (setf line (1+ line) column 1)
                 (incf column)))
    (and (= line (nshell.feature.machine:envelope-span-line span))
         (= column (nshell.feature.machine:envelope-span-column span))
         (= (+ column width) (nshell.feature.machine:envelope-span-end span)))))

(describe "machine full-screen diagnostic span properties"
  ;; Property: the span is measured from the last newline and ends after the name.
  (it "locates the refused name in generated input"
    (dolist (prefix (list "" "echo less; " (format nil "echo less~%X=less ")))
      (expect (machine-full-screen-span-property prefix 4) :to-be t))
    (check-property (:trials 25)
        ((prefix (gen-string :characters (format nil "abc ;~%") :max-length 24))
         (width (gen-in-range 1 10)))
      (machine-full-screen-span-property prefix width))))
