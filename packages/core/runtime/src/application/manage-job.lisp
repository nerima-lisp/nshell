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
      ((and (= (length processes) 1)
            (nshell.infrastructure.acl::pty-process-p (first processes))
            (nshell.infrastructure.acl::pty-process-relay-p (first processes)))
       (nshell.infrastructure.acl:process-continue (first processes))
       t)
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
              ,@body)
         (ignore-errors
           (funcall
            (symbol-function
             'nshell.infrastructure.acl:set-foreground-pgroup)
            (or ,previous (%shell-process-group-id))))))))

(defun %run-terminal-command (context command args)
  (let* ((hooks (and *foreground-pty-relay-factory*
                     (funcall *foreground-pty-relay-factory*)))
         (process (if hooks
                      (nshell.infrastructure.acl::%spawn-pty-relay-terminal-command command args)
                      (nshell.infrastructure.acl:%spawn-terminal-command command args))))
    (unless process
      (write-string
       (nshell.infrastructure.acl:%external-command-not-found-message command)
       *error-output*)
      (return-from %run-terminal-command
        (values nil 127)))
    (let ((pgid (nshell.infrastructure.acl:process-pid process)))
      (unwind-protect
           (progn
             (setf *foreground-job-pgid* pgid)
             (%set-acl-foreground-pgid pgid)
             (flet ((wait-for-command ()
                      (if (eq :stopped (%wait-terminal-processes (list process)))
                          (let* ((monitor (shell-context-job-monitor context))
                                 (id (nshell.domain.job-control:monitor-add-background-job
                                      monitor (list pgid)
                                      (%string-join (cons command args) " ")
                                      :pipefail-p (shell-context-pipefail-p context))))
                            (when hooks
                              (nshell.infrastructure.acl::pty-relay-set-foreground process nil))
                            (%store-shell-process-registry-entry context id process)
                            (nshell.domain.job-control:suspend-job monitor id nil)
                            (values nil (+ 128 sb-unix:sigtstp)))
                          (values nil (nshell.infrastructure.acl:process-exit-status-code process)))))
               (if hooks
                   (nshell.infrastructure.terminal::call-with-pty-relay-mode
                    0 nil (lambda ()
                            (nshell.infrastructure.acl::%start-pty-relay process hooks)
                            (wait-for-command)))
                   (%with-terminal-foreground-pgroup pgid
                     (nshell.infrastructure.acl:process-continue process)
                     (wait-for-command)))))
        (setf *foreground-job-pgid* nil)
        (%set-acl-foreground-pgid nil)))))

(defun %run-terminal-pty-pipeline (context commands redirects hooks)
  (let* ((process (nshell.infrastructure.acl::%spawn-pty-relay-pipeline
                   commands redirects *pipeline-stage-environments* (shell-context-pipefail-p context)))
         (pgid (nshell.infrastructure.acl:process-pid process)))
    (unwind-protect
         (progn
           (setf *foreground-job-pgid* pgid)
           (%set-acl-foreground-pgid pgid)
           (nshell.infrastructure.terminal::call-with-pty-relay-mode
            0 nil
            (lambda ()
              (nshell.infrastructure.acl::%start-pty-relay process hooks)
              (if (eq :stopped (%wait-terminal-processes (list process)))
                  (let* ((event (nshell.infrastructure.acl::pty-pipeline-next-status process))
                         (monitor (shell-context-job-monitor context))
                         (id (nshell.domain.job-control:monitor-add-background-job
                              monitor (list pgid)
                              (%string-join
                               (mapcar (lambda (command)
                                         (%string-join
                                          (cons (nshell.domain.parsing:command-node-command command)
                                                (%line-command-args command)) " "))
                                       commands) " | ")
                              :pipefail-p (shell-context-pipefail-p context))))
                    (unless (eq (first event) :stopped) (error "PTY pipeline stop status missing"))
                    (nshell.infrastructure.acl::pty-relay-set-foreground process nil)
                    (%store-shell-process-registry-entry context id process)
                    (nshell.domain.job-control:suspend-job monitor id nil)
                    (values nil (+ 128 sb-unix:sigtstp) (second event)))
                  (let* ((code (nshell.infrastructure.acl:process-exit-status-code process))
                         (event (nshell.infrastructure.acl::pty-pipeline-next-status process)))
                    (unless (eq (first event) :exited) (error "PTY pipeline exit status missing"))
                    (values nil code (second event)))))))
      (setf *foreground-job-pgid* nil)
      (%set-acl-foreground-pgid nil))))

(defun %run-terminal-pipeline (context commands redirects)
  (when (and *foreground-pty-relay-factory*
             (notany (lambda (entry) (eq (car entry) :<)) (first redirects))
             (every (lambda (stage)
                      (every (lambda (entry)
                               (and (consp entry) (eq (car entry) :<) (stringp (cdr entry))))
                             stage))
                    redirects))
    (return-from %run-terminal-pipeline
      (%run-terminal-pty-pipeline context commands redirects (funcall *foreground-pty-relay-factory*))))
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
             (setf *foreground-job-pgid* pgid)
             (%set-acl-foreground-pgid pgid)
             (%with-terminal-foreground-pgroup pgid
               (dolist (process processes)
                 (nshell.infrastructure.acl:process-continue process))
               (if (eq :stopped (%wait-terminal-processes processes))
                   (let* ((monitor (shell-context-job-monitor context))
                          (id (nshell.domain.job-control:monitor-add-background-job
                               monitor (mapcar #'nshell.infrastructure.acl:process-pid processes)
                               (%string-join
                                (mapcar (lambda (command)
                                          (%string-join
                                           (cons (nshell.domain.parsing:command-node-command command)
                                                 (%line-command-args command)) " "))
                                        commands)
                                " | ")
                               :pipefail-p (shell-context-pipefail-p context))))
                     (%store-shell-process-registry-entry context id stage-results)
                     (nshell.domain.job-control:suspend-job monitor id nil)
                     (setf retained-p t)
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
                     (values nil
                             (if (shell-context-pipefail-p context)
                                 (or (find-if-not #'zerop statuses) 0)
                                 (car (last statuses)))
                             statuses)))))
        (setf *foreground-job-pgid* nil)
        (%set-acl-foreground-pgid nil)
        (unless retained-p
          (nshell.infrastructure.acl:%abort-pipeline (reverse processes) nil))))))

(defun fg (job-id &optional (job-monitor *job-monitor*) process-registry)
  "Move JOB-ID to the foreground, wait for it, then restore the shell PGID."
  (let ((job (%require-job job-id job-monitor)))
    (when job
      (let ((pgid (nshell.domain.execution:job-control-pgid job)))
        (when pgid
          (setf *foreground-job-pgid* pgid)
          (unwind-protect
               (progn
                 (%set-acl-foreground-pgid pgid)
                 (nshell.domain.job-control:foreground-job job-monitor job-id)
                 (let* ((processes (and process-registry
                                        (%job-process-list
                                         (gethash job-id process-registry))))
                        (relay (and (= (length processes) 1)
                                    (nshell.infrastructure.acl::pty-process-p (first processes))
                                    (nshell.infrastructure.acl::pty-process-relay-p (first processes))
                                    (first processes))))
                   (flet ((resume-and-wait ()
                            (%continue-job job-id job process-registry)
                            (if processes
                                (%wait-registered-foreground-job
                                 job job-id job-monitor process-registry processes)
                                (funcall (symbol-function '%wait-job-pgid)
                                         job job-id job-monitor))))
                     (return-from fg
                       (if relay
                           (nshell.infrastructure.terminal::call-with-pty-relay-mode
                            0 nil
                            (lambda ()
                              (nshell.infrastructure.acl::pty-relay-set-foreground relay t)
                              (multiple-value-prog1 (resume-and-wait)
                                (let ((stopped-p (eq :stopped (nshell.infrastructure.acl:process-status relay))))
                                  (when (nshell.infrastructure.acl::pty-process-pipeline-status-thread relay)
                                    (let ((event (nshell.infrastructure.acl::pty-pipeline-next-status relay)))
                                      (unless (eq (first event) (if stopped-p :stopped :exited))
                                        (error "PTY pipeline status does not match job state"))))
                                  (when stopped-p
                                    (nshell.infrastructure.acl::pty-relay-set-foreground relay nil))))))
                           (%with-terminal-foreground-pgroup pgid
                             (resume-and-wait)))))))
            (setf *foreground-job-pgid* nil)
            (%set-acl-foreground-pgid nil)))
        job))))

(defun bg (job-id &optional (job-monitor *job-monitor*) process-registry)
  "Continue JOB-ID in the background."
  (let ((job (%require-job job-id job-monitor)))
    (when job
      (%continue-job job-id job process-registry)
      (nshell.domain.job-control:background-job job-monitor job-id)
      job)))

(defun disown (job-id &optional (job-monitor *job-monitor*))
  "Remove JOB-ID from the job monitor."
  (nshell.domain.job-control:monitor-remove-job job-monitor job-id))

(defun %shell-process-group-id ()
  (or *shell-pgid*
      (setf *shell-pgid* (nshell.infrastructure.acl:current-process-id))))

(defun %foreground-signal-target-pgid ()
  (let ((shell-pgid (%shell-process-group-id))
        (pgid (or *foreground-job-pgid*
                  (ignore-errors (nshell.infrastructure.acl:get-foreground-pgroup)))))
    (when (and shell-pgid
               pgid
               (nshell.domain.execution:valid-process-group-id-p pgid)
               (/= pgid shell-pgid))
      pgid)))


(defun %require-job (job-id &optional (job-monitor *job-monitor*))
  (nshell.domain.job-control:monitor-find-job job-monitor job-id))
(defun signal-job (job-id signal &optional (job-monitor *job-monitor*) process-registry)
  "Send SIGNAL to JOB-ID and synchronize the monitor after successful delivery."
  (let ((job (%require-job job-id job-monitor)))
    (when job
      (let* ((pgid (nshell.domain.execution:job-control-pgid job))
             (pids (nshell.domain.execution:job-known-pids job))
             (processes (and process-registry
                             (%job-process-list (gethash job-id process-registry))))
             (relay (and (= (length processes) 1)
                         (nshell.infrastructure.acl::pty-process-p (first processes))
                         (nshell.infrastructure.acl::pty-process-relay-p (first processes))
                         (first processes)))
             (was-stopped-p (nshell.domain.execution:job-stopped-p job)))
        (labels ((send-job-signal (sent-signal)
                   (if (nshell.infrastructure.acl:process-continue-signal-p
                        sent-signal)
                       (%continue-job job-id job process-registry)
                       (cond
                         (relay
                          (nshell.infrastructure.acl::pty-relay-signal relay sent-signal))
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
