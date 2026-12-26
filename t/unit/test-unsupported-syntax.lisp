(in-package #:nshell/test)

;;; v0.8 rejects the bare-line builtins and, or, not, break, continue and
;;; function with E_UNSUPPORTED_SYNTAX before any of the input runs, showing
;;; the equivalent S-expression (language/L5-bare-line.org 5.3, L7 7.2), and
;;; removes count, contains, seq, math, prevd, nextd and pipeline-graph (P2-6).

(defparameter +unsupported-syntax-cases+
  '(("if true; echo yes; end" "if" 1 "(if (true) (echo yes))")
        ("while true; echo yes; end" "while" 1 "(loop (unless (true) (return)) (echo yes))")
        ("for x in a; echo x; end" "for" 1 "(dolist (x (list \"a\")) (echo x))")
        ("switch x; case a; end" "switch" 1 "(cond ((equal \"x\" \"a\") nil))")
        ("begin; echo x; end" "begin" 1 "(progn (echo x))")
        ("cat <<EOF
x
EOF" "<<" 5 "(cat <<<")
        ("cat <<-EOF
x
EOF" "<<-" 5 "(cat <<<")
        ("! false" "!" 1 "(not (false))")
        ("not false" "not" 1 "(not (false))")
        ("true; and echo yes" "and" 7 "(and (true) (echo yes))")
        ("false; or echo yes" "or" 8 "(or (false) (echo yes))")
        ("break" "break" 1 "(return)")
        ("continue" "continue" 1 "restructure the loop body with (when …) or (unless …)")
        ("function greet; echo hi; end" "function" 1 "(defcmd greet () (echo hi))"))
  "(INPUT HEAD COLUMN TEXT): INPUT is rejected at the HEAD that starts at
COLUMN of its line, with a message holding TEXT, its rewrite or advice.")

(defun %unsupported-occurrences (needle text)
  (loop with start = 0
        for position = (search needle text :start2 start)
        while position
        count t
        do (setf start (+ position (length needle)))))

(defun %unsupported-read (input)
  "Read INPUT with READ-SUBMISSION and return the UNSUPPORTED-SYNTAX-ERROR it
signals, or :ACCEPTED."
  (handler-case (progn (nshell.domain.parsing:read-submission input) :accepted)
    (nshell.domain.parsing:unsupported-syntax-error (condition) condition)))

(defun %unsupported-finding (input)
  (let ((result (%unsupported-read input)))
    (if (eq result :accepted)
        :accepted
        (list (nshell.domain.error-codes:condition-error-code result)
              (nshell.domain.parsing:unsupported-syntax-error-head result)
              (nshell.domain.parsing:sexp-reader-error-source-span result)
              (nshell.domain.parsing:unsupported-syntax-error-rewrite result)))))

(defun %unsupported-repl-run (buffer)
  "Submit BUFFER at the REPL prompt. Return its output (error stream
included) and the exit status it leaves."
  (with-repl-test-state
    (with-stable-repl-prompt ()
      (with-fixed-terminal-size (24 1000)
        (with-repl-input-state (:buffer buffer :cursor-pos (length buffer))
          (let ((output
                  (capture-standard-output
                    (let ((*error-output* *standard-output*))
                      (let ((continuation
                              (nshell.presentation::process-output-event :execute)))
                        (when continuation
                          (funcall continuation)))))))
            (values output nshell.presentation::*last-exit-code*)))))))

(defun %unsupported-bin-directory (directory names)
  "Write an executable script for each of NAMES into DIRECTORY that prints
external-NAME and its arguments."
  (dolist (name names directory)
    (let ((path (merge-pathnames name directory)))
      (with-open-file (stream path :direction :output :if-exists :supersede)
        (format stream "#!/bin/sh~%echo external-~a \"$@\"~%" name))
      (sb-posix:chmod (namestring path) #o755))))

(describe "unsupported bare-line syntax: reader"
  ;; Retained: the L5.3 language table fixes each head, column and exact rewrite/advice text; replacing the rows would duplicate the data table.
  (it "rejects each removed builtin at its head with its L5.3 rewrite"
    (dolist (case +unsupported-syntax-cases+)
      (destructuring-bind (input head column text) case
        (let ((condition (%unsupported-read input)))
          (expect (list input
                        (nshell.domain.error-codes:condition-error-code condition)
                        (nshell.domain.parsing:unsupported-syntax-error-head condition)
                        (first (nshell.domain.parsing:sexp-reader-error-source-span
                                condition))
                        (%unsupported-occurrences text (princ-to-string condition))
                        (%unsupported-occurrences "E_UNSUPPORTED_SYNTAX"
                                                  (princ-to-string condition)))
                  :to-equal (list input "E_UNSUPPORTED_SYNTAX" head (1- column) 1 1))))))

  ;; Retained: 40 exact L5.1/L5.3 rewrite strings are the contract; the generic and folding cases cannot be derived independently without reimplementing the rewrite.
  (it "builds the rewrite from the commands around the head"
    (dolist (case '(("not false; and echo not-and" "(and (not (false)) (echo not-and))")
                    ("true; and not false" "(and (true) (not (false)))")
                    ("a; and b; or c" "(or (and (a) (b)) (c))")
                    ("not grep x | wc -l" "(not (| (grep x) (wc -l)))")
                    ;; && and || bind tighter than ; (L5.1) and fold from the left.
                    ("a && b; and c" "(and (and (a) (b)) (c))")
                    ("a || b; or c" "(or (or (a) (b)) (c))")
                    ("a || b; and c" "(and (or (a) (b)) (c))")
                    ("a; and b && c" "(and (and (a) (b)) (c))")
                    ("a; or b || c" "(or (or (a) (b)) (c))")
                    ("a && not b" "(and (a) (not (b)))")
                    ("a || not b" "(or (a) (not (b)))")
                    ("not a && b" "(and (not (a)) (b))")
                    ("a && b || not c" "(or (and (a) (b)) (not (c)))")
                    ("a && not b; or c" "(or (and (a) (not (b))) (c))")
                    ;; fish runs a; and b || c as a; and (b || c), v0.7.0 as
                    ;; (a; and b) || c; and and or after && or ||, or a list run
                    ;; in the background, have no S-expression: the generic form.
                    ("a; and b || c" "(and (cmd1) (cmd2))")
                    ("a; or b && c" "(or (cmd1) (cmd2))")
                    ("a && and b" "(and (cmd1) (cmd2))")
                    ("a || or b" "(or (cmd1) (cmd2))")
                    ("a & and b" "(and (cmd1) (cmd2))")
                    ("a; and b &" "(and (cmd1) (cmd2))")
                    ("a && not b &" "(not (cmd))")
                    ("echo pre; function f; echo hi; end; f" "(defcmd f () (echo hi))")
                    ("function f" "(defcmd f () …)")
                    ;; The name is the first word that is neither an option nor
                    ;; the value of one; with none, the generic form.
                    ("function -d desc greet; echo hi; end" "(defcmd greet () (echo hi))")
                    ("function greet -d desc" "(defcmd greet () …)")
                    ("function --description desc greet" "(defcmd greet () …)")
                    ("function --description=desc greet" "(defcmd greet () …)")
                    ("function -ddesc greet" "(defcmd greet () …)")
                    ("function -Sd desc greet" "(defcmd greet () …)")
                    ("function -S greet" "(defcmd greet () …)")
                    ("function -a x -w ls -e e -v v -j 1 -p 2 -s INT -V y greet"
                     "(defcmd greet () …)")
                    ("function --argument-names x --wraps ls --on-event e --on-variable v --on-job-exit 1 --on-process-exit 2 --on-signal INT --inherit-variable y greet"
                     "(defcmd greet () …)")
                    ("function -- -greet" "(defcmd -greet () …)")
                    ("function -e greet" "(defcmd f () …)")
                    ("function -d desc; echo hi; end" "(defcmd f () …)")
                    ("function --" "(defcmd f () …)")
                    ("and echo x" "(and (cmd1) (cmd2))")
                    ("echo x | not cat" "(not (cmd))")
                    ;; Each further not wraps the command it negates.
                    ("not not true" "(not (not (true)))")
                    ("true; and not not false" "(and (true) (not (not (false))))")
                    ("not not grep x | wc -l" "(not (not (| (grep x) (wc -l))))")
                    ;; No command name follows the head: the generic form.
                    ("not" "(not (cmd))")
                    ("not <<< x" "(not (cmd))")
                    ("not > out cmd" "(not (cmd))")
                    ("true; and <<< x" "(and (cmd1) (cmd2))")))
      (destructuring-bind (input rewrite) case
        (expect (list input (fourth (%unsupported-finding input)))
                :to-equal (list input rewrite)))))

  ;; Retained: no mutation comparison was run before the lane cap; the exact line-continuation rewrite row stays an example.
  (it "reads a line continuation in the rewrite as one space"
    (let ((input (format nil "echo line1 \\~%  more; and echo z")))
      (expect (fourth (%unsupported-finding input))
              :to-equal "(and (echo line1 more) (echo z))")))

  ;; Retained: script entry point writes case.nsh, runs run-repl-script, and asserts exact exit 2 and stderr text.
  (it "reads a line continuation in a script's rewrite as one space"
    (multiple-value-bind (status output error-output)
        (%crash-cause-run-script (format nil "echo line1 \\~%  more; and echo z~%"))
      (expect status :to-equal 2)
      (expect output :to-equal "")
      (expect (search "use (and (echo line1 more) (echo z))" error-output)
              :to-be-truthy)))

  ;; Retained: the exact nested command/process-substitution spans and rewrites were not mutation-compared; they stay an example.
  (it "finds the head inside command and process substitutions"
    (expect (%unsupported-finding "echo $(not true)")
            :to-equal '("E_UNSUPPORTED_SYNTAX" "not" (7 10) "(not (true))"))
    (expect (%unsupported-finding "echo \"$(echo $(break))\"")
            :to-equal '("E_UNSUPPORTED_SYNTAX" "break" (15 20) "(return)"))
    (expect (%unsupported-finding "cat <(not ls)")
            :to-equal '("E_UNSUPPORTED_SYNTAX" "not" (6 9) "(not (ls))")))
  (it "suggests here-string rewrites for literal here-documents"
    (dolist (case (list (list (format nil "cat <<E~%x~%E") "(cat <<< \"x\")")
                        (list (format nil "grep x <<E~%x~%E") "(grep x <<< \"x\")")
                        (list (format nil "wc -l <<-E~%~cx~%E" #\Tab) "(wc -l <<< \"x\")")))
      (let ((rewrite (fourth (%unsupported-finding (first case)))))
        (expect (second case) :to-equal rewrite)
        (expect (nshell.domain.parsing:read-submission rewrite :reader-context :sexp) :to-be-truthy))))
  (it "suggests readable rewrites for if branches and pipelines"
    (dolist (case (list (list "if true; echo a; else; echo b; end" "(if (true) (echo a) (echo b))")
                        (list "if true; echo a; echo b; end" "(if (true) (progn (echo a) (echo b)))")
                        (list "if true; if false; echo a; end; end" "(if (true) (if (false) (echo a)))")
                        (list "if echo a | wc -l; echo b | wc -l; end" "(if (| (echo a) (wc -l)) (| (echo b) (wc -l)))")))
      (let ((rewrite (fourth (%unsupported-finding (first case)))))
        (expect (list (first case) (second case)) :to-equal (list (first case) rewrite))
        (when rewrite (expect (nshell.domain.parsing:read-submission rewrite :reader-context :sexp) :to-be-truthy)))))
  (it "rejects bare-line controls in S-expression substitutions"
    (dolist (input (list "(echo $(if true; echo y; end))"
                         "(defcmd blocked () (echo $(if true; echo y; end)))"))
      (let ((finding (%unsupported-finding input)))
        (expect "E_UNSUPPORTED_SYNTAX" :to-equal (first finding))
        (expect "if" :to-equal (second finding))))
    (expect :accepted :to-equal (%unsupported-read "(echo \"$(if true; echo y; end)\")")))
  (it "rewrites stderr pipelines without changing their edge kinds"
    (dolist (case (list (list "not echo x |& cat" "(not (|& (echo x) (cat)))")
                        (list "if echo x |& cat; echo y |& cat; end" "(if (|& (echo x) (cat)) (|& (echo y) (cat)))")))
      (let ((rewrite (fourth (%unsupported-finding (first case)))))
        (expect (second case) :to-equal rewrite)
        (expect (nshell.domain.parsing:read-submission rewrite :reader-context :sexp) :to-be-truthy)))
    (let ((error (%unsupported-read "not echo x |& cat | wc")))
      (expect (nshell.domain.parsing:unsupported-syntax-error-rewrite error) :to-be-falsy)
      (expect (search "no automatic rewrite is available" (princ-to-string error)) :to-be-truthy)))
  (it "rejects an unreadable substitution body"
    (let ((condition (handler-case
                         (progn (nshell.domain.parsing:read-submission "echo $(echo |)") nil)
                       (nshell.domain.parsing:sexp-reader-error (error) error))))
      (expect condition :to-be-truthy)
      (when condition
        (expect "E_PARSE" :to-equal (nshell.domain.error-codes:condition-error-code condition)))))

  (it "locates an unreadable substitution body in the enclosing source and file"
    ;; The body error is at offset 6 of the body, which starts after "$(".
    (dolist (case '(("echo $(echo |)" 13)
                    ("echo ok
echo $(echo |)" 21)
                    ("(echo $(echo |))" 14)))
      (destructuring-bind (input offset) case
        (let ((source-map (coerce (loop for index from 0 below (length input)
                                        collect (list (+ index 100) (+ index 101)))
                                  'vector)))
          (let ((condition (handler-case
                               (progn (nshell.domain.parsing:read-submission
                                       input :source-path "case.nsh" :source-map source-map)
                                      nil)
                             (nshell.domain.parsing:sexp-reader-error (error) error))))
            (expect condition :to-be-truthy)
            (when condition
              (expect (list input
                            (nshell.domain.parsing:sexp-reader-error-source-span condition)
                            (nshell.domain.parsing:sexp-reader-error-source-path condition)
                            (eq source-map
                                (nshell.domain.parsing:sexp-reader-error-source-map condition))
                            (and (search (format nil "case.nsh: syntax error [~d,~d)"
                                                 (+ 100 offset) (+ 100 offset))
                                         (princ-to-string condition))
                                 t))
                      :to-equal (list input (list offset offset) "case.nsh" t t))))))))
  (it "gives no rewrite for a control body whose and or or would repeat a statement"
    (dolist (case '(("if true; a; and b; end" "if")
                    ("if true; a; and b; else; c; or d; end" "if")
                    ("while true; a; or b; end" "while")
                    ("begin; a; and b; end" "begin")))
      (let ((finding (%unsupported-finding (first case))))
        (expect (list (first case) (second finding) (fourth finding))
                :to-equal (list (first case) (second case) nil)))))
  (it "rejects a block-opening keyword that is quoted, which would still open a block"
    (dolist (case '(("'if' true; echo y; end" "if" (0 4) "(if (true) (echo y))")
                    ("'for' x in a; echo x; end" "for" (0 5) "(dolist (x (list \"a\")) (echo x))")
                    ("\"while\" true; echo y; end" "while" (0 7)
                     "(loop (unless (true) (return)) (echo y))")
                    ("'switch' x; case a; end" "switch" (0 8)
                     "(cond ((equal \"x\" \"a\") nil))")
                    ("true; 'begin'; echo x; end" "begin" (6 13) "(progn (echo x))")
                    ("echo $('for' x in a; echo x; end)" "for" (7 12)
                     "(dolist (x (list \"a\")) (echo x))")
                    ("'function' greet; echo hi; end" "function" (0 10)
                     "(defcmd greet () (echo hi))")
                    ("true; \"function\" greet; echo hi; end" "function" (6 16)
                     "(defcmd greet () (echo hi))")))
      (expect (list (first case) (%unsupported-finding (first case)))
              :to-equal (list (first case) (cons "E_UNSUPPORTED_SYNTAX" (rest case))))))
  ;; Retained: the fixed acceptance matrix was not mutation-compared; it stays an example.
  (it "accepts the names where they are not a bare-line command head"
    (dolist (input '("(not (false))" "(and (true) (echo x))" "(or (false) (echo x))"
                     "(function car)" "(if (not (false)) (echo yes))"
                     "echo not and or break continue function"
                     "echo '$(not true)'" "^not x" "'and' x" "\"break\""
                     "echo $((1 + 2))"
                     "count a b" "contains a b" "seq 3" "math 1+2"
                     "prevd" "nextd" "pipeline-graph 'a | b'"))
      (expect (list input (%unsupported-read input)) :to-equal (list input :accepted)))))

(describe "unsupported bare-line syntax: entry points"
  ;; Retained: REPL entry point asserts the exact caret position, exit 2, and the unreached marker file.
  (it "rejects the input at the REPL with exit status 2 before running any of it"
    (host-kit:with-temporary-directory (directory)
      (dolist (case +unsupported-syntax-cases+)
        (destructuring-bind (input head column text) case
          (declare (ignore head))
          (let* ((marker (namestring (merge-pathnames "ran" directory)))
                 (prefix (format nil "echo ran > ~a; " marker))
                 (buffer (concatenate 'string prefix input)))
            (multiple-value-bind (output status) (%unsupported-repl-run buffer)
              (expect (list input
                            status
                            (%unsupported-occurrences "E_UNSUPPORTED_SYNTAX" output)
                            (%unsupported-occurrences text output)
                            (if (search (format nil "~%  ~a~%  ~a^" (subseq buffer 0 (position #\Newline buffer)) (make-string (+ (length prefix) column -1) :initial-element #\Space)) output) 1 0)
                            (probe-file marker))
                      :to-equal (list input 2 1 1 1 nil))))))))

  ;; Retained: JSON entry point asserts the decoded error code/message, status, empty stdout and the unreached marker file.
  (it "reports E_UNSUPPORTED_SYNTAX with status 2 in a --json run"
    (host-kit:with-temporary-directory (directory)
      (dolist (case +unsupported-syntax-cases+)
        (destructuring-bind (input head column text) case
          (declare (ignore head column))
          (let ((marker (namestring (merge-pathnames "ran" directory))))
            (multiple-value-bind (envelope status)
                (json-command (format nil "echo ran > ~a; ~a" marker input))
              (expect (list input
                            status
                            (json-at envelope "error" "code")
                            (%unsupported-occurrences
                             text (or (json-at envelope "error" "message") ""))
                            (json-at envelope "stdout" "text")
                            (probe-file marker))
                      :to-equal (list input 2 "E_UNSUPPORTED_SYNTAX" 1 "" nil))))))))
  (it "rejects S-expression command substitutions at each entry point"
    (let ((input "(echo $(if true; echo y; end))"))
      (multiple-value-bind (output status) (%unsupported-repl-run input)
        (expect 2 :to-equal status)
        (expect (search "E_UNSUPPORTED_SYNTAX" output) :to-be-truthy))
      (multiple-value-bind (envelope status) (json-command input)
        (expect 2 :to-equal status)
        (expect "E_UNSUPPORTED_SYNTAX" :to-equal (json-at envelope "error" "code"))
        (expect "" :to-equal (json-at envelope "stdout" "text")))
      (multiple-value-bind (status output error-output) (%crash-cause-run-script input)
        (expect 2 :to-equal status)
        (expect "" :to-equal output)
        (expect (search "E_UNSUPPORTED_SYNTAX" error-output) :to-be-truthy))
      (with-temporary-output-file (path :prefix "nshell-substitution-source")
        (with-open-file (stream path :direction :output :if-exists :supersede)
          (write-line input stream))
        (multiple-value-bind (status output error-output)
            (%crash-cause-run-script (format nil "(source ~s)" (namestring path)))
          (expect 2 :to-equal status)
          (expect "" :to-equal output)
          (expect (search "E_UNSUPPORTED_SYNTAX" error-output) :to-be-truthy)))))

  ;; Retained: script entry point asserts the exact case.nsh:2:N: location, exit 2, stderr text and the unreached marker file.
  (it "rejects a script with exit status 2 and FILE:LINE:COLUMN before its first line runs"
    (host-kit:with-temporary-directory (directory)
      (dolist (case +unsupported-syntax-cases+)
        (destructuring-bind (input head column text) case
          (declare (ignore head))
          (let ((marker (namestring (merge-pathnames "ran" directory))))
            (multiple-value-bind (status output error-output crash-logs)
                (%crash-cause-run-script (format nil "echo ran > ~a~%~a~%" marker input))
              (expect (list input
                            status
                            output
                            (%unsupported-occurrences "E_UNSUPPORTED_SYNTAX" error-output)
                            (%unsupported-occurrences text (remove #\Newline error-output))
                            (%unsupported-occurrences
                             (format nil "case.nsh:2:~d~%" column) error-output)
                            crash-logs
                            (probe-file marker))
                      :to-equal (list input 2 "" 1 1 1 0 nil)))))))))

(describe "unsupported bare-line syntax: names defined another way"
  ;; Retained: the script entry point must resolve the alias and still reject; exact status and stderr are the contract.
  (it "rejects a removed head even when an alias of that name exists"
    (multiple-value-bind (status output error-output)
        (%crash-cause-run-script (format nil "alias not='echo aliased'~%not~%"))
      (expect status :to-equal 2)
      (expect output :to-equal "")
      (expect (search "E_UNSUPPORTED_SYNTAX" error-output) :to-be-truthy)))

  ;; Retained: Lisp definition precedence runs through the script entry point and fixes exact stdout.
  (it "rejects a reserved removed builtin name in a defun"
    (multiple-value-bind (status output error-output)
        (%crash-cause-run-script (format nil "(defun count () (echo my-count))~%count~%"))
      (expect status :to-equal 2)
      (expect output :to-equal "")
      (expect (search "E_PARSE" error-output) :to-be-truthy)))

  ;; Retained: S-expression execution in a script fixes exact stdout for the and/not forms.
  (it "keeps and and not as Lisp forms in S-expressions"
    ;; As in v0.7.0 (probes not-cmd and and-in-if); what a direct command
    ;; returns in test position is S3's (probes and-cmd, or-cmd).
    (multiple-value-bind (status output error-output)
        (%crash-cause-run-script
         (format nil "(if (not (false)) (echo not-ok))~%(if (and (true) (true)) (echo both))~%"))
      (expect (list status output error-output)
              :to-equal (list 0 (format nil "not-ok~%both~%") ""))))

  ;; Retained: PATH-external selection uses a real bin directory and fixes exact status/output; and is still rejected without it.
  (it "runs an external program for a removed name but still rejects and"
    (host-kit:with-temporary-directory (bin)
      (%unsupported-bin-directory bin '("count" "seq" "prevd" "and"))
      (multiple-value-bind (status output error-output)
          (%crash-cause-run-script (format nil "count a b~%seq 3~%prevd~%")
                                   :path-directory bin)
        (expect (list status output error-output)
                :to-equal (list 0
                                (format nil "external-count a b~%external-seq 3~%external-prevd~%")
                                "")))
      (multiple-value-bind (status output error-output)
          (%crash-cause-run-script (format nil "and x~%") :path-directory bin)
        (expect status :to-equal 2)
        (expect output :to-equal "")
        (expect (search "E_UNSUPPORTED_SYNTAX" error-output) :to-be-truthy))))

  ;; Retained: exact status 127 and "<name>: command not found" text for each removed name depend on the process PATH.
  (it "reports a removed name with no program of that name as not found"
    (host-kit:with-temporary-directory (empty-bin)
      (dolist (name '("count" "contains" "seq" "math" "prevd" "nextd" "pipeline-graph"))
        (multiple-value-bind (status output error-output)
            (%crash-cause-run-script (format nil "~a~%" name) :path-directory empty-bin)
          (expect (list name status output
                        (and (search (format nil "~a: command not found" name)
                                     error-output)
                             t))
                  :to-equal (list name 127 "" t)))))))

(describe "unsupported bare-line syntax: indirect routes"
  ;; Each case would run the marker command if the control block reached the
  ;; bare-line parser.
  (it "rejects a control block given to eval through builtin and command"
    (host-kit:with-temporary-directory (directory)
      (dolist (prefix '("builtin eval" "command eval"))
        (let ((marker (namestring (merge-pathnames "ran" directory))))
          (multiple-value-bind (status output error-output)
              (%crash-cause-run-script
               (format nil "~a \"if true; echo ran > ~a; end\"~%" prefix marker))
            (expect (list prefix status
                          (and (search "E_UNSUPPORTED_SYNTAX"
                                       (concatenate 'string output error-output))
                               t)
                          (probe-file marker))
                    :to-equal (list prefix 2 t nil)))))))

  (it "rejects an alias that holds an unsupported construct when it is defined"
    (host-kit:with-temporary-directory (directory)
      (let ((marker (namestring (merge-pathnames "ran" directory))))
        (dolist (case (list (list "if" "alias x 'if true; echo ran > ~a; end'")
                            (list "if" "alias x 'echo $(if true; echo ran > ~a; else; echo B; end)'")
                            (list "for" "alias x 'echo $(for i in a; echo ran > ~a; end)'")
                            (list "begin" "alias x 'echo $(begin; echo ran > ~a; end)'")))
          (destructuring-bind (head template) case
            (let ((line (format nil template marker)))
              (multiple-value-bind (status output error-output crash-logs)
                  (%crash-cause-run-script (format nil "~a~%x~%echo after~%" line))
                (expect (list line status output
                              (%unsupported-occurrences "E_UNSUPPORTED_SYNTAX" error-output)
                              (%unsupported-occurrences
                               (format nil "case.nsh:1:~d~%" (1+ (search head line)))
                               error-output)
                              crash-logs
                              (probe-file marker))
                        :to-equal (list line 2 "" 1 1 0 nil)))))))))

  (it "rejects an unsupported construct in an alias body however the alias is defined"
    (host-kit:with-temporary-directory (directory)
      (let ((marker (namestring (merge-pathnames "ran" directory))))
        (dolist (template
                 (list "builtin alias x 'echo $(if true; echo ran > ~a; else; echo B; end)'"
                       "command alias x 'echo $(if true; echo ran > ~a; else; echo B; end)'"
                       "builtin alias x 'echo $(for i in a; echo ran > ~a; end)'"
                       "alias a 'alias b \"if true; echo ran > ~a; end\"'"))
          (let ((line (format nil template marker)))
            (multiple-value-bind (status output error-output crash-logs)
                (%crash-cause-run-script (format nil "~a~%" line))
              (expect (list line status
                            (%unsupported-occurrences
                             "E_UNSUPPORTED_SYNTAX"
                             (concatenate 'string output error-output))
                            crash-logs
                            (probe-file marker))
                      :to-equal (list line 2 1 0 nil)))
            ;; The rejected body must not be stored: calling it finds no alias.
            (multiple-value-bind (status output error-output crash-logs)
                (%crash-cause-run-script
                 (format nil "~a~%builtin eval x~%echo $(x)~%x~%" line))
              (declare (ignore status output error-output))
              (expect (list line crash-logs (probe-file marker))
                      :to-equal (list line 0 nil))))))))

  (it "rejects an alias body that only expansion at run time makes unsupported"
    (host-kit:with-temporary-directory (directory)
      (let* ((marker (namestring (merge-pathnames "ran" directory)))
             (body (format nil "echo $(if true; echo ran > ~a; else; echo B; end)"
                           marker)))
        (dolist (definition
                 (list "alias x=$BODY"
                       "alias x=echo $BODY"
                       "alias x echo $BODY"
                       (format nil "alias x (printf \"%s\" \"echo \\$(if true; echo ran > ~a; else; echo B; end)\")"
                               marker)))
          (dolist (use '("builtin eval x" "echo $(x)"))
            (multiple-value-bind (status output error-output crash-logs)
                (%crash-cause-run-script
                 (format nil "set BODY '~a'~%~a~%~a~%" body definition use))
              (declare (ignore status))
              (expect (list definition use
                            (%unsupported-occurrences
                             "E_UNSUPPORTED_SYNTAX"
                             (concatenate 'string output error-output))
                            crash-logs
                            (probe-file marker))
                      :to-equal (list definition use 1 0 nil)))))
        (multiple-value-bind (status)
            (%crash-cause-run-script
             (format nil "set BODY '~a'~%alias x=$BODY~%" body))
          (expect status :to-equal 2)))))

  (it "locates a reader error in a nested alias body in the enclosing source"
    (multiple-value-bind (status output error-output crash-logs)
        (%crash-cause-run-script (format nil "alias a 'alias b \"echo |\"'~%"))
      (expect (list status output crash-logs
                    (%unsupported-occurrences "case.nsh:1:25"
                                              error-output))
              :to-equal (list 2 "" 0 1))))

  (it "accepts alias bodies that use only supported syntax"
    (dolist (line '("alias y 'echo hi'"
                    "builtin alias ll 'ls -l'"
                    "command alias ll 'ls -l'"
                    "alias d 'echo $(date)'"
                    "alias s '(+ 1 2)'"
                    "alias z=echo hi"
                    "alias w echo hi"
                    "alias q='echo a  b'"))
      (multiple-value-bind (status output error-output crash-logs)
          (%crash-cause-run-script (format nil "~a~%echo after~%" line))
        (expect (list line status output
                      (%unsupported-occurrences "E_UNSUPPORTED_SYNTAX" error-output)
                      crash-logs)
                :to-equal (list line 0 (format nil "after~%") 0 0)))))

  (it "does not expand a command substitution inside an S-expression string"
    (host-kit:with-temporary-directory (directory)
      (let ((marker (namestring (merge-pathnames "ran" directory))))
        (multiple-value-bind (status output error-output)
            (%crash-cause-run-script
             (format nil "(echo \"$(echo ran > ~a)\")~%" marker))
          (expect (list status error-output (probe-file marker))
                  :to-equal (list 0 "" nil))
          (expect (search "$(echo ran" output) :to-be-truthy))))))

(describe "unsupported-syntax-properties"
  ;; Property: a run of spaces before a backslash-newline reads as one space,
  ;; so the rewrite keeps its two commands and does not depend on the run length.
  (it "pbt-continuation-blanks-read-as-one-space"
    (labels ((holds (before after)
               (let ((input (format nil "echo line1~a\\~%~amore; and echo z"
                                    before after)))
                 (equal "(and (echo line1 more) (echo z))"
                        (fourth (%unsupported-finding input))))))
      (expect (holds "" "") :to-be-truthy)
      (expect (holds "" "  ") :to-be-truthy)
      (check-property (:trials 100)
          ((before (gen-string :min-length 0 :max-length 3
                               :characters " "))
           (after (gen-string :min-length 0 :max-length 3
                              :characters " ")))
        (holds before after))))

  ;; Property: the reported head span is the head word's own position inside a
  ;; command or process substitution, and the rewrite wraps the replacement.
  (it "pbt-substitution-head-spans"
    (labels ((expected-finding (input head rewrite)
               (let ((position (search head input)))
                 (list "E_UNSUPPORTED_SYNTAX" head
                       (list position (+ position (length head)))
                       rewrite)))
             (holds (input head rewrite)
               (equal (expected-finding input head rewrite)
                      (%unsupported-finding input))))
      (expect (holds "echo $(not true)" "not" "(not (true))") :to-be-truthy)
      (expect (holds "echo \"$(echo $(break))\"" "break" "(return)")
              :to-be-truthy)
      (expect (holds "cat <(not ls)" "not" "(not (ls))") :to-be-truthy)
      (check-property (:trials 50)
          ((outer (gen-in-range 0 999))
           (inner (gen-in-range 0 999)))
        (and (holds (format nil "echo ~d $(not ~d)" outer inner)
                    "not" (format nil "(not (~d))" inner))
             (holds (format nil "cat <(not ls ~d)" inner)
                    "not" (format nil "(not (ls ~d))" inner))
             (holds (format nil "echo \"$(echo $(break ~d))\"" inner)
                    "break" "(return)")))))

  ;; Property: a removed name is accepted in generated argument, quoted and
  ;; S-expression positions, because only an unquoted bare-line head is
  ;; rejected.
  (it "pbt-non-head-positions-accept-removed-names"
    (labels ((accepted (input)
               (eq :accepted (%unsupported-read input)))
             (holds (name)
               (every #'accepted
                      (list (concatenate 'string "echo " name)
                            (concatenate 'string "echo '" name "'")
                            (concatenate 'string "echo \"" name "\"")
                            (concatenate 'string "(" name " car)")))))
      (dolist (input '("(not (false))" "(and (true) (echo x))"
                       "(or (false) (echo x))" "(function car)"
                       "(if (not (false)) (echo yes))"
                       "echo not and or break continue function"
                       "echo '$(not true)'" "^not x" "'and' x" "\"break\""
                       "echo $((1 + 2))" "alias x='echo not'"
                       "count a b" "contains a b" "seq 3" "math 1+2"
                       "prevd" "nextd" "pipeline-graph 'a | b'"))
        (expect (list input (accepted input)) :to-equal (list input t)))
      (check-property (:trials 100)
          ((name-index (gen-in-range 0 5)))
        (holds (nth name-index
                    '("and" "or" "not" "break" "continue" "function")))))))
