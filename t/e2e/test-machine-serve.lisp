(in-package #:nshell/test)

;;; `nshell --serve` as a real process (task P4-1): one JSON Lines session
;;; from the current source and from the built executable (NSHELL_BIN, skipped
;;; outside CI as the golden tests are).  Background job output stays off the
;;; protocol stream, so every line the process writes stays a JSON response.

(defun %serve-e2e-serve (program directory lines)
  "Run PROGRAM as a --serve process in DIRECTORY on LINES.  Return its standard
output lines, its exit code and its stderr."
  (let ((result (host-kit:run-program (first program) (rest program)
                                      :directory directory
                                      :environment (%mcp-e2e-environment directory)
                                      :input (format nil "~{~A~%~}" lines)
                                      :timeout 120)))
    (values (with-input-from-string (stream (host-kit:process-result-stdout result))
              (loop for line = (read-line stream nil nil)
                    while line
                    collect line))
            (host-kit:process-result-exit-code result)
            (host-kit:process-result-stderr result))))

(defun %serve-e2e-check-session (program)
  (host-kit:with-temporary-directory (directory)
    (let* ((work-directory (merge-pathnames "work/" directory))
           (work (progn
                   (ensure-directories-exist work-directory)
                   (string-right-trim
                    "/" (sb-ext:native-namestring (truename work-directory)))))
           (bg (format nil "~A/bg.txt" work)))
      (with-open-file (out bg :direction :output :if-exists :supersede)
        (write-string "SERVE_E2E_BG" out))
      (let ((lines
              (list
               "{\"id\":1,\"method\":\"initialize\"}"
               "{\"id\":2,\"method\":\"run\",\"params\":{\"input\":\"echo hi\"}}"
               "{\"id\":3,\"method\":\"run\",\"params\":{\"input\":\"TZ=UTC\"}}"
               "{\"id\":4,\"method\":\"run\",\"params\":{\"input\":\"echo $TZ\"}}"
               "{\"id\":5,\"method\":\"run\",\"params\":{\"input\":\"ls /nshell-serve-e2e-missing-path\"}}"
               (format nil "{\"id\":6,\"method\":\"run\",\"params\":{\"input\":~A}}"
                       (json-kit:stringify (format nil "cd ~A" work)))
               "{\"id\":7,\"method\":\"query\",\"params\":{\"query\":\"(?- (job ?i ?s ?p ?c))\"}}"
               "{\"id\":8,\"method\":\"nope\"}"
               "{not json"
               (format nil "{\"id\":10,\"method\":\"run\",\"params\":{\"input\":~A}}"
                       (json-kit:stringify (format nil "cat ~A &" bg))))))
        (multiple-value-bind (output exit-code stderr)
            (%serve-e2e-serve program directory lines)
          (expect exit-code :to-equal 0)
          (unless (equal stderr "") (error "serve stderr: ~S" stderr))
          (expect stderr :to-equal "")
          (let ((messages
                  (mapcar (lambda (line)
                            (handler-case (json-kit:parse line)
                              (error () (list :not-json line))))
                          output)))
            (expect (remove-if-not #'listp messages) :to-be-null)
            (expect (length messages) :to-equal 10)
            (expect (mapcar (lambda (message)
                              (let ((id (gethash "id" message)))
                                (if (json-kit:json-null-p id) :null id)))
                            messages)
                    :to-equal '(1 2 3 4 5 6 7 8 :null 10))
            (labels ((message (id)
                       (find id messages
                             :key (lambda (message) (gethash "id" message))
                             :test #'equal))
                     (envelope (id)
                       (let ((envelope (gethash "result" (message id))))
                         (expect (machine-envelope-failures envelope) :to-be-null)
                         envelope)))
              (expect (coerce (json-at (envelope 1) "value" "methods") 'list)
                      :to-equal nshell.feature.machine:*machine-methods*)
              (expect (json-at (envelope 2) "stdout" "text")
                      :to-equal (format nil "hi~%"))
              (expect (json-at (envelope 4) "stdout" "text")
                      :to-equal (format nil "UTC~%"))
              (expect (json-at (envelope 5) "ok") :to-equal json-kit:+json-false+)
              (expect (json-at (envelope 5) "error" "code")
                      :to-equal "E_COMMAND_FAILED")
              (expect (json-at (envelope 6) "error" "code")
                      :to-equal "E_NEEDS_APPROVAL")
              (expect (json-at (envelope 7) "ok") :to-equal t)
              (expect (length (json-at (envelope 7) "value")) :to-equal 0)
              (let ((unknown (gethash "error" (message 8)))
                    (malformed (gethash "error" (find :null messages
                                                      :key (lambda (message)
                                                             (let ((id (gethash "id" message)))
                                                               (if (json-kit:json-null-p id)
                                                                   :null id)))
                                                      :test #'equal))))
                (expect (gethash "code" unknown) :to-equal "E_PROTOCOL")
                (expect (gethash "code" malformed) :to-equal "E_PROTOCOL"))
              (expect (json-at (envelope 10) "ok") :to-equal t)
              (expect (remove-if-not (lambda (line)
                                       (search "SERVE_E2E_BG" line))
                                     output)
                      :to-be-null))))))))

(describe "machine serve stdio process"
  (it "serves one session from the current source"
    (let ((root (namestring (asdf:system-source-directory :nshell))))
      (%serve-e2e-check-session
       (append (list (current-sbcl-executable) "--noinform")
               (%asdf-bootstrap-forms root)
               (list "--eval" (%nshell-main-form '("--serve")))))))

  (it "serves one session from the built executable"
    (%serve-e2e-check-session (list (%json-golden-binary) "--serve")))
  (it "exits cleanly after background output and an approval refusal"
    (let ((program (list (%json-golden-binary) "--serve")))
      (dotimes (attempt 30)
        (host-kit:with-temporary-directory (directory)
          (let* ((bg (merge-pathnames "bg.txt" directory))
                 (path (sb-ext:native-namestring bg)))
            (with-open-file (out bg :direction :output :if-exists :supersede)
              (write-string "SERVE_E2E_BG" out))
            (multiple-value-bind (output exit-code stderr)
                (%serve-e2e-serve program directory
                                  (list (%serve-run 1 (format nil "cat ~A &" path))
                                        (%serve-run 2 "sleep 0.1")))
              (unless (equal stderr "")
                (error "attempt ~D stderr: ~S" (1+ attempt) stderr))
              (expect exit-code :to-equal 0)
              (expect (length output) :to-equal 2)
              (let ((first (json-kit:parse (first output)))
                    (second (json-kit:parse (second output))))
                (expect (json-at first "result" "ok") :to-equal t)
                (expect (json-at second "result" "error" "code")
                        :to-equal "E_NEEDS_APPROVAL")))))))))
