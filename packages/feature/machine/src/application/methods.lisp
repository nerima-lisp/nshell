(in-package #:nshell.feature.machine)

;;; The machine methods.  run lives with the --json command it shares; the
;;; others are built here.  explain reads and classifies its input with the
;;; code Enter uses and runs nothing.  Its verdict is for display only (D-81):
;;; nothing here touches the execution gate's approval state.

(defparameter *machine-methods*
  '("initialize" "run" "explain" "complete" "state" "history" "help" "query"
    "read_output" "policy")
  "The methods the machine interface answers, in the order of the ux/U5
initialize example.  initialize lists exactly these, and --mcp offers each as
a tool.")

(defun make-machine-context ()
  "Return a shell context for a machine request: the process environment
and nothing else, as `nshell --command' starts without the startup file.
The context keeps make-shell-context's autoload hook; explain never reaches
it, because every name it resolves goes through lookups that do not autoload."
  (nshell.application:make-shell-context
   :config (nshell.domain.configuration:default-config)
   :environment (nshell.domain.environment:inject-os-environment
                 (nshell.domain.environment:make-default-environment)
                 (nshell.infrastructure.acl:current-environment-entries)
                 #'nshell.infrastructure.acl:current-working-directory)))

(defun %elapsed-ms (started)
  (round (* 1000 (- (get-internal-real-time) started))
         internal-time-units-per-second))

(defun %command-ast (context reader-result)
  (ignore-errors (nshell.application:reader-result-command-ast context reader-result)))

(defun %external-path (context ast resolve)
  "Return the PATH executable a command AST runs, or NIL when the executor
resolves it to a builtin, a function, or an alias."
  (when (nshell.domain.parsing:command-node-p ast)
    (ignore-errors
     (when (eq :external (funcall resolve ast :reader))
       (multiple-value-bind (kind path)
           (nshell.application:resolve-command-path
            context (nshell.domain.parsing:command-node-command ast))
         (and (eq kind :path) (namestring path)))))))

(defun %explain-form (context reader-result source resolve)
  (let* ((legacy-kind (nshell.application:reader-result-form-kind context reader-result))
         (span (nshell.domain.parsing:reader-result-source-span reader-result))
         (head (nshell.application:reader-result-head-source reader-result)))
    (multiple-value-bind (classification rule)
        (if head (nshell.application:classify-sexp-head-v09 context head) (values nil nil))
      (let ((kind (case classification
                    (:command-island :command)
                    (:host-form :lisp)
                    (:syntax :syntax)
                    (otherwise legacy-kind))))
        (make-envelope-form
         :text (subseq source (first span) (second span))
         :kind (string-downcase (symbol-name kind))
         :rule (if (and rule (not (eq kind legacy-kind)))
                   (format nil "~a (v0.8 ~a)" rule (string-downcase (symbol-name legacy-kind)))
                   rule)
         :path (and (eq kind :command)
                    (%external-path context (%command-ast context reader-result) resolve)))))))
(defun %explain-warnings (context reader-results source &optional (definitions (make-hash-table :test (function equal))) potential-p)
  (let ((warnings nil) (walk-bare-sequence-p nil)
      (seen-value-spans (make-hash-table :test #'equal)))
  (labels ((note-list-warning (token bare-p)
               (let* ((token-span (nshell.domain.parsing:scan-token-span token))
                      (start (first token-span))
                      (start (if (and (plusp start) (char= (char source (1- start)) #\$)) (1- start) start))
                      (span (list start (second token-span)))
                      (word (subseq source start (second token-span)))
                      (names (nshell.domain.expansion:variable-reference-names word)))
                 (when (and names
           (or potential-p
               (let ((environment (nshell.application:shell-context-environment context)))
                 (and environment
                      (nshell.domain.environment:env-defined-p environment (first names))
                      (let ((values (nshell.domain.environment:env-get-values environment (first names))))
                        (or (null values) (cdr values)))))))
  (let* ((name (first names))
                          (plain (string= word (concatenate (quote string) "$" name)))
                          (rewrite (if plain
                                       (format nil "~a(if (listp $~a) (format nil \"~~{~~a~~^ ~~}\" $~a) $~a)"
                                               (if bare-p "" ",") name name name)
                                       "join variable values explicitly into one argument"))
                          (warning (migration-envelope-warning "W_LIST_SPLICE" source span rewrite)))
                     (setf (envelope-warning-message warning) (format nil "argument expansion may differ in v0.9.0; use ~a" rewrite))
                     (push warning warnings)))))
             (value-warning (value) (when
                   (and (nshell.domain.parsing:command-value-form-p value)
                        (eq :value
                            (nshell.domain.parsing:command-value-form-kind value)))
                 (let* ((span
                         (nshell.domain.parsing:command-value-form-source-span value))
                        (operand
                         (nshell.domain.parsing:command-value-form-operand-span source
                                                                                value))
                        (head
                         (and operand
                              (let* ((text
                                      (subseq source (first operand) (second operand)))
                                     (parsed
                                      (nshell.domain.parsing:read-submission text
                                                                             :reader-context
                                                                             :sexp)))
                                (and parsed
                                     (nshell.application:reader-result-head-source
                                      (first parsed)))))))
                   (when (and (nshell.application:value-position-find-collision-p context head)
           (not (gethash operand seen-value-spans)))
  (setf (gethash operand seen-value-spans) t)
  (push
                      (migration-envelope-warning "W_VALUE_POSITION"
                                                  source
                                                  span
                                                  "(cl:find ...)")
                      warnings)))))
             (walk (node) (cond
                 ((nshell.domain.parsing:command-node-p node)
                  (when walk-bare-sequence-p
                    (multiple-value-bind (name kind)
                        (nshell.application:reader-result-user-definition
                         (nshell.domain.parsing:make-reader-result :form node))
                      (when (and name (member kind (list :alias :abbreviation :shell-function))
                                 (nshell.application:reserved-definition-name-p name))
                        (push (migration-envelope-warning
                               "W_REDEFINITION" source (nshell.domain.parsing:ast-node-span node)
                               (format nil "a different name from ~a" name)) warnings))))
                  (mapc (function value-warning)
                        (nshell.domain.parsing:command-node-argument-forms node)))
                 ((nshell.domain.parsing:pipeline-node-p node)
                  (mapc (function walk)
                        (nshell.domain.parsing:pipeline-node-commands node)))
                 ((nshell.domain.parsing:sequence-node-p node)
                  (mapc (function walk)
                        (nshell.domain.parsing:sequence-node-commands node))))))
      (dolist (result reader-results)
        (setf walk-bare-sequence-p (nshell.domain.parsing:sequence-node-p
                                    (nshell.domain.parsing:reader-result-form result)))
        (multiple-value-bind (name kind)
            (nshell.application:reader-result-user-definition result)
          (when name
            (let* ((key (string-upcase name))
                   (old
                    (if (nth-value 1 (gethash key definitions))
                        (gethash key definitions)
                        (nshell.application:user-definition-history context name)))
                   (span (nshell.domain.parsing:reader-result-source-span result)))
              (when
                  (or (and (eq kind :function) (intersection old '(:alias :command :shell-function)))
                      (and (member kind '(:alias :command :shell-function)) (member :function old)))
                (push (migration-envelope-warning "W_NAME_CONFLICT" source span nil)
                      warnings))
              (when
                  (and (member kind '(:function :alias :abbreviation :shell-function))
                       (nshell.application:reserved-definition-name-p name))
                (push (migration-envelope-warning "W_REDEFINITION" source span (format nil "a different name from ~a" name))
                      warnings))
              (setf (gethash key definitions) (cons kind (remove kind old))))))
        (let ((head (nshell.application:reader-result-head-source result)))
          (when head
            (multiple-value-bind (classification rule)
                (nshell.application:classify-sexp-head-v09 context head)
              (when
                  (and (eq classification :host-form)
                       (and (string= rule "2.1-8 cl")
     (nshell.application::%command-path-candidate-p context head))
                       (or potential-p (eq :command (nshell.application:reader-result-form-kind context result))))
                (push
                 (migration-envelope-warning "W_RESOLUTION_ORDER"
                                             source
                                             (nshell.domain.parsing:reader-result-source-span
                                              result)
                                             (concatenate 'string "^" head))
                 warnings)))))
        (progn
          (let* ((form (nshell.domain.parsing:reader-result-form result))
                 (head (nshell.application:reader-result-head-source result))
                 (origins (nshell.domain.parsing:reader-result-symbol-origins result)))
            (when (and head (member :function (gethash (string-upcase head) definitions))
                       (consp form)
                       (some (lambda (argument)
                               (and (symbolp argument) (not (keywordp argument))
                                    (gethash argument origins)))
                             (rest form)))
              (push (migration-envelope-warning
                     "W_DEFUN_WORD_ARGS" source
                     (nshell.domain.parsing:reader-result-source-span result) "defcmd")
                    warnings)))
          (progn
            (labels ((head-name (form)
                       (when (and (consp form) (symbolp (first form)))
                         (or (getf (gethash (first form)
                                            (nshell.domain.parsing:reader-result-symbol-origins result))
                                   :source-name)
                             (symbol-name (first form)))))
                     (visit (form)
                       (when (consp form)
                         (let ((head (head-name form)))
                           (unless (and head (member head (list "quote" "function") :test (function string-equal)))
                             (when (and head (string-equal head "="))
                               (dolist (argument (rest form))
                                 (let* ((argument-head (head-name argument))
                                        (span (and (consp argument)
                                                   (gethash argument (nshell.domain.parsing:reader-result-form-span-map result)))))
                                   (when (and span argument-head
                                              (eq (nshell.application:classify-sexp-head context argument-head)
                                                  :command-island))
                                     (push (migration-envelope-warning
                                            "W_STATUS_AS_VALUE" source span
                                            (format nil "(status ~a)" (subseq source (first span) (second span))))
                                           warnings)))))
                             (dolist (child (rest form)) (visit child)))))))
              (visit (nshell.domain.parsing:reader-result-form result)))
            (progn
              (nshell.application::%source-command-word-starts
               context result 0 nil
               (lambda (form)
                 (unless (eq form (nshell.domain.parsing:reader-result-form result))
                   (let* ((origins (nshell.domain.parsing:reader-result-symbol-origins result))
                          (span (gethash form (nshell.domain.parsing:reader-result-form-span-map result)))
                          (nested (nshell.domain.parsing:make-reader-result
                                   :form form :source source :source-span span
                                   :form-span-map (nshell.domain.parsing:reader-result-form-span-map result)
                                   :symbol-origins origins)))
                     (when span
                       (multiple-value-bind (name kind) (nshell.application:reader-result-user-definition nested)
                         (when name
                           (when (and (member kind (list :function :alias :abbreviation :shell-function))
                                      (nshell.application:reserved-definition-name-p name))
                             (push (migration-envelope-warning "W_REDEFINITION" source span
                                                               (format nil "a different name from ~a" name))
                                   warnings))
                           (let* ((key (string-upcase name)) (old (gethash key definitions)))
                             (setf (gethash key definitions) (cons kind (remove kind old))))))
                       (walk (%command-ast context nested))
                       (let ((head (nshell.application::%form-head-source form result)))
                         (when head
                           (multiple-value-bind (classification rule)
                               (nshell.application:classify-sexp-head-v09 context head)
                             (when (and (eq classification :host-form) (and (string= rule "2.1-8 cl")
     (nshell.application::%command-path-candidate-p context head))
                                        (or potential-p (eq (nshell.application:classify-sexp-head context head) :command-island)))
                               (push (migration-envelope-warning "W_RESOLUTION_ORDER" source span
                                                                 (concatenate (quote string) "^" head))
                                     warnings))))
                         (when (and head (member :function (gethash (string-upcase head) definitions))
                                    (some (lambda (argument)
                                            (and (symbolp argument) (not (keywordp argument))
                                                 (gethash argument origins)))
                                          (rest form)))
                           (push (migration-envelope-warning "W_DEFUN_WORD_ARGS" source span "defcmd")
                                 warnings))))))))
              (walk (%command-ast context result))))))
      (progn
        (dolist (token (nshell.domain.parsing:scan-result-tokens
                        (nshell.domain.parsing:scan-input
                         source :reader-context :auto
                         :head-classifier (lambda (head)
                                            (nshell.application:classify-sexp-head context head)))))
          (progn
            (progn
            (when (and (eq (nshell.domain.parsing:scan-token-kind token) :argument)
                       (eq (nshell.domain.parsing:scan-token-reader-context token) :bare-line))
              (let* ((word (nshell.domain.parsing:scan-token-text token))
                     (span (nshell.domain.parsing:scan-token-span token)))
                (when (and potential-p (nshell.domain.expansion:glob-pattern-p word)
                           (or (zerop (first span))
                               (char/= (char source (1- (first span))) #\$)))
                  (push (migration-envelope-warning "W_NO_MATCH" source span (prin1-to-string word))
                        warnings))
                (note-list-warning token t)))
            (when (and (eq (nshell.domain.parsing:scan-token-kind token) :argument)
                       (eq (nshell.domain.parsing:scan-token-reader-context token) :bare-line)
                       (plusp (length (nshell.domain.parsing:scan-token-text token)))
                       (char= (char (nshell.domain.parsing:scan-token-text token) 0) #\,)) (let* ((span (nshell.domain.parsing:scan-token-span token))
                     (start (or (and (position-if (lambda (character) (char= character #\Newline))
                                                  source :end (first span) :from-end t)
                                     (1+ (position-if (lambda (character) (char= character #\Newline))
                                                      source :end (first span) :from-end t))) 0))
                     (end (or (position #\Newline source :start (second span)) (length source)))
                     (rewrite (format nil "(~a)" (subseq source start end))))
                (push (migration-envelope-warning "W_BARE_LINE_UNQUOTE" source span rewrite) warnings))))
            (when (and (eq (nshell.domain.parsing:scan-token-kind token) :argument)
                       (eq (nshell.domain.parsing:scan-token-reader-context token) :command-island)) (let* ((span (nshell.domain.parsing:scan-token-span token))
                   (word (nshell.domain.parsing:scan-token-text token))
                   (escaped-p nil)
                   (comma-p nil)
                   (rewrite (with-output-to-string (out)
                              (loop for character across word for index from 0
                                    do (cond (escaped-p (setf escaped-p nil))
                                             ((char= character #\\) (setf escaped-p t))
                                             ((and (plusp index) (char= character #\,))
                                              (setf comma-p t)
                                              (write-char #\Space out)))
                                       (write-char character out)))))
              (progn
              (progn
                (when (and (nshell.domain.expansion:glob-pattern-p word)
                           (not (and (plusp (first span))
                                     (char= (char source (1- (first span))) #\$)
                                     (let* ((text (concatenate (quote string) "$" word))
                                            (reference (nshell.domain.expansion::%variable-reference-syntax-at text 0 (length text))))
                                       (and reference
                                            (nshell.domain.expansion::%variable-reference-indexed-p reference)
                                            (= (nshell.domain.expansion::%variable-reference-next-index reference) (length text))))))
                           (or potential-p (null (nshell.domain.expansion::%glob-matching-paths
                                      word (nshell.application:shell-context-filesystem context)))))
                  (push (migration-envelope-warning "W_NO_MATCH" source span
                                                    (prin1-to-string word)) warnings))
                (note-list-warning token nil)
                (when (and (plusp (length word)) (char= (char word 0) #\:)) (push (migration-envelope-warning "W_KEYWORD_ARGUMENT" source span
                                                  (prin1-to-string word)) warnings)))
              (progn
                (let ((escaped nil) (bars 0))
                  (let ((value (with-output-to-string (out)
                                 (loop for character across word
                                       do (cond (escaped (write-char character out) (setf escaped nil))
                                                ((char= character #\\) (setf escaped t))
                                                ((char= character #\|) (incf bars))
                                                (t (write-char character out)))))))
                    (when (and (>= bars 2) (evenp bars))
                      (push (migration-envelope-warning "W_MID_WORD_SPECIAL" source span
                                                        (prin1-to-string value)) warnings))))
                (when comma-p (push (migration-envelope-warning
                       (if (nshell.domain.expansion:brace-expansion-p word)
                           "W_BRACE_EXPANSION" "W_MID_WORD_SPECIAL")
                       source span rewrite)
                      warnings))))))))
        (nreverse warnings)))))

(defun reader-results-effects (context reader-results)
  "Return the ENVELOPE-EFFECTs of the commands READER-RESULTS run in CONTEXT,
and as a second value the classifier's result.  Both come from one walk of
the classifier with the resolver of CONTEXT, so the effects are those of the
commands it judges, substitutions and alias expansions included.  explain
and --json both report these effects."
  (multiple-value-bind (effects result)
      (nshell.feature.assistant:command-effects
       reader-results
       :resolve (nshell.application:assistant-command-resolver context))
    (values (knowledge-base-effects effects) result)))

(defun %explain-parse-error (text start end message started cwd
                             &optional (code "E_PARSE") fixes)
  ;; Without an AST the classifier gives its verdict on unparsable input.
  (error-envelope code
                  :message message
                  :fixes fixes
                  :span (source-span text start end)
                  :duration-ms (%elapsed-ms started)
                  :stdout (output-from-text "")
                  :stderr (output-from-text "")
                  :safety (classification-safety
                           (nshell.feature.assistant:classify-ast nil))
                  :state (make-envelope-state :cwd cwd)))

(defun %explain-reader-message (condition)
  "Return the reason in CONDITION without the place and the code, which the
envelope has in fields of their own."
  (let ((message (princ-to-string (nshell.domain.parsing:sexp-reader-error-cause condition)))
        (code (nshell.domain.error-codes:condition-error-code condition)))
    (if (eql 0 (search (format nil "~A: " code) message))
        (subseq message (+ 2 (length code)))
        message)))

(defun session-word-predicate (context)
  "Return a predicate that is true of the command names CONTEXT's session
defined as functions or aliases.  It loads no function file."
  (lambda (word)
    (or (nth-value 1 (nshell.application::peek-shell-function
                      (nshell.application::context-shell-function-registry context) word))
        (nth-value 1 (gethash word (nshell.application::shell-context-alias-table context)))
        (nth-value 1 (gethash word (nshell.application::shell-context-sexp-alias-table
                                    context))))))

(defun explain-input (context text &key cwd)
  "Return the explain envelope of TEXT in CONTEXT without running it: one
form per top-level form with its kind, the effects of the commands it runs,
and the verdict of the classifier Enter uses, which resolves names with
assistant-command-resolver and so loads no function file.  Input that cannot
be read, or that holds no form, is E_PARSE; input the reader rejects with its
own code, such as E_UNSUPPORTED_SYNTAX, keeps that code."
  (let ((started (get-internal-real-time))
        (cwd (or cwd (nshell.application:context-current-directory context))))
    (multiple-value-bind (name start end) (sh-only-construct text (session-word-predicate context))
      (when name
        (return-from explain-input
          (%explain-parse-error text start end (sh-construct-message name) started cwd
                                "E_UNSUPPORTED_SYNTAX" (list (sh-language-fix text))))))
    (handler-case
        (let ((reader-results
                (nshell.domain.parsing:read-submission
                 text
                 :reader-context
                 (nshell.domain.parsing:submission-reader-context text))))
          (if (null reader-results)
              (%explain-parse-error text 0 (length text) "nothing to explain"
                                    started cwd)
              (multiple-value-bind (effects verdict)
                  (reader-results-effects context reader-results)
                (explain-envelope
                 :forms (let ((resolve (nshell.application:assistant-command-resolver
                                        context)))
                          (mapcar (lambda (reader-result)
                                    (%explain-form context reader-result text resolve))
                                  reader-results))
                 :effects effects
                 :warnings (%explain-warnings context reader-results text)
                 :safety (classification-safety verdict)
                 :state (make-envelope-state :cwd cwd)
                 :duration-ms (%elapsed-ms started)))))
      (nshell.domain.parsing:sexp-reader-error (condition)
        (let ((span (nshell.domain.parsing:sexp-reader-error-source-span condition)))
          (%explain-parse-error text
                                (if (consp span) (first span) 0)
                                (if (consp span) (second span) (length text))
                                (%explain-reader-message condition)
                                started cwd
                                (nshell.domain.error-codes:condition-error-code
                                 condition)
                                (when (eq :bare-line
                                          (nshell.domain.parsing:submission-reader-context text))
                                  (list (sh-language-fix text)))))))))

(defun %user-rule-count ()
  (length (nshell.feature.kb:classify-rule-catalog
           nshell.feature.kb:*user-classify-rulebase*)))

(defun %method-envelope (value cwd)
  (result-envelope :duration-ms 0
                   :stdout (output-from-text "")
                   :stderr (output-from-text "")
                   :safety (make-envelope-safety :level :safe)
                   :state (make-envelope-state :cwd cwd)
                   :value value))

(defun initialize-envelope (&key (cwd (nshell.application:context-current-directory
                                       (make-machine-context)))
                                 session-id preapproved-p sh-path)
  "Return the initialize response (ux/U5) in the envelope's value.  SESSION-ID
names the session of a server that keeps one, PREAPPROVED-P says whether it
runs :confirm input without asking, and SH-PATH is the shell of lang \"sh\"."
  (%method-envelope
   (initialize-value :version (asdf:component-version (asdf:find-system "nshell"))
                     :methods *machine-methods*
                     :cwd cwd
                     :os (string-downcase (software-type))
                     :user-rules (%user-rule-count)
                     :session-id session-id
                     :preapproved-p preapproved-p
                     :sh-path sh-path)
   cwd))

(defun policy-envelope (&key (cwd (nshell.application:context-current-directory
                                   (make-machine-context))))
  "Return the policy response (ux/U7) in the envelope's value."
  (%method-envelope (policy-value :user-rules (%user-rule-count)) cwd))

(defun method-error-envelope (code message cwd)
  "Return the envelope of a method request that failed with CODE before
running anything."
  (error-envelope code
                  :message message
                  :duration-ms 0
                  :stdout (output-from-text "")
                  :stderr (output-from-text "")
                  :safety (make-envelope-safety :level :safe)
                  :state (make-envelope-state :cwd cwd)))

(defun read-output-envelope (&key id (seq 1) (stream "stdout") (offset 0)
                                  (limit +default-max-output-bytes+)
                                  (cwd (nshell.application:context-current-directory
                                        (make-machine-context)))
                                  (root (output-store-root)))
  "Return the read_output response (ux/U6): the text of the output stream STREAM
of run SEQ in session ID that the store under ROOT saved, from byte OFFSET and
at most LIMIT bytes, in the envelope's value.  A malformed request is
E_PROTOCOL; a store that refuses the file is E_PERMISSION."
  (cond
    ((not (and (integerp seq) (plusp seq)))
     (method-error-envelope "E_PROTOCOL" "seq must be a positive integer" cwd))
    ((not (member stream '("stdout" "stderr") :test #'equal))
     (method-error-envelope "E_PROTOCOL" "stream must be \"stdout\" or \"stderr\"" cwd))
    (t
     (handler-case
         (multiple-value-bind (text next-offset bytes)
             (read-saved-output id (format nil (if (equal stream "stdout")
                                                   "~D.txt"
                                                   "~D.stderr.txt")
                                           seq)
                                :offset offset :limit limit :root root)
           (%method-envelope
            (json-kit:make-json-object
             (list (cons "id" id)
                   (cons "seq" seq)
                   (cons "stream" stream)
                   (cons "offset" offset)
                   (cons "next_offset" next-offset)
                   (cons "bytes" bytes)
                   (cons "eof" (if (= next-offset bytes) t json-kit:+json-false+))
                   (cons "text" text)))
            cwd))
       (saved-output-error (condition)
         (method-error-envelope (ecase (saved-output-error-reason condition)
                               (:request "E_PROTOCOL")
                               (:store "E_PERMISSION"))
                             (saved-output-error-message condition)
                             cwd))))))

;;; complete, state, history, help and query.  Their value shapes are the
;;; smallest that carry what proposal/02 lists for them; the design does not
;;; fix them yet.

(defun complete-envelope (context input &key cursor (cwd (nshell.application:context-current-directory context)))
  "Return the completion candidates for INPUT up to CURSOR (its end by
default) in CONTEXT: value {\"candidates\": [{text, kind, description}]}, in
the order the line editor ranks them.  A CURSOR outside INPUT is E_PROTOCOL."
  (let ((cursor (or cursor (length input))))
    (if (not (and (integerp cursor) (<= 0 cursor (length input))))
        (method-error-envelope "E_PROTOCOL"
                               "cursor must be an integer from 0 to the input's length"
                               cwd)
        (let* ((environment (nshell.application:shell-context-environment context))
               (candidates
                 (nshell.domain.completion:complete
                  (nshell.application:shell-context-knowledge-base context)
                  (subseq input 0 cursor)
                  :path (nshell.domain.environment:env-get environment "PATH")
                  :filesystem (nshell.application:shell-context-filesystem context)
                  :alias-table (nshell.application:shell-context-alias-table context)
                  :function-table (nshell.application:shell-function-name-table
                                   (nshell.application:context-shell-function-registry context))
                  :variable-names (mapcar (lambda (binding)
                                            (cons (nshell.domain.environment:env-binding-name binding)
                                                  (nshell.domain.environment:env-binding-value binding)))
                                          (nshell.domain.environment:env-bindings environment))
                  :directory (nshell.infrastructure.acl:current-working-directory)
                  :home-directory (nshell.domain.environment:env-get environment "HOME"))))
          (%method-envelope
           (json-kit:make-json-object
            (list (cons "candidates"
                        (map 'vector
                             (lambda (candidate)
                               (let ((kind (nshell.domain.completion:candidate-kind candidate))
                                     (description
                                       (nshell.domain.completion:candidate-description candidate)))
                                 (json-kit:make-json-object
                                  (list (cons "text" (nshell.domain.completion:candidate-text candidate))
                                        (cons "kind" (if kind
                                                         (string-downcase (princ-to-string kind))
                                                         json-kit:+json-null+))
                                        (cons "description"
                                              (if (plusp (length description))
                                                  description
                                                  json-kit:+json-null+))))))
                             candidates))))
           cwd)))))

(defun state-envelope (&key cwd session-id seq last-status)
  "Return the state response: value {cwd, session: {id, seq}, last_status},
SEQ the number of runs so far and LAST-STATUS the last run's status or NIL.
The envelope's state carries LAST-STATUS too."
  (result-envelope :duration-ms 0
                   :stdout (output-from-text "")
                   :stderr (output-from-text "")
                   :safety (make-envelope-safety :level :safe)
                   :state (make-envelope-state :cwd cwd :last-status last-status)
                   :value (json-kit:make-json-object
                           (list (cons "cwd" cwd)
                                 (cons "session"
                                       (json-kit:make-json-object
                                        (list (cons "id" (or session-id json-kit:+json-null+))
                                              (cons "seq" (or seq 0)))))
                                 (cons "last_status" (or last-status json-kit:+json-null+))))))

(defun history-envelope (entries &key query limit cwd)
  "Return the history response for ENTRIES, a list of (SEQ INPUT STATUS)
newest first: value {\"entries\": [{seq, input, status}]}, keeping those
whose input contains QUERY and at most LIMIT of them.  A LIMIT that is not a
positive integer or a QUERY that is not a string is E_PROTOCOL."
  (cond
    ((not (or (null query) (stringp query)))
     (method-error-envelope "E_PROTOCOL" "query must be a string" cwd))
    ((not (or (null limit) (and (integerp limit) (plusp limit))))
     (method-error-envelope "E_PROTOCOL" "limit must be a positive integer" cwd))
    (t
     (let* ((matching (if query
                          (remove-if-not (lambda (entry) (search query (second entry)))
                                         entries)
                          entries))
            (kept (if limit (subseq matching 0 (min limit (length matching))) matching)))
       (%method-envelope
        (json-kit:make-json-object
         (list (cons "entries"
                     (map 'vector
                          (lambda (entry)
                            (destructuring-bind (seq input status) entry
                              (json-kit:make-json-object
                               (list (cons "seq" seq)
                                     (cons "input" input)
                                     (cons "status" status)))))
                          kept))))
        cwd)))))

(defun help-envelope (&key topic cwd)
  "Return the help response: value {topic, text}, the text help prints for
TOPIC, a builtin name, or the overview without one.  A TOPIC with no help, or
one that is not a string, is E_PROTOCOL."
  (if (not (or (null topic) (stringp topic)))
      (method-error-envelope "E_PROTOCOL" "topic must be a string" cwd)
      (multiple-value-bind (text status)
          (nshell.application::%builtin-help nil (and topic (list topic)))
        (if (eql status 0)
            (%method-envelope
             (json-kit:make-json-object
              (list (cons "topic" (or topic json-kit:+json-null+))
                    (cons "text" text)))
             cwd)
            (method-error-envelope "E_PROTOCOL" (string-right-trim '(#\Newline) text) cwd)))))

(defun %query-json-value (value)
  (cond ((null value) json-kit:+json-null+)
        ((or (stringp value) (realp value)) value)
        (t (string-downcase (princ-to-string value)))))

(defun %query-json-record (record)
  (json-kit:make-json-object
   (loop for (key value) on record by #'cddr
         collect (cons (string-downcase (symbol-name key))
                       (%query-json-value value)))))

(defun query-envelope (context query &key limit (cwd (nshell.application:context-current-directory context)))
  "Answer the S-expression string QUERY, one (?- GOAL ...) form, on CONTEXT:
value is the list of records, one object per distinct solution in proof order.
LIMIT caps the number of records.  Text that cannot be read is E_PARSE, a form
that is not an acceptable query or a LIMIT that is not a positive integer is
E_PROTOCOL, and a query over its inference or time budget is E_QUERY_LIMIT
with no partial answer."
  (flet ((fail (code message) (method-error-envelope code message cwd)))
    (cond
      ((not (stringp query)) (fail "E_PROTOCOL" "query must be a string"))
      ((not (or (null limit) (and (integerp limit) (plusp limit))))
       (fail "E_PROTOCOL" "limit must be a positive integer"))
      (t
       (handler-case
           (let ((results (nshell.domain.parsing:read-submission query :reader-context :sexp)))
             (cond
               ((null results) (fail "E_PARSE" "query holds no form"))
               ((rest results) (fail "E_PROTOCOL" "query must be one (?- ...) form"))
               (t
                (let ((form (nshell.domain.parsing:reader-result-form (first results))))
                  (if (not (nshell.feature.kb:logic-query-form-p form))
                      (fail "E_PROTOCOL" "query must be a (?- GOAL ...) form")
                      (%method-envelope
                       (map 'vector #'%query-json-record
                            (nshell.application:run-shell-query context (rest form)
                                                                :limit limit))
                       cwd))))))
         (nshell.domain.parsing:sexp-reader-error (condition)
           (fail (nshell.domain.error-codes:condition-error-code condition)
                 (princ-to-string condition)))
         (nshell.feature.kb:logic-query-error (condition)
           (fail "E_PROTOCOL" (nshell.feature.kb:logic-query-error-message condition)))
         (nshell.application:query-limit-exceeded (condition)
           (fail (nshell.domain.error-codes:condition-error-code condition)
                 (princ-to-string condition))))))))
