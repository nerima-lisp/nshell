(in-package #:nshell/test)

(defun %process-test-sbcl-command-node (form)
  (nshell.domain.parsing:make-command-node
   (current-sbcl-executable)
   (%process-test-sbcl-argv form)))

(defun %process-test-sbcl-argv (form)
  (list "--noinform"
        "--non-interactive"
        "--disable-debugger"
        "--eval"
        form))

#+darwin
(sb-alien:define-alien-routine ("proc_pidinfo" %process-test-proc-pidinfo) sb-alien:int
  (pid sb-alien:int)
  (flavor sb-alien:int)
  (argument sb-alien:unsigned-long-long)
  (buffer (* sb-alien:unsigned-long-long))
  (size sb-alien:int))

#+darwin
(defun %process-test-cpu-time (pid)
  "User time of PID, from Darwin's 96-byte struct proc_taskinfo. System time is
not zero for a child that has never run."
  (sb-alien:with-alien ((info (array sb-alien:unsigned-long-long 12)))
    (assert (= 96 (%process-test-proc-pidinfo
                   pid 4 0 (sb-alien:cast info (* sb-alien:unsigned-long-long)) 96)))
    (sb-alien:deref info 2)))

(defun %check-orphaned-external-output-timeout (executor separate-stderr-p fd-output-p)
  (with-temporary-output-file (pid-file :prefix "nshell-external-orphan")
    (with-temporary-output-file (output-file :prefix "nshell-external-output")
      (let ((worker nil) (result nil) (failure nil) (join-reason nil)
            (cleanup-join-reason nil) (worker-alive-p nil) (child-alive-p nil)
            (child-kill-result nil) (error-output nil))
        (unwind-protect
             (progn
               (setf worker
                     (sb-thread:make-thread
                      (lambda ()
                        (handler-case
                            (with-open-file (file-output output-file :direction :output
                                                         :if-does-not-exist :create)
                              (let ((nshell.infrastructure.acl:*external-command-timeout* 1)
                                    (nshell.infrastructure.acl::*redirected-stderr*
                                      separate-stderr-p)
                                    (*standard-output*
                                      (if fd-output-p file-output
                                          (make-string-output-stream))))
                                (setf error-output
                                      (with-output-to-string (*error-output*)
                                        (setf result
                                              (funcall executor "/bin/sh"
                                                       (list "-c"
                                                             "sleep 30 & printf '%s' \"$!\" > \"$1\""
                                                             "nshell-test" pid-file)))))))
                          (error (condition) (setf failure condition))))))
               (multiple-value-bind (value reason)
                   (sb-thread:join-thread worker :timeout 5 :default nil)
                 (declare (ignore value))
                 (setf join-reason reason
                       worker-alive-p (sb-thread:thread-alive-p worker))))
          (let ((pid (ignore-errors
                       (parse-integer (host-kit:read-file-string pid-file)))))
            (when pid
              (setf child-alive-p (ignore-errors (sb-posix:kill pid 0) t)
                    child-kill-result (ignore-errors (sb-posix:kill pid sb-unix:sigkill)))))
          (when worker
            (multiple-value-bind (value reason)
                (sb-thread:join-thread worker :timeout 3 :default nil)
              (declare (ignore value))
              (setf cleanup-join-reason reason))))
        (unless (and nil (null failure) (null join-reason) (not worker-alive-p)
                     (null cleanup-join-reason)
                     (not (sb-thread:thread-alive-p worker))
                     (eq t child-alive-p) (eql 0 child-kill-result)
                     (eql 124 result) (search "timed out after" error-output))
          (format t "~&orphan-timeout: failure=~A join=~A worker-alive=~A ~
                     cleanup-join=~A worker-alive-after-cleanup=~A child-alive=~A ~
                     child-kill=~A result=~A stderr=~S~%"
                  (and failure (substitute #\Space #\Newline (princ-to-string failure)))
                  join-reason worker-alive-p cleanup-join-reason
                  (sb-thread:thread-alive-p worker) child-alive-p child-kill-result
                  result (and error-output (substitute #\Space #\Newline error-output))))
        (expect nil :to-equal failure)
        (expect nil :to-equal join-reason)
        (expect nil :to-equal worker-alive-p)
        (expect nil :to-equal cleanup-join-reason)
        (expect nil :to-equal (sb-thread:thread-alive-p worker))
        (expect t :to-equal child-alive-p)
        (expect 0 :to-equal child-kill-result)
        (expect 124 :to-equal result)
        (expect (search "timed out after" error-output) :to-be-truthy)))))

(defun %expect-substitution-released (expected interrupt-p expand)
  "Call EXPAND, which leaves its scope or signals an error after starting one
process substitution, and expect EXPECTED and nothing left of the substitution.
With INTERRUPT-P, Ctrl-C arrives right after the substitution starts."
  (let ((spawn (symbol-function 'nshell.infrastructure.acl:spawn-process-substitution))
        (resource nil) (processes nil) (fd nil))
    (unwind-protect
         (with-temporary-function
             ('nshell.infrastructure.acl:spawn-process-substitution
              (lambda (&rest arguments)
                (setf resource (apply spawn arguments)
                      processes (copy-list
                                 (nshell.infrastructure.acl::process-substitution-resource-processes
                                  resource))
                      fd (nshell.infrastructure.acl:process-substitution-resource-fd resource))
                (when interrupt-p
                  (nshell.infrastructure.acl:request-evaluation-interrupt))
                resource))
           (expect expected :to-equal
                   (nshell.infrastructure.acl:call-with-evaluation-scope
                    (lambda ()
                      (handler-case (progn (funcall expand) :returned)
                        (error () :error)))
                    (lambda (signal) (list :left signal))))
           (expect 1 :to-equal (length processes))
           (expect nil :to-be
                   (nshell.infrastructure.acl:process-substitution-resource-fd resource))
           (expect nil :to-be
                   (nshell.infrastructure.acl::process-substitution-resource-processes resource))
           (expect nil :to-be (some #'nshell.infrastructure.acl:process-alive-p processes))
           (expect sb-posix:ebadf :to-equal
                   (handler-case (sb-posix:fcntl fd sb-posix:f-getfd)
                     (sb-posix:syscall-error (condition)
                       (sb-posix:syscall-errno condition)))))
      (when resource
        (nshell.infrastructure.acl:close-process-substitution resource)))))

(describe "process-tests"
  (it "BUG-3 scalar background failures report once through reader and builtin eval CLI"
    (cl-weave:expect-assertions 26)
    (with-repl-test-state
      (dolist (input '("/nshell-bug-3-command-does-not-exist &"
                       "builtin eval '/nshell-bug-3-command-does-not-exist &'"))
        (dolist (json-p '(nil t))
          (let ((status nil) (stdout nil))
            (let ((stderr
                    (with-output-to-string (*error-output*)
                      (setf stdout
                            (with-output-to-string (*standard-output*)
                              (setf status
                                    (nshell::%run-parsed-invocation
                                     (nth-value 0
                                       (nshell::%parse-cli-arguments
                                        (append (when json-p '("--json"))
                                                (list "--command" input)))))))))))
              (expect 127 :to-equal status)
              (expect 0 :to-equal (hash-table-count nshell.presentation::*proc-registry*))
              (if json-p
                  (let ((envelope (json-kit:parse stdout)))
                    (expect nil :to-equal (machine-envelope-failures envelope))
                    (expect 127 :to-equal (json-at envelope "status"))
                    (expect "E_COMMAND_NOT_FOUND" :to-equal (json-at envelope "error" "code"))
                    (expect "" :to-equal (json-at envelope "stdout" "text"))
                    (expect 1 :to-equal (count #\Newline (json-at envelope "stderr" "text")))
                    (expect "" :to-equal stderr)
                    (expect 0 :to-equal (length (json-at envelope "state" "jobs"))))
                  (progn
                    (expect "" :to-equal stdout)
                    (expect 1 :to-equal (count #\Newline stderr))))))))))
  (it "BUG-3 failed process substitutions close every raw and duplicated descriptor"
    (cl-weave:expect-assertions 18)
    (dolist (direction '(:input :output))
      (let ((duplicate (symbol-function 'nshell.infrastructure.acl::%duplicate-process-substitution-fd))
            (make-pipes (symbol-function 'nshell.infrastructure.acl::%make-pipeline-pipes))
            (make-stream (symbol-function 'nshell.infrastructure.acl::%process-substitution-stream))
            (descriptors nil) (child-stream nil) (failure nil))
        (with-output-to-string (*error-output*)
          (with-temporary-functions
              (('nshell.infrastructure.acl::%duplicate-process-substitution-fd
                (lambda (fd)
                  (push fd descriptors)
                  (let ((copy (funcall duplicate fd))) (push copy descriptors) copy)))
               ('nshell.infrastructure.acl::%make-pipeline-pipes
                (lambda (count)
                  (let ((pipes (funcall make-pipes count)))
                    (dolist (pair pipes) (setf descriptors (append pair descriptors)))
                    pipes)))
               ('nshell.infrastructure.acl::%process-substitution-stream
                (lambda (fd stream-direction)
                  (setf child-stream (funcall make-stream fd stream-direction)))))
            (handler-case
                (nshell.infrastructure.acl:spawn-process-substitution
                 direction
                 (loop repeat 2 collect
                   (nshell.domain.parsing:make-command-node
                    "/nshell-bug-3-command-does-not-exist" nil)))
              (error (condition) (setf failure condition)))))
        (expect "process substitution command could not be started" :to-equal (princ-to-string failure))
        (expect 6 :to-equal (length descriptors))
        (expect nil :to-equal (open-stream-p child-stream))
        (dolist (fd descriptors)
          (expect sb-posix:ebadf :to-equal
                  (handler-case (sb-posix:fcntl fd sb-posix:f-getfd)
                    (sb-posix:syscall-error (condition) (sb-posix:syscall-errno condition))))))))
  (it "Ctrl-C in a later argument releases a process substitution"
    (%expect-substitution-released
     (list :left sb-unix:sigint) t
     (lambda ()
       (nshell.application::%expand-command-args-in-context
        (make-test-shell-context)
        (nshell.domain.parsing:make-command-node
         "cat" '("<(sleep 1000)" "$(true)"))))))
  (it "Ctrl-C in a later stage releases a process substitution"
    (%expect-substitution-released
     (list :left sb-unix:sigint) t
     (lambda ()
       (nshell.application::%expand-command-nodes-in-context
        (make-test-shell-context)
        (list (nshell.domain.parsing:make-command-node "cat" '("<(sleep 1000)"))
              (nshell.domain.parsing:make-command-node "echo" '("$(true)")))))))
  (it "an arithmetic error in a later argument releases a process substitution"
    (%expect-substitution-released
     :error nil
     (lambda ()
       (nshell.application::%expand-command-args-in-context
        (make-test-shell-context)
        (nshell.domain.parsing:make-command-node
         "cat" '("<(sleep 1000)" "$((1/0))"))))))
  (it "BUG-3 all missing outer stages abort a live process substitution"
    (cl-weave:expect-assertions 10)
    (let ((release (symbol-function 'nshell.application::%release-process-substitution-resources))
          (finish (symbol-function 'nshell.application::%finish-process-substitution-resources))
          (abort (symbol-function 'nshell.application::%abort-process-substitution-resources))
          (released 0) (finished 0) (aborted 0)
          (resource nil) (processes nil) (fd nil))
      (with-output-to-string (*error-output*)
        (unwind-protect
             (progn
               (setf resource
                     (nshell.infrastructure.acl:spawn-process-substitution
                      :output (list (nshell.domain.parsing:make-command-node "cat" nil)))
                     processes (copy-list (nshell.infrastructure.acl::process-substitution-resource-processes resource))
                     fd (nshell.infrastructure.acl:process-substitution-resource-fd resource))
               (expect 1 :to-equal (length processes))
               (with-temporary-functions
                   (('nshell.application::%release-process-substitution-resources
                     (lambda (resources) (incf released) (funcall release resources)))
                    ('nshell.application::%finish-process-substitution-resources
                     (lambda (resources) (incf finished) (funcall finish resources)))
                    ('nshell.application::%abort-process-substitution-resources
                     (lambda (resources) (incf aborted) (funcall abort resources))))
                 (multiple-value-bind (output status statuses)
                     (nshell.application::%execute-os-pipeline-with-process-substitutions
                      (loop repeat 2 collect
                        (nshell.domain.parsing:make-command-node
                         "/nshell-bug-3-command-does-not-exist" nil))
                      nil (list resource))
                   (declare (ignore output))
                   (expect 127 :to-equal status)
                   (expect '(127 127) :to-equal statuses)))
               (expect 0 :to-equal released)
               (expect 0 :to-equal finished)
               (expect 1 :to-equal aborted)
               (expect nil :to-equal (nshell.infrastructure.acl:process-substitution-resource-fd resource))
               (expect nil :to-equal (nshell.infrastructure.acl::process-substitution-resource-processes resource))
               (expect nil :to-equal (some #'nshell.infrastructure.acl:process-alive-p processes))
               (expect sb-posix:ebadf :to-equal
                       (handler-case (sb-posix:fcntl fd sb-posix:f-getfd)
                         (sb-posix:syscall-error (condition)
                           (sb-posix:syscall-errno condition)))))
          (when resource (nshell.infrastructure.acl:close-process-substitution resource))
          (nshell.infrastructure.acl:%abort-pipeline (reverse processes) nil)))))
  (it "BUG-3 async launch returns while a long-lived neighbor remains alive"
    (cl-weave:expect-assertions 30)
    (dolist (failed-index '(0 1))
      (let* ((spawn (symbol-function 'nshell.infrastructure.acl::%spawn-external-command))
             (wait (symbol-function 'nshell.infrastructure.acl:process-wait))
             (commands
               (loop for index below 2 collect
                 (nshell.domain.parsing:make-command-node
                  (if (= index failed-index) "/nshell-bug-3-command-does-not-exist" "/bin/sh")
                  (unless (= index failed-index) '("-c" "exec sleep 100")))))
             (diagnostics (make-string-output-stream))
             (output (make-string-output-stream))
             (report *error-output*)
             (started (sb-thread:make-semaphore))
             (barrier-start (sb-thread:make-semaphore))
             (barrier-end (sb-thread:make-semaphore))
             (worker-end (sb-thread:make-semaphore))
             (done (sb-thread:make-semaphore))
             (owned nil) (copiers nil) (cleanup-events nil) (processes nil) (stages nil)
             (worker nil) (watchdog nil) (worker-stage :setup) (cleanup-stage :setup)
             (failure nil) (join-reason nil) (callbacks 0))
        (labels ((snapshot ()
                   (format report "~&BUG-3 failed-index=~D worker-stage=~S cleanup-stage=~S worker-alive=~S children=~S copiers=~S~%"
                           failed-index worker-stage cleanup-stage
                           (and worker (sb-thread:thread-alive-p worker))
                           (mapcar (lambda (process)
                                     (list (nshell.infrastructure.acl:process-pid process)
                                           (ignore-errors
                                             (sb-posix:kill (nshell.infrastructure.acl:process-pid process) 0)
                                             :present)))
                                   owned)
                           (mapcar #'sb-thread:thread-alive-p copiers))
                   (finish-output report)))
          (setf watchdog
                (sb-thread:make-thread
                 (lambda ()
                   (unless (sb-thread:wait-on-semaphore done :timeout 2)
                     (snapshot)))))
          (unwind-protect
               (with-rebound-function
                   (nshell.infrastructure.acl::%spawn-external-command
                    (lambda (&rest arguments)
                      (setf worker-stage :spawn)
                      (multiple-value-bind (process transferred-p) (apply spawn arguments)
                        (when process
                          (push process owned)
                          (when (nshell.infrastructure.acl::native-process-p process)
                            (setf copiers
                                  (append (copy-list (nshell.infrastructure.acl::native-process-input-copier-threads process))
                                          (copy-list (nshell.infrastructure.acl::native-process-output-copier-threads process))
                                          copiers))))
                        (values process transferred-p))))
                 (with-rebound-function
                     (nshell.infrastructure.acl:process-wait
                      (lambda (process &optional check-for-stopped)
                        (when check-for-stopped
                          (setf worker-stage :barrier)
                          (sb-thread:signal-semaphore barrier-start))
                        (multiple-value-prog1 (funcall wait process check-for-stopped)
                          (when check-for-stopped
                            (setf worker-stage :barrier-finished)
                            (sb-thread:signal-semaphore barrier-end)))))
                   (setf worker
                         (sb-thread:make-thread
                          (lambda ()
                            (setf worker-stage :start)
                            (sb-thread:signal-semaphore started)
                            (unwind-protect
                                 (let ((*error-output* diagnostics) (*standard-output* output))
                                   (handler-case
                                       (multiple-value-setq (processes stages)
                                         (nshell.infrastructure.acl:spawn-pipeline-async
                                          commands :after-spawn (lambda () (incf callbacks))))
                                     (error (condition) (setf failure condition))))
                              (setf worker-stage :finished)
                              (sb-thread:signal-semaphore worker-end)))))
                   (setf cleanup-stage :first-join)
                   (multiple-value-bind (value reason)
                       (sb-thread:join-thread worker :timeout 2 :default nil)
                     (declare (ignore value))
                     (setf join-reason reason)
                     (when reason (snapshot)))
                   (expect nil :to-equal failure)
                   (expect nil :to-equal join-reason)
                   (expect 1 :to-equal (length processes))
                   (expect 2 :to-equal (length stages))
                   (expect '(127) :to-equal (remove-if-not #'integerp stages))
                   (expect t :to-equal (nshell.infrastructure.acl:process-alive-p (first processes)))
                   (expect 1 :to-equal callbacks)
                   (expect (sb-thread:try-semaphore started) :to-be-truthy)
                   (expect (sb-thread:try-semaphore barrier-start) :to-be-truthy)
                   (expect (sb-thread:try-semaphore barrier-end) :to-be-truthy)
                   (expect (sb-thread:try-semaphore worker-end) :to-be-truthy)))
            (setf cleanup-stage :worker-exit)
            (when (and worker (sb-thread:thread-alive-p worker))
              (sb-thread:terminate-thread worker))
            (when worker (sb-thread:join-thread worker))
            (setf cleanup-stage :child-exit)
            (let ((close-process (symbol-function 'nshell.infrastructure.acl:process-close))
                  (finish-copiers (symbol-function 'nshell.infrastructure.acl::%finish-native-process-copiers)))
              (with-rebound-function
                  (nshell.infrastructure.acl:process-wait
                   (lambda (process &optional check-for-stopped)
                     (setf cleanup-stage :process-wait)
                     (push :process-wait cleanup-events)
                     (multiple-value-prog1 (funcall wait process check-for-stopped)
                       (setf cleanup-stage :child-exit))))
                (with-rebound-function
                    (nshell.infrastructure.acl::%finish-native-process-copiers
                     (lambda (process)
                       (setf cleanup-stage :process-wait-copiers)
                       (push :process-wait-copiers cleanup-events)
                       (multiple-value-prog1 (funcall finish-copiers process)
                         (setf cleanup-stage :process-wait))))
                  (with-rebound-function
                      (nshell.infrastructure.acl:process-close
                       (lambda (process)
                         (setf cleanup-stage :process-close)
                         (push :process-close cleanup-events)
                         (funcall close-process process)))
                    (nshell.infrastructure.acl:%abort-pipeline (reverse owned) nil)))))
            (setf cleanup-stage :done)
            (sb-thread:signal-semaphore done)
            (when watchdog (sb-thread:join-thread watchdog))
            (close diagnostics)
            (close output))
          (expect nil :to-equal (sb-thread:thread-alive-p worker))
          (expect nil :to-equal (some #'nshell.infrastructure.acl:process-alive-p owned))
          (progn
            (expect nil :to-equal (some #'sb-thread:thread-alive-p copiers))
            (expect '(:process-close :process-wait-copiers :process-wait)
                    :to-equal cleanup-events))))))
  (it "BUG-3 all missing stages do not release after-spawn resources"
    (cl-weave:expect-assertions 6)
    (dolist (async-p '(nil t))
      (let ((called nil))
        (with-output-to-string (*error-output*)
          (multiple-value-bind (result stages)
              (funcall (if async-p
                           #'nshell.infrastructure.acl:spawn-pipeline-async
                           #'nshell.infrastructure.acl:spawn-pipeline)
                       (loop repeat 2 collect
                         (nshell.domain.parsing:make-command-node
                          "/nshell-bug-3-command-does-not-exist" nil))
                       :after-spawn (lambda () (setf called t)))
            (expect (if async-p nil 127) :to-equal result)
            (expect '(127 127) :to-equal stages)
            (expect nil :to-equal called))))))
  (it "BUG-3 missing scalar background commands return 127 without registering a job"
    (cl-weave:expect-assertions 6)
    (dolist (pipefail-p '(nil t))
      (let ((context (make-test-shell-context)) (status nil))
        (setf (nshell.application:shell-context-pipefail-p context) pipefail-p)
        (let ((diagnostics
                (with-output-to-string (*error-output*)
                  (setf status
                        (nth-value 1
                          (nshell.application::%spawn-background-command-in-context
                           context (nshell.domain.parsing:make-command-node
                                    "/nshell-bug-3-command-does-not-exist" nil)))))))
          (expect 127 :to-equal status)
          (expect 0 :to-equal
                  (hash-table-count (nshell.application::shell-context-process-registry context)))
          (expect 1 :to-equal (count #\Newline diagnostics))))))
  (it "BUG-3 preserves low-level timeout status with a missing pipeline stage"
    (cl-weave:expect-assertions 8)
    (dolist (pipefail-p '(nil t))
      (let ((nshell.infrastructure.acl:*external-command-timeout* 0.2)
            (status nil) (statuses nil))
        (with-output-to-string (*error-output*)
          (with-output-to-string (*standard-output*)
            (multiple-value-setq (status statuses)
              (nshell.infrastructure.acl:spawn-pipeline
               (list (nshell.domain.parsing:make-command-node "/nshell-bug-3-command-does-not-exist" nil)
                     (nshell.domain.parsing:make-command-node "/bin/sh" '("-c" "sleep 30")))
               :pipefail-p pipefail-p))))
        (expect 124 :to-equal status)
        (expect 2 :to-equal (length statuses))
        (expect 127 :to-equal (first statuses))
        (expect (member (second statuses)
                        (list (+ 128 sb-unix:sigterm) (+ 128 sb-unix:sigkill)))
                :to-be-truthy))))
  (it "BUG-3 keeps scalar background command registry entries compatible with wait"
    (cl-weave:expect-assertions 12)
    (dolist (pipefail-p '(nil t))
      (let* ((context (make-test-shell-context))
             (monitor (nshell.application:shell-context-job-monitor context))
             (registry (nshell.application::shell-context-process-registry context)))
        (setf (nshell.application:shell-context-pipefail-p context) pipefail-p)
        (expect 0 :to-equal
                (nth-value 1
                  (nshell.application::%spawn-background-command-in-context
                   context (nshell.domain.parsing:make-command-node "/bin/sh" '("-c" "exit 7")))))
        (let* ((job-id (first (loop for id being the hash-keys of registry collect id)))
               (process (gethash job-id registry)))
          (unwind-protect
               (progn
                 (expect 1 :to-equal (hash-table-count registry))
                 (expect (listp process) :to-be-null)
                 (multiple-value-bind (job code)
                     (nshell.application:wait-for-job job-id registry monitor)
                   (expect 7 :to-equal code)
                   (expect 7 :to-equal (nshell.domain.execution:job-exit-code job)))
                 (expect 0 :to-equal (hash-table-count registry)))
            (when process (nshell.infrastructure.acl:%abort-pipeline (list process) nil)))))))
  (it "BUG-3 pipefail keeps the first failure when another stage cannot start"
    (cl-weave:expect-assertions 4)
    (dolist (pipefail-p '(nil t))
      (let ((status nil) (statuses nil))
        (with-output-to-string (*error-output*)
          (multiple-value-setq (status statuses)
            (nshell.infrastructure.acl:spawn-pipeline
             (list (nshell.domain.parsing:make-command-node "/bin/sh" '("-c" "exit 3"))
                   (nshell.domain.parsing:make-command-node "/nshell-bug-3-command-does-not-exist" nil)
                   (nshell.domain.parsing:make-command-node "/bin/sh" '("-c" "exit 5")))
             :pipefail-p pipefail-p)))
        (expect '(3 127 5) :to-equal statuses)
        (expect (if pipefail-p 3 5) :to-equal status))))
  (it "BUG-3 reports pipeline command-not-found through batch and JSON CLI routes"
    (cl-weave:expect-assertions 88)
    (with-repl-test-state
      (dolist (failed-stages '((0) (1) (2) (0 1 2)))
        (dolist (pipefail-p '(nil t))
          (let* ((expected (loop for index below 3 collect (if (member index failed-stages) 127 0)))
                 (expected-status (if pipefail-p 127 (car (last expected))))
                 (input (format nil "set ~A pipefail; ~{~A~^ | ~}"
                                (if pipefail-p "-o" "+o")
                                (loop for code in expected collect
                                  (if (= code 127) "/nshell-bug-3-command-does-not-exist" "/bin/sh -c 'exit 0'")))))
            (dolist (json-p '(nil t))
              (let ((status nil) (stdout nil))
                (let* ((stderr
                         (with-output-to-string (*error-output*)
                           (setf stdout
                                 (with-output-to-string (*standard-output*)
                                   (setf status
                                         (nshell::%run-parsed-invocation
                                          (nth-value 0
                                            (nshell::%parse-cli-arguments
                                             (append (when json-p '("--json"))
                                                     (list "--command" input))))))))))
                       (envelope (when json-p (json-kit:parse stdout)))
                       (diagnostics (if json-p (json-at envelope "stderr" "text") stderr)))
                  (expect expected-status :to-equal status)
                  (expect
                   (if json-p
                       (with-output-to-string (out)
                         (dotimes (i (length failed-stages))
                           (format out "nshell: /nshell-bug-3-command-does-not-exist: command not found~%")))
                       (sort
                        (loop with name = "/nshell-bug-3-command-does-not-exist"
                              with cursor = 0
                              repeat (length failed-stages)
                              for start = (search name input :start2 cursor)
                              for end = (+ start (length name))
                              do (setf cursor end)
                              collect
                              (with-output-to-string (out)
                                (format out " ~a: command not found  E_COMMAND_NOT_FOUND~%" name)
                                (loop for row-start from 0 below (length input) by 78
                                      for row-end = (min (length input) (+ row-start 78))
                                      for left = (max start row-start)
                                      for right = (min end row-end)
                                      do (format out "  ~a~%" (subseq input row-start row-end))
                                         (when (< left right)
                                           (format out "  ~a~a~%"
                                                   (make-string (- left row-start)
                                                                :initial-element #\Space)
                                                   (make-string (- right left)
                                                                :initial-element #\^))))))
                        (function string<)))
                   :to-equal
                   (if json-p
                       diagnostics
                       (sort (remove "" (uiop:split-string diagnostics :separator (string #\✗))
                                     :test (function string=))
                             (function string<))))
                  (progn
                    (expect (search "Malformed pipeline" diagnostics) :to-be-null)
                    (unless json-p
                      (expect (length failed-stages) :to-equal
                              (count #\✗ diagnostics))))
                  (when json-p
                    (expect nil :to-equal (machine-envelope-failures envelope))
                    (expect expected-status :to-equal (json-at envelope "status"))
                    (expect (if (zerop expected-status) nil "E_COMMAND_NOT_FOUND")
                            :to-equal (json-at envelope "error" "code"))
                    (expect "" :to-equal stderr))))))))))
  (it "BUG-3 preserves asynchronous stage positions after command-not-found"
    (cl-weave:expect-assertions 16)
    (dolist (failed-stages '((0) (1) (2) (0 1 2)))
      (let* ((expected (loop for index below 3 collect (if (member index failed-stages) 127 0)))
             (commands (loop for code in expected collect
                         (nshell.domain.parsing:make-command-node
                          (if (= code 127) "/nshell-bug-3-command-does-not-exist" "/bin/sh")
                          (unless (= code 127) '("-c" "exit 0")))))
             (processes nil) (stage-results nil))
        (let ((diagnostics
                (with-output-to-string (*error-output*)
                  (unwind-protect
                       (progn
                         (multiple-value-setq (processes stage-results)
                           (nshell.infrastructure.acl:spawn-pipeline-async commands))
                         (expect (- 3 (length failed-stages)) :to-equal (length processes))
                         (expect 3 :to-equal (length stage-results))
                         (dolist (process processes) (nshell.infrastructure.acl:process-wait process))
                         (expect expected :to-equal
                                 (mapcar (lambda (stage)
                                           (if (integerp stage) stage
                                               (nshell.infrastructure.acl:process-exit-status-code stage)))
                                         stage-results)))
                    (nshell.infrastructure.acl:%abort-pipeline (reverse processes) nil)))))
          (expect (length failed-stages) :to-equal (count #\Newline diagnostics))))))
  (it "BUG-3 preserves interactive pipeline statuses after command-not-found"
    (cl-weave:expect-assertions 24)
    (dolist (failed-stages '((0) (1) (2) (0 1 2)))
      (dolist (pipefail-p '(nil t))
        (let* ((context (make-test-shell-context))
               (expected (loop for index below 3 collect (if (member index failed-stages) 127 0)))
               (commands (loop for code in expected collect
                           (nshell.domain.parsing:make-command-node
                            (if (= code 127) "/nshell-bug-3-command-does-not-exist" "/bin/sh")
                            (unless (= code 127) '("-c" "exit 0")))))
               (status nil) (statuses nil))
          (setf (nshell.application:shell-context-pipefail-p context) pipefail-p)
          (let ((diagnostics
                  (with-output-to-string (*error-output*)
                    (multiple-value-bind (output code codes)
                        (nshell.application::%run-terminal-pipeline context commands nil)
                      (declare (ignore output))
                      (setf status code statuses codes)))))
            (expect expected :to-equal statuses)
            (expect (if pipefail-p 127 (car (last expected))) :to-equal status)
            (expect (length failed-stages) :to-equal (count #\Newline diagnostics)))))))
  (it "registers a stopped pipeline as one job and can continue afterward"
    (let* ((context (make-test-shell-context))
           (monitor (nshell.application:shell-context-job-monitor context))
           (registry (nshell.application::shell-context-process-registry context))
           (commands (list (nshell.domain.parsing:make-command-node "/bin/sh" '("-c" "kill -STOP 0; sleep 30"))
                           (nshell.domain.parsing:make-command-node "/bin/cat" nil))))
      (unwind-protect
           (progn
             (expect (+ 128 sb-unix:sigtstp) :to-equal
                     (nth-value 1 (nshell.application::%run-terminal-pipeline context commands nil)))
             (let* ((listings (nshell.application:jobs monitor))
                    (output (apply #'concatenate 'string (mapcar #'nshell.application:format-job-listing listings)))
                    (job-id (first (loop for id being the hash-keys of registry collect id))))
               (expect 1 :to-equal (length listings))
               (expect "Stopped" :to-equal (nshell.application:job-listing-status (first listings)))
               (expect (search " | /bin/cat" (nshell.application:job-listing-command (first listings))) :to-be-truthy)
               (expect 1 :to-equal (count-if (lambda (line) (search "Stopped" line)) (uiop:split-string output :separator '(#\Newline))))
               (expect 1 :to-equal (hash-table-count registry))
               (expect 2 :to-equal (length (gethash job-id registry)))
               (nshell.application::signal-job job-id :sigterm monitor registry)
               (nshell.application:wait-for-job job-id registry monitor)
               (expect nil :to-equal (nshell.application:jobs monitor))
               (expect 0 :to-equal (hash-table-count registry)))
             (expect 0 :to-equal
                     (nth-value 1 (nshell.application::%run-terminal-pipeline
                                   context (list (nshell.domain.parsing:make-command-node "/bin/sh" '("-c" "exit 0"))) nil))))
        (maphash (lambda (id processes)
                   (declare (ignore id))
                   (nshell.infrastructure.acl:%abort-pipeline (reverse processes) nil))
                 registry))))
  (it "BUG-3 preserves background completion statuses after command-not-found"
    (cl-weave:expect-assertions 50)
    (dolist (failed-stages '((0) (1) (2) (0 1 2)))
      (dolist (pipefail-p '(nil t))
        (let* ((context (make-test-shell-context))
               (expected (loop for index below 3 collect (if (member index failed-stages) 127 0)))
               (commands (loop for code in expected collect
                           (nshell.domain.parsing:make-command-node
                            (if (= code 127) "/nshell-bug-3-command-does-not-exist" "/bin/sh")
                            (unless (= code 127) '("-c" "exit 0")))))
               (monitor (nshell.application:shell-context-job-monitor context))
               (registry (nshell.application::shell-context-process-registry context))
               (processes nil))
          (setf (nshell.application:shell-context-pipefail-p context) pipefail-p)
          (let ((diagnostics
                  (with-output-to-string (*error-output*)
                    (unwind-protect
                         (let ((status
                                 (nth-value 1
                                   (nshell.application::%spawn-background-pipeline-in-context
                                    context (nshell.domain.parsing:make-pipeline-node commands)))))
                           (expect (if (= 3 (length failed-stages)) 127 0) :to-equal status)
                           (if (= 3 (length failed-stages))
                               (progn (expect 0 :to-equal (hash-table-count registry))
                                      (expect nil :to-equal (nshell.application:jobs monitor)))
                               (let* ((job-id (first (loop for id being the hash-keys of registry collect id)))
                                      (entry (gethash job-id registry)))
                                 (setf processes (remove-if #'integerp entry))
                                 (expect 1 :to-equal (hash-table-count registry))
                                 (expect 3 :to-equal (length entry))
                                 (multiple-value-bind (job code)
                                     (nshell.application:wait-for-job job-id registry monitor)
                                   (expect (if pipefail-p 127 (car (last expected))) :to-equal code)
                                   (expect code :to-equal (nshell.domain.execution:job-exit-code job)))
                                 (expect 0 :to-equal (hash-table-count registry)))))
                      (nshell.infrastructure.acl:%abort-pipeline (reverse processes) nil)))))
            (expect (length failed-stages) :to-equal (count #\Newline diagnostics)))))))

  (it "BUG-3 preserves synchronous stage statuses after command-not-found"
    (cl-weave:expect-assertions 24)
    (dolist (failed-stages (quote ((0) (1) (2) (0 1 2))))
      (dolist (pipefail-p (quote (nil t)))
        (let* ((expected (loop for index below 3 collect (if (member index failed-stages) 127 0)))
               (commands (loop for code in expected collect
                           (nshell.domain.parsing:make-command-node
                            (if (= code 127) "/nshell-bug-3-command-does-not-exist" "/bin/sh")
                            (unless (= code 127) '("-c" "exit 0")))))
               (status nil)
               (statuses nil)
               (diagnostics
                 (with-output-to-string (*error-output*)
                   (with-output-to-string (*standard-output*)
                     (multiple-value-setq (status statuses)
                       (nshell.infrastructure.acl:spawn-pipeline commands :pipefail-p pipefail-p))))))
          (expect expected :to-equal statuses)
          (expect (if pipefail-p 127 (car (last expected))) :to-equal status)
          (expect (length failed-stages) :to-equal (count #\Newline diagnostics))))))
  (it "spawn-terminal-command-stops-before-running-user-code"
    (with-temporary-output-file (target :prefix "nshell-terminal-barrier")
      (let ((process nil))
        (unwind-protect
             (progn
               (setf process
                     (nshell.infrastructure.acl:%spawn-terminal-command
                      "/bin/sh"
                      (list "-c" "printf started > \"$1\"" "nshell-test" target)))
               (expect :stopped :to-equal (nshell.infrastructure.acl:process-status process))
               (expect (nshell.infrastructure.acl:process-pid process) :to-equal
                       (sb-posix:getpgid (nshell.infrastructure.acl:process-pid process)))
               (expect (probe-file target) :to-be-null)
               (nshell.infrastructure.acl:process-continue process)
               (nshell.infrastructure.acl:process-wait process)
               (expect 0 :to-equal
                       (nshell.infrastructure.acl:process-exit-status-code process))
               (expect "started" :to-equal (host-kit:read-file-string target)))
          (nshell.infrastructure.acl::%terminate-process process)
          (when process (nshell.infrastructure.acl:process-close process))))))

  #+darwin
  (it "spawn-terminal-command-holds-a-child-that-has-not-run"
    ;; A child that has run at all stopped itself, and XNU can lose the SIGCONT
    ;; that follows such a stop.
    (let ((process nil))
      (unwind-protect
           (progn
             (setf process
                   (nshell.infrastructure.acl:%spawn-terminal-command
                    "/bin/sh" (list "-c" "exit 0")))
             (expect 0 :to-equal
                     (%process-test-cpu-time
                      (nshell.infrastructure.acl:process-pid process)))
             (nshell.infrastructure.acl:process-continue process)
             (nshell.infrastructure.acl:process-wait process)
             (expect 0 :to-equal
                     (nshell.infrastructure.acl:process-exit-status-code process)))
        (nshell.infrastructure.acl::%terminate-process process)
        (when process (nshell.infrastructure.acl:process-close process)))))

  (it "spawn-pipeline-timeout-covers-orphaned-output-writer"
    (with-temporary-output-file (pid-file :prefix "nshell-pipeline-orphan")
      (let ((worker nil) (result nil) (failure nil) (joined nil))
        (unwind-protect
             (progn
               (setf worker
                     (sb-thread:make-thread
                      (lambda ()
                        (handler-case
                            (let ((nshell.infrastructure.acl:*external-command-timeout* 0.2))
                              (capture-standard-output
                                (setf result
                                      (nshell.infrastructure.acl:spawn-pipeline
                                       (list (nshell.domain.parsing:make-command-node
                                              "true" nil)
                                             (nshell.domain.parsing:make-command-node
                                              "/bin/sh"
                                              (list "-c" "sleep 30 & printf '%s' \"$!\" > \"$1\""
                                                    "nshell-test" pid-file)))))))
                          (error (condition) (setf failure condition))))))
               (setf joined (sb-thread:join-thread worker :timeout 3 :default :deadline))
               (expect nil :to-equal failure)
               (expect (eq :deadline joined) :to-be-null)
               (expect 124 :to-equal result))
          (let ((pid (ignore-errors
                       (parse-integer (host-kit:read-file-string pid-file)))))
            (when pid (ignore-errors (sb-posix:kill pid sb-unix:sigkill))))
          (when worker
            (sb-thread:join-thread worker :timeout 3 :default nil))))))

  (it "spawn-pipeline-captures-stderr-duplicated-before-stdout-file"
    (with-temporary-output-file (target :prefix "nshell-pipeline-stderr-snapshot")
      (let ((status nil))
        (expect "ERR" :to-equal
                (capture-standard-output
                  (setf status
                        (nshell.infrastructure.acl:spawn-pipeline
                         (list (nshell.domain.parsing:make-command-node
                                "/bin/sh" '("-c" "printf OUT; printf ERR >&2")))
                         :redirects (list (list (cons :2>&1 nil) (cons :> target)))))))
        (expect 0 :to-equal status)
        (expect "OUT" :to-equal (host-kit:read-file-string target)))))

  (it "spawn-pipeline-reaped-leader-still-terminates-descendants"
    (let ((processes nil) (child-pid nil))
      (unwind-protect
           (progn
             (setf processes
                   (nshell.infrastructure.acl:spawn-pipeline-async
                    (list (nshell.domain.parsing:make-command-node "true" nil)
                          (nshell.domain.parsing:make-command-node
                           "/bin/sh"
                           '("-c" "sleep 30 & printf '%s\\n' \"$!\"; wait")))
                    :default-output :stream))
             (expect 2 :to-equal (length processes))
             (setf child-pid
                   (parse-integer (read-line (nshell.infrastructure.acl:process-output (second processes)))))
             (nshell.infrastructure.acl:process-wait (first processes))
             (expect :exited :to-equal (nshell.infrastructure.acl:process-status (first processes)))
             (expect (ignore-errors (sb-posix:getpgid
                                     (nshell.infrastructure.acl:process-pid (first processes))))
                     :to-be-null)
             (nshell.infrastructure.acl::%terminate-pipeline-processes (reverse processes))
             (loop repeat 100
                   while (ignore-errors (sb-posix:kill child-pid 0) t)
                   do (sleep 0.01))
             (expect (ignore-errors (sb-posix:kill child-pid 0) t) :to-be-null))
        (when child-pid (ignore-errors (sb-posix:kill child-pid sb-unix:sigkill)))
        (nshell.infrastructure.acl::%abort-pipeline (reverse processes) nil))))

  (it "spawn-pipeline-redirect-dup-snapshots-earlier-output"
    (dolist (combined-p '(nil t))
      (with-temporary-output-file (first-target :prefix "nshell-pipeline-snapshot-first")
        (with-temporary-output-file (last-target :prefix "nshell-pipeline-snapshot-last")
          (expect 0 :to-equal
                  (nshell.infrastructure.acl:spawn-pipeline
                   (list (nshell.domain.parsing:make-command-node
                          "/bin/sh" '("-c" "printf OUT; printf ERR >&2")))
                   :redirects
                   (list (append (list (cons (if combined-p :&> :>) first-target))
                                 (unless combined-p (list (cons :2>&1 nil)))
                                 (list (cons :> last-target))))))
          (expect "ERR" :to-equal (host-kit:read-file-string first-target))
          (expect "OUT" :to-equal (host-kit:read-file-string last-target))))))

  (it "spawn-pipeline-closes-streams-after-command-resolution-error"
    (with-temporary-output-file (target :prefix "nshell-pipeline-resolution-error")
      (let ((open-output
              (symbol-function 'nshell.infrastructure.acl::%open-pipeline-output-redirect))
            (opened nil))
        (with-rebound-function
            (nshell.infrastructure.acl::%open-pipeline-output-redirect
             (lambda (&rest arguments)
               (multiple-value-bind (stream streams) (apply open-output arguments)
                 (push stream opened)
                 (values stream streams))))
          (with-rebound-function
              (nshell.infrastructure.acl::%resolve-external-command
               (lambda (&rest arguments)
                 (declare (ignore arguments))
                 (error "injected command resolution failure")))
            (expect 127 :to-equal
                    (nshell.infrastructure.acl:spawn-pipeline
                     (list (nshell.domain.parsing:make-command-node "true" nil))
                     :redirects (list (list (cons :> target))))))
          (expect 1 :to-equal (length opened))
          (unwind-protect
               (expect nil :to-equal (open-stream-p (first opened)))
            (close (first opened)))))))

  (it "spawn-pipeline-internal-fd-wrapper-survives-empty-shell-path"
    (let ((nshell.infrastructure.acl::*exported-environment* '("PATH="))
          (status nil))
      (expect "fd3" :to-equal
              (capture-standard-output
                (setf status
                      (nshell.infrastructure.acl:spawn-pipeline
                       (list (nshell.domain.parsing:make-command-node
                              "/bin/sh" '("-c" "printf fd3 >&3")))
                       :redirects
                       (list (list (cons :fd-dup
                                         (nshell.domain.parsing:make-redirect-fd-dup-target
                                          3 1))))))))
      (expect 0 :to-equal status)))

  (it "spawn-pipeline-closes-redirect-stream-after-later-open-fails"
    (with-temporary-output-file (target :prefix "nshell-pipeline-partial-redirect")
      (let ((open-output
              (symbol-function 'nshell.infrastructure.acl::%open-pipeline-output-redirect))
            (opened nil))
        (with-rebound-function
            (nshell.infrastructure.acl::%open-pipeline-output-redirect
             (lambda (&rest arguments)
               (when opened (error "injected second redirect failure"))
               (multiple-value-bind (stream streams) (apply open-output arguments)
                 (push stream opened)
                 (values stream streams))))
          (expect 127 :to-equal
                  (nshell.infrastructure.acl:spawn-pipeline
                   (list (nshell.domain.parsing:make-command-node "true" nil))
                   :redirects (list (list (cons :> target) (cons :2> target)))))
          (expect 1 :to-equal (length opened))
          (expect nil :to-equal (open-stream-p (first opened)))))))

  (it "spawn-pipeline-cleans-real-partial-launch-and-pipe-descriptors"
    (cl-weave:expect-assertions 20)
    (dolist (async-p '(nil t))
      (let ((spawn (symbol-function 'nshell.infrastructure.acl::%run-pipeline-command))
            (make-pipes (symbol-function 'nshell.infrastructure.acl::%make-pipeline-pipes))
            (processes nil)
            (descriptors nil))
        (unwind-protect
             (with-rebound-function
                 (nshell.infrastructure.acl::%make-pipeline-pipes
                  (lambda (count)
                    (let ((pipes (funcall make-pipes count)))
                      (setf descriptors (loop for pair in pipes append (copy-list pair)))
                      pipes)))
               (with-rebound-function
                   (nshell.infrastructure.acl::%run-pipeline-command
                    (lambda (&rest arguments)
                      (when processes (error "injected second-stage failure"))
                      (let ((process (apply spawn arguments)))
                        (push process processes)
                        process)))
                 (multiple-value-bind (result stage-results)
                     (funcall (if async-p
                                  #'nshell.infrastructure.acl:spawn-pipeline-async
                                  #'nshell.infrastructure.acl:spawn-pipeline)
                              (loop repeat 3 collect
                                (nshell.domain.parsing:make-command-node "true" nil)))
                   (if async-p
                       (progn
                         (expect 1 :to-equal (length result))
                         (dolist (process result) (nshell.infrastructure.acl:process-wait process))
                         (expect '(0 127 127) :to-equal
                                 (mapcar (lambda (stage)
                                           (if (integerp stage) stage
                                               (nshell.infrastructure.acl:process-exit-status-code stage)))
                                         stage-results)))
                       (progn
                         (expect 127 :to-equal result)
                         (expect '(0 127 127) :to-equal stage-results)))))
               (expect 1 :to-equal (length processes))
               (expect :exited :to-equal (nshell.infrastructure.acl:process-status (first processes)))
               (expect 0 :to-equal (nshell.infrastructure.acl:process-exit-status-code (first processes)))
               (expect 4 :to-equal (length descriptors))
               (dolist (fd descriptors)
                 (expect sb-posix:ebadf :to-equal
                         (handler-case (sb-posix:fcntl fd sb-posix:f-getfd)
                           (sb-posix:syscall-error (err)
                             (sb-posix:syscall-errno err))))))
          (nshell.infrastructure.acl:%abort-pipeline (reverse processes) nil)))))

  (it "spawn-pipeline-cleans-stages-on-callback-nonlocal-exit"
    (let ((spawn (symbol-function 'nshell.infrastructure.acl::%run-pipeline-command))
          (processes nil))
      (with-rebound-function
          (nshell.infrastructure.acl::%run-pipeline-command
           (lambda (&rest arguments)
             (let ((process (apply spawn arguments)))
               (push process processes)
               process)))
        (expect :escaped :to-equal
                (catch 'pipeline-escape
                  (nshell.infrastructure.acl:spawn-pipeline
                   (loop repeat 2 collect
                     (nshell.domain.parsing:make-command-node "true" nil))
                   :after-spawn (lambda () (throw 'pipeline-escape :escaped)))))
        (expect 2 :to-equal (length processes))
        (expect t :to-equal
                (every (lambda (process)
                         (eq :signaled (nshell.infrastructure.acl:process-status process))) processes)))))

  (it "spawn-pipeline-internal-helper-survives-shell-path-change"
    (let ((nshell.infrastructure.acl::*exported-environment* '("PATH=/bin:/usr/bin"))
          (status nil))
      (expect (format nil "helper-path~%") :to-equal
              (capture-standard-output
                (setf status
                      (nshell.infrastructure.acl:spawn-pipeline
                       (list (%process-test-sbcl-command-node
                              "(write-line \"helper-path\")")
                             (%process-test-sbcl-command-node
                              "(write-line (read-line))"))))))
      (expect 0 :to-equal status)))

  (it "spawn-pipeline-holds-all-stages-in-one-group-before-release"
  (dolist (async-p '(nil t))
    (let ((spawn (symbol-function 'nshell.infrastructure.acl::%run-pipeline-command))
          (processes nil)
          (observed nil))
      (with-rebound-function
          (nshell.infrastructure.acl::%run-pipeline-command
           (lambda (&rest arguments)
             (let ((process (apply spawn arguments)))
               (when process (push process processes))
               process)))
        (let ((result
                (funcall (if async-p
                             #'nshell.infrastructure.acl:spawn-pipeline-async
                             #'nshell.infrastructure.acl:spawn-pipeline)
                         (loop repeat 3 collect
                           (nshell.domain.parsing:make-command-node "true" nil))
                         :after-spawn
                         (lambda ()
                           (setf observed
                                 (mapcar (lambda (process)
                                           (list
                                            (nshell.infrastructure.acl:process-status process)
                                            (sb-posix:getpgid
                                             (nshell.infrastructure.acl:process-pid process))))
                                         processes))))))
          (when async-p
            (dolist (process result)
              (nshell.infrastructure.acl:process-wait process)))
          (expect 3 :to-equal (length processes))
          (expect (make-list
                   3
                   :initial-element
                   (list :stopped
                         (nshell.infrastructure.acl:process-pid (car (last processes)))))
                  :to-equal observed)
          (expect '(0 0 0) :to-equal
                  (mapcar #'nshell.infrastructure.acl:process-exit-status-code
                          processes)))))))

  (it "spawn-pipeline-aborts-real-stages-when-after-spawn-fails"
    (cl-weave:expect-assertions 12)
    (dolist (async-p '(nil t))
      (let ((spawn (symbol-function 'nshell.infrastructure.acl::%run-pipeline-command))
            (failure (make-condition 'simple-error :format-control "injected launch failure"))
            (processes nil)
            (outputs nil))
        (with-rebound-function
            (nshell.infrastructure.acl::%run-pipeline-command
             (lambda (&rest arguments)
               (let ((process (apply spawn arguments)))
                 (when process (push process processes))
                 (when (nshell.infrastructure.acl:process-output process)
                   (push (nshell.infrastructure.acl:process-output process) outputs))
                 process)))
          (let ((result
                  (handler-case
                      (funcall (if async-p
                                   #'nshell.infrastructure.acl:spawn-pipeline-async
                                   #'nshell.infrastructure.acl:spawn-pipeline)
                               (loop repeat 2 collect
                                 (nshell.domain.parsing:make-command-node "true" nil))
                               :default-output :stream
                               :after-spawn (lambda () (error failure)))
                    (error (condition) condition))))
            (expect failure :to-be result)
            (expect 2 :to-equal (length processes))
            (expect nil :to-equal (some (function nshell.infrastructure.acl:process-alive-p) processes))
            (expect 1 :to-equal (length outputs))
            (expect nil :to-equal (some #'open-stream-p outputs))
            (expect t :to-equal
                    (every (lambda (process)
                             (eq :signaled (nshell.infrastructure.acl:process-status process)))
                           processes)))))))

  (it "foreground-external-command-timeout-uses-default-for-noninteractive-output"
    "With *EXTERNAL-COMMAND-TIMEOUT* left at its production default,
%FOREGROUND-EXTERNAL-COMMAND-TIMEOUT applies the configured finite timeout
when *STANDARD-OUTPUT* is not an interactive terminal."
    (let ((*standard-output* (make-string-output-stream)))
      (expect (nshell.infrastructure.acl::%foreground-external-command-timeout)
              :to-be nshell.infrastructure.acl:*external-command-timeout*)))

  (it "foreground-process-group-macro-runs-body-without-a-pgid"
    "The foreground-group wrapper preserves execution when no group is available."
    (let ((ran nil))
      (nshell.infrastructure.acl::%with-foreground-process-group-if (nil)
        (setf ran t))
      (expect t :to-equal ran)))

  (it "run-external-exec-echo"
  "Exec-mode external command preserves direct standard output and returns exit 0."
  (let* ((exit nil)
         (output
           (capture-standard-output
             (setf exit
                   (nshell.infrastructure.acl:run-external-exec
                    "echo" '("hello"))))))
    (expect 0 :to-equal exit)
    (expect (format nil "hello~%") :to-equal output)))
  (it "run-external-exec-times-out-and-returns"
    "Exec-mode external commands use the shared noninteractive timeout policy."
    (let* ((nshell.infrastructure.acl:*external-command-timeout* 0.2)
           (exit nil)
           (error-output
             (with-output-to-string (*error-output*)
               (let ((*standard-output* (make-string-output-stream)))
                 (setf exit
                       (nshell.infrastructure.acl:run-external-exec
                        (current-sbcl-executable)
                        (%process-test-sbcl-argv "(sleep 5)")))))))
      (expect 124 :to-equal exit)
      (expect (search "timed out after" error-output) :to-be-truthy)))
  (it "run-external-echo"
    "External echo command executes and returns exit 0"
    (let ((exit (nshell.infrastructure.acl:run-external "echo" '("hello"))))
      (expect 0 :to-equal exit)))

  (it "run-external-large-output-streams-before-wait"
    "Synchronous execution drains stdout before waiting for process exit."
    (let* ((size 131072)
           (form (format nil
                         "(write-string (make-string ~d :initial-element #\\x))"
                         size))
           (exit nil)
           (output
             (capture-standard-output
               (setf exit
                     (nshell.infrastructure.acl:run-external
                      (current-sbcl-executable)
                      (%process-test-sbcl-argv form))))))
      (expect 0 :to-equal exit)
      (expect size :to-equal (length output))
      (let ((bad-index (position-if-not (lambda (char) (char= #\x char)) output)))
        (expect bad-index :to-be-null)
        (when bad-index
          (fail "unexpected character at ~d: ~s" bad-index (char output bad-index))))))

  (it "run-external-merges-stderr-into-stdout-once"
    (let ((exit nil) (output nil)
          (nshell.infrastructure.acl::*redirected-stderr* nil))
      (let ((error-output
              (with-output-to-string (*error-output*)
                (setf output
                      (capture-standard-output
                        (setf exit
                              (nshell.infrastructure.acl:run-external
                               "/bin/sh" '("-c" "printf OUT; printf ERR >&2"))))))))
        (expect 0 :to-equal exit)
        (expect "OUTERR" :to-equal output)
        (expect "" :to-equal error-output))))

  (it "run-external-capture-echo"
    "External command capture returns stdout and exit code."
    (expect (list (format nil "hello~%") 0)
            :to-equal
            (multiple-value-list
             (nshell.infrastructure.acl:run-external-capture
              "echo" '("hello")))))
  (it "run-external-capture-bounds-output-while-draining"
    "Captured stdout is bounded while the process output keeps draining."
    (let* ((size 131072)
           (limit 16)
           (form (format nil
                         "(write-string (make-string ~d :initial-element #\\x))"
                         size)))
      (multiple-value-bind (output exit truncated-p)
          (nshell.infrastructure.acl:run-external-capture
           (current-sbcl-executable)
           (%process-test-sbcl-argv form)
           :max-output-chars limit)
        (expect 0 :to-equal exit)
        (expect (make-string limit :initial-element #\x) :to-equal output)
        (expect t :to-equal truncated-p))))

  (it "run-external-times-out-and-returns"
    "Synchronous execution should time out while reading output or waiting."
    ;; *STANDARD-OUTPUT* is bound to a string stream, and that binding is load
    ;; bearing rather than merely tidy. %FOREGROUND-EXTERNAL-COMMAND-TIMEOUT
    ;; applies *EXTERNAL-COMMAND-TIMEOUT* only when stdout is NOT an
    ;; interactive terminal, so redirecting stdout is what puts this call on
    ;; the timeout-bearing path in the first place -- the same path a user gets
    ;; from `cmd > file`. SBCL reports its standard streams as interactive even
    ;; when the process is running with them attached to a pipe, so without
    ;; this binding the timeout is skipped and the child runs to completion.
    (let* ((nshell.infrastructure.acl:*external-command-timeout* 0.2)
           (exit nil)
           (error-output
             (with-output-to-string (*error-output*)
               (let ((*standard-output* (make-string-output-stream)))
                 (setf exit
                       (nshell.infrastructure.acl:run-external
                        (current-sbcl-executable)
                        (list "--noinform"
                              "--non-interactive"
                              "--disable-debugger"
                              "--eval"
                              "(sleep 5)")))))))
      (expect 124 :to-equal exit)
      (expect (search "timed out after" error-output) :to-be-truthy)))

  (it "run-external-timeout-covers-orphaned-output-writer"
    (%check-orphaned-external-output-timeout
     #'nshell.infrastructure.acl:run-external nil nil))

  (it "process-output-timeout-callback-runs-after-copier-cleanup"
    (let* ((proc (sb-ext:run-program "/bin/sh" '("-c" "exit 0")
                                    :input nil :output nil :error nil :wait nil))
           (semaphore (sb-thread:make-semaphore))
           (copier (sb-thread:make-thread
                    (lambda () (sb-thread:wait-on-semaphore semaphore :timeout 3))))
           (success-called-p nil) (timeout-calls 0) (callback-copier-alive-p t))
      (unwind-protect
           (multiple-value-bind (status timed-out-p)
               (nshell.infrastructure.acl:%wait-process-with-copiers
                proc (list copier) 0.2
                (lambda () (setf success-called-p t) (values 0 nil))
                (lambda ()
                  (incf timeout-calls)
                  (setf callback-copier-alive-p (sb-thread:thread-alive-p copier))
                  (values 124 t)))
             (expect 124 :to-equal status)
             (expect t :to-equal timed-out-p)
             (expect nil :to-equal success-called-p)
             (expect 1 :to-equal timeout-calls)
             (expect nil :to-equal callback-copier-alive-p)
             (expect nil :to-equal (sb-thread:thread-alive-p copier)))
        (sb-thread:signal-semaphore semaphore)
        (ignore-errors (sb-thread:join-thread copier :timeout 3))
        (nshell.infrastructure.acl::%terminate-process proc)
        (nshell.infrastructure.acl:process-close proc))))

  (it "run-external-timeout-covers-orphaned-non-fd-stderr"
    (%check-orphaned-external-output-timeout
     #'nshell.infrastructure.acl:run-external t nil))

  (it "run-external-exec-timeout-covers-orphaned-non-fd-stderr"
    (%check-orphaned-external-output-timeout
     #'nshell.infrastructure.acl:run-external-exec t t))

  (it "run-external-exec-large-stdout-and-stderr-are-drained"
    (let* ((size 131072)
           (exit nil) (output nil)
           (error-output
             (with-output-to-string (*error-output*)
               (setf output
                     (capture-standard-output
                       (setf exit
                             (nshell.infrastructure.acl:run-external-exec
                              (current-sbcl-executable)
                              (%process-test-sbcl-argv
                               (format nil
                                       "(progn (write-string (make-string ~d :initial-element #\\x)) (write-string (make-string ~d :initial-element #\\y) *error-output*))"
                                       size size)))))))))
      (expect 0 :to-equal exit)
      (expect (make-string size :initial-element #\x) :to-equal output)
      (expect (make-string size :initial-element #\y) :to-equal error-output)))
  (it "run-external-exec-timeout-preserves-large-stdout-and-stderr"
    (let* ((size 131072)
           (nshell.infrastructure.acl:*external-command-timeout* 2.0)
           (exit nil)
           (output nil)
           (error-output
             (with-output-to-string (*error-output*)
               (setf output
                     (capture-standard-output
                       (setf exit
                             (nshell.infrastructure.acl:run-external-exec
                              (current-sbcl-executable)
                              (%process-test-sbcl-argv
                               (format nil
                                       "(progn (write-string (make-string ~d :initial-element #\\x)) (write-string (make-string ~d :initial-element #\\y) *error-output*) (finish-output) (finish-output *error-output*) (sleep 5))"
                                       size size)))))))))
      (expect 124 :to-equal exit)
      (expect (make-string size :initial-element #\x) :to-equal output)
      (expect (make-string size :initial-element #\y)
              :to-equal (subseq error-output 0 size))
      (expect (search "timed out after" (subseq error-output size))
              :to-be-truthy)))

  (it "run-external-timeout-terminates-descendant-processes"
    "Timeout cleanup should kill descendants that inherited stdout."
    #+unix
    (with-temporary-output-file (pid-file :prefix "nshell-timeout-child")
      (let ((nshell.infrastructure.acl:*external-command-timeout* 0.3)
            (child-pid nil)
            (exit nil)
            (started-at (get-internal-real-time)))
        (unwind-protect
             (progn
               (with-output-to-string (*error-output*)
                 (let ((*standard-output* (make-string-output-stream)))
                   (setf exit
                         (nshell.infrastructure.acl:run-external
                          "/bin/sh"
                          (list "-c"
                                "trap \"\" TERM; sleep 30 & echo $! > \"$1\"; wait"
                                "sh"
                                (namestring pid-file))))))
               (setf child-pid
                     (parse-integer
                      (string-trim '(#\Space #\Tab #\Newline #\Return)
                                   (host-kit:read-file-string pid-file))))
               (loop repeat 100
                     while (ignore-errors (sb-posix:kill child-pid 0) t)
                     do (sleep 0.01))
               (expect 124 :to-equal exit)
               (expect (/ (- (get-internal-real-time) started-at)
                          internal-time-units-per-second)
                       :to-be-less-than 2.0)
               (expect (ignore-errors (sb-posix:kill child-pid 0) t)
                       :to-be-null))
          (when (and child-pid
                     (ignore-errors (sb-posix:kill child-pid 0) t))
            (ignore-errors (sb-posix:kill child-pid sb-unix:sigkill))))))
    #-unix
    (pass "Process-group cleanup is Unix-specific."))

  (it "run-external-capture-times-out-and-returns"
    "Captured synchronous execution should return a timeout message and exit 124."
    (let ((nshell.infrastructure.acl:*external-command-timeout* 0.2))
      (multiple-value-bind (output exit)
          (nshell.infrastructure.acl:run-external-capture
           (current-sbcl-executable)
           (%process-test-sbcl-argv "(sleep 5)"))
        (expect 124 :to-equal exit)
        (expect (search "timed out after" output) :to-be-truthy))))

  (it "run-external-capture-signal-exit-status"
    "External command capture normalizes signaled processes to 128+signal."
    (multiple-value-bind (output exit)
        (nshell.infrastructure.acl:run-external-capture
         "sh"
         '("-c" "kill -TERM $$"))
      (expect 143 :to-equal exit)
      (expect "" :to-equal output)))

  (it "run-external-nonexistent"
    "Nonexistent command returns error exit code"
    (let ((exit (nshell.infrastructure.acl:run-external "nonexistent_cmd_xyz" '())))
      (expect (= 0 exit) :to-be-falsy)))

  (it "run-external-capture-nonexistent"
    "Nonexistent command capture reports a diagnostic on stderr and an error exit code."
    (let ((stderr (make-string-output-stream)))
      (let ((*error-output* stderr))
        (multiple-value-bind (output exit)
            (nshell.infrastructure.acl:run-external-capture "nonexistent_cmd_xyz" nil)
          (expect 127 :to-equal exit)
          (expect "" :to-equal output)
          (expect (format nil "nshell: nonexistent_cmd_xyz: command not found~%")
                  :to-equal
                  (get-output-stream-string stderr))))))

  (it "spawn-async-inherits-output-when-unredirected"
    "Unredirected background processes should not leave an unread output pipe."
    (let ((proc (nshell.infrastructure.acl:spawn-async
                 "true"
                 nil)))
      (expect (null proc) :to-be-falsy)
      (when proc
        (unwind-protect
             (progn
               (nshell.infrastructure.acl:process-wait proc)
               (expect (nshell.infrastructure.acl:process-output proc) :to-be-null)
               (expect 0 :to-equal
                       (nshell.infrastructure.acl:process-exit-status-code proc)))
          (when (nshell.infrastructure.acl:process-alive-p proc)
            (ignore-errors
              (nshell.infrastructure.acl:kill-process
               (nshell.infrastructure.acl:process-pid proc) :sigterm)))))))

  (it "spawn-async-here-document-redirects-standard-input"
    "Asynchronous process spawning should route a here-document to stdin."
    (let ((proc (nshell.infrastructure.acl:spawn-async
                     (current-sbcl-executable)
                     (%process-test-sbcl-argv
                      "(sb-ext:exit :code (if (string= (read-line) \"inline-doc\") 0 7))")
                     :redirects
                     (list (cons :<<-
                                 (format nil "inline-doc~%"))))))
        (expect proc :to-be-truthy)
        (when proc
          (unwind-protect
               (progn
                 (nshell.infrastructure.acl:process-wait proc)
                 (expect 0 :to-equal
                         (nshell.infrastructure.acl:process-exit-status-code proc)))
            (nshell.infrastructure.acl:process-close proc)))))
  (it "spawn-async-tolerates-child-closing-stdin-early"
    "A child can close its input pipe before exiting."
    (let ((proc
            (nshell.infrastructure.acl:spawn-async
             "/bin/sh"
             '("-c" "exec 0<&-; sleep 1")
             :redirects
             (list (cons :<<-
                         (make-string (* 1024 1024) :initial-element #\a))))))
      (expect proc :to-be-truthy)
      (when proc
        (unwind-protect
             (progn
               (nshell.infrastructure.acl:process-wait proc)
               (expect 0 :to-equal
                       (nshell.infrastructure.acl:process-exit-status-code proc)))
          (nshell.infrastructure.acl:process-close proc)))))

  (it "spawn-pipeline-pipes-stdout-only-by-default"
    "Pipeline stages pipe stdout only unless stderr is explicitly merged."
    (let* ((writer (%process-test-sbcl-command-node
                    "(progn (write-string \"OUT\") (write-string \"ERR\" *error-output*))"))
           (counter (%process-test-sbcl-command-node
                     "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
           (exit nil)
           (output (capture-standard-output
                     (setf exit
                           (nshell.infrastructure.acl:spawn-pipeline
                            (list writer counter))))))
      (expect 0 :to-equal exit)
      (expect (format nil "3~%") :to-equal output)))

  (it "spawn-pipeline-pipes-stderr-when-explicitly-merged"
    "An explicit 2>&1 redirect merges stderr into the downstream pipeline input."
    (let* ((writer (%process-test-sbcl-command-node
                    "(progn (write-string \"OUT\") (write-string \"ERR\" *error-output*))"))
           (counter (%process-test-sbcl-command-node
                     "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
           (exit nil)
           (output (capture-standard-output
                     (setf exit
                            (nshell.infrastructure.acl:spawn-pipeline
                            (list writer counter)
                            :redirects (list (list (cons :2>&1 nil)) nil))))))
      (expect 0 :to-equal exit)
      (expect (format nil "6~%") :to-equal output)))

  (it "spawn-pipeline-routes-stdout-to-stderr-with-dynamic-fd-dup"
    "A dynamic 1>&2 redirect should leave downstream stdout empty and route both writes to stderr."
    (let* ((writer (%process-test-sbcl-command-node
                    "(progn (write-string \"OUT\") (write-string \"ERR\" *error-output*))"))
           (counter (%process-test-sbcl-command-node
                     "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
           (exit nil)
           (error-output nil)
           (output
             (capture-standard-output
               (setf error-output
                     (with-output-to-string (*error-output*)
                       (setf exit
                             (nshell.infrastructure.acl:spawn-pipeline
                              (list writer counter)
                              :redirects
                              (list
                               (list
                                (cons
                                 :fd-dup
                                 (nshell.domain.parsing:make-redirect-fd-dup-target
                                  1
                                  2)))
                               nil))))))))
      (expect 0 :to-equal exit)
      (expect (format nil "0~%") :to-equal output)
      (expect (search "OUT" error-output) :to-be-truthy)
      (expect (search "ERR" error-output) :to-be-truthy)
      (expect (search "OUT" output) :to-be-falsy)
      (expect (search "ERR" output) :to-be-falsy)))

  (it "spawn-pipeline-here-document-redirects-standard-input"
    "Pipeline stages should receive a here-document on standard input."
    (let* ((reader (%process-test-sbcl-command-node
                    "(write-line (read-line))"))
           (exit nil)
           (output (capture-standard-output
                     (setf exit
                           (nshell.infrastructure.acl:spawn-pipeline
                            (list reader)
                            :redirects
                            (list (list (cons :<<-
                                              (format nil "inline-doc~%")))))))))
      (expect 0 :to-equal exit)
      (expect (format nil "inline-doc~%") :to-equal output)))

  (it "spawn-pipeline-times-out-with-intermediate-stage-still-running"
    "Timeout stops a live intermediate stage and returns the timeout status."
    (let* ((nshell.infrastructure.acl:*external-command-timeout* 2.0)
           (source (nshell.domain.parsing:make-command-node
                    "/bin/sh" (list "-c" "printf source")))
           (blocked (nshell.domain.parsing:make-command-node
                     "/bin/sh" (list "-c" "sleep 5")))
           (sink (nshell.domain.parsing:make-command-node
                  "/bin/sh" (list "-c" "printf tail; sleep 5")))
           (output-stream (make-string-output-stream))
           (status nil)
           (error-output
             (with-output-to-string (*error-output*)
               (let ((*standard-output* output-stream))
                 (setf status
                       (nshell.infrastructure.acl:spawn-pipeline
                        (list source blocked sink))))))
           (output (get-output-stream-string output-stream)))
      (expect 124 :to-equal status)
      (expect "tail" :to-equal output)
      (expect (search "pipeline timed out" error-output) :to-be-truthy)))

  (it "spawn-pipeline-redirect-dup-before-stdout-redirect-keeps-stderr-on-pipe"
    "2>&1 before a stdout redirect keeps stderr connected to the original pipeline stdout."
    (with-temporary-output-file (target :prefix "nshell-pipeline-dup-before-out")
      (let* ((writer (%process-test-sbcl-command-node
                      "(progn (write-string \"OUT\") (finish-output) (write-string \"ERR\" *error-output*) (finish-output *error-output*))"))
             (counter (%process-test-sbcl-command-node
                       "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
             (exit nil)
             (output (capture-standard-output
                       (setf exit
                             (nshell.infrastructure.acl:spawn-pipeline
                              (list writer counter)
                              :redirects (list (list (cons :2>&1 nil)
                                                     (cons :> target))
                                               nil))))))
        (expect 0 :to-equal exit)
        (expect (format nil "3~%") :to-equal output)
        (expect "OUT" :to-equal (host-kit:read-file-string target)))))

  (it "spawn-pipeline-stdout-redirect-before-dup-merges-stderr-into-file"
    "A stdout redirect before 2>&1 merges stderr into the redirected stdout file."
    (with-temporary-output-file (target :prefix "nshell-pipeline-out-before-dup")
      (let* ((writer (%process-test-sbcl-command-node
                      "(progn (write-string \"OUT\") (finish-output) (write-string \"ERR\" *error-output*) (finish-output *error-output*))"))
             (counter (%process-test-sbcl-command-node
                       "(let ((count 0)) (loop for ch = (read-char *standard-input* nil nil) while ch do (incf count)) (format t \"~d~%\" count))"))
             (exit nil)
             (output (capture-standard-output
                       (setf exit
                             (nshell.infrastructure.acl:spawn-pipeline
                              (list writer counter)
                              :redirects (list (list (cons :> target)
                                                     (cons :2>&1 nil))
                                               nil))))))
        (expect 0 :to-equal exit)
        (expect (format nil "0~%") :to-equal output)
        (expect "OUTERR" :to-equal (host-kit:read-file-string target)))))

  (it "spawn-pipeline-preserves-arbitrary-fd-dup-order"
    "A child wrapper keeps fd 3 on the original stdout when stdout is redirected later."
    (with-temporary-output-file (target :prefix "nshell-pipeline-arbitrary-fd-dup")
      (let* ((writer
               (nshell.domain.parsing:make-command-node
                "sh"
                (list "-c" "printf out; printf fd3 >&3")))
             (exit nil)
             (output
               (capture-standard-output
                 (setf exit
                       (nshell.infrastructure.acl:spawn-pipeline
                        (list writer)
                        :redirects
                        (list
                         (list
                          (cons :fd-dup
                                (nshell.domain.parsing:make-redirect-fd-dup-target
                                 3
                                 1))
                          (cons :> target))))))))
        (expect 0 :to-equal exit)
        (expect "fd3" :to-equal output)
        (expect "out" :to-equal (host-kit:read-file-string target)))))

  (it "spawn-pipeline-duplicates-arbitrary-input-fd"
    "A child wrapper duplicates stdin onto an arbitrary input descriptor."
    (let* ((reader
             (nshell.domain.parsing:make-command-node
              "sh"
              (list "-c"
                    "IFS= read -r value <&3; printf '%s' \"$value\"")))
           (exit nil)
           (output nil))
      (setf output
            (capture-standard-output
              (setf exit
                    (nshell.infrastructure.acl:spawn-pipeline
                     (list reader)
                     :redirects
                     (list
                      (list
                       (cons :<<< "from-fd")
                       (cons :fd-dup
                             (nshell.domain.parsing:make-redirect-fd-dup-target
                              3
                              0
                              :input))))))))
      (expect 0 :to-equal exit)
      (expect "from-fd" :to-equal output)))

  (it "spawn-pipeline-closes-arbitrary-fd"
    "A child wrapper can close an arbitrary descriptor before command execution."
    (let* ((writer
             (nshell.domain.parsing:make-command-node
              "sh"
              (list "-c" "printf blocked >&3")))
           (exit nil)
           (output nil))
      (setf output
            (capture-standard-output
              (setf exit
                    (nshell.infrastructure.acl:spawn-pipeline
                     (list writer)
                     :redirects
                     (list
                      (list
                       (cons :fd-dup
                             (nshell.domain.parsing:make-redirect-fd-dup-target
                              3
                              :close))
                       (cons :2> "/dev/null")))))))
      (expect (and exit (not (zerop exit))) :to-be-truthy)
      (expect "" :to-equal output)))

  (it "spawn-pipeline-supports-pipefail"
    "pipefail returns the first non-zero source-stage status while the default returns the last stage status."
    (let* ((failed (%process-test-sbcl-command-node "(sb-ext:exit :code 7)"))
           (succeeded (%process-test-sbcl-command-node "(sb-ext:exit :code 0)"))
           (pipefail-status
             (nshell.infrastructure.acl:spawn-pipeline
              (list failed succeeded)
              :pipefail-p t))
           (last-stage-status
             (nshell.infrastructure.acl:spawn-pipeline
              (list failed succeeded))))
      (expect 7 :to-equal pipefail-status)
      (expect 0 :to-equal last-stage-status)))
  (it "spawn-pipeline-skips-start-barrier-for-single-command"
    "A noninteractive single-stage pipeline runs the resolved command directly."
    (let* ((command
             (%process-test-sbcl-command-node
              "(write-string \"direct-start\")"))
           (output nil)
           (status nil))
      (setf output
            (capture-standard-output
              (setf status
                    (nshell.infrastructure.acl:spawn-pipeline
                     (list command)
                     :skip-start-barrier-p t))))
      (expect 0 :to-equal status)
      (expect "direct-start" :to-equal output)))

  (it "BUG-3 closes failed-stage input so a downstream reader reaches EOF"
    (cl-weave:expect-assertions 3)
    (let ((status nil) (statuses nil))
      (with-output-to-string (*error-output*)
        (expect "after-eof" :to-equal
                (capture-standard-output
                  (multiple-value-setq (status statuses)
                    (nshell.infrastructure.acl:spawn-pipeline
                     (list (nshell.domain.parsing:make-command-node
                            "/nshell-bug-3-command-does-not-exist" nil)
                           (nshell.domain.parsing:make-command-node
                            "/bin/sh" '("-c" "cat; printf after-eof"))))))))
      (expect 0 :to-equal status)
      (expect '(127 0) :to-equal statuses)))

  (it "BUG-3 closes failed-stage output so an upstream writer receives SIGPIPE"
    (cl-weave:expect-assertions 4)
    (let ((status nil) (statuses nil))
      (with-output-to-string (*error-output*)
        (with-output-to-string (*standard-output*)
          (multiple-value-setq (status statuses)
            (nshell.infrastructure.acl:spawn-pipeline
             (list (nshell.domain.parsing:make-command-node
                    "/bin/sh" '("-c" "while :; do printf x; done"))
                   (nshell.domain.parsing:make-command-node
                    "/nshell-bug-3-command-does-not-exist" nil))))))
      (expect 127 :to-equal status)
      (expect 2 :to-equal (length statuses))
      (expect 127 :to-equal (second statuses))
      (expect (not (zerop (first statuses))) :to-be-truthy)))

  (it "spawn-process-substitution-preserves-fd-for-consumer"
    "An input process substitution exposes a live inherited fd path to a consumer."
    (let* ((producer (%process-test-sbcl-command-node
                      "(write-string \"input-ok\")"))
           (resource (nshell.infrastructure.acl:spawn-process-substitution
                      :input
                      (list producer)))
           (path (nshell.infrastructure.acl:process-substitution-resource-path
                  resource))
           (output nil)
           (exit nil))
      (unwind-protect
           (progn
             (expect (or (search "/dev/fd/" path)
                         (search "/proc/self/fd/" path))
                     :to-be-truthy)
             (setf output
                   (capture-standard-output
                     (setf exit
                           (nshell.infrastructure.acl:spawn-pipeline
                            (list (nshell.domain.parsing:make-command-node
                                   "cat"
                                   (list path)))
                            :preserve-fds
                            (list
                             (nshell.infrastructure.acl:process-substitution-resource-fd
                              resource))))))
             (expect 0 :to-equal exit)
             (expect "input-ok" :to-equal output)
             (expect 0 :to-equal
                     (nshell.infrastructure.acl:wait-process-substitution
                      resource)))
        (nshell.infrastructure.acl:close-process-substitution resource)))))

  (it "spawn-output-process-substitution-preserves-fd-for-producer"
    "An output process substitution exposes a live inherited fd path to a producer."
    (with-temporary-output-file (output-path :prefix "nshell-process-substitution-output")
      (let* ((consumer (%process-test-sbcl-command-node
                        "(write-line (read-line))"))
             (resource (nshell.infrastructure.acl:spawn-process-substitution
                        :output
                        (list consumer)
                        :redirects
                        (list (list (cons :> output-path)))))
             (path (nshell.infrastructure.acl:process-substitution-resource-path
                    resource))
             (producer (%process-test-sbcl-command-node
                        (format nil
                                "(with-open-file (out ~S :direction :output :if-exists :overwrite) (write-string \"output-ok\" out))"
                                path)))
             (exit nil))
        (unwind-protect
             (progn
               (expect (or (search "/dev/fd/" path)
                           (search "/proc/self/fd/" path))
                       :to-be-truthy)
               (setf exit
                     (nshell.infrastructure.acl:spawn-pipeline
                      (list producer)
                      :preserve-fds
                      (list
                       (nshell.infrastructure.acl:process-substitution-resource-fd
                        resource))))
               (nshell.infrastructure.acl:release-process-substitution-fd resource)
               (expect 0 :to-equal exit)
               (expect 0 :to-equal
                       (nshell.infrastructure.acl:wait-process-substitution
                        resource))
               (expect (format nil "output-ok~%") :to-equal
                       (host-kit:read-file-string output-path)))
          (nshell.infrastructure.acl:close-process-substitution resource)))))

  (it "spawn-process-substitution-rejects-invalid-direction"
    "Process substitution accepts only input and output directions."
            (expect (lambda ()
              (nshell.infrastructure.acl:spawn-process-substitution
               :invalid nil))
            :to-throw 'error))

  (it "run-external-capture-registers-the-child-for-sigint-forwarding"
    "While RUN-EXTERNAL-CAPTURE waits, the child's pgid is registered as
*FOREGROUND-PGID* so SHELL-SIGINT-HANDLER's forwarding reaches it, and the
registration is cleared once the wait ends.

Pre-fix, RUN-EXTERNAL-CAPTURE ran through the one-shot PROCESS-KIT:RUN with no
pgid registration: *FOREGROUND-PGID* stayed 0 for the whole wait, so the plusp
poll below never succeeds, the forwarded SIGINT is a no-op, and the exit code
is 0 (a full 10-second sleep) rather than 130."
    ;; PATH-resolved "sleep" (coreutils), not "/bin/sleep": the Nix build
    ;; sandbox has no /bin beyond sh, so the absolute path resolves to
    ;; command-not-found (127) there and the pgid is never registered -- the
    ;; same reason the sibling tests use PATH-resolved "echo" and "sh". A
    ;; plain external sleeper also dies BY the forwarded SIGINT (130), where
    ;; an SBCL child would catch it and exit 1.
    (let* ((captured nil)
           (worker (sb-thread:make-thread
                    (lambda ()
                      (setf captured
                            (multiple-value-list
                             (nshell.infrastructure.acl:run-external-capture
                              "sleep" (list "10")))))
                    :name "run-external-capture sigint test")))
      ;; The cleanup must run even when an assertion unwinds: the worker
      ;; writes the raw *FOREGROUND-PGID* global (not a thread-local
      ;; binding), so leaking it past this test would let a background
      ;; thread mutate state other tests read.
      (unwind-protect
           (progn
             (loop repeat 100
                   until (plusp nshell.infrastructure.acl::*foreground-pgid*)
                   do (sleep 0.05))
             (expect (plusp nshell.infrastructure.acl::*foreground-pgid*)
                     :to-be-truthy)
             (nshell.infrastructure.acl::%signal-foreground-process-group
              sb-unix:sigint)
             (sb-thread:join-thread worker)
             (expect 130 :to-equal (second captured))
             (expect 0 :to-equal nshell.infrastructure.acl::*foreground-pgid*))
        (when (sb-thread:thread-alive-p worker)
          (ignore-errors
           (nshell.infrastructure.acl::%signal-foreground-process-group
            sb-unix:sigint))
          (ignore-errors (sb-thread:join-thread worker :timeout 15)))
        (setf nshell.infrastructure.acl::*foreground-pgid* 0))))
  (it "terminate-pipeline-rechecks-process-group-before-sigkill"
    "A changed process group cannot receive SIGKILL after the SIGTERM wait."
    (let* ((processes
             (nshell.infrastructure.acl:spawn-pipeline-async
              (list (nshell.domain.parsing:make-command-node "sleep" '("30")))))
           (proc (first processes))
           (pid (when proc (nshell.infrastructure.acl:process-pid proc)))
           (original-kill (symbol-function 'nshell.infrastructure.acl:kill-process))
           (original-wait (symbol-function 'nshell.infrastructure.acl:process-wait))
           (group-signals nil)
           (events nil)
           (ownership-checks 0))
      (unwind-protect
           (progn
             (expect 1 :to-equal (length processes))
             (expect t :to-equal (nshell.infrastructure.acl:process-alive-p proc))
             (expect t :to-equal
                     (nshell.infrastructure.acl::%pipeline-process-group-owned-p
                      processes pid))
             (with-rebound-function
                 (nshell.infrastructure.acl::%pipeline-process-group-owned-p
                  (lambda (candidate-procs expected-pgid)
                    (expect processes :to-be candidate-procs)
                    (expect pid :to-equal expected-pgid)
                    (incf ownership-checks)
                    (push (list :ownership-check ownership-checks) events)
                    (= ownership-checks 1)))
               (with-rebound-function
                   (nshell.infrastructure.acl::%send-process-group-signal
                    (lambda (pgid signal)
                      (push (list pgid signal) group-signals)
                      (push (list :group-signal pgid signal) events)))
                 (with-rebound-function
                     (nshell.infrastructure.acl::%wait-pipeline-exit-with-timeout
                      (lambda (procs seconds)
                        (declare (ignore procs))
                        (push (list :bounded-wait seconds) events)
                        nil))
                   (with-rebound-function
                       (nshell.infrastructure.acl::%wait-sbcl-process
                        (lambda (&rest arguments)
                          (declare (ignore arguments))
                          nil))
                     (nshell.infrastructure.acl::%terminate-pipeline-processes
                      processes)))))
             (expect 2 :to-equal ownership-checks)
             (expect (list (list pid sb-unix:sigterm))
                     :to-equal (reverse group-signals))
             (expect (list (list :ownership-check 1)
                           (list :group-signal pid sb-unix:sigterm)
                           (list :bounded-wait 0.5)
                           (list :ownership-check 2)
                           (list :bounded-wait 0.5))
                     :to-equal (reverse events)))
        (when proc
          (ignore-errors (funcall original-kill (- pid) sb-unix:sigkill))
          (ignore-errors (funcall original-wait proc))
          (ignore-errors (nshell.infrastructure.acl:process-close proc))))))
  (it "terminate-pipeline-uses-bounded-wait-after-sigkill"
    "Pipeline termination returns after the post-SIGKILL bounded wait."
    (let* ((processes
             (nshell.infrastructure.acl:spawn-pipeline-async
              (list (nshell.domain.parsing:make-command-node "sleep" '("30")))))
           (proc (first processes))
           (pid (when proc (nshell.infrastructure.acl:process-pid proc)))
           (original-kill (symbol-function 'nshell.infrastructure.acl:kill-process))
           (original-wait (symbol-function 'nshell.infrastructure.acl:process-wait))
           (events nil)
           (unbounded-waits 0))
      (unwind-protect
           (progn
             (expect 1 :to-equal (length processes))
             (expect t :to-equal (nshell.infrastructure.acl:process-alive-p proc))
             (with-rebound-function
                 (nshell.infrastructure.acl::%send-process-group-signal
                  (lambda (pgid signal)
                    (push (list :group-signal pgid signal) events)))
               (with-rebound-function
                   (nshell.infrastructure.acl::%wait-pipeline-exit-with-timeout
                    (lambda (procs seconds)
                      (declare (ignore procs))
                      (push (list :bounded-wait seconds) events)
                      nil))
                 (with-rebound-function
                     (nshell.infrastructure.acl::%wait-sbcl-process
                      (lambda (&rest arguments)
                        (declare (ignore arguments))
                        (incf unbounded-waits)
                        nil))
                   (nshell.infrastructure.acl::%terminate-pipeline-processes
                    processes))))
             (expect (list (list :group-signal pid sb-unix:sigterm)
                           (list :bounded-wait 0.5)
                           (list :group-signal pid sb-unix:sigkill)
                           (list :bounded-wait 0.5))
                     :to-equal (reverse events))
             (expect 0 :to-equal unbounded-waits))
        (when proc
          (ignore-errors (funcall original-kill (- pid) sb-unix:sigkill))
          (ignore-errors (funcall original-wait proc))
          (ignore-errors (nshell.infrastructure.acl:process-close proc))))))
