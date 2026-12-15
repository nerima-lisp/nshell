;;; Example tests kept: the shell-context/classifier integration, the CLI `nshell explain` subcommand, initialize/policy, and the autoload/reader-branch integration (verdicts and effects are not a function of generated input).  The Enter-classifier reference match and source-span are now properties.
(in-package #:nshell/test)

;;; The machine methods explain, initialize and policy (task P1-4). Every
;;; response is validated against docs/design/conformance/envelope.schema.json
;;; with the helpers of test-machine-envelope.lisp.

(defun %machine-explain (text &optional (context (make-test-shell-context)))
  (nshell.feature.machine:explain-input context text))

(defun %machine-parsed (envelope)
  "Return ENVELOPE written as JSON and parsed back, after checking that the
schema accepts it."
  (let ((parsed (machine-envelope-parse envelope)))
    (expect (machine-envelope-failures parsed) :to-be-null)
    parsed))

(progn
  (defun %machine-list (vector-or-nil)
  (coerce (or vector-or-nil #()) 'list))
  (defun %call-with-migration-identity-path (thunk)
    (host-kit:with-temporary-directory (directory)
      (let* ((file (merge-pathnames "identity" directory))
             (entries (nshell.infrastructure.acl:current-environment-entries))
             (path (format nil "PATH=~a:~a" (namestring directory) (or (uiop:getenv "PATH") ""))))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (write-string "#!/bin/sh" out))
        (sb-posix:chmod file #o755)
        (with-temporary-functions
            (('nshell.infrastructure.acl:current-environment-entries
              (lambda () (cons path (remove-if (lambda (entry) (and (>= (length entry) 5)
                                                                   (string= "PATH=" entry :end2 5)))
                                               entries)))))
          (funcall thunk))))))

(defun %machine-form-summaries (parsed)
  (mapcar (lambda (form)
            (list (gethash "text" form)
                  (gethash "kind" form)
                  (json-kit:json-null-p (gethash "rule" form))))
          (%machine-list (gethash "forms" parsed))))

(defun %machine-effect-summaries (parsed)
  (mapcar (lambda (effect)
            (list (gethash "kind" effect) (gethash "path" effect)))
          (%machine-list (gethash "effects" parsed))))

(defun %machine-reason-rules (parsed)
  (mapcar (lambda (reason) (gethash "rule" reason))
          (%machine-list (gethash "reasons" (gethash "safety" parsed)))))
(describe "explain definition warnings"
  (it "reports reserved names and conflicts without executing definitions"
    (let* ((parsed (%machine-parsed (%machine-explain "(defun count (x) x) (defun p2-explain-conflict (x) x) (alias p2-explain-conflict echo)")))
           (warnings (gethash "warnings" parsed)))
      (expect (find "W_REDEFINITION" warnings :key (lambda (warning) (gethash "code" warning)) :test (function equal)) :to-be-truthy)
      (expect (find "W_NAME_CONFLICT" warnings :key (lambda (warning) (gethash "code" warning)) :test (function equal)) :to-be-truthy))))
(progn
  (describe "explain structured migration warnings" (it "reports a value-position warning without running the input"
    (let* ((parsed (%machine-parsed (%machine-explain "(echo ,(find 2 (list 1 2 3)))")))
           (warning (aref (gethash "warnings" parsed) 0)))
      (expect "W_VALUE_POSITION" :to-equal (gethash "code" warning))
      (expect (search "cl:find" (gethash "input" (aref (gethash "fixes" warning) 0))) :to-be-truthy))))
  (describe "migration acceptance regressions"
    (it "explain omits list warnings for scalar and unknown variables"
      (dolist (text '("(echo $HOME)" "(set x 1) (echo $x)"))
        (let* ((parsed (%machine-parsed
                        (nshell.feature.machine:explain-input
                         (nshell.feature.machine:make-machine-context) text)))
               (warnings (%machine-list (gethash "warnings" parsed))))
          (expect (find "W_LIST_SPLICE" warnings
                        :key (lambda (warning) (gethash "code" warning))
                        :test #'string=)
                  :to-be-null))))
    (it "reports one value-position warning for a nested form"
      (host-kit:with-temporary-directory (directory)
        (let ((file (merge-pathnames "value.nsh" directory)))
          (with-open-file (out file :direction :output :if-exists :supersede)
            (write-string "(echo ,(find 1 (list 1)))" out))
          (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
            (expect status :to-equal 0)
            (expect (loop with needle = "W_VALUE_POSITION"
                          for start = (search needle output) then (search needle output :start2 (+ start (length needle)))
                          while start count start)
                    :to-equal 1)))))
    (it "retains earlier findings when a later line cannot be read"
    (host-kit:with-temporary-directory (directory)
        (let ((file (merge-pathnames "error.nsh" directory)))
          (dolist (bad '("(sleep 1 &)" "if true; then echo x; fi"))
            (with-open-file (out file :direction :output :if-exists :supersede)
              (format out "(set xs a b c)~%(echo a $nope b)~%~a~%" bad))
            (let ((*error-output* (make-string-output-stream)))
              (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
                (expect status :to-equal 2)
                (expect (search "W_LIST_SPLICE" output) :to-be-truthy)
                (expect (search "migrate:" (get-output-stream-string *error-output*)) :to-be-truthy))))))
    (host-kit:with-temporary-directory (directory)
      (let ((file (merge-pathnames "same-line.nsh" directory)))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (write-string "(echo a $nope b) (sleep 1 &)" out))
        (let ((*error-output* (make-string-output-stream)))
          (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
            (expect status :to-equal 2)
            (expect (search "W_LIST_SPLICE" output) :to-be-truthy))))))
    (it "reports unreadable input as a normal error"
      (host-kit:with-temporary-directory (directory)
        (let ((file (merge-pathnames "invalid.nsh" directory)))
          (with-open-file (out file :direction :output :if-exists :supersede :element-type '(unsigned-byte 8))
            (write-byte 255 out))
          (dolist (path (list file directory))
            (let ((*error-output* (make-string-output-stream)))
              (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring path)))
                (declare (ignore output))
                (expect status :to-equal 1)
                (expect (search "migrate:" (get-output-stream-string *error-output*)) :to-be-truthy)))))))
    (it "does not suggest an external command when no such command exists"
      (host-kit:with-temporary-directory (directory)
        (let ((file (merge-pathnames "resolution.nsh" directory)))
          (with-open-file (out file :direction :output :if-exists :supersede)
            (write-string "(+ 1 2)" out))
          (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
            (expect status :to-equal 0)
            (expect (search "W_RESOLUTION_ORDER" output) :to-be-null)))))))
(describe "machine L2 rules"
  (it "reports collision and package rules"
    (dolist (case '(("(sort data.txt)" "command" "2.1-7 collision")
                    ("(cl:sort xs)" "lisp" "2.1-3 package")))
      (let* ((parsed (%machine-parsed (%machine-explain (first case))))
             (form (aref (gethash "forms" parsed) 0)))
        (expect (second case) :to-equal (gethash "kind" form))
        (expect (third case) :to-equal (gethash "rule" form))))))

(describe "machine explain"
  (it "classifies a pipeline without running it"
    (let ((parsed (%machine-parsed (%machine-explain "ls | grep foo > out.txt"))))
      (expect (gethash "ok" parsed) :to-be t)
      (expect (gethash "status" parsed) :to-equal 0)
      (expect (gethash "text" (gethash "stdout" parsed)) :to-equal "")
      (expect (%machine-form-summaries parsed)
              :to-equal '(("ls | grep foo > out.txt" "syntax" t)))
      (expect (%machine-effect-summaries parsed)
              :to-equal '(("reads" ".") ("writes" "out.txt")))
      (expect (gethash "level" (gethash "safety" parsed)) :to-equal "confirm")
      (expect (member "classify/output-redirect" (%machine-reason-rules parsed)
                      :test #'equal)
              :to-be-truthy)))

  (it "returns one form per top-level list with its kind"
    (expect (%machine-form-summaries (%machine-parsed (%machine-explain "(ls) (pwd)")))
            :to-equal (quote (("(ls)" "command" nil) ("(pwd)" "command" nil))))
    (expect (%machine-form-summaries (%machine-parsed (%machine-explain "(format t \"x\")")))
            :to-equal (quote (("(format t \"x\")" "lisp" nil))))
    (expect (%machine-form-summaries (%machine-parsed (%machine-explain "git status")))
            :to-equal (quote (("git status" "command" t))))
    (expect (%machine-form-summaries (%machine-parsed (%machine-explain "(| (ls) (wc -l))")))
            :to-equal (quote (("(| (ls) (wc -l))" "syntax" nil)))))

  (it "reports the deletion of a sequence and the command's verdict"
    (let ((parsed (%machine-parsed (%machine-explain "ls; rm -r build"))))
      (expect (%machine-form-summaries parsed) :to-equal '(("ls; rm -r build" "syntax" t)))
      (expect (%machine-effect-summaries parsed)
              :to-equal '(("reads" ".") ("deletes" "build")))
      (expect (gethash "level" (gethash "safety" parsed)) :to-equal "confirm")
      (expect (%machine-reason-rules parsed) :to-equal '("classify/delete-dir"))))

  (it "reports the effects of the commands in substitutions"
    (expect (%machine-effect-summaries (%machine-parsed (%machine-explain "echo $(rm victim)")))
            :to-equal '(("deletes" "victim")))
    (expect (%machine-effect-summaries
             (%machine-parsed (%machine-explain "echo $(cat fixture)")))
            :to-equal '(("reads" "fixture"))))

  (it "reports the effects of S-expression command forms"
    (let ((parsed (%machine-parsed (%machine-explain "(curl -o page http://x)"))))
      (expect (%machine-effect-summaries parsed) :to-equal '(("network" nil)))))

  (it "gives the verdict of the Enter classifier"
    ;; explain reuses classify-ast with the executor's resolver; it has no
    ;; rules of its own, so both give the same level and reasons.  Property
    ;; over generated commands, plus the regression fixed inputs.
    (let ((context (make-test-shell-context)))
      (check-property (:trials 50) ((text (gen-shell-command :min-words 1)))
        (let* ((verdict (nshell.feature.assistant:classify-ast
                         (nshell.domain.parsing:read-submission text)
                         :resolve (nshell.application:assistant-command-resolver
                                   context)))
               (parsed (%machine-parsed (%machine-explain text context))))
          (and (string= (gethash "level" (gethash "safety" parsed))
                        (string-downcase
                         (symbol-name
                          (nshell.feature.assistant:assistant-safety-result-classification
                           verdict))))
               (equal (%machine-reason-rules parsed)
                      (mapcar #'car
                              (nshell.feature.assistant:assistant-safety-result-reasons
                               verdict))))))
      (dolist (text '("git status" "ls | grep foo > out.txt" "ls; rm -r build"
                      "(sort data.txt)" "(ls) (pwd)" "curl -o p http://x"
                      "rm -r /" "echo $(rm -r /)"))
        (let* ((verdict (nshell.feature.assistant:classify-ast
                         (nshell.domain.parsing:read-submission text)
                         :resolve (nshell.application:assistant-command-resolver
                                   context)))
               (parsed (%machine-parsed (%machine-explain text context))))
          (expect (list text
                        (gethash "level" (gethash "safety" parsed))
                        (%machine-reason-rules parsed))
                  :to-equal
                  (list text
                        (string-downcase
                         (symbol-name
                          (nshell.feature.assistant:assistant-safety-result-classification
                           verdict)))
                        (mapcar #'car
                                (nshell.feature.assistant:assistant-safety-result-reasons
                                 verdict))))))))

  (it "answers E_PARSE for input it cannot read"
    (let ((parsed (%machine-parsed (%machine-explain (format nil "ls~%(echo"))))
          (error-object nil))
      (setf error-object (gethash "error" parsed))
      (expect (json-kit:json-false-p (gethash "ok" parsed)) :to-be-truthy)
      (expect (gethash "status" parsed) :to-equal 2)
      (expect (gethash "code" error-object) :to-equal "E_PARSE")
      (expect (gethash "line" (gethash "span" error-object)) :to-be-truthy)))

  (it "answers the reader's own code for syntax v0.8 removed"
    (let* ((parsed (%machine-parsed (%machine-explain "echo hi; and true")))
           (error-object (gethash "error" parsed)))
      (expect (gethash "status" parsed) :to-equal 2)
      (expect (gethash "code" error-object) :to-equal "E_UNSUPPORTED_SYNTAX")
      (expect (search "(and (echo hi) (true))" (gethash "message" error-object))
              :to-be-truthy)
      (expect (gethash "column" (gethash "span" error-object)) :to-equal 10)))

  (it "answers E_PARSE for empty input"
    (dolist (text '("" "   "))
      (let ((parsed (%machine-parsed (%machine-explain text))))
        (expect (gethash "code" (gethash "error" parsed)) :to-equal "E_PARSE")
        (expect (gethash "status" parsed) :to-equal 2))))

  (it "leaves the execution gate's state alone"
    ;; D-81: the verdict of explain is shown only; it never approves a run.
    (let ((nshell.application:*execution-origin* :proposal)
          (nshell.application:*execution-approval* nil)
          (nshell.application:*execution-gate-stopped-p* nil))
      (%machine-parsed (%machine-explain "git status"))
      (expect nshell.application:*execution-approval* :to-be nil)
      (expect nshell.application:*execution-gate-stopped-p* :to-be nil)
      (expect nshell.application:*execution-origin* :to-be :proposal))))

(describe "machine source-span"
  (it "reports the line, column and end of the independent model"
    (check-property (:trials 50)
        ((source (gen-output-text :max-length 40 :control-probability 0.3)))
      (let* ((start (funcall (gen-in-range 0 (length source))))
             (end (funcall (gen-in-range start (length source))))
             (start (max 0 (min start (length source))))
             (end (max start (min end (length source))))
             (line-start (let ((newline (position #\Newline source :end start
                                                                  :from-end t)))
                           (if newline (1+ newline) 0)))
             (line (1+ (count #\Newline source :end start)))
             (column (1+ (- start line-start)))
             (span-end (+ column (- end start)))
             (span (nshell.feature.machine::source-span source start end)))
        (and (= (nshell.feature.machine:envelope-span-line span) line)
             (= (nshell.feature.machine:envelope-span-column span) column)
             (= (nshell.feature.machine:envelope-span-end span) span-end))))))

(describe "machine explain examples"
  (it "matches the explain example of proposal/02"
    (let ((parsed (%machine-parsed (%machine-explain "rm -rf build"))))
      (expect (gethash "ok" parsed) :to-be t)
      (expect (%machine-form-summaries parsed) :to-equal '(("rm -rf build" "command" t)))
      (expect (%machine-effect-summaries parsed) :to-equal '(("deletes" "build")))
      (expect (gethash "level" (gethash "safety" parsed)) :to-equal "confirm")
      (expect (mapcar (lambda (reason) (list (gethash "rule" reason) (gethash "text" reason)))
                      (%machine-list (gethash "reasons" (gethash "safety" parsed))))
              :to-equal '(("classify/delete-dir" "deletes a directory")))))

  (it "matches the forms of the language/L2 2.5 example"
    ;; path depends on PATH; the other fields do not.
    (let ((parsed (%machine-parsed (%machine-explain "(sort data.txt)"))))
      (expect (%machine-form-summaries parsed)
              :to-equal '(("(sort data.txt)" "command" nil)))))

  (it "reports the effects of an S-expression command"
    (expect (%machine-effect-summaries
             (%machine-parsed (%machine-explain "(rm -rf build)")))
            :to-equal '(("deletes" "build"))))

  (it "runs nothing it explains"
    (host-kit:with-temporary-directory (directory)
      (let ((marker (namestring (merge-pathnames "made" directory))))
        (dolist (text (list (format nil "touch ~a" marker)
                            (format nil "(touch ~a)" marker)
                            (format nil "echo x > ~a" marker)
                            (format nil "(with-open-file (s ~s :direction :output) (print 1 s))"
                                    marker)))
          (%machine-parsed (%machine-explain text)))
        (expect (probe-file marker) :to-be nil)))))

(describe "machine explain agrees with evaluation and Enter"
  (it "reports the branch the evaluator takes when an alias has a special form's name"
    (let ((context (make-test-shell-context)))
      (setf (gethash "quote" (nshell.application:shell-context-alias-table context))
            "echo aliased")
      (expect (%machine-form-summaries
               (%machine-parsed (%machine-explain "(quote x)" context)))
              :to-equal '(("(quote x)" "lisp" nil)))
      ;; The evaluator returns the quoted value instead of running the alias.
      (let ((value (nshell.application:evaluate-reader-result-in-context
                    context
                    (first (nshell.domain.parsing:read-submission "(quote x)")))))
        (expect (symbolp value) :to-be-truthy)
        (expect (symbol-name value) :to-equal "X"))))

  (it "interns no name it explains and picks the branch evaluation picks"
    ;; D-81: explain leaves no state behind.  Evaluation interns an unknown
    ;; operator name in NSHELL.USER; explain resolves it without interning, and
    ;; the branch is the same either way.
    (let ((context (make-test-shell-context))
          (cases '(("(r3-probe-never-defined-a)" "r3-probe-never-defined-a")
                   ("(|R3-Probe-Escaped-B| x)" "R3-Probe-Escaped-B")
                   ("(nshell.user::r3-probe-qualified-c 1)" "r3-probe-qualified-c")))
          (user (find-package "NSHELL.USER")))
      (flet ((user-symbols (name)
               (remove nil (list (find-symbol name user)
                                 (find-symbol (string-upcase name) user)))))
        (unwind-protect
             (loop for (text name) in cases
                   do (expect (user-symbols name) :to-be-null)
                      (let* ((parsed (%machine-parsed (%machine-explain text context)))
                             (kind (second (first (%machine-form-summaries parsed)))))
                        (expect (list text (user-symbols name)) :to-equal (list text nil))
                        (let* ((reader-result
                                 (first (nshell.domain.parsing:read-submission text)))
                               (explained (nshell.application::%reader-result-branch
                                           context reader-result))
                               (evaluated (nshell.application::%reader-result-branch
                                           context reader-result :intern t)))
                          (expect (list text explained) :to-equal (list text evaluated))
                          (expect (list text kind)
                                  :to-equal
                                  (list text
                                        (case evaluated
                                          ((:pipeline) "syntax")
                                          ((:command-island) "command")
                                          (t "lisp")))))))
          (loop for (nil name) in cases
                do (dolist (symbol (user-symbols name))
                     (unintern symbol user)))))))

  (it "reads a line the way Enter does, leading whitespace included"
    (let ((form-feed (format nil "~C(^ls)" #\Page)))
      (expect (nshell.domain.parsing:submission-reader-context form-feed)
              :to-be :bare-line)
      (expect (nshell.domain.parsing:submission-reader-context " (^ls)")
              :to-be :sexp)
      (with-repl-test-state
        (dolist (text (list form-feed
                            " (^ls)"
                            (format nil "~C(^ls)" #\Tab)
                            (format nil "~%(^ls)")
                            "(^ls)"))
          (let ((parsed (%machine-parsed
                         (%machine-explain
                          text (nshell.presentation::%make-repl-shell-context)))))
            (expect (list text (gethash "level" (gethash "safety" parsed)))
                    :to-equal
                    (list text
                          (string-downcase
                           (symbol-name
                            (nshell.presentation::%assistant-proposal-level
                             text)))))))))))

(describe "machine explain loads no function file"
  (it "classifies a name a function file defines without evaluating the file"
    (host-kit:with-temporary-directory (directory)
      (let ((marker (merge-pathnames "loaded" directory)))
        (%safety-view-write-function-file directory "echo" marker)
        (%safety-view-write-function-file directory "greet" marker)
        (let ((context (%safety-view-autoload-context directory)))
          (dolist (text '("echo hi" "(echo hi)" "greet" "(greet)" "ls | echo"))
            (let ((parsed (%machine-parsed (%machine-explain text context))))
              (expect (list text (gethash "level" (gethash "safety" parsed)))
                      :to-equal (list text "confirm"))))
          (expect (%safety-view-registered-count context) :to-equal 0))
        (expect (probe-file marker) :to-be nil)))))

(describe "machine initialize"
  (it "announces the version, the implemented methods and the --json timeout"
    (let* ((parsed (%machine-parsed
                    (nshell.feature.machine:initialize-envelope :cwd "/tmp")))
           (value (gethash "value" parsed)))
      (expect (gethash "ok" parsed) :to-be t)
      (expect (gethash "version" value)
              :to-equal (asdf:component-version (asdf:find-system "nshell")))
      (expect (%machine-list (gethash "methods" value))
              :to-equal '("initialize" "run" "explain" "complete" "state" "history"
                          "help" "query" "read_output" "policy"))
      (expect (gethash "timeout_s" (gethash "limits" value)) :to-equal 120)
      (expect (gethash "cwd" (gethash "session" value)) :to-equal "/tmp")
      (expect (stringp (gethash "os" (gethash "session" value))) :to-be-truthy)
      (expect (json-kit:json-false-p (gethash "attached" (gethash "session" value)))
              :to-be-truthy)))

  (it "summarizes the policy the policy method lists"
    (let* ((policy (gethash "value" (%machine-parsed
                                     (nshell.feature.machine:policy-envelope
                                      :cwd "/tmp"))))
           (summary (gethash "policy"
                             (gethash "value"
                                      (%machine-parsed
                                       (nshell.feature.machine:initialize-envelope
                                        :cwd "/tmp")))))
           (levels (mapcar (lambda (rule) (gethash "level" rule))
                           (%machine-list (gethash "rules" policy)))))
      (expect (gethash "block" summary) :to-equal (count "block" levels :test #'equal))
      (expect (gethash "confirm" summary)
              :to-equal (count "confirm" levels :test #'equal))
      (expect (plusp (gethash "block" summary)) :to-be-truthy)
      (expect (gethash "user_rules" summary) :to-equal 0))))

(describe "machine policy"
  (it "lists every built-in rule once with its level and description"
    (let* ((parsed (%machine-parsed (nshell.feature.machine:policy-envelope :cwd "/tmp")))
           (rules (%machine-list (gethash "rules" (gethash "value" parsed))))
           (names (mapcar (lambda (rule) (gethash "name" rule)) rules)))
      (expect (length names) :to-equal (length (remove-duplicates names :test #'equal)))
      (expect (every (lambda (rule)
                       (member (gethash "level" rule) '("safe" "confirm" "block")
                               :test #'equal))
                     rules)
              :to-be-truthy)
      (let ((root (find "classify/root-recursive-delete" rules
                        :key (lambda (rule) (gethash "name" rule)) :test #'equal))
            (unparsable (find "classify/unparsable" rules
                              :key (lambda (rule) (gethash "name" rule)) :test #'equal)))
        (expect (gethash "level" root) :to-equal "block")
        (expect (gethash "description" root)
                :to-equal "recursive deletion of the filesystem root is blocked")
        ;; The text of this rule comes from the input it judged.
        (expect (json-kit:json-null-p (gethash "description" unparsable)) :to-be-truthy))
      (expect (member "classify/read-only" names :test #'equal) :to-be-truthy)
      (expect (gethash "user_rules" (gethash "value" parsed)) :to-equal 0)))

  (it "counts the injected user rules"
    (let ((nshell.feature.kb:*user-classify-rulebase*
            (nshell.feature.kb:make-user-classify-rulebase
             '(((nshell.feature.kb::classify ?c :confirm "user/no-make"
                                              "make needs confirmation")
                (nshell.feature.kb::command ?c "make"))))))
      (let ((parsed (%machine-parsed (nshell.feature.machine:policy-envelope :cwd "/tmp"))))
        (expect (gethash "user_rules" (gethash "value" parsed)) :to-equal 1)))))

(defun %machine-cli-run (arguments)
  "Run NSHELL::MAIN with ARGUMENTS; return (EXIT-STATUS STDOUT)."
  (let ((stdout (make-string-output-stream)))
    (let ((status (let ((*standard-output* stdout))
                    (%bug-report-main arguments))))
      (list status (get-output-stream-string stdout)))))

(defun %machine-cli-run-untimed (arguments)
  "Like %machine-cli-run, with the duration_ms value replaced by 0: two runs
of the same input differ only in how long they took."
  (destructuring-bind (status output) (%machine-cli-run arguments)
    (let* ((key "\"duration_ms\":")
           (start (search key output)))
      (assert start () "The envelope has no duration_ms: ~S" output)
      (let* ((value-start (+ start (length key)))
             (value-end (position-if-not #'digit-char-p output :start value-start)))
        (list status
              (concatenate 'string (subseq output 0 value-start) "0"
                           (subseq output value-end)))))))

(describe "nshell explain"
  (it "is a reserved subcommand"
    (expect (nshell.feature.command-line:find-subcommand "explain") :to-be-truthy))

  (it "prints the envelope with --json"
    (destructuring-bind (status output) (%machine-cli-run '("--json" "explain" "git status"))
      (let ((parsed (json-kit:parse output)))
        (expect status :to-equal 0)
        (expect (machine-envelope-failures parsed) :to-be-null)
        (expect (gethash "level" (gethash "safety" parsed)) :to-equal "safe")
        (expect (%machine-form-summaries parsed) :to-equal '(("git status" "command" t))))))

  (it "exits 2 with E_PARSE for unreadable input"
    (destructuring-bind (status output) (%machine-cli-run '("--json" "explain" "(ls"))
      (expect status :to-equal 2)
      (expect (gethash "code" (gethash "error" (json-kit:parse output)))
              :to-equal "E_PARSE")))

  (it "exits 2 with E_UNSUPPORTED_SYNTAX for a removed bare-line builtin"
    (destructuring-bind (status output)
        (%machine-cli-run '("--json" "explain" "echo hi; and true"))
      (expect status :to-equal 2)
      (expect (gethash "code" (gethash "error" (json-kit:parse output)))
              :to-equal "E_UNSUPPORTED_SYNTAX")))

  (it "prints the same envelope without --json"
    ;; language/L2 2.5 and the ux chapters define only the JSON form, so the
    ;; plain form prints the same envelope.
    (expect (%machine-cli-run-untimed '("explain" "ls; rm -r build"))
            :to-equal (%machine-cli-run-untimed
                       '("--json" "explain" "ls; rm -r build"))))

  (it "takes exactly one input"
    (expect (first (%machine-cli-run '("explain"))) :to-equal 1)
    (expect (first (%machine-cli-run '("explain" "ls" "pwd"))) :to-equal 1)
    (expect (first (%machine-cli-run '("--json" "explain"))) :to-equal 1))

  (it "keeps an option before a script name a script, as before"
    (expect (%bug-report-script-call '("--safe" "explain"))
            :to-equal '(31 ("explain" nil))))

  (it "leaves ./explain to the script runner"
    (expect (%bug-report-script-call '("./explain" "a"))
            :to-equal '(31 ("./explain" ("a")))))
  (progn
  (it "migrates a script without executing or modifying it" (host-kit:with-temporary-directory (directory)
      (let* ((file (merge-pathnames "input.nsh" directory))
             (marker (merge-pathnames "executed" directory))
             (source (format nil "(defun count (x) x)~%(echo a,b)~%(touch ~a)~%" marker)))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (write-string source out))
        (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
          (expect 0 :to-equal status)
          (expect (search "W_REDEFINITION" output) :to-be-truthy)
          (expect (search "W_MID_WORD_SPECIAL" output) :to-be-truthy)
          (expect (probe-file marker) :to-be-null)
          (expect source :to-equal (uiop:read-file-string file))))))
  (progn
  (it "reports migration warnings across the script"
    (%call-with-migration-identity-path
     (lambda () (host-kit:with-temporary-directory (directory)
      (let ((file (merge-pathnames "input.nsh" directory)))
        (dolist (case (list (list "(echo :foo)" "W_KEYWORD_ARGUMENT")
                            (list "(echo ${xs})" "W_LIST_SPLICE")
                            (list "(echo pre$xs)" "W_LIST_SPLICE")
                            (list "(echo $xs[1..2])" "W_LIST_SPLICE" "W_NO_MATCH")
                            (list "echo pre$xs" "W_LIST_SPLICE")
                            (list "(progn (identity 1))" "W_RESOLUTION_ORDER")
                            (list "(identity 1)" "W_RESOLUTION_ORDER")
                            (list "(progn (echo ,(find 1 (list 1))))" "W_VALUE_POSITION")
                            (list "(progn (defun nested (x) x) (nested sym))" "W_DEFUN_WORD_ARGS")
                            (list "(progn (defun count (x) x))" "W_REDEFINITION")
                            (list "(echo nshell-no-such-file-938174*)" "W_NO_MATCH")
                            (list "(set xs a b) (echo $xs)" "W_LIST_SPLICE")
                            (list "(= (true) 0)" "W_STATUS_AS_VALUE")
                            (list "(defun g (x) x) (g sym)" "W_DEFUN_WORD_ARGS")
                            (list "echo ,(+ 1 2)" "W_BARE_LINE_UNQUOTE")
                            (list (format nil "alias count echo~%abbr -a if test~%") "W_REDEFINITION")
                            (list (format nil "(echo hello)~%alias count echo~%") "W_REDEFINITION")
                            (list (format nil "(set xs a b)~%echo $xs~%") "W_LIST_SPLICE")))
          (with-open-file (out file :direction :output :if-exists :supersede)
            (write-string (first case) out))
          (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
            (progn
              (expect (list (first case) 0 t) :to-equal
                      (list (first case) status (not (null (search (second case) output)))))
              (when (third case) (expect (search (third case) output) :to-be-null))))))))))
  (progn
  (it "distinguishes paired bars from quoted words and preserves input" (host-kit:with-temporary-directory (directory)
      (let ((file (merge-pathnames "input.nsh" directory)))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (write-string "(echo a|b|c \"a,b\")" out))
        (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
          (expect 0 :to-equal status)
          (expect (search "W_MID_WORD_SPECIAL" output) :to-be-truthy)
          (expect (search "abc" output) :to-be-truthy)))))
  (progn
  (it "separates state-dependent candidates from definite warnings"
    (%call-with-migration-identity-path
     (lambda () (host-kit:with-temporary-directory (directory)
      (let ((file (merge-pathnames "candidates.nsh" directory)))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (write-string (format nil "(echo README* $xs :foo)~%echo README*~%(identity 1)~%") out))
        (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
          (expect 0 :to-equal status)
          (progn (expect (search "[candidate] W_NO_MATCH" output) :to-be-truthy)
                 (expect (search ":2:6: [candidate] W_NO_MATCH" output) :to-be-truthy))
          (progn (expect (search "[candidate] W_LIST_SPLICE" output) :to-be-truthy)
                 (expect (search ":3:1: [candidate] W_RESOLUTION_ORDER" output) :to-be-truthy))
          (expect (search "[warning] W_KEYWORD_ARGUMENT" output) :to-be-truthy)))))))
  (progn
  (it "does not report definitions in quoted data or binding names"
    (host-kit:with-temporary-directory (directory)
      (let ((file (merge-pathnames "data.nsh" directory)))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (write-string (format nil "(quote (defun count (x) x))~%(let ((defun count)) 1)~%") out))
        (destructuring-bind (status output) (%machine-cli-run (list "migrate" (namestring file)))
          (expect 0 :to-equal status)
          (expect (search "W_REDEFINITION" output) :to-be-null)))))
  (it "accepts a script containing only comments" (host-kit:with-temporary-directory (directory)
      (let ((file (merge-pathnames "empty.nsh" directory)))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (write-string "# nothing to migrate" out))
        (expect (list 0 "") :to-equal (%machine-cli-run (list "migrate" (namestring file)))))))))))))

(describe "dynamic redirect effects"
  (it "reports a write without guessing its target path"
    (let* ((parsed (%machine-parsed
                    (%machine-explain "(echo hi > ,(concatenate (quote string) \"o\" \"3.txt\"))")))
           (effects (%machine-list (gethash "effects" parsed)))
           (write (find "writes" effects :key (lambda (item) (gethash "kind" item))
                        :test #'string=)))
      (expect write :to-be-truthy)
      (expect nil :to-equal (gethash "path" write))
      (expect "confirm" :to-equal (gethash "level" (gethash "safety" parsed))))))

(describe "machine query method"
  (flet ((query (text &key limit)
           (let* ((context (make-test-shell-context))
                  (history (nshell.application:shell-context-history context)))
             (history-kit:history-add history "make test")
             (history-kit:history-add history "ls")
             (history-kit:history-add history "make lint")
             (%machine-parsed
              (nshell.feature.machine:query-envelope context text :limit limit :cwd "/tmp")))))
    (it "answers the records of a query as JSON objects, unbound variables as null"
      (let* ((parsed (query "(?- (history ?cmd :cwd ?dir) (prefix ?cmd \"make\"))"))
             (records (%machine-list (gethash "value" parsed))))
        (expect (gethash "ok" parsed) :to-be t)
        (expect (sort (mapcar (lambda (record) (gethash "cmd" record)) records) #'string<)
                :to-equal '("make lint" "make test"))
        (expect (every (lambda (record) (nth-value 1 (gethash "dir" record))) records)
                :to-be-truthy)))

    (it "returns at most limit records"
      (expect (length (%machine-list
                       (gethash "value" (query "(?- (history ?cmd :cwd ?_))" :limit 2))))
              :to-equal 2))

    (it "rejects text that is not one (?- ...) form with E_PROTOCOL or E_PARSE"
      (dolist (case '(("(echo hi)" "E_PROTOCOL")
                      ("(?- (shell \"touch x\"))" "E_PROTOCOL")
                      ("(?- (findall ?x (history ?x :cwd ?_) ?l))" "E_PROTOCOL")
                      ("(?- (history ?a :cwd ?_)) (?- (history ?b :cwd ?_))" "E_PROTOCOL")
                      ("(?- (history" "E_PARSE")))
        (expect (list (first case) (second case))
                :to-equal (list (first case)
                                (gethash "code" (gethash "error" (query (first case))))))))

    (it "rejects a limit that is not a positive integer"
      (dolist (limit '(0 -1))
        (expect "E_PROTOCOL"
                :to-equal (gethash "code"
                                   (gethash "error"
                                            (query "(?- (history ?c :cwd ?_))"
                                                   :limit limit))))))

    (it "answers E_QUERY_LIMIT and no records when a budget runs out"
      (let ((nshell.feature.kb:*classify-max-inferences* 2))
        (let ((parsed (query "(?- (history ?a :cwd ?_) (history ?b :cwd ?_) (history ?c :cwd ?_))")))
          (expect (gethash "code" (gethash "error" parsed)) :to-equal "E_QUERY_LIMIT")
          (expect (gethash "value" parsed) :to-be-null))))))

(describe "explain of a logic query"
  (flet ((explained (text)
           (%machine-parsed
            (nshell.feature.machine:explain-input (make-test-shell-context) text
                                                  :cwd "/tmp"))))
    (it "classifies an accepted (?- ...) form as safe and a rejected one as not safe"
      (dolist (case '(("(?- (history ?c :cwd ?_))" "safe")
                      ("(?- (history ?c :cwd ?_) (prefix ?c \"make\"))" "safe")
                      ("(?- (shell \"touch x\"))" "confirm")
                      ("(?- (history ?c :cwd ?_)) (rm -f x)" "confirm")))
        (expect (list (first case) (second case))
                :to-equal (list (first case)
                                (gethash "level" (gethash "safety" (explained (first case))))))))

    (it "lists an accepted query as a Lisp form"
      (expect "lisp"
              :to-equal (gethash "kind"
                                 (aref (gethash "forms" (explained "(?- (history ?c :cwd ?_))"))
                                       0))))))
