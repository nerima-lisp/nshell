(in-package #:nshell.infrastructure.acl)

(declaim (special *shell-pgid* *foreground-pgid* *native-process-waitpid-lock*))

(defun current-process-id ()
  "Return the process id of the current Lisp process."
  (sb-posix:getpid))

(defun current-process-group-id ()
  "Return the process group id of the current Lisp process."
  (sb-posix:getpgrp))

(sb-alien:define-alien-routine ("sigemptyset" %job-sigemptyset) sb-alien:int
  (signals sb-sys:system-area-pointer))

(sb-alien:define-alien-routine ("sigaddset" %job-sigaddset) sb-alien:int
  (signals sb-sys:system-area-pointer)
  (signal sb-alien:int))

(sb-alien:define-alien-routine ("pthread_sigmask" %job-pthread-sigmask) sb-alien:int
  (how sb-alien:int)
  (signals sb-sys:system-area-pointer)
  (previous sb-sys:system-area-pointer))

(defun %call-with-sigttou-blocked (thunk)
  (sb-alien:with-alien ((signals (array sb-alien:unsigned-long 16))
                        (previous (array sb-alien:unsigned-long 16)))
    (let ((signals-ptr (sb-alien:alien-sap (sb-alien:addr signals)))
          (previous-ptr (sb-alien:alien-sap (sb-alien:addr previous))))
      (with-checked-syscall ("sigemptyset" (%job-sigemptyset signals-ptr)))
      (with-checked-syscall ("sigaddset" (%job-sigaddset signals-ptr sb-unix:sigttou)))
      (let ((result (%job-pthread-sigmask #+darwin 1 #+linux 0 signals-ptr previous-ptr)))
        (unless (zerop result)
          (error "pthread_sigmask failed: ~a" result)))
      (unwind-protect
           (funcall thunk)
        (%job-pthread-sigmask #+darwin 3 #+linux 2 previous-ptr (sb-sys:int-sap 0))))))

(defun set-process-group (pid pgid)
  "Set PID's process group to PGID."
  (sb-posix:setpgid pid pgid))

(defun set-foreground-pgroup (pgid)
  "Make PGID the foreground process group for the controlling terminal."
  (%call-with-sigttou-blocked
   (lambda () (with-checked-syscall ("tcsetpgrp" (%tcsetpgrp 0 pgid))))))

(defun get-foreground-pgroup ()
  "Return the foreground process group of the controlling terminal."
  (with-checked-syscall ("tcgetpgrp" (%tcgetpgrp 0))))

(defun %assign-process-group (pid pgid)
  (when (and (integerp pid)
             (plusp pid)
             (integerp pgid)
             (plusp pgid))
    (ignore-errors
        (progn
          (set-process-group pid pgid)
          pgid))))

(defun %foreground-handoff-p (foreground-pgid own-pgid)
  (and (integerp foreground-pgid) (plusp foreground-pgid)
       (integerp own-pgid) (plusp own-pgid)
       (= foreground-pgid own-pgid)))

(defun %call-with-foreground-process-group (pgid thunk)
  (if (not (and (integerp pgid) (plusp pgid)))
      (funcall thunk)
      (let* ((previous-pgid (ignore-errors (get-foreground-pgroup)))
             (own-pgid (ignore-errors (current-process-group-id)))
             (handoff-p (%foreground-handoff-p previous-pgid own-pgid))
             (handed-off-p nil))
        (unwind-protect
             (progn
               (setf *foreground-pgid* pgid)
               (when handoff-p
                 (setf handed-off-p (ignore-errors (set-foreground-pgroup pgid) t)))
               (forward-pending-interrupt pgid)
               (funcall thunk))
          (setf *foreground-pgid* 0)
          (when handed-off-p
            (ignore-errors (set-foreground-pgroup previous-pgid)))))))

(defmacro %with-foreground-process-group (pgid &body body)
  (let ((pgid-var (gensym "PGID-")))
    `(let ((,pgid-var ,pgid))
       (%call-with-foreground-process-group
        ,pgid-var
        (lambda () ,@body)))))

(define-value-struct child-status
    ((pid 0 :type integer)
     (status 0 :type integer)))

(defun reap-children ()
  "Reap all changed child processes without blocking. Returns CHILD-STATUS values."
  (let ((children nil))
    (loop
     (handler-case
         (sb-thread:with-mutex (*native-process-waitpid-lock*)
                               (multiple-value-bind (pid status)
                                   (sb-posix:waitpid -1 sb-posix:wnohang)
                                 (cond
                                  ((plusp pid)
                                   (%refresh-native-process-from-wait-status pid status)
                                   (push (%make-child-status pid status) children))
                                  (t
                                   (return (nreverse children))))))
       (sb-posix:syscall-error (condition)
                               (if (= (sb-posix:syscall-errno condition) sb-posix:echild)
                                   (return (nreverse children))
                                 (error condition)))))))

(defun %decode-wait-status (pid status)
  (cond
    ((or (null pid) (zerop pid))
     (values pid :running nil))
    ((sb-posix:wifstopped status)
     (values pid :stopped (sb-posix:wstopsig status)))
    ((sb-posix:wifexited status)
     (values pid :exited (sb-posix:wexitstatus status)))
    ((sb-posix:wifsignaled status)
     (values pid :signaled (sb-posix:wtermsig status)))
    ((sb-posix:wifcontinued status)
     (values pid :continued nil))
    (t
     (values pid :unknown status))))

(defun %waitpid-flags (&key nohang untraced continued)
  (let ((flags 0))
    (when nohang
      (setf flags (logior flags sb-posix:wnohang)))
    (when untraced
      (setf flags (logior flags sb-posix:wuntraced)))
    (when continued
      (let ((wcontinued-symbol (find-symbol "WCONTINUED" "SB-POSIX")))
        (when (and wcontinued-symbol (boundp wcontinued-symbol))
          (setf flags (logior flags (symbol-value wcontinued-symbol))))))
    flags))

(defun wait-job (pid &key nohang untraced continued)
  "Wait for PID or process group PID and return (values child-pid state detail)."
  (handler-case
      (sb-thread:with-mutex (*native-process-waitpid-lock*)
                            (multiple-value-bind (child-pid status)
                                (sb-posix:waitpid pid (%waitpid-flags
                                                       :nohang nohang
                                                       :untraced untraced
                                                       :continued continued))
                              (when (and child-pid (plusp child-pid))
                                (%refresh-native-process-from-wait-status child-pid status))
                              (%decode-wait-status child-pid status)))
    (sb-posix:syscall-error (condition)
                            (let ((errno (sb-posix:syscall-errno condition)))
                              (cond
                               ((= errno sb-posix:echild)
                                (values nil :no-child nil))
                               ((= errno sb-posix:eintr)
                                (values nil :interrupted nil))
                               (t
                                (error condition)))))))
