(in-package #:nshell.application)

;; Keep the timeout variable special in this compilation unit as well so
;; SBCL does not warn when referencing the shared ACL configuration.
(declaim (special nshell.infrastructure.acl:*external-command-timeout*))

;;; External process execution helpers for pipeline stages.

(defun %external-process-redirect-plan-from (redirects)
  (let* ((destinations
           (nshell.domain.parsing:redirect-output-destinations redirects))
         (stdout-target
           (nshell.domain.parsing:redirect-output-destinations-stdout-target
            destinations))
         (stdout-mode
           (nshell.domain.parsing:redirect-output-destinations-stdout-mode
            destinations))
         (stderr-target
           (nshell.domain.parsing:redirect-output-destinations-stderr-target
            destinations))
         (stderr-mode
           (nshell.domain.parsing:redirect-output-destinations-stderr-mode
            destinations))
         (stdout-endpoint
           (nshell.domain.parsing:redirect-output-destinations-stdout-endpoint
            destinations))
         (stderr-endpoint
           (nshell.domain.parsing:redirect-output-destinations-stderr-endpoint
            destinations))
         (merge-stderr-p
           (or (and (null stdout-target) (null stderr-target))
               (eq stdout-endpoint stderr-endpoint))))
    (%make-external-process-redirect-plan stdout-target
                                          stdout-mode
                                          stderr-target
                                          stderr-mode
                                          stdout-endpoint
                                          stderr-endpoint
                                          merge-stderr-p)))

(defun %external-process-wrapper-redirect-plan (source-plan)
  "The wrapper owns file redirects; retain only the parent's pipe topology."
  (%make-external-process-redirect-plan
    nil
    :supersede
    nil
    :supersede
    :stdout
    :stderr
    (%external-process-redirect-plan-merge-stderr-p source-plan)))

(defun %external-process-input-stream (input-target input)
  (let ((opened-input nil))
    (values (cond
              (input-target
               (setf opened-input
                     (open input-target :direction :input :if-does-not-exist :error)))
              (input (make-string-input-stream input))
              (t *standard-input*))
            opened-input)))

(defun %start-external-process-copiers (process stdout-buffer stderr-buffer)
  (let ((stdout-thread
          (nshell.infrastructure.acl:%start-stream-copier
           (nshell.infrastructure.acl:process-output process)
           stdout-buffer
           "nshell process stdout copier"))
        (stderr-thread nil))
    (when stderr-buffer
      (setf stderr-thread
            (nshell.infrastructure.acl:%start-stream-copier
             (nshell.infrastructure.acl:process-error process)
             stderr-buffer
             "nshell process stderr copier")))
    (remove nil (list stdout-thread stderr-thread))))

(defun %continue-stopped-external-process (pgid)
  "PGID's process stopped (SIGTSTP, typically Ctrl-Z reaching it once its own
process group owns the terminal) while this synchronous wait holds its output
buffers and copier threads on the call stack. Suspending here cannot work:
this frame has no continuation for a later fg to resume, so registering a
stopped job would strand the buffers and silently lose everything the process
writes after resuming. Refuse the suspension instead -- continue the process
and keep waiting -- matching RUN-EXTERNAL-CAPTURE's documented policy of
dropping Ctrl-Z for waits that cannot observe a stop."
  (ignore-errors
   (nshell.infrastructure.acl:kill-process (- pgid) :sigcont))
  :continue-wait)

(defun %execute-external-pipeline-stage
    (command-node input redirects &optional process-substitution-resources)
  "Execute COMMAND-NODE as an external process with optional INPUT string.
  Applies REDIRECTS and returns (output exit-code)."
  (let ((settled-p nil))
    (flet ((abort-resources ()
             (unless settled-p
               (setf settled-p t)
               (%abort-process-substitution-resources
                process-substitution-resources))))
      (unwind-protect
           (let* ((command (nshell.domain.parsing:command-node-command command-node))
                  (args (%line-command-args command-node))
                  (wrapper-p
                    (and command
                         (nshell.domain.parsing:redirects-require-shell-wrapper-p
                          redirects)))
                  (input-target
                    (unless wrapper-p
                      (nshell.domain.parsing:redirect-input-file-target redirects)))
                  (source-redirect-plan (%external-process-redirect-plan-from redirects))
                  ;; The child wrapper applies file redirects itself.  Keep only the
                  ;; stream topology needed to route data that remains on the parent's
                  ;; captured stdout/stderr pipes.
                  (redirect-plan
                    (if wrapper-p
                        (%external-process-wrapper-redirect-plan source-redirect-plan)
                        source-redirect-plan))
                  (effective-command (if wrapper-p "sh" command))
                  (effective-args
                    (if wrapper-p
                        (list* "-c"
                               (nshell.domain.parsing:shell-redirect-script redirects)
                               "nshell-fd-wrapper"
                               command
                               args)
                        args))
                  (preserve-fds
                    (%process-substitution-resource-fds
                     process-substitution-resources))
                  (process-started nil)
                  (completed-p nil))
             (handler-case
                 (multiple-value-bind (stdin opened-input)
                     (%external-process-input-stream input-target input)
                   (unwind-protect
                        (unwind-protect
                             (multiple-value-prog1
                              (let* ((stdout-buffer (make-string-output-stream))
                                    ;; Asked once and reused: 2>&1 decides both whether a
                                    ;; separate stderr buffer exists and what :error is.
                                    (merge-stderr-p
                                      (%external-process-redirect-plan-merge-stderr-p
                                       redirect-plan))
                                    (stderr-buffer
                                      (unless merge-stderr-p
                                        (make-string-output-stream)))
                                    (process
                                      (multiple-value-bind (resolved-command environment)
                                          (nshell.infrastructure.acl::%prepare-external-command
                                           effective-command
                                           (nshell.infrastructure.acl:external-command-environment))
                                        (unless resolved-command
                                          (error "External command is unavailable: ~a" effective-command))
                                        (nshell.infrastructure.acl::%spawn-external-command
                                         resolved-command effective-args environment
                                         :input stdin
                                         :output :stream
                                         :error (if merge-stderr-p :output :stream)
                                         :preserve-fds preserve-fds
                                         :process-group :new))))
                               (setf process-started t)
                               (%release-process-substitution-resources
                                process-substitution-resources)
                               (let* ((pid (nshell.infrastructure.acl:process-pid process))
                                      (pgid (and (integerp pid) (plusp pid) pid)))
                                 ;; Isolate the child for group signals; hand it the terminal
                                 ;; only when the shell is in the terminal's foreground group.
                                 (flet ((finish-process ()
                                          (%finish-external-pipeline-process
                                           process stdout-buffer stderr-buffer
                                           redirect-plan command pgid)))
                                   (if pgid
                                       (nshell.infrastructure.acl:%call-with-foreground-process-group
                                        pgid #'finish-process)
                                       (finish-process)))))
                              (setf completed-p t))
                          (when opened-input
                            (close opened-input)))
                     (cond ((and process-started
                                 (or completed-p
                                     (not (nshell.infrastructure.acl:evaluation-unwinding-p))))
                            (%finish-process-substitution-resources
                             process-substitution-resources)
                            (setf settled-p t))
                           (t (abort-resources)))))
               (error (condition)
                 (abort-resources)
                 (values (format nil "nshell: ~a: ~a~%" command condition) 127))))
        ;; An error or an interrupt may leave before the command starts.
        (abort-resources)))))
