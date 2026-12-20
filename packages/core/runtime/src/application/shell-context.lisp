;;; Shell context - dependency container for the running shell.
;;;
;;; This struct is intentionally a simple composition data object.  The
;;; composition root builds it from infrastructure and domain services; callers
;;; receive the context instead of constructing dependencies themselves.
(in-package #:nshell.application)

(defvar *foreground-terminal-runner* nil)
(defvar *foreground-pty-relay-factory* nil)
(defvar *exec-terminal-output* nil)
(defvar *exec-terminal-error* nil)

(defvar *interactive-output-reader* nil)
(defvar *interactive-error-reader* nil)
(defvar *interactive-clipboard-writer* nil)
(defvar *interactive-view-handler* nil)

(defun last-command-output-tail ()
  (let ((text (and *interactive-error-reader*
                   (funcall *interactive-error-reader* 1))))
    (when (and (stringp text) (plusp (length text)))
      (let ((lines (loop with length = (length text)
                         for start = 0 then end
                         for end = (let ((newline (position #\Newline text :start start)))
                                     (if newline (1+ newline) length))
                         while (< start length)
                         collect (subseq text start end))))
        (format nil "~{~a~}" (last lines 10))))))

(defvar *safe-mode-p* nil
  "True when the process runs in safe mode (--safe or NSHELL_SAFE).
MAIN assigns the global value once at startup, before any session or thread
exists, and nothing rebinds it, so pipeline worker threads see it too. Every
loader that safe mode skips (startup files, the AI sidecar, function
autoloading, NSHELL_PROMPT) reads this one value instead of re-reading argv or
the environment.")

(defstruct (shell-context
            (:constructor %allocate-shell-context
                (&key history config knowledge-base environment filesystem
                      job-monitor alias-table sexp-alias-table abbreviation-table function-table
                      function-source-table shell-function-registry
                      execution-strategy pipefail-p running last-exit-code input-state
                      process-registry terminal-rows terminal-cols))
            (:copier nil))
  "Dependency container for one nshell session."
  (history)
  (config)
  (knowledge-base)
  (environment)
  (filesystem)
  (job-monitor)
  (alias-table nil :type hash-table)
  (sexp-alias-table nil :type hash-table)
  (abbreviation-table nil :type hash-table)
  (function-table nil :type hash-table)
  (function-source-table nil :type hash-table)
  (shell-function-registry (make-shell-function-registry)
                           :type shell-function-registry)
  (execution-strategy nil :type (member :cps :os-pipes))
  (pipefail-p nil :type boolean)
  (running nil :type boolean)
  (last-exit-code nil :type integer)
  (input-state)
  (process-registry nil :type hash-table)
  (terminal-rows nil :type integer)
  (migration-warning-state (cons (sb-thread:make-mutex :name "migration warnings") (make-hash-table :test (function equal))) :type cons)
  (terminal-cols nil :type integer))

(defun %shell-context-hash-table (value)
  (check-type value hash-table)
  value)

(defun make-shell-context (&key
                             history
                             config
                             knowledge-base
                             environment
                             filesystem
                             job-monitor
                             (alias-table (make-hash-table :test #'equal))
                             (sexp-alias-table (make-hash-table :test #'equal))
                             (abbreviation-table (make-hash-table :test #'equal))
                             (function-table (make-hash-table :test #'equal))
                             (function-source-table (make-hash-table :test #'equal))
                             (shell-function-registry
                               (make-shell-function-registry))
                             (execution-strategy :cps)
                             (pipefail-p nil)
                             (running nil)
                             (last-exit-code 0)
                             input-state
                             (process-registry (make-hash-table :test #'eql))
                             (terminal-rows 24)
                             migration-warning-state
                             (terminal-cols 80))
  "Build the application shell context through the composition boundary."
  (check-type shell-function-registry shell-function-registry)
  (check-type execution-strategy (member :cps :os-pipes))
  (check-type pipefail-p boolean)
  (check-type running boolean)
  (check-type last-exit-code integer)
  (check-type terminal-rows (integer 1 *))
  (check-type terminal-cols (integer 1 *))
  (let ((context
          (%allocate-shell-context
           :history history
           :config config
           :knowledge-base knowledge-base
           :environment environment
           :filesystem filesystem
           :job-monitor job-monitor
           :alias-table (%shell-context-hash-table alias-table)
           :sexp-alias-table (%shell-context-hash-table sexp-alias-table)
           :abbreviation-table (%shell-context-hash-table abbreviation-table)
           :function-table (%shell-context-hash-table function-table)
           :function-source-table (%shell-context-hash-table
                                   function-source-table)
           :shell-function-registry shell-function-registry
           :execution-strategy execution-strategy
           :pipefail-p pipefail-p
           :running running
           :last-exit-code last-exit-code
           :input-state input-state
           :process-registry (%shell-context-hash-table process-registry)
           :terminal-rows terminal-rows
           :terminal-cols terminal-cols)))
    (when migration-warning-state
      (setf (shell-context-migration-warning-state context) migration-warning-state))
    (unless (shell-function-registry-lookup-miss-hook
             shell-function-registry)
      (setf (shell-function-registry-lookup-miss-hook
             shell-function-registry)
            (lambda (ignored-registry canonical-key)
              (declare (ignore ignored-registry))
              (funcall
               (symbol-function '%autoload-shell-function-from-directory)
               context canonical-key))))
    context))



(defun %store-shell-function-definition (context name body-lines source-path)
  (setf (gethash name (shell-context-function-table context)) body-lines)
  (if source-path
      (setf (gethash name (shell-context-function-source-table context))
            source-path)
      (remhash name (shell-context-function-source-table context)))
  body-lines)

(defun %remove-shell-function-definition (context name)
  (remhash name (shell-context-function-table context))
  (remhash name (shell-context-function-source-table context))
  context)

(defun %store-shell-process-registry-entry (context job-id processes)
  (setf (gethash job-id (shell-context-process-registry context)) processes)
  processes)

(defun shell-context-job-processes (context job-id)
  "Return registered process objects for JOB-ID in CONTEXT."
  (let ((entry (gethash job-id (shell-context-process-registry context))))
    (if (listp entry) (nshell.infrastructure.acl:pipeline-stage-processes entry) entry)))

(defun %stop-shell-context (context)
  (unwind-protect
       (ignore-errors (nshell.feature.assistant:assistant-model-stop))
    (setf (shell-context-running context) nil))
  context)
