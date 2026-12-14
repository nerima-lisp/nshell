;;; Writing strings that carry raw-byte characters (see NSHELL.UTIL:RAW-BYTE-CHAR).

(in-package #:nshell.infrastructure.acl)

(defun %octet-capable-stream (stream)
  "The fd-stream behind STREAM when it also takes octets, else NIL. STREAM may be
a synonym stream, as the standard streams are."
  (loop while (typep stream 'synonym-stream)
        do (let ((symbol (synonym-stream-symbol stream)))
             (if (boundp symbol)
                 (setf stream (symbol-value symbol))
                 (return-from %octet-capable-stream nil))))
  ;; SB-IMPL::FD-STREAM-BIVALENT-P is SBCL-internal; without it, no stream is
  ;; known to take octets and the characters are written as they are.
  (let ((bivalent-p (find-symbol "FD-STREAM-BIVALENT-P" "SB-IMPL")))
    (and (typep stream 'sb-sys:fd-stream)
         bivalent-p
         (fboundp bivalent-p)
         (funcall bivalent-p stream)
         stream)))

(defun write-string-with-raw-bytes (text stream &key (start 0) end)
  "Write TEXT between START and END to STREAM, emitting each raw-byte character
as the octet it stands for when STREAM takes octets. Other streams keep the
character."
  (let ((end (or end (length text)))
        (octet-stream (%octet-capable-stream stream)))
    (if (and octet-stream
             (find-if #'nshell.util:raw-byte-char-p text :start start :end end))
        (loop for position = (position-if #'nshell.util:raw-byte-char-p text
                                          :start start :end end)
              while position
              do (write-string text octet-stream :start start :end position)
                 (write-byte (nshell.util:raw-byte-octet (char text position))
                             octet-stream)
                 (setf start (1+ position))
              finally (write-string text octet-stream :start start :end end))
        (write-string text stream :start start :end end))))
