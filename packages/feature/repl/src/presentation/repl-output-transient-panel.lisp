;;; REPL transient output region
(in-package #:nshell.presentation)

(defvar *transient-panel-content* nil)
(defvar *preserve-transient-panel-on-next-prompt-p* nil)

(defun %transient-output-row-offset ()
  (+ (if *status-line-rendered-p* 1 0)
     (max 0 (- (1- *prompt-rendered-lines*) *prompt-rendered-cursor-row*))))

(defun %render-transient-output-below-prompt (renderer)
  (nshell.infrastructure.terminal:ansi-save-cursor)
  (unwind-protect
       (progn
         (let ((rows (%transient-output-row-offset)))
           (when (plusp rows)
             (nshell.infrastructure.terminal:ansi-cursor-down rows)))
         (funcall renderer))
    (nshell.infrastructure.terminal:ansi-restore-cursor)))

(defun %clear-rendered-transient-output (rendered-lines)
  (when (plusp rendered-lines)
    (nshell.infrastructure.terminal:ansi-save-cursor)
    (unwind-protect
         (progn
           (let ((rows (+ (%transient-output-row-offset)
                          rendered-lines
                          1)))
             (when (plusp rows)
               (nshell.infrastructure.terminal:ansi-cursor-down rows)))
           (format t "~C" #\Return)
           (nshell.infrastructure.terminal:ansi-clear-line)
           (loop repeat rendered-lines
                 do
             (format t "~C[A" #\Esc)
             (nshell.infrastructure.terminal:ansi-clear-line)))
      (nshell.infrastructure.terminal:ansi-restore-cursor))))

(defun reset-rendered-transient-panel-state ()
  (setf *transient-panel-rendered-lines* 0
        *transient-panel-content* nil))

(defun clear-rendered-transient-panel ()
  (when (plusp *transient-panel-rendered-lines*)
    (%clear-rendered-transient-output *transient-panel-rendered-lines*))
  (reset-rendered-transient-panel-state))

(defun %transient-panel-lines (content)
  (labels ((split-line (line)
             (let ((lines nil)
                   (start 0))
               (loop for newline = (position #\Newline line :start start)
                     do (push (subseq line start (or newline (length line)))
                              lines)
                     if newline
                       do (setf start (1+ newline))
                     else
                       do (return))
               (nreverse lines)))
           (line-text (value)
             (if (stringp value)
                 value
                 (princ-to-string value))))
    (cond
      ((null content) nil)
      ((stringp content) (split-line content))
      ((listp content)
       (loop for value in content
             append (split-line (line-text value))))
      (t (split-line (line-text content))))))

(defun %transient-panel-visible-lines (lines max-rows)
  (let ((content-rows (max 0 (- max-rows 2))))
    (cond
      ((zerop content-rows) nil)
      ((<= (length lines) content-rows) lines)
      ((= content-rows 1) '("…"))
      (t (cons "…" (last lines (1- content-rows)))))))

(defun %transient-panel-terminal-rows ()
  (handler-case
      (multiple-value-bind (rows columns)
          (nshell.infrastructure.acl:get-terminal-size)
        (declare (ignore columns))
        (if (and (numberp rows) (plusp rows)) rows 0))
    (error () 0)))

(defun %transient-panel-border (left right width)
  (let* ((side-width (+ (nshell.infrastructure.terminal:string-display-width (string left))
                        (nshell.infrastructure.terminal:string-display-width (string right))))
         (fill-width (max 0 (- width side-width)))
         (fill (%truncate-string-to-width
                (make-string (max 0 width) :initial-element #\─)
                fill-width)))
    (format nil "~a~a~a"
            left
            (%pad-to-visible-width fill fill-width)
            right)))

(defun %transient-panel-line (line width)
  (let* ((left "│ ")
         (right " │")
         (content-width (max 0 (- width
                                  (nshell.infrastructure.terminal:string-display-width left)
                                  (nshell.infrastructure.terminal:string-display-width right))))
         (visible (%truncate-string-to-width line content-width))
         (padding (max 0 (- content-width (nshell.infrastructure.terminal:string-display-width visible)))))
    (concatenate 'string
                 left
                 visible
                 (make-string padding :initial-element #\Space)
                 right)))

(defun %render-transient-panel-lines (lines width)
  (format t "~C~%" #\Return)
  (format t "~a~%"
          (%transient-panel-border #\┌ #\┐ width))
  (dolist (line lines)
    (format t "~a~%"
            (%transient-panel-line line width)))
  (format t "~a~%"
          (%transient-panel-border #\└ #\┘ width))
  (+ 2 (length lines)))

(defun render-transient-panel (content &key (terminal-width (terminal-width)))
  (clear-rendered-transient-panel)
  (setf *transient-panel-content* content)
  (let* ((lines (%transient-panel-lines content))
         (terminal-rows (%transient-panel-terminal-rows))
         (max-rows (max 0 (- terminal-rows *prompt-rendered-lines* 1
                                  (if *status-line-rendered-p* 1 0))))
         (width (max 2 terminal-width))
         (visible-lines (if (and *input-state*
                                (member (input-state-mode *input-state*)
                                        (quote (:ai-panel :ai-panel-details))))
                           (subseq lines 0 (min (length lines) (max 0 (- max-rows 2))))
                           (%transient-panel-visible-lines lines max-rows))))
    (when (and lines (>= max-rows 2))
      (setf *transient-panel-rendered-lines*
            (%render-transient-output-below-prompt
             (lambda ()
               (%render-transient-panel-lines visible-lines width)))))
    *transient-panel-rendered-lines*))

(defun transient-panel-displayed-p ()
  (plusp *transient-panel-rendered-lines*))

(defun commit-transient-panel-to-scrollback (&key (terminal-width (terminal-width)))
  "Commit the complete transient panel contents as ordinary terminal output.

The panel and prompt are erased before the complete content is emitted
without the height limit, making the result ordinary terminal output rather
than another transient redraw."
  (when (and (transient-panel-displayed-p)
             *transient-panel-content*)
    (let ((lines (%transient-panel-lines *transient-panel-content*)))
      (clear-rendered-transient-panel)
      (clear-rendered-prompt)
      (%render-transient-panel-lines lines (max 2 terminal-width))
      t)))

(defun update-transient-panel (content &key (terminal-width (terminal-width)))
  (render-transient-panel content :terminal-width terminal-width))

(defun %ai-panel-wrap-line (line width)
  (let ((rows nil) (parts nil) (used 0) (limit (max 1 width)))
    (dolist (grapheme (cl-tty-kit:string-graphemes line))
      (let ((size (nshell.infrastructure.terminal:grapheme-display-width grapheme)))
        (when (and parts (> (+ used size) limit))
          (push (apply (function concatenate) (quote string) (nreverse parts)) rows)
          (setf parts nil used 0))
        (push grapheme parts)
        (incf used size)))
    (when (or parts (null rows))
      (push (apply (function concatenate) (quote string) (nreverse parts)) rows))
    (nreverse rows)))

(defun ai-panel-lines (title proposal classification effects rule reason details-p width)
  (loop for line in (if proposal
                        (append (list (format nil "~a · ~(~a~)" title classification)
                                      proposal
                                      (format nil "effects: ~a" effects)
                                      (format nil "rule: ~a" rule))
                                (when details-p (list (format nil "why: ~a" reason)))
                                (list "Enter run · Alt-E edit · Tab details · Esc discard · Ctrl-C cancel"))
                        (list title reason "Esc discard · Ctrl-C cancel"))
        append (loop for part in (%transient-panel-lines line)
                     append (%ai-panel-wrap-line
                             (map (quote string)
                                  (lambda (char)
                                    (let ((code (char-code char)))
                                      (cond ((< code 32) (code-char (+ #x2400 code)))
                                            ((= code 127) (code-char #x2421))
                                            ((<= 128 code 159) (code-char #xfffd))
                                            (t char))))
                                  part)
                             width))))
