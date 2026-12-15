(in-package #:nshell.application)

(defvar *ai-reset-handler* nil)

(defun %builtin-ai-usage ()
  (%builtin-usage "ai" "ai status|check|reset|log [N]|set [KEY VALUE]|why|explain [COMMAND]" 2))

(defun %ai-display-value (value)
  (if (or (null value) (equal "" value))
      "none"
      (princ-to-string value)))

(defun %ai-status-reason (reason)
  (if (or (eq reason :disabled-by-environment)
          (and (stringp reason)
               (string-equal
                (string-left-trim ":" reason)
                "disabled-by-environment")))
      "NSHELL_AI_DISABLE is set"
      reason))

(defun %ai-provider-lines (stream snapshot)
  (let ((provider (nshell.feature.assistant:assistant-selected-provider)))
    (if provider
        (progn
          (format stream "Provider: ~a (~a)~%"
                  (nshell.feature.assistant:assistant-provider-name provider)
                  (nshell.feature.assistant:assistant-provider-label provider))
          (format stream "Destination: ~a~%"
                  (nshell.feature.assistant:assistant-provider-destination-text
                   provider))
          (format stream "Isolation: ~a~%"
                  (if (eq :ready (getf snapshot :state))
                      (nshell.feature.assistant:assistant-provider-isolation-text
                       provider)
                      "not verified yet; it is checked when the provider starts")))
        (format stream "Provider: ~a (unknown)~%"
                (nshell.feature.assistant:assistant-setting-value :provider)))))

(defun %ai-check-output ()
  (let ((provider (nshell.feature.assistant:assistant-selected-provider)))
    (if (null provider)
        (format nil "ai: ~a is not a provider~%"
                (nshell.feature.assistant:assistant-setting-value :provider))
        (let ((result (nshell.feature.assistant:assistant-provider-check provider)))
          (with-output-to-string (stream)
            (format stream "~a: ~a~%"
                    (nshell.feature.assistant:assistant-provider-name provider)
                    (if (getf result :ok-p) "ok" "not ready"))
            (dolist (check (getf result :checks))
              (format stream "  ~a ~a: ~a~%"
                      (if (second check) "✓" "✗") (first check) (third check))))))))

(defun %ai-status-output ()
  (let* ((snapshot (nshell.feature.assistant:assistant-model-status))
         (usage nshell.feature.assistant:*assistant-usage*)
         (state (getf snapshot :state))
         (reason (getf snapshot :reason)))
    (with-output-to-string (stream)
      (%ai-provider-lines stream snapshot)
      (format stream "AI sidecar: ~a~%"
              (case state
                (:ready "ready")
                (:starting "starting")
                (:dead "dead; waiting for respawn")
                (:not-started "not started")
                (:unavailable "unavailable")
                (otherwise "unknown")))
      (when reason
        (format stream "Reason: ~a~%" (%ai-status-reason reason)))
      (format stream "Version: ~a~%"
              (%ai-display-value (getf snapshot :version)))
      (format stream "Turns: ~d~%"
              (nshell.feature.assistant:assistant-usage-turns usage))
      (format stream "Tokens: input ~d, output ~d~%"
              (nshell.feature.assistant:assistant-usage-input-tokens usage)
              (nshell.feature.assistant:assistant-usage-output-tokens usage))
      (format stream "Effort: ~a~%"
              (%ai-display-value
               (nshell.feature.assistant:assistant-setting-value :effort)))
      (format stream "Model: ~a~%"
              (%ai-display-value
               (nshell.feature.assistant:assistant-setting-value :model)))
      (format stream "Max steps: ~a~%"
              (%ai-display-value
               (nshell.feature.assistant:assistant-setting-value :max-steps)))
      (format stream "Budget: ~a~%"
              (%ai-display-value
               (nshell.feature.assistant:assistant-setting-value :budget)))
      (when (nshell.feature.assistant:assistant-usage-last-rate-limit-status
             usage)
        (format stream "Rate limit: ~a~%"
                (nshell.feature.assistant:assistant-usage-last-rate-limit-status
                 usage))))))

(defun %ai-settings-output ()
  (with-output-to-string (stream)
    (dolist (entry (nshell.feature.assistant:assistant-setting-list))
      (format stream "~a: ~a~%"
              (car entry)
              (%ai-display-value (cdr entry))))))

(defun %ai-log-count (value)
  (handler-case
      (let ((count (parse-integer value :junk-allowed nil)))
        (and (plusp count) count))
    (error () nil)))

(defun %ai-log-output (count)
  (multiple-value-bind (lines present-p)
      (nshell.feature.assistant:assistant-audit-tail count)
    (if present-p
        (if lines
            (format nil "~{~a~%~}" lines)
            "ai: audit log is empty~%")
        "ai: audit log does not exist yet~%")))

(defun %ai-set-follow-up (key)
  "Extra lines after `ai set KEY VALUE`: where a provider switch sends the data."
  (let ((provider (nshell.feature.assistant:assistant-selected-provider)))
    (cond
      ((and provider (string-equal key "provider"))
       (format nil "~a~%~@[~a~%~]"
               (nshell.feature.assistant:assistant-provider-switch-notice provider)
               (when (and (eq provider :ollama)
                          (null (nshell.feature.assistant:assistant-setting-value
                                 :model)))
                 "model を選んでください: ai set model qwen3")))
      (t ""))))

(defparameter +ai-provider-option-keys+ '("model" "host"))

(define-builtin %builtin-ai-provider (context args) (context)
  ;; (ai-provider :ollama :model "qwen3" :host "http://localhost:11434")
  (let ((provider (and args (first args)))
        (options (rest args)))
    (if (or (null provider) (oddp (length options)))
        (values (format nil "usage: ai-provider PROVIDER [:model NAME] [:host URL]~%") 2)
        (let ((settings (list (cons "provider" provider))))
          (loop for (key value) on options by #'cddr
                for name = (string-downcase (string-left-trim ":" (princ-to-string key)))
                do (if (member name +ai-provider-option-keys+ :test #'string=)
                       (push (cons name value) settings)
                       (return-from %builtin-ai-provider
                         (values (format nil "ai-provider: unknown option ~a~%" key) 2))))
          (dolist (setting (reverse settings) (values "" 0))
            (multiple-value-bind (ok reason)
                (nshell.feature.assistant:set-assistant-setting
                 (car setting) (cdr setting))
              (unless ok
                (return (values (format nil "ai-provider: ~a~%" reason) 2)))))))))

(define-builtin %builtin-ai (context args) (context)
  (cond
    ((null args)
     (%builtin-ai-usage))
    ((and (string-equal (first args) "status")
          (null (rest args)))
     (if (nshell.infrastructure.terminal:interactive-terminal-p)
         (values (%ai-status-output) 0)
         (values (format nil "AI is disabled in non-interactive sessions~%") 0)))
    ((and (string-equal (first args) "check")
          (null (rest args)))
     (if (nshell.infrastructure.terminal:interactive-terminal-p)
         (values (%ai-check-output) 0)
         (values (format nil "AI is disabled in non-interactive sessions~%") 0)))
    ((string-equal (first args) "reset")
     (if (rest args)
         (%builtin-ai-usage)
         (progn
           (if (functionp *ai-reset-handler*)
               (funcall *ai-reset-handler*)
               (nshell.feature.assistant:reset-assistant-usage))
           (values "AI conversation reset~%" 0))))
    ((string-equal (first args) "log")
     (let ((count (cond
                    ((null (rest args)) 10)
                    ((and (null (cddr args))
                          (%ai-log-count (second args)))
                     (%ai-log-count (second args))))))
       (if count
           (values (%ai-log-output count) 0)
           (%builtin-ai-usage))))
    ((string-equal (first args) "set")
     (cond
       ((null (rest args))
        (values (%ai-settings-output) 0))
       ((and (second args) (third args) (null (cdddr args)))
        (multiple-value-bind (ok reason)
            (nshell.feature.assistant:set-assistant-setting
             (second args) (third args))
          (if ok
              (values (format nil "~a set to ~a~%~a"
                              (second args) (third args)
                              (%ai-set-follow-up (second args)))
                      0)
              (values (format nil "ai: ~a~%" (or reason "invalid setting"))
                      2))))
       (t (%builtin-ai-usage))))
    (t (%builtin-ai-usage))))
