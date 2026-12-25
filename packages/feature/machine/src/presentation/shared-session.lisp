(in-package #:nshell.feature.machine)

;;; The shared session of ux/U7: a person's interactive shell that an AI joins
;;; over a user-only socket.  Threads only move bytes: one accepts connections
;;; and one per connection reads request lines into a queue.  Every request
;;; runs on the thread that calls SHARED-SESSION-POLL (the REPL's key wait), so
;;; the shell's working directory, variables and jobs are never touched while a
;;; command of the person is running, and the AI's requests run one at a time in
;;; arrival order.

(defstruct (%shared-job (:constructor %make-shared-job (stream line)))
  stream line)

(defstruct (shared-session (:constructor %make-shared-session))
  machine listener path accept-thread
  (lock (sb-thread:make-mutex :name "shared session"))
  (client-change (sb-thread:make-waitqueue :name "shared session clients"))
  (jobs '())
  (clients 0)
  (stopped-p nil)
  ;; Ids whose approval panel was already shown.
  (shown (make-hash-table :test #'equal)))

(defun shared-session-attached-p (session)
  "True while at least one client is connected."
  (sb-thread:with-mutex ((shared-session-lock session))
    (plusp (shared-session-clients session))))

(defun %shared-read-loop (session stream)
  (unwind-protect
       (handler-case
           (loop for line = (read-line stream nil nil)
                 while line
                 do (sb-thread:with-mutex ((shared-session-lock session))
                      (setf (shared-session-jobs session)
                            (append (shared-session-jobs session)
                                    (list (%make-shared-job stream line))))))
         (error (condition)
           (format *error-output* "~&shared session read: ~A~%" condition)))
    (sb-thread:with-mutex ((shared-session-lock session))
      (decf (shared-session-clients session))
      (sb-thread:condition-broadcast (shared-session-client-change session)))))

(defun %shared-accept-loop (session)
  (loop
    (when (shared-session-stopped-p session) (return))
    (let ((stream (handler-case (session-socket-accept (shared-session-listener session))
                    (error (condition)
                      (unless (shared-session-stopped-p session)
                        (format *error-output* "~&shared session accept: ~A~%" condition))
                      (return)))))
      (when stream
        (sb-thread:with-mutex ((shared-session-lock session))
          (incf (shared-session-clients session))
          (sb-thread:condition-broadcast (shared-session-client-change session)))
        (sb-thread:make-thread (lambda () (%shared-read-loop session stream))
                               :name "shared session client")))))

(defun shared-session-start (&key session-id path)
  "Listen on PATH and return the shared session.  Requests are answered by
SHARED-SESSION-POLL.  The session saves cut output like --mcp does and then
takes the id of its output store directory; PATH is a string or a function of
that id, and SESSION-ID is the id used when no output store could be made."
  (let* ((output-session (ignore-errors (open-output-session)))
         (id (if output-session (output-session-id output-session) session-id))
         (path (if (functionp path) (funcall path id) path))
         (session (%make-shared-session :path path))
         (machine (%make-machine-session
                   :session-id id
                   :output-session output-session
                   :server-name "shared"
                   :human-attached-p (lambda () (shared-session-attached-p session)))))
    (setf (shared-session-machine session) machine
          (shared-session-listener session) (session-socket-listen path)
          (shared-session-accept-thread session)
          (sb-thread:make-thread (lambda () (%shared-accept-loop session))
                                 :name "shared session accept"))
    session))

(defun shared-session-stop (session)
  "Stop accepting, drop the queued requests and remove the socket file."
  (setf (shared-session-stopped-p session) t)
  (session-socket-close (shared-session-listener session))
  ;; A session that saved nothing leaves no directory behind.
  (let ((output-session (machine-session-output-session (shared-session-machine session))))
    (when output-session
      (ignore-errors
       (sb-posix:rmdir (string-right-trim "/" (output-session-directory output-session))))))
  (sb-thread:with-mutex ((shared-session-lock session))
    (setf (shared-session-jobs session) '()))
  nil)

(defun %shared-pop-job (session)
  (sb-thread:with-mutex ((shared-session-lock session))
    (pop (shared-session-jobs session))))

(defun %shared-oldest-pending (session)
  (first (approval-pending
          (machine-session-approval-ledger (shared-session-machine session)))))

(defun %shared-show-new-approvals (session display)
  "Print the approval panel of the oldest pending request when it is not on
screen yet; return true when it was printed.  Only that request is shown, and
the keys answer only a request that is on screen."
  (let ((request (%shared-oldest-pending session)))
    (when (and request
               (not (gethash (approval-request-id request) (shared-session-shown session))))
      (setf (gethash (approval-request-id request) (shared-session-shown session)) t)
      (fresh-line display)
      (format display "╭ AI からの承認依頼 · ● confirm~%│ ~A~%│ cwd: ~A~%│ from: ~A · session ~A~%╰ Enter 承認 · Tab 説明 · Esc 拒否~%"
              (mcp-visible-text (approval-request-input request))
              (mcp-visible-text (approval-request-cwd request))
              (machine-session-server-name (shared-session-machine session))
              (mcp-visible-text (approval-request-session request)))
      (finish-output display)
      t)))

(defun shared-session-handle-key (session key &key (display *standard-output*))
  "Apply KEY (:enter, :escape or :tab) to the approval request on screen and
return true; return NIL, leaving KEY to the caller, when no request is on
screen or KEY is another key."
  (let* ((ledger (machine-session-approval-ledger (shared-session-machine session)))
         (request (%shared-oldest-pending session)))
    (when (and request
               (gethash (approval-request-id request) (shared-session-shown session))
               (member key '(:enter :escape :tab)))
      (let ((text (mcp-visible-text (approval-request-input request))))
        (ecase key
          (:enter (approval-resolve ledger (approval-request-id request) :approved)
           (format display "✓ 承認しました: ~A~%" text))
          (:escape (approval-resolve ledger (approval-request-id request) :denied)
           (format display "✗ 拒否しました: ~A~%" text))
          (:tab (format display "~A は確認が必要な入力です (cwd: ~A)。Enter で承認、Esc で拒否します。~%"
                        text (mcp-visible-text (approval-request-cwd request))))))
      (finish-output display)
      t)))

(defun %shared-parse-request (line)
  (handler-case (json-kit:parse line :object-type :alist :array-type :vector)
    (error () nil)))

(defun %shared-run-input (request)
  "Return the input string when REQUEST is a run, otherwise NIL."
  (when (and (mcp-object-p request) (equal (mcp-field request "method") "run"))
    (let ((params (mcp-field request "params")))
      (and (mcp-object-p params)
           (stringp (mcp-field params "input"))
           (mcp-field params "input")))))

(defun %shared-record-history (input cwd result)
  "Record an AI run with origin :ai when the run executed."
  (let ((status (and result (gethash "status" result)))
        (text (nshell.presentation::%history-command-text input)))
    (when (and (integerp status)
               (plusp (length text))
               nshell.presentation::*history-persistence-enabled-p*)
      (let ((duration (gethash "duration_ms" result)))
        (when nshell.presentation::*history*
          (multiple-value-bind (history record)
              (nshell.infrastructure.persistence:history-record-add
               nshell.presentation::*history* text
               :timestamp (get-universal-time) :cwd cwd :exit-code status
               :duration-ms (and (integerp duration) duration) :origin :ai)
            (declare (ignore history))
            (let ((nshell.infrastructure.persistence:*history-record-to-append* record))
              (nshell.infrastructure.persistence:append-history-entry text))
            (return-from %shared-record-history t)))
        (nshell.infrastructure.persistence:append-history-entry
         text :timestamp (get-universal-time) :cwd cwd :exit-code status
               :duration-ms (and (integerp duration) duration) :origin :ai)))))

(defun %shared-visible-output (text)
  "TEXT with the control characters other than newline and tab written out, so
output of an AI run cannot rewrite the person's screen."
  (with-output-to-string (out)
    (loop for character across text
          for code = (char-code character)
          do (cond ((member character '(#\Newline #\Tab)) (write-char character out))
                   ((= code 27) (write-string "\\e" out))
                   ((nshell.feature.kb:control-character-p character)
                    (format out "\\u~4,'0X" code))
                   (t (write-char character out))))))

(defun %shared-display-result (display result)
  (when result
    (let ((status (gethash "status" result)))
      (dolist (key '("stdout" "stderr"))
        (let ((stream (gethash key result)))
          (when (and (hash-table-p stream) (stringp (gethash "text" stream)))
            (write-string (%shared-visible-output (gethash "text" stream)) display)
            (fresh-line display))))
      (when (integerp status)
        (format display (if (zerop status) "✓ ~A~%" "✗ exit ~D~%")
                (if (zerop status)
                    (format nil "~,1Fs" (/ (or (gethash "duration_ms" result) 0) 1000.0))
                    status))))))

(defun %shared-handle-job (session job display)
  (let* ((request (%shared-parse-request (%shared-job-line job)))
         (input (%shared-run-input request))
         (cwd (%current-directory))
         (stream (%shared-job-stream job))
         (server (%make-serve-server (make-string-input-stream "") stream)))
    (setf (serve-server-machine server) (shared-session-machine session))
    (when input
      (fresh-line display)
      (format display "ai ❯ ~A~%" (mcp-visible-text input))
      (finish-output display))
    (let* ((response (if request
                         (%serve-respond server request)
                         (%serve-error-response json-kit:+json-null+ "E_PROTOCOL"
                                                "the request is not valid JSON")))
           (text (json-kit:stringify response))
           (result (ignore-errors (gethash "result" (json-kit:parse text)))))
      (when input
        (%shared-display-result display result)
        (ignore-errors (%shared-record-history input cwd result)))
      (handler-case (progn (write-line text stream) (finish-output stream))
        (error () nil))
      (finish-output display))))

(defun shared-session-poll (session &key (display *standard-output*))
  "Handle one queued request on the calling thread, or show a pending approval
panel.  Return true when something was done."
  (let ((job (%shared-pop-job session)))
    (when job (%shared-handle-job session job display))
    (let ((shown (%shared-show-new-approvals session display)))
      (or (and job t) shown))))

