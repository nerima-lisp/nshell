(in-package #:nshell.infrastructure.acl)

(defun %pty-terminal-dimensions ()
  (handler-case
      (get-terminal-size)
    (error () (values 24 80))))

(defun %pty-posix-spawn (program args environment slave-name new-session-p &optional preserve-fds)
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
            preserve-fds)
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
                              (new-session-p t) terminal-attributes preserve-fds)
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
            (when terminal-attributes
              (nshell.infrastructure.terminal::%apply-termios slave-fd terminal-attributes))
            (%set-pty-window-size slave-fd rows cols)
            (let* ((pid #+darwin
                         (if new-session-p
                             (%pty-darwin-bootstrap-spawn
                              program args environment slave-name preserve-fds)
                             (%pty-posix-spawn
                              program args environment slave-name nil preserve-fds))
                       #+linux
                         (%pty-posix-spawn
                          program args environment slave-name new-session-p preserve-fds))
                   (pgid pid))
              (%pty-close-fd slave-fd)
              (setf slave-fd nil
                    master-stream (make-pty-stream master-fd))
              (make-pty-process :pid pid
                                :pgid pgid
                                :master-fd master-fd
                                :stream master-stream
                                :output-ring (make-pty-ring-buffer))))
        (error (condition)
          (when master-stream
            (ignore-errors (close master-stream)))
          (pty-close master-fd slave-fd)
          (error condition))))))

(defun %pty-output-tee (process output)
  (let ((buffer (make-array 4096 :element-type '(unsigned-byte 8)))
        (fd (pty-process-master-fd process)))
    (unwind-protect
         (loop
           (handler-case
               (let ((count (pty-read fd buffer (length buffer))))
                 (when (zerop count)
                   (return))
                 (%pty-ring-append (pty-process-output-ring process)
                                   buffer
                                   count)
                 (write-string
                  (sb-ext:octets-to-string (subseq buffer 0 count))
                  output)
                 (finish-output output))
             (error ()
               (return))))
      (setf (pty-process-output-thread process) nil))))

(defun %pty-relay-write-all (fd buffer count)
  (loop with offset = 0
        while (< offset count)
        do (multiple-value-bind (written errno)
               (sb-unix:unix-write fd buffer offset (- count offset))
             (cond ((and written (plusp written)) (incf offset written))
                   ((and (null written) (= errno sb-posix:eintr)))
                   (t (error "PTY relay write failed (errno ~a)" errno))))))

(defun %pty-relay-output (process)
  (let ((buffer (make-array 4096 :element-type '(unsigned-byte 8)))
        (fd (pty-process-master-fd process)))
    (unwind-protect
         (loop
           for count = (handler-case (pty-read fd buffer (length buffer))
                         (error () 0))
           while (plusp count)
           do (let ((chunk (subseq buffer 0 count)))
                (sb-thread:with-mutex ((pty-process-relay-lock process))
                  (when (pty-process-relay-foreground-p process)
                    (%pty-relay-write-all 1 chunk count))
                  (funcall (getf (pty-process-relay-hooks process) :output) chunk))))
      (sb-thread:with-mutex ((pty-process-relay-lock process))
        (funcall (getf (pty-process-relay-hooks process) :finish)))
      (setf (pty-process-output-thread process) nil))))

(defun %pty-relay-input (process)
  (let ((buffer (make-array 4096 :element-type '(unsigned-byte 8))))
    (unwind-protect
         (loop while (and (eq (pty-process-state process) :running)
                          (pty-process-relay-foreground-p process))
               do (when (sb-sys:wait-until-fd-usable 0 :input 0.05)
                    (sb-sys:with-pinned-objects (buffer)
                      (multiple-value-bind (count errno)
                          (sb-thread:with-mutex ((pty-process-relay-lock process))
                            (if (pty-process-relay-foreground-p process)
                                (sb-unix:unix-read 0 (sb-sys:vector-sap buffer) (length buffer))
                                (values 0 0)))
                        (cond ((and count (plusp count))
                               (%pty-relay-write-all (pty-process-master-fd process) buffer count))
                              ((and (null count) (= errno sb-posix:eintr)))
                              (t (return)))))))
      (setf (pty-process-input-thread process) nil))))

(defun pty-relay-set-foreground (process foreground-p)
  (sb-thread:with-mutex ((pty-process-relay-lock process))
    (setf (pty-process-relay-foreground-p process) foreground-p)
    (funcall (getf (pty-process-relay-hooks process)
                   (if foreground-p :foreground :background))))
  process)

(defun pty-relay-signal (process signal)
  (let ((pgid (%tcgetpgrp (pty-process-master-fd process))))
    (unless (and (plusp pgid) (/= pgid (pty-process-pgid process)))
      (error "PTY relay has no child foreground process group"))
    (kill-process (- pgid) signal)
    (when (= (%signal-number signal) sb-unix:sigkill)
      (ignore-errors (kill-process (- (pty-process-pgid process)) signal)))
    t))

(defun %start-pty-relay (process hooks)
  (setf (pty-process-relay-p process) t
        (pty-process-relay-hooks process) hooks
        (pty-process-relay-foreground-p process) t
        (pty-process-output-thread process)
        (sb-thread:make-thread (lambda () (%pty-relay-output process))
                               :name "nshell PTY relay output")
        (pty-process-input-thread process)
        (sb-thread:make-thread (lambda () (%pty-relay-input process))
                               :name "nshell PTY relay input")
        (pty-process-resize-thread process)
        (sb-thread:make-thread (lambda () (%pty-resize-forwarder process))
                               :name "nshell PTY relay resize"))
  process)

(defun %pty-input-forwarder (process)
  (let ((input (pty-process-input-stream process)))
    (unwind-protect
         (loop
           for state = (pty-process-state process)
           while (eq state :running)
           do (when (listen input)
                (let ((character (read-char input nil nil)))
                  (if character
                      (ignore-errors
                        (pty-write (pty-process-master-fd process)
                                   (string character)))
                      (return))))
              (sleep 0.001))
      (setf (pty-process-input-thread process) nil))))

(defun %pty-resize-forwarder (process)
  (unwind-protect
       (loop with generation = nil
             while (and (member (pty-process-state process) '(:running :stopped))
                        (or (not (pty-process-relay-p process))
                            (let ((thread (pty-process-output-thread process)))
                              (and thread (sb-thread:thread-alive-p thread)))))
             do (when (if (pty-process-relay-p process)
                          (not (eql generation *terminal-resize-generation*))
                          (consume-terminal-resize-p))
                  (setf generation *terminal-resize-generation*)
                  (multiple-value-bind (rows cols) (%pty-terminal-dimensions)
                    (ignore-errors
                      (%set-pty-window-size
                       (pty-process-master-fd process) rows cols))))
                (sleep 0.01))
    (setf (pty-process-resize-thread process) nil)))

(defun %start-pty-input-forwarder (process)
  (setf (pty-process-input-thread process)
        (sb-thread:make-thread
         (lambda () (%pty-input-forwarder process))
         :name "nshell PTY input forwarder")))

(defun %start-pty-tee (process input output)
  (setf (pty-process-output-thread process)
        (sb-thread:make-thread
         (lambda () (%pty-output-tee process output))
         :name "nshell PTY output tee")
        (pty-process-input-stream process)
        input)
  (%start-pty-input-forwarder process)
  (setf (pty-process-resize-thread process)
        (sb-thread:make-thread
         (lambda () (%pty-resize-forwarder process))
         :name "nshell PTY resize forwarder"))
  process)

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

(defun %join-pty-thread (thread)
  (when thread
    (ignore-errors (sb-thread:join-thread thread))))

(defun %finish-pty-process (process)
  (unless (pty-process-finished-p process)
    (setf (pty-process-finished-p process) t)
    (%join-pty-thread (pty-process-output-thread process))
    (%join-pty-thread (pty-process-input-thread process))
    (%join-pty-thread (pty-process-resize-thread process))
    (%join-pty-thread (pty-process-pipeline-status-thread process))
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
  "Continue a stopped PTY process group and resume input forwarding."
  (check-type process pty-process)
  (%join-pty-thread (pty-process-input-thread process))
  (setf (pty-process-input-thread process) nil)
  (kill-process (- (pty-process-pgid process)) :sigcont)
  (setf (pty-process-state process) :running)
  (cond ((and (pty-process-relay-p process)
              (pty-process-relay-foreground-p process))
         (setf (pty-process-input-thread process)
               (sb-thread:make-thread (lambda () (%pty-relay-input process))
                                      :name "nshell PTY relay input")))
        ((pty-process-input-stream process)
         (%start-pty-input-forwarder process)))
  process)

(defun %pty-pipeline-send-status (stream state statuses)
  (let ((*print-readably* t) (*print-circle* nil))
    (prin1 (list state statuses) stream)
    (terpri stream)
    (finish-output stream)))

(defun %pty-pipeline-stage-codes (stages)
  (mapcar (lambda (stage)
            (if (integerp stage)
                stage
                (if (eq :stopped (process-status stage))
                    (+ 128 sb-unix:sigtstp)
                    (process-exit-status-code stage))))
          stages))

(defun %run-pty-pipeline-helper (config-fd status-fd)
  (with-open-stream (config (sb-sys:make-fd-stream config-fd :input t
                                                   :external-format :utf-8 :auto-close t))
    (with-open-stream (status (sb-sys:make-fd-stream status-fd :output t
                                                    :external-format :utf-8 :auto-close t))
      (let* ((*read-eval* nil)
             (request (read config nil nil))
             (argvs (first request))
             (environments (second request))
             (pipefail-p (third request))
             (redirects (fourth request)))
        (unless (and (consp argvs) (every (lambda (argv) (and (consp argv) (every #'stringp argv))) argvs)
                     (listp environments) (= (length argvs) (length environments))
                     (every (lambda (environment) (and (listp environment) (every #'stringp environment)))
                            environments)
                     (listp redirects) (= (length argvs) (length redirects))
                     (every (lambda (stage)
                              (and (listp stage)
                                   (every (lambda (entry)
                                            (and (consp entry) (eq (car entry) :<)
                                                 (stringp (cdr entry))))
                                          stage)))
                            redirects)
                     (member pipefail-p '(nil t)))
          (error "invalid PTY pipeline request"))
        (let ((commands (mapcar (lambda (argv)
                                  (nshell.domain.parsing:make-command-node
                                   (first argv)
                                   (mapcar #'nshell.domain.parsing:make-command-arg (rest argv))))
                                argvs)))
          (multiple-value-bind (processes stages)
              (spawn-pipeline-async commands :redirects redirects :start-p nil
                                             :stage-environments environments)
            (let ((pgid (and processes (process-pid (first processes))))
                  (complete nil))
              (unwind-protect
                   (progn
                     (when pgid
                       (set-foreground-pgroup pgid)
                       (process-continue-group pgid processes))
                     (loop
                       for states = (mapcar #'process-status processes)
                       do (cond
                            ((every (lambda (state) (member state '(:exited :signaled))) states)
                             (let ((codes (%pty-pipeline-stage-codes stages)))
                               (%pty-pipeline-send-status status :exited codes)
                               (setf complete t)
                               (return (if pipefail-p
                                           (or (find-if-not #'zerop codes) 0)
                                           (car (last codes))))))
                            ((and (member :stopped states)
                                  (every (lambda (state) (member state '(:exited :signaled :stopped))) states))
                             (%pty-pipeline-send-status status :stopped (%pty-pipeline-stage-codes stages))
                             (sb-posix:kill (sb-posix:getpid) sb-unix:sigstop)
                             (process-continue-group pgid processes))
                            (t (sleep 0.01)))))
                (unless complete (%abort-pipeline (reverse processes) nil))))))))))

(defun run-pty-helper (arguments)
  (when (and (= (length arguments) 3) (equal (first arguments) "--pipeline"))
    (let ((config-fd (parse-integer (second arguments) :junk-allowed nil))
          (status-fd (parse-integer (third arguments) :junk-allowed nil)))
      (unless (and (>= config-fd 3) (>= status-fd 3) (/= config-fd status-fd))
        (return-from run-pty-helper 2))
      (return-from run-pty-helper (%run-pty-pipeline-helper config-fd status-fd))))
  (unless (and (equal (first arguments) "--") (second arguments))
    (return-from run-pty-helper 2))
  (let* ((command (second arguments))
         (args (cddr arguments)))
    (multiple-value-bind (resolved environment) (%prepare-external-command command)
      (unless resolved
        (%report-external-command-not-found command)
        (return-from run-pty-helper 127))
      (%with-pty-exec-vectors (argv envp resolved args environment)
        (multiple-value-bind (read-fd write-fd) (%spawn-pipe)
          (let ((child nil) (complete nil))
            (unwind-protect
                 (progn
                   (setf child (sb-posix:fork))
                   (when (zerop child)
                     (handler-case
                         (progn
                           (%pty-close-fd write-fd)
                           (sb-posix:setpgid 0 0)
                           (unless (eql (%pty-read-ready-byte read-fd) 1)
                             (sb-posix:_exit 127))
                           (%pty-close-fd read-fd)
                           (sb-sys:enable-interrupt sb-unix:sigpipe :default)
                           (%execve resolved argv envp)
                           (sb-posix:_exit 127))
                       (error () (sb-posix:_exit 127))))
                   (%pty-close-fd read-fd)
                   (setf read-fd nil)
                   (sb-posix:setpgid child child)
                   (set-foreground-pgroup child)
                   (unless (%pty-write-ready-byte write-fd 1)
                     (error "PTY helper could not start child"))
                   (%pty-close-fd write-fd)
                   (setf write-fd nil)
                   (loop
                     (multiple-value-bind (pid state detail)
                         (wait-job child :untraced t)
                       (declare (ignore pid))
                       (case state
                         (:stopped
                          (sb-posix:kill (sb-posix:getpid) sb-unix:sigstop)
                          (sb-posix:kill (- child) sb-unix:sigcont))
                         (:exited
                          (setf complete t)
                          (return detail))
                         (:signaled
                          (setf complete t)
                          (sb-sys:enable-interrupt detail :default)
                          (sb-posix:kill (sb-posix:getpid) detail)
                          (return (+ 128 detail)))
                         (:no-child (error "PTY helper lost child status"))))))
              (when read-fd (%pty-close-fd read-fd))
              (when write-fd (%pty-close-fd write-fd))
              (when (and child (plusp child) (not complete))
                (ignore-errors (sb-posix:kill child sb-unix:sigkill))
                (ignore-errors (sb-posix:waitpid child 0))))))))))

(defun %spawn-pty-relay-terminal-command (command args)
  (multiple-value-bind (resolved environment) (%prepare-external-command command)
    (let ((helper (current-executable-path)))
      (when (and resolved helper)
        (multiple-value-bind (rows cols) (%pty-terminal-dimensions)
          (pty-spawn helper (list* "--pty-helper" "--" resolved args)
                     :rows rows :cols cols :environment environment
                     :terminal-attributes (nshell.infrastructure.terminal::%read-termios 0)))))))

(defun %pty-pipeline-read-events (process fd)
  (unwind-protect
       (handler-case
           (with-open-stream (stream (sb-sys:make-fd-stream fd :input t
                                                           :external-format :utf-8 :auto-close t))
             (let ((*read-eval* nil))
               (loop for event = (read stream nil nil)
                     while event
                     do (unless (and (listp event) (= (length event) 2)
                                     (member (first event) '(:stopped :exited))
                                     (listp (second event))
                                     (every (lambda (code) (typep code '(integer 0 255)))
                                            (second event)))
                          (error "invalid PTY pipeline status"))
                        (sb-thread:with-mutex ((pty-process-pipeline-status-lock process))
                          (setf (pty-process-pipeline-status-events process)
                                (nconc (pty-process-pipeline-status-events process) (list event))))
                        (sb-thread:signal-semaphore (pty-process-pipeline-status-ready process)))))
         (error (condition)
           (setf (pty-process-pipeline-status-error process) condition)))
    (sb-thread:signal-semaphore (pty-process-pipeline-status-ready process))))

(defun pty-pipeline-next-status (process)
  (unless (sb-thread:wait-on-semaphore (pty-process-pipeline-status-ready process) :timeout 5)
    (error "PTY pipeline status timed out"))
  (sb-thread:with-mutex ((pty-process-pipeline-status-lock process))
    (or (pop (pty-process-pipeline-status-events process))
        (error "PTY pipeline status unavailable: ~a" (pty-process-pipeline-status-error process)))))

(defun %spawn-pty-relay-pipeline (commands redirects environments pipefail-p)
  (let ((helper (current-executable-path))
        (config-read nil) (config-write nil) (status-read nil) (status-write nil)
        (process nil) (complete nil))
    (unless helper (return-from %spawn-pty-relay-pipeline nil))
    (unwind-protect
         (progn
           (multiple-value-setq (config-read config-write) (%spawn-pipe))
           (multiple-value-setq (status-read status-write) (%spawn-pipe))
           (multiple-value-bind (rows cols) (%pty-terminal-dimensions)
             (setf process
                   (pty-spawn helper (list "--pty-helper" "--pipeline"
                                           (write-to-string config-read) (write-to-string status-write))
                              :rows rows :cols cols :environment (%get-environment)
                              :terminal-attributes (nshell.infrastructure.terminal::%read-termios 0)
                              :preserve-fds (list config-read status-write))))
           (%pty-close-fd config-read) (setf config-read nil)
           (%pty-close-fd status-write) (setf status-write nil)
           (let ((fd status-read))
             (setf (pty-process-pipeline-status-thread process)
                   (sb-thread:make-thread (lambda () (%pty-pipeline-read-events process fd))
                                          :name "nshell PTY pipeline status")))
           (setf status-read nil)
           (with-open-stream (config (sb-sys:make-fd-stream config-write :output t
                                                            :external-format :utf-8 :auto-close t))
             (setf config-write nil)
             (let* ((argvs (mapcar (lambda (command)
                                     (cons (nshell.domain.parsing:command-node-command command)
                                           (mapcar #'nshell.domain.parsing:arg-value
                                                   (nshell.domain.parsing:command-node-args command))))
                                   commands))
                    (default-environment (%get-environment))
                    (stage-environments
                      (loop for index below (length commands)
                            collect (or (nth index environments) default-environment)))
                    (*print-readably* t) (*print-circle* nil))
               (prin1 (list argvs stage-environments (not (null pipefail-p))
                            (or redirects (make-list (length commands))))
                      config)
               (terpri config)))
           (setf complete t)
           process)
      (dolist (fd (list config-read config-write status-read status-write))
        (when fd (%pty-close-fd fd)))
      (when (and process (not complete))
        (ignore-errors (kill-process (pty-process-pid process) :sigkill))
        (ignore-errors (pty-process-wait process))))))

(defun %spawn-pty-terminal-command (command args)
  (multiple-value-bind (resolved environment)
      (%prepare-external-command command)
    (when resolved
      (multiple-value-bind (rows cols) (%pty-terminal-dimensions)
        (%start-pty-tee
         (pty-spawn resolved args :rows rows :cols cols :environment environment
                    :new-session-p t)
         *standard-input*
         *standard-output*)))))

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
