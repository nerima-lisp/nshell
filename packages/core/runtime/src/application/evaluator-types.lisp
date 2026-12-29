(in-package #:nshell.application)

(define-condition command-macro-expansion-error
    (error nshell.domain.error-codes:nshell-error-code-mixin)
  ((source-span :initarg :source-span
                :reader command-macro-expansion-error-source-span)
   (source-path :initarg :source-path
                :reader command-macro-expansion-error-source-path)
   (cause :initarg :cause :reader command-macro-expansion-error-cause))
  (:default-initargs :error-code "E_LISP_ERROR")
  (:report (lambda (condition stream)
             (princ (or (command-macro-expansion-error-cause condition)
                        "macro expansion failed")
                    stream))))
(define-condition sexp-evaluation-syntax-error
    (error nshell.domain.error-codes:nshell-error-code-mixin)
  ((source-span :initarg :source-span
                :reader sexp-evaluation-syntax-error-source-span)
   (source-path :initarg :source-path
                :reader sexp-evaluation-syntax-error-source-path)
   (cause :initarg :cause :initform nil :reader sexp-evaluation-syntax-error-cause))
  (:default-initargs :error-code "E_PARSE")
  (:report (lambda (condition stream)
             (princ (or (sexp-evaluation-syntax-error-cause condition) "syntax error")
                    stream))))

(define-condition lisp-evaluation-error
    (error nshell.domain.error-codes:nshell-error-code-mixin)
  ((source-span :initarg :source-span :reader lisp-evaluation-error-source-span)
   (source-path :initarg :source-path :reader lisp-evaluation-error-source-path)
   (cause :initarg :cause :reader lisp-evaluation-error-cause))
  (:default-initargs :error-code "E_LISP_ERROR")
  (:report (lambda (condition stream)
             (princ (lisp-evaluation-error-cause condition) stream))))

(define-condition value-position-error (sexp-evaluation-syntax-error) ()
  (:default-initargs :error-code "E_VALUE_POSITION")
  (:report (lambda (condition stream)
             (princ (sexp-evaluation-syntax-error-cause condition) stream))))
(define-condition command-glob-no-match (sexp-evaluation-syntax-error) ()
  (:default-initargs :error-code "E_NO_MATCH")
  (:report (lambda (condition stream)
             (princ (sexp-evaluation-syntax-error-cause condition) stream))))
(define-condition command-argument-source-error (sexp-evaluation-syntax-error)
    ((rewrite :initarg :rewrite :initform nil :reader command-argument-source-error-rewrite))
  (:default-initargs :error-code "E_ARG_TYPE")
  (:report (lambda (condition stream)
             (princ (sexp-evaluation-syntax-error-cause condition) stream))))

(define-value-struct evaluated-command-stage
    ((command-node nil)
     (dispatch-kind :external
                    :type (member :external :builtin :shell-function))
     (binding nil)
     (arguments nil :type list :copy :list)
     (redirect-target-values nil :type list :copy :list)
     (environment-assignments nil :type list :copy :list))
  :keyword-constructor t)

(defun make-evaluated-command-stage
    (command-node dispatch-kind binding arguments redirect-target-values
     &optional environment-assignments)
  (%make-evaluated-command-stage
   :command-node command-node
   :dispatch-kind dispatch-kind
   :binding binding
   :arguments arguments
   :redirect-target-values redirect-target-values
   :environment-assignments environment-assignments))
