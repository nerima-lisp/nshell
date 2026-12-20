;;; Data definitions for pure REPL input dispatch.

(in-package #:nshell.presentation)

(define-value-struct %input-dispatch-action
    ((kind :none :type symbol)
     (value nil :optional t)))

(define-value-struct %input-dispatch-transition
    ((state nil)
     (output :none :type (or symbol cons))))

(defparameter +input-dispatch-action-table+
  ;; ACTION-NAME -> (KIND VALUE), the pair INPUT-DISPATCH-ACTION-FOR-KEY-EVENT
  ;; passes to %MAKE-INPUT-DISPATCH-ACTION. Most actions carry no value; the
  ;; ones that do (:CYCLE-COMPLETION, :MOVE-CURSOR, :MOVE-CURSOR-ABSOLUTE,
  ;; :EMIT) had a single value at every call site in the case this table
  ;; replaced, so that value is fixed here under a name distinct from the
  ;; internal KIND. The BIND builtin's set of valid action names is exactly
  ;; the first column.
  '((:none :none nil)
    (:enter :enter nil)
    (:insert-newline :insert-newline nil)
    (:move-line-up :move-line-up nil)
    (:move-line-down :move-line-down nil)
    (:cycle-completion-next :cycle-completion 1)
    (:cycle-completion-prev :cycle-completion -1)
    (:backspace :backspace nil)
    (:delete :delete nil)
    (:clear-input :clear-input nil)
    (:delete-or-quit :delete-or-quit nil)
    (:start-ask :start-ask nil)
    (:start-history-search :start-history-search nil)
    (:accept-suggestion :accept-suggestion nil)
    (:accept-suggestion-only :accept-suggestion-only nil)
    (:escape :escape nil)
    (:redraw-clearing-completion :redraw-clearing-completion nil)
    (:move-cursor-left :move-cursor -1)
    (:move-cursor-start :move-cursor-absolute 0)
    (:move-eol-or-accept-suggestion :move-eol-or-accept-suggestion nil)
    (:kill-to-eol :kill-to-eol nil)
    (:clear-screen :emit :clear-screen)
    (:edit-command :emit :edit-command)
    (:fzf-file :emit :fzf-file)
    (:file-picker :emit :file-picker)
    (:fzf-directory :emit :fzf-directory)
    (:history-next :emit :history-next)
    (:history-prev :emit :history-prev)
    (:history-token-older :emit :history-token-older)
    (:history-token-newer :emit :history-token-newer)
    (:transpose-chars :transpose-chars nil)
    (:kill-to-bol :kill-to-bol nil)
    (:backward-kill-word :backward-kill-word nil)
    (:yank-last-kill :yank-last-kill nil)
    (:undo :undo nil)
    (:redo :redo nil)
    (:insert-last-argument :emit :insert-last-argument)
    (:capitalize-word :capitalize-word nil)
    (:downcase-word :downcase-word nil)
    (:transpose-words :transpose-words nil)
    (:upcase-word :upcase-word nil)
    (:cycle-last-yank :cycle-last-yank nil)
    (:move-word-left :move-word-left nil)
    (:move-bigword-left :move-bigword-left nil)
    (:accept-suggestion-word :accept-suggestion-word nil)
    (:accept-suggestion-bigword :accept-suggestion-bigword nil)
    (:forward-kill-word :forward-kill-word nil)
    (:toggle-sudo-prefix :toggle-sudo-prefix nil)
    (:toggle-comment :toggle-comment nil)
    (:redraw :redraw nil)))

(defparameter +default-input-dispatch-bindings+
  ;; KEY-EVENT-TYPE -> ACTION-NAME, the bindings BIND --reset restores.
  ;; :CHAR and :PASTE key-event types carry per-event data and are
  ;; handled outside this table by INPUT-DISPATCH-ACTION-FOR-KEY-EVENT, so
  ;; they are not bindable keys.
  '((:enter . :enter)
    (:alt-enter . :insert-newline)
    (:tab . :cycle-completion-next)
    (:shift-tab . :cycle-completion-prev)
    (:backspace . :backspace)
    (:delete . :delete)
    (:ctrl-c . :clear-input)
    (:ctrl-d . :delete-or-quit)
    (:ctrl-right-bracket . :start-ask)
    (:ctrl-r . :start-history-search)
    (:ctrl-s . :start-history-search)
    (:ctrl-f . :accept-suggestion)
    (:right . :accept-suggestion)
    (:escape . :escape)
    (:ctrl-g . :redraw-clearing-completion)
    (:ctrl-b . :move-cursor-left)
    (:left . :move-cursor-left)
    (:ctrl-a . :move-cursor-start)
    (:home . :move-cursor-start)
    (:ctrl-e . :move-eol-or-accept-suggestion)
    (:end . :move-eol-or-accept-suggestion)
    (:ctrl-k . :kill-to-eol)
    (:ctrl-l . :clear-screen)
    (:alt-c . :none)
    (:alt-l . :none)
    (:alt-u . :none)
    (:alt-t . :file-picker)
    (:alt-e . :edit-command)
    (:ctrl-n . :history-next)
    (:ctrl-o . :none)
    (:down . :move-line-down)
    (:page-down . :history-next)
    (:ctrl-p . :history-prev)
    (:up . :move-line-up)
    (:page-up . :history-prev)
    (:ctrl-t . :transpose-chars)
    (:ctrl-u . :kill-to-bol)
    (:ctrl-w . :backward-kill-word)
    (:ctrl-x . :none)
    (:ctrl-y . :yank-last-kill)
    (:ctrl-underscore . :undo)
    (:alt-r . :redo)
    (:alt-dot . :insert-last-argument)
    (:alt-y . :cycle-last-yank)
    (:alt-left . :move-word-left)
    (:ctrl-left . :move-bigword-left)
    (:alt-b . :move-word-left)
    (:alt-right . :accept-suggestion-word)
    (:ctrl-right . :accept-suggestion-bigword)
    (:alt-f . :accept-suggestion-word)
    (:alt-backspace . :backward-kill-word)
    (:alt-d . :forward-kill-word)
    (:alt-s . :toggle-sudo-prefix)
    (:alt-hash . :toggle-comment)
    (:shift-up . :redraw) (:shift-down . :redraw)
    (:shift-left . :redraw) (:shift-right . :redraw)
    (:alt-up . :history-token-older) (:alt-down . :history-token-newer)
    (:ctrl-up . :redraw) (:ctrl-down . :redraw)
    (:shift-alt-up . :redraw) (:shift-alt-down . :redraw)
    (:shift-alt-left . :redraw) (:shift-alt-right . :redraw)
    (:shift-ctrl-up . :redraw) (:shift-ctrl-down . :redraw)
    (:shift-ctrl-left . :redraw) (:shift-ctrl-right . :redraw)
    (:alt-ctrl-up . :redraw) (:alt-ctrl-down . :redraw)
    (:alt-ctrl-left . :none) (:alt-ctrl-right . :none)
    (:shift-alt-ctrl-up . :redraw) (:shift-alt-ctrl-down . :redraw)
    (:shift-alt-ctrl-left . :none) (:shift-alt-ctrl-right . :none)))

(defparameter +vi-insert-dispatch-overrides+
  ;; KEY-EVENT-TYPE -> ACTION-NAME used instead of the default binding while
  ;; the editor is in vi mode: Ctrl-N accepts the suggestion, Ctrl-_ opens the
  ;; external editor and Ctrl-G is unbound, as in fish's vi insert mode. A key
  ;; the user rebound with BIND keeps the user's action.
  '((:ctrl-n . :accept-suggestion-only)
    (:ctrl-underscore . :edit-command)
    (:ctrl-g . :none)))

(defvar *input-dispatch-bindings*
  (let ((table (make-hash-table :test 'eq)))
    (dolist (entry +default-input-dispatch-bindings+ table)
      (setf (gethash (car entry) table) (cdr entry))))
  "Hash table from key-event type to action name. Seeded from
+DEFAULT-INPUT-DISPATCH-BINDINGS+ and mutated by the BIND builtin; a type
absent from this table (including one erased by BIND -e) dispatches :NONE.")

(defvar *input-dispatch-user-keys* (make-hash-table :test 'eq))
(defvar *fzf-available-p* nil)

(progn
  (dolist (row '((:forward-sexp :forward-sexp nil)
                 (:backward-sexp :backward-sexp nil)
                 (:up-list :up-list nil)
                 (:down-list :down-list nil)
                 (:delete-forward-sexp :delete-forward-sexp nil)
                 (:delete-backward-sexp :delete-backward-sexp nil)))
    (unless (assoc (first row) +input-dispatch-action-table+)
      (setf +input-dispatch-action-table+
            (append +input-dispatch-action-table+ (list row)))))
  (dolist (binding '((:alt-ctrl-f . :forward-sexp)
                     (:alt-ctrl-b . :backward-sexp)
                     (:alt-ctrl-u . :up-list)
                     (:alt-ctrl-d . :down-list)
                     (:alt-ctrl-k . :delete-forward-sexp)
                     (:alt-ctrl-delete . :delete-backward-sexp)))
    (let ((entry (assoc (car binding) +default-input-dispatch-bindings+)))
      (if entry
          (setf (cdr entry) (cdr binding))
          (setf +default-input-dispatch-bindings+
                (append +default-input-dispatch-bindings+ (list binding))))
      (setf (gethash (car binding) *input-dispatch-bindings*)
            (cdr binding)))))

