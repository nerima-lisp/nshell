(in-package #:nshell.presentation)

(defvar *interactive-output-collector* nil)
(defvar *interactive-output-enabled-p* nil)
(defvar *interactive-output-private-p* nil)
(defvar *interactive-output-active-p* nil)

(defun %call-with-interactive-output-collection (thunk)
  (when (and *interactive-output-enabled-p* (null *interactive-output-collector*))
    (setf *interactive-output-collector*
          (nshell.feature.machine:make-interactive-output-collector
           :private-p *interactive-output-private-p*)))
  (if (or *interactive-output-active-p* (null *interactive-output-collector*))
      (funcall thunk)
      (let ((*interactive-output-active-p* t)
            (initial-denylist-values
              (%assistant-environment-denylist-values
               (nshell.domain.environment:env-bindings (ensure-environment)))))
        (nshell.feature.machine:interactive-output-begin *interactive-output-collector*)
        (unwind-protect (funcall thunk)
          (unless (or *interactive-output-private-p*
                      (nshell.feature.machine:interactive-output-finish
                       *interactive-output-collector*
                       :denylist-values
                       (append initial-denylist-values
                               (%assistant-environment-denylist-values
                                (nshell.domain.environment:env-bindings (ensure-environment))))))
            (format *error-output* "nshell: could not save command output~%"))))))

(defclass repl-collector-stream (sb-gray:fundamental-character-output-stream)
  ((target :initarg :target :reader repl-collector-stream-target)
   (kind :initarg :kind :reader repl-collector-stream-kind)
   (collector :initarg :collector :accessor repl-collector-stream-collector)))

(defun %repl-lisp-diagnostic-stream ()
  (if (and *interactive-output-active-p* *interactive-output-collector*)
      (make-instance 'repl-collector-stream :target *standard-output*
                     :kind :stderr :collector *interactive-output-collector*)
      *standard-output*))

(defmethod sb-gray:stream-write-char ((stream repl-collector-stream) character)
  (let ((text (string character)))
    (nshell.infrastructure.acl:write-string-with-raw-bytes
     text (repl-collector-stream-target stream))
    (let ((collector (repl-collector-stream-collector stream)))
      (when collector
        (nshell.feature.machine:interactive-output-append
         collector text :stream (repl-collector-stream-kind stream)))))
  character)

(defmethod sb-gray:stream-write-string ((stream repl-collector-stream) string
                                        &optional (start 0) end)
  (let ((end (or end (length string))))
    (nshell.infrastructure.acl:write-string-with-raw-bytes
     string (repl-collector-stream-target stream) :start start :end end)
    (let ((collector (repl-collector-stream-collector stream)))
      (when collector
        (nshell.feature.machine:interactive-output-append
         collector (subseq string start end) :stream (repl-collector-stream-kind stream)))))
  string)

(defmethod sb-gray:stream-force-output ((stream repl-collector-stream))
  (force-output (repl-collector-stream-target stream)))

(defmethod sb-gray:stream-finish-output ((stream repl-collector-stream))
  (finish-output (repl-collector-stream-target stream)))

(defun %call-with-repl-command-output-collection (thunk)
  (%call-with-interactive-output-collection
   (lambda ()
     (let* ((stream (when *interactive-output-collector*
                      (make-instance 'repl-collector-stream :target *error-output*
                                     :kind :stderr :collector *interactive-output-collector*)))
            (*error-output* (or stream *error-output*)))
       (unwind-protect (funcall thunk)
         (when stream (setf (repl-collector-stream-collector stream) nil)))))))

(defvar *repl-shell-function-registry-owner* nil)
  (defvar *repl-shell-function-registry* nil)
  (defvar *repl-migration-warning-state* nil)
  (defun %repl-shell-function-registry ()
    (unless (eq *repl-shell-function-registry-owner* *functions*)
      (setf *repl-shell-function-registry-owner* *functions*
            *repl-shell-function-registry*
            (nshell.application:make-shell-function-registry)
            *repl-migration-warning-state*
            (cons (sb-thread:make-mutex :name "migration warnings")
                  (make-hash-table :test (function equal)))))
    *repl-shell-function-registry*)
  (defun %make-repl-shell-context ()
    (let* ((registry (%repl-shell-function-registry))
           (context
             (nshell.application:make-shell-context
              :history *history*
              :config *config*
              :knowledge-base *kb*
              :environment (ensure-environment)
              :filesystem *repl-filesystem*
              :job-monitor nshell.application:*job-monitor*
              :alias-table *aliases*
              :abbreviation-table *abbreviations*
              :function-table *functions*
              :function-source-table *function-sources*
              :shell-function-registry registry
              :execution-strategy :os-pipes
              :running *running*
              :pipefail-p *pipefail*
              :last-exit-code *last-exit-code*
              :input-state *input-state*
              :process-registry *proc-registry*
              :migration-warning-state *repl-migration-warning-state*)))
      (setf (nshell.application:shell-function-registry-lookup-miss-hook
             registry)
            (lambda (ignored-registry canonical-key)
              (declare (ignore ignored-registry))
              (funcall
               (symbol-function
                (find-symbol "%AUTOLOAD-SHELL-FUNCTION-FROM-DIRECTORY"
                             "NSHELL.APPLICATION"))
               context canonical-key)))
      context))

(defun %repl-external-command-available-p (command)
  (multiple-value-bind (kind path)
      (nshell.application:resolve-command-path
       (%make-repl-shell-context) command)
    (and (eq kind :path) path)))

(defun %sync-repl-shell-context (context code)
  (setf *environment* (nshell.application:shell-context-environment context)
        *aliases* (nshell.application:shell-context-alias-table context)
        *abbreviations* (nshell.application:shell-context-abbreviation-table context)
        *functions* (nshell.application:shell-context-function-table context)
        *function-sources* (nshell.application:shell-context-function-source-table context)
        *running* (nshell.application:shell-context-running context)
        *pipefail* (nshell.application:shell-context-pipefail-p context)
        *last-exit-code* code
        *input-state* (nshell.application:shell-context-input-state context))
  code)

(defun %terminal-lost-p ()
  "Return true when the session has been asked to end or its terminal is gone,
and record the latter as a SIGHUP."
  (let ((monitor nshell.infrastructure.acl:*termination-monitor*))
    (when monitor
      (or (nshell.infrastructure.acl:termination-monitor-record monitor)
          (let ((probe (nshell.infrastructure.acl:termination-monitor-terminal-lost-p
                        monitor)))
            (when (and probe (funcall probe))
              (nshell.infrastructure.acl:request-shell-termination
               sb-unix:sighup)
              t))))))

(defun %call-unless-terminal-lost (operations)
  "Call OPERATIONS, which act on the terminal, and return true. Return NIL
without an error when the terminal is lost before or while they run."
  (unless (%terminal-lost-p)
    (handler-case (progn (funcall operations) t)
      (error (condition)
        (unless (%terminal-lost-p)
          (error condition))
        nil))))

(defun %leave-raw-mode-for-child ()
  (when (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
    (nshell.infrastructure.terminal:ansi-disable-sgr-mouse)
    (nshell.infrastructure.terminal:ansi-disable-bracketed-paste)
    (nshell.infrastructure.terminal:ansi-disable-focus-reporting)
    (finish-output))
  (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t))

(defun %return-to-raw-mode-after-child ()
  (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t)
  (nshell.infrastructure.terminal:enable-raw-mode)
  (when (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
    (nshell.infrastructure.terminal:ansi-enable-bracketed-paste)
    (nshell.infrastructure.terminal:ansi-enable-focus-reporting)
    (nshell.infrastructure.terminal:ansi-disable-sgr-mouse)
    (finish-output)))

;; A lost terminal must not replace the unwinding that is ending the session
;; with an error from restoring it, which user code could then swallow.
(defun %call-with-cooked-terminal (thunk)
  (unless (%call-unless-terminal-lost #'%leave-raw-mode-for-child)
    (nshell.infrastructure.acl:check-evaluation-termination))
  (unwind-protect (funcall thunk)
    (%call-unless-terminal-lost #'%return-to-raw-mode-after-child)))

(defvar *last-command-interrupted-p* nil
  "True when the last command was left by a Ctrl-C, or ended with one that no
check had acted on. The end of its scope forgets the request itself.")

(defun %call-interruptibly (thunk interrupted &rest options)
  "Call THUNK in an evaluation scope when the shell is interactive, so Ctrl-C
can leave it. INTERRUPTED and OPTIONS are as in CALL-WITH-EVALUATION-SCOPE.

A request no check acted on stays pending while an agent session is live: the
terminal is still cooked then, so a Ctrl-C meant for the key reader arrives as
a signal."
  (if *interactive-terminal-installed-p*
      (apply #'nshell.infrastructure.acl:call-with-evaluation-scope
             thunk interrupted
             (append options (list :keep-pending (lambda () *agent-session*))))
      (funcall thunk)))

(defun %run-repl-hooks-interruptibly (name &rest arguments)
  "Run NAME's hooks and return NIL. A Ctrl-C skips the hooks that remain, and
none starts once the session has been asked to end."
  (unless (nshell.infrastructure.acl:termination-exit-status)
    (%call-interruptibly
     (lambda ()
       (apply #'nshell.application:run-shell-hooks name arguments)
       nil)
     (lambda (signal)
       (declare (ignore signal))
       nil))))

(defun %execute-with-repl-shell-context (thunk)
  (let ((context (%make-repl-shell-context))
        (nshell.application:*foreground-terminal-runner*
          (and *interactive-terminal-installed-p*
               (interactive-stream-p *standard-input*)
               (interactive-stream-p *standard-output*)
               #'%call-with-cooked-terminal)))
    (%call-with-interactive-output-collection
     (lambda ()
       (let* ((collector-stream
                (when *interactive-output-collector*
                  (make-instance 'repl-collector-stream :target *standard-output*
                                 :kind :stdout :collector *interactive-output-collector*)))
              (error-stream
                (when (and *interactive-output-collector*
                           (not (typep *error-output* 'repl-collector-stream)))
                  (make-instance 'repl-collector-stream :target *error-output*
                                 :kind :stderr :collector *interactive-output-collector*)))
              (nshell.application::*exec-terminal-output*
                (and nshell.application:*foreground-terminal-runner* collector-stream
                     (cons collector-stream *standard-output*)))
              (nshell.application::*exec-terminal-error*
                (and nshell.application:*foreground-terminal-runner*
                     (cond (error-stream (cons error-stream *error-output*))
                           ((typep *error-output* 'repl-collector-stream)
                            (cons *error-output*
                                  (repl-collector-stream-target *error-output*))))))
              (*standard-output* (or collector-stream *standard-output*))
              (*error-output* (or error-stream *error-output*)))
         (unwind-protect
              (multiple-value-bind (output code)
                  (%call-interruptibly
                   (lambda () (funcall thunk context))
                   (lambda (signal)
                     ;; The evaluator records $status as it goes, so a command
                     ;; it was thrown out of has not recorded one.
                     (let ((code (+ 128 signal)))
                       (nshell.application::%record-last-exit-code context code)
                       (values nil code)))
                   :before-unwind
                   (lambda ()
                     ;; A hung-up terminal takes no output.
                     (unless (nshell.infrastructure.acl:hangup-recorded-p)
                       (ignore-errors
                         (nshell.application:flush-pending-captured-output))))
                   :on-end
                   (lambda (interrupted-p)
                     (when interrupted-p
                       (setf *last-command-interrupted-p* t))))
                (%sync-repl-shell-context context (or code 0))
                (when output
                  (nshell.infrastructure.acl:write-string-with-raw-bytes output *standard-output*))
                (values output (or code 0)))
           (when collector-stream
             (setf (repl-collector-stream-collector collector-stream) nil))
           (when error-stream
             (setf (repl-collector-stream-collector error-stream) nil))))))))

(defmacro %with-repl-shell-context ((context) &body body)
  `(%execute-with-repl-shell-context
    (lambda (,context)
      ,@body)))
