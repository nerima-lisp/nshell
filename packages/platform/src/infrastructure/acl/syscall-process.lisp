(in-package #:nshell.infrastructure.acl)

(defparameter *external-command-timeout* +default-external-command-timeout+
  "Maximum seconds for synchronous non-interactive external commands.")

(defun %spawn-terminal-command (command args)
  (multiple-value-bind (resolved environment) (%prepare-external-command command)
    (when resolved
      ;; Hold user code until the caller hands this process group the terminal.
      (%run-pipeline-command command args *standard-input* t t environment resolved))))

(defun process-pid (process)
  (cond
    ((pty-process-p process) (pty-process-pid process))
    ((native-process-p process) (native-process-pid process))
    (t (sb-ext:process-pid process))))

(defun process-status (process)
  (cond
    ((pty-process-p process) (pty-process-status process))
    ((native-process-p process) (native-process-status process))
    (t (sb-ext:process-status process))))

(defun %wait-sbcl-process (process &optional check-for-stopped on-poll)
  ;; SBCL's wake pipe can close an already closed FD on successive CONT/STOP
  ;; notifications. Serve stream copiers without installing that wake pipe.
  (loop for state = (sb-ext:process-status process)
        while (or (eq state :running)
                  (and (eq state :stopped) (not check-for-stopped)))
        do (check-evaluation-termination)
           (when on-poll (funcall on-poll))
           (sb-sys:serve-all-events 0.01)
        finally (return (if (eq state :stopped)
                            process
                            (sb-ext:process-wait process)))))

(defun process-wait (process &optional check-for-stopped on-poll)
  "Wait for PROCESS to exit, or also to stop when CHECK-FOR-STOPPED. ON-POLL,
when given, is called between polls and may leave the wait by a non-local exit."
  (cond
    ((pty-process-p process) (pty-process-wait process))
    ((native-process-p process)
     (%wait-native-process process check-for-stopped on-poll))
    (t (%wait-sbcl-process process check-for-stopped on-poll))))

(defun process-continue (process)
  #+darwin
  (unless (pty-process-p process)
    (%await-stop-completion (process-pid process)))
  (cond
    ((pty-process-p process) (pty-process-continue process))
    ((native-process-p process)
     ;; No thread can waitpid while this lock is held, so a recorded :STOPPED
     ;; predates the signal. NATIVE-PROCESS-STATUS would reap a newer stop.
     (sb-sys:without-interrupts
       (sb-thread:with-mutex (*native-process-waitpid-lock*)
         (multiple-value-bind (sent errno)
             (%native-process-kill process sb-unix:sigcont)
           (when (and sent (eq :stopped (%registered-process-status process)))
             (%mark-native-process-running process))
           (values sent errno)))))
    (t
     (sb-sys:without-interrupts
       (sb-thread:with-mutex (sb-impl::*active-processes-lock*)
         (multiple-value-bind (sent errno)
             (sb-ext:process-kill process sb-unix:sigcont :pid)
           (when (and sent (eq :stopped (sb-impl::process-%status process)))
             (setf (sb-impl::process-%status process) :running
                   (sb-impl::process-%exit-code process) nil))
           (values sent errno)))))))
(defun %registered-process-group-owned-p (pgid processes)
  (and (integerp pgid)
       (plusp pgid)
       (some
        (lambda (process)
          (and
           (member (%registered-process-status process) '(:running :stopped))
           (eql pgid (ignore-errors (sb-posix:getpgid (process-pid process))))))
        processes)))
(defun %registered-process-status (process)
  (cond
    ((pty-process-p process) (pty-process-state process))
    ((native-process-p process)
     (sb-thread:with-mutex ((native-process-status-lock process))
                           (native-process-%status process)))
    (t (sb-impl::process-%status process))))

(defun %continue-registered-process-pid (process)
  (unless (pty-process-p process)
    (when
        (and (eq :stopped (%registered-process-status process))
             (ignore-errors (sb-posix:getpgid (process-pid process))))
      (if (native-process-p process)
          (multiple-value-bind (sent errno)
              (%native-process-kill process sb-unix:sigcont)
            (cond
              ((and sent (eq :stopped (%registered-process-status process)))
               (%mark-native-process-running process))
              ((and (not sent) (/= errno sb-posix:esrch))
               (error 'sb-posix:syscall-error :name "kill" :errno errno))))
          (multiple-value-bind (sent errno)
              (sb-ext:process-kill process sb-unix:sigcont :pid)
            (cond
              ((and sent (eq :stopped (%registered-process-status process)))
               (setf (sb-impl::process-%status process) :running
                     (sb-impl::process-%exit-code process) nil))
              ((and (not sent) (/= errno sb-posix:esrch))
               (error 'sb-posix:syscall-error :name "kill" :errno errno))))))))

(defun process-continue-group (pgid processes)
  "Continue an owned process group and refresh its registered process statuses."
  ;; Wait before taking the lock, which other threads need to observe a stop.
  #+darwin
  (apply #'%await-stop-completion
         (append (when (and (integerp pgid) (plusp pgid))
                   (list (- pgid)))
                 (mapcar #'process-pid processes)))
  (sb-sys:without-interrupts
    (sb-thread:with-mutex (sb-impl::*active-processes-lock*)
      (if (%registered-process-group-owned-p pgid processes)
          (handler-case
              (progn
                (funcall (symbol-function 'kill-process) (- pgid) :sigcont)
                (dolist (process processes)
                  (when (and (member (%registered-process-status process)
                                     '(:running :stopped))
                             (eql pgid
                                  (ignore-errors
                                    (sb-posix:getpgid (process-pid process)))))
                    (cond
                      ((native-process-p process)
                       (sb-thread:with-mutex
                           ((native-process-status-lock process))
                         (when (eq :stopped
                                   (native-process-%status process))
                           (setf (native-process-%status process) :running
                                 (native-process-%exit-code process) nil))))
                      ((not (pty-process-p process))
                       (when (eq :stopped
                                 (sb-impl::process-%status process))
                         (setf (sb-impl::process-%status process) :running
                               (sb-impl::process-%exit-code process) nil))))))
                t)
            (sb-posix:syscall-error (condition)
              (if (= (sb-posix:syscall-errno condition) sb-posix:esrch)
                  (progn
                    (dolist (process processes)
                      (%continue-registered-process-pid process))
                    t)
                  (error condition))))
          (progn
            (dolist (process processes)
              (%continue-registered-process-pid process))
            t)))))

(defun process-alive-p (process)
  (cond
    ((pty-process-p process)
     (let ((status (pty-process-status process)))
       (or (eq status :running)
           (eq status :stopped))))
    ((native-process-p process) (%native-process-alive-p process))
    (t (sb-ext:process-alive-p process))))

(defun process-exit-status-code (proc)
  (cond
    ((pty-process-p proc)
     (progn
       (unless (member (pty-process-status proc) '(:exited :signaled))
         (pty-process-wait proc))
       (or (pty-process-exit-status proc) 0)))
    ((native-process-p proc) (%native-process-exit-status-code proc))
    (t
     (let ((code (sb-ext:process-exit-code proc)))
       (if (and code (eq (process-status proc) :signaled))
           (+ 128 code)
           (or code 0))))))

(defun note-child-interrupt-death (process)
  "Count PROCESS's death by SIGINT as a Ctrl-C. PROCESS is the last stage of a
wait during which the children held the terminal, and it has been waited for.
PROCESS is NIL when that stage never started."
  (when (and process
             (= (process-exit-status-code process) (+ 128 sb-unix:sigint))
             (eq (process-status process) :signaled))
    (note-child-interrupt)))

(defun mark-process-disowned (process)
  "Keep PROCESS from the SIGHUP that follows a lost terminal."
  (when (native-process-p process)
    (setf (native-process-disowned-p process) t)))

(defun %wait-process-exit-with-timeout (proc timeout-seconds)
  (let ((deadline (+ (get-internal-real-time)
                     (round (* timeout-seconds internal-time-units-per-second))))
        (sleep-seconds 0.0001))
    (loop while (and (process-alive-p proc)
                     (< (get-internal-real-time) deadline))
          for remaining-seconds = (/ (- deadline (get-internal-real-time))
                                     (float internal-time-units-per-second))
          do (sleep (min sleep-seconds (max 0 remaining-seconds)))
             (setf sleep-seconds (min 0.01 (* 2 sleep-seconds))))
    (unless (process-alive-p proc)
      (ignore-errors (process-wait proc))
      t)))

(defun %terminate-process (proc &optional expected-pgid)
  (when proc
    (let ((pid (process-pid proc)))
      (flet ((terminate (signal)
               (let* ((alive-p (ignore-errors (process-alive-p proc)))
                      (status (ignore-errors (process-status proc)))
                      (signalable-p (and alive-p
                                         (member status '(:running :stopped))))
                      (actual-pgid (and (integerp pid) (plusp pid)
                                        (ignore-errors (sb-posix:getpgid pid))))
                      (owns-process-group-p
                        (and signalable-p
                             (or (null expected-pgid)
                                 (eql expected-pgid actual-pgid))
                             (integerp actual-pgid)
                             (plusp actual-pgid) (= pid actual-pgid))))
                 ;; Signal the process group only when this process created
                 ;; it; otherwise a timeout could kill the shell's own
                 ;; foreground group or an unrelated group reused by the OS.
                 ;; Recheck status before every signal so SIGKILL cannot target
                 ;; a later process generation after SIGTERM exits this one.
                 (if owns-process-group-p
                     (ignore-errors (%send-process-group-signal pid signal))
                     (when signalable-p
                       (ignore-errors (kill-process pid signal)))))))
        (terminate sb-unix:sigterm)
        (%wait-process-exit-with-timeout
         proc (if (and (native-process-p proc)
                       (native-process-machine-supervisor-p proc))
                  2.1
                  0.5))
        (terminate sb-unix:sigkill)
        (%wait-process-exit-with-timeout proc 0.5)
        (unless (process-alive-p proc)
          (ignore-errors (process-wait proc)))))))

(defmacro %with-process-output-copiers ((copiers) &body body)
  "Run BODY while guaranteeing that process output COPIERS are joined."
  `(unwind-protect (progn ,@body)
     (%join-process-output-copiers ,copiers)))

(defun %wait-processes-with-output-copiers (procs copiers timeout-seconds terminate-fn)
  (let ((deadline (when timeout-seconds
                    (+ (funcall *process-output-clock*)
                       (round (* timeout-seconds internal-time-units-per-second)))))
        (timed-out-p nil)
        (copiers-joined-p nil))
    (unwind-protect
         (progn
           (loop while (or (some #'process-alive-p procs)
                           (some #'sb-thread:thread-alive-p copiers))
                 do (when (and deadline
                               (>= (funcall *process-output-clock*) deadline))
                      (setf timed-out-p t)
                      (funcall terminate-fn)
                      (let ((drain-deadline
                              (+ (funcall *process-output-clock*)
                                 (round (* 0.5 internal-time-units-per-second)))))
                        (loop while (some #'sb-thread:thread-alive-p copiers)
                              do (when (>= (funcall *process-output-clock*)
                                           drain-deadline)
                                   (dolist (copier copiers)
                                     (when (sb-thread:thread-alive-p copier)
                                       (ignore-errors
                                         (sb-thread:terminate-thread copier))))
                                   (return))
                                 (sb-sys:serve-all-events 0.01)))
                      (return))
                    (check-evaluation-termination)
                    (sb-sys:serve-all-events 0.01))
           (let ((copier-results (mapcar #'%join-stream-copier copiers)))
             (setf copiers-joined-p t)
             (values timed-out-p
                     (every (lambda (result) (eq :eof result)) copier-results))))
      (unless copiers-joined-p
        (dolist (copier copiers)
          (when (sb-thread:thread-alive-p copier)
            (ignore-errors (sb-thread:terminate-thread copier)))
          (%join-stream-copier copier))))))

(defun %wait-process-with-copiers (proc copiers timeout-seconds success-fn timeout-fn)
  (let ((copiers (remove nil copiers)))
    (multiple-value-bind (timed-out-p output-complete-p)
        (%wait-processes-with-output-copiers
         (list proc) copiers timeout-seconds
         (lambda ()
           (when (process-alive-p proc)
             (%terminate-process proc))))
      (unless output-complete-p
        (if timed-out-p
            (format *error-output*
                    "nshell: output capture incomplete after timeout~%")
            (error "Process output copier did not reach EOF")))
      (if timed-out-p
          (funcall timeout-fn)
          (progn
            (process-wait proc)
            (funcall success-fn))))))

(defun %wait-process-with-copiers-or-stop (proc copiers success-fn stop-fn)
  "Wait for PROC while allowing a stopped process to be continued."
  (loop
    (process-wait proc t)
    (if (eq (process-status proc) :stopped)
        (let ((decision (funcall stop-fn)))
          (unless (eq decision :continue-wait) (return decision))
          (sleep 0.05))
        (return (funcall (%with-process-output-copiers (copiers)
                           success-fn))))))

(defun %wait-process-with-output (proc output timeout-seconds timeout-fn
                                 &optional error-output)
  (let ((copiers nil))
    (unwind-protect
         (progn
           (push (%start-process-output-copier proc output) copiers)
           (let ((error-stream (process-error proc)))
             (when (and error-stream
                        (not (eq error-stream (process-output proc))))
               (push (%start-stream-copier error-stream error-output
                                          "nshell process error copier")
                     copiers)))
           (%wait-process-with-copiers proc copiers timeout-seconds
             (lambda () (values (process-exit-status-code proc) nil))
             (lambda () (values (funcall timeout-fn) t))))
      (dolist (copier copiers)
        (when (and copier (sb-thread:thread-alive-p copier))
          (sb-thread:terminate-thread copier))
        (%join-stream-copier copier))
      (process-close proc))))

(defun spawn-async (cmd args &key redirects)
  "Spawn CMD with ARGS asynchronously. Returns the process or NIL on error."
  (let ((redirect-streams nil))
    (flet ((register (stream) (push stream redirect-streams)))
      (unwind-protect
           (handler-case
               (let ((input (%resolve-input-redirect redirects #'register))
                     (output (%resolve-output-redirect redirects #'register)))
                 (multiple-value-bind (resolved-cmd environment)
                     (%prepare-external-command cmd)
                   (when resolved-cmd
                     (multiple-value-bind (process input-transferred-p)
                         (%spawn-in-own-process-group
                          resolved-cmd args environment input output
                          :input-source-owned-p
                          (not (null (member input redirect-streams :test #'eq))))
                       (when input-transferred-p
                         (setf redirect-streams
                               (remove input redirect-streams :test #'eq)))
                       process))))
             (error (err)
               (format *error-output* "nshell: ~a: ~a~%" cmd err)
               nil))
        (dolist (stream redirect-streams) (ignore-errors (close stream)))))))

(defun registered-processes ()
  "Return the processes nshell spawned and has not reaped yet.

It copies the synchronized registry table under the table's own lock, not
*NATIVE-PROCESS-REGISTRY-LOCK*: a thread parked in an interrupt can hold the
latter, but not the former, whose holder runs without interrupts."
  (sb-ext:with-locked-hash-table (*native-process-registry*)
    (loop for process being the hash-values of *native-process-registry*
          collect process)))

(defun %signal-target (process own-pgid)
  "Return (:GROUP . PGID), (:PROCESS . PID) or NIL for PROCESS right now.

The recorded status is read without its lock, which a parked thread may hold.
A process is left alone unless that status is :RUNNING or :STOPPED, and its
group only while getpgid still returns the recorded group: a process can be
reaped before its status is recorded, and then its pid may be reused."
  (let ((pid (native-process-pid process))
        (pgid (native-process-pgid process)))
    (when (member (native-process-%status process) '(:running :stopped))
      (let ((actual (ignore-errors (sb-posix:getpgid pid))))
        (cond
          ((null actual) nil)
          ((native-process-machine-supervisor-p process) (cons :process pid))
          ((and (integerp pgid) (plusp pgid) (/= pgid own-pgid))
           (and (eql actual pgid) (cons :group pgid)))
          ((eql actual own-pgid) (cons :process pid)))))))

(defun %recorded-group-target (pgid own-pgid)
  "Return (:GROUP . PGID) for a group id from *PROCESS-GROUP-LOG* while the
group still has a member, or NIL.

A group id is its leader's pid, and the kernel does not reuse a pid while a
process group with that id exists. So while kill(-PGID, 0) succeeds, PGID
names the group this run created, even after its leader was reaped. The id
can name another group only if the group empties and a new process takes the
id as its own group between this check and the signal."
  (and (integerp pgid) (plusp pgid) (/= pgid own-pgid)
       (handler-case (progn (kill-process (- pgid) 0) (cons :group pgid))
         (sb-posix:syscall-error () nil))))

(defun stop-process-groups (processes &key groups (grace-seconds 0.5))
  "Send SIGTERM, wait GRACE-SECONDS, then send SIGKILL to each of PROCESSES:
to its whole process group when it was spawned into a group of its own, and
to the process alone when it shares this shell's group. GROUPS are further
process group ids, taken from *PROCESS-GROUP-LOG*, to signal as groups. Each
target is checked again before each signal (see %SIGNAL-TARGET and
%RECORDED-GROUP-TARGET); no target is this shell's group or an id <= 0.

It neither waits for nor reaps the processes and takes no process lock, so it
cannot block on a thread that is suspended in their wait."
  (let ((own-pgid (sb-posix:getpgrp)))
    (labels ((targets ()
               (remove-duplicates
                (remove nil
                        (append
                         (mapcar (lambda (process) (%signal-target process own-pgid))
                                 processes)
                         (mapcar (lambda (pgid) (%recorded-group-target pgid own-pgid))
                                 groups)))
                :test #'equal))
             (send (signal)
               (loop for (kind . id) in (targets)
                     do (ignore-errors
                          (if (eq kind :group)
                              (%send-process-group-signal id signal)
                              (kill-process id signal))))))
      (when (targets)
        (send sb-unix:sigterm)
        (sleep grace-seconds)
        (let ((deadline (+ (get-internal-real-time)
                           (round (* (max 0 (- 2.1 grace-seconds))
                                     internal-time-units-per-second)))))
          (loop while (and (< (get-internal-real-time) deadline)
                           (some (lambda (process)
                                   (and (native-process-p process)
                                        (native-process-machine-supervisor-p process)
                                        (not (native-process-machine-supervisor-finished-p process))))
                                 processes))
                do (sleep 0.01)))
        (send sb-unix:sigkill)))))
