(in-package #:nshell.application)

(defun %set-acl-foreground-pgid (pgid)
  (let ((symbol (find-symbol "*FOREGROUND-PGID*" "NSHELL.INFRASTRUCTURE.ACL")))
    (when symbol
      (setf (symbol-value symbol) (or pgid 0))))
  (values))

(defun %continue-job (job-id job process-registry)
  (let* ((pgid (nshell.domain.execution:job-control-pgid job))
         (processes (and process-registry
                         (%job-process-list
                          (gethash job-id process-registry))))
         (pids (nshell.domain.execution:job-known-pids job)))
    (cond
      (pgid
       (nshell.infrastructure.acl:process-continue-group pgid processes))
      (processes
       (let ((sent-p nil))
         (dolist (process processes)
           (when (member (nshell.infrastructure.acl:process-status process)
                         '(:running :stopped))
             (nshell.infrastructure.acl:process-continue process)
             (setf sent-p t)))
         sent-p))
      (t
       (let ((sent-p nil))
         (dolist (pid pids)
           (nshell.infrastructure.acl:kill-process pid :sigcont)
           (setf sent-p t))
         sent-p)))))

(defmacro %with-terminal-foreground-pgroup (pgid &body body)
  (let ((previous (gensym "PREVIOUS-FOREGROUND-PGID-")))
    `(let ((,previous
             (ignore-errors
               (funcall
                (symbol-function
                 'nshell.infrastructure.acl:get-foreground-pgroup)))))
       (unwind-protect
            (progn
              (ignore-errors
                (funcall
                 (symbol-function
                  'nshell.infrastructure.acl:set-foreground-pgroup)
                 ,pgid))
              (nshell.infrastructure.acl:forward-pending-interrupt ,pgid)
              ,@body)
         (ignore-errors
           (funcall
            (symbol-function
             'nshell.infrastructure.acl:set-foreground-pgroup)
            (or ,previous (%shell-process-group-id))))))))

(defun %report-stopped-job (job-id command-line)
  (format *error-output* "nshell: Job ~d, '~a' has stopped~%"
          job-id
          (if (> (length command-line) 32)
              (format nil "~a~c" (subseq command-line 0 31) (code-char #x2026))
              command-line)))

(defun %run-terminal-command (context command args)
  (let ((process (nshell.infrastructure.acl:%spawn-terminal-command command args)))
    (unless process
      (write-string
       (nshell.infrastructure.acl:%external-command-not-found-message command)
       *error-output*)
      (return-from %run-terminal-command
        (values nil 127)))
    (let ((pgid (nshell.infrastructure.acl:process-pid process)))
      (unwind-protect
           (progn
             (%set-acl-foreground-pgid pgid)
             (%with-terminal-foreground-pgroup pgid
               (nshell.infrastructure.acl:process-continue process)
               (if (eq :stopped (%wait-terminal-processes (list process)))
                   (let* ((monitor (shell-context-job-monitor context))
                          (command-line (%string-join (cons command args) " "))
                          (id (nshell.domain.job-control:monitor-add-background-job
                               monitor (list pgid)
                               command-line
                               :pipefail-p (shell-context-pipefail-p context))))
                     (%store-shell-process-registry-entry context id process)
                     (nshell.domain.job-control:suspend-job monitor id nil)
                     (%report-stopped-job id command-line)
                     (values nil (+ 128 sb-unix:sigtstp)))
                   (progn
                     (nshell.infrastructure.acl:note-child-interrupt-death process)
                     (values nil (nshell.infrastructure.acl:process-exit-status-code
                                  process))))))
        (%set-acl-foreground-pgid nil)))))

(defun %run-terminal-pipeline (context commands redirects)
  (multiple-value-bind (processes stage-results)
      (nshell.infrastructure.acl:spawn-pipeline-async
       commands :redirects redirects :start-p nil
       :stage-environments *pipeline-stage-environments*)
    (unless processes
      (return-from %run-terminal-pipeline
        (values nil 127 stage-results)))
    (let ((pgid (nshell.infrastructure.acl:process-pid (first processes)))
          (retained-p nil))
      (unwind-protect
           (progn
             (%set-acl-foreground-pgid pgid)
             (%with-terminal-foreground-pgroup pgid
               (dolist (process processes)
                 (nshell.infrastructure.acl:process-continue process))
               (if (eq :stopped (%wait-terminal-processes processes))
                   (let* ((monitor (shell-context-job-monitor context))
                          (command-line
                            (%string-join
                             (mapcar (lambda (command)
                                       (%string-join
                                        (cons (nshell.domain.parsing:command-node-command command)
                                              (%line-command-args command)) " "))
                                     commands)
                             " | "))
                          (id (nshell.domain.job-control:monitor-add-background-job
                               monitor (mapcar #'nshell.infrastructure.acl:process-pid processes)
                               command-line
                               :pipefail-p (shell-context-pipefail-p context))))
                     (%store-shell-process-registry-entry context id stage-results)
                     (nshell.domain.job-control:suspend-job monitor id nil)
                     (setf retained-p t)
                     (%report-stopped-job id command-line)
                     (values nil (+ 128 sb-unix:sigtstp)
                             (mapcar
                              (lambda (stage)
                                (nshell.infrastructure.acl:pipeline-stage-status
                                 stage
                                 (lambda (process)
                                   (if (eq :stopped (nshell.infrastructure.acl:process-status process))
                                       (+ 128 sb-unix:sigtstp)
                                       (nshell.infrastructure.acl:process-exit-status-code process)))))
                              stage-results)))
                   (let ((statuses
                           (mapcar #'nshell.infrastructure.acl:pipeline-stage-status
                                   stage-results)))
                     (nshell.infrastructure.acl:note-child-interrupt-death
                      (car (last processes)))
                     (values nil
                             (if (shell-context-pipefail-p context)
                                 (or (find-if-not #'zerop statuses) 0)
                                 (car (last statuses)))
                             statuses)))))
        (%set-acl-foreground-pgid nil)
        (unless retained-p
          (nshell.infrastructure.acl:%abort-pipeline (reverse processes) nil))))))

(defun %wait-foreground-job (job-id job job-monitor process-registry pgid)
  (unwind-protect
       (progn
         (%set-acl-foreground-pgid pgid)
         (nshell.domain.job-control:foreground-job job-monitor job-id)
         (%with-terminal-foreground-pgroup
           pgid
           (let ((processes (and process-registry
                                 (%job-process-list
                                  (gethash job-id process-registry)))))
             (%continue-job job-id job process-registry)
             (if processes
                 (%wait-registered-foreground-job
                  job job-id job-monitor process-registry processes)
                 (progn
                   (funcall (symbol-function '%wait-job-pgid)
                            job job-id job-monitor)
                   job)))))
    (%set-acl-foreground-pgid nil)))

(defun fg (job-id &optional (job-monitor *job-monitor*) process-registry)
  "Move JOB-ID to the foreground, wait for it, then restore the shell PGID."
  (let* ((job (%require-job job-id job-monitor))
         (pgid (and job (nshell.domain.execution:job-control-pgid job))))
    (if (null pgid)
        job
        (let ((command-line (nshell.domain.execution:job-command-line job)))
          (format *error-output* "Send job ~d (~a) to foreground~%"
                  job-id command-line)
          (finish-output *error-output*)
          (multiple-value-prog1
              (%wait-foreground-job job-id job job-monitor process-registry pgid)
            (let ((waited-job (%require-job job-id job-monitor)))
              (when (and waited-job
                         (nshell.domain.execution:job-stopped-p waited-job))
                (%report-stopped-job job-id command-line))))))))

(defun bg (job-id &optional (job-monitor *job-monitor*) process-registry)
  "Continue JOB-ID in the background."
  (let ((job (%require-job job-id job-monitor)))
    (when job
      (%continue-job job-id job process-registry)
      (nshell.domain.job-control:background-job job-monitor job-id)
      job)))

(defun disown (job-id &optional (job-monitor *job-monitor*) process-registry)
  "Remove JOB-ID from the job monitor and keep its processes in
PROCESS-REGISTRY from the SIGHUP of a lost terminal."
  (when process-registry
    (mapc #'nshell.infrastructure.acl:mark-process-disowned
          (nshell.infrastructure.acl:pipeline-stage-processes
           (gethash job-id process-registry))))
  (nshell.domain.job-control:monitor-remove-job job-monitor job-id))

(defun %shell-process-group-id ()
  (or *shell-pgid*
      (setf *shell-pgid* (nshell.infrastructure.acl:current-process-id))))

(defun %require-job (job-id &optional (job-monitor *job-monitor*))
  (nshell.domain.job-control:monitor-find-job job-monitor job-id))
(defun signal-job (job-id signal &optional (job-monitor *job-monitor*) process-registry)
  "Send SIGNAL to JOB-ID and synchronize the monitor after successful delivery."
  (let ((job (%require-job job-id job-monitor)))
    (when job
      (let* ((pgid (nshell.domain.execution:job-control-pgid job))
             (pids (nshell.domain.execution:job-known-pids job))
             (was-stopped-p (nshell.domain.execution:job-stopped-p job)))
        (labels ((send-job-signal (sent-signal)
                   (if (nshell.infrastructure.acl:process-continue-signal-p
                        sent-signal)
                       (%continue-job job-id job process-registry)
                       (cond
                         (pgid
                          (nshell.infrastructure.acl:kill-process
                           (- pgid) sent-signal)
                          t)
                         (pids
                          (dolist (pid pids)
                            (nshell.infrastructure.acl:kill-process
                             pid sent-signal))
                          t)
                         (t nil))))
                 (record-signal-state (sent-signal)
                   (let ((current-job
                           (nshell.domain.job-control:monitor-find-job
                            job-monitor job-id)))
                     (when (and current-job
                                (not (nshell.domain.execution:job-completed-p
                                      current-job)))
                       (cond
                         ((nshell.infrastructure.acl:process-stop-signal-p
                           sent-signal)
                          (nshell.domain.job-control:suspend-job
                           job-monitor job-id nil))
                         ((and (nshell.infrastructure.acl:process-continue-signal-p
                                sent-signal)
                               (nshell.domain.execution:job-stopped-p current-job))
                          (nshell.domain.job-control:background-job
                           job-monitor job-id)))))))
          (when (send-job-signal signal)
            (record-signal-state signal)
            (when (and was-stopped-p
                       (member signal (list :sigterm :sigint :sighup)))
              (when (send-job-signal :sigcont)
                (record-signal-state :sigcont))))
          job)))))
