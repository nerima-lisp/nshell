(in-package #:nshell.application)

(define-builtin %builtin-source (context args) ()
  (if args
      (handler-case
          (with-open-file (stream (first args) :direction :input)
            (source-lines context (%collect-source-lines stream) (first args)))
        (nshell.domain.parsing:sexp-reader-error (condition)
          (error condition))
        (nshell.application:sexp-evaluation-syntax-error (condition)
          (error condition))
        (nshell.application:command-macro-expansion-error (condition)
          (error condition))
        (nshell.application:lisp-evaluation-error (condition)
          (error condition))
        (error (condition)
          (if (and *evaluation-error-origins*
                   (let ((origin (gethash condition *evaluation-error-origins*)))
                     (or (consp origin) (eq origin :user))))
              (error condition)
              (values (format nil "source: ~a: ~a~%" (first args) condition) 1))))
      (%builtin-usage "source" "source file")))
