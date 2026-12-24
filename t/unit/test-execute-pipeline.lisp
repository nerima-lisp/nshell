(in-package #:nshell/test)

(describe "execute-pipeline-service-tests"
  (it "BUG-3 stage helpers separate processes from status markers"
    (cl-weave:expect-assertions 9)
    (expect nil :to-equal (nshell.infrastructure.acl:pipeline-stage-processes nil))
    (expect nil :to-equal (nshell.infrastructure.acl:pipeline-stage-processes 127))
    (expect '(:first) :to-equal (nshell.infrastructure.acl:pipeline-stage-processes :first))
    (expect '(:first :last) :to-equal
            (nshell.infrastructure.acl:pipeline-stage-processes '(127 :first 0 :last)))
    (expect nil :to-equal (nshell.infrastructure.acl:pipeline-stage-processes '(127 127)))
    (let ((called nil))
      (expect 127 :to-equal
              (nshell.infrastructure.acl:pipeline-stage-status
               127 (lambda (process) (push process called) 7)))
      (expect nil :to-equal called)
      (expect 7 :to-equal
              (nshell.infrastructure.acl:pipeline-stage-status
               :first (lambda (process) (push process called) 7)))
      (expect '(:first) :to-equal called)))
  (dolist (phase '(:wait-error :callback-error))
    (let ((phase phase))
      (it (format nil "copier-order-~(~A~)" phase)
        (let ((copier (sb-thread:make-thread (lambda () nil)))
              (joins 0)
              (callbacks 0)
              (failure (make-condition 'simple-error)))
          (sb-thread:join-thread copier)
          (sb-ext:without-package-locks
            (with-temporary-functions
                (('sb-ext:process-alive-p
                  (lambda (process)
                    (declare (ignore process))
                    (when (eq phase :wait-error) (error failure))
                    nil))
                 ('nshell.infrastructure.acl::%wait-sbcl-process
                  (lambda (process &optional check-for-stopped on-poll)
                    (declare (ignore process check-for-stopped on-poll))))
                 ('nshell.infrastructure.acl::%join-stream-copier
                  (lambda (thread)
                    (expect copier :to-equal thread)
                    (expect nil :to-equal (sb-thread:thread-alive-p thread))
                    (progn (incf joins) :eof))))
              (expect failure :to-equal
                      (handler-case
                          (nshell.infrastructure.acl::%wait-process-with-copiers
                           :process (list copier) 1
                           (lambda ()
                             (incf callbacks)
                             (expect 1 :to-equal joins)
                             (error failure))
                           (lambda () (error "Unexpected timeout")))
                        (simple-error (condition) condition)))
              (expect 1 :to-equal joins)
              (expect (if (eq phase :wait-error) 0 1) :to-equal callbacks)))))))

  (dolist (mode '(:success :timeout :resumed-stop))
    (let ((mode mode))
      (it (format nil "copier-order-~(~A~)" mode)
        (let ((buffer (make-string-output-stream))
              (copier (sb-thread:make-thread (lambda () nil)))
              (joins 0)
              (waits 0)
              (terminated nil))
          (sb-thread:join-thread copier)
          (sb-ext:without-package-locks
            (with-temporary-functions
                (('nshell.infrastructure.acl::%wait-sbcl-process
                  (lambda (&rest arguments)
                    (declare (ignore arguments))
                    (incf waits)))
                 ('sb-ext:process-status
                  (lambda (process)
                    (declare (ignore process))
                    (if (= waits 1) :stopped :exited)))
                 ('sb-ext:process-alive-p
                  (lambda (process)
                    (declare (ignore process))
                    (eq mode :timeout)))
                 ('nshell.infrastructure.acl::%terminate-process
                  (lambda (process)
                    (declare (ignore process))
                    (setf terminated t)))
                 ('nshell.infrastructure.acl::%join-stream-copier
                  (lambda (thread)
                    (expect copier :to-equal thread)
                    (expect nil :to-equal (sb-thread:thread-alive-p thread))
                    (incf joins)
                    (progn (write-string "complete" buffer) :eof))))
              (flet ((collect-output ()
                       (values (get-output-stream-string buffer) 7)))
                (multiple-value-bind (output code)
                    (if (eq mode :resumed-stop)
                        (nshell.infrastructure.acl::%wait-process-with-copiers-or-stop
                         :process (list copier) #'collect-output
                         (lambda ()
                           (expect 0 :to-equal joins)
                           :continue-wait))
                        (nshell.infrastructure.acl::%wait-process-with-copiers
                         :process (list copier) (when (eq mode :timeout) 0)
                         #'collect-output #'collect-output))
                  (expect "complete" :to-equal output)
                  (expect 7 :to-equal code)
                  (expect 1 :to-equal joins)
                  (expect (case mode (:timeout 0) (:success 1) (:resumed-stop 2))
                          :to-equal waits)
                  (expect (eq mode :timeout) :to-equal terminated)))))))))

  (it "command-substitution-keeps-capture-under-terminal-runner"
    (let ((context (make-test-shell-context))
          (nshell.application::*foreground-terminal-runner*
            (lambda (thunk)
              (declare (ignore thunk))
              (error "Substitution must not inherit the foreground terminal"))))
      (expect "captured" :to-equal
              (nshell.application::%execute-command-substitution-output
               context (format nil "~S captured"
                               (or (nshell.infrastructure.acl::%resolve-external-command "printf")
                                   (error "External printf is required for this test")))))))

  (it "function-pipeline-keeps-capture-under-terminal-runner"
    (let ((nshell.application::*foreground-terminal-runner*
            (lambda (thunk)
              (declare (ignore thunk))
              (error "Pipeline stages must not inherit the foreground terminal"))))
      (dolist (function-definition
               (list
                (format nil
                        "(define-shell-function produce () (~A \"captured\"))"
                        (or (nshell.infrastructure.acl::%resolve-external-command "printf")
                            (error "External printf is required for this test")))
                "(define-shell-function produce () (echo captured))"))
        (with-builtins-source (output code context
                               (list function-definition
                                     "(| (produce) (read captured))"))
          (expect "" :to-equal output)
          (expect 0 :to-equal code)
          (expect "captured" :to-equal
                  (nshell.domain.environment:env-get
                   (nshell.application:shell-context-environment context)
                   "captured"))))))

  (it "sequence-stop-predicate-stops-and-on-failure"
    "The sequence control rule stops && after a non-zero status."
    (expect t :to-equal
            (nshell.application::%sequence-should-stop-after-command-p :and 1)))

  (it "sequence-stop-predicate-continues-and-on-success"
    "The sequence control rule continues && after a zero status."
    (expect nil :to-equal
            (nshell.application::%sequence-should-stop-after-command-p :and 0)))

  (it "sequence-stop-predicate-stops-or-on-success"
    "The sequence control rule stops || after a zero status."
    (expect t :to-equal
            (nshell.application::%sequence-should-stop-after-command-p :or 0)))

  (it "sequence-stop-predicate-continues-or-on-failure"
    "The sequence control rule continues || after a non-zero status."
    (expect nil :to-equal
            (nshell.application::%sequence-should-stop-after-command-p :or 1)))

  (it "finish-external-process-output-routes-merged-and-separate-streams"
    "Captured process output follows the redirect plan for both stream modes."
    (let ((merged-plan
            (nshell.application::%make-external-process-redirect-plan
             nil :supersede nil :supersede :stdout :stdout t))
          (separate-plan
            (nshell.application::%make-external-process-redirect-plan
             nil :supersede nil :supersede :stdout :stderr nil)))
      (let ((stdout-buffer (make-string-output-stream)))
        (write-string "merged" stdout-buffer)
        (multiple-value-bind (output code)
            (nshell.application::%finish-external-process-output
             stdout-buffer nil merged-plan 7)
          (expect "merged" :to-equal output)
          (expect 7 :to-equal code)))
      (let ((stdout-buffer (make-string-output-stream))
            (stderr-buffer (make-string-output-stream)))
        (write-string "out" stdout-buffer)
        (write-string "err" stderr-buffer)
        (let ((error-output (make-string-output-stream)))
          (let ((*error-output* error-output))
            (multiple-value-bind (output code)
                (nshell.application::%finish-external-process-output
                 stdout-buffer stderr-buffer separate-plan 3)
              (expect "out" :to-equal output)
              (expect 3 :to-equal code)))
          (expect "err" :to-equal (get-output-stream-string error-output))))))

  (it "execute-command-line-adds-complete-commands-to-history"
    "A complete command line returns an AST/result pair and records history."
    (let ((history (history-kit:make-history)))
      (multiple-value-bind (ast result)
          (nshell.application:execute-command-line "echo hello" history)
        (expect (nshell.domain.parsing:parse-complete-p result) :to-be-truthy)
        (expect (nshell.domain.parsing:command-node-p ast) :to-be-truthy)
        (expect 1 :to-equal (history-kit:history-count history))
        (expect "echo hello" :to-equal (history-kit:history-entry-text
                      (first (history-kit:history-entries history)))))))

  (it "execute-command-line-does-not-record-incomplete-input"
    "Incomplete input returns no AST/result values and leaves history unchanged."
    (let ((history (history-kit:make-history)))
      (multiple-value-bind (ast result)
          (nshell.application:execute-command-line "echo 'unterminated" history)
        (expect ast :to-be-null)
        (expect result :to-be-null)
        (expect 0 :to-equal (history-kit:history-count history)))))

  (it "execute-pipeline-use-case-runs-command"
    "The execute-pipeline use case returns the exit status of the command it ran."
    (let ((ast (nshell.domain.parsing:make-command-node "true" nil)))
      (expect 0 :to-equal (nshell.application:execute-pipeline-use-case ast))))

  (it "execute-pipeline-use-case-expands-command-position-word"
    "The public pipeline API expands variables in command position before spawning."
    (with-os-environment-variable ("NSHELL_PIPELINE_CMD" "printf")
        (let* ((ast (nshell.domain.parsing:make-command-node
                   "$NSHELL_PIPELINE_CMD"
                   (list "%s" "pipeline-api")))
             (code nil)
             (output (with-output-to-string (*standard-output*)
                       (setf code
                             (nshell.application:execute-pipeline-use-case ast)))))
        (expect 0 :to-equal code)
        (expect "pipeline-api" :to-equal output))))

  (it "execute-pipeline-use-case-rejects-multi-field-command-position-expansion"
    "The public pipeline API rejects ambiguous expanded command names."
    (with-os-environment-variable ("NSHELL_PIPELINE_CMD" "printf echo")
      (let ((ast (nshell.domain.parsing:make-command-node
                  "$NSHELL_PIPELINE_CMD"
                  (list "%s" "pipeline-api")))
            (code nil))
        (let ((error-output
                (with-output-to-string (*error-output*)
                  (setf code (nshell.application:execute-pipeline-use-case ast)))))
          (expect 127 :to-equal code)
          (expect (format nil "nshell: $NSHELL_PIPELINE_CMD: command name expansion produced 2 fields~%") :to-equal error-output)))))

  (it "execute-pipeline-use-case-rejects-required-parameter-expansion-errors"
    "Required parameter expansion errors are reported without reaching process spawn."
    (let ((ast (nshell.domain.parsing:make-command-node
                "printf"
                (list "%s" "${NSHELL_MISSING_REQUIRED:?required value}")))
          (code nil))
      (let ((error-output
              (with-output-to-string (*error-output*)
                (setf code (nshell.application:execute-pipeline-use-case ast)))))
          (expect 127 :to-equal code)
          (expect (format nil "nshell: NSHELL_MISSING_REQUIRED: required value~%") :to-equal error-output))))

  (it "execute-command-node-in-context-reports-internal-fd-redirect-errors"
    "Unsupported builtin fd redirects become a shell status instead of escaping the context boundary."
    (let ((context (make-test-builtins-context))
          (code nil)
          (output nil)
          (error-output nil))
      (setf error-output
            (with-output-to-string (*error-output*)
              (setf output
                    (with-output-to-string (*standard-output*)
                      (setf code
                            (nth-value
                             1
                             (nshell.application::execute-command-node-in-context
                              context
                              (nshell.domain.parsing:make-command-node
                               "echo"
                               '("builtin" "3>&1")))))))))
      (expect 1 :to-equal code)
      (expect "" :to-equal output)
      (expect (search "Unsupported file-descriptor duplication 3>&1"
                      error-output)
              :to-be-truthy)))

  (it "execute-pipeline-use-case-applies-stage-redirections"
    "Pipeline execution through the application API preserves per-stage redirects."
    (let* ((root (merge-pathnames
                  (make-pathname :directory
                                 (list :relative
                                       (format nil "nshell-app-pipeline-redir-~d"
                                               (random 1000000))))
                                  (host-kit:temporary-directory)))
           (output (merge-pathnames "output.txt" root))
           (content "application pipeline redirection")
           (ast (nshell.domain.parsing:make-pipeline-node
                 (list
                  (nshell.domain.parsing:make-command-node "printf" (list content))
                  (nshell.domain.parsing:make-command-node
                   "cat"
                   (list ">" (namestring output)))))))
      (unwind-protect
           (progn
             (ensure-directories-exist root)
             (expect 0 :to-equal (nshell.application:execute-pipeline-use-case ast))
             (expect (probe-file output) :to-be-truthy)
             (with-open-file (stream output)
               (let ((actual (make-string (file-length stream))))
                 (read-sequence actual stream)
                 (expect content :to-equal actual))))
          (handler-case
            (when (probe-file root)
              (host-kit:delete-directory-tree root :validate t))
          (error ())))))

  (it "execute-pipeline-use-case-preserves-arbitrary-fd-dup-order"
    "The application boundary retains fd 3 on the original stdout before a later file redirect."
    (with-temporary-output-file (target :prefix "nshell-app-pipeline-arbitrary-fd-dup")
      (let* ((ast
               (nshell.domain.parsing:make-command-node
                "sh"
                (list "-c" "printf out; printf fd3 >&3" "3>&1" ">" target)))
             (code nil)
             (output (capture-standard-output
                       (setf code
                             (nshell.application:execute-pipeline-use-case ast)))))
        (expect 0 :to-equal code)
        (expect "fd3" :to-equal output)
        (expect "out" :to-equal (host-kit:read-file-string target)))))

  (it "pipeline-stage-streams-opens-file-and-here-string-inputs"
    "Pipeline stage setup materializes file and here-string input redirects."
    (host-kit:with-temporary-directory (directory)
      (let ((input-path (merge-pathnames "pipeline-input.txt" directory)))
        (host-kit:write-file-string "file input" input-path)
        (dolist (case (list (list (cons :< (namestring input-path))
                                  "file input")
                            (list (cons :<<< "here input")
                                  "here input")))
          (let ((redirects (list (first case)))
                (expected (second case)))
            (multiple-value-bind (input output error-output input-pipe
                                  output-pipe redirect-streams)
                (nshell.infrastructure.acl::%pipeline-stage-streams
                 redirects nil nil nil)
              (unwind-protect
                   (progn
                     (expect expected :to-equal (read-line input))
                     (expect :stream :to-equal output)
                     (expect (eq *error-output* error-output) :to-be-truthy)
                     (expect input-pipe :to-be-null)
                     (expect output-pipe :to-be-null)
                     (expect 1 :to-equal (length redirect-streams)))
                (nshell.infrastructure.acl::%close-new-redirect-streams
                 redirect-streams nil))))))))

  (it "pipeline-output-streams-materializes-error-and-merged-redirects"
    "Pipeline output setup keeps stderr-only and combined redirects distinct."
    (host-kit:with-temporary-directory (directory)
      (let ((error-path (merge-pathnames "pipeline-error.txt" directory))
            (merged-path (merge-pathnames "pipeline-merged.txt" directory)))
        (multiple-value-bind (output error-output output-pipe redirect-streams)
            (nshell.infrastructure.acl::%pipeline-output-streams
             (list (cons :2> (namestring error-path))) nil nil
             :default-output :fallback)
          (unwind-protect
               (progn
                 (expect :fallback :to-equal output)
                 (expect (streamp error-output) :to-be-truthy)
                 (write-string "error only" error-output)
                 (finish-output error-output)
                 (expect output-pipe :to-be-null)
                 (expect 1 :to-equal (length redirect-streams)))
            (nshell.infrastructure.acl::%close-new-redirect-streams
             redirect-streams nil)))
        (expect "error only" :to-equal (host-kit:read-file-string error-path))
        (multiple-value-bind (output error-output output-pipe redirect-streams)
            (nshell.infrastructure.acl::%pipeline-output-streams
             (list (cons :&> (namestring merged-path))) nil nil
             :default-output :fallback)
          (unwind-protect
               (progn
                 (expect (streamp output) :to-be-truthy)
                 (expect (eq output error-output) :to-be-truthy)
                 (write-string "stdout" output)
                 (finish-output output)
                 (write-string "stderr" error-output)
                 (finish-output error-output)
                 (expect output-pipe :to-be-null)
                 (expect 1 :to-equal (length redirect-streams)))
            (nshell.infrastructure.acl::%close-new-redirect-streams
             redirect-streams nil)))
        (expect "stdoutstderr" :to-equal (host-kit:read-file-string merged-path)))))

  (it "redirect-output-to-error-releases-output-and-aliases-error"
    "Output-to-error redirection closes its owned stream and preserves stderr output."
    (host-kit:with-temporary-directory (directory)
      (let ((output-path (merge-pathnames "output-to-error.txt" directory))
            (original-output (make-string-output-stream))
            (original-error (make-string-output-stream)))
        (let ((*standard-output* original-output)
              (*error-output* original-error))
          (unwind-protect
               (progn
                 (nshell.infrastructure.acl:redirect-output
                  (namestring output-path) :supersede)
                 (let ((owned-output *standard-output*))
                   (nshell.infrastructure.acl:redirect-output-to-error)
                   (expect (eq *standard-output* *error-output*) :to-be-truthy)
                   (expect (not (open-stream-p owned-output)) :to-be-truthy)
                   (write-string "merged" *standard-output*)
                   (finish-output *standard-output*))
                 (nshell.infrastructure.acl:restore-redirects)
                 (expect (eq original-output *standard-output*) :to-be-truthy)
                 (expect (eq original-error *error-output*) :to-be-truthy)
                 (expect "merged" :to-equal
                         (get-output-stream-string original-error)))
            (nshell.infrastructure.acl:restore-redirects))))))

  (it "execute-pipeline-use-case-pipes-stdout-only-by-default"
    "Application-level pipelines should not feed stderr into the next stage by default."
    (let* ((writer (%execute-pipeline-sbcl-command-node
                    "(progn (write-string \"OUT\") (finish-output) (write-string \"ERR\" *error-output*) (finish-output *error-output*))"))
           (counter (%execute-pipeline-sbcl-command-node
                      "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
           (ast (nshell.domain.parsing:make-pipeline-node (list writer counter)))
           (code nil)
           (output (capture-standard-output
                     (setf code (nshell.application:execute-pipeline-use-case ast)))))
      (expect 0 :to-equal code)
      (expect (format nil "3~%") :to-equal output)))

  (it "execute-pipeline-use-case-pipes-stderr-when-explicitly-merged"
    "Application-level pipelines should honor explicit 2>&1 stage redirects."
    (let* ((writer (%execute-pipeline-sbcl-command-node
                    "(progn (write-string \"OUT\") (finish-output) (write-string \"ERR\" *error-output*) (finish-output *error-output*))"
                    (list "2>&1")))
           (counter (%execute-pipeline-sbcl-command-node
                      "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
           (ast (nshell.domain.parsing:make-pipeline-node (list writer counter)))
           (code nil)
           (output (capture-standard-output
                     (setf code (nshell.application:execute-pipeline-use-case ast)))))
      (expect 0 :to-equal code)
      (expect (format nil "6~%") :to-equal output)))

  (it "execute-pipeline-use-case-preserves-redirect-order-dup-before-file"
    "Application pipeline execution preserves 2>&1 before stdout redirect."
    (with-temporary-output-file (target :prefix "nshell-app-pipeline-dup-before-out")
      (let* ((writer (%execute-pipeline-sbcl-command-node
                      "(progn (write-string \"OUT\") (finish-output) (write-string \"ERR\" *error-output*) (finish-output *error-output*))"
                      (list "2>&1" ">" target)))
             (counter (%execute-pipeline-sbcl-command-node
                       "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
             (ast (nshell.domain.parsing:make-pipeline-node (list writer counter)))
             (code nil)
             (output (capture-standard-output
                       (setf code (nshell.application:execute-pipeline-use-case ast)))))
        (expect 0 :to-equal code)
        (expect (format nil "3~%") :to-equal output)
        (expect "OUT" :to-equal (host-kit:read-file-string target)))))

  (it "execute-pipeline-use-case-preserves-redirect-order-file-before-dup"
    "Application pipeline execution preserves stdout redirect before 2>&1."
    (with-temporary-output-file (target :prefix "nshell-app-pipeline-out-before-dup")
      (let* ((writer (%execute-pipeline-sbcl-command-node
                      "(progn (write-string \"OUT\") (finish-output) (write-string \"ERR\" *error-output*) (finish-output *error-output*))"
                      (list ">" target "2>&1")))
             (counter (%execute-pipeline-sbcl-command-node
                       "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
             (ast (nshell.domain.parsing:make-pipeline-node (list writer counter)))
             (code nil)
             (output (capture-standard-output
                       (setf code (nshell.application:execute-pipeline-use-case ast)))))
        (expect 0 :to-equal code)
        (expect (format nil "0~%") :to-equal output)
        (expect "OUTERR" :to-equal (host-kit:read-file-string target)))))

  (it "execute-pipeline-use-case-returns-127-for-missing-command"
    "A pipeline with an unresolvable command reports a non-zero spawn failure."
    (let ((ast (nshell.domain.parsing:make-command-node
                "definitely-not-a-real-command"
                nil)))
      (expect 127 :to-equal (nshell.application:execute-pipeline-use-case ast))))

  (it "external-command-timeout-defaults-to-one-hour"
    (expect 3600 :to-equal nshell.infrastructure.acl:*external-command-timeout*)
    (expect (nshell.infrastructure.acl:timeout-seconds-p
             nshell.infrastructure.acl:*external-command-timeout*)
            :to-be-truthy))
  (it "pipeline-timeout-preserves-stage-ordered-statuses"
    "A multi-stage timeout keeps every reaped stage status in source order."
    (let ((terminated nil)
          (waited nil))
      (with-temporary-functions
          (((quote nshell.infrastructure.acl::%start-process-output-copier)
            (lambda (process output)
              (declare (ignore process output))
              nil))
           ((quote nshell.infrastructure.acl::%start-stream-copier)
            (lambda (input output name)
              (declare (ignore input output name))
              nil))
           ((quote nshell.infrastructure.acl:process-error)
            (lambda (process)
              (declare (ignore process))
              nil))
           ((quote nshell.infrastructure.acl::%wait-processes-with-output-copiers)
            (lambda (procs copiers timeout-seconds terminate-fn)
              (declare (ignore procs copiers timeout-seconds))
              (funcall terminate-fn)
              (values t t)))
           ((quote nshell.infrastructure.acl::%terminate-pipeline-processes)
            (lambda (procs)
              (setf terminated procs)))
           ((quote nshell.infrastructure.acl::%wait-pipeline-processes)
            (lambda (procs pipefail-p)
              (setf waited (list procs pipefail-p))
              (values 0 (list 143 143)))))
        (multiple-value-bind (code statuses)
            (nshell.infrastructure.acl::%wait-pipeline-with-output
             (list :first :second) 1 (lambda () 124) t)
          (expect 124 :to-equal code)
          (expect (list 143 143) :to-equal statuses)
          (expect (list :first :second) :to-equal terminated)
          (expect (list (list :first :second) t) :to-equal waited)))))

  (it "byte-stream-pipeline-streams-through-external-stage"
    "The downstream internal stage reads before the internal producer returns."
    (let ((first-read nil)
          (first-write nil)
          (second-read nil)
          (second-write nil)
          (descriptors nil))
      (multiple-value-setq (first-read first-write)
        (sb-posix:pipe))
      (multiple-value-setq (second-read second-write)
        (sb-posix:pipe))
      (setf descriptors
            (list first-read first-write second-read second-write))
      (unwind-protect
           (let* ((producer-io
                   (nshell.application::make-pipeline-stage-io
                    (list (cons 0 0) (cons 1 first-write) (cons 2 2))
                    descriptors))
                  (external-io
                   (nshell.application::make-pipeline-stage-io
                    (list (cons 0 first-read) (cons 1 second-write) (cons 2 2))
                    descriptors))
                  (consumer-io
                   (nshell.application::make-pipeline-stage-io
                    (list (cons 0 second-read) (cons 1 1) (cons 2 2))
                    descriptors))
                  (context (make-test-shell-context))
                  (consumer-started (sb-thread:make-semaphore :count 0))
                  (producer-waited-p nil)
                  (producer-wrote-prefix-p nil)
                  (consumer-read-first-byte-p nil)
                  (received nil)
                  (dispatch-results (make-array 3 :initial-element :not-run))
                  (stages
                   (list
                    (nshell.application::make-evaluated-command-stage
                     (nshell.domain.parsing:make-command-node "builtin-producer" nil)
                     :builtin
                     (nshell.application:make-builtin-binding
                       (lambda (ignored-context ignored-arguments)
                         (declare (ignore ignored-context ignored-arguments))
                         (let ((stream
                                (nshell.application::pipeline-stage-stream 1)))
                           (write-string "prefix" stream)
                           (progn
                             (finish-output stream)
                             (setf producer-wrote-prefix-p t))
                           (setf producer-waited-p
                                 (sb-thread:wait-on-semaphore
                                  consumer-started
                                  :timeout
                                  2))
                           (unless producer-waited-p
                             (error
                              "The downstream stage did not start during production."))
                           (write-string "suffix" stream)
                           (finish-output stream))
                         (values "" 0))
                       :argv)
                     nil
                     nil)
                    (nshell.application::make-evaluated-command-stage
                     (nshell.domain.parsing:make-command-node
                      (or (nshell.infrastructure.acl::%resolve-external-command "cat")
                          (error "External cat is required for this streaming pipeline test"))
                      nil)
                     :external
                     nil
                     nil
                     nil)
                    (nshell.application::make-evaluated-command-stage
                     (nshell.domain.parsing:make-command-node "function-consumer" nil)
                     :shell-function
                     (nshell.application:make-shell-function-binding
                       (lambda (&rest arguments)
                         (declare (ignore arguments))
                         (let ((stream
                                (nshell.application::pipeline-stage-stream 0)))
                           (setf received
                                 (with-output-to-string (output)
                                   (let ((first (read-char stream nil nil)))
                                     (unless first
                                       (error
                                        "The downstream stage received no bytes."))
                                     (progn
                                       (setf consumer-read-first-byte-p t)
                                       (sb-thread:signal-semaphore
                                        consumer-started))
                                     (write-char first output))
                                   (loop for character = (read-char stream nil nil)
                                         while character
                                         do (write-char character output)))))
                           (values nil 0))
                       nil
                       "function-consumer"
                       nil
                       nil)
                     nil
                     nil)))
                  (dispatcher
                   (lambda (context stage stage-io argv-strings)
                     (declare (ignore stage-io))
                     (let* ((binding
                              (nshell.application:evaluated-command-stage-binding
                               stage))
                            (stage-index (position stage stages :test (function eq)))
                            (kind
                              (nshell.application:evaluated-command-stage-dispatch-kind
                               stage)))
                       (setf (aref dispatch-results stage-index)
                             (list :stage-index stage-index :kind kind :entered t))
                       (case kind
                         (:builtin
                          (multiple-value-bind (output status)
                              (nshell.application:dispatch-builtin
                               context
                               binding
                               (nshell.application:evaluated-command-stage-arguments
                                stage)
                               :argv-strings
                               argv-strings)
                            (setf (aref dispatch-results stage-index)
                                  (list :stage-index stage-index
                                        :kind :builtin
                                        :builtin-return-values (list output status)
                                        :dispatcher-return-values
                                        (list status nil)))
                            (values status nil)))
                         (:shell-function
                          (let ((callable-return-values
                                  (multiple-value-list
                                   (funcall
                                    (nshell.application:shell-function-binding-callable
                                     binding)))))
                            (setf (aref dispatch-results stage-index)
                                  (list :stage-index stage-index
                                        :kind :shell-function
                                        :callable-return-values
                                        callable-return-values
                                        :dispatcher-return-values (list 0 nil)))
                            (values 0 nil))))))))
             (let* ((handle nil)
                    (spawn-error nil)
                    (result nil))
               (handler-case
                   (setf handle
                         (nshell.application::spawn-byte-stream-node-in-context
                          context stages (list producer-io external-io consumer-io)
                          dispatcher))
                 (nshell.application::byte-stream-execution-error (condition)
                   (error "Byte stream operation ~s failed: ~a; dispatch results: ~s; producer wrote prefix: ~s; consumer read first byte: ~s; producer waited: ~s"
                          (nshell.application::byte-stream-execution-error-operation
                           condition)
                          (let ((cause
                                  (nshell.application::byte-stream-execution-error-cause
                                   condition)))
                            (typecase cause
                              (simple-condition
                               (apply (function format) nil
                                      (simple-condition-format-control cause)
                                      (simple-condition-format-arguments cause)))
                              (t cause)))
                          (coerce dispatch-results (quote list))
                          producer-wrote-prefix-p
                          consumer-read-first-byte-p
                          producer-waited-p))
                 (nshell.application::wp-interface-not-implemented (condition)
                   (unless
                       (and (string= "L05"
                                     (nshell.application::wp-interface-not-implemented-owner-wp
                                      condition))
                            (eq (quote nshell.application::spawn-byte-stream-node-in-context)
                                (nshell.application::wp-interface-not-implemented-interface
                                 condition)))
                     (error condition))
                   (setf spawn-error condition)))
               (progn
                 (expect :builtin
                         :to-equal
                         (nshell.application:evaluated-command-stage-dispatch-kind
                          (first stages)))
                 (expect :argv
                         :to-equal
                         (nshell.application:builtin-binding-argument-mode
                          (nshell.application:evaluated-command-stage-binding
                           (first stages))))
                 (expect nil
                         :to-equal
                         (aref
                          (nshell.application::%byte-stream-stage-argvs
                           context stages)
                          0))
                 (expect (list nil t)
                         :to-equal
                         (list spawn-error (not (null handle)))))
               (when handle
                 (dolist (descriptor descriptors)
                   (sb-posix:close descriptor))
                 (setf descriptors nil)
                 (setf result
                       (handler-case
                           (nshell.application::wait-byte-stream-execution handle)
                         (nshell.application::byte-stream-execution-error (condition)
                           (error "Byte stream operation ~s failed: ~a; dispatch results: ~s; producer wrote prefix: ~s; consumer read first byte: ~s; producer waited: ~s"
                                  (nshell.application::byte-stream-execution-error-operation
                                   condition)
                                  (let ((cause
                                          (nshell.application::byte-stream-execution-error-cause
                                           condition)))
                                    (typecase cause
                                      (simple-condition
                                       (apply (function format) nil
                                              (simple-condition-format-control cause)
                                              (simple-condition-format-arguments cause)))
                                      (t cause)))
                                  (coerce dispatch-results (quote list))
                                  producer-wrote-prefix-p
                                  consumer-read-first-byte-p
                                  producer-waited-p))))
                 (progn
                   (expect t :to-be producer-wrote-prefix-p)
                   (expect t :to-be consumer-read-first-byte-p)
                   (expect
                    (list
                     (list :stage-index 0
                           :kind :builtin
                           :builtin-return-values (list "" 0)
                           :dispatcher-return-values (list 0 nil))
                     :not-run
                     (list :stage-index 2
                           :kind :shell-function
                           :callable-return-values (list nil 0)
                           :dispatcher-return-values (list 0 nil)))
                    :to-equal
                    (coerce dispatch-results (quote list)))
                   (expect t :to-be (not (null producer-waited-p))))
                 (expect "prefixsuffix" :to-equal received)
                 (expect (list 0 0 0)
                         :to-equal
                         (nshell.application::pipeline-execution-result-stage-statuses result))
                 (expect (list nil nil nil)
                         :to-equal
                         (nshell.application::pipeline-execution-result-stage-signals result))))
             (dolist (descriptor descriptors)
               (ignore-errors (sb-posix:close descriptor)))))))

  (it "timeout-seconds-p-rejects-invalid-boundaries"
    "Timeout validation accepts finite non-negative values only."
    (expect t :to-equal
            (nshell.infrastructure.acl:timeout-seconds-p 0))
    (expect t :to-equal
            (nshell.infrastructure.acl:timeout-seconds-p
             most-positive-double-float))
    (expect t :to-equal
            (nshell.infrastructure.acl:timeout-seconds-p
             least-positive-double-float))
    (expect nil :to-equal
            (nshell.infrastructure.acl:timeout-seconds-p -1))
    (expect nil :to-equal
            (nshell.infrastructure.acl:timeout-seconds-p
             sb-ext:double-float-negative-infinity))
    (expect nil :to-equal
            (nshell.infrastructure.acl:timeout-seconds-p "3600"))
    (expect nil :to-equal
            (nshell.infrastructure.acl:timeout-seconds-p nil))
    (expect nil :to-equal
            (nshell.infrastructure.acl:timeout-seconds-p
             sb-ext:double-float-positive-infinity)))

  (it "ensure-timeout-seconds-validates-operational-boundaries"
    "Operational timeout consumers reject invalid configured values."
    (expect 0 :to-equal
            (nshell.infrastructure.acl:ensure-timeout-seconds 0))
    (expect nil :to-equal
            (nshell.infrastructure.acl:ensure-timeout-seconds nil))
    (expect (lambda ()
              (nshell.infrastructure.acl:ensure-timeout-seconds -1))
            :to-throw 'error)
    (expect (lambda ()
              (nshell.infrastructure.acl:ensure-timeout-seconds "3600"))
            :to-throw 'error))

  (it "external-redirect-plan-preserves-routing-data"
    "External process routing is an immutable data boundary with no copier."
    (let ((plan (nshell.application::%make-external-process-redirect-plan
                 "stdout.log" :append
                 "stderr.log" :supersede
                 :stdout :stderr t)))
      (expect (nshell.application::%external-process-redirect-plan-p plan)
              :to-be-truthy)
      (expect (fboundp
                'nshell.application::copy-%external-process-redirect-plan)
              :to-be-falsy)
      (expect "stdout.log" :to-equal
              (nshell.application::%external-process-redirect-plan-stdout-target
               plan))
      (expect :append :to-be
              (nshell.application::%external-process-redirect-plan-stdout-mode
               plan))
      (expect "stderr.log" :to-equal
              (nshell.application::%external-process-redirect-plan-stderr-target
               plan))
      (expect :supersede :to-be
              (nshell.application::%external-process-redirect-plan-stderr-mode
               plan))
      (expect :stdout :to-be
              (nshell.application::%external-process-redirect-plan-stdout-endpoint
               plan))
      (expect :stderr :to-be
              (nshell.application::%external-process-redirect-plan-stderr-endpoint
               plan))
      (expect (nshell.application::%external-process-redirect-plan-merge-stderr-p
               plan)
              :to-be-truthy)))

  (it "external-redirect-plan-projects-domain-redirects"
    "External execution derives stream topology and file destinations from domain redirects."
    (macrolet ((expect-plan-field (redirects accessor matcher expected)
                 `(expect ,expected ,matcher
                          (funcall ,accessor
                                   (nshell.application::%external-process-redirect-plan-from
                                    ,redirects)))))
      (expect :stdout
              :to-be
              (funcall #'nshell.application::%external-process-redirect-plan-stdout-endpoint
                       (nshell.application::%external-process-redirect-plan-from nil)))
      (expect :stderr
              :to-be
              (funcall #'nshell.application::%external-process-redirect-plan-stderr-endpoint
                       (nshell.application::%external-process-redirect-plan-from nil)))
      (expect (funcall #'nshell.application::%external-process-redirect-plan-merge-stderr-p
                       (nshell.application::%external-process-redirect-plan-from nil))
              :to-be-truthy)
      (let ((separate
              (nshell.application::%external-process-redirect-plan-from
               '((:> . "out.log") (:2> . "err.log")))))
        (expect-plan-field '((:> . "out.log") (:2> . "err.log"))
                           #'nshell.application::%external-process-redirect-plan-stdout-target
                           :to-equal
                           "out.log")
        (expect-plan-field '((:> . "out.log") (:2> . "err.log"))
                           #'nshell.application::%external-process-redirect-plan-stderr-target
                           :to-equal
                           "err.log")
        (expect (nshell.application::%external-process-redirect-plan-merge-stderr-p separate)
                :to-be-falsy))
      (let ((merged
              (nshell.application::%external-process-redirect-plan-from
               '((:> . "combined.log") (:2>&1 . nil)))))
        (expect "combined.log" :to-equal
                (nshell.application::%external-process-redirect-plan-stdout-target merged))
        (expect (nshell.application::%external-process-redirect-plan-stdout-endpoint merged)
                :to-be
                (nshell.application::%external-process-redirect-plan-stderr-endpoint merged))
        (expect (nshell.application::%external-process-redirect-plan-merge-stderr-p merged)
                :to-be-truthy))))

  (it "external-wrapper-redirect-plan-preserves-merged-stream-topology"
    "A shell wrapper captures both child streams while retaining their merge policy."
    (let* ((source-plan
             (nshell.application::%make-external-process-redirect-plan
              "stdout.log" :append "stderr.log" :supersede
              :stdout :stderr nil))
           (wrapper-plan
             (nshell.application::%external-process-wrapper-redirect-plan
              source-plan)))
      (expect nil :to-equal
              (nshell.application::%external-process-redirect-plan-stdout-target
               wrapper-plan))
      (expect :supersede :to-be
              (nshell.application::%external-process-redirect-plan-stdout-mode
               wrapper-plan))
      (expect :stdout :to-be
              (nshell.application::%external-process-redirect-plan-stdout-endpoint
               wrapper-plan))
      (expect :stderr :to-be
              (nshell.application::%external-process-redirect-plan-stderr-endpoint
               wrapper-plan))
      (expect (nshell.application::%external-process-redirect-plan-merge-stderr-p
               wrapper-plan)
              :to-be-falsy
              )))

  (it "external-process-input-stream-selects-each-input-source"
    "External stage input selection is data-driven across file, string, and stdin sources."
    (host-kit:with-temporary-directory (directory)
      (let ((input-path (merge-pathnames "external-input.txt" directory)))
        (host-kit:write-file-string "file input" input-path)
        (dolist (case (list (list (namestring input-path) nil "file input")
                            (list nil "string input" "string input")))
          (destructuring-bind (target input expected) case
            (multiple-value-bind (stream opened)
                (nshell.application::%external-process-input-stream target input)
              (unwind-protect
                   (expect expected :to-equal (read-line stream))
                (when opened
                  (close opened))))))
        (let ((*standard-input* (make-string-input-stream "standard input")))
          (multiple-value-bind (stream opened)
              (nshell.application::%external-process-input-stream nil nil)
            (expect (eq *standard-input* stream) :to-be-truthy)
            (expect opened :to-be-null))))))

  (it "continues-stopped-external-process-and-ignores-resume-errors"
    "A stopped synchronous process is resumed, while a failed resume signal does not escape."
    (let ((signals nil))
      (with-temporary-function
          ('nshell.infrastructure.acl:kill-process
           (lambda (pid signal)
             (push (list pid signal) signals)))
        (expect :continue-wait :to-equal
                (nshell.application::%continue-stopped-external-process 321)))
      (expect '((-321 :sigcont)) :to-equal signals))
    (with-temporary-function
        ('nshell.infrastructure.acl:kill-process
         (lambda (pid signal)
           (declare (ignore pid signal))
           (error "resume failed")))
      (expect :continue-wait :to-equal
              (nshell.application::%continue-stopped-external-process 321))))

  (it "finishes-external-pipeline-process-with-unbounded-wait"
    "The unbounded CPS wait drains a real process and returns its output and status."
    (let* ((process (sb-ext:run-program "printf" '("waited")
                                        :output :stream
                                        :error :stream
                                        :search t))
           (stdout-buffer (make-string-output-stream))
           (stderr-buffer (make-string-output-stream))
           (redirect-plan
             (nshell.application::%make-external-process-redirect-plan
              nil :supersede nil :supersede :stdout :stdout t)))
      (let ((nshell.infrastructure.acl:*external-command-timeout* nil))
        (multiple-value-bind (output code)
            (nshell.application::%finish-external-pipeline-process
             process stdout-buffer stderr-buffer redirect-plan "printf waited" 0)
          (expect "waited" :to-equal output)
          (expect 0 :to-equal code)))))

  (it "command-substitution-timeout-defaults-to-five-minutes"
    (expect 300 :to-equal nshell.application::*command-substitution-timeout*)
    (expect (nshell.infrastructure.acl:timeout-seconds-p
             nshell.application::*command-substitution-timeout*)
            :to-be-truthy))

  (it "execute-pipeline-node-in-context-times-out-external-stages-in-cps-mode"
    "The CPS execution path drains external output and times out long-running stages."
    (let* ((context (make-test-shell-context))
           (ast (nshell.domain.parsing:make-pipeline-node
                 (list (nshell.domain.parsing:make-command-node
                        "sh"
                        (list "-c" "printf ready; sleep 5")))))
           (stdout nil)
           (stderr nil)
           (code nil))
      ;; *STANDARD-OUTPUT* is bound to a string stream because the stage's
      ;; timeout now flows through %FOREGROUND-EXTERNAL-COMMAND-TIMEOUT, which
      ;; only applies the special when stdout is NOT interactive -- and SBCL
      ;; reports the harness's standard streams as interactive even under the
      ;; Nix sandbox (same trap documented on the run-external timeout tests).
      (let ((nshell.infrastructure.acl:*external-command-timeout* 0.2)
            (*standard-output* (make-string-output-stream)))
        (setf stderr
              (with-output-to-string (*error-output*)
                (multiple-value-setq (stdout code)
                  (nshell.application::execute-pipeline-node-in-context
                   context
                   ast))))
        (expect 124 :to-equal code)
        (expect "ready" :to-equal stdout)
        (expect (search "timed out after" stderr) :to-be-truthy))))
  (it "timeout-drains-copier-output-before-terminating-the-copier"
    "A timeout drains unread child-pipe bytes before returning status 124."
    (host-kit:with-temporary-directory (directory)
      (let* ((marker (merge-pathnames "pipe-written" directory))
             (output (make-string-output-stream))
             (reader-entered (sb-thread:make-semaphore :count 0))
             (release-reader (sb-thread:make-semaphore :count 0))
             (drain-entered (sb-thread:make-semaphore :count 0))
             (drain-release (sb-thread:make-semaphore :count 0))
             (clock-calls 0)
             (process nil)
             (copier nil)
             (controller nil)
             (nshell.infrastructure.acl::*process-output-clock*
               (lambda ()
                 (incf clock-calls)
                 (case clock-calls
                   (1 0)
                   ((2 3) (* 2 internal-time-units-per-second))
                   (otherwise
                    (sb-thread:signal-semaphore drain-entered)
                    (unless (sb-thread:wait-on-semaphore drain-release :timeout 3)
                      (error "Timed out waiting for the pipe drain test"))
                    (* 3 internal-time-units-per-second)))))
             (reader
               (let ((first-read-p t))
                 (lambda (buffer input)
                   (when first-read-p
                     (setf first-read-p nil)
                     (sb-thread:signal-semaphore reader-entered)
                     (unless (sb-thread:wait-on-semaphore release-reader :timeout 3)
                       (error "Timed out waiting to release the pipe reader")))
                   (read-sequence buffer input)))))
        (unwind-protect
             (progn
               (setf process
                     (sb-ext:run-program
                      "/bin/sh"
                      (list "-c"
                            "printf tail; : > \"$1\"; exec sleep 5"
                            "nshell-pipe-drain"
                            (namestring marker))
                      :output :stream
                      :error :output
                      :search t
                      :wait nil))
               (setf copier
                     (nshell.infrastructure.acl::%start-stream-copier
                      (sb-ext:process-output process)
                      output
                      "timeout pipe drain copier"
                      reader))
               (unless (sb-thread:wait-on-semaphore reader-entered :timeout 2)
                 (error "The pipe reader did not reach its gate"))
               (loop repeat 200
                     until (probe-file marker)
                     do (sleep 0.01))
               (expect (probe-file marker) :to-be-truthy)
               (setf controller
                     (sb-thread:make-thread
                      (lambda ()
                        (unless (sb-thread:wait-on-semaphore drain-entered :timeout 3)
                          (error "The timeout did not reach the drain window"))
                        (sb-thread:signal-semaphore release-reader)
                        (loop repeat 200
                              while (sb-thread:thread-alive-p copier)
                              do (sleep 0.001))
                        (loop repeat 10 do (sb-thread:signal-semaphore drain-release)))))
               (multiple-value-bind (captured code)
                   (nshell.infrastructure.acl::%wait-process-with-copiers
                    process
                    (list copier)
                    0.1
                    (lambda () (values "success" 0))
                    (lambda () (values (get-output-stream-string output) 124)))
                 (expect "tail" :to-equal captured)
                 (expect 124 :to-equal code))
               (sb-thread:join-thread controller))
          (when process
            (when (sb-ext:process-alive-p process)
              (nshell.infrastructure.acl::%terminate-process process)))
          (when controller
            (sb-thread:signal-semaphore drain-entered)
            (sb-thread:signal-semaphore release-reader)
            (loop repeat 10 do (sb-thread:signal-semaphore drain-release))
            (when (sb-thread:thread-alive-p controller)
              (sb-thread:join-thread controller)))
          (when (and copier (sb-thread:thread-alive-p copier))
            (sb-thread:signal-semaphore release-reader)
            (sb-thread:terminate-thread copier))
          (when process
            (let ((stream (sb-ext:process-output process)))
              (when (streamp stream)
                (ignore-errors (close stream)))))))))
  (it "timeout-reports-incomplete-output-when-copier-does-not-reach-eof"
    "A timeout preserves ready bytes and reports truncation when the reader misses EOF."
    (let* ((input (make-string-input-stream "ready"))
           (output (make-string-output-stream))
           (error-output (make-string-output-stream))
           (reader-entered (sb-thread:make-semaphore :count 0))
           (release-reader (sb-thread:make-semaphore :count 0))
           (clock-calls 0)
           (process-alive t)
           (copier nil)
           (nshell.infrastructure.acl::*process-output-clock*
             (lambda ()
               (incf clock-calls)
               (case clock-calls
                 (1 0)
                 ((2 3) (* 2 internal-time-units-per-second))
                 (otherwise (* 3 internal-time-units-per-second)))))
           (reader
             (let ((read-count 0))
               (lambda (buffer stream)
                 (incf read-count)
                 (when (= read-count 2)
                   (sb-thread:signal-semaphore reader-entered)
                   (unless (sb-thread:wait-on-semaphore release-reader :timeout 3)
                     (error "Timed out waiting to release the incomplete reader")))
                 (read-sequence buffer stream)))))
      (unwind-protect
           (let ((*error-output* error-output))
             (sb-ext:without-package-locks
               (with-temporary-functions
                   (((quote sb-ext:process-alive-p)
                     (lambda (process)
                       (declare (ignore process))
                       process-alive))
                    ((quote nshell.infrastructure.acl::%terminate-process)
                     (lambda (process)
                       (declare (ignore process))
                       (setf process-alive nil))))
                 (setf copier
                       (nshell.infrastructure.acl::%start-stream-copier
                        input output "incomplete timeout test copier" reader))
                 (unless (sb-thread:wait-on-semaphore reader-entered :timeout 2)
                   (error "The reader did not reach the post-ready barrier"))
                 (multiple-value-bind (captured code)
                     (nshell.infrastructure.acl::%wait-process-with-copiers
                      :test-process (list copier) 0.1
                      (lambda () (values "success" 0))
                      (lambda () (values (get-output-stream-string output) 124)))
                   (expect "ready" :to-equal captured)
                   (expect 124 :to-equal code)
                   (expect (search "output capture incomplete after timeout"
                                   (get-output-stream-string error-output))
                           :to-be-truthy)))))
        (sb-thread:signal-semaphore release-reader)
        (when (and copier (sb-thread:thread-alive-p copier))
          (sb-thread:terminate-thread copier)))))

  (it "trim-command-substitution-output-strips-trailing-newlines"
    "Trailing \\n and \\r characters are removed; nil input becomes empty string."
    (flet ((trim (s) (nshell.application::%trim-command-substitution-output s)))
      (expect "" :to-equal (trim nil))
      (expect "" :to-equal (trim ""))
      (expect "hello" :to-equal (trim "hello"))
      (expect "hello" :to-equal (trim (format nil "hello~%")))
      (expect "hello" :to-equal (trim (format nil "hello~%~%")))
      (expect "hello" :to-equal (trim (format nil "hello~C~%" #\Return)))
      (expect "" :to-equal (trim (format nil "~%~%")))
      (expect (format nil "a~%b") :to-equal (trim (format nil "a~%b~%")))))

  (it "command-substitution-fields-splits-on-newlines"
    "Output is split on internal newlines after trailing newlines are stripped."
    (flet ((fields (s) (nshell.application::%command-substitution-fields s)))
      (expect (fields nil) :to-be-null)
      (expect (fields "") :to-be-null)
      (expect (fields (format nil "~%~%")) :to-be-null)
      (expect '("hello") :to-equal (fields "hello"))
      (expect '("hello") :to-equal (fields (format nil "hello~%")))
      (expect '("hello" "world") :to-equal (fields (format nil "hello~%world")))
      (expect '("hello" "world") :to-equal (fields (format nil "hello~%world~%")))
      (expect '("" "world") :to-equal (fields (format nil "~%world")))))

  (it "command-substitution-fields-returns-nil-on-parse-error"
    "A command string with a parse error returns nil without executing."
    (let ((context (make-test-builtins-context)))
      (expect (nshell.application::%execute-command-substitution-fields
                 context "| echo parse-error-command") :to-be-null)))

  (it "command-substitution-fields-returns-nil-on-incomplete-input"
    "An incomplete command substitution string returns nil without executing."
    (let ((context (make-test-builtins-context)))
      (expect (nshell.application::%execute-command-substitution-fields
                 context "echo 'unterminated") :to-be-null)))

  (it "command-substitution-fields-returns-nil-on-timeout"
    "A blocking command substitution logs a timeout to stderr and returns nil."
    (let ((context (make-test-builtins-context))
          (result :sentinel)
          (error-text nil))
      (setf error-text
            (with-output-to-string (*error-output*)
              (let ((nshell.application::*command-substitution-timeout* 0.001))
                (with-temporary-function
                    ('nshell.application::execute-ast-in-context
                     (lambda (ctx ast)
                       (declare (ignore ctx ast))
                       (sleep 5)
                       (values "" 0)))
                  (setf result
                        (nshell.application::%execute-command-substitution-fields
                         context "echo hello"))))))
      (expect result :to-be-null)
      (expect (search "timed out" error-text) :to-be-truthy)))

  (it "paren-balanced-end-finds-matching-close-paren"
    "paren-balanced-end returns index past the balancing ) or nil when unbalanced."
    (flet ((bal (text start) (nshell.application::%paren-balanced-end text start)))
      (expect 2 :to-equal (bal "()" 0))
      (expect 7 :to-equal (bal "(a (b))" 0))
      (expect (bal "(unclosed" 0) :to-be-null)
      (expect 4 :to-equal (bal "x(a)y" 1))))

  (it "append-command-substitution-char-extends-each-part"
    "append-command-substitution-char appends the character to every part string."
    (flet ((app (parts ch)
             (nshell.application::%append-command-substitution-char parts ch)))
      (expect '("a") :to-equal (app '("") #\a))
      (expect '("xa" "ya") :to-equal (app '("x" "y") #\a))
      (expect '("$") :to-equal (app '("") #\$))))

  (it "append-command-substitution-string-extends-each-part"
    "append-command-substitution-string appends a string to every part."
    (flet ((app (parts s)
             (nshell.application::%append-command-substitution-string parts s)))
      (expect '("abc") :to-equal (app '("") "abc"))
      (expect '("xabc" "yabc") :to-equal (app '("x" "y") "abc"))))

  (it "append-command-substitution-fields-cross-products-parts-and-fields"
    "append-command-substitution-fields produces the full cross-product of parts x fields."
    (flet ((app (parts fields)
             (nshell.application::%append-command-substitution-fields parts fields)))
      (expect '("one" "two") :to-equal (app '("") '("one" "two")))
      (expect '("xone" "xtwo" "yone" "ytwo") :to-equal (app '("x" "y") '("one" "two")))
      ;; nil fields → same as ("") → each part unchanged
      (expect '("x" "y") :to-equal (app '("x" "y") nil)))))
(describe "process-substitution-execution-boundaries"
  (it "materialize-reports-incomplete-and-non-command-bodies"
    (let ((context (make-test-shell-context)))
      (multiple-value-bind (path resource error)
          (nshell.application::%materialize-process-substitution-in-context
           context
           "<(echo |)")
        (expect path :to-be-null)
        (expect resource :to-be-null)
        (expect error :to-equal (format nil "nshell: process substitution: ~a~%" "the command is incomplete")))
      (multiple-value-bind (path resource error)
          (nshell.application::%materialize-process-substitution-in-context
           context
           "<(/bin/printf hi; /bin/printf bye)")
        (expect path :to-be-null)
        (expect resource :to-be-null)
        (expect error :to-equal (format nil "nshell: process substitution: ~a~%" "the command must be a command or pipeline")))))
  (it "materialize-expands-and-spawns-a-process-substitution"
    (let ((context (make-test-shell-context))
          (spawn-call nil))
      (with-temporary-functions
          (((quote nshell.application::%expand-command-nodes-in-context)
            (lambda (ignored-context commands)
              (declare (ignore ignored-context))
              (values commands nil nil)))
           ((quote nshell.infrastructure.acl:process-substitution-resource-path)
            (lambda (resource)
              (declare (ignore resource))
              "/dev/fd/9"))
           ((quote nshell.infrastructure.acl:spawn-process-substitution)
            (lambda (direction commands &key redirects)
              (setf spawn-call (list direction commands redirects))
              (values :resource))))
        (multiple-value-bind (path resource error)
            (nshell.application::%materialize-process-substitution-in-context
             context
             "<(/bin/printf hi)")
          (expect path :to-equal "/dev/fd/9")
          (expect resource :to-equal :resource)
          (expect error :to-be-null)
          (expect (list (first spawn-call) (third spawn-call)) :to-equal (list :input (list nil)))
          (expect (nshell.domain.parsing:command-node-command (first (second spawn-call))) :to-equal "/bin/printf")))))
  (it "materialize-reports-expansion-and-spawn-failures"
    (let ((context (make-test-shell-context)))
      (with-temporary-function
          ((quote nshell.application::%expand-command-nodes-in-context)
           (lambda (ignored-context commands)
             (declare (ignore ignored-context commands))
             (values nil "expansion failed" nil)))
        (multiple-value-bind (path resource error)
            (nshell.application::%materialize-process-substitution-in-context
             context
             "<(/bin/printf hi)")
          (expect path :to-be-null)
          (expect resource :to-be-null)
          (expect error :to-equal "expansion failed")))
      (with-temporary-functions
          (((quote nshell.application::%expand-command-nodes-in-context)
            (lambda (ignored-context commands)
              (declare (ignore ignored-context))
              (values commands nil nil)))
           ((quote nshell.infrastructure.acl:spawn-process-substitution)
            (lambda (direction commands &key redirects)
              (declare (ignore direction commands redirects))
              (error "spawn failed"))))
        (multiple-value-bind (path resource error)
            (nshell.application::%materialize-process-substitution-in-context
             context
             "<(/bin/printf hi)")
          (expect path :to-be-null)
          (expect resource :to-be-null)
          (expect (search "spawn failed" error) :to-be-truthy)))))
  (it "materialize-rejects-nested-and-internal-substitutions"
    (let ((context (make-test-shell-context))
          (aborted nil))
      (with-temporary-functions
          (((quote nshell.application::%expand-command-nodes-in-context)
            (lambda (ignored-context commands)
              (declare (ignore ignored-context))
              (values commands nil (list :nested))))
           ((quote nshell.application::%abort-process-substitution-resources)
            (lambda (resources)
              (setf aborted resources))))
        (multiple-value-bind (path resource error)
            (nshell.application::%materialize-process-substitution-in-context
             context
             "<(/bin/printf hi)")
          (expect path :to-be-null)
          (expect resource :to-be-null)
          (expect error :to-equal (format nil "nshell: process substitution: ~a~%" "nested process substitutions are not supported"))
          (expect aborted :to-equal (list :nested)))))
    (let ((context (make-test-shell-context)))
      (multiple-value-bind (path resource error)
          (nshell.application::%materialize-process-substitution-in-context
           context
           "<(echo hi)")
        (expect path :to-be-null)
        (expect resource :to-be-null)
        (expect error :to-equal (format nil "nshell: process substitution: ~a~%" "the command must be external")))))
  (it "expand-command-args-materializes-and-aborts-substitutions"
    (let ((context (make-test-shell-context))
          (command (nshell.domain.parsing:make-command-node
                    "cat"
                    (list "<(/bin/printf hi)"))))
      (with-temporary-function
          ((quote nshell.application::%materialize-process-substitution-in-context)
           (lambda (ignored-context value)
             (declare (ignore ignored-context))
             (expect value :to-equal "<(/bin/printf hi)")
             (values "/dev/fd/7" :resource nil)))
        (multiple-value-bind (args resources error)
            (nshell.application::%expand-command-args-in-context context command)
          (expect (mapcar #'nshell.domain.parsing:arg-value args) :to-equal (list "/dev/fd/7"))
          (expect resources :to-equal (list :resource))
          (expect error :to-be-null)))
      (let ((abort-called nil))
        (with-temporary-functions
            (((quote nshell.application::%materialize-process-substitution-in-context)
              (lambda (ignored-context value)
                (declare (ignore ignored-context value))
                (values nil nil "substitution failed")))
             ((quote nshell.application::%abort-process-substitution-resources)
              (lambda (resources)
                (declare (ignore resources))
                (setf abort-called t))))
          (multiple-value-bind (args resources error)
              (nshell.application::%expand-command-args-in-context context command)
            (expect args :to-be-null)
            (expect resources :to-be-null)
            (expect error :to-equal "substitution failed")
            (expect abort-called :to-be-truthy))))))
  (it "expand-command-nodes-aborts-earlier-resources-on-error"
    (let ((context (make-test-shell-context))
          (first-command (nshell.domain.parsing:make-command-node
                          "/bin/printf"
                          (list "first")))
          (second-command (nshell.domain.parsing:make-command-node
                           "/bin/printf"
                           (list "second")))
          (aborted nil)
          (calls 0))
      (with-temporary-functions
          (((quote nshell.application::%expand-command-node-in-context)
            (lambda (ignored-context command)
              (declare (ignore ignored-context))
              (incf calls)
              (if (= calls 1)
                  (values command nil (list :resource))
                  (values nil "node failed" nil))))
           ((quote nshell.application::%abort-process-substitution-resources)
            (lambda (resources)
              (setf aborted resources))))
        (multiple-value-bind (commands error resources)
            (nshell.application::%expand-command-nodes-in-context
             context
             (list first-command second-command))
          (expect commands :to-be-null)
          (expect resources :to-be-null)
          (expect error :to-equal "node failed")
          (expect aborted :to-equal (list :resource))))))
  (it "os-process-substitution-pipeline-releases-resources-after-spawn"
    (let ((captured nil)
          (released nil)
          (waited nil))
      (with-temporary-functions
          (((quote nshell.infrastructure.acl:process-substitution-resource-fd)
            (lambda (resource)
              (declare (ignore resource))
              19))
           ((quote nshell.infrastructure.acl:spawn-pipeline)
            (lambda (commands &key redirects pipefail-p preserve-fds after-spawn &allow-other-keys)
              (setf captured
                    (list commands redirects pipefail-p preserve-fds))
              (funcall after-spawn)
              23))
           ((quote nshell.infrastructure.acl:release-process-substitution-fd)
            (lambda (resource)
              (push resource released)))
           ((quote nshell.infrastructure.acl:wait-process-substitution)
            (lambda (resource)
              (push resource waited))))
        (multiple-value-bind (output code)
            (nshell.application::%execute-os-pipeline-with-process-substitutions
             '(:command)
             nil
             (list :resource)
             t)
          (expect output :to-equal "")
          (expect code :to-equal 23)
          (expect captured :to-equal (list '(:command) nil t (list 19)))
          (expect released :to-equal (list :resource :resource))
          (expect waited :to-equal (list :resource))))))
  (it "os-process-substitution-pipeline-aborts-on-spawn-failure"
    (let ((closed nil))
      (with-temporary-functions
          (((quote nshell.infrastructure.acl:process-substitution-resource-fd)
            (lambda (resource)
              (declare (ignore resource))
              19))
           ((quote nshell.infrastructure.acl:spawn-pipeline)
            (lambda (commands &key redirects pipefail-p preserve-fds after-spawn &allow-other-keys)
              (declare (ignore commands redirects pipefail-p preserve-fds after-spawn))
              (error "spawn failed")))
           ((quote nshell.infrastructure.acl:close-process-substitution)
            (lambda (resource)
              (push resource closed))))
        (multiple-value-bind (output code)
            (nshell.application::%execute-os-pipeline-with-process-substitutions
             '(:command)
             nil
             (list :resource)
             nil)
          (expect output :to-equal (format nil "nshell: ~a~%" "spawn failed"))
          (expect code :to-equal 127)
          (expect closed :to-equal (list :resource))))))
  (it "execute-command-rejects-internal-process-substitution"
    (let ((context (make-test-shell-context))
          (aborted nil)
          (command (nshell.domain.parsing:make-command-node "echo" nil)))
      (with-temporary-functions
          (((quote nshell.application::%expand-command-node-in-context)
            (lambda (ignored-context ignored-command)
              (declare (ignore ignored-context ignored-command))
              (values command nil (list :resource))))
           ((quote nshell.application::%abort-process-substitution-resources)
            (lambda (resources)
              (setf aborted resources))))
        (multiple-value-bind (output code)
            (nshell.application::execute-command-node-in-context context command)
          (expect output :to-equal (format nil "nshell: process substitution: ~a~%" "requires an external command"))
          (expect code :to-equal 127)
          (expect aborted :to-equal (list :resource))))))
  (it "execute-pipeline-rejects-cps-process-substitution"
    (let ((context (make-test-shell-context))
          (aborted nil)
          (pipeline (nshell.domain.parsing:make-pipeline-node
                     (list (nshell.domain.parsing:make-command-node "echo" nil)))))
      (with-temporary-functions
          (((quote nshell.application::%expand-command-nodes-in-context)
            (lambda (ignored-context ignored-commands)
              (declare (ignore ignored-context ignored-commands))
              (values (nshell.domain.parsing:pipeline-node-commands pipeline)
                      nil
                      (list :resource))))
           ((quote nshell.application::%abort-process-substitution-resources)
            (lambda (resources)
              (setf aborted resources))))
        (multiple-value-bind (output code)
            (nshell.application::execute-pipeline-node-in-context context pipeline)
          (expect output :to-equal (format nil "nshell: process substitution: ~a~%" "is not supported for internal or CPS pipelines"))
          (expect code :to-equal 127)
          (expect aborted :to-equal (list :resource))))))
  (it "execute-pipeline-routes-os-process-substitutions"
    (let ((context (make-test-shell-context :execution-strategy :os-pipes))
          (pipeline (nshell.domain.parsing:make-pipeline-node
                     (list (nshell.domain.parsing:make-command-node "/bin/cat" nil)))))
      (with-temporary-functions
          (((quote nshell.application::%expand-command-nodes-in-context)
            (lambda (ignored-context ignored-commands)
              (declare (ignore ignored-context ignored-commands))
              (values (nshell.domain.parsing:pipeline-node-commands pipeline)
                      nil
                      (list :resource))))
           ((quote nshell.application::%execute-os-pipeline-with-process-substitutions)
           (lambda (commands redirects resources pipefail-p)
              (declare (ignore commands redirects resources pipefail-p))
              (values "os output" 12))))
        (multiple-value-bind (output code)
            (nshell.application::execute-pipeline-node-in-context context pipeline)
          (expect output :to-equal "os output")
          (expect code :to-equal 12))))))

(describe "assistant-execution-gate-tests"
  (it "blocks-confirmation-proposals-at-ast-dispatch-until-confirmed"
    (let ((context (nshell.application:make-shell-context
                    :environment (nshell.domain.environment:make-environment)))
          (ast (nshell.domain.parsing:make-command-node
                "rm" (list "file")))
          (executed-p nil))
      (let ((nshell.application::*execution-origin* :proposal)
            (nshell.application::*execution-approval* nil))
        (with-temporary-function
            ('nshell.application::execute-command-node-in-context
             (lambda (ignored-context ignored-ast)
               (declare (ignore ignored-context ignored-ast))
               (setf executed-p t)
               (values "executed" 0)))
          (multiple-value-bind (output code)
              (nshell.application:execute-ast-in-context context ast)
            (expect nil :to-be executed-p)
            (expect 3 :to-equal code)
            (expect (search "requires confirmation" output) :to-be-truthy))))
      (let ((nshell.application::*execution-origin* :proposal)
            (nshell.application::*execution-approval* :confirm))
        (with-temporary-function
            ('nshell.application::execute-command-node-in-context
             (lambda (ignored-context ignored-ast)
               (declare (ignore ignored-context ignored-ast))
               (setf executed-p t)
               (values "executed" 0)))
          (multiple-value-bind (output code)
              (nshell.application:execute-ast-in-context context ast)
            (expect t :to-be executed-p)
            (expect "executed" :to-equal output)
            (expect 0 :to-equal code)))))))

  (it "rechecks-agent-command-name-after-variable-expansion"
    (let ((context (nshell.application:make-shell-context
                    :environment (nshell.domain.environment:make-environment)))
          (ast (nshell.domain.parsing:make-command-node
                "$NSHELL_AGENT_PIPELINE_CMD" '("-rf" "/")))
          (executed-p nil))
      (setf (nshell.application:shell-context-environment context)
            (nshell.domain.environment:env-set
             (nshell.application:shell-context-environment context)
             "NSHELL_AGENT_PIPELINE_CMD" "rm" nil))
      (let ((nshell.application::*execution-origin* :agent)
            (nshell.application::*execution-approval* :confirm))
        (with-temporary-function
            ('nshell.application::%execute-command-by-name-in-context
             (lambda (ignored-context ignored-command ignored-args)
               (declare (ignore ignored-context ignored-command ignored-args))
               (setf executed-p t)
               (values "executed" 0)))
          (multiple-value-bind (output code)
              (nshell.application:execute-ast-in-context context ast)
            (expect nil :to-be executed-p)
            (expect 4 :to-equal code)
            (expect (search "blocked" output) :to-be-truthy))))))
  (it "O08-lowercase-pipeline-operators-dispatch-through-reader"
    (cl-weave:expect-assertions 4)
    (let* ((source "(-> (quote ((:state \"stopped\" :id 7 :command \"demo\") (:state \"running\" :id 8 :command \"other\"))) (where (= :state \"stopped\")) (select :id :command))")
           (reader-result
             (first
              (nshell.domain.parsing:read-submission
               source :reader-context :sexp)))
           (form (nshell.domain.parsing:reader-result-form reader-result))
           (context (make-test-shell-context)))
      (expect "where" :to-equal
              (symbol-name (first (third form))))
      (expect "select" :to-equal
              (symbol-name (first (fourth form))))
      (multiple-value-bind (value status)
          (nshell.application:evaluate-reader-result-in-context
           context reader-result)
        (expect (quote ((:ID 7 :COMMAND "demo"))) :to-equal value)
        (expect 0 :to-equal status))))
  (it "filters records and applies value pipeline stages"
    (let ((records '((:ID 2 :NAME "ada") (:ID 1 :NAME "bob"))))
      (dolist (case (list (list "(= :id 2)" (first records))
                          (list "(/= :id 1)" (first records))
                          (list "(< :id 2)" (second records))
                          (list "(<= :id 1)" (second records))
                          (list "(> :id 1)" (first records))
                          (list "(>= :id 2)" (first records))
                          (list "(and (has :name) (match :name \"^a\"))" (first records))
                          (list "(or (= :id 2) (= :id 3))" (first records))
                          (list "(not (= :id 1))" (first records))))
        (let ((form (format nil "(where (quote ((:id 2 :name \"ada\") (:id 1 :name \"bob\"))) ~a)" (first case))))
          (expect (list (second case)) :to-equal
                  (nshell.application:evaluate-reader-result-in-context
                   (make-test-shell-context)
                   (first (nshell.domain.parsing:read-submission form :reader-context :sexp)))))))
    (expect '((:NAME nil)) :to-equal
            (nshell.application:evaluate-reader-result-in-context
             (make-test-shell-context)
             (first (nshell.domain.parsing:read-submission
                     "(where (quote ((:name nil) (:id 2))) (has :name))" :reader-context :sexp))))
    (expect 1 :to-equal
            (nshell.application:evaluate-reader-result-in-context
             (make-test-shell-context)
             (first (nshell.domain.parsing:read-submission
                     "(-> (quote ((:id 2) (:id 1))) (sort-by :id :desc) (take 1) count)" :reader-context :sexp)))))
  (it "sorts numeric and string keys ascending and rejects invalid where predicates"
    (flet ((evaluate (source)
             (nshell.application:evaluate-reader-result-in-context
              (make-test-shell-context)
              (first (nshell.domain.parsing:read-submission source :reader-context :sexp)))))
      (expect '((:id 1) (:id 2)) :to-equal
              (evaluate "(sort-by (quote ((:id 2) (:id 1))) :id)"))
      (expect '((:name "Ada") (:name "Bob")) :to-equal
              (evaluate "(sort-by (quote ((:name \"Bob\") (:name \"Ada\"))) :name)"))
      (dolist (source '("(where (quote ((:id 1))) (= :id))"
                        "(where (quote ((:id 1))) (unknown :id 1))"))
        (expect (lambda () (evaluate source)) :to-throw 'error))))

  (it "rechecks-agent-command-arguments-after-variable-expansion"
    (let ((context (nshell.application:make-shell-context
                    :environment (nshell.domain.environment:make-environment)))
          (ast (nshell.domain.parsing:make-command-node
                "rm" '("-rf" "$NSHELL_AGENT_TARGET"))))
      (setf (nshell.application:shell-context-environment context)
            (nshell.domain.environment:env-set
             (nshell.application:shell-context-environment context)
             "NSHELL_AGENT_TARGET" "/" nil))
      (let ((nshell.application::*execution-origin* :agent)
            (nshell.application::*execution-approval* :confirm))
        (with-temporary-function
            ('nshell.application::%execute-command-by-name-in-context
             (lambda (ignored-context ignored-command ignored-args)
               (declare (ignore ignored-context ignored-command ignored-args))
               (values "executed" 0)))
          (multiple-value-bind (output code)
              (nshell.application:execute-ast-in-context context ast)
            (expect 4 :to-equal code)
            (expect (search "blocked" output) :to-be-truthy))))))

(describe "prefix-assignment-tests"
  (it "bare-assignment-sets-a-shell-variable"
    (let ((context (make-test-builtins-context)))
      (multiple-value-bind (output code)
          (nshell.application::execute-command-node-in-context
           context (nshell.domain.parsing:make-command-node "FOO=bar" nil))
        (expect output :to-be-null)
        (expect 0 :to-equal code))
      (let ((environment (nshell.application:shell-context-environment context)))
        (expect "bar" :to-equal (nshell.domain.environment:env-get environment "FOO"))
        (expect (nshell.domain.environment:env-exported-p environment "FOO") :to-be-falsy))))

  (it "prefix-assignment-exports-only-for-that-command"
    (let ((context (make-test-builtins-context))
          (seen nil))
      (with-temporary-functions
          (((quote nshell.application::%execute-plain-command-node-in-context)
            (lambda (inner-context node)
              (setf seen
                    (list (nshell.domain.parsing:command-node-command node)
                          (nshell.domain.parsing:command-node-arg-values node)
                          (nshell.domain.environment:env-get
                           (nshell.application:shell-context-environment inner-context)
                           "FOO")
                          (member "FOO=bar"
                                  nshell.infrastructure.acl:*exported-environment*
                                  :test #'string=)))
              (values "" 0))))
        (nshell.application::execute-command-node-in-context
         context (nshell.domain.parsing:make-command-node "FOO=bar" (list "echo" "x"))))
      (expect "echo" :to-equal (first seen))
      (expect '("x") :to-equal (second seen))
      (expect "bar" :to-equal (third seen))
      (expect (fourth seen) :to-be-truthy)
      (expect (nshell.domain.environment:env-defined-p
               (nshell.application:shell-context-environment context) "FOO")
              :to-be-falsy)))

  (it "prefix-assignment-value-is-expanded-before-the-command-runs"
    (let ((context (make-test-builtins-context)))
      (setf (nshell.application:shell-context-environment context)
            (nshell.domain.environment:env-set
             (nshell.application:shell-context-environment context) "BASE" "/opt" nil))
      (multiple-value-bind (output code)
          (nshell.application::execute-command-node-in-context
           context (nshell.domain.parsing:make-command-node "DIR=$BASE/x" (list "echo" "$DIR")))
        (expect 0 :to-equal code)
        (expect (format nil "/opt/x~%") :to-equal output))))

  (it "child-processes-receive-the-context-exports"
    (let ((context (make-test-builtins-context))
          (seen :unset))
      (setf (nshell.application:shell-context-environment context)
            (nshell.domain.environment:env-set
             (nshell.application:shell-context-environment context) "EXPORTED_ONE" "1" t))
      (with-temporary-functions
          (((quote nshell.application::%execute-plain-command-node-in-context)
            (lambda (inner-context node)
              (declare (ignore inner-context node))
              (setf seen nshell.infrastructure.acl:*exported-environment*)
              (values "" 0))))
        (nshell.application::execute-command-node-in-context
         context (nshell.domain.parsing:make-command-node "true" nil)))
      (expect (member "EXPORTED_ONE=1" seen :test #'string=) :to-be-truthy))))

(describe "pipeline-prefix-assignment-tests" (it "each-stage-sees-only-its-own-prefix-assignment"
    "A prefix assignment on one stage must not reach a sibling stage's process."
    (let ((context (make-test-builtins-context))
          (seen nil))
      (setf (nshell.application:shell-context-execution-strategy context) :os-pipes)
      (with-temporary-functions
          (((quote nshell.application::%execute-plain-pipeline-node-in-context)
            (lambda (inner-context commands)
              (declare (ignore inner-context))
              (setf seen (list (mapcar #'nshell.domain.parsing:command-node-command commands)
                               nshell.application::*pipeline-stage-environments*))
              (values "" 0))))
        (nshell.application::execute-pipeline-node-in-context
         context
         (nshell.domain.parsing:make-pipeline-node
          (list (nshell.domain.parsing:make-command-node "SECRET=1" (list "curl" "host"))
                (nshell.domain.parsing:make-command-node "AUTH=2" (list "upload"))))))
      (expect '("curl" "upload") :to-equal (first seen))
      (let ((environments (second seen)))
        (expect 2 :to-equal (length environments))
        (expect (member "SECRET=1" (first environments) :test #'string=) :to-be-truthy)
        (expect (member "AUTH=2" (first environments) :test #'string=) :to-be-falsy)
        (expect (member "AUTH=2" (second environments) :test #'string=) :to-be-truthy)
        (expect (member "SECRET=1" (second environments) :test #'string=) :to-be-falsy))))

  (it "a-stage-without-assignments-keeps-the-session-environment"
    (let ((context (make-test-builtins-context))
          (seen :unset))
      (setf (nshell.application:shell-context-execution-strategy context) :os-pipes)
      (with-temporary-functions
          (((quote nshell.application::%execute-plain-pipeline-node-in-context)
            (lambda (inner-context commands)
              (declare (ignore inner-context commands))
              (setf seen nshell.application::*pipeline-stage-environments*)
              (values "" 0))))
        (nshell.application::execute-pipeline-node-in-context
         context
         (nshell.domain.parsing:make-pipeline-node
          (list (nshell.domain.parsing:make-command-node "cat" nil)
                (nshell.domain.parsing:make-command-node "FOO=1" (list "wc"))))))
      (expect (first seen) :to-be-null)
      (expect (member "FOO=1" (second seen) :test #'string=) :to-be-truthy)))

  (it "an-assignment-only-stage-sets-a-variable-instead-of-running-a-command"
    "FOO=bar | wc must not try to run FOO=bar as a command."
    (let ((context (make-test-builtins-context))
          (commands-seen nil))
      (with-temporary-functions
          (((quote nshell.application::%execute-plain-pipeline-node-in-context)
            (lambda (inner-context commands)
              (declare (ignore inner-context))
              (setf commands-seen
                    (mapcar #'nshell.domain.parsing:command-node-command commands))
              (values "" 0))))
        (nshell.application::execute-pipeline-node-in-context
         context
         (nshell.domain.parsing:make-pipeline-node
          (list (nshell.domain.parsing:make-command-node "FOO=bar" nil)
                (nshell.domain.parsing:make-command-node "wc" nil)))))
      (expect '("wc") :to-equal commands-seen)
      (expect "bar" :to-equal
              (nshell.domain.environment:env-get
               (nshell.application:shell-context-environment context) "FOO"))))

  (it "an-internal-stage-assignment-falls-back-to-the-shared-environment"
    "A builtin stage runs in this process, so its assignment is applied to the
context environment for the pipeline instead of a per-stage environment."
    (let ((context (make-test-builtins-context))
          (seen :unset))
      (with-temporary-functions
          (((quote nshell.application::%execute-plain-pipeline-node-in-context)
            (lambda (inner-context commands)
              (declare (ignore commands))
              (setf seen (nshell.domain.environment:env-get
                          (nshell.application:shell-context-environment inner-context)
                          "FOO"))
              (values "" 0))))
        (nshell.application::execute-pipeline-node-in-context
         context
         (nshell.domain.parsing:make-pipeline-node
          (list (nshell.domain.parsing:make-command-node "FOO=bar" (list "echo" "x"))
                (nshell.domain.parsing:make-command-node "cat" nil)))))
      (expect "bar" :to-equal seen)
      (expect (nshell.domain.environment:env-defined-p
               (nshell.application:shell-context-environment context) "FOO")
              :to-be-falsy)))
 (it "reader-prefix-assignment-is-stage-local-across-concurrent-source-functions"
  (cl-weave:expect-assertions 7)
  (let* ((environment
           (nshell.domain.environment:env-push-scope
            (nshell.domain.environment:make-default-environment)))
         (context (make-test-shell-context :environment environment))
         (prefix-entered (sb-thread:make-semaphore :count 0))
         (observer-entered (sb-thread:make-semaphore :count 0))
         (prefixed-value :unset)
         (sibling-called-p nil)
         (sibling-defined-p nil)
         (sibling-value :unset)
         (reader-result
           (first
            (nshell.domain.parsing:read-submission
             "X01_VALUE=inside x01-prefix-probe | x01-prefix-observer"
             :reader-context :auto))))
    (expect (nshell.domain.environment:env-defined-p environment "X01_VALUE")
            :to-be-falsy)
    (setf (gethash "x01-prefix-probe"
                   (nshell.application:shell-context-function-table context))
          '("prefix")
          (gethash "x01-prefix-observer"
                   (nshell.application:shell-context-function-table context))
          '("observer"))
    (with-temporary-functions
        (('nshell.application:source-lines-to-stream
          (lambda (stage-context function-body &optional source-path)
            (declare (ignore source-path))
            (let ((stage-environment
                    (nshell.application:shell-context-environment stage-context)))
              (cond
                ((equal function-body '("prefix"))
                 (setf prefixed-value
                       (nshell.domain.environment:env-get
                        stage-environment "X01_VALUE"))
                 (sb-thread:signal-semaphore prefix-entered)
                 (unless (sb-thread:wait-on-semaphore
                          observer-entered :timeout 2)
                   (error "Observer stage did not start during the prefix assignment.")))
                ((equal function-body '("observer"))
                 (setf sibling-called-p t
                       sibling-defined-p
                         (nshell.domain.environment:env-defined-p
                          stage-environment "X01_VALUE")
                       sibling-value
                         (nshell.domain.environment:env-get
                          stage-environment "X01_VALUE"))
                 (sb-thread:signal-semaphore observer-entered)
                 (unless (sb-thread:wait-on-semaphore
                          prefix-entered :timeout 2)
                   (error "Prefix stage did not start with the observer.")))
                (t
                 (error "Unexpected source function body: ~s" function-body))))
            (values nil 0))))
      (multiple-value-bind (value status)
          (nshell.application:evaluate-reader-result-in-context
           context reader-result)
        (declare (ignore value))
        (expect 0 :to-equal status)
        (expect "inside" :to-equal prefixed-value)
        (expect t :to-equal sibling-called-p)
        (expect nil :to-equal sibling-defined-p)
        (expect nil :to-equal sibling-value)
        (expect (nshell.domain.environment:env-defined-p
                 (nshell.application:shell-context-environment context)
                 "X01_VALUE")
                :to-be-falsy))))))

(describe "external-stage-environment-tests"
  (it "an-in-process-pipeline-stage-spawns-with-the-shell-environment"
    "A pipeline that contains a builtin runs its external stages in this
process; those children still need the shell's exported variables."
    (let ((nshell.infrastructure.acl:*exported-environment* '("FOO=bar")))
      (expect '("FOO=bar")
              :to-equal
              (nshell.infrastructure.acl:external-command-environment)))
    (let ((nshell.infrastructure.acl:*exported-environment* nil))
      (expect (nshell.infrastructure.acl:external-command-environment)
              :to-be-truthy)))

  (it "reader-missing-command-reports-on-stderr"
    (cl-weave:expect-assertions 7)
    (flet ((evaluate-reader-source (context source)
             (handler-case
                 (nshell.application:evaluate-reader-result-in-context
                  context
                  (first
                   (nshell.domain.parsing:read-submission
                    source :reader-context :auto)))
               (nshell.application:command-failed (condition)
                 (values nil
                         (or
                          (nshell.application::command-failed-pipeline-status condition)
                          (nshell.application:command-failed-status condition)))))))
      (let* ((diagnostic
               (format nil "nshell: x01-missing-stage-command: command not found~%"))
             (standalone-context
               (make-test-shell-context
                :environment (nshell.domain.environment:make-default-environment)))
             (standalone-error (make-string-output-stream))
             (standalone-output nil)
             (standalone-status nil))
        (let ((*error-output* standalone-error)
              (nshell.infrastructure.acl:*command-not-found-hook* nil))
          (setf standalone-output
                (capture-standard-output
                  (multiple-value-bind (value status)
                      (evaluate-reader-source
                       standalone-context "x01-missing-stage-command")
                    (declare (ignore value))
                    (setf standalone-status status)))))
        (expect 127 :to-equal standalone-status)
        (expect "" :to-equal standalone-output)
        (expect diagnostic :to-equal (get-output-stream-string standalone-error))
        (let* ((pipeline-context
                 (make-test-shell-context
                  :environment (nshell.domain.environment:make-default-environment)))
               (pipeline-error (make-string-output-stream))
               (pipeline-output nil)
               (pipeline-status nil)
               (downstream-input :unset))
          (setf (gethash "x01-downstream-capture"
                         (nshell.application:shell-context-function-table
                          pipeline-context))
                '("consume"))
          (with-temporary-functions
              (('nshell.application:source-lines-to-stream
                (lambda (context function-body &optional source-path)
                  (declare (ignore context source-path))
                  (unless (equal function-body '("consume"))
                    (error "Unexpected source function body: ~s" function-body))
                  (setf downstream-input
                        (with-output-to-string (output)
                          (loop for character = (read-char *standard-input* nil nil)
                                while character
                                do (write-char character output))))
                  (values downstream-input 0))))
            (let ((*error-output* pipeline-error)
                  (nshell.infrastructure.acl:*command-not-found-hook* nil))
              (setf pipeline-output
                    (capture-standard-output
                      (multiple-value-bind (value status)
                          (evaluate-reader-source
                           pipeline-context
                           "x01-missing-stage-command | x01-downstream-capture")
                        (declare (ignore value))
                        (setf pipeline-status status)))))
            (expect 0 :to-equal pipeline-status)
            (expect "" :to-equal pipeline-output)
            (expect diagnostic :to-equal
                    (get-output-stream-string pipeline-error))
            (expect "" :to-equal downstream-input)))))))
(describe "execute-pipeline-reader-terminal-dispatch-tests"
  (it "reader-single-external-command-uses-evaluated-terminal-arguments"
      (cl-weave:expect-assertions 6)
      (let* ((command
              (or (nshell.infrastructure.acl::%resolve-external-command "printf")
                  (error "External printf is required for this terminal test")))
             (environment
              (nshell.domain.environment:env-set
               (nshell.domain.environment:make-default-environment)
               "X01_TERM_ARG" "reader value" t))
             (context (make-test-shell-context :environment environment))
             (reader-result
              (let ((result
                      (first
                       (nshell.domain.parsing:read-submission
                        (format nil "~a \"$X01_TERM_ARG\"" command)
                        :reader-context :auto))))
                (expect
                 (nshell.domain.parsing:command-node-p
                  (nshell.domain.parsing:reader-result-form result))
                 :to-be-truthy)
                result))
             (runner-calls 0)
             (seen nil)
             (exported-before nshell.infrastructure.acl:*exported-environment*))
        (with-temporary-functions
         (((quote nshell.application::%run-terminal-command)
           (lambda (inner-context inner-command arguments)
             (declare (ignore inner-context))
             (setf seen
                   (list inner-command arguments
                         (not
                          (null
                           (member "X01_TERM_ARG=reader value"
                                   nshell.infrastructure.acl:*exported-environment*
                                   :test (function string=))))))
             (values nil 23)))
          ((quote nshell.application::%run-terminal-pipeline)
           (lambda (&rest arguments)
             (declare (ignore arguments))
             (error "A standalone command must use the terminal command runner"))))
         (let ((nshell.application:*foreground-terminal-runner*
                (lambda (thunk)
                  (incf runner-calls)
                  (funcall thunk))))
           (multiple-value-bind (output status)
               (nshell.presentation::call-with-command-failure-restarts
                (lambda ()
                  (nshell.application:evaluate-reader-result-in-context
                   context reader-result)))
             (expect nil :to-equal output)
             (expect 23 :to-equal status)))
         (expect 1 :to-equal runner-calls)
         (expect (list command (list "reader value") t) :to-equal seen)
         (expect exported-before
                 :to-equal nshell.infrastructure.acl:*exported-environment*))))
  (it "reader-single-external-command-redirects-through-terminal-pipeline"
      (cl-weave:expect-assertions 6)
      (let* ((command
              (or (nshell.infrastructure.acl::%resolve-external-command "printf")
                  (error "External printf is required for this terminal test")))
             (context (make-test-shell-context :execution-strategy :os-pipes))
             (reader-result
              (let ((result
                     (first
                      (nshell.domain.parsing:read-submission
                       (format nil "~a redirected > /dev/null" command)
                       :reader-context :auto))))
                (expect
                 (nshell.domain.parsing:command-node-p
                  (nshell.domain.parsing:reader-result-form result))
                 :to-be-truthy)
                result))
             (runner-calls 0)
             (seen nil)
             (exported-before nshell.infrastructure.acl:*exported-environment*))
        (with-temporary-functions
         (((quote nshell.application::%run-terminal-command)
           (lambda (&rest arguments)
             (declare (ignore arguments))
             (error "A redirected command must use the terminal pipeline runner")))
          ((quote nshell.application::%run-terminal-pipeline)
           (lambda (inner-context commands redirects)
             (declare (ignore inner-context))
             (setf seen
                   (list
                    (mapcar
                     (function nshell.domain.parsing:command-node-command)
                     commands)
                    (mapcar
                     (function nshell.domain.parsing:command-node-arg-values)
                     commands)
                    redirects))
             (values nil 19 (list 19)))))
         (let ((nshell.application:*foreground-terminal-runner*
                (lambda (thunk)
                  (incf runner-calls)
                  (funcall thunk))))
           (multiple-value-bind (output status)
               (nshell.presentation::call-with-command-failure-restarts
                (lambda ()
                  (nshell.application:evaluate-reader-result-in-context
                   context reader-result)))
             (expect nil :to-equal output)
             (expect 19 :to-equal status)))
         (expect 1 :to-equal runner-calls)
         (expect
          (list (list command)
                (list (list "redirected"))
                (list (list (cons :> "/dev/null"))))
          :to-equal seen)
         (expect exported-before
                 :to-equal nshell.infrastructure.acl:*exported-environment*))))
  (it "reader-single-external-command-fd-duplication-uses-terminal-pipeline"
      (cl-weave:expect-assertions 6)
      (let* ((command
              (or (nshell.infrastructure.acl::%resolve-external-command "printf")
                  (error "External printf is required for this terminal test")))
             (context (make-test-shell-context))
             (reader-result
              (let ((result
                     (first
                      (nshell.domain.parsing:read-submission
                       (format nil "~a redirected 3>&1" command)
                       :reader-context :auto))))
                (expect
                 (nshell.domain.parsing:command-node-p
                  (nshell.domain.parsing:reader-result-form result))
                 :to-be-truthy)
                result))
             (runner-calls 0)
             (seen nil)
             (exported-before nshell.infrastructure.acl:*exported-environment*))
        (with-temporary-functions
         (((quote nshell.application::%run-terminal-command)
           (lambda (&rest arguments)
             (declare (ignore arguments))
             (error "A redirected command must use the terminal pipeline runner")))
          ((quote nshell.application::%run-terminal-pipeline)
           (lambda (inner-context commands redirects)
             (declare (ignore inner-context commands))
             (setf seen redirects)
             (values nil 19 (list 19)))))
         (let ((nshell.application:*foreground-terminal-runner*
                (lambda (thunk)
                  (incf runner-calls)
                  (funcall thunk))))
           (multiple-value-bind (output status)
               (nshell.presentation::call-with-command-failure-restarts
                (lambda ()
                  (nshell.application:evaluate-reader-result-in-context
                   context reader-result)))
             (expect nil :to-equal output)
             (expect 19 :to-equal status)))
         (expect 1 :to-equal runner-calls)
         (let* ((stage-redirects (first seen))
                (redirect-entry (first stage-redirects)))
           (expect
            (and (= 1 (length seen))
                 (= 1 (length stage-redirects))
                 (consp redirect-entry)
                 (eq :fd-dup (car redirect-entry))
                 (let ((target (cdr redirect-entry)))
                   (and (nshell.domain.parsing:redirect-fd-dup-target-p target)
                        (= 3
                           (nshell.domain.parsing:redirect-fd-dup-target-source
                            target))
                        (= 1
                           (nshell.domain.parsing:redirect-fd-dup-target-target
                            target))
                        (eq :output
                            (nshell.domain.parsing:redirect-fd-dup-target-operator
                             target)))))
            :to-be-truthy))
         (expect exported-before
                 :to-equal nshell.infrastructure.acl:*exported-environment*))))
  (it "reader-external-only-pipeline-uses-terminal-pipeline-runner"
    (cl-weave:expect-assertions 8)
    (let* ((printf-command
             (or (nshell.infrastructure.acl::%resolve-external-command "printf")
                 (error "External printf is required for this terminal test")))
           (tr-command
             (or (nshell.infrastructure.acl::%resolve-external-command "tr")
                 (error "External tr is required for this terminal test")))
           (environment
             (nshell.domain.environment:env-set
              (nshell.domain.environment:make-default-environment)
              "X01_TERM_ARG" "reader value" t))
           (context (make-test-shell-context :environment environment))
           (reader-result
              (let ((result
                      (first
                       (nshell.domain.parsing:read-submission
                        (format nil "~a \"%s\" \"$X01_TERM_ARG\" | ~a a-z A-Z"
                                printf-command tr-command)
                        :reader-context :auto))))
                (expect
                 (nshell.domain.parsing:pipeline-node-p
                  (nshell.domain.parsing:reader-result-form result))
                 :to-be-truthy)
                result))
           (runner-calls 0)
           (seen-commands nil)
           (seen-arguments nil)
           (seen-redirects :unset)
           (seen-exported-p nil))
      (with-temporary-functions
          (((quote nshell.application::%run-terminal-command)
            (lambda (&rest arguments)
              (declare (ignore arguments))
              (error "An external pipeline must use the terminal pipeline runner")))
           ((quote nshell.application::%run-terminal-pipeline)
            (lambda (inner-context commands redirects)
              (declare (ignore inner-context))
              (setf seen-commands
                    (mapcar
                     (function nshell.domain.parsing:command-node-command)
                     commands)
                    seen-arguments
                    (mapcar
                     (function nshell.domain.parsing:command-node-arg-values)
                     commands)
                    seen-redirects redirects
                    seen-exported-p
                    (not
                     (null
                      (member "X01_TERM_ARG=reader value"
                              nshell.infrastructure.acl:*exported-environment*
                              :test (function string=)))))
              (values nil 7 (list 0 7)))))
        (let ((nshell.application:*foreground-terminal-runner*
                (lambda (thunk)
                  (incf runner-calls)
                  (funcall thunk))))
          (multiple-value-bind (output status)
              (nshell.presentation::call-with-command-failure-restarts
                (lambda ()
                  (nshell.application:evaluate-reader-result-in-context
                   context reader-result)))
            (expect nil :to-equal output)
            (expect 7 :to-equal status)))
        (expect 1 :to-equal runner-calls)
        (expect (list printf-command tr-command) :to-equal seen-commands)
        (expect (list (list "%s" "reader value") (list "a-z" "A-Z"))
                :to-equal seen-arguments)
        (expect nil :to-equal seen-redirects)
        (expect t :to-equal seen-exported-p))))
  (it "reader-shell-function-pipeline-enforces-function-call-depth"
    (cl-weave:expect-assertions 3)
    (let* ((context (make-test-shell-context))
           (stage nil)
           (stage-io
             (nshell.application::make-pipeline-stage-io
              nil nil nil
              (list (cons 0 *standard-input*)
                    (cons 1 *standard-output*)
                    (cons 2 *error-output*))))
           (observed-depth nil)
           (binding
             (nshell.application:make-shell-function-binding
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (setf observed-depth nshell.application::*function-call-depth*)
                (nshell.application::%reader-dispatch-internal-stage
                 context stage stage-io nil))
              nil "recursive-shell-function" nil nil)))
      (setf stage
            (nshell.application:make-evaluated-command-stage
             (nshell.domain.parsing:make-command-node
              "recursive-shell-function" nil)
             :shell-function binding nil nil nil))
      (let ((nshell.application::*function-call-depth* 127))
        (expect
         (lambda ()
           (nshell.application::%reader-dispatch-internal-stage
            context stage stage-io nil))
         :to-throw (quote simple-error))
        (expect 127 :to-equal nshell.application::*function-call-depth*))
      (expect 128 :to-equal observed-depth)))
  (it "propagates real defcmd status through pipelines and sequences"
    (dolist (case (list (list "p2-status && echo skipped" 7)
                        (list "(p2-status) (cl:print $status)" 7)))
      (with-builtins-source (output code context
                             (list "(defcmd p2-status () (^sh \"-c\" \"exit 7\"))"
                                   (first case)))
        (declare (ignore output context))
        (expect (second case) :to-equal code)))
    ;; The last stage is cat, so only $pipestatus shows the defcmd status.
    (let* ((cat (namestring (merge-pathnames "cat" (uiop:ensure-directory-pathname
                                                    (or (uiop:getenv "NSHELL_SPEC_BIN_DIR") "/bin")))))
           (context (make-test-builtins-context :filesystem (%make-source-pipeline-test-filesystem cat))))
      (with-called-source (output code context
                           (list "(defcmd p2-status () (^sh \"-c\" \"exit 7\"))"
                                 (format nil "p2-status | ~a" cat)
                                 "echo $pipestatus"))
        (expect (format nil "7 0~%") :to-equal output)
        (expect 0 :to-equal code)))
    (with-builtins-source (output code context
                           (list "(defcmd p2-status () (^sh \"-c\" \"exit 7\"))"
                                 "p2-status || echo recovered"))
      (declare (ignore context))
      (expect (format nil "recovered~%") :to-equal output)
      (expect 0 :to-equal code))
    (with-builtins-source (output code context
                           (list "(defcmd p2-inherited () (cl:print $status))"
                                 "(false)" "(p2-inherited)"))
      (declare (ignore context))
      (expect (format nil "~%1 ") :to-equal output)
      (expect 0 :to-equal code))
    (let* ((context (make-test-shell-context))
           (stage-io (nshell.application::make-pipeline-stage-io
                      nil nil nil (list (cons 0 *standard-input*)
                                        (cons 1 *standard-output*)
                                        (cons 2 *error-output*)))))
      (expect '(7 0 0) :to-equal
              (mapcar (lambda (status)
                        (let* ((binding (nshell.application:make-shell-function-binding
                                         (lambda (&rest args)
                                           (declare (ignore args))
                                           (values :value status))
                                         nil "status-test" nil nil))
                               (stage (nshell.application:make-evaluated-command-stage
                                       (nshell.domain.parsing:make-command-node "status-test" nil)
                                       :shell-function binding nil nil nil)))
                          (nth-value 0 (nshell.application::%reader-dispatch-internal-stage
                                        context stage stage-io nil))))
                      '(7 nil :other))))
    (with-builtins-source (output code context
                           (list "(defcmd p2-observed () (^sh \"-c\" \"exit 7\"))"
                                 "(p2-observed) (cl:print $status)"))
      (declare (ignore context))
      (expect (format nil "~%7 ") :to-equal output)
      (expect 7 :to-equal code)))
  (it "does not let capture inside defcmd leave the inherited status as the result"
    (dolist (body (list "(cl:print (capture (echo hi)))"
                        "(cl:print (capture-lines (echo hi)))"
                        "(cl:print (run (echo hi)))"))
      (with-builtins-source (output code context
                             (list (format nil "(defcmd p2-capture () ~a)" body)
                                   "(false)" "(p2-capture)"))
        (declare (ignore output context))
        (expect 0 :to-equal code))))
  (it "reader-single-internal-stage-runs-synchronously-with-stage-io"
      (cl-weave:expect-assertions 5)
      (let* ((context (make-test-shell-context))
             (command-node
              (nshell.domain.parsing:make-command-node
               "sync-function" nil))
             (observed-depth nil)
             (binding
              (nshell.application:make-shell-function-binding
               (lambda (&rest arguments)
                 (declare (ignore arguments))
                 (setf observed-depth nshell.application::*function-call-depth*)
                 (write-string "sync")
                 0)
               nil "sync-function" nil nil))
             (stage
              (nshell.application:make-evaluated-command-stage
               command-node :shell-function binding nil nil nil)))
        (with-temporary-function
         ('nshell.application::spawn-byte-stream-node-in-context
          (lambda (&rest arguments)
            (declare (ignore arguments))
            (error "A single internal stage must not spawn a worker thread")))
         (let ((nshell.application::*function-call-depth* 0))
           (let ((output
                  (with-output-to-string (stream)
                    (let ((*standard-output* stream))
                      (multiple-value-bind (value status)
                          (nshell.application:execute-reader-ast-in-context
                           context command-node
                           (lambda (ignored-context ignored-command)
                             (declare (ignore ignored-context ignored-command))
                             stage))
                        (expect nil :to-equal value)
                        (expect 0 :to-equal status))))))
             (expect "sync" :to-equal output))
           (expect 1 :to-equal observed-depth)
           (expect 0 :to-equal nshell.application::*function-call-depth*)))))
  (it "reader-pipeline-stage-thread-inherits-function-call-depth"
    (cl-weave:expect-assertions 2)
    (let* ((threads (make-array 1 :initial-element nil))
           (failures (make-array 1 :initial-element nil))
           (observed-depth :unset)
           (stage-io
             (nshell.application::make-pipeline-stage-io
              nil nil nil
              (list (cons 0 *standard-input*)
                    (cons 1 *standard-output*)
                    (cons 2 *error-output*))))
           (state
             (nshell.application::%make-byte-stream-execution-state
              :stage-ios (list stage-io)
              :threads threads
              :failures failures
              :stream-caches (make-array 1 :initial-element nil))))
      (let ((nshell.application::*function-call-depth* 17))
        (nshell.application::%byte-stream-launch-thread
         state 0
         (lambda ()
           (setf observed-depth
                 nshell.application::*function-call-depth*))))
      (sb-thread:join-thread (aref threads 0))
      (expect nil :to-equal (aref failures 0))
      (expect 17 :to-equal observed-depth)))
  (it "reader-byte-stream-pipeline-honors-pipefail"
    (cl-weave:expect-assertions 2)
    (let* ((context (make-test-shell-context))
           (stages
             (list
              (nshell.application:make-evaluated-command-stage
               (nshell.domain.parsing:make-command-node "pipefail-producer" nil)
               :shell-function nil nil nil)
              (nshell.application:make-evaluated-command-stage
               (nshell.domain.parsing:make-command-node "pipefail-consumer" nil)
               :shell-function nil nil nil)))
           (stage-ios
             (loop repeat 2
                   collect
                   (nshell.application:make-pipeline-stage-io
                    nil nil nil
                    (list (cons 0 *standard-input*)
                          (cons 1 *standard-output*)
                          (cons 2 *error-output*)))))
           (dispatcher
             (lambda (ignored-context stage ignored-stage-io ignored-argv)
               (declare (ignore ignored-context ignored-stage-io ignored-argv))
               (values
                (if (string=
                     "pipefail-producer"
                     (nshell.domain.parsing:command-node-command
                      (nshell.application:evaluated-command-stage-command-node
                       stage)))
                    7 0)
                nil))))
      (setf (nshell.application:shell-context-pipefail-p context) t)
      (let* ((handle
               (nshell.application::spawn-byte-stream-node-in-context
                context stages stage-ios dispatcher))
             (result
               (nshell.application::wait-byte-stream-execution handle)))
        (expect (quote (7 0)) :to-equal
                (nshell.application:pipeline-execution-result-stage-statuses
                 result))
        (expect 7 :to-equal
                (nshell.application:pipeline-execution-result-status result))))))

(describe "pipeline-upstream-broken-pipe-tests"
  ;; The builtin string repeat writes 600 KB, more than any default pipe
  ;; capacity, so its write either blocks until the reader exits or starts
  ;; after it; both end in EPIPE. The nested producer runs it as the last stage
  ;; of the function's own pipeline, so its EPIPE reaches the outer stage
  ;; wrapped.
  (labels ((broken-pipe-lines (consumer &key nested)
             (if nested
                 (list "(defun f () (| (true) (string repeat -n 100000 123456)))"
                       (format nil "f | ~A" consumer))
                 (list (format nil "string repeat -n 100000 123456 | ~A" consumer))))
           (run-batch (lines)
             (with-repl-test-state
               (let* ((code nil)
                      (stdout nil)
                      (stderr
                        (with-output-to-string (*error-output*)
                          (setf stdout
                                (with-output-to-string (*standard-output*)
                                  (let ((*standard-input*
                                          (make-string-input-stream
                                           (format nil "~{~A~%~}" lines))))
                                    (setf code
                                          (nshell.presentation:run-repl-batch))))))))
                 (values code stdout stderr)))))
    (dolist (nested '(nil t))
      (let ((nested nested)
            (suffix (if nested "-nested" "")))
        (it (format nil "upstream-builtin-epipe-keeps-last-stage-signal-status~A"
                    suffix)
          "A builtin writing into a pipe whose reader was killed by SIGTERM yields the reader's 143, not a shell error."
          (multiple-value-bind (code stdout stderr)
              (run-batch (broken-pipe-lines "sh -c 'exec 0<&-; kill -TERM $$'"
                                            :nested nested))
            (expect stderr :to-equal "")
            (expect code :to-equal 143)
            (expect stdout :to-equal "")))

        (it (format nil "upstream-builtin-epipe-records-sigpipe-stage-status~A"
                    suffix)
          "The upstream stage that hit EPIPE reports 128+SIGPIPE while the pipeline keeps the last stage's status."
          (multiple-value-bind (code stdout stderr)
              (run-batch (broken-pipe-lines "sh -c 'exec 0<&-; exit 0'; echo $pipestatus"
                                            :nested nested))
            (expect stderr :to-equal "")
            (expect code :to-equal 0)
            (expect stdout
                    :to-equal (format nil "~D 0~%" (+ 128 sb-unix:sigpipe)))))))))
