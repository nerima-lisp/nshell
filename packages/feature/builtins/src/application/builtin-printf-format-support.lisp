(in-package #:nshell.application)

(defconstant +printf-padding-chunk-length+ 4096)

(defconstant +printf-fill-limit+ 10000000
  "The characters one printf call may add for widths and integer precisions.")

(defvar *printf-fill-remaining* nil
  "What is left of +PRINTF-FILL-LIMIT+, or NIL outside a printf call.")

(define-condition printf-fill-limit-exceeded (error) ())

(defun %printf-padding (length character &optional (text "") left-p)
  "Return LENGTH times CHARACTER and TEXT, checking for an interrupt between chunks.
TEXT precedes the padding when LEFT-P is true and follows it otherwise.
Signal PRINTF-FILL-LIMIT-EXCEEDED, before allocating, when LENGTH is more than
the call may still add."
  (when *printf-fill-remaining*
    (when (> length *printf-fill-remaining*)
      (error 'printf-fill-limit-exceeded))
    (decf *printf-fill-remaining* length))
  (let* ((text-length (length text))
         (padding-start (if left-p text-length 0))
         (result (make-string (+ length text-length))))
    (replace result text :start1 (if left-p 0 length))
    (loop for start from padding-start below (+ padding-start length)
            by +printf-padding-chunk-length+
          do (nshell.infrastructure.acl:check-evaluation-interrupt)
             (fill result character :start start
                   :end (min (+ start +printf-padding-chunk-length+)
                             (+ padding-start length))))
    result))

(defun %printf-pad (text width left-p &optional (pad-character #\Space))
  (let ((padding (max 0 (- (or width 0) (length text)))))
    (if (zerop padding)
        text
        (%printf-padding padding pad-character text left-p))))

(defun %printf-flag-p (flags flag)
  (find flag flags :test #'char=))

(defmacro %with-printf-padding ((width flags) &body body)
  (let ((padded-text (gensym "PADDED-TEXT-")))
    `(let ((,padded-text (progn ,@body)))
       (%printf-pad ,padded-text ,width (%printf-flag-p ,flags #\-)))))
