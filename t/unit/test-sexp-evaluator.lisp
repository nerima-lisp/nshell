(in-package #:nshell/test)

(progn
  (defvar *sexp-evaluator-test-calls* nil)
  (defvar *sexp-evaluator-test-failure-policy-calls* 0)
  (defvar *sexp-evaluator-test-path-names* nil)
  (defvar *sexp-evaluator-test-peek-calls* 0)
  (defvar *sexp-evaluator-test-lookup-calls* 0)
  (defvar *sexp-evaluator-test-use-real-command-form->ast-p* nil)
  (defvar *sexp-evaluator-test-real-command-form->ast*
    (symbol-function 'nshell.domain.parsing:command-form->ast))

  (defun %make-sexp-evaluator-test-reader-result (source &optional supplied-form)
    (let* ((*package* (find-package "NSHELL.USER"))
           (form (or supplied-form (read-from-string source)))
           (span-map (make-hash-table :test #'eq))
           (span (list 0 (length source))))
      (when (consp form)
        (setf (gethash form span-map) span))
      (nshell.domain.parsing:make-reader-result
       :form form :source source :source-span span
       :form-span-map span-map :source-path nil :source-map nil
       :symbol-origins (make-hash-table :test #'eq))))

  (defun %sexp-evaluator-test-argument (form)
    (typecase form
      (string form)
      (symbol (symbol-name form))
      (number (princ-to-string form))
      (t (princ-to-string form))))

  (defun %sexp-evaluator-test-command-form->ast
    (source form form-span-map head-classifier &key symbol-origins)
  (declare (ignorable symbol-origins))
  (if *sexp-evaluator-test-use-real-command-form->ast-p*
      (funcall *sexp-evaluator-test-real-command-form->ast*
               source form form-span-map head-classifier
               :symbol-origins symbol-origins)
      (let* ((name (symbol-name (first form)))
             (classification (funcall head-classifier name))
             (arguments
               (mapcar (lambda (argument)
                         (nshell.domain.parsing:make-command-arg
                          (%sexp-evaluator-test-argument argument)))
                       (rest form))))
        (unless (eq classification :command-island)
          (error "Test command adapter received host form ~S" name))
        (nshell.domain.parsing:make-command-node
         name arguments (gethash form form-span-map)))))

  (progn (defun %sexp-evaluator-test-key (name escaped-p) (if escaped-p (list :escaped name) (string-upcase name))) (defun %evaluate-sexp-evaluator-test-source (context source) (nshell.application:evaluate-reader-result-in-context context (%make-sexp-evaluator-test-reader-result source)))))
(progn
  (defvar *sexp-evaluator-test-calls* nil)
  (defvar *sexp-evaluator-test-failure-policy-calls* 0)
  (defvar *sexp-evaluator-test-path-names* nil)
  (defvar *sexp-evaluator-test-peek-calls* 0)
  (defvar *sexp-evaluator-test-lookup-calls* 0)
  (defun %call-with-sexp-evaluator-test-boundaries (context thunk)
    (let* ((registry (make-hash-table :test #'equal))
           (builtins (make-hash-table :test #'equal))
           (*sexp-evaluator-test-calls* nil)
           (*sexp-evaluator-test-failure-policy-calls* 0)
           (*sexp-evaluator-test-path-names* nil)
           (*sexp-evaluator-test-peek-calls* 0)
           (*sexp-evaluator-test-lookup-calls* 0))
      (progn
        (dolist (entry '(("echo" :argv) ("test" :argv) ("fail" :argv)
                         ("set" :argv) ("value" :value)))
          (setf (gethash (first entry) builtins)
                (nshell.application:make-builtin-binding
                 (lambda (&rest arguments)
                   (declare (ignore arguments))
                   0)
                 (second entry))))
        (multiple-value-bind (alias-binding alias-found-p)
            (nshell.application:lookup-builtin-binding "alias")
          (when alias-found-p
            (setf (gethash "alias" builtins) alias-binding))))
      (with-temporary-functions
          (('nshell.application:context-shell-function-registry
            (lambda (ignored-context)
              (declare (ignore ignored-context))
              registry))
           ('nshell.application:active-shell-function-scope
            (lambda () nil))
           ('nshell.application:peek-shell-function
            (lambda (ignored-registry name &key scope escaped-p)
              (declare (ignore ignored-registry scope))
              (incf *sexp-evaluator-test-peek-calls*)
              (gethash (%sexp-evaluator-test-key name escaped-p) registry)))
           ('nshell.application:lookup-shell-function
            (lambda (ignored-registry name &key scope escaped-p)
              (declare (ignore ignored-registry scope))
              (incf *sexp-evaluator-test-lookup-calls*)
              (gethash (%sexp-evaluator-test-key name escaped-p) registry)))
           ('nshell.application:register-shell-function
            (lambda (ignored-registry name binding &key escaped-p)
              (declare (ignore ignored-registry))
              (setf (gethash (%sexp-evaluator-test-key name escaped-p) registry)
                    binding)))
           ('nshell.application:lookup-builtin-binding
            (lambda (name)
              (gethash (string-downcase name) builtins)))
           ('nshell.application::%resolve-command-path-candidates
            (lambda (ignored-context name)
              (declare (ignore ignored-context))
              (when (member name *sexp-evaluator-test-path-names*
                            :test #'string-equal)
                (list :candidate))))
           ('nshell.domain.parsing:command-form->ast
            #'%sexp-evaluator-test-command-form->ast)
           ('nshell.application:execute-reader-ast-in-context
            (lambda (execution-context ast stage-evaluator)
              (let* ((stage (funcall stage-evaluator execution-context ast))
                     (node
                       (nshell.application:evaluated-command-stage-command-node
                        stage))
                     (name
                       (nshell.domain.parsing:command-node-command node))
                     (position nshell.application::*command-stage-call-position*)
                     (test-position nshell.application:*command-test-position-p*)
                     (arguments
                       (nshell.application:evaluated-command-stage-arguments
                        stage))
                     (status (cond ((string-equal name "test") 1)
                                   ((string-equal name "fail") 7)
                                   (t 0)))
                     (result
                       (if (eq
                            (nshell.application:evaluated-command-stage-dispatch-kind
                             stage)
                            :shell-function)
                           (funcall
                            (nshell.application:shell-function-binding-callable
                             (nshell.application:evaluated-command-stage-binding
                              stage))
                            execution-context arguments position)
                           (format nil "~(~a~) output~%" name)))
                     (pipeline
                       (nshell.application:make-pipeline-execution-result
                        status (list status) (list nil))))
                (setf *sexp-evaluator-test-calls*
                      (append *sexp-evaluator-test-calls*
                              (list (list stage position test-position))))
                (values result status pipeline))))
           ('nshell.application:call-with-command-failure-policy
            (lambda (context ast evaluator-thunk)
              (declare (ignore context))
              (incf *sexp-evaluator-test-failure-policy-calls*)
              (multiple-value-bind (value status pipeline)
                  (funcall evaluator-thunk)
                (if (and (not (zerop status))
                         (not nshell.application:*command-test-position-p*)
                         (not nshell.application:*interactive-top-level-p*))
                    (error 'nshell.application:command-failed
                           :command
                           (if (nshell.domain.parsing:command-node-p ast)
                               (nshell.domain.parsing:command-node-command ast)
                               "test-command")
                           :status status
                           :stage-statuses (list status)
                           :signal nil)
                    (values value status pipeline))))))
        (funcall thunk)))))
(defun gen-evaluator-word-list (&key (min-length 0) (max-length 3))
  (%pbt-list-of (pbt-weave-generator (gen-shell-word :max-length 8))
                :min-length min-length :max-length max-length
                :name :evaluator-word-list))

(defun %evaluator-variable-name-safe-p (name)
  (not (member (string-upcase name) '("NIL" "T" "PI") :test #'string=)))

(defun %evaluator-shell-word-safe-p (word)
  (and (not (every (lambda (character) (char= character #\.)) word))
       (handler-case
           (let ((*read-eval* nil))
             (symbolp (read-from-string word)))
         (error () nil))))

(defun gen-evaluator-variable-name (&key (max-length 8))
  "A shell variable name that is not NIL, T or PI."
  (let ((base (pbt-weave-generator
               (gen-shell-variable-name :max-length max-length))))
    (make-pbt-generator
     (lambda (rng)
       (loop for name = (funcall (cl-weave::property-generator-produce base) rng)
             when (%evaluator-variable-name-safe-p name) return name))
     :shrink (lambda (name)
               (remove-if-not
                #'%evaluator-variable-name-safe-p
                (funcall (cl-weave::property-generator-shrink base) name)))
     :name :evaluator-variable-name)))

(defun gen-evaluator-shell-word (&key (max-length 8))
  "A shell word that reads as a symbol and is not all dots."
  (let ((base (pbt-weave-generator (gen-shell-word :max-length max-length))))
    (make-pbt-generator
     (lambda (rng)
       (loop for word = (funcall (cl-weave::property-generator-produce base) rng)
             when (%evaluator-shell-word-safe-p word) return word))
     :shrink (lambda (word)
               (remove-if-not
                #'%evaluator-shell-word-safe-p
                (funcall (cl-weave::property-generator-shrink base) word)))
     :name :evaluator-shell-word)))

(defparameter *sexp-evaluator-test-host-templates*
  (list (lambda (a b) (format nil "(+ ~d ~d)" a b))
        (lambda (a b) (format nil "(- ~d ~d)" a b))
        (lambda (a b) (format nil "(* ~d ~d)" a b))
        (lambda (a b) (format nil "(if (> ~d ~d) ~d ~d)" a b a b))
        (lambda (a b) (format nil "(when (> ~d ~d) (+ ~d ~d))" a b a b))
        (lambda (a b) (format nil "(unless (> ~d ~d) (- ~d ~d))" a b a b))
        (lambda (a b) (format nil "(and (> ~d ~d) (+ ~d ~d))" a b a b))
        (lambda (a b) (format nil "(or (< ~d ~d) (- ~d ~d))" a b a b))
        (lambda (a b) (format nil "(not (< ~d ~d))" a b))
        (lambda (a b) (format nil "(let ((x ~d) (y ~d)) (+ x y))" a b))
        (lambda (a b) (format nil "(let* ((x ~d) (y (+ x ~d))) (- y x))" a b))
        (lambda (a b) (format nil "(let ((x ~d)) (setq x (+ x ~d)) x)" a b))
        (lambda (a b) (format nil "(cond ((> ~d ~d) ~d) (t ~d))" a b a b))
        (lambda (a b)
          (format nil "(case (mod ~d 3) ((0) ~d) ((1) ~d) (otherwise (+ ~d ~d)))"
                  a a b a b))
        (lambda (a b) (format nil "(progn (+ ~d 1) (* ~d 2))" a b))
        (lambda (a b)
          (format nil "(handler-case (if (> ~d ~d) ~d (error \"x\")) (simple-error () ~d))"
                  a b a b))
        (lambda (a b)
          (format nil "(handler-case (values ~d ~d) (:no-error (left right) (+ left right)))"
                  a b)))
  "Fixed host forms with two generated integer leaves.  The reference model is
CL EVAL in NSHELL.USER.")

(defun %sexp-evaluator-test-host-model-p (index left right)
  (let* ((source
           (funcall (nth index *sexp-evaluator-test-host-templates*)
                    left right))
         (context (make-test-shell-context))
         (reader-result (%make-sexp-evaluator-test-reader-result source)))
    (%call-with-sexp-evaluator-test-boundaries
     context
     (lambda ()
       (multiple-value-bind (value status)
           (nshell.application:evaluate-reader-result-in-context
            context reader-result)
         (and (= 0 status)
              (eql value
                   (let ((*package* (find-package "NSHELL.USER")))
                     (eval (nshell.domain.parsing:reader-result-form
                            reader-result))))))))))

(defun %sexp-evaluator-test-positions-hold-p (operand)
  (let ((context (make-test-shell-context)))
    (%call-with-sexp-evaluator-test-boundaries
     context
     (lambda ()
       (setf *sexp-evaluator-test-calls* nil
             *sexp-evaluator-test-failure-policy-calls* 0)
       (multiple-value-bind (value status)
           (%evaluate-sexp-evaluator-test-source
            context
            (format nil "(if (test ~d) (echo failed) (echo passed))"
                    operand))
         (and (string= (format nil "echo output~%") value)
              (= 0 status)
              (= 2 *sexp-evaluator-test-failure-policy-calls*)
              (eq t (third (first *sexp-evaluator-test-calls*)))
              (eq :stream (second (first *sexp-evaluator-test-calls*)))
              (null (third (second *sexp-evaluator-test-calls*)))
              (progn
                (setf *sexp-evaluator-test-calls* nil)
                (multiple-value-bind (host-value host-status)
                    (%evaluate-sexp-evaluator-test-source
                     context
                     (format nil "(if (> ~d -1000) \"host\" \"other\")"
                             operand))
                  (and (string= "host" host-value)
                       (= 0 host-status)
                       (null *sexp-evaluator-test-calls*))))))))))

(defun %sexp-evaluator-test-command-value-holds-p (literal splice-words)
  (let* ((context (make-test-shell-context))
         (counter (intern "L02-EVALUATOR-COUNTER" (find-package "NSHELL.USER")))
         (literal-arg
           (nshell.domain.parsing:make-command-arg
            literal nil nil nil '(1 2) t t))
         (value-form
           (nshell.domain.parsing:make-command-value-form
            :value `(cl:setq ,counter (cl:+ ,counter 1)) '(3 8)))
         (splice-form
           (nshell.domain.parsing:make-command-value-form
            :splice (cons 'cl:list splice-words) '(9 14)))
         (quoted-form
           (nshell.domain.parsing:make-command-value-form
            :quoted '(cl:list "raw") '(15 20)))
         (redirect-arg
           (nshell.domain.parsing:make-command-arg
            "output.txt" nil nil nil '(21 31) t t))
         (redirect
           (nshell.domain.parsing:make-ast-redirect-entry
            :output-file 1 redirect-arg '(21 31) 2))
         (node
           (nshell.domain.parsing:make-command-node
            "echo" (list literal-arg) '(0 32) nil nil (list redirect) nil
            (list literal-arg value-form splice-form quoted-form)))
         (source-form `(cl:let ((,counter 0)) ,node ,counter))
         (reader-result
           (%make-sexp-evaluator-test-reader-result
            "(let ((counter 0)) (echo))" source-form)))
    (%call-with-sexp-evaluator-test-boundaries
     context
     (lambda ()
       (multiple-value-bind (value status)
           (nshell.application:evaluate-reader-result-in-context
            context reader-result)
         (let* ((stage (first (first *sexp-evaluator-test-calls*)))
                (arguments
                  (nshell.application:evaluated-command-stage-arguments
                   stage))
                (redirect-values
                  (nshell.application:evaluated-command-stage-redirect-target-values
                   stage)))
           (and (= 1 value)
                (= 0 status)
                (= (+ 3 (length splice-words)) (length arguments))
                (equal (append (list literal 1) splice-words
                               (list '(cl:list "raw")))
                       (mapcar
                        #'nshell.domain.parsing:evaluated-command-arg-value
                        arguments))
                (nshell.domain.parsing:evaluated-command-arg-glob-p
                 (first arguments))
                (nshell.domain.parsing:evaluated-command-arg-expand-p
                 (first arguments))
                (null (nshell.domain.parsing:evaluated-command-arg-expand-p
                       (second arguments)))
                (= 1 (length redirect-values))
                (= 2 (caar redirect-values))
                (string= "output.txt"
                         (nshell.domain.parsing:evaluated-command-arg-value
                          (cdar redirect-values))))))))))

(defun %sexp-evaluator-test-define-function-holds-p (variable argument)
  (let* ((context (make-test-shell-context))
         (function-name
           (intern "L02-EVALUATOR-GREET" (find-package "NSHELL.USER")))
         (variable-symbol (intern (string-upcase variable)
                                  (find-package "NSHELL.USER")))
         (argument-form
           (nshell.domain.parsing:make-command-value-form
            :value variable-symbol '(25 30)))
         (body-command
           (nshell.domain.parsing:make-command-node
            "echo" nil '(20 31) nil nil nil nil (list argument-form)))
         (defun-form
           (list 'cl:defun function-name (list variable-symbol) body-command))
         (def-reader
           (%make-sexp-evaluator-test-reader-result
            "(DEFUN L02-EVALUATOR-GREET (NAME) (ECHO $NAME))" defun-form))
         (call-reader
           (%make-sexp-evaluator-test-reader-result
            "(L02-EVALUATOR-GREET \"hello\")"
            (list function-name argument))))
    (unwind-protect
         (%call-with-sexp-evaluator-test-boundaries
          context
          (lambda ()
            (nshell.application:evaluate-reader-result-in-context
             context def-reader)
            (multiple-value-bind (value status)
                (nshell.application:evaluate-reader-result-in-context
                 context call-reader)
              (let* ((stage (first (first *sexp-evaluator-test-calls*)))
                     (arguments
                       (nshell.application:evaluated-command-stage-arguments
                        stage)))
                (and (string= (format nil "echo output~%") value)
                     (= 0 status)
                     (string= argument
                              (nshell.domain.parsing:evaluated-command-arg-value
                               (first arguments))))))))
      (when (fboundp function-name) (fmakunbound function-name)))))

(defun %sexp-evaluator-test-define-shell-function-holds-p
    (variable argument)
  (let* ((context (make-test-shell-context))
         (function-name
           (intern "L02-SHELL-GREET" (find-package "NSHELL.USER")))
         (variable-symbol (intern (string-upcase variable)
                                  (find-package "NSHELL.USER")))
         (argument-form
           (nshell.domain.parsing:make-command-value-form
            :value variable-symbol '(25 30)))
         (body-command
           (nshell.domain.parsing:make-command-node
            "echo" nil '(20 31) nil nil nil nil (list argument-form)))
         (definition
           (list 'nshell.user::define-shell-function function-name
                 (list variable-symbol) body-command))
         (reader-result
           (%make-sexp-evaluator-test-reader-result
            "(DEFINE-SHELL-FUNCTION L02-SHELL-GREET (NAME) (ECHO $NAME))"
            definition))
         (call-reader
           (%make-sexp-evaluator-test-reader-result
            "(L02-SHELL-GREET \"hello\")"
            (list function-name argument))))
    (%call-with-sexp-evaluator-test-boundaries
     context
     (lambda ()
       (nshell.application:evaluate-reader-result-in-context
        context reader-result)
       (multiple-value-bind (value status)
           (nshell.application:evaluate-reader-result-in-context
            context call-reader)
         (let* ((calls *sexp-evaluator-test-calls*)
                (body-stage (first (first calls)))
                (function-stage (first (second calls))))
           (and (string= (format nil "echo output~%") value)
                (= 0 status)
                (string= argument
                         (nshell.domain.parsing:evaluated-command-arg-value
                          (first
                           (nshell.application:evaluated-command-stage-arguments
                            body-stage))))
                (eq :shell-function
                    (nshell.application:evaluated-command-stage-dispatch-kind
                     function-stage)))))))))

(describe "sexp-evaluator-classification"
  ;; Retained: the fixed head spellings and the peek/lookup counts are the
  ;; documented classification precedence.
  (it "classifies-heads-without-autoloading-and-keeps-command-precedence"
    (let ((context (make-test-shell-context)))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (setf *sexp-evaluator-test-path-names* '("find"))
         (expect :host-form :to-equal
                 (nshell.application:classify-sexp-head context "if"))
         (expect :host-form :to-equal
                 (nshell.application:classify-sexp-head context "CL:IF"))
         (expect :command-island :to-equal
                 (nshell.application:classify-sexp-head context "echo"))
         (expect :command-island :to-equal
                 (nshell.application:classify-sexp-head context "^echo"))
         (expect :command-island :to-equal
                 (nshell.application:classify-sexp-head context "find"))
         (expect 0 :to-equal *sexp-evaluator-test-lookup-calls*)
         (expect 2 :to-equal *sexp-evaluator-test-peek-calls*)))))
  (it "generated-unknown-heads-classify-as-command-islands"
    (let ((context (make-test-shell-context)))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (setf *sexp-evaluator-test-path-names* nil)
         (check-property (:trials 60)
             ((word (gen-shell-word :max-length 6)))
           (let* ((name (format nil "zz~a" word))
                  (upper (string-upcase name)))
             (and (eq :command-island
                      (nshell.application:classify-sexp-head context name))
                  (eq :command-island
                      (nshell.application:classify-sexp-head context upper)))))))))
  (it "generated-cl-heads-classify-as-host-forms"
    (let ((context (make-test-shell-context)))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (check-property (:trials 40)
             ((index (gen-in-range 0 4)))
           (eq :host-form
               (nshell.application:classify-sexp-head
                context (nth index '("if" "when" "let" "list" "car")))))))))
  (it "generated-alias-names-override-cl-function-heads"
    (let ((context (make-test-shell-context)))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (check-property (:trials 40)
             ((index (gen-in-range 0 4)))
           (let ((name (nth index '("list" "car" "concatenate" "format" "sort"))))
             (setf (gethash name
                            (nshell.application:shell-context-alias-table context))
                   "echo")
             (eq :command-island
                 (nshell.application:classify-sexp-head context name))))))))
  ;; Retained: fixed alias spellings and the inherited host-form precedence.
  (it "classifies aliases before builtins-path-and-inherited-host-forms"
    (let ((context (make-test-shell-context)))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (setf *sexp-evaluator-test-path-names* '("find"))
         (setf (gethash "echo" (nshell.application:shell-context-alias-table context))
               "find")
         (setf (gethash "find" (nshell.application:shell-context-alias-table context))
               "echo")
         (setf (gethash "gethash" (nshell.application:shell-context-alias-table context))
               "echo")
         (expect :command-island :to-equal
                 (nshell.application:classify-sexp-head context "echo"))
         (expect :command-island :to-equal
                 (nshell.application:classify-sexp-head context "find"))
         (expect :command-island :to-equal
                 (nshell.application:classify-sexp-head context "gethash"))
         (expect 0 :to-equal *sexp-evaluator-test-peek-calls*)))))
  ;; Retained: typed alias definition through the reader and expansion without
  ;; reparsing are fixed reader/alias integration paths.
  (it "registers-typed-aliases-and-expands-without-reparsing"
      (let* ((context (make-test-shell-context))
             (definition-reader
              (first
               (nshell.domain.parsing:read-submission
                "alias echo 'test typed'" :reader-context :bare-line)))
             (definition-node
              (nshell.domain.parsing:reader-result-form definition-reader))
             (template
              (nshell.domain.parsing::command-node-alias-template
               definition-node))
             (value-form
              (nshell.domain.parsing:make-command-value-form
               :value 23 '(5 7)))
             (invocation-node
              (nshell.domain.parsing:make-command-node
               "echo" nil '(0 4) nil nil nil nil (list value-form)))
             (invocation-reader
              (%make-sexp-evaluator-test-reader-result "echo 23")))
        (expect t :to-equal (nshell.domain.parsing:command-node-p template))
        (expect "test" :to-equal
                (nshell.domain.parsing:command-node-command template))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (with-temporary-functions
            (('nshell.application:expand-command-alias-node
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (error "Legacy alias expansion was called.")))
             ('nshell.domain.parsing:read-submission
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (error "Runtime read-submission was called.")))
             ('nshell.domain.parsing::%sexp-reader-read-bare-line
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (error "Runtime bare-line parsing was called.")))
             ('nshell.domain.parsing::%sexp-reader-bare-tokenize
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (error "Runtime bare-line tokenization was called."))))
            (multiple-value-bind (definition-kind definition-binding)
                (nshell.application::%resolve-command-stage-binding
                 context definition-node)
              (expect :builtin :to-equal definition-kind)
              (expect t :to-equal (nshell.application:builtin-binding-p
                                   definition-binding)))
            (let* ((nshell.application::*command-stage-reader-result*
                    definition-reader)
                   (definition-stage
                    (nshell.application:evaluate-command-stage-in-context
                     context definition-node)))
              (expect t :to-equal (nshell.application:evaluated-command-stage-p
                                   definition-stage))
              (when (nshell.application:evaluated-command-stage-p
                     definition-stage)
                (nshell.application:dispatch-builtin
                 context
                 (nshell.application:evaluated-command-stage-binding
                  definition-stage)
                 (nshell.application:evaluated-command-stage-arguments
                  definition-stage))))
            (let ((stored-template
                   (gethash
                    "echo"
                    (nshell.application::shell-context-sexp-alias-table context))))
              (expect t :to-equal
                      (nshell.domain.parsing:command-node-p stored-template)))
            (let* ((nshell.application::*command-stage-reader-result*
                    invocation-reader)
                   (expanded-stage
                    (nshell.application:evaluate-command-stage-in-context
                     context invocation-node)))
              (expect t :to-equal (nshell.application:evaluated-command-stage-p
                                   expanded-stage))
              (when (nshell.application:evaluated-command-stage-p expanded-stage)
                (expect :builtin :to-equal
                        (nshell.application:evaluated-command-stage-dispatch-kind
                         expanded-stage))
                (expect "test" :to-equal
                        (nshell.domain.parsing:command-node-command
                         (nshell.application:evaluated-command-stage-command-node
                          expanded-stage)))
                (expect '("typed" 23) :to-equal
                        (mapcar
                         #'nshell.domain.parsing:evaluated-command-arg-value
                         (nshell.application:evaluated-command-stage-arguments
                          expanded-stage)))
                (expect t :to-equal
                        (eq
                         value-form
                         (car
                          (last
                           (nshell.domain.parsing:command-node-argument-forms
                            (nshell.application:evaluated-command-stage-command-node
                             expanded-stage))))))))))))))
(describe "sexp-evaluator-special-forms"
  ;; Regression example: the fixed special-form table and its command-island
  ;; case are retained.
  (it "applies-value-and-body-position-rules"
    (let ((context (make-test-shell-context)))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (dolist
             (case
              '(("(let ((value 3)) (let ((value 10) (parallel value)) (+ value parallel)))"
                 13)
                ("(let ((value 3)) (let* ((value 10) (sequential value)) (+ value sequential)))"
                 20)
                ("(let ((value 1)) (setq value (+ value 4)) value)" 5)
                ("(let ((value 3)) (list (let ((value 10)) (setq value 12) value) value))" (12 3))
                ("(if (> 3 2) 6 7)" 6)
                ("(when t 8)" 8)
                ("(unless nil 9)" 9)
                ("(and t 10)" 10)
                ("(or nil 11)" 11)
                ("(not nil)" t)
                ("(cond ((= 1 2) 12) (t 13))" 13)
                ("(case 2 ((1) 14) ((2) 15) (otherwise 16))" 15)
                ("(handler-case (error \"expected\") (simple-error () 17))"
                 17)
                ("(handler-case (values 2 3) (:no-error (left right) (+ left right)))"
                 5)
                ("(handler-case (fail) (nshell.application:command-failed () 18))" 18 7)))
           (multiple-value-bind (value status)
               (%evaluate-sexp-evaluator-test-source context (first case))
             (expect (second case) :to-equal value)
             (expect (or (third case) 0) :to-equal status)))))))
  (it "generated-host-forms-evaluate-like-cl-eval"
    (check-property (:trials 80)
        ((index (gen-in-range
                 0 (1- (length *sexp-evaluator-test-host-templates*))))
         (left (gen-in-range -20 20))
         (right (gen-in-range -20 20)))
      (%sexp-evaluator-test-host-model-p index left right)))
  ;; Retained: package-qualified condition resolution is a fixed reader rule.
  (it "resolves-unqualified-command-failed-in-user-package"
    (let ((context (make-test-shell-context)))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (multiple-value-bind (value status)
             (%evaluate-sexp-evaluator-test-source
              context "(handler-case (fail) (command-failed () 18))")
           (expect 18 :to-equal value)
           (expect 7 :to-equal status))))))
  ;; Retained: the lowercase spelling through the production reader is a
  ;; fixed reader-to-evaluator integration example.
  (it "resolves-lowercase-command-failed-through-production-reader"
      (let* ((context (make-test-shell-context))
             (reader-result
              (first
               (nshell.domain.parsing:read-submission
                "(handler-case (fail) (command-failed () 18))"
                :reader-context :sexp))))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (multiple-value-bind (value status)
               (nshell.application:evaluate-reader-result-in-context
                context reader-result)
             (expect 18 :to-equal value)
             (expect 7 :to-equal status)))))))
(describe "sexp-evaluator-positions"
  (it "propagates-test-and-value-positions-for-generated-operands"
    (expect (%sexp-evaluator-test-positions-hold-p 3) :to-be-truthy)
    (check-property (:trials 60)
        ((operand (gen-in-range -50 50)))
      (%sexp-evaluator-test-positions-hold-p operand))))
(describe "sexp-evaluator-repetition"
  (it "runs-each-generated-dotimes-body-in-stream-position"
    (check-property (:trials 40)
        ((count (gen-in-range 0 5)))
      (let ((context (make-test-shell-context)))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (setf *sexp-evaluator-test-calls* nil)
           (multiple-value-bind (value status)
               (%evaluate-sexp-evaluator-test-source
                context
                (format nil "(dotimes (index ~d) (echo marker))" count))
             (and (null value)
                  (= 0 status)
                  (= count (length *sexp-evaluator-test-calls*))
                  (every (lambda (call) (eq :stream (second call)))
                         *sexp-evaluator-test-calls*))))))))
  (it "runs-each-generated-dolist-body-in-stream-position"
    (check-property (:trials 40)
        ((words (gen-evaluator-word-list :min-length 0 :max-length 3)))
      (let* ((context (make-test-shell-context))
             (source
               (format nil
                       "(dolist (item (quote (~{\"~a\"~^ ~})) (list item)) (echo ,item))"
                       words))
             (reader-result
               (first
                (nshell.domain.parsing:read-submission
                 source :reader-context :sexp))))
        (let ((*sexp-evaluator-test-use-real-command-form->ast-p* t))
          (%call-with-sexp-evaluator-test-boundaries
           context
           (lambda ()
             (multiple-value-bind (value status)
                 (nshell.application:evaluate-reader-result-in-context
                  context reader-result)
               (and (equal '(nil) value)
                    (= 0 status)
                    (= (length words)
                       (length *sexp-evaluator-test-calls*))
                    (every (lambda (call) (eq :stream (second call)))
                           *sexp-evaluator-test-calls*)
                    (equal (mapcar #'list words)
                           (mapcar
                            (lambda (call)
                              (mapcar
                               #'nshell.domain.parsing:evaluated-command-arg-value
                               (nshell.application:evaluated-command-stage-arguments
                                (first call))))
                            *sexp-evaluator-test-calls*)))))))))))
(describe "sexp-evaluator-command-values"
  (it "evaluates-value-and-splice-operands-once-for-generated-words"
    (expect (%sexp-evaluator-test-command-value-holds-p
             "literal" '("one" "two"))
            :to-be-truthy)
    (check-property (:trials 40)
        ((literal (gen-shell-word :max-length 8))
         (splice-words (gen-evaluator-word-list
                        :min-length 1 :max-length 2)))
      (%sexp-evaluator-test-command-value-holds-p literal splice-words)))
  ;; Retained: the dotted list is a fixed malformed splice value.
  (it "rejects-dotted-command-splice-values"
    (let* ((context (make-test-shell-context))
           (splice-form
             (nshell.domain.parsing:make-command-value-form
              :splice
              (quote
               (cl:cons (cl:car (cl:quote (one)))
                        (cl:car (cl:quote (tail)))))
              (quote (1 2))))
           (reader-result
             (%make-sexp-evaluator-test-reader-result "()")))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (expect
          (lambda ()
            (nshell.application::%evaluate-command-value-form
             context splice-form reader-result nil))
          :to-throw (quote nshell.application:sexp-evaluation-syntax-error))
         (expect nil :to-equal *sexp-evaluator-test-calls*))))))
(describe "sexp-evaluator-set"
  (it "routes-generated-set-commands-through-the-builtin-boundary"
    (check-property (:trials 40)
        ((name (gen-shell-word :max-length 8))
         (value (gen-shell-word :max-length 8)))
      (let ((context (make-test-shell-context)))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (setf *sexp-evaluator-test-calls* nil)
           (%evaluate-sexp-evaluator-test-source
            context (format nil "(set ~s ~s)" name value))
           (let* ((stage (first (first *sexp-evaluator-test-calls*)))
                  (node
                    (nshell.application:evaluated-command-stage-command-node
                     stage)))
             (and (eq :builtin
                      (nshell.application:evaluated-command-stage-dispatch-kind
                       stage))
                  (string= "set"
                           (string-downcase
                            (nshell.domain.parsing:command-node-command
                             node)))))))))))
(describe "sexp-evaluator-value-position"
  (it "passes-value-position-for-generated-commands"
    (check-property (:trials 40)
        ((word (gen-evaluator-shell-word :max-length 8)))
      (let ((context (make-test-shell-context)))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (setf *sexp-evaluator-test-calls* nil)
           (multiple-value-bind (value status)
               (%evaluate-sexp-evaluator-test-source
                context (format nil "(identity (echo ~a))" word))
             (and (string= (format nil "echo output~%") value)
                  (= 0 status)
                  (eq :value
                      (second (first *sexp-evaluator-test-calls*))))))))))
  ;; Retained: rejecting a value builtin in stream position is a fixed
  ;; call-position boundary.
  (it "rejects-value-builtins-in-stream-position"
    (let ((context (make-test-shell-context)))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (expect
          (lambda ()
            (let ((nshell.application::*command-stage-call-position* :stream))
              (nshell.application:evaluate-command-stage-in-context
               context
               (nshell.domain.parsing:make-command-node "value" nil '(0 7)))))
          :to-throw 'nshell.application:command-execution-plan-error))))))
(describe "sexp-evaluator-defun"
  (it "calls-defined-functions-with-generated-lexical-arguments"
    (expect (%sexp-evaluator-test-define-function-holds-p
             "name" "hello")
            :to-be-truthy)
    (check-property (:trials 40)
        ((variable (gen-evaluator-variable-name :max-length 8))
         (argument (gen-evaluator-shell-word :max-length 8)))
      (%sexp-evaluator-test-define-function-holds-p variable argument)))
  ;; Retained: escaped versus positional argv and cycle detection through a
  ;; case-distinct originless symbol are fixed reader/defun boundaries.
  (it "keeps-escaped-argv-distinct-from-positional-argv"
    (let* ((context (make-test-shell-context))
           (function-name
             (intern "L02-EVALUATOR-ESCAPED-ARGV"
                     (find-package "NSHELL.USER"))))
      (unwind-protect
           (progn
             (%evaluate-sexp-evaluator-test-source
              context
              "(defun L02-EVALUATOR-ESCAPED-ARGV (|argv| other)
                   (symbol-value
                    'nshell.domain.expansion:*positional-args*))")
             (multiple-value-bind (value status)
                 (%evaluate-sexp-evaluator-test-source
                  context
                  "(L02-EVALUATOR-ESCAPED-ARGV
                    '(\"first\" \"second\") \"other\")")
               (expect '(("first" "second") "other") :to-equal value)
               (expect 0 :to-equal status)))
        (when (fboundp function-name) (fmakunbound function-name)))))
  (it "does-not-classify-case-distinct-originless-shell-function-symbol"
    (let* ((context (make-test-shell-context))
           (operator
             (intern "define-shell-function"
                     (find-package "NSHELL.USER")))
           (function-name
             (intern "L02-ORIGINLESS-SHELL-FUNCTION"
                     (find-package "NSHELL.USER")))
           (reader-result
             (%make-sexp-evaluator-test-reader-result
              "(|define-shell-function| L02-ORIGINLESS-SHELL-FUNCTION () 42)"
              (list operator function-name nil 42))))
      (expect nil
              :to-equal
              (eq operator
                  (quote nshell.user::define-shell-function)))
      (expect
       (lambda ()
         (nshell.application:evaluate-reader-result-in-context
          context reader-result))
       :to-throw (quote undefined-function))))
  ;; Retained: nested definitions and invalid lambda lists are fixed defun
  ;; shape errors.
  (it "allows-nested-definitions-and-rejects-invalid-lambda-lists"
    (let* ((context (make-test-shell-context))
           (nested-name
             (intern "L02-EVALUATOR-NESTED" (find-package "NSHELL.USER")))
           (invalid-name
             (intern "L02-EVALUATOR-INVALID" (find-package "NSHELL.USER"))))
      (unwind-protect
           (multiple-value-bind (value status)
               (%evaluate-sexp-evaluator-test-source
                context
                "(progn (when t (defun L02-EVALUATOR-NESTED (value) (+ value 1))) (L02-EVALUATOR-NESTED 41))")
             (expect 42 :to-equal value)
             (expect 0 :to-equal status)
             (expect
              (lambda ()
                (%evaluate-sexp-evaluator-test-source
                 context
                 "(defun L02-EVALUATOR-INVALID (required &optional optional &optional repeated) required)"))
              :to-throw 'error)
             (expect
              (lambda ()
                (%evaluate-sexp-evaluator-test-source
                 context "(L02-EVALUATOR-NESTED)"))
              :to-throw 'program-error))
        (when (fboundp nested-name) (fmakunbound nested-name))
        (when (fboundp invalid-name) (fmakunbound invalid-name))))))
(describe "sexp-evaluator-shell-function"
  (it "registers-and-calls-generated-shell-functions"
    (expect (%sexp-evaluator-test-define-shell-function-holds-p
             "name" "hello")
            :to-be-truthy)
    (check-property (:trials 40)
        ((variable (gen-evaluator-variable-name :max-length 8))
         (argument (gen-evaluator-shell-word :max-length 8)))
      (%sexp-evaluator-test-define-shell-function-holds-p variable argument)))
  ;; Retained: mixed-case folding and the escaped/package-qualified rejection
  ;; are fixed spelling boundaries of shell-function dispatch.
  (it "dispatches-mixed-case-unescaped-shell-function-head"
    (let* ((context (make-test-shell-context))
           (definition
             (first
              (nshell.domain.parsing:read-submission
               "(dEfInE-sHeLl-FuNcTiOn L02-MIXED-CASE-SHELL-FUNCTION () (ECHO MARKER))"
               :reader-context :sexp)))
           (call
             (first
              (nshell.domain.parsing:read-submission
               "(L02-MIXED-CASE-SHELL-FUNCTION)"
               :reader-context :sexp))))
      (let ((*sexp-evaluator-test-use-real-command-form->ast-p* t))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (nshell.application:evaluate-reader-result-in-context
            context definition)
           (multiple-value-bind (value status)
               (nshell.application:evaluate-reader-result-in-context
                context call)
             (expect (format nil "echo output~%") :to-equal value)
             (expect 0 :to-equal status)
             (expect 2 :to-equal
                     (length *sexp-evaluator-test-calls*))
             (expect :shell-function :to-equal
                     (nshell.application:evaluated-command-stage-dispatch-kind
                      (first (second *sexp-evaluator-test-calls*))))))))))
  (it "does-not-dispatch-escaped-or-package-qualified-shell-function-heads"
    (let* ((context (make-test-shell-context))
           (escaped-name "L02-ESCAPED-SHELL-FUNCTION")
           (qualified-name "L02-QUALIFIED-SHELL-FUNCTION")
           (escaped-definition
             (first
              (nshell.domain.parsing:read-submission
               "(|DEFINE-SHELL-FUNCTION| L02-ESCAPED-SHELL-FUNCTION () (ECHO MARKER))"
               :reader-context :sexp)))
           (qualified-definition
             (first
              (nshell.domain.parsing:read-submission
               "(NSHELL.USER::DEFINE-SHELL-FUNCTION L02-QUALIFIED-SHELL-FUNCTION () (ECHO MARKER))"
               :reader-context :sexp))))
      (%call-with-sexp-evaluator-test-boundaries
       context
       (lambda ()
         (expect
          (lambda ()
            (nshell.application:evaluate-reader-result-in-context
             context escaped-definition))
          :to-throw (quote undefined-function))
         (expect
          (lambda ()
            (nshell.application:evaluate-reader-result-in-context
             context qualified-definition))
          :to-throw (quote undefined-function))
         (expect nil :to-equal
                 (nshell.application:peek-shell-function
                  (nshell.application:context-shell-function-registry context)
                  escaped-name))
         (expect nil :to-equal
                 (nshell.application:peek-shell-function
                  (nshell.application:context-shell-function-registry context)
                  qualified-name)))))))
(describe "sexp-evaluator-macros"
  (it "expands-generated-user-macro-calls-into-two-command-stages"
    (let* ((context (make-test-shell-context))
           (macro-name
             (intern "L02-EVALUATOR-TWICE" (find-package "NSHELL.USER")))
           (definition
             (let ((*package* (find-package "NSHELL.USER")))
               (read-from-string
                "(DEFMACRO L02-EVALUATOR-TWICE (FORM) `(PROGN ,FORM ,FORM))")))
           (definition-result
             (%make-sexp-evaluator-test-reader-result
              "(DEFMACRO L02-EVALUATOR-TWICE (FORM) `(PROGN ,FORM ,FORM))"
              definition)))
      (unwind-protect
           (%call-with-sexp-evaluator-test-boundaries
            context
            (lambda ()
              (nshell.application:evaluate-reader-result-in-context
               context definition-result)
              (check-property (:trials 40)
                  ((marker (gen-evaluator-shell-word :max-length 8)))
                (setf *sexp-evaluator-test-calls* nil
                      *sexp-evaluator-test-failure-policy-calls* 0)
                (multiple-value-bind (value status)
                    (%evaluate-sexp-evaluator-test-source
                     context
                     (format nil "(L02-EVALUATOR-TWICE (ECHO ~a))" marker))
                  (and (string= (format nil "echo output~%") value)
                       (= 0 status)
                       (= 2 (length *sexp-evaluator-test-calls*))
                       (= 2 *sexp-evaluator-test-failure-policy-calls*))))))
        (when (macro-function macro-name) (fmakunbound macro-name)))))
  ;; Retained: reader-macro expansion, the fixed 128-level expansion limit and
  ;; the error source spans are fixed expansion boundaries.
  (it "expands a macro read by the S-expression reader"
  (let* ((context (make-test-shell-context))
         (macro-name
           (intern "L07-READER-MACRO-TWICE" (find-package "NSHELL.USER")))
         (definition-result
           (first
            (nshell.domain.parsing:read-submission
             "(defmacro L07-READER-MACRO-TWICE (form &rest forms) `(progn ,form ,@forms))"
             :reader-context :sexp)))
         (call-result
           (first
            (nshell.domain.parsing:read-submission
             "(L07-READER-MACRO-TWICE (echo first) (echo second))"
             :reader-context :sexp))))
    (unwind-protect
         (%call-with-sexp-evaluator-test-boundaries
          context
          (lambda ()
            (nshell.application:evaluate-reader-result-in-context
             context definition-result)
            (multiple-value-bind (value status)
                (nshell.application:evaluate-reader-result-in-context
                 context call-result)
              (expect (format nil "echo output~%") :to-equal value)
              (expect 0 :to-equal status)
              (expect 2 :to-equal (length *sexp-evaluator-test-calls*)))))
      (when (macro-function macro-name) (fmakunbound macro-name)))))
  (it "limits-nested-expansion-without-limiting-independent-calls"
    (let* ((context (make-test-shell-context))
           (recursive-name
             (intern "L02-EVALUATOR-RECURSIVE" (find-package "NSHELL.USER")))
           (constant-name
             (intern "L02-EVALUATOR-CONSTANT" (find-package "NSHELL.USER")))
           (recursive-expansion-count 0)
           (expanded-source
             (format nil "(progn~{ (~a)~})"
                     (make-list 129 :initial-element
                                "L02-EVALUATOR-CONSTANT"))))
      (unwind-protect
           (progn
             (setf (macro-function recursive-name)
                   (lambda (form environment)
                     (declare (ignore environment))
                     (incf recursive-expansion-count)
                     form))
             (setf (macro-function constant-name)
                   (lambda (form environment)
                     (declare (ignore form environment))
                     1))
             (%call-with-sexp-evaluator-test-boundaries
              context
              (lambda ()
                (expect
                 (lambda ()
                   (%evaluate-sexp-evaluator-test-source
                    context "(L02-EVALUATOR-RECURSIVE)"))
                 :to-throw 'nshell.application:command-macro-syntax-error)
                (expect 128 :to-equal recursive-expansion-count)
                (multiple-value-bind (value status)
                    (%evaluate-sexp-evaluator-test-source
                     context expanded-source)
                  (expect 1 :to-equal value)
                  (expect 0 :to-equal status)))))
        (when (macro-function recursive-name) (fmakunbound recursive-name))
        (when (macro-function constant-name) (fmakunbound constant-name)))))
  (it "reports-macro-expansion-errors-at-call-site-and-keeps-runtime-errors-distinct"
  (let* ((context (make-test-shell-context))
         (source-path "k08-macro-expansion-error.nsh")
         (source
           (format nil
                   "(defmacro l02-k08-bad-form () (error ~S))~%(l02-k08-bad-form)"
                   "K08_EXPANSION_ERROR"))
         (runtime-source-path "k08-macro-runtime-error.nsh")
         (runtime-source
           (format nil
                   "(defmacro l02-k08-runtime-bad-form () '(error ~S))~%(l02-k08-runtime-bad-form)"
                   "K08_RUNTIME_EVAL_ERROR"))
         (reader-results
           (nshell.domain.parsing:read-submission
            source :reader-context :sexp :source-path source-path))
         (runtime-reader-results
           (nshell.domain.parsing:read-submission
            runtime-source :reader-context :sexp
            :source-path runtime-source-path))
         (macro-name
           (intern "L02-K08-BAD-FORM" (find-package "NSHELL.USER")))
         (runtime-macro-name
           (intern "L02-K08-RUNTIME-BAD-FORM" (find-package "NSHELL.USER")))
         (call-span
           (let* ((call "(l02-k08-bad-form)")
                  (start (search call source)))
             (list start (+ start (length call)))))
         (expansion-condition nil)
         (runtime-condition nil))
    (unwind-protect
         (%call-with-sexp-evaluator-test-boundaries
          context
          (lambda ()
            (nshell.application:evaluate-reader-result-in-context
             context (first reader-results))
            (setf expansion-condition
                  (handler-case
                      (progn
                        (nshell.application:evaluate-reader-result-in-context
                         context (second reader-results))
                        nil)
                    (error (condition) condition)))
            (nshell.application:evaluate-reader-result-in-context
             context (first runtime-reader-results))
            (setf runtime-condition
                  (handler-case
                      (progn
                        (nshell.application:evaluate-reader-result-in-context
                         context (second runtime-reader-results))
                        nil)
                    (error (condition) condition)))
            (expect t :to-equal
                    (typep expansion-condition
                           'nshell.application:command-macro-syntax-error))
            (expect call-span :to-equal
                    (and (typep expansion-condition
                                'nshell.application:command-macro-syntax-error)
                         (nshell.application:command-macro-syntax-error-source-span
                          expansion-condition)))
            (expect source-path :to-equal
                    (and (typep expansion-condition
                                'nshell.application:command-macro-syntax-error)
                         (nshell.application:command-macro-syntax-error-source-path
                          expansion-condition)))
            (expect t :to-equal
                    (and (typep expansion-condition
                                'nshell.application:command-macro-syntax-error)
                         (typep
                          (nshell.application:command-macro-syntax-error-cause
                           expansion-condition)
                          'simple-error)))
            (expect "K08_EXPANSION_ERROR" :to-equal
                    (and (typep expansion-condition
                                'nshell.application:command-macro-syntax-error)
                         (let ((cause
                                 (nshell.application:command-macro-syntax-error-cause
                                  expansion-condition)))
                           (and (typep cause 'simple-error)
                                (simple-condition-format-control cause)))))
            (expect t :to-equal (typep runtime-condition 'simple-error))
            (expect nil :to-equal
                    (typep runtime-condition
                           'nshell.application:command-macro-syntax-error))
            (expect "K08_RUNTIME_EVAL_ERROR" :to-equal
                    (and (typep runtime-condition 'simple-error)
                         (simple-condition-format-control runtime-condition)))))
      (when (macro-function macro-name) (fmakunbound macro-name))
      (when (macro-function runtime-macro-name)
        (fmakunbound runtime-macro-name))))))

(describe "sexp-evaluator-reader-integration"
  ;; Retained: the fixed host/progn and command sources exercise the real
  ;; reader-to-AST adapter, not a generated value law.
  (it "reads-host-and-command-forms-through-the-real-ast-adapter"
    (let ((context (make-test-shell-context)))
      (let ((*sexp-evaluator-test-use-real-command-form->ast-p* t))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (let* ((host-source "(progn (echo first) (echo last))")
                  (host-reader-result
                    (first
                     (nshell.domain.parsing:read-submission
                      host-source :reader-context :sexp))))
             (multiple-value-bind (value status)
                 (nshell.application:evaluate-reader-result-in-context
                  context host-reader-result)
               (let* ((first-call (first *sexp-evaluator-test-calls*))
                      (first-stage (first first-call))
                      (first-node
                        (nshell.application:evaluated-command-stage-command-node
                         first-stage))
                      (first-arguments
                        (nshell.application:evaluated-command-stage-arguments
                         first-stage)))
                 (expect (format nil "echo output~%") :to-equal value)
                 (expect 0 :to-equal status)
                 (expect 2 :to-equal
                         (length *sexp-evaluator-test-calls*))
                 (expect '(:stream :value)
                         :to-equal
                         (mapcar #'second *sexp-evaluator-test-calls*))
                 (expect "echo" :to-equal
                         (nshell.domain.parsing:command-node-command
                          first-node))
                 (expect '("first")
                         :to-equal
                         (mapcar
                          #'nshell.domain.parsing:evaluated-command-arg-value
                          first-arguments))))
             (setf *sexp-evaluator-test-calls* nil)
             (let* ((command-source "(echo direct)")
                    (command-reader-result
                      (first
                       (nshell.domain.parsing:read-submission
                        command-source :reader-context :sexp))))
               (multiple-value-bind (value status)
                   (nshell.application:evaluate-reader-result-in-context
                    context command-reader-result)
                 (expect (format nil "echo output~%") :to-equal value)
                 (expect 0 :to-equal status)
                 (expect :stream :to-equal
                         (second (first *sexp-evaluator-test-calls*)))
                 (expect '("direct")
                         :to-equal
                         (mapcar
                          #'nshell.domain.parsing:evaluated-command-arg-value
                          (nshell.application:evaluated-command-stage-arguments
                           (first
                            (first *sexp-evaluator-test-calls*)))))))))))))
  ;; Retained: opaque #S reader markers and their source spans are fixed
  ;; reader boundaries.
  (it "rejects-opaque-reader-markers-before-host-evaluation"
    (let* ((context (make-test-shell-context))
           (host-source
             "(progn (echo before) (if t (echo reached) (echo #S(vendor :value 1))))")
           (marker-start (search "#S" host-source))
           (marker-span
             (list marker-start
                   (+ marker-start (length "#S(vendor :value 1)"))))
           (host-reader-result
             (first
              (nshell.domain.parsing:read-submission
               host-source :reader-context :sexp))))
      (let ((*sexp-evaluator-test-use-real-command-form->ast-p* t))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (let ((condition
                   (handler-case
                       (progn
                         (nshell.application:evaluate-reader-result-in-context
                          context host-reader-result)
                         nil)
                     (nshell.application:sexp-evaluation-syntax-error
                       (condition)
                       condition))))
             (expect condition :to-be-truthy)
             (expect marker-span
                     :to-equal
                     (nshell.application:sexp-evaluation-syntax-error-source-span
                      condition))
             (expect nil
                     :to-equal
                     (nshell.application:sexp-evaluation-syntax-error-source-path
                      condition))
             (expect nil :to-equal *sexp-evaluator-test-calls*)
             (expect 0 :to-equal
                     *sexp-evaluator-test-failure-policy-calls*))
           (let* ((quoted-source "(quote #S(vendor :value 1))")
                  (quoted-reader-result
                    (first
                     (nshell.domain.parsing:read-submission
                      quoted-source :reader-context :sexp))))
             (expect
              (lambda ()
                (nshell.application:evaluate-reader-result-in-context
                 context quoted-reader-result))
              :to-throw 'nshell.application:sexp-evaluation-syntax-error)
             (expect nil :to-equal *sexp-evaluator-test-calls*))
           (let* ((command-source "(echo #S(vendor :value 1))")
                  (command-reader-result
                    (first
                     (nshell.domain.parsing:read-submission
                      command-source :reader-context :sexp))))
             (multiple-value-bind (value status)
                 (nshell.application:evaluate-reader-result-in-context
                  context command-reader-result)
               (let* ((call (first *sexp-evaluator-test-calls*))
                      (stage (first call))
                      (arguments
                        (nshell.application:evaluated-command-stage-arguments
                         stage)))
                 (expect (format nil "echo output~%") :to-equal value)
                 (expect 0 :to-equal status)
                 (expect :stream :to-equal (second call))
                 (expect '("#S(vendor :value 1)")
                         :to-equal
                         (mapcar
                          #'nshell.domain.parsing:evaluated-command-arg-value
                          arguments)))))))))))

(describe "sexp-evaluator-opaque-command-values"
  ;; Retained: an opaque #S marker inside a command value expression and its
  ;; policy count are fixed reader boundaries.
  (it "rejects-opaque-markers-entering-a-command-value-expression"
    (let* ((context (make-test-shell-context))
           (source "(echo ,#S(vendor :value 1))")
           (reader-result
             (first
              (nshell.domain.parsing:read-submission
               source :reader-context :sexp))))
      (let ((*sexp-evaluator-test-use-real-command-form->ast-p* t))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (expect
            (lambda ()
              (nshell.application:evaluate-reader-result-in-context
               context reader-result))
            :to-throw 'nshell.application:sexp-evaluation-syntax-error)
           (expect nil :to-equal *sexp-evaluator-test-calls*)
           (expect 1 :to-equal
                   *sexp-evaluator-test-failure-policy-calls*))))))
  ;; Retained: a quoted opaque #S command value is a fixed reader boundary.
  (it "rejects-opaque-markers-in-quoted-command-values"
    (let* ((context (make-test-shell-context))
           (source "(echo '#S(vendor :value 1))")
           (reader-result
             (first
              (nshell.domain.parsing:read-submission
               source :reader-context :sexp))))
      (let ((*sexp-evaluator-test-use-real-command-form->ast-p* t))
        (%call-with-sexp-evaluator-test-boundaries
         context
         (lambda ()
           (expect
            (lambda ()
              (nshell.application:evaluate-reader-result-in-context
               context reader-result))
            :to-throw 'nshell.application:sexp-evaluation-syntax-error)
           (expect nil :to-equal *sexp-evaluator-test-calls*)
           (expect 1 :to-equal
                   *sexp-evaluator-test-failure-policy-calls*))))))
  ;; Retained: the fixed false/true/printf sequences are the documented
  ;; command-failure-policy item boundaries.
  (it "applies-command-failure-policy-at-sequence-item-boundaries"
      (let* ((context (make-test-shell-context :running t))
             (builtins (make-hash-table :test #'equal))
             (executed nil)
             (policy-count 0)
             (policy-kinds nil)
             (pipeline-visible nil)
             (real-policy
              (symbol-function
               'nshell.application:call-with-command-failure-policy)))
        (dolist (name '("false" "true" "echo" "printf"))
          (setf (gethash name builtins)
                (nshell.application:make-builtin-binding
                 (lambda (&rest arguments)
                   (declare (ignore arguments))
                   0)
                 :argv)))
        (with-temporary-functions
         (('nshell.application:lookup-builtin-binding
           (lambda (name)
             (gethash (string-downcase name) builtins)))
          ('nshell.application:call-with-command-failure-policy
           (lambda (context ast thunk)
             (incf policy-count)
             (push (cond
                    ((nshell.domain.parsing:command-node-p ast) :command)
                    ((nshell.domain.parsing:pipeline-node-p ast) :pipeline)
                    (t :other))
                   policy-kinds)
             (funcall real-policy context ast thunk)))
          ('nshell.application::%reader-execute-foreground-in-context
           (lambda (execution-context ast stage-evaluator)
             (let* ((commands
                     (if (nshell.domain.parsing:pipeline-node-p ast)
                         (nshell.domain.parsing:pipeline-node-commands ast)
                       (list ast)))
                    (stages
                     (mapcar
                      (lambda (command)
                        (funcall stage-evaluator execution-context command))
                      commands))
                    (statuses
                     (mapcar
                      (lambda (stage)
                        (let* ((node
                                (nshell.application:evaluated-command-stage-command-node
                                 stage))
                               (name
                                (nshell.domain.parsing:command-node-command node))
                               (arguments
                                (nshell.application:evaluated-command-stage-arguments
                                 stage)))
                          (push
                           (list
                            name
                            (mapcar
                             #'nshell.domain.parsing:evaluated-command-arg-value
                             arguments))
                           executed)
                          (when (string-equal name "printf")
                            (let ((environment
                                   (nshell.application:shell-context-environment
                                    execution-context)))
                              (setf pipeline-visible
                                    (list
                                     (nshell.domain.environment:env-get
                                      environment "status")
                                     (nshell.domain.environment:env-get-values
                                      environment "pipestatus")))))
                          (cond
                           ((string-equal name "false") 1)
                           ((string-equal name "fail") 7)
                           (t 0))))
                      stages))
                    (status (car (last statuses)))
                    (pipeline-result
                     (nshell.application:make-pipeline-execution-result
                      status statuses (make-list (length statuses) :initial-element nil))))
               (when (nshell.domain.parsing:pipeline-node-p ast)
                 (nshell.application::%record-pipeline-statuses
                  execution-context statuses))
               (values nil status pipeline-result)))))
         (flet ((evaluate-sequence (source)
                                   (let ((reader-result
                                          (first
                                           (nshell.domain.parsing:read-submission
                                            source :reader-context :auto))))
                                     (progn
                                       (expect t :to-equal
                                               (nshell.domain.parsing:sequence-node-p
                                                (nshell.domain.parsing:reader-result-form reader-result)))
                                       (let ((nshell.application:*interactive-top-level-p* t))
                                         (nshell.application:evaluate-reader-result-in-context
                                          context reader-result))))))
           (multiple-value-bind (ignored-value status)
               (evaluate-sequence "false && echo skipped; echo continued")
             (declare (ignore ignored-value))
             (expect 0 :to-equal status)
             (expect '(("false" nil) ("echo" ("continued")))
                     :to-equal (nreverse executed))
             (expect 2 :to-equal policy-count)
             (expect '(:command :command) :to-equal (nreverse policy-kinds)))
           (setf executed nil
                 policy-count 0
                 policy-kinds nil
                 pipeline-visible nil)
           (multiple-value-bind (ignored-value status)
               (evaluate-sequence
                "false | true; printf \"<%s,%s,%s>\\n\" $status $pipestatus")
             (declare (ignore ignored-value))
             (expect 0 :to-equal status)
             (expect '(("false" nil) ("true" nil) ("printf" ("<%s,%s,%s>\\n" "0" "1 0")))
                     :to-equal (nreverse executed))
             (expect 2 :to-equal policy-count)
             (expect '(:pipeline :command) :to-equal (nreverse policy-kinds))
             (expect '("0" ("1" "0")) :to-equal pipeline-visible))))))
  ;; Retained: the fixed $variable and comma-splice reader island is a
  ;; reader-integration example.
  (it "evaluates-reader-command-island-with-variable-and-comma-splice"
      (let* ((context (make-test-shell-context))
             (source "(echo $o02_value ,(+ 2 3))")
             (reader-result
              (first
               (nshell.domain.parsing:read-submission
                source :reader-context :sexp))))
        (setf (nshell.application:shell-context-environment context)
              (nshell.domain.environment:env-set
               (nshell.application:shell-context-environment context)
               "o02_value" "preserved" nil))
        (let ((*sexp-evaluator-test-use-real-command-form->ast-p* t))
          (%call-with-sexp-evaluator-test-boundaries
           context
           (lambda ()
             (multiple-value-bind (value status)
                 (nshell.application:evaluate-reader-result-in-context
                  context reader-result)
               (let* ((call (first *sexp-evaluator-test-calls*))
                      (stage (first call))
                      (arguments
                       (nshell.application:evaluated-command-stage-arguments
                        stage)))
                 (expect (format nil "echo output~%") :to-equal value)
                 (expect 0 :to-equal status)
                 (expect '("preserved" 5)
                         :to-equal
                         (mapcar
                          #'nshell.domain.parsing:evaluated-command-arg-value
                          arguments))
                 (expect :stream :to-equal (second call))))))))))

(describe "sexp-evaluator-package-qualified-head"
  ;; Retained: the fixed package-qualified call inside a materialized host
  ;; form is a reader-integration example.
  (it "evaluates-qualified-call-inside-materialized-host-form"
    (let* ((package (make-package "NSHELL.TEST.O15.QUALIFIED-HEAD"))
           (function (intern "GREETING" package))
           (context (make-test-shell-context)))
      (export function package)
      (setf (symbol-function function)
            (lambda () "O15_QUALIFIED_HEAD_OK"))
      (unwind-protect
           (let* ((source
                   "(cl:format cl:nil \"~A\" (concatenate (cl:quote cl:string) (nshell.test.o15.qualified-head:greeting) (string #\\Space)))")
                  (reader-result
                   (first
                    (nshell.domain.parsing:read-submission
                     source :reader-context :sexp))))
             (multiple-value-bind (value status)
                 (nshell.application:evaluate-reader-result-in-context
                  context reader-result)
               (expect "O15_QUALIFIED_HEAD_OK " :to-equal value)
               (expect 0 :to-equal status)))
        (fmakunbound function)
        (delete-package package)))))
