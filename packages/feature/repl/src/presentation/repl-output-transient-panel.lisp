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

(defun %clear-rendered-transient-output (rendered-lines &optional bounded-p)
  (when (plusp rendered-lines)
    (nshell.infrastructure.terminal:ansi-save-cursor)
    (unwind-protect
         (progn
           (let ((rows (+ (%transient-output-row-offset)
                          rendered-lines
                          (if bounded-p 0 1))))
             (when (plusp rows)
               (nshell.infrastructure.terminal:ansi-cursor-down rows)))
           (format t "~C" #\Return)
           (nshell.infrastructure.terminal:ansi-clear-line)
           (loop repeat (if bounded-p (1- rendered-lines) rendered-lines)
                 do
             (format t "~C[A" #\Esc)
             (nshell.infrastructure.terminal:ansi-clear-line)))
      (nshell.infrastructure.terminal:ansi-restore-cursor))))

(defun reset-rendered-transient-panel-state ()
  (setf *transient-panel-rendered-lines* 0
        *transient-panel-content* nil))

(defun clear-rendered-transient-panel ()
  (when (plusp *transient-panel-rendered-lines*)
    (%clear-rendered-transient-output
     *transient-panel-rendered-lines*
     (member (funcall *prompt-format-environment-reader* "NSHELL_STATUS_LINE")
             '("off" "0" "false") :test #'string-equal)))
  (reset-rendered-transient-panel-state))

(defun %uri-safe-input-p (value)
  (and (stringp value)
       (<= (length value) 2048)
       (notany (lambda (character)
                 (let ((code (char-code character)))
                   (or (< code #x20) (<= #x7f code #x9f))))
               value)))

(defun %encode-uri-text (value &key web-p)
  (with-output-to-string (output)
    (loop for octet across (nshell.util:utf-8-octets value)
          for character = (code-char octet)
          do (if (or (<= (char-code #\a) octet (char-code #\z))
                     (<= (char-code #\A) octet (char-code #\Z))
                     (<= (char-code #\0) octet (char-code #\9))
                     (find character "-._~/")
                     (and web-p (find character ":?#[]@!$&'()*+,;=%")))
                 (write-char character output)
                 (format output "%~2,'0X" octet)))))

(defun %file-uri-for-path (path)
  (when (and (%uri-safe-input-p path) (plusp (length path))
             (char= (char path 0) #\/))
    (let ((uri (concatenate (quote string) "file://" (%encode-uri-text path))))
      (when (<= (length uri) 2048) uri))))

(defun %valid-uri-percent-escapes-p (value)
  (loop for index from 0 below (length value)
        always (if (char= (char value index) #\%)
                   (and (< (+ index 2) (length value))
                        (let ((high (digit-char-p (char value (1+ index)) 16))
                              (low (digit-char-p (char value (+ index 2)) 16)))
                          (and high low
                               (let ((byte (+ (* high 16) low)))
                                 (not (or (< byte #x20) (= byte #x7f)))))))
                   t)))

(defun %safe-web-uri (value)
  (when (%uri-safe-input-p value)
    (let* ((scheme-length
             (cond ((and (>= (length value) 8)
                         (string-equal "https://" value :end2 8)) 8)
                   ((and (>= (length value) 7)
                         (string-equal "http://" value :end2 7)) 7)))
           (authority-end (and scheme-length
                               (position-if (lambda (character) (find character "/?#"))
                                            value :start scheme-length))))
      (when (and scheme-length
                 (> (or authority-end (length value)) scheme-length)
                 (%valid-uri-percent-escapes-p value))
        (let ((uri (%encode-uri-text value :web-p t)))
          (when (<= (length uri) 2048) uri))))))

(defvar *preview-image-id* nil)
(defvar *preview-image-visible-p* nil)
(defvar *completion-preview-image* nil)

(defun %image-preview-fallback (path image)
  (let* ((name (file-namestring (pathname path)))
         (safe-name (map (quote string)
                         (lambda (character)
                           (let ((code (char-code character)))
                             (if (or (not (graphic-char-p character))
                                     (<= #x7f code #x9f)
                                     (= code #x061c) (= code #x200e) (= code #x200f)
                                     (<= #x202a code #x202e)
                                     (= code #x2028) (= code #x2029)
                                     (<= #x2066 code #x2069))
                                 (code-char #xfffd)
                                 character)))
                         name))
         (format-name (string-upcase (symbol-name (getf image :format))))
         (width (getf image :width))
         (height (getf image :height))
         (size (getf image :size 0)))
    (format nil "[画像: ~a (~a~a, ~d KiB)]"
            safe-name format-name
            (if (and width height) (format nil " ~dx~d" width height) "")
            (ceiling size 1024))))

(defun %write-preview-image (stream image protocol columns image-id &key writer)
  (let* ((bytes (getf image :bytes))
         (format (getf image :format))
         (write-fragment (or writer (lambda (fragment) (write-string fragment stream)))))
    (unless (and (getf image :valid-p)
                 (typep bytes (quote (vector (unsigned-byte 8))))
                 (<= 1 (length bytes) (* 2 1024 1024))
                 (integerp columns) (plusp columns)
                 (integerp image-id) (plusp image-id)
                 (or (and (eq protocol :kitty) (eq format :png))
                     (and (eq protocol :iterm2) (member format (quote (:png :jpeg :gif))))))
      (return-from %write-preview-image nil))
    (let ((encoded (nshell.infrastructure.terminal::%base64-encode-octets bytes)))
      (case protocol
        (:iterm2
         (unwind-protect
              (progn
                (funcall write-fragment
                         (format nil "~c]1337;File=inline=1;size=~d;width=~d;height=1;doNotMoveCursor=1:"
                                 #\Esc (length bytes) columns))
                (funcall write-fragment encoded))
           (sb-sys:without-interrupts
             (funcall write-fragment (string #\Bell))
             (finish-output stream))))
        (:kitty
         (let ((open-p nil) (completed-p nil))
           (unwind-protect
                (progn
                  (loop for start from 0 below (length encoded) by 4096
                        for end = (min (length encoded) (+ start 4096))
                        for more = (if (< end (length encoded)) 1 0)
                        do (setf open-p t)
                           (funcall write-fragment
                                    (if (zerop start)
                                        (format nil "~c_Ga=T,f=100,i=~d,c=~d,r=1,C=1,q=2,m=~d;"
                                                #\Esc image-id columns more)
                                        (format nil "~c_Gm=~d;" #\Esc more)))
                           (funcall write-fragment (subseq encoded start end))
                           (funcall write-fragment (format nil "~c\\" #\Esc))
                           (setf open-p nil))
                  (setf completed-p t))
             (sb-sys:without-interrupts
               (when open-p (funcall write-fragment (format nil "~c\\" #\Esc)))
               (unless completed-p
                 (funcall write-fragment (format nil "~c_Ga=d,d=I,i=~d~c\\" #\Esc image-id #\Esc)))
               (finish-output stream))))))
      t)))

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

(defun %format-ai-markdown-line (line color-p hyperlink-p in-code-p)
  (let ((line (map (quote string)
                   (lambda (character)
                     (let ((code (char-code character)))
                       (if (or (< code #x20) (<= #x7f code #x9f))
                           (code-char #xfffd)
                           character)))
                   line)))
    (unless color-p
      (return-from %format-ai-markdown-line (values line line in-code-p)))
    (let ((plain (make-string-output-stream))
          (styled (make-string-output-stream))
          (next-code in-code-p))
      (labels ((emit (text &optional role uri)
                 (write-string text plain)
                 (cond
                   ((eq role :link)
                    (if (and hyperlink-p uri)
                        (progn
                          (format styled "~c]8;;~a~c\\" #\Esc uri #\Esc)
                          (write-string text styled)
                          (format styled "~c]8;;~c\\" #\Esc #\Esc))
                        (format styled "~c[4m~a~c[24m" #\Esc text #\Esc)))
                   (role
                    (format styled "~c[~am~a~c[0m" #\Esc role text #\Esc))
                   (t (write-string text styled))))
               (inline (text base-style)
                 (loop with length = (length text)
                       for index from 0 below length
                       do (let* ((character (char text index))
                                 (link-end (and (char= character #\[)
                                                (position #\] text :start (1+ index))))
                                 (target-end (and link-end
                                                  (< (1+ link-end) length)
                                                  (char= (char text (1+ link-end)) #\()
                                                  (position #\) text :start (+ link-end 2))))
                                 (bold-end (and (char= character #\*)
                                                (< (1+ index) length)
                                                (char= (char text (1+ index)) #\*)
                                                (search "**" text :start2 (+ index 2))))
                                 (code-end (and (char= character #\`)
                                                (position #\` text :start (1+ index))))
                                 (emphasis-end (and (char= character #\*)
                                                    (position #\* text :start (1+ index)))))
                            (cond
                              (target-end
                               (emit (subseq text (1+ index) link-end) :link
                                     (%safe-web-uri (subseq text (+ link-end 2) target-end)))
                               (setf index target-end))
                              (bold-end
                               (emit (subseq text (+ index 2) bold-end) "1")
                               (setf index (1+ bold-end)))
                              (code-end
                               (emit (subseq text (1+ index) code-end) "36")
                               (setf index code-end))
                              (emphasis-end
                               (emit (subseq text (1+ index) emphasis-end) "3")
                               (setf index emphasis-end))
                              (t (emit (string character) base-style)))))))
        (cond
          ((and (>= (length line) 3) (string= "```" line :end2 3))
           (setf next-code (unless in-code-p
                             (if (string-equal (string-trim (quote (#\Space #\Tab))
                                                            (subseq line 3)) "diff")
                                 :diff t)))
           (emit line "36"))
          (in-code-p (emit line (if (and (eq in-code-p :diff) (plusp (length line)))
                                    (case (char line 0) (#\+ "32") (#\- "31") (otherwise "36"))
                                    "36")))
          (t
           (let ((heading-end (position-if-not (lambda (character) (char= character #\#)) line)))
             (cond
               ((and heading-end (<= 1 heading-end 6)
                     (< heading-end (length line))
                     (char= (char line heading-end) #\Space))
                (inline (subseq line (1+ heading-end)) "1"))
               ((and (>= (length line) 2)
                     (find (char line 0) "-+*")
                     (char= (char line 1) #\Space))
                (emit (subseq line 0 2) "1")
                (inline (subseq line 2) nil))
               (t (inline line nil))))))
        (values (get-output-stream-string styled)
                (get-output-stream-string plain)
                next-code)))))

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

(defvar *terminal-link-issued-p* nil)

(defun %call-with-terminal-link-cleanup (stream thunk hyperlink-p)
  (let ((*terminal-link-issued-p* nil))
    (unwind-protect (funcall thunk)
      (sb-sys:without-interrupts
        (when (and hyperlink-p *terminal-link-issued-p*)
          (format stream "~c\\~c]8;;~c\\" #\Esc #\Esc #\Esc))
        (format stream "~c[0m" #\Esc)
        (finish-output stream)))))

(defun %write-terminal-styled-text (stream text hyperlink-p)
  (let* ((marker (format nil "~c]8;;" #\Esc))
         (position (and hyperlink-p (search marker text))))
    (if position
        (progn
          (write-string text stream :end position)
          (sb-sys:without-interrupts
            (setf *terminal-link-issued-p* t)
            (write-string marker stream))
          (write-string text stream :start (+ position (length marker))))
        (write-string text stream))))

(defun %ai-explanation-panel-p (state)
  (and state
       (null (input-state-panel-proposal state))
       (not (null (member (input-state-mode state)
                          (quote (:ai-panel :ai-panel-details)))))))

(defun %rich-ai-display-p ()
  (and *interactive-terminal-installed-p*
       (interactive-stream-p *standard-output*)
       (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
       *terminal-capabilities*
       (not (eq :none (nshell.infrastructure.terminal:terminal-feature-form
                       *terminal-capabilities* :color)))
       (%ai-explanation-panel-p *input-state*)))

(defun %render-transient-panel-lines (lines width)
  (let* ((rich-p (%rich-ai-display-p))
         (hyperlink-p (and rich-p
                           (eq :osc-8 (nshell.infrastructure.terminal:terminal-feature-form
                                       *terminal-capabilities* :hyperlink))))
         (in-code-p nil)
         (content-width (max 0 (- width 4))))
    (format t "~C~%" #\Return)
    (format t "~a~%" (%transient-panel-border #\┌ #\┐ width))
    (flet ((draw-rows ()
             (dolist (line lines)
      (if rich-p
          (multiple-value-bind (styled plain next-code)
              (%format-ai-markdown-line line t hyperlink-p in-code-p)
            (setf in-code-p next-code)
            (write-string "│ ")
            (%write-terminal-styled-text *standard-output* styled hyperlink-p)
            (format t "~a │~%"
                    (make-string (max 0 (- content-width
                                           (nshell.infrastructure.terminal:string-display-width plain)))
                                 :initial-element #\Space)))
          (format t "~a~%" (%transient-panel-line line width))))))
      (if rich-p
          (%call-with-terminal-link-cleanup *standard-output* (function draw-rows) hyperlink-p)
          (draw-rows)))
    (format t "~a~%" (%transient-panel-border #\└ #\┘ width))
    (+ 2 (length lines))))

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

(defun %wrap-ai-explanation-line (line width)
  (let ((tokens nil) (limit (max 1 width)) (cursor 0) (length (length line)))
    (labels ((add-text (text)
               (dolist (grapheme (cl-tty-kit:string-graphemes text))
                 (push (cons grapheme (nshell.infrastructure.terminal:grapheme-display-width grapheme))
                       tokens)))
             (add-link (label target)
               (dolist (part (%ai-panel-wrap-line label limit))
                 (push (cons (format nil "[~a](~a)" part target)
                             (nshell.infrastructure.terminal:string-display-width part))
                       tokens))))
      (loop while (< cursor length)
            for open = (position #\[ line :start cursor)
            do (unless open (add-text (subseq line cursor)) (setf cursor length) (return))
               (add-text (subseq line cursor open))
               (let* ((close (position #\] line :start (1+ open)))
                      (end (and close (< (1+ close) length)
                                (char= (char line (1+ close)) #\()
                                (position #\) line :start (+ close 2)))))
                 (if end
                     (progn (add-link (subseq line (1+ open) close)
                                      (subseq line (+ close 2) end))
                            (setf cursor (1+ end)))
                     (progn (add-text "[") (setf cursor (1+ open))))))
      (let ((rows nil) (parts nil) (used 0))
        (dolist (token (nreverse tokens))
          (when (and parts (> (+ used (cdr token)) limit))
            (push (apply (function concatenate) (quote string) (nreverse parts)) rows)
            (setf parts nil used 0))
          (push (car token) parts)
          (incf used (cdr token)))
        (when (or parts (null rows))
          (push (apply (function concatenate) (quote string) (nreverse parts)) rows))
        (nreverse rows)))))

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
                     append (funcall (if (and (null proposal) (%rich-ai-display-p))
                                     (function %wrap-ai-explanation-line)
                                     (function %ai-panel-wrap-line))
                             (map (quote string)
                                  (lambda (char)
                                    (let ((code (char-code char)))
                                      (cond ((< code 32) (code-char (+ #x2400 code)))
                                            ((= code 127) (code-char #x2421))
                                            ((<= 128 code 159) (code-char #xfffd))
                                            (t char))))
                                  part)
                             width))))
