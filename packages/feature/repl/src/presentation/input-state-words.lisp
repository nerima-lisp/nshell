;;; Word motion helpers for the input reducer.

(in-package #:nshell.presentation)

(define-value-struct %word-motion-target
    ((cursor-pos 0 :type fixnum)))

(defun %token-motion-target-left (buffer cursor)
  (let ((scan-limit cursor))
    (loop while (and (> scan-limit 0)
                     (nshell.domain.parsing:shell-token-separator-p
                      (char buffer (1- scan-limit))))
          do (decf scan-limit))
    (let ((range-set (shell-token-range-set-before buffer scan-limit)))
      (%make-word-motion-target
       (if (shell-token-range-set-empty-p range-set)
           0
           (shell-token-range-start (shell-token-range-set-last range-set)))))))

(defun %token-motion-target-right (buffer cursor)
  (let ((pos cursor)
        (end (length buffer)))
    (when (and (< pos end)
               (not (nshell.domain.parsing:shell-token-separator-p
                     (char buffer pos))))
      (let ((range (shell-token-range-at-position buffer pos)))
        (setf pos (if range
                      (shell-token-range-end range)
                      (shell-token-end buffer pos)))))
    (loop while (and (< pos end)
                     (nshell.domain.parsing:shell-token-separator-p
                      (char buffer pos)))
          do (incf pos))
    (%make-word-motion-target pos)))

(declaim (ftype function %vi-class-at %vi-next-position
                %vi-word-backward-position %vi-word-run-end-position))

(defun %class-motion-target-right (buffer cursor big)
  "The end of the next word after CURSOR: skip blanks, then the run of one
character class. With BIG a word is any run of non-blank characters."
  (let ((length (length buffer))
        (pos cursor))
    (loop while (and (< pos length)
                     (eq (%vi-class-at buffer pos big) :space))
          do (setf pos (%vi-next-position buffer pos)))
    (%make-word-motion-target
     (if (>= pos length)
         length
         (%vi-next-position buffer (%vi-word-run-end-position buffer pos big))))))

(defun word-motion-target-left (buffer cursor &optional big)
  "Where a word-left key moves. In vi mode it follows fish's word classes
(alphanumeric runs, punctuation runs, blanks; BIG for bigwords); otherwise it
follows shell tokens, so a quoted or escaped blank stays inside its word."
  (if *vi-mode-enabled*
      (%make-word-motion-target (%vi-word-backward-position buffer cursor big))
      (%token-motion-target-left buffer cursor)))

(defun word-motion-target-right (buffer cursor &optional big)
  "Where a word-right key moves: the end of the word in vi mode, the start of
the next shell token otherwise."
  (if *vi-mode-enabled*
      (%class-motion-target-right buffer cursor big)
      (%token-motion-target-right buffer cursor)))

(defun move-word-left (state &optional big)
  (with-input-buffer (state buffer cursor) state
    (move-cursor-to-clearing-suggestion
     state
     (word-motion-target-cursor-pos
      (word-motion-target-left buffer cursor big)))))

(defun move-word-right (state &optional big)
  (with-input-buffer (state buffer cursor) state
    (move-cursor-to-clearing-suggestion
     state
     (word-motion-target-cursor-pos
      (word-motion-target-right buffer cursor big)))))

(define-value-struct %word-transform-plan
    ((start 0 :type fixnum)
     (end 0 :type fixnum)
     (replacement "" :type string)))

(define-value-struct %word-transform-edit
    ((plan (error "PLAN is required.") :type %word-transform-plan)))

(defun word-transform-edit-at-cursor (buffer cursor transform)
  (let ((range (shell-token-range-at-or-after-cursor buffer cursor)))
    (when range
      (%make-word-transform-edit
       (%make-word-transform-plan
        (shell-token-range-start range)
        (shell-token-range-end range)
        (funcall transform
                 (subseq buffer
                         (shell-token-range-start range)
                         (shell-token-range-end range))))))))

(defun word-transform-edit-buffer (edit buffer)
  (let ((plan (word-transform-edit-plan edit)))
    (concatenate 'string
                 (subseq buffer 0 (word-transform-plan-start plan))
                 (word-transform-plan-replacement plan)
                 (subseq buffer (word-transform-plan-end plan)))))

(defun word-transform-edit-cursor-pos (edit)
  (let ((plan (word-transform-edit-plan edit)))
    (+ (word-transform-plan-start plan)
       (length (word-transform-plan-replacement plan)))))

(defun transform-word-at-cursor (state transform)
  "Apply TRANSFORM to the shell token at or after the cursor."
  (with-buffer-edit (state buffer cursor) state
    (let ((edit (word-transform-edit-at-cursor buffer cursor transform)))
      (if (null edit)
          (values state :none)
          (commit-buffer-edit
           (word-transform-edit-buffer edit buffer)
           :cursor-pos (word-transform-edit-cursor-pos edit))))))

(defun capitalize-token-text (text)
  "Capitalize the first alphabetic character in TEXT and downcase the rest."
  (let ((result (string-downcase text))
        (capitalized nil))
    (loop for index below (length result)
          for char = (char result index)
          until capitalized
          when (alpha-char-p char)
            do (setf (char result index) (char-upcase char)
                     capitalized t))
    result))

(defun upcase-word-at-cursor (state)
  "Uppercase the shell token at or after the cursor."
  (transform-word-at-cursor state #'string-upcase))

(defun downcase-word-at-cursor (state)
  "Lowercase the shell token at or after the cursor."
  (transform-word-at-cursor state #'string-downcase))

(defun capitalize-word-at-cursor (state)
  "Capitalize the shell token at or after the cursor."
  (transform-word-at-cursor state #'capitalize-token-text))

(define-value-struct %word-transposition-plan
    ((left-start 0 :type fixnum)
     (left-end 0 :type fixnum)
     (middle-start 0 :type fixnum)
     (middle-end 0 :type fixnum)
     (right-start 0 :type fixnum)
     (right-end 0 :type fixnum)))

(define-value-struct %word-transposition
    ((plan (error "PLAN is required.") :type %word-transposition-plan)))

(defun word-transposition-at-cursor (buffer cursor)
  (let ((right-range (shell-token-range-at-or-after-cursor buffer cursor)))
    (when right-range
      (let ((left-range (shell-token-range-before-position
                         buffer
                         (shell-token-range-start right-range))))
        (when left-range
          (%make-word-transposition
           (%make-word-transposition-plan
            (shell-token-range-start left-range)
            (shell-token-range-end left-range)
            (shell-token-range-end left-range)
            (shell-token-range-start right-range)
            (shell-token-range-start right-range)
            (shell-token-range-end right-range))))))))

(defun word-transposition-buffer (transposition buffer)
  (let ((plan (word-transposition-plan transposition)))
    (concatenate 'string
                 (subseq buffer 0 (word-transposition-plan-left-start plan))
                 (subseq buffer
                         (word-transposition-plan-right-start plan)
                         (word-transposition-plan-right-end plan))
                 (subseq buffer
                         (word-transposition-plan-middle-start plan)
                         (word-transposition-plan-middle-end plan))
                 (subseq buffer
                         (word-transposition-plan-left-start plan)
                         (word-transposition-plan-left-end plan))
                 (subseq buffer (word-transposition-plan-right-end plan)))))

(defun word-transposition-cursor-pos (transposition)
  (let ((plan (word-transposition-plan transposition)))
    (+ (word-transposition-plan-left-start plan)
       (- (word-transposition-plan-right-end plan)
          (word-transposition-plan-right-start plan))
       (- (word-transposition-plan-middle-end plan)
          (word-transposition-plan-middle-start plan))
       (- (word-transposition-plan-left-end plan)
          (word-transposition-plan-left-start plan)))))

(defun transpose-words-around-cursor (state)
  (with-buffer-edit (state buffer cursor) state
    (let ((transposition (word-transposition-at-cursor buffer cursor)))
      (if (null transposition)
          (values state :none)
          (commit-buffer-edit
           (word-transposition-buffer transposition buffer)
           :cursor-pos (word-transposition-cursor-pos transposition))))))
