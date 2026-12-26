;;; History-search mode transitions for the pure REPL input reducer.

(in-package #:nshell.presentation)

(define-value-struct %history-search-edit-plan
    ((kind :query)
     (text "")
     (motion nil))
  :keyword-constructor t)

(define-value-struct %history-search-edit
    ((plan (error "PLAN is required."))))

(define-value-struct %history-search-query-insertion
    ((query "" :type string)
     (accepted-text "" :type string)
     (ignored-p nil :type boolean))
  :keyword-constructor t)

(define-value-struct %history-search-transition
    ((state nil)
     (output :none :type symbol)))

(define-value-struct %history-search-key-command
    ((kind :none :type symbol)
     (text "" :type string)
     (motion nil :type symbol)
     (output :none :type symbol))
  :keyword-constructor t)

(defun history-search-transition (state output)
  (%make-history-search-transition state output))

(defun commit-history-search-transition (transition)
  (values (history-search-transition-state transition)
          (history-search-transition-output transition)))

(defmacro define-history-search-edit (name lambda-list kind &body initargs)
  `(defun ,name ,lambda-list
     (%make-history-search-edit
      (%make-history-search-edit-plan :kind ,kind ,@initargs))))

(define-history-search-edit make-history-search-query-edit
    (text) :query :text text)
(define-history-search-edit make-history-search-selection-edit
    (motion) :selection :motion motion)
(define-history-search-edit make-history-search-cursor-edit
    (motion) :cursor :motion motion)
(define-history-search-edit make-history-search-backspace-edit
    () :backspace)
(define-history-search-edit make-history-search-kill-word-edit
    () :kill-word)
(define-history-search-edit make-history-search-kill-query-edit
    () :kill-query)

(defun history-search-query-insertion-for-text (query text &optional (cursor (length query)))
  (let ((remaining (- +max-input-buffer-size+ (length query))))
    (if (or (not (stringp text))
            (zerop (length text))
            (<= remaining 0))
        (%make-history-search-query-insertion
         :query query
         :accepted-text ""
         :ignored-p t)
        (let ((accepted-text (if (> (length text) remaining)
                                 (subseq text 0 remaining)
                                 text)))
          (%make-history-search-query-insertion
           :query (concatenate 'string (subseq query 0 cursor) accepted-text
                               (subseq query cursor))
           :accepted-text accepted-text
           :ignored-p nil)))))

(defun %history-search-original-state (state)
  (let ((original (input-state-search-original-buffer state)))
    (copy-input-state-clearing-completion
     state
     :buffer original
     :cursor-pos (or (input-state-search-original-cursor state)
                     (length original))
     :search-index (input-state-search-index state))))

(defun %history-search-update (state &rest initargs)
  (values (apply #'copy-input-state-clearing-completion state initargs)
          :search-update))

(defun %history-search-cursor (state)
  "The place in the search term where edits happen. It is kept as the number of
characters after it, which no edit before it changes."
  (max 0 (- (length (input-state-search-query state))
            (input-state-search-cursor-tail state))))

(defun %commit-history-search-query-edit (state plan)
  (let* ((cursor (%history-search-cursor state))
         (literal-length (input-state-search-literal-length state))
         (insertion
           (history-search-query-insertion-for-text
            (input-state-search-query state)
            (history-search-edit-plan-text plan)
            cursor)))
    (if (history-search-query-insertion-ignored-p insertion)
        (values state :none)
        (%history-search-update
         state
         :search-query (history-search-query-insertion-query insertion)
         ;; Text put before the typed line keeps that line verbatim.
         :search-literal-length
         (if (< cursor literal-length)
             (+ literal-length
                (length (history-search-query-insertion-accepted-text insertion)))
             literal-length)
         :search-index 0))))

(defun history-search-next-index (motion index count)
  "The selection MOTION moves INDEX to among COUNT matches; -1 selects none."
  (if (zerop count)
      index
      (let* ((page-start (* +history-search-page-size+
                            (floor (max 0 index) +history-search-page-size+)))
             (next-page (+ page-start +history-search-page-size+))
             (page-end (1- (min count next-page))))
        (ecase motion
          (:next-page (if (< next-page count) next-page index))
          (:page-end page-end)
          (:page-start page-start)
          (:forward (if (< (1+ index) count) (1+ index) 0))
          (:backward (max -1 (1- index)))
          (:wrap-backward (if (plusp index) (1- index) page-end))
          (:newer (max 0 (1- index)))))))

(defun %commit-history-search-selection-edit (state plan)
  (%history-search-update
   state
   :search-index (history-search-next-index
                  (history-search-edit-plan-motion plan)
                  (input-state-search-index state)
                  (input-state-search-match-count state))))

(defun %history-search-delete-before-cursor (state start)
  "Cut the search term from START to its cursor. When nothing lies between them
the search stays as it is."
  (let ((query (input-state-search-query state))
        (cursor (%history-search-cursor state))
        (literal-length (input-state-search-literal-length state)))
    (if (= start cursor)
        (values state :none)
        (%history-search-update
         state
         :search-query (concatenate 'string (subseq query 0 start) (subseq query cursor))
         :search-literal-length (- literal-length
                                   (max 0 (- (min cursor literal-length) start)))
         :search-index 0))))

(defun commit-history-search-edit (state edit)
  (let ((plan (history-search-edit-plan edit)))
    (with-normalized-cleared-completion-state (state state)
      (ecase (history-search-edit-plan-kind plan)
        (:query
         (%commit-history-search-query-edit state plan))
        (:selection
         (%commit-history-search-selection-edit state plan))
        (:cursor
         (values (copy-input-state-clearing-completion
                  state
                  :search-cursor-tail
                  (ecase (history-search-edit-plan-motion plan)
                    (:start (length (input-state-search-query state)))
                    (:end 0)))
                 :none))
        (:backspace
         (%history-search-delete-before-cursor
          state (max 0 (1- (%history-search-cursor state)))))
        (:kill-word
         (%history-search-delete-before-cursor
          state (previous-path-component-start (input-state-search-query state)
                                               (%history-search-cursor state))))
        (:kill-query
         (%history-search-delete-before-cursor state 0))))))

(defun %history-search-finished-state (state)
  (copy-input-state-with
   (clear-history-search-session-state state)
   :mode :insert))

(defun %history-search-cancelled-state (state)
  (let ((mode (input-state-search-original-mode state)))
    (copy-input-state-with
     (clear-history-search-session-state (%history-search-original-state state))
     :mode mode)))

(defun history-search-finished-transition (state output)
  (history-search-transition (%history-search-finished-state state) output))

(defun history-search-cancelled-transition (state)
  (history-search-transition (%history-search-cancelled-state state)
                             :suggest-update))

(defun %history-search-finish (state &optional (output :suggest-update))
  (if (minusp (input-state-search-index state))
      (%history-search-abort state)
      (commit-history-search-transition
       (history-search-finished-transition state output))))

(defun %history-search-abort (state)
  (commit-history-search-transition
   (history-search-cancelled-transition state)))

(defun %update-history-search-query (state text)
  (commit-history-search-edit state (make-history-search-query-edit text)))

(defun %move-history-search-selection (state motion)
  (commit-history-search-edit state (make-history-search-selection-edit motion)))

(defun %backspace-history-search-query (state)
  (commit-history-search-edit state (make-history-search-backspace-edit)))

(defun %history-search-key-event-paste-text (key-event)
  (let ((text (getf (nshell.domain.input:key-event-data key-event)
                    :text)))
    (if (stringp text) text "")))

(defun history-search-key-command-for-event (key-event)
  (case (nshell.domain.input:key-event-type key-event)
    (:char
     (let ((ch (nshell.domain.input:key-event-char key-event)))
       (if ch
           (%make-history-search-key-command :kind :query :text (string ch))
           (%make-history-search-key-command :kind :none))))
    (:paste
     (%make-history-search-key-command
      :kind :query
      :text (%history-search-key-event-paste-text key-event)))
    (:backspace
     (%make-history-search-key-command :kind :backspace))
    (:ctrl-r
     (%make-history-search-key-command :kind :selection :motion :next-page))
    (:page-down
     (%make-history-search-key-command :kind :selection :motion :page-end))
    (:page-up
     (%make-history-search-key-command :kind :selection :motion :page-start))
    ((:down :ctrl-n :right :ctrl-f :tab)
     (%make-history-search-key-command :kind :selection :motion :forward))
    ((:up :ctrl-p)
     (%make-history-search-key-command :kind :selection :motion :backward))
    ((:left :shift-tab)
     (%make-history-search-key-command :kind :selection :motion :wrap-backward))
    (:ctrl-s
     (%make-history-search-key-command :kind :selection :motion :newer))
    (:home
     (%make-history-search-key-command :kind :cursor :motion :start))
    (:end
     (%make-history-search-key-command :kind :cursor :motion :end))
    ((:enter :ctrl-d)
     (%make-history-search-key-command :kind :finish :output :suggest-update))
    ((:escape :ctrl-g)
     (%make-history-search-key-command :kind :abort))
    (:ctrl-w
     (%make-history-search-key-command :kind :kill-word))
    (:ctrl-u
     (%make-history-search-key-command :kind :kill-query))
    (:ctrl-l
     (%make-history-search-key-command :kind :output :output :clear-screen))
    (:ctrl-c
     (%make-history-search-key-command :kind :clear))
    (otherwise
     (%make-history-search-key-command :kind :output :output :redraw))))

(defun commit-history-search-key-command (state command)
  (ecase (history-search-key-command-kind command)
    (:query
     (%update-history-search-query
      state
      (history-search-key-command-text command)))
    (:selection
     (%move-history-search-selection
      state
      (history-search-key-command-motion command)))
    (:backspace
     (%backspace-history-search-query state))
    (:cursor
     (commit-history-search-edit
      state
      (make-history-search-cursor-edit (history-search-key-command-motion command))))
    ((:kill-word :kill-query)
     (commit-history-search-edit
      state
      (if (eq (history-search-key-command-kind command) :kill-word)
          (make-history-search-kill-word-edit)
          (make-history-search-kill-query-edit))))
    (:finish
     (%history-search-finish state
                             (history-search-key-command-output command)))
    (:abort
     (%history-search-abort state))
    (:clear
     (clear-input-state state))
    (:output
     (values state (history-search-key-command-output command)))
    (:none
     (values state :none))))

(defun %history-search-matched-state (state text index count)
  (copy-input-state-clearing-completion
   state
   :buffer text
   :cursor-pos (length text)
   :search-index index
   :search-match-count count))

(defun %history-search-unselected-state (state count)
  (copy-input-state-with (%history-search-original-state state)
                         :search-index -1
                         :search-match-count count))

(defun apply-history-search-results-to-input-state (state result-texts)
  "Apply history RESULT-TEXTS to STATE while preserving pure reducer semantics.

  RESULT-TEXTS must be strings, newest first. Their count is written back so the
next selection move knows where the list and its pages end. SEARCH-INDEX selects
among them; -1 with matches selects none and shows the line from before the
search, and an index past the oldest match is brought back to it."
  (with-normalized-cleared-completion-state (state state)
    (if (not (eq (input-state-mode state) :search))
        state
        (let* ((matches (remove-if-not #'stringp result-texts))
               (count (length matches))
               (index (min (input-state-search-index state) (1- count))))
          (if (minusp index)
              (%history-search-unselected-state state count)
              (%history-search-matched-state
               state (nth index matches) index count))))))

(defun reduce-search-input-state (state key-event)
  (commit-history-search-key-command
   state
   (history-search-key-command-for-event key-event)))
