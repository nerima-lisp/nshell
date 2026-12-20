(in-package #:nshell/test)

;;; Fake AI providers for the adapter tests.  Nothing here reaches a real
;;; service: the codex fake is a shell script that prints fixed JSON lines,
;;; and the Ollama fake is a loopback HTTP server that answers from a table.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-bsd-sockets))

(defstruct (fake-http-server
            (:constructor %make-fake-http-server (port handler)))
  port
  handler
  thread
  (lock (sb-thread:make-mutex :name "fake http server"))
  (requests nil)
  (stop (sb-thread:make-semaphore)))

(defun %fake-http-read-line (stream)
  (let ((bytes (make-array 0 :element-type '(unsigned-byte 8)
                              :adjustable t :fill-pointer 0)))
    (loop for byte = (read-byte stream nil nil)
          while (and byte (/= byte 10))
          do (vector-push-extend byte bytes))
    (string-right-trim '(#\Return)
                       (sb-ext:octets-to-string
                        (coerce bytes '(simple-array (unsigned-byte 8) (*)))
                        :external-format :utf-8))))

(defun %fake-http-serve (server client)
  (let ((stream (sb-bsd-sockets:socket-make-stream
                 client :input t :output t :element-type '(unsigned-byte 8)
                        :buffering :full)))
    (unwind-protect
         (let* ((request-line (%fake-http-read-line stream))
                (parts (uiop:split-string request-line :separator " "))
                (content-length 0))
           (loop for line = (%fake-http-read-line stream)
                 until (zerop (length line))
                 do (let ((colon (position #\: line)))
                      (when (and colon (string-equal "content-length" line
                                                     :end2 colon))
                        (setf content-length
                              (parse-integer line :start (1+ colon)
                                                  :junk-allowed t)))))
           (let* ((body-bytes (make-array content-length
                                          :element-type '(unsigned-byte 8)))
                  (body (progn (read-sequence body-bytes stream)
                               (sb-ext:octets-to-string body-bytes
                                                        :external-format :utf-8)))
                  (method (first parts))
                  (path (second parts)))
             (sb-thread:with-mutex ((fake-http-server-lock server))
               (push (list method path body) (fake-http-server-requests server)))
             (multiple-value-bind (status payload)
                 (funcall (fake-http-server-handler server) method path body)
               (let ((octets (sb-ext:string-to-octets payload :external-format :utf-8)))
                 (write-sequence
                  (sb-ext:string-to-octets
                   (format nil "HTTP/1.1 ~d X~c~cContent-Type: application/json~c~cContent-Length: ~d~c~cConnection: close~c~c~c~c"
                           status #\Return #\Newline #\Return #\Newline
                           (length octets) #\Return #\Newline
                           #\Return #\Newline #\Return #\Newline)
                   :external-format :utf-8)
                  stream)
                 (write-sequence octets stream)
                 (finish-output stream)))))
      (ignore-errors (close stream))
      (ignore-errors (sb-bsd-sockets:socket-close client)))))

(defun %fake-http-accept-loop (server socket)
  (unwind-protect
       (let ((fd (sb-bsd-sockets:socket-file-descriptor socket)))
         (loop until (sb-thread:try-semaphore (fake-http-server-stop server))
               when (sb-sys:wait-until-fd-usable fd :input 0.05 nil)
                 do (let ((client (sb-bsd-sockets:socket-accept socket)))
                      (when client
                        (handler-case
                            (progn
                              (setf (sb-bsd-sockets:non-blocking-mode client) nil)
                              (%fake-http-serve server client))
                          (error ()
                            (ignore-errors (sb-bsd-sockets:socket-close client))))))))
    (sb-bsd-sockets:socket-close socket)))

(defun start-fake-http-server (handler)
  "Listen on a loopback port.  HANDLER takes METHOD PATH BODY and returns
\(values STATUS JSON-STRING)."
  (let ((socket (make-instance 'sb-bsd-sockets:inet-socket
                               :type :stream :protocol :tcp)))
    (handler-case
        (progn
          (setf (sb-bsd-sockets:sockopt-reuse-address socket) t
                (sb-bsd-sockets:non-blocking-mode socket) t)
          (sb-bsd-sockets:socket-bind socket (sb-bsd-sockets:make-inet-address "127.0.0.1") 0)
          (sb-bsd-sockets:socket-listen socket 8)
          (let ((server (%make-fake-http-server
                         (nth-value 1 (sb-bsd-sockets:socket-name socket))
                         handler)))
            (setf (fake-http-server-thread server)
                  (sb-thread:make-thread
                   (lambda () (%fake-http-accept-loop server socket))
                   :name "fake http server"))
            server))
      (error (condition)
        (ignore-errors (sb-bsd-sockets:socket-close socket))
        (error condition)))))

(defun stop-fake-http-server (server)
  (sb-thread:signal-semaphore (fake-http-server-stop server))
  (sb-thread:join-thread (fake-http-server-thread server) :timeout 2))

(defun fake-http-server-url (server)
  (format nil "http://127.0.0.1:~d" (fake-http-server-port server)))

(defun fake-http-server-requests-to (server method path)
  (reverse
   (remove-if-not (lambda (request)
                    (and (equal method (first request))
                         (equal path (second request))))
                  (sb-thread:with-mutex ((fake-http-server-lock server))
                    (copy-list (fake-http-server-requests server))))))

(defmacro with-fake-http-server ((server handler) &body body)
  `(let ((,server (start-fake-http-server ,handler)))
     (unwind-protect (progn ,@body)
       (stop-fake-http-server ,server))))

(defun fake-ollama-handler (&key (version "0.9.9") (models '("qwen3:latest"))
                                 chat-responses)
  "A handler for /api/version, /api/tags and /api/chat.  CHAT-RESPONSES are
JSON strings returned in turn; the last one repeats."
  (let ((remaining chat-responses))
    (lambda (method path body)
      (declare (ignore body))
      (cond
        ((and (equal method "GET") (equal path "/api/version"))
         (values 200 (format nil "{\"version\":~s}" version)))
        ((and (equal method "GET") (equal path "/api/tags"))
         (values 200 (format nil "{\"models\":[~{{\"name\":~s}~^,~}]}" models)))
        ((and (equal method "POST") (equal path "/api/chat"))
         (values 200 (if (rest remaining) (pop remaining) (first remaining))))
        (t (values 404 "{\"error\":\"not found\"}"))))))

(defun fake-ollama-chat-response (content &key tool-calls)
  "A /api/chat response whose message content is the string CONTENT."
  (json-kit:stringify
   (json-kit:alist->json-object
    (list (cons "model" "qwen3:latest")
          (cons "message"
                (json-kit:alist->json-object
                 (append (list (cons "role" "assistant")
                               (cons "content" content))
                         (when tool-calls
                           (list (cons "tool_calls"
                                       (vector (json-kit:alist->json-object
                                                (list (cons "function"
                                                            (json-kit:alist->json-object
                                                             (list (cons "name" "x")))))))))))))
          (cons "done" t)
          (cons "prompt_eval_count" 11)
          (cons "eval_count" 7)))))

(defparameter +fake-proposal-json+
  "{\"command\":\"ls -la\",\"reason\":\"list files\",\"risk\":\"read only\"}")

(defun write-fake-codex-script (directory lines &key (name "fake-codex"))
  "Write an executable that answers --version and otherwise appends its
arguments and working directory to LOG, then prints LINES (shell commands).
Return (values SCRIPT-PATH LOG-PATH)."
  (let ((script (merge-pathnames name directory))
        (log (merge-pathnames (format nil "~a.log" name) directory)))
    (with-open-file (stream script :direction :output :if-exists :supersede)
      (write-line "#!/bin/sh" stream)
      (write-line "if [ \"$1\" = \"--version\" ]; then echo 'codex-cli 0.0.0-fake'; exit 0; fi" stream)
      (write-line "prev=''; for arg in \"$@\"; do if [ \"$prev\" = \"-C\" ]; then cd \"$arg\" || exit 1; fi; prev=\"$arg\"; done" stream)
      (format stream "printf '%s\\n' \"$*\" >> '~a'~%" (namestring log))
      (format stream "printf 'cwd-entries=%s\\n' \"$(ls -A | wc -l | tr -d ' ')\" >> '~a'~%"
              (namestring log))
      (write-line "cat > /dev/null" stream)
      (dolist (line lines)
        (write-line line stream)))
    (sb-posix:chmod (namestring script) #o700)
    (values script log)))

(defun fake-codex-json-line (object-json)
  "A shell command that prints OBJECT-JSON as one line."
  (format nil "printf '%s\\n' '~a'" object-json))

(defun fake-codex-message-line (text)
  "A shell command printing an item.completed agent_message carrying TEXT."
  (fake-codex-json-line
   (json-kit:stringify
    (json-kit:alist->json-object
     (list (cons "type" "item.completed")
           (cons "item" (json-kit:alist->json-object
                         (list (cons "id" "item_0")
                               (cons "type" "agent_message")
                               (cons "text" text)))))))))

(defparameter +fake-codex-done-line+
  "printf '%s\\n' '{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":21,\"output_tokens\":5}}'")

(defun provider-test-wait-event (boundary generation &key (seconds 20))
  "Poll BOUNDARY for GENERATION until an event arrives; return the event or NIL."
  (let ((deadline (+ (get-internal-real-time)
                     (* seconds internal-time-units-per-second))))
    (loop
      (let ((result (nshell.feature.assistant:assistant-boundary-poll
                     boundary generation)))
        (when (eq :event (nshell.feature.assistant:assistant-boundary-status result))
          (return (nshell.feature.assistant:assistant-boundary-value result))))
      (when (> (get-internal-real-time) deadline)
        (return nil))
      (sleep 0.02))))

(defun provider-test-run-turn (boundary &optional (generation 1))
  "Start BOUNDARY, send one request, and return the first event (or the start failure)."
  (let ((started (nshell.feature.assistant:assistant-boundary-start boundary)))
    (if (not (eq :ok (nshell.feature.assistant:assistant-boundary-status started)))
        started
        (progn
          (nshell.feature.assistant:assistant-boundary-request
           boundary generation
           (nshell.feature.assistant:make-assistant-user-payload "list files"))
          (provider-test-wait-event boundary generation)))))
