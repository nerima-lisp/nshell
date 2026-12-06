; Builtin registry, path resolution, and command dispatch.
(in-package #:nshell.application)

(defvar *builtin-registry* (make-hash-table :test #'equal)
  "Registry mapping builtin command names to handler functions.")
(defvar *function-call-depth* 0)

(defun lookup-builtin (name)
  "Return the builtin handler registered for NAME, or NIL."
  (and name (gethash name *builtin-registry*)))

(defun %required-argument-error (builtin option requirement)
  (format nil "~a: ~a requires ~a~%" builtin option requirement))

(defun %builtin-option-p (arg names)
  (member arg names :test #'string=))

(defun %builtin-option-like-p (arg)
  (and arg
       (> (length arg) 1)
       (char= (char arg 0) #\-)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defmacro %with-required-argument ((return-target remaining builtin option
                                      requirement status)
                                     &body body)
    `(if (rest ,remaining)
         (progn ,@body)
         (return-from ,return-target
           (values (%required-argument-error ,builtin ,option ,requirement)
                    ,status)))))

(defun %builtin-usage-clauses-summary (clauses)
  (format nil "~{~A~^; ~}" clauses))

(defun %builtin-usage (command usage &optional (code 1))
  (values (format nil "~a: usage: ~a~%" command usage) code))

(defun %string-join (items separator)
  (with-output-to-string (out)
    (loop for item in items
          for first = t then nil
          do (unless first
               (write-string separator out))
             (write-string (princ-to-string item) out))))

(defun %run-external-command-in-context (context command args)
  (if *foreground-terminal-runner*
      (funcall *foreground-terminal-runner*
               (lambda () (%run-terminal-command context command args)))
      (nshell.infrastructure.acl:run-external-capture command args)))

(defun %resolve-command-path-candidates (context command)
  (let* ((filesystem (shell-context-filesystem context))
         (executable-p
           (or (and (nshell.domain.filesystem:filesystem-p filesystem)
                    (nshell.domain.filesystem:filesystem-executable-p filesystem))
               #'nshell.infrastructure.acl:executable-file-p)))
    (nshell.domain.completion:command-path-candidates
     command
     (or (and (shell-context-environment context)
              (nshell.domain.environment:env-get
               (shell-context-environment context) "PATH"))
         "")
     executable-p
     :empty-directory "")))

(defun %stat-path (path)
  (probe-file path))

(defun %path-file-p (context path)
  (declare (ignore context))
  (let ((pathname (%stat-path path)))
    (and pathname (not (host-kit:directory-pathname-p pathname)))))

(defun %path-directory-p (context path)
  (declare (ignore context))
  (not (null (host-kit:directory-exists-p path))))

(defun resolve-command-path (context command)
  "Return COMMAND's executable path from builtins or PATH, or NIL."
  (cond
    ((lookup-builtin command) (values :builtin command))
    (t
     (let ((candidates (%resolve-command-path-candidates context command)))
       (when candidates
         (values :path (first candidates)))))))

(defun %resolve-command-in-context (context command)
  "Return the command resolution kind and detail used by COMMAND."
  (multiple-value-bind (function-body function-present-p)
      (gethash command (shell-context-function-table context))
    (if function-present-p
        (values :function function-body)
        (multiple-value-bind (binding registered-p)
            (lookup-shell-function
             (context-shell-function-registry context) command)
          (cond
            (registered-p (values :function binding))
            ((lookup-builtin command) (values :builtin command))
            (t
             (let ((candidates
                     (%resolve-command-path-candidates context command)))
               (when candidates
                 (values :path (first candidates))))))))))

(defun %parse-command-options (args)
  (let ((mode :execute)
        (remaining args))
    (loop while (and remaining
                     (not (string= (first remaining) "--"))
                     (%builtin-option-like-p (first remaining)))
          for option = (pop remaining)
          do (cond
               ((string= option "-v")
                (when (eq mode :verbose)
                  (return-from %parse-command-options
                    (values nil nil
                            (format nil
                                    "command: options -v and -V are mutually exclusive~%")
                            2)))
                (setf mode :short))
               ((string= option "-V")
                (when (eq mode :short)
                  (return-from %parse-command-options
                    (values nil nil
                            (format nil
                                    "command: options -v and -V are mutually exclusive~%")
                            2)))
                (setf mode :verbose))
               (t
                (return-from %parse-command-options
                  (values nil nil
                          (format nil "command: unknown option: ~a~%" option)
                          2)))))
    (when (and remaining (string= (first remaining) "--"))
      (pop remaining))
    (values mode remaining nil nil)))

(defun %format-command-resolution (name kind detail mode)
  (case mode
    (:short
     (format nil "~a~%" (if (eq kind :path) detail name)))
    (:verbose
     (case kind
       (:function (format nil "~a is a function~%" name))
       (:builtin (format nil "~a is a shell builtin~%" name))
       (:path (format nil "~a is ~a~%" name detail))))
    (otherwise nil)))

(defun %builtin-command (context args)
  (multiple-value-bind (mode operands error status)
      (%parse-command-options args)
    (cond
      (error (values error status))
      ((eq mode :execute)
       (if operands
           (%assistant-gated-command-dispatch
            context (first operands) (rest operands)
            (lambda ()
              (%execute-command-by-name-in-context context
                                                   (first operands)
                                                   (rest operands))))
           (values nil 0)))
      ((null operands) (values nil 1))
      (t
       (let ((exit-code 0))
         (values
          (with-output-to-string (out)
            (dolist (name operands)
              (multiple-value-bind (kind detail)
                  (%resolve-command-in-context context name)
                (if kind
                    (write-string
                     (%format-command-resolution name kind detail mode)
                     out)
                    (progn
                      (setf exit-code 1)
                      (when (eq mode :verbose)
                        (format out "~a: not found~%" name)))))))
          exit-code))))))

(defun %eval-parse-error-result (result)
  (values (format nil "eval: parse error: ~a~%"
                  (nshell.domain.parsing:format-parse-error-messages result))
          2))

(defun %execute-eval-command-line-in-context (context command-line)
  (nshell.domain.parsing:with-parsed-command-line-case (result ast command-line)
    (:complete
     (multiple-value-bind (output code)
         (execute-ast-in-context context ast)
       (values output (%record-last-exit-code context code))))
    (:incomplete
     (multiple-value-bind (output code)
         (%eval-parse-error-result result)
       (%record-last-exit-code context code)
       (values output code)))
    (:error
     (multiple-value-bind (output code)
         (%eval-parse-error-result result)
       (%record-last-exit-code context code)
       (values output code)))
    (:empty
     (values nil (%record-last-exit-code context 0)))))

(defun %eval-reader-error-result (condition)
  (let* ((cause (nshell.domain.parsing:sexp-reader-error-cause condition))
         (message (if (typep cause 'simple-condition)
                      (apply #'format nil
                             (simple-condition-format-control cause)
                             (simple-condition-format-arguments cause))
                      (princ-to-string cause))))
    (values (format nil "eval: parse error: ~a~%" message) 2)))

(defun %builtin-eval (context args)
  ;; This legacy handler still serves `builtin eval' and `command eval', so it
  ;; refuses what the reader rejects before the line reaches the legacy parser.
  (let* ((command-line (%string-join args " "))
         (rejection (handler-case
                        (progn (nshell.domain.parsing:read-submission
                                command-line :reader-context :bare-line)
                               nil)
                      (nshell.domain.parsing:unsupported-syntax-error (condition)
                        condition)
                      (nshell.domain.parsing:sexp-reader-error () nil))))
    (if rejection
        (multiple-value-bind (output code) (%eval-reader-error-result rejection)
          (values output (%record-last-exit-code context code)))
        (%execute-eval-command-line-in-context context command-line))))

(defun %builtin-eval-sexp (context args)
  (handler-case
      (let ((status 0))
        (values
         (%call-capturing-standard-output
          (lambda ()
            (dolist (reader-result
                     (nshell.domain.parsing:read-submission
                      (%string-join args " ")
                      :reader-context :auto))
              (multiple-value-bind (value next-status)
                  (evaluate-reader-result-in-context context reader-result)
                (declare (ignore value))
                (setf status next-status)))))
         status))
    (nshell.domain.parsing:sexp-reader-error (condition)
      (%eval-reader-error-result condition))))

(defun %command-path-spec (command)
  (cdr (assoc command nshell.domain.completion:+command-path-builtin-specs+
              :test #'string=)))

(defun %call-with-function-scope (context thunk)
  "Run THUNK with a function-call scope: the callee sees its own locals and the
global scope, never the caller's locals, and the caller's chain comes back
afterwards with any global write the callee made."
  (let ((caller (shell-context-environment context)))
    (setf (shell-context-environment context)
          (nshell.domain.environment:env-push-call-scope caller))
    (unwind-protect (funcall thunk)
      (setf (shell-context-environment context)
            (nshell.domain.environment:env-restore-scopes
             (shell-context-environment context) caller)))))

(defun %execute-function-command-in-context (context function-body args
                                                     &key (output-mode :return))
  ;; Expose the call arguments to the function body as $argv / $argv[N]. The
  ;; call scope is restored via unwind-protect (not %update-shell-environment,
  ;; which is not yet loaded at this point in the ASDF build) so a `return` or a
  ;; signalled error inside the body cannot leak a local into the caller.
  (when (>= *function-call-depth* 128)
    (error "function recursion limit exceeded"))
  (let ((nshell.domain.expansion:*positional-args* args)
        (*function-call-depth* (1+ *function-call-depth*)))
    (%call-with-function-scope
     context
     (lambda ()
       (ecase output-mode
         (:return (source-lines context function-body))
         (:stream (source-lines-to-stream context function-body)))))))

(defun %resolve-command-by-name (context command &key (autoload t))
  "Return how %execute-command-by-name-in-context runs COMMAND, and the
binding it runs: :SOURCE-FUNCTION (the function table), :SHELL-FUNCTION (the
shell function registry), :BUILTIN, or :EXTERNAL.  The AI execution gate and
the safety classifier resolve a command by this function too, with AUTOLOAD
NIL: then a function file the registry would load makes COMMAND a
:SHELL-FUNCTION without a binding, and nothing is loaded."
  (multiple-value-bind (function-body function-present-p)
      (gethash command (shell-context-function-table context))
    (if function-present-p
        (values :source-function function-body)
        (multiple-value-bind (binding registered-p)
            ;; peek-shell-function searches the same registry without the
            ;; lookup-miss hook that loads a function file.
            (if autoload
                (lookup-shell-function (context-shell-function-registry context) command)
                (peek-shell-function (context-shell-function-registry context) command))
          (let ((handler (lookup-builtin command)))
            (cond
              (registered-p (values :shell-function binding))
              ((and (not autoload)
                    (%autoload-function-file
                     context (%shell-function-canonical-key command nil)))
               (values :shell-function nil))
              (handler (values :builtin handler))
              (t (values :external nil))))))))

(defun %execute-command-by-name-in-context (context command args)
  (multiple-value-bind (kind binding) (%resolve-command-by-name context command)
    (ecase kind
      (:source-function
       (%execute-function-command-in-context context binding args))
      (:shell-function
       (when (>= *function-call-depth* 128)
         (error "function recursion limit exceeded"))
       (let ((*function-call-depth* (1+ *function-call-depth*)))
         (values nil
                 (call-shell-function-status
                  binding context
                  (mapcar
                   (lambda (argument)
                     (nshell.domain.parsing:make-evaluated-command-arg
                      argument))
                   args)
                  :stream))))
      (:builtin (funcall binding context args))
      (:external
       (%run-external-command-in-context context command args)))))
