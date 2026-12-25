;;; Interactive history-search rendering.
(in-package #:nshell.presentation)

(defconstant +history-search-max-visible-matches+ 8
  "Number of history matches shown below the prompt during Ctrl-R search.")

(defvar *search-rendered-lines* 0)

(defun reset-rendered-search-state ()
  (setf *search-rendered-lines* 0))

(defun clear-rendered-search-results ()
  (when (> *search-rendered-lines* 0)
    (%clear-rendered-transient-output *search-rendered-lines* t)
    (reset-rendered-search-state)))

(defun %history-search-smart-case-p (query)
  "T when QUERY should match case-insensitively. Smart case switches to
case-sensitive matching once QUERY contains an uppercase letter."
  (notany #'upper-case-p query))

(defun history-search-match-start (text query)
  "Index of QUERY's leftmost occurrence in TEXT under smart-case rules, or NIL
when QUERY does not occur in TEXT."
  (if (zerop (length query))
      0
      (search query text
             :test (if (%history-search-smart-case-p query) #'char-equal #'char=))))

(defun %search-result-marker (selected-p)
  (if selected-p "► " "  "))

(defun %search-result-metadata (match)
  (if (stringp match)
      (list :text match)
      match))

(defun %search-result-badges (match)
  (let ((metadata (%search-result-metadata match))
        (badges nil))
    (case (getf metadata :origin)
      (:proposal (push (list " [提案]" :prompt-assistant) badges))
      (:agent (push (list " [エージェント]" :prompt-assistant) badges)))
    (let ((exit-code (getf metadata :exit-code)))
      (when (and (integerp exit-code) (not (zerop exit-code)))
        (push (list (format nil " [終了 ~d]" exit-code) :prompt-error) badges)))
    (nreverse badges)))

(defun %search-result-badges-within-width (badges width)
  (labels ((badges-width (items)
             (reduce #'+ items
                     :key (lambda (badge)
                            (nshell.infrastructure.terminal:string-display-width (first badge)))
                     :initial-value 0))
           (fit (items)
             (cond
               ((null items) nil)
               ((<= (badges-width items) width) items)
               ((cdr items) (fit (butlast items)))
               (t (list (list (%truncate-string-to-width
                               (first (first items)) width)
                              (second (first items))))))))
    (and (plusp width) (fit badges))))

(defun %search-header-text (query count)
  ;; A BASE-STRING query cannot hold the continuation mark.
  (let ((line (substitute #\↳ #\Newline
                          (coerce query '(simple-array character (*))))))
    (if (zerop count)
        (format nil "search: ~a (no matches)" line)
        (format nil "search: ~a" line))))

(defun %search-result-scan (text)
  "The scan of the history entry TEXT when it is an S-expression, as in the
edit buffer, or NIL."
  (handler-case
      (let ((reader-context (%repl-reader-context-for-source text)))
        (and (eq reader-context :sexp)
             (%repl-input-scan-result text (length text) reader-context)))
    (error () nil)))

(defun %write-search-result-text (line line-start scan visible-text query theme)
  "Write VISIBLE-TEXT, a prefix of LINE, in syntax colors with the leftmost
occurrence of QUERY in the search-match role. LINE starts at LINE-START of the
history entry whose scan is SCAN. Syntax that would look the same as the match,
such as a bold command without colors, stays plain."
  (let* ((end (length visible-text))
         (match-ansi (theme-color->ansi theme :search-match))
         (spans (remove match-ansi
                        (handler-case
                            (highlight-line line :scan-result scan
                                                 :absolute-start line-start)
                          (error () nil))
                        :key (lambda (span) (%highlight-span-ansi theme span))
                        :test #'string=))
         (match-start (or (and (plusp (length query))
                               (history-search-match-start visible-text query))
                          end))
         (match-end (min end (+ match-start (length query)))))
    (flet ((write-part (from to)
             (when (< from to)
               (write-string
                (highlight->ansi (%clip-highlight-spans spans from to)
                                 (subseq visible-text from to) theme)))))
      (write-part 0 match-start)
      (when (< match-start match-end)
        (%write-styled (subseq visible-text match-start match-end)
                       :search-match theme))
      (write-part match-end end))))

(defun %search-result-row (match query selected-p width theme)
  (let* ((metadata (%search-result-metadata match))
         (text (getf metadata :text))
         (lines (loop with start = 0
                      for end = (position #\Newline text :start start)
                      collect (subseq text start end)
                      do (if end
                             (setf start (1+ end))
                             (loop-finish))))
         (scan (unless selected-p (%search-result-scan text)))
         (marker (%truncate-string-to-width (%search-result-marker selected-p)
                                           width))
         (badges (%search-result-badges-within-width
                  (%search-result-badges metadata)
                  (- width (nshell.infrastructure.terminal:string-display-width marker)))))
    (loop for line in lines
          for line-index from 0
          for line-start = 0 then next-line-start
          for next-line-start = (+ line-start (length line) 1)
          do (when (plusp line-index)
               (format t "~%"))
             (let* ((prefix (if (zerop line-index)
                                marker
                                (%truncate-string-to-width "↳ " width)))
                    (line-badges (if (zerop line-index) badges nil))
                    (badge-width (reduce #'+ line-badges
                                         :key (lambda (badge)
                                                (nshell.infrastructure.terminal:string-display-width (first badge)))
                                         :initial-value 0))
                    (text-width (max 0 (- width
                                         (nshell.infrastructure.terminal:string-display-width prefix)
                                         badge-width)))
                    (visible-text (%truncate-string-to-width line text-width))
                    (text-visible (concatenate (quote string) prefix visible-text)))
               (if selected-p
                   (%write-styled text-visible :completion-selected theme)
                   (progn
                     (write-string prefix)
                     (%write-search-result-text line line-start scan
                                                visible-text query theme)))
               (dolist (badge line-badges)
                 (%write-styled (first badge) (second badge) theme))))
    (length lines)))

(defun render-search-results (query matches selected-index
                              &key (terminal-width (terminal-width))
                                   (theme (nshell.domain.configuration:default-theme)))
  "Render the Ctrl-R match picker: a `:comment`-styled header line above up to
+HISTORY-SEARCH-MAX-VISIBLE-MATCHES+ rows of MATCHES (newest first), the row at
SELECTED-INDEX marked and styled `:completion-selected`. Returns the number of
lines written, for the caller to clear on the next redraw."
  (let* ((count (length matches))
         (visible-matches
           (subseq matches 0 (min +history-search-max-visible-matches+ count)))
         (rendered-match-lines 0))
    (format t "~%")
    (%write-styled
     (%truncate-string-to-width (%search-header-text query count)
                                terminal-width)
     :comment theme)
    (format t "~%")
    (loop for match in visible-matches
          for index from 0
          do (incf rendered-match-lines
                   (%search-result-row match query (eql index selected-index)
                                       terminal-width theme))
             (format t "~%"))
    (1+ rendered-match-lines)))

(defun %search-panel-window (lines matches selected-index height)
  "At most HEIGHT of the panel LINES: the header, then the part of the match
rows that holds the whole selected match, or its start when it is taller."
  (if (or (<= (length lines) height) (<= height 1))
      (subseq lines 0 (max 0 (min height (length lines))))
      (flet ((match-height (match)
               (1+ (count #\Newline (getf (%search-result-metadata match) :text)))))
        (let* ((body (rest lines))
               (room (1- height))
               (start (loop for match in matches
                            repeat selected-index
                            sum (match-height match)))
               (end (+ start (match-height (nth selected-index matches))))
               (offset (max 0 (min start (- end room)
                                   (- (length body) room)))))
          (cons (first lines) (subseq body offset (+ offset room)))))))

(defun render-search-results-below-prompt (query matches selected-index)
  "Draw the picker in the rows below the input, cut to what the screen holds."
  (let* ((panel
           (with-output-to-string (*standard-output*)
             (render-search-results
              query matches selected-index
              :theme (nshell.domain.configuration:config-theme *config*))))
         ;; The panel starts and ends with a newline.
         (lines (butlast (rest (uiop:split-string panel
                                                  :separator '(#\Newline)))))
         (available (max 0 (- (%transient-panel-terminal-rows)
                              *prompt-rendered-lines*
                              (if *status-line-rendered-p* 1 0))))
         (visible (%search-panel-window lines matches selected-index available)))
    (when visible
      (%reserve-rows-below-input (length visible))
      (%render-transient-output-below-prompt
       (lambda ()
         (dolist (line visible)
           (terpri)
           (format t "~C~A" #\Return line)))))
    (setf *search-rendered-lines* (length visible))))

(defun render-current-history-search-panel ()
  "Recompute the current query's matches from *HISTORY* and render the picker
below the prompt using the input state's already-clamped selection index."
  (let* ((query (input-state-search-query *input-state*))
         (entries (nshell.application:interactive-history-search-use-case
                   *history* query :cwd (boundary-current-directory)
                   :literal-length (input-state-search-literal-length
                                    *input-state*)))
         (matches (mapcar (lambda (entry)
                            (list :text (history-kit:history-entry-text entry)
                                  :exit-code (history-kit:history-entry-exit-code entry)
                                  :origin
                                  (nshell.infrastructure.persistence:history-record-origin
                                   (nshell.infrastructure.persistence:history-record-for-entry
                                    *history* entry))))
                          entries)))
    (render-search-results-below-prompt
     query matches (input-state-search-index *input-state*))))
