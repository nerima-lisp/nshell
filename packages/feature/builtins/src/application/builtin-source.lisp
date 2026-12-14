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

(defun %source-line-parse-error-result (result)
  (values (format nil "source: parse error: ~a~%"
                  (nshell.domain.parsing:format-parse-error-messages result))
          2))

(defun %execute-source-line (context line)
  (let ((trimmed (string-trim '(#\Space #\Tab #\Newline #\Return) line)))
    (if (string= trimmed "")
        (values nil 0)
        (nshell.domain.parsing:with-parsed-command-line-case (result ast trimmed)
          (:complete
           (execute-ast-in-context context ast))
          (:error
           (%source-line-parse-error-result result))
          (:incomplete
           (%source-line-parse-error-result result))))))
