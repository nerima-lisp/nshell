(in-package #:nshell.application)
(defvar *current-source-reader-source-path* nil)
(defun %source-evaluate-reader-result (context reader-result)
  (let ((*interactive-top-level-p* t)
        (*source-print-lisp-values-p* nil)
        (*current-source-reader-source-path*
         (nshell.domain.parsing:reader-result-source-path reader-result)))
    (evaluate-reader-result-with-diagnostics context reader-result)))

(defun %append-source-here-document-line (text line)
  (concatenate 'string
               text
               (if (and (plusp (length text))
                        (char= (char text (1- (length text))) #\Newline))
                   ""
                   (format nil "~%"))
               line
               (format nil "~%")))

(defun %source-continuation-uses-here-document-p (result)
  (or (nshell.domain.parsing:parse-diagnostic-kind-p
       result :incomplete-here-document)
      (and (nshell.domain.parsing:parse-result-incomplete result)
           (not (nshell.domain.parsing:parse-diagnostic-kind-p
                 result :trailing-continuation))
           (not (nshell.domain.parsing:parse-diagnostic-kind-p
                 result :unclosed-block)))))

(defun %append-source-continuation (text line result)
  (if (%source-continuation-uses-here-document-p result)
      (%append-source-here-document-line text line)
      (concatenate 'string
                   text
                   (if (nshell.domain.parsing:parse-diagnostic-kind-p
                        result :trailing-continuation)
                       " "
                       "; ")
                   line)))

(defun %collect-source-lines (stream)
  (loop for line = (read-line stream nil nil)
        while line
        collect line))

(defun collect-source-lines (stream)
  "Collect source lines from STREAM for application-level batch execution."
  (%collect-source-lines stream))

(defun %source-function-definition-consume-lines (source depth body)
  (loop while source
        for body-line = (pop source)
        for line-delta = (%source-definition-line-depth-delta body-line)
        do (if (and (= depth 1)
                    (= line-delta -1))
               (return (%make-source-function-consumption
                        t source depth body))
               (progn
                 (push body-line body)
                 (incf depth line-delta)))
        finally
           (return (%make-source-function-consumption
                    nil source depth body))))

(defun %source-function-definition-finish (context name body inline-lines remaining source-path)
  (let ((function-body (nreverse body))
        (tail (append inline-lines remaining)))
    (%store-shell-function-definition context name function-body source-path)
    (%make-source-function-definition-result tail nil 0 nil)))

(defun %source-function-definition-scan (context name body inline-lines remaining depth source-path)
  (let* ((inline-consumption
           (%source-function-definition-consume-lines inline-lines depth body))
         (closed (%source-function-consumption-closed-p inline-consumption)))
    (setf inline-lines (%source-function-consumption-remaining-lines
                        inline-consumption)
          depth (%source-function-consumption-depth inline-consumption)
          body (%source-function-consumption-body-lines inline-consumption))
    (when (not closed)
      (let ((remaining-consumption
              (%source-function-definition-consume-lines remaining depth body)))
        (setf closed (%source-function-consumption-closed-p remaining-consumption)
              remaining (%source-function-consumption-remaining-lines
                         remaining-consumption)
              depth (%source-function-consumption-depth remaining-consumption)
              body (%source-function-consumption-body-lines
                    remaining-consumption))))
    (if closed
        (%source-function-definition-finish context name body inline-lines remaining source-path)
        (%make-source-function-definition-result
         nil
         (format nil "source: function ~a missing end~%" name)
         2
         t))))

(defun %source-function-definition (context name line lines source-path)
  (let ((body nil)
        (depth 1)
        (inline-lines (rest (%source-line-segments line))))
    (%source-function-definition-scan context name body inline-lines lines depth source-path)))

(defun %source-lines-handle-function-start (context line remaining source-path output)
  (let ((result (%source-function-definition context (%function-start-p line)
                                             line remaining source-path)))
    (%source-lines-add-chunk
     (%source-function-definition-result-output-chunk result)
     output)
    (%make-source-lines-step-result
     (%source-function-definition-result-remaining-lines result)
     (%source-function-definition-result-exit-code result)
     (%source-function-definition-result-stop-p result))))

(defun %source-lines-add-chunk (chunk output)
  "Write CHUNK to *STANDARD-OUTPUT* in stream mode, else to OUTPUT, an output
collector."
  (when chunk
    (write-string chunk (if *source-lines-stream-output-p* *standard-output* output))))

(defun %source-line-needs-more-input-p (result)
  (or (nshell.domain.parsing:parse-diagnostic-kind-p
       result :unclosed-block)
      (nshell.domain.parsing:parse-diagnostic-kind-p
       result :trailing-continuation)
      (nshell.domain.parsing:parse-diagnostic-kind-p
       result :incomplete-here-document)
      (and (nshell.domain.parsing:parse-result-incomplete result)
           (not (nshell.domain.parsing:parse-errors result)))))

(defun %source-lines-handle-source-form (context line remaining output)
  (let ((text line)
        (tail remaining)
        (result (nshell.domain.parsing:parse-command-line line)))
    (loop while (and tail (%source-line-needs-more-input-p result))
          do (setf text (%append-source-continuation text (pop tail) result)
                   result (nshell.domain.parsing:parse-command-line text)))
    (if (nshell.domain.parsing:parse-complete-p result)
        (multiple-value-bind (chunk exit-code)
            (%execute-source-line context text)
          (%source-lines-add-chunk chunk output)
          (%make-source-lines-step-result tail exit-code nil))
        (multiple-value-bind (chunk exit-code)
            (%source-line-parse-error-result result)
          (%source-lines-add-chunk chunk output)
          (%make-source-lines-step-result tail exit-code t)))))

(defun %comment-or-blank-source-line-p (line)
  "True for blank, shell-comment, or Lisp-comment lines and shebangs."
  (let ((trimmed (string-trim (quote (#\Space #\Tab #\Newline #\Return)) line)))
    (or (string= trimmed "")
        (char= (char trimmed 0) #\#)
        (char= (char trimmed 0) #\;))))

(defun %source-lines (context lines &optional source-path)
  (let ((code 0)
        (remaining lines))
    (with-output-collector (output)
      (loop while remaining
            for line = (pop remaining)
            do (cond
                 ;; Skip blank lines and whole-line comments / shebangs.
                 ((%comment-or-blank-source-line-p line) nil)
                 ;; A definition that opens after another command on the same
                 ;; line: run what came first, then read the definition whole.
                 ((and (not (%function-start-p line))
                       (source-line-function-split line))
                  (multiple-value-bind (prefix definition)
                      (source-line-function-split line)
                    (setf remaining (list* prefix definition remaining))))
                 ((%function-start-p line)
                  (let ((step (%source-lines-handle-function-start
                               context line remaining source-path output)))
                    (setf remaining (%source-lines-step-result-remaining-lines step)
                          code (%source-lines-step-result-exit-code step))
                    (%record-last-exit-code context code)
                    (when (or (%source-lines-step-result-stop-p step)
                              (not (shell-context-running context)))
                      (return))))
                 (t
                  (let ((step (%source-lines-handle-source-form
                               context line remaining output)))
                    (setf remaining (%source-lines-step-result-remaining-lines step)
                          code (%source-lines-step-result-exit-code step))
                    (%record-last-exit-code context code)
                    (when (or (%source-lines-step-result-stop-p step)
                              (not (shell-context-running context)))
                      (return))))))
      (values (get-output-stream-string output) code))))

(defun %source-reader-scan-result (context source &optional definitions)
  (nshell.domain.parsing:scan-input
   source
   :reader-context :auto
   :head-classifier
   (lambda (head-source)
     (multiple-value-bind (name escaped-p package-name forced-p)
         (%parse-head-source head-source)
       (or (and definitions (not package-name) (not forced-p)
                (not (%evaluator-aware-head-p name escaped-p))
                (or (gethash (list :command name) definitions)
                    (gethash (list :host (%cl-head-name name escaped-p)) definitions)))
           (classify-sexp-head context head-source))))))

(progn
  (defun %source-command-word-starts (context result offset definitions &optional visitor)
    (let ((starts (make-hash-table)))
      (labels ((classify (head)
                 (multiple-value-bind (name escaped-p package-name forced-p)
                     (%parse-head-source head)
                   (values
                    (or (and definitions (not package-name) (not forced-p)
                             (not (%evaluator-aware-head-p name escaped-p))
                             (or (gethash (list :command name) definitions)
                                 (gethash (list :host (%cl-head-name name escaped-p)) definitions)))
                        (classify-sexp-head context head))
                    name)))
               (visit-list (items)
                 (dolist (item items) (visit item)))
               (visit-lambda-list (items)
                 (dolist (item items)
                   (when (and (consp item) (consp (rest item)))
                     (visit (second item)))))
               (visit (form)
                 (when (consp form)
                   (let* ((head (first form))
                          (origin (and (symbolp head) (%reader-symbol-origin result head)))
                          (prefix (getf origin :reader-prefix-kind))
                          (head-source (and (symbolp head) (%form-head-source form result))))
                     (progn
                       (when visitor (funcall visitor form))
                       (cond (prefix (unless (member prefix '(:quote :function) :test #'eq)
                          (visit (second form)))) ((null head-source) (visit-list form))
                       (t
                        (multiple-value-bind (classification name) (classify head-source)
                          (cond
                            ((eq classification :command-island)
                             (dolist (argument (rest form))
                               (when (symbolp argument)
                                 (let ((span (%origin-field (%reader-symbol-origin result argument)
                                                            :source-span :span)))
                                   (when span (setf (gethash (- (first span) offset) starts) t))))
                               (when (consp argument)
                                 (let* ((head (first argument))
                                        (origin (and (symbolp head) (%reader-symbol-origin result head)))
                                        (operand (second argument)))
                                   (when (and (eq (getf origin :reader-prefix-kind) :unquote) (symbolp operand))
                                     (let ((span (%origin-field (%reader-symbol-origin result operand) :source-span :span)))
                                       (when span (setf (gethash (- (first span) offset) starts) t)))))
                                 (visit argument))))
                            ((member name '("quote" "function") :test #'string-equal) nil)
                            ((member name '("defun" "defmacro" "defcmd" "define-shell-function") :test #'string-equal)
                             (visit-lambda-list (third form))
                             (visit-list (cdddr form)))
                            ((string-equal name "lambda")
                             (visit-lambda-list (second form))
                             (visit-list (cddr form)))
                            ((member name '("let" "let*") :test #'string-equal)
                             (dolist (binding (second form))
                               (when (consp binding) (visit-list (rest binding))))
                             (visit-list (cddr form)))
                            ((string-equal name "handler-case")
                             (visit (second form))
                             (dolist (clause (cddr form))
                               (when (consp clause) (visit-list (cddr clause)))))
                            ((member name (quote ("dotimes" "dolist")) :test (function string-equal))
                             (when (consp (second form))
                               (visit-list (rest (second form))))
                             (visit-list (cddr form)))
                            ((member name (quote ("multiple-value-bind" "destructuring-bind")) :test (function string-equal))
                             (visit (third form))
                             (visit-list (cdddr form)))
                            ((member name (quote ("flet" "labels" "macrolet")) :test (function string-equal))
                             (dolist (binding (second form))
                               (when (consp binding)
                                 (visit-lambda-list (second binding))
                                 (visit-list (cddr binding))))
                             (visit-list (cddr form)))
                            (t (visit-list (rest form))))))))))))
        (visit (nshell.domain.parsing:reader-result-form result)))
      starts))
  (defun %source-check-reader-result (context source source-path source-map result multiple-p &optional definitions migration-analysis-p)
  (let* ((span (nshell.domain.parsing:reader-result-source-span result))
         (start (if multiple-p (first span) 0))
         (end (if multiple-p (second span) (length source)))
         (text (if multiple-p (subseq source start end) source))
         (map (if multiple-p
                  (if source-map (subseq source-map start end)
                      (coerce (loop for i from start below end collect (list i (1+ i))) (quote vector)))
                  source-map))
         (scan-result (%source-reader-scan-result context text definitions))
         (starts (and (or (find #\| text) (find #\& text))
                      (%source-command-word-starts context result start definitions))))
    (setf (gethash :warning-scan (nshell.domain.parsing:reader-result-migration-cache result))
          (cons scan-result start))
    (dolist (token (nshell.domain.parsing:scan-result-tokens scan-result))
      (when (and (not migration-analysis-p)
                 (member (nshell.domain.parsing:scan-token-kind token)
                         '(:argument :command-head))
                 (eq (nshell.domain.parsing:scan-token-reader-context token) :bare-line)
                 (plusp (length (nshell.domain.parsing:scan-token-text token)))
                 (char= (char (nshell.domain.parsing:scan-token-text token) 0) #\,))
        (error 'nshell.domain.parsing:sexp-reader-error
               :source-span (nshell.domain.parsing:scan-token-span token)
               :source-path source-path :source-map map
               :cause "Bare-line unquote is not supported; use an S-expression.")))
    (unless (eq (nshell.domain.parsing:scan-result-status scan-result) :complete)
      (error (nshell.domain.parsing:scan-result-reader-error scan-result :source-path source-path :source-map map)))
    (loop for tail on (remove-if (lambda (token) (eq (nshell.domain.parsing:scan-token-kind token) :whitespace))
                                 (nshell.domain.parsing:scan-result-tokens scan-result))
          for token = (first tail)
          for next = (second tail)
          for token-span = (nshell.domain.parsing:scan-token-span token)
          when (and next (eq (nshell.domain.parsing:scan-token-kind token) :argument)
                    (string= (nshell.domain.parsing:scan-token-text token) "&")
                    (gethash (first token-span) starts)
                    (eq (nshell.domain.parsing:scan-token-kind next) :delimiter-close))
            do (let* ((close-span (nshell.domain.parsing:scan-token-span next))
                      (pair (find close-span (nshell.domain.parsing:scan-result-delimiter-pairs scan-result)
                                  :key (function nshell.domain.parsing:delimiter-pair-close-span) :test (function equal)))
                      (open-span (and pair (nshell.domain.parsing:delimiter-pair-open-span pair))))
                 (when open-span
                   (error (quote nshell.domain.parsing:sexp-reader-error)
                          :source-span token-span :source-path source-path :source-map map
                          :cause (format nil "use (& ~a))" (string-right-trim (list #\Space #\Tab #\Newline)
                                                       (subseq text (first open-span) (first token-span)))))))))))

(defun %source-record-static-definition (result definitions)
  (labels ((record (name kind &optional escaped-p)
             (when name
               (remhash (if (eq kind :host-form)
                            (list :command name)
                            (list :host (string-upcase name)))
                        definitions)
               (setf (gethash (list (if (eq kind :host-form) :host :command)
                                    (if (and (eq kind :host-form) (not escaped-p))
                                        (string-upcase name) name))
                              definitions)
                     kind)))
           (record-command (head args)
             (cond
               ((and (string= head "alias") args
                     (or (rest args) (position #\= (first args)))
                     (not (and (> (length (first args)) 0)
                               (char= (char (first args) 0) #\-))))
                (record (subseq (first args) 0 (position #\= (first args))) :command-island))
               ((and (string= head "abbr") (member (first args) (list "-a" "--add") :test (function equal)))
                (multiple-value-bind (name expansion position regex function-name marker error)
                    (%abbr-parse-add-arguments (rest args))
                  (declare (ignore expansion position regex function-name marker))
                  (unless error (record name :command-island)))))))
    (let* ((form (nshell.domain.parsing:reader-result-form result))
           (origins (nshell.domain.parsing:reader-result-symbol-origins result)))
      (labels ((source-name (value)
                 (typecase value
                   (string value)
                   (symbol (or (getf (gethash value origins) :source-name)
                               (symbol-name value))))))
        (cond
          ((and (consp form) (symbolp (first form)))
           (let ((head (source-name (first form)))
                 (name (source-name (second form))))
             (cond ((member head (list "defun" "defmacro") :test (function string-equal))
                    (record name :host-form (getf (gethash (second form) origins) :escaped-p)))
                   ((member head (list "defcmd" "define-shell-function") :test (function string-equal))
                    (record name :command-island))
                   ((member head (list "alias" "abbr") :test (function string=))
                    (when (%proper-list-p form)
                      (let ((args (mapcar (function source-name) (rest form))))
                        (when (every (function identity) args)
                          (record-command head args))))))))
          ((nshell.domain.parsing:command-node-p form)
           (record-command (nshell.domain.parsing:command-node-command form)
                           (mapcar (function nshell.domain.parsing:command-arg-value)
                                   (nshell.domain.parsing:command-node-args form)))))))))

(defun user-definition-history (context name)
  (%user-definition-history context name))

(defun reserved-definition-name-p (name)
  (not
   (null
    (member (string-downcase name) +resolution-special-names+ :test (function string=)))))

(defun reader-result-user-definition (result)
  (let* ((form (nshell.domain.parsing:reader-result-form result))
         (origins (nshell.domain.parsing:reader-result-symbol-origins result)))
    (labels ((name-of (value)
               (typecase value
                 (string value)
                 (symbol
                  (or (getf (gethash value origins) :source-name) (symbol-name value)))))
             (command (head args)
               (cond
                 ((and (string= head "alias")
                       args
                       (or (rest args) (position #\= (first args)))
                       (not
                        (and (plusp (length (first args)))
                             (char= (char (first args) 0) #\-))))
                  (values (subseq (first args) 0 (position #\= (first args))) :alias))
                 ((and (string= head "abbr")
                       (member (first args) (list "-a" "--add") :test (function equal)))
                  (multiple-value-bind (name expansion
                                             position
                                             regex
                                             function-name
                                             marker
                                             error)
                      (%abbr-parse-add-arguments (rest args))
                    (declare (ignore expansion position regex function-name marker))
                    (unless error
                      (values name :abbreviation)))))))
      (cond
        ((and (consp form) (symbolp (first form)))
         (let ((head (name-of (first form)))
               (name (name-of (second form))))
           (cond
             ((string-equal head "defun") (values name :function))
             ((string-equal head "defmacro") (values name :macro))
             ((string-equal head "defcmd") (values name :command))
             ((string-equal head "define-shell-function") (values name :shell-function))
             ((and (%proper-list-p form)
                   (member head (list "alias" "abbr") :test (function string=)))
              (let ((args (mapcar (function name-of) (rest form))))
                (when (every (function identity) args)
                  (command head args)))))))
        ((nshell.domain.parsing:command-node-p form)
         (command (nshell.domain.parsing:command-node-command form)
                  (mapcar (function nshell.domain.parsing:command-arg-value)
                          (nshell.domain.parsing:command-node-args form))))))))

(defun %source-evaluate-reader-submission (context source source-path source-map)
  (labels ((source-span-in-file (span)
             (nshell.domain.parsing:source-map-span source-map span)))
    (let* ((reader-results
             (nshell.domain.parsing:read-submission
              source :reader-context :auto :source-path source-path
              :source-map source-map)))
      ;; Earlier evaluation can introduce definitions that change the scanner
      ;; classification, so check each form again in the current context.
      (let ((code 0))
        (with-output-collector (output)
          (dolist (reader-result reader-results)
            (%source-check-reader-result context source source-path source-map
                                         reader-result (not (null (rest reader-results))))
            (let* ((form
                     (nshell.domain.parsing:reader-result-form reader-result))
                   (classification
                     (and (consp form)
                          (symbolp (first form))
                          (%form-command-classification
                           context form reader-result)))
                   (form-type
                     (cond
                       ((or (nshell.domain.parsing::ast-node-p form)
                            (%reader-pipeline-form-p form reader-result)
                            (eq classification :command-island))
                        :command-island)
                       ((and *source-print-lisp-values-p*
                             (consp form)
                             (symbolp (first form))
                             (member (%reader-result-branch context reader-result) (quote (:defun :defmacro :define-shell-function)) :test (function eq)))
                        :definition))))
              (multiple-value-bind (value result-code)
                  (handler-case
                      (%source-evaluate-reader-result context reader-result)
                    (command-argument-type-error (condition) (error (%command-argument-source-condition condition source source-path source-map)))
                    (sexp-evaluation-syntax-error (condition)
                      (error
                       (make-condition
                        (type-of condition)
                        :source-span
                        (source-span-in-file
                         (sexp-evaluation-syntax-error-source-span condition))
                        :source-path
                        (sexp-evaluation-syntax-error-source-path condition)
                        :cause
                        (sexp-evaluation-syntax-error-cause condition))))
                    (command-macro-expansion-error (condition)
                      (error
                       (make-condition
                        (quote command-macro-expansion-error)
                        :source-span
                        (source-span-in-file
                         (command-macro-expansion-error-source-span condition))
                        :source-path
                        (command-macro-expansion-error-source-path condition)
                        :cause
                        (command-macro-expansion-error-cause condition)))))
                (%source-lines-add-chunk
                 (cond
                   ((and (eq form-type :command-island)
                         (stringp value))
                    value)
                   ((and *source-print-lisp-values-p*
                         (not form-type)
                         (not (null value))
                         (not (eq value t)))
                    (format nil "~a~%" value)))
                 output)
                (setf code result-code)
                (%record-last-exit-code context code)))
            (unless (shell-context-running context)
              (return)))
          (values (get-output-stream-string output) code))))))
(defun %command-argument-source-condition (condition source source-path source-map)
  (let* ((span (command-argument-type-error-source-span condition))
         (start (first span)) (end (second span)))
    (unless span (error condition))
    (let* ((splice-p (and (listp (command-argument-type-error-value condition)) start end
                          (< (1+ start) end) (<= end (length source))
                          (char= (char source start) #\,) (char/= (char source (1+ start)) #\@)))
           (operand-span (if splice-p (list (1+ start) end) span))
           (rewrite (and splice-p (format nil ",@~a" (subseq source (1+ start) end)))))
      (make-condition (quote command-argument-source-error)
                      :source-span (nshell.domain.parsing:source-map-span source-map operand-span)
                      :source-path source-path :rewrite rewrite
                      :cause (make-condition (quote simple-error)
                                             :format-control (if rewrite "~a; use ~a" "~a")
                                             :format-arguments (if rewrite (list condition rewrite) (list condition)))))))

(defun %source-lines-with-reader (context lines &optional source-path visitor)
  (labels ((source-map-for-line (line offset)
             (coerce
              (loop for position from offset below (+ offset (length line))
                    collect (list position (1+ position)))
              'vector))
           (append-here-document-source-map
               (source-map text line line-offset source-length)
             (let* ((line-end (+ line-offset (length line)))
                    (added
                      (append
                       (unless (and (plusp (length text))
                                    (char= (char text (1- (length text)))
                                           #\Newline))
                         (list (list (1- line-offset) line-offset)))
                       (loop for position from line-offset below line-end
                             collect (list position (1+ position)))
                       (list (if (< line-end source-length)
                                 (list line-end (1+ line-end))
                                 (list line-end line-end))))))
               (concatenate 'vector source-map (coerce added 'vector))))
           (append-continuation-source-map
               (source-map separator line line-offset)
             (let ((added
                     (append
                      (loop repeat (length separator)
                            collect (list line-offset line-offset))
                      (loop for position from line-offset
                            below (+ line-offset (length line))
                            collect (list position (1+ position))))))
               (concatenate 'vector source-map (coerce added 'vector))))
           (source-line-entries (source-lines)
             (loop with offset = 0
                   for tail on source-lines
                   for source-line = (car tail)
                   collect (prog1 (cons source-line offset)
                             (incf offset (+ (length source-line)
                                             (if (rest tail) 1 0))))))
           (split-entry (entry)
             ;; A definition that opens after another command on the same
             ;; line: the text before it and the definition, as two entries.
             (let ((line (car entry))
                   (line-offset (cdr entry)))
               (unless (%function-start-p line)
                 (multiple-value-bind (prefix definition)
                     (source-line-function-split line)
                   (when prefix
                     (list (cons prefix line-offset)
                           (cons definition
                                 (+ line-offset
                                    (or (search definition line) 0)))))))))
           (reject-function-start (line line-offset)
             ;; v0.8 removed the fish function block (language/L5 5.3): the
             ;; reader rejects its head with the defcmd rewrite.
             (let ((source-map (source-map-for-line line line-offset))
                   (start (or (search "function" line) 0)))
               (handler-case
                   (nshell.domain.parsing:read-submission
                    line :reader-context :bare-line :source-path source-path
                    :source-map source-map)
                 (nshell.domain.parsing:unsupported-syntax-error (condition)
                   (error condition))
                 (nshell.domain.parsing:sexp-reader-error () nil))
               (nshell.domain.parsing:signal-unsupported-syntax
                "function" (list start (+ start (length "function")))
                :source-path source-path :source-map source-map)))
           (read-logical-line (line line-offset entries source-length &optional definitions)
             ;; The command that starts at LINE, joined with the ENTRIES it
             ;; continues into: its text, its source map, whether it is an
             ;; S-expression, and the entries after it.
             (let* ((first-nonwhite
                      (position-if-not
                       (lambda (character)
                         (find character
                               (list #\Space #\Tab #\Newline #\Return)))
                       line))
                    (sexp-p
                      (and first-nonwhite
                           (char= (char line first-nonwhite)
                                  (code-char 40))))
                    (text line)
                    (source-map (source-map-for-line line line-offset))
                    (scan-result (%source-reader-scan-result context line definitions))
                    (parse-result
                      (and (not sexp-p)
                           (nshell.domain.parsing:parse-command-line line))))
               (loop while
                     (and entries
                          (or (eq (nshell.domain.parsing:scan-result-status
                                   scan-result)
                                  :incomplete)
                              (and parse-result
                                   (%source-line-needs-more-input-p
                                    parse-result))))
                     for next-entry = (pop entries)
                     for next-line = (car next-entry)
                     for next-line-offset = (cdr next-entry)
                     do (let* ((separator
                                 (and (not sexp-p)
                                      (if (nshell.domain.parsing:parse-diagnostic-kind-p
                                           parse-result :trailing-continuation)
                                          " "
                                          "; ")))
                               (next-text
                                 (if sexp-p
                                     (%append-source-here-document-line
                                      text next-line)
                                     (%append-source-continuation
                                      text next-line parse-result)))
                               (next-source-map
                                 (if (or sexp-p
                                         (%source-continuation-uses-here-document-p
                                          parse-result))
                                     (append-here-document-source-map
                                      source-map text next-line
                                      next-line-offset source-length)
                                     (append-continuation-source-map
                                      source-map separator next-line
                                      next-line-offset))))
                          (setf text next-text
                                source-map next-source-map
                                scan-result
                                (%source-reader-scan-result context text definitions)
                                parse-result
                                (and (not sexp-p)
                                     (nshell.domain.parsing:parse-command-line
                                      text)))))
               (values text source-map sexp-p entries)))
           (reject-unsupported-syntax (entries source-length)
             (let ((definitions (make-hash-table :test (function equal))))
               (loop while entries
                     for entry = (pop entries)
                     for line = (car entry)
                     for line-offset = (cdr entry)
                     for split = (split-entry entry)
                     do (cond
                          ((%comment-or-blank-source-line-p line) nil)
                          (split (setf entries (append split entries)))
                          ((%function-start-p line)
                           (reject-function-start line line-offset))
                          (t
                           (multiple-value-bind (text source-map sexp-p rest)
                               (read-logical-line line line-offset entries source-length definitions)
                             (declare (ignore sexp-p))
                             (setf entries rest)
                             (let ((results (nshell.domain.parsing:read-submission
                                             text :reader-context :auto :source-path source-path
                                             :source-map source-map)))
                               (let ((accepted nil))
                                 (dolist (result results)
                                   (handler-case
                                       (%source-check-reader-result context text source-path source-map result (not (null (rest results))) definitions (not (null visitor)))
                                     (nshell.domain.parsing:sexp-reader-error (condition)
                                       (when (and visitor accepted)
                                         (let* ((end (first (nshell.domain.parsing:reader-result-source-span result)))
                                                (prefix (subseq text 0 end))
                                                (prefix-map (subseq source-map 0 end)))
                                           (funcall visitor prefix prefix-map (nreverse accepted))))
                                       (error condition)))
                                   (%source-record-static-definition result definitions)
                                   (push result accepted))
                                 (when visitor (funcall visitor text source-map results)))))))))))
    (let* ((source-length (length (format nil "~{~a~^~%~}" lines)))
           (code 0)
           (remaining (source-line-entries lines)))
      (progn
        (reject-unsupported-syntax remaining source-length)
        (when visitor (return-from %source-lines-with-reader (values "" 0))))
      (with-output-collector (output)
        (loop while remaining
              for entry = (pop remaining)
              for line = (car entry)
              for line-offset = (cdr entry)
              for split = (split-entry entry)
              do (cond
                   ((%comment-or-blank-source-line-p line) nil)
                   (split (setf remaining (append split remaining)))
                   ((%function-start-p line)
                    (reject-function-start line line-offset))
                   (t
                    (multiple-value-bind (text source-map sexp-p rest)
                        (read-logical-line line line-offset remaining
                                           source-length)
                      (declare (ignore sexp-p))
                      (setf remaining rest)
                      (multiple-value-bind (chunk exit-code)
                          (%source-evaluate-reader-submission
                           context text source-path source-map)
                        (%source-lines-add-chunk chunk output)
                        (setf code exit-code)
                        (%record-last-exit-code context code)
                        (when (not (shell-context-running context))
                          (return)))))))
        (values (get-output-stream-string output) code)))))

(defun %source-lines-in-mode (context lines source-path output-mode)
  (let ((*interactive-top-level-p*
         (if source-path nil *interactive-top-level-p*))
        (*source-lines-stream-output-p* (eq output-mode :stream)))
    (ecase output-mode
      (:stream
       (%source-lines-with-reader context lines source-path))
      (:return
       (let ((code 0))
         (let ((output
                (%call-capturing-standard-output
                 (lambda ()
                   (multiple-value-bind (result result-code)
                       (%source-lines-with-reader context lines source-path)
                     (when result
                       (write-string result))
                     (setf code result-code))))))
           (values output code)))))))
(defun source-lines (context lines &optional source-path)
  "Execute source LINES in CONTEXT through the application source use case."
  (%source-lines-in-mode context lines source-path :return))
(defun source-lines-to-stream (context lines &optional source-path)
  "Execute source LINES in CONTEXT and write output to *STANDARD-OUTPUT*."
  (%source-lines-in-mode context lines source-path :stream))
