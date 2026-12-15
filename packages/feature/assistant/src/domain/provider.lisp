(in-package #:nshell.feature.assistant)

;;; Provider names, destinations, and the pure rules each adapter applies to
;;; what a provider sends back (proposal/09).

(defparameter +assistant-providers+ '(:claude-code :codex :ollama))

(defparameter +assistant-default-provider+ :claude-code)

(defparameter +assistant-default-ollama-host+ "http://localhost:11434")

(defparameter +assistant-codex-risk-notice+
  "codex: the sandbox is read-only, but the model can read files before nshell stops a turn that tries to run a command."
  "Shown when the provider is switched to codex, and repeated in the docs.")

(defun assistant-provider-from-name (value)
  "Return the provider keyword named by VALUE (a string, symbol or keyword), or NIL."
  (let* ((text (cond ((null value) nil)
                     ((stringp value) value)
                     ((symbolp value) (symbol-name value))))
         (name (and text (string-downcase (string-left-trim ":" text)))))
    (find name +assistant-providers+
          :key (lambda (provider) (string-downcase (symbol-name provider)))
          :test #'equal)))

(defun assistant-provider-name (provider)
  (string-downcase (symbol-name provider)))

(defun assistant-provider-label (provider)
  "The two-letter {ai} prompt label."
  (ecase provider
    (:claude-code "cc")
    (:codex "cx")
    (:ollama "ol")))

(defun assistant-ollama-host-name (host)
  "The host name in HOST, without scheme, port, path or IPv6 brackets."
  (let* ((scheme (search "://" host))
         (authority (subseq host (if scheme (+ scheme 3) 0)))
         (authority (subseq authority 0 (position #\/ authority))))
    (string-downcase
     (if (and (plusp (length authority)) (char= #\[ (char authority 0)))
         (subseq authority 1 (position #\] authority))
         (subseq authority 0 (position #\: authority))))))

(defun assistant-ollama-host-local-p (host)
  (and (member (assistant-ollama-host-name host) '("localhost" "127.0.0.1" "::1")
               :test #'string=)
       t))

(defun assistant-provider-destination (provider &key host)
  "Return the one-line description of where PROVIDER sends the data."
  (ecase provider
    (:claude-code "Anthropic (Claude Code login)")
    (:codex "OpenAI (codex login)")
    (:ollama
     (let ((host (or host +assistant-default-ollama-host+)))
       (if (assistant-ollama-host-local-p host)
           (format nil "~a (this machine; data stays local)" host)
           (format nil "~a (remote host from OLLAMA_HOST or ai set host)" host))))))

(defun assistant-provider-isolation-text (provider)
  "What `ai status` may claim about PROVIDER once it is ready."
  (ecase provider
    ((:claude-code :ollama)
     "verified at startup: no tools, no MCP servers, structured output")
    (:codex
     "read-only sandbox; a tool use is detected and the turn is aborted, not prevented")))

;;; Proposals

(defparameter +assistant-proposal-keys+ '("command" "reason" "risk"))

(defun assistant-proposal-from-text (text)
  "Parse TEXT as the proposal object.  Return (values ALIST NIL) or (values NIL REASON)."
  (handler-case
      (let ((object (and (stringp text)
                         (json-kit:parse text :object-type :alist
                                              :array-type :list))))
        (cond
          ((not (and (consp object) (every #'consp object)))
           (values nil "the reply is not a JSON object"))
          ((set-exclusive-or (mapcar #'car object) +assistant-proposal-keys+
                             :test #'equal)
           (values nil "the reply must have exactly command, reason and risk"))
          ((notevery (lambda (entry) (stringp (cdr entry))) object)
           (values nil "command, reason and risk must be strings"))
          (t (values (mapcar (lambda (key) (assoc key object :test #'equal))
                             +assistant-proposal-keys+)
                     nil))))
    (error () (values nil "the reply is not valid JSON"))))

(defun assistant-proposal-result-payload (proposal &key usage)
  "The :result event payload the REPL reads a finished proposal from."
  (append (list (cons "type" "result")
                (cons "subtype" "success")
                (cons "is_error" nil)
                (cons "structured_output" proposal))
          (when usage (list (cons "usage" usage)))))

;;; codex

(defun assistant-codex-arguments (&key schema-path directory model)
  "The `codex exec` argument list.  The prompt is read from stdin (\"-\")."
  (append (list "exec" "--json" "--ephemeral"
                "--sandbox" "read-only"
                "--ignore-user-config" "--ignore-rules"
                "--skip-git-repo-check"
                "--output-schema" schema-path
                "-C" directory)
          (when model (list "-m" model))
          (list "-")))

(defparameter +assistant-codex-forbidden-flags+
  '("--dangerously-bypass-approvals-and-sandbox" "--full-auto" "--add-dir"
    "--cloud" "--remote" "--enable" "--oss" "--profile" "-p" "--worktree"
    "--approve-for-me" "--dangerously-bypass-hook-trust")
  "Flags that widen what codex may do; the adapter never sends them.")

(defun assistant-codex-arguments-safe-p (arguments directory)
  "True when ARGUMENTS keep codex read-only, config-free, ephemeral and rooted at DIRECTORY."
  (flet ((value-after (flag)
           (second (member flag arguments :test #'string=))))
    (and (equal (first arguments) "exec")
         (member "--json" arguments :test #'string=)
         (member "--ephemeral" arguments :test #'string=)
         (member "--ignore-user-config" arguments :test #'string=)
         (equal (value-after "--sandbox") "read-only")
         (equal (value-after "-C") directory)
         (notany (lambda (flag) (member flag arguments :test #'string=))
                 +assistant-codex-forbidden-flags+)
         t)))

(defun %assistant-codex-field (object key)
  (cdr (assoc key object :test #'string=)))

(defun assistant-codex-event-classify (object)
  "Classify one `codex exec --json` event.
Return one of (:message TEXT), (:done USAGE), (:failed MESSAGE),
(:forbidden ITEM-TYPE) or (:ignore).  An item whose type is not agent_message
or reasoning is forbidden, whatever event announces it."
  (let ((type (%assistant-codex-field object "type"))
        (item (%assistant-codex-field object "item")))
    (cond
      ((and (stringp type) (> (length type) 5) (string= "item." type :end2 5))
       (let ((item-type (%assistant-codex-field item "type")))
         (cond
           ((equal item-type "reasoning") (list :ignore))
           ((equal item-type "agent_message")
            (if (equal type "item.completed")
                (list :message (%assistant-codex-field item "text"))
                (list :ignore)))
           (t (list :forbidden (if (stringp item-type) item-type "unknown"))))))
      ((equal type "turn.completed")
       (list :done (%assistant-codex-field object "usage")))
      ((equal type "turn.failed")
       (list :failed (or (%assistant-codex-field
                          (%assistant-codex-field object "error") "message")
                         "codex turn failed")))
      ((equal type "error")
       (list :failed (or (%assistant-codex-field object "message")
                         "codex reported an error")))
      (t (list :ignore)))))

(defun assistant-codex-usage (usage)
  "Map codex token usage to the usage object `record-assistant-result-usage` reads."
  (list (cons "input_tokens" (or (%assistant-codex-field usage "input_tokens") 0))
        (cons "output_tokens" (or (%assistant-codex-field usage "output_tokens") 0))))

;;; Ollama

(defun assistant-ollama-version-ok-p (response)
  (and (consp response)
       (stringp (cdr (assoc "version" response :test #'string=)))
       t))

(defun assistant-ollama-model-installed-p (tags model)
  "True when the /api/tags response TAGS lists MODEL (`qwen3` matches `qwen3:latest`)."
  (let ((models (cdr (assoc "models" tags :test #'string=))))
    (and (stringp model)
         (some (lambda (entry)
                 (let ((name (or (cdr (assoc "name" entry :test #'string=))
                                 (cdr (assoc "model" entry :test #'string=)))))
                   (and (stringp name)
                        (or (string= name model)
                            (and (not (find #\: model))
                                 (string= name (concatenate 'string model ":latest")))))))
               models)
         t)))

(defun assistant-ollama-response-proposal (response)
  "Read the /api/chat RESPONSE.  Return (values PROPOSAL USAGE NIL) or (values NIL NIL REASON).
A response that carries tool_calls is rejected: the request offered no tools."
  (let* ((message (cdr (assoc "message" response :test #'string=)))
         (tool-calls (cdr (assoc "tool_calls" message :test #'string=))))
    (if tool-calls
        (values nil nil "ollama returned tool_calls although no tools were offered")
        (multiple-value-bind (proposal reason)
            (assistant-proposal-from-text
             (cdr (assoc "content" message :test #'string=)))
          (if proposal
              (values proposal
                      (list (cons "input_tokens"
                                  (or (cdr (assoc "prompt_eval_count" response
                                                  :test #'string=))
                                      0))
                            (cons "output_tokens"
                                  (or (cdr (assoc "eval_count" response
                                                  :test #'string=))
                                      0)))
                      nil)
              (values nil nil reason))))))
