;;; Explicit OS boundaries for the REPL edge.
;;;
;;; nshell's domain and application layers are pure, but the presentation edge
;;; still reaches the outside world for a handful of effects: the prompt reads
;;; the hostname and working directory, and command timing reads a monotonic
;;; clock.  `repl-boundaries` holds one function per effect.
;;;
;;; A single `repl-boundaries` is created at session start (`make-real-boundary-
;;; context`) and bound to `*boundaries*`.  It defaults to the real host
;;; implementations, so behavior is unchanged; tests bind `*boundaries*` to a
;;; `repl-boundaries` whose functions return fixed values to make the prompt and
;;; timing deterministic without touching the machine.
(in-package #:nshell.presentation)

(defstruct (repl-boundaries
            (:constructor make-repl-boundaries
                (&key (hostname-fn #'host-kit:hostname)
                      (directory-fn #'nshell.infrastructure.acl:current-working-directory)
                      (monotonic-fn #'get-internal-real-time))))
  "Functions of no arguments for the REPL edge's host effects: the hostname
string (or NIL), the working directory pathname, and a monotonic tick in
internal-time-units."
  hostname-fn
  directory-fn
  monotonic-fn)

(defvar *boundaries* nil
  "The active `repl-boundaries` for this REPL session, or NIL to fall back to
freshly-constructed real boundaries.")

(defun make-real-boundary-context ()
  "Construct the boundaries for prompt and command-timing effects."
  (make-repl-boundaries))

(defun %boundaries ()
  "Return `*boundaries*`, so callers stay safe even before it is initialized."
  (or *boundaries* (make-repl-boundaries)))

(defun boundary-hostname ()
  "Current hostname via the hostname boundary, defaulting to \"localhost\"."
  (or (funcall (repl-boundaries-hostname-fn (%boundaries))) "localhost"))

(defun boundary-current-directory ()
  "Current working directory namestring, falling back to shell PWD when getcwd fails."
  (handler-case
      (sb-ext:native-namestring (funcall (repl-boundaries-directory-fn (%boundaries))))
    (error (condition)
      (let ((pwd (nshell.domain.environment:env-get
                  (ensure-environment) "PWD")))
        (if pwd
            (progn
              (format *error-output*
                      "nshell: warning: could not determine the current directory (~a); using PWD=~a~%"
                      condition pwd)
              pwd)
            (error condition))))))

(defun boundary-monotonic ()
  "Monotonic tick from the clock boundary (internal-time-units for the real
clock), used to measure command duration."
  (funcall (repl-boundaries-monotonic-fn (%boundaries))))
