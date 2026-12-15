;;; Vi-style modal key bindings for the pure REPL input reducer.
;;;
;;; When *VI-MODE-ENABLED* is true, pressing ESC in insert mode switches to vi
;;; normal (command) mode. Normal mode supports the common motions and edits;
;;; the operators d and c are modeled as transient modes (:vi-d / :vi-c), while
;;; INPUT-STATE.VI-COUNT stores pending numeric arguments. All functions here
;;; are pure.

(in-package #:nshell.presentation)

;; *VI-MODE-ENABLED* is declared in input-state-core so the dispatch table can
;; reference it before this file loads.

(defun %vi-buffer-length (state)
  (length (input-state-buffer state)))

(defun %vi-last-column (state)
  "Maximum cursor index in normal mode, where the cursor rests on a character."
  (max 0 (1- (%vi-buffer-length state))))

(defun %vi-count (state)
  (or (input-state-vi-count state) 1))

(defun %vi-accumulate-count (state digit)
  (copy-input-state-with state
                         :vi-count (+ (* 10 (or (input-state-vi-count state)
                                                 0))
                                      (digit-char-p digit))))

(defun %vi-counted-position (position count step)
  (let ((current position))
    (dotimes (_ count current)
      (setf current (funcall step current)))))

(defun %vi-char-class (character)
  "Classify CHARACTER for vi word motions as fish does: letters and digits form
a word, every other non-blank character (including _) is punctuation."
  (cond ((member character '(#\Space #\Tab #\Newline #\Return #\Page)) :space)
        ((alphanumericp character) :word)
        (t :punct)))

(defun %vi-class-at (buffer position &optional big)
  "The class of the character at POSITION. With BIG (W, B, E, ge/gE) every
non-blank character belongs to one class."
  (let ((class (%vi-char-class (char buffer position))))
    (if (and big (not (eq class :space))) :word class)))

(defun %vi-word-forward-position (buffer position &optional big)
  "w: the start of the next word, or the buffer end."
  (let ((length (length buffer))
        (current position))
    (when (< current length)
      (let ((class (%vi-class-at buffer current big)))
        (unless (eq class :space)
          (loop while (and (< current length)
                           (eq (%vi-class-at buffer current big) class))
                do (setf current (%vi-next-position buffer current)))))
      (loop while (and (< current length)
                       (eq (%vi-class-at buffer current big) :space))
            do (setf current (%vi-next-position buffer current))))
    current))

(defun %vi-word-backward-position (buffer position &optional big)
  "b: the start of the word before POSITION."
  (let ((current position))
    (when (plusp current)
      (setf current (%vi-previous-position buffer current))
      (loop while (and (plusp current)
                       (eq (%vi-class-at buffer current big) :space))
            do (setf current (%vi-previous-position buffer current)))
      (let ((class (%vi-class-at buffer current big)))
        (loop while (and (plusp current)
                         (eq class
                             (%vi-class-at
                              buffer (%vi-previous-position buffer current) big)))
              do (setf current (%vi-previous-position buffer current)))))
    current))

(defun %vi-word-run-end-position (buffer position &optional big)
  "The last character of the run of one class that contains POSITION."
  (let ((length (length buffer))
        (class (%vi-class-at buffer position big))
        (current position))
    (loop for next = (%vi-next-position buffer current)
          while (and (< next length) (eq (%vi-class-at buffer next big) class))
          do (setf current next))
    current))

(defun %vi-word-end-position (buffer position &optional big)
  "e: the last character of the next word end after POSITION."
  (let* ((length (length buffer))
         (current (%vi-next-position buffer position)))
    (loop while (and (< current length)
                     (eq (%vi-class-at buffer current big) :space))
          do (setf current (%vi-next-position buffer current)))
    (if (>= current length)
        position
        (%vi-word-run-end-position buffer current big))))

(defun %vi-word-end-backward-position (buffer position &optional big)
  "ge: the last character of the word before POSITION."
  (let ((current position))
    (when (plusp current)
      (unless (eq (%vi-class-at buffer current big) :space)
        (let ((class (%vi-class-at buffer current big)))
          (loop while (and (plusp current)
                           (eq class (%vi-class-at buffer current big)))
                do (setf current (%vi-previous-position buffer current)))))
      (loop while (and (plusp current)
                       (eq (%vi-class-at buffer current big) :space))
            do (setf current (%vi-previous-position buffer current))))
    current))

(defun %vi-counted-word-right-position (buffer position count &optional big)
  (%vi-counted-position position count
                        (lambda (current)
                          (%vi-word-forward-position buffer current big))))

(defun %vi-counted-word-left-position (buffer position count &optional big)
  (%vi-counted-position position count
                        (lambda (current)
                          (%vi-word-backward-position buffer current big))))

(defun %vi-counted-word-end-backward-position (buffer position count &optional big)
  (%vi-counted-position position count
                        (lambda (current)
                          (%vi-word-end-backward-position buffer current big))))

(defun %vi-counted-word-right (state count)
  (copy-input-state-with
   state
   :cursor-pos (%vi-counted-word-right-position
                (input-state-buffer state) (input-state-cursor-pos state) count)))

(defun %vi-counted-word-left (state count)
  (copy-input-state-with
   state
   :cursor-pos (%vi-counted-word-left-position
                (input-state-buffer state) (input-state-cursor-pos state) count)))

(defun %vi-counted-word-end-position (buffer position count &optional big)
  (%vi-counted-position (%vi-grapheme-floor buffer position) count
                        (lambda (current)
                          (%vi-word-end-position buffer current big))))

(defun %vi-operator-word-end (buffer position count &optional big)
  "The end of the range dw covers: COUNT words forward, stopping at the end of
the line when a step would cross a newline."
  (let ((current position))
    (dotimes (_ count current)
      (let ((next (%vi-word-forward-position buffer current big)))
        (when (find #\Newline buffer :start current :end next)
          (return (max current (%vi-line-end buffer current))))
        (setf current next)))))

(defun %vi-change-word-end (buffer position count &optional big)
  "The end of the range cw covers: like ce, but a word's last character counts
as the whole word, and on a blank it changes COUNT blanks, as in vim."
  (if (eq (%vi-class-at buffer position big) :space)
      (min (%vi-line-end buffer position)
           (%vi-counted-next-position buffer position count))
      (let ((last (%vi-word-run-end-position buffer position big)))
        (dotimes (_ (1- count))
          (setf last (%vi-word-end-position buffer last big)))
        (%vi-next-position buffer last))))

(defun %vi-matching-bracket-position (buffer position)
  "The position of the bracket that pairs with the first bracket at or after
POSITION on its line, or NIL when there is none."
  (let* ((line-end (%vi-line-end buffer position))
         (start (position-if (lambda (character) (find character "()[]{}"))
                             buffer :start (min position line-end)
                                    :end line-end)))
    (when start
      (let* ((open (char buffer start))
             (pair (ecase open
                     (#\( #\)) (#\[ #\]) (#\{ #\})
                     (#\) #\() (#\] #\[) (#\} #\{)))
             (forward-p (find open "([{"))
             (depth 0))
        (loop for index = start then (if forward-p (1+ index) (1- index))
              while (< -1 index (length buffer))
              do (let ((character (char buffer index)))
                   (cond ((char= character open) (incf depth))
                         ((char= character pair)
                          (decf depth)
                          (when (zerop depth) (return index))))))))))

(defun %vi-vertical-position (buffer position delta)
  "The cursor index after moving DELTA lines (positive is down) while keeping
the column, or NIL when no line lies that way."
  (let* ((starts (%vi-line-starts buffer))
         (line (count #\Newline buffer :end (min position (length buffer))))
         (target (+ line delta)))
    (when (< -1 target (length starts))
      (let* ((column (- position (nth line starts)))
             (target-start (nth target starts))
             (length (- (%vi-line-end buffer target-start) target-start)))
        (+ target-start (min column (max 0 (1- length))))))))

(defun %vi-counted-vertical-position (buffer position count delta)
  "Move up to COUNT lines; NIL when not even one step is possible."
  (let ((current nil))
    (dotimes (_ count current)
      (let ((next (%vi-vertical-position buffer (or current position) delta)))
        (if next (setf current next) (return current))))))

(defun %vi-join-line-position (buffer position)
  "Join the line at POSITION with the next one as J does. Returns the new
buffer and the cursor index, or NIL on the last line."
  (let ((line-end (%vi-line-end buffer position)))
    (when (< line-end (length buffer))
      (let* ((next-start (1+ line-end))
             (next-end (%vi-line-end buffer next-start))
             (content (or (position-if-not
                           (lambda (character) (member character '(#\Space #\Tab)))
                           buffer :start next-start :end next-end)
                          next-end))
             (blank-end-p (or (= line-end (%vi-line-start buffer position))
                              (member (char buffer (1- line-end)) '(#\Space #\Tab))))
             (separator (if (or blank-end-p (= content next-end)
                                (char= (char buffer content) #\)))
                            ""
                            " ")))
        (values (concatenate 'string (subseq buffer 0 line-end) separator
                             (subseq buffer content))
                line-end)))))

(defun %vi-transform-case (text kind)
  "TEXT with each character toggled (:case-toggle), lowered (:case-down) or
raised (:case-up)."
  (map 'string
       (lambda (character)
         (ecase kind
           (:case-up (char-upcase character))
           (:case-down (char-downcase character))
           (:case-toggle (cond ((upper-case-p character) (char-downcase character))
                               ((lower-case-p character) (char-upcase character))
                               (t character)))))
       text))

(defun %vi-operator-self-char (operator)
  "The key that repeats OPERATOR to make it act on whole lines."
  (ecase operator
    (:d #\d) (:c #\c) (:y #\y)
    (:case-toggle #\~) (:case-down #\u) (:case-up #\U)))

(defun %vi-number-bounds (buffer position)
  "The start (including a minus sign) and end of the number at or after
POSITION on its line, or NIL."
  (let* ((line-end (%vi-line-end buffer position))
         (line-start (%vi-line-start buffer position))
         (digit-p (lambda (index) (and (< index line-end)
                                       (digit-char-p (char buffer index)))))
         (first (if (and (< position line-end) (funcall digit-p position))
                    (loop for index from position above line-start
                          while (funcall digit-p (1- index))
                          finally (return index))
                    (loop for index from position below line-end
                          when (funcall digit-p index) return index))))
    (when first
      (let ((end (loop for index from first
                       while (funcall digit-p index)
                       finally (return index))))
        (values (if (and (> first line-start) (char= (char buffer (1- first)) #\-))
                    (1- first)
                    first)
                end)))))

(defun %vi-split-lines (buffer)
  (loop with start = 0
        for newline = (position #\Newline buffer :start start)
        collect (subseq buffer start newline)
        while newline
        do (setf start (1+ newline))))

(defun %vi-join-lines (lines)
  (format nil "~{~a~^~%~}" lines))

(defun %vi-values-clearing-count (state output)
  (commit-vi-input-transition
   (vi-input-transition-clearing-count state output)))

(defun %vi-move-to-and-clear-count (state position)
  (%vi-values-clearing-count
   (move-cursor-to-clearing-suggestion state position)
   :redraw))

(defun %vi-state-with-mode (state mode &key cursor-pos anchor clear-completion-p)
  (let ((state (if clear-completion-p
                   (clear-completion-session-state state)
                   state)))
    (copy-input-state-with state
                           :mode mode
                           :vi-count nil
                           :vi-visual-anchor anchor
                           :cursor-pos (or cursor-pos (input-state-cursor-pos state)))))

(defun %vi-command-state (state &key cursor-pos clear-completion-p)
  (%vi-state-with-mode state
                       :vi-command
                       :cursor-pos cursor-pos
                       :anchor :clear
                       :clear-completion-p clear-completion-p))

(defun %vi-insert-state (state &key cursor-pos)
  (%vi-state-with-mode state
                       :insert
                       :cursor-pos cursor-pos
                       :anchor :clear))

(defun %vi-visual-state (state &key anchor clear-completion-p)
  (%vi-state-with-mode state
                       :vi-visual
                       :anchor (or anchor (input-state-cursor-pos state))
                       :clear-completion-p clear-completion-p))

(defmacro %vi-with-common-motion-cases ((state ch pos len count) &body extra-clauses)
  (declare (ignorable len))
  `(case ,ch
     ;; Numeric arguments. A leading 0 remains the line-start motion.
     ((#\1 #\2 #\3 #\4 #\5 #\6 #\7 #\8 #\9)
      (values (%vi-accumulate-count ,state ,ch) :redraw))
     ((#\0) (if (input-state-vi-count ,state)
                (values (%vi-accumulate-count ,state ,ch) :redraw)
                (%vi-values-clearing-count
                 (move-cursor-to-clearing-suggestion ,state 0)
                 :redraw)))
     ;; Motions.
     ((#\h) (%vi-values-clearing-count
             (move-cursor-clearing-suggestion ,state (- ,count))
             :redraw))
     ((#\l) (%vi-move-to-and-clear-count
             ,state (min (%vi-last-column ,state) (+ ,pos ,count))))
     ((#\^) (%vi-move-to-and-clear-count ,state 0))
     ((#\$) (%vi-move-to-and-clear-count ,state (%vi-last-column ,state)))
     ((#\w) (%vi-values-clearing-count (%vi-counted-word-right ,state ,count) :redraw))
     ((#\b) (%vi-values-clearing-count (%vi-counted-word-left ,state ,count) :redraw))
     ((#\e) (%vi-move-to-and-clear-count
             ,state (%vi-counted-word-end-position
                     (input-state-buffer ,state) ,pos ,count)))
     ,@extra-clauses))

(defun %vi-enter-visual (state)
  (%vi-visual-state state
                    :clear-completion-p t
                    :anchor (input-state-cursor-pos state)))

(defun %vi-leave-visual (state)
  (%vi-command-state state))

(defun commit-vi-visual-yank-edit (state edit)
  (let ((selected (vi-visual-yank-edit-selected edit)))
    (values (copy-input-state-with
             (%vi-command-state state
                                :clear-completion-p t
                                :cursor-pos (vi-visual-yank-edit-cursor edit))
             :kill-ring (if (zerop (length selected))
                            (input-state-kill-ring state)
                            (cons selected (input-state-kill-ring state)))
             :proposal-kills (if (zerop (length selected))
                                 (input-state-proposal-kills state)
                                 (proposal-kills-after-kill state selected)))
            :redraw)))

(defun commit-vi-visual-yank-selection (state selection)
  (commit-vi-visual-yank-edit
   state
   (vi-visual-yank-edit-for-range
    state
    (vi-visual-selection-start selection)
    (vi-visual-selection-end selection)
    (vi-visual-selection-cursor selection))))

(defun commit-vi-visual-anchor-swap-edit (state edit)
  (values (copy-input-state-with
           state
           :cursor-pos (vi-visual-anchor-swap-edit-anchor edit)
           :vi-count nil
           :vi-visual-anchor (vi-visual-anchor-swap-edit-cursor edit))
          :redraw))

(defun %vi-swap-visual-anchor (state)
  (commit-vi-visual-anchor-swap-edit
   state
   (vi-visual-anchor-swap-edit-for-state state)))

(defun vi-enter-command-mode (state)
  "Switch STATE to vi normal mode, moving the cursor left one as vi does on ESC."
  (%vi-command-state state
                     :cursor-pos (max 0 (1- (input-state-cursor-pos state)))
                     :clear-completion-p t))
