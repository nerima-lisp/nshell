;;;; The thread that ends an interactive session which cannot end by itself.
;;;;
;;;; A check at an evaluation point cannot reach a computation that never gets
;;;; to one, so this thread watches the terminal and the termination record on
;;;; its own. It uses only system calls: the main thread may be stuck holding a
;;;; stream's lock, and draining a terminal that takes no output never returns.
(in-package #:nshell.infrastructure.terminal)

(defconstant +watchdog-interval-seconds+ 0.25)
(defconstant +watchdog-deadline-seconds+ 4
  "How long after a request to end the session is ended by force.")

;; The values are the same on Linux and Darwin.
(defconstant +pollin+ #x001)
(defconstant +pollout+ #x004)
(defconstant +pollerr+ #x008)
(defconstant +pollhup+ #x010)
(defconstant +pollnval+ #x020)

(sb-alien:define-alien-type nil
  (sb-alien:struct nshell-pollfd
    (fd sb-alien:int)
    (events sb-alien:short)
    (revents sb-alien:short)))

(sb-alien:define-alien-routine ("poll" %poll) sb-alien:int
  (fds (* (sb-alien:struct nshell-pollfd)))
  (count sb-alien:unsigned-long)
  (timeout-milliseconds sb-alien:int))

(defun %poll-events (fd events)
  "Return the events of FD among EVENTS and the error events, without waiting."
  (sb-alien:with-alien ((entry (sb-alien:struct nshell-pollfd)))
    (setf (sb-alien:slot entry 'fd) fd
          (sb-alien:slot entry 'events) events
          (sb-alien:slot entry 'revents) 0)
    (if (plusp (%poll (sb-alien:addr entry) 1 0))
        (sb-alien:slot entry 'revents)
        0)))

(defun %terminal-hung-up-p (fd)
  ;; Darwin reports nothing when no event is asked for.
  (logtest (%poll-events fd (logior +pollin+ +pollout+))
           (logior +pollerr+ +pollhup+ +pollnval+)))

(defstruct (terminal-watch (:copier nil) (:predicate nil))
  "The terminal as it was before raw mode, through a descriptor of its own so
that a redirection of descriptor 0 does not move it."
  fd
  termios
  foreground-pgid
  (hangup-watched-p nil))

(defun capture-terminal-watch (foreground-pgid)
  "Return a TERMINAL-WATCH of descriptor 0, or NIL when it cannot be taken."
  (handler-case
      (let ((fd (sb-posix:fcntl 0 sb-posix:f-dupfd 200)))
        (sb-posix:fcntl fd sb-posix:f-setfd 1)
        (make-terminal-watch :fd fd
                             :termios (%read-termios fd)
                             :foreground-pgid foreground-pgid
                             ;; A descriptor that looks hung up from the start
                             ;; says nothing about the terminal.
                             :hangup-watched-p (not (%terminal-hung-up-p fd))))
    (error () nil)))

(defun %end-session (watch signal)
  (let ((fd (terminal-watch-fd watch))
        (pgid (terminal-watch-foreground-pgid watch)))
    (ignore-errors (%apply-termios fd (terminal-watch-termios watch)))
    (when (and pgid (plusp pgid))
      (ignore-errors (nshell.infrastructure.acl::%tcsetpgrp fd pgid)))
    (ignore-errors
      (when (and (terminal-control-sequences-supported-p)
                 (= +pollout+ (%poll-events 1 +pollout+)))
        (let ((modes (format nil "~c[?1006l~c[?1000l~a~c[?1004l"
                             #\Esc #\Esc
                             (cl-tty-kit:ansi-disable-bracketed-paste)
                             #\Esc)))
          (sb-unix:unix-write 1 (sb-ext:string-to-octets modes)
                              0 (length modes)))))
    (when (= signal sb-unix:sighup)
      (ignore-errors (nshell.infrastructure.acl:send-hangup-to-children)))
    (sb-ext:exit :code (+ 128 signal) :abort t)))

(defun %watch-terminal (monitor watch)
  (loop while (eq monitor nshell.infrastructure.acl:*termination-monitor*)
        do (let ((record (nshell.infrastructure.acl:termination-monitor-record
                          monitor))
                 (pause +watchdog-interval-seconds+))
             (cond
               (record
                (let ((remaining
                        (- +watchdog-deadline-seconds+
                           (/ (- (get-internal-real-time) (cdr record))
                              internal-time-units-per-second))))
                  (if (plusp remaining)
                      (setf pause (min pause remaining))
                      (%end-session watch (car record)))))
               ((and (terminal-watch-hangup-watched-p watch)
                     (%terminal-hung-up-p (terminal-watch-fd watch)))
                (ignore-errors
                  (nshell.infrastructure.acl:request-shell-termination
                   sb-unix:sighup))))
             (sleep pause)))
  (ignore-errors (sb-posix:close (terminal-watch-fd watch))))

(defun start-terminal-watchdog (monitor watch)
  "Watch WATCH's terminal and MONITOR's record on a thread that runs for as long
as MONITOR is the session's monitor."
  (setf (nshell.infrastructure.acl:termination-monitor-terminal-lost-p monitor)
        (and (terminal-watch-hangup-watched-p watch)
             (lambda () (%terminal-hung-up-p (terminal-watch-fd watch)))))
  (sb-thread:make-thread (lambda () (%watch-terminal monitor watch))
                         :name "nshell terminal watchdog"))
