(in-package #:nshell/test)

(defun %schema-test-bytes (path)
  (with-open-file (stream path :direction :input :element-type '(unsigned-byte 8))
    (let ((bytes (make-array (file-length stream) :element-type '(unsigned-byte 8))))
      (read-sequence bytes stream)
      bytes)))

(describe "history-schema-tests"
  (it "history-migrates-unversioned-file-with-byte-exact-backup"
    (let* ((directory (make-temporary-history-directory "nshell-history-schema"))
           (path (format nil "~a/history" directory))
           (backup (format nil "~a.pre-v0-1" path))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (with-open-file (stream path :direction :output :if-exists :error :external-format :utf-8)
               (nshell.infrastructure.persistence::%append-history-record
                stream (nshell.infrastructure.persistence::%make-history-record-from-values :text "old")))
             (let ((original (%schema-test-bytes path)))
               (expect '("old") :to-equal
                       (mapcar #'nshell.infrastructure.persistence:history-record-text
                               (nshell.infrastructure.persistence:load-history-file)))
               (expect t :to-be (not (null (probe-file backup))))
               (when (probe-file backup)
                 (expect t :to-be (equalp original (%schema-test-bytes backup))))
               (with-open-file (stream path :direction :input :external-format :utf-8)
                 (expect "#nshell-history schema_version=4" :to-equal (read-line stream)))))
        (dolist (file (list path backup lock))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory))))
  (it "history-future-schema-is-read-only"
    (let* ((directory (make-temporary-history-directory "nshell-history-future"))
           (path (format nil "~a/history" directory))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (with-open-file (stream path :direction :output :if-exists :error :external-format :utf-8)
               (format stream "#nshell-history schema_version=99~%")
               (nshell.infrastructure.persistence::%append-history-record
                stream (nshell.infrastructure.persistence::%make-history-record-from-values :text "future")))
             (sb-posix:chmod path #o444)
             (let ((original (%schema-test-bytes path))
                   (*error-output* (make-string-output-stream))
                   (nshell.infrastructure.persistence::*history-file-mutations-enabled-p* t))
               (expect '("future") :to-equal
                       (mapcar #'nshell.infrastructure.persistence:history-record-text
                               (nshell.infrastructure.persistence:load-history-file)))
               (expect nil :to-be (nshell.infrastructure.persistence:append-history-entry "new"))
               (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
               (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
               (expect t :to-be (equalp original (%schema-test-bytes path)))
               (expect #o444 :to-equal (logand #o777 (sb-posix:stat-mode (sb-posix:stat path))))
               (expect 1 :to-equal (count #\Newline (get-output-stream-string *error-output*)))))
        (dolist (file (list path lock (format nil "~a.corrupt-1" path)))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory))))
  (it "history-migrates-an-old-header-even-with-a-duplicate-current-header"
    (let* ((directory (make-temporary-history-directory "nshell-history-mixed"))
           (path (format nil "~a/history" directory))
           (backup (format nil "~a.pre-v3-1" path))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (with-open-file (stream path :direction :output :if-exists :error)
               (format stream "#nshell-history schema_version=3~%#nshell-history schema_version=4~%")
               (nshell.infrastructure.persistence::%append-history-record
                stream (nshell.infrastructure.persistence::%make-history-record-from-values :text "mixed")))
             (let ((original (%schema-test-bytes path)))
               (expect '("mixed") :to-equal
                       (mapcar #'nshell.infrastructure.persistence:history-record-text
                               (nshell.infrastructure.persistence:load-history-file)))
               (expect t :to-be (not (null (probe-file backup))))
               (when (probe-file backup)
                 (expect t :to-be (equalp original (%schema-test-bytes backup))))))
        (dolist (file (list path backup lock))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory))))
  (it "history-migration-failure-keeps-the-original-and-warns-once"
    (let* ((directory (make-temporary-history-directory "nshell-history-readonly"))
           (path (format nil "~a/history" directory))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (with-open-file (stream path :direction :output :if-exists :error)
               (nshell.infrastructure.persistence::%append-history-record
                stream (nshell.infrastructure.persistence::%make-history-record-from-values :text "safe")))
             (with-open-file (stream lock :direction :output :if-exists :error))
             (sb-posix:chmod lock #o600)
             (let ((original (%schema-test-bytes path))
                   (warnings (make-string-output-stream)))
               (sb-posix:chmod directory #o500)
               (let ((*error-output* warnings))
                 (dotimes (attempt 2)
                   (declare (ignorable attempt))
                   (expect '("safe") :to-equal
                           (mapcar #'nshell.infrastructure.persistence:history-record-text
                                   (nshell.infrastructure.persistence:load-history-file)))))
               (expect t :to-be (equalp original (%schema-test-bytes path)))
               (expect 1 :to-equal (count #\Newline (get-output-stream-string warnings)))))
        (sb-posix:chmod directory #o700)
        (dolist (file (list path lock))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory))))
  (it "read-only-history-does-not-migrate-or-create-a-lock"
    (let* ((directory (make-temporary-history-directory "nshell-history-private"))
           (path (format nil "~a/history" directory))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (with-open-file (stream path :direction :output :if-exists :error)
               (nshell.infrastructure.persistence::%append-history-record
                stream (nshell.infrastructure.persistence::%make-history-record-from-values :text "private")))
             (let ((original (%schema-test-bytes path)))
               (expect '("private") :to-equal
                       (mapcar #'nshell.infrastructure.persistence:history-record-text
                               (nshell.infrastructure.persistence:load-history-file :read-only-p t)))
               (expect t :to-be (equalp original (%schema-test-bytes path)))
               (expect nil :to-be (probe-file lock))))
        (when (probe-file path) (delete-file path))
        (sb-posix:rmdir directory)))))

(describe "history-first-schema-tests"
  (it "ignores-contradictory-headers-after-the-first-line"
    (let* ((directory (make-temporary-history-directory "nshell-history-first-schema"))
           (path (format nil "~a/history" directory))
           (nshell.infrastructure.persistence:*history-file-path-override* path)
           (nshell.infrastructure.persistence::*history-file-mutations-enabled-p* t))
      (format t "History schema test directory: ~a~%" directory)
      (with-open-file (stream path :direction :output :if-exists :error)
        (format stream "#nshell-history schema_version=4~%#nshell-history schema_version=99~%")
        (nshell.infrastructure.persistence::%append-history-record
         stream (nshell.infrastructure.persistence::%make-history-record-from-values :text "existing"))
        (format stream "#nshell-history schema_version=99~%"))
      (expect t :to-be (nshell.infrastructure.persistence:append-history-entry "new"))
      (expect '("existing" "new") :to-equal
              (mapcar #'nshell.infrastructure.persistence:history-record-text
                      (nshell.infrastructure.persistence:load-history-file)))
      (expect t :to-be (nshell.infrastructure.persistence:clear-history-file))
      (expect nil :to-be (nshell.infrastructure.persistence:load-history-file)))))

(defun %history-record-fields (record)
  "Every field of RECORD, with the element type of each string."
  (and record
       (mapcar (lambda (value)
                 (if (stringp value)
                     (list (array-element-type value) value)
                     value))
               (list (nshell.infrastructure.persistence:history-record-text record)
                     (nshell.infrastructure.persistence::history-record-timestamp record)
                     (nshell.infrastructure.persistence::history-record-cwd record)
                     (nshell.infrastructure.persistence::history-record-exit-code record)
                     (nshell.infrastructure.persistence::history-record-duration-ms record)
                     (nshell.infrastructure.persistence::history-record-origin record)
                     (nshell.infrastructure.persistence::history-record-host record)))))

(defun %history-test-string (element-type &rest parts)
  (let ((value (apply #'concatenate 'string parts)))
    (coerce value (list 'simple-array element-type '(*)))))

(defun %written-history-payloads ()
  "Payloads as this shell writes them, covering each field form."
  (let ((quoted (%history-test-string
                 'character "echo \"a\\b\" " (string #\Newline) "x" (string #\Tab)))
        (long (make-string 200 :initial-element #\a)))
    (mapcar
     (lambda (initargs)
       (nshell.infrastructure.persistence::%history-record-payload
        (apply #'nshell.infrastructure.persistence::%make-history-record-from-values
               initargs)))
     (list (list :text "")
           (list :text quoted :timestamp 1700000000 :cwd "/tmp/x" :exit-code 0
                 :duration-ms 1 :origin :typed :host "h")
           (list :text (%history-test-string 'character "echo 日本語")
                 :exit-code -1 :origin :proposal)
           (list :text (%history-test-string 'base-char "ls \"q\"")
                 :cwd (%history-test-string 'base-char "/tmp")
                 :host (%history-test-string 'base-char "") :origin :agent)
           (list :text long :cwd long :timestamp (expt 10 30) :origin :ai)))))

(defun %fast-parse-agrees-p (payload)
  "True when the fast parser declines PAYLOAD or builds what the reader builds."
  (let ((fast (nshell.infrastructure.persistence::%parse-written-history-payload
               payload)))
    (or (null fast)
        (equal (%history-record-fields fast)
               (%history-record-fields
                (nshell.infrastructure.persistence::%read-history-record-payload
                 payload))))))

(describe "history-written-payload-parser-tests"
  (it "reads-every-written-form-without-the-lisp-reader"
    (dolist (payload (%written-history-payloads))
      (let ((fast (nshell.infrastructure.persistence::%parse-written-history-payload
                   payload)))
        (expect t :to-be (not (null fast)))
        (expect (%history-record-fields
                 (nshell.infrastructure.persistence::%read-history-record-payload
                  payload))
                :to-equal
                (%history-record-fields fast)))))
  (it "agrees-with-the-reader-on-every-one-character-change"
    (let ((disagreements nil))
      (dolist (payload (%written-history-payloads))
        (dotimes (index (1+ (length payload)))
          (let ((head (subseq payload 0 index))
                (tail (subseq payload index)))
            (dolist (changed
                     (cons head
                           (cons (concatenate 'string head
                                              (subseq tail (min 1 (length tail))))
                                 (map 'list
                                      (lambda (character)
                                        (concatenate 'string head
                                                     (string character) tail))
                                      " \"\\()#.:;'|+-0aN"))))
              (unless (%fast-parse-agrees-p changed)
                (push changed disagreements))))))
      (expect nil :to-equal disagreements)))
  (it "leaves-other-syntax-to-the-reader"
    (dolist (payload '("(:text \"lower\")"
                       "(:TEXT \"a\" :TEXT \"b\")"
                       "(:TEXT NIL)"
                       "(:TIMESTAMP 1)"
                       "(:TEXT \"a\" :ORIGIN :OTHER)"
                       "(:TEXT \"a\" :TIMESTAMP 5.)"
                       "(:TEXT \"a\" :TIMESTAMP +5)"
                       "(:TEXT \"a\" :UNKNOWN 1)"
                       "(:TEXT \"a\") x"
                       "(:TEXT \"a\" :CWD #A((2) BASE-CHAR . \"/é\"))"))
      (expect nil :to-be
              (nshell.infrastructure.persistence::%parse-written-history-payload
               payload))))
  (it "uses-the-reader-when-read-base-is-not-ten"
    (let* ((payload "(:TEXT \"a\" :TIMESTAMP 10)")
           (*read-base* 16))
      (expect 16 :to-equal
              (nshell.infrastructure.persistence::history-record-timestamp
               (nshell.infrastructure.persistence::%history-record-payload-value
                payload))))))
