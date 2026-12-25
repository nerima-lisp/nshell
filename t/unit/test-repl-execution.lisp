(in-package #:nshell/test)

(defclass repl-interactive-test-stream
    (sb-gray:fundamental-character-input-stream
     sb-gray:fundamental-character-output-stream) ())

(defmethod interactive-stream-p ((stream repl-interactive-test-stream)) t)
(progn
  (defmethod sb-gray:stream-write-char ((stream repl-interactive-test-stream) character) character)
  (describe "repl terminal capabilities"
    (it "detects once and retains the session capabilities"
      (with-repl-test-state
        (let ((calls 0) (expected (list :session-capabilities))
              (nshell.presentation::*terminal-capabilities* nil))
          (with-temporary-function
              ((quote nshell.infrastructure.terminal:detect-terminal-capabilities)
               (lambda (&rest ignored) (declare (ignore ignored)) (incf calls) expected))
            (nshell.presentation::initialize-repl-state :load-config-p nil :history-p nil :private-p t)
            (expect 1 :to-equal calls)
            (let ((symbol (find-symbol "*TERMINAL-CAPABILITIES*" :nshell.presentation)))
              (expect (and symbol (boundp symbol) (eq expected (symbol-value symbol))) :to-be-truthy))))))))

(describe "repl-tests"
  (it "restores vi mode after interactive and shell-command sessions"
    (let ((nshell.presentation::*vi-mode-enabled* nil)
          (nshell.presentation::*environment* (nshell.domain.environment:make-environment)))
      (with-temporary-functions
          (('nshell.presentation::initialize-repl-state
            (lambda (&rest ignored)
              (declare (ignore ignored))
              (setf nshell.presentation::*vi-mode-enabled* t)))
           ('nshell.presentation::install-interactive-terminal (lambda () nil))
           ('nshell.presentation::restore-interactive-terminal (lambda () nil))
           ('nshell.infrastructure.acl:run-shell-command
            (lambda (&rest ignored) (declare (ignore ignored)) 0)))
        (nshell.presentation:run-repl)
        (expect nshell.presentation::*vi-mode-enabled* :to-be-falsy)
        (nshell.presentation:run-repl-shell-command "true" nil)
        (expect nshell.presentation::*vi-mode-enabled* :to-be-falsy))))

  (it "repl-installed-terminal-controls-actual-runner-lifecycle"
    (dolist (scenario '(:success :install-failure :execution-failure))
      (with-repl-test-state
        (let* ((stream (make-instance 'repl-interactive-test-stream))
               (*standard-input* stream) (*standard-output* stream)
               (selected nil) (called nil) (restored nil) (caught nil) (code nil))
          (expect (interactive-stream-p stream) :to-be-truthy)
          (with-temporary-functions
              (('nshell.presentation::initialize-repl-state
                (lambda (&rest ignored) (declare (ignore ignored))))
               ('nshell.presentation::install-interactive-terminal
                (lambda () (not (eq scenario :install-failure))))
               ('nshell.presentation::restore-interactive-terminal
                (lambda () (setf restored t)))
               ('nshell.presentation::%call-with-cooked-terminal
                (lambda (thunk) (setf called t) (funcall thunk)))
               ;; A failing step is recovered (P0-4); the third failure at
               ;; the same place asks about --safe, and end of input ends it.
               ('nshell.presentation::%read-safe-reexec-answer
                (lambda () :eof))
               ('nshell.presentation::render-prompt-cont
                (lambda ()
                  (nshell.presentation::%execute-with-repl-shell-context
                   (lambda (context)
                     (declare (ignore context))
                     (setf selected nshell.application::*foreground-terminal-runner*)
                     (when selected (funcall selected (lambda () nil)))
                     (when (eq scenario :execution-failure)
                       (error "injected execution failure"))
                     (values nil 0)))
                  nshell.presentation::+repl-exit+)))
            (handler-case (setf code (nshell.presentation:run-repl))
              (error () (setf caught t))))
          (expect (not (null selected)) :to-equal (not (eq scenario :install-failure)))
          (expect called :to-equal (not (eq scenario :install-failure)))
          (expect restored :to-be-truthy)
          (expect caught :to-be-falsy)
          (expect code :to-equal (if (eq scenario :success) 0 1))
          (expect nshell.presentation::*interactive-terminal-installed-p* :to-be-falsy)))))

  (it "repl-failure-status-is-observed-by-next-command"
    (dolist (failure '(:parse :runtime))
      (with-repl-test-state
        (let ((nshell.presentation::*history-persistence-enabled-p* nil))
          (capture-standard-output
            (nshell.presentation::%execute-command-line "true")
            (ecase failure
              (:parse
               (let ((*error-output* *standard-output*))
                 (nshell.presentation::%execute-command-line "(echo ) ) (")))
              (:runtime
               (with-temporary-function
                   ('nshell.application:evaluate-reader-result-in-context
                    (lambda (context reader-result) (declare (ignore context reader-result)) (error "execution failed")))
                 (nshell.presentation::%execute-command-line "true")))))
          (expect (format nil "status:<~D,~D>" (if (eq failure :parse) 2 1)
                          (if (eq failure :parse) 2 1))
                  :to-equal
                  (string-trim '(#\Newline #\Return)
                               (capture-standard-output
                                 (nshell.presentation::%execute-command-line
                                  "printf 'status:<%s,%s>' $status $?"))))))))

  (it "repl-raw-reentry-failure-stops-editor-and-restores"
    (with-repl-test-state
      (let ((restored nil) (reentered nil) (continued nil) (code nil)
            (nshell.presentation::*history-persistence-enabled-p* nil))
        (with-temporary-functions
            (('nshell.presentation::initialize-repl-state
              (lambda (&rest ignored) (declare (ignore ignored))))
             ('nshell.presentation::install-interactive-terminal (lambda () t))
             ('nshell.presentation::restore-interactive-terminal
              (lambda () (setf restored t)))
             ('nshell.infrastructure.terminal:restore-terminal-mode
              (lambda (&optional fd &key preserve-snapshot-p)
                (declare (ignore fd preserve-snapshot-p))))
             ('nshell.infrastructure.terminal:enable-raw-mode
              (lambda (&optional fd)
                (declare (ignore fd))
                (setf reentered t)
                (error 'nshell.infrastructure.terminal:terminal-mode-operation-failed
                       :operation :enable :fd 0 :reason "injected reentry failure")))
             ('nshell.application:evaluate-reader-result-in-context
              (lambda (context reader-result) (declare (ignore context reader-result)) (nshell.presentation::%call-with-cooked-terminal (lambda () 0))))
             ('nshell.presentation::render-prompt-cont
              (lambda ()
                (let ((next (nshell.presentation::%execute-command-line "true")))
                  (when (functionp next)
                    (setf continued t))
                  next))))
          (capture-standard-output
            (let ((*error-output* *standard-output*))
              (setf code (nshell.presentation:run-repl)))))
        (expect reentered :to-be-truthy)
        (expect continued :to-be-falsy)
        (expect restored :to-be-truthy)
        (expect nshell.presentation::*running* :to-be-falsy)
        (expect 1 :to-equal code))))

  (it "repl-state-table-factories-use-their-declared-key-semantics"
    "Name tables compare string keys by content while process tables compare job ids by identity."
    (let ((name-table (nshell.presentation::%make-repl-name-table))
          (process-table (nshell.presentation::%make-repl-process-registry)))
      (setf (gethash (copy-seq "alias") name-table) :value
            (gethash 7 process-table) :process)
      (expect :value :to-equal (gethash "alias" name-table))
      (expect :process :to-equal (gethash 7 process-table))
      (expect nil :to-be (gethash "7" process-table))))
  (it "repl-state-tables-provide-independent-name-and-process-tables"
    "The REPL state starts with name tables, a function registry and a process registry."
    (multiple-value-bind (aliases abbreviations registry warnings processes)
        (nshell.presentation::%make-repl-state-tables)
      (expect (nshell.application:shell-function-registry-p registry) :to-be-truthy)
      (dolist (table (list aliases abbreviations (cdr warnings)))
        (expect 'equal :to-equal (hash-table-test table)))
      (expect 'eql :to-equal (hash-table-test processes))))

  (it "process-environment-boundaries-preserve-inheritance-and-overrides"
    "Environment ACLs expose the process values and prefer explicitly exported entries."
    (let* ((nshell.infrastructure.acl::*exported-environment* nil)
           (entries (nshell.infrastructure.acl:current-environment-entries))
           (entry (first entries))
           (separator (and entry (position #\= entry)))
           (name (and separator (subseq entry 0 separator)))
           (value (and separator (subseq entry (1+ separator)))))
      (expect entries :to-be-truthy)
      (expect (and name value) :to-be-truthy)
      (expect (equal value (nshell.infrastructure.acl:current-environment-value name))
              :to-be-truthy)
      (expect (or (pathnamep (nshell.infrastructure.acl:current-working-directory))
                  (stringp (nshell.infrastructure.acl:current-working-directory)))
              :to-be-truthy)
      (setf nshell.infrastructure.acl::*exported-environment* '("PATH=/custom"))
      (expect '("PATH=/custom") :to-equal
              (nshell.infrastructure.acl::%get-environment))))
  (it "repl-execute-expands-history-designator-before-parsing"
    "Interactive execution expands history references before parsing and persistence."
    (let ((persisted nil))
      (with-repl-test-state
        (history-kit:history-add
         nshell.presentation::*history*
         "echo from-history")
        (with-repl-input-state (:buffer "!!" :cursor-pos 2)
          (with-temporary-function
              ('nshell.infrastructure.persistence:append-history-entry
               (lambda (text)
                 (setf persisted text)))
            (capture-process-output-event :execute))))
      (expect "echo from-history" :to-equal persisted)))
  (it "private-repl-state-loads-history-without-assistant-exports"
    (with-repl-test-state
      (multiple-value-bind (history record)
          (nshell.infrastructure.persistence:history-record-add
           (history-kit:make-history) "stored command")
        (declare (ignore history))
        (let ((load-count 0)
              (export-count 0))
          (with-temporary-functions
              (('nshell.infrastructure.persistence:load-history-file
                (lambda (&key read-only-p)
                  (expect t :to-be read-only-p)
                  (incf load-count)
                  (list record record)))
               ('nshell.application:export-assistant-transcript
                (lambda (&rest arguments)
                  (declare (ignore arguments))
                  (incf export-count)))
               ('nshell.application:export-assistant-snapshot
                (lambda (&rest arguments)
                  (declare (ignore arguments))
                  (incf export-count))))
            (nshell.presentation::initialize-repl-state
             :load-config-p nil :history-p t :private-p t)
            (expect 1 :to-be load-count)
            (expect '("stored command")
                    :to-equal
                    (history-kit:history-entry-texts
                     (history-kit:history-entries
                      nshell.presentation::*history*)))
            (expect nil :to-be nshell.presentation::*assistant-session-id*)
            (expect nil :to-be
                    nshell.presentation::*history-persistence-enabled-p*)
            (setf nshell.presentation::*interactive-terminal-installed-p* t)
            (nshell.presentation::%export-prompt-state)
            (expect 0 :to-be export-count))))))
  (it "private-no-history-mode-skips-history-and-assistant-persistence"
    (with-repl-test-state
      (let ((load-count 0)
            (append-count 0)
            (export-count 0)
            (audit-count 0))
        (with-temporary-functions
            (('nshell.infrastructure.persistence:load-history-file
              (lambda (&key read-only-p)
                (declare (ignore read-only-p))
                (incf load-count)
                nil))
             ('nshell.infrastructure.persistence:append-history-entry
              (lambda (text)
                (declare (ignore text))
                (incf append-count)))
             ('nshell.presentation::execute-ast
              (lambda (ast)
                (declare (ignore ast))
                0))
             ('nshell.application:export-assistant-transcript
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (incf export-count)))
             ('nshell.application:export-assistant-snapshot
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (incf export-count)))
             ('nshell.feature.assistant:append-assistant-audit-entry
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (incf audit-count)))
             ('nshell.presentation::%assistant-context
              (lambda () nil))
             ('nshell.presentation::render-prompt-cont
              (lambda () nil))
             ('nshell.presentation::render-assistant-progress-panel
              (lambda (started-at)
                (declare (ignore started-at))
                nil)))
          (let ((nshell.presentation::*history-loading-enabled-p* nil))
            (nshell.presentation::initialize-repl-state
             :load-config-p nil :history-p nil :private-p t)
            (expect 0 :to-be load-count)
            (expect nil :to-be nshell.presentation::*assistant-session-id*)
            (expect nil :to-be
                    nshell.presentation::*history-persistence-enabled-p*)
            (nshell.presentation::%execute-complete-command nil "echo private")
            (expect 0 :to-be append-count)
            (setf nshell.presentation::*interactive-terminal-installed-p* t)
            (nshell.presentation::%export-prompt-state)
            (expect 0 :to-be export-count)
            (with-repl-input-state (:mode :ask-waiting
                                    :buffer "private question"
                                    :cursor-pos 16)
              (setf nshell.presentation::*assistant-request-kind* :ask
                    nshell.feature.assistant:*assistant-boundaries*
                      (nshell.feature.assistant:make-assistant-boundary-context
                       (nshell.feature.assistant:make-assistant-model-boundary
                        :start-fn (lambda () t)
                        :request-fn
                        (lambda (generation payload)
                          (declare (ignore generation payload))
                          t)
                        :poll-fn (lambda (generation)
                                   (declare (ignore generation))
                                   (values nil nil))
                        :stop-fn (lambda () t))))
              (expect
               (functionp
                (nshell.presentation::%process-ask-submit-output-event))
               :to-be-truthy)
              (expect 0 :to-be audit-count)))))))
  (it "private-history-loads-existing-without-changing-file"
    (with-repl-test-state
      (with-temporary-output-file (path :prefix "nshell-h05-history")
        (let ((nshell.infrastructure.persistence:*history-file-path-override* (pathname path))
              (nshell.presentation::*history-loading-enabled-p* t)
              (contents (format nil "# nshell-history-v3 111~%(:text ~S :timestamp 1 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)~%"
                                "echo H05_EXISTING_ENTRY" "/scenario/work")))
          (with-open-file (out path :direction :output :if-exists :supersede)
            (write-string contents out))
          (with-temporary-functions
              (('nshell.presentation::execute-ast (lambda (ast) (declare (ignore ast)) 0))
               ('nshell.presentation::render-prompt-cont (lambda () nil)))
            (nshell.presentation::initialize-repl-state
             :load-config-p nil :history-p t :private-p t)
            (expect '("echo H05_EXISTING_ENTRY") :to-equal
                    (history-kit:history-entry-texts
                     (history-kit:history-entries nshell.presentation::*history*)))
            (nshell.presentation::%execute-complete-command nil "echo \"$SCENARIO_PRIVATE\"")
            (expect '("echo H05_EXISTING_ENTRY") :to-equal
                    (history-kit:history-entry-texts
                     (history-kit:history-entries nshell.presentation::*history*)))
            (expect contents :to-equal (uiop:read-file-string path)))))))
  (it "private-cli-option-and-environment-select-private-mode"
    (multiple-value-bind (invocation usage-error-p)
        (nshell::%parse-cli-arguments '("--private" "--no-history"))
      (expect nil :to-be usage-error-p)
      (multiple-value-bind (interactive-p no-config-p config-path
                           no-history-p private-p)
          (nshell::%parsed-startup-options invocation)
        (expect t :to-be no-history-p)
        (expect t :to-be private-p)
        (let ((captured nil))
          (with-temporary-functions
              (('host-kit:getenv
                (lambda (name)
                  (and (string= name "NSHELL_HISTORY_PRIVATE") "1")))
               ('nshell::tty-p (lambda () t))
               ('nshell.presentation:run-repl
                (lambda (&key history-p private-p &allow-other-keys)
                  (setf captured (list history-p private-p))
                  0)))
            (nshell::%run-default-invocation
             :interactive-p interactive-p
             :load-config-p (not no-config-p)
             :config-path config-path
             :history-p (not no-history-p)
             :private-p private-p)
            (expect (list nil t) :to-equal captured)
            (setf captured nil)
            (nshell::%run-default-invocation :history-p nil)
            (expect (list nil t) :to-equal captured)
            (setf captured nil)
            (nshell::%run-default-invocation)
            (expect (list t t) :to-equal captured))))))
  (it "repl-execute-expands-history-designator-before-parsing"
    "Interactive execution expands history references before parsing and persistence."
    (let ((persisted nil))
      (with-repl-test-state
        (history-kit:history-add
         nshell.presentation::*history*
         "echo from-history")
        (with-repl-input-state (:buffer "!!" :cursor-pos 2)
          (with-temporary-function
              ('nshell.infrastructure.persistence:append-history-entry
               (lambda (text)
                 (setf persisted text)))
            (capture-process-output-event :execute))))
      (expect "echo from-history" :to-equal persisted)))
  (it "repl-editor-command-parser-preserves-quoted-and-escaped-arguments"
    "The editor command parser should retain quoted and escaped argument boundaries."
    (expect
      (list "emacs" "-nw" "file name" "--flag=value" "path with spaces" "trailing\\")
      :to-equal
      (nshell.presentation::%split-editor-command
       "emacs -nw \"file name\" \"--flag=value\" path\\ with\\ spaces trailing\\")))
  (it "repl-editor-command-argv-observes-editor-precedence-and-fallback"
    "The editor selection should honor environment precedence and recover from unusable values."
    (with-repl-test-state
      (repl-test-set-env "NSHELL_EDITOR" "")
      (repl-test-set-env "VISUAL" "")
      (repl-test-set-env "EDITOR" "nano")
      (expect (list "nano") :to-equal (nshell.presentation::%editor-command-argv))
      (repl-test-set-env "VISUAL" "vim -f")
      (expect (list "vim" "-f") :to-equal (nshell.presentation::%editor-command-argv))
      (repl-test-set-env "NSHELL_EDITOR" "emacs -nw")
      (expect (list "emacs" "-nw") :to-equal (nshell.presentation::%editor-command-argv))
      (repl-test-set-env "NSHELL_EDITOR" " ")
      (expect (list "vi") :to-equal (nshell.presentation::%editor-command-argv)))
    (with-repl-test-state
      (repl-test-set-env "NSHELL_EDITOR" "")
      (repl-test-set-env "VISUAL" "")
      (repl-test-set-env "EDITOR" "")
      (expect (list "vi") :to-equal (nshell.presentation::%editor-command-argv))))

  (it "repl-edit-command-replaces-input-from-external-editor"
    "The external editor replaces the input buffer with its saved contents."
    (with-repl-test-state
      (with-repl-input-state (:buffer "echo before" :cursor-pos 11)
        (with-temporary-function
            ((quote nshell.presentation::%editor-command-argv)
             (lambda () (list "fake-editor")))
          (with-temporary-function
              ((quote nshell.infrastructure.acl:run-external-exec)
               (lambda (command args)
                 (declare (ignore command))
                 (let ((path (car (last args))))
                   (with-open-file (stream path
                                           :direction :output
                                           :if-exists :supersede)
                     (write-line "echo edited" stream)))
                 0))
            (capture-process-output-event :edit-command)
            (expect "echo edited"
                    :to-equal
                    (nshell.presentation::input-state-buffer
                     nshell.presentation::*input-state*)))))))

  (it "repl-edit-command-passes-string-argv-to-run-external-exec"
    "The exec boundary requires string argv elements, so the temporary buffer
path must be converted from a pathname before being appended."
    (with-repl-test-state
      (with-repl-input-state (:buffer "echo before" :cursor-pos 11)
        (with-temporary-function
            ('nshell.presentation::%editor-command-argv
             (lambda () '("fake-editor")))
          (with-temporary-function
              ('nshell.infrastructure.acl:run-external-exec
               (lambda (command args)
                 (declare (ignore command))
                 (dolist (arg args)
                   (expect (stringp arg) :to-be-truthy))
                 (let ((path (car (last args))))
                   (with-open-file (stream path
                                           :direction :output
                                           :if-exists :supersede)
                     (write-line "echo edited" stream)))
                 0))
            (capture-process-output-event :edit-command))))))

  (it "repl-edit-command-reports-editor-exit-status"
    (with-repl-test-state
      (with-repl-input-state (:buffer "echo before" :cursor-pos 11)
        (with-temporary-function
            ('nshell.presentation::%editor-command-argv
             (lambda () '("fake-editor")))
          (with-temporary-function
              ('nshell.presentation::%run-external-editor
               (lambda (argv path)
                 (declare (ignore argv path))
                 7))
            (let ((output (capture-process-output-event :edit-command)))
              (expect (search "nshell: editor exited with status 7" output)
                      :to-be-truthy)))))))

  (it "repl-edit-command-reports-editor-errors"
    (with-repl-test-state
      (with-repl-input-state (:buffer "echo before" :cursor-pos 11)
        (with-temporary-function
            ('nshell.presentation::%editor-command-argv
             (lambda () '("fake-editor")))
          (with-temporary-function
              ('nshell.presentation::%run-external-editor
               (lambda (argv path)
                 (declare (ignore argv path))
                 (error "forced editor failure")))
            (let ((output (capture-process-output-event :edit-command)))
              (expect (search "nshell: editor failed: forced editor failure"
                              output)
                      :to-be-truthy)))))))

  (it "repl-for-loop-expands-in-values"
    "Interactive for loops expand variables in the in list before assignment."
    (with-repl-test-state
      (repl-test-set-env "FIRST" "alpha")
      (with-complete-command-line (result ast "for item in $FIRST beta; do echo $item; done")
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect (search "alpha" output) :to-be-truthy)
          (expect (search "beta" output) :to-be-truthy)
          (expect (search "$item" output) :to-be-falsy)))))

  (it "repl-execute-output-event-records-command-duration"
    "Interactive execution records the elapsed runtime through the output event path."
    (with-repl-test-state
      (with-repl-input-state (:buffer "echo done" :cursor-pos 9)
        (with-temporary-function
            ('nshell.infrastructure.persistence:append-history-entry
             (lambda (text)
               (declare (ignore text))))
          (with-temporary-function
              ('nshell.presentation::execute-ast
               (lambda (ignored-ast)
                 (declare (ignore ignored-ast))
                 (sleep 0.05)
                 0))
            (capture-process-output-event :execute))))
      (expect (integerp nshell.presentation::*last-command-duration-ms*) :to-be-truthy)
      (expect nshell.presentation::*last-command-duration-ms* :to-be-greater-than-or-equal 0)
      (expect 0 :to-equal nshell.presentation::*last-exit-code*)))

  (it "repl-execute-output-event-records-command-exit-code-in-history"
    "Interactive history entries retain the command exit status after execution."
    (with-repl-test-state
      (with-repl-input-state (:buffer "echo failed" :cursor-pos 11)
        (with-temporary-function
            ('nshell.infrastructure.persistence:append-history-entry
             (lambda (text)
               (declare (ignore text))))
          (with-temporary-function
              ('nshell.application:evaluate-reader-result-in-context
               (lambda (context reader-result) (declare (ignore context reader-result)) (values nil 7)))
            (capture-process-output-event :execute)
            (let ((entry (first
                          (history-kit:history-entries
                           nshell.presentation::*history*))))
              (expect "echo failed"
                      :to-equal
                      (history-kit:history-entry-text entry))
              (expect 7
                      :to-equal
                      (history-kit:history-entry-exit-code entry))))))))

  (it "repl-command-duration-allows-sub-millisecond-execution"
    "Sub-millisecond commands should be recorded as a non-negative integer duration."
    (expect 0 :to-equal (nshell.presentation::%elapsed-command-duration-ms 100 100))
    (expect (integerp (nshell.presentation::%elapsed-command-duration-ms 100 100)) :to-be-truthy))

  (it "repl-executes-user-function-in-current-context"
    "Interactive command execution should invoke user-defined functions."
    (with-repl-test-state
      (repl-test-define-function "hi" '("echo from-function"))
      (let ((ast (nshell.domain.parsing:make-command-node "hi" nil)))
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect (format nil "from-function~%") :to-equal output)))))

  (it "repl-expands-command-position-word"
    "Interactive foreground execution expands variables in command position before dispatch."
    (with-repl-test-state
      (repl-test-set-env "CMD" "echo")
      (with-complete-command-line (result ast "$CMD repl-word")
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect (format nil "repl-word~%") :to-equal output)))))

  (it "repl-rejects-multi-field-command-position-expansion"
    "Interactive foreground execution should not dispatch an ambiguous expanded command name."
    (with-repl-test-state
      (repl-test-set-env "CMD" "echo split")
      (with-complete-command-line (result ast "$CMD repl-word")
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 127 :to-equal code)
          (expect (format nil "nshell: $CMD: command name expansion produced 2 fields~%") :to-equal output)))))

  (it "repl-pipeline-feeds-builtin-output-to-read"
    "Interactive pipelines should feed builtin output into later builtin stages in-process."
    (with-repl-test-state
      (let ((ast (nshell.domain.parsing:make-pipeline-node
                  (list (nshell.domain.parsing:make-command-node "echo" (list "piped-value"))
                        (nshell.domain.parsing:make-command-node "read" (list "captured"))))))
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect "" :to-equal output)
          (expect "piped-value" :to-equal (repl-test-env "captured"))))))

  (it "repl-pipeline-feeds-function-output-to-read"
    "Interactive pipelines should pipe function output into builtin stages."
    (with-repl-test-state
      (repl-test-define-function "produce" '("echo function-value"))
      (let ((ast (nshell.domain.parsing:make-pipeline-node
                  (list (nshell.domain.parsing:make-command-node "produce" nil)
                        (nshell.domain.parsing:make-command-node "read" (list "captured"))))))
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect "" :to-equal output)
          (expect "function-value" :to-equal (repl-test-env "captured"))))))

  (it "repl-here-string-feeds-builtin-stdin"
    "Here-strings should feed interactive builtin stdin with a trailing newline."
    (with-repl-test-state
      (with-complete-command-line (result ast "read captured <<< inline-value")
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect "" :to-equal output)
          (expect "inline-value" :to-equal (repl-test-env "captured"))))))

  (it "repl-here-document-feeds-builtin-stdin"
    "Here-documents should feed interactive builtin stdin without adding bytes."
    (with-repl-test-state
      (with-complete-command-line (result ast (format nil "read captured << EOF~%inline-doc~%EOF"))
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect "" :to-equal output)
          (expect "inline-doc" :to-equal (repl-test-env "captured"))))))

  (it "repl-if-node-uses-contextual-pipeline-semantics"
    "Interactive control-flow bodies should use the application executor semantics."
    (with-repl-test-state
      (with-complete-command-line (result ast "if test ok = ok; then echo from-if | read captured; fi")
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect "" :to-equal output)
          (expect "from-if" :to-equal (repl-test-env "captured"))))))

  (it "repl-control-flow-expands-aliases-through-context"
    "Aliases should expand inside interactive control-flow execution."
    (with-repl-test-state
      (repl-test-define-alias "say" "echo aliased")
      (with-complete-command-line (result ast "if test ok = ok; then say value; fi")
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect (format nil "aliased value~%") :to-equal output)))))

  (it "repl-sequence-and-short-circuits-on-failure"
    "Interactive `&&` sequences should stop after the first failing command."
    (with-repl-test-state
      (with-complete-command-line (result ast "false && echo second")
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 1 :to-equal code)
          (expect "" :to-equal output)))))

  (it "repl-sequence-or-short-circuits-on-success"
    "Interactive `||` sequences should stop after the first successful command."
    (with-repl-test-state
      (with-complete-command-line (result ast "true || echo second")
        (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
        (multiple-value-bind (output code)
            (call-repl-execute-ast ast)
          (expect 0 :to-equal code)
          (expect "" :to-equal output)))))

  (it "repl-output-execution-handles-empty-input"
    "Executing an empty line clears command timing and resets the edit state."
    (with-repl-test-state
      (setf nshell.presentation::*last-command-duration-ms* 10)
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (with-repl-input-state (:buffer "" :cursor-pos 0)
            (let ((output (capture-process-output-event :execute)))
              (expect (search (format nil "~%") output) :to-be-truthy)
              (expect 0 :to-equal nshell.presentation::*last-exit-code*)
              (expect nshell.presentation::*last-command-duration-ms*
                      :to-be-null)
              (is-input-state nshell.presentation::*input-state*
                              :buffer ""
                              :cursor-pos 0)))))))

  (it "repl-output-execution-reports-history-expansion-errors"
    "History expansion failures should be rendered as command diagnostics."
    (with-repl-test-state
      (with-temporary-function
          ('nshell.domain.history:history-expand-line
           (lambda (&rest arguments)
             (declare (ignore arguments))
             (values nil "history failure")))
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-input-state (:buffer "echo" :cursor-pos 4)
              (let ((output (capture-process-output-event :execute)))
                (expect (search "history failure" output) :to-be-truthy)
                (expect 2 :to-equal nshell.presentation::*last-exit-code*)
                (is-input-state nshell.presentation::*input-state*
                                :buffer ""
                                :cursor-pos 0))))))))

  (it "repl-output-execution-reports-unexpected-errors"
    "Unexpected execution errors should reset the edit state with status one."
    (with-repl-test-state
      (with-temporary-function
          ('nshell.domain.history:history-expand-line
           (lambda (&rest arguments)
             (declare (ignore arguments))
             (error "history exploded")))
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-input-state (:buffer "echo" :cursor-pos 4)
              (let ((output (capture-process-output-event :execute)))
                (expect (search "history exploded" output) :to-be-truthy)
                (expect 1 :to-equal nshell.presentation::*last-exit-code*)
                (is-input-state nshell.presentation::*input-state*
                                :buffer ""
                                :cursor-pos 0))))))))

  (it "repl-output-execution-reports-parse-errors"
    "A parse error from the public execute event should reach the error stream."
    (with-repl-test-state
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (with-repl-input-state (:buffer "(echo ) ) (" :cursor-pos 11)
            (let ((output
                    (capture-standard-output
                      (let ((*error-output* *standard-output*))
                        (let ((continuation
                                (nshell.presentation::process-output-event :execute)))
                          (when continuation
                            (funcall continuation)))))))
              (progn (expect (search "✗" output) :to-be-truthy) (expect (search "E_PARSE" output) :to-be-truthy) (expect (search (format nil "  (echo ) ) (~%          ^") output) :to-be-truthy))
              (expect 2 :to-equal nshell.presentation::*last-exit-code*)
              (is-input-state nshell.presentation::*input-state*
                              :buffer ""
                              :cursor-pos 0)))))))

  (it "repl-output-execution-keeps-incomplete-input-for-continuation"
    "An incomplete command should remain editable after the execute event."
    (with-repl-test-state
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (with-repl-input-state (:buffer "echo '" :cursor-pos 6)
            (let ((output (capture-process-output-event :execute)))
              (expect (search (format nil "~%") output) :to-be-truthy)
              (expect 0 :to-equal nshell.presentation::*last-exit-code*)
              (expect
                (concatenate 'string
                             "echo '"
                             (string #\Newline)
                             (make-string
                              (nshell.domain.parsing:scan-result-next-indent
                               (nshell.presentation::%repl-input-scan-result
                                "echo '" 6 :bare-line))
                              :initial-element #\Space))
                :to-equal
                (nshell.presentation:input-state-buffer
                 nshell.presentation::*input-state*))))))))
  (it "repl-reader-exit-propagates-stop-to-repl-sentinel"
    "A reader-local exit must stop the outer REPL with its explicit sentinel."
    (with-repl-test-state
      (with-temporary-functions
          (('nshell.infrastructure.acl:consume-terminal-resize-p
            (lambda () nil))
           ('nshell.infrastructure.terminal:read-key-event
            (lambda (&key interrupt-predicate)
              (declare (ignore interrupt-predicate))
              (input-key-event :char #\a))))
        (let ((status
                (nshell.presentation::%evaluate-repl-reader-submission
                 "exit 7" :bare-line)))
          (expect (nshell.presentation::read-key-cont) :to-be
                  nshell.presentation::+repl-exit+)
          (expect 7 :to-equal status)
          (expect 7 :to-equal nshell.presentation::*last-exit-code*)
          (expect nil :to-be nshell.presentation::*running*)))))
)
(describe "repl-shell-context-branch-tests"
  (it "repl-external-command-availability-distinguishes-paths"
    (with-repl-test-state
      (expect "/bin/sh" :to-equal
              (nshell.presentation::%repl-external-command-available-p "/bin/sh"))
      (expect (nshell.presentation::%repl-external-command-available-p
               "/definitely/not/a/nshell-command")
              :to-be-falsy)))
  (it "repl-shell-context-sync-writes-output-and-defaults-code"
    (with-repl-test-state
      (let ((output nil)
            (code nil)
            (printed nil))
        (setf printed
              (capture-standard-output
                (multiple-value-setq (output code)
                  (nshell.presentation::%execute-with-repl-shell-context
                   (lambda (context)
                     (setf (nshell.application:shell-context-pipefail-p context) t)
                     (values "context-output" 7))))))
        (expect "context-output" :to-equal output)
        (expect 7 :to-equal code)
        (expect "context-output" :to-equal printed)
        (expect t :to-be nshell.presentation::*pipefail*)
        (expect 7 :to-equal nshell.presentation::*last-exit-code*))
      (let ((output nil)
            (code nil)
            (printed nil))
        (setf printed
              (capture-standard-output
                (multiple-value-setq (output code)
                  (nshell.presentation::%execute-with-repl-shell-context
                   (lambda (context)
                     (declare (ignore context))
                     (values nil nil))))))
        (expect output :to-be-null)
        (expect 0 :to-equal code)
        (expect "" :to-equal printed))))
  (it "repl-execute-ast-rejects-unsupported-node"
    "Unsupported AST values produce a diagnostic and a nonzero status."
    (with-repl-test-state
      (multiple-value-bind (output code)
          (call-repl-execute-ast nil)
        (expect (format nil "nshell: cannot execute~%") :to-equal output)
        (expect 1 :to-equal code)))))

(describe "assistant-history-origin-tests"
  (it "records-confirmed-assistant-execution-as-a-proposal"
    (with-repl-test-state
      (let ((nshell.presentation::*history-persistence-enabled-p* t))
        (with-repl-input-state (:mode :insert
                                :buffer "rm file"
                                :cursor-pos 7
                                :proposal-origin t)
          (let ((nshell.presentation::*assistant-command-approval*
                  (cons "rm file" :pending)))
            (with-temporary-functions
                (('nshell.presentation::execute-ast
                  (lambda (ast)
                    (declare (ignore ast))
                    0))
                 ('nshell.infrastructure.persistence:append-history-entry
                  (lambda (text)
                    (declare (ignore text))))
                 ('nshell.presentation::render-prompt-cont
                  (lambda () nil)))
              (capture-process-output-event :execute)
              (let* ((entry (first
                             (history-kit:history-entries
                              nshell.presentation::*history*)))
                     (record
                       (nshell.infrastructure.persistence:history-record-for-entry
                        nshell.presentation::*history* entry)))
                (expect :proposal :to-be
                        (nshell.infrastructure.persistence:history-record-origin
                         record))))))))))

(describe "command-resolution-fallback-tests"
  (it "offers the command-not-found AI guide only when failure detail is enabled"
    (:tags '(:fish-ab-missing-guide))
    (dolist (enabled '(nil t))
      (with-repl-test-state
        (repl-test-set-env "PATH" "/__nshell_empty_path__")
        (let ((nshell.presentation::*interactive-terminal-installed-p* t)
              (nshell.presentation::*history-persistence-enabled-p* nil)
              (error-stream (make-string-output-stream)))
          (with-temporary-function
              ('nshell.infrastructure.terminal:terminal-control-sequences-supported-p
               (lambda () t))
            (with-prompt-format-environment
                (when enabled '(("NSHELL_FAILURE_DETAIL" . "on")))
              (with-repl-input-state (:buffer "nshell_missing_guide" :cursor-pos 20)
                (let* ((*error-output* error-stream)
                       (output (capture-process-output-event :execute))
                       (panel (format nil "~{~a~}" nshell.presentation::*transient-panel-content*)))
                  (expect 127 :to-equal nshell.presentation::*last-exit-code*)
                  (expect (search "command not found" (get-output-stream-string error-stream))
                          :to-be-truthy)
                  (if enabled
                      (expect (search "AI" panel) :to-be-truthy)
                      (progn
                        (expect (search "AI" panel) :to-be-falsy)
                        (expect (search "ai why" output) :to-be-falsy)))))))))))
  (it "notifies-the-command-not-found-hook-at-the-resolution-message"
    (let ((command-seen nil))
      (let ((nshell.infrastructure.acl:*command-not-found-hook*
              (lambda (command)
                (setf command-seen command))))
        (expect (format nil "nshell: missing-command: command not found~%")
                :to-equal
                (nshell.infrastructure.acl::%external-command-not-found-message
                 "missing-command")))
      (expect "missing-command" :to-equal command-seen)))
  (it "propagates-command-not-found-hook-to-pipeline-worker-threads"
    (with-repl-test-state
      (let* ((command "nshell_missing_command_hook_test")
             (command-seen nil)
             (hook (lambda (seen-command)
                     (setf command-seen seen-command))))
        (unwind-protect
             (progn
               (nshell.application:clear-shell-hooks :command-not-found)
               (nshell.application:register-shell-hook :command-not-found hook)
               (with-repl-input-state (:buffer command
                                       :cursor-pos (length command))
                 (let ((nshell.presentation::*history-persistence-enabled-p* nil))
                   (capture-process-output-event :execute)))
               (expect 127 :to-equal nshell.presentation::*last-exit-code*)
               (expect command :to-equal command-seen))
          (nshell.application:clear-shell-hooks :command-not-found)))))
  (it "routes-command-resolution-diagnostic-and-suggestion-to-stderr-once"
    (with-repl-test-state
      (nshell.presentation::seed-repl-completion-knowledge-base
       nshell.presentation::*kb*)
      (repl-test-set-env "PATH" "/__nshell_c04_empty_path__")
      (let ((error-stream (make-string-output-stream))
            (output nil))
        (with-repl-input-state (:buffer "gti" :cursor-pos 3)
          (let ((*error-output* error-stream)
                (nshell.presentation::*history-persistence-enabled-p* nil))
            (setf output (capture-process-output-event :execute))))
        (let ((error-output (get-output-stream-string error-stream)))
          (labels ((appears-once-p (needle text)
                     (let ((position (search needle text)))
                       (and position
                            (null (search needle text
                                          :start2 (1+ position)))))))
            (expect 127 :to-equal nshell.presentation::*last-exit-code*)
            (expect nil :to-be (search "gti: command not found" output))
            (expect nil :to-be (search "did you mean git" output))
            (expect t :to-be
                    (appears-once-p "gti: command not found" error-output))
            (expect t :to-be
                    (appears-once-p "did you mean git" error-output))))))))

(describe "failure-explain-lifecycle-tests"
  (it "keeps-the-explain-mark-only-for-the-latest-failed-command"
    (with-repl-test-state
      (let ((exit-code 1)
            (nshell.presentation::*history-persistence-enabled-p* nil))
        (with-temporary-functions
            (('nshell.presentation::execute-ast
              (lambda (ast)
                (declare (ignore ast))
                exit-code))
             ('nshell.presentation::render-prompt-cont
              (lambda () nil)))
          (with-repl-input-state (:mode :insert
                                  :buffer "false"
                                  :cursor-pos 5)
            (capture-process-output-event :execute)
            (expect 1 :to-be nshell.presentation::*last-exit-code*)
            (expect t :to-be
                    nshell.presentation::*failure-explain-available-p*))
          (setf exit-code 0)
          (with-repl-input-state (:mode :insert
                                  :buffer "true"
                                  :cursor-pos 4)
            (capture-process-output-event :execute)
            (expect 0 :to-be nshell.presentation::*last-exit-code*)
            (expect nil :to-be
                    nshell.presentation::*failure-explain-available-p*)))))))

(describe "function-definition-submission-tests"
  (it "repl-submit-buffers-a-multiline-sexp-function-before-executing-it"
    "An incomplete define-shell-function form stays pending until its closing parenthesis."
    (with-repl-test-state
      (let ((header "(define-shell-function greet ()")
            (definition
              (format nil "(define-shell-function greet ()~%(echo hello))")))
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-input-state (:buffer header :cursor-pos (length header))
              (let* ((pending-output (capture-process-output-event :execute))
                     (buffer
                       (nshell.presentation:input-state-buffer
                        nshell.presentation::*input-state*)))
                (expect nil :to-be (search "hello" pending-output))
                (expect header :to-equal (subseq buffer 0 (length header)))
                (expect (search (format nil "~%") buffer) :to-be-truthy)))
            (setf nshell.presentation::*input-state*
                  (nshell.presentation::make-repl-input-state
                   :buffer definition))
            (capture-process-output-event :execute)
            (setf nshell.presentation::*input-state*
                  (nshell.presentation::make-repl-input-state
                   :buffer "(greet)"))
            (expect
             (search "hello" (capture-process-output-event :execute))
             :to-be-truthy))))))
  (it "a-plain-command-is-not-mistaken-for-a-definition"
    (expect (nshell.application:function-definition-line-p "function greet")
            :to-be-truthy)
    (expect (nshell.application:function-definition-line-p "functional-thing x")
            :to-be-falsy)
    (expect (nshell.application:function-definition-line-p "echo function greet")
            :to-be-falsy)
    (expect (nshell.application:function-definition-line-p
             "echo pre; function greet; echo hi; end")
            :to-be-truthy)))
(describe "r06-runtime-robustness-tests"
  (it "recursive-functions-stop-at-a-bound-and-the-repl-recovers"
    (with-repl-test-state
      (repl-test-define-function "q02_recurse" '("q02_recurse"))
      (let ((error-output
              (capture-standard-output
                (nshell.presentation::%execute-command-line "q02_recurse"))))
        (expect (search "recursion limit exceeded" error-output)
                :to-be-truthy)
        (expect (search "Backtrace" error-output) :to-be-null)
        (expect (search "#S(" error-output) :to-be-null)
        (expect 0 :to-equal nshell.application::*function-call-depth*))
      (let ((recovery-output
              (capture-standard-output
                (nshell.presentation::%execute-command-line "echo Q02_AFTER_2"))))
        (expect (search "Q02_AFTER_2" recovery-output) :to-be-truthy))
      (expect t :to-equal nshell.presentation::*running*)))

  (it "storage-conditions-are-reported-and-the-repl-recovers"
    (with-repl-test-state
      (let ((original-evaluator
              (symbol-function 'nshell.application:evaluate-reader-result-in-context))
            (fail-once-p t))
        (with-temporary-function
            ('nshell.application:evaluate-reader-result-in-context
             (lambda (context reader-result)
               (if fail-once-p
                   (progn
                     (setf fail-once-p nil)
                     (signal (make-condition 'storage-condition)))
                   (funcall original-evaluator context reader-result))))
          (let ((error-output
                  (capture-standard-output
                    (nshell.presentation::%execute-command-line "true"))))
            (expect (search "nshell: storage exhausted" error-output)
                    :to-be-truthy)
            (expect (search "Backtrace" error-output) :to-be-null)
            (expect (search "#S(" error-output) :to-be-null))
          (let ((recovery-output
                  (capture-standard-output
                    (nshell.presentation::%execute-command-line
                     "echo Q03_CONTINUED"))))
            (expect (search "Q03_CONTINUED" recovery-output)
                    :to-be-truthy))
          (expect t :to-equal nshell.presentation::*running*)))))

  (it "key-processing-errors-preserve-input-and-allow-execution"
    (with-repl-test-state
      (let ((nshell.presentation::*input-state*
              (nshell.presentation::make-repl-input-state
               :buffer "echo Q08_" :cursor-pos 9))
            (original-reducer
              (symbol-function 'nshell.presentation::reduce-input-state)))
        (with-temporary-functions
            (('nshell.presentation::reduce-input-state
              (lambda (state event)
                (let ((event-type (nshell.domain.input:key-event-type event)))
                  (cond
                    ((eq :ctrl-f event-type)
                     (error "injected key-handler failure"))
                    ((eq :ctrl-b event-type)
                     (signal (make-condition (quote storage-condition))))
                    (t
                     (funcall original-reducer state event))))))
             ('nshell.presentation::process-output-event
              (lambda (event)
                (declare (ignore event))
                nil))
             ('nshell.infrastructure.persistence:append-history-entry
              (lambda (text)
                (declare (ignore text))))
             ('nshell.presentation::render-prompt-cont
              (lambda () nil)))
          (dolist (case
                   (list
                     (cons :ctrl-f "input processing failed; input was preserved")
                     (cons :ctrl-b "storage exhausted; input was preserved")))
            (let ((error-output
                    (capture-standard-output
                      (nshell.presentation::%process-input-event
                       (nshell.domain.input:make-key-event (car case))))))
              (expect (search (cdr case) error-output) :to-be-truthy)
              (expect (search "Backtrace" error-output) :to-be-null)
              (expect (search "#S(" error-output) :to-be-null))
            (expect "echo Q08_" :to-equal
                    (nshell.presentation:input-state-buffer
                     nshell.presentation::*input-state*))
            (expect 9 :to-equal
                    (nshell.presentation:input-state-cursor-pos
                     nshell.presentation::*input-state*)))
          (expect "echo Q08_" :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))
          (expect 9 :to-equal
                  (nshell.presentation:input-state-cursor-pos
                   nshell.presentation::*input-state*))
          (nshell.presentation::%process-input-event
           (nshell.domain.input:make-key-event :char #\O))
          (nshell.presentation::%process-input-event
           (nshell.domain.input:make-key-event :char #\K))
          (expect "echo Q08_OK" :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))
          (expect 11 :to-equal
                  (nshell.presentation:input-state-cursor-pos
                   nshell.presentation::*input-state*))
          (let ((command-output
                  (capture-standard-output
                    (nshell.presentation::%execute-command-line
                     (nshell.presentation:input-state-buffer
                      nshell.presentation::*input-state*)))))
            (expect (search "Q08_OK" command-output) :to-be-truthy))
          (expect t :to-equal nshell.presentation::*running*)))))
  (it "batch-command-failed-returns-pipeline-status"
  (cl-weave:expect-assertions 2)
  (with-repl-test-state
    (with-temporary-function
        ((quote nshell.application:source-lines-to-stream)
         (lambda (context lines &optional source-path)
           (declare (ignore context lines source-path))
           (error (quote nshell.application:command-failed)
                  :command "failing-stage"
                  :status 7
                  :stage-statuses (quote (7 0))
                  :signal nil
                  :pipeline-status 7)))
      (let ((code (nshell.presentation:run-repl-batch :line "true")))
        (expect 7 :to-equal code)
        (expect 7 :to-equal nshell.presentation::*last-exit-code*))))))

(it "R10 whitespace execution resets the edit state"
  (with-repl-test-state
    (setf nshell.presentation::*last-command-duration-ms* 10)
    (with-stable-repl-prompt ()
      (with-fixed-terminal-size (24 80)
        (with-repl-input-state (:buffer "   " :cursor-pos 3)
          (let ((output (capture-process-output-event :execute)))
            (expect (search (format nil "~%") output) :to-be-truthy)
            (expect nshell.presentation::*last-exit-code* :to-equal 0)
            (expect nshell.presentation::*last-command-duration-ms* :to-be-null)
            (is-input-state nshell.presentation::*input-state* :buffer "" :cursor-pos 0)))))))

(it "E03 blank continuation executes then accepts another command"
  (with-repl-test-state
    (with-stable-repl-prompt ()
      (with-fixed-terminal-size (24 80)
        (with-repl-input-state (:buffer "echo $(echo E03_$((1+1))" :cursor-pos 24)
          (dotimes (i 2)
            (declare (ignore i))
            (multiple-value-bind (state event) (reduce-once nshell.presentation::*input-state* :enter)
              (expect event :to-be :suggest-update)
              (setf nshell.presentation::*input-state* state)
              (expect (search "E03_" (capture-process-output-event event)) :to-be-truthy)))
          (let ((buffer (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)))
            (expect (uiop:string-prefix-p "echo $(echo E03_$((1+1))" buffer) :to-be-truthy)
            (expect (count #\Newline buffer) :to-equal 2))
          (setf nshell.presentation::*input-state* (reduce-once-state nshell.presentation::*input-state* :char #\)))
          (setf nshell.presentation::*last-exit-code* 99)
          (let ((output (capture-process-output-event :execute)))
            (expect (search "E03_2" output) :to-be-truthy)
            (expect (search "nshell error" output) :to-be-falsy)
            (expect nshell.presentation::*last-exit-code* :to-equal 0)
            (is-input-state nshell.presentation::*input-state* :buffer "" :cursor-pos 0))
          (repl-test-set-env "E03_READY" "E03_SHELL_CONTINUES")
          (setf nshell.presentation::*input-state* (input-state :buffer "echo $E03_READY" :cursor-pos 15))
          (let ((output (capture-process-output-event :execute)))
            (expect (search "E03_SHELL_CONTINUES" output) :to-be-truthy)
            (expect (search "nshell error" output) :to-be-falsy)))))))
(describe "q02-recursion-scenario-tests"
  (it "Q02 bounds an S-expression function and recovers"
    (with-repl-test-state
      (nshell.presentation::%execute-command-line "(define-shell-function q02_recurse () (q02_recurse))")
      (let ((output (with-output-to-string (stream)
                      (let ((*standard-output* stream) (*error-output* stream))
                        (nshell.presentation::%execute-command-line "q02_recurse")))))
        (expect (search "recursion" output) :to-be-truthy)
        (expect (search "Backtrace" output) :to-be-null)
        (expect (search "#S(" output) :to-be-null)
        (expect 0 :to-equal nshell.application::*function-call-depth*))
      (let ((output (capture-standard-output
                      (nshell.presentation::%execute-command-line "echo Q02_AFTER_$((1+1))"))))
        (expect (search "Q02_AFTER_2" output) :to-be-truthy))
      (expect nshell.presentation::*running* :to-be-truthy))))
(describe "q08-normal-key-scenario-tests"
  (it "Q08 processes Ctrl-F and remains usable"
    (with-repl-test-state
      (let ((nshell.presentation::*input-state* (nshell.presentation::make-repl-input-state))
            (original (symbol-function 'nshell.presentation::reduce-input-state))
            (calls 0))
        (with-temporary-functions
            (('nshell.presentation::reduce-input-state
              (lambda (state event)
                (incf calls)
                (funcall original state event)))
             ('nshell.presentation::render-prompt-cont (lambda () nil)))
          (let ((output (capture-standard-output
                          (nshell.presentation::%process-input-event
                           (nshell.domain.input:make-key-event :ctrl-f)))))
            (expect 1 :to-equal calls)
            (dolist (text '("input processing failed; input was preserved" "Q08_TEST_CONDITION" "Backtrace" "#S("))
              (expect (search text output) :to-be-null))
            (expect "" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)))
          (repl-test-set-env "Q08_NORMAL_MARKER" "Q08_NORMAL_OK" t)
          (let ((output (capture-standard-output
                          (nshell.presentation::%execute-command-line "echo $Q08_NORMAL_MARKER"))))
            (expect (search "Q08_NORMAL_OK" output) :to-be-truthy)))))))
(describe "interactive command failure hint"
  (it "shows status and Alt-W only when enabled after interactive failures"
    (dolist (case (quote ((t 7 nil nil) (t 7 "on" t) (t 0 "on" nil) (nil 7 "on" nil))))
      (with-repl-test-state
        (with-prompt-format-environment (when (third case) (list (cons "NSHELL_FAILURE_DETAIL" (third case))))
          (let ((nshell.presentation::*interactive-terminal-installed-p* (first case)))
            (with-temporary-function ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
                                      (lambda () (first case)))
              (let ((output (capture-standard-output
                              (nshell.presentation::%execute-complete-command
                               nil "test command" (lambda () (second case))))))
                (expect (not (null (search "✗ 7" output))) :to-equal (fourth case))
                (expect (not (null (search "Alt-W" output))) :to-equal (fourth case))))))))))

(defun %repl-test-cooked-terminal (failing-operation lost-p thunk)
  "Run THUNK under %CALL-WITH-COOKED-TERMINAL inside an evaluation scope, with
a termination monitor and stubbed terminal operations. FAILING-OPERATION names
the operation that signals, or is NIL. LOST-P says whether the terminal is
lost, given the operations called so far. Return the outcome, the operations in
call order and the termination record."
  (let ((calls nil)
        (nshell.infrastructure.acl::*pending-shell-termination-signal* nil)
        (nshell.infrastructure.acl:*termination-monitor*
          (nshell.infrastructure.acl:make-termination-monitor))
        (nshell.infrastructure.acl::*native-process-registry*
          (make-hash-table :synchronized t)))
    (flet ((operation (name)
             (lambda (&rest arguments)
               (declare (ignore arguments))
               (push name calls)
               (when (eq name failing-operation)
                 (error "stubbed ~a failure" name)))))
      (setf (nshell.infrastructure.acl:termination-monitor-terminal-lost-p
             nshell.infrastructure.acl:*termination-monitor*)
            (lambda () (funcall lost-p calls)))
      (with-temporary-functions
          (('nshell.infrastructure.terminal:terminal-control-sequences-supported-p
            (lambda (&rest arguments) (declare (ignore arguments)) t))
           ('nshell.infrastructure.terminal:ansi-disable-sgr-mouse (operation :mouse))
           ('nshell.infrastructure.terminal:ansi-disable-bracketed-paste (operation :no-paste))
           ('nshell.infrastructure.terminal:ansi-disable-focus-reporting (operation :no-focus))
           ('nshell.infrastructure.terminal:ansi-enable-bracketed-paste (operation :paste))
           ('nshell.infrastructure.terminal:ansi-enable-focus-reporting (operation :focus))
           ('nshell.infrastructure.terminal:restore-terminal-mode (operation :restore))
           ('nshell.infrastructure.terminal:enable-raw-mode (operation :raw)))
        (let ((outcome
                (handler-case
                    (nshell.infrastructure.acl:call-with-evaluation-scope
                     (lambda () (nshell.presentation::%call-with-cooked-terminal thunk))
                     (lambda (signal) (list :left signal)))
                  (error () :error))))
          (values outcome
                  (reverse calls)
                  (nshell.infrastructure.acl:termination-exit-status)))))))

(describe "repl cooked terminal on a lost terminal"
  (it "calls no later operation once the thunk has been asked to end"
    (multiple-value-bind (outcome calls status)
        (%repl-test-cooked-terminal
         nil
         (constantly nil)
         (lambda ()
           (nshell.infrastructure.acl:request-shell-termination sb-unix:sighup)
           (nshell.infrastructure.acl:check-evaluation-termination)
           :ran))
      (expect (list :left sb-unix:sighup) :to-equal outcome)
      (expect '(:mouse :no-paste :no-focus :restore) :to-equal calls)
      (expect 129 :to-equal status)))

  (it "records a terminal found lost and touches neither it nor the thunk"
    (let ((ran nil))
      (multiple-value-bind (outcome calls status)
          (%repl-test-cooked-terminal
           nil (constantly t) (lambda () (setf ran t)))
        (expect (list :left sb-unix:sighup) :to-equal outcome)
        (expect calls :to-be-null)
        (expect ran :to-be-null)
        (expect 129 :to-equal status))))

  (it "drops the error of an operation that failed because the terminal went"
    (dolist (failing '(:no-paste :restore :raw))
      (multiple-value-bind (outcome calls status)
          (%repl-test-cooked-terminal
           failing
           (lambda (calls) (member failing calls))
           (lambda ()
             (nshell.infrastructure.acl:check-evaluation-termination)
             :ran))
        (declare (ignore calls))
        ;; Leaving fails before the thunk runs; returning fails after it.
        (expect (if (eq failing :raw) :ran (list :left sb-unix:sighup))
                :to-equal outcome)
        (expect 129 :to-equal status))))

  (it "signals the error of an operation on a live terminal"
    (dolist (failing '(:no-paste :restore :raw))
      (multiple-value-bind (outcome calls status)
          (%repl-test-cooked-terminal failing (constantly nil) (lambda () :ran))
        (declare (ignore calls))
        (expect :error :to-be outcome)
        (expect status :to-be-null))))
  (it "reports no terminal failure to a session that was hung up"
    (let ((nshell.infrastructure.acl::*pending-shell-termination-signal* nil)
          (nshell.infrastructure.acl:*termination-monitor*
            (nshell.infrastructure.acl:make-termination-monitor))
          (nshell.infrastructure.acl::*native-process-registry*
            (make-hash-table :synchronized t))
          (nshell.infrastructure.acl::*foreground-pgid* 0))
      (nshell.infrastructure.acl:request-shell-termination sb-unix:sighup)
      (expect "" :to-equal
              (with-output-to-string (*error-output*)
                (nshell.presentation::report-terminal-failure
                 "cannot restore the terminal mode" "lost")))))

  (it "does not signal when stderr refuses the terminal failure report"
    (let ((nshell.infrastructure.acl:*termination-monitor* nil)
          (stream (make-string-output-stream)))
      (close stream)
      (let ((*error-output* stream))
        (expect nil :to-be
                (nshell.presentation::report-terminal-failure
                 "cannot restore the terminal mode" "lost"))))))

(describe "repl evaluation scope around preexec"
  (flet ((run-with-requesting-hook (interactive-p)
           "Run a command whose preexec hook makes a Ctrl-C request and checks
nothing. Return whether the command ran past its first check, and its status."
           (let ((nshell.infrastructure.acl::*interrupt-requests* (list 0))
                 (nshell.infrastructure.acl::*interrupt-requests-seen-by-repl* 0)
                 (ran nil)
                 (hook (lambda (text)
                         (declare (ignore text))
                         (nshell.infrastructure.acl:request-evaluation-interrupt))))
             (with-repl-test-state
               (unwind-protect
                    (let ((nshell.presentation::*interactive-terminal-installed-p*
                            interactive-p))
                      (nshell.application:register-shell-hook :preexec hook)
                      (nshell.presentation::%execute-complete-command
                       nil "(body)"
                       (lambda ()
                         (nth-value
                          1 (nshell.presentation::%execute-with-repl-shell-context
                             (lambda (context)
                               (declare (ignore context))
                               (nshell.infrastructure.acl:check-evaluation-interrupt)
                               (setf ran t)
                               (values nil 0))))))
                      (list ran nshell.presentation::*last-exit-code*))
                 (nshell.application:remove-shell-hook :preexec hook))))))
    (it "keeps a request the hook left for the command itself"
      (expect '(nil 130) :to-equal (run-with-requesting-hook t)))
    (it "makes no scope outside an interactive session"
      (expect '(t 0) :to-equal (run-with-requesting-hook nil)))))
