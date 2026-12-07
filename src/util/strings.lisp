;;; Foundational, dependency-free string helpers shared across every layer.
(in-package #:nshell.util)

(defun string-prefix-p (prefix string)
  "True when STRING begins with PREFIX, compared case-sensitively."
  (and (<= (length prefix) (length string))
       (string= prefix string :end2 (length prefix))))

(defconstant +raw-byte-base+ #xDC00
  "Code of the character that stands for the octet 0 in strings that carry
octets which are not valid UTF-8; only the octets #x80-#xFF use it.")

(defun raw-byte-char (octet)
  "The lone-surrogate character that stands for the non-ASCII OCTET."
  (code-char (+ +raw-byte-base+ octet)))

(defun raw-byte-char-p (character)
  "True when CHARACTER stands for an octet that is not part of valid UTF-8."
  (<= (+ +raw-byte-base+ #x80)
      (char-code character)
      (+ +raw-byte-base+ #xff)))

(defun utf-8-octets (text)
  "Encode TEXT as a freshly allocated vector of UTF-8 octets. A raw-byte
character becomes the single octet it stands for."
  (let ((octets (make-array (* 4 (length text))
                            :element-type '(unsigned-byte 8)))
        (count 0))
    (flet ((emit (octet)
             (setf (aref octets count) octet)
             (incf count)))
      (loop for character across text
            for code = (char-code character)
            do (cond
                 ((<= code #x7f)
                  (emit code))
                 ((raw-byte-char-p character)
                  (emit (- code +raw-byte-base+)))
                 ((<= code #x7ff)
                  (emit (logior #xc0 (ash code -6)))
                  (emit (logior #x80 (logand code #x3f))))
                 ((or (<= code #xd7ff)
                      (<= #xe000 code #xffff))
                  (emit (logior #xe0 (ash code -12)))
                  (emit (logior #x80 (logand (ash code -6) #x3f)))
                  (emit (logior #x80 (logand code #x3f))))
                 ((and (<= #x10000 code)
                       (<= code #x10ffff))
                  (emit (logior #xf0 (ash code -18)))
                  (emit (logior #x80 (logand (ash code -12) #x3f)))
                  (emit (logior #x80 (logand (ash code -6) #x3f)))
                  (emit (logior #x80 (logand code #x3f))))
                 (t
                  (error "Cannot encode character U+~8,'0X as UTF-8."
                         code)))))
    (subseq octets 0 count)))

(defun %utf-8-sequence-length (octets start)
  "Length of the well-formed UTF-8 sequence at START in OCTETS, or NIL."
  (let* ((end (length octets))
         (lead (aref octets start)))
    (flet ((continuation-p (offset low high)
             (and (< (+ start offset) end)
                  (<= low (aref octets (+ start offset)) high))))
      (cond
        ((<= lead #x7f) 1)
        ((<= #xc2 lead #xdf) (and (continuation-p 1 #x80 #xbf) 2))
        ((<= #xe0 lead #xef)
         (and (continuation-p 1 (if (= lead #xe0) #xa0 #x80)
                              (if (= lead #xed) #x9f #xbf))
              (continuation-p 2 #x80 #xbf)
              3))
        ((<= #xf0 lead #xf4)
         (and (continuation-p 1 (if (= lead #xf0) #x90 #x80)
                              (if (= lead #xf4) #x8f #xbf))
              (continuation-p 2 #x80 #xbf)
              (continuation-p 3 #x80 #xbf)
              4))))))

(defun octets-to-string (octets)
  "Decode OCTETS as UTF-8. Each octet outside a well-formed sequence becomes a
raw-byte character, so UTF-8-OCTETS returns exactly OCTETS."
  (with-output-to-string (out)
    (loop with index = 0
          while (< index (length octets))
          do (let ((size (%utf-8-sequence-length octets index)))
               (if size
                   (let ((code (let ((lead (aref octets index)))
                                 (case size
                                   (1 lead)
                                   (2 (logand lead #x1f))
                                   (3 (logand lead #x0f))
                                   (t (logand lead #x07))))))
                     (loop for offset from 1 below size
                           do (setf code (logior (ash code 6)
                                                 (logand (aref octets (+ index offset))
                                                         #x3f))))
                     (write-char (code-char code) out)
                     (incf index size))
                   (progn
                     (write-char (raw-byte-char (aref octets index)) out)
                     (incf index)))))))

(defun normalize-raw-bytes (text)
  "Join adjacent raw-byte characters of TEXT that form valid UTF-8 into the
character they encode."
  (if (find-if #'raw-byte-char-p text)
      (octets-to-string (utf-8-octets text))
      text))

(defun write-string-with-raw-bytes (text stream &key (start 0) end)
  "Write TEXT between START and END to STREAM, emitting each raw-byte character
as the octet it stands for when STREAM takes octets. Other streams keep the
character."
  (let ((end (or end (length text))))
    (if (and (typep stream 'sb-sys:fd-stream)
             (sb-impl::fd-stream-bivalent-p stream)
             (find-if #'raw-byte-char-p text :start start :end end))
        (loop for position = (position-if #'raw-byte-char-p text :start start :end end)
              while position
              do (write-string text stream :start start :end position)
                 (write-byte (- (char-code (char text position)) +raw-byte-base+)
                             stream)
                 (setf start (1+ position))
              finally (write-string text stream :start start :end end))
        (write-string text stream :start start :end end))))
