(in-package #:nshell/test)

(defmacro with-stopped-resume-process ((process &optional script output) &body body)
  (declare (ignore script output))
  `(let ((,process (sb-impl::make-process :pid (sb-posix:getpid)
                                         :cookie (cons nil nil) :%status :stopped)))
     (sb-ext:without-package-locks
       (with-temporary-function
           ((quote sb-ext:process-kill) (lambda (&rest args) (declare (ignore args)) t))
         ,@body))))

(describe "manage-job-service-tests"
  ;; Retained: the fixed running/stopped/running/exited sequence checks event-before-drain order.
  (it "process-resume-wait-serves-events-before-terminal-output-drain"
    (let ((states '(:running :stopped :running :exited))
          (served 0)
          (drained 0))
      (sb-ext:without-package-locks
        (with-temporary-functions
            (('sb-ext:process-status
              (lambda (process)
                (expect :process :to-be process)
                (first states)))
             ('sb-sys:serve-all-events
              (lambda (timeout)
                (expect 0.01 :to-equal timeout)
                (pop states)
                (incf served)))
             ('sb-ext:process-wait
              (lambda (process &optional stopped-p)
                (expect :process :to-be process)
                (expect stopped-p :to-be-falsy)
                (expect :exited :to-be (first states))
                (incf drained)
                process)))
          (expect :process :to-be (nshell.infrastructure.acl:process-wait :process))
          (expect 3 :to-equal served)
          (expect 1 :to-equal drained)))))

  ;; Retained: a new stop must return without installing a terminal-output drain.
  (it "process-resume-wait-returns-a-new-stop-without-terminal-drain"
    (let ((state :running)
          (served 0))
      (sb-ext:without-package-locks
        (with-temporary-functions
            (('sb-ext:process-status
              (lambda (process)
                (expect :process :to-be process)
                state))
             ('sb-sys:serve-all-events
              (lambda (timeout)
                (expect 0.01 :to-equal timeout)
                (expect 0 :to-equal served)
                (incf served)
                (setf state :stopped)))
             ('sb-ext:process-wait
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (error "A stopped process must not install a wake pipe"))))
          (expect :process :to-be
                  (nshell.infrastructure.acl::%wait-sbcl-process :process t))
          (expect 1 :to-equal served)))))

  ;; Retained: a wait failure must trigger the safe cleanup wait exactly once.
  (it "process-resume-external-pipeline-cleanup-uses-safe-wait"
    (let ((waits 0)
          (failure (make-condition 'simple-error)))
      (sb-ext:without-package-locks
        (with-temporary-functions
            (('nshell.application::%start-external-process-copiers
              (lambda (&rest arguments) (declare (ignore arguments)) nil))
             ('nshell.infrastructure.acl::%foreground-external-command-timeout
              (lambda () nil))
             ('nshell.infrastructure.acl::%wait-process-with-copiers-or-stop
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (error failure)))
             ('sb-ext:process-alive-p
              (lambda (process) (expect :process :to-be process) t))
             ('sb-ext:process-status
              (lambda (process) (expect :process :to-be process) :running))
             ('nshell.infrastructure.acl:process-wait
              (lambda (process) (expect :process :to-be process) (incf waits)))
             ('sb-ext:process-wait
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (error "Unsafe wait during pipeline cleanup"))))
          (expect failure :to-be
                  (handler-case
                      (nshell.application::%finish-external-pipeline-process
                       :process nil nil nil "command" nil)
                    (simple-error (condition) condition)))
          (expect 1 :to-equal waits)))))

  ;; Retained: single-PID and group continuation each refresh the stopped cache.
  (it "process-resume-refreshes-single-and-group-process-cache"
    (with-stopped-resume-process (process)
      (with-temporary-function
          ('sb-ext:process-kill
           (lambda (observed signal &optional target)
             (expect process :to-be observed)
             (expect sb-unix:sigcont :to-equal signal)
             (expect :pid :to-be target)
             t))
        (expect (nshell.infrastructure.acl:process-continue process)
                :to-be-truthy)
        (expect :running :to-be
                (nshell.infrastructure.acl:process-status process))
        (expect (sb-ext:process-exit-code process) :to-be-null)))
    (with-stopped-resume-process (process)
      (let ((pgid (sb-posix:getpgid
                   (nshell.infrastructure.acl:process-pid process)))
            (group-signals 0))
        (with-temporary-function
            ('nshell.infrastructure.acl:kill-process
             (lambda (pid signal)
               (incf group-signals)
               (expect (- pgid) :to-equal pid)
               (expect :sigcont :to-equal signal)
               0))
          (expect t :to-be
                  (nshell.infrastructure.acl:process-continue-group
                   pgid (list process)))
          (expect 1 :to-equal group-signals)
          (expect :running :to-be
                  (nshell.infrastructure.acl:process-status process))
          (expect (sb-ext:process-exit-code process) :to-be-null)))))
  ;; Retained for ESRCH and EPERM handling on stopped processes.
  (it "process-resume-group-refreshes-cache-after-esrch"
    (with-stopped-resume-process (process) (sb-thread:with-mutex (sb-impl::*active-processes-lock*)
        (setf (sb-impl::process-%exit-code process) 7))
      (let ((pgid (sb-posix:getpgid
                   (nshell.infrastructure.acl:process-pid process)))
            (group-signals 0))
        (with-temporary-function
            ('nshell.infrastructure.acl:kill-process
             (lambda (pid signal)
               (incf group-signals)
               (expect (- pgid) :to-equal pid)
               (expect :sigcont :to-equal signal)
               (error 'sb-posix:syscall-error
                      :name "kill" :errno sb-posix:esrch)))
          (expect t :to-be
                  (nshell.infrastructure.acl:process-continue-group
                   pgid (list process)))
          (expect 1 :to-equal group-signals)
          (expect :running :to-be
                  (nshell.infrastructure.acl:process-status process))
          (expect (sb-ext:process-exit-code process) :to-be-null))))
    (with-stopped-resume-process (process)
      (let ((pgid (sb-posix:getpgid
                   (nshell.infrastructure.acl:process-pid process)))
            (group-signals 0))
        (with-temporary-function
            ('nshell.infrastructure.acl:kill-process
             (lambda (pid signal)
               (incf group-signals)
               (expect (- pgid) :to-equal pid)
               (expect :sigcont :to-equal signal)
               (error 'sb-posix:syscall-error
                      :name "kill" :errno sb-posix:eperm)))
          (expect (lambda ()
                    (nshell.infrastructure.acl:process-continue-group
                     pgid (list process)))
                  :to-throw 'sb-posix:syscall-error)
          (expect 1 :to-equal group-signals)
          (expect :stopped :to-be
                  (nshell.infrastructure.acl:process-status process))))))
  ;; Retained: a stale PGID must fall back to the owned process instead of signaling the group.
  (it "process-resume-does-not-signal-an-unowned-stale-group"
    (with-stopped-resume-process (process)
      (let ((stale-pgid (1+ (sb-posix:getpgid (sb-posix:getpid)))))
        (with-temporary-functions
            (((quote nshell.infrastructure.acl:kill-process)
              (lambda (&rest args) (declare (ignore args))
                (error "Stale process group was signaled")))
             ((quote sb-ext:process-kill)
              (lambda (observed signal &optional target)
                (expect process :to-be observed)
                (expect sb-unix:sigcont :to-equal signal)
                (expect :pid :to-be target)
                t)))
          (expect t :to-be (nshell.infrastructure.acl:process-continue-group
                            stale-pgid (list process)))
          (expect :running :to-be (nshell.infrastructure.acl:process-status process))))))
  ;; Retained: group continuation refreshes the native process cache.
  ;; The former child fixture is a synthetic native process using our PID and PGID.
  ;; The next fixed example exercises stop and resume with a real child.
  (it "posix-spawn-process-resume-refreshes-group-cache"
    (let* ((pid (sb-posix:getpid))
           (pgid (sb-posix:getpgid pid))
           (process (nshell.infrastructure.acl::%make-native-process pid pgid)))
      (setf (nshell.infrastructure.acl::native-process-%status process) :stopped
            (nshell.infrastructure.acl::native-process-exit-code process) 23)
      (with-temporary-function
          ((quote nshell.infrastructure.acl:kill-process)
           (lambda (target signal)
             (expect (- pgid) :to-equal target)
             (expect :sigcont :to-equal signal)
             0))
        (expect t :to-be
                (nshell.infrastructure.acl:process-continue-group pgid (list process)))
        (expect :running :to-be (nshell.infrastructure.acl::native-process-%status process))
        (expect (nshell.infrastructure.acl::native-process-%exit-code process) :to-be-null))))

  ;; Retained: real stop/resume notifications, output drainage, and exit need a child process.
  (it "process-resume-observes-a-new-stop-and-preserves-the-status-hook"
    (let* ((output (make-string-output-stream))
           (process (sb-ext:run-program "/bin/sh"
                       (list "-c" "printf before; kill -STOP $$; printf middle; kill -STOP $$; printf after; exit 7")
                       :wait nil :output output :error nil)))
      (unwind-protect
           (progn
             (nshell.infrastructure.acl::%wait-sbcl-process process t)
             (expect :stopped :to-be (sb-ext:process-status process))
             (let* ((notifications 0)
                    (previous-hook (lambda (observed)
                                     (expect process :to-be observed)
                                     (incf notifications))))
               (setf (sb-ext:process-status-hook process) previous-hook)
               (expect (nshell.infrastructure.acl:process-continue process) :to-be-truthy)
               (nshell.infrastructure.acl::%wait-sbcl-process process t)
               (expect :stopped :to-be (nshell.infrastructure.acl:process-status process))
               (expect previous-hook :to-be (sb-ext:process-status-hook process))
               (expect (plusp notifications) :to-be-truthy)
               (expect (nshell.infrastructure.acl:process-continue process) :to-be-truthy)
               (nshell.infrastructure.acl:process-wait process)
               (expect :exited :to-be (nshell.infrastructure.acl:process-status process))
               (expect 7 :to-equal (nshell.infrastructure.acl:process-exit-status-code process))
               (expect "beforemiddleafter" :to-equal (get-output-stream-string output))))
        (when (member (sb-ext:process-status process) (quote (:running :stopped)))
          (sb-ext:process-kill process sb-unix:sigkill :pid))
        (nshell.infrastructure.acl:process-wait process)
        (sb-ext:process-close process))))

  ;; Retained: running, exited, and signaled states must preserve the installed hook.
  (it "process-resume-preserves-running-and-terminal-states"
    (dolist (next-state '(:running :exited :signaled))
      (with-stopped-resume-process (process)
        (let ((notifications 0))
          (let ((previous-hook (lambda (observed)
                                 (expect process :to-be observed)
                                 (incf notifications))))
            (setf (sb-ext:process-status-hook process) previous-hook)
            (sb-sys:without-interrupts
              (sb-thread:with-mutex (sb-impl::*active-processes-lock*)
                (setf (sb-impl::process-%status process) next-state)))
            (with-temporary-function
                ('sb-ext:process-kill
                  (lambda (&rest args) (declare (ignore args)) t))
              (expect (nshell.infrastructure.acl:process-continue process) :to-be-truthy)
              (expect next-state :to-be (nshell.infrastructure.acl:process-status process))
              (expect previous-hook :to-be (sb-ext:process-status-hook process))
              (expect 0 :to-equal notifications))
            (sb-sys:without-interrupts
              (sb-thread:with-mutex (sb-impl::*active-processes-lock*)
                (setf (sb-impl::process-%status process) :stopped))))))))

  ;; Retained: ESRCH must preserve both stopped status and the installed hook.
  (it "process-resume-preserves-failed-signal-status-and-hook"
    (with-stopped-resume-process (process)
      (let ((previous-hook (lambda (observed)
                             (expect process :to-be observed))))
        (setf (sb-ext:process-status-hook process) previous-hook)
        (with-temporary-function
            ('sb-ext:process-kill
             (lambda (&rest args)
               (declare (ignore args))
               (values nil sb-posix:esrch)))
          (multiple-value-bind (sent errno)
              (nshell.infrastructure.acl:process-continue process)
            (expect sent :to-be-falsy)
            (expect sb-posix:esrch :to-equal errno))
          (expect :stopped :to-be (nshell.infrastructure.acl:process-status process))
          (expect previous-hook :to-be (sb-ext:process-status-hook process))))))

  ;; Retained: the same process list stays registered at stop and is removed at completion.
  (it "registered-foreground-job-keeps-processes-across-stop-and-resume"
    (let* ((registry (make-hash-table))
           (monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "pipeline"))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (processes (list '(:status 7) '(:status 0)))
           (state :stopped))
      (setf (gethash job-id registry) processes)
      (with-temporary-functions
          (('nshell.application::%wait-terminal-processes
            (lambda (observed)
              (expect processes :to-be observed)
              state))
           ('nshell.infrastructure.acl:process-exit-status-code
            (lambda (process)
              (if (and (consp process) (eq (first process) :status))
                  (second process)
                  0))))
        (multiple-value-bind (result code)
            (nshell.application::%wait-registered-foreground-job
             job job-id monitor registry processes)
          (expect job :to-be result)
          (expect (+ 128 sb-unix:sigtstp) :to-equal code)
          (expect processes :to-be (gethash job-id registry))
          (expect (nshell.domain.execution:job-stopped-p job) :to-be-truthy))
        (setf state :completed)
        (nshell.domain.job-control:foreground-job monitor job-id)
        (multiple-value-bind (result code)
            (nshell.application::%wait-registered-foreground-job
             job job-id monitor registry processes)
          (expect job :to-be result)
          (expect 0 :to-equal code)
          (expect (nshell.domain.execution:job-completed-p job) :to-be-truthy)
          (expect nil :to-be (gethash job-id registry))))))

  ;; Retained for exact listing output and absence of stdout.
  (it "jobs-returns-current-job-listings"
    "JOBS returns structured listings without writing to standard output."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "echo" :args '("hello"))))
      (nshell.domain.job-control:monitor-add-job monitor job)
      (let ((nshell.application:*job-monitor* (nshell.domain.job-control:make-job-monitor)))
        (let (listings)
          (let ((output (capture-standard-output
                          (setf listings (nshell.application:jobs monitor)))))
            (expect "" :to-equal output))
          (expect 1 :to-equal (length listings))
          (let ((listing (first listings)))
            (expect (nshell.application:job-listing-p listing) :to-be-truthy)
            (expect 1 :to-equal (nshell.application:job-listing-id listing))
            (expect "Created" :to-equal (nshell.application:job-listing-status listing))
            (expect "echo hello" :to-equal (nshell.application:job-listing-command listing))
            (expect (format nil "[1] Created echo hello~%") :to-equal (nshell.application:format-job-listing listing)))))))

  ;; Retained: constructor, copier, and setter visibility are fixed API boundaries.
  (it "job-listing-construction-is-use-case-owned"
    "Job listings expose read access only; construction stays inside the use case."
    (let ((listing (first (let* ((monitor (nshell.domain.job-control:make-job-monitor))
                                 (job (make-test-job 0 "printf" :args '("ok"))))
                      (nshell.domain.job-control:monitor-add-job monitor job)
                      (nshell.application:jobs monitor)))))
      (expect (nshell.application:job-listing-p listing) :to-be-truthy)
      (expect (eq :external
                   (nth-value 1 (find-symbol "MAKE-JOB-LISTING"
                                             "NSHELL.APPLICATION"))) :to-be-falsy)
      (expect (fboundp 'nshell.application::copy-job-listing) :to-be-falsy)
      (expect (fboundp '(setf nshell.application:job-listing-command)) :to-be-falsy)
      (expect "printf ok" :to-equal (nshell.application:job-listing-command listing))))

  ;; Retained for the no-process-group background path.
  (it "bg-marks-job-as-background"
    "BG updates the job state without requiring terminal control when PGID is zero."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :args '("10")))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (nshell.application:*job-monitor* (nshell.domain.job-control:make-job-monitor)))
      (expect job :to-be (nshell.application:bg job-id monitor))
      (expect :background :to-be (nshell.domain.execution:job-state job))
      (expect (nshell.domain.execution:job-background-p job) :to-be-truthy)))

  ;; Retained: disown must remove the registered job and report success.
  (it "disown-removes-job-from-monitor"
    "DISOWN removes a tracked job and returns true for an existing id."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :args '("10")))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (nshell.application:*job-monitor* (nshell.domain.job-control:make-job-monitor)))
      (expect (nshell.application:disown job-id monitor) :to-be-truthy)
      (expect (nshell.domain.job-control:monitor-find-job monitor job-id) :to-be-null)))

  ;; Retained: missing BG and FG jobs return NIL and write no output.
  (it "missing-job-commands-return-nil-without-output"
    "BG/FG return NIL for missing jobs without rendering user-facing errors."
    (let ((empty-monitor (nshell.domain.job-control:make-job-monitor))
          (nshell.application:*job-monitor* (nshell.domain.job-control:make-job-monitor)))
      (let (bg-result
            fg-result)
        (let ((bg-output (with-output-to-string (*standard-output*)
                           (setf bg-result (nshell.application:bg 42 empty-monitor))))
              (fg-output (with-output-to-string (*standard-output*)
                           (setf fg-result
                                 (nshell.application:fg 42 empty-monitor)))))
          (expect bg-result :to-be-null)
          (expect fg-result :to-be-null)
          (expect "" :to-equal bg-output)
          (expect "" :to-equal fg-output)))))

  ;; Retained: a foreground wait error must clear the foreground PGID.
  (it "fg-clears-foreground-pgid-when-wait-fails"
    "FG does not leave stale foreground process-group state after wait errors."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :args '("10") :pgid 4321))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (set-foreground-calls nil)
           (nshell.application:*shell-pgid* 1000)
           (nshell.application:*foreground-job-pgid* nil)
           (nshell.infrastructure.acl::*foreground-pgid* 0))
      (with-temporary-functions
          (('nshell.infrastructure.acl:process-continue-group
            (lambda (pgid processes)
              (expect 4321 :to-equal pgid)
              (expect nil :to-be processes)))
           ('nshell.application::%wait-job-pgid
            (lambda (waited-job waited-job-id waited-monitor)
              (expect job :to-be waited-job)
              (expect job-id :to-equal waited-job-id)
              (expect monitor :to-be waited-monitor)
              (expect 4321 :to-equal nshell.application:*foreground-job-pgid*)
              (expect 4321 :to-equal nshell.infrastructure.acl::*foreground-pgid*)
              (error "wait failed")))
           ('nshell.infrastructure.acl:get-foreground-pgroup
            (lambda () 1000))
           ('nshell.infrastructure.acl:set-foreground-pgroup
            (lambda (pgid)
              (push pgid set-foreground-calls))))
        (handler-case
            (nshell.application:fg job-id monitor)
          (error (condition)
            (expect (search "wait failed" (princ-to-string condition)) :to-be-truthy)))
        (expect nshell.application:*foreground-job-pgid* :to-be-null)
        (expect 0 :to-equal nshell.infrastructure.acl::*foreground-pgid*)
        (expect '(1000 4321) :to-equal set-foreground-calls))))
  ;; Retained: a successful foreground wait must return terminal ownership to the shell.
  (it "fg-restores-shell-pgid-after-a-successful-wait"
    "FG returns the job and hands the terminal back to the shell once wait returns."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :args '("10") :pgid 4321))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (set-foreground-calls nil)
           (nshell.application:*shell-pgid* 1000)
           (nshell.application:*foreground-job-pgid* nil)
           (nshell.infrastructure.acl::*foreground-pgid* 0))
      (with-temporary-functions
          (('nshell.infrastructure.acl:process-continue-group
            (lambda (pgid processes)
              (expect 4321 :to-equal pgid)
              (expect nil :to-be processes)))
           ('nshell.application::%wait-job-pgid
            (lambda (waited-job waited-job-id waited-monitor)
              (expect job :to-be waited-job)
              (expect job-id :to-equal waited-job-id)
              (expect monitor :to-be waited-monitor)
              (expect 4321 :to-equal nshell.application:*foreground-job-pgid*)
              (expect 4321 :to-equal nshell.infrastructure.acl::*foreground-pgid*)
              waited-job))
           ('nshell.infrastructure.acl:get-foreground-pgroup
            (lambda () 1000))
           ('nshell.infrastructure.acl:set-foreground-pgroup
            (lambda (pgid)
              (push pgid set-foreground-calls))))
        (expect job :to-be
                (nshell.application:fg job-id monitor)))
      (expect nshell.application:*foreground-job-pgid* :to-be-null)
      (expect '(1000 4321) :to-equal set-foreground-calls)))

  ;; Retained: the fixed pipeline waits for each PID and reports the last stage.
  (it "wait-job-pgid-waits-for-known-pipeline-pids"
    "Foreground wait reaps every known pipeline PID and uses the last stage status."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "producer" :pgid 111 :pids '(111 222)))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (events '((222 :exited 7)
                     (111 :exited 0)))
           (waited-pids nil))
      (with-temporary-function
          ('nshell.application::%wait-job-pgid-event
           (lambda (pgid)
             (expect 111 :to-equal pgid)
             (let ((event (pop events)))
               (unless event
                 (error "unexpected extra wait"))
               (destructuring-bind (pid state status-code) event
                 (push pid waited-pids)
                 (nshell.application::%make-job-wait-event pid state status-code)))))
        (expect job :to-be (nshell.application::%wait-job-pgid job job-id monitor)))
      (expect events :to-be-null)
      (expect '(222 111) :to-equal (nreverse waited-pids))
      (expect :completed :to-be (nshell.domain.execution:job-state job))
      (expect 7 :to-equal (nshell.domain.execution:job-exit-code job))))

  ;; Retained: a stopped wait event preserves the job instead of completing it.
  (it "wait-job-pgid-stops-on-stopped-event"
    "Foreground wait preserves stopped jobs instead of completing a partially stopped pipeline."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :pgid 111 :pids '(111 222)))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (events '((111 :stopped nil)
                     (222 :exited 0))))
      (with-temporary-function
          ('nshell.application::%wait-job-pgid-event
           (lambda (pgid)
             (expect 111 :to-equal pgid)
             (let ((event (pop events)))
               (unless event
                 (error "unexpected extra wait"))
               (destructuring-bind (pid state status-code) event
                 (nshell.application::%make-job-wait-event pid state status-code)))))
        (expect job :to-be (nshell.application::%wait-job-pgid job job-id monitor)))
      (expect '((222 :exited 0)) :to-equal events)
      (expect :stopped :to-be (nshell.domain.execution:job-state job))
      (expect (nshell.domain.execution:job-exit-code job) :to-be-null)))

  ;; Retained: a no-child event completes the job after children were reaped.
  (it "wait-job-pgid-completes-after-child-reaped"
    "A no-child wait event completes a job whose children were already reaped."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "echo" :pgid 111 :pids '(111)))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job)))
      (with-temporary-function
          ('nshell.application::%wait-job-pgid-event
           (lambda (pgid)
             (expect 111 :to-equal pgid)
             (nshell.application::%make-job-wait-event nil :no-child nil)))
        (expect job :to-be
                (nshell.application::%wait-job-pgid job job-id monitor)))
      (expect :completed :to-be (nshell.domain.execution:job-state job))
      (expect 0 :to-equal (nshell.domain.execution:job-exit-code job))))

  ;; Retained: pipefail selects the first nonzero status in pipeline order.
  (it "wait-job-pgid-uses-first-nonzero-pipefail-status"
    "Pipefail returns the first nonzero status in pipeline order."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "producer" :pgid 111 :pids '(111 222)))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (events '((222 :exited 0)
                     (111 :exited 7))))
      (setf (nshell.domain.execution:job-pipefail-p job) t)
      (with-temporary-function
          ('nshell.application::%wait-job-pgid-event
           (lambda (pgid)
             (expect 111 :to-equal pgid)
             (let ((event (pop events)))
               (unless event
                 (error "unexpected extra wait"))
               (destructuring-bind (pid state status-code) event
                 (nshell.application::%make-job-wait-event
                  pid state status-code)))))
        (expect job :to-be
                (nshell.application::%wait-job-pgid job job-id monitor)))
      (expect events :to-be-null)
      (expect :completed :to-be (nshell.domain.execution:job-state job))
      (expect 7 :to-equal (nshell.domain.execution:job-exit-code job))))

  ;; Retained: wait-event constructor and accessors are internal API boundaries.
  (it "wait-job-event-shape-is-internal-boundary"
    "Foreground wait events are internal application values, not exported API."
    (dolist (name '("JOB-WAIT-EVENT" "%MAKE-JOB-WAIT-EVENT"
                    "JOB-WAIT-EVENT-PID" "JOB-WAIT-EVENT-STATE"
                    "JOB-WAIT-EVENT-STATUS-CODE"))
      (multiple-value-bind (_symbol status)
          (find-symbol name "NSHELL.APPLICATION")
        (declare (ignore _symbol))
        (expect (eq :external status) :to-be-falsy))))

  ;; Retained: shell PGIDs are excluded while a distinct foreground PGID is accepted.
  (it "foreground-signal-target-ignores-shell-process-group"
    "Foreground signal forwarding never targets the shell's own process group."
    (let ((nshell.infrastructure.acl::*shell-pgid* 1000))
      (let ((nshell.infrastructure.acl::*foreground-pgid* 0))
        (expect (nshell.infrastructure.acl::%foreground-process-group-target)
                :to-be-null))
      (let ((nshell.infrastructure.acl::*foreground-pgid* 1000))
        (expect (nshell.infrastructure.acl::%foreground-process-group-target)
                :to-be-null))
      (let ((nshell.infrastructure.acl::*foreground-pgid* 2000))
        (expect 2000 :to-equal
                (nshell.infrastructure.acl::%foreground-process-group-target)))))

  ;; Retained for the exact user-visible state labels.
  (it "status-label-maps-job-states-to-strings"
    "status-label returns the correct display label for each job state."
    (flet ((label (state)
             (let ((job (make-test-job 0 "x")))
               (nshell.domain.execution:job-state-transition job state)
               (nshell.application::%status-label job))))
      (expect "Running" :to-equal (label :running))
      (expect "Running" :to-equal (label :background))
      (expect "Stopped" :to-equal (label :stopped))
      (expect "Done" :to-equal (label :completed))
      (expect "Done" :to-equal (label :done))
      (expect "Created" :to-equal (label :created))))

  ;; Retained: the explicit invalid ID and display-field values are validation boundaries.
  (it "job-listing-construction-rejects-invalid-values"
    "Job listing validation rejects invalid identifiers and display fields."
    (expect (lambda ()
              (nshell.application::make-job-listing 0 "Running" "echo"))
            :to-throw 'error)
    (expect (lambda ()
              (nshell.application::make-job-listing -1 "Running" "echo"))
            :to-throw 'error)
    (expect (lambda ()
              (nshell.application::make-job-listing 1 nil "echo"))
            :to-throw 'error)
    (expect (lambda ()
              (nshell.application::make-job-listing 1 "Running" nil))
            :to-throw 'error))

  ;; Retained: BG must continue the registered process group and update job state.
  (it "bg-continues-the-whole-process-group"
    "BG resumes the process group through the shared continuation path."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :args '("10") :pgid 4321))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (registry (make-hash-table))
           (processes '(:first :second))
           (continue-calls nil))
      (setf (gethash job-id registry) processes)
      (with-temporary-function
          ('nshell.infrastructure.acl:process-continue-group
           (lambda (pgid observed-processes)
             (push (list pgid observed-processes) continue-calls)
             t))
        (expect job :to-be (nshell.application:bg job-id monitor registry)))
      (expect '((4321 (:first :second))) :to-equal continue-calls)
      (expect :background :to-be (nshell.domain.execution:job-state job))))
  ;; Retained: fixed signals exercise stopped-job resumption and cache synchronization.
  (it "signal-job-continues-stopped-jobs-and-refreshes-process-cache"
    "Termination signals resume stopped jobs and synchronize registered processes."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :pgid 4321))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (process-registry (make-hash-table :test #'eql))
           (processes '(:first :second))
           (calls nil)
           (continue-calls nil))
      (nshell.domain.job-control:background-job monitor job-id)
      (setf (gethash job-id process-registry) processes)
      (with-temporary-function
          ((quote nshell.infrastructure.acl:kill-process)
           (lambda (pid signal)
             (push (list pid signal) calls)
             0))
        (with-temporary-function
            ((quote nshell.infrastructure.acl:process-continue-group)
             (lambda (pgid registered-processes)
               (push (list pgid registered-processes) continue-calls)
               t))
          (expect job :to-be
                  (nshell.application::signal-job
                   job-id :sigstop monitor process-registry))
          (expect :stopped :to-be
                  (nshell.domain.execution:job-state job))
          (expect '((-4321 :sigstop)) :to-equal calls)
          (expect job :to-be
                  (nshell.application::signal-job
                   job-id :sigcont monitor process-registry))
          (expect :background :to-be
                  (nshell.domain.execution:job-state job))
          (expect '((-4321 :sigstop)) :to-equal calls)
          (expect '((4321 (:first :second))) :to-equal continue-calls)
          (dolist (termination-signal (list :sigterm :sigint :sighup))
            (nshell.domain.job-control:suspend-job monitor job-id nil)
            (setf calls nil
                  continue-calls nil)
            (expect job :to-be
                    (nshell.application::signal-job
                     job-id termination-signal monitor process-registry))
            (expect :background :to-be
                    (nshell.domain.execution:job-state job))
            (expect (list (list -4321 termination-signal)) :to-equal calls)
            (expect '((4321 (:first :second))) :to-equal continue-calls)))))
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :pgid 4321))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (process-registry (make-hash-table :test #'eql))
           (processes '(:first :second :finished))
           (continued nil)
           (signals nil))
      (nshell.domain.job-control:background-job monitor job-id)
      (nshell.domain.job-control:suspend-job monitor job-id nil)
      (setf (gethash job-id process-registry) processes)
      (with-temporary-function
          ((quote nshell.infrastructure.acl:kill-process)
           (lambda (pid signal)
             (push (list pid signal) signals)
             0))
        (with-temporary-function
            ((quote nshell.infrastructure.acl:process-continue-group)
             (lambda (pgid registered-processes)
               (push (list pgid registered-processes) continued)
               t))
          (expect job :to-be
                  (nshell.application::signal-job
                   job-id :sigterm monitor process-registry))
          (expect :background :to-be
                  (nshell.domain.execution:job-state job))
          (expect '((-4321 :sigterm)) :to-equal signals)
          (expect '((4321 (:first :second :finished))) :to-equal continued)))))

  ;; Retained for the exact unknown-state label.
  (it "status-label-falls-back-for-unknown-state"
    "Unexpected internal job states remain visible as an explicit unknown label."
    (let ((job (make-test-job 0 "x")))
      (nshell.domain.execution::%set-job-state job :future)
      (expect "Unknown" :to-equal (nshell.application::%status-label job))))

  ;; Retained: fixed -s, --signal, -l, --, numeric and bare-dash forms specify the grammar.
  (it "parses-kill-options-and-signal-aliases"
    "KILL accepts numeric, named, long, list, and end-of-options forms."
    (flet ((parsed (&rest args)
             (multiple-value-list
              (nshell.application::%parse-kill-arguments args))))
      (expect :sigint :to-equal (first (parsed "-s" "INT" "123")))
      (expect '("-s" "123") :to-equal (second (parsed "--" "-s" "123")))
      (expect :sigkill :to-equal (first (parsed "--signal=SIGKILL" "%1")))
      (expect '("-9") :to-equal (second (parsed "-9")))
      (expect '("-") :to-equal (second (parsed "-")))
      (expect (third (parsed "-l")) :to-be-truthy)))

  ;; Retained for exact diagnostics on malformed options.
  (it "rejects-invalid-kill-options"
    "KILL reports malformed option arguments without partially parsed targets."
    (flet ((message (&rest args)
             (let ((value (nth-value 3
                            (nshell.application::%parse-kill-arguments args))))
               (if (listp value) (first value) value))))
      (expect (format nil "kill: option requires an argument -- signal~%")
              :to-equal (message "-s"))
      (expect (format nil "kill: invalid signal~%") :to-equal (message "--signal=NOPE"))
      (expect (format nil "kill: invalid signal~%") :to-equal (message "-s" "NOPE"))
      (expect (format nil "kill: unknown option: -NOPE~%")
              :to-equal (message "-NOPE"))))

  ;; Retained: SIG-prefixed, numeric, and invalid designators cover distinct parser branches.
  (it "parses-signal-designators-case-insensitively"
    "Signal names accept an optional SIG prefix and preserve numeric signals."
    (expect :sigterm :to-equal
            (nshell.application::%parse-signal-designator "sigterm"))
    (expect 15 :to-equal
            (nshell.application::%parse-signal-designator "15"))
    (expect (nshell.application::%parse-signal-designator "not-a-signal")
            :to-be-null))

  (it "normalizes-integer-and-job-wait-designators"
    ;; Keep malformed text, zero, and current-job resolution as boundary cases.
    (expect (nshell.application::%parse-integer-designator "42x") :to-be-null)
    (expect (nshell.application::%parse-positive-integer "0") :to-be-null)
    (let ((monitor (nshell.domain.job-control:make-job-monitor)))
      (expect (nshell.application::%resolve-wait-job-id monitor nil) :to-be-null))
    ;; Decimal round trips replace two fixed positive-ID examples.
    (check-property (:trials 50)
        ((number (gen-in-range 1 1000000)))
      (let ((text (format nil "~d" number)))
        (and (eql number (nshell.application::%parse-integer-designator text))
             (eql number (nshell.application::%parse-positive-integer text))))))

  ;; Retained: fixed PID and job-spec targets select different signal destinations.
  (it "resolves-wait-and-kill-targets-through-the-same-job-monitor"
    "PID targets use tracked process metadata while job targets use monitor selectors."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :pgid 4321 :pids '(4321 4322)))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (signals nil))
      (expect job-id :to-be
               (nshell.application::%resolve-wait-job-id monitor "4322"))
      (expect job-id :to-be
               (nshell.application::%resolve-wait-job-id monitor
                                                          (format nil "%~d" job-id)))
      (expect (nshell.application::%resolve-wait-job-id monitor "9999")
              :to-be-null)
      (with-temporary-function
          ((quote nshell.infrastructure.acl:kill-process)
           (lambda (pid signal)
             (push (list pid signal) signals)
             0))
        (expect 0 :to-be
                (nshell.application::%kill-one-target monitor "4322" :sigterm))
        (expect t :to-be
                (nshell.application::%kill-one-target
                 monitor (format nil "%~d" job-id) :sigint)))
      (expect '((-4321 :sigint) (4322 :sigterm)) :to-equal signals)
      (expect (nshell.application::%kill-one-target monitor "not-a-target" :sigterm)
              :to-be-null)))

  ;; Retained for the exact displayed signal list.
  (it "renders-the-complete-kill-signal-list"
    "KILL -l exposes the stable signal names as one human-readable line."
    (expect (format nil "HUP INT QUIT ILL TRAP BUS FPE KILL USR1 SEGV USR2 PIPE ALRM TERM STOP TSTP CONT CHLD TTIN TTOU WINCH~%")
            :to-equal
            (nshell.application::%kill-list-output)))
  ;; Retained: stopped, no-child, interrupted, and unknown observations are finite variants.
  (it "classifies normalized wait observations without an OS wait"
    ;; Keep finite no-child, interruption, unknown and stop boundaries.
    (flet ((classify (state detail)
             (nshell.application::%job-wait-event-from-observation 321 state detail)))
      (let ((stopped (classify :stopped 19)))
        (expect :stopped :to-be (nshell.application::job-wait-event-state stopped))
        (expect nil :to-equal (nshell.application::job-wait-event-status-code stopped)))
      (dolist (case (quote ((:no-child :no-child nil)
                             (:interrupted :interrupted nil)
                             (:future :unknown 321))))
        (let ((event (classify (first case) nil)))
          (expect (second case) :to-be (nshell.application::job-wait-event-state event))
          (expect (third case) :to-equal (nshell.application::job-wait-event-pid event))
          (expect (nshell.application::job-wait-event-status-code event) :to-be-null))))
    ;; Generated details replace the fixed exit and signal values.
    (check-property (:trials 50)
        ((exit-code (gen-in-range 0 255)) (signal (gen-in-range 1 127)))
      (let ((exited (nshell.application::%job-wait-event-from-observation 321 :exited exit-code))
            (signaled (nshell.application::%job-wait-event-from-observation 321 :signaled signal)))
        (and (eq :exited (nshell.application::job-wait-event-state exited))
             (eql exit-code (nshell.application::job-wait-event-status-code exited))
             (eq :signaled (nshell.application::job-wait-event-state signaled))
             (let ((status (nshell.application::job-wait-event-status-code signaled)))
               (and (<= 128 status 255) (eql signal (logand status #x7f))))))))

  ;; Retained: interrupted and unknown events precede no-child in this fixed wait sequence.
  (it "continues foreground waiting across transient observations"
    "Interrupted and unknown wait observations do not complete a running job."
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep" :pgid 4321 :pids '(4321)))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (events '((321 :interrupted nil)
                     (321 :future nil)
                     (nil :no-child nil))))
      (with-temporary-function
          ('nshell.application::%wait-job-pgid-event
           (lambda (pgid)
             (expect 4321 :to-equal pgid)
             (destructuring-bind (pid state detail) (pop events)
               (nshell.application::%job-wait-event-from-observation
                pid state detail))))
        (expect job :to-be
                (nshell.application::%wait-job-pgid job job-id monitor)))
      (expect :completed :to-be (nshell.domain.execution:job-state job))
      (expect 0 :to-equal (nshell.domain.execution:job-exit-code job))))

  ;; Retained for nil, scalar, and list registry boundaries.
  (it "normalizes-registered-process-shapes"
    "The process registry accepts one process or a pipeline list at its boundary."
    (expect '(:process-a :process-b)
            :to-equal
            (nshell.application::%job-process-list '(:process-a :process-b)))
    (expect '(:process-a)
            :to-equal
            (nshell.application::%job-process-list :process-a))
    (expect nil
            :to-equal
            (nshell.application::%job-process-list nil)))

  (it "selects-pipefail-and-last-stage-exit-codes"
    ;; Unknown fixture shapes return zero so stage-grouping errors reach assertions.
    ;; Keep empty and nil stages as boundaries outside the generated pair.
    (let ((pipefail (make-test-job 0 "echo" :args (quote ("ok")))))
      (with-temporary-function
          ((quote nshell.infrastructure.acl:process-exit-status-code)
           (lambda (process)
             (if (and (consp process) (eq (first process) :status))
                 (second process)
                 0)))
        (setf (nshell.domain.execution:job-pipefail-p pipefail) t)
        (expect 3 :to-equal
                (nshell.application::%job-process-exit-code
                 pipefail (list nil (quote (:status 3)) (quote (:status 7)))))
        (progn
          (expect 0 :to-equal (nshell.application::%job-process-exit-code pipefail nil))
          ;; A trailing NIL must not replace the last real stage status.
          (setf (nshell.domain.execution:job-pipefail-p pipefail) nil)
          (expect 7 :to-equal
                  (nshell.application::%job-process-exit-code
                   pipefail (list (quote (:status 3)) (quote (:status 7)) nil))))))
    ;; Generated stage statuses replace the fixed last-stage example.
    (check-property (:trials 50)
        ((first-code (gen-in-range 0 255)) (last-code (gen-in-range 0 255)))
      (let ((job (make-test-job 0 "echo"))
            (processes (list (list :status first-code) (list :status last-code))))
        (with-temporary-function
            ((quote nshell.infrastructure.acl:process-exit-status-code)
             (lambda (process)
               (if (and (consp process) (eq (first process) :status))
                   (second process)
                   0)))
          (and (eql last-code (nshell.application::%job-process-exit-code job processes))
               (progn
                 (setf (nshell.domain.execution:job-pipefail-p job) t)
                 (eql (if (zerop first-code) last-code first-code)
                      (nshell.application::%job-process-exit-code job processes))))))))

  ;; Retained: waiting for a missing job returns two NIL values.
  (it "wait-for-job-reports-missing-job"
    "Waiting for an unknown job is a pure no-result operation."
    (let ((registry (make-hash-table))
          (monitor (nshell.domain.job-control:make-job-monitor)))
      (multiple-value-bind (job exit-code)
          (nshell.application:wait-for-job 99 registry monitor)
        (expect nil :to-be job)
        (expect nil :to-be exit-code))))

  ;; Retained: an already-completed job returns status 7 and clears its registry entry.
  (it "wait-for-job-reuses-completed-job"
    "A job completed by the reaper returns its stored exit code and is removed."
    (let* ((registry (make-hash-table))
           (monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "true"))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job)))
      (nshell.domain.job-control:complete-job monitor job-id 7)
      (setf (gethash job-id registry) :already-reaped)
      (multiple-value-bind (result exit-code)
          (nshell.application:wait-for-job job-id registry monitor)
        (expect job :to-be result)
        (expect 7 :to-equal exit-code)
        (expect nil :to-be (gethash job-id registry))))))

  ;; Retained: the stopped pipeline resumes its group and waits for both processes.
  (it "wait-for-job-resumes-the-whole-stopped-process-group"
    "WAIT resumes a stopped process group and synchronizes registered processes."
    (let* ((registry (make-hash-table))
           (monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "true" :pgid 4321))
           (job-id (nshell.domain.job-control:monitor-add-job monitor job))
           (processes (list '(:status 0) '(:status 4)))
           (continue-calls nil)
           (waited nil))
      (setf (gethash job-id registry) processes)
      (nshell.domain.job-control:suspend-job monitor job-id nil)
      (with-temporary-functions
          (('nshell.infrastructure.acl:process-continue-group
            (lambda (pgid observed-processes)
              (push (list pgid observed-processes) continue-calls)
              t))
           ('nshell.application::%wait-job-processes
            (lambda (observed-processes)
              (setf waited observed-processes)))
           ('nshell.infrastructure.acl:process-exit-status-code
            (lambda (process)
              (if (and (consp process) (eq (first process) :status))
                  (second process)
                  0))))
        (multiple-value-bind (result exit-code)
            (nshell.application:wait-for-job job-id registry monitor)
          (expect job :to-be result)
          (expect 4 :to-equal exit-code)))
      (expect '((4321 ((:status 0) (:status 4)))) :to-equal continue-calls)
      (expect processes :to-equal waited)
      (expect :completed :to-be (nshell.domain.execution:job-state job))
      (expect nil :to-be (gethash job-id registry))))

  (it "a terminal command or pipeline that stops says so"
    (let ((context (make-test-builtins-context)))
      (flet ((notice (function)
               (with-output-to-string (*error-output*)
                 (expect (+ 128 sb-unix:sigtstp) :to-equal
                         (nth-value 1 (funcall function))))))
        (unwind-protect
             (progn
               (expect (format nil "nshell: Job 1, '/bin/sh -c kill -STOP $$' has stopped~%")
                       :to-equal
                       (notice
                        (lambda ()
                          (nshell.application::%run-terminal-command
                           context "/bin/sh" '("-c" "kill -STOP $$")))))
               (expect (format nil "nshell: Job 2, '/bin/sh -c kill -STOP 0 | /bin/~c' has stopped~%"
                               (code-char #x2026))
                       :to-equal
                       (notice
                        (lambda ()
                          (nshell.application::%run-terminal-pipeline
                           context
                           (list (nshell.domain.parsing:make-command-node
                                  "/bin/sh" '("-c" "kill -STOP 0"))
                                 (nshell.domain.parsing:make-command-node
                                  "/bin/cat" nil))
                           nil)))))
          (maphash (lambda (id entry)
                     (declare (ignore id))
                     (nshell.infrastructure.acl:%abort-pipeline
                      (reverse (nshell.application::%job-process-list entry)) nil))
                   (nshell.application::shell-context-process-registry context))))))

  (it "fg names the job it resumes, and the job that stops again"
    (dolist (stops-p '(nil t))
      (let* ((monitor (nshell.domain.job-control:make-job-monitor))
             (job (make-test-job 0 "sleep" :args '("10") :pgid 4321))
             (job-id (nshell.domain.job-control:monitor-add-job monitor job))
             (output nil)
             (error-output nil)
             (nshell.application:*shell-pgid* 1000)
             (nshell.infrastructure.acl::*foreground-pgid* 0))
        (with-temporary-functions
            (('nshell.infrastructure.acl:process-continue-group
              (lambda (pgid processes)
                (declare (ignore pgid processes))
                t))
             ('nshell.application::%wait-job-pgid
              (lambda (waited-job waited-job-id waited-monitor)
                (if stops-p
                    (nshell.domain.job-control:suspend-job
                     waited-monitor waited-job-id nil)
                    (nshell.domain.job-control:complete-job
                     waited-monitor waited-job-id 0))
                waited-job))
             ('nshell.infrastructure.acl:get-foreground-pgroup
              (lambda () 1000))
             ('nshell.infrastructure.acl:set-foreground-pgroup
              (lambda (pgid) (declare (ignore pgid)) nil)))
          (setf error-output
                (with-output-to-string (*error-output*)
                  (setf output
                        (with-output-to-string (*standard-output*)
                          (nshell.application:fg job-id monitor))))))
        (expect "" :to-equal output)
        (expect (format nil "Send job ~d (sleep 10) to foreground~%~:[~;nshell: Job ~d,'sleep 10' has stopped~%~]"
                        job-id stops-p job-id)
                :to-equal error-output)))))
