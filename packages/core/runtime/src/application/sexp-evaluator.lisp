(in-package #:nshell.application)

(defstruct (%sexp-lexical-environment
            (:constructor %make-sexp-lexical-environment (table parent)))
  table
  parent)

(defvar *command-stage-reader-result* nil)
(defvar *list-warning-external-command* nil)
(defvar *alias-checked-body* nil
  "While the alias builtin runs for a definition, the body text the reader
already read and checked, or NIL. The store skips its own read only for a body
equal to this string: expansion at run time can make the stored body differ.")
(defvar *command-stage-lexical-environment* nil)
(defvar *command-stage-call-position* :stream)
(defvar *command-evaluation-position* :stream)
(defvar *current-user-evaluator-context* nil)
(defvar *current-user-evaluator-position* :value)
(defvar *current-evaluation-status* 0)
(defvar *defcmd-arguments* nil)
(defvar *track-defcmd-status* nil)
(defvar *macro-expansion-origin-map* nil)
(defvar *macro-expansion-symbol-origin-map* nil)
(progn (defvar *generated-command-head-origin-map* nil) (defvar *sexp-command-alias-expansion-stack* nil))
(defvar *macro-expansion-depth* 0)
(defvar *macro-expansion-depth-limit* 128)

(defun %extend-lexical-environment (parent bindings)
  (let ((table (make-hash-table :test #'eq)))
    (dolist (binding bindings)
      (setf (gethash (car binding) table) (cdr binding)))
    (%make-sexp-lexical-environment table parent)))

(defun %lexical-value (environment symbol)
  (loop for frame = environment then (%sexp-lexical-environment-parent frame)
        while frame
        do (multiple-value-bind (value found-p)
               (gethash symbol (%sexp-lexical-environment-table frame))
             (when found-p (return-from %lexical-value (values value t))))
        finally (return (values nil nil))))

(defun %reader-symbol-origin (reader-result symbol)
  (let ((origins
          (nshell.domain.parsing:reader-result-symbol-origins reader-result)))
    (and (symbolp symbol) (hash-table-p origins) (gethash symbol origins))))

(defun %origin-field (origin primary &optional alternate)
  (or (getf origin primary)
      (and alternate (getf origin alternate))))

(defun %reader-symbol-origin-info (reader-result symbol)
  (let ((origin (%reader-symbol-origin reader-result symbol)))
    (values (%origin-field origin :source-name)
            (%origin-field origin :escaped-p)
            (%origin-field origin :package-qualifier :package)
            (%origin-field origin :source-span :span))))
(defun %reject-opaque-dispatch-markers (form reader-result)
  (let ((visited (make-hash-table :test #'eq)))
    (labels ((visit (object)
               (when (symbolp object)
                 (let ((origin (%reader-symbol-origin reader-result object)))
                   (when (getf origin :opaque-dispatch-p)
                     (error 'sexp-evaluation-syntax-error
                            :source-span (%origin-field origin :source-span)
                            :source-path
                            (nshell.domain.parsing:reader-result-source-path
                             reader-result)
                            :cause
                            (make-condition
                             'simple-error
                             :format-control
                             "Opaque reader dispatch syntax cannot be evaluated as a host form."
                             :format-arguments nil)))))
               (when (or (consp object)
                         (and (vectorp object) (not (stringp object))))
                 (unless (gethash object visited)
                   (setf (gethash object visited) t)
                   (if (consp object)
                       (let ((tail object))
                         (loop while (consp tail)
                               do (when (and (not (eq tail object))
                                             (gethash tail visited))
                                    (return))
                                  (setf (gethash tail visited) t)
                                  (visit (car tail))
                                  (setf tail (cdr tail))
                               finally (when tail (visit tail))))
                       (loop for item across object do (visit item)))))))
      (visit form))))

(defun %find-user-symbol (name &key (intern t))
  "Return NAME's symbol in NSHELL.USER.  With INTERN NIL a name the package
does not hold yet gives a fresh uninterned symbol, which names no function or
macro, as the symbol INTERN would create does not."
  (or (find-symbol name (find-package "NSHELL.USER"))
      (if intern
          (intern name (find-package "NSHELL.USER"))
          (make-symbol name))))

(defun %resolve-reader-symbol (reader-result symbol &key (intern t))
  (multiple-value-bind (source-name escaped-p package-qualifier)
      (%reader-symbol-origin-info reader-result symbol)
    (if (null source-name)
        symbol
        (let* ((package-name
                 (and package-qualifier
                      (typecase package-qualifier
                        (package (package-name package-qualifier))
                        (string package-qualifier)
                        (symbol (symbol-name package-qualifier)))))
               (name (or (getf (%reader-symbol-origin reader-result symbol) :lisp-name)
                         (if escaped-p source-name (string-upcase source-name)))))
          (cond
            (package-name
             (let ((package (find-package package-name)))
               (unless package
                 (error "Unknown package qualifier ~S" package-name))
               (cond
                 ((not intern)
                  (or (find-symbol name package) (make-symbol name)))
                 ((eq package (find-package "KEYWORD"))
                  (intern name package))
                 (t
                  (or (find-symbol name package)
                      (intern name package))))))
            ((and (not escaped-p)
                  (find-symbol name (find-package "COMMON-LISP")))
             (if (string= name "COUNT")
                 (%find-user-symbol name :intern intern)
                 (find-symbol name (find-package "COMMON-LISP"))))
            (t (%find-user-symbol name :intern intern)))))))

(defun %materialize-reader-form (form reader-result)
  (cond
    ((and (consp form) (symbolp (car form))
          (let ((origin (%reader-symbol-origin reader-result (car form))))
            (and (getf origin :reader-prefix-p)
                 (equal (getf origin :package-qualifier) "NSHELL.USER")
                 (eq (getf origin :reader-prefix-kind) :unquote))))
     form)
    ((and (consp form)
          (symbolp (car form))
          (getf (%reader-symbol-origin reader-result (car form))
                :reader-prefix-p))
     (let* ((origin (%reader-symbol-origin reader-result (car form)))
            (source-name (getf origin :source-name))
            (package-qualifier (getf origin :package-qualifier))
            (operand (%materialize-reader-form (cadr form) reader-result)))
       ;; SBCL represents backquote with a quasiquote symbol and comma objects.
       (cond
         ((and (string-equal (or package-qualifier "") "CL")
               (string-equal (or source-name "") "QUASIQUOTE"))
          (list (quote sb-int:quasiquote) operand))
         ((and (string-equal (or package-qualifier "") "CL")
               (string-equal (or source-name "") "UNQUOTE"))
          (sb-impl::%default-comma-constructor :expr operand :kind 0))
         ((and (string-equal (or package-qualifier "") "CL")
               (string-equal (or source-name "") "UNQUOTE-SPLICING"))
          (sb-impl::%default-comma-constructor :expr operand :kind 2))
         (t
          (cons (%resolve-reader-symbol reader-result (car form))
                (%materialize-reader-form (cdr form) reader-result))))))
    ((symbolp form) (%resolve-reader-symbol reader-result form))
    ((consp form)
     (cons (%materialize-reader-form (car form) reader-result)
           (%materialize-reader-form (cdr form) reader-result)))
    ((and (vectorp form) (not (stringp form)))
     (map (quote vector) (lambda (item)
                           (%materialize-reader-form item reader-result))
          form))
    (t form)))

(defun %make-reader-origin-overlay (reader-result)
  (let ((origins (make-hash-table :test #'eq)))
    (maphash (lambda (form span) (setf (gethash form origins) span))
             (nshell.domain.parsing:reader-result-form-span-map reader-result))
    origins))

(defun %source-form-span (form reader-result)
  (or (and *macro-expansion-origin-map*
           (gethash form *macro-expansion-origin-map*))
      (gethash form
               (nshell.domain.parsing:reader-result-form-span-map
                reader-result))
      (and (eq form (nshell.domain.parsing:reader-result-form reader-result))
           (nshell.domain.parsing:reader-result-source-span reader-result))))

(defun %copy-form-origins (source-form target-form reader-result)
  (let ((visited (make-hash-table :test #'eq)))
    (labels ((walk (source target)
               (when (and (consp source) (consp target)
                          (not (gethash source visited)))
                 (setf (gethash source visited) t)
                 (when (and (symbolp (car source))
                            (symbolp (car target))
                            *macro-expansion-symbol-origin-map*)
                   (let ((origin (%reader-symbol-origin reader-result
                                                       (car source))))
                     (when origin
                       (setf (gethash (car target)
                                      *macro-expansion-symbol-origin-map*)
                             origin))))
                 (let ((span
                         (%source-form-span source reader-result)))
                   (when (and span *macro-expansion-origin-map*)
                     (setf (gethash target *macro-expansion-origin-map*) span)))
                 (walk (car source) (car target))
                 (walk (cdr source) (cdr target)))
               (when (and (vectorp source) (not (stringp source))
                          (vectorp target) (not (stringp target)))
                 (let ((span
                         (%source-form-span source reader-result)))
                   (when (and span *macro-expansion-origin-map*)
                     (setf (gethash target *macro-expansion-origin-map*) span))
                   (loop for left across source
                         for right across target
                         do (walk left right))))))
      (walk source-form target-form)))
  target-form)

(defun %propagate-expansion-origin (form span)
  (when (and span *macro-expansion-origin-map*)
    (let ((visited (make-hash-table :test #'eq)))
      (labels ((walk (node)
                 (when (and (or (consp node)
                                (and (vectorp node) (not (stringp node))))
                            (not (gethash node visited)))
                   (setf (gethash node visited) t)
                   (unless (gethash node *macro-expansion-origin-map*)
                     (setf (gethash node *macro-expansion-origin-map*) span))
                   (cond
                     ((consp node)
                      (walk (car node))
                      (walk (cdr node)))
                     ((and (vectorp node) (not (stringp node)))
                      (map nil #'walk node))))))
        (walk form))))
  form)

(defun %head-source-separator (source)
  (loop with in-bars-p = nil
        with escaped-p = nil
        for index below (length source)
        for character = (char source index)
        do (cond
             (escaped-p (setf escaped-p nil))
             ((char= character #\\) (setf escaped-p t))
             ((char= character #\|) (setf in-bars-p (not in-bars-p)))
             ((and (not in-bars-p) (char= character #\:))
              (return index)))))

(defun %decode-head-source-part (source start end)
  (with-output-to-string (decoded)
    (loop with in-bars-p = nil
          with escaped-p = nil
          for index from start below end
          for character = (char source index)
          do (cond
               (escaped-p
                (write-char character decoded)
                (setf escaped-p nil))
               ((char= character #\\) (setf escaped-p t))
               ((char= character #\|) (setf in-bars-p (not in-bars-p)))
               (t (write-char character decoded))))))

(defun %parse-head-source (source)
  (let* ((source (or source ""))
         (forced-p (and (plusp (length source))
                        (char= (char source 0) #\^)))
         (token (if forced-p (subseq source 1) source))
         (separator (%head-source-separator token))
         (name-start
           (if separator
               (if (and (< (1+ separator) (length token))
                        (char= (char token (1+ separator)) #\:))
                   (+ separator 2)
                   (1+ separator))
               0))
         (package-source (and separator
                              (subseq token 0 separator)))
         (package-escaped-p
           (and package-source
                (plusp (length package-source))
                (char= (char package-source 0) #\|)))
         (package-name
           (cond
             ((and separator (zerop separator)) "KEYWORD")
             (separator
              (let ((decoded (%decode-head-source-part
                              token 0 separator)))
                (if package-escaped-p decoded (string-upcase decoded))))))
         (name (%decode-head-source-part token name-start (length token)))
         (escaped-p
           (and (< name-start (length token))
                (char= (char token name-start) #\|))))
    (values name escaped-p package-name forced-p)))

(defun %cl-head-name (name escaped-p)
  (if escaped-p name (string-upcase name)))

(defparameter +new-value-form-names+
  '("capture" "capture-lines" "capture-json" "status" "run" "glob" "files"
    "str" "with-env" "out" "view" "clip" "?-"))

(defun %evaluator-aware-head-p (name escaped-p)
  (and (not escaped-p)
       (or (member (string-downcase name) +new-value-form-names+ :test #'string=)
           (member (string-upcase name)
                   '("IF" "WHEN" "UNLESS" "AND" "OR" "NOT" "LET" "LET*"
                     "PROGN" "COND" "CASE" "HANDLER-CASE" "DEFUN" "DEFMACRO"
                     "DEFINE-SHELL-FUNCTION" "DEFCMD" "LOOP" "FUNCTION")
                   :test #'string=))))

(defun %user-package-function-or-macro-p (name)
  (multiple-value-bind (symbol status)
      (find-symbol name (find-package "NSHELL.USER"))
    (and symbol (member status '(:internal :external))
         (or (fboundp symbol) (macro-function symbol)))))

(defun %peek-shell-function-p (context name escaped-p)
  (multiple-value-bind (binding found-p)
      (peek-shell-function (context-shell-function-registry context)
                           name
                           :scope (active-shell-function-scope)
                           :escaped-p escaped-p)
    (declare (ignore binding))
    found-p))

(defun %command-path-candidate-p (context name)
  (not (null (%resolve-command-path-candidates context name))))

(defun %classify-sexp-head-v08 (context head-source)
  (multiple-value-bind (name escaped-p package-name forced-p)
      (%parse-head-source head-source)
    (cond
      (forced-p :command-island)
      (package-name :host-form)
      ((%evaluator-aware-head-p name escaped-p) :host-form)
      ((and escaped-p (%evaluator-aware-head-p name nil)) :host-form)
      ((let ((history (%user-definition-history context name escaped-p)))
         (when history
           (if (member (first history) '(:function :macro))
               :host-form
               :command-island))))
      ((%user-package-function-or-macro-p (%cl-head-name name escaped-p)) :host-form)
      ((and (not escaped-p)
            (or (nth-value 1 (gethash name (shell-context-sexp-alias-table context)))
                (nth-value 1 (gethash name (shell-context-alias-table context)))))
       :command-island)
      ((%peek-shell-function-p context name escaped-p) :command-island)
      ((nth-value 1 (lookup-builtin-binding name)) :command-island)
      ((%command-path-candidate-p context name) :command-island)
      ((let ((symbol (find-symbol (%cl-head-name name escaped-p) "CL")))
         (and symbol
              (or (special-operator-p symbol) (macro-function symbol) (fboundp symbol))))
       :host-form)
      (t :command-island))))

(defparameter +resolution-collision-names+ '("sort" "find" "sleep" "time" "open"))

(defparameter +resolution-special-names+
  (append '("if" "when" "unless" "cond" "case" "and" "or" "not" "progn" "prog1"
            "let" "let*" "flet" "labels" "block" "return" "return-from" "dolist"
            "dotimes" "loop" "lambda" "function" "quote" "setf" "incf" "decf"
            "push" "handler-case" "handler-bind" "unwind-protect" "ignore-errors"
            "defun" "defmacro" "defcmd" "define-shell-function" "defvar" "defparameter"
            "->" "where" "select" "sort-by" "take" "count" "first")
          +new-value-form-names+))

(defun classify-sexp-head-v09 (context head-source)
  (multiple-value-bind (name escaped-p package-name forced-p)
      (%parse-head-source head-source)
    (cond
      (forced-p (values :command-island "2.1-1 forced"))
      ((member head-source '("|" "|&" "&") :test #'string=)
       (values :syntax "2.1-2 syntax"))
      (package-name (values :host-form "2.1-3 package"))
      ((and (not escaped-p)
            (member (string-downcase name) +resolution-special-names+ :test #'string=))
       (values :host-form "2.1-4 special"))
      ((let ((history (%user-definition-history context name escaped-p)))
         (when history
           (values
            (if (member (first history) '(:function :macro))
                :host-form
                :command-island)
            "2.1-5 user"))))
      ((%user-package-function-or-macro-p (%cl-head-name name escaped-p))
       (values :host-form "2.1-5 user"))
      ((or
        (and (not escaped-p)
             (or (nth-value 1 (gethash name (shell-context-sexp-alias-table context)))
                 (nth-value 1 (gethash name (shell-context-alias-table context)))
                 (nth-value 1 (gethash name (shell-context-abbreviation-table context)))))
        (%peek-shell-function-p context name escaped-p))
       (values :command-island "2.1-5 user"))
      ((nth-value 1 (lookup-builtin-binding name))
       (values :command-island "2.1-6 builtin"))
      ((and (not escaped-p) (member name +resolution-collision-names+ :test #'string=))
       (values :command-island "2.1-7 collision"))
      ((let ((symbol (find-symbol (%cl-head-name name escaped-p) "CL")))
         (and symbol (or (macro-function symbol) (fboundp symbol))))
       (values :host-form "2.1-8 cl"))
      (t (values :command-island "2.1-9 external")))))

(defun value-position-find-collision-p (context head)
  (and head
       (string= head "find")
       (string= "2.1-7 collision"
                (nth-value 1 (classify-sexp-head-v09 context head)))))

(defconstant +use-v08-resolution+ t)

(defun classify-sexp-head (context head-source)
  (if +use-v08-resolution+
      (%classify-sexp-head-v08 context head-source)
      (classify-sexp-head-v09 context head-source)))

(progn
  (defvar *migration-warning-handler* nil)
  (defun %migration-list-rewrite (reader-result span)
    (let* ((source (and reader-result (nshell.domain.parsing:reader-result-source reader-result)))
           (text (and source span (subseq source (first span) (second span)))))
      (if (and text (> (length text) 1) (char= (char text 0) #\$)
               (every (lambda (c) (or (alphanumericp c) (char= c #\_))) (subseq text 1)))
          (format nil "~a(if (listp ~a) (format nil \"~~{~~a~~^ ~~}\" ~a) ~a)"
                  (if (consp (nshell.domain.parsing:reader-result-form reader-result)) "," "")
                  text text text)
          "join variable values explicitly into one argument"))))

(defun %warn-resolution-change (context reader-result span code rewrite)
  (let* ((source (and reader-result (nshell.domain.parsing:reader-result-source reader-result)))
         (path (and reader-result (nshell.domain.parsing:reader-result-source-path reader-result)))
         (key (list path source span code rewrite))
         (state (shell-context-migration-warning-state context)))
    (sb-thread:with-mutex ((car state))
      (unless (gethash key (cdr state))
        (setf (gethash key (cdr state)) t)
        (when *migration-warning-handler*
          (funcall *migration-warning-handler* code source span rewrite path))
        (cond
          ((string= code "W_STATUS_AS_VALUE")
           (format *error-output* "~&~a: command status used as a value; use ~a~%" code rewrite))
          ((member code '("W_KEYWORD_ARGUMENT" "W_LIST_SPLICE" "W_NO_MATCH" "W_DEFUN_WORD_ARGS" "W_BARE_LINE_UNQUOTE" "W_MID_WORD_SPECIAL" "W_BRACE_EXPANSION") :test #'string=)
           (format *error-output* "~&~a: behavior will change~@[; use ~a~]~%" code rewrite))
          (t (format *error-output* "~&~a: name resolution will change; use ~a~%" code rewrite)))))))

(defun %user-definition-history (context name &optional escaped-p)
  (let ((state (shell-context-migration-warning-state context)))
    (sb-thread:with-mutex ((car state))
      (loop for (kind spelling definition-escaped-p) in (gethash
                                                         (list :user-definition
                                                               (string-upcase name))
                                                         (cdr state))
            when (if (member kind (list :function :macro))
                     (if definition-escaped-p
                         (and escaped-p (string= spelling name))
                         (and (not escaped-p)
                              (string= (string-upcase spelling) (string-upcase name))))
                     (and (eql (not (null definition-escaped-p)) (not (null escaped-p)))
                          (string= spelling name)))
            collect kind))))

(defun %record-user-definition (context name
                                kind
                                reader-result
                                span
                                &optional
                                  escaped-p)
  (let* ((state (shell-context-migration-warning-state context))
         (key (list :user-definition (string-upcase name)))
         (old
          (sb-thread:with-mutex ((car state))
            (let ((old (gethash key (cdr state))))
              (setf (gethash key (cdr state)) (cons (list kind name escaped-p)
                                                    (remove-if
                                                     (lambda (entry)
                                                       (and (eq kind (first entry))
                                                            (if (member kind
                                                                        (list :function
                                                                              :macro))
                                                                (eql escaped-p
                                                                     (third entry))
                                                                (and
                                                                 (string= name
                                                                          (second entry))
                                                                 (eql escaped-p
                                                                      (third entry))))))
                                                     old)))
              (mapcar (function first) old)))))
    (when
        (or (and (eq kind :function) (intersection old (list :alias :command :shell-function)))
            (and (member kind (list :alias :command :shell-function)) (member :function old)))
      (%warn-resolution-change context
                               reader-result
                               span
                               "W_NAME_CONFLICT"
                               (format nil "a distinct name for ~a" name)))
    (when
        (and +use-v08-resolution+
             (member kind (list :function :alias :abbreviation :shell-function))
             (reserved-definition-name-p name))
      (%warn-resolution-change context
                               reader-result
                               span
                               "W_REDEFINITION"
                               (format nil "a different name from ~a" name)))))

(defun %forget-user-definition (context name kind)
  (let ((state (shell-context-migration-warning-state context)))
    (sb-thread:with-mutex ((car state))
      (let ((key (list :user-definition (string-upcase name))))
        (setf (gethash key (cdr state)) (remove-if
                                         (lambda (entry)
                                           (and (eq kind (first entry))
                                                (string= name (second entry))))
                                         (gethash key (cdr state))))))))

(defun %source-head-token (source span)
  (when (and source span)
    (let ((position (1+ (first span)))
          (end (second span)))
      (loop while (< position end)
            for character = (char source position)
            do (cond
                 ((find character
                        (quote (#\Space #\Tab #\Newline #\Return)))
                  (incf position))
                 ((char= character #\;)
                  (loop while (and (< position end)
                                   (char/= (char source position) #\Newline))
                        do (incf position)))
                 (t (return))))
      (let ((start position))
        (loop with in-bars-p = nil
              with escaped-p = nil
              while (< position end)
              for character = (char source position)
              do (cond
                   (escaped-p (setf escaped-p nil) (incf position))
                   ((char= character #\\)
                    (setf escaped-p t)
                    (incf position))
                   ((char= character #\|)
                    (setf in-bars-p (not in-bars-p))
                    (incf position))
                   ((and (not in-bars-p)
                         (find character
                               (quote (#\Space #\Tab #\Newline #\Return
                                       #\; #\)))))
                    (return-from %source-head-token
                      (subseq source start position)))
                   (t (incf position)))
              finally (return (subseq source start position)))))))

(defun %form-head-source (form reader-result)
  (%source-head-token
   (nshell.domain.parsing:reader-result-source reader-result)
   (%source-form-span form reader-result)))
(defun reader-result-head-source (reader-result)
  (let* ((form (nshell.domain.parsing:reader-result-form reader-result))
         (source (nshell.domain.parsing:reader-result-source reader-result))
         (span (nshell.domain.parsing:reader-result-source-span reader-result))
         (start (and source span (first span)))
         (position (and start (< start (length source)) (char= (char source start) #\() (1+ start))))
    (when position
      (loop while (and (< position (length source)) (find (char source position) (list #\Space #\Tab #\Newline #\Return)))
            do (incf position)))
    (cond
      ((and position (< position (length source)) (char= (char source position) #\|)
            (< (1+ position) (length source))
            (find (char source (1+ position)) (list #\Space #\Tab #\Newline #\Return #\&)))
       (if (char= (char source (1+ position)) #\&) "|&" "|"))
      ((and (consp form) (symbolp (first form))) (%form-head-source form reader-result)))))

(defun %source-backed-form-p (form reader-result)
  (or (gethash
       form
       (nshell.domain.parsing:reader-result-form-span-map reader-result))
      (eq form (nshell.domain.parsing:reader-result-form reader-result))))

(defun %source-backed-command-form-p (form reader-result)
  (or (%source-backed-form-p form reader-result)
      (and (%source-form-span form reader-result)
           (or (zerop *macro-expansion-depth*)
               (and (consp form)
                    *macro-expansion-symbol-origin-map*
                    (gethash (first form)
                             *macro-expansion-symbol-origin-map*))))))

(defun %symbol-command-classification-v08 (context symbol)
  (let* ((package (symbol-package symbol))
         (origin (and *macro-expansion-symbol-origin-map*
                      (gethash symbol *macro-expansion-symbol-origin-map*)))
         (source-name (%origin-field origin :source-name))
         (escaped-p (%origin-field origin :escaped-p))
         (package-qualifier
           (%origin-field origin :package-qualifier :package))
         (name (or source-name (symbol-name symbol))))
    (cond
      (package-qualifier :host-form)
      ((and package (not (string= (package-name package) "NSHELL.USER")))
       :host-form)
      ((and (null origin)
            (or (null package)
                (string= (package-name package) "KEYWORD")))
       :host-form)
      ((and (not escaped-p)
            (%evaluator-aware-head-p name nil))
       :host-form)
      ((and (string= (package-name package) "NSHELL.USER")
            (or (fboundp symbol) (macro-function symbol)))
       :host-form)
      ((and (not escaped-p)
            (or (nth-value 1
                           (gethash name
                                    (shell-context-sexp-alias-table context)))
                (nth-value 1
                           (gethash name (shell-context-alias-table context)))))
       :command-island)
      ((%peek-shell-function-p context name escaped-p) :command-island)
      ((nth-value 1 (lookup-builtin-binding name)) :command-island)
      ((%command-path-candidate-p context name) :command-island)
      ((and (not escaped-p)
            (let ((host-symbol (find-symbol (string-upcase name) "CL")))
              (and host-symbol
                   (or (special-operator-p host-symbol)
                       (macro-function host-symbol)
                       (fboundp host-symbol)))))
       :host-form)
      (t :command-island))))

(defun %symbol-command-classification-v09 (context symbol)
  (let* ((origin
          (and *macro-expansion-symbol-origin-map*
               (gethash symbol *macro-expansion-symbol-origin-map*)))
         (qualifier (%origin-field origin :package-qualifier :package))
         (name (or (%origin-field origin :source-name) (symbol-name symbol)))
         (escaped-p (%origin-field origin :escaped-p)))
    (cond
      (qualifier :host-form)
      ((and (null origin)
            (symbol-package symbol)
            (eq (symbol-package symbol) (find-package "COMMON-LISP"))) :host-form)
      (t
       (classify-sexp-head-v09 context
                               (if escaped-p
                                   (format nil "|~a|" name)
                                   name))))))

(defun %symbol-command-classification (context symbol)
  (if +use-v08-resolution+
      (%symbol-command-classification-v08 context symbol)
      (%symbol-command-classification-v09 context symbol)))

(defun %form-command-classification (context form reader-result)
  (if (%source-backed-command-form-p form reader-result)
      (classify-sexp-head context (%form-head-source form reader-result))
      (%symbol-command-classification context (first form))))

(defun %resolve-form-operator (context form reader-result &key (intern t))
  "Return the operator FORM's head names.  INTERN NIL (explain) interns no
name: an unknown name resolves to an uninterned symbol instead."
  (let ((head (first form)))
    (if (or (not (%source-backed-form-p form reader-result))
            (not (symbolp head))
            (null (%reader-symbol-origin reader-result head)))
        (if (symbolp head)
            (%resolve-reader-symbol reader-result head :intern intern)
            head)
        (multiple-value-bind (source-name escaped-p package-qualifier)
            (%reader-symbol-origin-info reader-result head)
          (cond
            (package-qualifier
             (%resolve-reader-symbol reader-result head :intern intern))
            (escaped-p (%find-user-symbol source-name :intern intern))
            ((%evaluator-aware-head-p source-name nil)
             (or (find-symbol (string-upcase source-name) "CL")
                 (%find-user-symbol (string-upcase source-name) :intern intern)))
            ((%user-package-function-or-macro-p source-name)
             (%find-user-symbol source-name :intern intern))
            ((find-symbol (string-upcase source-name) "CL")
             (if (string-equal source-name "count")
                 (%find-user-symbol "COUNT" :intern intern)
                 (find-symbol (string-upcase source-name) "CL")))
            (t (%find-user-symbol (string-upcase source-name) :intern intern)))))))

(defun %reader-pipeline-form-p (form reader-result)
  (and (consp form)
       (let* ((head (first form))
              (name (if (symbolp head)
                        (or (nth-value 0
                             (%reader-symbol-origin-info reader-result head))
                            (symbol-name head))
                        nil)))
         (or (and name (member name '("|" "|&") :test #'string=))
             (member head '(:pipeline :pipeline-stderr-to-stdout))))))

(defun %command-form->ast (context form reader-result)
  (let ((form-span-map (make-hash-table :test (function eq))))
    (setf (gethash form form-span-map)
          (%source-form-span form reader-result))
    (nshell.domain.parsing:command-form->ast
     (nshell.domain.parsing:reader-result-source reader-result) form form-span-map (lambda (head-source) (classify-sexp-head context head-source))
     :symbol-origins (nshell.domain.parsing:reader-result-symbol-origins reader-result)
     :migration-cache (nshell.domain.parsing:reader-result-migration-cache reader-result))))

(defun %proper-list-p (value)
  (loop with slow = value
        with fast = value
        do (cond
             ((null fast) (return t))
             ((atom fast) (return nil))
             (t (setf fast (cdr fast))))
           (cond
             ((null fast) (return t))
             ((atom fast) (return nil))
             (t (setf fast (cdr fast) slow (cdr slow))))
           (when (eq fast slow) (return nil))))

(defun %lower-host-commands (context form reader-result invoke &optional variables (position :value))
  (labels ((lower (node vars place)
             (%lower-host-commands context node reader-result invoke vars place))
           (body (forms vars)
             (mapcar (lambda (item) (lower item vars :stream)) forms)))
    (cond
      ((atom form) form)
      ((eq (first form) 'cl:quote) form)
      ((and (symbolp (first form))
            (gethash (first form) *macro-expansion-symbol-origin-map*)
            (%source-backed-command-form-p form reader-result)
            (eq (%form-command-classification context form reader-result) :command-island))
       `(funcall ',invoke ',form ',position
                 (list ,@(mapcar (lambda (variable) `(cons ',variable ,variable)) variables))))
      ((member (first form) '(cl:let cl:let*) :test #'eq)
       (let ((vars variables)
             (sequential (eq (first form) 'cl:let*))
             (new-bindings nil))
         (dolist (binding (second form))
           (let ((name (if (consp binding) (first binding) binding)))
             (push (if (consp binding)
                       (cons name (mapcar (lambda (value) (lower value vars :value)) (rest binding)))
                       binding)
                   new-bindings)
             (when sequential (pushnew name vars))))
         (unless sequential
           (dolist (binding (second form))
             (pushnew (if (consp binding) (first binding) binding) vars)))
         (list* (first form) (nreverse new-bindings) (body (cddr form) vars))))
      ((eq (first form) 'cl:lambda)
       (list* 'cl:lambda (second form)
              (body (cddr form) (append (%function-lambda-list-variables (second form)) variables))))
      ((eq (first form) 'cl:block)
       (list* 'cl:block (second form) (body (cddr form) variables)))
      ((member (first form) '(cl:progn cl:tagbody) :test #'eq)
       (cons (first form) (body (rest form) variables)))
      ((eq (first form) 'cl:if)
       (list* 'cl:if (lower (second form) variables :test)
              (mapcar (lambda (branch) (lower branch variables position)) (cddr form))))
      ((member (first form) '(cl:when cl:unless) :test #'eq)
       (list* (first form) (lower (second form) variables :test) (body (cddr form) variables)))
      ((eq (first form) 'cl:declare) form)
      (t (cons (first form)
               (mapcar (lambda (argument) (lower argument variables :value)) (rest form)))))))

(defun %ensure-value-command (context ast reader-result)
  (multiple-value-bind (kind binding)
      (if (nshell.domain.parsing:command-node-p ast)
          (%resolve-command-stage-binding context ast :autoload nil)
          (values nil nil))
    (unless (and (eq kind :builtin) (builtin-binding-value-handler binding))
      (let* ((span (nshell.domain.parsing:ast-node-span ast))
             (source (nshell.domain.parsing:reader-result-source reader-result))
             (text (if (and source span) (subseq source (first span) (second span)) "command")))
        (error 'value-position-error
               :source-span span
               :source-path (nshell.domain.parsing:reader-result-source-path reader-result)
               :cause (make-condition 'simple-error
                                      :format-control "Command in value position; use (capture ~a)."
                                      :format-arguments (list text)))))))

(defun %eval-command-value-operand
    (context form reader-result lexical-environment &optional shell-reference-p)
  (%reject-opaque-dispatch-markers form reader-result)
  (if (symbolp form)
      (let ((symbol (%resolve-reader-symbol reader-result form)))
        (multiple-value-bind (value found-p)
            (%lexical-value lexical-environment symbol)
          (cond
            (found-p value)
            ((keywordp symbol) symbol)
            ((and (not shell-reference-p) (or (eq symbol t) (null symbol))) symbol)
            ((and (boundp symbol) (not (and shell-reference-p (constantp symbol)))) (symbol-value symbol))
            (t
             (let ((name (nth-value 0
                                    (%reader-symbol-origin-info
                                     reader-result form)))
                   (package-qualifier
                     (nth-value 2 (%reader-symbol-origin-info
                                   reader-result form))))
               (when (and (null name)
                          (symbolp symbol)
                          (symbol-package symbol)
                          (string= (package-name (symbol-package symbol))
                                   "NSHELL.USER"))
                 (setf name (symbol-name symbol)))
               (if (or package-qualifier (null name)
                       (and (null (%reader-symbol-origin reader-result form))
                            (symbol-package symbol)
                            (not (string= (package-name (symbol-package symbol))
                                          "NSHELL.USER"))))
                   (error 'unbound-variable :name symbol)
                   (or (and (shell-context-environment context)
                            (nshell.domain.environment:env-get
                             (shell-context-environment context) name))
                       (unless shell-reference-p ""))))))))
      (%eval-form context form reader-result lexical-environment :value)))

(defun %evaluate-command-value-form (context value-form reader-result lexical-environment)
  (let* ((span (nshell.domain.parsing:command-value-form-source-span value-form))
         (form (let* ((parsed (nshell.domain.parsing:command-value-form-form value-form))
                      (source (nshell.domain.parsing:reader-result-source reader-result))
                      (operand-span (and source (nshell.domain.parsing:command-value-form-operand-span source value-form)))
                      (head (and operand-span (%source-head-token source operand-span))))
                 (if (or (eq (nshell.domain.parsing:command-value-form-kind value-form) :quoted)
                         (null operand-span) (value-position-find-collision-p context head))
                     parsed
                     (or (block found
                           (maphash (lambda (candidate candidate-span)
                                      (when (equal operand-span candidate-span)
                                        (return-from found candidate)))
                                    (nshell.domain.parsing:reader-result-form-span-map reader-result)))
                         parsed)))))
    (labels ((source-form-at-span ()
               (block found
                 (maphash (lambda (candidate candidate-span)
                            (when (equal span candidate-span)
                              (return-from found candidate)))
                          (nshell.domain.parsing:reader-result-form-span-map reader-result))
                 (maphash (lambda (symbol origin)
                            (when (equal span (%origin-field origin :source-span))
                              (return-from found symbol)))
                          (nshell.domain.parsing:reader-result-symbol-origins reader-result))
                 nil))
             (positional-reference-fields (source-form)
               (multiple-value-bind (source-name escaped-p package-qualifier)
                   (%reader-symbol-origin-info reader-result source-form)
                 (cond
                   ((and source-name (not escaped-p) (null package-qualifier)
                         (or (string= source-name "argv")
                             (and (>= (length source-name) 6)
                                  (string= source-name "argv[" :end1 5 :end2 5))))
                    (let ((nshell.domain.expansion:*positional-args* (%lexical-argv-or-positional-args lexical-environment)))
                      (nshell.domain.expansion:argv-reference-fields (concatenate (quote string) "$" source-name))))
                   ((and source-name (not escaped-p) (null package-qualifier)
                         span (char= (char (nshell.domain.parsing:reader-result-source reader-result) (first span)) #\$)
                         (position #\[ source-name) (char= (char source-name (1- (length source-name))) #\]))
                    (let* ((name (subseq source-name 0 (position #\[ source-name)))
                           (symbol (find-symbol (string-upcase name) (or (symbol-package source-form) (find-package "NSHELL.USER"))))
                           (environment (shell-context-environment context))
                           (text (concatenate 'string "$" source-name)))
                      (multiple-value-bind (value found-p) (%lexical-value lexical-environment symbol)
                        (when found-p
                          (setf environment (nshell.domain.environment:env-set-values
                                             environment name
                                             (cond ((null value) nil)
                                                   ((listp value) (mapcar (function argv-scalar-string) value))
                                                   (t (list (argv-scalar-string value)))) nil))))
                      (multiple-value-bind (fields next recognized-p)
                          (nshell.domain.expansion::%variable-reference-at text 0 (length text) environment)
                        (declare (ignore next))
                        (values fields recognized-p))))
                   (t (values nil nil)))))
             (field-arguments (fields)
               (mapcar (lambda (field)
                         (nshell.domain.parsing:make-evaluated-command-arg
                          field span nil nil))
                       fields)))
      (progn
        (%reject-opaque-dispatch-markers (or (source-form-at-span) form) reader-result)
        (let* ((source (nshell.domain.parsing:reader-result-source reader-result))
               (root (nshell.domain.parsing:reader-result-form reader-result)))
          (when (and source span (nshell.domain.parsing::ast-node-p root)
                     (< (first span) (length source)) (char= (char source (first span)) #\,))
            (let* ((node-span (and (nshell.domain.parsing:command-node-p root)
                                   (null (nshell.domain.parsing:command-node-environment-assignments root))
                                   (null (nshell.domain.parsing:command-node-redirects root))
                                   (nshell.domain.parsing:ast-node-span root)))
                   (rewrite (and node-span
                                 (format nil "(~a)" (subseq source (first node-span) (second node-span))))))
              (%warn-resolution-change context reader-result span "W_BARE_LINE_UNQUOTE" rewrite)))))
      (let* ((source-form (source-form-at-span))
             (origin (and (consp source-form) (%reader-symbol-origin reader-result (first source-form))))
             (name (and (symbolp form) (nth-value 0 (%reader-symbol-origin-info reader-result form)))))
        (when (and name (equal (getf origin :package-qualifier) "NSHELL.USER")
                   (eq (getf origin :reader-prefix-kind) :unquote)
                   (let ((environment (shell-context-environment context)))
                     (multiple-value-bind (lexical-value lexical-p)
                         (%lexical-value lexical-environment (%resolve-reader-symbol reader-result form))
                       (cond
                         (lexical-p (and (listp lexical-value) (cdr lexical-value)))
                         ((and (string= name "argv")
                               (not (nshell.domain.environment:env-defined-p environment name))) nil)
                         ((find #\[ name) (let ((reference (concatenate (quote string) "$" name)))
                           (cdr (nshell.domain.expansion::%variable-reference-at
                                 reference 0 (length reference) environment))))
                         (t (let ((values (nshell.domain.environment:env-get-values environment name)))
                              (or (null values) (cdr values))))))))
          (%warn-resolution-change context reader-result span "W_LIST_SPLICE" (%migration-list-rewrite reader-result span))))
      (when (and +use-v08-resolution+ (eq (nshell.domain.parsing:command-value-form-kind value-form) :value))
        (let* ((source (nshell.domain.parsing:reader-result-source reader-result))
               (operand-span (and source (nshell.domain.parsing:command-value-form-operand-span source value-form)))
               (head (and operand-span (%source-head-token source operand-span))))
          (when (value-position-find-collision-p context head)
            (%warn-resolution-change context reader-result span "W_VALUE_POSITION" "(cl:find ...)"))))
      (case (nshell.domain.parsing:command-value-form-kind value-form)
        (:quoted
         (list (nshell.domain.parsing:make-evaluated-command-arg
                (or (and (consp form) span
                         (let ((source (nshell.domain.parsing:reader-result-source reader-result)))
                           (and source (< (first span) (second span))
                                (<= (second span) (length source))
                                (char= (char source (first span)) (code-char 39))
                                (subseq source (1+ (first span)) (second span)))))
                    (and (symbolp form)
                         (nth-value 0 (%reader-symbol-origin-info reader-result form)))
                    (%materialize-reader-form form reader-result))
                span nil nil)))
        (:value
         (multiple-value-bind (fields positional-reference-p)
             (positional-reference-fields form)
           (if positional-reference-p
               (field-arguments fields)
               (let* ((source (nshell.domain.parsing:reader-result-source reader-result))
                      (prefix (and source span (< (first span) (length source))
                                   (char source (first span))))
                      (substitution-p (and prefix (char= prefix #\()))
                      (value (cond
                               ((and (or substitution-p
                                         (and prefix (char= prefix #\$) (consp form)))
                                     (eq (%form-classification context form reader-result) :command-island))
                                (%eval-capture-form context (list nil form) reader-result lexical-environment nil "capture"))
                               (t (nth-value 0 (%eval-command-value-operand
                                                context form reader-result lexical-environment
                                                (and prefix (char= prefix #\$))))))))
                 (progn
                   (when (and +use-v08-resolution+ prefix (char= prefix #\$) (symbolp form))
                     (let* ((name (nth-value 0 (%reader-symbol-origin-info reader-result form)))
                            (environment (shell-context-environment context)))
                       (multiple-value-bind (ignored found-p)
                           (%lexical-value lexical-environment (%resolve-reader-symbol reader-result form))
                         (declare (ignore ignored))
                         (let ((undefined-p (and (not found-p) name
                                                 (not (nshell.domain.environment:env-defined-p environment name)))))
                           (when (and name (not (and (not found-p) (string= name "pipestatus")))
                                      (or undefined-p (and (consp value) (cdr value))
                                          (and (not found-p)
                                               (cdr (nshell.domain.environment:env-get-values environment name)))))
                             (when (or (null *list-warning-external-command*)
                                       (%command-path-candidate-p context
                                        (nshell.domain.parsing:command-node-command *list-warning-external-command*)))
                               (%warn-resolution-change context reader-result span "W_LIST_SPLICE"
                                                        (%migration-list-rewrite reader-result span))))
                           (when undefined-p (setf value ""))))))
                   (mapcar (lambda (item)
                             (nshell.domain.parsing:make-evaluated-command-arg item span nil nil))
                           (if (and substitution-p (consp value) (%proper-list-p value))
                               value
                               (list value))))))))
        (:splice
         (multiple-value-bind (fields positional-reference-p)
             (positional-reference-fields form)
           (if positional-reference-p
               (field-arguments fields)
               (let ((value (nth-value 0 (%eval-command-value-operand context form reader-result lexical-environment))))
                 (unless (%proper-list-p value)
                   (error
                    (make-condition
                     (quote sexp-evaluation-syntax-error)
                     :source-span span
                     :source-path (nshell.domain.parsing:reader-result-source-path reader-result)
                     :cause
                     (make-condition
                      (quote simple-error)
                      :format-control "A command splice value must be a proper list."
                      :format-arguments nil))))
                 (mapcar (lambda (item)
                           (nshell.domain.parsing:make-evaluated-command-arg item span nil nil))
                         value)))))))))

(defun %evaluate-command-argument
    (context argument reader-result lexical-environment)
  (labels ((expansion-environment ()
             (let ((environment (shell-context-environment context))
                   (frames nil)
                   (names (mapcar (lambda (name) (cons name (string-upcase name)))
                                  (nshell.domain.expansion:variable-reference-names
                                   (nshell.domain.parsing:command-arg-value argument)))))
               (loop for frame = lexical-environment
                       then (%sexp-lexical-environment-parent frame)
                     while frame do (push frame frames))
               (dolist (frame frames environment)
                 (maphash
                  (lambda (symbol value)
                    (dolist (name names)
                      (when (string= (cdr name) (symbol-name symbol))
                        (setf environment
                              (nshell.domain.environment:env-set-values
                               environment (car name)
                               (cond ((null value) nil)
                                     ((listp value)
                                      (mapcar (function argv-scalar-string) value))
                                     (t (list (argv-scalar-string value))))
                               nil)))))
                  (%sexp-lexical-environment-table frame))))))
    (if (nshell.domain.parsing:command-arg-p argument)
        (progn
          (when (nshell.domain.parsing:command-arg-keyword-p argument)
            (%warn-resolution-change context reader-result
                                     (nshell.domain.parsing:command-arg-source-span argument)
                                     "W_KEYWORD_ARGUMENT"
                                     (prin1-to-string (nshell.domain.parsing:command-arg-value argument))))
          (when (and (nshell.domain.parsing:command-arg-expand-p argument)
                     (some (lambda (name)
                             (and (let* ((environment (expansion-environment))
                                    (values (nshell.domain.environment:env-get-values environment name)))
                               (and (not (and (string= name "argv")
                                              (not (nshell.domain.environment:env-defined-p environment name))))
                                    (or (null values) (cdr values))))
                                  (let* ((text (nshell.domain.parsing:command-arg-value argument))
                                         (needle (concatenate 'string "$" name)))
                                    (or (not (search needle text))
                                        (loop for start = (search needle text) then (search needle text :start2 (1+ start))
                                              while start
                                              thereis (let ((end (+ start (length needle))))
                                                        (not (and (< end (length text))
                                                                  (char= (char text end) #\[)
                                                                  (position #\] text :start (1+ end))))))))))
      (loop for fragment in (%source-arg-fragments argument)
            unless (eq (nshell.domain.parsing:command-fragment-quote-style fragment) :single)
              append (let ((nshell.domain.expansion::*fragment-escape-context*
                             (nshell.domain.expansion::%make-fragment-escape-context)))
                       (nshell.domain.expansion:variable-reference-names
                        (%protect-command-fragment-escapes
                         (nshell.domain.parsing:command-fragment-value fragment)
                         (nshell.domain.parsing:command-fragment-escaped-positions fragment)))))))
            (%warn-resolution-change context reader-result
                                     (nshell.domain.parsing:command-arg-source-span argument)
                                     "W_LIST_SPLICE"
                                     (%migration-list-rewrite reader-result
                                                              (nshell.domain.parsing:command-arg-source-span argument))))
          (loop for value in
                (if (nshell.domain.parsing:command-arg-expand-p argument)
                    (let ((*bare-sexp-substitution*
                             (lambda (text)
                               (let* ((reader (first (nshell.domain.parsing:read-submission text :reader-context :sexp)))
                                      (form (nshell.domain.parsing:reader-result-form reader)))
                                 (if (eq (%form-classification context form reader) :command-island)
                                     (let ((*bare-sexp-substitution* nil))
                                       (%execute-command-substitution-fields context (subseq text 1 (1- (length text)))))
                                     (let ((argument (nshell.domain.parsing:make-command-value-form :value form (list 0 (length text)))))
                                       (remove nil (mapcar (lambda (item)
                                                             (argv-scalar-string (nshell.domain.parsing:evaluated-command-arg-value item)))
                                                           (%evaluate-command-value-form context argument reader lexical-environment)))))))))
                      (let ((nshell.domain.expansion:*expand-posix-special-variables-p*
                             (or (null reader-result)
                                 (not (consp (nshell.domain.parsing:reader-result-form reader-result)))))
                            (nshell.domain.expansion:*positional-args* (%lexical-argv-or-positional-args lexical-environment)))
                        (%expand-source-arg-in-context
                         context argument (expansion-environment)
                         (lambda ()
                         (%warn-resolution-change context reader-result
                                                  (nshell.domain.parsing:command-arg-source-span argument)
                                                  "W_NO_MATCH" (prin1-to-string (nshell.domain.parsing:command-arg-value argument)))))))
                    (list
                     (nshell.domain.parsing:command-arg-value argument)))
              collect
                (nshell.domain.parsing:make-evaluated-command-arg
                 value
                 (nshell.domain.parsing:command-arg-source-span argument)
                 (nshell.domain.parsing:command-arg-glob-p argument)
                 (nshell.domain.parsing:command-arg-expand-p argument))))
        (%evaluate-command-value-form
         context argument reader-result lexical-environment))))


(defun %evaluate-command-arguments
    (context command-node reader-result lexical-environment)
  (let* ((arguments (nshell.domain.parsing:command-node-argument-forms command-node))
         (source (and reader-result (nshell.domain.parsing:reader-result-source reader-result))))
    (when (and +use-v08-resolution+ source
               (let ((cache (nshell.domain.parsing:reader-result-migration-cache reader-result)))
                 (multiple-value-bind (found present-p) (gethash :has-special cache)
                   (if present-p found
                       (setf (gethash :has-special cache)
                             (or (find #\, source) (find #\| source))))))
               (consp (nshell.domain.parsing:reader-result-form reader-result)))
      (let* ((cache (nshell.domain.parsing:reader-result-migration-cache reader-result))
             (key (list :warnings (nshell.domain.parsing:ast-node-span command-node))))
        (multiple-value-bind (warnings cached-p) (gethash key cache)
          (unless cached-p
            (let* ((scan-info
                     (or (gethash :warning-scan cache)
                         (cons (nshell.domain.parsing:scan-input
                                source :reader-context :auto
                                :head-classifier (lambda (head) (classify-sexp-head context head)))
                               0)))
                   (scan (car scan-info))
                   (scan-offset (cdr scan-info)))
              (dolist (token (nshell.domain.parsing:scan-result-tokens scan))
                (let* ((token-span (mapcar (lambda (position) (+ scan-offset position))
                                           (nshell.domain.parsing:scan-token-span token)))
                       (token-start (first token-span))
                       (dollar-p (and (plusp token-start) (find (char source (1- token-start)) (list #\$ #\,))))
                       (start (if dollar-p (1- token-start) token-start))
                       (argument
                         (find-if
                          (lambda (item)
                            (let ((span (typecase item
                                          (nshell.domain.parsing:command-arg
                                           (and (null (nshell.domain.parsing:command-arg-quote-style item))
                                                (nshell.domain.parsing:command-arg-source-span item)))
                                          (nshell.domain.parsing:command-value-form
                                           (nshell.domain.parsing:command-value-form-source-span item)))))
                              (and span (= start (first span)))))
                          arguments)))
                  (when (and argument
                             (or dollar-p
                                 (and (eq (nshell.domain.parsing:scan-token-kind token) :argument)
                                      (eq (nshell.domain.parsing:scan-token-reader-context token) :command-island))))
                    (let* ((span (list start (second token-span)))
                           (text (subseq source start (second token-span)))
                           (escaped-p nil) (comma-p nil) (bar-count 0)
                           (rewrite
                             (with-output-to-string (output)
                               (loop for character across text
                                     for index from 0
                                     do (cond
                                          (escaped-p (setf escaped-p nil))
                                          ((char= character #\\) (setf escaped-p t))
                                          ((and (> index 0) (char= character #\,))
                                           (write-char #\Space output)
                                           (setf comma-p t))
                                          ((and (> index 0) (char= character #\|))
                                           (incf bar-count)))
                                        (write-char character output)))))
                      (when (or comma-p (>= bar-count 2))
                        (push (list span
                                    (if (and comma-p (nshell.domain.expansion:brace-expansion-p text))
                                        "W_BRACE_EXPANSION" "W_MID_WORD_SPECIAL")
                                    (if comma-p rewrite
                                        (format nil "~s" (remove #\| text))))
                              warnings)))))))
            (setf warnings (nreverse warnings)
                  (gethash key cache) warnings))
          (dolist (warning warnings)
            (%warn-resolution-change context reader-result
                                     (first warning) (second warning) (third warning))))))
    (loop for argument in arguments
          append (%evaluate-command-argument
                  context argument reader-result lexical-environment))))

(define-condition redirect-target-error (sexp-evaluation-syntax-error) ()
  (:report (lambda (condition stream)
             (declare (ignore condition))
             (write-string "A redirect target must produce one value." stream)))
  (:default-initargs :error-code "E_REDIRECT_TARGET"))

(defun %evaluate-redirect-target-values
    (context command-node reader-result lexical-environment)
  (loop for redirect in
        (nshell.domain.parsing:command-node-redirects command-node)
        for target = (nshell.domain.parsing:ast-redirect-entry-target redirect)
        when (or (nshell.domain.parsing:command-arg-p target)
                 (nshell.domain.parsing:command-value-form-p target))
          collect
          (cons
           (nshell.domain.parsing:ast-redirect-entry-source-order redirect)
           (if (nshell.domain.parsing:command-arg-p target)
               (nshell.domain.parsing:make-evaluated-command-arg
                (nshell.domain.parsing:command-arg-value target)
                (nshell.domain.parsing:command-arg-source-span target)
                nil nil)
               (let* ((values (%evaluate-command-value-form
                               context target reader-result lexical-environment))
                      (value (and (first values)
                                  (nshell.domain.parsing:evaluated-command-arg-value
                                   (first values)))))
                 (unless (and (null (rest values)) value (not (listp value)))
                   (error 'redirect-target-error
                          :source-span
                          (nshell.domain.parsing:command-value-form-source-span target)
                          :source-path
                          (nshell.domain.parsing:reader-result-source-path reader-result)
                          :cause (make-condition 'simple-error
                                                 :format-control "A redirect target must produce one value."
                                                 :format-arguments nil)))
                 (first values))))))

(defun %command-node-head-source (command-node)
  (let ((origin (and *generated-command-head-origin-map*
                     (gethash command-node
                              *generated-command-head-origin-map*))))
    (or (and origin
             (let ((name (%origin-field origin :source-name)))
               (if (%origin-field origin :escaped-p)
                   (format nil "|~a|" name)
                   name)))
        (and *command-stage-reader-result*
           (%source-head-token
            (nshell.domain.parsing:reader-result-source
             *command-stage-reader-result*)
            (nshell.domain.parsing:ast-node-span command-node)))
        (nshell.domain.parsing:command-node-command command-node))))

(progn
  (defun %reader-alias-expanded-command-node (context command-node)
  (let ((head-source (%command-node-head-source command-node)))
    (multiple-value-bind (ignored-name escaped-p ignored-package forced-p)
        (%parse-head-source head-source)
      (declare (ignore ignored-name ignored-package))
      (if (or escaped-p forced-p
              (nshell.domain.parsing:command-node-force-external-p
               command-node)
              (nshell.domain.parsing:command-node-command-quote-style
               command-node))
          command-node
          (let* ((name
                   (nshell.domain.parsing:command-node-command command-node))
                 (alias
                   (gethash name (shell-context-alias-table context))))
            (if (or (null alias)
                    (nth-value
                     1
                     (gethash name
                              (shell-context-sexp-alias-table context))))
                command-node
                (let* ((reader-results
                         (nshell.domain.parsing:read-submission
                          alias :reader-context :bare-line))
                       (alias-node
                         (and (= (length reader-results) 1)
                              (nshell.domain.parsing:reader-result-form
                               (first reader-results)))))
                  (if (nshell.domain.parsing:command-node-p alias-node)
                      (nshell.domain.parsing:make-command-node
                       (nshell.domain.parsing:command-node-command alias-node)
                       (append
                        (nshell.domain.parsing:command-node-args alias-node)
                        (nshell.domain.parsing:command-node-args command-node))
                       (nshell.domain.parsing:ast-node-span command-node)
                       (nshell.domain.parsing:command-node-command-quote-style
                        alias-node)
                       (nshell.domain.parsing:command-node-command-fragments
                        alias-node)
                       (nshell.domain.parsing:command-node-redirects
                        command-node)
                       (nshell.domain.parsing:command-node-force-external-p
                        alias-node)
                       (append
                        (nshell.domain.parsing:command-node-argument-forms
                         alias-node)
                        (nshell.domain.parsing:command-node-argument-forms
                         command-node))
                       (nshell.domain.parsing:command-node-environment-assignments
                        command-node)
                       nil
                       (nshell.domain.parsing:alias-word-text-span
                        (nshell.domain.parsing:command-node-name-span command-node)))
                      command-node))))))))



  (defun %sync-sexp-alias-table (context argv template)
    (let ((table (shell-context-sexp-alias-table context)))
      (cond
        ((member (first argv) (list "-e" "--erase") :test #'string=)
         (dolist (alias-name (rest argv))
           (remhash alias-name table)))
        ((member (first argv) (list "-q" "--query") :test #'string=)
         nil)
        ((or (rest argv)
             (and (first argv)
                  (let ((equals (position #\= (first argv))))
                    (and equals (plusp equals)))))
         (let* ((definition (first argv))
                (equals (position #\= definition))
                (alias-name (if (and equals (plusp equals))
                                (subseq definition 0 equals)
                                definition)))
           (if template
               (setf (gethash alias-name table) template)
               (remhash alias-name table)))))))

  (defun %make-sexp-alias-builtin-binding (command-node builtin-binding)
    (let ((template
            (nshell.domain.parsing::command-node-alias-template command-node)))
      (make-builtin-binding
       (lambda (context argv)
         (multiple-value-bind (output status)
             (let ((*alias-checked-body*
                    (and template
                         (nshell.domain.parsing::command-node-alias-source
                          command-node))))
               (funcall (builtin-binding-handler builtin-binding) context argv))
           (when (zerop status)
             (%sync-sexp-alias-table context argv template))
           (values output status)))
       (builtin-binding-argument-mode builtin-binding))))

  (defun %resolve-command-stage-binding (context command-node &key (autoload t))
    ;; AUTOLOAD NIL (the AI safety classifier and gate) loads no function
    ;; file: a file the registry would load resolves to :SHELL-FUNCTION
    ;; without a binding.
    (let* ((command-node
             (%reader-alias-expanded-command-node context command-node))
           (head-info
             (multiple-value-list
              (%parse-head-source (%command-node-head-source command-node))))
           (escaped-p (second head-info))
           (package-name (third head-info))
           (forced-p (fourth head-info))
           (name
             (if escaped-p
                 (nshell.domain.parsing:command-node-command command-node)
                 (multiple-value-bind (expanded-name expansion-error)
                     (%expand-command-name-from-fragments
                      command-node
                      (shell-context-environment context)
                      (shell-context-filesystem context))
                   ;; A name that expands to zero or several fields has no
                   ;; single command to dispatch; NIL would reach
                   ;; MAKE-COMMAND-NODE below as an invalid name.
                   (when expansion-error
                     (error 'command-execution-plan-error
                            :source-span
                            (nshell.domain.parsing:ast-node-span command-node)
                            :operation :command-name-expansion
                            :cause
                            (make-condition
                             'simple-error
                             :format-control "~A"
                             :format-arguments
                             (list (string-right-trim
                                    '(#\Newline) expansion-error)))))
                   expanded-name)))
           (command-node
             (nshell.domain.parsing:make-command-node
              name
              (nshell.domain.parsing:command-node-args command-node)
              (nshell.domain.parsing:ast-node-span command-node)
              (nshell.domain.parsing:command-node-command-quote-style
               command-node)
              nil
              (nshell.domain.parsing:command-node-redirects command-node)
              (nshell.domain.parsing:command-node-force-external-p command-node)
              (nshell.domain.parsing:command-node-argument-forms command-node)
              (nshell.domain.parsing:command-node-environment-assignments
               command-node)
              (nshell.domain.parsing::command-node-alias-template
               command-node)
              (nshell.domain.parsing:command-node-name-span command-node)
              (nshell.domain.parsing::command-node-alias-source command-node)))
           (name (nshell.domain.parsing:command-node-command command-node)))
      (if (or forced-p
              (nshell.domain.parsing:command-node-force-external-p command-node))
          (values :external nil command-node)
          (multiple-value-bind (sexp-alias sexp-alias-found-p)
              (gethash name (shell-context-sexp-alias-table context))
            (if (and (null package-name)
                     (not escaped-p)
                     sexp-alias-found-p)
                (values :alias sexp-alias command-node)
                (multiple-value-bind (shell-binding shell-found-p)
                    (multiple-value-bind (binding found-p)
                        ;; peek-shell-function searches the same registry
                        ;; without the lookup-miss hook that loads a file.
                        (funcall (if autoload #'lookup-shell-function #'peek-shell-function)
                                 (context-shell-function-registry context)
                                 name :scope (active-shell-function-scope)
                                 :escaped-p escaped-p)
                      (if (or found-p autoload)
                          (values binding found-p)
                          (values nil
                                  (and (%autoload-function-file
                                        context
                                        (%shell-function-canonical-key name escaped-p))
                                       t))))
                  (if shell-found-p
                      (values :shell-function shell-binding command-node)
                      (multiple-value-bind (function-body function-found-p)
                          (gethash name (shell-context-function-table context))
                        (if function-found-p
                            (values :source-function function-body command-node)
                            (multiple-value-bind (builtin-binding builtin-found-p)
                                (lookup-builtin-binding name)
                              (cond
                                (builtin-found-p
                                 (values
                                  :builtin
                                  (if (string= name "alias")
                                      (%make-sexp-alias-builtin-binding
                                       command-node builtin-binding)
                                      builtin-binding)
                                  command-node))
                                ((%command-path-candidate-p context name)
                                 (values :external nil command-node))
                                (t
                                 (values :external nil command-node))))))))))))))

(defun evaluate-command-stage-in-context (context command-node)
  (multiple-value-bind (dispatch-kind binding command-node)
      (%resolve-command-stage-binding context command-node)
    (if (eq dispatch-kind :alias)
        (progn
          (unless (nshell.domain.parsing:command-node-p binding)
            (error "A SEXP alias must contain a typed command AST: ~S"
                   binding))
          (when (member
                 (nshell.domain.parsing:command-node-command command-node)
                 *sexp-command-alias-expansion-stack*
                 :test #'string=)
            (error "Recursive SEXP command alias: ~A"
                   (nshell.domain.parsing:command-node-command command-node)))
          (let* ((template-forms
                   (nshell.domain.parsing:command-node-argument-forms binding))
                 (invocation-forms
                   (nshell.domain.parsing:command-node-argument-forms
                    command-node))
                 (combined-forms (append template-forms invocation-forms))
                 (expanded-node
                   (nshell.domain.parsing:make-command-node
                    (nshell.domain.parsing:command-node-command binding)
                    (remove-if-not
                     #'nshell.domain.parsing:command-arg-p combined-forms)
                    (nshell.domain.parsing:ast-node-span command-node)
                    (nshell.domain.parsing:command-node-command-quote-style
                     binding)
                    (nshell.domain.parsing:command-node-command-fragments
                     binding)
                    (append
                     (nshell.domain.parsing:command-node-redirects binding)
                     (nshell.domain.parsing:command-node-redirects command-node))
                    (nshell.domain.parsing:command-node-force-external-p binding)
                    combined-forms
                    (append
                     (nshell.domain.parsing:command-node-environment-assignments
                      binding)
                     (nshell.domain.parsing:command-node-environment-assignments
                      command-node))
                    nil
                    (nshell.domain.parsing:alias-word-text-span
                     (nshell.domain.parsing:command-node-name-span command-node)))))
            (let ((*sexp-command-alias-expansion-stack*
                    (cons
                     (nshell.domain.parsing:command-node-command command-node)
                     *sexp-command-alias-expansion-stack*))
                  (*generated-command-head-origin-map*
                    (or *generated-command-head-origin-map*
                        (make-hash-table :test #'eq))))
              (setf (gethash expanded-node *generated-command-head-origin-map*)
                    (list :source-name
                          (nshell.domain.parsing:command-node-command binding)
                          :escaped-p nil))
              (evaluate-command-stage-in-context context expanded-node))))
        (progn
          (when (and (eq dispatch-kind :builtin)
                     (eq :value (builtin-binding-argument-mode binding))
                     (not (eq *command-stage-call-position* :value)))
            (error 'command-execution-plan-error
                   :source-span
                   (nshell.domain.parsing:ast-node-span command-node)
                   :operation :value-builtin-position
                   :cause
                   (make-condition
                    'simple-error
                    :format-control
                    "A :value builtin requires value position."
                    :format-arguments nil)))
          (make-evaluated-command-stage
           command-node dispatch-kind binding
           (let ((*list-warning-external-command* (and (eq dispatch-kind :external) command-node)))
             (%evaluate-command-arguments context command-node *command-stage-reader-result*
                                          *command-stage-lexical-environment*))
           (%evaluate-redirect-target-values
            context command-node *command-stage-reader-result*
            *command-stage-lexical-environment*)
           (mapcar
            (lambda (assignment)
              (%assignment-word-binding
               context
               (nshell.domain.parsing:command-arg-value assignment)))
            (nshell.domain.parsing:command-node-environment-assignments
             command-node)))))))



(defun %eval-command-ast-in-position
    (context ast reader-result lexical-environment position)
  (let* ((*command-test-position-p*
          (and (not *command-failure-handler-active-p*)
               (or (eq position :test)
                   (eq position :status-value))))
         (*command-stage-reader-result* reader-result)
         (*command-stage-lexical-environment* lexical-environment)
         (*command-evaluation-position*
          (progn (when (eq position :value)
                   (%ensure-value-command context ast reader-result))
                 position))
         (*command-stage-call-position*
          (if (and (nshell.domain.parsing:command-node-p ast)
                   (member position (list :value :status-value) :test (function eq)))
              :value
              :stream))
         (*current-user-evaluator-context* context)
         (*current-user-evaluator-position* position))
    (handler-bind
        ((command-failed
          (lambda (condition)
            (unless (and (not *track-defcmd-status*)
                         (member position (quote (:test :status-value))
                                 :test (function eq)))
              (when *track-defcmd-status* (setf (car *track-defcmd-status*) t))
              (setf *current-evaluation-status*
                    (or (command-failed-pipeline-status condition)
                        (car (last
                              (command-failed-stage-statuses
                               condition)))))))))
      (multiple-value-bind (value status pipeline-result)
          (if (nshell.domain.parsing:sequence-node-p ast)
              (execute-reader-ast-in-context
               context ast
               (lambda (stage-context command-node)
                 (evaluate-command-stage-in-context
                  stage-context command-node))
               (lambda (command-ast evaluator-thunk)
                 (call-with-command-failure-policy
                  context command-ast evaluator-thunk)))
              (call-with-command-failure-policy
               context ast
               (lambda ()
                 (execute-reader-ast-in-context
                  context ast
                  (lambda (stage-context command-node)
                    (evaluate-command-stage-in-context
                     stage-context command-node))))))
        (declare (ignore pipeline-result))
        (unless (and (not *track-defcmd-status*)
                     (member position (quote (:test :status-value))
                             :test (function eq)))
          (when *track-defcmd-status* (setf (car *track-defcmd-status*) t))
          (setf *current-evaluation-status* status))
        (values
         (case position
           (:test (zerop status))
           (:status-value status)
           (:value value)
           (otherwise value)))))))

(defun %eval-body (context forms reader-result lexical-environment position)
  (cond
    ((null forms) nil)
    ((null (cdr forms))
     (%eval-form context (car forms) reader-result lexical-environment (if (eq position :test) :test :stream)))
    (t
     (%eval-form context (car forms) reader-result lexical-environment :stream)
     (%eval-body context (cdr forms) reader-result lexical-environment position))))

(progn
  (define-condition malformed-evaluator-form (error)
    ((operator :initarg :operator :reader malformed-evaluator-form-operator))
    (:report (lambda (condition stream)
               (format stream "Malformed evaluator form ~S"
                       (malformed-evaluator-form-operator condition)))))
  (defun %special-form-syntax-error (operator)
    (error 'malformed-evaluator-form :operator operator)))

(defun %check-special-form-arity (operator form minimum &optional maximum)
  (let ((count (length (cdr form))))
    (unless (and (<= minimum count)
                 (or (null maximum) (<= count maximum)))
      (%special-form-syntax-error operator))))

(defun %parse-let-binding (operator binding)
  (cond
    ((symbolp binding) (values binding nil nil))
    ((and (consp binding) (symbolp (first binding))
          (<= (length binding) 2))
     (values (first binding) (second binding) (consp (rest binding))))
    (t (%special-form-syntax-error operator))))

(defun %eval-let-form
    (context form reader-result lexical-environment position sequential-p)
  (%check-special-form-arity (if sequential-p 'cl:let* 'cl:let) form 1)
  (let ((binding-forms (second form))
        (body (cddr form))
        (environment lexical-environment)
        (bindings nil))
    (unless (%proper-list-p binding-forms)
      (%special-form-syntax-error (if sequential-p 'cl:let* 'cl:let)))
    (dolist (binding binding-forms)
      (multiple-value-bind (name initializer initializer-p)
          (%parse-let-binding (if sequential-p 'cl:let* 'cl:let) binding)
        (let* ((value (if initializer-p
                          (%eval-form context initializer reader-result
                                      environment :value)
                          nil))
               (entry (cons (%resolve-reader-symbol reader-result name) value)))
          (push entry bindings)
          (when sequential-p
            (setf environment
                  (%extend-lexical-environment environment (list entry)))))))
    (%eval-body
     context body reader-result
     (if sequential-p environment
         (%extend-lexical-environment lexical-environment (nreverse bindings)))
     position)))

(defun %eval-cond-form
    (context clauses reader-result lexical-environment position)
  (dolist (clause clauses nil)
    (unless (and (%proper-list-p clause) clause)
      (%special-form-syntax-error 'cl:cond))
    (let ((test (%eval-form context (first clause) reader-result
                            lexical-environment :test)))
      (when test
        (if (rest clause)
            (return-from %eval-cond-form
              (%eval-body context (rest clause) reader-result
                          lexical-environment position))
            (return-from %eval-cond-form test))))))

(defun %case-keys-match-p (selector keys)
  (if (consp keys)
      (member selector keys :test #'eql)
      (eql selector keys)))

(defun %eval-case-form
    (context selector-form clauses reader-result lexical-environment position)
  (let ((selector (%eval-form context selector-form reader-result
                              lexical-environment :value)))
    (dolist (clause clauses nil)
      (unless (and (%proper-list-p clause) clause)
        (%special-form-syntax-error 'cl:case))
      (let* ((keys (%materialize-reader-form (first clause) reader-result))
             (default-p (or (eq keys t)
                            (eq keys 'otherwise)
                            (and (consp keys)
                                 (member 'otherwise keys :test #'eq)))))
        (when (or default-p (%case-keys-match-p selector keys))
          (return-from %eval-case-form
            (%eval-body context (rest clause) reader-result
                        lexical-environment position)))))))

(defun %handler-clause-bindings
    (lambda-list values reader-result &optional allow-empty-p)
  (let ((variables (%materialize-reader-form lambda-list reader-result)))
    (unless (and (%proper-list-p variables)
                 (every (lambda (variable)
                          (and (symbolp variable)
                               (not (keywordp variable))
                               (not (member variable '(nil t) :test #'eq))
                               (not (member variable lambda-list-keywords
                                            :test #'eq))))
                        variables)
                 (or (and allow-empty-p (null variables))
                     (= (length variables) (length values))))
      (%special-form-syntax-error 'cl:handler-case))
    (loop for variable in variables
          for value in values
          collect (cons variable value))))

(defun %find-handler-case-clause (condition clauses reader-result)
  (loop for clause in clauses
        for type-specifier = (%materialize-reader-form
                              (first clause) reader-result)
        when (and (not (eq type-specifier :no-error))
                  (typep condition type-specifier))
          return clause))

(defun %eval-handler-case-form
    (context form reader-result lexical-environment position)
  (%check-special-form-arity 'cl:handler-case form 1)
  (let* ((protected-form (second form))
         (clauses (cddr form))
         (tag (gensym "HANDLER-CASE-"))
         (outcome
           (catch tag
             (handler-bind
                 ((condition
                    (lambda (condition)
                      (let ((clause
                              (%find-handler-case-clause
                               condition clauses reader-result)))
                        (when clause
                          (throw tag (list :handler clause condition)))))))
               (cons :values
                     (multiple-value-list
                      (let ((*command-failure-handler-active-p* t))
                        (%eval-form context protected-form reader-result
                                    lexical-environment position))))))))
    (if (eq (first outcome) :values)
        (let* ((values (rest outcome))
               (no-error-clause (find :no-error clauses :key #'first)))
          (if no-error-clause
              (%eval-body
               context (cddr no-error-clause) reader-result
               (%extend-lexical-environment
                lexical-environment
                (%handler-clause-bindings (second no-error-clause)
                                          values reader-result))
               position)
              (values-list values)))
        (let ((clause (second outcome))
              (condition (third outcome)))
          (%eval-body
           context (cddr clause) reader-result
           (%extend-lexical-environment
            lexical-environment
            (%handler-clause-bindings (second clause) (list condition) reader-result t))
           position)))))

(defun %eval-and-form (context operands reader-result lexical-environment)
  (let ((last-value t))
    (dolist (operand operands last-value)
      (setf last-value
            (%eval-form context operand reader-result lexical-environment :test))
      (unless last-value (return last-value)))))

(defun %eval-or-form (context operands reader-result lexical-environment)
  (dolist (operand operands nil)
    (let ((value (%eval-form context operand reader-result
                             lexical-environment :test)))
      (when value (return value)))))

(defun %eval-special-form
    (context form reader-result lexical-environment position)
  (let ((operator (%resolve-form-operator context form reader-result)))
    (case operator
      (cl:if
       (%check-special-form-arity 'cl:if form 2 3)
       (if (%eval-form context (second form) reader-result
                       lexical-environment :test)
           (%eval-form context (third form) reader-result
                       lexical-environment :stream)
           (if (cdddr form)
               (%eval-form context (fourth form) reader-result
                           lexical-environment :stream)
               nil)))
      (cl:when
       (%check-special-form-arity 'cl:when form 1)
       (when (%eval-form context (second form) reader-result
                         lexical-environment :test)
         (%eval-body context (cddr form) reader-result
                     lexical-environment position)))
      (cl:unless
       (%check-special-form-arity 'cl:unless form 1)
       (unless (%eval-form context (second form) reader-result
                           lexical-environment :test)
         (%eval-body context (cddr form) reader-result
                     lexical-environment position)))
      (cl:and (%eval-and-form context (rest form) reader-result
                              lexical-environment))
      (cl:or (%eval-or-form context (rest form) reader-result
                            lexical-environment))
      (cl:not
       (%check-special-form-arity 'cl:not form 1 1)
       (not (%eval-form context (second form) reader-result
                        lexical-environment :test)))
      (cl:let
       (%eval-let-form context form reader-result lexical-environment
                       position nil))
      (cl:let*
       (%eval-let-form context form reader-result lexical-environment
                       position t))
      (cl:progn
       (%eval-body context (rest form) reader-result lexical-environment
                   position))
      (cl:cond
       (%eval-cond-form context (rest form) reader-result
                        lexical-environment position))
      (cl:case
       (%check-special-form-arity 'cl:case form 1)
       (%eval-case-form context (second form) (cddr form) reader-result
                        lexical-environment position))
      (cl:handler-case
       (%eval-handler-case-form context form reader-result
                               lexical-environment position))
      (cl:setq (%eval-setq-form context form reader-result lexical-environment))
      (otherwise (%special-form-syntax-error operator)))))

(defun %set-lexical-value (environment symbol value)
  (loop for frame = environment then (%sexp-lexical-environment-parent frame)
        while frame
        do (multiple-value-bind (old found-p)
               (gethash symbol (%sexp-lexical-environment-table frame))
             (declare (ignore old))
             (when found-p
               (setf (gethash symbol (%sexp-lexical-environment-table frame))
                     value)
               (return-from %set-lexical-value value)))
        finally (setf (symbol-value symbol) value))
  value)

(defun %eval-setq-form (context form reader-result lexical-environment)
  (unless (and (evenp (length (rest form)))
               (every #'symbolp (loop for (name value) on (rest form) by #'cddr
                                      collect name)))
    (%special-form-syntax-error 'cl:setq))
  (let ((value nil))
    (loop for (name expression) on (rest form) by #'cddr
          for symbol = (%resolve-reader-symbol reader-result name)
          do (setf value
                   (%eval-form context expression
                               reader-result lexical-environment :value))
             (%set-lexical-value lexical-environment symbol value))
    value))

(defun %eval-dotimes-form
    (context form reader-result lexical-environment position)
  (declare (ignore position))
  (%check-special-form-arity 'cl:dotimes form 1)
  (let* ((spec (%materialize-reader-form (second form) reader-result))
         (body (cddr form)))
    (unless (and (%proper-list-p spec) (<= 2 (length spec) 3)
                 (symbolp (first spec)))
      (%special-form-syntax-error 'cl:dotimes))
    (let* ((variable (first spec))
           (count (%eval-form context (second spec) reader-result
                              lexical-environment :value)))
      (unless (and (integerp count) (not (minusp count)))
        (error 'type-error :datum count :expected-type '(integer 0 *)))
      (let ((environment
              (%extend-lexical-environment
               lexical-environment (list (cons variable 0)))))
        (loop while (and (consp (first body))
                         (eq (%resolve-reader-symbol
                              reader-result (first (first body)))
                             'cl:declare))
              do (pop body))
        (dotimes (index count)
          (setf (gethash variable
                         (%sexp-lexical-environment-table environment))
                index)
          (%eval-body context body reader-result environment :stream))
        (setf (gethash variable
                       (%sexp-lexical-environment-table environment))
              count)
        (if (cddr spec)
            (%eval-form context (third spec) reader-result environment :value)
            nil)))))

(defun %eval-dolist-form
    (context form reader-result lexical-environment position)
  (declare (ignore position))
  (%check-special-form-arity 'cl:dolist form 1)
  (let* ((spec (%materialize-reader-form (second form) reader-result))
         (body (cddr form)))
    (unless (and (%proper-list-p spec) (<= 2 (length spec) 3)
                 (symbolp (first spec)))
      (%special-form-syntax-error 'cl:dolist))
    (let* ((variable (first spec))
           (items (%eval-form context (second spec) reader-result
                              lexical-environment :value)))
      (unless (%proper-list-p items)
        (error 'type-error :datum items :expected-type 'list))
      (let ((environment
              (%extend-lexical-environment
               lexical-environment (list (cons variable nil)))))
        (loop while (and (consp (first body))
                         (eq (%resolve-reader-symbol
                              reader-result (first (first body)))
                             'cl:declare))
              do (pop body))
        (dolist (item items)
          (setf (gethash variable
                         (%sexp-lexical-environment-table environment))
                item)
          (%eval-body context body reader-result environment :stream))
        (setf (gethash variable
                       (%sexp-lexical-environment-table environment))
              nil)
        (if (cddr spec)
            (%eval-form context (third spec) reader-result environment :value)
            nil)))))

(defun %function-lambda-list-variables (lambda-list)
  (let ((mode :required)
        (variables nil))
    (dolist (item lambda-list (nreverse variables))
      (if (member item lambda-list-keywords)
          (setf mode item)
          (let ((variable
                  (cond
                    ((member mode '(:required &rest &body &whole &environment &aux)
                             :test #'eq)
                     (if (symbolp item) item (first item)))
                    ((eq mode '&optional)
                     (if (symbolp item) item (first item)))
                    ((eq mode '&key)
                     (if (symbolp item)
                         item
                         (let ((spec (first item)))
                           (if (consp spec) (second spec) spec))))
                    (t nil))))
            (when (and variable (symbolp variable)
                       (not (keywordp variable)))
              (push variable variables)))))))

(defun %ordinary-function-body-parts (body &optional reader-result)
  (let* ((body (copy-list body))
         (documentation (and (stringp (first body)) (pop body)))
         (declarations nil))
    (loop while (and (consp (first body))
                     (eq (%resolve-reader-symbol
                          reader-result (first (first body)))
                         'cl:declare))
          do (push (pop body) declarations))
    (values documentation (nreverse declarations) body)))

(defun %make-evaluator-function (context lambda-list body reader-result)
  (let* ((lambda-list (%materialize-reader-form lambda-list reader-result))
         (variables (%function-lambda-list-variables lambda-list)))
    (multiple-value-bind (documentation declarations executable-body)
        (%ordinary-function-body-parts body reader-result)
      (eval
       `(let ((captured-context (quote ,context)))
          (lambda ,lambda-list
            ,@(when documentation (list documentation))
            ,@(mapcar (lambda (declaration)
                        (%materialize-reader-form declaration reader-result))
                      declarations)
            (let ((*current-user-evaluator-context*
                    (or *current-user-evaluator-context* captured-context)))
              (%eval-user-function-body
               (quote ,executable-body)
               (quote ,reader-result)
               (list ,@(mapcar (lambda (variable)
                                 `(cons (quote ,variable) ,variable))
                               variables))))))))))

(defun %eval-user-function-body (body reader-result bindings)
  (let* ((context *current-user-evaluator-context*)
         (position (if (eq *current-user-evaluator-position* :test)
                       :value
                       *current-user-evaluator-position*))
         (positional-args (if *defcmd-arguments*
                              (first *defcmd-arguments*)
                              nshell.domain.expansion:*positional-args*))
         (*interactive-top-level-p* nil)
         (*command-test-position-p* nil)
         (*defcmd-arguments* nil)
         ;; A function body cannot use the approval of the AI line that
         ;; called it (D-P1-5 3.1, item 5).
         (*execution-gate-parent-kind* :function)
         (nshell.domain.expansion:*positional-args* positional-args))
    (%eval-body context body reader-result
                (%extend-lexical-environment nil bindings)
                position)))
(defun %lexical-argv-or-positional-args (lexical-environment)
  (multiple-value-bind (value found-p)
      (%lexical-value lexical-environment (%find-user-symbol "ARGV"))
    (if found-p
        (if (listp value) value (list value))
        nshell.domain.expansion:*positional-args*)))

(defun %resolve-user-function-name (reader-result name)
  (multiple-value-bind (source-name escaped-p package-qualifier)
      (%reader-symbol-origin-info reader-result name)
    (when package-qualifier
      (error "A user function name must be unqualified: ~S" name))
    (let* ((original (or source-name (symbol-name name)))
           (canonical (or (getf (%reader-symbol-origin reader-result name) :lisp-name)
                          original)))
      (%find-user-symbol (if (and (not escaped-p) (find-symbol canonical "CL")) original canonical)))))

(defun %eval-defun-form (context form reader-result)
  (destructuring-bind (operator name lambda-list &rest body) form
    (declare (ignore operator))
    (multiple-value-bind (source-name escaped-p ignored-package-qualifier)
        (%reader-symbol-origin-info reader-result name)
      (declare (ignore ignored-package-qualifier))
      (let* ((function-name (%resolve-user-function-name reader-result name))
             (shell-function-name (or source-name (symbol-name name)))
             (materialized-lambda-list
               (%materialize-reader-form lambda-list reader-result))
             (evaluator-function
               (%make-evaluator-function context lambda-list body reader-result)))
        (setf (symbol-function function-name) evaluator-function)
        (multiple-value-bind (documentation declarations executable-body)
            (%ordinary-function-body-parts body reader-result)
          (declare (ignore declarations executable-body))
          (setf (documentation function-name 'function) documentation))
        (register-shell-function
         (context-shell-function-registry context)
         shell-function-name
         (make-shell-function-binding
          (lambda (call-context evaluated-command-args call-position)
            (let ((*current-user-evaluator-context* call-context)
                  (*current-user-evaluator-position* call-position)
                  (*interactive-top-level-p* nil)
                  (*command-test-position-p* nil))
              (values (apply evaluator-function
                             (mapcar
                              #'nshell.domain.parsing:evaluated-command-arg-value
                              evaluated-command-args)))))
          materialized-lambda-list
          shell-function-name
          (nshell.domain.parsing:reader-result-source-path reader-result)
          (%source-form-span form reader-result))
         :escaped-p escaped-p)
        (%record-user-definition context shell-function-name :function reader-result (%source-form-span form reader-result) escaped-p)
        function-name))))

(defun %eval-defmacro-form (context form reader-result)
  (let ((*package* (find-package "NSHELL.USER")))
    (prog1 (eval (%materialize-reader-form form reader-result))
      (multiple-value-bind (name escaped-p) (%reader-symbol-origin-info reader-result (second form))
        (%record-user-definition context (or name (symbol-name (second form))) :macro
                                 reader-result (%source-form-span form reader-result) escaped-p)))))

(defun %call-with-command-macro-origin (reader-result call-span thunk)
  (handler-case
      (funcall thunk)
    (command-macro-expansion-error (condition)
      (error 'command-macro-expansion-error
             :source-span
             (or (command-macro-expansion-error-source-span condition) call-span)
             :source-path
             (or (command-macro-expansion-error-source-path condition)
                 (nshell.domain.parsing:reader-result-source-path
                  reader-result))
             :cause (command-macro-expansion-error-cause condition)))))

(defun %call-with-macro-expansion-depth (form reader-result thunk)
  (when (>= *macro-expansion-depth* *macro-expansion-depth-limit*)
    (error 'command-macro-expansion-error
           :source-span (%source-form-span form reader-result)
           :source-path
           (nshell.domain.parsing:reader-result-source-path reader-result)
           :cause
           (make-condition 'simple-error
                           :format-control "Macro expansion exceeded its nesting limit."
                           :format-arguments nil)))
  (let ((*macro-expansion-depth* (1+ *macro-expansion-depth*)))
    (funcall thunk)))

(defun %eval-user-macro-call
    (context form reader-result lexical-environment position)
  (let* ((call-span (%source-form-span form reader-result))
         (host-form (%materialize-reader-form form reader-result)))
    (setf (first host-form) (%resolve-form-operator context form reader-result))
    (%copy-form-origins form host-form reader-result)
    (%call-with-command-macro-origin
     reader-result call-span
     (lambda ()
       (%call-with-macro-expansion-depth
        form reader-result
        (lambda ()
          (let ((*package* (find-package "NSHELL.USER")))
            (multiple-value-bind (expansion expanded-p)
                (handler-case
                    (macroexpand-1 host-form nil)
                  (command-macro-expansion-error (condition)
                    (error condition))
                  (error (cause)
                    (error 'command-macro-expansion-error
                           :source-span call-span
                           :source-path
                           (nshell.domain.parsing:reader-result-source-path
                            reader-result)
                           :cause cause)))
              (if expanded-p
                  (progn
                    (%propagate-expansion-origin expansion call-span)
                    (%eval-form context expansion reader-result
                                lexical-environment position))
                  (%eval-host-form context host-form reader-result
                                   lexical-environment position))))))))))

(defun %macro-generated-argument (form span)
  (cond
    ((stringp form)
     (nshell.domain.parsing:make-command-arg form :double nil nil span nil nil))
    ((symbolp form)
     (nshell.domain.parsing:make-command-arg
      (if (keywordp form) (symbol-name form) (symbol-name form))
      nil nil nil span nil nil))
    ((numberp form)
     (nshell.domain.parsing:make-command-arg
      (princ-to-string form) nil nil nil span nil nil))
    ((characterp form)
     (nshell.domain.parsing:make-command-arg
      (string form) nil nil nil span nil nil))
    (t
     (nshell.domain.parsing:make-command-value-form :value form span))))

(defun %macro-generated-form->ast (context form reader-result span)
  (let ((head (first form)))
    (if (and (symbolp head)
             (member (symbol-name head) '("|" "|&") :test #'string=))
        (let* ((commands
                 (mapcar (lambda (stage)
                           (%macro-generated-form->ast
                            context stage reader-result
                            (%source-form-span stage reader-result)))
                         (rest form)))
               (edges
                 (loop repeat (max 0 (1- (length commands)))
                       collect
                       (nshell.domain.parsing:make-pipeline-edge
                        (if (string= (symbol-name head) "|&")
                            :pipe-stderr-to-stdout
                            :pipe)
                        span))))
          (nshell.domain.parsing:make-pipeline-node commands span edges))
        (let* ((command-name (symbol-name head))
               (argument-forms
                 (mapcar (lambda (argument)
                           (%macro-generated-argument
                            argument (%source-form-span argument reader-result)))
                         (rest form)))
               (arguments
                 (remove-if-not
                  #'nshell.domain.parsing:command-arg-p argument-forms))
               (node
                 (nshell.domain.parsing:make-command-node
                  command-name arguments span nil nil nil nil argument-forms))
               (origin (and *macro-expansion-symbol-origin-map*
                            (gethash head
                                     *macro-expansion-symbol-origin-map*))))
          (when (and origin *generated-command-head-origin-map*)
            (setf (gethash node *generated-command-head-origin-map*) origin))
          node))))

(defun %eval-macro-generated-command
    (context form reader-result lexical-environment position)
  (%eval-command-ast-in-position
   context (%macro-generated-form->ast
            context form reader-result (%source-form-span form reader-result))
   reader-result lexical-environment position))

(defun %eval-background-form (context form reader-result lexical-environment)
  (%check-special-form-arity '& form 1 1)
  (let ((command (second form)))
    (unless (or (%reader-pipeline-form-p command reader-result)
                (eq (%form-classification context command reader-result) :command-island))
      (error 'background-form-not-implemented)))
  (let* ((command (second form))
         (ast (%command-form->ast context command reader-result))
         (*command-stage-reader-result* reader-result)
         (*command-stage-lexical-environment* lexical-environment)
         (*command-stage-call-position* :stream))
    (multiple-value-bind (output status result job-id)
        (%reader-spawn-background-node-in-context
         context ast (lambda (stage-context node)
                       (evaluate-command-stage-in-context stage-context node)))
      (declare (ignore result))
      (setf *current-evaluation-status* status)
      (when output (write-string output *error-output*))
      job-id)))

(defun %eval-shell-variable (context form reader-result lexical-environment)
  (let* ((operand (second form))
         (name (nth-value 0 (%reader-symbol-origin-info reader-result operand)))
         (symbol (%find-user-symbol (string-upcase name))))
    (multiple-value-bind (value found-p) (%lexical-value lexical-environment symbol)
      (if found-p
          value
          (cond
            ((string= name "status") *current-evaluation-status*)
            (t
             (let* ((env (shell-context-environment context))
                    (values (if (and (string= name "argv")
                                     (not (nshell.domain.environment:env-defined-p env name)))
                                nshell.domain.expansion:*positional-args*
                                (nshell.domain.environment:env-get-values env name))))
               (if (and values (null (cdr values))) (car values) values))))))))

(defun %eval-symbol (context form reader-result lexical-environment)
  (declare (ignore context) (special *evaluation-error-origins*))
  (let ((symbol (%resolve-reader-symbol reader-result form)))
    (multiple-value-bind (value found-p) (%lexical-value lexical-environment symbol)
      (cond (found-p value)
            ((or (keywordp symbol) (eq symbol t) (null symbol)) symbol)
            ((boundp symbol) (symbol-value symbol))
            (t (let ((condition (make-condition (quote unbound-variable) :name symbol)))
                 (when *evaluation-error-origins*
                   (setf (gethash condition *evaluation-error-origins*) :user))
                 (error condition)))))))

(defun %eval-host-form
    (context form reader-result lexical-environment position)
  (let* ((source-form form)
         (operator (%resolve-form-operator context source-form reader-result))
         (form (%copy-form-origins
                source-form
                (%materialize-reader-form source-form reader-result)
                reader-result)))
    (when (and (symbolp operator)
               (eq (first (%user-definition-history
                           context (symbol-name operator)
                           (getf (%reader-symbol-origin reader-result (first source-form)) :escaped-p)))
                   :function))
      (dolist (argument (rest source-form))
        (when (and (symbolp argument) (not (keywordp argument))
                   (%reader-symbol-origin reader-result argument))
          (%warn-resolution-change context reader-result (%source-form-span source-form reader-result)
                                   "W_DEFUN_WORD_ARGS" "defcmd"))))
    (setf (first form) operator)
    (cond
      ((and (symbolp operator) (special-operator-p operator))
       (let ((bindings nil))
         (loop for frame = lexical-environment then
                   (%sexp-lexical-environment-parent frame)
               while frame
               do (maphash (lambda (symbol value)
                             (unless (assoc symbol bindings :test #'eq)
                               (push (cons symbol value) bindings)))
                           (%sexp-lexical-environment-table frame)))
         (eval `(let ,(mapcar (lambda (binding)
                                (list (car binding) (cdr binding)))
                              bindings)
                  ,(if (plusp *macro-expansion-depth*)
                       (%lower-host-commands
                        context form reader-result
                        (lambda (node place values)
                          (let ((value (%eval-form context node reader-result
                                                   (%extend-lexical-environment lexical-environment values)
                                                   place)))
                            (when (and (eq place :stream) (stringp value))
                              (write-string value))
                            value))
                        nil position)
                       form)))))
      ((and (symbolp operator) (macro-function operator))
       (%call-with-macro-expansion-depth
        form reader-result
        (lambda ()
          (multiple-value-bind (expansion expanded-p)
              (macroexpand-1 form nil)
            (if expanded-p
                (progn
                  (%propagate-expansion-origin
                   expansion (%source-form-span form reader-result))
                  (%eval-form context expansion reader-result
                              lexical-environment position))
                (%eval-host-function-call context form reader-result lexical-environment position source-form))))))
      (t
       (%eval-host-function-call context form reader-result lexical-environment position source-form)))))

(defun %eval-host-function-call (context form reader-result lexical-environment position source-form)
  (let* ((operator (%resolve-form-operator context form reader-result))
         (function (if (symbolp operator) (fdefinition operator)
                       (%eval-form context operator reader-result lexical-environment :value)))
         (user-function-p (and +use-v08-resolution+ (symbolp operator)
                               (eq (first (%user-definition-history context (symbol-name operator)
                                                                   (getf (%reader-symbol-origin reader-result (first source-form)) :escaped-p)))
                                   :function)))
         (arguments
           (progn
             (unless (eq operator (quote cl:=))
               (dolist (argument (rest source-form))
                 (when (and (consp argument) (symbolp (first argument))
                            (and (not (getf (%reader-symbol-origin reader-result (first argument)) :reader-prefix-kind))
                                 (let ((span (%source-form-span argument reader-result))
                                       (source (nshell.domain.parsing:reader-result-source reader-result)))
                                   (not (and span source (< (first span) (length source))
                                             (find (char-code (char source (first span))) (list 35 39 44 96))))))
                            (eq (%form-classification context argument reader-result) :command-island)
                            (not (and +use-v08-resolution+
                                      (value-position-find-collision-p context (%form-head-source argument reader-result)))))
                   (%ensure-value-command context (%command-form->ast context argument reader-result) reader-result))))
             (mapcar (lambda (argument source-argument)
                       (when (and (eq operator (quote cl:=)) (consp argument)
                                  (eq (%form-classification context argument reader-result) :command-island))
                         (let* ((span (%source-form-span argument reader-result))
                                (source (nshell.domain.parsing:reader-result-source reader-result)))
                           (when (and span source)
                             (%warn-resolution-change context reader-result span "W_STATUS_AS_VALUE"
                                                      (format nil "(status ~a)" (subseq source (first span) (second span)))))))
                       (if (and user-function-p (symbolp source-argument) (not (keywordp source-argument))
                                (%reader-symbol-origin reader-result source-argument))
                           (%eval-command-value-operand context source-argument reader-result lexical-environment)
                           (%eval-form context (if (symbolp source-argument) source-argument argument)
                                       reader-result lexical-environment
                                       (if (eq operator (quote cl:=)) :status-value :value))))
                     (rest form) (rest source-form)))))
    (unless (functionp function) (error (quote undefined-function) :name operator))
    (let ((*current-user-evaluator-context* context)
          (*current-user-evaluator-position* position))
      (apply function arguments))))

(defun %form-classification (context form reader-result)
  "Return how FORM's head reads, :COMMAND-ISLAND or :HOST-FORM, or NIL when
FORM is not a list with a symbol head."
  (and (consp form) (symbolp (first form))
       (%form-command-classification context form reader-result)))

(defun %form-operator (context form reader-result &key (intern t))
  "Return the operator FORM's symbol head resolves to, or NIL.  INTERN is as
for %resolve-form-operator."
  (and (consp form) (symbolp (first form))
       (%resolve-form-operator context form reader-result :intern intern)))

(defun %eval-form-branch (form reader-result operator raw-operator classification)
  "Return the branch %eval-form takes for FORM, whose resolved OPERATOR,
reader head RAW-OPERATOR, and head CLASSIFICATION the caller computed.  The
evaluator and explain both choose the branch here, in this order, so explain
reports what evaluation would do."
  (cond
    ((nshell.domain.parsing::ast-node-p form) :ast)
    ((symbolp form) :symbol)
    ((atom form) :atom)
    ((not (%proper-list-p form)) :improper)
    ((and (symbolp (second form))
          (let ((origin (%reader-symbol-origin reader-result raw-operator)))
            (and (getf origin :reader-prefix-p)
                 (equal (getf origin :package-qualifier) "NSHELL.USER")
                 (eq (getf origin :reader-prefix-kind) :unquote))))
     :shell-variable)
    ((equal (%form-head-source form reader-result) "&") :background)
    ((eq operator 'cl:quote) :quote)
    ((eq operator 'cl:function) :function)
    ((member operator
             '(cl:if cl:when
                  cl:unless
                  cl:and
                  cl:or
                  cl:not
                  cl:let
                  cl:let*
                  cl:progn
                  cl:cond
                  cl:case
                  cl:handler-case
                  cl:setq)
             :test
             #'eq) :special-form)
    ((eq operator 'cl:defun) :defun)
    ((eq operator 'cl:defmacro) :defmacro)
    ((and (symbolp operator)
          (string= (symbol-name operator) "DEFCMD")
          (let ((origin (%reader-symbol-origin reader-result raw-operator)))
            (or (null origin)
                (and (not (%origin-field origin :escaped-p))
                     (null (%origin-field origin :package-qualifier :package))))))
     :define-shell-function)
    ((and (eq operator 'nshell.user::define-shell-function)
          (let ((origin (%reader-symbol-origin reader-result raw-operator)))
            (or (null origin)
                (and (not (%origin-field origin :escaped-p))
                     (null (%origin-field origin :package-qualifier :package))))))
     :define-shell-function)
    ((and (eq classification :host-form) (eq operator 'cl:dolist)) :dolist)
    ((and (eq classification :host-form) (eq operator 'cl:dotimes)) :dotimes)
    ((and (eq classification :host-form) (symbolp operator) (macro-function operator))
     :user-macro)
    ((%reader-pipeline-form-p form reader-result) :pipeline)
    ((eq classification :command-island) :command-island)
    (t :host-form)))

(defun %eval-capture-form (context form reader-result lexical-environment operator head)
  (%check-special-form-arity operator form 1 1)
  (if (string= head "status")
      (let ((*command-failure-handler-active-p* nil))
        (%eval-form context (second form) reader-result lexical-environment :status-value))
      (let* ((output (make-string-output-stream))
             (errors (make-string-output-stream))
             (start (get-internal-real-time))
             (run-p (string= head "run"))
             (*current-evaluation-status* *current-evaluation-status*)
             ;; Commands inside the capture must not mark the enclosing defcmd as having run.
             (*track-defcmd-status* nil)
             (*foreground-terminal-runner* nil)
             (*standard-output* output)
             (*error-output* (if run-p errors *error-output*))
             (*interactive-top-level-p* run-p)
             (*errexit-p* nil)
             (*command-failure-handler-active-p* nil))
        (let ((returned (%eval-form context (second form) reader-result
                                    lexical-environment :stream)))
          (when (stringp returned) (write-string returned output)))
        (let* ((stdout (get-output-stream-string output))
               (stderr (get-output-stream-string errors))
               (trimmed (if (and (plusp (length stdout))
                                 (char= (char stdout (1- (length stdout))) #\Newline))
                            (subseq stdout 0 (1- (length stdout))) stdout)))
          (cond (run-p
                 (list :status *current-evaluation-status* :stdout stdout :stderr stderr
                       :duration-ms (floor (* 1000 (- (get-internal-real-time) start))
                                           internal-time-units-per-second)))
                ((string= head "capture-lines") (nshell.user:from-lines stdout))
                ((string= head "capture-json") (nshell.user:from-json stdout))
                (t trimmed))))))

(defun %eval-glob-form (context form reader-result lexical-environment operator)
  (%check-special-form-arity operator form 1 1)
  (let ((pattern (%eval-form context (second form) reader-result lexical-environment :value)))
    (check-type pattern string)
    (nshell.domain.expansion::%glob-matching-paths pattern (shell-context-filesystem context))))

(defun %eval-files-form (context form reader-result lexical-environment operator)
  (%check-special-form-arity operator form 1 1)
  (let ((directory (%eval-form context (second form) reader-result lexical-environment :value)))
    (check-type directory string)
    (nshell.infrastructure.acl:directory-file-records directory)))

(defun %eval-str-form (context form reader-result lexical-environment)
  (let* ((node (%command-form->ast context form reader-result))
         (arguments (%evaluate-command-arguments context node reader-result lexical-environment)))
    (with-output-to-string (out)
      (dolist (argument arguments)
        (let ((value (nshell.domain.parsing:evaluated-command-arg-value argument)))
          (let ((text (argv-scalar-string value)))
            (when text
              (write-string text out))))))))

(defun %eval-with-env-form (context form reader-result lexical-environment position operator)
  (%check-special-form-arity operator form 2 2)
  (let ((bindings (second form)))
    (unless (and (%proper-list-p bindings)
                 (every (lambda (binding)
                          (and (%proper-list-p binding) (= (length binding) 2)
                               (symbolp (first binding))))
                        bindings))
      (%special-form-syntax-error operator))
    (dolist (binding bindings)
      (let ((name (or (nth-value 0 (%reader-symbol-origin-info reader-result (first binding)))
                      (symbol-name (first binding)))))
        (when (member name '("status" "pipestatus" "argv") :test #'string=)
          (error "Variable ~A is read-only." name))))
    (%call-with-prefix-assignments
     context
     (mapcar (lambda (binding)
               (cons (or (nth-value 0 (%reader-symbol-origin-info reader-result (first binding)))
                         (symbol-name (first binding)))
                     (let ((value (%eval-form context (second binding) reader-result
                                              lexical-environment :value)))
                       (check-type value string)
                       value)))
             bindings)
     (lambda () (%eval-form context (third form) reader-result lexical-environment position)))))

(declaim (ftype function run-shell-query))

(defun %eval-new-value-form (context form reader-result lexical-environment operator head position)
  (cond
    ((member head '("capture" "capture-lines" "capture-json" "status" "run") :test #'string=)
     (%eval-capture-form context form reader-result lexical-environment operator head))
    ((string= head "with-env")
     (%eval-with-env-form context form reader-result lexical-environment position operator))
    ((string= head "glob")
     (%eval-glob-form context form reader-result lexical-environment operator))
    ((string= head "files")
     (%eval-files-form context form reader-result lexical-environment operator))
    ((string= head "str") (%eval-str-form context form reader-result lexical-environment))
    ((string= head "?-") (run-shell-query context (rest form)))
    (t (%signal-unimplemented-wp-interface (if (string= head "out") "P4" "P5") operator))))

(defvar *evaluation-error-origins* nil)

(defun %eval-form
    (context form reader-result lexical-environment position
     &optional (supplied-classification nil classification-supplied-p))
  (flet ((evaluate ()
           (if classification-supplied-p
               (%eval-form-impl context form reader-result lexical-environment
                                position supplied-classification)
               (%eval-form-impl context form reader-result lexical-environment position))))
    (if *evaluation-error-origins*
        (handler-bind ((error
                         (lambda (condition)
                           (let ((origin (gethash condition *evaluation-error-origins*)))
                             (unless origin
                               (let* ((crash (nshell.infrastructure.persistence:capture-crash condition))
                                      (frame (find-if #'nshell.domain.crash:nshell-frame-name-p
                                                      (nshell.infrastructure.persistence:crash-record-frame-names crash))))
                                 (setf origin (if (and (not (typep condition 'storage-condition))
                                                       (or (typep condition 'malformed-evaluator-form) (eq frame '%eval-host-function-call)))
                                                  :user :internal)
                                       (gethash condition *evaluation-error-origins*) origin)))
                             (when (eq origin :user)
                               (let ((span (or (%source-form-span form reader-result)
                                               (and (symbolp form)
                                                    (%origin-field (%reader-symbol-origin reader-result form)
                                                                   :source-span)))))
                                 (when span
                                   (setf (gethash condition *evaluation-error-origins*)
                                         (cons reader-result span)))))))))
          (evaluate))
        (evaluate))))

(defun %eval-form-impl
    (context form reader-result lexical-environment position
     &optional (supplied-classification nil classification-supplied-p))
  (let* ((raw-operator (and (consp form) (first form)))
         (operator (%form-operator context form reader-result))
         (classification
           (if classification-supplied-p
               supplied-classification
               (%form-classification context form reader-result))))
    (when (and +use-v08-resolution+ (consp form) (eq classification :command-island) (%source-backed-form-p form reader-result))
      (let ((head (%form-head-source form reader-result)))
        (when (and head (eq :host-form (classify-sexp-head-v09 context head)))
          (%warn-resolution-change context reader-result (%source-form-span form reader-result)
                                   "W_RESOLUTION_ORDER" (concatenate 'string "^" head)))))
    (unless (or (nshell.domain.parsing::ast-node-p form)
                (%reader-pipeline-form-p form reader-result)
                (eq classification :command-island))
      (%reject-opaque-dispatch-markers form reader-result))
    (ecase (%eval-form-branch form reader-result operator raw-operator
                              classification)
      (:ast
       (%eval-command-ast-in-position
        context form reader-result lexical-environment position))
      (:symbol
       (%eval-symbol context form reader-result lexical-environment))
      (:atom form)
      (:improper
       (error "Cannot evaluate an improper form: ~S" form))
      (:background
       (%eval-background-form context form reader-result lexical-environment))
      (:shell-variable
       (%eval-shell-variable context form reader-result lexical-environment))
      (:quote
       (%check-special-form-arity 'cl:quote form 1 1)
       (%materialize-reader-form (second form) reader-result))
      (:function
       (%check-special-form-arity 'cl:function form 1 1)
       (let ((name (%materialize-reader-form (second form) reader-result)))
         (cond
           ((symbolp name) (fdefinition name))
           ((and (consp name) (eq (first name) 'cl:lambda))
            (%make-evaluator-function context (second name) (cddr name) reader-result))
           (t name))))
      (:special-form
       (%eval-special-form context form reader-result lexical-environment
                           position))
      (:defun
       (%eval-defun-form context form reader-result))
      (:defmacro
       (%eval-defmacro-form context form reader-result))
      (:define-shell-function
       (%eval-define-shell-function-form
        context form reader-result lexical-environment))
      (:dolist
       (%eval-dolist-form context form reader-result lexical-environment
                          position))
      (:dotimes
       (%eval-dotimes-form context form reader-result lexical-environment
                           position))
      (:user-macro
       (when (and (%source-backed-form-p form reader-result)
                  (string= (or (%form-head-source form reader-result) "") "->"))
         (dolist (stage (rest form))
           (when (and (consp stage) (symbolp (first stage))
                      (eq (%form-command-classification context stage reader-result) :command-island))
             (%ensure-value-command context (%command-form->ast context stage reader-result) reader-result))))
       (%eval-user-macro-call context form reader-result lexical-environment
                              position))
      (:pipeline
       (%eval-command-ast-in-position
        context
        (if (%source-backed-command-form-p form reader-result) (%command-form->ast context form reader-result) (%macro-generated-form->ast context form reader-result (%source-form-span form reader-result)))
        reader-result lexical-environment position))
      (:command-island
       (if (%source-backed-command-form-p form reader-result)
           (%eval-command-ast-in-position
            context (%command-form->ast context form reader-result)
            reader-result lexical-environment position)
           (%eval-macro-generated-command
            context form reader-result lexical-environment position)))
      (:host-form
       (let ((head (and (symbolp operator)
                        (string-downcase
                         (or (%form-head-source form reader-result) "")))))
         (if (member head +new-value-form-names+ :test #'string=)
             (%eval-new-value-form context form reader-result lexical-environment
                                   operator head position)
             (%eval-host-form context form reader-result lexical-environment
                              position)))))))

(defun %eval-define-shell-function-form (context form reader-result lexical-environment)
  (declare (ignore lexical-environment))
  (destructuring-bind (operator name lambda-list &rest body) form
    (multiple-value-bind (source-name escaped-p package-qualifier)
        (%reader-symbol-origin-info reader-result name)
      (when package-qualifier
        (error 'sexp-evaluation-syntax-error
               :source-span
               (%source-form-span form reader-result)
               :source-path
               (nshell.domain.parsing:reader-result-source-path reader-result)
               :cause
               (make-condition 'simple-error
                               :format-control
                               "A shell-function name must be unqualified."
                               :format-arguments
                               nil)))
      (when
          (and (string-equal (symbol-name operator) "DEFCMD")
               (reserved-definition-name-p (or source-name (symbol-name name))))
        (error 'sexp-evaluation-syntax-error
               :source-span
               (%source-form-span form reader-result)
               :source-path
               (nshell.domain.parsing:reader-result-source-path reader-result)
               :cause
               (make-condition 'simple-error
                               :format-control
                               "A reserved name cannot be defined by defcmd.")))
      (let* ((function-name (or source-name (symbol-name name)))
             (materialized-lambda-list
              (%materialize-reader-form lambda-list reader-result))
             (evaluator-function
              (%make-evaluator-function context lambda-list body reader-result))
             (callable
              (lambda (call-context evaluated-command-args call-position)
                (let* ((arguments (mapcar #'nshell.domain.parsing:evaluated-command-arg-value
                                          evaluated-command-args))
                       (*current-user-evaluator-context* call-context)
                       (*current-user-evaluator-position* call-position)
                       (*interactive-top-level-p* nil)
                       (*command-test-position-p* nil)
                       (*current-evaluation-status* *current-evaluation-status*)
                       ;; Track command execution separately from the inherited status.
                       (*track-defcmd-status* (list nil))
                       ;; The outer list distinguishes no arguments from no defcmd binding.
                       (*defcmd-arguments* (list arguments)))
                  (values (apply evaluator-function arguments)
                          (if (car *track-defcmd-status*) *current-evaluation-status* 0)))))
             (binding
              (make-shell-function-binding callable
                                           materialized-lambda-list
                                           function-name
                                           (nshell.domain.parsing:reader-result-source-path
                                            reader-result)
                                           (%source-form-span form reader-result))))
        (register-shell-function (context-shell-function-registry context)
                                 function-name
                                 binding
                                 :escaped-p
                                 escaped-p)
        (%record-user-definition context
                                 function-name
                                 (if (string-equal (symbol-name operator) "DEFCMD")
                                     :command
                                     :shell-function)
                                 reader-result
                                 (%source-form-span form reader-result)
                                 escaped-p)
        function-name))))

(defun %with-reader-evaluation-state (reader-result thunk)
  (let ((*macro-expansion-origin-map* (%make-reader-origin-overlay reader-result))
        (*macro-expansion-symbol-origin-map* (make-hash-table :test #'eq))
        (*generated-command-head-origin-map* (make-hash-table :test #'eq))
        (*macro-expansion-depth* 0))
    (funcall thunk)))

(defun evaluate-reader-result-in-context (context reader-result)
  (let ((*current-evaluation-status*
         (shell-context-last-exit-code context)))
    (%with-reader-evaluation-state
     reader-result
     (lambda ()
       (let* ((form (nshell.domain.parsing:reader-result-form reader-result))
              (classification
               (%form-classification context form reader-result))
              (position :stream)
              (value
               (%eval-form context form reader-result nil position
                           classification)))
         (values value *current-evaluation-status*))))))

(defun evaluate-reader-result-with-diagnostics (context reader-result)
  (if *evaluation-error-origins*
      (evaluate-reader-result-in-context context reader-result)
      (let ((*evaluation-error-origins* (make-hash-table :test (function eq))))
        (handler-bind
            ((error (lambda (condition)
                      (let ((origin (gethash condition *evaluation-error-origins*)))
                        (when (and (consp origin)
                                   (not (typep condition (quote nshell.domain.error-codes:nshell-error-code-mixin)))
                                   (not (typep condition (quote command-failed))))
                          (error (quote lisp-evaluation-error)
                                 :source-span (nshell.domain.parsing:source-map-span
                                               (nshell.domain.parsing:reader-result-source-map (car origin))
                                               (cdr origin))
                                 :source-path (nshell.domain.parsing:reader-result-source-path (car origin))
                                 :cause condition))))))
          (evaluate-reader-result-in-context context reader-result)))))

(defun %reader-result-branch (context reader-result &key (intern nil))
  "Return the branch evaluate-reader-result-in-context takes for
READER-RESULT's form, chosen by %eval-form-branch in the same evaluation
state.  It interns no name unless INTERN is true, which resolves the operator
exactly as evaluation does; an unknown name gives the same branch either way,
since neither symbol names a function or macro.  Nothing runs."
  (%with-reader-evaluation-state
   reader-result
   (lambda ()
     (let ((form (nshell.domain.parsing:reader-result-form reader-result)))
       (%eval-form-branch form reader-result
                          (%form-operator context form reader-result
                                          :intern intern)
                          (and (consp form) (first form))
                          (%form-classification context form reader-result))))))

(defun reader-result-form-kind (context reader-result)
  "Return how evaluate-reader-result-in-context runs READER-RESULT's form:
:COMMAND for a command (a bare-line command or a list it runs as a command
island), :SYNTAX for a pipeline or a sequence (language/L2 2.1 row 2), and
:LISP for everything it evaluates as Lisp.  The branch is the evaluator's
own choice (%reader-result-branch); nothing runs."
  (case (%reader-result-branch context reader-result)
    (:ast (if (nshell.domain.parsing:command-node-p
               (nshell.domain.parsing:reader-result-form reader-result))
              :command
              :syntax))
    (:pipeline :syntax)
    (:command-island :command)
    (t :lisp)))

(defun reader-result-command-ast (context reader-result)
  "Return the AST the evaluator runs for READER-RESULT's command or syntax
form, or NIL for a Lisp form.  It converts the form the way %eval-form does
and runs nothing."
  (let ((form (nshell.domain.parsing:reader-result-form reader-result)))
    (case (%reader-result-branch context reader-result)
      (:ast form)
      ((:pipeline :command-island)
       (%with-reader-evaluation-state
        reader-result
        (lambda () (%command-form->ast context form reader-result))))
      (t nil))))
