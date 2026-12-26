(in-package #:nshell.application)

(defconstant +printf-padding-chunk-length+ 4096)

(defconstant +printf-fill-limit+ 10000000
  "The characters one printf call may add for widths and integer precisions.")

(defvar *printf-fill-remaining* nil
  "What is left of +PRINTF-FILL-LIMIT+, or NIL outside a printf call.")

(define-condition printf-fill-limit-exceeded (error) ())

(defun %printf-padding (length character &optional (text "") left-p (prefix-length 0))
  "Return LENGTH times CHARACTER and TEXT, checking for an interrupt between chunks.
TEXT precedes the padding when LEFT-P is true; otherwise PREFIX-LENGTH characters precede it.
Signal PRINTF-FILL-LIMIT-EXCEEDED, before allocating, when LENGTH is more than
the call may still add."
  (when *printf-fill-remaining*
    (when (> length *printf-fill-remaining*)
      (error 'printf-fill-limit-exceeded))
    (decf *printf-fill-remaining* length))
  (let* ((text-length (length text))
         (padding-start (if left-p text-length prefix-length))
         (result (make-string (+ length text-length))))
    (if left-p
        (replace result text)
        (progn
          (replace result text :end2 prefix-length)
          (replace result text :start1 (+ prefix-length length) :start2 prefix-length)))
    (loop for start from padding-start below (+ padding-start length)
            by +printf-padding-chunk-length+
          do (nshell.infrastructure.acl:check-evaluation-interrupt)
             (fill result character :start start
                   :end (min (+ start +printf-padding-chunk-length+)
                             (+ padding-start length))))
    result))

(defun %printf-pad (text width left-p &optional (pad-character #\Space))
  (let* ((padding (max 0 (- (or width 0) (length text))))
         (sign-length (if (and (char= pad-character #\0)
                               (not left-p)
                               (plusp (length text))
                               (find (char text 0) "+- "))
                          1 0))
         (prefix-length (if (and (char= pad-character #\0)
                                 (not left-p)
                                 (<= (+ sign-length 2) (length text))
                                 (char= (char text sign-length) #\0)
                                 (find (char text (1+ sign-length)) "xX"))
                            (+ sign-length 2)
                            sign-length)))
    (if (zerop padding)
        text
        (%printf-padding padding pad-character text left-p prefix-length))))

(defun %printf-flag-p (flags flag)
  (find flag flags :test #'char=))

(defmacro %with-printf-padding ((width flags) &body body)
  (let ((padded-text (gensym "PADDED-TEXT-")))
    `(let ((,padded-text (progn ,@body)))
       (%printf-pad ,padded-text ,width (%printf-flag-p ,flags #\-)))))
