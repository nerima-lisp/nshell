(in-package #:nshell.feature.machine)

;;; `--serve --attach [PATH|ID]` and `--mcp --attach [PATH|ID]` (ux/U7): the AI's
;;; side of the shared session.  --serve relays its lines to the person's
;;; interactive shell over the session socket; --mcp turns each tool call into
;;; one request on the same socket.

(defun attach-target-path (target &key (environment-socket (host-kit:getenv "NSHELL_SESSION_SOCKET"))
                                    (discover #'session-socket-discover)
                                    (path-for-id #'session-socket-path))
  "Return the socket path TARGET names: a path when it contains a slash, a
session id otherwise.  Without a name (TARGET is NIL or T), use
NSHELL_SESSION_SOCKET, else the only socket in the session directory.
Signal an error when no single session can be chosen."
  (cond
    ((and (stringp target) (plusp (length target)))
     (if (find #\/ target) target (funcall path-for-id target)))
    ((and (stringp environment-socket) (plusp (length environment-socket)))
     environment-socket)
    (t
     (let ((found (funcall discover)))
       (cond ((null found)
              (error "no shared session to attach to; start nshell interactively first"))
             ((rest found)
              (error "several shared sessions are open (~{~A~^, ~}); name one with --attach"
                     found))
             (t (first found)))))))

(defun run-attach-proxy (target &key (input *standard-input*) (output *standard-output*)
                                  (error-output *error-output*))
  "Relay the JSON lines of INPUT to the shared session at TARGET and its answers
to OUTPUT until INPUT ends and every request has an answer, or the session
closes.  Return the exit status."
  (handler-case
      (let* ((remote (session-socket-connect (attach-target-path target)))
             (lock (sb-thread:make-mutex :name "attach proxy"))
             (sent 0) (answered 0) (input-ended-p nil) (remote-closed-p nil)
             (reader (sb-thread:make-thread
                      (lambda ()
                        (handler-case
                            (loop for line = (read-line remote nil nil)
                                  while line
                                  do (write-line line output)
                                     (finish-output output)
                                     (sb-thread:with-mutex (lock) (incf answered)))
                          (error () nil))
                        (sb-thread:with-mutex (lock) (setf remote-closed-p t)))
                      :name "attach relay"))
             (writer (sb-thread:make-thread
                      (lambda ()
                        (handler-case
                            (loop for line = (read-line input nil nil)
                                  while line
                                  unless (zerop (length (string-trim '(#\Space #\Tab #\Return) line)))
                                    do (sb-thread:with-mutex (lock) (incf sent))
                                       (write-line line remote)
                                       (finish-output remote))
                          (error () nil))
                        (sb-thread:with-mutex (lock) (setf input-ended-p t)))
                      :name "attach input")))
        (declare (ignorable reader writer))
        (loop
          (let ((done (sb-thread:with-mutex (lock)
                        (or remote-closed-p (and input-ended-p (>= answered sent))))))
            (when done (return))
            (sleep 0.02)))
        (ignore-errors (close remote))
        (if (sb-thread:with-mutex (lock) (and remote-closed-p (< answered sent))) 1 0))
    (error (condition)
      (format error-output "nshell: ~A~%" condition)
      1)))

(defun attach-json-value (value)
  "Return the parsed JSON VALUE (objects as alists, arrays as vectors) in the
form JSON-KIT:STRINGIFY accepts."
  (cond
    ((stringp value) value)
    ((and (consp value) (mcp-object-p value))
     (json-kit:make-json-object
      (loop for (key . member) in value collect (cons key (attach-json-value member)))))
    ((null value) (json-kit:make-json-object '()))
    ((vectorp value) (map 'vector #'attach-json-value value))
    (t value)))

(defun attach-remote-call (remote id method arguments)
  "Send METHOD with ARGUMENTS on the REMOTE session stream and return the parsed
answer object, or NIL when the session closed."
  (write-line (json-kit:stringify
               (json-kit:make-json-object
                (list (cons "id" id) (cons "method" method)
                      (cons "params" (attach-json-value arguments)))))
              remote)
  (finish-output remote)
  (let ((line (read-line remote nil nil)))
    (and line (json-kit:parse line :object-type :alist :array-type :vector))))
