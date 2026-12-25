(in-package #:nshell/test)

(describe "short diagnostics hide unavailable fixes"
  (it "does not retain an unshown correction for Alt-Enter"
    (:tags '(:ui2-clear))
    (with-repl-test-state
      (with-prompt-format-environment '(("NSHELL_DIAGNOSTIC" . "short"))
        (with-temporary-functions
            (('nshell.presentation::%repl-known-command-names (lambda () (list "git"))))
          (setf nshell.presentation::*input-state*
                (nshell.presentation:make-input-state :buffer "gti status" :cursor-pos 10))
          (let ((output (with-output-to-string (*error-output*)
                          (capture-process-output-event :execute))))
            (expect (search "nshell: Unknown command: gti" output) :to-be-truthy)
            (expect (search "did you mean" output) :to-be-null)
            (expect (nshell.presentation::input-state-pending-fix
                     nshell.presentation::*input-state*) :to-be-null)))))))

(describe "short interactive missing command diagnostics"
  (it "formats each missing pipeline stage without changing batch diagnostics"
    (:tags '(:ui2-fish))
    (with-repl-test-state
      (with-prompt-format-environment '(("NSHELL_DIAGNOSTIC" . "short"))
        (with-temporary-functions
            (('nshell.presentation::%repl-known-command-names (lambda () nil)))
          (setf nshell.presentation::*input-state*
                (nshell.presentation:make-input-state :buffer "nshell_missing_a | nshell_missing_b" :cursor-pos 35))
          (let ((output (with-output-to-string (*error-output*)
                          (capture-process-output-event :execute))))
            (expect (search "nshell: Unknown command: nshell_missing_a" output) :to-be-truthy)
            (expect (search "nshell: Unknown command: nshell_missing_b" output) :to-be-truthy)
            (expect (search "E_COMMAND_NOT_FOUND" output) :to-be-null))
          (let ((output (nshell.presentation::noninteractive-missing-command-message
                         "nshell_missing_a" nil)))
            (expect (search "E_COMMAND_NOT_FOUND" output) :to-be-truthy)))))))
(describe "error diagnostic values" (it "preserves a missing message and fix rule" (let* ((fix (nshell.domain.diagnostics:make-diagnostic-fix :input "echo panel-test" :why "rewrite" :rule "diagnose/typo")) (diagnostic (nshell.domain.diagnostics:make-error-diagnostic :code "E_PARSE" :message nil :span (list 2 3) :example nil :fixes (list fix)))) (expect (nshell.domain.diagnostics:error-diagnostic-code diagnostic) :to-equal "E_PARSE") (expect (nshell.domain.diagnostics:error-diagnostic-message diagnostic) :to-be-null) (expect (nshell.domain.diagnostics:error-diagnostic-span diagnostic) :to-equal (list 2 3)) (expect (nshell.domain.diagnostics:diagnostic-fix-rule (first (nshell.domain.diagnostics:error-diagnostic-fixes diagnostic))) :to-equal "diagnose/typo"))))
(describe "error diagnostic rendering" (it "marks wide source and visualizes control characters" (let* ((source (format nil "a界~cx" (code-char 27))) (diagnostic (nshell.domain.diagnostics:make-error-diagnostic :code "E_PARSE" :message "bad" :span (list 1 1))) (lines (nshell.presentation::format-error-diagnostic-lines diagnostic source 80))) (expect (first lines) :to-equal "✗ bad  E_PARSE") (expect (second lines) :to-equal "  a界␛x") (expect (third lines) :to-equal "   ^^"))) (it "prints only code when message is missing" (expect (first (nshell.presentation::format-error-diagnostic-lines (nshell.domain.diagnostics:make-error-diagnostic :code "E_PARSE") "" 80)) :to-equal "✗ E_PARSE")))
(describe "reader diagnostic conversion" (it "preserves the cause and input span" (let* ((condition (make-condition (quote nshell.domain.parsing:sexp-reader-error) :source-span (list 1 3) :source-map nil :cause (make-condition (quote simple-error) :format-control "bad input" :format-arguments nil))) (diagnostic (nshell.presentation::condition-error-diagnostic condition "abcd"))) (expect (nshell.domain.diagnostics:error-diagnostic-code diagnostic) :to-equal "E_PARSE") (expect (nshell.domain.diagnostics:error-diagnostic-message diagnostic) :to-equal "bad input") (expect (nshell.domain.diagnostics:error-diagnostic-span diagnostic) :to-equal (list 1 2)))))
(describe "source file diagnostic" (it "shows the source file and its location" (with-short-temporary-path (path) (with-open-file (stream path :direction :output) (format stream "first~%(+ 1)~%")) (let* ((condition (make-condition (quote nshell.domain.parsing:sexp-reader-error) :source-path path :source-span (list 6 7) :source-map nil :cause (make-condition (quote simple-error) :format-control "bad input" :format-arguments nil))) (lines (nshell.presentation::format-condition-diagnostic-lines condition "fallback" 80)) (output (format nil "~{~a~^~%~}" lines))) (expect (search (format nil "~a:2:1" (namestring path)) output) :to-be-truthy) (expect (search "(+ 1)" output) :to-be-truthy) (expect (search "^" output) :to-be-truthy)))))
(describe "diagnostic fix input" (it "requests a safety check without executing or inserting" (let ((state (nshell.presentation:make-input-state :buffer "" :pending-fix "echo panel-test"))) (multiple-value-bind (next output) (nshell.presentation:reduce-input-state state (nshell.domain.input:make-key-event :alt-enter)) (expect output :to-be :apply-diagnostic-fix) (expect (nshell.presentation:input-state-buffer next) :to-equal "")))) (it "invalidates a fix after editing" (let ((state (nshell.presentation:make-input-state :buffer "" :pending-fix "echo panel-test"))) (multiple-value-bind (edited output) (nshell.presentation:reduce-input-state state (nshell.domain.input:make-key-event :char #\x)) (declare (ignore output)) (multiple-value-bind (next action) (nshell.presentation:reduce-input-state edited (nshell.domain.input:make-key-event :alt-enter)) (declare (ignore next)) (expect action :to-be :suggest-update))))))
(describe "diagnostic fix safety" (it "installs safe input only after classification" (with-repl-test-state (setf nshell.presentation::*input-state* (nshell.presentation:make-input-state :pending-fix "echo panel-test")) (nshell.presentation::%apply-diagnostic-fix) (expect (nshell.presentation:input-state-buffer nshell.presentation::*input-state*) :to-equal "echo panel-test"))) (it "rejects an unreadable candidate" (with-repl-test-state (setf nshell.presentation::*input-state* (nshell.presentation:make-input-state :pending-fix "(")) (nshell.presentation::%apply-diagnostic-fix) (expect (nshell.presentation:input-state-buffer nshell.presentation::*input-state*) :to-equal ""))))
(describe "repl diagnostic fix" (it "retains a single rewrite after a failed command" (with-repl-test-state (with-stable-repl-prompt () (with-fixed-terminal-size (24 80) (with-repl-input-state (:buffer "(echo ,(list 1 2))" :cursor-pos 18) (capture-process-output-event :execute) (progn (expect (nshell.presentation::input-state-pending-fix nshell.presentation::*input-state*) :to-equal "(echo ,@(list 1 2))") (multiple-value-bind (next event) (nshell.presentation:reduce-input-state nshell.presentation::*input-state* (nshell.domain.input:make-key-event :alt-enter)) (setf nshell.presentation::*input-state* next) (capture-process-output-event event) (expect (nshell.presentation:input-state-buffer nshell.presentation::*input-state*) :to-equal "(echo ,@(list 1 2))") (expect nshell.presentation::*last-exit-code* :to-equal 1)))))))))
(describe "reader fix" (it "offers a splice for a list argument" (with-repl-test-state (with-stable-repl-prompt () (with-fixed-terminal-size (24 80) (with-repl-input-state (:buffer "(echo ,(list 1 2))" :cursor-pos 18) (capture-process-output-event :execute) (expect (nshell.presentation::input-state-pending-fix nshell.presentation::*input-state*) :to-equal "(echo ,@(list 1 2))")))))))
(describe "missing command diagnostic" (it "offers the typo fix" (with-repl-test-state (with-temporary-functions (((quote nshell.presentation::%repl-known-command-names) (lambda () (list "git")))) (setf nshell.presentation::*input-state* (nshell.presentation:make-input-state :buffer "gti status" :cursor-pos 10)) (let ((output (with-output-to-string (*error-output*) (capture-process-output-event :execute)))) (expect (search "E_COMMAND_NOT_FOUND" output) :to-be-truthy) (expect (nshell.presentation::input-state-pending-fix nshell.presentation::*input-state*) :to-equal "git status"))))))
(describe "diagnostic example" (it "shows the example for an incomplete where comparison" (with-repl-test-state (let ((output (with-output-to-string (*standard-output*) (let ((*error-output* *standard-output*)) (nshell.presentation::%execute-command-line "(-> (jobs) (where (< :id)))"))))) (expect (search "E_PARSE" output) :to-be-truthy) (expect (search "例: (where (< :id 3))" output) :to-be-truthy)))))
(describe "diagnostic rendering example"
  (it "renders the example label" (let* ((diagnostic (nshell.domain.diagnostics:make-error-diagnostic :code "E_PARSE" :example "(where (< :id 3))")) (lines (nshell.presentation::format-error-diagnostic-lines diagnostic "" 80))) (expect (member "  例: (where (< :id 3))" lines :test (function equal)) :to-be-truthy)))
  (it "keeps a rewrite hint together when the header wraps"
    (let* ((diagnostic
             (nshell.domain.diagnostics:make-error-diagnostic
              :code "E_PARSE"
              :message "A bare-line command name cannot be an S-expression; use (| (echo hi) (tr a-z A-Z))."))
           (lines (nshell.presentation::format-error-diagnostic-lines
                   diagnostic "" 80)))
      (expect (list "✗ A bare-line command name cannot be an S-expression;"
                    "  use (| (echo hi) (tr a-z A-Z))."
                    "E_PARSE")
              :to-equal lines)
      (expect (every (lambda (line)
                       (<= (nshell.infrastructure.terminal:string-display-width line) 80))
                     lines)
              :to-be-truthy))))
(describe "end of line diagnostic" (it "marks an empty span after the last character" (let* ((diagnostic (nshell.domain.diagnostics:make-error-diagnostic :code "E_PARSE" :span (list 3 0))) (lines (nshell.presentation::format-error-diagnostic-lines diagnostic "abc" 80))) (expect lines :to-equal (list "✗ E_PARSE" "  abc" "     ^")))))
(describe "shared diagnostic fix" (it "returns the same correction in JSON and the REPL" (let* ((input "(echo ,(list 1 2))") (json-input (first (first (json-fixes (json-command input)))))) (with-repl-test-state (with-stable-repl-prompt () (with-fixed-terminal-size (24 80) (with-repl-input-state (:buffer input :cursor-pos (length input)) (capture-process-output-event :execute) (expect (nshell.presentation::input-state-pending-fix nshell.presentation::*input-state*) :to-equal json-input))))))))
(describe "multiple missing commands" (it "does not offer Alt-Enter when more than one diagnostic has fixes" (with-repl-test-state (with-temporary-functions (((quote nshell.presentation::%repl-known-command-names) (lambda () (list "git")))) (setf nshell.presentation::*input-state* (nshell.presentation:make-input-state :buffer "gti | gtj" :cursor-pos 9)) (let ((output (with-output-to-string (*error-output*) (capture-process-output-event :execute)))) (expect (nshell.presentation::input-state-pending-fix nshell.presentation::*input-state*) :to-be-null) (progn (expect (search "Alt-Enter" output) :to-be-null) (let ((first (search "did you mean" output))) (expect first :to-be-truthy) (expect (search "did you mean" output :start2 (1+ first)) :to-be-truthy))) (expect (search "gti: command not found" output) :to-be-truthy) (expect (search "gtj: command not found" output) :to-be-truthy))))))
(describe "batch missing command" (it "uses a diagnostic for a command supplied on stdin" (with-repl-test-state (with-temporary-functions (((quote nshell.presentation::%repl-known-command-names) (lambda () (list "git")))) (let ((output (with-output-to-string (*error-output*) (let ((*standard-input* (make-string-input-stream "gti status")) (*standard-output* (make-broadcast-stream))) (nshell.presentation:run-repl-batch :reset-state-p nil))))) (expect (search "E_COMMAND_NOT_FOUND" output) :to-be-truthy) (expect (search "did you mean git status" output) :to-be-truthy) (expect (search "Alt-Enter" output) :to-be-null))))))
(describe "script missing command" (it "shows the file and command diagnostic" (with-repl-test-state (with-temporary-functions (((quote nshell.presentation::%repl-known-command-names) (lambda () (list "git")))) (with-short-temporary-path (path) (with-open-file (stream path :direction :output) (write-line "gti status" stream)) (let ((output (with-output-to-string (*error-output*) (let ((*standard-output* (make-broadcast-stream))) (nshell.presentation:run-repl-script path))))) (expect (search "E_COMMAND_NOT_FOUND" output) :to-be-truthy) (expect (search (format nil "~a:1:1" (namestring path)) output) :to-be-truthy) (expect (search "Alt-Enter" output) :to-be-null)))))))
