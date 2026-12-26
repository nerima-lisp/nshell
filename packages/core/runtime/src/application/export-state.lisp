(in-package #:nshell.application)

(defun %assistant-export-git-state (directory)
  (multiple-value-bind (branch dirty-p ready-p)
      (nshell.infrastructure.acl:get-git-status directory)
    (list :branch branch :dirty dirty-p :ready-p ready-p)))

(defun %assistant-export-job-listings ()
  (mapcar (lambda (listing)
            (list (cons "id" (job-listing-id listing))
                  (cons "status" (job-listing-status listing))
                  (cons "command" (job-listing-command listing))))
          (jobs)))

(defun %assistant-export-ai-state ()
  (let* ((status
           (nshell.feature.assistant:assistant-boundary-status-snapshot
            (nshell.feature.assistant:assistant-model-boundary)))
         (usage nshell.feature.assistant:*assistant-usage*))
    (list :connected (eq :ready (getf status :state))
          :turns (nshell.feature.assistant:assistant-usage-turns usage)
          :tokens (+ (nshell.feature.assistant:assistant-usage-input-tokens usage)
                     (nshell.feature.assistant:assistant-usage-output-tokens usage)))))

(defun export-assistant-transcript
    (&key session-id timestamp cwd text exit duration-ms origin output-head
          denylist-paths denylist-commands denylist-values)
  (nshell.feature.assistant:append-assistant-transcript-entry
   session-id
   (nshell.feature.assistant:make-assistant-transcript-entry
    :timestamp timestamp
    :cwd cwd
    :text text
    :exit exit
    :duration-ms duration-ms
    :origin origin
    :output-head output-head
    :git (%assistant-export-git-state cwd)
    :denylist-paths denylist-paths
    :denylist-commands denylist-commands
    :denylist-values denylist-values)))

(progn
  (defvar *assistant-snapshot-cache* nil)

  (defun %copy-assistant-snapshot-key (value)
    (typecase value
      (string (copy-seq value))
      (cons (cons (%copy-assistant-snapshot-key (car value))
                  (%copy-assistant-snapshot-key (cdr value))))
      (vector (copy-seq value))
      (t value)))

  (defun export-assistant-snapshot
      (&key session-id cwd last env-names denylist-paths denylist-commands
            denylist-values)
    (let* ((git (%assistant-export-git-state cwd))
           (jobs (%assistant-export-job-listings))
           (ai (%assistant-export-ai-state))
           (key (list session-id cwd last env-names denylist-paths denylist-commands
                      denylist-values git jobs ai
                      nshell.feature.assistant::+assistant-redacted-token+
                      nshell.feature.assistant::+assistant-known-token-prefixes+))
           (snapshot
             (if (and *assistant-snapshot-cache*
                      (equal key (car *assistant-snapshot-cache*)))
                 (cdr *assistant-snapshot-cache*)
                 (let ((snapshot
                         (nshell.feature.assistant:make-assistant-snapshot
                          :cwd cwd :git git :jobs jobs :last last
                          :env-names env-names :session-id session-id :ai ai
                          :denylist-paths denylist-paths
                          :denylist-commands denylist-commands
                          :denylist-values denylist-values)))
                   (setf *assistant-snapshot-cache*
                         (cons (%copy-assistant-snapshot-key key) snapshot))
                   snapshot))))
      (nshell.feature.assistant:write-assistant-snapshot snapshot))))
