(in-package #:nshell/test)

(defun %write-history-rotation-fixture (path count)
  (with-open-file (stream path :direction :output :if-exists :error
                               :external-format :utf-8)
    (loop for index below count
          do (nshell.infrastructure.persistence::%append-history-record
              stream
              (nshell.infrastructure.persistence::%make-history-record-from-values
               :text (format nil "entry-~d" index))))))

(describe "history-rotation-tests"
  (it "history-rotates-over-limit-without-overwriting-archives"
    (:tags '(:slow))
    (let* ((directory (make-temporary-history-directory "nshell-history-rotation"))
           (path (format nil "~a/history" directory))
           (first-archive (format nil "~a.1" path))
           (second-archive (format nil "~a.2" path))
           (third-archive (format nil "~a.3" path))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (dolist (archive (list (cons first-archive "older archive")
                                    (cons second-archive "oldest archive")))
               (with-open-file (stream (car archive) :direction :output :if-exists :error)
                 (write-string (cdr archive) stream))
               (sb-posix:chmod (car archive) #o600))
             (%write-history-rotation-fixture path 100001)
             (let ((records (nshell.infrastructure.persistence:load-history-file)))
               (expect 100000 :to-equal (length records))
               (expect "entry-1" :to-equal
                       (nshell.infrastructure.persistence:history-record-text (first records)))
               (expect "entry-100000" :to-equal
                       (nshell.infrastructure.persistence:history-record-text (car (last records)))))
             (expect "older archive" :to-equal (uiop:read-file-string second-archive))
             (expect "oldest archive" :to-equal (uiop:read-file-string third-archive))
             (let ((nshell.infrastructure.persistence:*history-file-path-override* first-archive))
               (expect (list "entry-0") :to-equal
                       (mapcar #'nshell.infrastructure.persistence:history-record-text
                               (nshell.infrastructure.persistence:load-history-file)))))
        (dolist (file (list path first-archive second-archive third-archive lock
                            (format nil "~a.pre-v0-1" path)
                            (format nil "~a.lock" first-archive)))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory)))))

(describe "history-append-limit-tests"
  (it "history-append-rotates-at-limit"
    (:tags (quote (:slow)))
    (let* ((directory (make-temporary-history-directory "nshell-history-append-limit"))
           (path (format nil "~a/history" directory))
           (archive (format nil "~a.1" path))
           (lock (format nil "~a.lock" path))
           (archive-lock (format nil "~a.lock" archive))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (%write-history-rotation-fixture path 100000)
             (expect t :to-be (nshell.infrastructure.persistence:append-history-entry "new"))
             (let ((records (nshell.infrastructure.persistence:load-history-file)))
               (expect 100000 :to-equal (length records))
               (expect "entry-1" :to-equal
                       (nshell.infrastructure.persistence:history-record-text (first records)))
               (expect "new" :to-equal
                       (nshell.infrastructure.persistence:history-record-text (car (last records)))))
             (let ((nshell.infrastructure.persistence:*history-file-path-override* archive))
               (expect (list "entry-0") :to-equal
                       (mapcar (function nshell.infrastructure.persistence:history-record-text)
                               (nshell.infrastructure.persistence:load-history-file)))))
        (dolist (file (list path archive lock archive-lock (format nil "~a.pre-v0-1" path)))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory)))))
