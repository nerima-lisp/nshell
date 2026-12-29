(in-package #:nshell.application)

(defvar *source-file-locations* (make-hash-table :test #'equal :synchronized t)
  "Maps the name a source file was opened by to where it was, for a report made
after the file changed the working directory.")

(defun note-source-file (name)
  (setf (gethash (princ-to-string name) *source-file-locations*)
        (ignore-errors (truename (sb-ext:parse-native-namestring name)))))

(defun source-file-location (name)
  (or (gethash (princ-to-string name) *source-file-locations*) name))

(defun %source-file-missing-p (path)
  (handler-case (progn (sb-posix:stat path) nil)
    (sb-posix:syscall-error (condition)
      (= (sb-posix:syscall-errno condition) sb-posix:enoent))))

(define-builtin %builtin-source (context args) ()
  (if args
      (handler-case
          (with-open-file (stream (let ((path (sb-ext:parse-native-namestring (first args))))
                                    (when (%source-file-missing-p path)
                                      (return-from %builtin-source
                                        (values (format nil "source: ~a: No such file or directory~%"
                                                        (first args))
                                                1)))
                                    path)
                                  :direction :input)
            (note-source-file (first args))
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
