(in-package #:nshell/test)

(describe "builtin-tests"
  (it "printf-zero-padding-follows-numeric-signs"
    (:tags (quote (:printf-zero-padding)))
    (with-builtins-context (context)
      (dolist (case (quote (("%05d" "-42" "-0042")
                           ("%+06d" "42" "+00042")
                           ("% 06i" "42" " 00042")
                           ("%#06x" "255" "0x00ff")
                           ("%#06X" "255" "0X00FF")
                           ("%x" "255" "ff")
                           ("%X" "255" "FF")
                           ("%05.1f" "-1" "-01.0")
                           ("%-05d" "-42" "-42  ")
                           ("%05.3d" "-42" " -042"))))
        (destructuring-bind (control argument expected) case
          (assert-builtin-call (context "printf" (list control argument))
            :code 0 :output expected)))))
  (it "printf-padding-does-not-capture-callers-lexical-variable"
    "The padding macro keeps its temporary binding hygienic."
    (let ((padded-text "caller-value"))
      (expect "   inner" :to-equal
              (nshell.application::%with-printf-padding (8 nil)
                "inner"))
      (expect "caller-value" :to-equal padded-text)))

  (it "printf-limits-the-characters-widths-and-precisions-add"
    (:tags (quote (:printf-zero-padding)))
    "One call adds at most +printf-fill-limit+ characters; past it, it fails."
    (with-builtins-context (context)
      (let ((limit nshell.application::+printf-fill-limit+)
            (message (format nil "printf: width and precision add more than 10000000 characters~%")))
        (multiple-value-bind (output code)
            (call-builtin context "printf" (list (format nil "%~dd" (1+ limit)) "1"))
          (expect 0 :to-equal code)
          (expect (1+ limit) :to-equal (length output))
          (expect limit :to-equal (position #\1 output)))
        (dolist (args (list (list (format nil "%~dd" (+ 2 limit)) "1")
                            (list (format nil "%-~ds" (+ 2 limit)) "x")
                            (list (format nil "%.~dd" (+ 2 limit)) "1")
                            ;; The limit is the call's, not each conversion's.
                            (list (format nil "%~dd" (1+ (floor limit 2))) "1" "2" "3")))
          (assert-builtin-call (context "printf" args)
            :code 1 :output message))
        ;; A precision that only truncates adds nothing.
        (assert-builtin-call (context "printf" '("%.999999999s" "x"))
          :code 0 :output "x"))))

  (it "printf-limits-real-precision-padding"
    (:tags (quote (:printf-zero-padding)))
    (with-builtins-context (context)
      (let ((message (format nil "printf: width and precision add more than 10000000 characters~%")))
        (multiple-value-bind (output code)
            (call-builtin context "printf" '("%.10000107f" "1"))
          (expect 0 :to-equal code)
          (expect 10000109 :to-equal (length output))
          (expect 10000107 :to-equal (count #\0 output))
          (expect "1." :to-equal (subseq output 0 2)))
        (dolist (control '("%.10000108f" "%.10001000f" "%.10001000e"))
          (multiple-value-bind (output code)
              (call-builtin context "printf" (list control "1"))
            (expect 1 :to-equal code)
            (when (= code 1)
              (expect message :to-equal output))))
        (assert-builtin-call (context "printf" '("%100d%.10000107f" "1" "1"))
          :code 1 :output message)
        (assert-builtin-call (context "printf" '("%.999999999g" "1"))
          :code 0 :output "1"))))

  (it "type-and-which-resolve-builtins-aliases-functions-and-path"
    "type reports aliases, functions, builtins, and commands discovered through PATH."
    (with-builtins-context (context)
      (call-builtin context "alias" '("ll" "ls" "-l"))
      (define-test-shell-function context "hi" "echo hello")
      (call-builtin context "abbr" '("-a" "gs" "git status"))
      (assert-builtin-call (context "type" '("echo" "ll" "hi" "gs" "/bin/echo" "missing"))
        :code 0
        :contains '("echo is a shell builtin"
                    "ll is an alias for ls -l"
                    "hi is a function"
                    "(defun hi ()"
                    "echo hello"
                    "gs is an abbreviation for git status"
                    "/bin/echo is /bin/echo"
                    "missing: not found"))
      (assert-builtin-call (context "type" '("-q" "echo" "missing"))
        :code 0
        :output-null t)
      (assert-builtin-call (context "type" '("-q" "missing"))
        :code 1
        :output-null t)
      (assert-builtin-call (context "type" '("-t" "echo" "ll" "hi" "gs" "/bin/echo"))
        :code 0
        :contains '("builtin" "alias" "function" "abbreviation" "file"))
      (assert-builtin-call (context "type" '("-s" "hi"))
        :code 0
        :output "hi is a function
")
      (assert-builtin-call (context "which" '("echo" "missing"))
        :code 1
        :contains '("shell built-in command" "no missing in PATH"))
      (assert-builtin-call (context "which" nil)
        :code 1)
      (assert-builtin-call (context "type" '("--help"))
        :code 0)
      (assert-builtin-call (context "type" '("--bogus"))
        :code 2
        :contains '("unknown option --bogus"))
      (assert-builtin-call (context "type" nil)
        :code 1)))

  (it "builtin-registry-exposes-executable-builtins-at-load-time"
    "lookup-builtin returns the executable builtin handlers immediately after load."
    (dolist (name '("echo" "exit" "pwd" "string" "type" "functions"))
      (expect (nshell.application:lookup-builtin name) :to-be-truthy))
    ;; v0.8 removed these builtins (P2-6).
    (dolist (name '("count" "contains" "seq" "math" "prevd" "nextd" "pipeline-graph"
                    "and" "or" "not" "break" "continue" "function"))
      (expect (nshell.application:lookup-builtin name) :to-be-null)))

  (it "builtin-registry-covers-the-canonical-builtin-catalog"
    "Every builtin listed in the canonical catalog should be registered at load time."
    (dolist (entry nshell.domain.completion::+builtin-command-catalog+)
      (let ((command (nshell.domain.completion::%catalog-command-entry-command entry)))
        (expect (nshell.application:lookup-builtin command) :to-be-truthy))))

  (it "help-renders-overview-and-command-specific-diagnostics"
    "help exposes the catalog, known command details, and unknown-command diagnostics."
    (with-builtins-context (context)
      (assert-builtin-call (context "help" nil)
        :code 0
        :contains '("nshell builtin commands:"))
      (let* ((entry (first (nshell.domain.completion:builtin-help-entries)))
             (command (getf entry :command))
             (synopsis (getf entry :synopsis)))
        (assert-builtin-call (context "help" (list command))
          :code 0
          :contains (list synopsis)))
      (assert-builtin-call (context "help" '("missing"))
        :code 1
        :output (format nil "help: no help for missing~%"))))

  (it "s5 review help describes clip"
    (with-builtins-context (context)
      (assert-builtin-call (context "help" '("clip"))
        :code 0 :contains '("clip"))))

  (it "printf-emits-octal-escapes-as-single-octets"
    "An octal escape names one octet, in the format and in a %b argument, as bash does."
    (with-builtins-context (context)
      (flet ((octets (&rest args)
               (let ((output (call-builtin context "printf" args)))
                 (coerce (nshell.util:utf-8-octets output) 'list))))
        (expect (octets "\\377") :to-equal '(255))
        (expect (octets "\\200") :to-equal '(128))
        (expect (octets "\\000") :to-equal '(0))
        (expect (octets "\\101") :to-equal '(65))
        (expect (octets "\\1") :to-equal '(1))
        (expect (octets "\\400") :to-equal '(0))
        (expect (octets "\\0377") :to-equal '(31 55))
        (expect (octets "\\0101") :to-equal '(8 49))
        (expect (octets "%b" "\\377") :to-equal '(255))
        (expect (octets "%b" "\\0377") :to-equal '(255))
        (expect (octets "%b" "\\0101") :to-equal '(65))
        (expect (octets "%b" "\\101") :to-equal '(65))
        (expect (octets "%b" "\\0") :to-equal '(0))
        (expect (octets "a\\377b") :to-equal '(97 255 98))
        (expect (octets "\\377\\377") :to-equal '(255 255))
        (expect (octets "\\303\\251") :to-equal '(195 169))
        (expect (octets "%b" "\\303\\251") :to-equal '(195 169))
        (expect (octets "\\303") :to-equal '(195)))))

  (it "printf-precision-and-string-length-count-characters-not-octets"
    "A raw-byte character is one character, so %.1s keeps it whole and string length counts it once."
    (with-builtins-context (context)
      (let ((raw (nshell.util:raw-byte-char 255)))
        (assert-builtin-call (context "printf" (list "%.1s|" "abc"))
          :code 0 :output "a|")
        (assert-builtin-call (context "printf" (list "%.1s|" (coerce (list (code-char 233) #\b) 'string)))
          :code 0 :output (coerce (list (code-char 233) #\|) 'string))
        (assert-builtin-call (context "printf" (list "%.1s|" (coerce (list raw #\b) 'string)))
          :code 0 :output (coerce (list raw #\|) 'string))
        (assert-builtin-call (context "string" (list "length" (coerce (list (code-char 233)) 'string)))
          :code 0 :output (format nil "1~%"))
        (assert-builtin-call (context "string" (list "length" (coerce (list raw) 'string)))
          :code 0 :output (format nil "1~%")))))

  (it "printf-covers-escape-and-numeric-formatting"
    (:tags (quote (:printf-zero-padding)))
    "printf expands shell escapes and applies the supported numeric directives."
    (with-builtins-context (context)
      (assert-builtin-call
       (context "printf"
                '("%s|%d|%#x|%03d|%+.1f\\n" "text" "7" "15" "4" "2.5"))
       :code 0
       :output (format nil "text|7|0xf|004|+2.5~%"))
      (assert-builtin-call (context "printf" '("%b" "a\\n\\0101\\cignored"))
        :code 0
        :output (format nil "a~%A"))
      (assert-builtin-call (context "printf" '("%-6s|%06d|%#o" "x" "7" "9"))
        :code 0
        :output "x     |000007|011")
      (assert-builtin-call
       (context "printf" '("%b" "\\a\\b\\e\\f\\r\\t\\v\\\\\\\\"))
       :code 0
       :output (format nil "~C~C~C~C~C~C~C\\\\" (code-char 7) (code-char 8)
                       (code-char 27) (code-char 12) (code-char 13)
                       (code-char 9) (code-char 11)))
      (assert-builtin-call (context "printf" '("%s" "trailing\\"))
        :code 0
        :output "trailing\\")
      (assert-builtin-call (context "printf" nil)
        :code 0
        :output-null t)
      (assert-builtin-call (context "printf" '("--"))
        :code 0
        :output-null t)
      (assert-builtin-call (context "printf" '("%s"))
        :code 0
        :output "")
      (assert-builtin-call (context "printf" '("%"))
        :code 1
        :output "")
      (assert-builtin-call (context "printf" '("%d" "invalid"))
        :code 1
        :output "0")
      (assert-builtin-call (context "printf" '("%f" "invalid"))
        :code 1
        :output "0.000000")
      (assert-builtin-call (context "printf" '("%b" "\\q"))
        :code 0
        :output "q")
      (assert-builtin-call (context "printf" '("%q" "value"))
        :code 1
        :output "")
      (assert-builtin-call (context "printf" '("%s%q" "value" "ignored"))
        :code 1
        :output "value")
      (assert-builtin-call (context "printf" '("%+d" "-7"))
        :code 0
        :output "-7")
      (assert-builtin-call (context "printf" '("% d" "7"))
        :code 0
        :output " 7")
      (assert-builtin-call (context "printf" '("%#x" "0"))
        :code 0
        :output "0")
      (assert-builtin-call (context "printf" '("%.3s" "abcdef"))
        :code 0
        :output "abc")
      (dolist (case `(("%c" "A" "A")
                      ("%c" "" ,(string (code-char 0)))
                      ("%#X" "31" "0X1F")
                      ("%o" "9" "11")
                      ("%u" "7" "7")
                      ("%.5d" "7" "00007")
                      ("%e" "2.5" "2.500000e+00")
                      ("%E" "2.5" "2.500000E+00")
                      ("%g" "2.5" "2.5")
                      ("%G" "2.5" "2.5")
                      ("%-.2f" "2.5" "2.50")
                      ("%08.2f" "2.5" "00002.50")
                      ("%+f" "2.5" "+2.500000")
                      ("% f" "2.5" " 2.500000")
                      ("%5s" "x" "    x")
                      ("%-5s" "x" "x    ")
                      ("%e" "1e12" "1.000000e+12")
                      ("%E" "1e-12" "1.000000E-12")
                      ("%g" "1e12" "1e+12")
                      ("%G" "1e-12" "1E-12")
                      ("%e" "0" "0.000000e+00")
                      ("%e" "-2.5" "-2.500000e+00")
                      ("%08.2e" "-1" "-1.00e+00")
                      ("%F" "1" "1.000000")
                      ("%.0f" "1" "1")
                      ("%+u" "7" "7")
                      ("% o" "7" "7")
                      ("%+x" "255" "ff")
                      ("%x" "-1" "ffffffffffffffff")
                      ("%u" "-1" "18446744073709551615")
                      ("%o" "-1" "1777777777777777777777")
                      ("%X" "-1" "FFFFFFFFFFFFFFFF")
                      ("%.2e" "9.999" "1.00e+01")
                      ("%.0e" "9.9" "1e+01")
                      ("%.6g" "999999.9" "1e+06")
                      ("%.2050f" "1" ,(concatenate (quote string) "1." (make-string 2050 :initial-element #\0)))
                      ("%.150f" "0.1"
                       ,(concatenate 'string
                                     "0.1000000000000000055511151231257827021181583404541015625"
                                     (make-string 95 :initial-element #\0)))
                      ("%.150e" "0.1"
                       ,(concatenate 'string
                                     "1.000000000000000055511151231257827021181583404541015625"
                                     (make-string 96 :initial-element #\0) "e-01"))))
        (destructuring-bind (format argument expected) case
          (assert-builtin-call (context "printf" (list format argument))
            :code 0
            :output expected)))
      ))

  (it "exit-warns-once-before-stopping-with-active-jobs"
    "exit warns once for active jobs, then exits with the requested status."
    (with-builtins-context (context)
      (let ((monitor (nshell.application:shell-context-job-monitor context)))
        (nshell.domain.job-control:monitor-add-job
         monitor (make-test-job 0 "sleep"))
        (setf (nshell.application:shell-context-running context) t)
        (let ((nshell.application::*exit-warning-state* nil))
          (assert-builtin-call (context "exit" '("7"))
            :code 7
            :output (format nil "exit: there are active jobs. Exit again to leave.~%"))
          (expect (nshell.application:shell-context-running context)
                  :to-be-truthy)
          (assert-builtin-call (context "exit" '("7"))
            :code 7
            :output-null t)
          (expect (nshell.application:shell-context-running context)
                  :to-be-falsy)))))

  (it "exit-stops-the-assistant-and-still-ends-on-stop-failure"
    "exit must request model shutdown without allowing its failure to escape."
    (with-builtins-context (context)
      (let ((stop-calls 0))
        (with-temporary-function
            ('nshell.feature.assistant:assistant-model-stop
             (lambda ()
               (incf stop-calls)
               (error "forced model stop failure")))
          (assert-builtin-call (context "exit" nil) :code 0 :output-null t))
        (expect 1 :to-equal stop-calls)
        (expect (nshell.application:shell-context-running context) :to-be-falsy))))

  (it "exec-stops-the-assistant-before-replacing-the-process"
    "exec requests model shutdown before handing control to the external process."
    (with-builtins-context (context)
      (let ((stop-calls 0)
            (exec-call nil))
        (with-temporary-functions
            (('nshell.feature.assistant:assistant-model-stop
              (lambda ()
                (incf stop-calls)
                (error "forced model stop failure")))
             ('nshell.application::%exec-and-exit
              (lambda (command args)
                (setf exec-call (list command args))
                :unreachable)))
          (expect :unreachable :to-be
                  (call-builtin context "exec" '("echo" "hello"))))
        (expect 1 :to-equal stop-calls)
        (expect '("echo" ("hello")) :to-equal exec-call))))

  (it "exit-accepts-an-explicit-status-and-stores-it"
    "exit CODE returns CODE modulo 256 and records the shell-visible status."
    (with-builtins-context (context)
      (assert-builtin-call (context "exit" '("7")) :code 7 :output-null t)
      (expect 7 :to-equal (nshell.application:shell-context-last-exit-code context))
      (expect (nshell.application:shell-context-running context) :to-be-falsy)))

  (it "exit-without-a-status-reuses-the-last-status"
    "Completed jobs do not block exit, which retains the preceding status."
    (with-builtins-context (context)
      (let* ((monitor (nshell.application:shell-context-job-monitor context))
             (job-id (nshell.domain.job-control:monitor-add-job
                      monitor (make-test-job 0 "completed"))))
        (nshell.domain.job-control:complete-job monitor job-id 0)
        (setf (nshell.application:shell-context-last-exit-code context) 23)
        (assert-builtin-call (context "exit" nil) :code 23 :output-null t)
        (expect (nshell.application:shell-context-running context) :to-be-falsy))))

  (it "exit-rejects-invalid-arguments-without-stopping"
    "Invalid exit arguments report an error while leaving the interactive shell running."
    (with-builtins-context (context)
      (assert-builtin-call (context "exit" '("not-a-number"))
        :code 2
        :output "exit: numeric argument required~%")
      (expect (nshell.application:shell-context-running context) :to-be-truthy)
      (assert-builtin-call (context "exit" '("1" "2"))
        :code 1
        :output "exit: too many arguments~%")
      (expect (nshell.application:shell-context-running context) :to-be-truthy)))

  (it "type-option-parser-covers-modes-and-color-values"
    "type keeps display modes orthogonal and rejects invalid color values."
    (dolist (option '(("-a" :all) ("--short" :short) ("-f" :no-functions)
                      ("--color" :color) ("--color=auto" :color)
                      ("-q" :query) ("--path" :path) ("-P" :force-path)
                      ("-t" :type) ("-h" :help)))
      (destructuring-bind (argument slot) option
        (multiple-value-bind (parsed rest error-output code)
            (nshell.application::%parse-type-options (list argument "name"))
          (expect parsed :to-be-truthy)
          (expect '("name") :to-equal rest)
          (expect nil :to-equal error-output)
          (expect nil :to-equal code)
          (expect (funcall (find-symbol (format nil "%TYPE-OPTIONS-~A-P" slot)
                                        "NSHELL.APPLICATION")
                           parsed)
                  :to-be-truthy))))
    (multiple-value-bind (parsed rest error-output code)
        (nshell.application::%parse-type-options '("--" "--color=never"))
      (expect parsed :to-be-truthy)
      (expect '("--color=never") :to-equal rest)
      (expect nil :to-equal error-output)
      (expect nil :to-equal code))
    (multiple-value-bind (parsed rest error-output code)
        (nshell.application::%parse-type-options '("--color=never"))
      (expect nil :to-equal parsed)
      (expect nil :to-equal rest)
      (expect error-output :to-contain "unknown option")
      (expect 2 :to-equal code))
    (multiple-value-bind (parsed rest error-output code)
        (nshell.application::%parse-type-options '("--path" "--type"))
      (expect nil :to-equal parsed)
      (expect nil :to-equal rest)
      (expect error-output :to-contain "usage: type")
      (expect 2 :to-equal code)))

  (it "pure-command-parsers-cover-status-and-assignments"
    "The command helpers keep exit-status and assignment parsing deterministic."
    (multiple-value-bind (status valid-p)
        (nshell.application::%parse-exit-status "-513")
      (expect 255 :to-equal status)
      (expect valid-p :to-be-truthy))
    (multiple-value-bind (status valid-p)
        (nshell.application::%parse-exit-status "12x")
      (expect nil :to-equal status)
      (expect valid-p :to-be-falsy))
    (expect t :to-be (nshell.application::%shell-variable-name-p "_ready2026"))
    (expect nil :to-be (nshell.application::%shell-variable-name-p "9invalid"))
    (expect nil :to-be (nshell.application::%shell-variable-name-p "has-dash"))
    (multiple-value-bind (name value assignment-p)
        (nshell.application::%export-assignment "PATH=/tmp/bin")
      (expect "PATH" :to-equal name)
      (expect "/tmp/bin" :to-equal value)
      (expect t :to-be assignment-p))
    (multiple-value-bind (name value assignment-p)
        (nshell.application::%export-assignment "EMPTY")
      (expect "EMPTY" :to-equal name)
      (expect nil :to-be value)
      (expect nil :to-be assignment-p)))


  (it "type-colorizes-only-the-function-definition-branch"
    "type --color colors the function definition block without changing short output."
    (with-builtins-context (context)
      (define-test-shell-function context "hi" "echo hello")
      (multiple-value-bind (output code)
          (call-builtin context "type" '("--color" "hi"))
        (expect 0 :to-equal code)
        (expect (search "hi is a function" output) :to-be-truthy)
        (expect (search "echo" output) :to-be-truthy)
        (expect (search "hello" output) :to-be-truthy)
        (expect (search (string (code-char 27)) output) :to-be-truthy))
      (assert-builtin-call (context "type" '("--short" "--color" "hi"))
        :code 0
        :output "hi is a function
")))

  (it "type-p-returns-source-path-or-builtin-status-for-sourced-functions"
    "type -p returns the source path for sourced functions, builtin status for builtins, and no output for inline shadowed names."
    (with-builtins-context (context)
      (with-test-source-file (source)
        (write-test-lines source
                          '("(define-shell-function sourced-hi () (echo hello))"))
        (multiple-value-bind (output code)
            (call-source-file context source)
          (expect 0 :to-equal code)
          (expect "" :to-equal output))
        (assert-builtin-call (context "type" '("-p" "sourced-hi"))
          :code 0
          :output (format nil "~a~%" (namestring source)))
        (assert-builtin-call (context "type" '("-p" "echo"))
          :code 0
          :output (format nil "echo is a builtin~%"))
        (assert-builtin-call (context "type" '("-t" "sourced-hi"))
          :code 0
          :output (format nil "function~%"))
        (define-test-shell-function context "sourced-hi" "echo updated")
        (assert-builtin-call (context "type" '("-p" "sourced-hi"))
          :code 0
          :output-empty t))))

  (it "type-f-and-p-prefer-path-when-functions-shadow-commands"
    "type -f still reports PATH entries when a shell function shadows the command, while type -P prints only the path."
    (let ((context (make-test-builtins-context
                    :path "/opt/bin"
                    :filesystem
                    (make-test-filesystem
                     :executable-p
                     (lambda (path)
                       (string= path "/opt/bin/shadowed"))))))
      (define-test-shell-function context "shadowed" "echo shadowed")
      (assert-builtin-call (context "type" '("-f" "shadowed"))
        :code 0
        :contains '("shadowed is /opt/bin/shadowed"))
      (assert-builtin-call (context "type" '("-P" "shadowed"))
        :code 0
        :contains '("/opt/bin/shadowed"))))

  (it "type-a-enumerates-all-path-hits"
    "type -a lists every executable match discovered through PATH."
    (let ((context (make-test-builtins-context
                    :path "/bin:/usr/bin"
                    :filesystem
                    (make-test-filesystem
                     :executable-p
                     (lambda (path)
                       (find path '("/bin/echo" "/usr/bin/echo")
                             :test #'string=))))))
      (assert-builtin-call (context "type" '("-a" "echo"))
        :code 0
        :contains '("echo is a shell builtin"
                    "echo is /bin/echo"
                    "echo is /usr/bin/echo"))))

  (it "help-reports-which-using-canonical-placeholder-style"
    "help keeps which aligned with the canonical NAME placeholder style."
    (with-builtins-context (context)
      (assert-builtin-call (context "help" '("which"))
        :code 0
        :output "which NAME [...] - show command path
")))

  (it "help-reports-type-using-canonical-placeholder-style"
    "help keeps type aligned with the canonical OPTIONS/NAME placeholder style."
    (with-builtins-context (context)
      (assert-builtin-call (context "help" '("type"))
        :code 0
        :output "type [OPTIONS] NAME [...] - show command type
")))

  (it "help-reports-overview-specific-help-and-missing-entries"
    "help prints the builtin overview, command-specific help, and missing-entry errors."
    (with-builtins-context (context)
      (assert-builtin-call (context "help" nil)
        :code 0
        :contains '("nshell builtin commands:" "echo [argument ...] - print arguments; use $NAME or ,EXPR for S-expression values"
                    "help [command] - show help"
                    "history [search [--prefix|--contains|--exact|--case-sensitive] query | delete command | clear | size] - show and manage command history"))
        (assert-builtin-call (context "help" '("string"))
          :code 0
          :output "string collect|length|lower|upper|join|split|replace|match|repeat|sub|trim ...; string replace|match|repeat|sub|trim ... - manipulate strings
")
        (assert-builtin-call (context "help" '("missing"))
          :code 1
          :contains '("help: no help for missing"))))

  (it "test-and-bracket-cover-file-directory-and-string-predicates"
    "test/[ support -f, -d, -e, =, -n, -z, and numeric comparison predicates."
    (with-builtins-context (context)
      (assert-builtin-call (context "test" '("-f" "/etc/hosts")) :code 0)
      (assert-builtin-call (context "test" '("-f" "/tmp")) :code 1)
      (assert-builtin-call (context "test" '("-d" "/tmp")) :code 0)
      (assert-builtin-call (context "test" '("abc" "=" "abc")) :code 0)
      (assert-builtin-call (context "test" '("abc" "=" "def")) :code 1)
      (assert-builtin-call (context "test" '("-n" "abc")) :code 0)
      (assert-builtin-call (context "test" '("-z" "")) :code 0)
      (assert-builtin-call (context "test" '("abc")) :code 0)
      (assert-builtin-call (context "test" '("")) :code 1)
      (assert-builtin-call (context "test" '("-n" "")) :code 1)
      (assert-builtin-call (context "test" '("-z" "abc")) :code 1)
      (assert-builtin-call (context "test" '("abc" "!=" "def")) :code 0)
      (assert-builtin-call (context "test" '("abc" "!=" "abc")) :code 1)
      (assert-builtin-call (context "test" nil) :code 1)
      (assert-builtin-call (context "test" '("a" "b" "c" "d")) :code 1)
      (assert-builtin-call (context "[" '("abc" "=" "abc" "]")) :code 0)
      (assert-builtin-call (context "[" '("abc" "=" "abc")) :code 2)
      (assert-builtin-call (context "test" '("1" "-lt" "2")) :code 0)
      (assert-builtin-call (context "test" '("2" "-lt" "1")) :code 1)
      (assert-builtin-call (context "test" '("1" "-eq" "1")) :code 0)
      (assert-builtin-call (context "test" '("-e" "/tmp")) :code 0)
      (assert-builtin-call (context "test" '("-e" "/nonexistent-xyz")) :code 1)
      (assert-builtin-call (context "test" '("1" "-zz" "2")) :code 2)
      (assert-builtin-call (context "test" '("x" "-eq" "1")) :code 2)))

  (it "type-option-p-recognizes-dash-prefixed-strings"
    "type-option-p returns true only for strings starting with a dash of length >= 2."
    (flet ((opt-p (s) (nshell.application::%type-option-p s)))
      (expect (opt-p "-t") :to-be-truthy)
      (expect (opt-p "--all") :to-be-truthy)
      (expect (opt-p "--color=auto") :to-be-truthy)
      (expect (opt-p "word") :to-be-falsy)
      (expect (opt-p "") :to-be-falsy)
      (expect (opt-p "-") :to-be-falsy)))

  (it "type-option-kind-maps-known-flags"
    "type-option-kind returns the correct keyword for each recognized flag."
    (flet ((kind (s) (nshell.application::%type-option-kind s)))
      (expect :all :to-be (kind "-a"))
      (expect :all :to-be (kind "--all"))
      (expect :short :to-be (kind "-s"))
      (expect :no-functions :to-be (kind "-f"))
      (expect :color :to-be (kind "--color"))
      (expect :color :to-be (kind "--color=always"))
      (expect :query :to-be (kind "-q"))
      (expect :path :to-be (kind "-p"))
      (expect :force-path :to-be (kind "-P"))
      (expect :type :to-be (kind "-t"))
      (expect (kind "--bogus") :to-be-null)))

  (it "type-color-enabled-p-accepts-known-color-values"
    "type-color-enabled-p is true for --color and --color=always/auto, false for --color=never."
    (flet ((col (s) (nshell.application::%type-color-enabled-p s)))
      (expect (col "--color") :to-be-truthy)
      (expect (col "--color=always") :to-be-truthy)
      (expect (col "--color=auto") :to-be-truthy)
      (expect (col "--color=never") :to-be-falsy)
      (expect (col "--bogus") :to-be-falsy)))

  (it "string-lines-splits-on-newlines"
    "string-lines returns a list of lines; each newline creates one split."
    (flet ((lines (text) (nshell.application::%string-lines text)))
      (expect '("hello") :to-equal (lines "hello"))
      (expect '("a" "b" "c") :to-equal (lines (format nil "a~%b~%c")))
      (expect '("" "b") :to-equal (lines (format nil "~%b")))
      ;; collect happens before while guard: "" yields ("") and "\n" yields ("" "")
      (expect '("") :to-equal (lines ""))
      (expect '("" "") :to-equal (lines (format nil "~%")))
      (expect '("a" "" "") :to-equal (lines (format nil "a~%~%")))))

  (it "type-path-candidate-selection-respects-all"
    "type path candidate selection keeps the first match unless --all is active."
    (let ((paths '((:path "/one") (:path "/two")))
          (options (nshell.application::%make-type-options)))
      (expect '((:path "/one"))
              :to-equal
              (nshell.application::%type-add-path-candidates nil options paths))
      (setf options (nshell.application::%type-options-with options :all))
      (expect '((:path "/two") (:path "/one"))
              :to-equal
              (nshell.application::%type-add-path-candidates nil options paths))))

  (it "type-option-parser-rejects-invalid-and-conflicting-options"
    "The type parser stops at --, rejects invalid flags, and rejects multiple modes."
    (multiple-value-bind (options remaining parse-error code)
        (nshell.application::%parse-type-options '("--" "literal"))
      (expect options :to-be-truthy)
      (expect '("literal") :to-equal remaining)
      (expect parse-error :to-be-null)
      (expect code :to-be-null))
    (dolist (option '("--color=bogus" "--bogus"))
      (multiple-value-bind (options remaining parse-error code)
          (nshell.application::%parse-type-options (list option))
        (declare (ignore options remaining))
        (expect (search "unknown option" parse-error) :to-be-truthy)
        (expect 2 :to-equal code)))
    (multiple-value-bind (options remaining parse-error code)
        (nshell.application::%parse-type-options '("-q" "-p"))
      (declare (ignore options remaining))
      (expect (search "type [OPTIONS]" parse-error) :to-be-truthy)
      (expect 2 :to-equal code))
    (multiple-value-bind (options remaining parse-error code)
        (nshell.application::%parse-type-options '("--help" "echo"))
      (expect (nshell.application::%type-options-help-p options) :to-be-truthy)
      (expect '("echo") :to-equal remaining)
      (expect parse-error :to-be-null)
      (expect code :to-be-null)))

  (it "type-path-option-resolves-an-external-command"
    "type -p reports an external command path from the filesystem-backed PATH."
    (let ((context (make-test-builtins-context
                    :path "/opt/bin"
                    :filesystem
                    (make-test-filesystem
                     :executable-p
                     (lambda (path)
                       (string= path "/opt/bin/mytool"))))))
      (assert-builtin-call (context "type" '("-p" "mytool"))
        :code 0
        :contains '("/opt/bin/mytool"))))

  (it "which-resolves-an-external-command-to-its-path"
    "which prints only the resolved path for a PATH-discovered command, not its name."
    (let ((context (make-test-builtins-context
                    :path "/opt/bin"
                    :filesystem
                    (make-test-filesystem
                     :executable-p
                     (lambda (path)
                       (string= path "/opt/bin/mytool"))))))
      (assert-builtin-call (context "which" '("mytool"))
        :code 0
        :output (format nil "/opt/bin/mytool~%"))))

  (it "wait-returns-and-consumes-the-completed-job-status"
    "wait returns a completed job's saved status, then removes its listing and process entry."
    (let* ((context (make-test-builtins-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (job-id (nshell.domain.job-control:monitor-add-job
                    monitor (make-test-job 0 "false")))
           (registry (nshell.application::shell-context-process-registry context)))
      (nshell.domain.job-control:complete-job monitor job-id 7)
      (assert-builtin-call (context "wait" (list (format nil "%~d" job-id)))
        :code 7
        :output-null t)
      (expect (gethash job-id registry) :to-be-null)
      (expect (nshell.domain.job-control:monitor-find-job monitor job-id)
              :to-be-null)
      (assert-builtin-call (context "jobs" nil) :code 0 :output-empty t)))

  (it "jobs-reports-selected-and-missing-job-specs"
    "jobs renders found listings and reports every unresolved selector."
    (let* ((context (make-test-builtins-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (job-id (nshell.domain.job-control:monitor-add-job
                    monitor (make-test-job 0 "echo" :args '("hello")))))
      (multiple-value-bind (output code)
          (call-builtin context "jobs"
                        (list (format nil "%~d" job-id) "%99"))
        (expect 1 :to-equal code)
        (expect (search (format nil "[~d]" job-id) output) :to-be-truthy)
        (expect (search "jobs: no such job: %99" output) :to-be-truthy))))

  (it "wait-without-target-waits-for-active-jobs"
    "wait without selectors consumes active jobs and returns the last status."
    (let* ((context (make-test-builtins-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (completed-id (nshell.domain.job-control:monitor-add-job
                          monitor (make-test-job 0 "true")))
           (active-id (nshell.domain.job-control:monitor-add-job
                       monitor (make-test-job 0 "false"))))
      (nshell.domain.job-control:complete-job monitor completed-id 0)
      (with-temporary-function
          ('nshell.application::wait-for-job
           (lambda (job-id registry job-monitor)
             (declare (ignore registry job-monitor))
             (expect active-id :to-equal job-id)
             (values (nshell.domain.job-control:monitor-find-job monitor job-id) 7)))
        (assert-builtin-call (context "wait" nil)
          :code 7
          :output-null t))))

  (it "kill-lists-signals-and-rejects-invalid-options"
    "kill exposes its signal table and reports malformed options consistently."
    (let ((context (make-test-builtins-context)))
      (assert-builtin-call (context "kill" '("-l"))
        :code 0
        :contains '("HUP" "TERM" "WINCH"))
      (assert-builtin-call (context "kill" '("--signal"))
        :code 1
        :output (format nil "kill: option requires an argument -- signal~%"))
      (assert-builtin-call (context "kill" '("--signal=unknown"))
        :code 1
        :output (format nil "kill: invalid signal~%"))
      (assert-builtin-call (context "kill" '("-unknown"))
        :code 1
        :output (format nil "kill: unknown option: -unknown~%"))))

  (it "wait-and-kill-report-missing-targets"
    "wait and kill preserve deterministic diagnostics for unresolved targets."
    (let ((context (make-test-builtins-context)))
      (assert-builtin-call (context "wait" '("%99"))
        :code 1
        :output (format nil "wait: no such job: %99~%"))
      (assert-builtin-call (context "kill" nil)
        :code 1
        :contains '("usage: kill"))
      (assert-builtin-call (context "kill" '("%99"))
        :code 1
        :output (format nil "kill: no such process or job: %99~%"))))

  (it "kill-parser-normalizes-signals-and-preserves-targets"
    "The kill parser accepts signal names, numbers, and the POSIX end-of-options marker."
    (multiple-value-bind (signal targets list-signals-p parse-error)
        (nshell.application::%parse-kill-arguments
         '("-HUP" "--signal=SIGTERM" "--" "-9" "%2"))
      (expect :sigterm :to-equal signal)
      (expect '("-9" "%2") :to-equal targets)
      (expect list-signals-p :to-be-falsy)
      (expect parse-error :to-be-null))
    (dolist (designator '("TERM" "SIGTERM"))
      (expect :sigterm :to-equal
              (nshell.application::%parse-signal-designator designator)))
    (expect 15 :to-equal
            (nshell.application::%parse-signal-designator "15"))
    (multiple-value-bind (signal targets list-signals-p parse-error)
        (nshell.application::%parse-kill-arguments '("-l" "123"))
      (expect :sigterm :to-equal signal)
      (expect '("123") :to-equal targets)
      (expect list-signals-p :to-be-truthy)
      (expect parse-error :to-be-null)))

  (it "job-selector-parsers-distinguish-pids-and-job-specs"
    "Job parsing accepts positive PIDs, rejects malformed integers, and resolves job selectors."
    (let* ((context (make-test-builtins-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (job-id (nshell.domain.job-control:monitor-add-job
                    monitor (make-test-job 0 "sleep" :pids '(321)))))
      (expect 321 :to-equal
              (nshell.application::%parse-positive-integer "321"))
      (dolist (value '("0" "-1" "" "3x" nil))
        (expect nil :to-equal
                (nshell.application::%parse-positive-integer value)))
      (expect job-id :to-equal
              (nshell.application::%find-job-id-by-pid monitor 321))
      (expect job-id :to-equal
              (nshell.application::%resolve-wait-job-id monitor "321"))
      (expect job-id :to-equal
              (nshell.application::%resolve-wait-job-id monitor
                                                         (format nil "~a" job-id)))
      (expect nil :to-equal
              (nshell.application::%resolve-kill-job-id monitor "%99"))))

  (it "job-helper-contracts-cover-empty-and-completed-selections"
    "Job helpers distinguish current, active, completed, and missing selectors."
    (let* ((context (make-test-builtins-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (active-id (nshell.domain.job-control:monitor-add-job
                       monitor (make-test-job 0 "active" :pids '(321))))
           (completed-id (nshell.domain.job-control:monitor-add-job
                          monitor (make-test-job 0 "done" :pids '(654)))))
      (nshell.domain.job-control:complete-job monitor completed-id 0)
      (expect "current" :to-equal
              (nshell.application::%job-spec-label nil))
      (expect "x" :to-equal
              (nshell.application::%job-spec-label '("x")))
      (expect (format nil "fg: no such job: current~%") :to-equal
              (nshell.application::%missing-job-output "fg" "current"))
      (expect active-id :to-equal
              (nshell.application::%resolve-job-id monitor nil
                                                     :active-only-p t))
      (expect nil :to-equal
              (nshell.application::%resolve-job-id monitor
                                                     (list (format nil "~a" completed-id))
                                                     :active-only-p t))
      (multiple-value-bind (selected missing)
          (nshell.application::%select-job-listings monitor nil)
        (expect 1 :to-equal (length selected))
        (expect nil :to-equal missing))
      (multiple-value-bind (selected missing)
          (nshell.application::%select-job-listings
           monitor (list (format nil "~a" active-id) "%99"))
        (expect 1 :to-equal (length selected))
        (expect '("%99") :to-equal missing))
      (expect nil :to-equal
              (nshell.application::%find-job-id-by-pid monitor 999))
      (expect active-id :to-equal
              (nshell.application::%resolve-wait-job-id monitor nil))
      (expect nil :to-equal
              (nshell.application::%resolve-wait-job-id monitor ""))
      (expect nil :to-equal
              (nshell.application::%resolve-wait-job-id monitor "999"))))

  (it "kill-parser-covers-option-forms-and-end-of-options"
    "kill accepts every supported signal option form and rejects malformed values."
    (dolist (args '(("-s" "HUP" "123")
                    ("--signal" "SIGWINCH" "123")
                    ("--signal=9" "123")
                    ("-9" "123")
                    ("--" "-bogus")))
      (multiple-value-bind (signal targets list-signals-p parse-error)
          (nshell.application::%parse-kill-arguments args)
        (expect signal :to-be-truthy)
        (expect targets :to-be-truthy)
        (expect list-signals-p :to-be-falsy)
        (expect parse-error :to-be-null)))
    (multiple-value-bind (signal targets list-signals-p parse-error)
        (nshell.application::%parse-kill-arguments '("-s" "unknown"))
      (declare (ignore signal targets list-signals-p))
      (expect (format nil "kill: invalid signal~%") :to-equal parse-error))
    (multiple-value-bind (signal targets list-signals-p parse-error)
        (nshell.application::%parse-kill-arguments '("-"))
      (expect :sigterm :to-equal signal)
      (expect '("-") :to-equal targets)
      (expect list-signals-p :to-be-falsy)
      (expect parse-error :to-be-null)))

  (it "kill-dispatches-pids-jobs-and-reports-signal-errors"
    "kill sends numeric targets, resolves job targets, and normalizes failures."
    (let* ((context (make-test-builtins-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (job-id (nshell.domain.job-control:monitor-add-job
                    monitor (make-test-job 0 "sleep" :pids '(321))))
           (seen nil))
      (with-temporary-function
          ('nshell.infrastructure.acl:kill-process
           (lambda (pid signal)
             (push (list pid signal) seen)))
        (assert-builtin-call (context "kill" '("321"))
          :code 0
          :output-empty t)
        (expect '((321 :sigterm)) :to-equal seen))
      (with-temporary-function
          ('nshell.application::signal-job
           (lambda (id signal job-monitor process-registry)
             (declare (ignore signal job-monitor process-registry))
             (= id job-id)))
        (assert-builtin-call (context "kill" (list (format nil "%~d" job-id)))
          :code 0
          :output-empty t))
      (with-temporary-function
          ('nshell.application::signal-job
           (lambda (id signal job-monitor process-registry)
             (declare (ignore id signal job-monitor process-registry))
             nil))
        (assert-builtin-call (context "kill" (list (format nil "%~d" job-id)))
          :code 1
          :output (format nil "kill: no such process or job: %~d~%" job-id)))
      (with-temporary-function
          ('nshell.infrastructure.acl:kill-process
           (lambda (pid signal)
             (declare (ignore pid signal))
             (error "permission denied")))
        (assert-builtin-call (context "kill" '("999"))
          :code 1
          :output (format nil "kill: 999: permission denied~%")))))

  (it "kill-reports-mixed-target-results-and-wait-reports-all-missing-specs"
    "kill keeps processing after one target fails and wait reports every missing selector."
    (let ((context (make-test-builtins-context)))
      (with-temporary-function
          ('nshell.infrastructure.acl:kill-process
           (lambda (pid signal)
             (declare (ignore signal))
             (if (= pid 123)
                 (error "unexpected pid")
                 nil)))
        (assert-builtin-call (context "kill" '("%99" "123"))
          :code 1
          :contains '("kill: no such process or job: %99"
                      "kill: 123: unexpected pid")))
      (assert-builtin-call (context "wait" '("%98" "%99"))
        :code 1
        :output (format nil "wait: no such job: %98~%wait: no such job: %99~%"))))

  (it "interactive-terminal-p-rejects-non-terminal-descriptors"
    "The terminal ACL returns NIL for descriptors that are not attached to a TTY."
    (expect (nshell.infrastructure.terminal:interactive-terminal-p 999999)
            :to-be nil))

  (it "type-mode-selects-the-most-specific-requested-mode"
    "type mode selection keeps the option precedence explicit and deterministic."
    (labels ((mode (&rest flags)
               (let ((options (nshell.application::%make-type-options)))
                 (dolist (flag flags)
                   (ecase flag
                     (:query (setf options (nshell.application::%type-options-with options :query)))
                     (:path (setf options (nshell.application::%type-options-with options :path)))
                     (:force-path (setf options (nshell.application::%type-options-with options :force-path)))
                     (:type (setf options (nshell.application::%type-options-with options :type)))))
                 (nshell.application::%builtin-type-mode options))))
      (expect :default :to-equal (mode))
      (expect :type :to-equal (mode :type))
      (expect :force-path :to-equal (mode :path :force-path))
      (expect :path :to-equal (mode :path :type))
      (expect :query :to-equal (mode :query :path :force-path :type)))))
