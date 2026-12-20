(in-package #:nshell/test)

(describe "history-retry-tests"
  (it "history-recovers-after-interrupted-archive-link"
    (:tags '(:slow))
    (let* ((directory (sb-posix:mkdtemp "/tmp/nshell-history-retry-XXXXXX"))
           (path (format nil "~a/history" directory))
           (one (format nil "~a.1" path))
           (two (format nil "~a.2" path))
           (three (format nil "~a.3" path))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (%write-history-rotation-fixture path 100001)
             (with-open-file (stream one :direction :output :if-exists :error)
               (write-string "one" stream))
             (with-open-file (stream two :direction :output :if-exists :error)
               (write-string "two" stream))
             (sb-posix:chmod one #o600)
             (sb-posix:chmod two #o600)
             (sb-posix:link two three)
             (expect 100000 :to-equal
                     (length (nshell.infrastructure.persistence:load-history-file)))
             (expect "one" :to-equal (uiop:read-file-string two))
             (expect "two" :to-equal (uiop:read-file-string three)))
        (dolist (file (list path one two three lock (format nil "~a.pre-v0-1" path)))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory))))
  (it "history-recovers-after-interrupted-new-archive-link"
    (:tags '(:slow))
    (let* ((directory (sb-posix:mkdtemp "/tmp/nshell-history-install-retry-XXXXXX"))
           (path (format nil "~a/history" directory))
           (one (format nil "~a.1" path))
           (two (format nil "~a.2" path))
           (temporary (format nil "~a.123.456.tmp" path))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (%write-history-rotation-fixture path 100001)
             (with-open-file (stream temporary :direction :output :if-exists :error)
               (write-string "old overflow" stream))
             (sb-posix:chmod temporary #o600)
             (sb-posix:link temporary one)
             (expect 100000 :to-equal
                     (length (nshell.infrastructure.persistence:load-history-file)))
             (expect "old overflow" :to-equal (uiop:read-file-string two)))
        (dolist (file (list path one two temporary lock (format nil "~a.pre-v0-1" path)))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory)))))
