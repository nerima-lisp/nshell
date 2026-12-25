(in-package #:nshell/test)

(defun current-sbcl-executable ()
  (or (host-kit:getenv "SBCL")
      #+sbcl (when sb-ext:*runtime-pathname*
               (namestring sb-ext:*runtime-pathname*))
      #-sbcl nil
      "sbcl"))

(defmacro with-fresh-repl-state-tables (&body body)
  `(multiple-value-bind (nshell.presentation::*aliases*
                         nshell.presentation::*abbreviations*
                         nshell.presentation::*function-registry*
                         nshell.presentation::*migration-warning-state*
                         nshell.presentation::*proc-registry*)
       (nshell.presentation::%make-repl-state-tables)
     (let ((nshell.presentation::*completion-help-cache*
             (make-hash-table :test #'equal)))
       ,@body)))

(defmacro with-repl-test-state (&body body)
  `(let ((nshell.presentation::*running* t)
         (nshell.presentation::*vi-mode-enabled* nil)
         (nshell.presentation::*last-exit-code* 0)
         (nshell.presentation::*last-command-duration-ms* nil)
         (nshell.presentation::*last-command-output* nil)
         (nshell.presentation::*last-command-text* nil)
         (nshell.presentation::*history-persistence-enabled-p* t)
         (nshell.presentation::*failure-explain-available-p* nil)
         (nshell.presentation::*history* (history-kit:make-history))
         (nshell.presentation::*config* (nshell.domain.configuration:default-config))
         (nshell.presentation::*kb* (nshell.domain.completion:make-empty-knowledge-base))
         (nshell.presentation::*input-state* nil)
         (nshell.presentation::*repl-filesystem*
           (nshell.infrastructure.acl:make-host-filesystem))
         (nshell.presentation::*assistant-turn-generation* 0)
         (nshell.presentation::*assistant-turn-started-at* nil)
         (nshell.presentation::*assistant-last-event-at* nil)
         (nshell.presentation::*assistant-last-cancel-at* nil)
         (nshell.presentation::*last-assistant-model-event* nil)
         (nshell.presentation::*assistant-model-event-handler* nil)
         (nshell.presentation::*ai-panel-snapshot* nil)
         (nshell.presentation::*ai-panel-context* nil)
         (nshell.presentation::*assistant-request-kind* nil)
         (nshell.presentation::*assistant-command-approval* nil)
         (nshell.presentation::*history-navigation-proposal-origin* nil)
         (nshell.presentation::*history-walk* nil)
         (nshell.presentation::*suggestion-suppressed-line* nil)
         (nshell.presentation::*prompt-rendered-suggestion-start* nil)
         (nshell.presentation::*assistant-session-id* nil)
         (nshell.presentation::*assistant-audit-failure-reported-p* nil)
         (nshell.presentation::*assistant-pending-transcript* nil)
         (nshell.presentation::*agent-session* nil)
         (nshell.application:*agent-start-handler* nil)
         (nshell.application:*ai-reset-handler* nil)
         (nshell.presentation::*command-not-found-fallback-text* nil)
         (nshell.presentation::*command-not-found-command* nil)
         (nshell.feature.assistant:*assistant-boundaries* nil)
         (nshell.presentation::*completion-rendered-lines* 0)
         (nshell.presentation::*human-danger-cache* nil)
         (nshell.presentation::*human-block-confirmation* nil)
         (nshell.presentation::*transient-panel-rendered-lines* 0)
         (nshell.presentation::*transient-panel-content* nil)
         (nshell.presentation::*preserve-transient-panel-on-next-prompt-p* nil)
         (nshell.presentation::*prompt-rendered-lines* 0)
         (nshell.presentation::*status-line-rendered-p* nil)
         (nshell.presentation::*prompt-rendered-cursor-row* 0)
         (nshell.presentation::*prompt-rendered-terminal-width* 80)
         (nshell.presentation::*prompt-rendered-prompt-width* 0)
         (nshell.presentation::*interactive-terminal-installed-p* nil)
         (nshell.presentation::*environment* (nshell.domain.environment:make-environment)))
     (with-fresh-repl-state-tables
       (unwind-protect
            (progn
              (nshell.feature.assistant:reset-assistant-usage)
              (nshell.feature.assistant:reset-assistant-settings)
              ,@body)
         (nshell.feature.assistant:reset-assistant-usage)
         (nshell.feature.assistant:reset-assistant-settings)))))

(defun repl-test-set-env (name value &optional exported)
  (setf nshell.presentation::*environment*
        (nshell.domain.environment:env-set
         nshell.presentation::*environment* name value exported)))

(defun repl-test-env (name)
  (nshell.domain.environment:env-get nshell.presentation::*environment* name))

(defun repl-test-define-alias (name expansion)
  (setf (gethash name nshell.presentation::*aliases*) expansion))

(defun repl-test-alias (name)
  (gethash name nshell.presentation::*aliases*))

(defun repl-test-abbreviation (name)
  (gethash name nshell.presentation::*abbreviations*))

(defun repl-test-define-function (name body-lines)
  (register-source-line-function
   nshell.presentation::*function-registry* name body-lines))

(defun repl-test-function (name)
  (nshell.application:peek-shell-function
   nshell.presentation::*function-registry* name))

(defun repl-test-register-process-entry (job-id entry)
  (setf (gethash job-id nshell.presentation::*proc-registry*) entry))

(defun repl-test-process-entry (job-id)
  (gethash job-id nshell.presentation::*proc-registry*))

(defun repl-test-running-p ()
  nshell.presentation::*running*)

(defmacro with-temporary-function ((symbol function) &body body)
  `(with-temporary-functions ((,symbol ,function))
     ,@body))

(defmacro with-temporary-functions (bindings &body body)
  (let ((saved-bindings nil)
        (setup-forms nil)
        (restore-forms nil))
    (dolist (binding bindings)
      (destructuring-bind (symbol function) binding
        (let ((original (gensym "ORIGINAL-FUNCTION-")))
          (push `(,original (symbol-function ,symbol)) saved-bindings)
          (push `(setf (symbol-function ,symbol) ,function) setup-forms)
          (push `(setf (symbol-function ,symbol) ,original) restore-forms))))
    `(let ,(nreverse saved-bindings)
       (unwind-protect
            (progn
              ,@(nreverse setup-forms)
              ,@body)
         ,@(nreverse restore-forms)))))

(defmacro with-stable-repl-prompt ((&key (width 4) (text "ns> ")) &body body)
  `(with-temporary-function
       ('nshell.presentation::render-prompt
        (lambda (config last-exit &key last-command-duration-ms failure-explain-p terminal-width window-title-p)
          (declare (ignore config last-exit last-command-duration-ms failure-explain-p terminal-width window-title-p))
          (format t "~a" ,text)
          ,width))
     ,@body))

(defmacro with-fixed-terminal-size ((rows columns) &body body)
  `(with-temporary-function
       ('nshell.infrastructure.acl:get-terminal-size
        (lambda () (values ,rows ,columns)))
     ,@body))

(defmacro with-displayed-safety-level ((level &optional reason) &body body)
  `(let ((nshell.presentation::*human-danger-cache* nil)
         (nshell.presentation::*human-block-confirmation* nil)
         (level-under-test ,level)
         (reason-under-test ,reason))
     (with-temporary-functions
         (((quote nshell.presentation::%human-display-assessment)
           (lambda (text)
             (declare (ignore text))
             (values :classified
                     (nshell.feature.assistant::make-assistant-safety-result
                      :classification level-under-test
                      :reason reason-under-test)
                     nil))))
       ,@body)))

(defmacro with-repl-input-state (initargs &body body)
  `(let ((nshell.presentation::*input-state* (input-state ,@initargs)))
     ,@body))

(defmacro with-repl-render-state (input-initargs &body body)
  `(let ((nshell.presentation::*config*
           (nshell.domain.configuration:default-config))
         (nshell.domain.prompting:*git-status-resolver*
           (lambda (dir)
             (declare (ignore dir))
             (values nil nil))))
     (with-repl-input-state ,input-initargs
       ,@body)))

(defmacro capture-process-output-event (event)
  `(capture-standard-output
     (let ((continuation (nshell.presentation::process-output-event ,event)))
       (when continuation
         (funcall continuation)))))

(defmacro capture-standard-output (&body body)
  `(with-output-to-string (*standard-output*)
     ,@body))

(defmacro with-temporary-output-file ((name &key (prefix "nshell-repl-output")) &body body)
  `(let ((,name (namestring
                 (merge-pathnames
                  (make-pathname :name (format nil "~a~d" ,prefix (get-internal-real-time))
                                 :type "txt")
                  (host-kit:temporary-directory)))))
     (unwind-protect
          (progn ,@body)
       (ignore-errors
         (when (probe-file ,name)
           (delete-file ,name))))))

(defmacro with-short-temporary-directory ((name) &body body)
  "Bind NAME to the namestring of a new directory under /tmp for BODY.
Without a terminal, diagnostics wrap at 80 columns, so a path they print has to
stay short whatever TMPDIR is."
  `(let ((,name (format nil "~a/" (sb-posix:mkdtemp (copy-seq "/tmp/nsd-XXXXXX")))))
     (unwind-protect
          (progn ,@body)
       (uiop:delete-directory-tree (uiop:ensure-directory-pathname ,name)
                                   :validate t))))

(defmacro with-short-temporary-path ((name) &body body)
  "Bind NAME to the namestring of a not yet created file in a short temporary
directory for BODY."
  (let ((directory (gensym "DIRECTORY")))
    `(with-short-temporary-directory (,directory)
       (let ((,name (format nil "~as.nsh" ,directory)))
         ,@body))))

(defun wait-for-file-content (path expected &key (attempts 50) (delay 0.02))
  "Wait for PATH to exist and contain EXPECTED."
  (loop repeat attempts
        when (and (probe-file path)
                  (string= expected (host-kit:read-file-string path)))
        do (return t)
        do (sleep delay)
        finally (return (and (probe-file path)
                             (string= expected (host-kit:read-file-string path))))))

(defun call-repl-builtin (command args)
  (let ((builtin-p nil)
        (code nil))
    (let ((output (capture-standard-output
                    (let ((handler (nshell.application:lookup-builtin command)))
                      (when handler
                        (setf builtin-p t
                              code
                              (nth-value
                               1
                               (nshell.presentation::%with-repl-shell-context (context)
                                 (funcall handler context args)))))))))
      (values output builtin-p code))))

(defun call-repl-execute-ast (ast)
  (let ((code nil))
    (let ((output (capture-standard-output
                    (setf code (nshell.presentation::execute-ast ast)))))
      (values output code))))
