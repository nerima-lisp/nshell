(in-package #:nshell/test)
(defvar *stubbed-command-builtin-arguments* nil)

(defun %make-test-builtins-filesystem (&key (files '("/bin/echo" "/bin/sh" "/tmp/file.txt")))
  (make-test-filesystem
   :executable-p (lambda (path) (and (member path files :test #'string=) t))))

(defun make-test-builtins-context (&key
                                     (path "/bin:/usr/bin")
                                     (filesystem (%make-test-builtins-filesystem))
                                     (running t))
  (make-test-shell-context
   :environment (nshell.domain.environment:env-set
                 (nshell.domain.environment:make-default-environment)
                 "PATH" path t)
   :filesystem filesystem
   :running running))

(defmacro with-test-external-runner (function &body body)
  `(with-temporary-function
       ('nshell.infrastructure.acl:run-external ,function)
     ,@body))

(defmacro with-test-external-capture-runner (function &body body)
  `(with-temporary-function
       ('nshell.infrastructure.acl:run-external-capture ,function)
     ,@body))

(defmacro with-builtins-context ((context) &body body)
  `(let ((,context (make-test-builtins-context)))
     ,@body))

(defmacro with-builtins-context-environment ((context context-form &rest bindings) &body body)
  (let ((env (gensym "ENV")))
    `(let ((,context ,context-form))
       (let ((,env (nshell.application:shell-context-environment ,context)))
         ,@(mapcar (lambda (binding)
                     (destructuring-bind (name value &optional (exported-p nil exported-p-supplied-p))
                         binding
                       (declare (ignore exported-p-supplied-p))
                       `(setf ,env
                              (nshell.domain.environment:env-set
                               ,env ,name ,value ,exported-p))))
                   bindings)
         (setf (nshell.application:shell-context-environment ,context) ,env))
       ,@body)))

(defun call-builtin (context name args)
  (funcall (nshell.application:lookup-builtin name) context args))

(defun register-source-line-function (registry name body-lines)
  "Register the shell function NAME in REGISTRY.  A call runs BODY-LINES as
source, so a test can mock what a function stage runs."
  (nshell.application:register-shell-function
   registry name
   (nshell.application:make-shell-function-binding
    (lambda (context arguments position)
      (declare (ignore arguments position))
      (multiple-value-bind (output status)
          (nshell.application:source-lines-to-stream context body-lines)
        (when output
          (write-string output))
        (values nil status)))
    nil name nil nil
    (format nil "(defun ~a ()~{ (~a)~})" name body-lines))))

(defun define-test-shell-function (context name &rest body-lines)
  "Define the shell function NAME in CONTEXT with BODY-LINES and no source file."
  (register-source-line-function
   (nshell.application:context-shell-function-registry context) name body-lines))

(defun find-test-shell-function (context name)
  (nshell.application:peek-shell-function
   (nshell.application:context-shell-function-registry context) name))

(defun %define-scope-test-functions (context &rest sources)
  "Define functions in CONTEXT by evaluating each S-expression in SOURCES."
  (dolist (source sources)
    (dolist (reader-result
             (nshell.domain.parsing:read-submission source :reader-context :sexp))
      (nshell.application:evaluate-reader-result-in-context context reader-result))))

(defun %call-scope-test-function (context name)
  "Call the function NAME by name and return its output and status."
  (let ((status nil))
    (values (with-output-to-string (*standard-output*)
              (setf status
                    (nth-value 1 (nshell.application::%execute-command-by-name-in-context
                                  context name nil))))
            status)))

(defun call-string-builtin (context args)
  (call-builtin context "string" args))

(defun call-source-file (context path)
  (call-builtin context "source" (list (namestring path))))

(defmacro with-called-source ((output code context lines) &body body)
  (let ((source (gensym "SOURCE")))
    `(with-test-source-file (,source)
       (write-test-lines ,source ,lines)
       (multiple-value-bind (,output ,code)
           (call-source-file ,context ,source)
         ,@body))))

(defun %builtin-output-contains-all-p (output needles)
  (every (lambda (needle)
           (search needle output))
         needles))

(defun %builtin-call-assertions (actual-output actual-code &key code output output-null
                                                        output-empty contains)
  (append
   (when (not (null code))
     `((expect ,code :to-equal ,actual-code)))
   (when output
     `((expect ,output :to-equal ,actual-output)))
   (when output-null
     `((expect ,actual-output :to-be-null)))
   (when output-empty
     `((expect "" :to-equal ,actual-output)))
   (when contains
     `((expect (%builtin-output-contains-all-p ,actual-output ,contains) :to-be-truthy)))
   `((values ,actual-output ,actual-code))))

(defmacro %with-builtin-call-values ((output code) call-form &body body)
  `(multiple-value-bind (,output ,code) ,call-form
     ,@body))

(defmacro assert-builtin-call ((context name args) &key code output output-null
                                           output-empty contains)
  (let ((actual-output (gensym "OUTPUT-"))
        (actual-code (gensym "CODE-")))
    `(%with-builtin-call-values (,actual-output ,actual-code)
         (call-builtin ,context ,name ,args)
       ,@(%builtin-call-assertions actual-output actual-code
                                   :code code
                                   :output output
                                   :output-null output-null
                                   :output-empty output-empty
                                   :contains contains))))

(defmacro assert-builtin-property ((context &key (trials '*pbt-default-trials*)) bindings &body body)
  `(let ((,context (make-test-builtins-context)))
     (check-property (:trials ,trials)
         ,bindings
       ,@body)))

(defmacro assert-string-builtin-property ((context &key (trials '*pbt-default-trials*)) bindings &body body)
  `(assert-builtin-property (,context :trials ,trials) ,bindings ,@body))

(defmacro with-builtins-source ((output code context lines) &body body)
  `(let ((,context (make-test-builtins-context)))
     (with-called-source (,output ,code ,context ,lines)
       ,@body)))

(defmacro with-builtins-source-ok ((output code context lines) expected-output &body extra-assertions)
  "Like WITH-BUILTINS-SOURCE but automatically asserts exit-code=0 and string output equality."
  `(with-builtins-source (,output ,code ,context ,lines)
     (expect 0 :to-equal ,code)
     (expect ,expected-output :to-equal ,output)
     ,@extra-assertions))

(defmacro with-stubbed-command-executor ((&rest cases) &body body)
  "Stub %execute-command-by-name-in-context with a CASES dispatch table.
Each case is (command-string &body side-effects-and-return), where the last
form should return (values output exit-code).  Example:
  (with-stubbed-command-executor
      ((\"errcmd\" (write-line \"err\" *error-output*) (values \"out~%\" 7)))
    body)"
  (let ((ctx  (gensym "CTX-"))
        (cmd  (gensym "CMD-"))
        (args (gensym "ARGS-")))
    `(with-temporary-function
         ('nshell.application::%execute-command-by-name-in-context
          (lambda (,ctx ,cmd ,args)
            (declare (ignore ,ctx ,args))
            (cond ,@(mapcar (lambda (c)
                              (destructuring-bind (command-str &body c-body) c
                                `((string= ,cmd ,command-str) ,@c-body)))
                            cases))))
       ,@body)))
(defmacro with-stubbed-command-builtin ((&rest cases) &body body)
  "Register internal command test doubles in an isolated builtin registry."
  (let ((context (gensym "CONTEXT-"))
        (arguments (gensym "ARGUMENTS-")))
    `(let ((nshell.application::*builtin-binding-registry*
            (let ((registry (make-hash-table :test #'equal)))
              (maphash (lambda (name binding)
                         (setf (gethash name registry) binding))
                       nshell.application::*builtin-binding-registry*)
              registry)))
       ,@(mapcar (lambda (case)
                   (destructuring-bind (command &body handler-body) case
                     `(nshell.application:register-builtin
                       ,command
                       (nshell.application:make-builtin-binding
                        (lambda (,context ,arguments)
                          (declare (ignore ,context))
                          (setf *stubbed-command-builtin-arguments* ,arguments)
                          ,@handler-body)
                        :argv))))
                 cases)
       ,@body)))

(defmacro with-builtins-source-tree ((context root source &key (prefix "nshell-test-source")) &body body)
  `(let ((,context (make-test-builtins-context)))
     (with-test-source-tree (,root ,source :prefix ,prefix)
       ,@body)))

(defmacro assert-builtin-cases ((context name) &body cases)
  "Assert a table of builtin calls for the same CONTEXT and NAME."
  (labels ((case-args-form (args)
             (if (and (consp args)
                      (symbolp (car args)))
                 args
                 `',args)))
  `(progn
     ,@(mapcar (lambda (case)
                 (destructuring-bind (args &rest options) case
                   (list* 'assert-builtin-call
                          (list context name (case-args-form args))
                          options)))
               cases))))

(defmacro assert-string-builtin-cases ((context) &body cases)
  `(assert-builtin-cases (,context "string") ,@cases))

(defmacro assert-fish-style-table-builtin-roundtrip
    ((context name table-form key expansion add-args list-fragment erase-error-output erase-args missing-key
      &key body-contains stored-value-form))
  `(progn
     (multiple-value-bind (output code)
         (call-builtin ,context ,name ,add-args)
       (expect output :to-be-null)
       (expect 0 :to-equal code))
     (expect ,expansion :to-equal
             ,(or stored-value-form `(gethash ,key ,table-form)))
     (expect 0 :to-equal (nth-value 1 (call-builtin ,context ,name (list "-q" ,key))))
     (expect 1 :to-equal (nth-value 1 (call-builtin ,context ,name (list "-q" ,missing-key))))
     ,@(when body-contains
         `((multiple-value-bind (output code)
               (call-builtin ,context ,name (list ,key))
             (expect 0 :to-equal code)
             ,@(mapcar (lambda (needle)
                         `(expect (search ,needle output) :to-be-truthy))
                       body-contains))))
     (multiple-value-bind (output code)
         (call-builtin ,context ,name nil)
       (expect 0 :to-equal code)
       (expect (search ,list-fragment output) :to-be-truthy))
     (assert-builtin-call (,context ,name '("-e"))
       :code 2
       :output ,erase-error-output)
     (expect 0 :to-equal (nth-value 1 (call-builtin ,context ,name ,erase-args)))
     (expect (gethash ,key ,table-form) :to-be-null)))
