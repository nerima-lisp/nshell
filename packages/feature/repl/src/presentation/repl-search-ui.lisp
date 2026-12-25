;;; Interactive history-search rendering.
(in-package #:nshell.presentation)

(defconstant +history-search-default-height+ 24
  "Terminal rows assumed for the match rows when the caller gives none.")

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
  (let ((line (nshell.infrastructure.terminal:terminal-visible-text
               (substitute #\↳ #\Newline
                           (coerce query '(simple-array character (*)))))))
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

(defun %blank-after-word-p (text index)
  "True when an unescaped blank is at INDEX of TEXT."
  (and (nshell.domain.parsing:shell-word-separator-p (char text index))
       (not (and (plusp index) (char= (char text (1- index)) #\\)))))

(defun %search-result-spans (text end)
  "Highlight spans for the first END characters of the history entry TEXT, which
is read once as a whole, so that a construct may continue over its lines."
  (handler-case
      (let* ((source (subseq text 0 end))
             (cut-p (< end (length text)))
             (cut-word-p (and cut-p (not (%blank-after-word-p text end))))
             (scan (%search-result-scan source)))
        (cond
          ((zerop end) nil)
          (scan (highlight-line-from-scanner source scan nil 0
                                            :cut-p cut-p :cut-word-p cut-word-p))
          (t (highlight-bare-source source :cut-p cut-p :cut-word-p cut-word-p))))
    (error () nil)))

(defun %write-search-result-text (text spans query theme)
  "Write TEXT in the colors of SPANS with the leftmost occurrence of QUERY in the
search-match role and control characters as visible characters. Beside a match,
syntax that would look the same, such as a bold command without colors, stays
plain."
  (let* ((visible-text (nshell.infrastructure.terminal:terminal-visible-text text))
         (end (length text))
         (match-start (or (and (plusp (length query))
                               (history-search-match-start text query))
                          end))
         (match-end (min end (+ match-start (length query))))
         (spans (if (< match-start match-end)
                    (remove (theme-color->ansi theme :search-match) spans
                            :key (lambda (span) (%highlight-span-ansi theme span))
                            :test #'string=)
                    spans)))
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

(defun %search-result-lines (text marker badges width)
  "The rows of the history entry TEXT, each as its prefix, the part of the line
that fits in WIDTH with control characters as visible characters, the start of
the line in TEXT and its badges."
  (loop with start = 0
        for end = (position #\Newline text :start start)
        for prefix = marker then (%truncate-string-to-width "↳ " width)
        for line-badges = badges then nil
        for badge-width = (reduce #'+ line-badges
                                  :key (lambda (badge)
                                         (nshell.infrastructure.terminal:string-display-width
                                          (first badge)))
                                  :initial-value 0)
        collect (list prefix
                      (%truncate-string-to-width
                       (nshell.infrastructure.terminal:terminal-visible-text
                        (subseq text start end))
                       (max 0 (- width
                                 (nshell.infrastructure.terminal:string-display-width
                                  prefix)
                                 badge-width)))
                      start
                      line-badges)
        while end
        do (setf start (1+ end))))

(defconstant +history-search-read-screens+ 4
  "An entry the window scrolled into is read at most this many screens deep.")

(defun %search-result-highlight-end (text lines width height first-row end-row)
  "End of the part of the history entry TEXT with the rows LINES that is read for
colors when the window shows its rows from FIRST-ROW below END-ROW: up to the
text of the last of them and the rest of its last word. The rows are read from
the start of TEXT, since a construct may continue over them."
  (if (< first-row end-row)
      (destructuring-bind (prefix visible-text start badges)
          (nth (1- end-row) lines)
        (declare (ignore prefix badges))
        (let* ((screen (* width height))
               (limit (min (length text)
                           (+ (third (nth first-row lines)) screen)
                           (* +history-search-read-screens+ screen))))
          (or (loop for index from (+ start (length visible-text)) below limit
                    when (%blank-after-word-p text index)
                      return index)
              limit)))
      0))

(defun %search-result-row (match query selected-p width theme
                           &optional (height +history-search-default-height+)
                                     (first-row 0) (end-row height))
  "Write the rows of MATCH and return their number. Only the rows from FIRST-ROW
below END-ROW, those a window of HEIGHT rows shows, get syntax colors."
  (let* ((metadata (%search-result-metadata match))
         (text (getf metadata :text))
         (marker (%truncate-string-to-width (%search-result-marker selected-p)
                                           width))
         (badges (%search-result-badges-within-width
                  (%search-result-badges metadata)
                  (- width (nshell.infrastructure.terminal:string-display-width marker))))
         (lines (%search-result-lines text marker badges width))
         (end-row (min end-row (length lines)))
         (highlight-end (if selected-p
                            0
                            (%search-result-highlight-end text lines width height
                                                          first-row end-row)))
         (spans (%search-result-spans text highlight-end)))
    (loop for (prefix visible-text line-start line-badges) in lines
          for row from 0
          for first-p = t then nil
          do (unless first-p
               (format t "~%"))
             (if selected-p
                 (%write-styled (concatenate 'string prefix visible-text)
                                :completion-selected theme)
                 (let ((line-end (+ line-start (length visible-text))))
                   (write-string prefix)
                   (%write-search-result-text
                    (subseq text line-start line-end)
                    (when (and (<= first-row row) (< line-start highlight-end))
                      (%clip-highlight-spans spans line-start line-end))
                    query theme)))
             (dolist (badge line-badges)
               (%write-styled (first badge) (second badge) theme)))
    (length lines)))

(defun %search-visible-matches (matches selected-index)
  "The page of MATCHES that holds the one at SELECTED-INDEX, and that match's
index within it. An index of -1 shows the first page with nothing selected. When
the list has shrunk so that the whole page is gone, the last match is selected."
  (let* ((count (length matches))
         (size +history-search-page-size+)
         (selected (if (< (* size (floor (max 0 selected-index) size)) count)
                       selected-index
                       (1- count)))
         (start (* size (floor (max 0 selected) size))))
    (values (subseq matches start (min count (+ start size)))
            (if (minusp selected) -1 (- selected start)))))

(defun %search-match-height (match)
  (1+ (count #\Newline (getf (%search-result-metadata match) :text))))

(defun %search-window-offset (matches selected-index room)
  "The first of the match rows of MATCHES that a window of ROOM rows shows: it
holds the whole selected match, or its start when it is taller."
  (let* ((heights (mapcar #'%search-match-height matches))
         (start (loop for height in heights
                      repeat selected-index
                      sum height))
         (end (if (minusp selected-index)
                  start
                  (+ start (nth selected-index heights)))))
    (max 0 (min start (- end room) (- (reduce #'+ heights) room)))))

(defun render-search-results (query matches selected-index
                              &key (terminal-width (terminal-width))
                                   (height +history-search-default-height+)
                                   (theme (nshell.domain.configuration:default-theme)))
  "Render the Ctrl-R match picker: a `:comment`-styled header line above up to
+HISTORY-SEARCH-PAGE-SIZE+ of MATCHES (newest first), the one at
SELECTED-INDEX marked and styled `:completion-selected`. HEIGHT is the number of
match rows the screen can show. Returns the number of lines written, the matches
shown, and the selected index among those."
  (multiple-value-bind (visible-matches visible-index)
      (%search-visible-matches matches selected-index)
    (format t "~%")
    (%write-styled
     (%truncate-string-to-width (%search-header-text query (length matches))
                                terminal-width)
     :comment theme)
    (format t "~%")
    (let ((rendered-match-lines
            (loop with offset = (%search-window-offset visible-matches visible-index height)
                  for match in visible-matches
                  for index from 0
                  for top = 0 then (+ top rows)
                  for rows = (%search-match-height match)
                  sum (%search-result-row match query (eql index visible-index)
                                          terminal-width theme height
                                          (max 0 (- offset top))
                                          (max 0 (min rows (- (+ offset height) top))))
                  do (format t "~%"))))
      (values (1+ rendered-match-lines) visible-matches visible-index))))

(defun %search-panel-window (lines matches selected-index height)
  "At most HEIGHT of the panel LINES: the header, then the part of the match
rows that holds the whole selected match, or its start when it is taller."
  (if (or (<= (length lines) height) (<= height 1))
      (subseq lines 0 (max 0 (min height (length lines))))
      (let* ((body (rest lines))
             (room (1- height))
             (offset (%search-window-offset matches selected-index room)))
        (cons (first lines) (subseq body offset (+ offset room))))))

(defun render-search-results-below-prompt (query matches selected-index)
  "Draw the picker in the rows below the input, cut to what the screen holds."
  (let* ((available (max 0 (- (%transient-panel-terminal-rows)
                              *prompt-rendered-lines*
                              (if *status-line-rendered-p* 1 0))))
         (visible-matches nil)
         (visible-index 0)
         (panel
           (with-output-to-string (*standard-output*)
             (multiple-value-bind (line-count shown-matches shown-index)
                 (render-search-results
                  query matches selected-index
                  :height (max 0 (1- available))
                  :theme (nshell.domain.configuration:config-theme *config*))
               (declare (ignore line-count))
               (setf visible-matches shown-matches
                     visible-index shown-index))))
         ;; The panel starts and ends with a newline.
         (lines (butlast (rest (uiop:split-string panel
                                                  :separator '(#\Newline)))))
         (visible (%search-panel-window lines visible-matches visible-index
                                        available)))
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
