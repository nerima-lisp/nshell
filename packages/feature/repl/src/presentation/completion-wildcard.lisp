(in-package #:nshell.presentation)

(define-value-struct %wildcard-word
    ((text "" :type string)
     (quoted-positions nil)
     (cursor 0 :type fixnum)))

(defun %read-wildcard-word (source cursor)
  "SOURCE, one shell word, without its quoting; NIL when it holds a substitution.
CURSOR is an offset in SOURCE and becomes the offset of the same place in the text."
  (let ((text (make-string-output-stream))
        (length 0)
        (quoted-positions nil)
        (text-cursor nil)
        (quote nil)
        (index 0)
        (end (length source)))
    (flet ((emit (character quoted-p)
             (when quoted-p (push length quoted-positions))
             (write-char character text)
             (incf length)))
      (loop while (< index end)
            for character = (char source index)
            for next = (and (< (1+ index) end) (char source (1+ index)))
            do (when (and (null text-cursor) (>= index cursor))
                 (setf text-cursor length))
               (cond
                 ((eql character quote) (setf quote nil))
                 ((eql quote #\') (emit character t))
                 ((find character "$`") (return-from %read-wildcard-word nil))
                 ((and (char= character #\\) next
                       (or (null quote)
                           (%completion-double-quoted-escape-character-p next)))
                  (emit next t)
                  (incf index))
                 (quote (emit character t))
                 ((find character "'\"") (setf quote character))
                 (t (emit character nil)))
               (incf index))
      (%make-wildcard-word (get-output-stream-string text)
                            quoted-positions
                            (or text-cursor length)))))

(defun %wildcard-at-cursor-p (pattern cursor)
  "True when the path component of PATTERN that CURSOR is in holds a wildcard."
  (let ((start (position-if (lambda (character) (char= character #\/))
                            pattern :end cursor :from-end t))
        (end (position #\/ pattern :start cursor)))
    (nshell.domain.expansion:glob-pattern-p
     (subseq pattern (if start (1+ start) 0) end))))

(defun %wildcard-quoted-path (path)
  "PATH as one unquoted word, with fish's quoting of # and % and nshell's of the rest."
  (with-output-to-string (out)
    (loop for character across path
          for first-p = t then nil
          do (when (case character
                     ((#\# #\%) first-p)
                     (otherwise (%completion-escape-character-p character)))
               (write-char #\\ out))
             (write-char character out))))

(defun %wildcard-insertion-text (paths home-p)
  "PATHS quoted as separate words, each followed by a space. HOME-P keeps their
leading ~ as the one that names HOME."
  (format nil "~{~a ~}"
          (mapcar (lambda (path)
                    (let ((quoted (%wildcard-quoted-path path)))
                      (if home-p quoted (%completion-literal-lead-text quoted nil))))
                  paths)))

(defun %starts-with-tilde-p (pattern)
  (and (plusp (length pattern)) (char= (char pattern 0) #\~)))

(defun %wildcard-operand-paths (matches word-text option-terminated-p)
  "MATCHES, each that a command would read as an option given a leading ./,
unless OPTION-TERMINATED-P says the word follows --."
  (flet ((option-like-p (path)
           (%completion-option-like-name-p path :file word-text)))
    (if (and (some #'option-like-p matches)
             (not (funcall option-terminated-p)))
        (mapcar (lambda (path)
                  (if (option-like-p path) (concatenate 'string "./" path) path))
                matches)
        matches)))

(defun %wildcard-word-paths (word filesystem home-directory option-terminated-p)
  "The paths WORD names. The second value is true when they cannot be shown.
There are none when a brace holds a ~, which may name HOME in that word alone."
  (let* ((nshell.domain.expansion::*fragment-escape-context*
           (nshell.domain.expansion::%make-fragment-escape-context))
         (pattern (nshell.domain.completion:wildcard-pattern
                   (wildcard-word-text word)
                   (wildcard-word-quoted-positions word)))
         (limit nshell.domain.completion:+wildcard-path-limit+)
         (visits-left nshell.domain.completion:+wildcard-visit-limit+)
         (paths nil))
    (when (%wildcard-at-cursor-p pattern (wildcard-word-cursor word))
      (when (> (nshell.domain.expansion:brace-expansion-count pattern) limit)
        (return-from %wildcard-word-paths (values nil t)))
      (dolist (alternative (nshell.domain.expansion:expand-braces pattern))
        (when (and (%starts-with-tilde-p alternative)
                   (not (%starts-with-tilde-p pattern)))
          (return-from %wildcard-word-paths (values nil nil)))
        (if (nshell.domain.expansion:glob-pattern-p alternative)
            (multiple-value-bind (found too-many-p visited)
                (nshell.domain.completion:wildcard-paths
                 alternative filesystem
                 :home-directory home-directory :visit-limit visits-left)
              (when too-many-p
                (return-from %wildcard-word-paths (values nil t)))
              (decf visits-left visited)
              (setf paths (revappend (%wildcard-operand-paths
                                      found (wildcard-word-text word) option-terminated-p)
                                     paths)))
            (push (nshell.domain.expansion::%decode-fragment-data alternative) paths))))
    (cond
      ((or (> (length paths) limit) (notevery #'%terminal-safe-text-p paths))
       (values nil t))
      (t (values (nreverse paths) nil)))))

(defun %opens-s-expression-p (buffer start)
  (let ((before (position-if-not (lambda (character)
                                   (find character '(#\Space #\Tab #\Newline)))
                                 buffer :end start :from-end t)))
    (and before (char= (char buffer before) #\())))

(defun %names-home-p (source)
  "True when SOURCE starts with an unquoted ~/."
  (eql 0 (search "~/" source)))

(defun %names-user-home-p (source)
  "True when SOURCE starts with an unquoted ~USER/."
  (and (%starts-with-tilde-p source)
       (find #\/ source)
       (not (%names-home-p source))))

(defun expand-wildcard-at-cursor (state filesystem &key home-directory command-head-p)
  "STATE with the wildcard word at the cursor replaced by the paths it matches.
NIL when there is none or nothing matches, so that Tab completes the word. When
the paths cannot be shown, STATE keeps its line and Tab does nothing. The head
of an S-expression, COMMAND-HEAD-P after a parenthesis, names a function such as
LET* and stays as it is."
  (let* ((buffer (input-state-buffer state))
         (cursor (input-state-cursor-pos state))
         (bounds (%completion-token-bounds buffer cursor))
         (start (completion-token-slice-start bounds))
         (end (completion-token-slice-end bounds))
         (source (subseq buffer start end))
         (home-p (%names-home-p source))
         (word (unless (or (and command-head-p (%opens-s-expression-p buffer start))
                           (%names-user-home-p source)
                           (and home-p (zerop (length home-directory))))
                 (%read-wildcard-word source (- cursor start)))))
    (when word
      (multiple-value-bind (paths refused-p)
          (%wildcard-word-paths word filesystem (and home-p home-directory)
                                (lambda ()
                                  (%completion-after-option-terminator-p buffer start)))
        (cond
          (refused-p state)
          (paths
           (let* ((inserted (%wildcard-insertion-text paths home-p))
                  (expanded (concatenate 'string (subseq buffer 0 start) inserted
                                         (subseq buffer end)))
                  (anchor (input-state-vi-visual-anchor state)))
             (copy-input-state-with
              state
              :buffer expanded
              :cursor-pos (+ start (length inserted))
              :vi-visual-anchor (if anchor (min anchor (1- (length expanded))) :clear)
              :suggestion :clear))))))))
