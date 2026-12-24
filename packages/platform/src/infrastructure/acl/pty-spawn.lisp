(in-package #:nshell.infrastructure.acl)

(defun %pty-posix-spawn (program args environment slave-name new-session-p)
  (let ((actions (sb-alien:make-alien sb-alien:unsigned-long
                                      +spawn-opaque-storage-words+))
        (attributes (sb-alien:make-alien sb-alien:unsigned-long
                                          +spawn-opaque-storage-words+))
        (argv nil)
        (envp nil)
        (pid-storage nil)
        (actions-initialized-p nil)
        (attributes-initialized-p nil))
    (unwind-protect
         (progn
           (setf argv (%spawn-c-string-vector (cons program args))
                 envp (%spawn-c-string-vector environment)
                 pid-storage (sb-alien:make-alien sb-alien:int))
           (%spawn-check-result
            "posix_spawn_file_actions_init"
            (%posix-spawn-file-actions-init (sb-alien:alien-sap actions)))
           (setf actions-initialized-p t)
           (%spawn-check-result
            "posix_spawnattr_init"
            (%posix-spawnattr-init (sb-alien:alien-sap attributes)))
           (setf attributes-initialized-p t)
           (%spawn-check-result
            "posix_spawn_file_actions_addopen"
            (%posix-spawn-file-actions-addopen
             (sb-alien:alien-sap actions)
             0
             slave-name
             (logior sb-posix:o-rdwr
                     (if new-session-p 0 sb-posix:o-noctty))
             0))
           (%spawn-add-file-actions
            (sb-alien:alien-sap actions)
            '((0 1) (0 2))
            nil)
           (%spawn-configure-attributes
            (sb-alien:alien-sap attributes)
            (if new-session-p nil :new)
            new-session-p)
           (%spawn-check-result
            "posix_spawn"
            (%posix-spawn
             (sb-alien:alien-sap pid-storage)
             program
             (sb-alien:alien-sap actions)
             (sb-alien:alien-sap attributes)
             (sb-alien:alien-sap argv)
             (sb-alien:alien-sap envp)))
           (sb-alien:deref pid-storage))
      (when attributes-initialized-p
        (%posix-spawnattr-destroy (sb-alien:alien-sap attributes)))
      (when actions-initialized-p
        (%posix-spawn-file-actions-destroy (sb-alien:alien-sap actions)))
      (sb-alien:free-alien attributes)
      (sb-alien:free-alien actions)
      (when pid-storage
        (sb-alien:free-alien pid-storage))
      (%spawn-free-c-string-vector argv)
      (%spawn-free-c-string-vector envp)))
)

(defun %set-pty-window-size (slave-fd rows cols)
  (let ((winsize (sb-alien:make-alien sb-alien:unsigned-short 4)))
    (unwind-protect
         (progn
           (setf (sb-alien:deref winsize 0) rows
                 (sb-alien:deref winsize 1) cols
                 (sb-alien:deref winsize 2) 0
                 (sb-alien:deref winsize 3) 0)
           (%check-errno (%ioctl slave-fd +tiocswinsz+ (sb-alien:alien-sap winsize))
                         "ioctl(TIOCSWINSZ)"))
      (sb-alien:free-alien winsize))))

(defun %validate-pty-spawn-input (program args rows cols)
  (check-type program string)
  (check-type args list)
  (unless (every #'stringp args)
    (error "PTY arguments must all be strings: ~S" args))
  (unless (and (integerp rows) (plusp rows)
               (integerp cols) (plusp cols))
    (error "PTY dimensions must be positive integers: ~S x ~S" rows cols))
  t)

(defun pty-spawn (program args &key (rows 24) (cols 80)
                              (environment (%get-environment))
                              (new-session-p t))
  "Spawn PROGRAM with ARGS attached to a newly opened PTY."
  (%validate-pty-spawn-input program args rows cols)
  #-(or darwin linux)
  (declare (ignore program args rows cols))
  #-(or darwin linux)
  (error "PTY not supported on this platform")
  #+(or darwin linux)
  (multiple-value-bind (master-fd slave-fd slave-name) (open-pty)
    (let ((master-stream nil))
      (handler-case
          (progn
            (%set-pty-window-size slave-fd rows cols)
            (let* ((pid #+darwin
                         (if new-session-p
                             (%pty-darwin-bootstrap-spawn
                              program args environment slave-name)
                             (%pty-posix-spawn
                              program args environment slave-name nil))
                       #+linux
                         (%pty-posix-spawn
                          program args environment slave-name new-session-p))
                   (pgid pid))
              (%pty-close-fd slave-fd)
              (setf slave-fd nil
                    master-stream (make-pty-stream master-fd))
              (make-pty-process :pid pid
                                :pgid pgid
                                :master-fd master-fd
                                :stream master-stream)))
        (error (condition)
          (when master-stream
            (ignore-errors (close master-stream)))
          (pty-close master-fd slave-fd)
          (error condition))))))

(defun %pty-record-wait-status (process state detail)
  (case state
    (:stopped
     (setf (pty-process-state process) :stopped))
    (:continued
     (setf (pty-process-state process) :running))
    (:exited
     (setf (pty-process-state process) :exited
           (pty-process-exit-status process) detail))
    (:signaled
     (setf (pty-process-state process) :signaled
           (pty-process-exit-status process) (+ 128 detail)))
    (:no-child
     (setf (pty-process-state process) :exited
           (pty-process-exit-status process) 0)))
  (pty-process-state process))

(defun pty-process-status (process)
  "Poll PROCESS and return :RUNNING, :STOPPED, :EXITED, or :SIGNALED."
  (check-type process pty-process)
  (when (member (pty-process-state process) '(:running :stopped))
    (multiple-value-bind (pid state detail)
        (wait-job (pty-process-pid process) :nohang t :untraced t :continued t)
      (declare (ignore pid))
      (unless (eq state :running)
        (%pty-record-wait-status process state detail))))
  (pty-process-state process))

(defun %finish-pty-process (process)
  (unless (pty-process-finished-p process)
    (setf (pty-process-finished-p process) t)
    (when (pty-process-stream process)
      (ignore-errors (close (pty-process-stream process))))
    (pty-close (pty-process-master-fd process) nil))
  process)

(defun pty-process-wait (process)
  "Wait until PROCESS exits or stops, preserving a stop for `fg`."
  (check-type process pty-process)
  (loop
    for current = (pty-process-status process)
    when (member current '(:stopped :exited :signaled))
      do (when (member current '(:exited :signaled))
           (%finish-pty-process process))
         (return current)
    do (multiple-value-bind (pid state detail)
           (wait-job (pty-process-pid process) :untraced t :continued t)
         (declare (ignore pid))
         (%pty-record-wait-status process state detail))))

(defun pty-process-continue (process)
  "Continue a stopped PTY process group."
  (check-type process pty-process)
  (kill-process (- (pty-process-pgid process)) :sigcont)
  (setf (pty-process-state process) :running)
  process)

(defmacro with-pty ((master-stream slave-stream &optional slave-name) &body body)
  "Open a PTY pair, bind MASTER-STREAM and SLAVE-STREAM, and ensure cleanup."
  (let ((master-fd (gensym "MASTER-FD"))
        (slave-fd (gensym "SLAVE-FD"))
        (ignored-slave-name (gensym "IGNORED-SLAVE-NAME")))
    `(multiple-value-bind (,master-fd ,slave-fd
                           ,(or slave-name ignored-slave-name))
         (open-pty)
       (let ((,master-stream nil)
             (,slave-stream nil))
         (unwind-protect
              (progn
                (setf ,master-stream (make-pty-stream ,master-fd)
                      ,slave-stream (make-pty-stream ,slave-fd))
                ,@body)
           (when ,master-stream (ignore-errors (close ,master-stream)))
           (when ,slave-stream (ignore-errors (close ,slave-stream)))
           (pty-close ,master-fd ,slave-fd))))))
