;;; `nshell --serve` (task P4-1): JSON Lines on standard input and output, one
;;; machine session whose shell state and background jobs continue across
;;; requests.  The protocol tests drive RUN-SERVE-SERVER in process; every
;;; ordinary response is an envelope checked against
;;; docs/design/conformance/envelope.schema.json with the helpers of
;;; test-machine-envelope.lisp.

(in-package #:nshell/test)

(defun %serve-json (value)
  (json-kit:stringify value))

(defun %serve-request (id method &optional params)
  (format nil "{\"id\":~A,\"method\":~A~@[,\"params\":~A~]}"
          (%serve-json id) (%serve-json method) params))

(defun %serve-run (id input &optional timeout)
  (%serve-request id "run"
                  (format nil "{\"input\":~A~@[,\"timeout\":~A~]}"
                          (%serve-json input) timeout)))

(defun %serve-exchange (&rest lines)
  "Run the server on LINES and return every response line, parsed."
  (let ((output (make-string-output-stream)))
    (with-input-from-string (input (format nil "~{~A~%~}" lines))
      (expect (nshell.feature.machine:run-serve-server :input input :output output)
              :to-equal 0))
    (with-input-from-string (stream (get-output-stream-string output))
      (loop for line = (read-line stream nil nil)
            while line
            collect (json-kit:parse line)))))

(defun %serve-reply (messages id)
  (find id messages :key (lambda (message) (gethash "id" message)) :test #'equal))

(defun %serve-envelope (message)
  "Return MESSAGE's result envelope after checking it against the schema."
  (let ((envelope (gethash "result" message)))
    (expect (machine-envelope-failures envelope) :to-be-null)
    envelope))

(defun %serve-top-error (message)
  "Return MESSAGE's top-level error object after checking its shape."
  (expect (gethash "result" message) :to-be-null)
  (let ((error (gethash "error" message)))
    (expect (hash-table-p error) :to-be-truthy)
    error))

(defun %serve-fd-stream (fd direction)
  (sb-sys:make-fd-stream fd
                         :input (eq direction :input)
                         :output (eq direction :output)
                         :element-type 'character
                         :external-format :utf-8
                         :buffering :full
                         :auto-close t))

(defun %serve-open-session ()
  "Start RUN-SERVE-SERVER on pipes; return the server thread and the client's
input and output streams."
  (multiple-value-bind (input-read input-write) (sb-posix:pipe)
    (let ((server-input (%serve-fd-stream input-read :input))
          (client-input (%serve-fd-stream input-write :output)))
      (multiple-value-bind (output-read output-write) (sb-posix:pipe)
        (let ((server-output (%serve-fd-stream output-write :output))
              (client-output (%serve-fd-stream output-read :input)))
          (let ((thread
                  (sb-thread:make-thread
                   (lambda ()
                     (unwind-protect
                          (nshell.feature.machine:run-serve-server
                           :input server-input :output server-output)
                       (ignore-errors (close server-input))
                       (ignore-errors (close server-output))))
                   :name "serve test server")))
            (values thread client-input client-output)))))))

(defmacro with-serve-session ((input output) &body body)
  (let ((thread (gensym "THREAD")))
    `(multiple-value-bind (,thread ,input ,output) (%serve-open-session)
       (unwind-protect
            (progn ,@body)
         (ignore-errors (close ,input))
         (sb-thread:join-thread ,thread :default nil :timeout 10)
         (ignore-errors (close ,output))))))

(defun %serve-session-send (client-input client-output line)
  (write-line line client-input)
  (finish-output client-input)
  (let ((response (read-line client-output nil nil)))
    (expect (stringp response) :to-be-truthy)
    (json-kit:parse response)))

;;; Background output that arrives in pieces, through a FIFO a background `cat'
;;; reads: the pieces reach the output sink as separate writes.

(defun %serve-open-fifo-writer (path)
  "Open the FIFO at PATH for writing once a reader has it open."
  (loop repeat 200
        do (handler-case
               (return-from %serve-open-fifo-writer
                 (%serve-fd-stream
                  (sb-posix:open path (logior sb-posix:o-wronly sb-posix:o-nonblock))
                  :output))
             (sb-posix:syscall-error () (sleep 0.05))))
  (error "no reader opened ~A" path))

(defun %serve-fifo-write (stream text)
  (write-string text stream)
  (finish-output stream))

(defun %serve-read-output-text (input output session seq stream-name id &key (offset 0))
  "Return the text and total byte count of a read_output reply."
  (let* ((reply (%serve-session-send
                 input output
                 (%serve-request
                  id "read_output"
                  (format nil "{\"id\":~A,\"seq\":~D,\"stream\":~A,\"offset\":~D}"
                          (%serve-json session) seq (%serve-json stream-name) offset))))
         (value (json-at reply "result" "value")))
    (if (hash-table-p value)
        (values (gethash "text" value) (gethash "bytes" value))
        (values nil 0))))

(defun %serve-wait-for-output (input output session seq stream-name expected id)
  "Poll read_output until the saved text equals EXPECTED; return the last text."
  (let ((text nil))
    (loop for attempt below 200
          do (setf text (%serve-read-output-text input output session seq stream-name
                                                  (+ id attempt)))
             (when (equal text expected) (return))
             (sleep 0.05))
    text))

(defmacro with-serve-fifo ((path) &body body)
  `(host-kit:with-temporary-directory (directory)
     (let ((,path (format nil "~A/pipe"
                          (string-right-trim "/" (sb-ext:native-namestring directory)))))
       (sb-posix:mkfifo ,path #o600)
       ,@body)))

(describe "machine serve protocol"
  (it "answers every machine method and keeps request errors at top level"
    (with-json-cache-home (root)
      (declare (ignore root))
      (let* ((messages
               (%serve-exchange
                (%serve-request 1 "initialize")
                (%serve-run 2 "echo hi")
                (%serve-request 3 "explain" "{\"input\":\"ls | grep foo\"}")
                (%serve-request 4 "complete" "{\"input\":\"ech\"}")
                (%serve-request 5 "state")
                (%serve-request 6 "history")
                (%serve-request 7 "help" "{\"topic\":\"cd\"}")
                (%serve-request 8 "query" "{\"query\":\"(?- (job ?i ?s ?p ?c))\",\"limit\":1}")
                (%serve-request 9 "read_output" "{\"id\":\"s_zzzzzz\"}")
                (%serve-request 10 "policy")
                (%serve-request 11 "run" "{}")
                (%serve-request 12 "nope")
                "{not json"
                "[]"
                (%serve-run 15 "cd /tmp")))
             (initialize (%serve-envelope (nth 0 messages)))
             (run (%serve-envelope (nth 1 messages)))
             (session (json-at initialize "value" "session" "id")))
        (expect (length messages) :to-equal 15)
        (expect (coerce (json-at initialize "value" "methods") 'list)
                :to-equal nshell.feature.machine:*machine-methods*)
        (expect (stringp session) :to-be-truthy)
        (expect (json-at run "ok") :to-equal t)
        (expect (json-at run "stdout" "text") :to-equal (format nil "hi~%"))
        (expect (json-at run "session") :to-equal session)
        (expect (json-at run "seq") :to-equal 1)
        (expect (json-at (%serve-envelope (nth 2 messages)) "forms" 0 "kind")
                :to-equal "syntax")
        (expect (find "echo"
                      (json-at (%serve-envelope (nth 3 messages))
                               "value" "candidates")
                      :key (lambda (candidate) (gethash "text" candidate))
                      :test #'equal)
                :to-be-truthy)
        (let ((state (%serve-envelope (nth 4 messages))))
          (expect (json-at state "value" "session" "id") :to-equal session)
          (expect (json-at state "value" "session" "seq") :to-equal 1)
          (expect (json-at state "value" "last_status") :to-equal 0))
        (expect (json-at (%serve-envelope (nth 5 messages))
                         "value" "entries" 0 "input")
                :to-equal "echo hi")
        (expect (search "cd"
                        (json-at (%serve-envelope (nth 6 messages))
                                 "value" "text"))
                :to-be-truthy)
        (expect (json-at (%serve-envelope (nth 7 messages)) "ok") :to-equal t)
        (expect (length (json-at (%serve-envelope (nth 7 messages)) "value")) :to-equal 0)
        (expect (json-at (%serve-envelope (nth 8 messages)) "error" "code")
                :to-equal "E_PERMISSION")
        (expect (json-at (%serve-envelope (nth 9 messages)) "ok")
                :to-equal t)
        ;; A method argument error is a request-level failure for --serve.
        (expect (gethash "code" (%serve-top-error (nth 10 messages)))
                :to-equal "E_PROTOCOL")
        (expect (gethash "code" (%serve-top-error (nth 11 messages)))
                :to-equal "E_PROTOCOL")
        (expect (json-kit:json-null-p (gethash "id" (nth 12 messages)))
                :to-be-truthy)
        (expect (gethash "code" (%serve-top-error (nth 12 messages)))
                :to-equal "E_PROTOCOL")
        (expect (json-kit:json-null-p (gethash "id" (nth 13 messages)))
                :to-be-truthy)
        (expect (gethash "code" (%serve-top-error (nth 13 messages)))
                :to-equal "E_PROTOCOL")
        ;; A command that needs approval fails in the result envelope.
        (let ((refused (%serve-envelope (nth 14 messages))))
          (expect (json-at refused "ok") :to-equal json-kit:+json-false+)
          (expect (json-at refused "error" "code") :to-equal "E_NEEDS_APPROVAL")))))

  (it "keeps shell state and answers requests in order"
    (with-json-cache-home (root)
      (declare (ignore root))
      (let* ((messages
               (%serve-exchange
                (%serve-run 1 "TZ=UTC")
                (%serve-run 2 "echo $TZ")
                (%serve-run 3 "echo first")
                (%serve-run 4 "echo second")))
             (envelopes (mapcar #'%serve-envelope messages)))
        (expect (json-at (nth 0 envelopes) "stdout" "text") :to-equal "")
        (expect (json-at (nth 1 envelopes) "stdout" "text")
                :to-equal (format nil "UTC~%"))
        (expect (json-at (nth 2 envelopes) "stdout" "text")
                :to-equal (format nil "first~%"))
        (expect (json-at (nth 3 envelopes) "stdout" "text")
                :to-equal (format nil "second~%"))
        (expect (mapcar (lambda (envelope) (json-at envelope "seq"))
                        envelopes)
                :to-equal '(1 2 3 4))
        (expect (length (remove-duplicates
                         (mapcar (lambda (envelope) (json-at envelope "session"))
                                 envelopes)
                         :test #'equal))
                :to-equal 1))))

  (it "keeps background job output off the protocol and serves it via read_output"
    (with-json-cache-home (root)
      (declare (ignore root))
      (host-kit:with-temporary-directory (directory)
        (let ((path (format nil "~A/bg.txt"
                            (string-right-trim
                             "/" (sb-ext:native-namestring directory)))))
          (with-open-file (out path :direction :output :if-exists :supersede)
            (write-string "BG-SERVE-MARK" out))
          (with-serve-session (input output)
            (let* ((initialize (%serve-session-send
                                input output (%serve-request 1 "initialize")))
                   (session (json-at initialize "result" "value" "session" "id"))
                   (run (%serve-session-send
                         input output
                         (%serve-run 2 (format nil "ls ~A &" path))))
                   (text nil))
              (expect (json-at run "result" "ok") :to-equal t)
              (expect (json-at run "result" "stdout" "text") :to-equal "")
              (loop for attempt below 200
                    do (let* ((reply
                                (%serve-session-send
                                 input output
                                 (%serve-request
                                  (+ 100 attempt) "read_output"
                                  (format nil "{\"id\":~A,\"seq\":1}"
                                          (%serve-json session)))))
                              (value (json-at reply "result" "value")))
                         (when (hash-table-p value)
                           (setf text (gethash "text" value)))
                         (when (and text (search "bg.txt" text))
                           (return)))
                       (sleep 0.05))
              (expect text :to-be-truthy)
              (expect (search "bg.txt" text) :to-be-truthy)))))))
  (it "cleans background output over the whole text, not per read fragment"
    (with-json-cache-home (root)
      (declare (ignore root))
      (with-serve-fifo (fifo)
        (with-serve-session (input output)
          (let* ((initialize (%serve-session-send
                              input output (%serve-request 1 "initialize")))
                 (session (json-at initialize "result" "value" "session" "id"))
                 (run (%serve-session-send
                       input output (%serve-run 1 (format nil "cat ~A &" fifo))))
                 (writer (%serve-open-fifo-writer fifo)))
            (expect (json-at run "result" "ok") :to-equal t)
            (unwind-protect
                 (progn
                   (%serve-fifo-write writer (format nil "abc~C" #\Return))
                   (sleep 0.5)
                   (%serve-fifo-write writer (format nil "def~C~C[3" #\Newline #\Escape))
                   (sleep 0.5)
                   (%serve-fifo-write writer (format nil "1mred~%")))
              (close writer))
            (expect (%serve-wait-for-output input output session 1 "stdout"
                                            (format nil "def~%red~%") 100)
                    :to-equal (format nil "def~%red~%")))))))

  (it "saves background standard error to the run's stderr file"
    (with-json-cache-home (root)
      (declare (ignore root))
      (host-kit:with-temporary-directory (directory)
        (let ((missing (format nil "~A/missing-serve-file"
                               (string-right-trim
                                "/" (sb-ext:native-namestring directory)))))
          (with-serve-session (input output)
            (let* ((initialize (%serve-session-send
                                input output (%serve-request 1 "initialize")))
                   (session (json-at initialize "result" "value" "session" "id"))
                   (run (%serve-session-send
                         input output (%serve-run 2 (format nil "cat ~A &" missing))))
                   (text nil))
              (expect (json-at run "result" "stderr" "text") :to-equal "")
              (loop for attempt below 200
                    do (setf text (%serve-read-output-text input output session 1
                                                           "stderr" (+ 100 attempt)))
                       (when (search "missing-serve-file" (or text "")) (return))
                       (sleep 0.05))
              (expect (search "missing-serve-file" text) :to-be-truthy)))))))

  (it "appends background output after a foreground output that was cut"
    (with-json-cache-home (root)
      (declare (ignore root))
      (with-serve-fifo (fifo)
        (let ((big (format nil "~A.big" fifo)))
          (with-open-file (out big :direction :output :if-exists :supersede)
            (loop for n from 1 to 5000 do (format out "row ~D~%" n)))
          (with-serve-session (input output)
            (let* ((initialize (%serve-session-send
                                input output (%serve-request 1 "initialize")))
                   (session (json-at initialize "result" "value" "session" "id"))
                   (run (%serve-session-send
                         input output
                         (%serve-run 2 (format nil "cat ~A &~%cat ~A" fifo big))))
                   (writer (%serve-open-fifo-writer fifo))
                   (expected (format nil "row 5000~%mark~%")))
              (expect (json-at run "result" "stdout" "truncated") :to-equal t)
              (unwind-protect
                   (%serve-fifo-write writer (format nil "late~Cmark~%" #\Return))
                (close writer))
              (let ((tail nil))
                (loop for attempt below 200
                      do (multiple-value-bind (text bytes)
                             (%serve-read-output-text input output session 1 "stdout"
                                                      (+ 100 (* 2 attempt)))
                           (declare (ignore text))
                           (setf tail (%serve-read-output-text
                                       input output session 1 "stdout"
                                       (+ 101 (* 2 attempt))
                                       :offset (max 0 (- bytes (length expected))))))
                         (when (equal tail expected) (return))
                         (sleep 0.05))
                (expect tail :to-equal expected))))))))

  (it "shows an unfinished background line and completes it when the rest arrives"
    (with-json-cache-home (root)
      (declare (ignore root))
      (with-serve-fifo (fifo)
        (with-serve-session (input output)
          (let* ((initialize (%serve-session-send
                              input output (%serve-request 1 "initialize")))
                 (session (json-at initialize "result" "value" "session" "id"))
                 (run (%serve-session-send
                       input output (%serve-run 2 (format nil "cat ~A &" fifo))))
                 (writer (%serve-open-fifo-writer fifo)))
            (expect (json-at run "result" "ok") :to-equal t)
            (unwind-protect
                 (progn
                   (%serve-fifo-write writer (format nil "first~%par"))
                   (expect (%serve-wait-for-output input output session 1 "stdout"
                                                   (format nil "first~%par") 100)
                           :to-equal (format nil "first~%par"))
                   (%serve-fifo-write writer (format nil "tial~Cdone~%par" #\Return))
                   (expect (%serve-wait-for-output input output session 1 "stdout"
                                                   (format nil "first~%done~%par") 400)
                           :to-equal (format nil "first~%done~%par")))
              (close writer))
            (expect (%serve-wait-for-output input output session 1 "stdout"
                                            (format nil "first~%done~%par") 700)
                    :to-equal (format nil "first~%done~%par"))))))))
