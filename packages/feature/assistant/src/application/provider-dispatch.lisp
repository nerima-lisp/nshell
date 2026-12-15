(in-package #:nshell.feature.assistant)

;;; The boundary the REPL installs: it forwards every call to the adapter of
;;; the provider the settings select now.  It never falls back to another
;;; provider, because that would change where the data goes.

(defvar *assistant-announced-providers* nil
  "Providers whose destination this session has already shown for a finished turn.")

(defun assistant-provider-destination-text (provider)
  (assistant-provider-destination
   provider :host (assistant-setting-value :host)))

(defun assistant-provider-notice (&optional (provider (assistant-selected-provider)))
  "The one-line destination notice, or NIL once PROVIDER has finished a turn here."
  (when (and provider (not (member provider *assistant-announced-providers*)))
    (format nil "AI: ~a → ~a"
            (assistant-provider-name provider)
            (assistant-provider-destination-text provider))))

(defun assistant-provider-switch-notice (provider)
  "The text `ai set provider` prints: the destination, plus the codex risk."
  (format nil "AI: ~a → ~a~@[~%~a~]"
          (assistant-provider-name provider)
          (assistant-provider-destination-text provider)
          (when (eq provider :codex) +assistant-codex-risk-notice+)))

(defun assistant-claude-arguments-safe-p (arguments)
  "True when the claude argument list gives the model no tools and no MCP servers."
  (let ((tools (member "--tools" arguments :test #'string=)))
    (and tools
         (equal "" (second tools))
         (member "--strict-mcp-config" arguments :test #'string=)
         t)))

(defun %assistant-claude-check (command)
  (let ((checks nil) (version nil))
    (flet ((note (label ok-p detail) (push (list label ok-p detail) checks)))
      (multiple-value-bind (output status)
          (nshell.infrastructure.acl:run-sidecar-version-cancellable
           command (lambda () nil))
        (if (eq status :ok)
            (progn (setf version output)
                   (note "executable" t (or output command)))
            (note "executable" nil
                  (format nil "~a is unavailable: ~a" command status))))
      (let ((safe-p (assistant-claude-arguments-safe-p
                     (assistant-sidecar-command-arguments))))
        (note "arguments" safe-p
              (if safe-p
                  "no tools, no MCP servers (manifest checked when the sidecar starts)"
                  "the claude argument list allows tools")))
      (note "login" t "checked by claude when a turn runs"))
    (setf checks (nreverse checks))
    (values (every #'second checks) version checks)))

(defun %assistant-configured-model ()
  (%assistant-sidecar-nonempty-string (assistant-setting-value :model)))

(defun make-assistant-configured-codex-boundary ()
  (make-assistant-codex-boundary :model-fn #'%assistant-configured-model))

(defun make-assistant-configured-ollama-boundary ()
  (make-assistant-ollama-boundary
   :host-fn (lambda () (assistant-setting-value :host))
   :model-fn #'%assistant-configured-model))

(defun assistant-provider-check (&optional (provider (assistant-selected-provider)))
  "Probe PROVIDER without starting a turn.
Return (:provider P :ok-p BOOL :version V :checks ((LABEL OK-P DETAIL) ...)).
`nshell doctor` reads this."
  (multiple-value-bind (ok-p version checks)
      (ecase provider
        (:claude-code (%assistant-claude-check
                       (or (%assistant-sidecar-command nil) "claude")))
        (:codex (%assistant-codex-check
                 "codex" (%assistant-sidecar-nonempty-string
                          (assistant-setting-value :model))))
        (:ollama (%assistant-ollama-check
                  (assistant-setting-value :host)
                  (%assistant-sidecar-nonempty-string
                   (assistant-setting-value :model)))))
    (list :provider provider :ok-p ok-p :version version :checks checks)))

(defun make-assistant-provider-boundary (&key claude-boundary codex-boundary
                                              ollama-boundary)
  "Build the dispatching boundary.  The keyword arguments let tests inject adapters."
  (let ((adapters (list :claude-code claude-boundary
                        :codex codex-boundary
                        :ollama ollama-boundary))
        (active nil)
        (lock (sb-thread:make-mutex :name "nshell assistant provider dispatch")))
    (labels ((adapter (provider)
               (or (getf adapters provider)
                   (setf (getf adapters provider)
                         (ecase provider
                           (:claude-code (make-assistant-sidecar-boundary))
                           (:codex (make-assistant-configured-codex-boundary))
                           (:ollama (make-assistant-configured-ollama-boundary))))))
             (unknown-reason ()
               (format nil "~a is not a provider; use claude-code, codex or ollama"
                       (assistant-setting-value :provider)))
             (current ()
               "Return the selected adapter, stopping the previous one on a switch."
               (let ((provider (assistant-selected-provider)))
                 (when provider
                   (sb-thread:with-mutex (lock)
                     (unless (eq provider active)
                       (when active
                         (ignore-errors
                          (assistant-boundary-stop (adapter active))))
                       (setf active provider)))
                   (adapter provider))))
             (disabled-reason ()
               "The claude sidecar checks NSHELL_AI_DISABLE itself; the other
adapters are blocked here so the switch holds whichever provider is selected."
               (when (and (uiop:getenv "NSHELL_AI_DISABLE")
                          (not (eq :claude-code (assistant-selected-provider))))
                 "NSHELL_AI_DISABLE is set"))
             (forward (accessor &rest arguments)
               (let ((boundary (current)))
                 (if boundary
                     (apply (funcall accessor boundary) arguments)
                     (values nil (unknown-reason)))))
             (note-finished (event)
               (when (and (assistant-model-event-p event)
                          (member (assistant-model-event-kind event)
                                  '(:result :stream-error :stream-ended)))
                 (pushnew active *assistant-announced-providers*))))
      (make-assistant-model-boundary
       :start-fn (lambda ()
                   (let ((reason (disabled-reason)))
                     (if reason
                         (values nil reason)
                         (forward #'assistant-model-boundary-start-fn))))
       :request-fn (lambda (generation payload)
                     (if (disabled-reason)
                         nil
                         (forward #'assistant-model-boundary-request-fn
                                  generation payload)))
       :poll-fn (lambda (generation)
                  (let ((boundary (current)))
                    (if boundary
                        (multiple-value-bind (event present-p)
                            (funcall (assistant-model-boundary-poll-fn boundary)
                                     generation)
                          (when present-p (note-finished event))
                          (values event present-p))
                        (values nil nil))))
       :stop-fn (lambda () (forward #'assistant-model-boundary-stop-fn))
       :status-fn (lambda ()
                    (let ((boundary (current))
                          (provider (assistant-selected-provider))
                          (disabled (disabled-reason)))
                      (cond
                        (disabled
                         (list :provider provider :state :unavailable
                               :reason disabled))
                        (boundary
                         (append (list :provider provider)
                                 (assistant-boundary-status-snapshot boundary)))
                        (t
                         (list :state :unavailable
                               :reason (unknown-reason))))))))))
