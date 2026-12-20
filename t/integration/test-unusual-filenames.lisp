(in-package #:nshell/test)

(describe "unusual-filename-tests"
  (it "glob-and-completion-preserve-spaces-newlines-and-leading-dashes"
    (host-kit:with-temporary-directory (directory)
      (let* ((root (namestring (host-kit:ensure-directory-pathname directory)))
             (names (list "space name.txt" (format nil "line~%break.txt") "-leading.txt"))
             (filesystem (nshell.infrastructure.acl:make-host-filesystem)))
        (dolist (name names)
          (with-open-file (stream (concatenate 'string root name)
                                  :direction :output :if-exists :error)
            (write-string "data" stream)))
        (let ((globbed (nshell.domain.expansion:expand-glob
                        (concatenate 'string root "*.txt") filesystem))
              (completed (completion-texts
                          (nshell.domain.completion:complete
                           nshell.domain.completion::*built-in-rule-knowledge-base*
                           (concatenate 'string "cat " root)
                           :filesystem filesystem))))
          (dolist (name names)
            (let ((path (concatenate 'string root name)))
              (expect (member path globbed :test #'string=) :to-be-truthy)
              (expect (member path completed :test #'string=) :to-be-truthy)))))))
  #+linux
  (it "glob-and-completion-preserve-non-utf8-filename-bytes"
    (host-kit:with-temporary-directory (directory)
      (let* ((root (namestring (host-kit:ensure-directory-pathname directory)))
             (root-bytes (sb-ext:string-to-octets root :external-format :utf-8))
             (path-bytes (concatenate '(vector (unsigned-byte 8)) root-bytes #(255 46 116 120 116 0)))
             (name (concatenate 'string (string (nshell.util:raw-byte-char 255)) ".txt"))
             (expected (concatenate 'string root name))
             (filesystem (nshell.infrastructure.acl:make-host-filesystem)))
        (sb-sys:with-pinned-objects (path-bytes)
          (let ((fd (sb-alien:alien-funcall
                     (sb-alien:extern-alien "open"
                       (function sb-alien:int (* sb-alien:char) sb-alien:int sb-alien:int))
                     (sb-alien:sap-alien (sb-sys:vector-sap path-bytes) (* sb-alien:char))
                     (logior sb-posix:o-wronly sb-posix:o-creat sb-posix:o-excl) #o600)))
            (when (minusp fd) (error "Cannot create non-UTF-8 filename."))
            (sb-posix:close fd)))
        (unwind-protect
             (progn
               (expect (member expected
                               (nshell.domain.expansion:expand-glob (concatenate 'string root "*.txt") filesystem)
                               :test #'string=)
                       :to-be-truthy)
               (expect (member expected
                               (completion-texts
                                (nshell.domain.completion:complete
                                 nshell.domain.completion::*built-in-rule-knowledge-base*
                                 (concatenate 'string "cat " root) :filesystem filesystem))
                               :test #'string=)
                       :to-be-truthy))
          (sb-sys:with-pinned-objects (path-bytes)
            (sb-alien:alien-funcall
             (sb-alien:extern-alien "unlink" (function sb-alien:int (* sb-alien:char)))
             (sb-alien:sap-alien (sb-sys:vector-sap path-bytes) (* sb-alien:char)))))))))
