(in-package #:nshell.application)

(defconstant +printf-padding-chunk-length+ 4096)

(defconstant +printf-fill-limit+ 10000000
  "The characters one printf call may add for widths and integer precisions.")

(defvar *printf-fill-remaining* nil
  "What is left of +PRINTF-FILL-LIMIT+, or NIL outside a printf call.")

(define-condition printf-fill-limit-exceeded (error) ())

(defun %printf-padding (length character)
  "Return LENGTH times CHARACTER, checking for an interrupt between chunks.
Signal PRINTF-FILL-LIMIT-EXCEEDED, before allocating, when LENGTH is more than
the call may still add."
  (when *printf-fill-remaining*
    (when (> length *printf-fill-remaining*)
      (error 'printf-fill-limit-exceeded))
    (decf *printf-fill-remaining* length))
  (let ((chunk (make-string (min length +printf-padding-chunk-length+)
                            :initial-element character)))
    (with-output-to-string (out)
      (loop for start from 0 below length by +printf-padding-chunk-length+
            do (nshell.infrastructure.acl:check-evaluation-interrupt)
               (write-string chunk out
                             :end (min (- length start)
                                       +printf-padding-chunk-length+))))))

(defun %printf-pad (text width left-p &optional (pad-character #\Space))
  (let ((padding (max 0 (- (or width 0) (length text)))))
    (if (zerop padding)
        text
        (let ((padding-text (%printf-padding padding pad-character)))
          (if left-p
              (concatenate 'string text padding-text)
              (concatenate 'string padding-text text))))))

(defun %printf-flag-p (flags flag)
  (find flag flags :test #'char=))

(defmacro %with-printf-padding ((width flags) &body body)
  (let ((padded-text (gensym "PADDED-TEXT-")))
    `(let ((,padded-text (progn ,@body)))
       (%printf-pad ,padded-text ,width (%printf-flag-p ,flags #\-)))))
