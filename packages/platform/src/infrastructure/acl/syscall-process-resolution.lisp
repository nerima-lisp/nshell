(in-package #:nshell.infrastructure.acl)

(defvar *command-not-found-hook* nil)

(defvar *external-command-span* nil
  "The TEXT-SPAN of the name of the external command being started, for
*COMMAND-NOT-FOUND-HOOK* to read when the command is not found; NIL when
unknown.")

(defun %external-command-timeout-message (command timeout-seconds)
  (format nil "nshell: ~a: timed out after ~a seconds~%" command timeout-seconds))

(defun %external-command-not-found-message (command) (multiple-value-bind (message handled-p) (when (functionp *command-not-found-hook*) (handler-case (funcall *command-not-found-hook* command) (error () (values nil nil)))) (if handled-p message (format nil "nshell: ~a: command not found~%" command))))

(defun %environment-value (name environment)
  (let ((prefix (format nil "~a=" name)))
    (loop for entry in environment
          when (and (stringp entry)
                    (<= (length prefix) (length entry))
                    (string= prefix entry :end2 (length prefix)))
            return (subseq entry (length prefix)))))

(defun executable-file-p (path)
  (ignore-errors
   (not (zerop (logand (sb-posix:stat-mode (sb-posix:stat path))
                       #o111)))))

(defun %resolve-external-command (command &optional (environment (%get-environment)))
  (nshell.domain.completion:%first-command-path-candidate
   command
   (or (%environment-value "PATH" environment)
       "/bin:/usr/bin")
   #'executable-file-p
   :empty-directory "."))

(defun %prepare-external-command (command &optional (environment (%get-environment)))
  (values (%resolve-external-command command environment)
          environment))

(defun %report-external-command-not-found (command)
  (format *error-output* "~a" (%external-command-not-found-message command)))

(defun %spawn-external-command
    (resolved-cmd args environment &key input output (error nil error-supplied-p)
                  preserve-fds (process-group :inherit) input-source-owned-p
                  start-suspended-p)
  (%spawn-posix-process
   resolved-cmd args environment
   :input input
   :output output
   :error (if error-supplied-p error
              (if *redirected-stderr* *error-output* :output))
   :process-group process-group
   :start-suspended-p start-suspended-p
   :preserve-fds preserve-fds
   :input-source-owned-p input-source-owned-p))

(defun %resolve-input-redirect (redirects register)
  "Return the standard-input stream REDIRECTS ask for, calling REGISTER on any
stream opened here so the caller can close it afterwards. With no input
redirection the process inherits *STANDARD-INPUT*."
  (multiple-value-bind (kind target)
      (nshell.domain.parsing:redirect-input-spec redirects)
    (flet ((track (stream) (funcall register stream) stream))
      (case kind
        (:<   (track (open target :direction :input :if-does-not-exist :error)))
        (:<<< (track (%here-string-stream target)))
        ((:<< :<<-) (track (%here-document-stream target)))
        (t    *standard-input*)))))

(defun %resolve-output-redirect (redirects register)
  "Return the standard-output stream REDIRECTS ask for, or T to inherit this
process's own stdout, calling REGISTER on any stream opened here."
  (multiple-value-bind (target mode)
      (nshell.domain.parsing:redirect-output-spec redirects)
    (if target
        (let ((stream (open target :direction :output
                                   :if-exists mode :if-does-not-exist :create)))
          (funcall register stream)
          stream)
        t)))

(progn
  (defvar *machine-input-wait-hook* nil)
  (defvar *machine-input-observers* nil)
  (defvar *machine-supervisor-last-diagnostic* nil)
  (define-condition machine-supervisor-startup-error (error)
    ((reason :initarg :reason :reader machine-supervisor-startup-reason)))

  (defun %spawn-machine-supervised (supervisor resolved-cmd args environment
                                    input output error input-source-owned-p)
    (multiple-value-bind (master slave name)
        (handler-case (open-pty)
          (error (condition)
            (error (quote machine-supervisor-startup-error)
                   :reason (princ-to-string condition))))
      (let ((read-fd nil) (write-fd nil) (process nil) (complete nil))
        (unwind-protect
             (progn
               (multiple-value-setq (read-fd write-fd) (%spawn-pipe))
               (multiple-value-bind (spawned transferred)
                   (sb-sys:without-interrupts
                     (multiple-value-bind (child transferred-input)
                         (handler-case
                             (%spawn-posix-process supervisor (append (list name (write-to-string write-fd) resolved-cmd) args)
                          environment :input input :output output :error error
                          :process-group :inherit :preserve-fds (list write-fd)
                          :input-source-owned-p input-source-owned-p)
                           (posix-spawn-failure (condition)
                             (error (quote machine-supervisor-startup-error)
                                    :reason (princ-to-string condition))))
                       (setf (native-process-machine-supervisor-p child) t)
                       (values child transferred-input)))
                 (setf process spawned)
                 (sb-posix:close write-fd)
                 (setf write-fd nil)
                 (sb-posix:close slave)
                 (setf slave nil)
                 (let ((hook *machine-input-wait-hook*)
                       (groups *process-group-log*)
                       (control read-fd)
                       (pty master)
                       (terminal-output (make-string-output-stream)))
                   (unless (eql (%pty-read-ready-byte control) 83)
                     (error (quote machine-supervisor-startup-error)
                            :reason "supervisor exited before terminal setup"))
                   (progn
                     (let ((reader
                             (sb-thread:make-thread
                              (lambda ()
                                (sb-sys:without-interrupts
                                  (let ((stream (sb-sys:make-fd-stream pty :input t :auto-close t)))
                                    (unwind-protect
                                         (sb-sys:with-local-interrupts
                                           (loop with deadline = nil
                                                 do (when (and (null deadline)
                                                               (native-process-machine-supervisor-finished-p process))
                                                      (setf deadline (+ (get-internal-real-time)
                                                                        (round (* 0.1 internal-time-units-per-second)))))
                                                    (when (and deadline (>= (get-internal-real-time) deadline))
                                                      (return))
                                                    (let ((character (handler-case (read-char-no-hang stream nil :eof)
                                                                       (stream-error () :eof))))
                                                      (cond ((eq character :eof) (return))
                                                            (character (write-char character terminal-output))
                                                            ((native-process-machine-supervisor-finished-p process)
                                                             (return))
                                                            (t (sb-sys:wait-until-fd-usable pty :input 0.02))))))
                                      (close stream))))
                                (get-output-stream-string terminal-output))
                              :name "nshell machine PTY output")))
                       (sb-ext:atomic-push reader (car *machine-input-observers*)))
                     (let ((thread (sb-thread:make-thread (lambda ()
                              (unwind-protect
                                   (when (eql (%pty-read-ready-byte control) 71)
                                     (let ((group
                                             (loop with value = 0
                                                   for byte = (%pty-read-ready-byte control)
                                                   while (and (integerp byte) (<= 48 byte 57))
                                                   do (setf value (+ (* value 10) (- byte 48)))
                                                   finally (return (and (eql byte 10) value)))))
                                       (when (and groups group (plusp group))
                                         (sb-ext:atomic-push group (car groups)))
                                       (when (and (eql (%pty-read-ready-byte control) 82)
                                                  (eql (%pty-read-ready-byte control) 73))
                                         (funcall hook))))
                                (progn
                                  (setf (native-process-machine-supervisor-finished-p process) t)
                                  (ignore-errors (sb-posix:close control)))))
                            :name "nshell machine PTY observer"))) (sb-ext:atomic-push thread (car *machine-input-observers*)))))
                 (setf read-fd nil master nil complete t)
                 (values process transferred)))
          (unless complete
            (when process
              (ignore-errors (%terminate-process process))
              (ignore-errors (process-close process)))
            (when read-fd (ignore-errors (sb-posix:close read-fd)))
            (when write-fd (ignore-errors (sb-posix:close write-fd)))
            (when master (ignore-errors (sb-posix:close master)))
            (when slave (ignore-errors (sb-posix:close slave))))))))

  (defun %spawn-in-own-process-group (resolved-cmd args environment input output
                                      &key (error nil error-supplied-p)
                                           input-source-owned-p machine-supervisor-p)
    (let ((supervisor (and machine-supervisor-p *machine-input-wait-hook*
                           (current-environment-value "NSHELL_PTY_MACHINE_SUPERVISOR"))))
      (flet ((ordinary ()
               (if error-supplied-p
                   (%spawn-external-command resolved-cmd args environment
                                            :input input :output output :error error
                                            :process-group :new
                                            :input-source-owned-p input-source-owned-p)
                   (%spawn-external-command resolved-cmd args environment
                                            :input input :output output
                                            :process-group :new
                                            :input-source-owned-p input-source-owned-p))))
        (if (and supervisor (plusp (length supervisor)))
            (handler-case
                (progn
                  (unless (executable-file-p supervisor)
                    (error (quote machine-supervisor-startup-error)
                           :reason "supervisor executable is unavailable"))
                  (%spawn-machine-supervised
                   supervisor resolved-cmd args environment input output
                   (if error-supplied-p error
                       (if *redirected-stderr* *error-output* :output))
                   input-source-owned-p))
              (machine-supervisor-startup-error (condition)
                (setf *machine-supervisor-last-diagnostic*
                      (machine-supervisor-startup-reason condition))
                (ordinary)))
            (ordinary))))))
(defun run-shell-command (command arguments environment)
  "Run COMMAND through /bin/sh with its argument vector and stdio preserved."
  (check-type command string)
  (check-type arguments list)
  (check-type environment list)
  (let ((process
          (%spawn-external-command
           "/bin/sh"
           (cons "-c" (cons command arguments))
           environment
           :input t
           :output t
           :error t
           :process-group :new)))
    (unwind-protect
         (progn
           (process-wait process)
           (process-exit-status-code process))
      (process-close process))))
