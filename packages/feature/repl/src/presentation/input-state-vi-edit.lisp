;;; Vi edit/reduction logic split out from the base vi input state helpers.

(in-package #:nshell.presentation)

(defun %vi-enter-insert (state &optional position)
  (%vi-insert-state state :cursor-pos position))

(defun %vi-kill-into (state start end cursor end-mode)
  "Kill the buffer span [START, END) (recording it on the kill ring), leave the
cursor at CURSOR, and switch to END-MODE (:vi-command for d, :insert for c)."
  (multiple-value-bind (killed-state output)
      (%kill-range state (max 0 (min start end)) (max start end) cursor)
    (declare (ignore output))
    (values (if (eq end-mode :vi-command)
                (%vi-command-state killed-state :cursor-pos cursor)
                (%vi-insert-state killed-state :cursor-pos cursor))
            :redraw)))

(progn
  (defvar *vi-replaying-change-p* nil)

  (defconstant +vi-repeat-change-limit+ 1000
    "The most times one . repeats the last change, whatever its count.")

  (defun %vi-pending-kind (state)
    (getf (%vi-session-value state :pending) :kind))

  (defun %vi-suggestion-acceptance-kind (state key-event)
    "How KEY-EVENT takes the autosuggestion in normal or visual mode: :WHOLE,
:WORD, :BIGWORD, or NIL. fish accepts only from the last character of the line."
    (let ((buffer (input-state-buffer state)))
      (when (and (member (input-state-mode state) '(:vi-command :vi-visual))
                 (null (%vi-pending-kind state))
                 (plusp (length buffer))
                 (>= (input-state-cursor-pos state)
                     (%vi-previous-position buffer (length buffer))))
        (case (nshell.domain.input:key-event-type key-event)
          ((:right :end) :whole)
          (:char (case (nshell.domain.input:key-event-char key-event)
                   ((#\l #\$) :whole)
                   ((#\w #\e) :word)
                   ((#\W #\E) :bigword)))))))

  (defun %vi-word-acceptance (suggestion key-character)
    "The part of SUGGESTION that w, e, W or E takes. w and W also take the blanks
after the word."
    (let* ((end (suggestion-acceptance-segment-end
                 (suggestion-next-acceptance-segment suggestion)))
           (end (if (member key-character '(#\w #\W))
                    (or (position-if-not (lambda (character)
                                           (member character '(#\Space #\Tab)))
                                         suggestion :start end)
                        (length suggestion))
                    end)))
      (%make-suggestion-acceptance (subseq suggestion 0 end)
                                   (subseq suggestion end))))

  (defun %vi-accept-suggestion (state kind key-event)
    "Take the suggestion for KEY-EVENT, keeping the mode, with the cursor on the
new last character."
    (let ((accepted (copy-input-state-with
                     state :cursor-pos (length (input-state-buffer state)))))
      (if (eq kind :whole)
          (setf accepted (append-suggestion-to-input-state
                          accepted (input-state-suggestion state)))
          (loop repeat (%vi-count state)
                while (input-state-suggestion accepted)
                do (setf accepted
                         (commit-suggestion-acceptance
                          accepted
                          (%vi-word-acceptance
                           (input-state-suggestion accepted)
                           (nshell.domain.input:key-event-char key-event))))))
      (let ((buffer (input-state-buffer accepted)))
        (values (copy-input-state-with
                 accepted
                 :vi-count nil
                 :cursor-pos (%vi-previous-position buffer (length buffer)))
                :suggest-update))))

  (defun %vi-shown-mode (state)
    "The mode the prompt mark and cursor shape show. r waiting for its character
shows replace mode, as fish does."
    (if (eq (%vi-pending-kind state) :replace)
        :vi-replace
        (input-state-mode state)))

  (defun %vi-pending-value (state key &optional default)
    (getf (%vi-session-value state :pending) key default))

  (defun %vi-set-pending (state kind &rest fields)
    (%vi-session-with state
                      :pending (append (list :kind kind) fields)))

  (defun %vi-operator (state)
    (or (%vi-session-value state :operator)
        (case (input-state-mode state)
          (:vi-c :c)
          (otherwise :d))))

  (defun %vi-command-state (state &key cursor-pos clear-completion-p)
    (let ((state (%vi-session-with state :pending nil :operator nil
                                          :register nil)))
      (%vi-state-with-mode state
                           :vi-command
                           :cursor-pos cursor-pos
                           :anchor :clear
                           :clear-completion-p clear-completion-p)))

  (defun %vi-insert-state (state &key cursor-pos)
    (let ((state (%vi-session-with state :pending nil :operator nil)))
      (%vi-state-with-mode state :insert :cursor-pos cursor-pos :anchor :clear)))

  (defun %vi-state-with-mode (state mode &key cursor-pos anchor clear-completion-p)
    (let ((state (if clear-completion-p
                     (clear-completion-session-state state)
                     state)))
      (copy-input-state-with state
                             :mode mode
                             :vi-count nil
                             :vi-visual-anchor anchor
                             :cursor-pos (or cursor-pos
                                             (input-state-cursor-pos state)))))

  (defun %vi-visual-range (state)
    (let* ((buffer (input-state-buffer state))
           (anchor (or (input-state-vi-visual-anchor state)
                       (input-state-cursor-pos state)))
           (cursor (input-state-cursor-pos state))
           (start (min anchor cursor))
           (last (max anchor cursor))
           (end (if (< last (length buffer))
                    (%vi-next-position buffer last)
                    (length buffer))))
      (values start end)))

  (defun vi-enter-command-mode (state)
    (let* ((buffer (input-state-buffer state))
           (position (%vi-previous-position buffer
                                            (input-state-cursor-pos state))))
      (%vi-command-state state :cursor-pos position :clear-completion-p t)))

  (defun %vi-line-command-position (buffer position)
    (multiple-value-bind (start end) (%vi-line-range buffer position)
      (declare (ignore end))
      start))

  (defun %vi-counted-line-position (state line-number)
    (let* ((buffer (input-state-buffer state))
           (position (%vi-line-position buffer line-number)))
      (%vi-line-command-position buffer position)))

  (defun %vi-current-line-number (buffer position)
    (1+ (count #\Newline buffer :end (min position (length buffer)))))

  (defun %vi-find-target (state motion target-character count &optional skip-adjacent)
    "Where MOTION (f, F, t or T) lands, or NIL. fish searches the whole buffer,
across lines. SKIP-ADJACENT ignores the neighbouring character, as a repeated t
or T does."
    (let* ((buffer (input-state-buffer state))
           (forward-p (member motion '(#\f #\t)))
           (scan (input-state-cursor-pos state))
           (skip (if skip-adjacent 1 0))
           (remaining count))
      (flet ((advance ()
               (if (if forward-p
                       (< (%vi-next-position buffer scan) (length buffer))
                       (plusp scan))
                   (setf scan (if forward-p
                                  (%vi-next-position buffer scan)
                                  (%vi-previous-position buffer scan)))
                   nil)))
        (loop while (advance)
              do (cond ((plusp skip) (decf skip))
                       ((and (char= (char buffer scan) target-character)
                             (zerop (decf remaining)))
                        (return (case motion
                                  (#\t (%vi-previous-position buffer scan))
                                  (#\T (%vi-next-position buffer scan))
                                  (otherwise scan)))))))))

  (defun %vi-find-motion-type (motion reverse-p)
    (if reverse-p
        (case motion
          (#\f #\F) (#\F #\f) (#\t #\T) (#\T #\t))
        motion))

  (defun %vi-find-operator-edit (state motion target)
    (let* ((buffer (input-state-buffer state))
           (cursor (input-state-cursor-pos state))
           (forward-p (member motion (list #\f #\t)))
           ;; TARGET is already adjusted for t and T. Forward motions include
           ;; the target character; backward ones stop before the cursor.
           (start (if forward-p cursor target))
           (end (if forward-p (%vi-next-position buffer target) cursor))
           (operator (%vi-operator state))
           (end-mode (if (eq operator :c) :insert :vi-command)))
      (%make-vi-operator-edit start end
                              (case operator
                                (:case-toggle target)
                                (:y (%vi-yank-rest-position buffer end nil))
                                (otherwise start))
                              end-mode)))

  (defun %vi-clamp-to-last-character (buffer position)
    "Return POSITION, moved back onto the last character of BUFFER when it rests
past the end, as normal mode requires."
    (if (< position (length buffer))
        position
        (if (zerop (length buffer))
            0
            (%vi-previous-position buffer (length buffer)))))

  (defun %vi-yank-rest-position (buffer end immediate-p)
    "Where y rests after yanking up to END. fish stays on the last yanked
character when the motion is the key right after y, and goes just past the text
when a count, an ignored key, g or a find came in between."
    (%vi-clamp-to-last-character
     buffer
     (if immediate-p (%vi-previous-position buffer end) end)))

  (defun %vi-operator-key-immediate-p (state)
    "True when the key being read is the first one after the operator."
    (not (or (%vi-session-value state :op-count)
             (%vi-session-value state :op-broken))))

  (defun %vi-change-case (state kind start end cursor undo-cursor)
    "Change the case of [START, END) and rest on CURSOR in normal mode. fish
moves before it edits, so u returns to UNDO-CURSOR."
    (let* ((buffer (input-state-buffer state))
           (new-buffer (concatenate 'string
                                    (subseq buffer 0 start)
                                    (%vi-transform-case (subseq buffer start end)
                                                        kind)
                                    (subseq buffer end)))
           (changed
             (if (string= buffer new-buffer)
                 state
                 (%vi-session-with
                  state
                  :undo-stack (cons (%vi-snapshot
                                     (copy-input-state-with
                                      state :cursor-pos undo-cursor))
                                    (%vi-session-value state :undo-stack))
                  :undo-origin nil))))
      (values (%vi-command-state
               (copy-input-state-clearing-completion
                changed :buffer new-buffer :cursor-pos cursor)
               :cursor-pos cursor)
              :redraw)))

  (defun %vi-toggle-motion (state ch)
    "g~ toggles the text from the cursor to where the motion CH lands, both ends
included, and rests where CH lands. h leaves out the character under the cursor."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (count (%vi-count state))
           (big (and (member ch '(#\W #\E #\B)) t)))
      (flet ((toggle (from to cursor &optional (undo-cursor cursor))
               (%vi-change-case state :case-toggle
                                from (%vi-next-position buffer to)
                                cursor undo-cursor))
             (clamped (target)
               (%vi-clamp-to-last-character buffer target)))
        (ecase ch
          (#\h (let ((target (%vi-counted-previous-position buffer position count)))
                 (toggle target
                         (if (= target position)
                             position
                             (%vi-previous-position buffer position))
                         target)))
          (#\l (let ((target (clamped (%vi-counted-next-position
                                       buffer position (1- count)))))
                 (toggle position target target)))
          ;; fish runs w as: move, backward-word, forward-word-end, toggle,
          ;; backward-word, forward-word.
          ((#\w #\W)
           (let* ((target (clamped (%vi-counted-word-right-position
                                    buffer position count big)))
                  (word-end (%vi-word-end-position
                             buffer
                             (%vi-word-backward-position buffer target big)
                             big)))
             (toggle (min position word-end)
                     (max position word-end)
                     (clamped (%vi-word-forward-position
                               buffer
                               (%vi-word-backward-position buffer word-end big)
                               big))
                     word-end)))
          ((#\e #\E)
           (let ((target (%vi-counted-word-end-position buffer position count big)))
             (toggle position target target)))
          ((#\b #\B)
           (let ((target (%vi-counted-word-left-position buffer position count big)))
             (toggle target position target)))
          ((#\0 #\^)
           (let ((target (%vi-line-start buffer position)))
             (toggle target position target)))
          (#\$ (let* ((line-end (%vi-line-end buffer position))
                      (target (clamped line-end)))
                 (toggle (min position target) (max position target) target)))
          ((#\j #\k)
           (let ((target (or (%vi-counted-vertical-position
                              buffer position count (if (char= ch #\j) 1 -1))
                             position)))
             (toggle (min position target) (max position target) target)))))))

  (defun %vi-yank-text (buffer start end linewise-p)
    (let ((text (subseq buffer start end)))
      (if (and linewise-p
               (or (zerop (length text))
                   (not (char= (char text (1- (length text))) #\Newline))))
          (concatenate 'string text (string #\Newline))
          text)))

  (defun %vi-linewise-operator-range (state count)
    (let* ((buffer (input-state-buffer state))
           (start (%vi-line-start buffer (input-state-cursor-pos state)))
           (starts (%vi-line-starts buffer))
           (line-index (or (position start starts) 0))
           (end-index (+ line-index count))
           (end (if (< end-index (length starts))
                    (nth end-index starts)
                    (length buffer))))
      (values start end)))

  (defun %vi-commit-operator-range (state start end cursor operator linewise-p)
    (let* ((buffer (input-state-buffer state))
           (start (max 0 (min start (length buffer))))
           (end (max start (min end (length buffer))))
           (text (if (and linewise-p (eq operator :y)) (subseq buffer (if (and (= end (length buffer)) (> start 0)) (1- start) start) end) (%vi-yank-text buffer start end linewise-p)))
           (yank-type (if (and linewise-p (eq operator :c)) :linewise :characterwise))
           (whole-last-lines-p (and linewise-p (eq operator :d)
                                    (= end (length buffer)) (> start 0)))
           (cursor (if whole-last-lines-p
                       (1- start)
                       cursor))
           (start (if whole-last-lines-p (1- start) start))
           (end (if (and linewise-p (eq operator :c) (> end start)
                         (char= (char buffer (1- end)) #\Newline))
                    (1- end)
                    end))
           (text (if (eq operator :d) (subseq buffer start end) text)))
      (cond
        ((and (member operator '(:case-toggle :case-down :case-up))
              (eq (input-state-mode state) :vi-visual))
         (let ((cursor (if (> end start) (%vi-previous-position buffer end) start))
               (new-buffer (concatenate 'string (subseq buffer 0 start)
                                        (%vi-transform-case
                                         (subseq buffer start end) operator)
                                        (subseq buffer end))))
           (values (%vi-command-state
                    (copy-input-state-clearing-completion
                     state :buffer new-buffer :cursor-pos cursor)
                    :cursor-pos cursor)
                   :redraw)))
        ((eq operator :case-toggle)
         (%vi-change-case state operator start end cursor cursor))
        ((eq operator :y)
         (let ((new-state
                 (%vi-command-state
                  (copy-input-state-with
                   state
                   :kill-ring (if (zerop (length text))
                                  (input-state-kill-ring state)
                                  (cons text (input-state-kill-ring state)))
                   :proposal-kills (if (zerop (length text))
                                       (input-state-proposal-kills state)
                                       (proposal-kills-after-kill state text))
                   :vi-session (%vi-session-plist-with state
                                                 :yank-type yank-type))
                  :cursor-pos (if linewise-p (max start (1- end)) cursor)
                  :clear-completion-p t)))
           (values new-state
                   (cond ((zerop (length text)) :none)
                         ((or (eq (input-state-mode state) :vi-visual)
                              (eq (%vi-session-value state :register) :clipboard))
                          :copy)
                         (t :redraw)))))
        ((= start end)
         (if (eq operator :c)
             (values (%vi-insert-state state :cursor-pos cursor) :redraw)
             (values (%vi-command-state state) :none)))
        (t
         (let* ((new-buffer (concatenate 'string
                                         (subseq buffer 0 start)
                                         (subseq buffer end)))
                (new-state
                  (copy-input-state-clearing-completion
                   state
                   :buffer new-buffer
                   :cursor-pos (min cursor start)
                   :mode (if (eq operator :c) :insert :vi-command)
                   :vi-count nil
                   :vi-visual-anchor :clear
                   :kill-ring (cons text (input-state-kill-ring state))
                   :proposal-kills (proposal-kills-after-kill state text)
                   :vi-session (%vi-session-plist-with state
                                                 :operator nil
                                                 :pending nil
                                                 :register nil
                                                 :yank-type yank-type))))
           (values new-state :redraw))))))

  (defun vi-operator-edit-for-motion (state ch operator)
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (count (%vi-count state))
           (line-start (%vi-line-start buffer position))
           (line-end (%vi-line-end buffer position))
           (linewise-p (%vi-linewise-key-p ch operator)))
      (cond
        (linewise-p
         (multiple-value-bind (start end)
             (%vi-linewise-operator-range state count)
           (%make-vi-operator-edit start end start
                                   (if (eq operator :c) :insert :vi-command))))
        ((char= ch #\h)
         (let ((start (max line-start
                           (%vi-counted-previous-position buffer position count))))
           (%make-vi-operator-edit start position start
                                   (if (eq operator :c) :insert :vi-command))))
        ((char= ch #\l)
         (%make-vi-operator-edit
          position
          (min line-end (%vi-counted-next-position buffer position count))
          position (if (eq operator :c) :insert :vi-command)))
        ((char= ch #\w)
         (%make-vi-operator-edit
          position
          (if (eq operator :c) (if (and (< position line-end) (eq (%vi-class-at buffer position) :space)) (let ((next (%vi-word-forward-position buffer position))) (if (< next line-end) (%vi-change-word-end buffer next count) next)) (%vi-change-word-end buffer position count)) (%vi-operator-word-end buffer position count))
          (if (eq operator :y) (max position (1- (%vi-operator-word-end buffer position count))) position)
          (if (eq operator :c) :insert :vi-command)))

        ((char= ch #\b) (let ((start (%vi-counted-word-left-position buffer position count))) (%make-vi-operator-edit start (min line-end (%vi-next-position buffer position)) start (if (eq operator :c) :insert :vi-command))))
        ((member ch '(#\e #\E))
         (let ((last (%vi-counted-word-end-position buffer position count
                                                    (char= ch #\E))))
           (%make-vi-operator-edit position
                                   (%vi-next-position buffer last)
                                   ;; fish leaves y on the last yanked character.
                                   (if (eq operator :y) last position)
                                   (if (eq operator :c) :insert :vi-command))))
        ((char= ch #\W)
         (%make-vi-operator-edit
          position
          (if (eq operator :c)
              (%vi-change-word-end buffer position count t)
              (%vi-operator-word-end buffer position count t))
          (if (eq operator :y)
              (max position (1- (%vi-operator-word-end buffer position count t)))
              position)
          (if (eq operator :c) :insert :vi-command)))
        ((char= ch #\B)
         (let ((start (%vi-counted-word-left-position buffer position count t)))
           (%make-vi-operator-edit start
                                   (min line-end (%vi-next-position buffer position))
                                   start
                                   (if (eq operator :c) :insert :vi-command))))
        ((char= ch #\$)
         (%make-vi-operator-edit
          position line-end
          (if (eq operator :c)
              position
              ;; fish's y ends on the last character even from the line start.
              (if (> (if (eq operator :y) line-end position) line-start)
                  (%vi-previous-position buffer line-end)
                  line-start))
          (if (eq operator :c) :insert :vi-command)))
        ;; With no line that way, fish takes the character under the cursor.
        ((member ch (list #\j #\k))
         (let* ((target (or (%vi-counted-vertical-position
                             buffer position count (if (char= ch #\j) 1 -1))
                            position))
                (start (min position target)))
           (%make-vi-operator-edit start
                                   (%vi-next-position buffer (max position target))
                                   start
                                   (if (eq operator :c) :insert :vi-command))))
        ((member ch '(#\0 #\^))
         (%make-vi-operator-edit
          line-start position
          ;; fish's y steps one character back, not to the start it yanked from.
          (if (eq operator :y)
              (if (> position line-start)
                  (%vi-previous-position buffer position)
                  line-start)
              line-start)
          (if (eq operator :c) :insert :vi-command)))
        (t nil))))

  (defun %vi-start-operator (state operator)
    (copy-input-state-with
     state
     :mode (if (eq operator :c) :vi-c :vi-d)
     :vi-session (%vi-session-plist-with state
                                   :operator operator
                                   :op-count nil
                                   :op-broken nil
                                   :pending nil)))

  (defun %vi-apply-operator-edit (state edit operator linewise-p)
    (%vi-commit-operator-range state
                               (vi-operator-edit-start edit)
                               (vi-operator-edit-end edit)
                               (vi-operator-edit-cursor edit)
                               operator
                               linewise-p))

  (defun %vi-delete-current (state count &key clamp-p (kill-p t))
    "Delete up to COUNT characters under the cursor. With CLAMP-P the cursor ends
on the last character, as after x; D keeps it where it was, as fish does.
Without KILL-P the text does not enter the kill ring, as with fish's Delete."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (line-end (%vi-line-end buffer position))
           (end (if (and clamp-p (= position line-end) (< position (length buffer)))
                    (1+ position)
                    (min line-end
                         (%vi-counted-next-position buffer position count)))))
      (if (= position end)
          (values state :none)
          (let* ((rest (concatenate 'string (subseq buffer 0 position)
                                    (subseq buffer end)))
                 (cursor (if clamp-p
                             (%vi-clamp-to-last-character rest position)
                             position)))
            (if kill-p
                (multiple-value-bind (new-state output)
                    (%vi-kill-into state position end cursor :vi-command)
                  (values (%vi-session-with new-state :yank-type :characterwise)
                          output))
                (values (%vi-command-state
                         (copy-input-state-with
                          (copy-input-state-clearing-completion
                           state :buffer rest :cursor-pos cursor)
                          :vi-count nil)
                         :cursor-pos cursor)
                        :redraw))))))

  (defun %vi-delete-before (state count)
    "X: delete up to COUNT characters before the cursor, joining lines at a line
start, as fish does."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (start (%vi-counted-previous-position buffer position count)))
      (if (= start position)
          (values state :none)
          (%vi-commit-operator-range state start position start :d nil))))

  (defun %vi-replace-pending (state replacement)
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (line-end (%vi-line-end buffer position))
           (count 1)
           (end (min line-end
                     (%vi-counted-next-position buffer position count)))
           (replaced-count (loop with cursor = position
                                 while (< cursor end)
                                 count t
                                 do (setf cursor (%vi-next-position buffer cursor))))
           (new-buffer (if (zerop replaced-count)
                           buffer
                           (concatenate 'string
                                        (subseq buffer 0 position)
                                        (if (char= replacement #\Newline)
                                            (string replacement)
                                            (make-string replaced-count
                                                         :initial-element
                                                         replacement))
                                        (subseq buffer end))))
           (cursor (cond ((zerop replaced-count) position)
                         ((char= replacement #\Newline) position)
                         (t (%vi-previous-position
                             new-buffer (+ position replaced-count))))))
      ;; With nothing under the cursor, fish's r inserts the character.
      (when (>= position (length buffer))
        (setf new-buffer (concatenate 'string buffer (string replacement))))
      (values (%vi-command-state
               (copy-input-state-clearing-completion state
                                                     :buffer new-buffer
                                                     :cursor-pos cursor)
               :cursor-pos cursor)
              (if (eq new-buffer buffer) :none :redraw))))

  (defun %vi-yank-pop (state)
  (let ((end (input-state-last-yank-end state)))
    (if (and end (or (= end (input-state-cursor-pos state))
                 (= end (%vi-next-position (input-state-buffer state)
                                            (input-state-cursor-pos state)))))
        (multiple-value-bind (updated output)
            (cycle-last-yank (copy-input-state-with state :cursor-pos end))
          (if (eq output :none)
              (values state :none)
              (values (copy-input-state-with updated
                        :cursor-pos (min (input-state-cursor-pos updated)
                             (%vi-last-column updated)))
                      :redraw)))
        (values state :none))))

  (defun %vi-put-text (state text after-p)
    "Put TEXT, read from the system clipboard, as characterwise text without
touching the kill ring or the unnamed register's yank type."
    (let ((ring (input-state-kill-ring state))
          (yank-type (%vi-session-value state :yank-type)))
      (multiple-value-bind (new-state output)
          (%vi-put (copy-input-state-with
                    (%vi-session-with state :yank-type :characterwise
                                            :register nil)
                    :kill-ring (cons text ring))
                   after-p)
        (values (%vi-session-with
                 (copy-input-state-with new-state :kill-ring ring)
                 :yank-type yank-type)
                output))))

  (defun %vi-put (state after-p)
    (when (eq (%vi-session-value state :register) :clipboard)
      (return-from %vi-put
        (values (%vi-session-with state :pending nil :register nil)
                (if after-p :clipboard-put-after :clipboard-put-before))))
    (let* ((ring (input-state-kill-ring state))
           (text (first ring)))
      (unless (and (stringp text) (plusp (length text))) (return-from %vi-put (values (%vi-command-state state :cursor-pos (if after-p (%vi-next-position (input-state-buffer state) (input-state-cursor-pos state)) (input-state-cursor-pos state))) :redraw)))
      (let* ((buffer (input-state-buffer state))
             (position (input-state-cursor-pos state))
             (linewise-p (eq (%vi-session-value state :yank-type)
                             :linewise))
             (count 1)
             (payload (apply #'concatenate
                             'string
                             (loop repeat count collect text)))
             (insert-position
               (if linewise-p
                   (if after-p
                       (let ((line-end (%vi-line-end buffer position)))
                         (if (< line-end (length buffer))
                             (1+ line-end)
                             line-end))
                       (%vi-line-start buffer position))
                   (if after-p (%vi-next-position buffer position) position)))
             (payload (if (and linewise-p after-p
                               (= insert-position (length buffer))
                               (plusp (length buffer))
                               (not (char= (char buffer (1- (length buffer)))
                                           #\Newline)))
                          (concatenate 'string (string #\Newline)
                                       (string-right-trim '(#\Newline) payload))
                          payload))
             (insertion (buffer-insertion-at-cursor buffer
                                                    insert-position
                                                    payload)))
        (if (null insertion)
            (values (%vi-command-state state) :none)
            (let* ((new-buffer (buffer-insertion-result insertion buffer))
                   (inserted-end (buffer-insertion-cursor-pos insertion))
                   (cursor (if linewise-p
                               (if (and after-p
                                        (= insert-position (length buffer))
                                        (plusp (length buffer))
                                        (not (char= (char buffer
                                                         (1- (length buffer)))
                                                    #\Newline)))
                                   (1+ insert-position)
                                   insert-position)
                               (%vi-previous-position new-buffer inserted-end))))
              (values (%vi-command-state
                       (copy-input-state-clearing-completion
                        state
                        :buffer new-buffer
                        :cursor-pos cursor
                        :last-yank-start insert-position
                        :last-yank-end inserted-end
                        :last-yank-index 0
                        :proposal-origin (or (input-state-proposal-origin state)
                                             (kill-ring-text-proposal-p
                                              state text)))
                       :cursor-pos cursor)
                      :redraw))))))

  (defun %vi-undo (state)
    (let* ((session (input-state-vi-session state))
           (undo-stack (getf session :undo-stack)))
      (if (null undo-stack)
          (values (%vi-command-state state) :none)
          (let* ((snapshot (first undo-stack))
                 (new-session (%vi-session-plist-with
                  state
                  :undo-stack (rest undo-stack)))
                 (restored (%vi-restore-snapshot state snapshot))
                 (restored (copy-input-state-with
                            restored
                            :cursor-pos (%vi-clamp-to-last-character
                                         (input-state-buffer restored)
                                         (input-state-cursor-pos restored)))))
            (values (copy-input-state-with restored
                                           :vi-session new-session
                                           :mode :vi-command
                                           :vi-count nil
                                           :vi-visual-anchor :clear)
                    :redraw)))))

  (defun %vi-replay-change (state events)
    "STATE after EVENTS, or NIL when the recorded change no longer applies.
A replay ends at its first return to normal mode, because the rest of EVENTS
would run as commands. That happens when a target is missing, which leaves the
line as it was, or when Escape closed a completion list that a replay never
opens, which leaves the typed text. A replay still waiting for keys after EVENTS
would type the next repeat into the line.
A recorded leading count replaces the pending one. The result has no pending count
even when the change did nothing, so digits never join across replays."
    (when (digit-char-p (nshell.domain.input:key-event-char (first events)))
      (setf state (copy-input-state-with state :vi-count nil)))
    (loop with buffer = (input-state-buffer state)
          for (event . rest) on events
          do (setf state (nth-value 0 (reduce-input-state state event)))
          when (and rest (%vi-idle-p state) (null (input-state-vi-count state)))
            do (return (and (string/= buffer (input-state-buffer state)) state))
          finally (return (and (%vi-idle-p state)
                               (copy-input-state-with state :vi-count nil)))))

  (defun %vi-same-line-and-kills-p (state other)
    (and (= (input-state-cursor-pos state) (input-state-cursor-pos other))
         (string= (input-state-buffer state) (input-state-buffer other))
         (eq (input-state-kill-ring state) (input-state-kill-ring other))))

  (defun %vi-merge-replay-undo-steps (state origin)
    "STATE with the undo steps replayed since ORIGIN merged into one. Each step
holds a whole line, so keeping them all would take memory for every repeat."
    (let ((steps (input-state-undo-stack origin)))
      (copy-input-state-with
       state
       :undo-stack (if (> (length (input-state-undo-stack state)) (length steps))
                       (cons (input-edit-snapshot origin) steps)
                       (input-state-undo-stack state))
       :vi-session (%vi-session-plist-with
                    state
                    :undo-stack (%vi-session-value origin :undo-stack)))))

  (defun %vi-repeat-change (state count)
    "Replay the last change COUNT times, at most +VI-REPEAT-CHANGE-LIMIT+. Stop
after a replay that changes nothing, and at the first replay that does not
apply, dropping what that replay did."
    (let* ((events (%vi-session-value state :last-change))
           (replayed (when events
                       (let ((*vi-replaying-change-p* t)
                             (current nil))
                         (dotimes (_ (min count +vi-repeat-change-limit+) current)
                           (let* ((previous (or current state))
                                  (next (%vi-replay-change previous events)))
                             (unless next
                               (return current))
                             (setf current (%vi-merge-replay-undo-steps next state))
                             (when (%vi-same-line-and-kills-p previous next)
                               (return current))))))))
      (if (null replayed)
          (values (%vi-command-state state) :none)
          (values (copy-input-state-with
                   replayed
                   :mode :vi-command
                   :vi-count nil
                   :vi-visual-anchor :clear
                   :vi-session (%vi-session-plist-with
                                replayed
                                :undo-stack (cons (%vi-snapshot state)
                                                  (%vi-session-value state :undo-stack))
                                :pending nil
                                :operator nil
                                :recording-change nil
                                :change-origin nil))
                  :redraw))))

  (defun %vi-common-motion (state ch count)
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (line-start (%vi-line-start buffer position))
           (line-end (%vi-line-end buffer position))
           (target
             (case ch
               (#\h (%vi-counted-previous-position buffer position count))
               (#\l (%vi-counted-next-position buffer position count))
               (#\0 line-start)
               ((#\^ #\_) line-start)
               (#\$ (if (< line-end (length buffer)) line-end (if (> line-end line-start) (%vi-previous-position buffer line-end) line-start)))
               (#\w (%vi-grapheme-floor
                     buffer (%vi-counted-word-right-position
                             buffer position count)))
               (#\b (%vi-grapheme-floor
                     buffer (%vi-counted-word-left-position
                             buffer position count)))
               (#\e (%vi-counted-word-end-position buffer position count))
               (#\W (%vi-grapheme-floor
                     buffer (%vi-counted-word-right-position
                             buffer position count t)))
               (#\B (%vi-grapheme-floor
                     buffer (%vi-counted-word-left-position
                             buffer position count t)))
               (#\E (%vi-counted-word-end-position buffer position count t))
               (#\% (%vi-matching-bracket-position buffer position)))))
      (if target
          (values (%vi-command-state state :cursor-pos
                                     (max 0 (min (%vi-last-column state)
                                                 target)))
                  :redraw
                  t)
          (values state :none nil))))

  (defun %vi-begin-find (state ch)
    (%vi-set-pending state :find :motion ch))

  (defun %vi-operator-mode-p (state)
    (member (input-state-mode state) '(:vi-d :vi-c) :test #'eq))

  (defun %vi-pending-find (state target-character)
    "Find TARGET-CHARACTER, then run the arrows typed while it was awaited, as
fish does."
    (let ((arrows (%vi-pending-value state :arrows)))
      (multiple-value-bind (next output) (%vi-finish-find state target-character)
        (dolist (arrow arrows (values next output))
          (multiple-value-bind (moved moved-output)
              (reduce-vi-input-state next arrow)
            (setf next moved)
            (unless (eq moved-output :none)
              (setf output moved-output)))))))

  (defun %vi-insert-queued-pastes (state)
    "fish keeps a paste that a find was holding even when the find is abandoned.
The caller still has to cancel the find."
    (if (eq (%vi-pending-kind state) :find)
        (dolist (key (%vi-pending-value state :arrows) state)
          (when (eq (nshell.domain.input:key-event-type key) :paste)
            (setf state (values (insert-paste-at-cursor state key)))))
        state))

  (defun %vi-arrow-during-find (state arrow)
    "An operator waiting for its target is cancelled by any arrow. Otherwise
ARROW is kept until the target arrives."
    (if (%vi-operator-mode-p state)
        (values (%vi-command-state (%vi-insert-queued-pastes state)) :redraw)
        (%vi-queue-during-find state arrow)))

  (defun %vi-queue-during-find (state key-event)
    (values (%vi-set-pending
             state :find
             :motion (%vi-pending-value state :motion)
             :arrows (append (%vi-pending-value state :arrows)
                             (list key-event)))
            :none))

  (defun %vi-farthest-find-target (state motion target-character count
                                   &optional skip-adjacent)
    "The COUNTth match, or the last one there is. The second value is true when
there were COUNT of them."
    (let ((farthest nil))
      (loop for n from 1 to count
            for target = (%vi-find-target state motion target-character n
                                          skip-adjacent)
            unless target
              do (return-from %vi-farthest-find-target (values farthest nil))
            do (setf farthest target))
      (values farthest t)))

  (defun %vi-finish-find (state target-character)
    (multiple-value-bind (target complete-p)
        (%vi-farthest-find-target state
                                  (%vi-pending-value state :motion)
                                  target-character
                                  ;; A typed t or T ignores the count in fish.
                                  (if (and (%vi-operator-mode-p state)
                                           (member (%vi-pending-value state :motion)
                                                   '(#\f #\F)))
                                      (%vi-count state)
                                      1))
     (let* ((motion (%vi-pending-value state :motion))
            (remembered (%vi-session-with state
                                          :last-find (list motion target-character))))
      (cond
        ((eq (input-state-mode state) :vi-visual)
         (values (copy-input-state-with
                  (%vi-session-with remembered :pending nil)
                  :vi-count nil
                  :cursor-pos (or target (input-state-cursor-pos state)))
                 :redraw))
        ((null target)
         (values (%vi-command-state remembered) :none))
        ;; fish only moves when f falls short of its count; F, t and T still edit.
        ((and (%vi-operator-mode-p state) (not complete-p) (eql motion #\f))
         (values (%vi-command-state remembered :cursor-pos target) :redraw))
        ((%vi-operator-mode-p state)
         (let* ((operator (%vi-operator state))
                (edit (%vi-find-operator-edit remembered motion target))
                (linewise-p nil))
           (%vi-apply-operator-edit remembered edit operator linewise-p)))
        (t
         (values (%vi-command-state remembered :cursor-pos target)
                 :redraw))))))

  (defun %vi-repeat-find-operator (state target)
    "d; c; y; and their , forms take everything between the cursor and TARGET,
both ends included. fish moves before it edits, so u returns to TARGET."
    (let* ((buffer (input-state-buffer state))
           (cursor (input-state-cursor-pos state))
           (operator (%vi-operator state))
           (start (min cursor target))
           (end (%vi-next-position buffer (max cursor target))))
      (multiple-value-bind (edited output)
          (%vi-commit-operator-range
           state start end
           (case operator
             (:y (%vi-yank-rest-position buffer end
                                         (%vi-operator-key-immediate-p state)))
             (:case-toggle target)
             (otherwise start))
           operator nil)
        (values (if (and (eq operator :d)
                         (string/= buffer (input-state-buffer edited)))
                    (%vi-session-with
                     edited
                     :undo-stack (cons (%vi-snapshot
                                        (copy-input-state-with state :cursor-pos target))
                                       (%vi-session-value state :undo-stack))
                     :undo-origin nil)
                    edited)
                output))))

  (defun %vi-repeat-find (state reverse-p)
    "; and , repeat the last f, F, t or T once, or an operator's count of times;
fish ignores the count of a plain ; or ,. An operator with nowhere to go takes
the character under the cursor."
    (let* ((last-find (%vi-session-value state :last-find))
           (motion (and last-find (%vi-find-motion-type (first last-find) reverse-p)))
           (target (and motion
                        (values (%vi-farthest-find-target
                                 state motion (second last-find)
                                 (if (%vi-operator-mode-p state) (%vi-count state) 1)
                                 (member motion '(#\t #\T)))))))
      (cond
        ((%vi-operator-mode-p state)
         (%vi-repeat-find-operator state (or target (input-state-cursor-pos state))))
        ((null target) (values (%vi-command-state state) :none))
        (t (values (%vi-command-state state :cursor-pos target) :redraw)))))

  (defun %vi-pending-text-object (state object-character)
    (multiple-value-bind (start end)
        (%vi-text-object-range state
                               object-character
                               (%vi-pending-value state :around))
      (cond
        ;; fish reads the key after an arrow as a delimiter, never as a word.
        ((and (%vi-pending-value state :after-arrow)
              (alphanumericp object-character))
         (if (eq (%vi-operator state) :c)
             (values (%vi-insert-state state) :redraw)
             (values (%vi-command-state state) :none)))
        ((and (eq (%vi-operator state) :y)
              (eql object-character #\b)
              (not (%vi-pending-value state :around)))
         (%vi-yank-inside-bracket state))
        ((and start end)
         (%vi-apply-operator-edit
          state
          (%make-vi-operator-edit
           start end start
           (if (eq (%vi-operator state) :c) :insert :vi-command))
          (%vi-operator state)
          nil))
        ((and (eq (%vi-operator state) :c) (find object-character "()"))
         (%vi-change-after-parenthesis state object-character))
        ;; Every fish c binding enters insert mode, object or not.
        ((eq (%vi-operator state) :c)
         (values (%vi-insert-state state) :redraw))
        (t (values (%vi-command-state state) :none)))))

  (defun %vi-change-after-parenthesis (state parenthesis)
    "With no second PARENTHESIS to stop at, fish deletes nothing and inserts after
the previous one (at it for a), or at the cursor when there is none."
    (let* ((buffer (input-state-buffer state))
           (cursor (input-state-cursor-pos state))
           (found (position-if (lambda (character) (char= character parenthesis))
                               buffer
                               :start (%vi-line-start buffer cursor)
                               :end (min (length buffer) (1+ cursor))
                               :from-end t)))
      (values (%vi-insert-state
               state
               :cursor-pos (cond ((null found) cursor)
                                 ((%vi-pending-value state :around) found)
                                 (t (1+ found))))
              :redraw)))

  (defun %vi-yank-inside-bracket (state)
    "y i b takes the innermost bracket pair around the cursor, or else the next
one on the line, and leaves the cursor on its closing bracket, as fish does."
    (let* ((buffer (input-state-buffer state))
           (cursor (input-state-cursor-pos state))
           (best nil)
           (best-rank nil))
      (multiple-value-bind (line-start line-end) (%vi-line-range buffer cursor)
        (loop for start from line-start below line-end
              for close = (and (find (char buffer start) "([{")
                               (%vi-matching-bracket-position buffer start))
              when (and close (<= cursor close))
                do (let ((rank (if (<= start cursor)
                                   (- close start)
                                   (+ (length buffer) start))))
                     (when (or (null best-rank) (< rank best-rank))
                       (setf best (cons start close)
                             best-rank rank)))))
      (if best
          (%vi-commit-operator-range state (1+ (car best)) (cdr best)
                                     (cdr best) :y nil)
          (values (%vi-command-state state) :none))))

  (defun %vi-yank-down (state)
    "fish runs y j as select, move down, kill, yank. When the kill reaches the end
of the buffer its cursor steps back, so the text returns one character early."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (target (or (%vi-counted-vertical-position
                        buffer position (%vi-count state) 1)
                       position))
           (end (%vi-next-position buffer target))
           (text (subseq buffer position end)))
      (if (zerop (length text))
          (values (%vi-command-state state) :none)
          (let* ((start (if (= end (length buffer))
                            (%vi-previous-position buffer position)
                            position))
                 (new-buffer (concatenate 'string
                                          (subseq buffer 0 start)
                                          text
                                          (subseq buffer start position)
                                          (subseq buffer end)))
                 (cursor (%vi-yank-rest-position
                          new-buffer (+ start (length text))
                          (%vi-operator-key-immediate-p state))))
            (values (%vi-command-state
                     (copy-input-state-clearing-completion
                      state
                      :buffer new-buffer
                      :cursor-pos cursor
                      :kill-ring (cons text (input-state-kill-ring state))
                      :proposal-kills (proposal-kills-after-kill state text)
                      :vi-session (%vi-session-plist-with
                                   state :yank-type :characterwise))
                     :cursor-pos cursor)
                    (if (eq (%vi-session-value state :register) :clipboard)
                        :copy
                        :redraw))))))

  (defun %vi-change-word-case (state kind)
    "gu and gU act at once: change the case up to the next word and move there."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (end (%vi-grapheme-floor
                 buffer (%vi-counted-word-right-position buffer position 1)))
           (cursor (%vi-clamp-to-last-character buffer end)))
      (%vi-change-case state kind position end cursor cursor)))

  (defun %vi-visual-g-command (state ch)
    "The key after g in visual mode. As in fish, e, E, ^ and $ move once whatever
the count and keep the selection. Any other key loses the g and the count and
then acts as if typed alone, except 1 to 9, which are lost with them."
    (let ((state (copy-input-state-with (%vi-session-with state :pending nil)
                                        :vi-count nil)))
      (case ch
        ((#\e #\E)
         (values (copy-input-state-with
                  state
                  :cursor-pos (%vi-word-end-backward-position
                               (input-state-buffer state)
                               (input-state-cursor-pos state)
                               (char= ch #\E)))
                 :redraw))
        ((#\^ #\$) (%vi-reduce-visual state ch))
        ((#\1 #\2 #\3 #\4 #\5 #\6 #\7 #\8 #\9) (values state :redraw))
        (otherwise
         (reduce-vi-input-state
          state (nshell.domain.input:make-key-event :char ch))))))

  (defun %vi-unbound-g-key (state ch)
    "fish drops a g that begins no binding and reads CH on its own, keeping the
count. A waiting operator takes CH as after an ignored key, so a second g waits
for a third key again."
    (let ((ready (%vi-session-with state :pending nil)))
      (cond
        ((%vi-operator-mode-p state)
         ;; CH multiplies the counts again, so give back the one from before g.
         (reduce-vi-input-state
          (copy-input-state-with (%vi-session-with ready :op-broken t)
                                 :vi-count (%vi-pending-value state :count))
          (nshell.domain.input:make-key-event :char ch)))
        (t (reduce-vi-input-state
            ready (nshell.domain.input:make-key-event :char ch))))))

  (defun %vi-pending-command (state ch)
    (case (%vi-pending-kind state)
      (:g
       (when (and (%vi-operator-mode-p state)
                  (eq (%vi-operator state) :case-toggle)
                  (char= ch #\~))
         (return-from %vi-pending-command
           (values (%vi-command-state state) :none)))
       ;; While an operator waits, fish binds only g e and g E.
       (when (and (%vi-operator-mode-p state)
                  (not (member ch '(#\e #\E))))
         (return-from %vi-pending-command (%vi-unbound-g-key state ch)))
       (when (and (member ch '(#\u #\U))
                  (eq (input-state-mode state) :vi-command))
         (return-from %vi-pending-command
           (%vi-change-word-case (%vi-session-with state :pending nil)
                                 (if (char= ch #\u) :case-down :case-up))))
       (when (eq (input-state-mode state) :vi-visual)
         (return-from %vi-pending-command
           (if (member ch '(#\~ #\u #\U))
               (multiple-value-bind (start end) (%vi-visual-range state)
                 (%vi-commit-operator-range
                  (%vi-session-with state :pending nil)
                  start end start
                  (ecase ch (#\~ :case-toggle) (#\u :case-down) (#\U :case-up))
                  nil))
               (%vi-visual-g-command state ch))))
       (when (char= ch #\~)
         (return-from %vi-pending-command
           (values (%vi-start-operator state :case-toggle) :redraw)))
       (when (member ch '(#\^ #\$))
         (return-from %vi-pending-command
           (%vi-common-motion (%vi-session-with state :pending nil)
                              ch (%vi-count state))))
       (when (member ch '(#\p #\P))
         (return-from %vi-pending-command
           (if (char= ch #\p)
               (%vi-yank-pop (%vi-session-with state :pending nil))
               (values (%vi-command-state state) :none))))
       (if (member ch '(#\e #\E))
           (let ((target (%vi-counted-word-end-backward-position
                          (input-state-buffer state)
                          (input-state-cursor-pos state)
                          (%vi-count state)
                          (char= ch #\E))))
             (if (%vi-operator-mode-p state)
                 (let ((operator (%vi-operator state)))
                   (multiple-value-bind (new-state output)
                       (%vi-apply-operator-edit
                        state
                        (%make-vi-operator-edit
                         target
                         (%vi-next-position (input-state-buffer state)
                                            (input-state-cursor-pos state))
                         (if (eq operator :y)
                             (%vi-yank-rest-position
                              (input-state-buffer state)
                              (%vi-next-position (input-state-buffer state)
                                                 (input-state-cursor-pos state))
                              nil)
                             target)
                         (if (eq operator :c) :insert :vi-command))
                        operator
                        nil)
                     ;; Deleting to the end leaves fish on the last character.
                     (values (if (member operator '(:d :c))
                                 (copy-input-state-with
                                  new-state
                                  :cursor-pos (%vi-clamp-to-last-character
                                               (input-state-buffer new-state)
                                               (input-state-cursor-pos new-state)))
                                 new-state)
                             output)))
                 (values (%vi-command-state state :cursor-pos target) :redraw)))
       (if (char= ch #\g)
           (values (%vi-command-state
                    state
                    :cursor-pos (%vi-counted-line-position state (%vi-count state)))
                   :redraw)
           (%vi-unbound-g-key state ch))))
      (:register
       (values (if (member ch '(#\* #\+))
                   (%vi-session-with state :pending nil :register :clipboard)
                   (%vi-session-with state :pending nil :register nil))
               :redraw))
      (:find (%vi-pending-find state ch))
      (:replace (%vi-replace-pending state ch))
      (:text-object (%vi-pending-text-object state ch))
      (otherwise (values (%vi-command-state state) :redraw))))

  (defun %vi-accumulate-operator-count (state digit)
    (%vi-session-with state
                      :op-count (+ (* 10 (or (%vi-session-value state :op-count) 0))
                                   (digit-char-p digit))))

  (defun %vi-inclusive-line-start-edit (state operator)
    "d0 and d^ with a count after the operator take the cursor character too."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (start (%vi-line-start buffer position))
           (end (%vi-next-position buffer position)))
      (%vi-apply-operator-edit
       state
       (%make-vi-operator-edit start end
                               (if (eq operator :y)
                                   (%vi-yank-rest-position buffer end nil)
                                   start)
                               (if (eq operator :c) :insert :vi-command))
       operator nil)))

  (defun %vi-counted-line-end-edit (state operator op-count)
    "d$ with a count after the operator: two or more also take the newline, and d
leaves the cursor on a character."
    (let* ((buffer (input-state-buffer state))
           (edit (vi-operator-edit-for-motion state #\$ operator))
           (end (if (> op-count 1)
                    (min (length buffer)
                         (1+ (%vi-line-end buffer (input-state-cursor-pos state))))
                    (vi-operator-edit-end edit))))
      (multiple-value-bind (edited output)
          (%vi-apply-operator-edit
           state
           (%make-vi-operator-edit (vi-operator-edit-start edit)
                                   end
                                   (if (eq operator :y)
                                       (%vi-yank-rest-position buffer end nil)
                                       (vi-operator-edit-cursor edit))
                                   (if (eq operator :c) :insert :vi-command))
           operator nil)
        (values (if (eq operator :d)
                    (copy-input-state-with
                     edited
                     :cursor-pos (%vi-clamp-to-last-character
                                  (input-state-buffer edited)
                                  (input-state-cursor-pos edited)))
                    edited)
                output))))

  (defun %vi-linewise-key-p (ch operator)
    "fish binds d, c, y and ~ to the linewise motion, whichever operator waits."
    (if (member operator '(:d :c :y))
        (and (find ch "dcy~") t)
        (char= ch (%vi-operator-self-char operator))))

  (defun %vi-operator-key-p (state ch)
    "True for the characters that still mean something while an operator waits.
i and a belong to fish's two- and three-key bindings that begin with the
operator itself, so they count only before any other key, a count included."
    (or (find ch "hlkjbBwWeE0^$;,dcy~fFtTg")
        (char= ch (%vi-operator-self-char (%vi-operator state)))
        (and (find ch "ia")
             (member (%vi-operator state) '(:d :c :y))
             (%vi-operator-key-immediate-p state))))

  (defun %vi-ignore-operator-key (state)
    "Keep the operator waiting, as fish does for a key it does not bind there."
    (values (%vi-session-with state :op-broken t) :none))

  (defun %vi-reduce-operator (state ch)
    (unless (%vi-operator-key-p state ch)
      (return-from %vi-reduce-operator (%vi-ignore-operator-key state)))
    (let* ((operator (%vi-operator state))
           (op-count (or (%vi-session-value state :op-count)
                         (and (%vi-session-value state :op-broken) 1)))
           (self-p (%vi-linewise-key-p ch operator))
           (count-before (input-state-vi-count state)))
      ;; The counts before and after the operator multiply; fish takes one line
      ;; for cc and yy whatever the count after the operator.
      (when op-count
        (setf state (copy-input-state-with
                     state
                     :vi-count (if (and self-p (member operator '(:c :y)))
                                   nil
                                   (* (%vi-count state) op-count)))))
      (cond
        ((member ch '(#\f #\F #\t #\T))
         (values (%vi-begin-find state ch) :redraw))
        ((char= ch #\g)
         (values (%vi-set-pending state :g :count count-before) :redraw))
        ((char= ch #\i)
         (values (%vi-set-pending state :text-object :around nil) :redraw))
        ((char= ch #\a)
         (values (%vi-set-pending state :text-object :around t) :redraw))
        ((member ch '(#\; #\,))
         (%vi-repeat-find state (char= ch #\,)))
        ;; fish has no linewise swap-case.
        ((and (eq operator :case-toggle) (find ch "dcy~"))
         (values (%vi-command-state state) :none))
        ((eq operator :case-toggle)
         (%vi-toggle-motion state ch))
        ((and (eq operator :y) (char= ch #\j))
         (%vi-yank-down state))
        ((and op-count (member ch '(#\0 #\^)))
         (%vi-inclusive-line-start-edit state operator))
        ((and op-count (char= ch #\$))
         (%vi-counted-line-end-edit state operator op-count))
        (t
         (let ((edit (vi-operator-edit-for-motion state ch operator)))
           (when (and edit
                      (eq operator :y)
                      (not self-p)
                      (not (member ch '(#\w #\W)))
                      (< (vi-operator-edit-start edit) (vi-operator-edit-end edit)))
             (setf edit (%make-vi-operator-edit
                         (vi-operator-edit-start edit)
                         (vi-operator-edit-end edit)
                         (%vi-yank-rest-position (input-state-buffer state)
                                                 (vi-operator-edit-end edit)
                                                 (null op-count))
                         (vi-operator-edit-end-mode edit))))
           (if edit
               (multiple-value-bind (new-state output)
                   (%vi-apply-operator-edit
                    state edit operator self-p)
                 ;; fish clamps the cursor after dl, dh, db, de, dj and dk, but not
                 ;; after the other deletes (dw, d$), which may leave it past the end.
                 (if (and (eq operator :d)
                          (member ch '(#\h #\l #\b #\B #\e #\E #\j #\k)))
                     (values (copy-input-state-with
                              new-state
                              :cursor-pos (%vi-clamp-to-last-character
                                           (input-state-buffer new-state)
                                           (input-state-cursor-pos new-state)))
                             output)
                     (values new-state output)))
               (values (%vi-command-state state) :redraw)))))))

  (defun %vi-walk-history (state ch count)
    "j and k past the line: ask the REPL for COUNT history steps."
    (%vi-values-clearing-count
     (%vi-session-with state :history-steps count)
     (if (char= ch #\j) :history-next :history-prev)))

  (defun %vi-reduce-normal (state ch)
    (let* ((position (input-state-cursor-pos state))
           (length (%vi-buffer-length state))
           (count (%vi-count state)))
      (cond
        ((and (digit-char-p ch)
              (or (not (char= ch #\0))
                  (input-state-vi-count state)))
         (values (%vi-accumulate-count state ch) :redraw))
        ((member ch (list #\h #\l #\0 #\^ #\_ #\$ #\w #\b #\e #\W #\B #\E #\%))
         (multiple-value-bind (new-state output handled-p)
             (%vi-common-motion state ch count)
           (declare (ignore handled-p))
           (values new-state output)))
        ((member ch (list #\f #\F #\t #\T))
         (values (%vi-begin-find state ch) :redraw))
        ((char= ch #\;) (%vi-repeat-find state nil))
        ((char= ch #\,) (%vi-repeat-find state t))
        ((char= ch #\g)
         (values (%vi-set-pending state :g) :redraw))
        ((char= ch #\G)
         (values (%vi-command-state state :cursor-pos (%vi-last-column state))
                 :redraw))
        ((char= ch #\u) (%vi-undo state))
        ((char= ch #\.) (%vi-repeat-change state count))
        ((char= ch #\r)
         (values (%vi-set-pending state :replace) :redraw))
        ((char= ch #\R)
         (values (%vi-state-with-mode
                  (%vi-session-with state
                                    :replace-origin (input-state-buffer state)
                                    :replace-start position
                                    :replace-run nil)
                  :vi-replace :anchor :clear :clear-completion-p t)
                 :redraw))
        ((char= ch #\v) (values (%vi-enter-visual state) :redraw))
        ((char= ch #\i) (values (%vi-enter-insert state) :redraw))
        ((char= ch #\a)
         (values (%vi-enter-insert state
                                   (min length (%vi-next-position
                                                (input-state-buffer state)
                                                position)))
                 :redraw))
        ((char= ch #\I)
         (values (%vi-enter-insert
                  state
                  (%vi-line-start (input-state-buffer state) position))
                 :redraw))
        ((char= ch #\A)
         ;; Past the last character, as after a kill, fish's A takes the
         ;; suggestion.
         (if (and (input-state-suggestion state)
                  (plusp length)
                  (>= position length))
             (let ((accepted (append-suggestion-to-input-state
                              state (input-state-suggestion state))))
               (values (%vi-enter-insert
                        accepted (length (input-state-buffer accepted)))
                       :suggest-update))
             (values (%vi-enter-insert
                      state
                      (%vi-line-end (input-state-buffer state) position))
                     :redraw)))
        ((char= ch #\x) (%vi-delete-current state count :clamp-p t))
        ((char= ch #\X) (%vi-delete-before state count))
        ((char= ch #\D)
         (let* ((buffer (input-state-buffer state))
                (line-end (%vi-line-end buffer position))
                (range-length (- line-end position)))
           (%vi-delete-current state (max 1 range-length))))
        ((char= ch #\C)
         (%vi-commit-operator-range
          state position
          (%vi-line-end (input-state-buffer state) position)
          position :c nil))
        ((char= ch #\s)
         ;; fish's s and ~ ignore the count.
         (let* ((buffer (input-state-buffer state))
                (end (min (%vi-line-end buffer position)
                          (%vi-next-position buffer position))))
           (%vi-commit-operator-range state position end position :c nil)))
        ((char= ch #\d) (values (%vi-start-operator state :d) :redraw))
        ((char= ch #\c) (values (%vi-start-operator state :c) :redraw))
        ((char= ch #\") (values (%vi-set-pending state :register) :redraw))
        ((char= ch #\[) (values (%vi-session-with state :pending nil :token-empty-p (zerop length)) :history-token-older))
        ((char= ch #\]) (values (%vi-session-with state :pending nil) :history-token-newer))
        ((char= ch #\y) (values (%vi-start-operator state :y) :redraw))
        ((char= ch #\p) (%vi-put state t))
        ((char= ch #\P) (%vi-put state nil))
        ((and (member ch '(#\j #\k)) (%vi-session-value state :recalled))
         (%vi-walk-history state ch count))
        ((member ch '(#\j #\k))
         (let ((target (%vi-counted-vertical-position
                        (input-state-buffer state) position count
                        (if (char= ch #\j) 1 -1) t)))
           (if target
               (%vi-move-to-and-clear-count state target)
               (%vi-walk-history state ch count))))
        ((char= ch #\Y)
         (multiple-value-bind (start end) (%vi-linewise-operator-range state count)
           (%vi-commit-operator-range state start end position :y t)))
        ((char= ch #\S)
         (let* ((buffer (input-state-buffer state))
                (start (%vi-line-start buffer position))
                (end (%vi-line-end buffer position)))
           (loop repeat (1- count)
                 while (< end (length buffer))
                 do (setf end (%vi-line-end buffer (1+ end))))
           (%vi-commit-operator-range state start end start :c nil)))
        ((member ch '(#\o #\O))
         (let* ((buffer (input-state-buffer state))
                (index (if (char= ch #\o)
                           (%vi-line-end buffer position)
                           (%vi-line-start buffer position)))
                (cursor (if (char= ch #\o) (1+ index) index)))
           (values (%vi-insert-state
                    (copy-input-state-clearing-completion
                     state
                     :buffer (concatenate 'string (subseq buffer 0 index)
                                          (string #\Newline) (subseq buffer index))
                     :cursor-pos cursor)
                    :cursor-pos cursor)
                   :redraw)))
        ((char= ch #\#) (%vi-toggle-comment state))
        ((char= ch #\/)
         (%start-history-search
          (%vi-session-with state :search-in-normal-p nil)))
        ((char= ch #\~)
         (let* ((buffer (input-state-buffer state))
                (end (min (%vi-line-end buffer position)
                          (%vi-next-position buffer position)))
                (new-buffer (concatenate 'string (subseq buffer 0 position)
                                         (%vi-transform-case
                                          (subseq buffer position end)
                                          :case-toggle)
                                         (subseq buffer end)))
                (cursor (min (%vi-last-column state) end)))
           (if (= position end)
               (values state :none)
               (values (%vi-command-state
                        (copy-input-state-clearing-completion
                         state :buffer new-buffer :cursor-pos cursor)
                        :cursor-pos cursor)
                       :redraw))))
        ((char= ch #\J)
         (let ((buffer (input-state-buffer state))
               (cursor position))
           (multiple-value-bind (joined join-position)
               (%vi-join-line-position buffer cursor)
             (when joined
               (setf buffer joined cursor join-position)))
           (if (eq buffer (input-state-buffer state))
               (values (%vi-command-state state) :none)
               (values (%vi-command-state
                        (copy-input-state-clearing-completion
                         state :buffer buffer :cursor-pos cursor)
                        :cursor-pos cursor)
                       :redraw))))
        (t (values state :none)))))

  (defun %vi-reduce-visual (state ch)
    (let ((position (input-state-cursor-pos state))
          (count (%vi-count state))
          (buffer (input-state-buffer state)))
      (multiple-value-bind (motion-state output handled-p)
          (%vi-common-motion state ch count)
        (when handled-p
          (return-from %vi-reduce-visual
            (values (copy-input-state-with motion-state
                                           :mode :vi-visual
                                           :vi-visual-anchor
                                           (input-state-vi-visual-anchor state))
                    output))))
      (case ch
        (#\v (values (%vi-command-state state) :redraw))
        (#\" (values (%vi-set-pending state :register) :redraw))
        (#\g (values (%vi-set-pending state :g) :redraw))
        (#\# (%vi-toggle-comment state))
        (#\s
         (multiple-value-bind (start end) (%vi-visual-range state)
           (%vi-commit-operator-range state start end start :c nil)))
        (#\X
         (multiple-value-bind (start end) (%vi-visual-range state)
           (let ((last (max start (1- end))))
             (%vi-commit-operator-range
              state (%vi-line-start buffer start)
              (min (length buffer) (1+ (%vi-line-end buffer last)))
              start :d t))))
        (#\I (values (%vi-enter-insert (%vi-leave-visual state)
                                       (%vi-line-start
                                        buffer
                                        (min position
                                             (or (input-state-vi-visual-anchor state)
                                                 position))))
                      :redraw))
        ((#\~ #\u #\U)
         (multiple-value-bind (start end) (%vi-visual-range state)
           (%vi-commit-operator-range
            state start end start
            (ecase ch (#\~ :case-toggle) (#\u :case-down) (#\U :case-up))
            nil)))
        (#\o (%vi-swap-visual-anchor state))
        ((#\; #\,)
         (multiple-value-bind (moved output) (%vi-repeat-find state (char= ch #\,))
           (values (copy-input-state-with
                    moved
                    :mode :vi-visual
                    :vi-visual-anchor (input-state-vi-visual-anchor state))
                   output)))
        ((#\f #\F #\t #\T) (values (%vi-begin-find state ch) :redraw))
        ((#\d #\x)
         (multiple-value-bind (start end) (%vi-visual-range state)
           (multiple-value-bind (deleted output)
               (%vi-commit-operator-range state start end start :d nil)
             (let* ((rest (input-state-buffer deleted))
                    ;; fish deletes code points: the marks of the last selected
                    ;; character stay behind, so d steps back once from START.
                    (marks-left-p
                      (> end (1+ (max (input-state-cursor-pos state)
                                      (or (input-state-vi-visual-anchor state)
                                          (input-state-cursor-pos state))))))
                    (kept (if (and marks-left-p (char= ch #\d))
                              (input-state-cursor-pos deleted)
                              (%vi-clamp-to-last-character
                               rest (input-state-cursor-pos deleted)))))
               (values (copy-input-state-with
                        deleted
                        :cursor-pos (if (char= ch #\d)
                                        (%vi-previous-position rest kept)
                                        kept))
                       output)))))
        ((#\j #\k)
         (let ((target (%vi-counted-vertical-position
                        buffer position count (if (char= ch #\j) 1 -1) t)))
           (values (copy-input-state-with state
                                          :vi-count nil
                                          :cursor-pos (or target position))
                   (if target :redraw :none))))
        (#\c
         (multiple-value-bind (start end) (%vi-visual-range state)
           (%vi-commit-operator-range state start end start :c nil)))
        (#\y
         ;; fish leaves the cursor just past the selection.
         (multiple-value-bind (start end) (%vi-visual-range state)
           (%vi-commit-operator-range
            state start end (%vi-clamp-to-last-character buffer end) :y nil)))
        (#\i (values (%vi-enter-insert (%vi-leave-visual state)) :redraw))
        (#\a (values (%vi-enter-insert
                      (%vi-leave-visual state)
                      (min (length buffer)
                           (%vi-next-position buffer position)))
                     :redraw))
        (t (values state :none)))))

  (defun %vi-cancel-pending (state)
    (let ((state (%vi-insert-queued-pastes state)))
      (if (eq (input-state-mode state) :vi-visual)
          (values (%vi-session-with state :pending nil) :redraw)
          (values (%vi-command-state (%vi-session-with state :pending nil))
                  :redraw))))

  (defun %vi-enter-key (state)
    "Enter runs the line only when no key of an unfinished command or selection
would be lost, as fish does."
    (case (%vi-pending-kind state)
      (:replace (%vi-replace-pending state #\Newline))
      ((:find :text-object) (%vi-cancel-pending state))
      (otherwise
       (if (or (%vi-operator-mode-p state)
               (eq (input-state-mode state) :vi-visual))
           (values state :none)
           (%enter-input-state (%vi-insert-state state))))))

  (defun %vi-delete-under-interrupt (state)
    "fish deletes only the character under the cursor on Ctrl-C while it waits
for a replacement character."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state)))
      (if (< position (%vi-line-end buffer position))
          (values (copy-input-state-clearing-completion
                   state
                   :buffer (concatenate
                            'string (subseq buffer 0 position)
                            (subseq buffer (%vi-next-position buffer position))))
                  :redraw)
          (values state :none))))

  (defun %vi-interrupt-key (state)
    (case (%vi-pending-kind state)
      (:replace (multiple-value-bind (deleted output)
                    (%vi-delete-under-interrupt state)
                  (values (%vi-command-state (%vi-session-with deleted :pending nil))
                          output)))
      ((:find :text-object) (%vi-cancel-pending state))
      (otherwise
       (cond ((eq (input-state-mode state) :vi-visual)
              (values (%vi-command-state state) :redraw))
             ((%vi-operator-mode-p state) (values state :none))
             (t (clear-input-state state))))))

  (defun %vi-idle-p (state)
    (and (eq (input-state-mode state) :vi-command)
         (null (%vi-pending-kind state))))

  (defun %vi-find-command-p (state key-event)
    "True when KEY-EVENT runs f, F, t, T, ; or , in normal mode. fish ends a
history search there even though the cursor may not move."
    (and (member (input-state-mode state) '(:vi-command :vi-visual))
         (eq :char (nshell.domain.input:key-event-type key-event))
         (case (%vi-pending-kind state)
           (:find t)
           ((nil) (and (member (nshell.domain.input:key-event-char key-event)
                               '(#\; #\,))
                       t)))))

  (defun %vi-history-walk-key-p (key-event)
    "True for the keys that keep walking the history once a line was recalled."
    (case (nshell.domain.input:key-event-type key-event)
      ((:up :down) t)
      (:char (member (nshell.domain.input:key-event-char key-event) '(#\j #\k)))))

  (defun %vi-record-cancelled-line (old-state new-state)
    "A line cleared with Ctrl-C comes back with u, as in fish."
    (let ((origin (%vi-session-value old-state :undo-origin))
          (stack (%vi-session-value new-state :undo-stack)))
      (when (and origin
                 (not (string= (getf origin :buffer)
                               (input-state-buffer old-state))))
        (push origin stack))
      (%vi-session-with new-state
                        :undo-origin nil
                        :undo-stack (cons (%vi-snapshot old-state) stack))))

  (defun %vi-undo-origin-at-change (old-state new-state origin)
    "ORIGIN with its cursor moved back to where a normal-mode deletion started:
fish's u leaves the cursor there, not where the operator began."
    (let* ((before (getf origin :buffer))
           (after (input-state-buffer new-state))
           (latest (mismatch before after))
           (suffix-end (mismatch before after :from-end t))
           (cursor (input-state-cursor-pos new-state))
           ;; When the deleted text repeats its neighbours, several starts give
           ;; the same line; the new cursor tells which one it was.
           (start (if (and latest suffix-end
                           (<= (- suffix-end (- (length before) (length after)))
                               cursor latest))
                      cursor
                      latest)))
      (if (and (eq (input-state-mode new-state) :vi-command)
               (not (eq (input-state-mode old-state) :insert))
               (< (length after) (length before))
               start
               (< 0 start (getf origin :cursor-pos)))
          (list* :cursor-pos start origin)
          origin)))

  (defun record-vi-undo-step (old-state new-state &key cancelled-line-p)
    "Keep one vi undo step per change: the line as it was before the command,
selection or insertion that changed it, recorded once normal mode is idle."
    (if (or *vi-replaying-change-p*
            (not (eq (%vi-session-value old-state :undo-stack)
                     (%vi-session-value new-state :undo-stack))))
        new-state
        (if cancelled-line-p
            (%vi-record-cancelled-line old-state new-state)
        (let ((origin (or (%vi-session-value old-state :undo-origin)
                          (and (or (%vi-idle-p old-state)
                                   (not (string= (input-state-buffer old-state)
                                                 (input-state-buffer new-state))))
                               (%vi-snapshot old-state)))))
          (cond
            ((not (%vi-idle-p new-state))
             (%vi-session-with new-state :undo-origin origin))
            ((and origin
                  (not (string= (getf origin :buffer)
                                (input-state-buffer new-state))))
             (%vi-session-with new-state
                               :undo-origin nil
                               :undo-stack (cons (%vi-undo-origin-at-change
                                                  old-state new-state origin)
                                                 (%vi-session-value new-state :undo-stack))))
            (t (%vi-session-with new-state :undo-origin nil)))))))

  (defun %vi-abandon-replace (state)
    "A key that is not a character ends the wait of r: fish deletes the
character under the cursor and steps back."
    (let ((position (input-state-cursor-pos state)))
      (multiple-value-bind (deleted output) (%vi-delete-under-interrupt state)
        (values (%vi-command-state
                 (%vi-session-with deleted :pending nil)
                 :cursor-pos (%vi-previous-position
                              (input-state-buffer deleted) position))
                output))))

  (defun %vi-arrow-move (state position)
    "Move to POSITION for an arrow. A selection stays, as it does in fish."
    (if (eq (input-state-mode state) :vi-visual)
        (%vi-state-with-mode state :vi-visual
                             :cursor-pos position
                             :anchor (input-state-vi-visual-anchor state))
        (%vi-command-state state :cursor-pos position)))

  (defun %vi-arrow-history (state output)
    (case (%vi-pending-kind state)
      (:replace (%vi-abandon-replace state))
      (:find (%vi-arrow-during-find
              state
              (nshell.domain.input:make-key-event
               (if (eq output :history-next) :down :up))))
      (:text-object
       (values (%vi-set-pending state :text-object
                                :around (%vi-pending-value state :around)
                                :after-arrow t)
               :none))
      (otherwise
       (cond
         ((%vi-operator-mode-p state) (values state :none))
         (t
          (let ((target (and (or (eq (input-state-mode state) :vi-visual)
                                 ;; A recalled line keeps walking the history,
                                 ;; as after k.
                                 (not (%vi-session-value state :recalled)))
                              (%vi-counted-vertical-position
                               (input-state-buffer state)
                               (input-state-cursor-pos state)
                               1
                               (if (eq output :history-next) 1 -1)
                               t))))
            (if target
                (values (%vi-arrow-move state target) :redraw)
                (%vi-values-clearing-count
                 (%vi-session-with state :pending nil) output))))))))

  (defun %vi-shared-edit (state key-event)
    "Run the insert-mode action of KEY-EVENT. A move is clamped to the last
character, and in normal mode a yank leaves the cursor on the last character it
put in, as fish does."
    (let* ((type (nshell.domain.input:key-event-type key-event))
           (on-yanked-p (and (member type '(:ctrl-y :alt-y))
                             (eq (input-state-mode state) :vi-command)))
           (ready (if (and on-yanked-p
                           (eq type :alt-y)
                           (eql (input-state-last-yank-end state)
                                (1+ (input-state-cursor-pos state))))
                      (copy-input-state-with
                       state :cursor-pos (input-state-last-yank-end state))
                      state)))
      (multiple-value-bind (edited output)
          (reduce-insert-input-state-action
           ready (input-dispatch-action-for-key-event key-event))
        (let ((buffer (input-state-buffer edited))
              (cursor (input-state-cursor-pos edited)))
          (values (copy-input-state-with
                   edited
                   :cursor-pos
                   (cond ((string= (input-state-buffer state) buffer)
                          (%vi-clamp-to-last-character buffer cursor))
                         (on-yanked-p (max 0 (1- cursor)))
                         ((member type '(:ctrl-d :alt-s :shift-right))
                          (%vi-clamp-to-last-character buffer cursor))
                         (t cursor)))
                  output)))))

  (defun %vi-shared-editing-key (state key-event)
    "fish binds these keys in normal and visual mode to the same commands as in
insert mode. The mode and the count stay."
    (case (%vi-pending-kind state)
      (:replace (%vi-abandon-replace state))
      (:find (%vi-arrow-during-find state key-event))
      ((nil :g)
       (let* ((ready (%vi-session-with state :pending nil))
              (type (nshell.domain.input:key-event-type key-event))
              (accepting-p
                (and (member type '(:alt-f :alt-right :shift-right))
                     (input-state-suggestion ready)
                     (%vi-suggestion-acceptance-kind
                      ready (nshell.domain.input:make-key-event :char #\w)))))
         (cond
           ;; fish binds nothing to Alt-Backspace outside insert mode.
           ((and (eq type :alt-backspace)
                 (not (gethash type *input-dispatch-user-keys*)))
            (values state :none))
           ((not accepting-p) (%vi-shared-edit ready key-event))
           ((eq type :shift-right)
            (%vi-shared-edit
             (copy-input-state-with
              ready :cursor-pos (length (input-state-buffer ready)))
             key-event))
           (t (%vi-accept-suggestion
               ready :word
               (nshell.domain.input:make-key-event :char #\e))))))
      (otherwise (values state :none))))

  (defun %vi-paste (state key-event)
    "fish inserts a paste in normal, visual and operator mode and keeps the mode,
the count and whatever is waiting.  A find takes its target first."
    (if (eq (%vi-pending-kind state) :find)
        (%vi-queue-during-find state key-event)
        (multiple-value-bind (pasted output)
            (insert-paste-at-cursor state key-event)
          (values (if (eq (input-state-mode pasted) :vi-command)
                      (copy-input-state-with
                       pasted
                       :cursor-pos (%vi-clamp-to-last-character
                                    (input-state-buffer pasted)
                                    (input-state-cursor-pos pasted)))
                      pasted)
                  output))))

  (defun %vi-keep-past-end (before after &optional output)
    "A delete can leave the cursor after the last character. fish keeps it there
through a motion that cannot move forward, in normal and in visual mode."
    (let ((end (length (input-state-buffer before))))
      (values (if (and (member (input-state-mode before) '(:vi-command :vi-visual))
                       (eq (input-state-mode after) (input-state-mode before))
                       (= (input-state-cursor-pos before) end)
                       (= (input-state-cursor-pos after) (1- end))
                       (string= (input-state-buffer before)
                                (input-state-buffer after)))
                  (copy-input-state-with after :cursor-pos end)
                  after)
              output)))

  (defun reduce-vi-input-state (state key-event)
    (let((type (nshell.domain.input:key-event-type key-event))
          (mode (input-state-mode state)))
      (let* ((key (case (%vi-pending-kind state)
                    ((nil) type)
                    (:g (and (eq type :char)
                             (nshell.domain.input:key-event-char key-event)))))
             (transform (and (eq mode :vi-command) (%list-transform-key key))))
        (when transform
          (when (and (eq key type) (gethash type *input-dispatch-user-keys*))
            (return-from reduce-vi-input-state (%vi-shared-editing-key state key-event)))
          (when (%auto-pair-sexp-text-p (input-state-buffer state))
            (multiple-value-bind (edited output) (%reduce-list-transform state transform)
              (let* ((point (%vi-clamp-to-last-character
                             (input-state-buffer edited) (input-state-cursor-pos edited)))
                     (ready (%vi-command-state edited :cursor-pos point)))
                (return-from reduce-vi-input-state
                  (values (if (string= (input-state-buffer state) (input-state-buffer edited))
                              ready
                              (%vi-session-with
                               ready :undo-origin nil
                               :undo-stack (cons (%vi-snapshot state)
                                                 (%vi-session-value state :undo-stack))))
                          output)))))))
      (when (eq type :paste)
        (return-from reduce-vi-input-state (%vi-paste state key-event)))
      (when (and (eq type :tab) (eq (%vi-pending-kind state) :replace))
        (return-from reduce-vi-input-state (%vi-pending-command state #\Tab)))
      (when (and (%vi-operator-mode-p state)
                 (null (%vi-pending-kind state))
                 (not (member type '(:char :escape :enter :ctrl-c :ctrl-right-bracket)))
                 (not (gethash type *input-dispatch-user-keys*)))
        (return-from reduce-vi-input-state (%vi-ignore-operator-key state)))
      ;; fish runs Home and End after the find, as it does the arrows.
      (when (and (eq (%vi-pending-kind state) :find)
                 (member type '(:home :end)))
        (return-from reduce-vi-input-state
          (%vi-arrow-during-find state key-event)))
      (case type
        (:ctrl-right-bracket (%start-ask-input-state state))
        ((:shift-left :shift-right
          :ctrl-u :ctrl-k :ctrl-w :ctrl-y :alt-y :alt-d :alt-b
          :alt-left :ctrl-left :alt-backspace
          :ctrl-d :alt-e :alt-s :ctrl-v)
         (%vi-shared-editing-key state key-event))
        ((:alt-f :alt-right :ctrl-right)
         (multiple-value-call #'%vi-keep-past-end
           state (%vi-shared-editing-key state key-event)))
        ;; Not a shared key: removing the comment marks must leave normal mode.
        (:alt-hash
         (cond ((gethash type *input-dispatch-user-keys*)
                (%vi-shared-editing-key state key-event))
               (t (case (%vi-pending-kind state)
                    (:replace (%vi-abandon-replace state))
                    (:find (%vi-arrow-during-find state key-event))
                    (otherwise (%vi-toggle-comment state))))))
        (:enter (%vi-enter-key state))
        (:ctrl-c (%vi-interrupt-key state))
        (:ctrl-l (%vi-values-clearing-count state :clear-screen))
        ((:ctrl-a :ctrl-x)
         (if (and (eq mode :vi-command) (null (%vi-pending-kind state)))
             (%vi-adjust-number state (if (eq type :ctrl-a) 1 -1))
             (values state :none)))
        (:ctrl-r
         (cond ((gethash type *input-dispatch-user-keys*)
                (reduce-insert-input-state-action state (input-dispatch-action-for-key-event key-event)))
               ((and (eq mode :vi-command) (null (%vi-pending-kind state)))
                (%start-history-search
                 (%vi-session-with state :search-in-normal-p t)))
               (t (values state :none))))
        (:ctrl-o
         (cond ((gethash type *input-dispatch-user-keys*)
                (reduce-insert-input-state-action state (input-dispatch-action-for-key-event key-event)))
               ((and (eq mode :vi-command) (null (%vi-pending-kind state)))
                (values state :existing-worktree-selection))
               (t (values state :none))))
        (:ctrl-underscore
         (cond ((gethash type *input-dispatch-user-keys*)
                (reduce-insert-input-state-action state (input-dispatch-action-for-key-event key-event)))
               ((and (eq mode :vi-command) (null (%vi-pending-kind state)))
                (values state :edit-command))
               (t (values state :none))))
        ((:up) (%vi-arrow-history state :history-prev))
        ((:down) (%vi-arrow-history state :history-next))
        ((:left)
         (case (%vi-pending-kind state)
           (:replace (%vi-abandon-replace state))
           (:find (%vi-arrow-during-find state key-event))
           (otherwise
            (%vi-values-clearing-count
             (%vi-arrow-move state
                             (%vi-previous-position
                              (input-state-buffer state)
                              (input-state-cursor-pos state)))
             :redraw))))
        ((:right)
         (cond
          ((eq (%vi-pending-kind state) :replace) (%vi-abandon-replace state))
          ((eq (%vi-pending-kind state) :find)
           (%vi-arrow-during-find state key-event))
          (t
         (if (and (input-state-suggestion state)
                  (%vi-suggestion-acceptance-kind state key-event))
             (%vi-accept-suggestion state :whole key-event)
             (multiple-value-call #'%vi-keep-past-end
               state
               (%vi-values-clearing-count
                (%vi-arrow-move state
                                (min (%vi-last-column state)
                                     (%vi-next-position
                                      (input-state-buffer state)
                                      (input-state-cursor-pos state))))
                :redraw))))))
        (:char
         (let ((ch (nshell.domain.input:key-event-char key-event)))
           (cond
             ((null ch) (values state :none))
             ((%vi-pending-kind state) (%vi-pending-command state ch))
             ((%vi-operator-mode-p state)
              ;; 0 is always the motion, never a digit of this count.
              (if (and (digit-char-p ch) (char/= ch #\0))
                  (values (%vi-accumulate-operator-count state ch) :redraw)
                  (%vi-reduce-operator state ch)))
             ((and (input-state-suggestion state)
                   (%vi-suggestion-acceptance-kind state key-event))
              (%vi-accept-suggestion
               state (%vi-suggestion-acceptance-kind state key-event) key-event))
             ((eq mode :vi-visual)
             (cond ((and (digit-char-p ch)
                         (or (not (char= ch #\0))
                             (input-state-vi-count state)))
                    (values (%vi-accumulate-count state ch) :redraw))
                   ((member ch '(#\l #\$ #\w #\e #\W #\E))
                    (multiple-value-call #'%vi-keep-past-end
                      state (%vi-reduce-visual state ch)))
                   (t (%vi-reduce-visual state ch))))
             ;; Only keys that never move backward: k and ; can, legitimately.
             ((member ch '(#\l #\$ #\w #\e #\W #\E #\~ #\D #\J))
              (multiple-value-call #'%vi-keep-past-end
                state (%vi-reduce-normal state ch)))
             (t (%vi-reduce-normal state ch)))))
        (:home (%vi-home-end-key state #\0))
        (:end (if (and (input-state-suggestion state)
                       (%vi-suggestion-acceptance-kind state key-event))
                  (%vi-accept-suggestion state :whole key-event)
                  (multiple-value-call #'%vi-keep-past-end
                    state (%vi-home-end-key state #\$))))
        (:backspace (%vi-normal-key-motion state mode #\h))
        (:delete (if (and (eq mode :vi-command) (null (%vi-pending-kind state)))
                     (%vi-delete-current state (%vi-count state)
                                         :clamp-p t :kill-p nil)
                     (values state :none)))
        (:escape
         (values (%vi-command-state (%vi-insert-queued-pastes state)) :redraw))
        (otherwise (values state :none)))))

  (defun %vi-reduce-search (state key-event)
    "The history search under vi bindings, where fish's list takes the keys of
the mode it was opened in. Opened by C-r in normal mode, C-n, C-f and C-p do
nothing. Opened from insert mode, which / switches to, C-n accepts the selected
line as Enter does, C-f moves on and C-p does nothing."
    (let ((normal-p (and (eq (input-state-search-original-mode state) :vi-command)
                         (%vi-session-value state :search-in-normal-p))))
      (case (nshell.domain.input:key-event-type key-event)
        (:ctrl-n (if normal-p
                     (values state :none)
                     (reduce-search-input-state
                      state (nshell.domain.input:make-key-event :enter))))
        (:ctrl-f (if normal-p
                     (values state :none)
                     (reduce-search-input-state state key-event)))
        (:ctrl-p (values state :none))
        (otherwise (reduce-search-input-state state key-event)))))

  (defun %vi-comment-mark-p (character)
    (member character '(#\# #\;)))

  (defun %vi-comment-mark-for (buffer)
    "The comment character for BUFFER: ; when the reader would take it as an
S-expression (first non-blank character is an open parenthesis), # otherwise."
    (let ((position (position-if-not (lambda (character)
                                       (member character '(#\Space #\Tab)))
                                     buffer)))
      (if (and position (char= (char buffer position) #\())
          #\;
          #\#)))

  (defun %vi-toggle-comment (state &optional insert-p)
    "Comment every line and execute it, so the text stays in the history, or
remove the comment marks without executing when every line already has one.
With INSERT-P the editor stays in insert mode (M-#) instead of normal mode."
    (let* ((buffer (input-state-buffer state))
           (lines (%vi-split-lines buffer))
           (blank (list #\Space #\Tab))
           (filled (remove-if (lambda (line) (zerop (length (string-trim blank line))))
                              lines)))
      (cond
        ((null filled) (values state :none))
        ((every (lambda (line)
                  (%vi-comment-mark-p (char (string-left-trim blank line) 0)))
                filled)
         (let* ((new-buffer (%vi-join-lines
                             (mapcar (lambda (line)
                                       (let ((mark (position-if #'%vi-comment-mark-p line)))
                                         (if (and mark
                                                  (every (lambda (character)
                                                           (member character blank))
                                                         (subseq line 0 mark)))
                                             (concatenate 'string (subseq line 0 mark)
                                                          (subseq line (1+ mark)))
                                             line)))
                                     lines)))
                (cursor (if insert-p
                           (length new-buffer)
                           (max 0 (1- (length new-buffer))))))
           (let ((edited (copy-input-state-clearing-completion
                          state :buffer new-buffer :cursor-pos cursor)))
             (values (if insert-p
                         (%vi-insert-state edited :cursor-pos cursor)
                         (%vi-command-state edited :cursor-pos cursor))
                     :redraw))))
        (t
         (let* ((mark (%vi-comment-mark-for buffer))
                (new-buffer (%vi-join-lines
                             (mapcar (lambda (line) (concatenate 'string (string mark) line))
                                     lines))))
           (let ((edited (copy-input-state-clearing-completion
                          state
                          :buffer new-buffer
                          :cursor-pos (length new-buffer))))
             (values (cond
                       (insert-p
                        (%vi-insert-state edited
                                          :cursor-pos (length new-buffer)))
                       ((eq (input-state-mode state) :vi-visual) edited)
                       (t (%vi-command-state edited
                                             :cursor-pos (length new-buffer))))
                     :execute)))))))

  (defun %vi-adjust-number (state sign)
    "Add SIGN to the number at or after the cursor."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state)))
      (multiple-value-bind (start end) (%vi-number-bounds buffer position)
        (if (null start)
            (values state :none)
            (let* ((value (+ (parse-integer buffer :start start :end end)
                             sign))
                   (text (format nil "~d" value))
                   (new-buffer (concatenate 'string (subseq buffer 0 start)
                                            text (subseq buffer end)))
                   (cursor (+ start (length text) -1)))
              (values (%vi-command-state
                       (copy-input-state-clearing-completion
                        state :buffer new-buffer :cursor-pos cursor)
                       :cursor-pos cursor)
                      :redraw))))))

  (defun %vi-record-replace-steps (state)
    "fish undoes replace mode one deletion or one run of insertions at a time."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (stack (%vi-session-value state :undo-stack)))
      (cond
        ((< position (length buffer))
         (push (%vi-snapshot state) stack)
         (push (%vi-snapshot
                (copy-input-state-with
                 state
                 :buffer (concatenate
                          'string (subseq buffer 0 position)
                          (subseq buffer (%vi-next-position buffer position)))))
               stack))
        ((not (%vi-session-value state :replace-run))
         (push (%vi-snapshot state) stack)))
      ;; A new list even when nothing was pushed, so record-vi-undo-step does
      ;; not start a step of its own in the middle of a run.
      (%vi-session-with state :undo-stack (copy-list stack)
                              :undo-origin nil :replace-run t)))

  (defun reduce-vi-replace-input-state (state key-event)
    "Reduce KEY-EVENT in replace mode: typed characters overwrite the text under
the cursor, Backspace moves left without restoring text, and Escape returns to normal mode."
    (let* ((buffer (input-state-buffer state))
           (position (input-state-cursor-pos state))
           (start (or (%vi-session-value state :replace-start) position)))
      (flet ((with-buffer (new-buffer cursor)
               (values (copy-input-state-clearing-completion
                        (%vi-record-replace-steps state)
                        :buffer new-buffer :cursor-pos cursor)
                       :redraw))
             (moved (cursor)
               (values (copy-input-state-with
                        (%vi-session-with state :replace-run nil)
                        :cursor-pos cursor)
                       :redraw)))
        (case (nshell.domain.input:key-event-type key-event)
          (:ctrl-right-bracket (%start-ask-input-state state))
          ((:char :tab)
           (let ((ch (if (eq (nshell.domain.input:key-event-type key-event) :tab)
                         #\Tab
                         (nshell.domain.input:key-event-char key-event))))
             (if (null ch)
                 (values state :none)
                 (let* ((end (if (< position (length buffer))
                                 (%vi-next-position buffer position)
                                 position)))
                   (with-buffer (concatenate 'string (subseq buffer 0 position)
                                             (string ch) (subseq buffer end))
                                (1+ position))))))
          (:backspace (if (<= position start)
                          (values state :none)
                          (moved (%vi-previous-position buffer position))))
          ;; fish binds every other key of replace mode to delete-char followed
          ;; by self-insert, which inserts nothing for a named key.
          (:escape (values (%vi-command-state state :cursor-pos (%vi-clamp-to-last-character buffer position)) :redraw))
          (:enter (%enter-input-state (%vi-insert-state state)))
          (:ctrl-c (%vi-delete-under-interrupt state))
          ;; A paste is inserted, not typed over the text, and is one undo step.
          (:paste
           (multiple-value-bind (pasted output)
               (insert-paste-at-cursor state key-event)
             (values (if (string= buffer (input-state-buffer pasted))
                         pasted
                         (%vi-session-with
                          pasted
                          :undo-stack (cons (%vi-snapshot state)
                                            (%vi-session-value state :undo-stack))
                          :undo-origin nil
                          :replace-run nil))
                     output)))
          (otherwise
           (if (< position (length buffer))
               (values (copy-input-state-clearing-completion
                        (%vi-session-with
                         state
                         :undo-stack (cons (%vi-snapshot state)
                                           (%vi-session-value state :undo-stack))
                         :undo-origin nil
                         :replace-run nil)
                        :buffer (concatenate
                                 'string (subseq buffer 0 position)
                                 (subseq buffer (%vi-next-position buffer position)))
                        :cursor-pos position)
                       :redraw)
               (values state :none)))))))

  (defun %vi-home-end-key (state motion-character)
    "Home and End move as 0 and $ in normal and visual mode, but stop on the last
character of the line rather than on its newline."
    (if (%vi-pending-kind state)
        (values state :none)
        (multiple-value-bind (moved output)
            (if (eq (input-state-mode state) :vi-visual)
                (%vi-reduce-visual state motion-character)
                ;; Not %vi-reduce-normal: it would read Home's 0 as a count digit.
                (%vi-common-motion state motion-character (%vi-count state)))
          (let ((buffer (input-state-buffer moved))
                (cursor (input-state-cursor-pos moved)))
            (values (if (and (< 0 cursor (length buffer))
                             (char= (char buffer cursor) #\Newline)
                             (char/= (char buffer (1- cursor)) #\Newline))
                        (copy-input-state-with
                         moved :cursor-pos (%vi-previous-position buffer cursor))
                        moved)
                    output)))))

  (defun %vi-normal-key-motion (state mode motion-character)
    "Backspace in normal mode acts as the motion h."
    (if (and (eq mode :vi-command) (null (%vi-pending-kind state)))
        (multiple-value-bind (new-state output)
            (%vi-common-motion state motion-character (%vi-count state))
          (values new-state output))
        (values state :none)))

  (defun %vi-change-starter-p (state key-event)
    (and (eq (input-state-mode state) :vi-command)
         (eq (nshell.domain.input:key-event-type key-event) :char)
         (member (nshell.domain.input:key-event-char key-event)
                 '(#\d #\c #\x #\X #\D #\C #\s #\p #\P #\r #\i #\a #\I #\A)
                 :test #'char=)))

  (defun %vi-recording-complete-p (state output)
    (or (eq output :execute)
        (and (eq (input-state-mode state) :vi-command)
             (null (%vi-pending-kind state)))))

  (defun record-vi-input-transition (old-state new-state key-event output)
    (if *vi-replaying-change-p*
        new-state
        (let* ((type (nshell.domain.input:key-event-type key-event))
               (character (and (eq type :char)
                               (nshell.domain.input:key-event-char key-event)))
               (old-recording (%vi-session-value old-state :recording-change))
               (count-events (%vi-session-value old-state :count-events)))
          (cond
            ((and (null old-recording)
                  (eq (input-state-mode old-state) :vi-command)
                  character
                  (digit-char-p character)
                  (input-state-vi-count new-state))
             (%vi-session-with
              new-state
              :count-events (append count-events (list key-event))))
            ((and (null old-recording)
                  (%vi-change-starter-p old-state key-event))
             (let* ((events (append count-events (list key-event)))
                    (origin (%vi-snapshot old-state))
                    (state (%vi-session-with
                            new-state
                            :count-events nil
                            :recording-change events
                            :change-origin origin)))
               (if (%vi-recording-complete-p state output)
                   (%vi-finish-recorded-change state)
                   state)))
            (old-recording
             (let* ((events (append old-recording (list key-event)))
                    (state (%vi-session-with new-state
                                             :recording-change events)))
               (cond
                 ((eq output :execute)
                  (%vi-session-with state
                                    :recording-change nil
                                    :change-origin nil
                                    :count-events nil))
                 ((%vi-recording-complete-p state output)
                  (%vi-finish-recorded-change state))
                 (t state))))
            (t (%vi-session-with new-state :count-events nil))))))

  (defun %vi-finish-recorded-change (state)
    (let ((origin (%vi-session-value state :change-origin)))
      (%vi-session-with
       (if (and origin
                (not (string= (getf origin :buffer) (input-state-buffer state))))
           (%vi-session-with state
                             :last-change (%vi-session-value state :recording-change))
           state)
       :recording-change nil
       :change-origin nil
       :count-events nil)))

)
