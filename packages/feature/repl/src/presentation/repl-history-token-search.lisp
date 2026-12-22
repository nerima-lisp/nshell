(in-package #:nshell.presentation)

(defun %token-search-bounds (buffer cursor)
  "The start and end of the blank-separated word that touches CURSOR."
  (flet ((blank-p (character)
           (member character '(#\Space #\Tab #\Newline #\Return))))
    (let ((start cursor)
          (end cursor))
      (loop while (and (plusp start) (not (blank-p (char buffer (1- start)))))
            do (decf start))
      (loop while (and (< end (length buffer)) (not (blank-p (char buffer end))))
            do (incf end))
      (values start end))))

(defun %token-search-session (state history)
  "The (START END INDEX QUERY CURSOR) of a search whose result is still in the buffer
at the recorded place, or NIL."
  (destructuring-bind (&optional start end index query cursor)
      (%vi-session-value state :token-search)
    (let ((buffer (input-state-buffer state)))
      (when (and (integerp start) (integerp end) (integerp index) (stringp query)
                 (<= 0 start end (length buffer))
                 (<= start (input-state-cursor-pos state) end)
                 (string= (subseq buffer start end)
                          (if (minusp index)
                              query
                              (or (nshell.domain.history:history-token-search-at
                                   history query index)
                                  ""))))
        (list start end index query cursor)))))

(defun history-token-search-state (state history direction)
  "Replace the word at the cursor with the next older (DIRECTION :OLDER) or
newer (:NEWER) word of HISTORY that contains it, as fish's Alt-Up and Alt-Down
do. Returns the new state and :REDRAW, or STATE and :NONE when nothing changes.
An empty buffer is left alone unless normal-mode [ requests a history word."
  (let ((buffer (input-state-buffer state)))
    (if (and (zerop (length buffer)) (not (%vi-session-value state :token-empty-p)))
        (values state :none)
        (destructuring-bind (start end index query original-cursor)
            (or (%token-search-session state history)
                (multiple-value-bind (start end)
                    (%token-search-bounds buffer (input-state-cursor-pos state))
                  (list start end -1 (subseq buffer start end)
                        (input-state-cursor-pos state))))
          (let* ((next (if (eq direction :older) (1+ index) (1- index)))
                 (text (cond ((< next -1) nil)
                             ((= next -1) query)
                             (t (nshell.domain.history:history-token-search-at
                                 history query next)))))
            (if (null text)
                (if (%vi-session-value state :token-empty-p)
                    (values (%vi-session-with state :token-empty-p nil) :redraw)
                    (values state :none))
                (let ((new-end (+ start (length text))))
                  (values
                   (copy-input-state-with
                    (copy-input-state-clearing-completion
                     state
                     :buffer (concatenate 'string (subseq buffer 0 start)
                                          text (subseq buffer end))
                     :cursor-pos (cond ((not (eq (input-state-mode state) :vi-command))
                                        new-end)
                                       ((= next -1) original-cursor)
                                       (t (max start (1- new-end)))))
                    :vi-session (%vi-session-plist-with
                                 state :token-empty-p nil :token-search
                                 (list start new-end next query original-cursor)))
                   :redraw))))))))

(defun history-token-search (direction)
  (let ((old-state *input-state*))
    (multiple-value-bind (new-state output)
        (history-token-search-state old-state *history* direction)
      (unless (eq output :none)
        (setf *input-state*
              (record-undo-transition
               old-state new-state output
               (nshell.infrastructure.terminal:make-key-event :alt-up))))
      output)))

(defun vi-put-from-clipboard (after-p)
  "Put the host clipboard text at the cursor for \"*p and \"+p.  The text comes
from the host paste command only; an empty or missing clipboard changes nothing."
  (let ((text (nshell.infrastructure.terminal:read-host-clipboard)))
    (when (and (stringp text) (plusp (length text)))
      (let ((old-state *input-state*))
        (multiple-value-bind (new-state output)
            (%vi-put-text old-state text after-p)
          (unless (eq output :none)
            (setf *input-state*
                  (record-undo-transition
                   old-state new-state output
                   (nshell.infrastructure.terminal:make-key-event :char #\p)))
            (%request-current-input-state-suggestion)))))))
