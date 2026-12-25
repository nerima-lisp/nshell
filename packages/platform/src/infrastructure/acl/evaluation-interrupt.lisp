(in-package #:nshell.infrastructure.acl)

;;;; Interrupting an evaluation that never returns to the key reader.
;;;;
;;;; A Ctrl-C request is a count that only grows. Each evaluation scope keeps
;;;; the last count it acted on, so a request is never cleared and therefore
;;;; never lost between reading it and clearing it. A check that finds a newer
;;;; count throws the signal number to the scope. No condition is signalled, so
;;;; no handler in user code can swallow the unwinding.
;;;;
;;;; The first Ctrl-C of a scope does not cut a cleanup form of the user's
;;;; UNWIND-PROTECT short: checks hold it until the cleanup form ends. The second
;;;; one leaves the cleanup form too.

(defvar *interrupt-requests* (list 0)
  "Holds in its CAR the number of interrupt requests so far. Only
REQUEST-EVALUATION-INTERRUPT writes it.")

(defvar *interrupt-requests-seen-by-repl* 0
  "The count the REPL thread last acted on outside any scope.")

(defstruct (evaluation-scope (:copier nil) (:predicate nil))
  "One interruptible stretch of evaluation, run by a single thread."
  (seen 0 :type fixnum)
  ;; The requests above BASE are the ones the scope itself has received. BASE
  ;; moves past a request that a screen inside the scope takes.
  (base 0 :type fixnum)
  ;; The last count a check held back in a cleanup form.
  (held 0 :type fixnum)
  ;; The count when a child last got the terminal, or NIL.
  (handed nil :type (or null fixnum))
  ;; True in a cleanup form of the user. The thread that waits for a pipeline
  ;; stage reads it in the stage's scope.
  (cleanup-p nil :type boolean)
  ;; A request to end the session leaves a scope once, so the user's cleanup
  ;; forms can still run commands.
  (termination-seen-p nil :type boolean)
  (unwinding-p nil :type boolean)
  ;; Ctrl-C belongs to the reader after the scope; see
  ;; DEFER-EVALUATION-INTERRUPT.
  (interrupt-deferred-p nil :type boolean)
  (before-unwind nil :type (or null function)))

(defvar *evaluation-scope* nil
  "The scope of the current thread, or NIL where a check does nothing. SBCL
threads do not inherit dynamic bindings, so background threads see NIL.")

;;;; Termination: SIGHUP, SIGTERM or a lost terminal.

(defstruct (termination-monitor (:copier nil) (:predicate nil))
  "What an interactive session records once it has been asked to end."
  ;; (SIGNAL . INTERNAL-REAL-TIME) of the first request, never cleared.
  (record nil :type (or null cons))
  ;; The targets SIGHUP has gone to, so that no caller sends it twice.
  (hangup-targets nil :type list)
  ;; A function that says whether the terminal is gone, or NIL while it is not
  ;; watched.
  (terminal-lost-p nil :type (or null function)))

(defvar *termination-monitor* nil
  "The monitor of the interactive session, or NIL. Set globally: signal
handlers run on whichever thread is at hand.")

(defun record-termination (signal)
  "Record SIGNAL as the request that ends the session, unless one is recorded."
  (let ((monitor *termination-monitor*))
    (when monitor
      (sb-ext:compare-and-swap (termination-monitor-record monitor)
                               nil
                               (cons signal (get-internal-real-time))))))

(declaim (inline termination-recorded-p))
(defun termination-recorded-p ()
  (let ((monitor *termination-monitor*))
    (and monitor (termination-monitor-record monitor) t)))

(defun termination-exit-status ()
  "Return the exit status of the recorded request to end, or NIL."
  (let* ((monitor *termination-monitor*)
         (record (and monitor (termination-monitor-record monitor))))
    (and record (+ 128 (car record)))))

(defun hangup-recorded-p ()
  "Return true when the session is ending because the terminal hung up."
  (let ((monitor *termination-monitor*))
    (and monitor
         (eql sb-unix:sighup (car (termination-monitor-record monitor))))))

(defun claim-hangup-targets (monitor target pids)
  "Note SIGHUP as sent to TARGET and return the list of targets to send it to:
TARGET the first time, and later the processes of PIDS, the known processes of a
group TARGET, that were not known before."
  (loop (let* ((sent (termination-monitor-hangup-targets monitor))
               (new-members
                 (loop for pid in pids
                       for member = (cons :process pid)
                       unless (member member sent :test #'equal)
                         collect member))
               (first-p (not (member target sent :test #'equal)))
               (claimed (if first-p (cons target new-members) new-members)))
          (when (null claimed)
            (return nil))
          (when (eq sent (sb-ext:compare-and-swap
                          (termination-monitor-hangup-targets monitor)
                          sent
                          (append claimed sent)))
            (return (if first-p (list target) new-members))))))

(declaim (inline interrupt-request-count))
(defun interrupt-request-count ()
  (the fixnum (car *interrupt-requests*)))

(defun request-evaluation-interrupt ()
  "Record one Ctrl-C request. Safe to call from a signal handler."
  (sb-ext:atomic-incf (car *interrupt-requests*)))

(defun %scope-spares-cleanup-p (scope count)
  "Return true while SCOPE runs a cleanup form that COUNT requests do not cut."
  (and (evaluation-scope-cleanup-p scope)
       (< (- count (evaluation-scope-base scope)) 2)))

(defun %scope-holds-interrupt-p (scope count)
  "Return true when SCOPE has a request that waits for a cleanup form to end."
  (and (/= count (evaluation-scope-seen scope))
       (%scope-spares-cleanup-p scope count)))

(defun evaluation-interrupt-held-p ()
  "Return true when the current scope has a Ctrl-C that waits for a cleanup form
to end."
  (let ((scope *evaluation-scope*))
    (and scope
         (%scope-holds-interrupt-p scope (interrupt-request-count)))))

(defun evaluation-scope-finishing-cleanup-p (scope)
  "Return true while SCOPE, which another thread may run, is in a cleanup form
that neither a second Ctrl-C nor a request to end the session cuts short."
  (and (%scope-spares-cleanup-p scope (interrupt-request-count))
       (not (termination-recorded-p))))

(defun enter-evaluation-cleanup ()
  "Note that the current scope enters a cleanup form of the user. Return what
LEAVE-EVALUATION-CLEANUP needs at its end."
  (let ((scope *evaluation-scope*))
    (when scope
      (shiftf (evaluation-scope-cleanup-p scope) t))))

(defun leave-evaluation-cleanup (outer)
  "Undo the ENTER-EVALUATION-CLEANUP that returned OUTER."
  (let ((scope *evaluation-scope*))
    (when scope
      (setf (evaluation-scope-cleanup-p scope) outer))))

(defun consume-sigint-received-p ()
  "Return true when an interrupt request is pending for the caller, the current
scope or else the REPL, and mark it as acted on. A request that waits for a
cleanup form to end is not the caller's and stays."
  (let ((count (interrupt-request-count))
        (scope *evaluation-scope*))
    (if scope
        (let* ((seen (evaluation-scope-seen scope))
               (held (evaluation-scope-held scope))
               (new (- count (max seen held))))
          (when (plusp new)
            (incf (evaluation-scope-base scope) new)
            (if (> held seen)
                (setf (evaluation-scope-held scope) count)
                (setf (evaluation-scope-seen scope) count))
            t))
        (prog1 (/= count *interrupt-requests-seen-by-repl*)
          (setf *interrupt-requests-seen-by-repl* count)))))

(defun note-child-interrupt ()
  "Count the death by SIGINT of a child that owned the terminal as one request,
unless a request is already pending. In a cleanup form a held request may be
pending, so what counts there is whether one came since the child got the
terminal. Does nothing outside a scope."
  (let ((scope *evaluation-scope*))
    (when (and scope
               (= (interrupt-request-count)
                  (or (and (evaluation-scope-cleanup-p scope)
                           (evaluation-scope-handed scope))
                      (evaluation-scope-seen scope))))
      (request-evaluation-interrupt))))

(defun forward-pending-interrupt (pgid)
  "Send SIGINT to PGID, which Ctrl-C now reaches, when the current scope has a
request it has not acted on: that one arrived before PGID was there to take it,
and a wait for it would otherwise last until it ends by itself. A request that
waits for a cleanup form to end is not for the commands of that form."
  (let ((scope *evaluation-scope*))
    (when scope
      (let ((count (interrupt-request-count)))
        (setf (evaluation-scope-handed scope) count)
        (when (and (/= count (evaluation-scope-seen scope))
                   (not (%scope-holds-interrupt-p scope count)))
          (ignore-errors (sb-posix:killpg pgid sb-unix:sigint)))))))

(defun evaluation-unwinding-p ()
  "Return true while the current scope is being left."
  (let ((scope *evaluation-scope*))
    (and scope (evaluation-scope-unwinding-p scope))))

(defun make-stage-evaluation-scope-caller ()
  "Return a function of THUNK and INTERRUPTED for a thread that evaluates on
behalf of the current scope. It calls THUNK in a scope of its own that starts
from what the current scope has acted on, so a request the caller leaves for
first still reaches the thread. When a check leaves that scope, it returns the
values of INTERRUPTED, a function of the signal number. Without a current scope
it just calls THUNK. The second value is the scope of the thread, or NIL."
  (let* ((parent *evaluation-scope*)
         (scope (and parent
                     (make-evaluation-scope
                      :seen (evaluation-scope-seen parent)
                      :base (evaluation-scope-base parent)
                      :held (evaluation-scope-held parent)
                      :cleanup-p (evaluation-scope-cleanup-p parent)
                      :termination-seen-p
                      (evaluation-scope-termination-seen-p parent)))))
    (values (lambda (thunk interrupted)
              (if scope
                  (block returned
                    (funcall interrupted
                             (catch scope
                               (return-from returned
                                 (let ((*evaluation-scope* scope))
                                   (funcall thunk))))))
                  (funcall thunk)))
            scope)))

(defun make-interrupt-forwarder (pgid)
  "Return a function to call while waiting for the process group PGID, which the
terminal's Ctrl-C does not reach, or NIL outside a scope. Each call that finds a
new request sends SIGINT and then SIGCONT: a child stopped by reading the
terminal acts on a caught SIGINT only once it is continued. A request that waits
for a cleanup form to end is not new."
  (let ((scope *evaluation-scope*))
    (when scope
      (let ((forwarded (let ((count (interrupt-request-count)))
                         (if (%scope-holds-interrupt-p scope count)
                             count
                             (evaluation-scope-seen scope)))))
        (lambda ()
          (let ((count (interrupt-request-count)))
            (when (/= count forwarded)
              (setf forwarded count)
              (ignore-errors (sb-posix:killpg pgid sb-unix:sigint))
              (ignore-errors (kill-process (- pgid) sb-unix:sigcont)))))))))

(defun %unwind-evaluation-scope (scope signal)
  (setf (evaluation-scope-unwinding-p scope) t)
  (let ((before-unwind (evaluation-scope-before-unwind scope)))
    (when before-unwind
      (funcall before-unwind)))
  (throw scope signal))

(defun %check-evaluation-scope-termination (scope)
  (let ((monitor *termination-monitor*))
    (when monitor
      (let ((record (termination-monitor-record monitor)))
        (when (and record (not (evaluation-scope-termination-seen-p scope)))
          (setf (evaluation-scope-termination-seen-p scope) t)
          (%unwind-evaluation-scope scope (car record)))))))

(defun %check-evaluation-scope (scope)
  (%check-evaluation-scope-termination scope)
  (let ((count (interrupt-request-count)))
    (when (and (/= count (evaluation-scope-seen scope))
               (not (evaluation-scope-interrupt-deferred-p scope)))
      (cond
        ((%scope-holds-interrupt-p scope count)
         (setf (evaluation-scope-held scope) count)
         nil)
        (t
         ;; Seen before the THROW, so a check in a cleanup form that the THROW
         ;; runs does not leave for the same request.
         (setf (evaluation-scope-seen scope) count)
         (%unwind-evaluation-scope scope sb-unix:sigint))))))

(defun defer-evaluation-interrupt ()
  "Leave the current scope's Ctrl-C to the reader that follows it: checks in the
scope stop acting on it, until BEGIN-EVALUATION-STEP. A request to end the
session still leaves the scope. Does nothing outside a scope."
  (let ((scope *evaluation-scope*))
    (when scope
      (setf (evaluation-scope-interrupt-deferred-p scope) t))))

(defun check-evaluation-termination ()
  "Leave the current scope when the session has been asked to end and this scope
has not been left for that. Ctrl-C does not count: this is the check for waits
on a child that owns it."
  (let ((scope *evaluation-scope*))
    (when scope
      (%check-evaluation-scope-termination scope))))

(declaim (inline check-evaluation-interrupt))
(defun check-evaluation-interrupt ()
  "Leave the current scope when it has a Ctrl-C it has not acted on, or the
session has been asked to end. Otherwise return NIL."
  (let ((scope *evaluation-scope*))
    ;; Compiled loops of the user run this at every turn, so only a request pays
    ;; for a call.
    (when (and scope
               (or (/= (interrupt-request-count) (evaluation-scope-seen scope))
                   (termination-recorded-p)))
      (%check-evaluation-scope scope))))

(declaim (inline begin-evaluation-step))
(defun begin-evaluation-step ()
  "Check for an interrupt where the evaluation goes on to another command or
form. That ends an earlier DEFER-EVALUATION-INTERRUPT: the reader does not follow
yet, so Ctrl-C is for what runs now."
  (let ((scope *evaluation-scope*))
    (when (and scope (evaluation-scope-interrupt-deferred-p scope))
      (setf (evaluation-scope-interrupt-deferred-p scope) nil)))
  (check-evaluation-interrupt))

(defun call-with-evaluation-scope (thunk interrupted
                                   &key keep-pending before-unwind on-end)
  "Call THUNK, on the REPL thread, inside a new scope and return its values.
When a check leaves the scope, return instead the values of INTERRUPTED, a
function of the signal number. Inside an existing scope, just call THUNK.

At the end of the scope the REPL forgets every request made so far, so none
stops a later command. When THUNK returns normally and KEEP-PENDING, a
function of no arguments, returns true, pending requests stay for the next
reader instead. ON-END is called with true when the scope was left or
a request was still pending. BEFORE-UNWIND runs where a check decides to
leave, while the dynamic bindings of that place still hold."
  (if *evaluation-scope*
      (funcall thunk)
      (let ((scope (make-evaluation-scope
                    :seen *interrupt-requests-seen-by-repl*
                    :base *interrupt-requests-seen-by-repl*
                    :held *interrupt-requests-seen-by-repl*
                    :before-unwind before-unwind))
            (completed-p nil))
        (unwind-protect
             (funcall interrupted
                      (catch scope
                        (return-from call-with-evaluation-scope
                          (let ((*evaluation-scope* scope))
                            (multiple-value-prog1 (funcall thunk)
                              (setf completed-p t))))))
          (when on-end
            (funcall on-end
                     (or (evaluation-scope-unwinding-p scope)
                         (and (not (evaluation-scope-interrupt-deferred-p scope))
                              (/= (interrupt-request-count)
                                  (evaluation-scope-seen scope))))))
          (unless (and completed-p keep-pending (funcall keep-pending))
            (setf *interrupt-requests-seen-by-repl*
                  (interrupt-request-count)))))))
