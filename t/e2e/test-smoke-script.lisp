(in-package #:nshell/test)

(describe "e2e-tests"
  (it "e2e-run-script-file-executes-multiline-blocks"
    "Running a script file executes multiline blocks and exposes $argv."
    (with-temporary-output-file (path :prefix "nshell-script")
      (with-open-file (out path :direction :output :if-exists :supersede
                                :if-does-not-exist :create)
        (write-string
         (format nil "(define-shell-function show (name)~%  (echo hi $name))~%(dotimes (i 2)~%  (progn~%    (set n (1+ i))~%    (echo n=$n)))~%(show $argv[1])~%")
         out))
      (let ((output (capture-standard-output
                      (nshell.presentation:run-repl-script path (list "World")))))
        (expect (search "n=1" output) :to-be-truthy)
        (expect (search "n=2" output) :to-be-truthy)
        (expect (search "hi World" output) :to-be-truthy))))

  (it "e2e-main-script-executes-multiline-blocks"
    "The public script entry point executes multiline blocks and exposes $argv."
    (with-temporary-output-file (path :prefix "nshell-main-script")
      (with-open-file (out path :direction :output :if-exists :supersede
                                :if-does-not-exist :create)
        (write-string
         (format nil "(define-shell-function show (name)~%  (echo hi $name))~%(dotimes (i 2)~%  (progn~%    (set n (1+ i))~%    (echo n=$n)))~%(show $argv[1])~%")
         out))
      (%assert-nshell-main-result (list path "World")
                                  (list "n=1" "n=2" "hi World")
                                  0)))
  (it "e2e-main-script-ai-status-is-disabled"
    (with-temporary-output-file (path :prefix "nshell-ai-status")
      (with-open-file (out path :direction :output :if-exists :supersede
                                :if-does-not-exist :create)
        (write-line "ai status" out))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect (string= stdout (format nil "AI is disabled in non-interactive sessions~%"))
                :to-be-truthy)
        (expect 0 :to-equal exit-code))))

  (it "e2e-main-script-preserves-flag-like-argv"
    "Script arguments that look like top-level flags are passed through as $argv."
    (with-temporary-output-file (path :prefix "nshell-script-argv")
      (with-open-file (out path :direction :output :if-exists :supersede
                                :if-does-not-exist :create)
        (write-string "echo arg=$argv[1]\n" out))
      (%assert-nshell-main-result (list path "--help")
                                  "arg=--help"
                                  0)
      (%assert-nshell-main-result (list path "--version")
                                  "arg=--version"
                                  0)))

  (it "e2e-main-script-stops-after-parse-error"
    "Script execution must not run later forms after a parse error."
    (with-temporary-output-file (path :prefix "nshell-script-parse-error")
      (with-open-file (out path :direction :output :if-exists :supersede
                                :if-does-not-exist :create)
        (write-string (format nil "(echo bad~%(echo should-not-run)~%") out))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main (list path))
        (expect 2 :to-equal exit-code)
        (expect "" :to-equal stdout)
        (expect (format nil "✗ Unterminated list.  E_PARSE~%  ~a:1:1~%  (echo bad~%  ^^^^^^^^^~%" path)
                :to-equal stderr))))

  (it "e2e-main-shell-command-delegates-with-argv-and-login-config"
    "The entry point delegates -c to /bin/sh and -ilc hands off config exports."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main
         (list "-c"
               "printf \"<%s>\\n\" \"$0\" \"$1\" \"$2\" \"$3\"; exit 37"
               "arg zero" "" "space arg" "--"))
      (expect (format nil "<arg zero>~%<>~%<space arg>~%<-->~%")
              :to-equal stdout)
      (expect "" :to-equal stderr)
      (expect 37 :to-equal exit-code))
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main (list "-c" ""))
      (expect "" :to-equal stdout)
      (expect "" :to-equal stderr)
      (expect 0 :to-equal exit-code))
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main (list "-c" "cat")
                          :input (format nil "shell-stdin~%"))
      (expect (format nil "shell-stdin~%") :to-equal stdout)
      (expect "" :to-equal stderr)
      (expect 0 :to-equal exit-code))
    (with-temporary-output-file (config-path :prefix "nshell-login-config")
      (with-open-file (stream config-path :direction :output
                                          :if-exists :supersede
                                          :if-does-not-exist :create)
        (write-line "echo config-output" stream)
        (write-line "set -x NSHELL_R04_CONFIG_SETTING from-config" stream))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main
           (list "--config" config-path "-ilc" "env"))
        (expect 0 :to-equal exit-code)
        (expect (search "NSHELL_R04_CONFIG_SETTING=from-config" stdout)
                :to-be-truthy)
        (expect (search "config-output" stdout) :to-be-falsy)
        (expect "" :to-equal stderr))))

  (it "e2e-main-agent-rejects-noninteractive-execution"
    "The --command path rejects agent before any interactive model boundary can start."
    (%assert-nshell-main-result '("--command" "agent run tests")
                                "agent: interactive terminal required"
                                2))

  (it "e2e-main-command-exposes-trailing-argv"
    "Arguments after --command are exposed as $argv."
    (%assert-nshell-main-result '("--command" "echo first=$argv[1]; echo second=$argv[2]; echo all=$argv"
                                  "alpha" "beta")
                                   (list "first=alpha"
                                         "second=beta"
                                         "all=alpha all=beta")
                                   0))

  (it "e2e-main-long-command-exposes-trailing-argv"
    "Command-mode arguments after --command are exposed as $argv."
    (%assert-nshell-main-result '("--command" "echo arg=$argv[1]" "--flag-like")
                                "arg=--flag-like"
                                0))

  (it "e2e-main-command-supports-inline-function-definition"
    "The --command path supports source-reader function definitions."
    (%assert-nshell-main-result '("--command" "(progn (defun greet (name) (echo hi $name)) (greet \"World\"))")
                                "hi World"
                                0))

  (it "e2e-main-command-supports-inline-function-definition-after-prefix-command"
    "The --command path executes a prefix command before a same-line function block."
    (%assert-nshell-main-result '("--command" "(progn (echo hi) (defun f () (echo hi)) (f))")
                                (format nil "hi~%hi")
                                0))

  (it "e2e-main-command-supports-inline-control-flow"
    "The --command path supports inline source-reader control-flow forms."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main
         (list "--command"
               "(progn (dotimes (i 2) (progn (set n (1+ i)) (echo n=$n))) (if t (echo conditional)) (case 1 ((1) (echo switched))) (progn (echo grouped)) (if (= 1 2) (echo should-not-run)) (echo after-while))"))
      (expect 0 :to-equal exit-code)
      (expect (search "n=1" stdout) :to-be-truthy)
      (expect (search "n=2" stdout) :to-be-truthy)
      (expect (search "conditional" stdout) :to-be-truthy)
      (expect (search "switched" stdout) :to-be-truthy)
      (expect (search "grouped" stdout) :to-be-truthy)
      (expect (search "after-while" stdout) :to-be-truthy)
      (expect (search "should-not-run" stdout) :to-be-falsy)
      (expect "" :to-equal stderr)))

  (it "e2e-main-command-expands-command-substitutions"
    "The --command path expands POSIX-style and fish-style command substitutions."
    (%assert-nshell-main-result '("--command" "echo posix=$(echo hi); echo fish=(echo bye); echo \"dq=$(echo quoted)\"")
                                '("posix=hi" "fish=bye" "dq=quoted")
                                0))

  (it "e2e-main-command-rejects-an-s-expression-command-head-before-running-anything"
    "A parenthesised command name after a bare-line command is E_PARSE at parse time, so the earlier command does not run."
    (let ((stdout (%assert-nshell-main-result
                   '("--command" "echo a; (echo b)")
                   nil
                   2
                   :expected-error '("E_PARSE"
                                     "A bare-line command name cannot be an S-expression"
                                     "use (echo a) (echo b)."))))
      (expect "" :to-equal stdout)))

  (it "e2e-main-command-substitution-preserves-lisp-values"
    (let ((stdout (%assert-nshell-main-result '("--command" "echo $( (+ 1 2) )")
                                              (format nil "3~%")
                                              0)))
      (expect (format nil "3~%") :to-equal stdout)))

  (it "e2e-main-command-substitution-omits-definition-values"
    (let ((stdout (%assert-nshell-main-result
                   '("--command" "echo \"[$( (defun f () 1) )]\"")
                   nil
                   0)))
      (expect (format nil "[]~%") :to-equal stdout)))

  (it "e2e-main-command-and-stdin-do-not-print-lisp-values"
    (expect "" :to-equal (%assert-nshell-main-result '("--command" "(+ 1 2)") nil 0))
    (expect "" :to-equal (%assert-nshell-main-result
                          nil nil 0 :input (format nil "(+ 1 2)~%"))))

  (it "e2e-main-command-merges-stderr-with-pipe-and-ampersand"
    "The public --command path supports |& by feeding the left stage's stderr downstream."
    (%assert-nshell-main-result
     '("--command" "sh -c 'printf out; printf err >&2' |& cat")
     "outerr"
     0))

  (it "e2e-main-command-applies-pipefail"
    "The public --command path returns an earlier non-zero pipeline status when pipefail is enabled."
    (%assert-nshell-main-result
     '("--command" "(progn (set -o pipefail) (| (sh -c \"exit 7\") (sh -c \"exit 0\")))")
     nil
     7))

  (it "e2e-main-command-expands-process-substitution"
    "The --command path materializes input process substitutions."
    (%assert-nshell-main-result
     (list "--command" (format nil "cat <(~a process-ok)"
                        (%resolve-real-external-executable "printf")))
     "process-ok"
     0))

  (it "e2e-main-command-expands-output-process-substitution"
    "The --command path materializes output process substitutions."
    (%assert-nshell-main-result
     '("--command" "sh -c 'printf output-ok > \"$1\"' sh >(cat)")
     "output-ok"
     0))

  (it "e2e-main-command-expands-documented-core-forms"
    "The --command path expands arithmetic, parameter, and brace forms documented for scripts."
    (%assert-nshell-main-result
     '("--command" "set FOO bar; echo arith=$((1 + 2 * 3)); echo param=${FOO:-fallback}; echo alt=${FOO:+yes}; echo sub=${FOO:1:2}; echo brace=a{b,c}; echo range={1..3}")
     '("arith=7"
       "param=bar"
       "alt=yes"
       "sub=ar"
       "brace=ab brace=ac"
       "range=1 range=2 range=3")
     0))

  (it "e2e-main-command-expands-list-indexes-and-ranges"
    "The public batch path preserves fish-style list variable indexing and range expansion."
    (%assert-nshell-main-result
     '("--command" "set LIST alpha beta gamma; echo idx=$LIST[2]; echo range=$LIST[1..2]; echo compound=pre-$LIST[1..2].txt")
     '("idx=beta"
       "range=alpha range=beta"
       "compound=pre-alpha.txt compound=pre-beta.txt")
     0))

  (it "e2e-main-command-expands-globs"
    "The public batch path expands filesystem globs against existing files."
    (let* ((root-path (merge-pathnames
                       (format nil "nshell-glob-e2e-~D/" (get-internal-real-time))
                       (host-kit:temporary-directory)))
           (root (namestring root-path))
           (txt-a (merge-pathnames "alpha.txt" root-path))
           (txt-b (merge-pathnames "gamma.txt" root-path))
           (log-file (merge-pathnames "beta.log" root-path)))
      (unwind-protect
           (progn
             (ensure-directories-exist txt-a)
             (with-open-file (out txt-a :direction :output :if-does-not-exist :create)
               (write-string "alpha" out))
             (with-open-file (out txt-b :direction :output :if-does-not-exist :create)
               (write-string "gamma" out))
             (with-open-file (out log-file :direction :output :if-does-not-exist :create)
               (write-string "beta" out))
             (multiple-value-bind (stdout stderr exit-code)
                 (%run-nshell-main (list "--command" (format nil "echo glob=~A*.txt" root)))
               (expect 0 :to-equal exit-code)
               (expect (search "glob=" stdout) :to-be-truthy)
               (expect (search "alpha.txt" stdout) :to-be-truthy)
               (expect (search "gamma.txt" stdout) :to-be-truthy)
               (expect (search "beta.log" stdout) :to-be-falsy)
               (expect "" :to-equal stderr)))
        (ignore-errors
          (when (probe-file txt-a)
            (delete-file txt-a)))
        (ignore-errors
          (when (probe-file txt-b)
            (delete-file txt-b)))
        (ignore-errors
          (when (probe-file log-file)
            (delete-file log-file)))
        (ignore-errors
          (when (probe-file root-path)
            (host-kit:delete-directory-tree root-path :validate t))))))

  (it "e2e-main-command-applies-fd-redirections"
    "The --command path applies fd redirections to external command stdout and stderr."
    (with-temporary-output-file (amp-target :prefix "nshell-main-amp-redir")
      (with-temporary-output-file (merge-target :prefix "nshell-main-merge-redir")
        (multiple-value-bind (stdout stderr exit-code)
            (%run-nshell-main
             (list "--command"
                   (format nil
                           "(sh -c \"echo out; echo err >&2\" &> ~S)~%(sh -c \"echo merge-out; echo merge-err >&2\" > ~S 2>& 1)"
                           amp-target
                           merge-target)))
          (expect 0 :to-equal exit-code)
          (expect "" :to-equal stdout)
          (expect "" :to-equal stderr)
          (let ((amp-content (host-kit:read-file-string amp-target))
                (merge-content (host-kit:read-file-string merge-target)))
            (expect (search "out" amp-content) :to-be-truthy)
            (expect (search "err" amp-content) :to-be-truthy)
            (expect (search "merge-out" merge-content) :to-be-truthy)
            (expect (search "merge-err" merge-content) :to-be-truthy))))))

  (it "e2e-main-command-preserves-dynamic-fd-dup-order"
    "The public --command path preserves left-to-right semantics for 1>&2 followed by stdout redirection."
    (with-temporary-output-file (target :prefix "nshell-main-dynamic-fd-dup")
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main
           (list "--command"
                 (format nil "(sh -c \"echo out; echo err >&2\" 1>& 2 > ~S)" target)))
        (expect 0 :to-equal exit-code)
        (expect "" :to-equal stdout)
        (expect (search "err" stderr) :to-be-truthy)
        (expect (search "out" stderr) :to-be-falsy)
        (expect (format nil "out~%") :to-equal (host-kit:read-file-string target)))))

  (it "e2e-main-command-preserves-arbitrary-fd-dup-order"
    "The public --command path keeps fd 3 on the original stdout while stdout is redirected later."
    (with-temporary-output-file (target :prefix "nshell-main-arbitrary-fd-dup")
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main
           (list "--command"
                 (format nil "(sh -c \"printf out; printf fd3 >&3\" 3>& 1 1> ~S)" target)))
        (expect 0 :to-equal exit-code)
        (expect "fd3" :to-equal stdout)
        (expect "" :to-equal stderr)
        (expect "out" :to-equal (host-kit:read-file-string target)))))

  (it "e2e-main-command-parses-builtin-fd-dup-redirect"
    "The --command reader treats an arbitrary descriptor duplication as a redirect, not as an argument."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main (list "--command" "(echo builtin 3>& 1)"))
      (expect (format nil "builtin~%") :to-equal stdout)
      (expect "" :to-equal stderr)
      (expect 0 :to-equal exit-code)))

  (it "e2e-main-command-reports-signal-exit-status"
    "External commands killed by a signal report the shell-compatible 128+signal status."
    (%assert-nshell-main-result '("--command" "sh -c 'kill -TERM $$'")
                                nil
                                143))

  (it "e2e-main-pipeline-reports-last-signal-exit-status"
    "A pipeline reports 128+signal when its last external stage is killed by a signal."
    (%assert-nshell-main-result '("--command" "echo ignored | sh -c 'kill -TERM $$'")
                                nil
                                143))

  (it "e2e-main-stdin-batch-executes-multiline-blocks"
    "The no-argument non-interactive entry point executes multiline stdin blocks."
    (%assert-nshell-main-result nil
                                "stdin-ok"
                                0
                                :input (format nil "(if t (echo stdin-ok))~%")))

  (it "e2e-main-stdin-batch-stops-after-parse-error"
    "The no-argument non-interactive entry point must not run later forms after a parse error."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main nil :input (format nil "(echo bad~%(echo should-not-run)~%"))
      (expect 2 :to-equal exit-code)
      (progn (expect (search "E_PARSE" stderr) :to-be-truthy) (expect (search "should-not-run" stdout) :to-be-falsy))))

  (it "e2e-main-here-string-feeds-external-stdin"
    "The batch command path should feed here-strings to external stdin."
    (%assert-nshell-main-result '("--command" "cat <<< hello")
                                (format nil "hello~%")
                                0))

  (it "e2e-main-rejects-here-document"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main (list "--command" (format nil "cat << EOF~%hello~%EOF")))
      (expect 2 :to-equal exit-code)
      (expect "" :to-equal stdout)
      (expect (search "E_UNSUPPORTED_SYNTAX" stderr) :to-be-truthy)))

  (it "e2e-main-rejects-quoted-here-document"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main (list "--command" (format nil "cat << \"EOF\"~%$HOME $(printf substituted)~%EOF")))
      (expect 2 :to-equal exit-code)
      (expect "" :to-equal stdout)
      (expect (search "E_UNSUPPORTED_SYNTAX" stderr) :to-be-truthy)))

  (it "e2e-main-type-command-executes-cleanly"
    "The entry point executes type through the --command path."
    (%assert-nshell-main-result '("--command" "type echo")
                                "echo is a shell builtin"
                                0))

  (it "e2e-main-command-resolves-builtin-function-and-path"
    "The command builtin reports builtin, function, and external resolutions."
    (let ((real-echo (%resolve-real-external-executable "echo")))
      (%assert-nshell-main-result
       (list "--command"
             (format nil
                     "(progn (define-shell-function greet () (echo function-body)) (command -v echo) (command -v greet) (command -V greet) (command -v ~S) (command greet))"
                     real-echo))
       (list "echo" "greet" "greet is a function" real-echo "function-body")
       0)))

  (it "e2e-main-eval-runs-in-the-current-context"
    "The eval builtin parses one command string and keeps its environment changes."
    (%assert-nshell-main-result
     '("--command" "eval 'set EVAL_VALUE ready'; echo $EVAL_VALUE")
     "ready"
     0))

  (it "e2e-main-eval-propagates-the-command-status"
    "The eval builtin returns the status produced by its parsed command list."
    (%assert-nshell-main-result
     '("--command" "eval 'echo before-eval; false'")
     "before-eval"
     1))

  (it "e2e-main-eval-updates-last-exit-status"
    "The eval builtin exposes its command status through the current context."
    (%assert-nshell-main-result
     '("--command" "eval 'false'; echo eval-status=$?")
     "eval-status=1"
     0))
  (it "e2e-main-script-errexit-option-and-shell-command-delegation"
    "The -e option binds script failure policy while -c remains delegated to /bin/sh."
    (with-temporary-output-file (path :prefix "nshell-main-errexit")
      (with-open-file (stream path :direction :output
                                   :if-exists :supersede
                                   :if-does-not-exist :create)
        (write-string
         "(format *standard-output* \"ERREXIT=~a~%\" nshell.application:*errexit-p*)"
         stream))
      (let ((environment (%e2e-child-environment)))
        (multiple-value-bind (stdout stderr exit-code)
            (%run-nshell-main (list path) :environment environment)
          (expect (format nil "ERREXIT=NIL~%") :to-equal stdout)
          (expect "" :to-equal stderr)
          (expect 0 :to-equal exit-code))
        (multiple-value-bind (stdout stderr exit-code)
            (%run-nshell-main (list "-e" path) :environment environment)
          (expect (format nil "ERREXIT=T~%") :to-equal stdout)
          (expect "" :to-equal stderr)
          (expect 0 :to-equal exit-code)))
      (%assert-nshell-main-result '("-e" "-c" "printf O13_C_DELEGATED")
                                  "O13_C_DELEGATED"
                                  0))))
(describe "scenario corpus command and script replacements"
  (it "M01 cd dash returns to the previous directory"
    (host-kit:with-temporary-directory (root)
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main (list "--command" (format nil "cd ~A; mkdir first second; cd first; cd ../second; cd -; touch returned.txt" root)))
        (declare (ignore stdout stderr))
        (expect code :to-equal 0)
        (expect (probe-file (merge-pathnames "first/returned.txt" root)) :to-be-truthy))))
  (it "M02 logical pwd resolves symlink parent"
    (host-kit:with-temporary-directory (root)
      (ensure-directories-exist (merge-pathnames "other/marker.txt" root))
      (ensure-directories-exist (merge-pathnames "work/placeholder" root))
      (with-open-file (out (merge-pathnames "other/marker.txt" root) :direction :output :if-exists :supersede)
        (write-string "outside" out))
      (let ((file (merge-pathnames "work/logical.txt" root)))
        (multiple-value-bind (stdout stderr code)
            (%run-nshell-main (list "--command" (format nil "cd ~Awork; ln -s ../other logical-link; cd logical-link/..; printf '<%s>\\n' \"$PWD\" > logical.txt; pwd >> logical.txt" root)))
          (declare (ignore stdout stderr))
          (expect code :to-equal 0)
          (expect (probe-file file) :to-be-truthy)
          (let* ((contents (uiop:read-file-string file))
                 (lines (remove "" (uiop:split-string contents :separator (list #\Newline))
                                :test #'string=))
                 (pwd (second lines)))
            (expect (length lines) :to-equal 2)
            (expect (and pwd (string= (first lines) (format nil "<~A>" pwd))) :to-be-truthy)
            (expect (and pwd (uiop:string-suffix-p pwd "/work")) :to-be-truthy))))))
  (it "M05 pushd popd returns to the first directory"
    (host-kit:with-temporary-directory (root)
      (let ((file (merge-pathnames "stack.txt" root)))
        (multiple-value-bind (stdout stderr code)
            (%run-nshell-main (list "--command" (format nil "cd ~A; mkdir a b; pushd a; pushd ../b; popd; pwd > ../stack.txt" root)))
          (declare (ignore stdout stderr))
          (expect code :to-equal 0)
          (expect (probe-file file) :to-be-truthy)
          (expect (uiop:string-suffix-p (string-right-trim '(#\Newline) (uiop:read-file-string file)) "/a") :to-be-truthy)))))
  (it "N05 lexical scope restores the shell variable"
    (with-temporary-output-file (path :prefix "nshell-n05")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-string (format nil "(set lexical_scope \"outer\")~%(defun scope_probe () (let ((lexical_scope \"inner\")) (echo $lexical_scope)))~%(scope_probe)~%(echo $lexical_scope)~%") out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect code :to-equal 0)
        (let ((inner (search "inner" stdout)) (outer (search "outer" stdout :from-end t)))
          (expect inner :to-be-truthy)
          (expect outer :to-be-truthy)
          (expect (and inner outer (< inner outer)) :to-be-truthy)))))
  (it "N07 script reports both pipeline statuses"
    (with-temporary-output-file (path :prefix "nshell-n07")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-line "false | true && printf \"<%s,%s,%s>\\n\" $status $pipestatus" out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect code :to-equal 0)
        (expect stdout :to-equal (format nil "<0,1,0>~%")))))
  (it "O11 arithmetic result is a command argument"
    (with-temporary-output-file (path :prefix "nshell-o11")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-line "(echo ,(* 3 (+ 2 4)))" out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect code :to-equal 0)
        (expect stdout :to-equal (format nil "18~%"))))))
(describe "scenario corpus script forms replacements"
  (it "O06-macro-expansion"
    (with-temporary-output-file (path :prefix "nshell-o06")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-string (format nil "(defmacro o06_twice (form) `(progn ,form ,form))~%(o06_twice (echo O06_MACRO_OK))~%") out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect 0 :to-equal code)
        (expect (format nil "O06_MACRO_OK~%O06_MACRO_OK~%") :to-equal stdout))))
  (it "O08-structured-pipeline"
    (with-temporary-output-file (path :prefix "nshell-o08")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-string (format nil "(echo ,(length (-> '((:state \"stopped\" :id 7 :command \"demo\") (:state \"running\" :id 8 :command \"other\")) (where (= :state \"stopped\")) (select :id :command))))~%") out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect 0 :to-equal code)
        (expect (format nil "1~%") :to-equal stdout))))
  (it "O09-json-tsv-lines-conversion"
    (with-temporary-output-file (path :prefix "nshell-o09")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-string (format nil "(echo ,(to-json (from-json \"{\\\"name\\\":\\\"Ada\\\"}\")))~%(echo ,(to-tsv (from-tsv (concatenate (quote string) \"name\" (cl:string #\\Tab) \"Ada\" (cl:string #\\Newline)))))~%(echo ,(to-lines (from-lines (concatenate (quote string) \"first\" (cl:string #\\Newline) \"second\" (cl:string #\\Newline)))))~%") out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect 0 :to-equal code)
        (expect (search "{\"name\":\"Ada\"}" stdout) :to-be-truthy)
        (expect (search (format nil "name~CAda" #\Tab) stdout) :to-be-truthy)
        (expect (search "first" stdout) :to-be-truthy)
        (expect (search "second" stdout) :to-be-truthy))))
  (it "O10-regex-and-string-library"
    (with-temporary-output-file (path :prefix "nshell-o10")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-string (format nil "string match -r \"^[a-z]+$\" nshell~%") out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect 0 :to-equal code)
        (expect (format nil "nshell~%") :to-equal stdout))))
  (it "O12-comments"
    (with-temporary-output-file (path :prefix "nshell-o12")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-string (format nil "(echo O12_FORM_OK) ; trailing comment~%; full-line comment~%(echo O12_AFTER_COMMENT_OK)~%") out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect 0 :to-equal code)
        (expect (search "O12_FORM_OK" stdout) :to-be-truthy)
        (expect (search "O12_AFTER_COMMENT_OK" stdout) :to-be-truthy)
        (expect (search "trailing comment" stdout) :to-be-falsy)
        (expect (search "full-line comment" stdout) :to-be-falsy)))))
(describe "golden scenario script entry points"
  (it "executes K06 command islands from a script"
    (host-kit:with-temporary-directory (home)
      (with-temporary-output-file (path :prefix "nshell-k06-script")
        (with-open-file (out path :direction :output :if-exists :supersede)
          (write-string "(progn (echo K06_COMMAND_ISLAND) (echo ,(+ 20 22)))" out))
        (let ((environment (append (list (format nil "HOME=~A" home) "PATH=/usr/bin:/bin" "TERM=xterm-256color")
                                   (remove-if (lambda (x) (some (lambda (prefix) (uiop:string-prefix-p prefix x)) '("HOME=" "PATH=" "TERM="))) (%e2e-child-environment)))))
          (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path) :environment environment)
            (declare (ignore stderr))
            (expect code :to-equal 0)
            (expect (search "K06_COMMAND_ISLAND" stdout) :to-be-truthy)
            (expect (search "42" stdout) :to-be-truthy))))))
  (it "selects the P07 theme from a script"
    (host-kit:with-temporary-directory (home)
      (with-temporary-output-file (path :prefix "nshell-p07-script")
        (with-open-file (out path :direction :output :if-exists :supersede)
          (format out "theme use nord~%theme show~%"))
        (let ((environment (append (list (format nil "HOME=~A" home) "PATH=/usr/bin:/bin" "TERM=dumb")
                                   (remove-if (lambda (x) (some (lambda (prefix) (uiop:string-prefix-p prefix x)) '("HOME=" "PATH=" "TERM="))) (%e2e-child-environment)))))
          (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path) :environment environment)
            (declare (ignore stderr))
            (expect code :to-equal 0)
            (expect (search "nord" stdout) :to-be-truthy))))))
  (it "defines P10 completion from a script"
    (host-kit:with-temporary-directory (home)
      (with-temporary-output-file (path :prefix "nshell-p10-script")
        (with-open-file (out path :direction :output :if-exists :supersede)
          (format out "complete -c p10_command -f --p10-option~%complete -C \"p10_command --p10\"~%"))
        (let ((environment (append (list (format nil "HOME=~A" home) "PATH=/usr/bin:/bin" "TERM=dumb")
                                   (remove-if (lambda (x) (some (lambda (prefix) (uiop:string-prefix-p prefix x)) '("HOME=" "PATH=" "TERM="))) (%e2e-child-environment)))))
          (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path) :environment environment)
            (declare (ignore stderr))
            (expect code :to-equal 0)
            (expect (search "--p10-option" stdout) :to-be-truthy))))))
  (it "reports Q01 script parse errors without a debug dump"
    (host-kit:with-temporary-directory (home)
      (with-temporary-output-file (path :prefix "nshell-q01-script")
        (with-open-file (out path :direction :output :if-exists :supersede) (format out ")~%"))
        (let ((environment (append (list (format nil "HOME=~A" home) "PATH=/usr/bin:/bin" "TERM=dumb")
                                   (remove-if (lambda (x) (some (lambda (prefix) (uiop:string-prefix-p prefix x)) '("HOME=" "PATH=" "TERM="))) (%e2e-child-environment)))))
          (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path) :environment environment)
            (expect code :to-equal 2)
            (dolist (marker '("#S(" "Backtrace" "SB-DEBUG"))
              (expect (search marker stdout) :to-be-falsy)
              (expect (search marker stderr) :to-be-falsy))))))))
(describe "script scenario replacements"
  (it "preserves O16 case in arguments and glob paths"
    (host-kit:with-temporary-directory (root)
      (with-open-file (out (merge-pathnames "CaseSensitive.NSH" root) :direction :output :if-exists :supersede)
        (write-line "fixture" out))
      (with-temporary-output-file (path :prefix "nshell-o16")
        (with-open-file (out path :direction :output :if-exists :supersede)
          (format out "(echo -KeepCase ~a*.NSH)~%" root))
        (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path) :environment (cons "PATH=/usr/bin:/bin" (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment))))
          (declare (ignore stderr))
          (expect code :to-equal 0)
          (expect (search "-KeepCase" stdout) :to-be-truthy)
          (expect (search "CaseSensitive.NSH" stdout) :to-be-truthy)))))
  (it "executes O18 quoted alias and eval from a script"
    (with-temporary-output-file (path :prefix "nshell-o18")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (format out "alias o18_alias 'echo \"O18_ALIAS_OK\"'~%o18_alias~%(eval \"echo O18_EVAL_OK\")~%"))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path) :environment (cons "PATH=/usr/bin:/bin" (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment))))
        (declare (ignore stderr))
        (expect code :to-equal 0)
        (expect (search "O18_ALIAS_OK" stdout) :to-be-truthy)
        (expect (search "O18_EVAL_OK" stdout) :to-be-truthy))))
  (it "prints T03 help for echo from a script"
    (with-temporary-output-file (path :prefix "nshell-t03")
      (with-open-file (out path :direction :output :if-exists :supersede) (write-line "help echo" out))
      (multiple-value-bind (stdout stderr code) (%run-nshell-main (list path) :environment (cons "PATH=/usr/bin:/bin" (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment))))
        (declare (ignore stderr))
        (expect code :to-equal 0)
        (expect (search "echo" stdout) :to-be-truthy)))))
(describe "process substitution and theme scenario replacements"
  (it "reads C16 process substitution from a script"
    (with-temporary-output-file (path :prefix "nshell-c16")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (write-string "cat <(printf 'C16_PROCESS_VALUE')" out))
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main (list path) :environment (cons (format nil "PATH=~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH"))) (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment))))
        (declare (ignore stderr))
        (expect stdout :to-equal "C16_PROCESS_VALUE")
        (expect code :to-equal 0))))
  (it "selects and displays the L07 theme"
    (multiple-value-bind (stdout stderr code)
        (%run-nshell-main '("--command" "theme use dracula; theme show") :environment (cons "PATH=/usr/bin:/bin" (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment))))
      (let* ((lines (uiop:split-string stdout :separator (list #\Newline)))
             (path-line (find-if (lambda (line) (search "prompt-path" line)) lines)))
        (expect code :to-equal 0)
        (expect stderr :to-equal "")
        (expect (first lines) :to-equal "dracula")
        (expect path-line :to-be-truthy)
        (expect (and path-line (search "bd93f9" path-line)) :to-be-truthy)))))
(describe "script source and autoload replacements"
  (it "sources a relative child after the O13 shebang"
    (host-kit:with-temporary-directory (directory)
      (let ((script (merge-pathnames "scenario.nsh" directory))
            (child (merge-pathnames "source-child.nsh" directory)))
        (with-open-file (out child :direction :output :if-exists :supersede)
          (format out "(echo O13_SOURCE_OK)~%"))
        (with-open-file (out script :direction :output :if-exists :supersede)
          (format out "#!/usr/bin/env nshell~%(source \"source-child.nsh\")~%"))
        (multiple-value-bind (stdout stderr code)
            (%run-nshell-main (list (namestring script)) :directory directory
                              :environment (cons "PATH=/usr/bin:/bin" (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment))))
          (declare (ignore stderr))
          (expect code :to-equal 0)
          (expect (search "O13_SOURCE_OK" stdout) :to-be-truthy)))))
  (it "autoloads an O14 function from the default HOME directory"
    (host-kit:with-temporary-directory (home)
      (let ((function-file (merge-pathnames ".config/nshell/functions/o14_greet.nsh" home)))
        (ensure-directories-exist function-file)
        (with-open-file (out function-file :direction :output :if-exists :supersede)
          (format out "(defun o14_greet () (echo O14_AUTOLOAD_OK))~%"))
        (with-temporary-output-file (script :prefix "nshell-o14")
          (with-open-file (out script :direction :output :if-exists :supersede) (write-line "o14_greet" out))
          (let ((environment (append (list (format nil "HOME=~A" home) "PATH=/usr/bin:/bin")
                                     (remove-if (lambda (entry) (some (lambda (prefix) (uiop:string-prefix-p prefix entry)) '("HOME=" "PATH=" "XDG_CONFIG_HOME="))) (%e2e-child-environment)))))
            (multiple-value-bind (stdout stderr code) (%run-nshell-main (list script) :environment environment)
              (declare (ignore stderr))
              (expect code :to-equal 0)
              (expect (search "O14_AUTOLOAD_OK" stdout) :to-be-truthy))))))))
(describe "script ASDF scenario replacement"
  (it "loads the O15 ASDF library from a script"
    (host-kit:with-temporary-directory (directory)
      (let ((asd (merge-pathnames "scenario-helper.asd" directory))
            (source (merge-pathnames "scenario-helper.lisp" directory)))
        (with-open-file (out asd :direction :output :if-exists :supersede)
          (format out "(asdf:defsystem \"scenario-helper\" :serial t :components ((:file \"scenario-helper\")))~%"))
        (with-open-file (out source :direction :output :if-exists :supersede)
          (format out "(defpackage #:scenario-helper (:use #:cl))~%(in-package #:scenario-helper)~%(defun greeting () \"O15_ASDF_OK\")~%"))
        (with-temporary-output-file (script :prefix "nshell-o15")
          (with-open-file (out script :direction :output :if-exists :supersede)
            (format out "(eval-when (:EXECUTE) (pushnew (truename ~S) asdf:*central-registry* :TEST #'equal))~%(asdf:load-system \"scenario-helper\")~%(format t \"~~a~~%\" (scenario-helper:greeting))~%" (namestring directory)))
          (let ((environment (append (list (format nil "XDG_CACHE_HOME=~Acache" directory) (format nil "NSHELL_ASDF_OUTPUT_DIR=~Acache/asdf" directory) (format nil "PATH=~a" (%e2e-test-path)))
                                     (remove-if (lambda (entry) (some (lambda (prefix) (uiop:string-prefix-p prefix entry)) '("XDG_CACHE_HOME=" "NSHELL_ASDF_OUTPUT_DIR=" "PATH="))) (%e2e-child-environment)))))
            (multiple-value-bind (stdout stderr code) (%run-nshell-main (list script) :environment environment)
              (declare (ignore stderr))
              (expect code :to-equal 0)
              (expect (search "O15_ASDF_OK" stdout) :to-be-truthy))))))))
(describe "quoted heredoc script scenario replacement"
  (it "rejects the C08 quoted heredoc before executing the script"
    (with-temporary-output-file (path :prefix "nshell-c08")
      (with-open-file (out path :direction :output :if-exists :supersede)
        (format out "cat <<'C08_END'~%C08_HEREDOC~%C08_END~%cat <<< C08_HERESTRING"))
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main (list path) :environment (cons "PATH=/usr/bin:/bin" (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment))))
        (expect stdout :to-equal "")
        (expect (search "E_UNSUPPORTED_SYNTAX" stderr) :to-be-truthy)
        (expect code :to-equal 2)))))
(describe "e2e-redirection-scenarios"
  (it "runs the script redirection family"
    (host-kit:with-temporary-directory (directory)
      (with-temporary-output-file (path :prefix "nshell-c07")
        (with-open-file (out path :direction :output :if-exists :supersede)
          (format out "printf 'C07_OVERWRITE\\n' > redirected.txt; printf 'C07_APPEND\\n' >> redirected.txt; cat < redirected.txt; printf 'C07_DUP\\n' 3>dup.txt 1>&3; printf 'C07_FORCE\\n' >| force.txt; printf 'C07_BOTH\\n' &> both.txt; printf 'C07_ERR\\n' 2>err.txt; printf 'C07_MERGED\\n' >&2 2>&1; sh -c 'printf \"C07_PIPE_ERR\\n\" >&2' |& cat~%" ))
        (let ((environment (cons (format nil "PATH=~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH")))
                                 (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                            (%e2e-child-environment)))))
          (multiple-value-bind (stdout stderr exit-code)
              (%run-nshell-main (list path) :environment environment :directory directory)
            (expect exit-code :to-equal 0)
            (expect (search "C07_OVERWRITE" stdout) :to-be-truthy)
            (expect (search "C07_APPEND" stdout) :to-be-truthy)
            (expect (search "C07_PIPE_ERR" stdout) :to-be-truthy)
            (expect stderr :to-equal (format nil "C07_MERGED~%"))
            (dolist (pair '(("redirected.txt" "C07_OVERWRITE" "C07_APPEND")
                            ("dup.txt" "C07_DUP") ("force.txt" "C07_FORCE")
                            ("both.txt" "C07_BOTH")))
              (let ((file (merge-pathnames (first pair) directory)))
                (expect (probe-file file) :to-be-truthy)
                (dolist (marker (rest pair))
                  (expect (search marker (uiop:read-file-string file)) :to-be-truthy))))
            (expect (probe-file (merge-pathnames "err.txt" directory)) :to-be-truthy)))))))

(it "C18 external SIGPIPE pipeline remains quiet"
  (skip-in-sandbox "Requires external commands on the host PATH."
  (multiple-value-bind (stdout stderr status)
      (%run-nshell-main (list "--command" "yes | head -1"))
    (expect stdout :to-equal (format nil "y~%"))
    (expect stderr :to-equal "")
    (expect status :to-equal 0))))

(it "C12 dispatches arguments through sudo and doas wrappers"
  (skip-in-sandbox "Requires external commands on the host PATH."
  (host-kit:with-temporary-directory (directory)
    (let* ((bin (merge-pathnames "bin/" directory))
           (environment (append (list (format nil "PATH=~A:/usr/bin:/bin" (namestring bin))
                                      "C12_SUDO_OUTPUT=C12_SUDO_OK" "C12_DOAS_OUTPUT=C12_DOAS_OK")
                                (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                           (%e2e-child-environment)))))
      (ensure-directories-exist bin)
      (dolist (pair '(("sudo" "C12_SUDO_WRAPPER") ("doas" "C12_DOAS_WRAPPER")))
        (let ((path (merge-pathnames (first pair) bin)))
          (with-open-file (out path :direction :output :if-exists :supersede)
            (format out "#!/bin/sh~%printf '%s\\n' ~A~%exec \"$@\"~%" (second pair)))
          (sb-posix:chmod (namestring path) #o755)))
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main (list "--command" "sudo echo $C12_SUDO_OUTPUT; doas echo $C12_DOAS_OUTPUT") :environment environment)
        (declare (ignore stderr))
        (expect 0 :to-equal code)
        (dolist (marker '("C12_SUDO_WRAPPER" "C12_SUDO_OK" "C12_DOAS_WRAPPER" "C12_DOAS_OK"))
          (expect (search marker stdout) :to-be-truthy)))))))

(defun %output-order-cases (file)
  "Pairs of (SOURCE . EXPECTED-STDOUT) alternating builtins and external cat."
  (let ((body (format nil "body~%")))
    (list (cons (format nil "cat ~A; printf X" file)
                (format nil "~AX" body))
          (cons (format nil "printf A; cat ~A; printf B" file)
                (format nil "A~AB" body))
          (cons (format nil "echo A; cat ~A; echo B; cat ~A" file file)
                (format nil "A~%~AB~%~A" body body))
          (cons (format nil "cat ~A; cat ~A; printf X" file file)
                (format nil "~A~AX" body body))
          (cons (format nil "cat ~A; printf X && cat ~A; printf Y" file file)
                (format nil "~AX~AY" body body)))))

(it "output-order of builtins and external commands follows execution order with --command"
  (skip-in-sandbox "Requires external commands on the host PATH."
    (host-kit:with-temporary-directory (directory)
      (let ((file (namestring (merge-pathnames "body.txt" directory))))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (format out "body~%"))
        (loop for (source . expected) in (%output-order-cases file)
              do (multiple-value-bind (stdout stderr code)
                     (%run-nshell-main (list "--command" source))
                   (declare (ignore stderr))
                   (expect stdout :to-equal expected)
                   (expect code :to-equal 0)))))))

(it "output-order of builtins and external commands follows execution order in a script"
  (skip-in-sandbox "Requires external commands on the host PATH."
    (host-kit:with-temporary-directory (directory)
      (let ((file (namestring (merge-pathnames "body.txt" directory)))
            (script (namestring (merge-pathnames "order.nsh" directory)))
            (cases nil))
        (with-open-file (out file :direction :output :if-exists :supersede)
          (format out "body~%"))
        (setf cases (%output-order-cases file))
        (with-open-file (out script :direction :output :if-exists :supersede)
          (dolist (entry cases)
            (write-line (car entry) out)))
        (multiple-value-bind (stdout stderr code)
            (%run-nshell-main (list script))
          (declare (ignore stderr))
          (expect stdout :to-equal
                  (apply #'concatenate 'string (mapcar #'cdr cases)))
          (expect code :to-equal 0))))))

(defun %file-octets (path)
  (with-open-file (in path :element-type '(unsigned-byte 8))
    (let ((octets (make-array (file-length in) :element-type '(unsigned-byte 8))))
      (read-sequence octets in)
      (coerce octets 'list))))

(defun %write-script-file (path text)
  (with-open-file (out path :direction :output :if-exists :supersede
                            :if-does-not-exist :create)
    (write-string text out)))

(defun %run-nshell-main-octets (arguments)
  "Run the shell entry point in a fresh image, as the installed binary runs it,
and return its stdout as a list of octets, its exit code and its stderr text.
The stdout is a pipe, so the standard streams are the ones a real run has."
  (let* ((root (asdf:system-source-directory :nshell))
         (program (append (list (current-sbcl-executable) "--noinform")
                          (%asdf-bootstrap-forms (namestring root))
                          (list "--eval" (%nshell-main-form arguments))))
         (process (sb-ext:run-program (first program) (rest program)
                                      :input nil :output :stream :error :stream
                                      :wait nil :directory root))
         (octets (loop with stream = (sb-ext:process-output process)
                       for octet = (read-byte stream nil nil)
                       while octet
                       collect octet))
         (stderr (with-output-to-string (out)
                   (loop with stream = (sb-ext:process-error process)
                         for char = (read-char stream nil nil)
                         while char do (write-char char out)))))
    (sb-ext:process-wait process)
    (values octets (sb-ext:process-exit-code process) stderr)))

(defun %octets-search (needle octets)
  (search (coerce needle 'list) octets))

(describe "e2e-printf-octal-escapes"
  (it "writes an octal escape through a file redirect as the single octet it names"
    (with-temporary-output-file (script :prefix "nshell-printf-script")
      (with-temporary-output-file (out :prefix "nshell-printf-redirect")
        (%write-script-file
         script (format nil "printf '\\377\\303\\251\\200' > ~A~%" out))
        (capture-standard-output
          (nshell.presentation:run-repl-script script nil))
        (expect (%file-octets out) :to-equal '(255 195 169 128)))))

  (it "passes an octal escape down a pipe to an external command as the single octet it names"
    (skip-in-sandbox "Requires external commands on the host PATH."
      (with-temporary-output-file (script :prefix "nshell-printf-script")
        (with-temporary-output-file (out :prefix "nshell-printf-pipe")
          (%write-script-file
           script (format nil "printf '\\377A\\200' | cat > ~A~%printf '%b' '\\0377' | cat >> ~A~%"
                          out out))
          (capture-standard-output
            (nshell.presentation:run-repl-script script nil))
          (expect (%file-octets out) :to-equal '(255 65 128 255)))))))

(describe "e2e-printf-octal-escapes-real-run"
  (it "writes an octal escape to a piped stdout as the single octet it names"
    (multiple-value-bind (octets code)
        (%run-nshell-main-octets (list "--command" "printf 'a\\377b\\200\\000\\101'"))
      (expect 0 :to-equal code)
      (expect octets :to-equal '(97 255 98 128 0 65))))

  (it "writes the octet in order with an external command in a streamed sequence"
    (skip-in-sandbox "Requires external commands on the host PATH."
      (with-temporary-output-file (file :prefix "nshell-printf-order")
        (%write-script-file file (format nil "body~%"))
        (multiple-value-bind (octets code)
            (%run-nshell-main-octets
             (list "--command"
                   (format nil "cat ~A; printf 'a\\377b'; cat ~A; printf '\\377'" file file)))
          (expect 0 :to-equal code)
          (expect octets :to-equal
                  (append (map 'list #'char-code (format nil "body~%"))
                          '(97 255 98)
                          (map 'list #'char-code (format nil "body~%"))
                          '(255)))))))

  (it "writes the octet from a sourced file and from eval"
    (with-temporary-output-file (script :prefix "nshell-printf-source")
      (%write-script-file script (format nil "printf 'a\\377b'~%"))
      (multiple-value-bind (octets code)
          (%run-nshell-main-octets
           (list "--command" (format nil "source ~A; eval \"printf '\\\\377'\"" script)))
        (expect 0 :to-equal code)
        (expect octets :to-equal '(97 255 98 255)))))

  (it "writes it the same way from a script file and from %b"
    (with-temporary-output-file (script :prefix "nshell-printf-real")
      (%write-script-file script (format nil "printf 'a\\377b'~%printf '%b' '\\0377'~%"))
      (multiple-value-bind (octets code) (%run-nshell-main-octets (list script))
        (expect 0 :to-equal code)
        (expect octets :to-equal '(97 255 98 255)))))

  (it "keeps working after the output is held in a variable and exported"
    (skip-in-sandbox "Requires external commands on the host PATH."
      (multiple-value-bind (octets code)
          (%run-nshell-main-octets
           (list "--command"
                 "x=$(printf 'a\\377'); export x; /bin/echo ok; printf '%s' \"$x\" | od -An -tx1"))
        (expect 0 :to-equal code)
        (expect (%octets-search (map 'list #'char-code (format nil "ok~%")) octets)
                :to-be-truthy))))

  (it "reports raw output in a --json envelope instead of failing"
    (multiple-value-bind (octets code)
        (%run-nshell-main-octets (list "--json" "--command" "printf 'a\\377b'"))
      (expect 0 :to-equal code)
      (expect (%octets-search (map 'list #'char-code "\"ok\":true") octets) :to-be-truthy)
      (expect (%octets-search (map 'list #'char-code "\"bytes\":3") octets) :to-be-truthy)))

  (it "lets a regex read a raw byte held in a variable"
    (skip-in-sandbox "Requires external commands on the host PATH."
      (multiple-value-bind (octets code)
          (%run-nshell-main-octets
           (list "--command"
                 "string match -r 'a.b' \"$(printf 'a\\377b')\" | od -An -tx1"))
        (expect 0 :to-equal code)
        (expect (%octets-search (map 'list #'char-code "61 ff 62") octets)
                :to-be-truthy))))

  (it "fails a batch run whose builtin reads a raw byte from a pipe, as it does for a child's"
    (multiple-value-bind (octets code stderr)
        (%run-nshell-main-octets
         (list "--command" "printf 'a\\377b' | read x; echo done"))
      (expect (/= 0 code) :to-be-truthy)
      (expect (%octets-search (map 'list #'char-code "done") octets) :to-be-falsy)
      (expect (search "Command execution plan failed" stderr) :to-be-truthy)
      (expect (search "BYTE-STREAM-EXECUTION-ERROR" stderr) :to-be-truthy)))

  (it "reports a raw byte in an error message inside a --json envelope instead of failing"
    (multiple-value-bind (octets code stderr)
        (%run-nshell-main-octets
         (list "--json" "--command" "x=$(printf '\\377'); nosuchcommand_$x"))
      (declare (ignore code))
      (expect stderr :to-equal "")
      (expect (%octets-search (map 'list #'char-code "\"ok\":false") octets)
              :to-be-truthy)
      (expect (%octets-search (map 'list #'char-code "\"error\":{") octets)
              :to-be-truthy))))

(describe "e2e-batch-entry-points"
  (it "hands USER, SHELL and SHLVL from the caller to the -l -c child unchanged"
    (skip-in-sandbox "Requires /bin/sh on the host."
      (flet ((caller-environment ()
               (append (list "USER=r04-user" "SHELL=/r04-login-shell" "SHLVL=40")
                       (remove-if (lambda (entry)
                                    (some (lambda (name)
                                            (eql 0 (search name entry)))
                                          '("USER=" "SHELL=" "SHLVL=")))
                                  (%e2e-child-environment)))))
        ;; nshell delegates -c to /bin/sh, which owns the SHLVL increment, so
        ;; the expected value is what /bin/sh itself prints for the same input.
        (let* ((script "printf '%s|%s|%s\\n' \"$USER\" \"$SHELL\" \"$SHLVL\"")
               (direct (host-kit:run-program "/bin/sh" (list "-c" script)
                                             :environment (caller-environment)
                                             :timeout 60)))
          (expect (host-kit:process-result-exit-code direct) :to-equal 0)
          (multiple-value-bind (stdout stderr exit-code)
              (%run-nshell-main (list "--no-config" "-l" "-c" script)
                                :environment (caller-environment))
            (expect stdout :to-equal (host-kit:process-result-stdout direct))
            (expect (search "r04-user|/r04-login-shell|" stdout) :to-equal 0)
            (expect stderr :to-equal "")
            (expect exit-code :to-equal 0))))))

  (it "writes a large output followed by a NUL and a raw 0xFF byte unchanged"
    (skip-in-sandbox "Requires yes and head on the host PATH."
      (multiple-value-bind (octets code stderr)
          (%run-nshell-main-octets
           (list "--command"
                 "yes C17_LARGE | head -n 10000; printf '\\000C17_BINARY\\377'"))
        (let ((line (append (map 'list #'char-code "C17_LARGE") '(10))))
          (expect code :to-equal 0)
          (expect stderr :to-equal "")
          (expect (length octets) :to-equal 100012)
          (expect (subseq octets 0 100000)
                  :to-equal (loop repeat 10000 append line))
          (expect (subseq octets 100000)
                  :to-equal (append '(0) (map 'list #'char-code "C17_BINARY")
                                    '(255)))))))

  (it "reports a macro expansion error as E_LISP_ERROR at the call site and exits 1"
    (with-temporary-output-file (path :prefix "nshell-k08")
      (%write-script-file
       path (format nil "(echo before)~%(defmacro bad-form () (error \"K08_EXPANSION_ERROR\"))~%(bad-form)~%(echo after)~%"))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (expect (search (format nil "~A:3:1" (file-namestring path)) stderr)
                :to-be-truthy)
        (expect (search "K08_EXPANSION_ERROR" stderr) :to-be-truthy)
        (expect (search "E_LISP_ERROR" stderr) :to-be-truthy)
        (expect (search "syntax error" stderr) :to-be-falsy)
        (expect (search "before" stdout) :to-be-truthy)
        (expect (search "after" stdout) :to-be-falsy)
        (expect exit-code :to-equal 1))))

  (it "reports a macro expansion error of --command as E_LISP_ERROR with its message and exits 1"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main
         (list "--command"
               "(defmacro bad-form () (error \"K08_EXPANSION_ERROR\")) (bad-form)"))
      (declare (ignore stdout))
      (expect (search "K08_EXPANSION_ERROR" stderr) :to-be-truthy)
      (expect (search "E_LISP_ERROR" stderr) :to-be-truthy)
      (expect (search "syntax error" stderr) :to-be-falsy)
      (expect (search "was signalled" stderr) :to-be-falsy)
      (expect exit-code :to-equal 1)))

  (it "reports a macro expansion error in a --json envelope as E_LISP_ERROR with status 1"
    (multiple-value-bind (octets code stderr)
        (%run-nshell-main-octets
         (list "--json" "--command"
               "(defmacro bad-form () (error \"K08_EXPANSION_ERROR\")) (bad-form)"))
      (declare (ignore stderr))
      (expect code :to-equal 1)
      (expect (%octets-search (map 'list #'char-code "\"code\":\"E_LISP_ERROR\"") octets)
              :to-be-truthy)
      (expect (%octets-search (map 'list #'char-code "K08_EXPANSION_ERROR") octets)
              :to-be-truthy)
      (expect (%octets-search (map 'list #'char-code "E_PARSE") octets)
              :to-be-falsy)))

  (it "rejects bare-line unquote before executing the script"
    (with-temporary-output-file (path :prefix "nshell-bare-unquote")
      (%write-script-file path (format nil "(echo before)~%echo ,(+ 1 2)~%"))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (expect "" :to-equal stdout)
        (expect (search "E_PARSE" stderr) :to-be-truthy)
        (expect exit-code :to-equal 2))))

  (it "exits 2 with E_PARSE for a defcmd that redefines a reserved name and runs nothing after it"
    (with-temporary-output-file (path :prefix "nshell-k08-defcmd")
      (%write-script-file
       path (format nil "(defcmd first () (echo x))~%(echo after)~%"))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (expect (search "E_PARSE" stderr) :to-be-truthy)
        (expect (search "A reserved name cannot be defined by defcmd." stderr)
                :to-be-truthy)
        (expect (search "after" stdout) :to-be-falsy)
        (expect exit-code :to-equal 2))))

  (it "exits 2 with E_PARSE for a package-qualified defcmd name and runs nothing after it"
    (with-temporary-output-file (path :prefix "nshell-k08-qualified")
      (%write-script-file
       path (format nil "(defcmd cl:k08-qualified () (echo x))~%(echo after)~%"))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (expect "" :to-equal stdout)
        (expect 2 :to-equal exit-code)
        (expect (format nil "✗ A shell-function name must be unqualified.  E_PARSE~%  ~a:1:1~%  (defcmd cl:k08-qualified () (echo x))~%  ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^~%" path)
                :to-equal stderr))))

  (it "reports a reserved-name defcmd of --command with its location and exits 2"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main (list "--command" "(defcmd first () (echo x)) (echo after)"))
      (expect "" :to-equal stdout)
      (expect 2 :to-equal exit-code)
      (expect (format nil "✗ A reserved name cannot be defined by defcmd.  E_PARSE~%  (defcmd first () (echo x)) (echo after)~%  ^^^^^^^^^^^^^^^^^^^^^^^^^^~%")
              :to-equal stderr)))

  (it "reports a reserved-name defcmd in a --json envelope as E_PARSE with status 2"
    (multiple-value-bind (octets code stderr)
        (%run-nshell-main-octets
         (list "--json" "--command" "(defcmd first () (echo x))"))
      (declare (ignore stderr))
      (expect code :to-equal 2)
      (expect (%octets-search (map 'list #'char-code "\"code\":\"E_PARSE\"") octets)
              :to-be-truthy)
      (expect (%octets-search (map 'list #'char-code "\"status\":2") octets)
              :to-be-truthy)))

  (it "O07 skips a false when body"
    (with-temporary-output-file (path :prefix "nshell-o07")
      (%write-script-file
       path (format nil "(when (false) (echo O07_FALSE_BRANCH_WRONG))~%(echo O07_AFTER)~%"))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect (search "O07_FALSE_BRANCH_WRONG" stdout) :to-be-falsy)
        (expect (search "O07_AFTER" stdout) :to-be-truthy)
        (expect exit-code :to-equal 0))))

  (it "O07 catches a missing external command with handler-case inside a function body"
    (with-temporary-output-file (path :prefix "nshell-o07-fn")
      (%write-script-file
       path (format nil "(defun o07-f () (handler-case (^o07-command-that-does-not-exist) (COMMAND-FAILED () (echo O07_FN_HANDLER_OK))))~%(o07-f)~%"))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect (search "O07_FN_HANDLER_OK" stdout) :to-be-truthy)
        (expect exit-code :to-equal 0))))

  ;; L6 6.3: at top level a missing command sets $status 127 and the script
  ;; continues without signalling COMMAND-FAILED, so the clause never runs.

  (it "O07 top-level handler-case does not run its clause for a missing command and exits 127 (S3)"
    (with-temporary-output-file (path :prefix "nshell-o07-top")
      (%write-script-file
       path (format nil "(handler-case (^o07-command-that-does-not-exist) (COMMAND-FAILED () (echo O07_HANDLER_OK)))~%"))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect (search "O07_HANDLER_OK" stdout) :to-be-falsy)
        (expect exit-code :to-equal 127)))))

(defun %run-script-text (text &key (term "dumb"))
  "Run TEXT with an isolated HOME and return stdout, stderr, status and script path."
  (host-kit:with-temporary-directory (home)
    (with-temporary-output-file (path :prefix "nshell-script-entry")
      (%write-script-file path text)
      (multiple-value-bind (stdout stderr status)
          (%run-nshell-main
           (list path)
           :environment
           (append (list (format nil "HOME=~A"
                                 (string-right-trim "/" (namestring home)))
                         "PATH=/usr/bin:/bin"
                         (format nil "TERM=~A" term))
                   (remove-if (lambda (entry)
                                (some (lambda (name) (eql 0 (search name entry)))
                                      (quote ("HOME=" "PATH=" "TERM="))))
                              (%e2e-child-environment))))
        (values stdout stderr status path)))))

(describe "e2e-script-entry-points"
  (it "pipes a builtin echo into an external cat in an S-expression pipeline"
    (skip-in-sandbox "Requires cat on /usr/bin:/bin."
      (multiple-value-bind (stdout stderr exit-code)
          (%run-script-text (format nil "(| (echo \"C06_MIXED_STREAM\") (cat))~%"))
        (expect stdout :to-equal (format nil "C06_MIXED_STREAM~%"))
        (expect stderr :to-equal "")
        (expect exit-code :to-equal 0))))

  (it "runs an S-expression line and a bare line from one script"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-script-text (format nil "(echo O01_SEXP_FORM_OK)~%echo O01_BARE_LINE_OK~%"))
      (expect stdout :to-equal (format nil "O01_SEXP_FORM_OK~%O01_BARE_LINE_OK~%"))
      (expect stderr :to-equal "")
      (expect exit-code :to-equal 0)))

  (it "forces an external printf with a caret head"
    (skip-in-sandbox "Requires printf on /usr/bin:/bin."
      (multiple-value-bind (stdout stderr exit-code)
          (%run-script-text (format nil "(^printf O17_EXTERNAL_OK)~%"))
        (expect stdout :to-equal "O17_EXTERNAL_OK")
        (expect stderr :to-equal "")
        (expect exit-code :to-equal 0))))

  (it "expands an alias defined earlier in the script"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-script-text (format nil "alias p05_alias 'echo P05_ALIAS_OK'~%p05_alias~%"))
      (expect stdout :to-equal (format nil "P05_ALIAS_OK~%"))
      (expect stderr :to-equal "")
      (expect exit-code :to-equal 0)))

  (it "runs a command island and an unquoted value inside a progn"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-script-text "(progn (echo K06_COMMAND_ISLAND) (echo ,(+ 20 22)))"
                          :term "xterm-256color")
      (expect stdout :to-equal (format nil "K06_COMMAND_ISLAND~%42~%"))
      (expect stderr :to-equal "")
      (expect exit-code :to-equal 0)))

  (it "shows the selected theme after theme use"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-script-text (format nil "theme use nord~%theme show~%"))
      (expect (eql 0 (search (format nil "nord~%  argument") stdout)) :to-be-truthy)
      (expect stderr :to-equal "")
      (expect exit-code :to-equal 0)))

  (it "offers an option registered with complete -c to complete -C"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-script-text
         (format nil "complete -c p10_command -f --p10-option~%complete -C \"p10_command --p10\"~%"))
      (expect stdout :to-equal (format nil "--p10-option~%"))
      (expect stderr :to-equal "")
      (expect exit-code :to-equal 0)))

  (it "reports a stray close paren as a parse error without a debug dump"
    (multiple-value-bind (stdout stderr exit-code path)
        (%run-script-text (format nil ")~%"))
      (expect 2 :to-equal exit-code)
      (expect "" :to-equal stdout)
      (expect (format nil "✗ Unsupported bare-line token.  E_PARSE~%  ~a:1:1~%  )~%  ^~%" path)
              :to-equal stderr))))
