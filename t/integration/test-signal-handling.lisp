(in-package #:nshell/test)

(describe "signal-handling-tests"
  (it "BUG-3 SIGHUP reaches live jobs when a pipeline stage failed to start"
    (cl-weave:expect-assertions 11)
    (let* ((context (make-test-shell-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (registry (nshell.application::shell-context-process-registry context))
           (nshell.application:*job-monitor* monitor)
           (nshell.application:*shell-pgid* (nshell.infrastructure.acl:current-process-id))
           (nshell.presentation::*proc-registry* registry)
           (nshell.presentation::*running* t)
           (nshell.presentation::*last-exit-code* 0)
           (nshell.infrastructure.acl::*pending-shell-termination-signal* nil)
           (nshell.infrastructure.acl::*foreground-pgid* 0)
           (nshell.infrastructure.acl:*termination-monitor*
             (nshell.infrastructure.acl:make-termination-monitor))
           (nshell.infrastructure.acl::*native-process-registry*
             (make-hash-table :synchronized t))
           (processes nil) (failure nil) (result nil))
      ;; The output copiers of a child outlive this form, so its stream must not
      ;; be one WITH-OUTPUT-TO-STRING may allocate on the stack.
      (let ((*error-output* (make-string-output-stream)))
        (unwind-protect
             (progn
               (expect 0 :to-equal
                       (nth-value 1
                         (nshell.application::%spawn-background-pipeline-in-context
                          context
                          (nshell.domain.parsing:make-pipeline-node
                           (list (nshell.domain.parsing:make-command-node
                                  "/nshell-bug-3-command-does-not-exist" nil)
                                 (nshell.domain.parsing:make-command-node
                                  "/bin/sh" '("-c" "sleep 100")))))))
               (setf processes
                     (loop for entry being the hash-values of registry append
                       (remove-if #'integerp (if (listp entry) entry (list entry)))))
               (expect 0 :to-equal
                       (nth-value 1
                         (nshell.application::%spawn-background-command-in-context
                          context (nshell.domain.parsing:make-command-node
                                   "/bin/sh" '("-c" "sleep 100")))))
               (setf processes
                     (loop for entry being the hash-values of registry append
                       (remove-if #'integerp (if (listp entry) entry (list entry)))))
               (expect 2 :to-equal (hash-table-count registry))
               (expect 2 :to-equal (length processes))
               (expect (loop for entry being the hash-values of registry
                             thereis (and (listp entry) (member 127 entry)))
                       :to-be-truthy)
               (nshell.infrastructure.acl::shell-sighup-handler nil nil nil)
               (handler-case
                   (setf result (nshell.presentation::%handle-pending-shell-termination))
                 (error (condition) (setf failure condition)))
               (expect nil :to-equal failure)
               (expect nshell.presentation::+repl-exit+ :to-equal result)
               (expect 129 :to-equal nshell.presentation::*last-exit-code*)
               (expect nil :to-equal nshell.presentation::*running*)
               (loop repeat 200
                     while (some #'nshell.infrastructure.acl:process-alive-p processes)
                     do (sleep 0.01))
               (expect nil :to-equal (some #'nshell.infrastructure.acl:process-alive-p processes))
               (dolist (process processes) (nshell.infrastructure.acl:process-wait process))
               (expect '(129 129) :to-equal
                       (mapcar #'nshell.infrastructure.acl:process-exit-status-code processes)))
          (nshell.infrastructure.acl:%abort-pipeline (reverse processes) nil)))))
  (it "rejects-invalid-domain-signal-values"
    "Signal value objects enforce their keyword and POSIX number invariants."
    (dolist (arguments '((:sigint 0)
                         (:sigint 65)
                         ("sigint" 2)))
      (destructuring-bind (name number) arguments
        (expect (lambda ()
                  (nshell.domain.signals:make-signal name number))
                :to-throw 'error))))

  (it "compares signal value objects by name and number"
    (let ((sigint (nshell.domain.signals:make-signal :sigint 2))
          (other-name (nshell.domain.signals:make-signal :sigterm 2))
          (other-number (nshell.domain.signals:make-signal :sigint 15)))
      (expect (nshell.domain.signals:signal= sigint sigint) :to-be-truthy)
      (expect (nshell.domain.signals:signal= sigint other-name) :to-be-falsy)
      (expect (nshell.domain.signals:signal= sigint other-number) :to-be-falsy)
      (expect (nshell.domain.signals:signal= sigint :sigint) :to-be-falsy)
      (expect :sigint :to-equal (nshell.domain.signals:signal-name sigint))
      (expect 2 :to-equal (nshell.domain.signals:signal-number sigint))))

  (it "signal-constants-and-mapping-exist"
    "Signal constants can be mapped between OS and domain values."
    (expect (nshell.domain.signals:signal-p
         (nshell.infrastructure.acl:os-signal->domain :sigint)) :to-be-truthy)
    (expect (nshell.domain.signals:signal-p
         (nshell.infrastructure.acl:os-signal->domain :sigchld)) :to-be-truthy)
    (expect :sigint :to-be (nshell.infrastructure.acl:domain-signal->os nshell.domain.signals:+sigint+)))

  (it "signal-mapping-covers-the-supported-boundary"
    "Every supported OS signal name round-trips through the domain boundary."
    (dolist (name '(:sigint :sigterm :sigtstp :sigcont :sigchld :sigwinch))
      (let ((domain-signal (nshell.infrastructure.acl:os-signal->domain name)))
        (expect t :to-be (nshell.domain.signals:signal-p domain-signal))
        (expect name :to-be
                (nshell.infrastructure.acl:domain-signal->os domain-signal)))))

  (it "signal-mapping-rejects-unknown-os-names"
    "Unknown OS names remain outside the domain signal boundary."
    (expect nil :to-be
            (nshell.infrastructure.acl:os-signal->domain :not-a-signal)))

  (it "process-signal-classification-accepts-domain-and-os-designators"
    "Process control predicates classify both domain signals and OS designators."
    (dolist (case '((:sigstop t nil)
                    (:sigtstp t nil)
                    (:sigcont nil t)
                    (:sigterm nil nil)
                    (nil nil nil)))
      (destructuring-bind (signal stop-p continue-p) case
        (expect stop-p :to-be
                (nshell.infrastructure.acl:process-stop-signal-p signal))
        (expect continue-p :to-be
                (nshell.infrastructure.acl:process-continue-signal-p signal))))
    (expect t :to-be
            (nshell.infrastructure.acl:process-stop-signal-p
             (nshell.domain.signals:make-signal :sigstop 19)))
    (expect t :to-be
            (nshell.infrastructure.acl:process-continue-signal-p
             (nshell.domain.signals:make-signal :sigcont 18))))

  (it "install-signal-handlers-does-not-crash"
    "Installing signal handlers should complete without killing the shell."
    (expect t :to-be (nshell.infrastructure.acl:install-signal-handlers)))
  (it "sigint-handler-is-restored-after-previous-test"
    (expect t :to-be
            (block interrupted
              (handler-bind ((sb-sys:interactive-interrupt
                               (lambda (condition)
                                 (declare (ignore condition))
                                 (return-from interrupted t))))
                (sb-posix:kill (sb-posix:getpid) sb-unix:sigint)
                (sleep 0.1)
                nil))))
  (it "sighup-handler-preserves-first-status-on-repeated-signals"
    "A later SIGTERM cannot replace an already pending SIGHUP exit status."
    (let ((calls nil)
          (nshell.infrastructure.acl::*shell-pgid* 1000)
          (nshell.infrastructure.acl::*foreground-pgid* 4321)
          (nshell.infrastructure.acl::*pending-shell-termination-signal* nil))
      (with-temporary-function
          ((quote nshell.infrastructure.acl::%send-process-group-signal)
           (lambda (pgid signal)
             (push (list pgid signal) calls)))
        (nshell.infrastructure.acl::shell-sighup-handler nil nil nil)
        (nshell.infrastructure.acl::shell-sigterm-handler nil nil nil)
        (expect (list (list 4321 sb-unix:sigterm)
                      (list 4321 sb-unix:sighup))
                :to-equal calls)
        (expect 129 :to-equal
                (nshell.infrastructure.acl:consume-shell-termination-status)))))
  (it "sigterm-handler-returns-status-143"
    "SIGTERM forwards to the foreground group and records status 143."
    (let ((calls nil)
          (nshell.infrastructure.acl::*shell-pgid* 1000)
          (nshell.infrastructure.acl::*foreground-pgid* 4321)
          (nshell.infrastructure.acl::*pending-shell-termination-signal* nil))
      (with-temporary-function
          ((quote nshell.infrastructure.acl::%send-process-group-signal)
           (lambda (pgid signal)
             (push (list pgid signal) calls)))
        (nshell.infrastructure.acl::shell-sigterm-handler nil nil nil)
        (expect (list (list 4321 sb-unix:sigterm)) :to-equal calls)
        (expect 143 :to-equal
                (nshell.infrastructure.acl:consume-shell-termination-status)))))
  (it "SIGHUP reaches background children but not disowned ones, and ends the REPL"
    (let* ((context (make-test-shell-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (registry (nshell.application::shell-context-process-registry context))
           (nshell.application:*job-monitor* monitor)
           (nshell.application:*shell-pgid* (nshell.infrastructure.acl:current-process-id))
           (nshell.presentation::*proc-registry* registry)
           (nshell.presentation::*running* t)
           (nshell.presentation::*last-exit-code* 0)
           (nshell.infrastructure.acl::*pending-shell-termination-signal* nil)
           (nshell.infrastructure.acl::*foreground-pgid* 0)
           (nshell.infrastructure.acl:*termination-monitor*
             (nshell.infrastructure.acl:make-termination-monitor))
           (nshell.infrastructure.acl::*native-process-registry*
             (make-hash-table :synchronized t))
           (processes nil))
      (unwind-protect
           (flet ((spawn ()
                    (nshell.application::%spawn-background-command-in-context
                     context (nshell.domain.parsing:make-command-node
                              "sleep" '("100")))
                    (let ((new (loop for entry being the hash-values of registry
                                     append (nshell.infrastructure.acl:pipeline-stage-processes
                                             entry))))
                      (first (set-difference new processes)))))
             (let ((*error-output* (make-string-output-stream)))
               (push (spawn) processes)
               (push (spawn) processes))
             (destructuring-bind (disowned kept) processes
               (nshell.application:disown
                (loop for job-id being the hash-keys of registry using (hash-value entry)
                      when (member disowned
                                   (nshell.infrastructure.acl:pipeline-stage-processes entry))
                        return job-id)
                monitor registry)
               (nshell.infrastructure.acl::shell-sighup-handler nil nil nil)
               (expect nshell.presentation::+repl-exit+ :to-equal
                       (nshell.presentation::%handle-pending-shell-termination))
               (expect 129 :to-equal nshell.presentation::*last-exit-code*)
               (expect nil :to-be nshell.presentation::*running*)
               (nshell.infrastructure.acl:process-wait kept)
               (expect 129 :to-equal
                       (nshell.infrastructure.acl:process-exit-status-code kept))
               (expect t :to-be
                       (not (null (nshell.infrastructure.acl:process-alive-p disowned))))))
        (dolist (process processes)
          (when (nshell.infrastructure.acl:process-alive-p process)
            (nshell.infrastructure.acl:kill-process
             (nshell.infrastructure.acl:process-pid process) :sigkill))
          (nshell.infrastructure.acl:process-wait process)
          (nshell.infrastructure.acl:process-close process)))))

  (it "sigwinch-notification-is-consumed-once"
    "Terminal resize notifications are delivered to the main loop once."
    (let ((nshell.infrastructure.acl::*terminal-resized* nil))
      (nshell.infrastructure.acl::shell-sigwinch-handler nil nil nil)
      (expect t :to-be
              (nshell.infrastructure.acl:consume-terminal-resize-p))
      (expect nil :to-be
              (nshell.infrastructure.acl:consume-terminal-resize-p))))

  (it "sigchld-notification-is-consumed-once"
    "Child-process notifications are acknowledged once outside the signal handler."
    (let ((nshell.infrastructure.acl::*children-changed* nil)
          (refreshed nil))
      (with-temporary-function
          ('nshell.infrastructure.acl::%refresh-sbcl-process-statuses
           (lambda () (setf refreshed t)))
        (nshell.infrastructure.acl::shell-sigchld-handler nil nil nil))
      (expect refreshed :to-be-truthy)
      (expect t :to-be
              (nshell.infrastructure.acl:consume-children-changed-p))
      (expect nil :to-be
              (nshell.infrastructure.acl:consume-children-changed-p))))
  (it "sigint-notification-is-consumed-once"
  "SIGINT notifications are delivered to the input loop once."
  (let ((nshell.infrastructure.acl::*interrupt-requests* (list 1))
        (nshell.infrastructure.acl::*interrupt-requests-seen-by-repl* 0))
    (expect t :to-be
            (nshell.infrastructure.acl:consume-sigint-received-p))
    (expect nil :to-be
            (nshell.infrastructure.acl:consume-sigint-received-p))))

  (it "sigint-handler-forwards-to-tracked-foreground-pgid"
    "SIGINT forwarding targets the tracked foreground process group."
    (let ((calls nil)
          (nshell.infrastructure.acl::*shell-pgid* 1000)
          (nshell.infrastructure.acl::*foreground-pgid* 4321)
          (nshell.infrastructure.acl::*interrupt-requests* (list 0)))
      (with-temporary-function
          ('nshell.infrastructure.acl::%send-process-group-signal
           (lambda (pgid signal)
             (push (list pgid signal) calls)))
        (nshell.infrastructure.acl::shell-sigint-handler nil nil nil)
        (expect (list (list 4321 sb-unix:sigint)) :to-equal calls)
        (expect 1 :to-equal (nshell.infrastructure.acl:interrupt-request-count)))))

  (it "sigint-handler-does-not-target-shell-pgid"
    "SIGINT forwarding ignores the shell's own process group."
    (let ((calls nil)
          (nshell.infrastructure.acl::*shell-pgid* 1000)
          (nshell.infrastructure.acl::*foreground-pgid* 1000)
          (nshell.infrastructure.acl::*interrupt-requests* (list 0)))
      (with-temporary-function
          ('nshell.infrastructure.acl::%send-process-group-signal
           (lambda (pgid signal)
             (push (list pgid signal) calls)))
        (nshell.infrastructure.acl::shell-sigint-handler nil nil nil)
        (expect calls :to-be-null)
        (expect 1 :to-equal (nshell.infrastructure.acl:interrupt-request-count)))))

  (it "sigtstp-handler-drops-ctrl-z-while-a-foreground-child-is-tracked"
    "SIGTSTP is neither forwarded nor self-applied while a foreground child
is registered: the only wait that registers one without handing over the
terminal (RUN-EXTERNAL-CAPTURE's COMMUNICATE) cannot observe a stopped
child, so forwarding would wedge the shell behind a suspended process and
self-suspending would stop the shell mid-command. Stop-capable waits hand
the terminal to the child's own process group, so their Ctrl-Z is delivered
by the kernel and never reaches this handler."
    (let ((calls nil)
          (nshell.infrastructure.acl::*shell-pgid* 1000)
          (nshell.infrastructure.acl::*foreground-pgid* 4321))
      (with-temporary-functions
          (('nshell.infrastructure.acl::%send-process-group-signal
            (lambda (pgid signal)
              (push (list pgid signal) calls)))
           ('nshell.infrastructure.acl:kill-process
            (lambda (pid signal)
              (push (list :self pid signal) calls))))
        (nshell.infrastructure.acl::shell-sigtstp-handler nil nil nil)
        (expect calls :to-be-null))))

  (it "sigtstp-handler-suspends-the-shell-without-a-foreground-child"
    "SIGTSTP restores the terminal and suspends the shell when idle."
    (let ((calls nil)
          (nshell.infrastructure.acl::*shell-pgid* 1000)
          (nshell.infrastructure.acl::*foreground-pgid* 0))
      (with-temporary-functions
          (('nshell.infrastructure.acl::%signal-foreground-process-group
            (lambda (signal)
              (declare (ignore signal))
              nil))
           ('nshell.infrastructure.terminal:restore-terminal-mode
            (lambda (&optional (fd 0) &key preserve-snapshot-p)
              (push (list :restore-terminal fd preserve-snapshot-p) calls)))
           ('nshell.infrastructure.acl:kill-process
            (lambda (pid signal)
              (push (list :self pid signal) calls)))
           ('nshell.infrastructure.acl::current-process-id
            (lambda () 1000)))
        (nshell.infrastructure.acl::shell-sigtstp-handler nil nil nil)
        (expect 2 :to-be (length calls))
        (expect t :to-be
                (some (lambda (call)
                        (equal (list :restore-terminal 0 t) call))
                      calls)))
        (expect t :to-be
                (some (lambda (call)
                        (equal (list :self 1000 sb-unix:sigtstp) call))
                      calls))))

  (it "foreground-forwarding-clears-stale-pgid-errors"
    "Foreground process-group races must not escape from signal handlers."
    (let ((calls nil)
          (nshell.infrastructure.acl::*shell-pgid* 1000)
          (nshell.infrastructure.acl::*foreground-pgid* 4321))
      (with-temporary-function
          ('nshell.infrastructure.acl::%send-process-group-signal
           (lambda (pgid signal)
             (push (list pgid signal) calls)
             (error "stale foreground process group")))
        (expect 4321 :to-equal (nshell.infrastructure.acl::%signal-foreground-process-group
                sb-unix:sigint))
        (expect (list (list 4321 sb-unix:sigint)) :to-equal calls)
        (expect 0 :to-equal nshell.infrastructure.acl::*foreground-pgid*))))

  (it "foreground-process-group-context-restores-previous-pgid"
    "Foreground process-group context tracks the child pgid and restores the previous pgid."
    (let ((sets nil)
          (nshell.infrastructure.acl::*foreground-pgid* 0))
      (with-temporary-functions
          (('nshell.infrastructure.acl:get-foreground-pgroup
            (lambda () 1000))
           ('nshell.infrastructure.acl::current-process-group-id
            (lambda () 1000))
           ('nshell.infrastructure.acl:set-foreground-pgroup
            (lambda (pgid)
              (push pgid sets)
              pgid)))
        (let ((result (nshell.infrastructure.acl::%call-with-foreground-process-group
                       4321
                       (lambda ()
                         (expect 4321 :to-equal nshell.infrastructure.acl::*foreground-pgid*)
                         (expect '(4321) :to-equal sets)
                         :done))))
          (expect :done :to-be result)
          (expect 0 :to-equal nshell.infrastructure.acl::*foreground-pgid*)
          (expect '(1000 4321) :to-equal sets)))))

  (it "foreground-process-group-context-restores-after-error"
    "Foreground process-group context restores the previous pgid when the command fails."
    (let ((sets nil)
          (nshell.infrastructure.acl::*foreground-pgid* 0))
      (with-temporary-functions
          (('nshell.infrastructure.acl:get-foreground-pgroup
            (lambda () 1000))
           ('nshell.infrastructure.acl::current-process-group-id
            (lambda () 1000))
           ('nshell.infrastructure.acl:set-foreground-pgroup
            (lambda (pgid)
              (push pgid sets)
              pgid)))
        (let ((result
                (handler-case
                    (nshell.infrastructure.acl::%call-with-foreground-process-group
                     4321
                     (lambda () (error "foreground command failed")))
                  (error () :caught))))
          (expect :caught :to-be result)
          (expect 0 :to-equal nshell.infrastructure.acl::*foreground-pgid*)
          (expect '(1000 4321) :to-equal sets)))))

  (it "background-process-group-skips-terminal-handoff"
    (let ((sets nil)
          (nshell.infrastructure.acl::*foreground-pgid* 0))
      (with-temporary-functions
          (('nshell.infrastructure.acl:get-foreground-pgroup (lambda () 4321))
           ('nshell.infrastructure.acl::current-process-group-id (lambda () 1000))
           ('nshell.infrastructure.acl:set-foreground-pgroup
            (lambda (pgid) (push pgid sets))))
        (expect :done :to-be
                (nshell.infrastructure.acl::%call-with-foreground-process-group
                 5678 (lambda ()
                        (expect 5678 :to-equal nshell.infrastructure.acl::*foreground-pgid*)
                        :done)))
        (expect sets :to-be-null)
        (expect 0 :to-equal nshell.infrastructure.acl::*foreground-pgid*))))

  (it "reap-children-empty-when-no-children"
    "Reaping with no changed children returns an empty list."
    (expect (listp (nshell.infrastructure.acl:reap-children)) :to-be-truthy))

  (it "reap-children-exposes-typed-child-status"
    "Child reaping exposes a typed boundary instead of raw pid/status conses."
    (let ((status (nshell.infrastructure.acl::%make-child-status 123 0)))
      (expect (nshell.infrastructure.acl:child-status-p status) :to-be-truthy)
      (expect 123 :to-equal (nshell.infrastructure.acl:child-status-pid status))
      (expect 0 :to-equal (nshell.infrastructure.acl:child-status-status status))))

  (it "rejects-unsupported-signal-designators"
    "The signal ACL rejects names that are neither OS numbers nor domain signals."
    (expect (lambda ()
              (nshell.infrastructure.acl::%signal-number :not-a-signal))
            :to-throw 'error))

  (it "assign-process-group-validates-and-forwards-positive-identifiers"
    "Valid process-group assignments use the syscall seam and invalid ids are ignored."
    (let ((calls nil))
      (with-temporary-function
          ('nshell.infrastructure.acl:set-process-group
           (lambda (pid pgid)
             (push (list pid pgid) calls)))
        (expect 4321 :to-equal
                (nshell.infrastructure.acl::%assign-process-group 1234 4321))
        (expect '((1234 4321)) :to-equal calls)
        (expect (nshell.infrastructure.acl::%assign-process-group 0 4321)
                :to-be-null)
        (expect '((1234 4321)) :to-equal calls))))

  (it "invalid-foreground-process-group-runs-thunk-without-terminal-access"
    "An invalid process-group id leaves terminal state untouched while running the thunk."
    (let ((called nil)
          (nshell.infrastructure.acl::*foreground-pgid* 777))
      (expect :done :to-be
              (nshell.infrastructure.acl::%call-with-foreground-process-group
               0
               (lambda ()
                 (setf called t)
                 :done)))
      (expect called :to-be-truthy)
      (expect 777 :to-equal nshell.infrastructure.acl::*foreground-pgid*)))

  (it "decodes-no-child-wait-status-as-running"
    "A wait result with no child is represented as a running status."
    (multiple-value-bind (pid state detail)
        (nshell.infrastructure.acl::%decode-wait-status 0 0)
      (expect 0 :to-equal pid)
      (expect :running :to-be state)
      (expect nil :to-be detail)))

  (it "decodes-exited-wait-status"
    "A normally exited child exposes its exit code."
    (multiple-value-bind (pid state detail)
        (nshell.infrastructure.acl::%decode-wait-status 321
                                                        (ash 17 8))
      (expect 321 :to-equal pid)
      (expect :exited :to-be state)
      (expect 17 :to-equal detail)))

  (it "decodes-signaled-wait-status"
    "A signaled child exposes the terminating signal."
    (multiple-value-bind (pid state detail)
        (nshell.infrastructure.acl::%decode-wait-status 321 15)
      (expect 321 :to-equal pid)
      (expect :signaled :to-be state)
      (expect 15 :to-equal detail)))
  (it "SIGHUP goes once to each child however many threads send it"
    (let ((calls nil)
          (lock (sb-thread:make-mutex))
          (nshell.infrastructure.acl::*shell-pgid* 1000)
          (nshell.infrastructure.acl::*foreground-pgid* 4321)
          (nshell.infrastructure.acl:*termination-monitor*
            (nshell.infrastructure.acl:make-termination-monitor)))
      (sb-ext:without-package-locks
        (with-temporary-functions
            (('nshell.infrastructure.acl::registered-processes
              (lambda () nil))
             ('nshell.infrastructure.acl::%send-process-group-signal
              (lambda (pgid signal)
                (sleep 0.001)
                (sb-thread:with-mutex (lock)
                  (push (list pgid signal) calls)))))
          (let ((monitor nshell.infrastructure.acl:*termination-monitor*)
                (go-p nil))
            (mapc #'sb-thread:join-thread
                  (prog1 (loop repeat 8
                               collect (sb-thread:make-thread
                                        (lambda ()
                                          (let ((nshell.infrastructure.acl:*termination-monitor*
                                                  monitor)
                                                (nshell.infrastructure.acl::*shell-pgid* 1000)
                                                (nshell.infrastructure.acl::*foreground-pgid* 4321))
                                            (loop until go-p do (sb-thread:thread-yield))
                                            (nshell.infrastructure.acl:send-hangup-to-children)))))
                    (setf go-p t))))))
      (expect (list (list 4321 sb-unix:sigcont) (list 4321 sb-unix:sighup))
              :to-equal calls)))

  (it "a stage that joins its group after the SIGHUP still gets one"
    (let ((nshell.infrastructure.acl:*termination-monitor*
            (nshell.infrastructure.acl:make-termination-monitor))
          (nshell.infrastructure.acl::*native-process-registry*
            (make-hash-table :synchronized t))
          (nshell.infrastructure.acl::*foreground-pgid* 0)
          (children nil))
      (multiple-value-bind (resolved environment)
          (nshell.infrastructure.acl::%prepare-external-command "sleep")
        (flet ((spawn (process-group)
                 (let ((child (nshell.infrastructure.acl::%spawn-external-command
                               resolved '("30") environment
                               :input nil :output nil :error nil
                               :process-group process-group)))
                   (push child children)
                   child))
               (await-end (child)
                 (loop repeat 200
                       while (nshell.infrastructure.acl:process-alive-p child)
                       do (sleep 0.01))
                 (and (not (nshell.infrastructure.acl:process-alive-p child))
                      (nshell.infrastructure.acl:process-exit-status-code child))))
          (unwind-protect
               (let ((first (spawn :new)))
                 (nshell.infrastructure.acl:record-termination sb-unix:sighup)
                 (nshell.infrastructure.acl:send-hangup-to-children)
                 ;; FIRST is not reaped yet, so its group still exists.
                 (let ((second (spawn (nshell.infrastructure.acl:process-pid first))))
                   (nshell.infrastructure.acl:send-hangup-to-children)
                   (expect (+ 128 sb-unix:sighup) :to-equal (await-end second))
                   (expect (+ 128 sb-unix:sighup) :to-equal (await-end first))))
            (dolist (child children)
              (when (nshell.infrastructure.acl:process-alive-p child)
                (ignore-errors
                  (sb-posix:kill (nshell.infrastructure.acl:process-pid child)
                                 sb-unix:sigkill)))
              (nshell.infrastructure.acl:process-wait child)
              (nshell.infrastructure.acl:process-close child)))))))

  (it "a hung-up session leaves a half-started pipeline stage to SIGHUP"
    (dolist (signal (list sb-unix:sighup sb-unix:sigterm nil))
      (let ((nshell.infrastructure.acl:*termination-monitor*
              (nshell.infrastructure.acl:make-termination-monitor))
            (nshell.infrastructure.acl::*native-process-registry*
              (make-hash-table :synchronized t))
            (nshell.infrastructure.acl::*foreground-pgid* 0)
            (child nil))
        (when signal
          (nshell.infrastructure.acl:record-termination signal))
        (catch 'left
          (multiple-value-bind (resolved environment)
              (nshell.infrastructure.acl::%prepare-external-command "sleep")
            (sb-ext:without-package-locks
              (with-temporary-function
                  ;; Only the wait for the start barrier leaves; the cleanup's
                  ;; wait must still reap.
                  ('nshell.infrastructure.acl:process-wait
                   (let ((wait (fdefinition 'nshell.infrastructure.acl:process-wait)))
                     (lambda (process &rest arguments)
                       (if child
                           (apply wait process arguments)
                           (progn (setf child process)
                                  (throw 'left nil))))))
                (nshell.infrastructure.acl::%run-pipeline-command
                 "sleep" '("30") nil nil *error-output* environment resolved)))))
        (expect (eql signal sb-unix:sighup)
                :to-be
                (not (null (nshell.infrastructure.acl:process-alive-p child))))
        (when (eql signal sb-unix:sighup)
          (nshell.infrastructure.acl:send-hangup-to-children))
        (nshell.infrastructure.acl:process-wait child)
        (expect (+ 128 (if (eql signal sb-unix:sighup)
                           sb-unix:sighup
                           sb-unix:sigkill))
                :to-equal
                (nshell.infrastructure.acl:process-exit-status-code child))
        (nshell.infrastructure.acl:process-close child)))))
