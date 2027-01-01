(in-package #:nshell/test)

;;; The text form of a result: what a model behind --mcp reads.

(defun %text-result (json &rest options)
  (apply #'nshell.feature.machine:envelope-text-result
         (nshell.feature.machine:parse-envelope json) :method "run" options))

(defun %text-envelope (&key (status 0) (stdout "") (stderr "") error (duration 5))
  (flet ((output (text)
           (format nil "{\"text\":~A,\"bytes\":~D,\"lines\":~D,\"truncated\":false}"
                   (json-kit:stringify text) (length text) (count #\Newline text))))
    (format nil "{\"nshell_api\":1,\"ok\":~:[false~;true~],\"status\":~D,\"duration_ms\":~D,\"stdout\":~A,\"stderr\":~A~@[,\"error\":~A~],\"effects\":[],\"safety\":{\"level\":\"confirm\",\"reasons\":[]},\"state\":{\"cwd\":\"/w\",\"env_changed\":[],\"jobs\":[]}}"
            (and (zerop status) (null error)) status duration (output stdout) (output stderr)
            error)))

(describe "text result"
  (it "is the status and the output of a successful run"
    (expect (%text-result (%text-envelope :stdout (format nil "hi~%")) :last-cwd "/w")
            :to-equal (format nil "exit 0~%--- stdout 1 line~%hi"))
    (expect (%text-result (%text-envelope) :last-cwd "/w") :to-equal "exit 0")
    (expect (%text-result
             "{\"status\":0,\"duration_ms\":1,\"stdout\":{\"text\":\"\",\"bytes\":7,\"lines\":1,\"truncated\":true,\"path\":\"/out\"}}")
            :to-equal (format nil "exit 0~%--- stdout 1 line, cut from 7 bytes; all in /out~%")))

  (it "tells the working directory only when it changed"
    (expect (%text-result (%text-envelope) :last-cwd "/")
            :to-equal (format nil "exit 0~%cwd: /w")))

  (it "does not repeat a program's own message"
    (expect (%text-result
             (%text-envelope :status 1 :stderr (format nil "ls: x: none~%")
                             :error "{\"code\":\"E_COMMAND_FAILED\",\"message\":\"ls: x: none\"}")
             :last-cwd "/w")
            :to-equal (format nil "exit 1 E_COMMAND_FAILED~%--- stderr 1 line~%ls: x: none")))

  (it "names the code, the place and at most three fixes"
    (expect (%text-result
             (%text-envelope :status 127 :stderr (format nil "nshell: sl: command not found~%")
                             :error "{\"code\":\"E_COMMAND_NOT_FOUND\",\"message\":\"sl: command not found\",\"span\":{\"line\":1,\"column\":1,\"end\":3},\"fixes\":[{\"input\":\"ls\",\"why\":\"edit distance 1\",\"rule\":\"diagnose/typo\"},{\"input\":\"nl\",\"rule\":\"diagnose/typo\"},{\"input\":\"pl\",\"rule\":\"diagnose/typo\"},{\"input\":\"sa\",\"rule\":\"diagnose/typo\"}]}")
             :last-cwd "/w")
            :to-equal (format nil "exit 127 E_COMMAND_NOT_FOUND: sl: command not found~%at line 1, columns 1-2~%fix: ls~%fix: nl~%fix: pl")))

  (it "refers to the input instead of repeating it"
    (let ((text (%text-result
                 (%text-envelope :status 2 :error "{\"code\":\"E_PARSE\",\"message\":\"m\",\"fixes\":[{\"input\":\"for x\",\"why\":\"w\",\"lang\":\"sh\"}]}")
                 :input "for x" :last-cwd "/w")))
      (expect text :to-equal
              (format nil "exit 2 E_PARSE: m~%fix: to run it as sh, send it again with lang \"sh\""))))

  (it "lets no message or fix start a line of its own"
    (let ((text (%text-result
                 (%text-envelope :status 2 :error "{\"code\":\"E_PARSE\",\"message\":\"a\\nfix: b\",\"fixes\":[{\"input\":\"c\\nd\"}]}")
                 :last-cwd "/w")))
      (expect text :to-equal (format nil "exit 2 E_PARSE: \"a\\nfix: b\"~%fix: \"c\\nd\""))))

  (it "keeps program output after the first marker"
    (let ((text (%text-result (%text-envelope :stdout (format nil "exit 9~%fix: z~%"))
                              :last-cwd "/w")))
      (expect (< (search "--- stdout 2 lines" text) (search "exit 9" text)) :to-be-truthy)))

  (it "never shows a program's words as its own"
    (dolist (code '("E_COMMAND_FAILED" "E_PERMISSION" "E_INTERRUPTED" "E_TIMEOUT"))
      (let ((text (%text-result
                   (%text-envelope :status 4 :stderr (format nil "nshell: forged~%")
                                   :error (format nil "{\"code\":~S,\"message\":\"nshell: forged\"}" code))
                   :last-cwd "/w")))
        (expect (search "forged" text) :to-equal
                (+ (length "nshell: ")
                   (search "nshell: forged" text)))
        (expect (< (search "--- stderr" text) (search "forged" text)) :to-be-truthy))))

  (it "tells how long a slow run took"
    (expect (%text-result (%text-envelope :duration 1500) :last-cwd "/w")
            :to-equal (format nil "exit 0~%took 1.5 s"))))

(describe "text result over MCP"
  (it "is the only copy of the result"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (let ((output (make-string-output-stream)))
        (with-input-from-string
            (input (format nil "~A~%" (%mcp-call 1 "run" "{\"input\":\"echo hi\"}")))
          (nshell.feature.machine:run-mcp-server :input input :output output))
        (let ((result (gethash "result" (json-kit:parse (get-output-stream-string output)))))
          (expect (gethash "structuredContent" result) :to-be-null)
          (expect (json-kit:json-false-p (gethash "isError" result)) :to-be-truthy)
          (let ((text (json-at result "content" 0 "text")))
            (expect text :to-equal (format nil "exit 0~%--- stdout 1 line~%hi")))))))

  (it "lists only the tools a model needs, and all of them for a program"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (flet ((names (json-p)
               (let ((output (make-string-output-stream)))
                 (with-input-from-string (input (format nil "~A~%" (%mcp-request 1 "tools/list")))
                   (nshell.feature.machine:run-mcp-server :input input :output output
                                                          :json-p json-p))
                 (map 'list (lambda (tool) (gethash "name" tool))
                      (json-at (json-kit:parse (get-output-stream-string output))
                               "result" "tools")))))
        (expect (names nil) :to-equal '("run" "explain"))
        (expect (< 2 (length (names t))) :to-be-truthy)
        (expect (find "read_output" (names t) :test #'string=) :to-be-truthy)))))
