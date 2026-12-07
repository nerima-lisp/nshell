(in-package #:nshell/test)

(defun %octet-vector (&rest octets)
  (coerce octets '(vector (unsigned-byte 8))))

(defun %octets-list (text)
  (coerce (nshell.util:utf-8-octets text) 'list))

(defun %decode (&rest octets)
  (nshell.util::octets-to-string (apply #'%octet-vector octets)))

(defun %raw (octet)
  (nshell.util:raw-byte-char octet))

(describe "util-raw-byte-strings"
  (it "raw-byte-char-p-covers-exactly-the-octets-above-127"
    (expect (nshell.util:raw-byte-char-p (code-char #xdc7f)) :to-be-falsy)
    (expect (nshell.util:raw-byte-char-p (code-char #xdc80)) :to-be-truthy)
    (expect (nshell.util:raw-byte-char-p (code-char #xdcff)) :to-be-truthy)
    (expect (nshell.util:raw-byte-char-p (code-char #xdd00)) :to-be-falsy)
    (expect (nshell.util:raw-byte-char-p #\a) :to-be-falsy)
    (expect (nshell.util:raw-byte-octet (%raw 128)) :to-equal 128)
    (expect (nshell.util:raw-byte-octet (%raw 255)) :to-equal 255))

  (it "utf-8-octets-encodes-each-width-and-a-raw-byte-as-one-octet"
    (expect (%octets-list "a") :to-equal '(97))
    (expect (%octets-list (string (code-char #xe9))) :to-equal '(195 169))
    (expect (%octets-list (string (code-char #x3042))) :to-equal '(227 129 130))
    (expect (%octets-list (string (code-char #x10000))) :to-equal '(240 144 128 128))
    (expect (%octets-list (string (%raw 255))) :to-equal '(255))
    (expect (%octets-list (string (%raw 128))) :to-equal '(128))
    (expect (%octets-list (coerce (list #\a (%raw 255) #\b) 'string))
            :to-equal '(97 255 98)))

  (it "octets-to-string-decodes-well-formed-sequences-to-characters"
    (expect (%decode 97 98) :to-equal "ab")
    (expect (%decode 195 169) :to-equal (string (code-char #xe9)))
    (expect (%decode 227 129 130) :to-equal (string (code-char #x3042)))
    (expect (%decode 240 144 128 128) :to-equal (string (code-char #x10000)))
    (expect (%decode 244 143 191 191) :to-equal (string (code-char #x10ffff)))
    (expect (%decode 237 159 191) :to-equal (string (code-char #xd7ff)))
    (expect (%decode 224 160 128) :to-equal (string (code-char #x800))))

  (it "octets-to-string-keeps-every-octet-outside-a-well-formed-sequence-raw"
    (expect (%decode 255) :to-equal (string (%raw 255)))
    (expect (%decode 195) :to-equal (string (%raw 195)))
    (expect (%decode 195 97) :to-equal (coerce (list (%raw 195) #\a) 'string))
    ;; An overlong form, an encoded surrogate, a value above U+10FFFF and the
    ;; lead octets C0, C1 and F5 or above are all invalid.
    (expect (%decode 192 128) :to-equal (coerce (list (%raw 192) (%raw 128)) 'string))
    (expect (%decode 224 128 128)
            :to-equal (coerce (list (%raw 224) (%raw 128) (%raw 128)) 'string))
    (expect (%decode 237 160 128)
            :to-equal (coerce (list (%raw 237) (%raw 160) (%raw 128)) 'string))
    (expect (%decode 244 144 128 128)
            :to-equal (coerce (list (%raw 244) (%raw 144) (%raw 128) (%raw 128)) 'string))
    (expect (%decode 240 128 128 128)
            :to-equal (coerce (list (%raw 240) (%raw 128) (%raw 128) (%raw 128)) 'string))
    (expect (%decode 245 128 128 128)
            :to-equal (coerce (list (%raw 245) (%raw 128) (%raw 128) (%raw 128)) 'string))
    (expect (%decode 248 128 128 128 128)
            :to-equal (coerce (list (%raw 248) (%raw 128) (%raw 128) (%raw 128) (%raw 128))
                              'string)))

  (it "octets-to-string-and-utf-8-octets-round-trip-any-octets"
    (dolist (octets '((255) (195) (195 169) (192 128) (224 128 128) (237 160 128)
                      (244 144 128 128) (245 128 128 128) (240 144 128 128)
                      (97 255 98) (255 255) (128 128 128)))
      (expect (%octets-list (apply #'%decode octets)) :to-equal octets))
    (check-property (:trials 200)
        ((a (gen-in-range 0 255)) (b (gen-in-range 0 255))
         (c (gen-in-range 128 255)) (d (gen-in-range 128 191)))
      (let ((octets (list a b c d)))
        (equal octets (%octets-list (apply #'%decode octets))))))

  (it "normalize-raw-bytes-joins-valid-sequences-and-leaves-the-rest"
    (expect (nshell.util:normalize-raw-bytes (coerce (list (%raw 195) (%raw 169)) 'string))
            :to-equal (string (code-char #xe9)))
    (expect (nshell.util:normalize-raw-bytes
             (coerce (list #\a (%raw 227) (%raw 129) (%raw 130) #\b) 'string))
            :to-equal (coerce (list #\a (code-char #x3042) #\b) 'string))
    (expect (nshell.util:normalize-raw-bytes (string (%raw 255)))
            :to-equal (string (%raw 255)))
    (expect (nshell.util:normalize-raw-bytes (string (%raw 195)))
            :to-equal (string (%raw 195)))
    (expect (nshell.util:normalize-raw-bytes (coerce (list (%raw 195) #\a) 'string))
            :to-equal (coerce (list (%raw 195) #\a) 'string))
    (expect (nshell.util:normalize-raw-bytes "plain") :to-equal "plain")))
