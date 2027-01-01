;;; Completion cycling helpers for the input reducer.

(in-package #:nshell.presentation)

(defvar *completion-start-search-p* nil)

(define-value-struct %completion-cycle-selection
    ((base-buffer "" :type string)
     (base-cursor 0 :type fixnum)
     (index 0 :type fixnum)
     (candidate "")))

(defun completion-cycle-selection-for-state (state direction candidates)
  (let* ((count (length candidates))
         (first-cycle-p (= -1 (input-state-completion-index state)))
         (base-buffer (if first-cycle-p
                          (input-state-buffer state)
                          (or (input-state-completion-base-buffer state)
                              (input-state-buffer state))))
         (base-cursor (if first-cycle-p
                          (input-state-cursor-pos state)
                          (or (input-state-completion-base-cursor state)
                              (length base-buffer))))
          (index (if first-cycle-p
                     (if (minusp direction)
                         (1- count)
                         0)
                     (mod (+ (input-state-completion-index state) direction)
                          count))))
    (%make-completion-cycle-selection
     base-buffer
     base-cursor
     index
     (nth index candidates))))

(define-value-struct %completion-cycle-edit
    ((base-buffer "" :type string)
     (base-cursor 0 :type fixnum)
     (index 0 :type fixnum)
     (buffer "" :type string)
     (cursor-pos 0 :type fixnum)))

(defun completion-cycle-edit-for-selection (selection)
  (let ((base-buffer (completion-cycle-selection-base-buffer selection))
        (base-cursor (completion-cycle-selection-base-cursor selection)))
    (multiple-value-bind (buffer cursor)
        (apply-completion base-buffer
                          (completion-cycle-selection-candidate selection)
                          :cursor base-cursor)
      (%make-completion-cycle-edit
       base-buffer
       base-cursor
       (completion-cycle-selection-index selection)
       buffer
       cursor))))

(defun commit-completion-cycle-edit (state edit)
  (copy-input-state-with state
                         :suggestion :clear
                         :buffer (completion-cycle-edit-buffer edit)
                         :cursor-pos (completion-cycle-edit-cursor-pos edit)
                         :completion-index (completion-cycle-edit-index edit)
                         :completion-base-buffer
                         (completion-cycle-edit-base-buffer edit)
                         :completion-base-cursor
                         (completion-cycle-edit-base-cursor edit)))

(defun cycle-completion-state (state direction)
  (with-normalized-input-state (state state)
    (let ((candidates (input-state-last-candidates state)))
      (if (null candidates)
          (values state :complete)
          (let ((selection (completion-cycle-selection-for-state
                            state
                            direction
                            candidates)))
            (values (commit-completion-cycle-edit
                     state
                     (completion-cycle-edit-for-selection selection))
                    :complete))))))
(defun %tab-pager-p (pager)
  (and pager (eq (completion-pager-kind pager) :tab)))

(defun %file-picker-pager-p (pager)
  (and pager (eq (completion-pager-kind pager) :file-picker)))

(defun start-file-picker (state candidates)
  (copy-input-state-with state
                         :last-candidates candidates
                         :completion-base-buffer (input-state-buffer state)
                         :completion-base-cursor (input-state-cursor-pos state)
                         :completion-pager (make-completion-pager :file-picker)
                         :suggestion :clear))

(defun %file-picker-match-p (query text)
  (loop with start = 0
        for character across query
        for position = (position character text :start start :test #'char-equal)
        always position
        do (setf start (1+ position))))

(defun %completion-candidate-matches-p (kind query candidate)
  (ecase kind
    (:tab (or (%file-picker-match-p query (%candidate-text candidate))
              (let ((description (%candidate-description candidate)))
                (and description (%file-picker-match-p query description)))))
    (:file-picker (%file-picker-match-p query (%candidate-text candidate)))))

(defun %completion-matches (kind query candidates)
  (if (string= query "")
      candidates
      (let ((terms (ecase kind
                     (:tab (remove "" (uiop:split-string query :separator '(#\Space))
                                   :test #'string=))
                     (:file-picker (list query)))))
        (remove-if-not (lambda (candidate)
                         (every (lambda (term)
                                  (%completion-candidate-matches-p kind term candidate))
                                terms))
                       candidates))))

(defun %completion-filter-result-for (pager candidates)
  "The filtering of CANDIDATES by PAGER's query, computed once while both stay."
  (let* ((cache (completion-pager-filter-cache pager))
         (result (completion-filter-cache-result cache))
         (query (completion-pager-query pager)))
    (if (and result
             (eq candidates (completion-filter-result-candidates result))
             (string= query (completion-filter-result-query result)))
        result
        (setf (completion-filter-cache-result cache)
              (make-completion-filter-result
               :candidates candidates
               :query query
               :matches (%completion-matches (completion-pager-kind pager)
                                             query candidates))))))

(defun completion-pager-filtered-candidates (state)
  (let ((pager (input-state-completion-pager state))
        (candidates (input-state-last-candidates state)))
    (if (null pager)
        candidates
        (completion-filter-result-matches
         (%completion-filter-result-for pager candidates)))))

(defun completion-pager-common-prefix (state)
  "The common prefix of the candidates the open pager shows."
  (let ((result (%completion-filter-result-for
                 (input-state-completion-pager state)
                 (input-state-last-candidates state))))
    (when (eq (completion-filter-result-common-prefix result) :unknown)
      (setf (completion-filter-result-common-prefix result)
            (completion-common-prefix (completion-filter-result-matches result))))
    (completion-filter-result-common-prefix result)))

(defun %completion-column-bottom (column count columns)
  "The index of the last candidate in COLUMN of a grid filled row by row."
  (+ column (* columns (floor (- count 1 column) columns))))

(defun %completion-index-below (index count columns)
  "The candidate Down selects from INDEX (-1 when none is selected): the next row,
else the top of the next column, else the first candidate."
  (let ((below (+ index columns))
        (next-column (1+ (mod index columns))))
    (cond ((minusp index) 0)
          ((< below count) below)
          ((< next-column columns) next-column)
          (t 0))))

(defun %completion-index-above (index count columns)
  "The inverse of %COMPLETION-INDEX-BELOW, except that the first candidate leads
to -1, no selection, and no selection leads to the end of the last column."
  (cond ((minusp index) (%completion-column-bottom (1- columns) count columns))
        ((>= index columns) (- index columns))
        ((plusp index) (%completion-column-bottom (1- index) count columns))
        (t -1)))

(defun %fish-completion-base-state (state)
  (let* ((pager (input-state-completion-pager state))
         (anchor (completion-pager-base-anchor pager)))
    (copy-input-state-with state
                           :buffer (input-state-completion-base-buffer state)
                           :cursor-pos (or (completion-pager-moved-cursor pager)
                                           (completion-pager-restore-cursor pager)
                                           (input-state-completion-base-cursor state))
                           :vi-visual-anchor (if anchor anchor :clear))))

(defun %fish-completion-preview (state pager)
  (let* ((base (%fish-completion-base-state
                (copy-input-state-with state :completion-pager pager)))
         (candidates (completion-pager-filtered-candidates base))
         (index (completion-pager-index pager))
         (candidate (and (<= 0 index) (nth index candidates))))
    (if (null candidate)
        base
        (let* ((buffer (input-state-buffer base))
               (cursor (input-state-completion-base-cursor state))
               (anchor (completion-pager-base-anchor pager))
               (bounds (completion-token-context-bounds (%completion-token-context buffer cursor)))
               (start (completion-token-slice-start bounds)))
          (multiple-value-bind (completed end) (apply-completion buffer candidate :cursor cursor)
            (if (and (eq (input-state-mode state) :vi-visual) anchor)
                (let* ((token-end (completion-token-slice-end
                                   (%completion-token-bounds completed (1+ start))))
                       (last (max start (1- (min end token-end))))
                       (forward (and (not (completion-pager-restore-cursor pager))
                                     (<= anchor cursor))))
                  (copy-input-state-with base :buffer completed
                                         :cursor-pos (if forward last start)
                                         :vi-visual-anchor (if forward start last)))
                (copy-input-state-with base :buffer completed :cursor-pos end)))))))

(defun %reduce-fish-completion-pager (state key-event)
  (let* ((pager (input-state-completion-pager state))
         (phase (completion-pager-phase pager))
         (query (completion-pager-query pager))
         (index (completion-pager-index pager))
         (type (nshell.domain.input:key-event-type key-event)))
    (labels ((update (new-query new-index &optional (new-phase phase))
               (let ((next (%copy-completion-pager pager)))
                 (setf (completion-pager-query next) new-query
                       (completion-pager-index next) new-index
                       (completion-pager-phase next) new-phase)
                 (values (%fish-completion-preview state next) :redraw)))
             (filter-query (new-query)
               (let* ((probe (%copy-completion-pager pager))
                      (probe-state (progn (setf (completion-pager-query probe) new-query)
                                          (copy-input-state-with state :completion-pager probe)))
                      (candidates (completion-pager-filtered-candidates probe-state)))
                 (update new-query (if candidates 0 -1) :search)))
             (move (delta)
               (let ((count (length (completion-pager-filtered-candidates state))))
                 (if (zerop count) (values state :redraw)
                     (update query (if (minusp index)
                                       (if (minusp delta) (1- count) 0)
                                       (mod (+ index delta) count))))))
             (query-focused-p ()
               "Up from the first match returns the focus to the line, as in fish."
               (and (eq phase :search)
                    (or (>= index 0)
                        (null (completion-pager-filtered-candidates state)))))
             (move-vertically (next-index)
               (let ((candidates (completion-pager-filtered-candidates state)))
                 (if (null candidates)
                     (values state :redraw)
                     (update query (funcall next-index index (length candidates)
                                            (%compute-columns candidates))))))
             (move-horizontally (delta)
               (if (and (minusp index) (completion-pager-filtered-candidates state))
                   (let ((next (%copy-completion-pager pager)))
                     (setf (completion-pager-moved-cursor next)
                           (input-state-cursor-pos
                            (reduce-input-state
                             (copy-input-state-with (close-base) :suggestion :clear)
                             key-event)))
                     (values (%fish-completion-preview state next) :redraw))
                   (move delta)))
             (close-base (&optional accept-selection-p) (clear-completion-session-state (if (and accept-selection-p (not (minusp index))) state (%fish-completion-base-state state)))))
      (case type
        (:ctrl-s
         (if (eq phase :search) (values state :none)
             (let ((next (%copy-completion-pager pager)))
               (setf (completion-pager-saved next)
                     (make-saved-completion-listing
                      :index index
                      :buffer (input-state-buffer state)
                      :cursor (input-state-cursor-pos state)
                      :moved-cursor (completion-pager-moved-cursor pager)
                      :anchor (input-state-vi-visual-anchor state)
                      :scroll (completion-pager-scroll pager))
                     (completion-pager-phase next) :search
                     (completion-pager-query next) ""
                     (completion-pager-index next)
                     (if (input-state-last-candidates state) 0 -1))
               (values (%fish-completion-preview state next) :redraw))))
        (:ctrl-r
         (if (eq phase :search)
             (let ((next (%copy-completion-pager pager))
                   (saved (completion-pager-saved pager)))
               (setf (completion-pager-phase next) :list
                     (completion-pager-query next) ""
                     (completion-pager-index next)
                     (if saved (saved-completion-listing-index saved) -1)
                     (completion-pager-moved-cursor next)
                     (and saved (saved-completion-listing-moved-cursor saved))
                     (completion-pager-scroll next)
                     (and saved (saved-completion-listing-scroll saved)))
               (values (copy-input-state-with
                        state
                        :completion-pager next
                        :buffer (and saved (saved-completion-listing-buffer saved))
                        :cursor-pos (and saved (saved-completion-listing-cursor saved))
                        :vi-visual-anchor
                        (or (and saved (saved-completion-listing-anchor saved)) :clear))
                       :redraw))
             (values (close-base) :redraw)))
        (:tab (move 1))
        (:shift-tab (move -1))
        (:left (move-horizontally -1))
        (:right (move-horizontally 1))
        (:up (move-vertically #'%completion-index-above))
        (:down (move-vertically #'%completion-index-below))
        (:char
         (if (query-focused-p)
             (let ((char (nshell.domain.input:key-event-char key-event)))
               (if (and char (graphic-char-p char) (< (length query) +max-input-buffer-size+))
                   (filter-query (concatenate (quote string) query (string char)))
                   (values state :none)))
             (reduce-input-state (close-base t) key-event)))
        (:paste
         (if (query-focused-p)
             (let* ((text (getf (nshell.domain.input:key-event-data key-event) :text))
                    (added (and (stringp text)
                                (coerce (loop with remaining = (- +max-input-buffer-size+ (length query))
                                              for char across text
                                              while (plusp remaining)
                                              when (graphic-char-p char)
                                                collect char and do (decf remaining))
                                        (quote string)))))
               (if added (filter-query (concatenate (quote string) query added)) (values state :none)))
             (reduce-input-state (close-base t) key-event)))
        (:backspace
         (if (query-focused-p)
             (if (plusp (length query)) (filter-query (subseq query 0 (1- (length query))))
                 (values state :redraw))
             (reduce-input-state (close-base t) key-event)))
        (:enter
         (cond ((>= index 0) (values (clear-completion-session-state state) :suggest-update))
               ((query-focused-p)
                (multiple-value-bind (inserted output) (insert-string-at-cursor (close-base) query)
                  (declare (ignore output))
                  (values inserted :suggest-update)))
               ((eq phase :search) (values (close-base) :suggest-update))
               (t (reduce-input-state (close-base t) key-event))))
        ((:escape :ctrl-g) (values (close-base) :redraw))
        (:ctrl-c (clear-input-state state))
        (:ctrl-l (values state :clear-screen))
        (otherwise
         (cond
           ((and (eq type :ctrl-f) (eq (input-state-mode state) :insert))
            (move-horizontally 1))
           ((or (and (eq phase :search) (not (member type '(:ctrl-d :ctrl-n))))
                (%completion-list-ignores-key-p state key-event))
            (values state :none))
           (t
            (multiple-value-bind (edited output)
                (reduce-input-state (close-base t) key-event)
              (values edited (if (eq output :none) :redraw output))))))))))

(defun reduce-completion-pager-input-state (state key-event)
  (let ((pager (input-state-completion-pager state)))
    (ecase (completion-pager-kind pager)
      (:tab
       (when (and (eq (input-state-mode state) :insert)
                  (eq (completion-pager-phase pager) :list)
                  (minusp (completion-pager-index pager))
                  (null (completion-pager-moved-cursor pager))
                  (null (completion-pager-saved pager))
                  (member (nshell.domain.input:key-event-type key-event) '(:char :paste)))
         (let ((search-state (%reduce-fish-completion-pager
                              state (nshell.domain.input:make-key-event :ctrl-s nil nil nil))))
           (multiple-value-bind (filtered output)
               (%reduce-fish-completion-pager search-state key-event)
             (when (completion-pager-filtered-candidates filtered)
               (return-from reduce-completion-pager-input-state (values filtered output))))))
       (%reduce-fish-completion-pager state key-event))
      (:file-picker (%reduce-file-picker-pager state key-event)))))

(defun %reduce-file-picker-pager (state key-event)
  (let* ((pager (input-state-completion-pager state))
         (query (completion-pager-query pager))
         (selected-index (completion-pager-index pager))
         (type (nshell.domain.input:key-event-type key-event)))
    (labels ((update (new-query new-index)
               (let ((updated (%copy-completion-pager pager)))
                 (setf (completion-pager-query updated) new-query
                       (completion-pager-index updated) new-index)
                 (values (copy-input-state-with state :completion-pager updated)
                         :redraw)))
             (move-selection (delta)
               (let* ((candidates (completion-pager-filtered-candidates state))
                      (last-index (max 0 (1- (length candidates)))))
                 (update query
                         (max 0 (min last-index (+ selected-index delta))))))
             (move-rows (rows)
               (move-selection
                (* rows (nth-value 0 (%compute-columns
                                      (completion-pager-filtered-candidates state))))))
             (accept-selection ()
               (let ((candidate (nth selected-index
                                     (completion-pager-filtered-candidates state))))
                 (if candidate
                     (let* ((base-buffer (or (input-state-completion-base-buffer state)
                                             (input-state-buffer state)))
                            (text (%candidate-text candidate))
                            (quoted (if (eq (nshell.domain.parsing:submission-reader-context base-buffer) :sexp)
                                        (prin1-to-string text)
                                        (nshell.domain.parsing::%shell-quote text)))
                            (inserted (nth-value 0 (insert-string-at-cursor state quoted))))
                       (values (copy-input-state-clearing-completion inserted :suggestion :clear)
                               :suggest-update))
                     (values state :redraw))))
             (append-query (text)
               (let ((added (with-output-to-string (out)
                              (loop with remaining = (max 0 (- +max-input-buffer-size+ (length query)))
                                    for char across text
                                    while (plusp remaining)
                                    when (graphic-char-p char)
                                      do (write-char char out) (decf remaining)))))
                 (update (concatenate 'string query added) 0))))
      (case type
        (:char
         (let ((char (nshell.domain.input:key-event-char key-event)))
           (if (and char (graphic-char-p char))
               (append-query (string char))
               (values state :none))))
        (:paste
         (let ((text (getf (nshell.domain.input:key-event-data key-event) :text)))
           (if (stringp text)
               (append-query text)
               (values state :none))))
        (:backspace
         (if (plusp (length query))
             (update (subseq query 0 (1- (length query))) 0)
             (values state :redraw)))
        (:up (move-rows -1))
        (:down (move-rows 1))
        (:left (move-selection -1))
        (:right (move-selection 1))
        (:page-up (move-selection -8))
        (:page-down (move-selection 8))
        (:home (update query 0))
        (:end (update query
                      (max 0 (1- (length
                                  (completion-pager-filtered-candidates state))))))
        ((:enter :tab) (accept-selection))
        ((:escape :ctrl-g)
         (values (clear-completion-session-state state) :redraw))
        (:ctrl-c (clear-input-state state))
        (otherwise (values state :none))))))
