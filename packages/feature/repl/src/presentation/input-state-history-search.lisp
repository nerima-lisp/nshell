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
(define-history-search-edit make-history-search-backspace-edit
    () :backspace)
(define-history-search-edit make-history-search-kill-word-edit
    () :kill-word)
(define-history-search-edit make-history-search-kill-query-edit
    () :kill-query)

(defun history-search-query-insertion-for-text (query text)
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
           :query (concatenate 'string query accepted-text)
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

(defun %commit-history-search-query-edit (state plan)
  (let ((insertion
          (history-search-query-insertion-for-text
           (input-state-search-query state)
           (history-search-edit-plan-text plan))))
    (if (history-search-query-insertion-ignored-p insertion)
        (values state :none)
        (%history-search-update
         state
         :search-query (history-search-query-insertion-query insertion)
         :search-index 0))))

(defparameter +history-search-filter-cycle+ '(nil ":here" ":fail" ":ai")
  "The shorthand filters Shift-Tab steps through in Ctrl-R, in order.")

(defun history-search-query-with-next-filter (query &optional (literal-length 0))
  "QUERY with its shorthand filter (:here, :fail or :ai) replaced by the next
one in the cycle; the last step removes the filter. The verbatim start of
QUERY, given by LITERAL-LENGTH, is kept as it is."
  (let* ((head-length (nshell.application:interactive-history-query-head-length
                       query literal-length))
         (head (subseq query 0 head-length))
         (suffix (subseq query head-length))
         (parts (let ((words nil) (start nil))
                  (dotimes (index (1+ (length suffix)))
                    (let ((blank-p (or (= index (length suffix))
                                       (member (char suffix index)
                                               '(#\Space #\Tab #\Newline)))))
                      (cond ((and blank-p start)
                             (push (subseq suffix start index) words)
                             (setf start nil))
                            ((and (not blank-p) (null start))
                             (setf start index)))))
                  (nreverse words)))
         (current (find-if (lambda (part)
                             (member part (rest +history-search-filter-cycle+)
                                     :test #'string=))
                           parts))
         (rest-parts (remove-if (lambda (part)
                                  (member part (rest +history-search-filter-cycle+)
                                          :test #'string=))
                                parts))
         (next (nth (mod (1+ (or (position current +history-search-filter-cycle+
                                           :test #'equal)
                                 0))
                         (length +history-search-filter-cycle+))
                    +history-search-filter-cycle+)))
    ;; A filter left last gets a blank so typing starts a new word.
    (let ((tail (format nil "~{~a~^ ~}~:[~; ~]"
                        (if next (cons next rest-parts) rest-parts)
                        (and next (null rest-parts)))))
      (if (or (zerop head-length)
              (zerop (length tail))
              (member (char head (1- head-length)) '(#\Space #\Tab #\Newline)))
          (concatenate 'string head tail)
          (concatenate 'string head " " tail)))))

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

(defun %history-search-shorten-query (state length)
  "Cut the search term to its first LENGTH characters. A term that is already
that short leaves the search as it is."
  (let ((query (input-state-search-query state)))
    (if (= length (length query))
        (values state :none)
        (%history-search-update
         state
         :search-query (subseq query 0 length)
         :search-literal-length (min (input-state-search-literal-length state)
                                     length)
         :search-index 0))))

(defun commit-history-search-edit (state edit)
  (let ((plan (history-search-edit-plan edit)))
    (with-normalized-cleared-completion-state (state state)
      (ecase (history-search-edit-plan-kind plan)
        (:query
         (%commit-history-search-query-edit state plan))
        (:selection
         (%commit-history-search-selection-edit state plan))
        (:backspace
         (%history-search-shorten-query
          state (max 0 (1- (length (input-state-search-query state))))))
        (:kill-word
         (let ((query (input-state-search-query state)))
           (%history-search-shorten-query
            state (previous-kill-word-start query (length query)))))
        (:kill-query
         (%history-search-shorten-query state 0))))))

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
    (:left
     (%make-history-search-key-command :kind :selection :motion :wrap-backward))
    (:ctrl-s
     (%make-history-search-key-command :kind :selection :motion :newer))
    ((:enter :ctrl-d)
     (%make-history-search-key-command :kind :finish :output :suggest-update))
    ((:escape :ctrl-g)
     (%make-history-search-key-command :kind :abort))
    (:shift-tab
     (%make-history-search-key-command :kind :cycle-filter))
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
    ((:kill-word :kill-query)
     (commit-history-search-edit
      state
      (if (eq (history-search-key-command-kind command) :kill-word)
          (make-history-search-kill-word-edit)
          (make-history-search-kill-query-edit))))
    (:cycle-filter
     (%history-search-update
      state
      :search-query (history-search-query-with-next-filter
                     (input-state-search-query state)
                     (input-state-search-literal-length state))
      :search-index 0))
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
