(in-package #:nshell.feature.machine)

;;; `nshell --mcp` (proposal/02, D-83): the machine methods as MCP tools over
;;; newline-delimited JSON-RPC on standard input and output.
;;;
;;; One server process is one session: the shell state (cwd, variables,
;;; functions, aliases) is set up once and every run call continues it, every
;;; run envelope carries the same session id, and seq counts the run calls.
;;; Messages are handled one at a time in arrival order.  A run whose input
;;; classifies :confirm asks the client's user through elicitation/create when
;;; the client declared the elicitation capability on a protocol revision that
;;; has it; requests that arrive while the server waits for that answer are
;;; kept and handled after the run, and a notifications/cancelled for the run
;;; or for a kept request drops it without a reply (MCP cancellation).  A run
;;; whose worker could not be stopped at its deadline may still change the
;;; shell state, so the session refuses every later call that uses that state.

(defstruct (mcp-server (:constructor %make-mcp-server (input output)))
  input
  output
  ;; Messages read while waiting for an elicitation answer, oldest first, as
  ;; (PARSED . PARSE-ERROR-MESSAGE).
  (pending '())
  (elicitation-p nil)
  (protocol-version nil)
  (elicitation-count 0)
  ;; The id of the tools/call being handled.
  (request-id nil)
  ;; The shared session state and method dispatch.
  (machine nil)
  ;; The stream to a person's shared session (--attach), or NIL; tool calls go
  ;; there instead of to MACHINE.
  (remote nil)
  ;; True when results are the envelope as JSON (--mcp --json), not text.
  (json-p nil)
  ;; The working directory the client was last told.
  (last-cwd "")
  (remote-count 0))

;;; Messages

(defun %mcp-read-message (server)
  "Read the next non-blank line of the protocol stream.  Return the parsed
message and NIL, NIL and the parse error's text, or, at end of input, three
NILs; the third value is true when a line was read."
  (loop for line = (read-line (mcp-server-input server) nil nil)
        while line
        unless (zerop (length (string-trim '(#\Space #\Tab #\Return) line)))
          do (return
               (handler-case
                   (values (json-kit:parse line :object-type :alist :array-type :vector)
                           nil t)
                 (error (condition)
                   (values nil (princ-to-string condition) t))))
        finally (return (values nil nil nil))))

(defun %mcp-next-message (server)
  "Return the next message to handle as %MCP-READ-MESSAGE does, the kept ones
first."
  (let ((kept (pop (mcp-server-pending server))))
    (if kept
        (values (car kept) (cdr kept) t)
        (%mcp-read-message server))))

(defun %mcp-write (server message)
  "Write MESSAGE, a json-kit value or a JSON line, as one protocol line."
  (when message
    (let ((output (mcp-server-output server)))
      (write-line (if (stringp message) message (json-kit:stringify message)) output)
      (finish-output output))))

(defun %mcp-parse-error-response (message)
  (mcp-error-response json-kit:+json-null+ -32700 message))

;;; Approval

(defun %mcp-answer-to-p (message id)
  "True when MESSAGE is the client's response to the server's request ID."
  (and (mcp-object-p message)
       (equal (mcp-field message "id") id)
       (not (mcp-field-entry message "method"))
       (or (mcp-field-entry message "result") (mcp-field-entry message "error"))))

(defun %mcp-cancelled-id (message)
  "Return the requestId MESSAGE cancels when it is notifications/cancelled."
  (and (mcp-object-p message)
       (equal (mcp-field message "method") "notifications/cancelled")
       (mcp-field-entry (mcp-field message "params") "requestId")
       (mcp-field (mcp-field message "params") "requestId")))

(defun %mcp-request-id-p (message id)
  (and (mcp-object-p message)
       (mcp-field-entry message "method")
       (equal (mcp-field message "id") id)))

(defun %mcp-elicitation-available-p (server)
  (and (mcp-server-elicitation-p server)
       (equal (mcp-server-protocol-version server) "2025-06-18")))

(defun %mcp-request-approval (server input verdict)
  "Ask the client's user whether INPUT, which classified as VERDICT, may run.
Return :APPROVED only when they accepted with approve true, :CANCELLED when
the client cancelled the tools/call being handled, :DECLINED for another
answer, and NIL when nobody can be asked: without elicitation, or at the end
of input.  Other messages read meanwhile are kept for later, except a request
the client cancels meanwhile."
  (when (%mcp-elicitation-available-p server)
    (let ((id (format nil "nshell-elicitation-~D"
                      (incf (mcp-server-elicitation-count server)))))
      (%mcp-write server (mcp-elicitation-request id (mcp-approval-message input verdict)))
      (loop
        (multiple-value-bind (message error present-p) (%mcp-read-message server)
          (let ((cancelled (and (not error) (%mcp-cancelled-id message))))
            (cond ((not present-p) (return nil))
                  ((and (not error) (%mcp-answer-to-p message id))
                   (return (if (mcp-elicitation-approved-p message) :approved :declined)))
                  ((and cancelled (equal cancelled (mcp-server-request-id server)))
                   (return :cancelled))
                  (cancelled
                   (setf (mcp-server-pending server)
                         (remove-if (lambda (kept)
                                      (and (null (cdr kept))
                                           (%mcp-request-id-p (car kept) cancelled)))
                                    (mcp-server-pending server))))
                  (t (setf (mcp-server-pending server)
                           (append (mcp-server-pending server)
                                   (list (cons message error))))))))))))

;;; Tools

(define-condition %mcp-request-cancelled (error) ())

(defun %mcp-tool-envelope (server name arguments)
  "Return the envelope tool NAME answers with for ARGUMENTS, a parsed object."
  (%machine-method-envelope (mcp-server-machine server) name arguments))

(defun %mcp-remote-tool-result (server name arguments id)
  "Answer a tool call through the shared session the server is attached to."
  (let ((answer (attach-remote-call (mcp-server-remote server)
                                    (incf (mcp-server-remote-count server))
                                    name arguments)))
    (cond
      ((null answer)
       (mcp-error-response id -32603 "the shared session closed"))
      ((mcp-field-entry answer "error")
       (mcp-error-response id -32603
                           (or (mcp-field (mcp-field answer "error") "message")
                               "the shared session refused the request")))
      (t (mcp-response id (%mcp-tool-result server name arguments
                                            (mcp-field answer "result")))))))

(defun %mcp-tool-result (server name arguments envelope)
  "Return the tools/call result of the parsed ENVELOPE in the server's form."
  (let ((ok-p (eq t (mcp-field envelope "ok"))))
    (if (mcp-server-json-p server)
        (let ((structured (mcp-json-value envelope)))
          (%mcp-object "content" (vector (%mcp-object "type" "text"
                                                      "text" (json-kit:stringify structured)))
                       "structuredContent" structured
                       "isError" (if ok-p json-kit:+json-false+ t)))
        (mcp-text-tool-result
         (prog1 (envelope-text-result envelope
                                      :method name
                                      :input (mcp-field arguments "input")
                                      :last-cwd (mcp-server-last-cwd server))
           (setf (mcp-server-last-cwd server)
                 (or (mcp-field (mcp-field envelope "state") "cwd")
                     (mcp-server-last-cwd server))))
         ok-p))))

(defun %mcp-tool-call (server request id)
  (let* ((params (mcp-field request "params"))
         (name (mcp-field params "name")))
    (cond
      ((and (stringp name) (member name +mcp-deprecated-tool-names+ :test #'string=))
       (nshell.feature.assistant:assistant-mcp-state-response-line request))
      ((and (stringp name) (member name *machine-methods* :test #'string=))
       (setf (mcp-server-request-id server) id)
       (handler-case
           (if (mcp-server-remote server)
               (%mcp-remote-tool-result server name (mcp-field params "arguments") id)
               (mcp-response
                id (%mcp-tool-result
                    server name (mcp-field params "arguments")
                    (parse-envelope
                     (envelope-to-json
                      (%mcp-tool-envelope server name (mcp-field params "arguments")))))))
         ;; MCP cancellation: a cancelled request gets no response.
         (%mcp-request-cancelled () nil)))
      (t (mcp-error-response id -32602 "Unknown tool")))))

(defun %mcp-handle (server request)
  "Return the response to REQUEST, or NIL when it needs none."
  (let* ((id-entry (mcp-field-entry request "id"))
         (id (cdr id-entry))
         (method (mcp-field request "method")))
    (cond
      ((not (mcp-object-p request))
       (mcp-error-response json-kit:+json-null+ -32600 "Invalid Request"))
      ((not (equal (mcp-field request "jsonrpc") "2.0"))
       (and id-entry (mcp-error-response id -32600 "Invalid Request")))
      ;; A response to no request the server is waiting for.
      ((and (null method)
            (or (mcp-field-entry request "result") (mcp-field-entry request "error")))
       nil)
      ((not (stringp method))
       (and id-entry (mcp-error-response id -32600 "Invalid Request")))
      ;; Notifications, notifications/initialized among them.
      ((not id-entry) nil)
      ((string= method "initialize")
       (let ((params (mcp-field request "params")))
         (setf (mcp-server-elicitation-p server)
               (not (null (mcp-field-entry (mcp-field params "capabilities")
                                           "elicitation")))
               (mcp-server-protocol-version server)
               (mcp-negotiate-protocol-version (mcp-field params "protocolVersion")))
         (mcp-response id (mcp-initialize-result
                           (mcp-field params "protocolVersion")
                           (asdf:component-version (asdf:find-system "nshell"))))))
      ((string= method "ping") (mcp-response id (json-kit:make-json-object '())))
      ((string= method "tools/list")
       (mcp-response id (%mcp-object "tools" (if (mcp-server-json-p server)
                                          (mcp-tool-descriptors)
                                          (mcp-text-tool-descriptors)))))
      ((string= method "tools/call") (%mcp-tool-call server request id))
      (t (mcp-error-response id -32601 "Method not found")))))

;;; Session

(defun run-mcp-server (&key (input *standard-input*) (output *standard-output*)
                         (attach nil attach-p) preapproved-p json-p
                         (error-output *error-output*))
  "Serve the MCP tools on INPUT and OUTPUT until INPUT ends; return 0.
With ATTACH (a path, an id, or T for the default), tool calls run in the
person's shared session instead; return 1 when it cannot be reached.
PREAPPROVED-P runs :confirm input without asking; :block stays refused.
JSON-P answers tool calls with the envelope as JSON instead of text."
  (let ((server (%make-mcp-server input output))
        ;; Bound, not assigned, as run-json-command binds them: a caller in the
        ;; same image keeps its own.
        (nshell.presentation:*noninteractive-batch-p* t)
        (nshell.infrastructure.acl:*detach-child-standard-input* nil)
        (nshell.infrastructure.terminal:*terminal-color-depth* nil)
        ;; Neither a run nor anything else reads or writes the protocol
        ;; streams: input reads end at once and output goes to stderr, through
        ;; *terminal-io* (and so *query-io* and *debug-io*) as well.
        (*standard-input* (make-string-input-stream ""))
        (*standard-output* *error-output*)
        (*terminal-io* (make-two-way-stream (make-string-input-stream "") *error-output*)))
    (setf (mcp-server-json-p server) json-p)
    ;; The client started this server here; a shared session may be elsewhere.
    (unless attach-p
      (setf (mcp-server-last-cwd server) (ignore-errors (%current-directory))))
    (when attach-p
      (handler-case
          (setf (mcp-server-remote server)
                (session-socket-connect (attach-target-path attach)))
        (error (condition)
          (format error-output "nshell: ~A~%" condition)
          (return-from run-mcp-server 1))))
    (warm-background-output-sink)
    (nshell.presentation::%initialize-batch-state)
    (let ((session (ignore-errors (open-output-session))))
      (setf (mcp-server-machine server)
            (%make-machine-session
             :session-id (if session
                             (output-session-id session)
                             (%machine-fallback-session-id))
             :output-session session
             :server-name "mcp"
             :preapproved-p preapproved-p
             :approval-function
             (lambda (input verdict)
               (let ((answer (%mcp-request-approval server input verdict)))
                 (when (eq answer :cancelled)
                   (error '%mcp-request-cancelled))
                 answer))))
      (unwind-protect
           (loop
             (multiple-value-bind (message error present-p) (%mcp-next-message server)
               (unless present-p (return))
               (%mcp-write server
                           (if error
                               (%mcp-parse-error-response error)
                               (handler-case (%mcp-handle server message)
                                 (error (condition)
                                   (let ((id-entry (mcp-field-entry message "id")))
                                     (and id-entry
                                          (mcp-error-response (cdr id-entry) -32603
                                                              (princ-to-string condition))))))))))
        (when (mcp-server-remote server)
          (ignore-errors (close (mcp-server-remote server))))
        ;; A session that saved nothing leaves no directory behind.
        (when session
          (ignore-errors
           (sb-posix:rmdir (string-right-trim "/" (output-session-directory session)))))))
    0))
