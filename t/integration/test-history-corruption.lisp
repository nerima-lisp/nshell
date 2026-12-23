(in-package #:nshell/test)

(describe "history-corruption-tests"
  (it "history-invalid-utf8-inside-frame-is-skipped-and-backed-up"
    (let* ((directory (make-temporary-history-directory "nshell-history-corruption"))
           (path (format nil "~a/history" directory))
           (backup (format nil "~a.corrupt-1" path))
           (lock (format nil "~a.lock" path))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (flet ((frame (text)
               (sb-ext:string-to-octets
                (with-output-to-string (stream)
                  (nshell.infrastructure.persistence::%append-history-record
                   stream
                   (nshell.infrastructure.persistence::%make-history-record-from-values
                    :text text)))
                :external-format :utf-8)))
        (unwind-protect
             (let* ((before (frame "before"))
                    (damaged (frame "BADBYTEMARKER"))
                    (after (frame "after"))
                    (marker (sb-ext:string-to-octets "BADBYTEMARKER" :external-format :utf-8))
                    (offset (search marker damaged))
                    (original nil))
               (unless offset (error "Missing test marker."))
               (setf (aref damaged offset) 255
                     original (concatenate '(vector (unsigned-byte 8)) before damaged after))
               (with-open-file (stream path :direction :output :if-exists :error
                                            :element-type '(unsigned-byte 8))
                 (write-sequence original stream))
               (let ((*error-output* (make-string-output-stream)))
                 (expect '("before" "after") :to-equal
                         (mapcar #'nshell.infrastructure.persistence:history-record-text
                                 (nshell.infrastructure.persistence:load-history-file))))
               (expect t :to-be (not (null (probe-file backup))))
               (when (probe-file backup)
                 (with-open-file (stream backup :direction :input :element-type '(unsigned-byte 8))
                   (let ((bytes (make-array (file-length stream) :element-type '(unsigned-byte 8))))
                     (read-sequence bytes stream)
                     (expect t :to-be (equalp original bytes))))))
          (dolist (file (list path backup lock (format nil "~a.pre-v0-1" path)))
            (when (probe-file file) (delete-file file)))
          (sb-posix:rmdir directory))))))

(describe "history-valid-utf8-tests"
  (it "history-preserves-valid-replacement-character"
    (let* ((directory (make-temporary-history-directory "nshell-history-valid"))
           (path (format nil "~a/history" directory))
           (lock (format nil "~a.lock" path))
           (backup (format nil "~a.corrupt-1" path))
           (text (concatenate (quote string) "valid " (string (code-char #xfffd))))
           (nshell.infrastructure.persistence:*history-file-path-override* path))
      (unwind-protect
           (progn
             (expect t :to-be (nshell.infrastructure.persistence:append-history-entry text))
             (expect (list text) :to-equal
                     (mapcar (function nshell.infrastructure.persistence:history-record-text)
                             (nshell.infrastructure.persistence:load-history-file)))
             (expect nil :to-be (probe-file backup)))
        (dolist (file (list path lock backup))
          (when (probe-file file) (delete-file file)))
        (sb-posix:rmdir directory)))))
