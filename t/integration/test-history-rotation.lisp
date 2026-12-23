(in-package #:nshell/test)

(defun %write-history-rotation-fixture (path count)
  (with-open-file (stream path :direction :output :if-exists :error
                               :external-format :utf-8)
    (loop for index below count
          do (nshell.infrastructure.persistence::%append-history-record
              stream
              (nshell.infrastructure.persistence::%make-history-record-from-values
               :text (format nil "entry-~d" index))))))

(defun %history-rotation-entries (start end)
  (loop for index from start below end
        collect (format nil "entry-~d" index)))

(defun %history-rotation-texts (path)
  (mapcar #'nshell.infrastructure.persistence:history-record-text
          (nshell.infrastructure.persistence::%read-history-path (pathname path))))

(defun %history-archive-count (path)
  (length (nshell.infrastructure.persistence::%history-archive-indices path)))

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
               (expect 90000 :to-equal (length records))
               (expect "entry-10001" :to-equal
                       (nshell.infrastructure.persistence:history-record-text (first records)))
               (expect "entry-100000" :to-equal
                       (nshell.infrastructure.persistence:history-record-text (car (last records)))))
             (expect "older archive" :to-equal (uiop:read-file-string second-archive))
             (expect "oldest archive" :to-equal (uiop:read-file-string third-archive))
             (let ((nshell.infrastructure.persistence:*history-file-path-override* first-archive))
               (expect (%history-rotation-entries 0 10001) :to-equal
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
               (expect 90000 :to-equal (length records))
               (expect "entry-10001" :to-equal
                       (nshell.infrastructure.persistence:history-record-text (first records)))
               (expect "new" :to-equal
                       (nshell.infrastructure.persistence:history-record-text (car (last records)))))
             (let ((nshell.infrastructure.persistence:*history-file-path-override* archive))
               (expect (%history-rotation-entries 0 10001) :to-equal
                       (mapcar (function nshell.infrastructure.persistence:history-record-text)
                               (nshell.infrastructure.persistence:load-history-file)))))
        (dolist (file (list path archive lock archive-lock (format nil "~a.pre-v0-1" path)))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory)))))

(describe "history-batch-rotation-tests"
  (it "one-hundred-appends-at-the-limit-rotate-once"
    (:tags '(:slow))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (added (loop for index below 100 collect (format nil "new-~d" index))))
        (%write-history-rotation-fixture path 100000)
        (dolist (text added)
          (nshell.infrastructure.persistence:append-history-entry text))
        (expect 1 :to-equal (%history-archive-count path))
        (expect t :to-be
                (equal (append (%history-rotation-entries 0 100000) added)
                       (append (%history-rotation-texts (format nil "~a.1" path))
                               (%history-rotation-texts path)))))))

  (it "two-rotations-keep-every-record-and-the-older-archives"
    (:tags '(:slow))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (expected nil))
        (flet ((archive (index)
                 (format nil "~a.~d" path index))
               (append-raw (texts)
                 (with-open-file (stream path :direction :output
                                              :if-exists :append
                                              :if-does-not-exist :create
                                              :external-format :utf-8)
                   (dolist (text texts)
                     (nshell.infrastructure.persistence::%append-history-record
                      stream
                      (nshell.infrastructure.persistence::%make-history-record-from-values
                       :text text))))
                 (setf expected (append expected texts)))
               (append-entry (text)
                 (nshell.infrastructure.persistence:append-history-entry text)
                 (setf expected (append expected (list text)))))
          (loop for (index . contents) in '((1 . "older archive") (2 . "oldest archive"))
                do (with-open-file (stream (archive index) :direction :output)
                     (write-string contents stream))
                   (sb-posix:chmod (archive index) #o600))
          (append-raw (append (list "repeated" "repeated")
                              (%history-rotation-entries 0 99997)
                              (list "repeated")))
          (append-entry "first-over-limit")
          (expect 3 :to-equal (%history-archive-count path))
          (append-raw (append (loop repeat 9999 collect "repeated-later")
                              (list "repeated")))
          (append-entry "second-over-limit")
          (expect 4 :to-equal (%history-archive-count path))
          (expect "older archive" :to-equal (uiop:read-file-string (archive 3)))
          (expect "oldest archive" :to-equal (uiop:read-file-string (archive 4)))
          (expect 90000 :to-equal (length (%history-rotation-texts path)))
          (expect t :to-be
                  (equal expected
                         (append (%history-rotation-texts (archive 2))
                                 (%history-rotation-texts (archive 1))
                                 (%history-rotation-texts path)))))))))
