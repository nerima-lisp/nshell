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
  (let ((start (position #\/ pattern :end cursor :from-end t))
        (end (position #\/ pattern :start cursor)))
    (nshell.domain.expansion:glob-pattern-p
     (subseq pattern (if start (1+ start) 0) end))))

(defun %wildcard-insertion-text (paths typed-tilde-p)
  "PATHS quoted as separate words, each followed by a space."
  (format nil "~{~a ~}"
          (mapcar (lambda (path)
                    (let ((quoted (%completion-unquoted-insertion-text path)))
                      (if typed-tilde-p
                          quoted
                          (%completion-literal-tilde-text quoted nil))))
                  paths)))

(defun %wildcard-word-paths (word filesystem home-directory)
  "The paths WORD names. The second value is true when they cannot be shown."
  (let* ((nshell.domain.expansion::*fragment-escape-context*
           (nshell.domain.expansion::%make-fragment-escape-context))
         (pattern (nshell.domain.completion:wildcard-pattern
                   (wildcard-word-text word)
                   (wildcard-word-quoted-positions word)))
         (paths nil))
    (when (%wildcard-at-cursor-p pattern (wildcard-word-cursor word))
      (dolist (alternative (nshell.domain.expansion:expand-braces pattern))
        (multiple-value-bind (found too-many-p)
            (nshell.domain.completion:wildcard-paths
             alternative filesystem :home-directory home-directory)
          (when too-many-p
            (return-from %wildcard-word-paths (values nil t)))
          (setf paths (append paths found)))))
    (if (or (> (length paths) nshell.domain.completion:+wildcard-path-limit+)
            (notevery #'%terminal-safe-text-p paths))
        (values nil t)
        (values paths nil))))

(defun expand-wildcard-at-cursor (state filesystem &key home-directory)
  "STATE with the wildcard word at the cursor replaced by the paths it matches.
NIL when there is none or nothing matches, so that Tab completes the word. When
the paths cannot be shown, STATE keeps its line and Tab does nothing."
  (let* ((buffer (input-state-buffer state))
         (cursor (input-state-cursor-pos state))
         (bounds (%completion-token-bounds buffer cursor))
         (start (completion-token-slice-start bounds))
         (end (completion-token-slice-end bounds))
         (word (%read-wildcard-word (subseq buffer start end) (- cursor start))))
    (when word
      (multiple-value-bind (paths refused-p)
          (%wildcard-word-paths word filesystem home-directory)
        (cond
          (refused-p state)
          (paths
           (let ((inserted (%wildcard-insertion-text
                            paths (and (< start end) (char= (char buffer start) #\~)))))
             (copy-input-state-with
              state
              :buffer (concatenate 'string (subseq buffer 0 start) inserted
                                   (subseq buffer end))
              :cursor-pos (+ start (length inserted))
              :suggestion :clear))))))))
