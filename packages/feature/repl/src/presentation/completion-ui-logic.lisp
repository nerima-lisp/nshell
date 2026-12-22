(in-package #:nshell.presentation)


(defun %candidate-text (candidate)
  (if (stringp candidate)
      candidate
      (nshell.domain.completion:candidate-text candidate)))

(defun %candidate-kind (candidate)
  (if (stringp candidate)
      :command
      (or (nshell.domain.completion:candidate-kind candidate) :command)))

(defun %candidate-description (candidate)
  (and (not (stringp candidate))
       (nshell.domain.completion:candidate-description candidate)))

(defun %common-prefix-two (left right)
  (let* ((limit (min (length left) (length right)))
         (index 0))
    (loop while (and (< index limit)
                     (char= (char left index) (char right index)))
          do (incf index))
    (subseq left 0 index)))

(defun %terminal-safe-candidate-p (candidate)
  "True when CANDIDATE's text holds no control or bidirectional control character."
  (every (lambda (char)
           (let ((code (char-code char)))
             (and (>= code 32)
                  (not (<= 127 code 159))
                  (not (member code '(#x061c #x200e #x200f #x2028 #x2029)))
                  (not (<= #x202a code #x202e))
                  (not (<= #x2066 code #x2069)))))
         (nshell.domain.completion:candidate-text candidate)))

(defun %ui-completion-candidates (complete &rest arguments)
  "Apply the completion function COMPLETE to ARGUMENTS and keep the candidates
the terminal can display. The interactive UI receives candidates only from here."
  (remove-if-not #'%terminal-safe-candidate-p (apply complete arguments)))

(defun completion-common-prefix (candidates)
  (when candidates
    (reduce #'%common-prefix-two
            (mapcar #'%candidate-text candidates))))

(defun %completion-escaped-position-p (input position)
  (let ((count 0)
        (index (1- position)))
    (loop while (and (>= index 0)
                     (char= (char input index) #\\))
          do (incf count)
             (decf index))
    (oddp count)))

(defun %completion-token-separator-at-p (input position)
  (and (nshell.domain.parsing:shell-token-separator-p (char input position))
       (not (%completion-escaped-position-p input position))))

(define-value-struct %completion-token-slice
    ((start 0 :type fixnum)
     (end 0 :type fixnum)))

(define-value-struct %completion-token-context
    ((bounds nil)
     (body-bounds nil)
     (quote-context nil)
     (raw-token "" :type string)))

(defun %completion-token-bounds (input cursor)
  (let* ((limit (length input))
         (cursor (max 0 (min cursor limit))))
    (cond
      ((and (< cursor limit)
            (%completion-token-separator-at-p input cursor))
       (let ((range (shell-token-range-before-position input cursor)))
         (if range
             (%make-completion-token-slice (shell-token-range-start range)
                                           (shell-token-range-end range))
             (%make-completion-token-slice cursor cursor))))
      ((and (= cursor limit)
            (plusp limit)
            (%completion-token-separator-at-p input (1- limit)))
       (%make-completion-token-slice cursor cursor))
      (t
       (let ((range (shell-token-range-at-or-after-cursor input cursor)))
         (if (null range)
             (%make-completion-token-slice cursor cursor)
             (%make-completion-token-slice (shell-token-range-start range)
                                           (shell-token-range-end range))))))))

(defun %completion-token-body-bounds (input bounds)
  (let* ((start (completion-token-slice-start bounds))
         (end (completion-token-slice-end bounds))
         (body-start start)
         (body-end end)
         (quote-char (and (< start end)
                          (member (char input start) '(#\" #\') :test #'char=)
                          (char input start))))
    (when quote-char
      (incf body-start))
    (when (and quote-char
               (< body-start body-end)
               (char= (char input (1- body-end)) quote-char))
      (decf body-end))
    (%make-completion-token-slice body-start body-end)))

(defun %completion-token-context (input cursor)
  (let* ((bounds (%completion-token-bounds input cursor))
         (body-bounds (%completion-token-body-bounds input bounds))
         (start (completion-token-slice-start bounds))
         (end (completion-token-slice-end bounds))
         (body-start (completion-token-slice-start body-bounds))
         (body-end (completion-token-slice-end body-bounds))
         (quote-context (%completion-quote-context input start end))
         (raw-token (%completion-unescape-token
                     (subseq input body-start body-end)
                     :quote-context quote-context)))
    (%make-completion-token-context bounds body-bounds quote-context raw-token)))

(defun %completion-replace-token (input context replacement)
  (let* ((token-bounds (completion-token-context-bounds context))
         (start (completion-token-slice-start token-bounds))
         (end (completion-token-slice-end token-bounds))
         (quote-context (completion-token-context-quote-context context)))
    (%completion-splice-with-quote-context input start end replacement
                                            :quote-context quote-context)))

(defun %completion-prefix-extends-token-p (prefix context input cursor)
  (let* ((body-bounds (completion-token-context-body-bounds context))
         (body-start (completion-token-slice-start body-bounds))
         (body-end (completion-token-slice-end body-bounds))
         (prefix-end (max body-start (min cursor body-end)))
         (typed-prefix
           (%completion-unescape-token
            (subseq input body-start prefix-end)
            :quote-context (completion-token-context-quote-context context))))
    (and (> (length prefix) (length typed-prefix))
         (string= typed-prefix
                  (subseq prefix 0 (length typed-prefix))))))

(defun maybe-extend-completion-common-prefix (state candidates)
  "Apply an unambiguous candidate or a common prefix when it advances the token."
  (with-normalized-input-state (state state)
    (let ((buffer (input-state-buffer state))
          (cursor (input-state-cursor-pos state))
          (prefix (completion-common-prefix candidates)))
      (if (null prefix)
          (values state nil)
          (let ((context (%completion-token-context buffer cursor))
                (variable-p (every (lambda (candidate)
                                     (eq (%candidate-kind candidate) :variable))
                                   candidates)))
            (if (or (%completion-prefix-extends-token-p
                     prefix context buffer cursor)
                    (= (length candidates) 1))
                (multiple-value-bind (new-buffer new-cursor)
                    (if (= (length candidates) 1)
                        (apply-completion buffer (first candidates) :cursor cursor)
                        (%completion-replace-token
                         buffer
                         context
                         (%completion-candidate-insertion-text
                          prefix
                          (if variable-p :variable :command)
                          (completion-token-context-raw-token context)
                          :quote-context
                          (completion-token-context-quote-context context))))
                  (values (copy-input-state-clearing-completion
                           state
                           :buffer new-buffer
                           :cursor-pos new-cursor)
                          t))
                (values state nil)))))))

(defun apply-completion (input candidate &key (cursor (length input)))
  (let* ((context (%completion-token-context input cursor))
         (raw (%candidate-text candidate))
         (text
           (%completion-candidate-insertion-text
            raw
            (%candidate-kind candidate)
            (completion-token-context-raw-token context)
            :quote-context
            (completion-token-context-quote-context context))))
    (multiple-value-bind (completed position) (%completion-replace-token input context text)
      (let* ((bounds (completion-token-context-bounds context))
             (start (completion-token-slice-start bounds))
             (end (completion-token-slice-end bounds))
             (quote-context (completion-token-context-quote-context context))
             (quote-char (and quote-context (char input start)))
             (closed-p (and quote-char (> end (1+ start))
                            (char= (char input (1- end)) quote-char))))
        (if (and (eq (%candidate-kind candidate) :file)
                 (or (= cursor end) (and closed-p (= cursor (1- end)))))
            (let* ((with-quote (if (and quote-char (not closed-p))
                                   (concatenate 'string (subseq completed 0 position)
                                                (string quote-char) (subseq completed position))
                                   completed))
                   (word-end (+ position (if quote-char 1 0))))
              (if (and (< word-end (length with-quote))
                       (find (char with-quote word-end) '(#\Space #\Tab #\Newline)))
                  (values with-quote word-end)
                  (values (concatenate 'string (subseq with-quote 0 word-end) " "
                                       (subseq with-quote word-end))
                          (1+ word-end))))
            (values completed position))))))
(defun format-file-preview-lines (octets &key max-lines max-width)
  (when (and (typep octets (quote (vector (unsigned-byte 8))))
             (integerp max-lines)
             (plusp max-lines)
             (integerp max-width)
             (>= max-width 0)
             (not (find 0 octets)))
    (let ((text
            (handler-case
                (sb-ext:octets-to-string octets :external-format :utf-8)
              (sb-int:character-decoding-error ()
                (return-from format-file-preview-lines nil)))))
      (labels ((safe-line (line)
                 (%truncate-string-to-width
                  (with-output-to-string (output)
                    (loop for character across line
                          for code = (char-code character)
                          do (cond
                               ((char= character #\Tab)
                                (write-string "    " output))
                               ((or (< code #x20)
                                    (<= #x7f code #x9f))
                                (format output "\\x~(~2,'0X~)" code))
                               ((or (= code #x061c)
                                    (= code #x200e)
                                    (= code #x200f)
                                    (<= #x202a code #x202e)
                                    (= code #x2028)
                                    (= code #x2029)
                                    (<= #x2066 code #x2069))
                                (format output "\\u~(~4,'0X~)" code))
                               (t
                                (write-char character output)))))
                  max-width)))
        (let* ((text-length (length text))
               (start 0)
               (lines nil))
          (loop repeat max-lines
                while (< start text-length)
                do (let* ((end (position #\Newline text :start start))
                          (raw-end (or end text-length))
                          (content-end
                            (if (and end
                                     (> raw-end start)
                                     (char= (char text (1- raw-end)) #\Return))
                                (1- raw-end)
                              raw-end)))
                     (push (safe-line (subseq text start content-end)) lines)
                     (setf start (if end (1+ end) text-length))))
          (nreverse lines))))))
