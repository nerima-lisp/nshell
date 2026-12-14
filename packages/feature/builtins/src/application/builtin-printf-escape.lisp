(in-package #:nshell.application)

(defun %printf-read-octal (text index mode)
  "Read the octal escape whose first digit is at INDEX. A format string takes up
to three digits; a %b argument takes \\0 and up to three more, or one to three
digits when the first is not 0. Return the value and the index after it."
  (let* ((zero-prefix-p (and (eq mode :argument) (char= (char text index) #\0)))
         (cursor (if zero-prefix-p (1+ index) index))
         (limit (+ cursor 3))
         (value 0))
    (loop while (and (< cursor (length text))
                     (< cursor limit)
                     (char<= #\0 (char text cursor) #\7))
          do (setf value (+ (* value 8) (digit-char-p (char text cursor)))
                   cursor (1+ cursor)))
    (values value cursor)))

(defun %printf-octet-char (value)
  "The character for the octet VALUE mod 256: an octet above 127 is raw, since
it need not be valid UTF-8 on its own."
  (let ((octet (logand value #xff)))
    (if (< octet #x80)
        (code-char octet)
        (nshell.util:raw-byte-char octet))))

(defun %printf-read-escape (text index mode)
  (if (>= index (length text))
      (values "\\" index nil)
      (let ((character (char text index)))
        (case character
          (#\a (values (string (code-char 7)) (1+ index) nil))
          (#\b (values (string #\Backspace) (1+ index) nil))
          (#\c (values "" (1+ index) t))
          (#\e (values (string (code-char 27)) (1+ index) nil))
          (#\f (values (string #\Page) (1+ index) nil))
          (#\n (values (string #\Newline) (1+ index) nil))
          (#\r (values (string #\Return) (1+ index) nil))
          (#\t (values (string #\Tab) (1+ index) nil))
          (#\v (values (string (code-char 11)) (1+ index) nil))
          (#\\ (values (string #\\) (1+ index) nil))
          ((#\0 #\1 #\2 #\3 #\4 #\5 #\6 #\7)
           (multiple-value-bind (value cursor)
               (%printf-read-octal text index mode)
             (values (string (%printf-octet-char value)) cursor nil)))
          (otherwise (values (string character) (1+ index) nil))))))

(defun %printf-expand-escapes (text)
  (let* ((stop nil)
         (result
           (with-output-to-string (out)
             (loop with index = 0
                   while (< index (length text))
                   do (if (char= (char text index) #\\)
                          (multiple-value-bind (replacement next-index stop-p)
                              (%printf-read-escape text (1+ index) :argument)
                            (write-string replacement out)
                            (setf index next-index
                                  stop stop-p)
                            (when stop
                              (return)))
                          (progn
                            (write-char (char text index) out)
                            (incf index)))))))
    (values (nshell.util:normalize-raw-bytes result) stop)))
