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

(defun %make-repl-pty-relay-hooks (collector)
  (let ((job (nshell.feature.machine::interactive-output-detach collector))
        (lock (sb-thread:make-mutex :name "relay output"))
        (foreground-p t)
        (stopped-p nil)
        (denylist-values
          (%assistant-environment-denylist-values
           (nshell.domain.environment:env-bindings (ensure-environment)))))
    (list
     :output (lambda (octets)
               (let ((text (nshell.util:octets-to-string octets)))
                 (sb-thread:with-mutex (lock)
                   (nshell.feature.machine::interactive-output-mark-merged job)
                   (nshell.feature.machine:interactive-output-append job text)
                   (when foreground-p
                     (nshell.feature.machine::interactive-output-mark-merged collector)
                     (nshell.feature.machine:interactive-output-append collector text)))))
     :background (lambda ()
                   (sb-thread:with-mutex (lock)
                     (nshell.feature.machine::interactive-output-skip-finish collector)
                     (setf foreground-p nil stopped-p t)))
     :foreground (lambda ()
                   (sb-thread:with-mutex (lock)
                     (nshell.feature.machine::interactive-output-skip-finish collector)
                     (setf foreground-p t)))
     :finish (lambda ()
               (sb-thread:with-mutex (lock)
                 (when stopped-p
                   (nshell.feature.machine::interactive-output-publish
                    collector job :denylist-values
                    (append denylist-values
                            (%assistant-environment-denylist-values
                             (nshell.domain.environment:env-bindings (ensure-environment)))))))))))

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

(defun %call-with-cooked-terminal (thunk)
  (when (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
    (let ((*standard-output* (if (typep *standard-output* 'repl-collector-stream)
                                 (repl-collector-stream-target *standard-output*)
                                 *standard-output*)))
      (nshell.infrastructure.terminal:ansi-disable-sgr-mouse)
      (nshell.infrastructure.terminal:ansi-disable-bracketed-paste)
      (nshell.infrastructure.terminal:ansi-disable-focus-reporting)
      (finish-output)))
  (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t)
  (unwind-protect (funcall thunk)
    (nshell.infrastructure.terminal:restore-terminal-mode
     0 :preserve-snapshot-p t)
    (nshell.infrastructure.terminal:enable-raw-mode)
    (when (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
      (let ((*standard-output* (if (typep *standard-output* 'repl-collector-stream)
                                   (repl-collector-stream-target *standard-output*)
                                   *standard-output*)))
        (nshell.infrastructure.terminal:ansi-enable-bracketed-paste)
        (nshell.infrastructure.terminal:ansi-enable-focus-reporting)
        (nshell.infrastructure.terminal:ansi-disable-sgr-mouse)
        (finish-output)))))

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
              (nshell.application::*foreground-pty-relay-factory*
                (and nshell.application:*foreground-terminal-runner*
                     *interactive-output-collector*
                     (not *interactive-output-private-p*)
                     (nshell.infrastructure.acl:current-executable-path)
                     (lambda () (%make-repl-pty-relay-hooks *interactive-output-collector*))))
              (*standard-output* (or collector-stream *standard-output*))
              (*error-output* (or error-stream *error-output*)))
         (unwind-protect
              (multiple-value-bind (output code)
                  (funcall thunk context)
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
