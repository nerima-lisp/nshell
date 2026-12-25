;;; Core data model for the pure REPL input reducer.

(in-package #:nshell.presentation)
(declaim (ftype function %repl-reader-context-for-source %repl-input-scan-result))
(defconstant +editor-indent-width+ 2)

(defmacro define-input-state ()
  `(defstruct (input-state (:constructor make-input-state))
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
     ,@(loop for (name default type) in +input-state-fields+
             collect `(,name ,default :type ,type))))

(define-input-state)
