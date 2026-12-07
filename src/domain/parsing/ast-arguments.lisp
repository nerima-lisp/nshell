(in-package #:nshell.domain.parsing)

(define-value-struct command-arg
    ((value "" :type string)
     (quote-style nil :type (member nil :single :double))
     (here-doc-literal-p nil :type boolean)
     (fragments nil :type list :copy %copy-command-fragments)
     (source-span nil :type (or null list) :copy %validated-source-span)
     (glob-p nil :type boolean)
     (expand-p nil :type boolean)
     (keyword-p nil :type boolean))
  :keyword-constructor t)

(defun make-command-arg
    (value &optional quote-style here-doc-literal-p fragments source-span
             (glob-p nil glob-p-supplied-p) expand-p keyword-p)
  (%make-command-arg
   :value (%ensure-ast-string value "COMMAND-ARG value")
   :quote-style (%validated-command-quote-style value quote-style)
   :here-doc-literal-p (and here-doc-literal-p t)
   :fragments (%copy-command-fragments
               (or fragments
                   (list (make-command-fragment value quote-style))))
   :source-span (%validated-source-span source-span)
   :glob-p (and (if glob-p-supplied-p glob-p (null quote-style)) t)
   :expand-p (and expand-p t)
   :keyword-p (and keyword-p t)))

(defun %command-arg (arg)
  (etypecase arg
    (command-arg arg)
    (string (make-command-arg arg nil))))

(defun %validated-command-arg-quote-style (arg style)
  (case style
    ((nil :single :double) style)
    (t (error "Invalid quote style ~S in arg ~S" style arg))))

(defun arg-value (arg)
  "Return the string value from a typed command argument."
  (command-arg-value (%command-arg arg)))

(defun arg-quote-style (arg)
  "Return the quote style of ARG: NIL, :SINGLE, or :DOUBLE."
  (%validated-command-arg-quote-style
   arg
   (command-arg-quote-style (%command-arg arg))))

(defun arg-here-doc-literal-p (arg)
  "Return true when ARG is a quoted here-document target/body argument."
  (command-arg-here-doc-literal-p (%command-arg arg)))

(defun command-node-arg-values (node)
  "Return all typed args as plain strings."
  (mapcar #'arg-value (command-node-args node)))

(define-value-struct evaluated-command-arg
    ((value nil :type t)
     (source-span nil :type (or null list) :copy %validated-source-span)
     (glob-p nil :type boolean)
     (expand-p nil :type boolean))
  :keyword-constructor t)
(defun make-evaluated-command-arg (value &optional source-span glob-p expand-p)
  (%make-evaluated-command-arg
   :value value
   :source-span (%validated-source-span source-span)
   :glob-p (and glob-p t)
   :expand-p (and expand-p t)))
(defun %validated-nonnegative-integer (value field-name)
  (unless (and (integerp value) (<= 0 value))
    (error "~A must be a non-negative integer: ~S" field-name value))
  value)
(defun %validated-redirect-file-descriptor (value)
  (when value
    (%validated-nonnegative-integer value "File descriptor"))
  value)
(define-value-struct redirect-fd-target
    ((file-descriptor 0 :type (integer 0 *)))
  :keyword-constructor t)
(defun make-redirect-fd-target (file-descriptor)
  (%make-redirect-fd-target
   :file-descriptor
   (%validated-nonnegative-integer file-descriptor "File descriptor")))
(define-value-struct redirect-fd-close-target ())
(defun make-redirect-fd-close-target ()
  (%make-redirect-fd-close-target))
(define-value-struct redirect-heredoc-target
    ((delimiter nil :type command-arg)
     (body "" :type string)
     (expand-p nil :type boolean)
     (strip-tabs-p nil :type boolean)
     (body-span nil :type (or null list) :copy %validated-source-span))
  :keyword-constructor t)
(defun make-redirect-heredoc-target (delimiter body expand-p strip-tabs-p
                                               body-span)
  (unless (command-arg-p delimiter)
    (error "Here-document delimiter must be a command argument: ~S" delimiter))
  (%make-redirect-heredoc-target
   :delimiter delimiter
   :body (%ensure-ast-string body "REDIRECT-HEREDOC-TARGET body")
   :expand-p (and expand-p t)
   :strip-tabs-p (and strip-tabs-p t)
   :body-span (%validated-source-span body-span)))
(define-value-struct redirect-procsub-target
    ((direction :input :type (member :input :output))
     (form nil :type (or command-node pipeline-node)))
  :keyword-constructor t)
(defun make-redirect-procsub-target (direction form)
  (unless (member direction '(:input :output))
    (error "Process-substitution direction must be :INPUT or :OUTPUT: ~S"
           direction))
  (unless (or (command-node-p form)
              (pipeline-node-p form))
    (error "Process-substitution form must be a command or pipeline node: ~S"
           form))
  (%make-redirect-procsub-target :direction direction :form form))
(define-value-struct ast-redirect-entry
    ((kind :input-file
           :type (member :input-file :output-file :append-output-file
                         :force-output-file :error-file :append-error-file
                         :both-output-files :append-both-output-files
                         :duplicate-input-fd :duplicate-output-fd
                         :here-document :here-document-strip-tabs
                         :here-string :process-substitution-input
                         :process-substitution-output))
     (file-descriptor nil :type (or null (integer 0 *)))
     (target nil :type (or command-arg command-value-form redirect-fd-target
                           redirect-fd-close-target redirect-heredoc-target
                           redirect-procsub-target))
     (source-span nil :type (or null list) :copy %validated-source-span)
     (source-order 0 :type (integer 0 *)))
  :keyword-constructor t)
(defun %redirect-value-target-p (target)
  (or (command-arg-p target) (command-value-form-p target)))
(defun %redirect-target-valid-p (kind file-descriptor target)
  (case kind
    ((:both-output-files :append-both-output-files)
     (and (null file-descriptor)
          (%redirect-value-target-p target)))
    (:process-substitution-input
     (and (null file-descriptor)
          (redirect-procsub-target-p target)
          (eq :input (redirect-procsub-target-direction target))))
    (:process-substitution-output
     (and (null file-descriptor)
          (redirect-procsub-target-p target)
          (eq :output (redirect-procsub-target-direction target))))
    ((:duplicate-input-fd :duplicate-output-fd)
     (and (integerp file-descriptor)
          (or (redirect-fd-target-p target)
              (redirect-fd-close-target-p target))))
    ((:here-document :here-document-strip-tabs)
     (and (integerp file-descriptor)
          (redirect-heredoc-target-p target)
          (eq (eq kind :here-document-strip-tabs)
              (redirect-heredoc-target-strip-tabs-p target))))
    (:here-string
     (and (integerp file-descriptor)
          (%redirect-value-target-p target)))
    ((:input-file :output-file)
     (and (integerp file-descriptor)
          (or (%redirect-value-target-p target)
              (and (redirect-procsub-target-p target)
                   (eq (if (eq kind :input-file) :input :output)
                       (redirect-procsub-target-direction target))))))
    ((:append-output-file :force-output-file :error-file :append-error-file)
     (and (integerp file-descriptor)
          (%redirect-value-target-p target)))
    (otherwise nil)))

(defun make-ast-redirect-entry (kind file-descriptor target source-span source-order)
  (unless (member kind
                  '(:input-file :output-file :append-output-file
                    :force-output-file :error-file :append-error-file
                    :both-output-files :append-both-output-files
                    :duplicate-input-fd :duplicate-output-fd
                    :here-document :here-document-strip-tabs :here-string
                    :process-substitution-input :process-substitution-output))
    (error "Invalid redirect kind: ~S" kind))
  (%validated-redirect-file-descriptor file-descriptor)
  (unless (%redirect-target-valid-p kind file-descriptor target)
    (error "Redirect kind, descriptor, and target do not agree: ~S ~S ~S"
           kind file-descriptor target))
  (%make-ast-redirect-entry
   :kind kind
   :file-descriptor file-descriptor
   :target target
   :source-span (%validated-source-span source-span)
   :source-order
   (%validated-nonnegative-integer source-order "Redirect source order")))
(defun ast-node->command-line (ast)
  "Render a command or pipeline AST node as a shell command line string."
  (cond
   ((command-node-p ast)
    (format nil "~{~a~^ ~}"
            (append (mapcar #'arg-value
                            (command-node-environment-assignments ast))
                    (cons (command-node-command ast)
                          (command-node-arg-values ast)))))
   ((pipeline-node-p ast)
    (format nil "~{~a~^ | ~}"
            (mapcar (function ast-node->command-line)
                    (pipeline-node-commands ast))))
   (t "")))

(defun command-node-assignment-words (node)
  "Return the NAME=value words of NODE when it assigns shell variables and runs
no command, else NIL.  A reader node keeps its assignments apart and has an
empty command word; a parsed line has them as unquoted command and argument
words.  A quoted word or a forced (^...) command always names a command.  The
executors and the AI safety classifier both decide by this function."
  (when (and (command-node-p node)
             (not (command-node-force-external-p node))
             (null (command-node-command-quote-style node)))
    (let ((command (command-node-command node))
          (args (command-node-args node))
          (assignments (command-node-environment-assignments node)))
      (flet ((assignment-arg-p (arg)
               (and (null (arg-quote-style arg))
                    (shell-assignment-word-p (arg-value arg)))))
        (cond
          ((string= command "")
           (and (null args) (mapcar #'arg-value assignments)))
          ((and (null assignments)
                (shell-assignment-word-p command)
                (every #'assignment-arg-p args))
           (cons command (mapcar #'arg-value args))))))))

(defun split-command-node-assignments (node)
  "Return (values WORDS REST): the NAME=value words a parsed line assigns
before its command, and the command node that remains, or NIL as REST when
the line runs no command.  An unquoted, unforced command word starts the
prefix and the unquoted NAME=value words after it continue it; the first
other word is the command.  A reader node keeps its assignments in their own
slot, so it splits to no words.  The executors and the AI safety classifier
both split by this function."
  (if (or (command-node-command-quote-style node)
          (command-node-force-external-p node)
          (not (shell-assignment-word-p (command-node-command node))))
      (values nil node)
      (let ((words (list (command-node-command node)))
            (args (command-node-args node)))
        (loop while (and args
                         (null (arg-quote-style (first args)))
                         (shell-assignment-word-p (arg-value (first args))))
              do (push (arg-value (pop args)) words))
        (values (nreverse words)
                (and args
                     (make-command-node (arg-value (first args))
                                        (rest args)
                                        (ast-node-span node)
                                        (arg-quote-style (first args))
                                        (command-arg-fragments (first args))))))))
