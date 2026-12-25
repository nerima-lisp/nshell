(in-package #:nshell/test)

(defmacro expect-waitpid-flags (expected &rest options)
  `(expect ,expected
           :to-equal
           (nshell.infrastructure.acl::%waitpid-flags ,@options)))

;;; PTY-driven coverage for a directly-launched (non-`fg`) foreground external
;;; command: the process-group handoff and Ctrl-Z stop handling added to
;;; NSHELL.APPLICATION::%EXECUTE-EXTERNAL-PIPELINE-STAGE (see
;;; packages/core/runtime/src/application/execute-pipeline-stage-external.lisp). These spawn a
;;; second SBCL under a fresh PTY that loads :NSHELL itself and drives that
;;; function directly -- self-contained rather than reusing t/e2e/test-smoke.lisp's
;;; bootstrap helpers, because t/e2e/ loads after this file (see nshell.asd)
;;; and those helpers would be an unresolved forward reference here.

(defun %job-control-test-sbcl-executable ()
  (ignore-errors
   (let ((pathname (probe-file (current-sbcl-executable))))
     (when pathname (namestring (truename pathname))))))

(defun %job-control-asdf-bootstrap-arguments ()
  "--eval arguments that REQUIRE ASDF and register :NSHELL's and
%JOB-CONTROL-DRIVER-DEPENDENCIES%'s source directories on the fresh
subprocess's ASDF central-registry, mirroring t/e2e/test-smoke.lisp's
%ASDF-BOOTSTRAP-FORMS. A bare subprocess starts with an empty central-registry
and no ASDF loaded at all, so ASDF:LOAD-SYSTEM -- or its
FIND-SYMBOL-mediated equivalent in %JOB-CONTROL-STOP-DRIVER-EVAL-STRING --
would fail to find :NSHELL without this, independent of the read-time symbol
hazard that function's docstring describes."
  (let ((root (namestring (asdf:system-source-directory :nshell))))
    (list* "--eval" "(require :asdf)"
           "--eval" (%asdf-output-translation-bootstrap-form)
           "--eval" (format nil "(pushnew (truename ~S) asdf:*central-registry* :test #'equal)" root)
           (loop for system in +nshell-runtime-dependencies+
                 collect "--eval"
                 collect (format nil "(pushnew (truename ~S) asdf:*central-registry* :test #'equal)"
                                 (namestring (asdf:system-source-directory system)))))))

(defun %job-control-pty-wait-child-exit (pty &key (attempts 40) (delay 0.05))
  (loop repeat attempts
        for status = (multiple-value-list
                      (nshell.infrastructure.acl:wait-job
                       (nshell.infrastructure.acl:pty-process-pid pty)
                       :nohang t))
        when (member (second status) '(:exited :signaled :no-child))
          do (return status)
        do (sleep delay)))

(defun %job-control-read-until (fd needle &key (timeout-seconds 20))
  (let ((deadline (+ (get-internal-real-time)
                     (* timeout-seconds internal-time-units-per-second)))
        (output ""))
    (loop
      (when (search needle output) (return output))
      (let ((remaining (- deadline (get-internal-real-time))))
        (unless (plusp remaining)
          (error "PTY marker ~S not received; output: ~S" needle output))
        (let ((chunk (pty-test-read-available
                      fd :timeout-usec
                      (min 500000 (ceiling (* remaining 1000000)
                                           internal-time-units-per-second)))))
          (when chunk
            (setf output (concatenate 'string output chunk))))))))

(defun %job-control-stop-driver-eval-string (command args)
  "Build the --eval argument for a PTY-spawned SBCL that loads :NSHELL, then
calls %EXECUTE-EXTERNAL-PIPELINE-STAGE directly on COMMAND/ARGS and reports
the result. Callers must precede this --eval argument with
%JOB-CONTROL-ASDF-BOOTSTRAP-ARGUMENTS's --eval arguments (as
%JOB-CONTROL-STOP-DRIVER-ARGUMENTS does) -- without them ASDF is not loaded
and :NSHELL's central-registry entry does not exist, so ASDF:LOAD-SYSTEM
fails to find :NSHELL regardless of how it is referenced below.

Built as literal TEXT via FORMAT -- exactly like t/e2e/test-smoke.lisp's
%NSHELL-MAIN-FORM -- rather than by backquoting a Lisp form and printing it
with ~S. An earlier version of this function backquoted (ASDF:LOAD-SYSTEM
...) plus local variables such as NODE, STAGE-FN, and JOBS-FN; every one of
those is an ordinary symbol interned in *some* package at backquote
construction time (ASDF:LOAD-SYSTEM in ASDF/OPERATE under a package-split
ASDF >= 3.2; NODE and friends in this file's own NSHELL/TEST), and printing
that structure with ~S serializes every symbol fully package-qualified. The
fresh subprocess -- which loads only :NSHELL, never :NSHELL/TEST, and starts
with no ASDF loaded -- cannot read a token naming either package back,
failing with SIMPLE-READER-PACKAGE-ERROR before any evaluation starts
(confirmed against both ASDF/OPERATE:LOAD-SYSTEM and NSHELL/TEST::NODE).

Only ~S-printing an already-known STRING value (COMMAND, each of ARGS) is
safe, because a Lisp string literal reads back without needing any package
to exist -- so those two are the only FORMAT directives below. Everything
else is literal source text the subprocess reads fresh in its own default
package, using FIND-SYMBOL on strings (never a literal package-qualified
symbol) to reach :NSHELL's own definitions once :NSHELL has actually loaded."
  (format nil
          "(progn
             (handler-case
                 (let ((*error-output* (make-broadcast-stream)))
                   (funcall (find-symbol \"LOAD-SYSTEM\" \"ASDF\") :nshell))
               (error (condition)
                 (format t \"nshell-load-failed: ~~a~~%\" condition)
                 (finish-output)
                 (sb-ext:exit :code 1)))
             (format t \"nshell-loaded~~%\")
             (finish-output)
             (let* ((node (funcall (find-symbol \"MAKE-COMMAND-NODE\" \"NSHELL.DOMAIN.PARSING\")
                                    ~s (list ~s)))
                    (stage-fn
                      (find-symbol \"%EXECUTE-EXTERNAL-PIPELINE-STAGE\" \"NSHELL.APPLICATION\"))
                    (jobs-fn (find-symbol \"JOBS\" \"NSHELL.APPLICATION\")))
               (multiple-value-bind (output code) (funcall stage-fn node nil nil)
                 (declare (ignore output))
                 (format t \"exit-code=~~a~~%\" code)
                 (format t \"jobs-count=~~a~~%\" (length (funcall jobs-fn)))
                 (finish-output))))"
          command args))

(defun %job-control-stop-driver-arguments (command args)
  (append (list "--noinform" "--disable-debugger")
          (%job-control-asdf-bootstrap-arguments)
          (list "--eval" (%job-control-stop-driver-eval-string command args))))

(describe "job-control-pty-integration-tests"
  (it "job-control-marker-wait-handles-quiet-and-flooded-output"
    (dolist (prefix-count '(0 401))
      (let ((chunks (append (make-list prefix-count :initial-element "compile-output")
                            (list "nshell-" "loaded"))))
        (with-temporary-function
            ('pty-test-read-available
             (lambda (fd &key timeout-usec)
               (declare (ignore fd timeout-usec))
               (pop chunks)))
          (expect (search "nshell-loaded" (%job-control-read-until 0 "nshell-loaded"))
                  :to-be-truthy)
          (expect chunks :to-be-falsy)))))

  (it "job-control-marker-wait-rejects-expired-deadline"
    (let ((failed nil))
      (handler-case (%job-control-read-until 0 "nshell-loaded" :timeout-seconds 0)
        (error () (setf failed t)))
      (expect failed :to-be-truthy)))

  (it "directly-launched-foreground-command-survives-ctrl-z-without-hanging"
    "A directly-launched (non-fg) foreground external command gets its own
process group and the terminal's foreground group, so Ctrl-Z stops the child
via the kernel instead of the shell process. The wait refuses the suspension
-- it SIGCONTs the child and keeps waiting (see
%CONTINUE-STOPPED-EXTERNAL-PROCESS for why suspending cannot work on this
synchronous path) -- so the command must run to completion with its normal
exit status, no job registered, and above all no hang: pre-fix, the plain
%WAIT-PROCESS-WITH-COPIERS blocked forever against the stopped child."
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "spawns a real SBCL/:nshell subprocess under a PTY"
      (let ((program (%job-control-test-sbcl-executable))
            (pty nil))
        (unless program
          (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty
                     (nshell.infrastructure.acl:pty-spawn
                      program
                      (%job-control-stop-driver-arguments "/bin/sleep" "3")
                      :rows 24
                      :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (let ((loaded (%job-control-read-until fd "nshell-loaded")))
                   (if (search "nshell-load-failed" loaded)
                       (error "subprocess could not load :nshell: ~a" loaded)
                       (progn
                         (expect (search "nshell-loaded" loaded) :to-be-truthy)
                         (sleep 0.3)
                         (nshell.infrastructure.acl:pty-write fd (string (code-char 26)))
                         (let ((output (%job-control-read-until fd "jobs-count=0")))
                           (expect (search "exit-code=0" output) :to-be-truthy)
                           (expect (search "jobs-count=0" output) :to-be-truthy))))))
               (%job-control-pty-wait-child-exit pty))
          (pty-test-close-process pty))))))

(defun %job-control-stopped-itself-p (pid)
  "True when PID, past its start barrier, has stopped itself. Reads the state
without consuming PID's wait notifications."
  #+linux
  (let ((stat (uiop:read-file-string (format nil "/proc/~d/stat" pid)))
        (command (uiop:read-file-string (format nil "/proc/~d/cmdline" pid))))
    (and (char= #\T (char stat (+ 2 (position #\) stat :from-end t))))
         (search "kill -STOP" command)
         (not (search "nshell-pipeline" command))))
  #+darwin
  ;; The start barrier is a suspended spawn here, so a stop seen after SIGCONT is
  ;; PID's own. pbi_status is the second 32-bit word of the 136-byte struct
  ;; proc_bsdinfo (flavor 3), and SSTOP is 4.
  (sb-alien:with-alien ((info (array sb-alien:unsigned-long-long 17)))
    (assert (= 136 (%process-test-proc-pidinfo
                    pid 3 0 (sb-alien:cast info (* sb-alien:unsigned-long-long)) 136)))
    (= 4 (ldb (byte 32 32) (sb-alien:deref info 0)))))

#+darwin
(defun %job-control-await-stop (pid)
  "Wait up to 5 seconds, without sleeping, until PID is stopped, and return true
if it is. A SIGCONT sent as soon as this returns is the earliest one possible."
  (loop with deadline = (+ (get-internal-real-time) (* 5 internal-time-units-per-second))
        thereis (%job-control-stopped-itself-p pid)
        while (< (get-internal-real-time) deadline)))

(defun %job-control-await-own-stop (pid)
  "Wait up to 5 seconds until PID, past its start barrier, has stopped itself."
  (loop repeat 500
        do (when (%job-control-stopped-itself-p pid)
             (return t))
           (sleep 0.01)
        finally (error "pid ~d did not stop itself" pid)))

(defun %job-control-status-after-continue (kill-function)
  "Continue a child held at its start barrier, with KILL-FUNCTION standing in
for %NATIVE-PROCESS-KILL, and return the status recorded afterwards."
  (let ((process (nshell.infrastructure.acl:%spawn-terminal-command
                  "/bin/sh" (list "-c" "kill -STOP $$; exit 7"))))
    (unwind-protect
         (progn
           (expect (nshell.infrastructure.acl::native-process-p process) :to-be-truthy)
           (expect :stopped :to-be (nshell.infrastructure.acl:process-status process))
           (with-temporary-function
               ('nshell.infrastructure.acl::%native-process-kill kill-function)
             (nshell.infrastructure.acl:process-continue process))
           (nshell.infrastructure.acl:process-status process))
      ;; SIGKILL, because a SIGCONT can be lost on macOS.
      (nshell.infrastructure.acl:kill-process
       (nshell.infrastructure.acl:process-pid process) :sigkill)
      (nshell.infrastructure.acl:process-wait process)
      (nshell.infrastructure.acl:process-close process))))

#+darwin
(defun %job-control-continues-before-loss (member-p continue)
  "Call CONTINUE for 5 seconds with a process that keeps stopping itself, each
time as soon as it is stopped. Return NIL if every call resumed it, or else how
many did before one was lost. With MEMBER-P the process that stops is not the
leader of the group; otherwise it catches SIGINT."
  (with-temporary-output-file (pid-file :prefix "nshell-continue")
    (let ((process (nshell.infrastructure.acl:%spawn-terminal-command
                    "/bin/sh"
                    (list "-c"
                          (if member-p
                              "/bin/sh -c 'echo $$ >\"$1\"; while :; do kill -STOP $$; done' member \"$1\" & wait"
                              "trap : INT; echo $$ >\"$1\"; while :; do kill -STOP $$; done")
                          "nshell-test" pid-file))))
      (unwind-protect
           (progn
             (nshell.infrastructure.acl:process-continue process)
             (let ((pid (loop repeat 500
                              for text = (ignore-errors (uiop:read-file-string pid-file))
                              when (and text (find #\Newline text))
                                return (parse-integer text :junk-allowed t)
                              do (sleep 0.01)
                              finally (error "the child did not report its pid"))))
               (assert (%job-control-await-stop pid))
               (loop with deadline = (+ (get-internal-real-time)
                                        (* 5 internal-time-units-per-second))
                     for resumed from 0
                     while (< (get-internal-real-time) deadline)
                     do (nshell.infrastructure.acl:process-status process)
                        (funcall continue process)
                     unless (%job-control-await-stop pid)
                       return resumed)))
        (ignore-errors
         (nshell.infrastructure.acl:kill-process
          (- (nshell.infrastructure.acl:process-pid process)) :sigkill))
        (nshell.infrastructure.acl:process-wait process)
        (nshell.infrastructure.acl:process-close process)))))

#+darwin
(defun %job-control-resumes-after-external-stops-p (continue)
  "Call CONTINUE for 5 seconds with a sleeping process that another process keeps
stopping, each time as soon as it is stopped, and return true if the process can
run afterwards. A lost SIGCONT leaves it suspended, so its SIGTERM handler does
not run."
  (let ((process (nshell.infrastructure.acl:%spawn-terminal-command
                  "/bin/sh"
                  (list "-c" "trap 'exit 7' TERM; sleep 1000 & wait")))
        (sender nil))
    (unwind-protect
         (let ((pid (nshell.infrastructure.acl:process-pid process)))
           (nshell.infrastructure.acl:process-continue process)
           (sleep 0.2)
           (setf sender
                 (sb-ext:run-program
                  "/bin/sh"
                  (list "-c" "while kill -STOP \"$1\"; do :; done" "nshell-test"
                        (princ-to-string pid))
                  :wait nil :input nil :output nil :error nil))
           (loop with deadline = (+ (get-internal-real-time)
                                    (* 5 internal-time-units-per-second))
                 while (< (get-internal-real-time) deadline)
                 do (assert (%job-control-await-stop pid))
                    (nshell.infrastructure.acl:process-status process)
                    (funcall continue process))
           (sb-ext:process-kill sender sb-unix:sigkill)
           (sb-ext:process-wait sender)
           (funcall continue process)
           (nshell.infrastructure.acl:kill-process pid :sigterm)
           (loop repeat 500
                 thereis (eq :exited (nshell.infrastructure.acl:process-status process))
                 do (sleep 0.01)))
      (when (and sender (sb-ext:process-alive-p sender))
        (sb-ext:process-kill sender sb-unix:sigkill)
        (sb-ext:process-wait sender))
      (ignore-errors
       (nshell.infrastructure.acl:kill-process
        (- (nshell.infrastructure.acl:process-pid process)) :sigkill))
      (nshell.infrastructure.acl:process-wait process)
      (nshell.infrastructure.acl:process-close process))))

(describe "job-control-forwarder-tests"
  (it "a forwarded Ctrl-C reaches a child that has stopped"
    "The child leaves status 7 only when it is continued and takes the SIGINT.
Without the SIGCONT it stays stopped."
    (expect (nshell.infrastructure.acl:call-with-evaluation-scope
             (lambda ()
               (let ((process (nshell.infrastructure.acl:%spawn-terminal-command
                               "/bin/sh"
                               (list "-c" "trap 'exit 7' INT; kill -STOP $$; exit 3"))))
                 (unwind-protect
                      (let ((pid (nshell.infrastructure.acl:process-pid process)))
                        (nshell.infrastructure.acl:process-continue process)
                        (%job-control-await-own-stop pid)
                        (let ((forward (nshell.infrastructure.acl:make-interrupt-forwarder pid)))
                          (nshell.infrastructure.acl:request-evaluation-interrupt)
                          (funcall forward))
                        (loop repeat 500
                              until (eq :exited (nshell.infrastructure.acl:process-status process))
                              do (sleep 0.01))
                        (let ((status (nshell.infrastructure.acl:process-status process)))
                          (list status
                                (and (eq :exited status)
                                     (nshell.infrastructure.acl::process-exit-status-code process)))))
                   (ignore-errors
                    (nshell.infrastructure.acl:kill-process
                     (- (nshell.infrastructure.acl:process-pid process)) :sigkill))
                   (nshell.infrastructure.acl:process-wait process)
                   (nshell.infrastructure.acl:process-close process))))
             (lambda (signal) (list :interrupted signal)))
            :to-equal (list :exited 7))))

(describe "job-control-continue-tests"
  (it "keeps a stop reported right after SIGCONT"
    (let ((kill (symbol-function 'nshell.infrastructure.acl::%native-process-kill)))
      (expect :stopped :to-be
              (%job-control-status-after-continue
               (lambda (process signal)
                 (multiple-value-prog1 (funcall kill process signal)
                   (%job-control-await-own-stop
                    (nshell.infrastructure.acl:process-pid process))))))))

  (it "marks a stop recorded before SIGCONT as running"
    (expect :running :to-be
            (%job-control-status-after-continue
             (lambda (process signal)
               (declare (ignore process signal))
               (values t 0)))))

  (it "keeps a recorded stop when SIGCONT fails"
    (expect :stopped :to-be
            (%job-control-status-after-continue
             (lambda (process signal)
               (declare (ignore process signal))
               (values nil sb-posix:esrch))))))

#+darwin
(describe "job-control-immediate-continue-tests"
  (it "does not wait for a child held at its start barrier"
    (expect 0 :to-equal
            (loop repeat 50
                  for process = (nshell.infrastructure.acl:%spawn-terminal-command
                                 "/bin/sh" (list "-c" "exit 0"))
                  count (nshell.infrastructure.acl::%stop-in-progress-p
                         (nshell.infrastructure.acl:process-pid process))
                  do (nshell.infrastructure.acl:process-continue process)
                     (nshell.infrastructure.acl:process-wait process)
                     (nshell.infrastructure.acl:process-close process))))

  (it "process-continue resumes a child that has just stopped"
    (:tags '(:slow))
    (expect (%job-control-continues-before-loss
             nil #'nshell.infrastructure.acl:process-continue)
            :to-be-null))

  (it "process-continue-group resumes a leader that has just stopped"
    (:tags '(:slow))
    (expect (%job-control-continues-before-loss
             nil
             (lambda (process)
               (nshell.infrastructure.acl:process-continue-group
                (nshell.infrastructure.acl:process-pid process) (list process))))
            :to-be-null))

  (it "process-continue-group resumes an unregistered member that has just stopped"
    (:tags '(:slow))
    (expect (%job-control-continues-before-loss
             t
             (lambda (process)
               (nshell.infrastructure.acl:process-continue-group
                (nshell.infrastructure.acl:process-pid process) (list process))))
            :to-be-null))

  (it "process-continue-group resumes a sleeping child stopped by another process"
    (:tags '(:slow))
    (expect (%job-control-resumes-after-external-stops-p
             (lambda (process)
               (nshell.infrastructure.acl:process-continue-group
                (nshell.infrastructure.acl:process-pid process) (list process))))
            :to-be-truthy))

  (it "a foreground wait resumes a group that has just stopped"
    (:tags '(:slow))
    (expect (%job-control-continues-before-loss
             t
             (lambda (process)
               (nshell.application::%continue-stopped-external-process
                (nshell.infrastructure.acl:process-pid process))))
            :to-be-null))

  (it "a forwarded Ctrl-C resumes a child that has just stopped"
    (:tags '(:slow))
    (expect (nshell.infrastructure.acl:call-with-evaluation-scope
             (lambda ()
               (let ((forward nil))
                 (%job-control-continues-before-loss
                  nil
                  (lambda (process)
                    (unless forward
                      (setf forward
                            (nshell.infrastructure.acl:make-interrupt-forwarder
                             (nshell.infrastructure.acl:process-pid process))))
                    (nshell.infrastructure.acl:request-evaluation-interrupt)
                    (funcall forward)))))
             (lambda (signal) (list :interrupted signal)))
            :to-be-null)))

(describe "job-control-integration-tests"
  (it "job-creation-assigns-unique-ids"
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job1 (make-test-job 0 "sleep" :args '("1")))
           (job2 (make-test-job 1 "sleep" :args '("2")))
           (id1 (nshell.domain.job-control:monitor-add-job monitor job1))
           (id2 (nshell.domain.job-control:monitor-add-job monitor job2)))
      (expect (= id1 id2) :to-be-falsy)
      (expect 1 :to-equal id1)
      (expect 2 :to-equal id2)))

  (it "job-state-transitions-created-running-stopped-completed"
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :args '("1")))
           (id (nshell.domain.job-control:monitor-add-job monitor job)))
      (expect :created :to-be (nshell.domain.execution:job-state job))
      (nshell.domain.job-control:monitor-update monitor id :running)
      (expect :running :to-be (nshell.domain.execution:job-state job))
      (nshell.domain.job-control:monitor-update monitor id :stopped)
      (expect :stopped :to-be (nshell.domain.execution:job-state job))
      (nshell.domain.job-control:monitor-update monitor id :completed 0)
      (expect :completed :to-be (nshell.domain.execution:job-state job))
      (expect 0 :to-equal (nshell.domain.execution:job-exit-code job))))

  (it "jobs-returns-current-job-list"
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "echo" :args '("hello"))))
      (nshell.domain.job-control:monitor-add-job monitor job)
      (let ((returned (mapcar #'test-monitor-entry-job
                              (collect-monitor-entries monitor))))
        (expect 1 :to-equal (length returned))
        (expect (search "echo hello"
                    (nshell.domain.execution:job-command-line (first returned))) :to-be-truthy))))

  (it "reap-children-cleans-up-zombies"
    "Verify that process-wait properly cleans up child processes."
    (let ((proc (sb-ext:run-program "true" nil :wait nil :search t)))
      ;; Wait for the process via SBCL's process-wait
      (sb-ext:process-wait proc)
      (let ((pid (sb-ext:process-pid proc)))
        (expect (integerp pid) :to-be-truthy)
        (expect (sb-ext:process-alive-p proc) :to-be-falsy)))))

  (it "wait-job-flags-request-wcontinued-when-available"
    (let* ((wcontinued-symbol (find-symbol "WCONTINUED" "SB-POSIX"))
           (wcontinued (and wcontinued-symbol
                            (boundp wcontinued-symbol)
                            (symbol-value wcontinued-symbol))))
      (expect (logior sb-posix:wnohang
                      sb-posix:wuntraced
                      (or wcontinued 0))
              :to-equal
              (nshell.infrastructure.acl::%waitpid-flags
               :nohang t
               :untraced t
               :continued t))))

  (it "wait-job-flags-compose-each-independent-option"
    "Each waitpid option contributes only its own platform flag."
    (expect-waitpid-flags 0)
    (expect-waitpid-flags sb-posix:wnohang :nohang t)
    (expect-waitpid-flags sb-posix:wuntraced :untraced t)
    (let* ((symbol (find-symbol "WCONTINUED" "SB-POSIX"))
           (continued (and symbol (boundp symbol) (symbol-value symbol))))
      (expect-waitpid-flags (or continued 0) :continued t)))
