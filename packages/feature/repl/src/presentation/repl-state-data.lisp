(in-package #:nshell.presentation)

(defvar *running* nil)
(defvar *last-exit-code* 0)
(defvar *pipefail* nil)
(defvar *last-command-duration-ms* nil)
(defvar *last-command-output* nil)
(defvar *last-command-text* nil)
(defvar *history* nil)
(defvar *config* nil)
(defvar *kb* nil)
(defvar *input-state* nil)
(defvar *assistant-turn-generation* 0)
(defvar *assistant-turn-started-at* nil)
(defvar *assistant-last-event-at* nil)
(defvar *assistant-last-cancel-at* nil)
(defconstant +assistant-cancel-window-ticks+
  (* 2 internal-time-units-per-second))
(defvar *last-assistant-model-event* nil)
(defvar *assistant-model-event-handler* nil)
(defvar *assistant-request-kind* nil)
(defvar *assistant-command-approval* nil
  "One-shot approval record (TEXT . LEVEL) for an AI-originated line, where
LEVEL is :PENDING, :SAFE or :CONFIRM.")
(defvar *prompt-rendered-suggestion-start* nil
  "(ROW . COLUMN) where the drawn autosuggestion starts, counted from the first
row of the rendered prompt, or NIL when no suggestion is on screen.")

(defvar *suggestion-suppressed-line* nil
  "The line for which a deletion turned the autosuggestion off, or NIL.")

(defvar *history-walk* nil
  "The Up/Down history search in progress, or NIL.")

(defvar *history-navigation-proposal-origin* nil
  "Proposal origin of the input line a history walk started from.")
(defvar *assistant-session-id* nil)
(defvar *assistant-audit-failure-reported-p* nil
  "True once this session has reported an AI request missing from the audit log.")
(defvar *assistant-pending-transcript* nil)
(defvar *agent-session* nil)
(defvar *command-not-found-fallback-text* nil)
(defvar *command-not-found-command* nil)
(defvar *failure-explain-available-p* nil)
(progn
  (defvar *completion-rendered-lines* 0)
  (defvar *completion-search-focus-restore* nil)
  (defvar *human-danger-cache* nil)
  (defvar *human-danger-final-p* nil)
  (defvar *human-block-confirmation* nil))
(defvar *transient-panel-rendered-lines* 0)
(defvar *prompt-rendered-lines* 0)
(defvar *prompt-rendered-cursor-row* 0)
(defvar *prompt-rendered-terminal-width* +default-terminal-width+)
(defvar *prompt-rendered-prompt-width* 0)
(defvar *prompt-hook-pending-p* nil)
(defvar *interactive-terminal-installed-p* nil)
(defvar *interactive-terminal-restore-pgid* nil)
(defvar *osc133-state* :none)
(progn (defvar *terminal-capabilities* nil)
       (defvar *status-line-rendered-p* nil)
       (defvar *environment* nil))
(defvar *aliases* (%make-repl-name-table))
(defvar *abbreviations* (%make-repl-name-table))
(defvar *function-registry* (nshell.application:make-shell-function-registry)
  "The session's shell functions.")
(defvar *migration-warning-state* (%make-repl-migration-warning-state)
  "Migration warnings already printed for *FUNCTION-REGISTRY*'s definitions.")

(defun %repl-function-p (name)
  "True when NAME calls a shell function already defined in this session."
  (nth-value 1 (nshell.application:peek-shell-function *function-registry* name)))
(defvar *proc-registry* (%make-repl-process-registry)
  "Maps job-id -> SBCL process object or process list for status checking.")
(defvar *completion-help-cache* (make-hash-table :test #'equal))

(defvar *ai-panel-snapshot* nil)

(defvar *ai-panel-context* nil)
