(in-package #:nshell/test)

(defun %provider-event-field (event key)
  (cdr (assoc key (nshell.feature.assistant:assistant-model-event-payload event)
              :test #'string=)))

(defun %provider-proposal-command (event)
  (cdr (assoc "command" (%provider-event-field event "structured_output")
              :test #'string=)))

(defun %provider-read-log (path)
  (if (probe-file path) (uiop:read-file-string path) ""))

(defun %provider-count (needle text)
  (loop with start = 0
        for found = (search needle text :start2 start)
        while found count t do (setf start (1+ found))))

(defun %provider-status (boundary)
  (nshell.feature.assistant:assistant-boundary-status-snapshot boundary))

(defun %provider-start-reason (boundary)
  (nshell.feature.assistant:assistant-boundary-message
   (nshell.feature.assistant:assistant-boundary-start boundary)))

(describe "assistant-codex-adapter"
  (it "runs codex read-only in an empty directory and returns the proposal"
    (host-kit:with-temporary-directory (directory)
      (multiple-value-bind (script log)
          (write-fake-codex-script
           directory
           (list (fake-codex-json-line "{\"type\":\"thread.started\",\"thread_id\":\"t\"}")
                 (fake-codex-json-line "{\"type\":\"turn.started\"}")
                 (fake-codex-json-line
                  "{\"type\":\"item.completed\",\"item\":{\"id\":\"i\",\"type\":\"reasoning\",\"text\":\"hm\"}}")
                 (fake-codex-message-line +fake-proposal-json+)
                 +fake-codex-done-line+))
        (let* ((boundary (nshell.feature.assistant:make-assistant-codex-boundary
                          :command (namestring script)))
               (event (provider-test-run-turn boundary)))
          (expect :result :to-be (nshell.feature.assistant:assistant-model-event-kind event))
          (expect "ls -la" :to-equal (%provider-proposal-command event))
          (expect 21 :to-equal
                  (cdr (assoc "input_tokens" (%provider-event-field event "usage")
                              :test #'string=)))
          (let ((logged (%provider-read-log log)))
            (expect (search "--sandbox read-only" logged) :to-be-truthy)
            (expect (search "--ephemeral" logged) :to-be-truthy)
            (expect (search "--ignore-user-config" logged) :to-be-truthy)
            (expect (search "--output-schema" logged) :to-be-truthy)
            (expect (search "cwd-entries=0" logged) :to-be-truthy))))))

  (it "stops the turn and fails when codex reports a command, a file change or an MCP call"
    (dolist (item '("command_execution" "file_change" "mcp_tool_call"
                    "collab_tool_call" "web_search" "todo_list"))
      (host-kit:with-temporary-directory (directory)
        (let ((script (write-fake-codex-script
                       directory
                       (list (fake-codex-json-line
                              (format nil "{\"type\":\"item.started\",\"item\":{\"id\":\"i\",\"type\":\"~a\"}}"
                                      item))
                             (fake-codex-message-line +fake-proposal-json+)
                             +fake-codex-done-line+))))
          (let ((event (provider-test-run-turn
                        (nshell.feature.assistant:make-assistant-codex-boundary
                         :command (namestring script)))))
            (expect :stream-error :to-be
                    (nshell.feature.assistant:assistant-model-event-kind event))
            (expect (search item (%provider-event-field event "message")) :to-be-truthy))))))

  (it "treats turn.failed and error events as failures"
    (dolist (line '("{\"type\":\"turn.failed\",\"error\":{\"message\":\"quota exhausted\"}}"
                    "{\"type\":\"error\",\"message\":\"quota exhausted\"}"))
      (host-kit:with-temporary-directory (directory)
        (let* ((script (write-fake-codex-script
                        directory (list (fake-codex-json-line line))))
               (event (provider-test-run-turn
                       (nshell.feature.assistant:make-assistant-codex-boundary
                        :command (namestring script)))))
          (expect :stream-error :to-be
                  (nshell.feature.assistant:assistant-model-event-kind event))
          (expect (search "quota exhausted" (%provider-event-field event "message"))
                  :to-be-truthy)))))

  (it "asks once more when the reply does not match the schema, then fails"
    (host-kit:with-temporary-directory (directory)
      (multiple-value-bind (script log)
          (write-fake-codex-script
           directory
           (list (fake-codex-message-line "I would run ls")
                 +fake-codex-done-line+))
        (let ((event (provider-test-run-turn
                      (nshell.feature.assistant:make-assistant-codex-boundary
                       :command (namestring script)))))
          (expect :stream-error :to-be
                  (nshell.feature.assistant:assistant-model-event-kind event))
          (expect (search "after one retry" (%provider-event-field event "message"))
                  :to-be-truthy)
          (expect 2 :to-equal (%provider-count "cwd-entries=" (%provider-read-log log)))))))

  (it "accepts the second reply when the first does not match the schema"
    (host-kit:with-temporary-directory (directory)
      (let* ((counter (merge-pathnames "count" directory))
             (script (write-fake-codex-script
                      directory
                      (list (format nil "echo x >> '~a'" (namestring counter))
                            (format nil "if [ \"$(wc -l < '~a' | tr -d ' ')\" = 1 ]; then ~a; else ~a; fi"
                                    (namestring counter)
                                    (fake-codex-message-line "not json")
                                    (fake-codex-message-line +fake-proposal-json+))
                            +fake-codex-done-line+)))
             (event (provider-test-run-turn
                     (nshell.feature.assistant:make-assistant-codex-boundary
                      :command (namestring script)))))
        (expect :result :to-be (nshell.feature.assistant:assistant-model-event-kind event))
        (expect "ls -la" :to-equal (%provider-proposal-command event)))))

  (it "reports a missing codex executable at startup without trying another provider"
    (let ((boundary (nshell.feature.assistant:make-assistant-codex-boundary
                     :command "/nonexistent/nshell-codex")))
      (expect (search "executable" (%provider-start-reason boundary)) :to-be-truthy)
      (expect :unavailable :to-be (getf (%provider-status boundary) :state))))

  (it "kills the codex process when the turn is stopped"
    (host-kit:with-temporary-directory (directory)
      (let* ((pid-file (merge-pathnames "pid" directory))
             (script (write-fake-codex-script
                      directory
                      (list (format nil "echo $$ > '~a'" (namestring pid-file))
                            "sleep 30")))
             (boundary (nshell.feature.assistant:make-assistant-codex-boundary
                        :command (namestring script))))
        (nshell.feature.assistant:assistant-boundary-start boundary)
        (nshell.feature.assistant:assistant-boundary-request
         boundary 1 (nshell.feature.assistant:make-assistant-user-payload "x"))
        (loop repeat 200 until (probe-file pid-file) do (sleep 0.02))
        (let ((pid (parse-integer
                    (string-trim '(#\Newline #\Space) (uiop:read-file-string pid-file)))))
          (expect t :to-be (not (null (ignore-errors (sb-posix:kill pid 0) t))))
          (nshell.feature.assistant:assistant-boundary-stop boundary)
          (expect t :to-be
                  (loop repeat 100
                        thereis (or (null (ignore-errors (sb-posix:kill pid 0) t))
                                    (progn (sleep 0.05) nil)))))))))

(defun %provider-test-open-fd-count ()
  (loop for fd below 1024
        count (handler-case (sb-posix:fcntl fd sb-posix:f-getfd)
                (sb-posix:syscall-error () nil))))

(defun %provider-test-wait-until (predicate)
  (loop repeat 100
        thereis (or (funcall predicate) (progn (sleep 0.05) nil))))

(defun %provider-test-pid-in (file)
  "The pid written to FILE, or NIL while FILE holds none."
  (and (probe-file file)
       (parse-integer (uiop:read-file-string file) :junk-allowed t)))

(defun %provider-test-gone-p (pid)
  (null (ignore-errors (sb-posix:kill pid 0) t)))

(defun %provider-test-stubborn-descendant (pid-file)
  "Shell lines that leave a descendant holding stdout and ignoring SIGTERM."
  (list "(trap '' TERM; exec sleep 30) &"
        (format nil "echo $! > '~a'" (namestring pid-file))
        "wait"))

(defun %provider-test-outside-group-descendant (pid-file)
  "Shell lines that leave a descendant in its own process group holding the
script's stdin and stdout, so ending the script's group does not reach it."
  (list (format nil "bash -c 'set -m; sleep 30 <&0 & echo $! > \"$1\"; wait' bash '~a'"
                (namestring pid-file))))

(describe "assistant-sidecar-descriptors"
  (it "stopping a codex turn closes the pipe a stubborn descendant holds"
    (host-kit:with-temporary-directory (directory)
      (let* ((pid-file (merge-pathnames "pid" directory))
             (script (write-fake-codex-script
                      directory (%provider-test-stubborn-descendant pid-file)))
             (boundary (nshell.feature.assistant:make-assistant-codex-boundary
                        :command (namestring script))))
        (nshell.feature.assistant:assistant-boundary-start boundary)
        (let ((open-before (%provider-test-open-fd-count))
              (pid nil))
          (unwind-protect
               (progn
                 (nshell.feature.assistant:assistant-boundary-request
                  boundary 1 (nshell.feature.assistant:make-assistant-user-payload "x"))
                 (%provider-test-wait-until
                  (lambda () (setf pid (%provider-test-pid-in pid-file))))
                 (expect (integerp pid) :to-be-truthy)
                 (nshell.feature.assistant:assistant-boundary-stop boundary)
                 (expect t :to-be (%provider-test-wait-until
                                   (lambda () (%provider-test-gone-p pid))))
                 (expect t :to-be (%provider-test-wait-until
                                   (lambda () (<= (%provider-test-open-fd-count)
                                                  open-before)))))
            (when pid
              (ignore-errors (sb-posix:kill pid sb-unix:sigkill))))))))

  (it "a canceled version probe joins its reader before closing the stream"
    (host-kit:with-temporary-directory (directory)
      (let ((pid-file (merge-pathnames "pid" directory))
            (script (merge-pathnames "version" directory))
            (close-stream (symbol-function 'nshell.infrastructure.acl::%close-sidecar-stream))
            (open-before (%provider-test-open-fd-count))
            (reader-alive-at-close '())
            (pid nil))
        (with-open-file (stream script :direction :output)
          (format stream "#!/bin/sh~%~{~a~%~}" (%provider-test-stubborn-descendant pid-file)))
        (sb-posix:chmod (namestring script) #o700)
        (unwind-protect
             (with-temporary-function
                 ('nshell.infrastructure.acl::%close-sidecar-stream
                  (lambda (stream)
                    (push (some (lambda (thread)
                                  (and (equal (sb-thread:thread-name thread)
                                              "nshell assistant sidecar version reader")
                                       (sb-thread:thread-alive-p thread)))
                                (sb-thread:list-all-threads))
                          reader-alive-at-close)
                    (funcall close-stream stream)))
               (expect :timeout :to-be
                       (nth-value 1 (nshell.infrastructure.acl:run-sidecar-version-cancellable
                                     (namestring script)
                                     (lambda () (setf pid (%provider-test-pid-in pid-file))))))
               (expect (plusp (length reader-alive-at-close)) :to-be-truthy)
               (expect nil :to-equal (remove nil reader-alive-at-close))
               (expect t :to-be (%provider-test-wait-until
                                 (lambda () (%provider-test-gone-p pid))))
               (expect (<= (%provider-test-open-fd-count) open-before) :to-be-truthy))
          (when pid
            (ignore-errors (sb-posix:kill pid sb-unix:sigkill)))))))

  (it "stopping ends while a pipe nobody reads still holds unwritten input"
    (host-kit:with-temporary-directory (directory)
      (let* ((pid-file (merge-pathnames "pid" directory))
             (script (merge-pathnames "sidecar" directory))
             (state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
             (lock (nshell.feature.assistant::assistant-sidecar-state-write-lock state))
             (pid nil)
             (writer nil)
             (stopper nil))
        (with-open-file (stream script :direction :output)
          (format stream "#!/bin/sh~%~{~a~%~}"
                  (%provider-test-outside-group-descendant pid-file)))
        (sb-posix:chmod (namestring script) #o700)
        (unwind-protect
             (let ((handle (nshell.infrastructure.acl:spawn-sidecar
                            (namestring script) nil
                            :input :stream :output :stream :error :stream)))
               (%provider-test-wait-until
                (lambda () (setf pid (%provider-test-pid-in pid-file))))
               (expect pid :to-equal (sb-posix:getpgid pid))
               (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle
                     writer (sb-thread:make-thread
                             (lambda ()
                               (nshell.feature.assistant::%assistant-sidecar-write-item
                                state (nshell.feature.assistant::%make-assistant-write-item
                                       1 (make-string 1000000 :initial-element #\x))))
                             :name "nshell test sidecar writer")
                     (nshell.feature.assistant::assistant-sidecar-state-writer-thread state)
                     writer)
               (%provider-test-wait-until (lambda () (sb-thread:mutex-owner lock)))
               (sleep 0.2)
               (expect (sb-thread:thread-alive-p writer) :to-be-truthy)
               (setf stopper (sb-thread:make-thread
                              (lambda ()
                                (nshell.feature.assistant::%assistant-sidecar-stop-state state)
                                :stopped)))
               (expect :stopped :to-be
                       (sb-thread:join-thread stopper :timeout 10 :default :hung)))
          ;; Ending the descendant closes the read end, which releases a stuck close.
          (when pid
            (ignore-errors (sb-posix:kill pid sb-unix:sigkill)))
          (dolist (thread (list writer stopper))
            (when thread
              (ignore-errors (sb-thread:join-thread thread :timeout 5 :default nil))))))))

  (it "stopping during the version probe ends a sidecar that ignores SIGTERM"
    (host-kit:with-temporary-directory (directory)
      (let ((pid-file (merge-pathnames "pid" directory))
            (script (merge-pathnames "sidecar" directory))
            (pid nil))
        (with-open-file (stream script :direction :output)
          (format stream "#!/bin/sh~%trap '' TERM~%echo $$ > '~a'~%exec sleep 30~%"
                  (namestring pid-file)))
        (sb-posix:chmod (namestring script) #o700)
        (let ((boundary (nshell.feature.assistant:make-assistant-sidecar-boundary
                         :command (namestring script))))
          (unwind-protect
               (progn
                 (nshell.feature.assistant:assistant-boundary-start boundary)
                 (%provider-test-wait-until
                  (lambda () (setf pid (%provider-test-pid-in pid-file))))
                 (expect (integerp pid) :to-be-truthy)
                 (nshell.feature.assistant:assistant-boundary-stop boundary)
                 (expect t :to-be (%provider-test-wait-until
                                   (lambda () (%provider-test-gone-p pid)))))
            (when pid
              (ignore-errors (sb-posix:kill pid sb-unix:sigkill))))))))

  (it "a stopped codex turn ends its worker when a descendant outside the group holds stdout"
    (host-kit:with-temporary-directory (directory)
      (let* ((pid-file (merge-pathnames "pid" directory))
             (script (write-fake-codex-script
                      directory (%provider-test-outside-group-descendant pid-file)))
             (boundary (nshell.feature.assistant:make-assistant-codex-boundary
                        :command (namestring script)))
             (workers (lambda ()
                        (count-if (lambda (thread)
                                    (equal (sb-thread:thread-name thread)
                                           "nshell assistant provider turn"))
                                  (sb-thread:list-all-threads))))
             (workers-before (funcall workers))
             (pid nil))
        (nshell.feature.assistant:assistant-boundary-start boundary)
        (unwind-protect
             (progn
               (nshell.feature.assistant:assistant-boundary-request
                boundary 1 (nshell.feature.assistant:make-assistant-user-payload "x"))
               (%provider-test-wait-until
                (lambda () (setf pid (%provider-test-pid-in pid-file))))
               (expect pid :to-equal (sb-posix:getpgid pid))
               (nshell.feature.assistant:assistant-boundary-stop boundary)
               (expect t :to-be (%provider-test-wait-until
                                 (lambda () (<= (funcall workers) workers-before)))))
          (when pid
            (ignore-errors (sb-posix:kill pid sb-unix:sigkill)))))))

  (it "stopping closes the sidecar streams under the write lock"
    (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
           (lock (nshell.feature.assistant::assistant-sidecar-state-write-lock state))
           (held '()))
      (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) :fixture)
      (with-temporary-function
          ('nshell.infrastructure.acl:stop-sidecar
           (lambda (handle)
             (declare (ignore handle))
             (push (sb-thread:holding-mutex-p lock) held)))
        (nshell.feature.assistant::%assistant-sidecar-stop-state state))
      (expect '(t) :to-equal held)))

  (it "stopping still stops the sidecar when the write lock stays taken"
    (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
           (lock (nshell.feature.assistant::assistant-sidecar-state-write-lock state))
           (taken (sb-thread:make-semaphore))
           (release (sb-thread:make-semaphore))
           (stopped '())
           (writer (sb-thread:make-thread
                    (lambda ()
                      (sb-thread:with-mutex (lock)
                        (sb-thread:signal-semaphore taken)
                        (sb-thread:wait-on-semaphore release :timeout 10))))))
      (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) :fixture)
      (unwind-protect
           (progn
             (sb-thread:wait-on-semaphore taken)
             (with-temporary-function
                 ('nshell.infrastructure.acl:stop-sidecar
                  (lambda (handle)
                    (push (list handle (sb-thread:holding-mutex-p lock)) stopped)))
               (nshell.feature.assistant::%assistant-sidecar-stop-state state))
             (expect '((:fixture nil)) :to-equal stopped))
        (sb-thread:signal-semaphore release)
        (sb-thread:join-thread writer)))))

(describe "assistant-ollama-adapter"
  (it "asks Ollama without tools and returns the proposal"
    (with-repl-test-state
      (with-fake-http-server
          (server (fake-ollama-handler
                   :chat-responses (list (fake-ollama-chat-response +fake-proposal-json+))))
        (nshell.feature.assistant:set-assistant-setting "host" (fake-http-server-url server))
        (nshell.feature.assistant:set-assistant-setting "model" "qwen3")
        (let ((event (provider-test-run-turn
                      (nshell.feature.assistant:make-assistant-configured-ollama-boundary))))
          (expect :result :to-be (nshell.feature.assistant:assistant-model-event-kind event))
          (expect "ls -la" :to-equal (%provider-proposal-command event))
          (expect 7 :to-equal
                  (cdr (assoc "output_tokens" (%provider-event-field event "usage")
                              :test #'string=))))
        (expect 1 :to-equal (length (fake-http-server-requests-to server "GET" "/api/version")))
        (expect 1 :to-equal (length (fake-http-server-requests-to server "GET" "/api/tags")))
        (let* ((chats (fake-http-server-requests-to server "POST" "/api/chat"))
               (body (json-kit:parse (third (first chats)) :object-type :alist)))
          (expect 1 :to-equal (length chats))
          (expect nil :to-be (assoc "tools" body :test #'string=))
          (expect "qwen3" :to-equal (cdr (assoc "model" body :test #'string=)))
          (expect t :to-be (not (null (assoc "format" body :test #'string=))))))))

  (it "rejects a reply that carries tool_calls without asking again"
    (with-repl-test-state
      (with-fake-http-server
          (server (fake-ollama-handler
                   :chat-responses (list (fake-ollama-chat-response
                                          +fake-proposal-json+ :tool-calls t))))
        (nshell.feature.assistant:set-assistant-setting "host" (fake-http-server-url server))
        (nshell.feature.assistant:set-assistant-setting "model" "qwen3")
        (let ((event (provider-test-run-turn
                      (nshell.feature.assistant:make-assistant-configured-ollama-boundary))))
          (expect :stream-error :to-be
                  (nshell.feature.assistant:assistant-model-event-kind event))
          (expect (search "tool_calls" (%provider-event-field event "message")) :to-be-truthy)
          (expect 1 :to-equal
                  (length (fake-http-server-requests-to server "POST" "/api/chat")))))))

  (it "asks once more when the reply does not match the schema, then fails"
    (with-repl-test-state
      (with-fake-http-server
          (server (fake-ollama-handler
                   :chat-responses (list (fake-ollama-chat-response "sure, ls"))))
        (nshell.feature.assistant:set-assistant-setting "host" (fake-http-server-url server))
        (nshell.feature.assistant:set-assistant-setting "model" "qwen3")
        (let ((event (provider-test-run-turn
                      (nshell.feature.assistant:make-assistant-configured-ollama-boundary))))
          (expect :stream-error :to-be
                  (nshell.feature.assistant:assistant-model-event-kind event))
          (expect 2 :to-equal
                  (length (fake-http-server-requests-to server "POST" "/api/chat")))))))

  (it "refuses to start without a model, with a missing model, or without a server"
    (with-repl-test-state
      (with-fake-http-server (server (fake-ollama-handler))
        (nshell.feature.assistant:set-assistant-setting "host" (fake-http-server-url server))
        (let ((boundary (nshell.feature.assistant:make-assistant-configured-ollama-boundary)))
          (expect (search "ai set model" (%provider-start-reason boundary)) :to-be-truthy))
        (nshell.feature.assistant:set-assistant-setting "model" "absent")
        (let ((boundary (nshell.feature.assistant:make-assistant-configured-ollama-boundary)))
          (expect (search "ollama pull absent" (%provider-start-reason boundary))
                  :to-be-truthy)))
      (nshell.feature.assistant:set-assistant-setting "model" "qwen3")
      (nshell.feature.assistant:set-assistant-setting "host" "http://127.0.0.1:1")
      (let ((boundary (nshell.feature.assistant:make-assistant-configured-ollama-boundary)))
        (expect (search "cannot reach" (%provider-start-reason boundary)) :to-be-truthy))))

  (it "refuses a server that does not answer /api/version like Ollama"
    (with-repl-test-state
      (with-fake-http-server
          (server (lambda (method path body)
                    (declare (ignore method path body))
                    (values 200 "{\"hello\":1}")))
        (nshell.feature.assistant:set-assistant-setting "host" (fake-http-server-url server))
        (nshell.feature.assistant:set-assistant-setting "model" "qwen3")
        (let ((boundary (nshell.feature.assistant:make-assistant-configured-ollama-boundary)))
          (expect (search "did not answer like Ollama" (%provider-start-reason boundary))
                  :to-be-truthy))))))

(describe "assistant-provider-dispatch"
  (it "uses the selected adapter and never falls back to another one"
    (with-repl-test-state
      (let* ((claude-starts 0)
             (claude (nshell.feature.assistant:make-assistant-model-boundary
                      :start-fn (lambda () (incf claude-starts) t)
                      :request-fn (lambda (generation payload)
                                    (declare (ignore generation payload)) t)
                      :poll-fn (lambda (generation)
                                 (declare (ignore generation)) (values nil nil))
                      :stop-fn (lambda () t)
                      :status-fn (lambda () (list :state :ready))))
             (codex (nshell.feature.assistant:make-assistant-codex-boundary
                     :command "/nonexistent/nshell-codex"))
             (boundary (nshell.feature.assistant:make-assistant-provider-boundary
                        :claude-boundary claude :codex-boundary codex)))
        (expect :ok :to-be (nshell.feature.assistant:assistant-boundary-status
                            (nshell.feature.assistant:assistant-boundary-start boundary)))
        (expect 1 :to-equal claude-starts)
        (nshell.feature.assistant:set-assistant-setting "provider" "codex")
        (expect (search "executable" (%provider-start-reason boundary)) :to-be-truthy)
        (expect 1 :to-equal claude-starts)
        (expect :codex :to-be (getf (%provider-status boundary) :provider)))))

  (it "stops the adapter it switches away from"
    (with-repl-test-state
      (let* ((claude-stops 0)
             (claude (nshell.feature.assistant:make-assistant-model-boundary
                      :start-fn (lambda () t)
                      :request-fn (lambda (generation payload)
                                    (declare (ignore generation payload)) t)
                      :poll-fn (lambda (generation)
                                 (declare (ignore generation)) (values nil nil))
                      :stop-fn (lambda () (incf claude-stops) t)
                      :status-fn (lambda () (list :state :ready))))
             (codex (nshell.feature.assistant:make-assistant-model-boundary
                     :start-fn (lambda () t)
                     :request-fn (lambda (generation payload)
                                   (declare (ignore generation payload)) t)
                     :poll-fn (lambda (generation)
                                (declare (ignore generation)) (values nil nil))
                     :stop-fn (lambda () t)
                     :status-fn (lambda () (list :state :ready))))
             (boundary (nshell.feature.assistant:make-assistant-provider-boundary
                        :claude-boundary claude :codex-boundary codex)))
        (nshell.feature.assistant:assistant-boundary-start boundary)
        (expect 0 :to-equal claude-stops)
        (nshell.feature.assistant:set-assistant-setting "provider" "codex")
        (nshell.feature.assistant:assistant-boundary-start boundary)
        (expect 1 :to-equal claude-stops))))

  (it "sends nothing to codex while NSHELL_AI_DISABLE is set"
    (with-repl-test-state
      (host-kit:with-temporary-directory (directory)
        (multiple-value-bind (script log)
            (write-fake-codex-script
             directory
             (list (fake-codex-message-line +fake-proposal-json+) +fake-codex-done-line+))
          (nshell.feature.assistant:set-assistant-setting "provider" "codex")
          (%provider-with-environment
           "NSHELL_AI_DISABLE" "1"
           (lambda ()
             (let ((boundary (nshell.feature.assistant:make-assistant-provider-boundary
                              :codex-boundary
                              (nshell.feature.assistant:make-assistant-codex-boundary
                               :command (namestring script)))))
               (let ((started (nshell.feature.assistant:assistant-boundary-start boundary)))
                 (expect :unavailable :to-be
                         (nshell.feature.assistant:assistant-boundary-status started))
                 (expect (search "NSHELL_AI_DISABLE"
                                 (nshell.feature.assistant:assistant-boundary-message started))
                         :to-be-truthy))
               (expect nil :to-be
                       (eq :ok
                           (nshell.feature.assistant:assistant-boundary-status
                            (nshell.feature.assistant:assistant-boundary-request
                             boundary 1
                             (nshell.feature.assistant:make-assistant-user-payload
                              "list files")))))
               (let ((status (%provider-status boundary)))
                 (expect :unavailable :to-be (getf status :state))
                 (expect (search "NSHELL_AI_DISABLE" (getf status :reason)) :to-be-truthy))
               (sleep 0.3)
               (expect "" :to-equal (%provider-read-log log)))))))))

  (it "sends nothing to Ollama while NSHELL_AI_DISABLE is set"
    (with-repl-test-state
      (with-fake-http-server
          (server (fake-ollama-handler
                   :chat-responses (list (fake-ollama-chat-response +fake-proposal-json+))))
        (nshell.feature.assistant:set-assistant-setting "provider" "ollama")
        (nshell.feature.assistant:set-assistant-setting "host" (fake-http-server-url server))
        (nshell.feature.assistant:set-assistant-setting "model" "qwen3")
        (%provider-with-environment
         "NSHELL_AI_DISABLE" "1"
         (lambda ()
           (let* ((boundary (nshell.feature.assistant:make-assistant-provider-boundary))
                  (started (nshell.feature.assistant:assistant-boundary-start boundary)))
             (expect :unavailable :to-be
                     (nshell.feature.assistant:assistant-boundary-status started))
             (expect (search "NSHELL_AI_DISABLE"
                             (nshell.feature.assistant:assistant-boundary-message started))
                     :to-be-truthy)
             (expect nil :to-be
                     (eq :ok
                         (nshell.feature.assistant:assistant-boundary-status
                          (nshell.feature.assistant:assistant-boundary-request
                           boundary 1
                           (nshell.feature.assistant:make-assistant-user-payload
                            "list files")))))
             (sleep 0.3)
             (dolist (path '("/api/version" "/api/tags"))
               (expect 0 :to-equal
                       (length (fake-http-server-requests-to server "GET" path))))
             (expect 0 :to-equal
                     (length (fake-http-server-requests-to server "POST" "/api/chat")))))))))

  (it "reports an unknown NSHELL_AI_PROVIDER instead of choosing a provider"
    (with-repl-test-state
      (%provider-with-environment
       "NSHELL_AI_PROVIDER" "gpt"
       (lambda ()
         (let ((boundary (nshell.feature.assistant:make-assistant-provider-boundary)))
           (expect (search "not a provider" (%provider-start-reason boundary)) :to-be-truthy)
           (expect :unavailable :to-be (getf (%provider-status boundary) :state)))))))

  (it "shows a provider's destination until it finishes a turn"
    (with-repl-test-state
      (let ((nshell.feature.assistant:*assistant-announced-providers* nil))
        (expect (search "claude-code → Anthropic"
                        (nshell.feature.assistant:assistant-provider-notice))
                :to-be-truthy)
        (let* ((event (nshell.feature.assistant:make-assistant-model-event 1 :result nil))
               (claude (nshell.feature.assistant:make-assistant-model-boundary
                        :start-fn (lambda () t)
                        :request-fn (lambda (generation payload)
                                      (declare (ignore generation payload)) t)
                        :poll-fn (lambda (generation)
                                   (declare (ignore generation)) (values event t))
                        :stop-fn (lambda () t)
                        :status-fn (lambda () (list :state :ready))))
               (boundary (nshell.feature.assistant:make-assistant-provider-boundary
                          :claude-boundary claude)))
          (nshell.feature.assistant:assistant-boundary-poll boundary 1))
        (expect nil :to-be (nshell.feature.assistant:assistant-provider-notice))
        (expect (search "codex → OpenAI"
                        (nshell.feature.assistant:assistant-provider-notice :codex))
                :to-be-truthy))))

  (it "warns about codex reading files in the switch notice"
    (expect (search "read files" (nshell.feature.assistant:assistant-provider-switch-notice :codex))
            :to-be-truthy)
    (expect nil :to-be
            (search "read files"
                    (nshell.feature.assistant:assistant-provider-switch-notice :ollama)))))

(describe "assistant-provider-check"
  (it "reports every check for codex and for Ollama"
    (with-repl-test-state
      (with-fake-http-server (server (fake-ollama-handler))
        (nshell.feature.assistant:set-assistant-setting "host" (fake-http-server-url server))
        (nshell.feature.assistant:set-assistant-setting "model" "qwen3")
        (let ((result (nshell.feature.assistant:assistant-provider-check :ollama)))
          (expect t :to-be (getf result :ok-p))
          (expect '("/api/version" "model") :to-equal
                  (mapcar #'first (getf result :checks))))
        (nshell.feature.assistant:set-assistant-setting "model" "absent")
        (let ((result (nshell.feature.assistant:assistant-provider-check :ollama)))
          (expect nil :to-be (getf result :ok-p))))))

  (it "reports the claude-code isolation arguments"
    (let ((result (nshell.feature.assistant:assistant-provider-check :claude-code)))
      (expect t :to-be (not (null (find "arguments" (getf result :checks)
                                        :key #'first :test #'string=)))))))
