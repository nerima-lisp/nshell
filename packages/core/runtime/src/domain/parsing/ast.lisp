;;; AST Node Types
(in-package #:nshell.domain.parsing)

(defun %ensure-ast-string (value field-name)
  (unless (stringp value)
    (error "~A must be a string: ~S" field-name value))
  value)
(defun %validated-command-quote-style (value style)
  (case style
    ((nil :single :double) style)
    (t (error "Invalid quote style ~S in value ~S" style value))))
(defun %copy-command-fragment-escaped-positions (positions)
  (if positions
      (progn
        (unless (and (listp positions)
                     (every (lambda (position)
                             (and (integerp position)
                                  (<= 0 position)))
                            positions))
          (error "Command fragment escaped positions must be non-negative integers: ~S"
                 positions))
        (copy-list positions))
      nil))
(define-value-struct command-fragment
    ((value "" :type string)
     (quote-style nil :type (member nil :single :double))
     (escaped-positions nil :type list
                        :copy %copy-command-fragment-escaped-positions))
  :keyword-constructor t)
(defun make-command-fragment (value &optional quote-style escaped-positions)
  (%make-command-fragment
   :value (%ensure-ast-string value "COMMAND-FRAGMENT value")
   :quote-style (%validated-command-quote-style value quote-style)
   :escaped-positions
   (%copy-command-fragment-escaped-positions escaped-positions)))
(defun %copy-command-fragments (fragments)
  (if fragments
      (progn
        (unless (and (listp fragments)
                     (every #'command-fragment-p fragments))
          (error "Command fragments must be a list of command fragments: ~S"
                 fragments))
        (copy-list fragments))
      nil))

(defun %copy-ast-list (items)
  (if items
      (progn
        (unless (listp items)
          (error "AST list slot must be a list: ~S" items))
        (copy-list items))
      nil))

(defun %copy-command-args (args)
  (loop with here-doc-target-p = nil
        for original in (%copy-ast-list args)
        for arg = (%command-arg original)
        collect
          (prog1
              (if (and here-doc-target-p (command-arg-quote-style arg))
                  (make-command-arg
                   (command-arg-value arg)
                   (command-arg-quote-style arg)
                   t
                   (command-arg-fragments arg)
                   (command-arg-source-span arg)
                   (command-arg-glob-p arg)
                   (command-arg-expand-p arg))
                  arg)
            (setf here-doc-target-p
                  (and (null (command-arg-quote-style arg))
                       (member (command-arg-value arg)
                               (list "<<" "<<-")
                               :test (function string=)))))))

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

(defstruct (ast-node (:constructor %make-ast-node (type &optional span)))
  (type :unknown :type keyword :read-only t)
  (span nil :type list :read-only t))

(defstruct (text-span (:constructor make-text-span
                           (start end text &optional alias-word-p
                                                     forced-external-p)))
  "A half-open range [START, END) of character offsets into TEXT, the very
string a parser read: a position is only meaningful in that text.
ALIAS-WORD-P is true when the range holds an alias word whose expansion
replaced it, so the text there is not the command that runs.
FORCED-EXTERNAL-P is true when the range is a command name the parser read
with the one-character ^ marker in front, which the range includes."
  (start 0 :type (integer 0) :read-only t)
  (end 0 :type (integer 0) :read-only t)
  (text "" :type string :read-only t)
  (alias-word-p nil :type boolean :read-only t)
  (forced-external-p nil :type boolean :read-only t))

(defun alias-word-text-span (span)
  "Return SPAN, the TEXT-SPAN of an alias word, marked as one, or NIL."
  (and span
       (make-text-span (text-span-start span) (text-span-end span)
                       (text-span-text span) t
                       (text-span-forced-external-p span))))

(defstruct (command-node
             (:include ast-node)
             (:constructor %make-command-node
                 (command args &optional span command-quote-style
                          command-fragments redirects force-external-p
                          argument-forms environment-assignments alias-template
                          name-span alias-source)))
  (command "" :type string :read-only t)
  (command-quote-style nil :type (member nil :single :double) :read-only t)
  (args nil :type list :read-only t)
  (argument-forms nil :type list :read-only t)
  (command-fragments nil :type list :read-only t)
  (redirects nil :type list :read-only t)
  (force-external-p nil :type boolean :read-only t)
  (environment-assignments nil :type list :read-only t)
  (alias-template nil :type (or null ast-node) :read-only t)
  ;; The body text the reader read ALIAS-TEMPLATE from, as written in the
  ;; source. An alias definition whose stored body is this exact string needs
  ;; no second read.
  (alias-source nil :type (or null string) :read-only t)
  ;; Where the command name token, as written, sits in the parsed text, or
  ;; NIL when the parser recorded none.
  (name-span nil :type (or null text-span) :read-only t))

(defun %command-node-fragment-quote-style (fragments)
  (let ((styles
          (remove-duplicates
           (mapcar #'command-fragment-quote-style fragments))))
    (when (= (length styles) 1)
      (first styles))))
(defun %copy-redirect-entries (redirects)
  (if redirects
      (progn
        (unless (and (listp redirects)
                     (every (lambda (redirect)
                              (ast-redirect-entry-p redirect))
                            redirects))
          (error "Command redirects must be a list of redirect entries: ~S"
                 redirects))
        (copy-list redirects))
    nil))
(defun make-command-node (command args &optional span command-quote-style
                                  command-fragments redirects force-external-p
                                  (argument-forms nil argument-forms-supplied-p)
                                  environment-assignments alias-template
                                  name-span alias-source)
  (let* ((legacy-args (%copy-command-args args))
         (argument-forms
           (%copy-command-argument-forms
            (if argument-forms-supplied-p argument-forms legacy-args)))
         (argument-args
           (if argument-forms-supplied-p
               (%command-argument-forms-command-args argument-forms)
               legacy-args))
         (fragments
           (%copy-command-fragments
            (or command-fragments
                (list (make-command-fragment command command-quote-style)))))
         (validated-environment-assignments
           (%copy-ast-list environment-assignments))
         (validated-span (%validated-source-span span)))
    (unless (every #'command-arg-p validated-environment-assignments)
      (error "Command environment assignments must be command arguments: ~S"
             environment-assignments))
    (when (and argument-forms-supplied-p
               legacy-args
               (not (%command-arg-sequences-equal-p
                     legacy-args
                     argument-args)))
      (error "COMMAND-NODE args must match its command-argument projection: ~S"
             args))
    (%make-command-node command
                        argument-args
                        validated-span
                        (%command-node-fragment-quote-style fragments)
                        fragments
                        (%copy-redirect-entries redirects)
                        (and force-external-p t)
                        argument-forms
                        validated-environment-assignments
                        alias-template
                        name-span
                        alias-source)))

(defun command-node-with-name-span (node name-span)
  "Return a copy of the command NODE whose command name sits at NAME-SPAN."
  (%make-command-node (command-node-command node)
                      (command-node-args node)
                      (ast-node-span node)
                      (command-node-command-quote-style node)
                      (command-node-command-fragments node)
                      (command-node-redirects node)
                      (command-node-force-external-p node)
                      (command-node-argument-forms node)
                      (command-node-environment-assignments node)
                      (command-node-alias-template node)
                      name-span
                      (command-node-alias-source node)))

(defun %validated-source-span (span)
  (when span
    (unless (and (consp span)
                 (consp (cdr span))
                 (null (cddr span))
                 (every (lambda (position)
                          (and (integerp position)
                               (<= 0 position)))
                        span)
                 (<= (first span) (second span)))
      (error "Source span must be NIL or a half-open pair of non-negative integers: ~S"
             span))
    (copy-list span)))

(define-value-struct command-value-form
    ((kind :value :type (member :value :splice :quoted))
     (form nil :type t)
     (source-span nil :type (or null list) :copy %validated-source-span))
  :keyword-constructor t)

(defun make-command-value-form (kind form &optional source-span)
  (unless (member kind '(:value :splice :quoted))
    (error "Invalid command value form kind: ~S" kind))
  (%make-command-value-form :kind kind
                            :form form
                            :source-span (%validated-source-span source-span)))

(defun command-value-form-runs-lisp-p (argument)
  "True when ARGUMENT is a command value form whose evaluation calls Lisp
code: an unquoted cons.  An atom only reads a value and a quoted form is
used as written."
  (and (command-value-form-p argument)
       (not (eq (command-value-form-kind argument) :quoted))
       (consp (command-value-form-form argument))))

(defun %copy-command-argument-forms (forms)
  (unless (and (listp forms)
               (every (lambda (form)
                        (or (command-arg-p form)
                            (command-value-form-p form)))
                      forms))
    (error "Command argument forms must contain command args or value forms: ~S"
           forms))
  (copy-list forms))

(defun %command-argument-forms-command-args (forms)
  (remove-if-not #'command-arg-p forms))

(defun %command-arg-sequences-equal-p (left right)
  (and (= (length left) (length right))
       (every (lambda (left-arg right-arg)
                (and (string= (command-arg-value left-arg)
                              (command-arg-value right-arg))
                     (eql (command-arg-quote-style left-arg)
                          (command-arg-quote-style right-arg))
                     (eql (command-arg-here-doc-literal-p left-arg)
                          (command-arg-here-doc-literal-p right-arg))
                     (equal (mapcar
                             (lambda (fragment)
                               (list (command-fragment-value fragment)
                                     (command-fragment-quote-style fragment)
                                     (command-fragment-escaped-positions fragment)))
                             (command-arg-fragments left-arg))
                            (mapcar
                             (lambda (fragment)
                               (list (command-fragment-value fragment)
                                     (command-fragment-quote-style fragment)
                                     (command-fragment-escaped-positions fragment)))
                             (command-arg-fragments right-arg)))
                     (equal (command-arg-source-span left-arg)
                            (command-arg-source-span right-arg))
                     (eql (command-arg-glob-p left-arg)
                          (command-arg-glob-p right-arg))
                     (eql (command-arg-expand-p left-arg)
                          (command-arg-expand-p right-arg))))
              left
              right)))
(define-value-struct pipeline-edge
    ((kind :pipe :type (member :pipe :pipe-stderr-to-stdout))
     (source-span nil :type (or null list) :copy %validated-source-span))
  :keyword-constructor t)
(defun make-pipeline-edge (kind &optional source-span)
  (unless (member kind (list :pipe :pipe-stderr-to-stdout))
    (error "Invalid pipeline edge kind: ~S" kind))
  (%make-pipeline-edge :kind kind
                       :source-span (%validated-source-span source-span)))
(defstruct (pipeline-node
             (:include ast-node)
             (:constructor %make-pipeline-node (commands &optional span edges)))
  (commands nil :type list :read-only t)
  (edges nil :type list :read-only t))
(defun %copy-pipeline-edges (edges)
  (if edges
      (progn
        (unless (and (listp edges)
                     (every (lambda (edge) (pipeline-edge-p edge)) edges))
          (error "Pipeline edges must be a list of pipeline edges: ~S" edges))
        (copy-list edges))
    nil))

(defmacro define-ast-constructor (name lambda-list constructor &body arguments)
  (let ((span-form (car (last arguments)))
        (constructor-arguments (butlast arguments)))
    `(defun ,name ,lambda-list
       (,constructor ,@constructor-arguments
                     (%validated-source-span ,span-form)))))

(defun make-pipeline-node (commands &optional span edges)
  (let* ((commands (%copy-ast-list commands))
         (edges (%copy-pipeline-edges edges))
         (span (%validated-source-span span)))
    (when (and edges
               (/= (length edges) (max 0 (1- (length commands)))))
      (error "Pipeline edge count must be one less than command count: ~S edges for ~S commands"
             (length edges)
             (length commands)))
    (%make-pipeline-node commands span edges)))

(defstruct (sequence-node (:include ast-node)
                           (:constructor %make-sequence-node (commands &optional separators span)))
  "Represents a sequence of AST items and their following separators. A terminal :amp is retained on the final item; otherwise the last item has no following separator."
  (commands nil :type list :read-only t)
  (separators nil :type list :read-only t))

(defun make-sequence-node (commands &optional separators span)
  (let* ((commands (%copy-ast-list commands))
         (separators (%copy-ast-list separators))
         (span (%validated-source-span span)))
    (unless (every (lambda (command) (ast-node-p command))
                   commands)
      (error "Sequence items must be AST nodes: ~S" commands))
    (unless (every (lambda (separator)
                     (member separator '(:semi :and :or :amp)))
                   separators)
      (error "Invalid sequence separator: ~S" separators))
    (let ((command-count (length commands))
          (separator-count (length separators)))
      (cond
        ((zerop command-count)
         (unless (zerop separator-count)
           (error "An empty sequence cannot have separators: ~S" separators)))
        ((= separator-count command-count)
         (case (car (last separators))
           (:semi (setf separators (butlast separators)))
           ((:and :or)
            (error "A sequence cannot end in :AND or :OR: ~S" separators))
           (:amp nil)
           (otherwise
            (error "Invalid terminal sequence separator: ~S" separators))))
        ((/= separator-count (1- command-count))
         (error "Sequence separator count must be one less than item count, or match it only for terminal :AMP: ~S items, ~S separators"
                command-count
                separator-count)))
      (%make-sequence-node commands separators span))))

(define-value-struct sequence-node-command-separator
    ((command nil)
     (separator nil)))

(defun sequence-node-command-separators (node)
  "Return one pair per sequence item. Its command slot may hold any AST node. A terminal :amp stays on the final item; other final items receive nil."
  (mapcar #'%make-sequence-node-command-separator
          (sequence-node-commands node)
          (append (sequence-node-separators node) '(nil))))

(defmacro define-ast-leaf-node (name constructor lambda-list &body slots)
  `(defstruct (,name (:include ast-node)
                    (:constructor ,constructor ,lambda-list))
     ,@slots))

(define-ast-leaf-node argument-node %make-argument-node
    (value &optional span)
  (value "" :type string :read-only t))
(define-ast-leaf-node operator-node %make-operator-node
    (operator &optional span)
  (operator "" :type string :read-only t))
(define-ast-leaf-node error-node %make-error-node
    (message position &optional span)
  (message "" :type string :read-only t)
  (position 0 :type integer :read-only t))
(define-ast-leaf-node incomplete-node %make-incomplete-node
    (partial-text kind &optional span)
  (partial-text "" :type string :read-only t)
  (kind :unknown :type keyword :read-only t))
