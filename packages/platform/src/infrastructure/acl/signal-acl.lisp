(in-package #:nshell.infrastructure.acl)


(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix))

(defvar *shell-pgid* 0)
(defvar *foreground-pgid* 0)
(defvar *terminal-resized* nil)
(defvar *children-changed* nil)

(defvar *pending-shell-termination-signal* nil)

(defun os-signal->domain (os-signal)
  (let ((sig-map `((:sigint . ,sb-unix:sigint)
                   (:sigterm . ,sb-unix:sigterm)
                   (:sigtstp . ,sb-unix:sigtstp)
                   (:sigcont . ,sb-unix:sigcont)
                   (:sigchld . ,sb-unix:sigchld)
                   (:sigwinch . ,sb-unix:sigwinch))))
    (let ((num (cdr (assoc os-signal sig-map))))
      (when num (nshell.domain.signals:make-signal os-signal num)))))

(defun domain-signal->os (domain-signal)
  (nshell.domain.signals:signal-name domain-signal))

(defun %signal-number (signal)
  (cond
    ((integerp signal) signal)
    ((keywordp signal)
     (ecase signal
       (:sighup sb-unix:sighup)
       (:sigint sb-unix:sigint)
       (:sigquit sb-unix:sigquit)
       (:sigill sb-unix:sigill)
       (:sigtrap sb-unix:sigtrap)
       (:sigbus sb-unix:sigbus)
       (:sigfpe sb-unix:sigfpe)
       (:sigkill sb-unix:sigkill)
       (:sigusr1 sb-unix:sigusr1)
       (:sigsegv sb-unix:sigsegv)
       (:sigusr2 sb-unix:sigusr2)
       (:sigpipe sb-unix:sigpipe)
       (:sigalrm sb-unix:sigalrm)
       (:sigterm sb-unix:sigterm)
       (:sigstop sb-unix:sigstop)
       (:sigtstp sb-unix:sigtstp)
       (:sigcont sb-unix:sigcont)
       (:sigchld sb-unix:sigchld)
       (:sigttin sb-unix:sigttin)
       (:sigttou sb-unix:sigttou)
       (:sigwinch sb-unix:sigwinch)))
    ((nshell.domain.signals:signal-p signal)
     (%signal-number (nshell.domain.signals:signal-name signal)))
    (t
     (error "Unsupported signal designator: ~s" signal))))

(defun kill-process (pid signal)
  "Send SIGNAL to PID. Negative PID values target process groups."
  (let ((number (%signal-number signal)))
    #+darwin
    (when (= number sb-unix:sigcont)
      (%await-stop-completion pid))
    (sb-posix:kill pid number)))

(defun process-stop-signal-p (signal)
  "Return T when SIGNAL stops a process rather than terminating it."
  (let ((number (ignore-errors (%signal-number signal))))
    (and number
         (not (null (member number (list sb-unix:sigstop sb-unix:sigtstp)
                             :test #'=))))))

(defun process-continue-signal-p (signal)
  "Return T when SIGNAL continues a stopped process."
  (let ((number (ignore-errors (%signal-number signal))))
    (and number (= number sb-unix:sigcont))))

(defun %foreground-process-group-target ()
  (when (and (integerp *foreground-pgid*)
             (plusp *foreground-pgid*)
             (/= *foreground-pgid* *shell-pgid*))
    *foreground-pgid*))

(defun %send-process-group-signal (pgid signal)
  (kill-process (- pgid) signal))

(defun %signal-foreground-process-group (signal)
  (let ((pgid (%foreground-process-group-target)))
    (when pgid
      (handler-case
          (%send-process-group-signal pgid signal)
        (error ()
          (setf *foreground-pgid* 0)))
      pgid)))

(defun shell-sigint-handler (signal info context)
  "Forward SIGINT to the foreground process group without killing the shell."
  (declare (ignore signal info context))
  (%signal-foreground-process-group sb-unix:sigint)
  (request-evaluation-interrupt))

(defun shell-sigtstp-handler (signal info context)
  "Ignore SIGTSTP while a foreground child runs, otherwise suspend the shell."
  (declare (ignore signal info context))
  (when (%foreground-process-group-target)
    ;; A foreground child is registered behind a wait that cannot observe a
    ;; stop. Forwarding SIGTSTP there would wedge that wait, so Ctrl-Z is
    ;; deliberately dropped on this synchronous fallback path.
    (return-from shell-sigtstp-handler))
  (unless (%signal-foreground-process-group sb-unix:sigtstp)
    ;; Swallowed deliberately, and -- unlike the REPL's cleanup path, which
    ;; reports -- silently. This runs asynchronously on top of whatever the
    ;; shell was doing, so writing a diagnostic could re-enter a stream this
    ;; same thread already holds, and a condition escaping a handler unwinds
    ;; arbitrary interrupted code. Both are worse than the failure itself:
    ;; stopping with the terminal still raw is recoverable, because the parent
    ;; shell reinstates its own settings and the key wait re-enables raw mode
    ;; on resume.
    (ignore-errors (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t))
    (sb-sys:enable-interrupt sb-unix:sigtstp :default)
    ;; SBCL runs a handler with SIGTSTP blocked. The shell has to stop before
    ;; the handler is back, which would otherwise get this same signal.
    (sb-sys:with-interrupts
      (kill-process (current-process-id) sb-unix:sigtstp))
    (sb-sys:enable-interrupt sb-unix:sigtstp #'shell-sigtstp-handler)))

(defun %refresh-sbcl-process-statuses ()
  "Let SBCL update process objects before notifying the shell job monitor."
  (sb-impl::get-processes-status-changes))

(defun shell-sigchld-handler (signal info context)
  "Refresh SBCL process objects and record that child state changed."
  (declare (ignore signal info context))
  (%refresh-sbcl-process-statuses)
  (setf *children-changed* t))

(defun shell-sigwinch-handler (signal info context)
  "Record terminal resize events for the main loop."
  (declare (ignore signal info context))
  (setf *terminal-resized* t))

(defun consume-terminal-resize-p ()
  "Return and clear the pending terminal resize notification."
  (prog1 *terminal-resized*
    (setf *terminal-resized* nil)))

(defun consume-children-changed-p ()
  "Return and clear the pending child-process notification."
  (prog1 *children-changed*
    (setf *children-changed* nil)))

(defun send-hangup-to-children ()
  "Send SIGHUP and then SIGCONT, once per target, to every unreaped child that
was not disowned, and to the foreground group when it is none of theirs. A child
that joined its group after the group's turn gets them alone. Does nothing
without a termination monitor. Safe to call from a signal handler."
  (let ((monitor *termination-monitor*))
    (when monitor
      (let* ((own-pgid (sb-posix:getpgrp))
             (processes (registered-processes))
             (foreground (%foreground-process-group-target))
             ;; (TARGET . PIDS), with the known processes of a group target.
             (entries nil))
        (dolist (process processes)
          (let ((target (and (not (native-process-disowned-p process))
                             (%signal-target process own-pgid))))
            (when target
              (let ((entry (or (assoc target entries :test #'equal)
                               (first (push (list target) entries)))))
                (when (eq :group (car target))
                  (push (native-process-pid process) (cdr entry)))))))
        (when (and foreground
                   (not (find foreground processes :key #'native-process-pgid)))
          (push (list (cons :group foreground)) entries))
        (loop for (group-or-process . pids) in entries do
          (dolist (target (claim-hangup-targets monitor group-or-process pids))
            (dolist (signal (list sb-unix:sighup sb-unix:sigcont))
              (ignore-errors
                (if (eq :group (car target))
                    (%send-process-group-signal (cdr target) signal)
                    (kill-process (cdr target) signal))))))))))

(defun request-shell-termination (signal)
  "Ask the session to end for SIGNAL: SIGHUP, which a lost terminal also is, or
SIGTERM. Safe to call from a signal handler."
  (sb-sys:without-interrupts
    (unless *pending-shell-termination-signal*
      (setf *pending-shell-termination-signal* signal)))
  (record-termination signal)
  (if (and *termination-monitor* (= signal sb-unix:sighup))
      (send-hangup-to-children)
      (%signal-foreground-process-group signal)))

(defun shell-sighup-handler (signal info context)
  (declare (ignore signal info context))
  (request-shell-termination sb-unix:sighup))

(defun shell-sigterm-handler (signal info context)
  (declare (ignore signal info context))
  (request-shell-termination sb-unix:sigterm))

(defun consume-shell-termination-status ()
  (let ((signal (prog1 *pending-shell-termination-signal*
                  (setf *pending-shell-termination-signal* nil))))
    (when signal (+ 128 signal))))

(defun install-signal-handlers ()
  "Install shell signal handlers for job-control aware interactive operation."
  (setf *shell-pgid* (current-process-id)
        *pending-shell-termination-signal* nil)
  (sb-sys:enable-interrupt sb-unix:sighup (function shell-sighup-handler))
  (sb-sys:enable-interrupt sb-unix:sigint (function shell-sigint-handler))
  (sb-sys:enable-interrupt sb-unix:sigterm (function shell-sigterm-handler))
  (sb-sys:enable-interrupt sb-unix:sigtstp (function shell-sigtstp-handler))
  (sb-sys:enable-interrupt sb-unix:sigchld (function shell-sigchld-handler))
  (sb-sys:enable-interrupt sb-unix:sigwinch (function shell-sigwinch-handler))
  ;; SBCL does not defer SIGCONT, so a Lisp handler for it would run in the
  ;; middle of an allocation and corrupt the heap. The key wait puts raw mode
  ;; back instead; see REASSERT-RAW-MODE.
  (sb-sys:enable-interrupt sb-unix:sigcont :default)
  (sb-sys:enable-interrupt sb-unix:sigttou :ignore)
  (sb-sys:enable-interrupt sb-unix:sigttin :ignore)
  t)
