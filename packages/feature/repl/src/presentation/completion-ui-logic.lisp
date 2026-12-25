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

(defun %terminal-safe-text-p (text)
  "True when TEXT holds no control or bidirectional control character."
  (macrolet ((scan ()
               '(loop for char across text
                      never (nshell.infrastructure.terminal:terminal-control-char-p char))))
    (typecase text
      ((simple-array character (*)) (scan))
      (simple-base-string (scan))
      (t (scan)))))

(defun %terminal-safe-candidate-p (candidate)
  (%terminal-safe-text-p (nshell.domain.completion:candidate-text candidate)))

(defun %ui-completion-candidates (complete &rest arguments)
  "Apply the completion function COMPLETE to ARGUMENTS and keep the candidates
the terminal can display. The interactive UI receives candidates only from here."
  (remove-if-not #'%terminal-safe-candidate-p (apply complete arguments)))

(defun completion-common-prefix (candidates)
  (when candidates
    (reduce #'%common-prefix-two
            (mapcar #'%candidate-text candidates))))

(define-value-struct %completion-token-slice
    ((start 0 :type fixnum)
     (end 0 :type fixnum)))

(define-value-struct %completion-token-context
    ((bounds nil)
     (body-bounds nil)
     (quote-context nil)
     (raw-token "" :type string)))

(defun %completion-parenthesis-positions (input start end)
  "Offsets in [START, END) of the parentheses that are neither quoted nor escaped."
  (let ((quote nil)
        (escaped nil)
        (positions nil))
    (loop for index from start below end
          for character = (char input index)
          do (cond
               (escaped (setf escaped nil))
               ((and (char= character #\\) (not (eql quote #\')))
                (setf escaped t))
               (quote (when (char= character quote) (setf quote nil)))
               ((member character '(#\" #\') :test #'char=) (setf quote character))
               ((member character '(#\( #\)) :test #'char=) (push index positions))))
    (nreverse positions)))

(defun %completion-token-bounds (input cursor)
  "The word the cursor is inside, starts or ends, else the empty word at the cursor."
  (let* ((cursor (max 0 (min cursor (length input))))
         (range (or (and (plusp cursor)
                         (shell-token-range-at-position input (1- cursor)))
                    (shell-token-range-at-position input cursor))))
    (if range
        (let* ((start (shell-token-range-start range))
               (end (shell-token-range-end range))
               (parentheses (%completion-parenthesis-positions input start end))
               (opening (find cursor parentheses :test #'> :from-end t))
               (closing (find cursor parentheses :test #'<=)))
          (%make-completion-token-slice (if opening (1+ opening) start)
                                        (or closing end)))
        (%make-completion-token-slice cursor cursor))))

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

(defun %completion-typed-tilde-p (input context)
  (let ((body (completion-token-context-body-bounds context)))
    (and (< (completion-token-slice-start body) (completion-token-slice-end body))
         (char= (char input (completion-token-slice-start body)) #\~))))

(defun %completion-replace-token (input context replacement)
  (let* ((token-bounds (completion-token-context-bounds context))
         (start (completion-token-slice-start token-bounds))
         (end (completion-token-slice-end token-bounds))
         (quote-context (completion-token-context-quote-context context)))
    (%completion-splice-with-quote-context input start end replacement
                                            :quote-context quote-context)))

(defun %completion-cursor-inside-word-p (context cursor)
  "True when the word being completed continues past the cursor."
  (and (<= (completion-token-slice-start (completion-token-context-bounds context))
           cursor)
       (< cursor (completion-token-slice-end
                  (completion-token-context-body-bounds context)))))

(defun %completion-query-cursor (input cursor)
  "The offset whose preceding text selects candidates: as in fish, the end of the
word the cursor is in."
  (let ((context (%completion-token-context input cursor)))
    (if (%completion-cursor-inside-word-p context cursor)
        (completion-token-slice-end (completion-token-context-body-bounds context))
        cursor)))

(defun %completion-subsequence-p (word text)
  (let ((index 0))
    (loop for character across text
          when (and (< index (length word))
                    (char-equal character (char word index)))
            do (incf index))
    (= index (length word))))

(defparameter +completion-opaque-wrappers+
  '("builtin" "caffeinate" "chroot" "command" "doas" "exec" "gtimeout" "ionice" "nice"
    "setsid" "stdbuf" "timeout" "watch")
  "Commands that run another command and that completion does not look through.
A -- after one of them may belong to it, so it does not protect a later word.")

(defun %completion-owns-option-terminator-p (command)
  "True when a -- among the arguments of COMMAND ends the options of COMMAND itself.
A COMMAND that starts with a dash is a wrapper option that unwrapping did not know,
and one that contains = is an assignment that the wrapper reads."
  (let ((name (subseq command
                      (1+ (or (position-if (lambda (character) (char= character #\/))
                                           command :from-end t) -1)))))
    (not (or (and (plusp (length command))
                  (char= (char command 0) #\-))
             (find #\= command)
             (member name +completion-opaque-wrappers+ :test #'string=)
             (member name nshell.domain.completion::+completion-wrappers+
                     :test #'string=)))))

(defun %completion-innermost-command-context (text)
  "The completion context of TEXT with every known wrapper command removed.
The second value lists the words after the first wrapper, up to and including the
innermost command."
  (loop with wrapper-words = nil
        for context = (nshell.domain.completion:completion-context-for text)
          then inner
        for inner = (nshell.domain.completion::%unwrap-completion-context context)
        until (eq inner context)
        do (setf wrapper-words
                 (append wrapper-words
                         (butlast
                          (nshell.domain.completion:completion-context-argument-words
                           context)
                          (length
                           (nshell.domain.completion:completion-context-argument-words
                            inner)))))
        finally (return (values context wrapper-words))))

(defun %completion-short-option-cluster-p (word)
  "True when WORD is one dash and two or more characters, like -nu.
Its last option may take the next word as a value."
  (and (> (length word) 2)
       (char= (char word 0) #\-)
       (char/= (char word 1) #\-)))

(defparameter +completion-pattern-value-options+
  '((("grep" "egrep" "fgrep") "-e" "-f" "--regexp" "--file")
    (("rg") "-e" "-f" "--regexp" "--file"))
  "Per command, the options whose value may be a literal --.")

(defun %completion-terminator-among-p (command words)
  "True when WORDS hold a -- that is not the value of an option of COMMAND."
  (loop with value-options = (rest (assoc command +completion-pattern-value-options+
                                          :test (lambda (name names)
                                                  (member name names :test #'string=))))
        with value-expected-p = nil
        for word in words
        do (cond
             (value-expected-p (setf value-expected-p nil))
             ((string= word "--") (return t))
             ((nshell.domain.completion::%option-awaits-value-p word value-options)
              (setf value-expected-p t)))))

(defun %completion-after-option-terminator-p (input word-start)
  "True when a -- before WORD-START ends the options of the command that the word
starting there belongs to."
  (let ((openings nil))
    (dolist (position (%completion-parenthesis-positions input 0 word-start))
      (if (char= (char input position) #\()
          (push position openings)
          (pop openings)))
    (multiple-value-bind (context wrapper-words)
        (%completion-innermost-command-context
         (subseq input (if openings (1+ (first openings)) 0) word-start))
      (and (notany #'%completion-short-option-cluster-p wrapper-words)
           (%completion-owns-option-terminator-p
            (nshell.domain.completion:completion-context-command context))
           (%completion-terminator-among-p
            (nshell.domain.completion:completion-context-command context)
            (nshell.domain.completion:completion-context-argument-words context))))))

(defun %completion-insertion-for (input context text kind &key literal-dash-p)
  "The text that inserts candidate TEXT. A name that would read as an option gets a
leading ./ unless it follows -- or LITERAL-DASH-P is true."
  (let ((raw-token (completion-token-context-raw-token context)))
    (%completion-candidate-insertion-text
     text
     kind
     raw-token
     :quote-context (completion-token-context-quote-context context)
     :typed-tilde-p (%completion-typed-tilde-p input context)
     :literal-dash-p
     (or literal-dash-p
         (and (%completion-option-like-name-p text kind raw-token)
              (%completion-after-option-terminator-p
               input
               (completion-token-slice-start
                (completion-token-context-bounds context))))))))

(defun %completion-keeps-word-p (context insertion)
  (%completion-subsequence-p
   (completion-token-context-raw-token context)
   (%completion-unescape-token
    insertion
    :quote-context (completion-token-context-quote-context context))))

(defun %completion-preceding-mark (input cursor)
  "How the character before CURSOR reads: :BARE when it is neither quoted nor
escaped, :CLOSING-QUOTE when it closes a double quote, else NIL."
  (loop with quote = nil
        with escaped = nil
        with mark = nil
        for index below (min cursor (length input))
        for character = (char input index)
        do (setf mark nil)
           (cond
             (escaped (setf escaped nil))
             ((and (char= character #\\) (not (eql quote #\'))) (setf escaped t))
             (quote (when (char= character quote)
                      (when (char= quote #\") (setf mark :closing-quote))
                      (setf quote nil)))
             ((member character '(#\" #\') :test #'char=) (setf quote character))
             (t (setf mark :bare)))
        finally (return mark)))

(defun %completion-inside-operator-p (input cursor)
  "True when CURSOR splits an operator that fish does not complete inside."
  (and (< 0 cursor (length input))
       (eq (%completion-preceding-mark input cursor) :bare)
       (member (subseq input (1- cursor) (1+ cursor))
               '("&&" "||" "&>" "&|" "|&")
               :test #'string=)
       t))

(defun %completion-offered-candidates (input context cursor candidates)
  "As fish, offer nothing inside an operator, and do not finish a variable name
whose double quote is already closed."
  (cond
    ((%completion-inside-operator-p input cursor) nil)
    ((eq (%completion-preceding-mark input cursor) :closing-quote)
     (remove-if (lambda (candidate)
                  (and (eq (%candidate-kind candidate) :variable)
                       (string/= (%candidate-text candidate)
                                 (completion-token-context-raw-token context))))
                candidates))
    (t candidates)))

(defun %completion-candidates-keeping-word (input cursor candidates)
  "Inside a word, the candidates that start with the whole word, else the single
candidate that keeps all of its characters in order."
  (let* ((context (%completion-token-context input cursor))
         (candidates (%completion-offered-candidates input context cursor candidates)))
    (if (not (%completion-cursor-inside-word-p context cursor))
        candidates
        (let* ((word (completion-token-context-raw-token context))
               (inserted
                 (lambda (candidate)
                   (%completion-unescape-token
                    (%completion-insertion-for input context
                                               (%candidate-text candidate)
                                               (%candidate-kind candidate)
                                               :literal-dash-p t)
                    :quote-context (completion-token-context-quote-context context))))
               (extending
                 (remove-if-not
                  (lambda (candidate)
                    (let ((text (funcall inserted candidate)))
                      (and (>= (length text) (length word))
                           (string-equal word text :end2 (length word)))))
                  candidates)))
          (or extending
              (let ((keeping
                      (remove-if-not
                       (lambda (candidate)
                         (%completion-subsequence-p word (funcall inserted candidate)))
                       candidates)))
                (and (null (rest keeping)) keeping)))))))

(defun %completion-prefix-extends-token-p (prefix context)
  (let ((word (completion-token-context-raw-token context)))
    (and (> (length prefix) (length word))
         (string= word (subseq prefix 0 (length word))))))

(defun maybe-extend-completion-common-prefix (state candidates)
  "Apply an unambiguous candidate or a common prefix when it advances the token.
Options and names that need a leading ./ have no common prefix to insert."
  (with-normalized-input-state (state state)
    (let ((buffer (input-state-buffer state))
          (cursor (input-state-cursor-pos state))
          (prefix (completion-common-prefix candidates)))
      (if (null prefix)
          (values state nil)
          (let* ((context (%completion-token-context buffer cursor))
                 (variable-p (every (lambda (candidate)
                                      (eq (%candidate-kind candidate) :variable))
                                    candidates))
                 (option-like-name-count
                   (count-if (lambda (candidate)
                               (%completion-option-like-name-p
                                (%candidate-text candidate)
                                (%candidate-kind candidate)
                                (completion-token-context-raw-token context)))
                             candidates))
                 (option-like-names-p (= option-like-name-count (length candidates)))
                 (mixed-p
                   (and (plusp option-like-name-count)
                        (not option-like-names-p)
                        (not (%completion-after-option-terminator-p
                              buffer
                              (completion-token-slice-start
                               (completion-token-context-bounds context)))))))
            (if (and (not mixed-p)
                     (or (%completion-prefix-extends-token-p prefix context)
                         (= (length candidates) 1)))
                (multiple-value-bind (new-buffer new-cursor)
                    (if (= (length candidates) 1)
                        (apply-completion buffer (first candidates) :cursor cursor)
                        (%completion-replace-token
                         buffer
                         context
                         (%completion-insertion-for buffer context prefix
                                                    (cond
                                                      (variable-p :variable)
                                                      (option-like-names-p :file)
                                                      (t :command)))))
                  (if (and (string= new-buffer buffer) (= new-cursor cursor))
                      (values state nil)
                      (values (copy-input-state-clearing-completion
                               state
                               :buffer new-buffer
                               :cursor-pos new-cursor)
                              t)))
                (values state nil)))))))

(defun %completion-separator (candidate)
  "What follows CANDIDATE once it is the whole word, as in fish: a space, the
\"/\" of a variable holding a directory, or NIL when the word is meant to go on."
  (let ((text (%candidate-text candidate)))
    (case (%candidate-kind candidate)
      (:file " ")
      (:directory nil)
      (:variable (cond ((and (< 1 (length text)) (char= (char text 1) #\{)) nil)
                       ((nshell.domain.completion:candidate-directory-p candidate) "/")
                       (t " ")))
      (otherwise (unless (and (plusp (length text))
                              (find (char text (1- (length text))) "/=@:.,-"))
                   " ")))))

(defun %completion-before-stray-parenthesis-p (input position)
  "True when a ) at POSITION closes no parenthesis opened before it."
  (and (< position (length input))
       (char= (char input position) #\))
       (let ((depth 0))
         (dolist (index (%completion-parenthesis-positions input 0 position))
           (if (char= (char input index) #\()
               (incf depth)
               (setf depth (max 0 (1- depth)))))
         (zerop depth))))

(defun apply-completion (input candidate &key (cursor (length input)))
  (let* ((context (%completion-token-context input cursor))
         (text
           (%completion-insertion-for input context
                                      (%candidate-text candidate)
                                      (%candidate-kind candidate))))
    (when (and (%completion-cursor-inside-word-p context cursor)
               (not (%completion-keeps-word-p context text)))
      (return-from apply-completion (values input cursor)))
    (multiple-value-bind (completed position) (%completion-replace-token input context text)
      (let* ((bounds (completion-token-context-bounds context))
             (start (completion-token-slice-start bounds))
             (end (completion-token-slice-end bounds))
             (quote-context (completion-token-context-quote-context context))
             (quote-char (and quote-context (char input start)))
             (closed-p (and quote-char (> end (1+ start))
                            (char= (char input (1- end)) quote-char)))
             (separator (let ((separator (%completion-separator candidate)))
                          (if (and (equal separator "/")
                                   (not quote-char)
                                   (%completion-before-stray-parenthesis-p input end))
                              " "
                              separator))))
        (flet ((insert (line string index)
                 (concatenate 'string (subseq line 0 index) string (subseq line index))))
          (cond
            ((null separator) (values completed position))
            ((and (string= separator "/")
                  (not (and (not quote-char)
                            (< position (length completed))
                            (char= (char completed position) #\Space))))
             (values (insert completed separator position) (1+ position)))
            (t
             (let ((with-quote (if (and quote-char (not closed-p))
                                   (insert completed (string quote-char) position)
                                   completed))
                   (word-end (+ position (if quote-char 1 0))))
               (values (if (and (< word-end (length with-quote))
                                (char= (char with-quote word-end) #\Space))
                           with-quote
                           (insert with-quote separator word-end))
                       (1+ word-end))))))))))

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
                               ((nshell.infrastructure.terminal:c0-c1-control-char-p character)
                                (format output "\\x~(~2,'0X~)" code))
                               ((nshell.infrastructure.terminal:directional-control-char-p character)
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
