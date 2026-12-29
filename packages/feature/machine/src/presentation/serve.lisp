(in-package #:nshell.feature.machine)

;;; `nshell --serve` (proposal/02): the machine methods over newline-delimited
;;; JSON on standard input and output.  One server process is one session: the
;;; shell state and jobs continue across requests, seq counts run calls, and
;;; requests are handled one at a time in arrival order.  Request-level
;;; failures are top-level errors; failures after running a command stay in the
;;; result envelope.

(defstruct (serve-server (:constructor %make-serve-server (input output)))
  input
  output
  ;; The shared session state and method dispatch.
  (machine nil))

(defun %serve-read-line (server)
  "Read the next non-blank JSON line from the server's input.  Return the
parsed object and NIL, NIL and the parse error's text, or three NILs at end of
input; the third value is true when a line was read."
  (loop for line = (read-line (serve-server-input server) nil nil)
        while line
        unless (zerop (length (string-trim '(#\Space #\Tab #\Return) line)))
          do (return
               (handler-case
                   (values (json-kit:parse line :object-type :alist :array-type :vector)
                           nil t)
                 (error (condition)
                   (values nil (princ-to-string condition) t))))
        finally (return (values nil nil nil))))

(defun %serve-write (server message)
  (let ((output (serve-server-output server)))
    (write-line (if (stringp message) message (json-kit:stringify message)) output)
    (finish-output output)))

(defun %serve-error-response (id code message)
  (json-kit:make-json-object
   (list (cons "id" id)
         (cons "error" (json-kit:make-json-object
                        (list (cons "code" code)
                              (cons "message" message)))))))

(defun %serve-request-id (request)
  (if (mcp-object-p request)
      (let ((entry (mcp-field-entry request "id")))
        (if entry (cdr entry) json-kit:+json-null+))
      json-kit:+json-null+))

(defun %serve-handle (server request)
  (cond
    ((not (mcp-object-p request))
     (%serve-error-response json-kit:+json-null+ "E_PROTOCOL"
                            "the request must be a JSON object"))
    (t
     (let* ((id-entry (mcp-field-entry request "id"))
            (id (if id-entry (cdr id-entry) json-kit:+json-null+))
            (method (mcp-field request "method"))
            (params-entry (mcp-field-entry request "params")))
       (cond
         ((null id-entry)
          (%serve-error-response json-kit:+json-null+ "E_PROTOCOL"
                                 "id is required"))
         ((not (stringp method))
          (%serve-error-response id "E_PROTOCOL" "method must be a string"))
         ((not (member method *machine-methods* :test #'string=))
          (%serve-error-response id "E_PROTOCOL"
                                 (format nil "unknown method ~A" method)))
         ((and params-entry (not (mcp-object-p (cdr params-entry))))
          (%serve-error-response id "E_PROTOCOL"
                                 "params must be a JSON object"))
         (t
          (let ((envelope
                  (%machine-method-envelope
                   (serve-server-machine server) method
                   (and params-entry (cdr params-entry)))))
            (if (and (envelope-error envelope)
                     (string= (envelope-error-code (envelope-error envelope))
                              "E_PROTOCOL"))
                (%serve-error-response id "E_PROTOCOL"
                                       (envelope-error-message (envelope-error envelope)))
                (json-kit:make-json-object
                 (list (cons "id" id)
                       (cons "result" (envelope-json-object envelope))))))))))))

(defun %serve-respond (server request)
  (handler-case (%serve-handle server request)
    (error (condition)
      (%serve-error-response (%serve-request-id request)
                             "E_INTERNAL"
                             (princ-to-string condition)))))

(defun run-serve-server (&key (input *standard-input*) (output *standard-output*)
                             preapproved-p)
  "Serve the machine methods on INPUT and OUTPUT until INPUT ends; return 0.
PREAPPROVED-P runs :confirm input without asking; :block stays refused."
  (let ((server (%make-serve-server input output))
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
    (warm-background-output-sink)
    (nshell.presentation::%initialize-batch-state)
    (let ((session (ignore-errors (open-output-session))))
      (setf (serve-server-machine server)
            (%make-machine-session
             :session-id (if session
                             (output-session-id session)
                             (%machine-fallback-session-id))
             :output-session session
             :preapproved-p preapproved-p
             :server-name "serve"))
      (unwind-protect
           (loop
             (multiple-value-bind (message error present-p) (%serve-read-line server)
               (unless present-p (return))
               (%serve-write server
                             (if error
                                 (%serve-error-response json-kit:+json-null+
                                                        "E_PROTOCOL" error)
                                 (%serve-respond server message)))))
        ;; A session that saved nothing leaves no directory behind.
        (when session
          (ignore-errors
           (sb-posix:rmdir (string-right-trim "/" (output-session-directory session)))))))
    0))
