(in-package #:nshell.presentation)

(defun %doctor-command-path (name)
  (first (nshell.domain.completion:command-path-candidates
          name (or (and *environment* (nshell.domain.environment:env-get *environment* "PATH"))
                   (host-kit:getenv "PATH") "")
          #'nshell.infrastructure.acl:executable-file-p :empty-directory ".")))

(defun %doctor-alias-target (text)
  (nshell.domain.parsing:with-complete-command-line (result node text)
    (declare (ignore result))
    (loop for current = node then
            (cond ((nshell.domain.parsing:pipeline-node-p current)
                   (first (nshell.domain.parsing:pipeline-node-commands current)))
                  ((nshell.domain.parsing:sequence-node-p current)
                   (first (nshell.domain.parsing:sequence-node-commands current)))
                  (t nil))
          while current
          when (nshell.domain.parsing:command-node-p current)
            return (nshell.domain.parsing:command-node-command current))))

(defun %doctor-bound-command-resolved-p (text)
  (let ((name (%doctor-alias-target text)))
    (and name
         (or (nth-value 1 (gethash name *aliases*))
             (nth-value 1 (gethash name *functions*))
             (nshell.application:lookup-builtin name)
             (%doctor-command-path name)))))

(defun %doctor-facts ()
  (let ((facts nil))
    (maphash (lambda (name value)
               (declare (ignore value))
               (when (%doctor-command-path name)
                 (push (list :abbr name) facts)
                 (push (list :command-on-path name) facts)))
             *abbreviations*)
    (maphash (lambda (name value)
               (let ((target (%doctor-alias-target value)))
                 (when target (push (list :alias-target name target) facts))))
             *aliases*)
    (dolist (fact (doctor-key-facts))
      (case (first fact)
        (:overwritten (push (cons :key-overwritten (rest fact)) facts))
        (:erased (push (cons :key-erased (rest fact)) facts))
        (:invalid (push (cons :key-invalid (rest fact)) facts))
        (:command (unless (%doctor-bound-command-resolved-p (third fact))
                    (push (cons :command-missing (rest fact)) facts)))))
    facts))

(defun %doctor-problem-row (problem)
  (case (first problem)
    (:abbr-shadows (list :warning (format nil "abbr ~a hides a command on PATH" (second problem))
                         (format nil "abbr --erase ~a" (second problem))))
    (:alias-cycle (list :warning (format nil "alias ~a belongs to a cycle" (second problem))
                        (format nil "alias --erase ~a" (second problem))))
    (:key-conflict (list :warning (format nil "key ~a overrides ~a with ~a" (second problem) (third problem) (fourth problem))
                         (format nil "Use bind --reset to restore defaults, or bind -e ~a to remove this binding." (second problem))))
    (:key-erased (list :info (format nil "default key ~a was erased" (second problem))
                       "Use bind --reset to restore defaults."))
    (:key-invalid (list :error (format nil "key ~a has an invalid action ~a" (second problem) (third problem))
                        "Use bind --reset to restore defaults."))
    (:command-missing (list :warning (format nil "key ~a command ~a cannot be resolved" (second problem) (third problem))
                            (format nil "Check the command or use bind -e ~a." (second problem))))))

(defun %doctor-terminal-row (json-p)
  (if (or json-p (not (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)))
      (list :info "terminal key delivery was not tested" "Run nshell doctor in an interactive terminal.")
      (let ((deadline (+ (get-internal-real-time) (* 5 internal-time-units-per-second))))
        (format t "Press Alt-Left within five seconds to test terminal keys: ")
        (finish-output)
        (unwind-protect
             (progn
               (nshell.infrastructure.terminal:enable-raw-mode)
               (let* ((event (nshell.infrastructure.terminal:read-key-event
                              :idle-predicate
                              (lambda ()
                                (when (>= (get-internal-real-time) deadline)
                                  (nshell.domain.input:make-key-event :none)))))
                      (received (and event (eq (nshell.domain.input:key-event-type event) :alt-left))))
                 (terpri)
                 (if received
                     (list :ok "terminal delivered Alt-Left" "")
                     (list :warning "terminal did not deliver Alt-Left" "Configure the terminal to send Option/Alt as Meta."))))
          (nshell.infrastructure.terminal:restore-terminal-mode 0)))))

(defun %doctor-provider-rows ()
  (loop for provider in '(:claude-code :codex :ollama)
        for result = (nshell.feature.assistant:assistant-provider-check provider)
        collect (list (if (getf result :ok-p) :ok :warning)
                      (format nil "AI ~a: ~a~{; ~a~}"
                              provider (if (getf result :ok-p) "ready" "not ready")
                              (loop for (label ok detail) in (getf result :checks)
                                    unless ok collect (format nil "~a: ~a" label detail)))
                      (if (getf result :ok-p) "" "Check the provider installation, login, and model configuration."))))

(defun run-doctor (&key json-p)
  (let ((*standard-output* *error-output*))
    (initialize-repl-state :history-p nil :load-config-p (not nshell.application:*safe-mode-p*)))
  (let ((rows (append (if nshell.application:*safe-mode-p*
                          (list (list :info "Configuration and AI checks skipped in safe mode." ""))
                          (mapcar #'%doctor-problem-row
                                  (nshell.feature.kb:doctor-problems (%doctor-facts))))
                      (list (%doctor-terminal-row json-p))
                      (unless nshell.application:*safe-mode-p* (%doctor-provider-rows)))))
    (if json-p
        (write-line
         (json-kit:stringify
          (json-kit:make-json-object
           (list (cons "checks"
                       (map 'vector
                            (lambda (row)
                              (json-kit:make-json-object
                               (list (cons "level" (string-downcase (symbol-name (first row))))
                                     (cons "message" (second row)) (cons "fix" (third row)))))
                            rows))))))
        (dolist (row rows)
          (format t "~a ~a~%" (case (first row) (:ok "✓") (:info "i") (:warning "!") (t "✗"))
                  (second row))
          (unless (string= (third row) "") (format t "  ~a~%" (third row)))))
    (if (find :error rows :key #'first) 1 0)))
