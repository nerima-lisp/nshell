(in-package #:nshell.application)

(declaim (ftype function
                nshell.infrastructure.persistence:history-record-filter-token
                nshell.infrastructure.persistence:history-record-for-entry
                nshell.infrastructure.persistence:history-record-matches-p))

(defun %interactive-history-query-valid-p (query)
  (and query
       (not (nshell.domain.parsing:shell-input-blank-p
             query
             :include-return-p t))))

(defun %interactive-history-filter-with (filter key value)
  (list* key value
         (loop for (old-key old-value) on filter by #'cddr
               unless (eq old-key key)
                 append (list old-key old-value))))

(defun %interactive-history-shorthand-filter (part cwd)
  "Return the filter plist for the Ctrl-R shorthand PART, or NIL.
:here needs CWD and is plain text without it."
  (cond
    ((string= part ":fail") '(:exit-code :failed))
    ((string= part ":ai") '(:origin (:ai :proposal :agent)))
    ((and (string= part ":here") (stringp cwd)) (list :cwd cwd))))

(defun interactive-history-query-head-length (query literal-length)
  "Length of the start of QUERY that is searched verbatim: its first
LITERAL-LENGTH characters and any non-blank characters glued to them."
  (flet ((blank-p (character)
           (member character '(#\Space #\Tab #\Newline))))
    (let ((literal (min literal-length (length query))))
      (if (or (zerop literal) (blank-p (char query (1- literal))))
          literal
          (or (position-if #'blank-p query :start literal)
              (length query))))))

(defun %interactive-history-fuzzy-match-p (text query case-sensitive)
  "True when TEXT contains the non-blank characters of QUERY in order."
  (let ((position 0))
    (loop for character across query
          unless (member character '(#\Space #\Tab #\Newline))
            do (let ((found (position character text :start position
                                                   :test (if case-sensitive
                                                             #'char=
                                                             #'char-equal))))
                 (unless found (return-from %interactive-history-fuzzy-match-p nil))
                 (setf position (1+ found))))
    t))

(defun %interactive-history-join (head terms)
  (cond
    ((zerop (length head)) terms)
    ((zerop (length terms)) head)
    ((member (char head (1- (length head))) '(#\Space #\Tab #\Newline))
     (concatenate 'string head terms))
    (t (concatenate 'string head " " terms))))

(defun %interactive-history-filter-query (query &optional cwd)
  (let ((filter nil)
        (query-parts nil)
        (search-parts nil)
        (part nil)
        (quoted-p nil))
    (labels ((finish-part ()
               (when part
                 (push (coerce (nreverse part) 'string) query-parts)
                 (setf part nil))))
      (loop for character across query
            do (cond
                 ((char= character #\")
                  (setf quoted-p (not quoted-p)))
                 ((and (not quoted-p)
                       (member character '(#\Space #\Tab #\Newline)))
                  (finish-part))
                 (t (push character part))))
      (finish-part))
    (dolist (part (nreverse query-parts))
      (let ((token-filter
              (or (%interactive-history-shorthand-filter part cwd)
                  (nshell.infrastructure.persistence:history-record-filter-token
                   part))))
        (if token-filter
            (loop for (key value) on token-filter by #'cddr
                  do (setf filter (%interactive-history-filter-with filter key value)))
            (push part search-parts))))
    (values filter (%string-join (nreverse search-parts) " "))))

(defun %interactive-history-entry-filter-p (history entry filter)
  (or (null filter)
      (apply #'nshell.infrastructure.persistence:history-record-matches-p
             (nshell.infrastructure.persistence:history-record-for-entry
              history entry)
             filter)))

(defun %interactive-history-search-matches (history query literal-length
                                            &optional cwd)
  (let* ((head-length (interactive-history-query-head-length query literal-length))
         (head (subseq query 0 head-length)))
    (multiple-value-bind (filter terms)
        (%interactive-history-filter-query (subseq query head-length) cwd)
      (let* ((search-query (%interactive-history-join head terms))
             (text-p (or (plusp head-length)
                         (%interactive-history-query-valid-p search-query))))
        (when (or text-p filter)
          (let ((prefix-matches
                  (if text-p
                      (history-kit:history-search history search-query
                                                  :mode :line-prefix)
                      nil))
                (contains-matches
                  (if text-p
                      (history-kit:history-search history search-query
                                                  :mode :contains)
                      (history-kit:history-entries history)))
                (seen (make-hash-table :test #'equal))
                (unique-contains nil))
            (setf prefix-matches
                  (remove-if-not (lambda (entry)
                                  (%interactive-history-entry-filter-p
                                   history entry filter))
                                prefix-matches)
                  contains-matches
                  (remove-if-not (lambda (entry)
                                  (%interactive-history-entry-filter-p
                                   history entry filter))
                                contains-matches))
            (dolist (entry prefix-matches)
              (setf (gethash (history-kit:history-entry-text entry) seen) t))
            (dolist (entry contains-matches)
              (let ((text (history-kit:history-entry-text entry)))
                (unless (gethash text seen)
                  (setf (gethash text seen) t)
                  (push entry unique-contains))))
            (let ((fuzzy-matches
                    (when (and text-p
                               (null prefix-matches)
                               (null contains-matches))
                      (let ((case-sensitive (some #'upper-case-p search-query)))
                        (loop for entry in (history-kit:history-entries history)
                              for text = (history-kit:history-entry-text entry)
                              when (and (not (gethash text seen))
                                        (%interactive-history-entry-filter-p
                                         history entry filter)
                                        (%interactive-history-fuzzy-match-p
                                         text search-query case-sensitive))
                                do (setf (gethash text seen) t)
                                and collect entry)))))
              (append prefix-matches (nreverse unique-contains) fuzzy-matches))))))))

(defun %interactive-history-best-entry (matches)
  (or (find-if (lambda (entry)
                 (let ((exit-code (history-kit:history-entry-exit-code entry)))
                   (or (null exit-code)
                       (zerop exit-code))))
               matches)
      (first matches)))

(defun history-suggestion (history input &key cwd unknown-command-line-p)
  "The rest of the best history line that starts with INPUT, or NIL. Lines
spelled with INPUT's letter case win over the current directory and success;
without one, a lowercase INPUT matches any letter case.
UNKNOWN-COMMAND-LINE-P is asked about the text of entries that exited 127 only;
those it accepts are not suggested."
  (labels ((suffix-start (entry test)
             "Where the rest of ENTRY's first line starting with INPUT under
TEST begins, or NIL."
             (let ((text (history-kit:history-entry-text entry))
                   (input-length (length input)))
               (loop with line-start = 0
                     for line-end = (or (position #\Newline text :start line-start)
                                        (length text))
                     for prefix-end = (+ line-start input-length)
                     do (when (and (<= prefix-end line-end)
                                   (funcall test text input
                                            :start1 line-start
                                            :end1 prefix-end))
                          (return prefix-end))
                     while (< line-end (length text))
                     do (setf line-start (1+ line-end))))))
    (unless (nshell.domain.parsing:shell-input-blank-p input)
      (let* ((matches
               (remove-if
                (lambda (entry)
                  (and unknown-command-line-p
                       (eql 127 (history-kit:history-entry-exit-code entry))
                       (funcall unknown-command-line-p
                                (history-kit:history-entry-text entry))))
                (history-kit:history-search history input :mode :line-prefix)))
             (typed-case-matches
               (remove-if-not (lambda (entry) (suffix-start entry #'string=))
                              matches))
             (test (if (or typed-case-matches (some #'upper-case-p input))
                       #'string=
                       #'string-equal))
             (candidates (or typed-case-matches matches))
             (cwd-matches
               (and (stringp cwd)
                    (remove-if-not
                     (lambda (entry)
                       (%interactive-history-entry-filter-p
                        history entry (list :cwd cwd)))
                     candidates)))
             (ranked-matches (or cwd-matches candidates)))
        (when ranked-matches
          (let* ((best (%interactive-history-best-entry ranked-matches))
                 (text (history-kit:history-entry-text best))
                 (start (suffix-start best test)))
            (when (and start (< start (length text)))
              (subseq text start))))))))

(defun search-history-use-case (history query mode &key (exit-code :any) cwd origin)
  (remove-if-not
   (lambda (entry)
     (nshell.infrastructure.persistence:history-record-matches-p
      (nshell.infrastructure.persistence:history-record-for-entry history entry)
      :exit-code exit-code
      :cwd cwd
      :origin origin))
   (history-kit:history-search history query :mode mode)))

(defun interactive-history-search-use-case (history query
                                            &key cwd (literal-length 0))
  "The first LITERAL-LENGTH characters of QUERY, and any non-blank characters
  glued to them, are searched verbatim: quotes, runs of blanks and words that
  name a filter stay text. Fuzzy matching covers them like the rest.
  The rest of QUERY is read as follows.

  After recognized metadata tokens are removed, entries with any line starting
  with the remaining free-text query are placed in the prefix group only; a
  substring match does not duplicate them. Entries without a line-prefix match
  but with a substring match follow. Only when no entry has either are entries
  whose characters match the query in order (fuzzy) returned. Each group is
  newest first. With only metadata filters, results are newest first.

  Spaces, tabs, and newlines separate query terms. Double quotes group spaces
  inside a token and are removed before matching. They let metadata values
  include spaces, as in cwd:\"/workspace/My Project\". A backslash does not
  escape a quote; each quote opens or closes grouping. An unmatched opening
  quote extends the token to the end of the query.
  Recognized metadata tokens filter entries; unrecognized tokens remain free
  text. Every distinct filter and the free-text query must match. Repeated
  fields use only their last token. Free-text terms are joined with spaces and
  searched together as one query. Smart case uses only this free-text query:
  without uppercase letters, matching is case-insensitive; with an uppercase
  letter, it is case-sensitive. Metadata values do not affect that choice.
  With no free text, filters apply to all history entries.
  An empty query returns recent entries in newest-first order.

  The shorthand tokens :fail (status:failed), :ai (origin ai, proposal or agent)
  and :here (cwd:CWD for the :cwd key argument; plain text without it) narrow
  the results the same way.

  Supported status tokens are status:failed, status:success, and status:ok.
  Other supported tokens are exit:N, cwd:PATH, origin:typed|proposal|agent|ai,
  host:HOST, duration-min:MILLISECONDS, and duration-max:MILLISECONDS. Token
  names and status/origin values are case-sensitive. status:failed matches
  recorded nonzero exit codes. status:success and status:ok match recorded exit
  code 0. exit:N matches code N. Records without an exit code match none of the
  status or exit filters. cwd and host values must match exactly, including
  case. Duration limits use milliseconds and include the boundary. Entries
  without recorded durations match neither limit."
  (if (and (stringp query) (zerop (length query))) (history-kit:history-entries history) (%interactive-history-search-matches history query literal-length cwd)))

(defun %directory-visit-weight (age)
  (cond ((< age 3600) 8)
        ((< age 86400) 4)
        ((< age 604800) 2)
        (t 1)))

(defun history-directory-scores (history now)
  "Rank the directories recorded in HISTORY as an alist (DIRECTORY . SCORE),
highest score first. Each recorded command adds a weight that falls with its
age against NOW (universal time), so often- and recently-used directories win.
Records without a directory are ignored. Ties keep the first-seen order."
  (let ((scores (make-hash-table :test #'equal))
        (order nil))
    (dolist (entry (reverse (history-kit:history-entries history)))
      (let* ((record (nshell.infrastructure.persistence:history-record-for-entry
                      history entry))
             (cwd (nshell.infrastructure.persistence:history-record-cwd record))
             (timestamp (nshell.infrastructure.persistence:history-record-timestamp
                         record)))
        (when (and (stringp cwd) (plusp (length cwd)))
          (unless (nth-value 1 (gethash cwd scores))
            (push cwd order))
          (incf (gethash cwd scores 0)
                (%directory-visit-weight
                 (max 0 (- now (or timestamp 0))))))))
    (stable-sort (mapcar (lambda (cwd) (cons cwd (gethash cwd scores)))
                         (nreverse order))
                 #'> :key #'cdr)))
