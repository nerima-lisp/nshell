;;; nshell REPL - CPS-based interactive shell loop
;;; fish-inspired UX with trampoline-driven continuations
(in-package #:nshell.presentation)

(defun %render-prompt-after-terminal-resize ()
  (if (and *input-state* (member (input-state-mode *input-state*) (quote (:palette :vi-palette))))
      (progn (%render-command-palette) (lambda () (read-key-cont)))
      (let ((*preserve-transient-panel-on-next-prompt-p* t))
        (render-prompt-cont))))

(defun %read-key-event-for-current-mode (interrupt-predicate
                                         &optional idle-predicate)
  "Read one key event.  IDLE-PREDICATE, when given, is polled only while no
key is pending."
  (if idle-predicate
      (nshell.infrastructure.terminal:read-key-event
       :interrupt-predicate interrupt-predicate
       :idle-predicate idle-predicate)
      (nshell.infrastructure.terminal:read-key-event
       :interrupt-predicate interrupt-predicate)))

(defun %assistant-repeat-cancel-event-p (event)
  (let ((last-cancel-at *assistant-last-cancel-at*)
        (now (boundary-monotonic)))
    (and (nshell.domain.input:key-event-p event)
         (eq :ctrl-c (nshell.domain.input:key-event-type event))
         last-cancel-at
         (<= 0 (- now last-cancel-at) +assistant-cancel-window-ticks+))))

(defun %transient-panel-expand-event-p (event)
  (and (transient-panel-displayed-p)
       *transient-panel-content*
       (nshell.domain.input:key-event-p event)
       (eq :char (nshell.domain.input:key-event-type event))
       (char= #\v (nshell.domain.input:key-event-char event))))

(defun %process-failure-explain-event (event)
  (setf *failure-explain-available-p* nil)
  (clear-rendered-transient-panel)
  (if (eq :ctrl-right-bracket (nshell.domain.input:key-event-type event))
      (progn
        (setf *assistant-request-kind* :explain
              *assistant-command-approval* nil
              *input-state* (copy-input-state-with *input-state* :mode :ask-waiting))
        (process-output-event :ask-submit))
      (progn
        (setf *assistant-request-kind* nil)
        (multiple-value-bind (new-state output-event)
            (reduce-input-state *input-state* event)
          (setf *input-state* new-state)
          (process-output-event output-event)))))

(defun %process-command-not-found-fallback-event (event)
  (let ((text *command-not-found-fallback-text*))
    (setf *command-not-found-fallback-text* nil
          *command-not-found-command* nil
          *failure-explain-available-p* nil
          *preserve-transient-panel-on-next-prompt-p* nil
          *transient-panel-content* nil
          *assistant-command-approval* nil)
    (clear-rendered-transient-panel)
    (if (eq :ctrl-right-bracket (nshell.domain.input:key-event-type event))
        (progn
          (setf *assistant-request-kind* :ask
                *input-state* (copy-input-state-with (make-repl-input-state :buffer text) :mode :ask-waiting))
          (process-output-event :ask-submit))
        (progn
          (setf *input-state* (make-repl-input-state))
          (multiple-value-bind (new-state output-event)
              (reduce-input-state *input-state* event)
            (setf *input-state* new-state)
            (process-output-event output-event))))))

(defun %history-search-replacement-p (state-before state-after)
  "True when STATE-AFTER ended a history search on a recalled entry."
  (and (eq :search (input-state-mode state-before))
       (not (eq :search (input-state-mode state-after)))
       (not (string= (input-state-buffer state-after)
                     (input-state-search-original-buffer state-before)))))

(defun %deleting-binding-p (type)
  "True when the action bound to the key TYPE deletes text."
  (member (input-dispatch-binding-action-name type)
          '(:backspace :delete :delete-or-quit :kill-to-bol
            :backward-kill-path-component :forward-kill-word)))

(defun %suggestion-suppressing-key-p (event before after)
  "True for the deletions after which fish suggests nothing: Ctrl-U, Ctrl-W and
Alt-D in insert, normal and visual mode, Backspace, Delete and Ctrl-D in insert
mode, Delete, Ctrl-D, s, dw, dW, diw and diW in normal mode, a named key that
ends the wait of r, and every key that only deletes in replace mode. A key the
user rebound counts by what it now does."
  (let ((type (nshell.domain.input:key-event-type event))
        (char (nshell.domain.input:key-event-char event))
        (mode (input-state-mode before)))
    (cond
      ((and (eq mode :vi-command)
            (eq :replace (%vi-pending-kind before))
            (not (member type '(:char :tab :paste :enter))))
       t)
      ((and (member mode '(:insert :vi-command :vi-visual))
            (gethash type *input-dispatch-user-keys*))
       (%deleting-binding-p type))
      (t
       (case mode
         (:insert
          (member type '(:backspace :delete :ctrl-d :ctrl-u :ctrl-w :alt-d)))
         (:vi-visual (member type '(:ctrl-u :ctrl-w :alt-d)))
         (:vi-replace
          (not (member type '(:char :tab :paste :enter :ctrl-right-bracket))))
         (:vi-command (or (member type '(:delete :ctrl-d :ctrl-u :ctrl-w :alt-d))
                          (and (eq type :char)
                               (eql #\s char)
                               (eq :insert (input-state-mode after)))))
         (:vi-d (and (eq type :char)
                     (member char '(#\w #\W))
                     (case (%vi-pending-kind before)
                       ((nil) t)
                       (:text-object
                        (not (or (%vi-pending-value before :around)
                                 (%vi-pending-value
                                  before :after-arrow))))))))))))

(defun %note-suggestion-suppression (event before after)
  "Remember the line a suppressing deletion leaves. Any other deletion, and a
paste, keep the suppression; a typed insertion ends it. A history search edits
its own field, so it leaves the note alone."
  (let ((old (input-state-buffer before))
        (new (input-state-buffer after)))
    (unless (or (eq :search (input-state-mode before))
                (eq :search (input-state-mode after))
                (string= old new))
      (setf *suggestion-suppressed-line*
            (and (or (%suggestion-suppressing-key-p event before after)
                     (and (equal old *suggestion-suppressed-line*)
                          (or (< (length new) (length old))
                              (eq :paste (nshell.domain.input:key-event-type
                                          event)))))
                 new)))))

(defun %redraw-keeps-pending-suggestion-p (before after output-event)
  (and (member output-event '(:redraw :clear-screen :none))
       (string= (input-state-buffer before) (input-state-buffer after))
       (eq (input-state-suggestion before) (input-state-suggestion after))
       (or (= (input-state-cursor-pos before) (input-state-cursor-pos after))
           (member (input-state-mode after)
                   '(:insert :vi-command :vi-visual :vi-replace)))))

(defun %history-walk-ends-p (before after event output)
  "True when EVENT ends the history search. Any other insert-mode key does, so
the arrows move through the line again. In the other modes a count or an
unfinished command keeps it until a find runs or the line or the cursor changes."
  (and (not (member output '(:history-prev :history-next)))
       (or (eq :insert (input-state-mode before))
           (%vi-find-command-p before event)
           (string/= (input-state-buffer before) (input-state-buffer after))
           (/= (input-state-cursor-pos before) (input-state-cursor-pos after)))))

(defun %clipboard-key-p (event type state modes pending)
  "True when EVENT is the unbound clipboard key TYPE, pressed in one of MODES
while STATE waits for one of PENDING."
  (and (eq type (nshell.domain.input:key-event-type event))
       (not (gethash type *input-dispatch-user-keys*))
       (member (input-state-mode state) modes)
       (member (%vi-pending-kind state) pending)))

(defun %clipboard-paste-event (event state)
  "Return the paste that Ctrl-V stands for in STATE, or EVENT itself. Only the
final newlines of the clipboard are dropped."
  (if (%clipboard-key-p event :ctrl-v state
                        '(:insert :search :vi-command :vi-visual)
                        '(nil :g :find))
      (let ((text (string-right-trim
                   '(#\Newline #\Return)
                   (or (nshell.infrastructure.terminal:read-host-clipboard) ""))))
        (if (plusp (length text))
            (nshell.domain.input:make-key-event :paste nil nil (list :text text))
            event))
      event))

(defun %copy-input-line (state)
  "Copy the selection of STATE, or its whole line, to the clipboard. An empty
text leaves the clipboard alone. The kill ring and STATE do not change."
  (let ((text (if (eq :vi-visual (input-state-mode state))
                  (multiple-value-bind (start end) (%vi-visual-range state)
                    (subseq (input-state-buffer state) start end))
                  (input-state-buffer state))))
    (when (plusp (length text))
      (nshell.infrastructure.terminal:copy-to-clipboard text)))
  (process-output-event :none))

(defun %process-input-event (event)
  (unless (eq (nshell.domain.input:key-event-type event) :enter)
    (setf *human-block-confirmation* nil))
  (if (%clipboard-key-p event :ctrl-x *input-state*
                        '(:insert :search :vi-visual)
                        '(nil))
      (%copy-input-line *input-state*)
      (%reduce-input-event (%clipboard-paste-event event *input-state*))))

(defun %sudo-history-state (event state)
  "STATE with the newest history line in it when EVENT toggles sudo on an empty
line, so that sudo goes on the last command as in fish; otherwise STATE."
  (let ((entry (and (eq :toggle-sudo-prefix
                        (input-dispatch-binding-action-name
                         (nshell.domain.input:key-event-type event)))
                    (zerop (length (input-state-buffer state)))
                    (member (input-state-mode state)
                            '(:insert :vi-command :vi-visual))
                    (member (%vi-pending-kind state) '(nil :g))
                    *history*
                    (first (history-kit:history-entries *history*)))))
    (if entry
        (let ((text (history-kit:history-entry-text entry)))
          (copy-input-state-with state :buffer text :cursor-pos (length text)))
        state)))

(defun %reduce-input-event (event)
  (let ((input-state-before *input-state*))
    (call-with-crash-capture
     (lambda ()
          (when (%suggestion-acceptance-key-event-p event)
            (%await-current-suggestion-before-acceptance))
          (multiple-value-bind (new-state output-event)
              (let ((walk-output (%history-walk-arrow-output event)))
                (if walk-output
                    (values *input-state* walk-output)
                    (reduce-input-state
                     (%sudo-history-state event *input-state*) event)))
            (when (%history-walk-ends-p *input-state* new-state event output-event)
              (setf *history-walk* nil))
            ;; fish suggests for the line a normal-mode edit leaves behind.
            (when (and (eq output-event :redraw)
                       (member (input-state-mode new-state)
                               '(:vi-command :vi-replace))
                       (not (string= (input-state-buffer *input-state*)
                                     (input-state-buffer new-state))))
              (setf output-event :suggest-update))
            (%note-suggestion-suppression event *input-state* new-state)
            ;; A pending result answers the old buffer, cursor and
            ;; suggestion; :SUGGEST-UPDATE schedules a new request instead.
            ;; A redraw that only moves or changes mode keeps it, because
            ;; nothing would schedule it again.
            (when (and (not (eq output-event :suggest-update))
                       (not (%redraw-keeps-pending-suggestion-p
                             *input-state* new-state output-event))
                       (or output-event
                           (not (string= (input-state-buffer *input-state*)
                                         (input-state-buffer new-state)))
                           (/= (input-state-cursor-pos *input-state*)
                               (input-state-cursor-pos new-state))
                           (not (eq (input-state-suggestion *input-state*)
                                    (input-state-suggestion new-state)))))
              (%invalidate-current-input-suggestion))
            ;; A recalled history entry carries the origin it was run with.
            (when (%history-search-replacement-p *input-state* new-state)
              (setf new-state
                    (copy-input-state-with
                     new-state
                     :proposal-origin (%history-text-proposal-origin-p
                                       (input-state-buffer new-state)))))
            ;; An approval belongs to one exact text; any other line drops it.
            (let ((approval *assistant-command-approval*))
              (when (and approval
                         (not (string= (car approval)
                                       (input-state-buffer new-state))))
                (setf *assistant-command-approval* nil)))
            (progn
              (when (and (eq :ctrl-c (nshell.domain.input:key-event-type event))
                         (not (member (input-state-mode input-state-before) (quote (:palette :vi-palette)))))
                (setf *osc133-state* :none))
              (setf *assistant-last-cancel-at* nil
                    *input-state* new-state))
            ;; The committed row holds what is drawn, so a key that both
            ;; edits the line and runs it draws the edit first.
            (when (and (eq output-event :execute)
                       (not (string= (input-state-buffer input-state-before)
                                     (input-state-buffer new-state))))
              (render-prompt-cont))
            (process-output-event output-event)))
     (lambda (crash)
       (progn
         (when (member (input-state-mode input-state-before) (quote (:palette :vi-palette)))
           (nshell.infrastructure.terminal:ansi-disable-alternate-screen)
           (setf input-state-before
                 (copy-input-state-with input-state-before
                                        :mode (if (eq (input-state-mode input-state-before) :vi-palette)
                                                  :vi-command :insert)
                                        :search-query "" :search-index 0)
                 *command-palette-entries* nil))
         (setf *input-state* input-state-before))
       (let* ((end-session-p nil)
              (continuation
                (with-cleared-rendered-completions-and-reset-prompt-cont
                  (if (%crash-storage-p crash)
                      (format t "~%nshell: storage exhausted; input was preserved~%")
                      (format t "~%nshell: input processing failed; input was preserved~%"))
                  (%record-crash-log crash *standard-output*)
                  (setf end-session-p (%note-interactive-crash crash)))))
         (if end-session-p
             (%end-session-after-crash)
             continuation))))))

(defun %handle-pending-shell-termination ()
  (let ((status (nshell.infrastructure.acl:consume-shell-termination-status)))
    (when status
      ;; Children spawned since the handler sent SIGHUP get it here.
      (when (= status (+ 128 sb-unix:sighup))
        (nshell.infrastructure.acl:send-hangup-to-children))
      (setf *last-exit-code* status
            *running* nil)
      +repl-exit+)))

(defvar *shared-session-hook* nil
  "A function of no arguments the key wait calls on the REPL thread, or NIL.
It returns true after it printed something below the prompt.")

(defvar *shared-session-key-handler* nil
  "A function of a key event the REPL calls before it handles the key, or NIL.
It returns true when it consumed the key.")

(defun read-key-cont ()
  (cond
    ((not *running*)
     +repl-exit+)
    ((nshell.infrastructure.acl:consume-terminal-resize-p)
     (lambda () (%render-prompt-after-terminal-resize)))
    (t
     (let* ((raw-event
              (%read-key-event-for-current-mode
               (lambda ()
                 (or (%handle-pending-shell-termination)
                     (when (nshell.infrastructure.acl:consume-terminal-resize-p)
                       (nshell.domain.input:make-key-event
                        :ignore nil nil (list :terminal-resize t)))
                     (when (nshell.infrastructure.acl:consume-sigint-received-p)
                       t)
                     (when (nshell.infrastructure.acl:consume-git-status-update-p)
                       (nshell.domain.input:make-key-event
                        :ignore nil nil (list :git-status-update t)))
                     (when (and *shared-session-hook*
                                (funcall *shared-session-hook*))
                       (nshell.domain.input:make-key-event
                        :ignore nil nil (list :shared-session-update t)))
                     (%poll-assistant-model-event)))
               (and *interactive-terminal-installed-p*
                    (or *suggestion-worker-state* *file-picker-worker*)
                    (lambda ()
                      (or (%poll-file-picker-event)
                          (and *suggestion-worker-state*
                               (%poll-suggestion-worker-event)))))))
            (event (unless (nshell.feature.assistant:assistant-model-event-p raw-event) raw-event)))
       (cond
         ((not *running*)
          +repl-exit+)
         ((nshell.feature.assistant:assistant-model-event-p raw-event)
          (lambda ()
            (when (eql *assistant-turn-generation*
                       (nshell.feature.assistant:assistant-model-event-generation
                        raw-event))
              (setf *last-assistant-model-event* raw-event)
              (when (functionp *assistant-model-event-handler*)
                (funcall *assistant-model-event-handler* raw-event)))
            (read-key-cont)))
         ((and event
               (eq :ignore (nshell.domain.input:key-event-type event)))
          (cond
            ((and *input-state* (member (input-state-mode *input-state*) (quote (:palette :vi-palette))))
             (lambda ()
               (when (getf (nshell.domain.input:key-event-data event) :terminal-resize)
                 (%render-command-palette))
               (read-key-cont)))
            ((getf (nshell.domain.input:key-event-data event) :terminal-resize)
             (lambda () (%render-prompt-after-terminal-resize)))
            ((getf (nshell.domain.input:key-event-data event) :shared-session-update)
             (lambda ()
               (reset-rendered-prompt-state)
               (render-prompt-cont)))
            ((getf (nshell.domain.input:key-event-data event) :git-status-update)
             (lambda ()
               (let ((*preserve-transient-panel-on-next-prompt-p* t))
                 (render-prompt-cont))))
            ((getf (nshell.domain.input:key-event-data event) :file-picker-result)
             (lambda () (render-prompt-cont)))
            ((getf (nshell.domain.input:key-event-data event)
                   :suggestion-worker-result)
             (lambda ()
               (if (%apply-suggestion-worker-result
                    (getf (nshell.domain.input:key-event-data event)
                          :suggestion-worker-result))
                   (let ((*preserve-transient-panel-on-next-prompt-p* t))
                     (render-prompt-cont))
                   (read-key-cont))))
            (t (lambda () (read-key-cont)))))
         ((and event *input-state* (member (input-state-mode *input-state*) (quote (:ai-panel :ai-panel-details :palette :vi-palette))))
          (lambda () (%process-input-event event)))
         ((and event (eq :alt-p (nshell.domain.input:key-event-type event))
               (not (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)))
          (lambda () (read-key-cont)))
         ((and event
               *shared-session-key-handler*
               (funcall *shared-session-key-handler* event))
          (lambda ()
            (reset-rendered-prompt-state)
            (render-prompt-cont)))
         ((and event (eq :alt-w (nshell.domain.input:key-event-type event)))
          (lambda ()
  (if (or *assistant-model-event-handler* *agent-session*
          (and *input-state* (eq :ask-waiting (input-state-mode *input-state*))))
      (read-key-cont)
      (%start-ai-why))))
         ((and event *command-not-found-fallback-text*)
          (lambda () (%process-command-not-found-fallback-event event)))
         ((and event (%transient-panel-expand-event-p event))
          (lambda ()
            (commit-transient-panel-to-scrollback)
            (reset-rendered-prompt-state)
            (render-prompt-cont)))
         ((and event *failure-explain-available-p*)
          (lambda () (%process-failure-explain-event event)))

         ((and event
               (eq *assistant-request-kind* :agent)
               (functionp *assistant-model-event-handler*))
          (lambda ()
            (if (eq :ctrl-c (nshell.domain.input:key-event-type event))
                (process-output-event :ask-cancel-turn)
                (read-key-cont))))
         ((and event *agent-session*)
          (lambda () (%agent-editing-event event)))
         ((%assistant-repeat-cancel-event-p event)
          (lambda () (process-output-event :ask-cancel-turn)))
         (event
          (lambda () (%process-input-event event)))
         ((nshell.infrastructure.acl:consume-terminal-resize-p)
          (lambda () (%render-prompt-after-terminal-resize)))
         (t
          (setf *running* nil)
          +repl-exit+))))))


;; REPL Entry
(defun run-repl (&key (load-config-p t) config-path (history-p t) private-p
                      greeting-p)
  "Run the interactive REPL and return the process exit code.

LOAD-CONFIG-P and CONFIG-PATH control startup configuration. HISTORY-P controls
history reads and writes. PRIVATE-P prevents this session's commands and
assistant state from being written. When HISTORY-P is true, existing history
remains available in private mode.

INSTALL-INTERACTIVE-TERMINAL runs inside the UNWIND-PROTECT because it changes
the process group, signal handlers, terminal mode, and ANSI modes. If setup
fails part-way through, the cleanup must still restore that state; otherwise
a later shell can inherit SGR mouse reporting that was active when nshell started.

Setup is not guarded by crash recovery: a failure there ends the session as
before. Every later trampoline step is. A --safe restart the user accepted after
repeated crashes happens only after the cleanup has restored the terminal."
  (let ((*vi-mode-enabled* nil)
        (*interactive-output-enabled-p* nil)
        (*interactive-output-private-p* private-p)
        (*interactive-output-collector* nil)
        (*file-picker-worker* nil)
        (nshell.application::*assistant-snapshot-cache* nil)
        (nshell.application::*interactive-output-reader*
          (lambda (index)
            (when *interactive-output-collector*
              (nshell.feature.machine:interactive-output-read
               *interactive-output-collector* index))))
        (nshell.application::*interactive-error-reader*
          (lambda (index)
            (when *interactive-output-collector*
              (nshell.feature.machine:interactive-output-read
               *interactive-output-collector* index :stream :stderr))))
        (nshell.application::*interactive-clipboard-writer*
          (lambda (text)
            (nshell.infrastructure.terminal:copy-to-clipboard text)))
        (nshell.application::*interactive-view-handler* #'%interactive-record-pager)
        (*history-loading-enabled-p* history-p)
        (*history-persistence-enabled-p* (and history-p (not private-p)))
        (nshell.infrastructure.persistence:*history-file-mutations-enabled-p*
         (and history-p (not private-p)))
        (*history-seen-command-texts* (make-hash-table :test #'equal))
        (*crash-streak* nil)
        (*safe-reexec-requested-p* nil))
    (initialize-repl-state
     :load-config-p load-config-p
     :config-path config-path
     :history-p history-p
     :private-p private-p)
    (setf *interactive-output-enabled-p* t)
    (when greeting-p
      (print-session-greeting))
    (let ((exit-code
            (unwind-protect
                 (progn
                   (with-cps-trampoline
                     (if (setf *interactive-terminal-installed-p*
                               (install-interactive-terminal))
                         (progn
                           (%apply-east-asian-ambiguous-width)
                           (funcall (%guard-repl-continuation
                                     (lambda () (render-prompt-cont)))))
                         ;; Raw mode is a precondition for the line editor and
                         ;; could not be entered; INSTALL-INTERACTIVE-TERMINAL
                         ;; has already said so on stderr. Running the editor
                         ;; against a cooked terminal anyway is the one outcome
                         ;; worth avoiding, so end the session instead.
                         (progn
                           (setf *last-exit-code* 1)
                           +repl-exit+)))
                   *last-exit-code*)
              (progn
                (when (and *interactive-terminal-installed-p* *input-state*
                           (member (input-state-mode *input-state*) (quote (:palette :vi-palette))))
                  (ignore-errors (nshell.infrastructure.terminal:ansi-disable-alternate-screen)))
                (ignore-errors (%clear-repl-status-line))
                (setf *interactive-terminal-installed-p* nil))
              (unwind-protect
                   (unwind-protect
                        (ignore-errors (nshell.feature.assistant:assistant-model-stop))
                     (restore-interactive-terminal))
                (unwind-protect
                     (progn (%stop-file-picker-worker) (%stop-suggestion-worker))
                  (%completion-help-drain-workers)))
              (unless (nshell.infrastructure.acl:hangup-recorded-p)
                (format t "Goodbye!~%")))))
      (if *safe-reexec-requested-p*
          (%reexec-with-safe-mode)
          exit-code))))
