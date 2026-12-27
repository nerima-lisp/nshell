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

(defparameter +input-state-fields+
  '((buffer "" string :buffer)
    (cursor-pos 0 integer :cursor)
    (preferred-visual-column nil (or null integer) :column)
    (completion-index -1 integer :supplied)
    (completion-base-buffer nil (or null string) (:completion-base stringp))
    (completion-base-cursor nil (or null integer) (:completion-base integerp))
    (last-candidates nil list :override)
    (completion-pager nil (or null completion-pager) :override)
    (suggestion nil (or null string) :override)
    (suggestion-replacement nil (or null string) :suggestion-replacement)
    (mode :insert input-mode :or)
    (vi-count nil (or null integer) :override)
    (vi-visual-anchor nil (or null integer) :anchor)
    (abbreviation-expander nil (or null function) :or)
    (kill-ring nil list (:value nil))
    (last-yank-start nil (or null integer) :override)
    (last-yank-end nil (or null integer) :override)
    (last-yank-index nil (or null integer) :override)
    (last-argument-start nil (or null integer) :override)
    (last-argument-end nil (or null integer) :override)
    (last-argument-index nil (or null integer) :override)
    (search-query "" string (:value ""))
    (search-literal-length 0 (integer 0) :supplied)
    (search-cursor-tail 0 (integer 0) :supplied)
    (search-original-buffer "" string (:value ""))
    (search-original-cursor nil (or null integer) (:value nil))
    (search-original-mode :insert (member :insert :vi-command) (:value :insert))
    (search-index 0 integer :supplied)
    (search-match-count 0 (integer 0) :supplied)
    (ask-original-buffer "" string (:value ""))
    (ask-original-cursor nil (or null integer) (:value nil))
    (ask-original-mode :insert input-mode (:value :insert))
    (undo-stack nil list :supplied)
    (redo-stack nil list :supplied)
    (vi-session nil list :override)
    (proposal-origin nil boolean :flag)
    (proposal-kills nil list :supplied)
    (panel-proposal nil (or null string) :supplied)
    (pending-fix nil (or null string) :same-buffer))
  "Every INPUT-STATE field as (NAME DEFAULT TYPE COPY-RULE). The struct and
COPY-INPUT-STATE-WITH are generated from this table.

COPY-RULE says what a copy holds. \"Omitted\" keeps the current value unless the
rule says otherwise.
  :BUFFER, :CURSOR     NIL also keeps the current value; the cursor is clamped.
  :COLUMN              omitted keeps it only while buffer and cursor stay put.
  :SUPPLIED            a supplied value is stored as is.
  :SAME-BUFFER         omitted keeps it only while the buffer stays the same.
  :FLAG                a supplied value is stored as T or NIL.
  :OVERRIDE            :CLEAR stores NIL.
  :ANCHOR              like :OVERRIDE, then clamped to the new buffer.
  :OR                  NIL also keeps the current value.
  (:VALUE CLEARED)     NIL also keeps the current value; :CLEAR stores CLEARED.
  (:COMPLETION-BASE P) like :OVERRIDE, but a value failing P keeps the current
                       one, and a supplied completion index of -1 stores NIL.")
