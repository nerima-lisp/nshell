;;; Static declarations for the pure REPL input reducer.

(in-package #:nshell.presentation)

(defconstant +max-input-buffer-size+ 65536
  "Maximum editable input buffer length accepted by `reduce-input-state'.")

(defconstant +history-search-page-size+ 12
  "History matches on one page of the Ctrl-R list.")

(defvar *vi-mode-enabled* nil
  "When true, the line editor uses vi key bindings: ESC leaves insert mode for
vi normal mode. Interactive sessions enable it by default.")

(deftype input-mode ()
  "Input reducer modes. :VI-COMMAND is vi normal mode; :VI-VISUAL is vi
char-wise visual selection mode; :VI-D and :VI-C are transient
operator-pending states after pressing d or c in normal mode; :VI-REPLACE
overwrites characters as they are typed (R)."
  (quote (member :insert :search :ask :ask-waiting :ai-panel :ai-panel-details :palette :vi-palette :vi-command :vi-visual :vi-d :vi-c :vi-replace)))

(deftype output-event ()
  "Events emitted by the input reducer for an outer, effectful REPL loop."
  (quote (member :redraw :execute :complete :suggest-update :search-start :search-update
    :ask-start :ask-submit :ask-cancel :ask-cancel-turn
    :panel-execute :panel-edit :panel-explain :panel-discard :panel-cancel
    :palette-start :palette-update :palette-accept :palette-close
    :history-prev :history-next :history-token-older :history-token-newer
    :clipboard-put-after :clipboard-put-before
    :insert-last-argument :edit-command
    :clear-screen :none :quit :copy :apply-diagnostic-fix)))

(defstruct (saved-completion-listing (:copier nil))
  "What Ctrl-S leaves behind so that Ctrl-R can put the Tab list back."
  (index -1 :type integer :read-only t)
  (buffer "" :type string :read-only t)
  (cursor 0 :type integer :read-only t)
  (moved-cursor nil :type (or null integer) :read-only t)
  (anchor nil :type (or null integer) :read-only t)
  (scroll 0 :type (or null integer) :read-only t))

(defstruct (completion-filter-result (:copier nil))
  "A saved filtering. It answers only for the very candidate list and the query
it was computed from."
  (candidates nil :type list :read-only t)
  (query "" :type string :read-only t)
  (matches nil :type list :read-only t)
  (common-prefix :unknown :type (or (eql :unknown) null string)))

(defstruct (completion-filter-cache (:copier nil))
  "Shared by every copy of a pager, so a result outlives the copy that made it."
  (result nil :type (or null completion-filter-result)))

(defstruct (completion-pager
            (:constructor make-completion-pager
                (kind &key (phase :list) (query "") (index 0) (scroll 0)
                           base-anchor restore-cursor))
            (:copier %copy-completion-pager))
  "The state of the open completion list. An INDEX of -1 selects nothing. A
SCROLL of NIL centres the selected row."
  (kind :tab :type (member :tab :file-picker) :read-only t)
  (phase :list :type (member :list :search))
  (query "" :type string)
  (index 0 :type integer)
  (scroll 0 :type (or null integer))
  (moved-cursor nil :type (or null integer))
  (restore-cursor nil :type (or null integer) :read-only t)
  (base-anchor nil :type (or null integer) :read-only t)
  (saved nil :type (or null saved-completion-listing))
  (filter-cache (make-completion-filter-cache)
                :type completion-filter-cache :read-only t))

(defstruct (input-state (:constructor %make-input-state
                                      (&key (buffer "")
                                            (cursor-pos 0)
                                            (preferred-visual-column nil)
                                            (completion-index -1)
                                            (completion-base-buffer nil)
                                            (completion-base-cursor nil)
                                            (last-candidates nil)
                                            (completion-pager nil)
                                            suggestion
                                            (mode :insert)
                                            (vi-count nil)
                                            (vi-visual-anchor nil)
                                            (abbreviation-expander nil)
                                            (kill-ring nil)
                                            (last-yank-start nil)
                                            (last-yank-end nil)
                                            (last-yank-index nil)
                                            (last-argument-start nil)
                                            (last-argument-end nil)
                                            (last-argument-index nil)
                                            (search-query "")
                                            (search-literal-length 0)
                                            (search-original-buffer "")
                                            (search-original-cursor nil)
                                            (search-original-mode :insert)
                                            (search-index 0)
                                            (search-match-count 0)
                                            (ask-original-buffer "")
                                            (ask-original-cursor nil)
                                            (ask-original-mode :insert)
                                            (undo-stack nil)
                                            (redo-stack nil)
                                            (vi-session nil)
                                            (proposal-origin nil)
                                            (proposal-kills nil) (panel-proposal nil) (pending-fix nil))))
  "Pure line editor state.

BUFFER is the current editable text. CURSOR-POS is an index between 0 and
the buffer length. COMPLETION-INDEX and LAST-CANDIDATES model fish-style
completion cycling. COMPLETION-BASE-BUFFER keeps the buffer that produced
the current candidate list so cycling replaces the same token repeatedly.
COMPLETION-BASE-CURSOR keeps the cursor position that produced that list.
  SUGGESTION is the gray autosuggestion tail, if any. MODE is one of the
  reducer modes in INPUT-MODE. VI-COUNT stores a pending numeric argument in vi
  command/operator mode. VI-VISUAL-ANCHOR stores the fixed end of a char-wise
  visual selection while MODE is :VI-VISUAL. ABBREVIATION-EXPANDER is an optional function from the
  token before cursor to its replacement string. KILL-RING stores killed text
  for later yank operations. LAST-ARGUMENT-* stores the editable span created by
  the last Alt-. history insertion so repeated Alt-. can replace it with older
  arguments. SEARCH-QUERY, SEARCH-LITERAL-LENGTH (how much of its start came
  from the line and is searched verbatim), SEARCH-ORIGINAL-BUFFER, SEARCH-ORIGINAL-CURSOR,
  SEARCH-ORIGINAL-MODE, SEARCH-INDEX and SEARCH-MATCH-COUNT model an effect-free
  history search; the outer REPL supplies matching rows and their count, and
  index -1 means no row is selected. UNDO-STACK and REDO-STACK store
  snapshots for fish/readline-style local editing undo. PROPOSAL-ORIGIN is true
  while the buffer holds text that came from an AI proposal; PROPOSAL-KILLS
  lists the KILL-RING strings (compared with EQ) killed from such a buffer."
  (buffer "" :type string)
  (cursor-pos 0 :type integer)
  (preferred-visual-column nil :type (or null integer))
  (completion-index -1 :type integer)
  (completion-base-buffer nil :type (or null string))
  (completion-base-cursor nil :type (or null integer))
  (last-candidates nil :type list)
  (completion-pager nil :type (or null completion-pager))
  (suggestion nil :type (or null string))
  (mode :insert :type input-mode)
  (vi-count nil :type (or null integer))
  (vi-visual-anchor nil :type (or null integer))
  (abbreviation-expander nil :type (or null function))
  (kill-ring nil :type list)
  (last-yank-start nil :type (or null integer))
  (last-yank-end nil :type (or null integer))
  (last-yank-index nil :type (or null integer))
  (last-argument-start nil :type (or null integer))
  (last-argument-end nil :type (or null integer))
  (last-argument-index nil :type (or null integer))
  (search-query "" :type string)
  (search-literal-length 0 :type (integer 0))
  (search-original-buffer "" :type string)
  (search-original-cursor nil :type (or null integer))
  (search-original-mode :insert :type (member :insert :vi-command))
  (search-index 0 :type integer)
  (search-match-count 0 :type (integer 0))
  (ask-original-buffer "" :type string)
  (ask-original-cursor nil :type (or null integer))
  (ask-original-mode :insert :type input-mode)
  (undo-stack nil :type list)
  (redo-stack nil :type list)
  (vi-session nil :type list)
  (proposal-origin nil :type boolean)
  (proposal-kills nil :type list) (panel-proposal nil :type (or null string)) (pending-fix nil :type (or null string)))
