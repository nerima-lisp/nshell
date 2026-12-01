(in-package #:nshell/test)

(describe "repl-tests"
  ;; Retained: NIL process and unsupported node are distinct validation boundaries.
  (it "background-stage-boundaries-handle-unavailable-pids-and-invalid-nodes"
    "Background execution keeps process registration optional and rejects unsupported AST nodes."
    (expect nil :to-equal
            (nshell.application::%background-process-pid nil))
    (multiple-value-bind (message code)
        (nshell.application::%spawn-background-node-in-context
         (make-test-shell-context)
         (nshell.domain.parsing::make-sequence-node nil nil))
      (expect "nshell: cannot run construct in background~%" :to-equal message)
      (expect 1 :to-equal code)))

  ;; Retained: this checks expansion through an actual background process.
  (it "repl-background-execution-expands-command-position-word"
    "Background execution expands the command word before spawning."
    (with-repl-test-state
      (let ((nshell.application:*job-monitor*
              (nshell.domain.job-control:make-job-monitor)))
        (repl-test-set-env "CMD" "true")
        (with-complete-command-line (result ast "$CMD bg-word")
          (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
          (let ((sequence (nshell.domain.parsing::make-sequence-node
                           (list ast)
                           '(:amp))))
            (multiple-value-bind (output-text code)
                (call-repl-execute-ast sequence)
              (expect "" :to-equal output-text)
              (expect 0 :to-equal code))
            (let* ((entries (collect-monitor-entries
                             nshell.application:*job-monitor*))
                   (job (test-monitor-entry-job (first entries))))
              (expect 1 :to-equal (length entries))
              (expect "true bg-word" :to-equal (nshell.domain.execution:job-command-display-string
                            job))))))))

  ;; Retained: exact diagnostic text and empty expansion are public error cases.
  (it "repl-background-execution-rejects-ambiguous-command-position-expansion"
    "Background execution rejects empty or multi-field command name expansion."
    (dolist (case '(("" 0)
                    ("echo split" 2)))
      (destructuring-bind (value expected-fields) case
        (with-repl-test-state
          (let ((nshell.application:*job-monitor*
                  (nshell.domain.job-control:make-job-monitor)))
            (repl-test-set-env "CMD" value)
            (with-complete-command-line (result ast "$CMD bg-word")
              (expect (nshell.domain.parsing:parse-errors result) :to-be-null)
              (let ((sequence (nshell.domain.parsing::make-sequence-node
                               (list ast)
                               '(:amp))))
                (multiple-value-bind (output-text code)
                    (call-repl-execute-ast sequence)
                  (expect 127 :to-equal code)
                  (expect (format nil "nshell: $CMD: command name expansion produced ~d fields~%"
                                        expected-fields) :to-equal output-text)
                  (expect (collect-monitor-entries
                             nshell.application:*job-monitor*) :to-be-null)))))))))

  ;; Retained: this checks process redirection and resulting file contents.
  (it "repl-background-command-applies-redirections"
    "Background commands should apply redirects before spawning the process."
    (with-repl-test-state
        (let ((nshell.application:*job-monitor*
                (nshell.domain.job-control:make-job-monitor)))
          (with-temporary-output-file (output :prefix "nshell-bg-redirect-")
            (let ((ast (nshell.domain.parsing::make-sequence-node
                        (list (nshell.domain.parsing:make-command-node
                               "printf"
                               (list (nshell.domain.parsing:make-command-arg "%s" :single) "bg" ">" output)))
                        '(:amp))))
              (multiple-value-bind (output-text code)
                  (call-repl-execute-ast ast)
                (declare (ignore output-text code)))
              (expect (wait-for-file-content output "bg") :to-be-truthy)
              (let* ((entries (collect-monitor-entries
                               nshell.application:*job-monitor*))
                     (job (test-monitor-entry-job (first entries))))
                (expect 1 :to-equal (length entries))
                (expect "printf %s bg" :to-equal (nshell.domain.execution:job-command-display-string
                              job)))
              (expect (probe-file output) :to-be-truthy)
              (expect "bg" :to-equal (host-kit:read-file-string output)))))))

  ;; Retained: this checks actual pipeline processes and redirected output.
  (it "repl-background-pipeline-registers-processes-and-applies-redirections"
    "Background pipelines should spawn every stage and keep their redirects."
    (with-repl-test-state
        (let ((nshell.application:*job-monitor*
                (nshell.domain.job-control:make-job-monitor)))
          (with-temporary-output-file (output :prefix "nshell-bg-pipeline-")
            (let* ((pipeline (nshell.domain.parsing:make-pipeline-node
                              (list (nshell.domain.parsing:make-command-node
                                     "printf"
                                     (list (nshell.domain.parsing:make-command-arg "%s" :single) "bg-pipe"))
                                    (nshell.domain.parsing:make-command-node
                                     "cat"
                                     (list ">" output)))))
                   (ast (nshell.domain.parsing::make-sequence-node
                         (list pipeline)
                         '(:amp))))
              (multiple-value-bind (output-text code)
                  (call-repl-execute-ast ast)
                (declare (ignore output-text code)))
              (expect (wait-for-file-content output "bg-pipe") :to-be-truthy)
              (let* ((entries (collect-monitor-entries
                               nshell.application:*job-monitor*))
                     (job (test-monitor-entry-job (first entries))))
                (expect 1 :to-equal (length entries))
                (expect 2 :to-equal (length (nshell.domain.execution:job-pids job)))
                (expect (nshell.domain.execution:job-background-p job) :to-be-truthy)
                (expect "printf %s bg-pipe | cat" :to-equal (nshell.domain.execution:job-command-display-string
                              job)))
              (expect (probe-file output) :to-be-truthy)
              (expect "bg-pipe" :to-equal (host-kit:read-file-string output)))))))

  ;; Retained: exact notifications and wait consumption form an integration scenario.
  (it "reap-background-jobs-notifies-and-retains-completed-status"
    "Reaping notifies once, then wait can read and consume the saved status."
    (with-repl-test-state
      (let* ((monitor (nshell.domain.job-control:make-job-monitor))
             (completed-job (make-test-job 0 "sleep"))
             (alive-job (make-test-job 1 "sleep"))
             (completed-proc :completed)
             (alive-proc :alive)
             (completed-job-id (nshell.domain.job-control:monitor-add-job
                                monitor completed-job))
             (alive-job-id (nshell.domain.job-control:monitor-add-job
                            monitor alive-job)))
        (let ((nshell.application:*job-monitor* monitor))
          (repl-test-register-process-entry completed-job-id completed-proc)
          (repl-test-register-process-entry alive-job-id alive-proc)
          (let ((nshell.presentation::*background-proc-alive-p*
                  (lambda (proc)
                    (eq proc alive-proc)))
                (nshell.presentation::*background-proc-wait*
                  (lambda (proc)
                    (declare (ignore proc))))
                (nshell.presentation::*background-proc-exit-code*
                  (lambda (proc)
                    (declare (ignore proc))
                    17))
                (output nil)
                (second-output nil))
            (setf output
                  (with-output-to-string (out)
                    (let ((*standard-output* out))
                      (nshell.presentation::reap-background-jobs))))
            (setf second-output
                  (with-output-to-string (out)
                    (let ((*standard-output* out))
                      (nshell.presentation::reap-background-jobs))))
            (expect (format nil "[1] Done sleep~%") :to-equal output)
            (expect "" :to-equal second-output)
            (expect (repl-test-process-entry completed-job-id) :to-be-null)
            (expect (repl-test-process-entry alive-job-id)
                    :to-be alive-proc)
            (expect (nshell.domain.job-control:monitor-find-job
                     monitor completed-job-id)
                    :to-be completed-job)
            (expect (nshell.domain.execution:job-state completed-job)
                    :to-be :completed)
            (expect (nshell.domain.execution:job-exit-code completed-job)
                    :to-equal 17)
            (expect (nshell.domain.execution:job-state alive-job)
                    :to-be :created)
            (let ((listings (nshell.application:jobs monitor)))
              (expect 1 :to-equal (length listings))
              (expect alive-job-id :to-be
                      (nshell.application:job-listing-id (first listings))))
            (let ((context (make-test-shell-context :job-monitor monitor)))
              (multiple-value-bind (wait-output wait-code)
                  (call-builtin context "wait"
                                (list (format nil "%~d" completed-job-id)))
                (expect wait-output :to-be-null)
                (expect 17 :to-equal wait-code))
              (expect (nshell.domain.job-control:monitor-find-job
                       monitor completed-job-id)
                      :to-be-null)
              (multiple-value-bind (jobs-output jobs-code)
                  (call-builtin context "jobs" nil)
                (expect (format nil "[2] Created sleep~%") :to-equal jobs-output)
                (expect 0 :to-equal jobs-code))))))))

  ;; Retained: mixed live and completed process lists exercise lifecycle ordering.
  (it "reap-background-jobs-handles-process-lists"
    "Reaping should treat process lists as a single background job entry."
    (with-repl-test-state
        (let* ((monitor (nshell.domain.job-control:make-job-monitor))
               (completed-job (make-test-job 0 "sleep"))
               (alive-job (make-test-job 1 "sleep"))
               (completed-proc-1 :completed-1)
               (completed-proc-2 :completed-2)
               (alive-proc :alive)
               (completed-job-id (nshell.domain.job-control:monitor-add-job
                                  monitor completed-job))
               (alive-job-id (nshell.domain.job-control:monitor-add-job
                              monitor alive-job)))
          (let ((nshell.application:*job-monitor* monitor))
            (repl-test-register-process-entry
             completed-job-id
             (list completed-proc-1 completed-proc-2))
            (repl-test-register-process-entry
             alive-job-id
             (list completed-proc-1 alive-proc))
            (let ((nshell.presentation::*background-proc-alive-p*
                    (lambda (proc)
                      (eq proc alive-proc)))
                  (nshell.presentation::*background-proc-wait*
                    (lambda (proc)
                      (declare (ignore proc))))
                  (nshell.presentation::*background-proc-exit-code*
                    (lambda (proc)
                      (case proc
                        (:completed-1 11)
                        (:completed-2 23)
                        (t 0)))))
              (nshell.presentation::reap-background-jobs))
            (expect (repl-test-process-entry completed-job-id) :to-be-null)
            (expect (list completed-proc-1 alive-proc) :to-equal (repl-test-process-entry alive-job-id))
            (expect :completed :to-be (nshell.domain.execution:job-state completed-job))
            (expect 23 :to-equal (nshell.domain.execution:job-exit-code completed-job))
            (expect :created :to-be (nshell.domain.execution:job-state alive-job))))))

  ;; Retained: the exact wait and status call order is the contract.
  (it "reap-background-jobs-waits-before-reading-exit-status"
    "Reaping should collect each completed process before reading its status."
    (with-repl-test-state
        (let* ((monitor (nshell.domain.job-control:make-job-monitor))
               (job (make-test-job 0 "pipeline"))
               (proc-1 :proc-1)
               (proc-2 :proc-2)
               (job-id (nshell.domain.job-control:monitor-add-job monitor job))
               (events nil))
          (let ((nshell.application:*job-monitor* monitor))
            (repl-test-register-process-entry job-id (list proc-1 proc-2))
            (let ((nshell.presentation::*background-proc-alive-p*
                    (lambda (proc)
                      (declare (ignore proc))
                      nil))
                  (nshell.presentation::*background-proc-wait*
                    (lambda (proc)
                      (push (list :wait proc) events)))
                  (nshell.presentation::*background-proc-exit-code*
                    (lambda (proc)
                      (push (list :status proc) events)
                      (if (eq proc proc-1) 11 23))))
              (nshell.presentation::reap-background-jobs))
            (expect (list (list :wait proc-1)
                          (list :status proc-1)
                          (list :wait proc-2)
                          (list :status proc-2))
                    :to-equal
                    (nreverse events))
            (expect 23 :to-equal (nshell.domain.execution:job-exit-code job))))))

  ;; Generated signal numbers exercise SBCL process status normalization.
  (it "reap-background-jobs-normalizes-signaled-process-status"
    "Completed background jobs store shell-compatible signal exit statuses."
    ;; Synthetic SBCL process states exercise generated signal numbers.
    (flet ((signaled-status-p (signal)
             (with-repl-test-state
               (let* ((monitor (nshell.domain.job-control:make-job-monitor))
                      (job (make-test-job 0 "signaled"))
                      (job-id (nshell.domain.job-control:monitor-add-job monitor job))
                      (proc (sb-impl::make-process :pid 0 :%status :signaled :%exit-code signal :cookie (cons nil nil)))
                      (nshell.application:*job-monitor* monitor)
                      (nshell.presentation::*background-proc-alive-p*
                        (lambda (process) (declare (ignore process)) nil))
                      (nshell.presentation::*background-proc-wait*
                        (lambda (process) (declare (ignore process)))))
                 (repl-test-register-process-entry job-id proc)
                 (let ((*standard-output* (make-broadcast-stream)))
                   (nshell.presentation::reap-background-jobs))
                 (and (null (repl-test-process-entry job-id))
                      (eq :completed (nshell.domain.execution:job-state job))
                      (= 128 (- (nshell.domain.execution:job-exit-code job) signal)))))))
      ;; Preserve SIGTERM as the original fixed input.
      (expect (signaled-status-p 15) :to-be-truthy)
      (check-property (:trials 50) ((signal (gen-in-range 1 127)))
        (signaled-status-p signal))))

  ;; Retained: a real SIGTERM process verifies SBCL status through background reaping.
  (it "reap-background-jobs-reaps-real-sigterm-process"
    "Completed background jobs should store shell-compatible signal exit statuses."
    (with-repl-test-state
        (let* ((monitor (nshell.domain.job-control:make-job-monitor))
               (job (make-test-job 0 "sh -c 'kill -TERM $$'"))
               (job-id (nshell.domain.job-control:monitor-add-job monitor job))
               (proc (sb-ext:run-program "sh" '("-c" "kill -TERM $$")
                                         :wait nil
                                         :search t)))
          (unwind-protect
               (progn
                 (sb-ext:process-wait proc)
                 (let ((nshell.application:*job-monitor* monitor))
                   (repl-test-register-process-entry job-id proc)
                   (nshell.presentation::reap-background-jobs)
                   (expect (repl-test-process-entry job-id) :to-be-null)
                   (expect :completed :to-be (nshell.domain.execution:job-state job))
                   (expect 143 :to-equal (nshell.domain.execution:job-exit-code job))))
            (when (and proc (sb-ext:process-alive-p proc))
              (sb-ext:process-kill proc 15))))))
  (it "reap-background-jobs-applies-pipefail-to-completed-pipelines"
    "Asynchronous reaping should preserve the pipeline pipefail policy."
    ;; Generated nonzero statuses replace the single failing first-stage value.
    (flet ((pipefail-status-p (status)
             (with-repl-test-state
               (let* ((monitor (nshell.domain.job-control:make-job-monitor))
                      (job (make-test-job 0 "false | true"))
                      (job-id (nshell.domain.job-control:monitor-add-job monitor job))
                      (nshell.application:*job-monitor* monitor)
                      (nshell.presentation::*background-proc-alive-p*
                        (lambda (proc) (declare (ignore proc)) nil))
                      (nshell.presentation::*background-proc-wait*
                        (lambda (proc) (declare (ignore proc))))
                      (nshell.presentation::*background-proc-exit-code*
                        (lambda (proc) (if (eq proc :first) status 0))))
                 (setf (nshell.domain.execution:job-pipefail-p job) t)
                 (repl-test-register-process-entry job-id (list :first :last))
                 (let ((*standard-output* (make-broadcast-stream)))
                   (nshell.presentation::reap-background-jobs))
                 (and (null (repl-test-process-entry job-id))
                      (eq :completed (nshell.domain.execution:job-state job))
                      (= status (nshell.domain.execution:job-exit-code job)))))))
      ;; Preserve the original status as a fixed input.
      (expect (pipefail-status-p 7) :to-be-truthy)
      (check-property (:trials 50) ((status (gen-in-range 1 255)))
        (pipefail-status-p status)))))
