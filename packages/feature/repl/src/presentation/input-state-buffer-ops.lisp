;;; Buffer editing operations for the pure REPL input reducer.

(in-package #:nshell.presentation)

(defmacro %with-buffer-edit-or-none ((state buffer cursor edit) request-form &body body)
  `(with-buffer-edit (,state ,buffer ,cursor) ,state
     (let ((,edit ,request-form))
       (if ,edit
           (progn ,@body)
           (values ,state :none)))))

(defun apply-buffer-clear-plan (state plan)
  (let ((state (copy-input-state-with state
                                      :buffer (%buffer-clear-plan-buffer plan)
                                      :cursor-pos
                                      (%buffer-clear-plan-cursor-pos plan)
                                      :mode (%buffer-clear-plan-mode plan)
                                      :vi-count
                                      (%buffer-clear-plan-vi-count plan)
                                      :vi-visual-anchor
                                      (%buffer-clear-plan-vi-visual-anchor plan)
                                      :proposal-origin nil)))
    (when (%buffer-clear-plan-clear-completion-p plan)
      (setf state (clear-completion-session-state state)))
    (if (%buffer-clear-plan-clear-history-search-p plan)
        (clear-history-search-session-state state)
        state)))

(defun commit-buffer-clear-edit (state edit)
  (apply-buffer-clear-plan state (%buffer-clear-edit-plan edit)))

(defun %commit-cursor-move-request (state request)
  (values (commit-cursor-move-edit
           state
           (cursor-move-edit-for-request request (input-state-buffer state)))
          :redraw))

(defun commit-cursor-move-edit (state edit)
  (copy-input-state-with state
                         :cursor-pos (%cursor-move-edit-cursor-pos edit)))

(defun backspace-before-cursor (state)
  (%with-buffer-edit-or-none (state buffer cursor deletion)
      (buffer-deletion-for-request (buffer-deletion-request-before-cursor cursor)
                                   buffer)
    (commit-buffer-edit (buffer-deletion-result deletion buffer)
                        :cursor-pos
                        (buffer-deletion-cursor-pos deletion))))

(defun delete-char-at-cursor (state)
  (%with-buffer-edit-or-none (state buffer cursor deletion)
      (buffer-deletion-for-request (buffer-deletion-request-at-cursor cursor)
                                   buffer)
    (commit-buffer-edit (buffer-deletion-result deletion buffer)
                        :cursor-pos
                        (buffer-deletion-cursor-pos deletion))))

(defun move-cursor-by (state delta)
  (with-normalized-input-state (state state)
    (%commit-cursor-move-request
     state
     (cursor-move-request-by (input-state-cursor-pos state) delta))))

(defun move-cursor-to (state position)
  (with-normalized-input-state (state state)
    (%commit-cursor-move-request state (cursor-move-request-to position))))

(defun move-left-blank-word (state)
  (with-normalized-input-state (state state)
    (move-cursor-to state
                    (previous-blank-word-start (input-state-buffer state)
                                               (input-state-cursor-pos state)))))

(defun move-right-blank-word-or-accept (state)
  "Move to the end of the next blank-delimited word. At the end of a line with a
suggestion, take that much of the suggestion instead."
  (with-normalized-input-state (state state)
    (let ((suggestion (input-state-suggestion state)))
      (if (and suggestion (input-state-at-eol-p state))
          (let ((end (next-blank-word-end suggestion 0)))
            (values (commit-suggestion-acceptance
                     state
                     (%make-suggestion-acceptance (subseq suggestion 0 end)
                                                  (subseq suggestion end)))
                    :suggest-update))
          (move-cursor-to state
                          (next-blank-word-end
                           (input-state-buffer state)
                           (input-state-cursor-pos state)))))))

(defun clear-input-state (state)
  (values (commit-buffer-clear-edit state (make-buffer-clear-edit))
          :redraw))

(defun insert-char-at-cursor (state ch)
  (%with-buffer-edit-or-none (state buffer cursor insertion)
      (buffer-insertion-at-cursor buffer cursor (string ch))
    (commit-buffer-edit (buffer-insertion-result insertion buffer)
                        :cursor-pos
                        (buffer-insertion-cursor-pos insertion))))

(defun insert-string-at-cursor (state text)
  "Insert TEXT at cursor, capped by `+max-input-buffer-size+'."
  (%with-buffer-edit-or-none (state buffer cursor insertion)
      (buffer-insertion-at-cursor buffer cursor text)
    (commit-buffer-edit (buffer-insertion-result insertion buffer)
                        :cursor-pos
                        (buffer-insertion-cursor-pos insertion))))

(defun normalize-paste-text (text)
  "Normalize pasted line endings to LF while preserving other text."
  (when (stringp text)
    (with-output-to-string (stream)
      (loop with index = 0
            while (< index (length text))
            for ch = (char text index)
            do (cond
                 ((char= ch #\Return)
                  (write-char #\Newline stream)
                  (incf index)
                  (when (and (< index (length text))
                             (char= (char text index) #\Newline))
                    (incf index)))
                 (t
                  (write-char ch stream)
                  (incf index)))))))

(defun %paste-quote-state (text &optional (scan (list nil nil nil t)))
  "Which quote is open at the end of the bare-line TEXT: NIL, #\\' or #\\\".
The second value is the scanner state; pass it as SCAN to continue with more
text without reading TEXT again."
  (destructuring-bind (quote-char comment-p escaped-p word-start-p) scan
    (loop for character across text
          do (cond
               (escaped-p (setf escaped-p nil word-start-p nil))
               (comment-p (when (char= character #\Newline)
                            (setf comment-p nil word-start-p t)))
               ((eql quote-char #\')
                (when (char= character #\')
                  (setf quote-char nil word-start-p nil)))
               ((char= character #\\) (setf escaped-p t))
               (quote-char
                (when (char= character quote-char)
                  (setf quote-char nil word-start-p nil)))
               ((member character '(#\' #\")) (setf quote-char character))
               ((and word-start-p (char= character #\#)) (setf comment-p t))
               (t (setf word-start-p
                        (and (member character '(#\Space #\Tab #\Newline))
                             t)))))
    (values quote-char (list quote-char comment-p escaped-p word-start-p))))

(defun %paste-lines (text)
  (loop with start = 0
        for end = (position #\Newline text :start start)
        collect (subseq text start end)
        while end
        do (setf start (1+ end))))

(defun %sexp-input-p (text)
  (let ((first (find-if-not (lambda (character)
                              (member character '(#\Space #\Tab #\Newline)))
                            text)))
    (eql first #\()))

(defun prepare-paste-text (before text)
  "Adjust TEXT, pasted after BEFORE, as fish does. Inside single quotes every '
is written '\\'' so the quote stays one word. Outside quotes the continuation
lines lose their indentation, and so does the first line when nothing precedes
it. S-expression input keeps its quotes and indentation."
  (flet ((unindented (line)
           (string-left-trim '(#\Space #\Tab) line)))
    (let ((lines (%paste-lines text)))
      (unless (%sexp-input-p (concatenate 'string before text))
        (if (eql (%paste-quote-state before) #\')
            (setf lines
                  (mapcar (lambda (line)
                            (with-output-to-string (stream)
                              (loop for character across line
                                    do (if (char= character #\')
                                           (write-string "'\\''" stream)
                                           (write-char character stream)))))
                          lines))
            (multiple-value-bind (open scan)
                (%paste-quote-state
                 (concatenate 'string before (first lines)))
              (setf lines
                    (cons (first lines)
                          (loop for line in (rest lines)
                                for kept = (if open line (unindented line))
                                do (setf scan
                                         (nth-value
                                          1 (%paste-quote-state
                                             (string #\Newline) scan)))
                                   (multiple-value-setq (open scan)
                                     (%paste-quote-state kept scan))
                                collect kept))))))
      (when (zerop (length before))
        (setf lines (cons (unindented (first lines)) (rest lines))))
      (format nil "~{~a~^~%~}" lines))))

(defun insert-paste-at-cursor (state event)
  (let ((text (normalize-paste-text
               (getf (nshell.domain.input:key-event-data event) :text))))
    (insert-string-at-cursor
     state
     ;; The ask prompt holds prose, so the shell's paste rules do not apply.
     (if (and text (not (eq (input-state-mode state) :ask)))
         (prepare-paste-text
          (subseq (input-state-buffer state) 0 (input-state-cursor-pos state))
          text)
         text))))

(defun insert-newline-at-cursor (state &key (indent 0))
  "Insert a logical continuation newline at the cursor."
  (let ((newline (concatenate 'string
                              (string #\Newline)
                              (make-string (max 0 indent)
                                           :initial-element #\Space))))
    (insert-string-at-cursor state newline)))
