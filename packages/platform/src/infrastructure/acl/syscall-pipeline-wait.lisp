(in-package #:nshell.infrastructure.acl)

(defun %pipeline-exit-status (statuses pipefail-p)
  (if pipefail-p
      (or (find-if (lambda (status) (not (zerop status))) statuses)
          0)
      (or (car (last statuses)) 0)))

(defun %wait-pipeline-processes (procs &optional (pipefail-p nil))
  (let ((statuses nil))
    (dolist (proc procs)
      (process-wait proc)
      (push (process-exit-status-code proc) statuses))
    (values (%pipeline-exit-status statuses pipefail-p)
            statuses)))
(defun %pipeline-process-group-owned-p (procs pgid)
  (%registered-process-group-owned-p pgid procs))

(defun %terminate-pipeline-processes (procs)
  ;; A hung-up session leaves its children to the SIGHUP they were sent.
  (when (and procs (not (hangup-recorded-p)))
    (let* ((first-proc (car (last procs)))
           (pgid (process-pid first-proc)))
      (labels
          ((terminate (signal)
             (if (%pipeline-process-group-owned-p procs pgid)
                 (ignore-errors (%send-process-group-signal pgid signal))
                 (dolist (proc procs)
                   (when (process-alive-p proc)
                     (ignore-errors
                       (kill-process (process-pid proc) signal)))))))
        (terminate sb-unix:sigterm)
        (%wait-pipeline-exit-with-timeout procs 0.5)
        (terminate sb-unix:sigkill)
        (%wait-pipeline-exit-with-timeout procs 0.5)
        (dolist (proc procs)
          (unless (process-alive-p proc)
            (ignore-errors (process-wait proc))))))))

(defun %wait-pipeline-exit-with-timeout (procs timeout-seconds)
  (let ((deadline (+ (get-internal-real-time)
                     (round (* timeout-seconds internal-time-units-per-second)))))
    (loop while (and (some #'process-alive-p procs)
                     (< (get-internal-real-time) deadline))
          do (sleep 0.01))
    (not (some #'process-alive-p procs))))

(defun %wait-pipeline-with-output (procs timeout-seconds timeout-fn pipefail-p
                                  &optional (output-process (car procs)))
  (let ((copiers nil))
    (unwind-protect
         (progn
           (when output-process
             (push (%start-process-output-copier output-process *standard-output*) copiers)
             (push (%start-stream-copier (process-error output-process)
                                        *standard-output*
                                        "nshell pipeline error copier")
                   copiers))
           (setf copiers (remove nil copiers))
           (multiple-value-bind (timed-out-p output-complete-p)
               (%wait-processes-with-output-copiers
                procs copiers timeout-seconds
                (lambda () (%terminate-pipeline-processes procs)))
             (unless output-complete-p
               (if timed-out-p
                   (format *error-output*
                           "nshell: pipeline output capture incomplete after timeout~%")
                   (error "Pipeline output copier did not reach EOF")))
             (if timed-out-p
                 (let ((code (funcall timeout-fn)))
                   (multiple-value-bind (ignored statuses)
                       (%wait-pipeline-processes procs pipefail-p)
                     (declare (ignore ignored))
                     (values code statuses t)))
                 (%wait-pipeline-processes procs pipefail-p))))
      (dolist (copier copiers)
        (when (sb-thread:thread-alive-p copier)
          (ignore-errors (sb-thread:terminate-thread copier)))
        (%join-stream-copier copier)))))
