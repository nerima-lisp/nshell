(in-package #:nshell/test)

(defun %provider-codex-event (type &optional item-type)
  (list (cons "type" type)
        (cons "item" (and item-type
                          (list (cons "id" "item_0")
                                (cons "type" item-type)
                                (cons "text" "x"))))))

(defun %provider-with-environment (name value thunk)
  (let ((old (host-kit:getenv name)))
    (unwind-protect
         (progn (if value (sb-posix:setenv name value 1) (sb-posix:unsetenv name))
                (funcall thunk))
      (if old (sb-posix:setenv name old 1) (sb-posix:unsetenv name)))))

(describe "assistant-provider-names"
  (it "resolves provider names, keywords and init.lisp spellings"
    (expect :codex :to-be (nshell.feature.assistant:assistant-provider-from-name "codex"))
    (expect :ollama :to-be (nshell.feature.assistant:assistant-provider-from-name ":Ollama"))
    (expect :ollama :to-be (nshell.feature.assistant:assistant-provider-from-name :ollama))
    (expect :claude-code :to-be
            (nshell.feature.assistant:assistant-provider-from-name "claude-code"))
    (expect nil :to-be (nshell.feature.assistant:assistant-provider-from-name "claude"))
    (expect nil :to-be (nshell.feature.assistant:assistant-provider-from-name ""))
    (expect nil :to-be (nshell.feature.assistant:assistant-provider-from-name nil)))

  (it "labels providers cc, cx and ol"
    (expect '("cc" "cx" "ol") :to-equal
            (mapcar #'nshell.feature.assistant:assistant-provider-label
                    nshell.feature.assistant:+assistant-providers+)))

  (it "tells a local Ollama host from a remote one"
    (dolist (host '("http://localhost:11434" "http://127.0.0.1" "http://[::1]:11434"
                    "http://LOCALHOST/"))
      (expect t :to-be (nshell.feature.assistant:assistant-ollama-host-local-p host)))
    (dolist (host '("http://gpu.example:11434" "https://10.0.0.5:11434"
                    "http://localhost.example"))
      (expect nil :to-be (nshell.feature.assistant:assistant-ollama-host-local-p host))))

  (it "names where each provider sends the data"
    (expect (search "Anthropic"
                    (nshell.feature.assistant:assistant-provider-destination :claude-code))
            :to-be-truthy)
    (expect (search "OpenAI"
                    (nshell.feature.assistant:assistant-provider-destination :codex))
            :to-be-truthy)
    (expect (search "stays local"
                    (nshell.feature.assistant:assistant-provider-destination
                     :ollama :host "http://localhost:11434"))
            :to-be-truthy)
    (expect (search "remote host"
                    (nshell.feature.assistant:assistant-provider-destination
                     :ollama :host "http://gpu.example:11434"))
            :to-be-truthy)))

(describe "assistant-provider-proposals"
  (it "accepts exactly command, reason and risk as strings"
    (multiple-value-bind (proposal reason)
        (nshell.feature.assistant:assistant-proposal-from-text +fake-proposal-json+)
      (expect nil :to-be reason)
      (expect "ls -la" :to-equal (cdr (assoc "command" proposal :test #'string=)))))

  (it "rejects replies that do not match the schema"
    (dolist (text (list "not json"
                        "[1]"
                        "{\"command\":\"ls\",\"reason\":\"r\"}"
                        "{\"command\":\"ls\",\"reason\":\"r\",\"risk\":\"x\",\"extra\":\"y\"}"
                        "{\"command\":1,\"reason\":\"r\",\"risk\":\"x\"}"
                        nil))
      (multiple-value-bind (proposal reason)
          (nshell.feature.assistant:assistant-proposal-from-text text)
        (expect nil :to-be proposal)
        (expect (stringp reason) :to-be t)))))

(describe "assistant-codex-contract"
  (it "builds read-only, ephemeral, config-free arguments"
    (let ((arguments (nshell.feature.assistant:assistant-codex-arguments
                      :schema-path "/tmp/s.json" :directory "/tmp/empty" :model "gpt-x")))
      (expect t :to-be (nshell.feature.assistant:assistant-codex-arguments-safe-p
                        arguments "/tmp/empty"))
      (expect "read-only" :to-equal (second (member "--sandbox" arguments :test #'string=)))
      (expect "gpt-x" :to-equal (second (member "-m" arguments :test #'string=)))
      (expect "-" :to-equal (car (last arguments)))))

  (it "refuses an argument list that widens what codex may do"
    (let* ((base (nshell.feature.assistant:assistant-codex-arguments
                  :schema-path "/tmp/s.json" :directory "/tmp/empty"))
           (writable (substitute "workspace-write" "read-only" base :test #'string=)))
      (expect nil :to-be (nshell.feature.assistant:assistant-codex-arguments-safe-p
                          writable "/tmp/empty"))
      (expect nil :to-be (nshell.feature.assistant:assistant-codex-arguments-safe-p
                          (remove "--ephemeral" base :test #'string=) "/tmp/empty"))
      (expect nil :to-be (nshell.feature.assistant:assistant-codex-arguments-safe-p
                          (remove "--ignore-user-config" base :test #'string=) "/tmp/empty"))
      (expect nil :to-be (nshell.feature.assistant:assistant-codex-arguments-safe-p
                          base "/somewhere/else"))
      (dolist (flag '("--full-auto" "--add-dir" "--dangerously-bypass-approvals-and-sandbox"
                      "--oss" "--cloud"))
        (expect nil :to-be (nshell.feature.assistant:assistant-codex-arguments-safe-p
                            (append base (list flag)) "/tmp/empty")))))

  (it "lets only agent_message and reasoning items through"
    (flet ((classify (type &optional item-type)
             (nshell.feature.assistant:assistant-codex-event-classify
              (%provider-codex-event type item-type))))
      (expect '(:message "x") :to-equal (classify "item.completed" "agent_message"))
      (expect '(:ignore) :to-equal (classify "item.started" "agent_message"))
      (expect '(:ignore) :to-equal (classify "item.completed" "reasoning"))
      (expect '(:ignore) :to-equal (classify "thread.started"))
      (expect :done :to-be (first (classify "turn.completed")))
      (dolist (item '("command_execution" "file_change" "mcp_tool_call"
                      "collab_tool_call" "web_search" "todo_list" "something_new"))
        (dolist (event '("item.started" "item.updated" "item.completed"))
          (expect (list :forbidden item) :to-equal (classify event item))))))

  (it "treats turn.failed and error as failures"
    (expect '(:failed "boom") :to-equal
            (nshell.feature.assistant:assistant-codex-event-classify
             '(("type" . "turn.failed") ("error" . (("message" . "boom"))))))
    (expect '(:failed "bad") :to-equal
            (nshell.feature.assistant:assistant-codex-event-classify
             '(("type" . "error") ("message" . "bad"))))))

(describe "assistant-ollama-contract"
  (it "rejects a reply that carries tool_calls"
    (multiple-value-bind (proposal usage reason)
        (nshell.feature.assistant:assistant-ollama-response-proposal
         `(("message" . (("role" . "assistant")
                         ("content" . ,+fake-proposal-json+)
                         ("tool_calls" . ((("function" . (("name" . "x"))))))))))
      (expect nil :to-be proposal)
      (expect nil :to-be usage)
      (expect (search "tool_calls" reason) :to-be-truthy)))

  (it "reads the proposal and token counts from a plain reply"
    (multiple-value-bind (proposal usage)
        (nshell.feature.assistant:assistant-ollama-response-proposal
         `(("message" . (("content" . ,+fake-proposal-json+)))
           ("prompt_eval_count" . 11) ("eval_count" . 7)))
      (expect "ls -la" :to-equal (cdr (assoc "command" proposal :test #'string=)))
      (expect 11 :to-equal (cdr (assoc "input_tokens" usage :test #'string=)))
      (expect 7 :to-equal (cdr (assoc "output_tokens" usage :test #'string=)))))

  (it "matches a model name with or without the :latest tag"
    (let ((tags '(("models" . ((("name" . "qwen3:latest")) (("name" . "llama3:8b")))))))
      (expect t :to-be (nshell.feature.assistant:assistant-ollama-model-installed-p tags "qwen3"))
      (expect t :to-be (nshell.feature.assistant:assistant-ollama-model-installed-p
                        tags "llama3:8b"))
      (expect nil :to-be (nshell.feature.assistant:assistant-ollama-model-installed-p
                          tags "llama3"))
      (expect nil :to-be (nshell.feature.assistant:assistant-ollama-model-installed-p
                          tags nil)))))

(describe "assistant-provider-settings"
  (it "defaults to claude-code and reads NSHELL_AI_PROVIDER"
    (with-repl-test-state
      (%provider-with-environment
       "NSHELL_AI_PROVIDER" nil
       (lambda ()
         (expect :claude-code :to-be (nshell.feature.assistant:assistant-selected-provider))))
      (%provider-with-environment
       "NSHELL_AI_PROVIDER" "codex"
       (lambda ()
         (expect :codex :to-be (nshell.feature.assistant:assistant-selected-provider))))))

  (it "does not fall back to the default for an unknown NSHELL_AI_PROVIDER"
    (with-repl-test-state
      (%provider-with-environment
       "NSHELL_AI_PROVIDER" "gpt"
       (lambda ()
         (expect nil :to-be (nshell.feature.assistant:assistant-selected-provider))))))

  (it "lets ai set override the environment and validates the value"
    (with-repl-test-state
      (%provider-with-environment
       "NSHELL_AI_PROVIDER" "codex"
       (lambda ()
         (expect t :to-be (nshell.feature.assistant:set-assistant-setting "provider" "ollama"))
         (expect :ollama :to-be (nshell.feature.assistant:assistant-selected-provider))
         (multiple-value-bind (ok reason)
             (nshell.feature.assistant:set-assistant-setting "provider" "gpt")
           (expect nil :to-be ok)
           (expect (stringp reason) :to-be t))
         (expect :ollama :to-be (nshell.feature.assistant:assistant-selected-provider))))))

  (it "keeps the Ollama host an http(s) URL"
    (with-repl-test-state
      (expect "http://localhost:11434" :to-equal
              (nshell.feature.assistant:assistant-setting-value :host))
      (expect nil :to-be (nshell.feature.assistant:set-assistant-setting "host" "gpu:11434"))
      (expect t :to-be (nshell.feature.assistant:set-assistant-setting
                        "host" "http://gpu.example:11434"))
      (expect "http://gpu.example:11434" :to-equal
              (nshell.feature.assistant:assistant-setting-value :host))))

  (it "reads OLLAMA_HOST with or without a scheme"
    (with-repl-test-state
      (%provider-with-environment
       "OLLAMA_HOST" "gpu.example:11434"
       (lambda ()
         (expect "http://gpu.example:11434" :to-equal
                 (nshell.feature.assistant:assistant-setting-value :host))))
      (%provider-with-environment
       "OLLAMA_HOST" "https://gpu.example"
       (lambda ()
         (expect "https://gpu.example" :to-equal
                 (nshell.feature.assistant:assistant-setting-value :host))))))

  (it "keeps the claude argument list free of tools and MCP servers"
    (expect t :to-be (nshell.feature.assistant:assistant-claude-arguments-safe-p
                      (nshell.feature.assistant:assistant-sidecar-command-arguments)))
    (expect nil :to-be (nshell.feature.assistant:assistant-claude-arguments-safe-p
                        (remove "--strict-mcp-config"
                                (nshell.feature.assistant:assistant-sidecar-command-arguments)
                                :test #'string=)))
    (expect nil :to-be (nshell.feature.assistant:assistant-claude-arguments-safe-p
                        '("-p" "--tools" "Bash" "--strict-mcp-config")))))

(describe "assistant-provider-isolation-text"
  (it "states what each provider actually guarantees"
    (dolist (provider '(:claude-code :ollama))
      (expect (search "no tools, no MCP servers"
                      (nshell.feature.assistant:assistant-provider-isolation-text provider))
              :to-be-truthy))
    (let ((codex (nshell.feature.assistant:assistant-provider-isolation-text :codex)))
      (expect (search "read-only sandbox" codex) :to-be-truthy)
      (expect (search "aborted" codex) :to-be-truthy)
      (expect nil :to-be (search "no tools" codex)))))
