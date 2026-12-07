(in-package #:nshell/test)

(defvar *raw-byte-output-target* nil)
(defvar *raw-byte-output-synonym* nil)

(defun %octets-written-by (writer)
  "The octets WRITER leaves in a file through a bivalent fd-stream."
  (with-temporary-output-file (path :prefix "nshell-raw-byte-output")
    (with-open-file (stream path :direction :output :if-exists :supersede
                                 :if-does-not-exist :create
                                 :element-type :default)
      (funcall writer stream))
    (with-open-file (in path :element-type '(unsigned-byte 8))
      (let ((octets (make-array (file-length in) :element-type '(unsigned-byte 8))))
        (read-sequence octets in)
        (coerce octets 'list)))))

(defun %octets-copied-by-spawn-input (text)
  "The octets %SPAWN-COPY-INPUT leaves in a file, as a bivalent fd-stream standing
for the child's stdin, when it copies the character stream holding TEXT."
  (with-temporary-output-file (path :prefix "nshell-spawn-input-copy")
    (let ((child (open path :direction :output :if-exists :supersede
                            :if-does-not-exist :create
                            :element-type :default)))
      (nshell.infrastructure.acl::%spawn-copy-input
       (make-string-input-stream text) child))
    (with-open-file (in path :element-type '(unsigned-byte 8))
      (let ((octets (make-array (file-length in) :element-type '(unsigned-byte 8))))
        (read-sequence octets in)
        (coerce octets 'list)))))

(defparameter *raw-byte-sample*
  (coerce (list #\a (nshell.util:raw-byte-char 255) #\b (nshell.util:raw-byte-char 128))
          'string))

(describe "write-string-with-raw-bytes"
  (it "writes a raw-byte character as its octet to a stream that takes octets"
    (expect (%octets-written-by
             (lambda (stream)
               (nshell.infrastructure.acl:write-string-with-raw-bytes
                *raw-byte-sample* stream)))
            :to-equal '(97 255 98 128)))

  (it "follows a synonym stream, as *standard-output* is one in the shell binary"
    (expect (%octets-written-by
             (lambda (stream)
               (let ((*raw-byte-output-target* stream))
                 (nshell.infrastructure.acl:write-string-with-raw-bytes
                  *raw-byte-sample*
                  (make-synonym-stream '*raw-byte-output-target*)))))
            :to-equal '(97 255 98 128))
    (expect (%octets-written-by
             (lambda (stream)
               (let* ((*raw-byte-output-target* stream)
                      (*raw-byte-output-synonym*
                        (make-synonym-stream '*raw-byte-output-target*)))
                 (nshell.infrastructure.acl:write-string-with-raw-bytes
                  *raw-byte-sample*
                  (make-synonym-stream '*raw-byte-output-synonym*)))))
            :to-equal '(97 255 98 128)))

  (it "honors :start and :end"
    (expect (%octets-written-by
             (lambda (stream)
               (nshell.infrastructure.acl:write-string-with-raw-bytes
                *raw-byte-sample* stream :start 1 :end 3)))
            :to-equal '(255 98)))

  (it "writes other characters as UTF-8 beside the raw octets"
    (expect (%octets-written-by
             (lambda (stream)
               (nshell.infrastructure.acl:write-string-with-raw-bytes
                (coerce (list (code-char #xe9) (nshell.util:raw-byte-char 255)) 'string)
                stream)))
            :to-equal '(195 169 255)))

  (it "keeps the character on a stream that takes no octets"
    (expect (with-output-to-string (stream)
              (nshell.infrastructure.acl:write-string-with-raw-bytes
               *raw-byte-sample* stream))
            :to-equal *raw-byte-sample*)
    (expect (with-output-to-string (stream)
              (nshell.infrastructure.acl:write-string-with-raw-bytes "plain" stream))
            :to-equal "plain")))

(describe "spawn input copy"
  (it "copies raw-byte characters from a character source to the child's stdin as octets"
    (expect (%octets-copied-by-spawn-input *raw-byte-sample*)
            :to-equal '(97 255 98 128)))

  (it "copies raw-byte characters beside other text across the copy buffer"
    (let ((text (concatenate 'string
                             (make-string 4094 :initial-element #\x)
                             (coerce (list (nshell.util:raw-byte-char 255)
                                           (code-char #xe9)
                                           (nshell.util:raw-byte-char 128))
                                     'string))))
      (expect (last (%octets-copied-by-spawn-input text) 4)
              :to-equal '(255 195 169 128)))))
