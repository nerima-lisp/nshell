;;; Regression tests for inputs that ended in a crash log although they are
;;; ordinary failures: language-spec probes run as scripts, and pipefail set
;;; earlier on the same command line.
(in-package #:nshell/test)

(defun %crash-cause-run-script (source &key path-directory config-home)
  "Run SOURCE as a script file under a fresh XDG_STATE_HOME. Return the exit
status, the standard output, the error output, and the crash log count. When
PATH-DIRECTORY is given, PATH holds only that directory while the script runs;
CONFIG-HOME likewise replaces XDG_CONFIG_HOME."
  (with-crash-state-home (state-home)
    (with-repl-test-state
      (host-kit:with-temporary-directory (root)
        (let ((script (namestring (merge-pathnames "case.nsh" root)))
              (status nil)
              (output nil))
          (with-open-file (stream script :direction :output)
            (write-string source stream))
          (let ((error-output
                  (with-output-to-string (*error-output*)
                    (setf output
                          (with-output-to-string (*standard-output*)
                            (with-crash-test-environment
                                (("PATH" (if path-directory
                                             (namestring path-directory)
                                             (host-kit:getenv "PATH")))
                                 ("XDG_CONFIG_HOME"
                                  (if config-home
                                      (namestring config-home)
                                      (host-kit:getenv "XDG_CONFIG_HOME"))))
                              (setf status
                                    (nshell.presentation::run-repl-script
                                     script))))))))
            (values status output error-output
                    (length (%crash-log-files state-home)))))))))

(defun %crash-cause-run-batch (line)
  "Run LINE through the --command batch path under a fresh XDG_STATE_HOME.
Return the exit status, the error output, and the crash log count."
  (with-crash-state-home (state-home)
    (with-repl-test-state
      (let* ((status nil)
             (error-output
               (with-output-to-string (*error-output*)
                 (let ((*standard-output* (make-broadcast-stream)))
                   (setf status
                         (nshell.presentation::run-repl-batch :line line))))))
        (values status error-output
                (length (%crash-log-files state-home)))))))

(describe "crash-cause-regressions"
  (it "rejects background builtins and Lisp without a crash log"
    (dolist (source '("(& (echo hi))" "echo hi &" "(& (+ 1 2))"))
      (multiple-value-bind (status error-output crash-logs) (%crash-cause-run-batch source)
        (expect 1 :to-equal status)
        (expect 0 :to-equal crash-logs)
        (expect (search "builtin と Lisp 形式の背景実行は未対応。外部コマンドは (^cmd) で書く"
                        error-output)
                :to-be-truthy))))

  (it "scanner-rejected-script-form-is-e-parse-without-a-crash-log"
    (multiple-value-bind (status output error-output crash-logs)
        (%crash-cause-run-script (format nil "(echo hi) | tr a-z A-Z~%"))
      (expect 0 :to-equal crash-logs)
      (expect 2 :to-equal status)
      (expect "" :to-equal output)
      (progn (expect (search "case.nsh:1:11" error-output) :to-be-truthy) (expect (search "E_PARSE" error-output) :to-be-truthy) (expect (search (format nil "  (echo hi) | tr a-z A-Z~%            ^") error-output) :to-be-truthy))
      (expect (search "crash log" error-output) :to-be-null)))

  (it "a-function-form-in-a-value-is-lisp-without-a-crash-log"
    ;; Probe sort-in-value: SORT is a command in the collision table.
    ;; The command is rejected before it runs in the value position.
    (multiple-value-bind (status output error-output crash-logs)
        (%crash-cause-run-script "(echo ,(sort (list 3 1 2) (function <)))
")
      (expect 0 :to-equal crash-logs)
      (expect 1 :to-equal status)
      (expect (search "E_VALUE_POSITION" error-output) :to-be-truthy)
      (expect (search "crash log" error-output) :to-be-null)))

  (it "a-non-scalar-command-argument-is-e-arg-type-without-a-crash-log"
    ;; Probe defun-sym-args: ,(+ 1 1) reaches ECHO as an unevaluated comma
    ;; object, which is neither a scalar nor a list.
    (multiple-value-bind (status output error-output crash-logs)
        (%crash-cause-run-script
         "(defun g2 (a) (echo got=$a))
(g2 sym)
(g2 \"str\")
(g2 ,(+ 1 1))
")
      (expect 0 :to-equal crash-logs)
      (expect 1 :to-equal status)
      (expect (search (format nil "got=~%got=str~%") output) :to-equal 0)
      (expect (search "is not a string, number, character, or non-nil symbol"
                      output)
              :to-be-truthy)
      (expect (search "crash log" error-output) :to-be-null)))

  (it "a-host-time-macro-runs-without-a-crash-log"
    (host-kit:with-temporary-directory (empty-bin)
      (multiple-value-bind (status output error-output crash-logs)
          (%crash-cause-run-script (format nil "(time (format t \"~~a~~%\" (+ 1 2)))~%")
                                   :path-directory empty-bin)
        (expect 0 :to-equal crash-logs)
        (expect 0 :to-equal status)
        (expect (format nil "3~%") :to-equal output)
        (expect (search "crash log" error-output) :to-be-null))))

  (it "argv-scalar-string-rejects-every-non-scalar-value-with-e-arg-type"
    (dolist (value (list (function car) (vector 1 2) (make-hash-table)
                         (make-condition 'simple-error)))
      (let ((caught nil))
        (handler-case (nshell.application:argv-scalar-string
                       value :source-span '(1 4))
          (nshell.application:command-argument-type-error (condition)
            (setf caught condition)))
        (expect caught :to-be-truthy)
        (expect "E_ARG_TYPE" :to-equal
                (nshell.domain.error-codes:condition-error-code caught))
        (expect value :to-be
                (nshell.application:command-argument-type-error-value caught))
        (expect '(1 4) :to-equal
                (nshell.application:command-argument-type-error-source-span
                 caught)))))

  (it "pipefail-set-earlier-on-the-same-line-sets-the-pipeline-status"
    (multiple-value-bind (status error-output crash-logs)
        (%crash-cause-run-batch "set -o pipefail; sh -c 'exit 7' | cat")
      (expect 0 :to-equal crash-logs)
      (expect 7 :to-equal status)
      (expect (search "Inconsistent command status" error-output) :to-be-null))
    ;; The opposite direction: pipefail is on when the line starts and is
    ;; turned off before the pipeline runs.
    (multiple-value-bind (status output error-output crash-logs)
        (%crash-cause-run-script
         (format nil "set -o pipefail~%set +o pipefail; sh -c 'exit 7' | cat~%"))
      (expect 0 :to-equal crash-logs)
      (expect 0 :to-equal status)
      (expect "" :to-equal output)
      (expect (search "Inconsistent command status" error-output) :to-be-null)
      (expect (search "Inconsistent command status" output) :to-be-null)))

  ;; The script has one line; the diagnostic must name the function file
  ;; and point to the opening parenthesis at line 1, column 1.
  (it "an-incomplete-autoloaded-function-file-is-located-in-that-file"
    (host-kit:with-temporary-directory (config-home)
      (let ((function-file
              (merge-pathnames "nshell/functions/bug1_incomplete_fn.nsh"
                               (uiop:ensure-directory-pathname config-home))))
        (ensure-directories-exist function-file)
        (with-open-file (stream function-file :direction :output)
          (format stream "(defun bug1_incomplete_fn ()~%  (echo hi)~%"))
        (multiple-value-bind (status output error-output crash-logs)
            (%crash-cause-run-script (format nil "(bug1_incomplete_fn)~%")
                                     :config-home config-home)
          (expect 0 :to-equal crash-logs)
          (expect 2 :to-equal status)
          (expect "" :to-equal output)
          (progn (expect (search (format nil "~a:1:1" (namestring function-file)) error-output) :to-be-truthy) (expect (search "E_PARSE" error-output) :to-be-truthy) (expect (search (format nil "  (defun bug1_incomplete_fn ()~%  ^") error-output) :to-be-truthy))
          (expect (search "crash log" error-output) :to-be-null)))))

  (it "a-reader-error-in-batch-mode-reports-its-message-and-location"
    (dolist (case (list (list "(echo hi" (format nil "  (echo hi~%  ^^^^^^^^"))))
      (destructuring-bind (line expected) case
        (multiple-value-bind (status error-output crash-logs)
            (%crash-cause-run-batch line)
          (expect 0 :to-equal crash-logs)
          (expect 2 :to-equal status)
          (progn (expect (search expected error-output) :to-be-truthy) (expect (search "E_PARSE" error-output) :to-be-truthy))
          (expect 1 :to-equal (count #\✗ error-output))
          (expect (search "was signalled" error-output) :to-be-null))))))

(describe "value redirect regression"
  (it "evaluates a redirect target before opening the file"
    (host-kit:with-temporary-directory (directory)
      (let* ((path (merge-pathnames "out.txt" directory))
             (source (format nil "(echo hi > ,(concatenate (quote string) ~S \"out.txt\"))~%"
                             (namestring directory))))
        (multiple-value-bind (status output error-output crash-logs)
            (%crash-cause-run-script source)
          (expect 0 :to-equal status)
          (expect "" :to-equal output)
          (expect "" :to-equal error-output)
          (expect 0 :to-equal crash-logs)
          (expect (format nil "hi~%") :to-equal
                  (host-kit:read-file-string path)))))))

(describe "invalid value redirect"
  (it "reports an invalid value redirect once at its source position"
    (multiple-value-bind (status output error-output crash-logs)
        (%crash-cause-run-script
         (format nil "(echo before)~%(echo hi > ,(list 1 2))~%"))
      (expect 1 :to-equal status)
      (expect (format nil "before~%") :to-equal output)
      (expect (search (format nil "case.nsh:2:12~%") error-output) :to-be-truthy)
      (expect (search "E_REDIRECT_TARGET" error-output) :to-be-truthy)
      (expect 1 :to-equal (count #\✗ error-output))
      (expect 0 :to-equal crash-logs))))
