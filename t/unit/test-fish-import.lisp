(in-package #:nshell/test)

(describe "fish history import"
  (it "parses and sorts valid records without losing escapes"
    (:tags '(:fish-import))
    (let ((source (format nil "- cmd: latest~%  when: 30~%- cmd: first\\nline\\\\end~%  when: 10~%- cmd: timeless~%- cmd: equal~%  when: 30~%")))
      (multiple-value-bind (records rejected)
          (with-input-from-string (stream source)
            (nshell.infrastructure.persistence::read-fish-history stream))
        (expect 0 :to-equal rejected)
        (expect (list (cons "timeless" nil)
                      (cons (format nil "first~%line\\end") (+ 2208988800 10))
                      (cons "latest" (+ 2208988800 30))
                      (cons "equal" (+ 2208988800 30)))
                :to-equal records))))

  (it "rejects malformed and oversized records and resumes at the next entry"
    (:tags '(:fish-import))
    (let ((source (concatenate 'string
                               (format nil "- cmd: bad\\q~%  when: 1~%- cmd: bad-time~%  when: nope~%- cmd: ")
                               (make-string (+ (* 1024 1024) 1) :initial-element #\x)
                               (format nil "~%  when: 3~%- cmd: good~%  when: 4~%"))))
      (multiple-value-bind (records rejected)
          (with-input-from-string (stream source)
            (nshell.infrastructure.persistence::read-fish-history stream))
        (expect 3 :to-equal rejected)
        (expect (list (cons "good" (+ 2208988800 4))) :to-equal records))))

  (it "appends in fish order through history and is idempotent"
    (:tags '(:fish-import))
    (host-kit:with-temporary-directory (root)
      (let* ((fish (merge-pathnames "fish_history" root))
             (history (merge-pathnames "nshell-history" root))
             (nshell.infrastructure.persistence::*fish-history-path-override* fish)
             (nshell.infrastructure.persistence:*history-file-path-override* history))
        (%bug-report-write-file fish (format nil "- cmd: last~%  when: 30~%- cmd: first~%  when: 10~%- cmd: first~%  when: 10~%"))
        (expect (nshell.infrastructure.persistence:append-history-entry "existing" :timestamp 9999999999) :to-be-truthy)
        (expect 0 :to-equal (nshell::%run-import nil))
        (expect 0 :to-equal (nshell::%run-import nil))
        (let ((records (nshell.infrastructure.persistence:load-history-file)))
          (expect '("existing" "first" "last") :to-equal
                  (mapcar #'nshell.infrastructure.persistence:history-record-text records))
          (expect (list 9999999999 (+ 2208988800 10) (+ 2208988800 30)) :to-equal
                  (mapcar #'nshell.infrastructure.persistence:history-record-timestamp records))))))

  (it "preserves and deduplicates legacy history before importing"
    (:tags '(:fish-import))
    (host-kit:with-temporary-directory (root)
      (let* ((fish (merge-pathnames "fish_history" root))
             (legacy (merge-pathnames "legacy-history" root))
             (history (merge-pathnames "new/history" root))
             (nshell.infrastructure.persistence::*fish-history-path-override* fish)
             (nshell.infrastructure.persistence:*history-file-path-override* nil))
        (%bug-report-write-file fish (format nil "- cmd: existing~%  when: 10~%- cmd: added~%  when: 20~%"))
        (let ((nshell.infrastructure.persistence:*history-file-path-override* legacy))
          (expect (nshell.infrastructure.persistence:append-history-entry "legacy-only") :to-be-truthy)
          (expect (nshell.infrastructure.persistence:append-history-entry "existing") :to-be-truthy))
        (with-temporary-functions
            (('nshell.infrastructure.persistence::%legacy-history-file-path (lambda () legacy))
             ('nshell.infrastructure.persistence::%default-history-file-path (lambda () history)))
          (expect 0 :to-equal (nshell::%run-import nil))
          (expect '("legacy-only" "existing" "added") :to-equal
                  (mapcar #'nshell.infrastructure.persistence:history-record-text
                          (nshell.infrastructure.persistence:load-history-file)))))))

  (it "does not create a new history when legacy migration fails"
    (:tags '(:fish-import))
    (host-kit:with-temporary-directory (root)
      (let* ((fish (merge-pathnames "fish_history" root))
             (legacy (merge-pathnames "legacy-history" root))
             (history (merge-pathnames "new/history" root))
             (nshell.infrastructure.persistence::*fish-history-path-override* fish)
             (nshell.infrastructure.persistence:*history-file-path-override* nil)
             (*error-output* (make-broadcast-stream)))
        (%bug-report-write-file fish (format nil "- cmd: added~%  when: 20~%"))
        (%bug-report-write-file legacy "old")
        (with-temporary-functions
            (('nshell.infrastructure.persistence::%legacy-history-file-path (lambda () legacy))
             ('nshell.infrastructure.persistence::%default-history-file-path (lambda () history))
             ('nshell.infrastructure.persistence::%prepare-history-file
              (lambda (&rest args) (declare (ignore args)) (values nil :migration-failed))))
          (expect 1 :to-equal (nshell::%run-import nil))
          (expect (probe-file history) :to-be-null)))))

  (it "establishes safe mode before importing without loading configuration"
    (:tags '(:fish-import))
    (host-kit:with-temporary-directory (root)
      (let* ((fish (merge-pathnames "fish_history" root))
             (history (merge-pathnames "nshell-history" root))
             (config (merge-pathnames "init.lisp" root))
             (marker (merge-pathnames "config-ran" root))
             (nshell.infrastructure.persistence::*fish-history-path-override* fish)
             (nshell.infrastructure.persistence:*history-file-path-override* history)
             (nshell.infrastructure.persistence::*config-file-path-override* config)
             (observed nil)
             (*standard-output* (make-broadcast-stream)))
        (%bug-report-write-file fish (format nil "- cmd: sample~%  when: 1~%"))
        (%bug-report-write-file config (format nil "(touch ~a)~%" (namestring marker)))
        (with-process-safe-mode (nil)
          (with-safe-test-process-environment (("NSHELL_SAFE" "1"))
            (let ((reader (symbol-function 'nshell.infrastructure.persistence::read-fish-history)))
              (with-temporary-functions
                  (('nshell.infrastructure.persistence::read-fish-history
                    (lambda (stream)
                      (push nshell.application:*safe-mode-p* observed)
                      (funcall reader stream))))
                (expect 0 :to-equal (%bug-report-main '("import")))
                (sb-posix:setenv "NSHELL_SAFE" "0" 1)
                (expect 0 :to-equal (%bug-report-main '("import")))))))
        (expect '(nil t) :to-equal observed)
        (expect (probe-file marker) :to-be-null))))

  (it "reserves import and permits explicit script paths"
    (:tags '(:fish-import))
    (let ((calls nil))
      (with-temporary-functions
          (('nshell::%run-import (lambda (args) (push (cons :import args) calls) 41))
           ('nshell.presentation:run-repl-script
            (lambda (path args) (push (list path args) calls) 42)))
        (expect 41 :to-equal (%bug-report-main '("import")))
        (expect 42 :to-equal (%bug-report-main '("./import")))
        (expect 42 :to-equal (%bug-report-main '("--" "import"))))))

  (it "fails without a source or for unexpected arguments"
    (:tags '(:fish-import))
    (host-kit:with-temporary-directory (root)
      (let ((nshell.infrastructure.persistence::*fish-history-path-override*
              (merge-pathnames "missing" root))
            (*error-output* (make-broadcast-stream)))
        (expect 1 :to-equal (nshell::%run-import nil))
        (expect 1 :to-equal (nshell::%run-import '("bad")))))))
