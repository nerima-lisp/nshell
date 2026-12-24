(in-package #:nshell.infrastructure.acl)

(defun %make-pipeline-pipes (count)
  (let ((pipes nil) (complete nil))
    (unwind-protect
         (prog1
             (progn
               (loop repeat (max 0 (1- count))
                     do (push (multiple-value-list (sb-posix:pipe)) pipes))
               (nreverse pipes))
           (setf complete t))
      (unless complete (%close-pipeline-fds pipes)))))

(defun %close-pipeline-redirect-streams (redirect-streams)
  (dolist (stream redirect-streams)
    (ignore-errors (close stream))))

(defun %abort-pipeline (procs pipes)
  (%close-pipeline-fds pipes)
  (%terminate-pipeline-processes procs)
  (dolist (proc procs)
    (ignore-errors (process-close proc))))

(defun %prepare-pipeline (commands redirects)
  (let* ((count (length commands))
         (redirects (or redirects
                        (make-list count :initial-element nil))))
    (values redirects (%make-pipeline-pipes count))))

(defun %run-pipeline-command (cmd args input output error-output environment resolved-cmd
                              &key preserve-fds pgid input-source-owned-p
                                skip-start-barrier-p)
  (if resolved-cmd
      (let ((proc nil)
            (input-source-transferred-p nil)
            (complete nil))
        (unwind-protect
             (multiple-value-bind (process transferred-p)
                 (if (and *machine-input-wait-hook* skip-start-barrier-p
                          (null pgid) (null preserve-fds))
                     (%spawn-in-own-process-group
                      resolved-cmd args environment input output
                      :error error-output :machine-supervisor-p t
                      :input-source-owned-p input-source-owned-p)
                     (%spawn-external-command
                      (if skip-start-barrier-p resolved-cmd "/bin/sh")
                      (if skip-start-barrier-p
                          args
                          (append
                           (list "-c"
                                 ;; XNU reports a process that stops itself
                                 ;; before it suspends the task, and a SIGCONT
                                 ;; sent in between leaves it suspended for
                                 ;; good, so Darwin creates it suspended.
                                 ;; Linux reports only a completed stop.
                                 #+darwin "exec \"$@\""
                                 #-darwin "kill -STOP $$; exec \"$@\""
                                 "nshell-pipeline"
                                 resolved-cmd)
                           args))
                      environment
                      :input input
                      :output output
                      :error error-output
                      :process-group (or pgid :new)
                      #+darwin :start-suspended-p
                      #+darwin (not skip-start-barrier-p)
                      :preserve-fds preserve-fds
                      :input-source-owned-p input-source-owned-p))
               (setf proc process
                     input-source-transferred-p transferred-p)
               (unless skip-start-barrier-p
                 (process-wait proc t))
               (unless (or skip-start-barrier-p
                          (and (eq :stopped (process-status proc))
                               (= (or pgid (process-pid proc))
                                  (sb-posix:getpgid (process-pid proc)))))
                 (error "Pipeline stage did not reach its process-group barrier"))
               (setf complete t)
               (return-from %run-pipeline-command
                 (values proc input-source-transferred-p)))
          (unless complete
            (when (and proc (not (hangup-recorded-p)))
              (ignore-errors (kill-process (process-pid proc) sb-unix:sigkill))
              (ignore-errors (process-wait proc))
              (ignore-errors (process-close proc))))))
      (progn
        (format *error-output*
                "~a"
                (%external-command-not-found-message cmd))
        nil)))

(defun %run-synchronous-pipeline (procs pgid pipes pipefail-p skip-start-barrier-p
                                  &optional (output-process (car procs)))
  (flet ((finish-pipeline ()
           (when (and pgid (not skip-start-barrier-p))
             (process-continue-group pgid procs))
           (let ((timeout (%foreground-external-command-timeout)))
             (multiple-value-prog1
                 (%wait-pipeline-with-output
                  procs timeout
                  (lambda ()
                    (format *error-output*
                            "nshell: pipeline timed out after ~a seconds~%"
                            timeout)
                    124)
                  pipefail-p output-process)
               (note-child-interrupt-death output-process)))))
    (%close-pipeline-fds pipes)
    (if (and pgid (not skip-start-barrier-p))
        (%with-foreground-process-group pgid (finish-pipeline))
        (finish-pipeline))))

(defun %spawn-pipeline-stage (cmd-node stage-redirects prev-pipe next-pipe redirect-streams
                              &key (default-input t) (default-output :stream)
                                preserve-fds pgid stage-environment
                                skip-start-barrier-p)
  (let* ((wrapper-p
          (nshell.domain.parsing:redirects-require-shell-wrapper-p
           stage-redirects))
         ;; Keep pipe topology in the parent, but let the child wrapper apply
         ;; explicit redirects in source order when arbitrary descriptors are used.
         (stream-redirects (if wrapper-p nil stage-redirects))
         (previous-redirect-streams redirect-streams)
         (started nil))
    (multiple-value-bind (input output error-output
                                input-pipe-stream output-pipe-stream redirect-streams)
        (%pipeline-stage-streams stream-redirects prev-pipe next-pipe redirect-streams
                                 :default-input default-input
                                 :default-output default-output)
      (unwind-protect
           (let* ((cmd (nshell.domain.parsing:command-node-command cmd-node))
                  (args (mapcar #'nshell.domain.parsing:arg-value
                                (nshell.domain.parsing:command-node-args cmd-node)))
                  (environment (or stage-environment (%get-environment)))
                  (resolved-cmd (%resolve-external-command cmd environment))
                  (wrapper-cmd (and wrapper-p
                                    resolved-cmd
                                    "/bin/sh"))
                  (effective-cmd (if wrapper-p wrapper-cmd resolved-cmd))
                  (effective-args
                   (if wrapper-p
                       (list* "-c"
                              (nshell.domain.parsing:shell-redirect-script
                               stage-redirects)
                              "nshell-fd-wrapper"
                              resolved-cmd
                              args)
                       args)))
             (multiple-value-prog1
                 (multiple-value-bind (process input-transferred-p)
                     (progn
                       (%close-unused-next-pipe-writer next-pipe output-pipe-stream)
                       (let ((*external-command-span*
                               (nshell.domain.parsing:command-node-name-span cmd-node)))
                         (%run-pipeline-command
                          cmd effective-args input output error-output environment effective-cmd
                          :preserve-fds preserve-fds
                          :pgid pgid
                          :input-source-owned-p
                          (not (null (member input redirect-streams :test #'eq)))
                          :skip-start-barrier-p skip-start-barrier-p)))
                   (when input-transferred-p
                     (setf redirect-streams
                           (remove input redirect-streams :test #'eq)))
                   (values process redirect-streams))
               (setf started t)))
        (unless started
          (%close-new-redirect-streams redirect-streams previous-redirect-streams))
        (when input-pipe-stream
          (ignore-errors (close input-pipe-stream)))
        (when output-pipe-stream
          (ignore-errors (close output-pipe-stream)))))))

(defun %close-pipeline-fds (pipes)
  (dolist (pipe pipes)
    (let ((read-fd (first pipe))
          (write-fd (second pipe)))
      (when (integerp read-fd)
        (ignore-errors (sb-posix:close read-fd))
        (setf (first pipe) nil))
      (when (integerp write-fd)
        (ignore-errors (sb-posix:close write-fd))
        (setf (second pipe) nil)))))
