(in-package #:nshell/test)

(defun %approval-utf8-bytes (text)
  "Return the UTF-8 byte length of TEXT, independent of the context assembler."
  (length (sb-ext:string-to-octets text :external-format :utf-8)))

(describe "assistant-environment-request-contracts"
  ;; Retained: the send path writes real audit JSONL and its redaction is checked on disk.
  (it "preserves ordinary settings in the actual request and audit payload"
    (cl-weave:expect-assertions 14)
    (with-repl-test-state
      (setf nshell.presentation::*assistant-session-id* "test-session")
      (repl-test-set-env "NSHELL_AI_MAX_STEPS" "1" t)
      (repl-test-set-env "?" "0")
      (repl-test-set-env "status" "0")
      (repl-test-set-env "UNKNOWN_SECRET" "Q" t)
      (add-history-record nshell.presentation::*history*
                          "echo live-approved-65341"
                          :exit-code 0 :duration-ms 1)
      (setf nshell.presentation::*last-command-output* "result 0 step 1 secret Q")
      (with-repl-input-state (:mode :ask-waiting
                             :buffer "live-approved-65341 Q"
                             :cursor-pos 21)
        (host-kit:with-temporary-directory (audit-directory)
          (let* ((audit-path (merge-pathnames "ai-audit.jsonl" audit-directory))
                 (start-count 0)
                 (request-count 0)
                 (request-generation nil)
                 (request-payload nil)
                 (boundary
                   (nshell.feature.assistant:make-assistant-model-boundary
                    :start-fn (lambda () (incf start-count) t)
                    :request-fn (lambda (generation payload)
                                  (incf request-count)
                                  (setf request-generation generation
                                        request-payload payload)
                                  t)
                    :poll-fn (lambda (generation)
                               (declare (ignore generation))
                               (values nil nil))
                    :stop-fn (lambda () t))))
            (setf nshell.feature.assistant:*assistant-boundaries*
                  (nshell.feature.assistant:make-assistant-boundary-context boundary))
            (let ((nshell.feature.assistant:*assistant-audit-file-path-override*
                    audit-path))
              (with-temporary-functions
                  (('nshell.infrastructure.acl:get-git-status
                    (lambda (directory)
                      (declare (ignore directory))
                      (values "main" nil)))
                   ('nshell.presentation::render-prompt-cont (lambda () nil))
                   ('nshell.presentation::render-assistant-progress-panel
                    (lambda (started-at) (declare (ignore started-at)) nil)))
                (expect (functionp
                         (nshell.presentation::process-output-event :ask-submit))
                        :to-be-truthy)
                (expect 1 :to-be start-count)
                (expect 1 :to-be request-count)
                (expect 1 :to-be request-generation)
                (let* ((message (cdr (assoc "message" request-payload :test #'string=)))
                       (context (cdr (assoc "context" request-payload :test #'string=)))
                       (names (cdr (assoc "environment-names" context :test #'string=)))
                       (audit (host-kit:read-file-string audit-path)))
                  (expect "live-approved-65341 [REDACTED]" :to-equal
                          (cdr (assoc "content" message :test #'string=)))
                  (expect "echo live-approved-65341" :to-equal
                          (cdr (assoc "command" context :test #'string=)))
                  (expect "result 0 step 1 secret [REDACTED]" :to-equal
                          (cdr (assoc "last-output" context :test #'string=)))
                  (dolist (name '("NSHELL_AI_MAX_STEPS" "?" "status" "UNKNOWN_SECRET"))
                    (expect (member name names :test #'string=) :to-be-truthy))
                  (expect (plusp (length audit)) :to-be-truthy)
                  (expect (search "live-approved-65341" audit) :to-be-truthy)
                  (expect nil :to-be (search "secret Q" audit))))))))))

  ;; Retained: the send payload must contain the exact "live-approved-6534[REDACTED]" text.
  (it "keeps one-character unknown secrets redacted on the actual send path"
    (cl-weave:expect-assertions 3)
    (with-repl-test-state
      (repl-test-set-env "NSHELL_AI_MAX_STEPS" "1" t)
      (repl-test-set-env "UNKNOWN_VALUE" "1" t)
      (with-repl-input-state (:mode :ask-waiting
                             :buffer "live-approved-65341" :cursor-pos 19)
        (host-kit:with-temporary-directory (audit-directory)
          (let ((request-count 0)
                (request-payload nil)
                (nshell.feature.assistant:*assistant-audit-file-path-override*
                  (merge-pathnames "ai-audit.jsonl" audit-directory)))
            (setf nshell.feature.assistant:*assistant-boundaries*
                  (nshell.feature.assistant:make-assistant-boundary-context
                   (nshell.feature.assistant:make-assistant-model-boundary
                    :start-fn (lambda () t)
                    :request-fn (lambda (generation payload)
                                  (declare (ignore generation))
                                  (incf request-count)
                                  (setf request-payload payload)
                                  t))))
            (with-temporary-functions
                (('nshell.infrastructure.acl:get-git-status
                  (lambda (directory)
                    (declare (ignore directory)) (values nil nil)))
                 ('nshell.presentation::render-prompt-cont (lambda () nil))
                 ('nshell.presentation::render-assistant-progress-panel
                  (lambda (started-at) (declare (ignore started-at)) nil)))
              (expect (functionp
                       (nshell.presentation::process-output-event :ask-submit))
                      :to-be-truthy)
              (expect 1 :to-be request-count)
              (expect "live-approved-6534[REDACTED]" :to-equal
                      (cdr (assoc "content"
                                  (cdr (assoc "message" request-payload :test #'string=))
                                  :test #'string=))))))))))

(describe "assistant-context-contracts"
  ;; Retained: exact field values and token redaction pin this context output contract.
  ;; Property: the output bound is a maximal UTF-8 suffix within the budget.
  (it "assembles only redacted, bounded context values"
  (flet ((bounded-p (context text max-bytes)
           (let* ((bounded (nshell.feature.assistant:assistant-context-last-output context))
                  (offset (- (length text) (length bounded))))
             (and (<= 0 offset)
                  (string= bounded (subseq text offset))
                  (<= (%approval-utf8-bytes bounded) max-bytes)
                  (or (zerop offset)
                      (> (%approval-utf8-bytes (subseq text (1- offset))) max-bytes))))))
    (let* ((context
             (nshell.feature.assistant:assemble-assistant-context
              :command "printf ghp_12345678901234567890"
              :exit 1
              :duration-ms 123
              :cwd "/Users/example/project"
              :git-status "main dirty"
              :last-output (format nil "old output~%last visible output")
              :last-output-max-bytes 19
              :environment-names '("API_TOKEN=secret-value" "HOME=/Users/example")))
           (payload (nshell.feature.assistant:assistant-context-payload context))
           (printed (with-output-to-string (stream)
                      (write payload :stream stream))))
      (expect 1 :to-be
              (nshell.feature.assistant:assistant-context-exit context))
      (expect 123 :to-be
              (nshell.feature.assistant:assistant-context-duration-ms context))
      (expect "/Users/example/project" :to-equal
              (nshell.feature.assistant:assistant-context-cwd context))
      (expect "last visible output" :to-equal
              (nshell.feature.assistant:assistant-context-last-output context))
      (expect t :to-be (bounded-p context (format nil "old output~%last visible output") 19))
      (expect (search "API_TOKEN" printed) :to-be-truthy)
      (expect nil :to-be (search "secret-value" printed))
      (expect nil :to-be (search "ghp_12345678901234567890" printed)))
    (check-property (:trials 50)
        ((text (gen-string :min-length 0 :max-length 12
                           :characters "abcdefghijklmnopqrstuvwxyz あいうえお漢字"))
         (max-bytes (gen-in-range 0 40)))
      (bounded-p
       (nshell.feature.assistant:assemble-assistant-context
        :last-output text :last-output-max-bytes max-bytes)
       text max-bytes))
  ))

  ;; Retained: the fixed denylist example remains because ask-send turns the mutation control into a host error.
  ;; Property: denylisted lines are dropped before the output bound, so the
  ;; result is exactly the joined clean lines for generated mixtures.
  (it "drops denylisted context lines before applying the output bound"
    (let ((context
            (nshell.feature.assistant:assemble-assistant-context
             :last-output (format nil "skip /tmp/private.env~%keep this line")
             :last-output-max-bytes 100
             :denylist-paths '("*/private.env"))))
      (expect "keep this line" :to-equal
              (nshell.feature.assistant:assistant-context-last-output context)))
    (check-property (:trials 50)
        ((first-word (gen-shell-variable-name))
         (second-word (gen-shell-variable-name))
         (keep-first (gen-in-range 0 1))
         (keep-second (gen-in-range 0 1)))
      (let* ((clean-first (format nil "keep value-~a" first-word))
             (clean-second (format nil "keep value-~a" second-word))
             (denied-first (format nil "skip /tmp/a/private.env value-~a"
                                   first-word))
             (denied-second (format nil "skip /tmp/b/private.env value-~a"
                                    second-word))
             (lines (list (if (plusp keep-first) clean-first denied-first)
                          (if (plusp keep-second) clean-second denied-second)))
             (expected
               (format nil "~{~a~^~%~}"
                       (loop for keep in (list keep-first keep-second)
                             for clean in (list clean-first clean-second)
                             when (plusp keep) collect clean)))
             (context
               (nshell.feature.assistant:assemble-assistant-context
                :last-output (format nil "~{~a~^~%~}" lines)
                :last-output-max-bytes 1000
                :denylist-paths '("*/private.env"))))
        (equal expected
               (nshell.feature.assistant:assistant-context-last-output
                context))))))
