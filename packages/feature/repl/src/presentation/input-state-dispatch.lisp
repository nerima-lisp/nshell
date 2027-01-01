;;; Input-dispatch rules for the pure REPL input reducer.

(in-package #:nshell.presentation)

(declaim (ftype function %vi-toggle-comment))

(defun input-dispatch-transition (state output)
  (%make-input-dispatch-transition state output))

(defun input-dispatch-output-transition (state output)
  (input-dispatch-transition (normalize-input-state state) output))

(defmacro input-dispatch-transition-from-reduction (reduction)
  `(multiple-value-bind (state output) ,reduction
     (input-dispatch-output-transition state output)))

(defun commit-input-dispatch-transition (transition)
  (values (input-dispatch-transition-state transition)
          (input-dispatch-transition-output transition)))

(defun %start-history-search (state)
  (with-normalized-cleared-completion-state (state state)
    (values (copy-input-state-clearing-completion
             state
             :mode :search
             :search-query (input-state-buffer state)
             :search-literal-length (length (input-state-buffer state))
             :search-original-buffer (input-state-buffer state)
             :search-original-cursor (input-state-cursor-pos state)
             :search-original-mode (if (eq (input-state-mode state) :vi-command) :vi-command :insert)
             :search-index 0)
            :search-start)))

(defun %delete-or-quit-input-state (state)
  (if (string= "" (input-state-buffer state))
      (values state :quit)
      (delete-char-at-cursor state)))

(defun %escape-input-state (state)
  (if *vi-mode-enabled*
      (values (vi-enter-command-mode state) :redraw)
      (values (clear-completion-session-state state) :redraw)))

(defun %move-cursor-to-eol-or-accept-suggestion (state)
  (with-normalized-input-state (state state)
    (cond
      ((and (find #\Newline (input-state-buffer state))
            (input-state-at-eol-p state))
       (accept-suggestion-at-eol state))
      ((find #\Newline (input-state-buffer state))
       (values (move-input-state-to-physical-line-end state) :redraw))
      ((input-state-at-eol-p state)
       (accept-suggestion-at-eol state))
      (t
       (values (copy-input-state-with state
                                      :cursor-pos (length (input-state-buffer state)))
               :redraw)))))

(defun %redraw-input-state (state)
  (values state :redraw))
(defun %enter-input-state (state)
  (let* ((prepared-state (nth-value 0 (finalize-enter-input-state state)))
         (reader-context
           (%repl-reader-context-for-source
            (input-state-buffer prepared-state)))
         (result
           (%repl-input-scan-result
            (input-state-buffer prepared-state)
            (input-state-cursor-pos prepared-state)
            reader-context)))
    (cond
      ((%question-input-p (input-state-buffer prepared-state))
       (values prepared-state :execute))
      ((eq (nshell.domain.parsing:scan-result-status result) :incomplete)
       (insert-newline-at-cursor
        prepared-state
        :indent (nshell.domain.parsing:scan-result-next-indent result)))
      ((auto-pair-enter-splits-form-p
        (input-state-buffer prepared-state)
        (input-state-cursor-pos prepared-state))
       (let ((prefix (subseq (input-state-buffer prepared-state) 0
                             (input-state-cursor-pos prepared-state))))
         (insert-newline-at-cursor
          prepared-state
          :indent (nshell.domain.parsing:scan-result-next-indent
                   (%repl-input-scan-result prefix (length prefix)
                                            reader-context)))))
      (t (values prepared-state :execute)))))

(defun %kill-to-eol (state)
  "Kill to the end of the cursor's line, or at the end of a line the newline."
  (with-normalized-cleared-completion-state (state state)
    (let* ((buffer (input-state-buffer state))
           (cursor (input-state-cursor-pos state))
           (line-end (%input-physical-line-end buffer cursor)))
      (%kill-range state
                   cursor
                   (if (= cursor line-end)
                       (min (length buffer) (1+ line-end))
                       line-end)
                   cursor))))

(defun %kill-to-bol (state)
  "Kill to the start of the cursor's line, or at the start of a line the newline
before it."
  (with-normalized-cleared-completion-state (state state)
    (multiple-value-bind (killed output)
        (let* ((cursor (input-state-cursor-pos state))
               (line-start (%input-physical-line-start
                            (input-state-buffer state) cursor))
               (start (if (= cursor line-start) (max 0 (1- cursor)) line-start)))
          (%kill-range state start cursor start))
      ;; Emptying the line drops the proposal origin (D-P1-5 3.1); the killed
      ;; text keeps it through PROPOSAL-KILLS, so a yank restores it.
      (values (if (zerop (length (input-state-buffer killed)))
                  (copy-input-state-with killed :proposal-origin nil)
                  killed)
              output))))

(defun %input-dispatch-name-string (keyword)
  (string-downcase (symbol-name keyword)))

(defun %input-dispatch-key-type-for-name (name)
  (find name (mapcar #'car +default-input-dispatch-bindings+)
        :key #'%input-dispatch-name-string :test #'string-equal))

(defun %input-dispatch-action-name-for-string (name)
  (find name (mapcar #'first +input-dispatch-action-table+)
        :key #'%input-dispatch-name-string :test #'string-equal))

(defun %input-dispatch-action-for-name (action-name)
  (let ((row (and (symbolp action-name) (assoc action-name +input-dispatch-action-table+))))
    (if row
        (%make-input-dispatch-action (second row) (third row))
        (if (stringp action-name)
            (%make-input-dispatch-action :command action-name)
            (%make-input-dispatch-action :none)))))

(defun %input-dispatch-binding-description (binding)
  (if (stringp binding)
      (format nil "--command ~a" binding)
      (%input-dispatch-name-string binding)))

(defun input-dispatch-binding-action-name (key-type)
  "Return the action name bound to KEY-TYPE, or :NONE when unbound."
  (or (and *fzf-available-p*
           (not (gethash key-type *input-dispatch-user-keys*))
           (case key-type (:ctrl-t :fzf-file) (:alt-c :fzf-directory)))
      (gethash key-type *input-dispatch-bindings*) :none))

(defun input-dispatch-action-for-key-event (key-event)
  (case (nshell.domain.input:key-event-type key-event)
    (:char (let ((ch (nshell.domain.input:key-event-char key-event)))
             (if ch
                 (%make-input-dispatch-action :insert-char ch)
                 (%make-input-dispatch-action :none))))
    (:paste (%make-input-dispatch-action :paste key-event))
    (otherwise
     (%input-dispatch-action-for-name
      (input-dispatch-binding-action-name
       (nshell.domain.input:key-event-type key-event))))))

(defun input-dispatch-bindings-listing ()
  "Return an alist of (KEY-NAME . ACTION-NAME) strings, sorted by key name,
for every bindable key-event type."
  (sort (mapcar (lambda (key-type)
                  (cons (%input-dispatch-name-string key-type)
                        (%input-dispatch-binding-description
                         (input-dispatch-binding-action-name key-type))))
                (mapcar #'car +default-input-dispatch-bindings+))
        #'string< :key #'car))

(defun input-dispatch-valid-key-names ()
  (sort (mapcar #'%input-dispatch-name-string
                (mapcar #'car +default-input-dispatch-bindings+))
        #'string<))

(defun input-dispatch-valid-action-names ()
  (mapcar (lambda (row) (%input-dispatch-name-string (first row)))
          +input-dispatch-action-table+))

(defun input-dispatch-default-bindings ()
  (copy-tree +default-input-dispatch-bindings+))

(defun doctor-key-facts ()
  (let ((facts nil))
    (dolist (entry (input-dispatch-default-bindings))
      (let* ((key (car entry))
             (default (cdr entry))
             (name (%input-dispatch-name-string key)))
        (multiple-value-bind (binding present-p) (gethash key *input-dispatch-bindings*)
          (when (gethash key *input-dispatch-user-keys*)
            (cond ((not present-p) (push (list :erased name default) facts))
                  ((not (equal binding default))
                   (push (list :overwritten name default binding) facts))))
          (when present-p
            (cond ((stringp binding) (push (list :command name binding) facts))
                  ((not (assoc binding +input-dispatch-action-table+))
                   (push (list :invalid name binding) facts)))))))
    (nreverse facts)))

(defun input-dispatch-get-binding (key-name)
  "Return the action name bound to KEY-NAME and T, or NIL and NIL when
KEY-NAME does not name a bindable key."
  (let ((key-type (%input-dispatch-key-type-for-name key-name)))
    (if key-type
        (values (%input-dispatch-binding-description
                 (input-dispatch-binding-action-name key-type))
                t)
        (values nil nil))))

(defun input-dispatch-set-binding (key-name action-name &optional force-command)
  "Rebind KEY-NAME to ACTION-NAME. Returns :OK, :UNKNOWN-KEY, or
:UNKNOWN-ACTION."
  (let ((key-type (%input-dispatch-key-type-for-name key-name))
        (action (unless force-command (%input-dispatch-action-name-for-string action-name))))
    (cond
      ((null key-type) :unknown-key)
      (t (setf (gethash key-type *input-dispatch-bindings*) (or action action-name)
               (gethash key-type *input-dispatch-user-keys*) t)
         :ok))))

(defun input-dispatch-erase-binding (key-name)
  "Erase KEY-NAME's binding, so it dispatches :NONE. Returns :OK or
:UNKNOWN-KEY."
  (let ((key-type (%input-dispatch-key-type-for-name key-name)))
    (if key-type
        (progn (remhash key-type *input-dispatch-bindings*)
               (setf (gethash key-type *input-dispatch-user-keys*) t)
               :ok)
        :unknown-key)))

(defun input-dispatch-reset-bindings ()
  (clrhash *input-dispatch-bindings*)
  (clrhash *input-dispatch-user-keys*)
  (dolist (entry +default-input-dispatch-bindings+)
    (setf (gethash (car entry) *input-dispatch-bindings*) (cdr entry)))
  :ok)

(defun bind-dispatch-handler (operation &rest args)
  "Implements the BIND builtin's protocol against *INPUT-DISPATCH-BINDINGS*.
OPERATION is :LIST, :GET, :SET, :ERASE, :RESET, :VALID-KEYS, or
:VALID-ACTIONS; NSHELL.APPLICATION:*BIND-TABLE-HANDLER* is set to this
function so the application layer can reach it without depending on the
presentation package."
  (ecase operation
    (:list (input-dispatch-bindings-listing))
    (:get (input-dispatch-get-binding (first args)))
    (:set (input-dispatch-set-binding (first args) (second args) (third args)))
    (:erase (input-dispatch-erase-binding (first args)))
    (:reset (input-dispatch-reset-bindings))
    (:valid-keys (input-dispatch-valid-key-names))
    (:valid-actions (input-dispatch-valid-action-names))))

(defun input-dispatch-transition-for-action (state action)
  (macrolet ((from (reduction)
               `(input-dispatch-transition-from-reduction ,reduction)))
    (case (input-dispatch-action-kind action)
      (:insert-char (from (insert-char-with-auto-pair
                           state
                           (input-dispatch-action-value action))))
      (:paste (from (insert-paste-at-cursor
                     state
                     (input-dispatch-action-value action))))
      (:enter (from (%enter-input-state state)))
      (:insert-newline (from (insert-newline-at-cursor state)))
      (:move-line-up (from (%move-input-state-vertically state :up)))
      (:move-line-down (from (%move-input-state-vertically state :down)))
      (:cycle-completion (from (cycle-completion-state
                                state
                                (input-dispatch-action-value action))))
      (:backspace (from (backspace-with-auto-pair state)))
      (:delete (from (delete-char-at-cursor state)))
      (:clear-input (from (clear-input-state state)))
      (:delete-or-quit (from (%delete-or-quit-input-state state)))
      (:start-history-search (from (%start-history-search state)))
      (:start-ask (from (%start-ask-input-state state)))
      (:accept-suggestion (from (accept-suggestion-at-eol state)))
      (:accept-suggestion-only (from (accept-suggestion-only-at-eol state)))
      (:escape (from (%escape-input-state state)))
      (:redraw-clearing-completion
       (from (%redraw-input-state (clear-completion-session-state state))))
      (:move-cursor (from (move-cursor-by
                           state
                           (input-dispatch-action-value action))))
      (:move-line-start (from (move-cursor-to
                               state
                               (%input-physical-line-start
                                (input-state-buffer state)
                                (input-state-cursor-pos state)))))
      (:move-eol-or-accept-suggestion
       (from (%move-cursor-to-eol-or-accept-suggestion state)))
      (:kill-to-eol (from (%kill-to-eol state)))
      (:emit (input-dispatch-output-transition
              state
              (input-dispatch-action-value action)))
      (:command (input-dispatch-output-transition
                 state (cons :command (input-dispatch-action-value action))))
      (:transpose-chars (from (transpose-chars-around-cursor state)))
      (:kill-to-bol (from (%kill-to-bol state)))
      (:backward-kill-word (from (backward-kill-word state)))
      (:backward-kill-path-component (from (backward-kill-path-component state)))
      (:yank-last-kill (from (yank-last-kill state)))
      (:undo (from (undo-input-state state)))
      (:redo (from (redo-input-state state)))
      (:capitalize-word (from (capitalize-word-at-cursor state)))
      (:downcase-word (from (downcase-word-at-cursor state)))
      (:transpose-words (from (transpose-words-around-cursor state)))
      (:upcase-word (from (upcase-word-at-cursor state)))
      (:cycle-last-yank (from (cycle-last-yank state)))
      (:move-word-left (from (move-word-left state)))
      (:move-bigword-left (from (move-word-left state t)))
      (:move-blank-word-left (from (move-left-blank-word state)))
      (:move-blank-word-right (from (move-right-blank-word-or-accept state)))
      ;; fish's Ctrl-Space does nothing on an empty line.
      (:insert-space (from (if (zerop (length (input-state-buffer state)))
                               (values state :none)
                               (insert-string-at-cursor state " "))))
      (:accept-suggestion-word (from (accept-suggestion-word-at-eol state)))
      (:accept-suggestion-bigword (from (accept-suggestion-word-at-eol state t)))
      (:forward-kill-word (from (forward-kill-word state)))
      (:toggle-sudo-prefix (from (toggle-sudo-prefix state)))
      (:toggle-comment (from (%vi-toggle-comment state t)))
      (:redraw (from (%redraw-input-state state)))
      (:list-transform (from (%reduce-list-transform state (input-dispatch-action-value action))))
      (:forward-sexp (from (%reduce-sexp-structural-edit state :forward-sexp)))
      (:backward-sexp (from (%reduce-sexp-structural-edit state :backward-sexp)))
      (:up-list (from (%reduce-sexp-structural-edit state :up-list)))
      (:down-list (from (%reduce-sexp-structural-edit state :down-list)))
      (:delete-forward-sexp (from (%reduce-sexp-structural-edit state :delete-forward-sexp)))
      (:delete-backward-sexp (from (%reduce-sexp-structural-edit state :delete-backward-sexp)))
      (otherwise (input-dispatch-output-transition state :none)))))

(defun reduce-insert-input-state-action (state action)
  (commit-input-dispatch-transition
   (input-dispatch-transition-for-action state action)))

(defun %vi-insert-override-action (key-event)
  "The vi-mode action for KEY-EVENT when it has one and the user left the
default binding in place, or NIL."
  (when *vi-mode-enabled*
    (let* ((type (nshell.domain.input:key-event-type key-event))
           (override (assoc type +vi-insert-dispatch-overrides+)))
      (when (and override
                 (not (gethash type *input-dispatch-user-keys*))
                 (eq (gethash type *input-dispatch-bindings*)
                     (cdr (assoc type +default-input-dispatch-bindings+))))
        (%input-dispatch-action-for-name (cdr override))))))

(defun %list-transform-key (key)
  (case key
    ((:alt-ctrl-up #\k) :splice-sexp)
    ((:alt-ctrl-down #\j) :wrap-sexp)
    ((:alt-ctrl-right #\l) :slurp-forward)
    ((:alt-ctrl-left #\h) :barf-forward)))

(defun %insert-key-event-action (state key-event)
  (let* ((key (nshell.domain.input:key-event-type key-event))
         (transform (%list-transform-key key)))
    (or (and transform (not (gethash key *input-dispatch-user-keys*))
             (%auto-pair-sexp-text-p (input-state-buffer state))
             (%input-dispatch-action-for-name transform))
        (%vi-insert-override-action key-event)
        (input-dispatch-action-for-key-event key-event))))

(defparameter +vi-completion-list-closing-key-event-types+
  '(:home :end :ctrl-d :ctrl-k :ctrl-u :ctrl-w :ctrl-y
    :ctrl-left :ctrl-right :shift-left :shift-right
    :alt-left :alt-right :alt-up :alt-down
    :alt-b :alt-d :alt-e :alt-f :alt-l :alt-p :alt-s :alt-w :alt-y
    :alt-dot :alt-hash)
  "Keys fish binds in normal and visual mode that the vi reducer can leave alone.")

(defun %completion-list-ignores-key-p (state key-event)
  "True when fish keeps an open completion list, unchanged, on KEY-EVENT."
  (let ((type (nshell.domain.input:key-event-type key-event)))
    (case (input-state-mode state)
      (:insert
       (or (eq type :alt-backspace)
           (let ((action (%insert-key-event-action state key-event)))
             (or (member (input-dispatch-action-kind action) '(:none :redraw))
                 (member (input-dispatch-action-value action)
                         '(:history-prev :history-next :file-picker))))))
      (otherwise
       (and (not (member type +vi-completion-list-closing-key-event-types+))
            (or (not (eq type :delete)) (eq (input-state-mode state) :vi-visual))
            (eq :none (nth-value 1 (reduce-vi-input-state state key-event))))))))

(defun %reduce-insert-input-state-editing (state key-event)
  (reduce-insert-input-state-action state (%insert-key-event-action state key-event)))

(defun reduce-insert-input-state (state key-event)
  (%reduce-insert-input-state-editing state key-event))
