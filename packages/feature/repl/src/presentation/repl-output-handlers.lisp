;;; REPL output-event execution helpers
(in-package #:nshell.presentation)
(declaim (special nshell.infrastructure.acl:*command-not-found-hook*))
(defun %read-command-failure-restart-choice (condition continue-restart return-restart)
  (let ((selected-p nil))
    (format t
            "~%nshell: ~a failed with status ~d.~%[1] Ignore and continue; Ctrl-C returns to the prompt.~%> "
            (nshell.application:command-failed-command condition)
            (nshell.application:command-failed-status condition))
    (finish-output)
    (loop for event =
            (nshell.infrastructure.terminal:read-key-event
             :interrupt-predicate
             (lambda ()
               (when (nshell.infrastructure.acl:consume-sigint-received-p)
                 t)))
          for event-type =
            (and event (nshell.domain.input:key-event-type event))
          do (cond
               ((null event)
                (error "End of input while waiting for command failure choice."))
               ((eq event-type :ctrl-c)
                (terpri)
                (invoke-restart
                 return-restart
                 (nshell.application:command-failed-status condition)))
               ((eq event-type :char)
                (let ((char (nshell.domain.input:key-event-char event)))
                  (if (char= char (code-char 49))
                      (unless selected-p
                        (setf selected-p t)
                        (write-char char)
                        (finish-output))
                      (setf selected-p nil))))
               ((eq event-type :backspace)
                (when selected-p
                  (write-string (format nil "~c ~c" (code-char 8) (code-char 8)))
                  (finish-output))
                (setf selected-p nil))
               ((eq event-type :enter)
                (terpri)
                (if selected-p
                    (invoke-restart continue-restart)
                    (progn
                      (format t "Enter 1 to ignore and continue, or press Ctrl-C to return to the prompt.~%> ")
                      (finish-output))))
               (t
                (setf selected-p nil))))))
(defun call-with-command-failure-restarts (thunk)
  (let ((nshell.application:*interactive-top-level-p* t))
    (let ((results
            (multiple-value-list
             (restart-case
                 (handler-bind
                     ((nshell.application:command-failed
                        (lambda (condition)
                          (let ((continue-restart
                                  (find-restart
                                   'nshell.application::continue-command-failure
                                   condition)))
                            (when continue-restart
                              (%read-command-failure-restart-choice
                               condition
                               continue-restart
                               (find-restart
                                'return-command-failure-to-prompt)))))))
                   (funcall thunk))
               (return-command-failure-to-prompt (status)
                 (values nil status))))))
      (unless (integerp (second results))
        (error 'type-error :datum (second results) :expected-type 'integer))
      (values-list results))))

(defmacro with-reset-rendered-prompt-state-and-prompt-cont (&body body)
  "For handlers whose BODY leaves the terminal in a state CLEAR-RENDERED-PROMPT
cannot navigate from the old geometry -- BODY already committed the prior
render to scrollback with its own output (a trailing newline, a screen clear),
or handed the terminal to a program outside nshell's tracking. The next
RENDER-PROMPT-CONT must start from a blank slate rather than walk rows
computed against a layout that no longer describes what is on screen."
  `(progn
     ,@body
     (reset-rendered-prompt-state)
     (lambda () (render-prompt-cont))))

(defmacro with-cleared-rendered-completions-and-reset-prompt-cont (&body body)
  `(with-reset-rendered-prompt-state-and-prompt-cont
     (clear-rendered-completions)
     ,@body))

(defmacro with-cleared-rendered-completions-and-prompt-cont (&body body)
  "For in-place redraws (typing, cursor movement, history/completion
browsing) where the previously rendered prompt is still on screen exactly as
*PROMPT-RENDERED-LINES* and *PROMPT-RENDERED-CURSOR-ROW* describe it. The
returned RENDER-PROMPT-CONT calls CLEAR-RENDERED-PROMPT, which needs that live
geometry to walk up and erase every row of a wrapped prompt+input; resetting
it here first -- as the reset-based wrapper does -- makes CLEAR-RENDERED-PROMPT
believe nothing is rendered, so it erases only the current line and leaves the
wrapped line's other rows on screen as stale duplicates."
  `(progn
     ,@body
     (lambda () (render-prompt-cont))))

(defmacro define-output-event-handler (name wrapper &body body)
  `(defun ,name ()
     (,wrapper
      ,@body)))

(defmacro %set-command-failure-state (exit-code)
  `(progn
     (setf *last-exit-code* ,exit-code
           *last-command-duration-ms* nil
           *last-command-output* nil
           *failure-explain-available-p* (not (zerop ,exit-code))
           *input-state* (make-repl-input-state))
     (dolist (name '("?" "status"))
       (setf *environment*
             (nshell.domain.environment:env-set
              (ensure-environment) name (princ-to-string *last-exit-code*) nil)))))

(defun %elapsed-command-duration-ms (start-time end-time)
  (max 0
       (round (* 1000
                 (/ (- end-time start-time)
                    internal-time-units-per-second)))))

(defun refresh-current-input-state-suggestion
    (&optional (text (input-state-buffer *input-state*)))
  (let ((completion-path
          (nshell.domain.environment:env-get (ensure-environment) "PATH"))
        (filesystem *repl-filesystem*))
    (multiple-value-bind (suggestion replacement)
        (apply #'compute-suggestion *history*
               text
               :knowledge-base *kb*
               :path completion-path
               :filesystem filesystem
               :alias-table *aliases*
               :function-table (nshell.application:shell-function-name-table
                                *function-registry*)
               (repl-completion-environment-arguments))
      (setf (input-state-suggestion *input-state*) suggestion
            (input-state-suggestion-replacement *input-state*) (and suggestion replacement))
      (values suggestion replacement))))

(defun %assistant-boundary-ok-p (result)
  (eq :ok (nshell.feature.assistant:assistant-boundary-status result)))

(defun %assistant-boundary-failure-message (result fallback)
  (or (nshell.feature.assistant:assistant-boundary-message result)
      fallback))

(defun %assistant-last-command-context ()
  (or *last-command-text*
      (let ((entry (first (history-kit:history-entries *history*))))
        (and entry (history-kit:history-entry-text entry)))))
(defun %command-palette-entries ()
  (append
   (loop for name in (sort (remove-duplicates (%repl-known-command-names) :test (function string=)) (function string<))
         collect (list :kind :command :text name :insert name))
   (loop for entry in (history-kit:history-entries *history*)
         for text = (history-kit:history-entry-text entry)
         collect (list :kind :history :text text :insert text))
   (loop for name being the hash-keys of *abbreviations*
         using (hash-value expansion)
         collect (list :kind :abbreviation :text name :description expansion :insert name))
   (loop for (key . action) in (input-dispatch-bindings-listing)
         collect (list :kind :key :text (format nil "~a ~a" key action)
                       :insert (format nil "bind ~a ~a" key action)))
   (loop for name in (quote ("NSHELL_STATUS_LINE" "NSHELL_PROMPT" "NSHELL_RIGHT_PROMPT"))
         collect (list :kind :setting :text name :insert "set"))))
(progn
  (defvar *command-palette-entries* nil)
  (defun %palette-safe-text (text)
    (map (quote string)
         (lambda (character)
           (if (nshell.infrastructure.terminal:terminal-control-char-p character)
               #\Space character))
         (if (stringp text) text "")))
  (defun %render-command-palette ()
    (let* ((rows (%transient-panel-terminal-rows))
           (width (max 0 (1- (terminal-width))))
           (entries (%command-palette-filter *command-palette-entries* (input-state-search-query *input-state*)))
           (count (length entries))
           (selected (if (plusp count) (min (1- count) (input-state-search-index *input-state*)) 0))
           (body-rows (max 0 (- rows 3)))
           (start (max 0 (min (max 0 (- count body-rows))
                              (- selected (floor (max 0 (1- body-rows)) 2))))))
      (setf *input-state* (copy-input-state-with *input-state* :search-index selected))
      (nshell.infrastructure.terminal:ansi-clear-screen)
      (when (plusp rows)
        (nshell.infrastructure.terminal:ansi-move-cursor 1 1)
        (write-string (%truncate-string-to-width "command palette · Alt-P" width)))
      (when (> rows 1)
        (nshell.infrastructure.terminal:ansi-move-cursor 2 1)
        (write-string (%truncate-string-to-width (format nil "› ~a" (%palette-safe-text (input-state-search-query *input-state*))) width)))
      (loop for row below body-rows
            for index = (+ start row)
            for entry = (nth index entries)
            while entry
            do (nshell.infrastructure.terminal:ansi-move-cursor (+ row 3) 1)
               (write-string (%truncate-string-to-width
                              (format nil "~a ~a  ~a"
                                      (if (= index selected) "▸" " ")
                                      (%palette-safe-text (getf entry :text))
                                      (%palette-safe-text (getf entry :description)))
                              width)))
      (when (> rows 2)
        (nshell.infrastructure.terminal:ansi-move-cursor rows 1)
        (write-string (%truncate-string-to-width "Enter select · Esc cancel" width)))
      (finish-output)))
  (defun %process-command-palette-output-event (event)
    (case event
      (:palette-start
       (if (not (nshell.infrastructure.terminal:terminal-control-sequences-supported-p))
           (setf *input-state*
                 (copy-input-state-with *input-state* :mode
                                        (if (eq (input-state-mode *input-state*) :vi-palette)
                                            :vi-command :insert)))
           (progn
             (setf *command-palette-entries* (%command-palette-entries))
             (nshell.infrastructure.terminal:ansi-enable-alternate-screen)
             (handler-case (%render-command-palette)
               (error (condition)
                 (nshell.infrastructure.terminal:ansi-disable-alternate-screen)
                 (error condition)))))
       (lambda () (read-key-cont)))
      (:palette-update
       (%render-command-palette)
       (lambda () (read-key-cont)))
      (:palette-close
       (nshell.infrastructure.terminal:ansi-disable-alternate-screen)
       (clear-rendered-completions)
       (setf *command-palette-entries* nil)
       (lambda () (render-prompt-cont)))
      (:palette-accept
       (let* ((entries (%command-palette-filter *command-palette-entries* (input-state-search-query *input-state*)))
              (index (input-state-search-index *input-state*))
              (entry (and entries (nth (min index (1- (length entries))) entries))))
         (if (null entry)
             (lambda () (read-key-cont))
             (let* ((value (getf entry :insert))
                    (text (subseq value 0 (min (length value) +max-input-buffer-size+))))
               (setf *input-state*
                     (copy-input-state-with *input-state* :buffer text :cursor-pos (if (eq (input-state-mode *input-state*) :vi-palette)
                                                            (max 0 (1- (length text)))
                                                            (length text))
                                            :mode (if (eq (input-state-mode *input-state*) :vi-palette)
                                                      :vi-command :insert)
                                            :search-query "" :search-index 0)
                     *command-palette-entries* nil)
               (nshell.infrastructure.terminal:ansi-disable-alternate-screen)
               (clear-rendered-completions)
               (lambda () (render-prompt-cont)))))))))

(defun %assistant-git-context ()
  (multiple-value-bind (branch dirty-p)
      (nshell.infrastructure.acl:get-git-status (boundary-current-directory))
    (when branch
      (if dirty-p
          (format nil "~a dirty" branch)
          branch))))

(defun %assistant-context ()
  (let ((bindings
          (nshell.domain.environment:env-bindings (ensure-environment))))
    (nshell.feature.assistant:assemble-assistant-context
     :command (%assistant-last-command-context)
     :exit *last-exit-code*
     :duration-ms *last-command-duration-ms*
     :cwd (boundary-current-directory)
     :git-status (%assistant-git-context)
     :last-output (if (eq *assistant-request-kind* :why) (nshell.application:last-command-output-tail) *last-command-output*)
     :environment-names
     (mapcar #'nshell.domain.environment:env-binding-name bindings)
     :denylist-paths
     nshell.feature.assistant:+assistant-default-denylist-paths+
     :denylist-commands
     nshell.feature.assistant:+assistant-default-denylist-commands+
     :denylist-values
     (%assistant-environment-denylist-values bindings))))

(defun %assistant-payload-field (payload key)
  (when (listp payload)
    (loop for entry in payload
          when (and (consp entry)
                    (stringp (car entry))
                    (string= key (car entry)))
            do (return (cdr entry)))))

(defun %assistant-content-proposal-text (content)
  (cond
    ((stringp content) content)
    ((listp content)
     (or (%assistant-proposal-text content)
         (some #'%assistant-content-proposal-text content)))))

(defun %assistant-proposal-text (payload)
  (cond
    ((null payload) nil)
    ((stringp payload) payload)
    ((listp payload)
     (or (let ((command (%assistant-payload-field payload "command")))
           (and (stringp command) command))
         (%assistant-proposal-text
          (%assistant-payload-field payload "structured_output"))
         (let ((text (%assistant-payload-field payload "text")))
           (and (stringp text) text))
         (%assistant-proposal-text
          (%assistant-payload-field payload "message"))
         (%assistant-content-proposal-text
          (%assistant-payload-field payload "content"))))))

(defun %assistant-proposal-assessment (text)
  (handler-case
      (let ((reader-results
              (nshell.domain.parsing:read-submission
               text
               :reader-context (%repl-reader-context-for-source text))))
        (if (and
             reader-results
             (every
              (function nshell.domain.parsing:reader-result-p)
              reader-results))
            (multiple-value-bind (effects classification)
             ;; The context the line will run in, so the classifier resolves
             ;; aliases and functions as the gate and the executor do.
             (nshell.feature.assistant:command-effects
              reader-results
              :resolve (nshell.application:assistant-command-resolver
                        (%make-repl-shell-context)))
             (values :classified classification nil effects))
            (values :parse-error nil
                    (format nil "解釈できない提案: ~a" text))))
    (nshell.domain.parsing:sexp-reader-error ()
      (values :parse-error nil
              (format nil "解釈できない提案: ~a" text)))))

(defun %assistant-explain-text (payload)
  (labels ((payload-text (value)
             (cond
               ((stringp value) value)
               ((consp value) (object-text value))))
           (object-text (object)
             (or (let ((text (%assistant-payload-field object "explanation")))
                   (and (stringp text) text))
                 (let ((text (%assistant-payload-field object "answer")))
                   (and (stringp text) text))
                 (let ((text (%assistant-payload-field object "text")))
                   (and (stringp text) text))
                 (let* ((proposal (%assistant-payload-field object "structured_output"))
                        (reason (%assistant-payload-field proposal "reason")))
                   (when (and (stringp reason) (plusp (length reason)))
                     (let ((split (and (eq *assistant-request-kind* :why)
                                       (or (uiop:string-prefix-p "原因:" reason)
                                           (uiop:string-prefix-p "原因：" reason))
                                       (or (search "確認:" reason)
                                           (search "確認：" reason)))))
                       (if split
                           (let* ((prefix (string-right-trim '(#\Space #\Tab)
                                                             (subseq reason 0 split)))
                                  (end (if (uiop:string-suffix-p prefix "\\n")
                                           (- (length prefix) 2)
                                           (length prefix))))
                             (if (char= (char prefix (1- end)) #\Newline)
                                 reason
                                 (concatenate 'string (subseq prefix 0 end)
                                              (string #\Newline) (subseq reason split))))
                           reason))))
                 (payload-text (%assistant-payload-field object "result"))
                 (payload-text (%assistant-payload-field object "message"))
                 (let ((content (%assistant-payload-field object "content")))
                   (when content
                     (content-text content)))))
           (content-text (content)
             (cond
               ((stringp content) content)
               ((consp content)
                (or (object-text content)
                    (some #'payload-text content))))))
    (payload-text payload)))

(defun %assistant-explain-candidate-text (value)
  (cond
    ((stringp value) value)
    ((listp value)
     (or (let ((command (%assistant-payload-field value "command")))
           (and (stringp command) command))
         (let ((text (%assistant-payload-field value "text")))
           (and (stringp text) text))
         (let ((command (%assistant-payload-field value "command_line")))
           (and (stringp command) command))))))

(defun %assistant-explain-candidates (payload)
  (let* ((structured (%assistant-payload-field payload "structured_output"))
         (source (or (%assistant-payload-field structured "next_steps")
                     (%assistant-payload-field structured "next-steps")
                     (%assistant-payload-field structured "suggestions")
                     (%assistant-payload-field payload "next_steps")
                     (%assistant-payload-field payload "next-steps")
                     (%assistant-payload-field payload "suggestions")))
         (items (cond
                  ((null source) nil)
                  ((stringp source) (list source))
                  ((and (listp source)
                        (or (%assistant-payload-field source "command")
                            (%assistant-payload-field source "text")
                            (%assistant-payload-field source "command_line")))
                   (list source))
                  (t source))))
    (loop for item in items
          for text = (%assistant-explain-candidate-text item)
          when (and text (plusp (length text)))
            collect text into candidates
          finally (return (subseq candidates 0 (min 3 (length candidates)))))))

(defun %return-from-explain-with-message (message)
  (clear-rendered-completions)
  (clear-rendered-transient-panel)
  (setf *assistant-model-event-handler* nil
        *assistant-turn-started-at* nil
        *assistant-last-event-at* nil
        *assistant-request-kind* nil
        *input-state* (copy-input-state-with *input-state* :mode :insert))
  (render-prompt-cont)
  (render-transient-panel (list message)))

(defun %handle-explain-result (event)
  (let* ((payload (nshell.feature.assistant:assistant-model-event-payload event))
         (text (%assistant-explain-text payload))
         (candidates (%assistant-explain-candidates payload)))
    (clear-rendered-completions)
    (clear-rendered-transient-panel)
    (setf *assistant-model-event-handler* nil
          *assistant-turn-started-at* nil
          *assistant-request-kind* nil
          *input-state* (copy-input-state-with *input-state* :mode :insert))
    (if candidates
        (%open-ai-panel (first candidates)
                        :context (format nil "~a~@[~%Other suggestions:~%~{~a~%~}~]"
                                         (or text "") (rest candidates)))
        (%open-ai-panel nil :context (or text "AI 応答に説明がありません")))))

(defun %handle-explain-model-event (event)
  (case (nshell.feature.assistant:assistant-model-event-kind event)
    (:result (%handle-explain-result event))
    ((:stream-error :rate-limit-event)
     (%return-from-explain-with-message
      (%assistant-event-reason event "AI 応答を受け取れませんでした")))
    (:stream-ended
     (%return-from-explain-with-message "AI 応答が終了しました"))
    (otherwise
     (when *assistant-turn-started-at*
       (render-assistant-progress-panel *assistant-turn-started-at*)))))

(defun %install-assistant-proposal (text)
  "Put the AI proposal TEXT in the input line without approving it."
  (let ((state *input-state*))
    (setf *assistant-command-approval* nil
          *input-state*
          (copy-input-state-clearing-completion
           state
           :buffer text
           :cursor-pos (length text)
           :mode :insert
           :ask-original-buffer :clear
           :ask-original-cursor :clear
           :ask-original-mode :clear
           :undo-stack (cons (input-edit-snapshot state)
                             (input-state-undo-stack state))
           :redo-stack nil
           :proposal-origin t))))
(defun %apply-diagnostic-fix ()
  (let ((text (input-state-pending-fix *input-state*)))
    (when text
      (multiple-value-bind (level reason) (%assistant-proposal-level text)
        (declare (ignore reason))
        (if (member level (quote (:safe :confirm)) :test (function eq))
            (%install-assistant-proposal text)
            (setf *input-state* (copy-input-state-with *input-state* :pending-fix nil)))))))

(defun %ai-panel-assessment-snapshot (text)
  (multiple-value-bind (status classification reason effects)
      (%assistant-proposal-assessment text)
    (if (eq status :classified)
        (list text
              (nshell.feature.assistant:assistant-safety-result-classification classification)
              (nshell.feature.assistant:assistant-safety-result-rule-name classification)
              (nshell.feature.assistant:assistant-safety-result-reason classification)
              effects)
        (list text :block "parse" reason nil))))

(defun %render-ai-panel ()
  (let* ((proposal (input-state-panel-proposal *input-state*))
         (snapshot (and proposal (%ai-panel-assessment-snapshot proposal)))
         (title (cond (*agent-session*
                       (format nil "agent · step ~d/~d"
                               (nshell.application:agent-session-steps-used *agent-session*)
                               (nshell.application:agent-session-max-steps *agent-session*)))
                      (proposal "proposal")
                      (t "explanation")))
         (effects (fifth snapshot)))
    (setf *ai-panel-snapshot* snapshot)
    (render-prompt-cont)
    (render-transient-panel
     (ai-panel-lines title proposal (second snapshot)
                     (if effects (format nil "~{~a~^, ~}" effects) "none known")
                     (or (third snapshot) "unknown")
                     (if proposal
                         (format nil "~a~@[~%~a~]" (or (fourth snapshot) "") *ai-panel-context*)
                         (or *ai-panel-context* ""))
                     (eq (input-state-mode *input-state*) :ai-panel-details)
                     (max 1 (- (terminal-width) 4))))))

(defun %open-ai-panel (text &key context)
  (let ((original-cursor (input-state-ask-original-cursor *input-state*)))
    (when original-cursor
      (setf *input-state*
            (copy-input-state-with *input-state*
                                   :buffer (input-state-ask-original-buffer *input-state*)
                                   :cursor-pos original-cursor
                                   :ask-original-buffer :clear
                                   :ask-original-cursor :clear
                                   :ask-original-mode :clear))))
  (setf *ai-panel-context* context
        *input-state* (copy-input-state-with *input-state* :mode :ai-panel :panel-proposal text))
  (%render-ai-panel))

(defun %process-ai-panel-output-event (event)
  (case event
    (:panel-explain
     (%render-ai-panel)
     (lambda () (read-key-cont)))
    (:panel-edit
     (cond
       ((null (input-state-panel-proposal *input-state*))
        (lambda () (read-key-cont)))
       ((eq :block (second (%ai-panel-assessment-snapshot
                            (input-state-panel-proposal *input-state*))))
        (%render-ai-panel)
        (lambda () (read-key-cont)))
       (t
        (clear-rendered-transient-panel)
        (if *agent-session*
            (%agent-enter-editing)
            (progn
              (%install-assistant-proposal (input-state-panel-proposal *input-state*))
              (setf *input-state* (copy-input-state-with *input-state* :mode :insert :panel-proposal nil))
              (lambda () (render-prompt-cont)))))))
    ((:panel-discard :panel-cancel)
     (if *agent-session*
         (if (eq event :panel-discard)
             (%agent-skip-current-step)
             (%finish-agent-session "canceled"))
         (progn
           (clear-rendered-transient-panel)
           (setf *input-state* (copy-input-state-with *input-state* :mode :insert :panel-proposal nil)
                 *assistant-command-approval* nil
                 *ai-panel-snapshot* nil
                 *ai-panel-context* nil)
           (lambda () (render-prompt-cont)))))
    (:panel-execute
     (let ((text (input-state-panel-proposal *input-state*)))
       (if (null text)
           (lambda () (read-key-cont))
           (let* ((assessment (%ai-panel-assessment-snapshot text))
                  (level (second assessment)))
             (cond
               ((or (not (equal assessment *ai-panel-snapshot*)) (eq level :block))
                (%render-ai-panel)
                (lambda () (read-key-cont)))
               (*agent-session*
                (setf *input-state* (copy-input-state-with *input-state* :buffer text :cursor-pos (length text)
                                                         :mode :insert :panel-proposal nil)
                      *assistant-command-approval* (cons text level))
                (%agent-execute-current-step))
               (t
                (clear-rendered-transient-panel)
                (%install-assistant-proposal text)
                (setf *input-state* (copy-input-state-with *input-state* :mode :insert :panel-proposal nil)
                      *assistant-command-approval* (and (eq level :confirm) (cons text :pending))
                      *ai-panel-snapshot* nil
                      *ai-panel-context* nil)
                (%execute-command-line text)))))))
    (otherwise (lambda () (read-key-cont)))))

(defun %assistant-event-reason (event fallback)
  (let ((payload (nshell.feature.assistant:assistant-model-event-payload event)))
    (or (and (listp payload)
             (or (%assistant-payload-field payload "message")
                 (%assistant-payload-field payload "reason")
                 (%assistant-payload-field payload "error")))
        (and (eq :rate-limit-event
                 (nshell.feature.assistant:assistant-model-event-kind event))
             (let ((info (%assistant-payload-field payload "rate_limit_info")))
               (when (listp info)
                 (let ((status (%assistant-payload-field info "status")))
                   (and status
                        (format nil "AI rate limit: ~a" status))))))
        fallback)))

(defun %return-from-ask-with-message (message)
  (case *assistant-request-kind*
    (:agent (return-from %return-from-ask-with-message (%finish-agent-session message)))
    (:why (return-from %return-from-ask-with-message (%return-from-explain-with-message message))))
  (clear-rendered-completions)
  (clear-rendered-transient-panel)
  (clear-rendered-prompt)
  (format t "~%nshell: ~a~%" message)
  (setf *input-state* (make-repl-input-state)
        *assistant-model-event-handler* nil
        *assistant-turn-started-at* nil
        *assistant-last-event-at* nil
        *assistant-request-kind* nil
        *assistant-command-approval* nil)
  (reset-rendered-prompt-state)
  (lambda () (render-prompt-cont)))

(define-output-event-handler %process-ask-start-output-event
    with-cleared-rendered-completions-and-prompt-cont
    (setf *assistant-last-cancel-at* nil
          *assistant-request-kind* :ask))

(define-output-event-handler %process-ask-cancel-output-event
    with-cleared-rendered-completions-and-prompt-cont
    (%request-current-input-state-suggestion))

(defun %ask-model-terminal-event-p (event)
  (let ((kind (nshell.feature.assistant:assistant-model-event-kind event)))
    (or (member kind '(:result :stream-ended :stream-error) :test #'eq)
        (and (eq kind :rate-limit-event)
             (equal "rejected"
                    (%assistant-payload-field
                     (%assistant-payload-field
                      (nshell.feature.assistant:assistant-model-event-payload event)
                      "rate_limit_info")
                     "status"))))))

(defun %handle-ask-model-event (event)
  (let ((kind (nshell.feature.assistant:assistant-model-event-kind event))
        (payload (nshell.feature.assistant:assistant-model-event-payload event)))
    (case kind
      (:result (nshell.feature.assistant:record-assistant-result-usage payload))
      (:rate-limit-event (nshell.feature.assistant:record-assistant-rate-limit payload)))
    (when (and (eq kind :rate-limit-event) (not (%ask-model-terminal-event-p event)))
      (return-from %handle-ask-model-event nil))
    (cond
      ((eq *assistant-request-kind* :agent) (%handle-agent-model-event event))
      ((member *assistant-request-kind* (quote (:explain :why))) (%handle-explain-model-event event))
      (t
       (case kind
         (:result
          (let ((proposal (%assistant-proposal-text payload)))
            (if (or (null proposal) (zerop (length proposal)))
                (%return-from-ask-with-message "AI 応答に提案がありません")
                (multiple-value-bind (status classification reason effects)
                    (%assistant-proposal-assessment proposal)
                  (setf *assistant-model-event-handler* nil
                        *assistant-turn-started-at* nil
                        *assistant-last-event-at* nil)
                  (clear-rendered-transient-panel)
                  (cond
                    ((eq status :parse-error)
                     (setf *input-state* (make-repl-input-state)
                           *assistant-command-approval* nil)
                     (render-transient-panel (list reason))
                     (render-prompt-cont))
                    ((eq :block (nshell.feature.assistant:assistant-safety-result-classification classification))
                     (setf *input-state* (make-repl-input-state)
                           *assistant-command-approval* nil)
                     (render-transient-panel
                      (ai-panel-lines "proposal" "" :block
                                      (if effects (format nil "~{~a~^, ~}" effects) "none known")
                                      (or (nshell.feature.assistant:assistant-safety-result-rule-name classification) "unknown")
                                      (nshell.feature.assistant:assistant-safety-result-reason classification)
                                      nil (max 1 (- (terminal-width) 4))))
                     (render-prompt-cont))
                    (t (%open-ai-panel proposal)))))))
         ((:stream-error :rate-limit-event)
          (%return-from-ask-with-message (%assistant-event-reason event "AI 応答を受け取れませんでした")))
         (:stream-ended (%return-from-ask-with-message "AI 応答が終了しました"))
         (otherwise
          (when *assistant-turn-started-at*
            (render-assistant-progress-panel *assistant-turn-started-at*))))))))

(defun %report-assistant-audit-failure ()
  "Report this session's first unrecorded AI request on stderr.

A rendered prompt is erased first, so the caller must render it again. After a
command, when no prompt is on screen yet, the command's output is kept. A
failure to write the report is ignored: it must not stop the request."
  (unless *assistant-audit-failure-reported-p*
    (setf *assistant-audit-failure-reported-p* t)
    (clear-rendered-transient-panel)
    (if (and *prompt-hook-pending-p* (%fresh-line-supported-p))
        (%ensure-fresh-line)
        (clear-rendered-prompt))
    (finish-output *standard-output*)
    (ignore-errors
      (format *error-output*
              "nshell: could not record this AI request in the audit log, so `ai log` will not show it; later failures in this session are not reported~%")
      (finish-output *error-output*))))

(defun %process-ask-submit-output-event ()
  (clear-rendered-completions)
  (let* ((text (cond
                 ((and (eq *assistant-request-kind* :why)
                       (eq (nshell.feature.assistant:assistant-selected-provider) :ollama))
                  "Explain the last failure. Put two short Japanese lines in reason, starting with 原因 and 確認. Give one safe check. Leave command and risk empty.")
                 ((member *assistant-request-kind* '(:explain :why))
                  "Explain the last failed command and suggest up to three next steps.")
                 (t (input-state-buffer *input-state*))))
         (generation
           (setf *assistant-turn-generation*
                 (nshell.feature.assistant:next-assistant-turn-generation
                  *assistant-turn-generation*)))
         (raw-payload
           (nshell.feature.assistant:make-assistant-user-payload
            text :context (%assistant-context)))
         (payload
           (nshell.feature.assistant:redact-payload
            raw-payload
            :denylist-paths
            nshell.feature.assistant:+assistant-default-denylist-paths+
            :denylist-commands
            nshell.feature.assistant:+assistant-default-denylist-commands+
            :denylist-values
            (%assistant-environment-denylist-values
             (nshell.domain.environment:env-bindings
              (ensure-environment)))))
         (start-result (nshell.feature.assistant:assistant-model-start)))
    (setf *assistant-last-cancel-at* nil)

    (unless (%assistant-boundary-ok-p start-result)
      (return-from %process-ask-submit-output-event
        (%return-from-ask-with-message
         (format nil "AI 未接続: ~a"
                 (%assistant-boundary-failure-message
                  start-result "assistant model boundary is unavailable")))))
    (when *assistant-session-id*
      (unless (nshell.feature.assistant:append-assistant-audit-entry
               payload nil
               :denylist-values
               (%assistant-environment-denylist-values
                (nshell.domain.environment:env-bindings (ensure-environment))))
        (%report-assistant-audit-failure)))
    (let ((request-result
            (nshell.feature.assistant:assistant-model-request
             generation payload)))
      (unless (%assistant-boundary-ok-p request-result)
        (return-from %process-ask-submit-output-event
          (%return-from-ask-with-message
           (format nil "AI 要求を送信できません: ~a"
                   (%assistant-boundary-failure-message
                    request-result "assistant model request failed")))))
      (setf *assistant-turn-started-at* (boundary-monotonic))
      (setf *assistant-last-event-at* *assistant-turn-started-at*)
      (setf *assistant-model-event-handler* #'%handle-ask-model-event)
      (render-prompt-cont)
      (render-assistant-progress-panel *assistant-turn-started-at*)
      (lambda () (read-key-cont)))))

(defun %assistant-cancel-repeat-p (now)
  (let ((last-cancel-at *assistant-last-cancel-at*))
    (and last-cancel-at
         (<= 0 (- now last-cancel-at) +assistant-cancel-window-ticks+))))

(defun %process-ask-cancel-turn-output-event ()
  (cond
    ((eq *assistant-request-kind* :agent)
     (let* ((now (boundary-monotonic))
            (repeat-p (%assistant-cancel-repeat-p now))
            (starting-p (eq :starting
                            (getf (nshell.feature.assistant:assistant-model-status)
                                  :state)))
            (generation
              (setf *assistant-turn-generation*
                    (nshell.feature.assistant:next-assistant-turn-generation
                     *assistant-turn-generation*)))
            (stop-result (when (or repeat-p starting-p)
                           (nshell.feature.assistant:assistant-model-stop)))
            (start-result (when repeat-p
                            (nshell.feature.assistant:assistant-model-start))))
       (declare (ignore generation))
       (setf *assistant-last-cancel-at* (unless repeat-p now))
       (prog1
           (%finish-agent-session "canceled")
         (when (and repeat-p
                    (not (%assistant-boundary-ok-p start-result)))
           (format t "nshell: AI sidecar restart failed: ~a~%"
                   (%assistant-boundary-failure-message
                    start-result "assistant model boundary is unavailable")))
         (when (and repeat-p
                    (not (%assistant-boundary-ok-p stop-result)))
           (format t "nshell: AI sidecar stop failed: ~a~%"
                   (%assistant-boundary-failure-message
                    stop-result "assistant model boundary is unavailable"))))))
    (t
     (let* ((now (boundary-monotonic))
            (repeat-p (%assistant-cancel-repeat-p now))
            (starting-p (eq :starting
                            (getf (nshell.feature.assistant:assistant-model-status)
                                  :state)))
            (generation
              (setf *assistant-turn-generation*
                    (nshell.feature.assistant:next-assistant-turn-generation
                     *assistant-turn-generation*)))
            (stop-result (when (or repeat-p starting-p)
                           (nshell.feature.assistant:assistant-model-stop)))
            (start-result (when repeat-p
                            (nshell.feature.assistant:assistant-model-start))))
       (declare (ignore generation))
       (clear-rendered-completions)
       (clear-rendered-transient-panel)
       (clear-rendered-prompt)
       (setf *input-state* (if (eq *assistant-request-kind* :why)
                               (copy-input-state-with *input-state* :mode :insert)
                               (make-repl-input-state))
             *assistant-model-event-handler* nil
             *assistant-turn-started-at* nil
             *assistant-last-event-at* nil
             *assistant-request-kind* nil
             *assistant-last-cancel-at* (unless repeat-p now))
       (format t "~%nshell: AI turn canceled~%")
       (when (and repeat-p
                  (not (%assistant-boundary-ok-p start-result)))
         (format t "nshell: AI sidecar restart failed: ~a~%"
                 (%assistant-boundary-failure-message
                  start-result "assistant model boundary is unavailable")))
       (when (and repeat-p
                  (not (%assistant-boundary-ok-p stop-result)))
         (format t "nshell: AI sidecar stop failed: ~a~%"
                 (%assistant-boundary-failure-message
                  stop-result "assistant model boundary is unavailable")))
       (reset-rendered-prompt-state)
       (lambda () (render-prompt-cont))))))
(defun %execute-empty-input ()
  (with-reset-rendered-prompt-state-and-prompt-cont
    (%commit-rendered-input)
    (setf *last-command-duration-ms* nil)
    (setf *last-command-output* nil
          *failure-explain-available-p* nil)
    (setf *prompt-hook-pending-p* t)
    (setf *assistant-command-approval* nil)
    (progn
      (setf *osc133-state* :none)
      (setf *input-state* (make-repl-input-state)))))

(defun %blank-command-text-p (text)
  (every (lambda (character)
           (find character (list #\Space #\Tab #\Newline #\Return)))
         text))

(defun %assistant-approval-level (text)
  "Return the level of the approval record for TEXT, or NIL."
  (let ((approval *assistant-command-approval*))
    (and approval
         (string= text (car approval))
         (cdr approval))))

(progn
  (defun %human-display-resolve (node path)
    (let* ((expanded
             (if (and (member path (quote (:bare-line :reader)))
                      (not (nshell.domain.parsing:command-node-force-external-p node))
                      (not (nshell.domain.parsing:command-node-command-quote-style node)))
                 (nshell.application:expand-command-alias-node node *aliases*)
                 node))
           (name (nshell.domain.parsing:command-node-command expanded)))
      (cond
        ((eq path :query-tilde)
         (and (plusp (length name)) (char= (char name 0) #\~)))
        ((eq path :sexp-head)
         (if (or (gethash name *aliases*)
                 (%repl-function-p name)
                 (nth-value 1 (nshell.application:lookup-builtin-binding name)))
             :command-island
             (let ((symbol (find-symbol (string-upcase name) "COMMON-LISP")))
               (if (and symbol
                        (or (special-operator-p symbol)
                            (macro-function symbol)
                            (fboundp symbol)))
                   :host-form
                   :command-island))))
        ((or (nshell.domain.parsing:command-node-force-external-p node)
             (%repl-function-p name))
         (values (if (nshell.domain.parsing:command-node-force-external-p node)
                     :external
                     :shell-function)
                 expanded))
        ((nth-value 1 (nshell.application:lookup-builtin-binding name))
         (values :builtin expanded))
        (t (values :external expanded)))))

  (defun %human-display-assessment (text)
    (handler-case
        (let ((results
                (nshell.domain.parsing:read-submission
                 text :reader-context (%repl-reader-context-for-source text))))
          (if (and results
                   (every (function nshell.domain.parsing:reader-result-p) results))
              (values :classified
                      (nshell.feature.assistant:classify-ast
                       results :resolve (function %human-display-resolve))
                      nil)
              (values :parse-error nil nil)))
      (nshell.domain.parsing:sexp-reader-error ()
        (values :parse-error nil nil))))

  (defun %human-danger-assessment (text)
    (if (and *human-danger-cache*
             (equal (list 0 (length text) text) (first *human-danger-cache*)))
        (values-list (rest *human-danger-cache*))
        (multiple-value-bind (status classification reason)
            (if *human-danger-final-p*
                (%assistant-proposal-assessment text)
                (%human-display-assessment text))
          (let ((level (when (eq status :classified)
                         (nshell.feature.assistant:assistant-safety-result-classification
                          classification)))
                (explanation (if (eq status :classified)
                                 (nshell.feature.assistant:assistant-safety-result-reason
                                  classification)
                                 reason))
                (reasons (when (eq status :classified)
                           (nshell.feature.assistant:assistant-safety-result-reasons
                            classification))))
            (setf *human-danger-cache* (list (list 0 (length text) text)
                                             level explanation reasons))
            (values level explanation reasons)))))

  (defvar *human-block-confirmation-source* nil)

  (defun %human-block-confirmation-required-p (text &optional (source text))
    (multiple-value-bind (level reason)
        (let ((*human-danger-final-p* t)
              (*human-danger-cache* nil))
          (%human-danger-assessment text))
      (cond
        ((not (eq level :block))
         (setf *human-block-confirmation* nil)
         nil)
        ((equal text (car *human-block-confirmation*))
         (setf *human-block-confirmation* nil)
         nil)
        (t
         (setf *human-block-confirmation* (cons text reason)
               *human-block-confirmation-source* source)
         (values t reason)))))

  (defun %human-danger-lines (text width)
    "The indicator rows for TEXT and its level. A typed line whose only reason to
be confirmed is that its commands are unknown gets no row."
    (multiple-value-bind (level reason reasons) (%human-danger-assessment text)
      (when (and *human-block-confirmation*
                 (equal text *human-block-confirmation-source*))
        (setf level :block
              reason (cdr *human-block-confirmation*)))
      (when (and (eq level :confirm) reasons)
        (let ((notable (find "classify/unknown-command" reasons
                             :key #'car :test-not #'equal)))
          (cond
            (notable (setf reason (cdr notable)))
            ((not (and *input-state*
                       (input-state-proposal-origin *input-state*)))
             (setf level nil)))))
      (when (member level '(:confirm :block))
        (let* ((description
                 (format nil "● ~(~a~)~@[  ~a~]~a"
                         level reason
                         (if (and (eq level :block)
                                  *human-block-confirmation*
                                  (equal text *human-block-confirmation-source*))
                             " · もう一度 Enter で実行"
                             "")))
               (visible
                 (nshell.infrastructure.terminal:terminal-visible-text
                  description nil)))
          (values (%ai-panel-wrap-line visible (max 1 width)) level)))))

  (defun %assistant-proposal-level (text)
    "Return the safety level of TEXT and its reason; unreadable text is :BLOCK."
  (multiple-value-bind (status classification reason)
      (%assistant-proposal-assessment text)
    (if (eq status :classified)
        (values (nshell.feature.assistant:assistant-safety-result-classification
                 classification)
                (nshell.feature.assistant:assistant-safety-result-reason
                 classification))
        (values :block reason)))))

(defun %assistant-enter-approval (text)
  "Record the Enter on the AI-originated TEXT and return its approval level,
plus the classification reason when the level is :BLOCK.
A block line gets no record, so no number of Enters runs it. A pending
record turns into :CONFIRM before the safe check, so a line the gate
stopped (for example after alias expansion) can be approved even though
TEXT itself still classifies as safe (D-P1-5 3.1)."
  (multiple-value-bind (enter-level reason) (%assistant-proposal-level text)
    (if (eq enter-level :block)
        (progn
          (setf *assistant-command-approval* nil)
          (values :block reason))
        (let ((level (cond
                       ((eq :pending (%assistant-approval-level text)) :confirm)
                       ((eq :safe enter-level) :safe)
                       (t :pending))))
          (setf *assistant-command-approval* (cons text level))
          level))))

(defun %assistant-proposal-confirmation-required-p (text)
  "Return :PENDING or :BLOCK (and a reason) when Enter must not run TEXT."
  (when (and *input-state*
             (input-state-proposal-origin *input-state*)
             (not (%blank-command-text-p text)))
    (multiple-value-bind (level reason) (%assistant-enter-approval text)
      (when (member level '(:pending :block) :test #'eq)
        (values level reason)))))

(defun %current-execution-origin ()
  (cond
    (*agent-session* :agent)
    ((and *input-state* (input-state-proposal-origin *input-state*)) :proposal)
    (t :typed)))

(defun %current-execution-approval ()
  (let ((level (and *input-state*
                    (%assistant-approval-level
                     (input-state-buffer *input-state*)))))
    (and (member level '(:safe :confirm)) level)))

(defun %confirm-assistant-proposal (&optional (level :pending) reason)
  (clear-rendered-transient-panel)
  (if (eq level :block)
      (progn
        (render-transient-panel (list (format nil "AI proposal blocked: ~a" reason)))
        (lambda () (render-prompt-cont)))
      (progn
        (setf *ai-panel-context* nil
              *input-state* (copy-input-state-with *input-state* :mode :ai-panel :panel-proposal (input-state-buffer *input-state*)))
        (%render-ai-panel)
        (lambda () (read-key-cont)))))

(defun %history-command-text (text)
  "TEXT as history keeps it: without trailing spaces and newlines, as in fish,
except one that a backslash escapes."
  (let ((end (length (string-right-trim '(#\Space #\Newline) text))))
    (if (and (< end (length text))
             (oddp (- end (length (string-right-trim "\\" (subseq text 0 end))))))
        (subseq text 0 (1+ end))
        (subseq text 0 end))))

(defun %execute-complete-command (ast text &optional evaluator)
  (with-reset-rendered-prompt-state-and-prompt-cont
   (progn
     (clear-rendered-completions)
     (clear-rendered-transient-panel)
     (%commit-rendered-input)
     (setf *osc133-state* :command)
     (%emit-terminal-integration-sequence :osc133 "C")
     (%emit-terminal-integration-sequence
      :title
      (format nil "nshell: ~a | ~a" (boundary-current-directory) text)))
   (%refresh-history-from-file)
   (sync-exported-environment)
   ;; Time the command through the clock boundary (real clock == monotonic
   ;; get-internal-real-time), so a fake clock makes duration deterministic.
   (let ((start-time (boundary-monotonic)) (timestamp (get-universal-time))
         (cwd (boundary-current-directory))
         (host (boundary-hostname))
         (origin (%current-execution-origin))
         (approval-text (and *input-state* (input-state-buffer *input-state*)))
         (nshell.application:*execution-gate-stopped-p* nil)
         (exit-code nil) (pending-diagnostic-fix nil) (missing-diagnostics (list nil (sb-thread:make-mutex)))) (unwind-protect
         (let ((nshell.infrastructure.acl:*command-not-found-hook*
                (lambda (command) (setf *command-not-found-command* command) (nshell.application:run-shell-hooks :command-not-found command) (unless *agent-session* (let ((diagnostic (missing-command-diagnostic command text nshell.infrastructure.acl:*external-command-span* (%repl-known-command-names)))) (sb-thread:with-mutex ((second missing-diagnostics)) (push diagnostic (first missing-diagnostics))) (values "" t)))))
               (nshell.application:*execution-origin* origin)
               (nshell.application:*execution-approval*
                (%current-execution-approval)))
           (setf *command-not-found-command* nil)
           (setf *last-command-output* nil
                 *last-command-interrupted-p* nil)
           (setf exit-code
     (or
      (%call-interruptibly
       (lambda ()
         (unless (nshell.infrastructure.acl:termination-exit-status)
           (nshell.application:run-shell-hooks :preexec text))
         nil)
       (lambda (signal)
         (setf *last-command-interrupted-p* t)
         (%set-command-failure-state (+ 128 signal))
         (+ 128 signal))
       :keep-pending (constantly t))
      (call-with-long-command-title-progress
       (lambda ()
      (%call-with-repl-command-output-collection
       (lambda () (or (if evaluator
              (handler-case
                  (funcall evaluator)
                (nshell.domain.parsing:sexp-reader-error (condition)
                  (progn (setf pending-diagnostic-fix (single-diagnostic-fix-input (condition-error-diagnostic condition text))) (%write-condition-diagnostic *error-output* condition text (terminal-width)))
                  (%set-command-failure-state 2)
                  2)
                (nshell.application:sexp-evaluation-syntax-error (condition)
                  (progn (setf pending-diagnostic-fix (single-diagnostic-fix-input (condition-error-diagnostic condition text))) (%write-condition-diagnostic *error-output* condition text (terminal-width)))
                  1)
                (nshell.application:lisp-evaluation-error (condition)
                  (progn (setf pending-diagnostic-fix (single-diagnostic-fix-input (condition-error-diagnostic condition text))) (%write-condition-diagnostic (%repl-lisp-diagnostic-stream) condition text (terminal-width)))
                  1)
                (nshell.application:command-macro-expansion-error (condition)
                  (progn (setf pending-diagnostic-fix (single-diagnostic-fix-input (condition-error-diagnostic condition text))) (%write-condition-diagnostic *error-output* condition text (terminal-width)))
                  1))
              (execute-ast ast))
          0))))
       cwd text :enabled (not *agent-session*)))))
       (let ((recorded-exit-code
               (progn
                 (let* ((diagnostics (nreverse (first missing-diagnostics)))
                        (with-fixes (remove-if-not
                                     (lambda (diagnostic)
                                       (nshell.domain.diagnostics:error-diagnostic-fixes diagnostic))
                                     diagnostics))
                        (short-p (equal (funcall *prompt-format-environment-reader*
                                                 "NSHELL_DIAGNOSTIC")
                                        "short")))
                   (when diagnostics
                     (setf pending-diagnostic-fix
                           (and (not short-p) (= (length with-fixes) 1)
                                (single-diagnostic-fix-input (first with-fixes))))
                     (dolist (diagnostic diagnostics)
                       (format *error-output* "~{~a~%~}"
                               (if short-p
                                   (list (short-missing-command-line diagnostic))
                                   (format-error-diagnostic-lines
                                    diagnostic text (terminal-width)
                                    :offer-apply-p (= (length with-fixes) 1)))))))
                 (if (integerp exit-code) exit-code 1))))
         (let ((duration-ms (%elapsed-command-duration-ms
                             start-time
                             (boundary-monotonic))))
           (setf *last-exit-code* recorded-exit-code
                 *last-command-duration-ms* duration-ms
                 *failure-explain-available-p* (not (zerop recorded-exit-code))
                 *prompt-hook-pending-p* t)
           (progn
  ;; Writing to a terminal that is gone would enter the crash recovery.
  (when (and *interactive-terminal-installed-p*
             (not (nshell.infrastructure.acl:termination-exit-status))
             (not *agent-session*)
             (%failure-detail-enabled-p)
             (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
             (not (zerop recorded-exit-code)))
    (terpri)
    (%write-styled (format nil "✗ ~d  · ai why (Alt-W)" recorded-exit-code)
                   :error (nshell.domain.configuration:config-theme *config*))
    (terpri))
  (%run-repl-hooks-interruptibly :postexec text recorded-exit-code duration-ms))
           (unless (or *agent-session*
                       (nshell.infrastructure.acl:termination-exit-status))
             (emit-long-command-notification
              text recorded-exit-code duration-ms))
           (cond
             ((not (and (= recorded-exit-code 127) *command-not-found-command*)))
             ((not *agent-session*)
              (setf *command-not-found-fallback-text* text
                    *preserve-transient-panel-on-next-prompt-p*
                    (%failure-detail-enabled-p)
                    *transient-panel-content*
                    (when (%failure-detail-enabled-p) '("⌃] で AI に聞く"))))
             (t
              (setf *last-command-output*
                    (or *last-command-output*
                        (format nil "nshell: ~a: command not found~%"
                                *command-not-found-command*))
                    *command-not-found-fallback-text* nil)))
           (when (and *history-persistence-enabled-p*
                      (not (and (plusp (length text))
                                (char= (char text 0) #\Space))))
             (let ((history-text (%history-command-text text)))
               (multiple-value-bind (history record)
                   (nshell.infrastructure.persistence:history-record-add
                    *history* history-text
                    :timestamp timestamp
                    :cwd cwd
                    :exit-code recorded-exit-code
                    :duration-ms duration-ms
                    :origin origin
                    :host host)
                 (declare (ignore history))
                 (setf *history-walk* nil)
                 (let ((nshell.infrastructure.persistence:*history-record-to-append*
                        record))
                   (%append-own-history-entry history-text)))
               (setf (gethash history-text *history-seen-command-texts*) t)))
           (setf *last-command-text* text
                 *assistant-pending-transcript*
                 (list :session-id *assistant-session-id*
                       :timestamp timestamp
                       :cwd cwd
                       :text text
                       :exit recorded-exit-code
                       :duration-ms duration-ms
                       :origin origin
                       :output-head *last-command-output*
                       :denylist-paths
                       nshell.feature.assistant:+assistant-default-denylist-paths+
                       :denylist-commands
                       nshell.feature.assistant:+assistant-default-denylist-commands+
                       :denylist-values
                       (%assistant-environment-denylist-values
                        (nshell.domain.environment:env-bindings
                         (ensure-environment)))))
           (progn
             (setf *command-not-found-command* nil)
             (%emit-terminal-integration-sequence
              :osc133
              (format nil "D;~d" recorded-exit-code))
             (setf *osc133-state* :none)))))
     (%note-suggestion-history-changed)
     (cond
       (nshell.application:*execution-gate-stopped-p*
        ;; The gate refused the line: keep it, and let the next Enter approve
        ;; it at the confirm level (D-P1-5 3.1).
        (setf *assistant-command-approval* (cons approval-text :pending)))
       (t
        (setf *assistant-command-approval* nil)
        (unless *agent-session*
          (setf *input-state*
                (%next-line-input-state *input-state*
                                        pending-diagnostic-fix))))))))

(defun %next-line-input-state (previous pending-fix)
  "The empty line that follows an executed one. Enter leaves vi in insert mode
before running, so a line run from normal or visual mode stays there, as fish
does after #."
  (let ((mode (and previous (input-state-mode previous)))
        (next (copy-input-state-with (make-repl-input-state)
                                     :pending-fix pending-fix)))
    (case mode
      (:vi-command (copy-input-state-with next :mode mode))
      (:vi-visual (copy-input-state-with next :mode mode :vi-visual-anchor 0))
      (otherwise next))))

(defun %execute-incomplete-command (result &optional explicit-indent)
  (%commit-rendered-input)
  (reset-rendered-prompt-state)
  (multiple-value-bind (continued-state output)
      (insert-newline-at-cursor
       *input-state*
       :indent
       (or explicit-indent
           (if (or (nshell.domain.parsing:parse-diagnostic-kind-p
                    result :trailing-continuation)
                   (nshell.domain.parsing:parse-diagnostic-kind-p
                    result :unclosed-block))
               2
               0)))
    (declare (ignore output))
    (setf *input-state* continued-state))
  (lambda () (render-prompt-cont)))

(defun %execute-new-reader-command-line (text)
  (if (every (lambda (character)
               (find character (list #\Space #\Tab #\Newline #\Return)))
             text)
      (%execute-empty-input)
      (let ((reader-context (%repl-reader-context-for-source text)))
        (multiple-value-bind (expanded-text expansion-error)
            (if (eq reader-context :bare-line)
                (nshell.domain.history:history-expand-line *history* text)
                (values text nil))
          (cond
            (expansion-error
             (with-reset-rendered-prompt-state-and-prompt-cont
               (progn
                 (%commit-rendered-input)
                 (format t "nshell: ~a~%" expansion-error)
                 (setf *osc133-state* :none))
               (%set-command-failure-state 2)))
            ((every (lambda (character)
                      (find character
                            (list #\Space #\Tab #\Newline #\Return)))
                    expanded-text)
             (%execute-empty-input))
            ((and *input-state*
                  (not (input-state-proposal-origin *input-state*))
                  (%human-block-confirmation-required-p expanded-text text))
             (lambda () (render-prompt-cont)))
            (t
             (let* ((scan-result
                      (%repl-input-scan-result
                       expanded-text (length expanded-text) reader-context))
                    (function-parse-result
                      (when
                          (nshell.application:function-definition-line-p
                           expanded-text)
                        (nshell.domain.parsing:parse-command-line
                         expanded-text))))
               (cond
                 ((and function-parse-result
                       (eq :incomplete
                           (nshell.domain.parsing:parse-result-state
                            function-parse-result)))
                  (%execute-incomplete-command function-parse-result))
                 ((and (eq :incomplete (nshell.domain.parsing:scan-result-status scan-result))
                       (not (and (eq reader-context :sexp)
                                 (handler-case
                                     (progn (nshell.domain.parsing:read-submission expanded-text :reader-context :sexp) nil)
                                   (nshell.domain.parsing:unsupported-syntax-error () t)
                                   (nshell.domain.parsing:sexp-reader-error () nil)))))
                  (%execute-incomplete-command
                   scan-result
                   (nshell.domain.parsing:scan-result-next-indent scan-result)))
                 (t
                  (%execute-complete-command
                   nil
                   expanded-text
                   (lambda ()
                     (%evaluate-repl-reader-submission
                      expanded-text reader-context))))))))))))
  (defun %execute-command-line (text)
    (multiple-value-bind (stop-level reason)
        (%assistant-proposal-confirmation-required-p text)
      (cond
        (stop-level (%confirm-assistant-proposal stop-level reason))
        (t (call-with-crash-capture
           (lambda ()
             (handler-case
                 (multiple-value-prog1 (%execute-new-reader-command-line text)
                   (setf *crash-streak* nil))
               ;; Raw mode could not be restored: end the session rather than
               ;; run the line editor on a cooked terminal. Not a crash.
               (nshell.infrastructure.terminal:terminal-mode-operation-failed
                   (condition)
                 (format *error-output* "~%nshell: ~a~%" condition)
                 (%set-command-failure-state 1)
                 (setf *running* nil)
                 +repl-exit+)))
           (lambda (crash)
             (if (%terminal-lost-p)
                 +repl-exit+
                 (progn
                   (if (%crash-storage-p crash)
                       (format t "~%nshell: storage exhausted~%")
                       (format t "~%nshell error: ~a~%" (%crash-message crash)))
                   (%record-crash-log crash *standard-output*)
                   (%set-command-failure-state 1)
                   (if (%note-interactive-crash crash)
                       (%end-session-after-crash)
                       (with-reset-rendered-prompt-state-and-prompt-cont))))))))))

  (defun %question-input-p (text)
    (and (>= (length text) 2) (char= (char text 0) #\?) (char= (char text 1) #\Space)))

  (defun %diagnose-repl-typo (text status)
    (when (and (stringp text) (eql status 127)
               (not (find-if (lambda (ch) (find ch (list #\| #\; #\& #\Newline))) text)))
      (let* ((start (position-if-not (lambda (ch) (find ch (list #\Space #\Tab))) text))
             (end (and start (or (position-if (lambda (ch) (find ch (list #\Space #\Tab))) text :start start) (length text))))
             (name (and start (subseq text start end)))
             (known (and name (%repl-known-command-names))))
        (when (and name (plusp (length name))
                   (not (member name known :test (function string=)))
                   (every (lambda (ch) (or (alphanumericp ch) (find ch "_-+."))) name))
          (first (nshell.feature.kb:diagnose-typo :input text :status status
                                                  :command-start start :command-end end
                                                  :known-commands known))))))

  (defun %repl-syntax-error-p (text status)
    (and (stringp text) (eql status 2)
         (handler-case
             (progn (nshell.domain.parsing:read-submission
                     text :reader-context (%repl-reader-context-for-source text)) nil)
           (nshell.domain.parsing:sexp-reader-error () t))))

  (defun %repl-missing-command-path-p (text status)
    (and (eql status 127) (stringp text) (plusp (length text))
         (char= (char text 0) #\/)
         (every (lambda (ch) (or (alphanumericp ch) (find ch "/._-+"))) text)
         (nshell.infrastructure.acl:missing-path-p text)))

  (defun %start-ai-why ()
  (setf *assistant-command-approval* nil
        *failure-explain-available-p* nil
        *command-not-found-fallback-text* nil)
  (if (or (not (integerp *last-exit-code*)) (zerop *last-exit-code*))
      (progn
        (%open-ai-panel nil :context "直前の失敗がありません")
        (lambda () (read-key-cont)))
      (let ((fix (%diagnose-repl-typo *last-command-text* *last-exit-code*))
            (diagnosis (nshell.feature.kb:diagnose-failure
                        :input *last-command-text* :status *last-exit-code*
                        :syntax-error-p (%repl-syntax-error-p *last-command-text* *last-exit-code*)
                        :missing-path-p (%repl-missing-command-path-p *last-command-text* *last-exit-code*)
                        :output (nshell.application:last-command-output-tail))))
        (cond
          (fix (%open-ai-panel (getf fix :input) :context (format nil "~a: ~a" (getf fix :rule) (getf fix :why)))
               (lambda () (read-key-cont)))
          (diagnosis (%open-ai-panel (getf diagnosis :input) :context (format nil "~a: ~a" (getf diagnosis :rule) (getf diagnosis :message)))
                     (lambda () (read-key-cont)))
          (t (setf *assistant-request-kind* :why
                   *input-state* (copy-input-state-with *input-state* :mode :ask-waiting))
             (process-output-event :ask-submit))))))

  (defun %start-ai-explain (text)
  (multiple-value-bind (status classification reason effects)
      (%assistant-proposal-assessment text)
    (%open-ai-panel nil
                    :context (if (eq status :classified)
                                 (format nil "Input: ~a~%Forms: ~s~%Effects: ~{~a~^, ~}~%Risk: ~(~a~)~%Rule: ~a~%Reason: ~a"
                                         text
                                         (mapcar (function nshell.domain.parsing:reader-result-form)
                                                 (nshell.domain.parsing:read-submission
                                                  text :reader-context (%repl-reader-context-for-source text)))
                                         effects
                                         (nshell.feature.assistant:assistant-safety-result-classification classification)
                                         (nshell.feature.assistant:assistant-safety-result-rule-name classification)
                                         (nshell.feature.assistant:assistant-safety-result-reason classification))
                                 reason))
    (lambda () (read-key-cont))))

  (defun %process-execute-output-event ()
  (clear-rendered-completions)
  (progn (clear-rendered-search-results) (%clear-repl-status-line))
  (let* ((text (input-state-buffer *input-state*))
         (trimmed (string-right-trim (list #\Space #\Tab) text)))
    (cond
      ((string= trimmed "ai why") (%start-ai-why))
      ((string= trimmed "ai explain") (%start-ai-explain ""))
      ((and (>= (length text) 11) (string= text "ai explain " :end1 11))
       (%start-ai-explain (subseq text 11)))
      ((%question-input-p text)
       (setf *assistant-request-kind* :ask
             *assistant-command-approval* nil
             *input-state* (copy-input-state-with *input-state* :buffer (subseq text 2)
                           :cursor-pos (- (length text) 2) :mode :ask-waiting
                           :ask-original-buffer "" :ask-original-cursor 0))
       (process-output-event :ask-submit))
      (t (%execute-command-line text)))))

  (define-output-event-handler %process-complete-output-event
    with-cleared-rendered-completions-and-prompt-cont
    (unless (%completion-session-valid-p *input-state*)
      (let ((base-state *input-state*))
        (multiple-value-bind (refreshed candidates) (%refresh-completion-session-state base-state)
          (setf *input-state*
                (cond ((null candidates) refreshed)
                      ((= (length candidates) 1)
                       (if (and (eq (input-state-mode base-state) :vi-visual)
                                (input-state-vi-visual-anchor base-state))
                           (let* ((seed (copy-input-state-with base-state
                                           :last-candidates candidates
                                           :completion-base-buffer (input-state-buffer base-state)
                                           :completion-base-cursor (input-state-cursor-pos base-state)
                                           :completion-pager (make-completion-pager
                                                              :tab :base-anchor (input-state-vi-visual-anchor base-state)))))
                             (clear-completion-session-state
                              (%fish-completion-preview seed (input-state-completion-pager seed))))
                           (clear-completion-session-state refreshed)))
                      (t (let* ((old-cursor (input-state-cursor-pos base-state))
                                (old-anchor (input-state-vi-visual-anchor base-state))
                                (position (input-state-cursor-pos refreshed))
                                (selecting-p (and (eq (input-state-mode base-state) :vi-visual)
                                                  old-anchor
                                                  (> position old-cursor)))
                                (backward-p (and selecting-p (> old-anchor old-cursor)))
                                (new-cursor (if (and selecting-p (<= old-anchor old-cursor))
                                                (%vi-previous-position (input-state-buffer refreshed) position)
                                                position))
                                (anchor (if backward-p
                                            (+ old-anchor
                                               (- (length (input-state-buffer refreshed))
                                                  (length (input-state-buffer base-state))))
                                            old-anchor))
                                (listed (copy-input-state-with refreshed
                                          :cursor-pos (if backward-p old-cursor new-cursor)
                                          :vi-visual-anchor (or anchor :clear)
                                          :last-candidates candidates
                                          :completion-base-buffer (input-state-buffer refreshed)
                                          :completion-base-cursor new-cursor
                                          :completion-pager (make-completion-pager
                                                              :tab :index -1 :base-anchor anchor
                                                              :restore-cursor (and backward-p old-cursor))
                                          :suggestion :clear)))
                           (if *completion-start-search-p*
                               (nth-value 0 (%reduce-fish-completion-pager
                                             listed (nshell.domain.input:make-key-event :ctrl-s nil nil nil)))
                               listed)))))))))

(define-output-event-handler %process-suggest-update-output-event
    with-cleared-rendered-completions-and-prompt-cont
    (setf *history-walk* nil)
    (%request-current-input-state-suggestion))

(define-output-event-handler %process-history-search-output-event
    with-cleared-rendered-completions-and-prompt-cont
    (let* ((query (input-state-search-query *input-state*))
           (entries (nshell.application:interactive-history-search-use-case
                     *history* query :cwd (boundary-current-directory)
                     :literal-length (input-state-search-literal-length
                                      *input-state*)))
           (texts (history-kit:history-entry-texts entries)))
      (setf *input-state*
            (apply-history-search-results-to-input-state *input-state* texts))))

(defun %history-text-proposal-origin-p (text)
  "True when the history entry for TEXT was run from an AI proposal or agent."
  (let ((history *history*))
    (dotimes (index (history-kit:history-count history) nil)
      (let ((entry (history-kit:history-entry-at history index)))
        (when (string= text (history-kit:history-entry-text entry))
          (return
            (and (member (nshell.infrastructure.persistence:history-record-origin
                          (nshell.infrastructure.persistence:history-record-for-entry
                           history entry))
                         '(:proposal :agent)
                         :test #'eq)
                 t)))))))

(defun %install-history-entry (entry proposal-origin)
  (setf *assistant-command-approval* nil
        *input-state*
        (make-replacement-input-state *input-state* entry
                                      :proposal-origin proposal-origin))
  (%request-current-input-state-suggestion))

(defun %take-history-steps ()
  "How many entries this history request walks: the vi count, or one."
  (let ((steps (%vi-session-value *input-state* :history-steps)))
    (when steps
      (setf *input-state* (%vi-session-with *input-state* :history-steps nil)))
    (or steps 1)))

(defstruct (%history-walk (:constructor %make-history-walk (history typed matches)))
  (history nil :read-only t)
  (typed "" :type string :read-only t)
  (matches #() :type simple-vector :read-only t)
  ;; -1 is the typed line; larger indexes are older matches.
  (index -1 :type fixnum))

(defun %history-walk-line (walk)
  (let ((index (%history-walk-index walk)))
    (if (minusp index)
        (%history-walk-typed walk)
        (svref (%history-walk-matches walk) index))))

(defun %current-history-walk ()
  "The walk in progress, or NIL once the line is no longer the one it showed, so
that an edited line starts a new search."
  (let ((walk *history-walk*))
    (and walk
         (eq (%history-walk-history walk) *history*)
         (string= (%history-walk-line walk) (input-state-buffer *input-state*))
         walk)))

(defun %history-line-suggested-p (text typed suggestion)
  "True when SUGGESTION is the rest of TEXT after TYPED, in any letter case."
  (let ((split (length typed)))
    (and (= (length text) (+ split (length suggestion)))
         (string-equal typed text :end2 split)
         (string= suggestion text :start2 split))))

(defun %suggested-history-line (texts typed suggestion)
  "The one line of TEXTS, newest first, that SUGGESTION shows after TYPED, or
NIL: the line as it reads on screen, else the newest in another letter case."
  (when suggestion
    (or (find (concatenate 'string typed suggestion) texts :test #'string=)
        (find-if (lambda (text)
                   (%history-line-suggested-p text typed suggestion))
                 texts))))

(defun %start-history-walk (typed &optional suggestion)
  "Collect, newest first and once each, the history lines containing TYPED. The
line SUGGESTION already shows after TYPED is left out, as in fish."
  (let* ((texts (history-kit:history-entry-texts
                 (history-kit:history-entries *history*)))
         (suggested (%suggested-history-line texts typed suggestion))
         (seen (make-hash-table :test #'equal))
         (matches nil))
    (setf (gethash typed seen) t)
    (when suggested
      (setf (gethash suggested seen) t))
    (dolist (text texts)
      (when (and (not (gethash text seen))
                 (history-search-match-start text typed))
        (setf (gethash text seen) t)
        (push text matches)))
    (%make-history-walk *history* typed (coerce (nreverse matches) 'simple-vector))))

(defun %history-walk-arrow-output (event)
  "The history output for an arrow that continues a walk showing a multi-line
entry, where it would otherwise only move between the entry's lines; else NIL."
  (let ((type (nshell.domain.input:key-event-type event)))
    (when (and (member type '(:up :down))
               (eq :insert (input-state-mode *input-state*))
               (null (input-state-completion-pager *input-state*))
               (not (gethash type *input-dispatch-user-keys*))
               (find #\Newline (input-state-buffer *input-state*)))
      (let ((walk (%current-history-walk)))
        (when (and walk (>= (%history-walk-index walk) 0))
          (if (eq type :up) :history-prev :history-next))))))

(define-output-event-handler %process-history-prev-output-event
    with-cleared-rendered-completions-and-prompt-cont
    (let ((walk (%current-history-walk))
          (steps (%take-history-steps)))
      (unless walk
        (setf walk (%start-history-walk (input-state-buffer *input-state*)
                                        (input-state-suggestion *input-state*))
              *history-walk* walk
              *history-navigation-proposal-origin*
              (input-state-proposal-origin *input-state*)))
      (let ((index (min (+ (%history-walk-index walk) steps)
                        (1- (length (%history-walk-matches walk))))))
        (when (> index (%history-walk-index walk))
          (setf (%history-walk-index walk) index)
          (let ((entry (%history-walk-line walk)))
            (%install-history-entry
             entry (%history-text-proposal-origin-p entry)))))))

(define-output-event-handler %process-history-next-output-event
    with-cleared-rendered-completions-and-prompt-cont
    (let ((walk (%current-history-walk))
          (steps (%take-history-steps)))
      (when (and walk (>= (%history-walk-index walk) 0))
        (setf (%history-walk-index walk)
              (max -1 (- (%history-walk-index walk) steps)))
        ;; Walking past the newest match returns the line the walk started
        ;; from, which keeps the origin it had then.
        (let ((entry (%history-walk-line walk)))
          (%install-history-entry
           entry
           (if (minusp (%history-walk-index walk))
               *history-navigation-proposal-origin*
               (%history-text-proposal-origin-p entry)))))))

  (define-output-event-handler %process-clear-screen-output-event
                               with-reset-rendered-prompt-state-and-prompt-cont
                               (nshell.infrastructure.terminal:ansi-clear-screen)
                               (nshell.infrastructure.terminal:ansi-move-cursor 1 1)
                               (reset-rendered-completion-state))

  (define-output-event-handler %process-clipboard-put-after-output-event
                               with-cleared-rendered-completions-and-prompt-cont
                               (vi-put-from-clipboard t))

  (define-output-event-handler %process-clipboard-put-before-output-event
                               with-cleared-rendered-completions-and-prompt-cont
                               (vi-put-from-clipboard nil))

  (define-output-event-handler %process-history-token-older-output-event
                               with-cleared-rendered-completions-and-prompt-cont
                               (history-token-search :older))

  (define-output-event-handler %process-history-token-newer-output-event
                               with-cleared-rendered-completions-and-prompt-cont
                               (history-token-search :newer))

  (define-output-event-handler %process-insert-last-argument-output-event
                               with-cleared-rendered-completions-and-prompt-cont
                               (when (eq (insert-history-last-argument) :suggest-update)
                                 (%request-current-input-state-suggestion)))
