(in-package #:nshell/test)

;;; The sh language of machine runs, prior approval at launch, and the limits a
;;; caller sets on what it reads.

(defun %sh-session (preapproved-p &rest runs)
  "Send RUNS, JSON parameter texts of run, to one server and return their envelopes."
  (let ((output (make-string-output-stream))
        (original (sb-posix:getcwd)))
    (with-input-from-string
        (input (format nil "~{~A~%~}"
                       (loop for params in runs
                             for id from 1
                             collect (%serve-request id "run" params))))
      (unwind-protect
           (nshell.feature.machine:run-serve-server :input input :output output
                                                    :preapproved-p preapproved-p)
        (sb-posix:chdir original)))
    (with-input-from-string (stream (get-output-stream-string output))
      (loop for line = (read-line stream nil nil)
            while line
            collect (let ((message (json-kit:parse line)))
                      (or (gethash "result" message) message))))))

(defun %sh-run-params (input &optional (more ""))
  (format nil "{\"input\":~A,\"lang\":\"sh\"~A}" (%serve-json input) more))

(describe "sh constructs in nshell input"
  (it "names what sh reads differently"
    (dolist (input '("set -e; ls" "set -euo pipefail" "echo -n x" "echo -e 'a'"
                     "trap 'x' EXIT" "echo `date`" "echo ${X:-d}" "{ echo a; }"
                     "echo ${HOME}" "echo \"$#\"" "echo $1" "echo $$" "(cd /); ls"
                     "(cd /);ls" "(cd /) ; ls" "(defvar *x* 1) ;; note (
(echo a); ls"
                     "printf -v x a" "echo $-" "[[ a = a ]] && ls" "ls; local x=1" "shift"
                     "set -e -o pipefail" "set -e -u" "set -x -e" "set -e # note" "set -e 2>/dev/null"
                     "set -o pipefail -e" "export A=1 B=2" "export A=\"x y\" B=$(date)" "x=1 y=2; echo $x"
                     "echo \"$(basename \"$PWD\")\"" "echo $RANDOM" "umask 022" "(cd a; ls)" "(cd a; ls
)" "(echo a) | cat" "(echo a) && ls" "(sleep 1) &"))
      (expect (nshell.feature.machine::sh-only-construct input) :to-be-truthy)))

  (it "leaves alone what both languages read alike"
    (dolist (input '("echo hi" "echo '`x`'" "set -e NAME" "echo $HOME" "echo '$1 $#'" "echo a # `b`"
                     "(echo \"`x`\")" "echo $((1 + 2))" "grep -e x f" "(echo a) ;; comment" "(list 1 ; one )
 2)" "; (a); b"
                     "(echo a);" "echo $argv" "echo [[ local" "[ a = a ]" "set -o pipefail; ls" "set -x NAME v"
                     "export A=1" "A=1 B=2 env" "x=1; y=2" "echo $RANDOMLY" "echo \"$(pwd)\" \"a\""
                     "echo $(basename \"a\")" "(let ((x 1)); bind
 x)"))
      (expect (nshell.feature.machine::sh-only-construct input) :to-be-null)))

  (it "refuses them before running anything and names the sh language"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (let ((envelope (json-command "echo before; set -e; echo after")))
        (expect (json-at envelope "error" "code") :to-equal "E_UNSUPPORTED_SYNTAX")
        (expect (json-at envelope "stdout" "text") :to-equal "")
        (expect (json-at envelope "error" "fixes" 0 "lang") :to-equal "sh")
        (expect (json-at envelope "error" "fixes" 0 "input")
                :to-equal "echo before; set -e; echo after"))))

  (it "runs a command the session defines under such a name"
    (expect (nshell.feature.machine::sh-only-construct
             "shift 1" (lambda (word) (string= word "shift")))
            :to-be-null)))

(describe "sh runs"
  (it "keeps a directory whose name has wildcard characters"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (host-kit:with-temporary-directory (parent)
        (let ((name (format nil "~A/[id]*" (string-right-trim "/" (sb-ext:native-namestring (truename parent))))))
          (sb-posix:mkdir (sb-ext:parse-native-namestring name) #o700)
          (unwind-protect
               (destructuring-bind (first second)
                   (%sh-session t (%sh-run-params (format nil "cd '~A'" name))
                                (%sh-run-params "pwd"))
                 (expect (json-at first "state" "cwd") :to-equal name)
                 (expect (json-at second "stdout" "text") :to-equal (format nil "~A~%" name)))
            (sb-posix:rmdir (sb-ext:parse-native-namestring name)))))))

  (it "still refuses a blocked command inside approved input"
    ;; A stub verdict, so the test holds no command that would do harm.
    (with-json-cache-home (root)
      (declare (ignorable root))
      (let ((original (symbol-function 'nshell.feature.assistant:classify-ast)))
        (with-temporary-functions
            (('nshell.feature.assistant:classify-ast
              (lambda (node &rest keys)
                (if (and (nshell.domain.parsing:command-node-p node)
                         (equal (nshell.domain.parsing:command-node-command node)
                                "printf"))
                    (nshell.feature.assistant::make-assistant-safety-result
                     :classification :block :reason "stub")
                    (apply original node keys)))))
          (dolist (input '("echo $(printf ran)" "command printf ran"))
            (destructuring-bind (envelope)
                (%sh-session t (format nil "{\"input\":~A}" (%serve-json input)))
              (expect (json-at envelope "error" "code") :to-equal "E_BLOCKED_BY_POLICY")
              (expect (search "ran" (json-at envelope "stdout" "text")) :to-be-null)))))))

  (it "keeps the output of a run that deletes its own directory"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (host-kit:with-temporary-directory (parent)
        (let ((name (string-right-trim "/" (sb-ext:native-namestring (truename parent)))))
          (destructuring-bind (first second third)
              (%sh-session t
                           (%sh-run-params (format nil "mkdir ~A/a ~A/b; cd ~A/a" name name name))
                           (%sh-run-params "echo kept; rmdir \"$PWD\"")
                           "{\"input\":\"pwd\"}")
            (expect (json-at first "status") :to-equal 0)
            (expect (json-at second "stdout" "text") :to-equal (format nil "kept~%"))
            (expect (json-at second "state" "cwd") :to-equal name)
            (expect (json-at third "stdout" "text") :to-equal (format nil "~A~%" name)))))))

  (it "covers the substitutions of approved input"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (destructuring-bind (envelope)
          (%sh-session t "{\"input\":\"echo $(sh -c 'echo b')\"}")
        (expect (json-at envelope "status") :to-equal 0)
        (expect (json-at envelope "stdout" "text") :to-equal (format nil "b~%")))))

  (it "carries the directory and exported variables into both languages"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (destructuring-bind (first second third)
          (%sh-session t
                       (%sh-run-params "cd / && export NSHELL_T='a b'; LOCAL=1; for i in 1 2; do echo $i; done")
                       (%sh-run-params "pwd; echo \"$NSHELL_T|$LOCAL\"")
                       "{\"input\":\"printenv NSHELL_T\"}")
        (expect (json-at first "stdout" "text") :to-equal (format nil "1~%2~%"))
        (expect (json-at first "state" "cwd") :to-equal "/")
        (expect (json-at second "stdout" "text") :to-equal (format nil "/~%a b|~%"))
        (expect (json-at third "stdout" "text") :to-equal (format nil "a b~%")))))

  (it "passes the script's status through and keeps its directory"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (destructuring-bind (envelope)
          (%sh-session t (%sh-run-params "cd /; echo out; echo err >&2; exit 7"))
        (expect (json-at envelope "status") :to-equal 7)
        (expect (json-at envelope "stderr" "text") :to-equal (format nil "err~%"))
        (expect (json-at envelope "state" "cwd") :to-equal "/"))))

  (it "keeps the session as it was when the deadline stops the script"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (host-kit:with-temporary-directory (directory)
        (let ((path (string-right-trim "/" (sb-ext:native-namestring (truename directory)))))
          (destructuring-bind (start stopped after)
              (%sh-session t
                           (%sh-run-params (format nil "cd '~A'" path))
                           (%sh-run-params "cd /; export NSHELL_T2=1; while :; do sleep 0.1; done"
                                           ",\"timeout\":1")
                           (%sh-run-params "echo \"[$NSHELL_T2]$PWD\""))
            (expect (json-at start "state" "cwd") :to-equal path)
            (expect (json-at stopped "error" "code") :to-equal "E_TIMEOUT")
            (expect (json-at after "status") :to-equal 0)
            (expect (json-at after "stdout" "text") :to-equal (format nil "[]~A~%" path)))))))

  (it "keeps exports and warns when env cannot run"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (with-temporary-functions
          (('nshell.feature.machine::sh-env-program (lambda () "/nonexistent/nshell-env")))
        (destructuring-bind (set-value lost after)
            (%sh-session t "{\"input\":\"export NSHELL_T=kept\"}"
                         (%sh-run-params "export NSHELL_T=changed")
                         "{\"input\":\"printenv NSHELL_T\"}")
          (expect (json-at set-value "status") :to-equal 0)
          (expect (json-at lost "warnings" 0 "code") :to-equal "W_SESSION_STATE")
          (expect (json-at after "status") :to-equal 0)
          (expect (json-at after "stdout" "text") :to-equal (format nil "kept~%"))))))

  (it "warns when the script's state could not be kept"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (dolist (script '("trap 'echo bye' EXIT; cd /" "exec true" "cd \"$(dirname \"$0\")\""))
        (destructuring-bind (lost after)
            (%sh-session t (%sh-run-params script) (%sh-run-params "pwd"))
          (expect (json-at lost "status") :to-equal 0)
          (expect (json-at lost "warnings" 0 "code") :to-equal "W_SESSION_STATE")
          (expect (json-at lost "state" "cwd")
                  :to-equal (string-right-trim '(#\Newline) (json-at after "stdout" "text")))))))

  (it "keeps values that are not UTF-8, and scripts that define printf"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (destructuring-bind (set-value read-value)
          (%sh-session t
                       (%sh-run-params "printf() { echo no; }; pwd() { echo no; }; export NSHELL_B=$'a\\xffb'")
                       (%sh-run-params "command printf %s \"$NSHELL_B\" | od -An -tx1 | tr -d ' \\n'"))
        (expect (json-at set-value "warnings") :to-be-null)
        (expect (json-at read-value "stdout" "text") :to-equal "61ff62"))))

  (it "goes on after the working directory was deleted"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (destructuring-bind (gone after)
          (%sh-session t
                       (%sh-run-params "d=$(mktemp -d); cd \"$d\"; rmdir \"$d\"")
                       (%sh-run-params "echo ok"))
        (declare (ignore gone))
        (expect (json-at after "stdout" "text") :to-equal (format nil "ok~%")))))

  (it "keeps the exit status of a program that writes binary output"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (let ((envelope (first (%sh-session t (%sh-run-params "printf '\\377\\376ab'; exit 4")))))
        (expect (json-at envelope "status") :to-equal 4)
        (expect (search "ab" (json-at envelope "stdout" "text")) :to-be-truthy))))

  (it "asks for approval unless the launch gave it"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (dolist (params (list (%sh-run-params "echo hi")
                            (%sh-run-params "echo hi" ",\"approve\":\"confirm\"")
                            "{\"input\":\"true\"}"))
        (let ((asked (first (%sh-session nil params)))
              (approved (first (%sh-session t params))))
          (expect (json-at asked "error" "code") :to-equal "E_NEEDS_APPROVAL")
          (expect (search "--approve confirm" (json-at asked "error" "message"))
                  :to-be-truthy)
          (expect (json-at approved "status") :to-equal 0)))))

  (it "never runs a blocked verdict, approved at launch or not"
    ;; A stub verdict, so the test holds no command that would do harm.
    (with-json-cache-home (root)
      (declare (ignorable root))
      (with-temporary-functions
          (('nshell.feature.machine::classify-sh-input
            (lambda (input) (declare (ignore input))
              (list :block (cons "classify/root-recursive-delete" "blocked")))))
        (dolist (preapproved-p '(nil t))
          (let ((envelope (first (%sh-session preapproved-p (%sh-run-params "echo ran")))))
            (expect (json-at envelope "error" "code") :to-equal "E_BLOCKED_BY_POLICY")
            (expect (json-at envelope "stdout" "text") :to-equal ""))))))

  (it "never calls an sh script safe"
    (dolist (input '("ls" "echo hi" "cat x"))
      (expect (first (nshell.feature.machine::classify-sh-input input)) :to-equal :confirm)))

  (it "leaves no script behind"
    (host-kit:with-temporary-directory (directory)
      (with-safe-test-process-environment (("TMPDIR" (namestring directory)))
        (with-json-cache-home (root)
          (declare (ignorable root))
          (%sh-session t (%sh-run-params "echo hi") (%sh-run-params "exec true"))
          (expect (directory (merge-pathnames "nshell-sh-*/" directory)) :to-be-null))))))

(describe "limits on what a run shows"
  (it "shows the last lines and keeps the rest readable"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (destructuring-bind (envelope)
          (%sh-session t "{\"input\":\"seq 1 100\",\"tail_lines\":2}")
        (expect (json-at envelope "stdout" "text")
                :to-equal (format nil "… 98 lines omitted …~%99~%100~%"))
        (expect (json-at envelope "stdout" "truncated") :to-equal t)
        (expect (json-at envelope "stdout" "lines") :to-equal 100)
        (expect (probe-file (json-at envelope "stdout" "path")) :to-be-truthy))))

  (it "rejects values outside the limits"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (dolist (more '("\"tail_lines\":0" "\"tail_lines\":\"2\"" "\"max_output_bytes\":0"
                      "\"max_output_bytes\":1048577" "\"lang\":\"zsh\""))
        (let ((message (first (%sh-session t (format nil "{\"input\":\"echo hi\",~A}" more)))))
          (expect (json-at message "error" "code") :to-equal "E_PROTOCOL"))))))
