(in-package #:nshell.infrastructure.acl)

(defparameter +sidecar-version-timeout-seconds+ 10
  "Maximum time allowed for the sidecar version probe.")

(defstruct (sidecar-handle
            (:constructor %make-sidecar-handle
                (process pgid input output error cleanup-state)))
  process
  pgid
  input
  output
  error
  cleanup-state
  (lock (sb-thread:make-mutex :name "nshell sidecar handle")))

(defun spawn-sidecar (command arguments &rest options)
  (let ((input (getf options :input))
        (output (getf options :output))
        (error-output (getf options :error)))
    (handler-case
        (multiple-value-bind (resolved-command environment)
            (%prepare-external-command command)
          (cond
            ((null resolved-command)
             (values nil :command-not-found))
            (t
             (let ((process (%spawn-in-own-process-group
                             resolved-command arguments environment
                             input output :error error-output)))
               (if process
                   (let* ((pid (ignore-errors (process-pid process)))
                          (process-input (if (eq input :stream)
                                             (process-input process)
                                             input))
                          (process-output (if (eq output :stream)
                                              (process-output process)
                                              output))
                          (process-error (if (eq error-output :stream)
                                             (process-error process)
                                             (if (eq error-output :output)
                                                 process-output
                                                 error-output))))
                     (values
                      (%make-sidecar-handle
                       process pid process-input process-output process-error
                       :running)
                      :started))
                   (values nil :spawn-failed))))))
      (error (condition)
        (values nil (list :spawn-error (princ-to-string condition)))))))

(defun sidecar-alive-p (handle)
  (and (sidecar-handle-p handle)
       (eq :running (sidecar-handle-cleanup-state handle))
       (ignore-errors
        (process-alive-p (sidecar-handle-process handle)))))

(defun %close-sidecar-stream (stream)
  ;; Aborting drops unwritten input: flushing it would wait forever on a pipe
  ;; that a descendant outside the group holds open and never reads.
  (when (streamp stream)
    (ignore-errors (close stream :abort t))))

(defun %kill-sidecar-group (pgid)
  "SIGKILL what is left of the sidecar's own process group: a descendant that
ignored SIGTERM, or outlived a leader that had already exited, keeps the pipes
open."
  (when (and (integerp pgid) (> pgid 1))
    (ignore-errors (kill-process (- pgid) :sigkill))))

(defun %call-with-unstopped-sidecar (handle thunk)
  "Terminate HANDLE's process, call THUNK and return true, all under HANDLE's
lock. Return NIL without doing either when HANDLE is stopped."
  (when (sidecar-handle-p handle)
    (sb-thread:with-mutex ((sidecar-handle-lock handle))
      (unless (eq :stopped (sidecar-handle-cleanup-state handle))
        ;; The group is killed once: a later call could reach a reused pgid.
        (let ((first-p (eq :running (sidecar-handle-cleanup-state handle))))
          (setf (sidecar-handle-cleanup-state handle) :stopping)
          (%terminate-process (sidecar-handle-process handle)
                              (sidecar-handle-pgid handle))
          (when first-p
            (%kill-sidecar-group (sidecar-handle-pgid handle))))
        (funcall thunk)
        t))))

(defun terminate-sidecar (handle)
  "End HANDLE's process and leave its streams open for the threads that use
them. STOP-SIDECAR closes the streams."
  (%call-with-unstopped-sidecar handle (constantly nil)))

(defun stop-sidecar (handle)
  "End HANDLE's process and close its streams. Return true when this call closed
them, and NIL, once they are closed, when another call did."
  (%call-with-unstopped-sidecar
   handle
   (lambda ()
     (%close-sidecar-stream (sidecar-handle-input handle))
     (%close-sidecar-stream (sidecar-handle-output handle))
     (%close-sidecar-stream (sidecar-handle-error handle))
     (ignore-errors
      (process-close (sidecar-handle-process handle)))
     (setf (sidecar-handle-cleanup-state handle) :stopped))))

(defun sidecar-exit-status (handle)
  (if (and (sidecar-handle-p handle)
           (not (sidecar-alive-p handle)))
      (ignore-errors (process-exit-status-code
                      (sidecar-handle-process handle)))
      nil))

(defun run-sidecar-version-cancellable (command cancelled-p)
  (unless command
    (return-from run-sidecar-version-cancellable (values nil :disabled)))
  (multiple-value-bind (handle status)
      (spawn-sidecar command '("--version")
                      :input nil :output :stream :error :output)
    (if (null handle)
        (values nil status)
        (let* ((version nil)
               (version-error nil)
               (reader nil))
          (flet ((end-reader ()
                   (when (and reader (sb-thread:thread-alive-p reader))
                     (terminate-sidecar handle)
                     (ignore-errors
                      (sb-thread:join-thread reader :default nil :timeout 0.2))
                     ;; A descendant that left the group can still hold the pipe.
                     (when (sb-thread:thread-alive-p reader)
                       (ignore-errors (sb-thread:terminate-thread reader))
                       (ignore-errors
                        (sb-thread:join-thread reader :default nil))))))
            ;; A caller stopping its own startup may terminate this thread while
            ;; the probe is still ending the process.
            (unwind-protect
                 (let ((deadline (+ (get-internal-real-time)
                                    (round (* +sidecar-version-timeout-seconds+
                                              internal-time-units-per-second))))
                       (timed-out-p nil))
                   (setf reader
                         (sb-thread:make-thread
                          (lambda ()
                            (setf version
                                  (with-output-to-string (stream)
                                    (handler-case
                                        (loop for line = (read-line
                                                          (sidecar-handle-output handle)
                                                          nil nil)
                                              while line
                                              do (write-line line stream))
                                      (error (condition)
                                        (setf version-error
                                              (princ-to-string condition))))))
                            nil)
                          :name "nshell assistant sidecar version reader"))
                   (loop while (process-alive-p
                                (sidecar-handle-process handle))
                         do (cond
                              ((and cancelled-p (funcall cancelled-p))
                               (setf timed-out-p t)
                               (return))
                              ((>= (get-internal-real-time) deadline)
                               (setf timed-out-p t)
                               (return))
                              (t (sleep 0.01))))
                   (unless timed-out-p
                     (ignore-errors (process-wait (sidecar-handle-process handle))))
                   ;; The reader must be gone before STOP-SIDECAR closes its stream.
                   (when timed-out-p
                     (terminate-sidecar handle))
                   (ignore-errors
                    (sb-thread:join-thread reader :default nil :timeout 0.2))
                   (end-reader)
                   (let ((exit-status (sidecar-exit-status handle)))
                     (stop-sidecar handle)
                     (values (and version
                                  (string-trim '(#\Space #\Tab #\Newline #\Return)
                                               version))
                             (cond (timed-out-p :timeout)
                                   ((zerop (or exit-status 1)) :ok)
                                   (t (list :version-failed
                                            :output (and version
                                                         (string-trim
                                                          '(#\Space #\Tab #\Newline #\Return)
                                                          version))
                                            :error version-error
                                            :exit-status exit-status))))))
              (end-reader)
              (stop-sidecar handle)))))))

(defun run-sidecar-version (command)
  (run-sidecar-version-cancellable command nil))
