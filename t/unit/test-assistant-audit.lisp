(in-package #:nshell/test)

(defun %write-assistant-audit-test-file (path content)
  (with-open-file (stream path :direction :output :if-exists :supersede
                                :if-does-not-exist :create)
    (write-string content stream)))

(defun %assistant-audit-test-lines (count)
  (multiple-value-bind (lines present-p)
      (nshell.feature.assistant:assistant-audit-tail count)
    (values lines present-p)))

(describe "assistant-audit-tail-boundaries"
  ;; Fixed and generated tail counts share the line and presence predicate.
  (it "handles zero, exact, short, and excessive counts"
    (with-temporary-output-file (path :prefix "nshell-assistant-audit-tail-")
      (%write-assistant-audit-test-file path (format nil "one~%two~%three"))
      (let ((nshell.feature.assistant:*assistant-audit-file-path-override* path))
        (flet ((tail-p (count expected expected-present)
                 (multiple-value-bind (lines present-p) (%assistant-audit-test-lines count)
                   (and (equal expected lines) (eq expected-present present-p)))))
          (expect t :to-be (tail-p 0 nil nil))
          (expect t :to-be (tail-p 1 '("three") t))
          (expect t :to-be (tail-p 3 '("one" "two" "three") t))
          (expect t :to-be (tail-p 10 '("one" "two" "three") t))
          (check-property (:trials 50)
            ((count (gen-in-range 0 10)))
            (tail-p count (nthcdr (max 0 (- 3 count)) '("one" "two" "three"))
                    (plusp count)))))))

  ;; Fixed and generated lines share the trailing-newline predicate.
  (it "does not add a phantom line for a trailing newline"
    (with-temporary-output-file (path :prefix "nshell-assistant-audit-tail-")
      (let ((nshell.feature.assistant:*assistant-audit-file-path-override* path))
        (flet ((lines-p (first second)
                 (%write-assistant-audit-test-file path (format nil "~a~%~a~%" first second))
                 (equal (list first second)
                        (first (multiple-value-list (%assistant-audit-test-lines 3))))))
          (expect t :to-be (lines-p "one" "two"))
          (check-property (:trials 50)
            ((first (gen-shell-variable-name))
             (second (gen-shell-variable-name)))
            (lines-p first second))))))

  ;; Fixed and generated counts share the empty-file presence predicate.
  (it "returns no lines for an empty file"
    (with-temporary-output-file (path :prefix "nshell-assistant-audit-tail-")
      (%write-assistant-audit-test-file path "")
      (let ((nshell.feature.assistant:*assistant-audit-file-path-override* path))
        (flet ((empty-p (count)
                 (multiple-value-bind (lines present-p) (%assistant-audit-test-lines count)
                   (and (null lines) (eq t present-p)))))
          (expect t :to-be (empty-p 3))
          (check-property (:trials 50)
            ((count (gen-in-range 1 20)))
            (empty-p count))))))

  ;; The fixed 16384-character line and generated nearby lengths share the tail predicate.
  (it "keeps long lines intact when selecting the tail"
    (with-temporary-output-file (path :prefix "nshell-assistant-audit-tail-")
      (let ((nshell.feature.assistant:*assistant-audit-file-path-override* path))
        (flet ((intact-p (size)
                 (let ((long-line (make-string size :initial-element #\x)))
                   (%write-assistant-audit-test-file path
                                                    (format nil "first~%~a~%last" long-line))
                   (multiple-value-bind (lines present-p) (%assistant-audit-test-lines 2)
                     (and (equal (list long-line "last") lines) (eq t present-p))))))
          (expect t :to-be (intact-p 16384))
          (check-property (:trials 50)
            ((size (gen-in-range 16370 16400)))
            (intact-p size)))))))

(describe "assistant-audit-log-contracts"
  ;; Retained: real filesystem symlink refusal must preserve the target and link type.
  (it "does not write through an audit file symlink"
    (host-kit:with-temporary-directory (directory)
      (let ((target (merge-pathnames "audit-target.jsonl" directory))
            (path (merge-pathnames "ai-audit.jsonl" directory)))
        (unwind-protect
             (progn
               (host-kit:write-file-string "unchanged\n" target)
               (sb-posix:symlink (namestring target) (namestring path))
               (let ((nshell.feature.assistant:*assistant-audit-file-path-override*
                       path))
                 (expect nil :to-be
                         (nshell.feature.assistant:append-assistant-audit-entry
                          '(("command" . "printf safe"))
                          '(("summary" . "safe")))))
               (expect "unchanged\n" :to-equal
                       (host-kit:read-file-string target))
               (expect #o120000
                       :to-equal
                       (logand (sb-posix:stat-mode (sb-posix:lstat path))
                               #o170000)))
          (when (probe-file path)
            (delete-file path))
          (when (probe-file target)
            (delete-file target))))))

  ;; Retained: real audit-file writes must preserve JSONL, redaction and filesystem mode.
  (it "appends JSONL after applying the same redaction to payload and response"
    (host-kit:with-temporary-directory (directory)
      (let ((path (merge-pathnames
                   (format nil "nshell-assistant-audit-~a.jsonl" (gensym))
                   directory)))
        (unwind-protect
             (let ((nshell.feature.assistant:*assistant-audit-file-path-override*
                     path))
               (host-kit:write-file-string "" path)
               (sb-posix:chmod (namestring path) #o644)
               (expect path :to-equal
                       (nshell.feature.assistant:assistant-audit-file-path))
               (expect (nshell.feature.assistant:append-assistant-audit-entry
                        `(("environment" . ("API_TOKEN=secret-value"))
                          ("output" .
                           ,(format nil "ghp_12345678901234567890~%-----BEGIN PRIVATE KEY-----"))
                          ("path" . "/tmp/private.env"))
                        '(("summary" . "Bearer response-secret-value"))
                        :denylist-paths '("*/private.env")
                        :denylist-commands '("cat"))
                       :to-be-truthy)
               (expect (nshell.feature.assistant:append-assistant-audit-entry
                        '(("environment" . ("HOME=/Users/example")))
                        '(("summary" . "ok")))
                       :to-be-truthy)
               (let ((lines
                       (with-open-file (stream path)
                         (loop for line = (read-line stream nil nil)
                               while line collect line))))
                 (expect 2 :to-be (length lines))
                 (expect (every (lambda (line) (json-kit:parse line)) lines)
                         :to-be-truthy)
                 (let ((content (format nil "~{~a~^~%~}" lines)))
                   (expect (search "API_TOKEN" content) :to-be-truthy)
                   (expect nil :to-be (search "secret-value" content))
                   (expect nil :to-be
                           (search "ghp_12345678901234567890" content))
                   (expect nil :to-be (search "PRIVATE KEY" content))
                   (expect nil :to-be (search "/tmp/private.env" content))
                   (expect nil :to-be (search "response-secret-value" content))))
               (expect #o600
                       :to-equal
                       (logand (sb-posix:stat-mode
                                (sb-posix:stat path)) #o777)))
          (when (probe-file path)
            (delete-file path)))))))
(describe "assistant-audit-unavailable-tail"
  ;; Fixed and generated counts share the missing-path and error predicate.
  (it "returns no lines and not present for missing and failed paths"
    (with-temporary-output-file (path :prefix "nshell-audit-missing-")
      (let ((nshell.feature.assistant:*assistant-audit-file-path-override* path))
        (expect nil :to-be (probe-file path))
        (flet ((unavailable-p (count)
                 (and (equal (list nil nil) (multiple-value-list (%assistant-audit-test-lines count)))
                      (with-temporary-functions
                          (((quote nshell.feature.assistant:assistant-audit-file-path)
                            (lambda () (error "injected audit path error"))))
                        (equal (list nil nil)
                               (multiple-value-list (%assistant-audit-test-lines count)))))))
          (dolist (count '(1 3))
            (expect (list count t) :to-equal (list count (unavailable-p count))))
          (check-property (:trials 50)
            ((count (gen-in-range 1 20)))
            (unavailable-p count)))))))
