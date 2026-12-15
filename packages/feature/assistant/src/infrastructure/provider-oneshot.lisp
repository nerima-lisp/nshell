(in-package #:nshell.feature.assistant)

;;; The engine behind the codex and ollama adapters: one worker thread per
;;; turn, one :result or :stream-error event per turn, and the startup check
;;; that proves the provider cannot use tools.

(defparameter +assistant-oneshot-turn-timeout-seconds+ 180
  "Longest a codex or ollama turn may run before it is stopped.")

(defstruct (assistant-turn
            (:constructor %make-assistant-turn ()))
  "Cancellation handle for one turn.  KILLER stops the provider's process."
  cancelled-p
  killer)

(defun %assistant-turn-cancel (turn)
  (setf (assistant-turn-cancelled-p turn) t)
  (let ((killer (assistant-turn-killer turn)))
    (when killer (ignore-errors (funcall killer)))))

(defstruct (assistant-oneshot
            (:constructor %make-assistant-oneshot (provider check-fn turn-fn)))
  provider
  check-fn
  turn-fn
  (lock (sb-thread:make-mutex :name "nshell assistant oneshot"))
  (state :not-started)
  reason
  version
  generation
  channel
  turn
  thread)

(defun %assistant-provider-text (value)
  (typecase value
    (string value)
    (null "")
    (t (princ-to-string value))))

(defun assistant-provider-prompt (payload)
  "Render the user PAYLOAD (message and redacted context) as plain prompt text."
  (let* ((message (cdr (assoc "message" payload :test #'string=)))
         (content (cdr (assoc "content" message :test #'string=)))
         (context (cdr (assoc "context" payload :test #'string=))))
    (with-output-to-string (stream)
      (write-line (assistant-sidecar-system-prompt) stream)
      (terpri stream)
      (write-line (%assistant-provider-text content) stream)
      (when context
        (terpri stream)
        (write-line "Shell context (JSON):" stream)
        (write-line (json-kit:stringify (%assistant-json-value context)) stream)))))

(defun %assistant-oneshot-clear-turn (oneshot)
  (sb-thread:with-mutex ((assistant-oneshot-lock oneshot))
    (let ((turn (assistant-oneshot-turn oneshot)))
      (setf (assistant-oneshot-turn oneshot) nil
            (assistant-oneshot-channel oneshot) nil
            (assistant-oneshot-generation oneshot) nil)
      turn)))

(defun %assistant-oneshot-stop (oneshot)
  (let ((turn (%assistant-oneshot-clear-turn oneshot)))
    (when turn (%assistant-turn-cancel turn))
    t))

(defun %assistant-oneshot-start (oneshot)
  "Run the provider check unless the provider is already ready."
  (if (eq :ready (assistant-oneshot-state oneshot))
      t
      (multiple-value-bind (ok-p version checks)
          (funcall (assistant-oneshot-check-fn oneshot))
        (sb-thread:with-mutex ((assistant-oneshot-lock oneshot))
          (setf (assistant-oneshot-version oneshot) version
                (assistant-oneshot-state oneshot) (if ok-p :ready :unavailable)
                (assistant-oneshot-reason oneshot)
                (unless ok-p
                  (let ((failed (find-if-not #'second checks)))
                    (if failed
                        (format nil "~a: ~a" (first failed) (third failed))
                        "provider check failed")))))
        (values ok-p (assistant-oneshot-reason oneshot)))))

(defun %assistant-oneshot-run-turn (oneshot payload turn)
  "Run the turn function, retrying once when the reply does not match the schema."
  (let ((last-reason nil))
    (dotimes (attempt 2)
      (declare (ignorable attempt))
      (multiple-value-bind (proposal usage reason retryable-p)
          (handler-case (funcall (assistant-oneshot-turn-fn oneshot) payload turn)
            (error (condition)
              (values nil nil (princ-to-string condition) nil)))
        (cond
          ((assistant-turn-cancelled-p turn)
           (return-from %assistant-oneshot-run-turn (values nil nil "turn canceled")))
          (proposal
           (return-from %assistant-oneshot-run-turn (values proposal usage nil)))
          (t
           (setf last-reason reason)
           (unless retryable-p
             (return-from %assistant-oneshot-run-turn (values nil nil reason)))))))
    (values nil nil (format nil "~a (after one retry)" last-reason))))

(defun %assistant-oneshot-worker (oneshot generation channel payload turn)
  (multiple-value-bind (proposal usage reason)
      (%assistant-oneshot-run-turn oneshot payload turn)
    (unless (assistant-turn-cancelled-p turn)
      (cl-concurrent-kit:try-send
       channel
       (if proposal
           (make-assistant-model-event
            generation :result
            (assistant-proposal-result-payload proposal :usage usage))
           (make-assistant-model-error-event
            generation
            (format nil "~a: ~a"
                    (assistant-provider-name (assistant-oneshot-provider oneshot))
                    reason)))))))

(defun %assistant-oneshot-request (oneshot generation payload)
  (unless (eq :ready (assistant-oneshot-state oneshot))
    (return-from %assistant-oneshot-request nil))
  (%assistant-oneshot-stop oneshot)
  (let ((channel (cl-concurrent-kit:make-channel :buffer-size 4))
        (turn (%make-assistant-turn)))
    (sb-thread:with-mutex ((assistant-oneshot-lock oneshot))
      (setf (assistant-oneshot-generation oneshot) generation
            (assistant-oneshot-channel oneshot) channel
            (assistant-oneshot-turn oneshot) turn
            (assistant-oneshot-thread oneshot)
            (sb-thread:make-thread
             (lambda ()
               (%assistant-oneshot-worker oneshot generation channel payload turn))
             :name "nshell assistant provider turn")))
    t))

(defun %assistant-oneshot-poll (oneshot generation)
  (let ((current (sb-thread:with-mutex ((assistant-oneshot-lock oneshot))
                   (values (assistant-oneshot-generation oneshot)
                           (assistant-oneshot-channel oneshot)))))
    (cond
      ((null current) (values nil nil))
      ((eql generation current)
       (multiple-value-bind (event present-p)
           (cl-concurrent-kit:try-recv
            (sb-thread:with-mutex ((assistant-oneshot-lock oneshot))
              (assistant-oneshot-channel oneshot)))
         (when (and present-p (assistant-model-event-p event))
           (%assistant-oneshot-clear-turn oneshot))
         (values event present-p)))
      ((> generation current)
       ;; A newer generation means the caller gave up on the old turn.
       (%assistant-oneshot-stop oneshot)
       (values nil nil))
      (t (values nil nil)))))

(defun %assistant-oneshot-status (oneshot)
  (sb-thread:with-mutex ((assistant-oneshot-lock oneshot))
    (let ((state (assistant-oneshot-state oneshot)))
      (append (list :state state
                    :version (assistant-oneshot-version oneshot))
              (when (eq state :unavailable)
                (list :reason (assistant-oneshot-reason oneshot)))))))

(defun make-assistant-oneshot-boundary (provider check-fn turn-fn)
  "Build a model boundary over CHECK-FN and TURN-FN for PROVIDER.
CHECK-FN returns (values OK-P VERSION CHECKS) with CHECKS a list of
(LABEL OK-P DETAIL).  TURN-FN takes the request payload and an
`assistant-turn`, and returns (values PROPOSAL USAGE REASON RETRYABLE-P)."
  (let ((oneshot (%make-assistant-oneshot provider check-fn turn-fn)))
    (make-assistant-model-boundary
     :start-fn (lambda () (%assistant-oneshot-start oneshot))
     :request-fn (lambda (generation payload)
                   (%assistant-oneshot-request oneshot generation payload))
     :poll-fn (lambda (generation) (%assistant-oneshot-poll oneshot generation))
     :stop-fn (lambda () (%assistant-oneshot-stop oneshot))
     :status-fn (lambda () (%assistant-oneshot-status oneshot)))))
