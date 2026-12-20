(in-package #:nshell/test)

(describe "doctor command"
  (it "safe mode skips startup side effects and provider checks"
    (:tags '(:doctor))
    (host-kit:with-temporary-directory (root)
      (let* ((config (merge-pathnames "config/" root))
             (marker (merge-pathnames "executed" root))
             (calls 0)
             (status nil)
             (nshell::*main-exit-function* (lambda (&key unix-status) (setf status unix-status))))
        (%safe-test-write-file (merge-pathnames "init.lisp" (%safe-test-config-directory config))
                               (format nil "(touch ~s)" (namestring marker)))
        (with-safe-test-process-environment (("XDG_CONFIG_HOME" (namestring config))
                                             ("NSHELL_SAFE" "1"))
          (with-safe-session-state ()
            (with-process-safe-mode (nil)
              (with-temporary-functions
                  (('nshell::%current-process-arguments (lambda () '("doctor")))
                   ('nshell.infrastructure.terminal:terminal-control-sequences-supported-p (lambda () nil))
                   ('nshell.feature.assistant:assistant-provider-check
                    (lambda (&rest args) (declare (ignore args)) (incf calls)
                      (list :ok-p t :checks nil))))
                (let ((*error-output* (make-string-output-stream)))
                  (let ((output (with-output-to-string (*standard-output*) (nshell::main))))
                    (expect 0 :to-equal status)
                    (expect (probe-file marker) :to-be-null)
                    (expect 0 :to-equal calls)
                    (expect (search "safe mode" output :test #'char-equal) :to-be-truthy)
                    (expect (search "configuration" output :test #'char-equal) :to-be-truthy)
                    (expect (search "AI" output) :to-be-truthy))
                  (sb-posix:setenv "NSHELL_SAFE" "0" 1)
                  (let ((*standard-output* (make-broadcast-stream))) (nshell::main))
                  (expect (probe-file marker) :to-be-truthy)
                  (expect 3 :to-equal calls)))))))))

  (it "suggests commands accepted by the builtins"
    (:tags '(:doctor))
    (let ((nshell.application:*bind-table-handler* #'nshell.presentation::bind-dispatch-handler)
          (nshell.presentation::*input-dispatch-bindings* (make-hash-table :test #'eq))
          (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test #'eq))
          (context (nshell.application:make-shell-context)))
      (nshell.presentation::input-dispatch-reset-bindings)
      (dolist (case '(((:abbr-shadows "gs") "abbr --erase gs")
                      ((:alias-cycle "loop") "alias --erase loop")
                      ((:key-conflict "ctrl-a" :old :new) "bind -e ctrl-a")
                      ((:key-erased "ctrl-a" :old) "bind --reset")
                      ((:key-invalid "ctrl-a" :bad) "bind --reset")
                      ((:command-missing "ctrl-a" "missing") "bind -e ctrl-a")))
        (expect (search (second case) (third (nshell.presentation::%doctor-problem-row (first case))))
                :to-be-truthy))
      (dolist (call '((nshell.application::%builtin-abbr "--erase" "gs")
                      (nshell.application::%builtin-alias "--erase" "loop")
                      (nshell.application::%builtin-bind "-e" "ctrl-a")
                      (nshell.application::%builtin-bind "--reset")))
        (expect 0 :to-equal (nth-value 1 (funcall (first call) context (rest call)))))))

  (it "reserves doctor and leaves paths to the script runner"
    (:tags '(:doctor))
    (expect (nshell.feature.command-line:find-subcommand "doctor") :to-be-truthy)
    (expect (nshell.feature.command-line:find-subcommand "./doctor") :to-be-null)
    (let ((calls nil))
      (with-temporary-functions
          (('nshell.presentation:run-doctor
            (lambda (&rest arguments) (push (cons :doctor arguments) calls) 41))
           ('nshell.presentation:run-repl-script
            (lambda (path arguments) (push (list path arguments) calls) 42)))
        (expect 41 :to-equal (%bug-report-main '("doctor")))
        (expect 42 :to-equal (%bug-report-main '("./doctor")))
        (expect 42 :to-equal (%bug-report-main '("--" "doctor")))
        (expect (list (list "doctor" nil) (list "./doctor" nil) (list :doctor))
                :to-equal calls))))

  (it "rejects unknown arguments without running checks"
    (:tags '(:doctor))
    (let ((called nil))
      (with-temporary-functions
          (('nshell.presentation:run-doctor
            (lambda (&rest args) (declare (ignore args)) (setf called t) 0)))
        (let ((*error-output* (make-broadcast-stream)))
          (expect 1 :to-equal (nshell::%run-doctor '("bad")))))
      (expect called :to-be-null)))

  (it "shows each provider and configuration findings"
    (:tags '(:doctor))
    (let ((providers nil))
      (with-temporary-functions
          (('nshell.presentation::initialize-repl-state
            (lambda (&rest args) (declare (ignore args))))
           ('nshell.presentation::doctor-key-facts
            (lambda () '((:overwritten "ctrl-a" :move-cursor-start :redraw))))
           ('nshell.feature.assistant:assistant-provider-check
            (lambda (provider)
              (push provider providers)
              (list :provider provider :ok-p t :checks nil))))
        (let ((output (with-output-to-string (*standard-output*)
                        (nshell.presentation:run-doctor))))
          (expect (search "ctrl-a" output) :to-be-truthy)
          (expect (search "bind --reset" output) :to-be-truthy)
          (expect 3 :to-equal (length providers))))))

  (it "loads the startup configuration and diagnoses its state"
    (:tags '(:doctor))
    (host-kit:with-temporary-directory (root)
      (let* ((path (merge-pathnames "init.lisp" root))
             (nshell.infrastructure.persistence::*config-file-path-override* path)
             (nshell.application:*safe-mode-p* nil)
             (nshell.presentation::*vi-mode-enabled* nil)
             (nshell.presentation::*input-dispatch-bindings* (make-hash-table :test #'eq))
             (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test #'eq)))
        (%bug-report-write-file path (format nil "(echo init-marker)~%(abbr -a ls expanded)~%(alias aa bb)~%(alias bb aa)~%(bind ctrl-a redraw)~%"))
        (nshell.presentation::input-dispatch-reset-bindings)
        (nshell.presentation::with-fresh-repl-state-tables
          (with-temporary-functions
              (('nshell.presentation::%doctor-command-path
                (lambda (name) (when (string= name "ls") "/fixture/ls")))
               ('nshell.infrastructure.terminal:terminal-control-sequences-supported-p (lambda () nil))
               ('nshell.feature.assistant:assistant-provider-check
                (lambda (provider) (list :provider provider :ok-p t :checks nil))))
            (let ((output (with-output-to-string (*standard-output*)
                            (nshell.presentation:run-doctor))))
              (expect (search "abbr ls hides" output) :to-be-truthy)
              (expect (search "alias aa belongs to a cycle" output) :to-be-truthy)
              (expect (search "key ctrl-a overrides" output) :to-be-truthy))
            (let ((errors (make-string-output-stream)))
              (let* ((*error-output* errors)
                     (output (with-output-to-string (*standard-output*)
                               (nshell.presentation:run-doctor :json-p t))))
                (expect (gethash "checks" (json-kit:parse output)) :to-be-truthy)
                (expect (search "init-marker" (get-output-stream-string errors)) :to-be-truthy))))))))

  (it "outputs JSON without prompting for a terminal key"
    (:tags '(:doctor))
    (with-temporary-functions
        (('nshell.presentation::initialize-repl-state (lambda (&rest args) (declare (ignore args))))
         ('nshell.presentation::%doctor-facts (lambda () nil))
         ('nshell.feature.assistant:assistant-provider-check
          (lambda (provider) (list :provider provider :ok-p t :checks nil))))
      (let* ((text (with-output-to-string (*standard-output*)
                     (nshell.presentation:run-doctor :json-p t)))
             (json (json-kit:parse text)))
        (expect 4 :to-equal (length (gethash "checks" json)))
        (expect (search "Press Alt-Left" text) :to-be-null))))

  (it "reports the terminal key and restores terminal mode"
    (:tags '(:doctor))
    (let ((restored nil))
      (with-temporary-functions
          (('nshell.infrastructure.terminal:terminal-control-sequences-supported-p (lambda () t))
           ('nshell.infrastructure.terminal:enable-raw-mode (lambda (&rest args) (declare (ignore args))))
           ('nshell.infrastructure.terminal:restore-terminal-mode
            (lambda (&rest args) (declare (ignore args)) (setf restored t)))
           ('nshell.infrastructure.terminal:read-key-event
            (lambda (&rest args) (declare (ignore args)) (nshell.domain.input:make-key-event :alt-left))))
        (let ((*standard-output* (make-broadcast-stream)))
          (expect :ok :to-equal (first (nshell.presentation::%doctor-terminal-row nil))))
        (expect restored :to-be-truthy)))))

(describe "doctor knowledge base"
  (it "joins configuration facts and detects alias cycles"
    (:tags '(:doctor))
    (let ((problems
            (nshell.feature.kb::doctor-problems
             '((:abbr "gs") (:command-on-path "gs")
               (:alias-target "a" "b") (:alias-target "b" "a")
               (:alias-target "c" "missing")
               (:key-overwritten "ctrl-a" "beginning-of-line" "redraw")
               (:key-erased "ctrl-b" "backward-char")))))
      (expect (member '(:abbr-shadows "gs") problems :test #'equal) :to-be-truthy)
      (expect (member '(:alias-cycle "a") problems :test #'equal) :to-be-truthy)
      (expect (member '(:alias-cycle "c") problems :test #'equal) :to-be-null)
      (expect (member '(:key-conflict "ctrl-a" "beginning-of-line" "redraw")
                      problems :test #'equal) :to-be-truthy)
      (expect (member '(:key-erased "ctrl-b" "backward-char") problems :test #'equal)
              :to-be-truthy))))

(describe "doctor key diagnostics"
  (it "resolves bound command heads and reports real missing or invalid bindings"
    (:tags '(:doctor))
    (with-repl-test-state
      (let ((nshell.presentation::*input-dispatch-bindings* (make-hash-table :test #'eq))
            (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test #'eq)))
        (nshell.presentation::input-dispatch-reset-bindings)
        (nshell.presentation::input-dispatch-set-binding "ctrl-o" "cd x" t)
        (nshell.presentation::input-dispatch-set-binding "ctrl-p" "clear-input")
        (nshell.presentation::input-dispatch-set-binding "ctrl-k" "alias-name arg" t)
        (nshell.presentation::input-dispatch-set-binding "ctrl-l" "function-name arg" t)
        (nshell.presentation::input-dispatch-set-binding "ctrl-c" "missing-command arg" t)
        (setf (gethash :ctrl-b nshell.presentation::*input-dispatch-bindings*) :invalid-action
              (gethash "alias-name" nshell.presentation::*aliases*) "echo alias"
              (gethash "function-name" nshell.presentation::*functions*) '(lambda ()))
        (with-temporary-functions
            (('nshell.presentation::%doctor-command-path (lambda (name) (declare (ignore name)) nil)))
          (let ((problems (nshell.feature.kb:doctor-problems (nshell.presentation::%doctor-facts))))
            (expect (member '(:key-invalid "ctrl-b" :invalid-action) problems :test #'equal) :to-be-truthy)
            (expect (member '(:command-missing "ctrl-c" "missing-command arg") problems :test #'equal) :to-be-truthy)
            (dolist (key '("ctrl-o" "ctrl-p" "ctrl-k" "ctrl-l"))
              (expect (find key (remove :command-missing problems :key #'first :test-not #'eq)
                            :key #'second :test #'equal) :to-be-null)))))))

  (it "compares user changes with the defaults"
    (:tags '(:doctor))
    (let ((nshell.presentation::*input-dispatch-bindings* (make-hash-table :test #'eq))
          (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test #'eq)))
      (nshell.presentation::input-dispatch-reset-bindings)
      (expect nil :to-equal (nshell.presentation::doctor-key-facts))
      (nshell.presentation::input-dispatch-set-binding "ctrl-a" "redraw")
      (expect (member :overwritten (nshell.presentation::doctor-key-facts)
                      :key #'first) :to-be-truthy)
      (nshell.presentation::input-dispatch-erase-binding "ctrl-b")
      (expect (member :erased (nshell.presentation::doctor-key-facts)
                      :key #'first) :to-be-truthy)))

  (it "reports invalid actions while retaining command bindings"
    (:tags '(:doctor))
    (let ((nshell.presentation::*input-dispatch-bindings* (make-hash-table :test #'eq))
          (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test #'eq)))
      (nshell.presentation::input-dispatch-reset-bindings)
      (setf (gethash :ctrl-a nshell.presentation::*input-dispatch-bindings*) :invalid-action)
      (nshell.presentation::input-dispatch-set-binding "ctrl-b" "external-command" t)
      (let ((facts (nshell.presentation::doctor-key-facts)))
        (expect (member :invalid facts :key #'first) :to-be-truthy)
        (expect (member :command facts :key #'first) :to-be-truthy)))))
