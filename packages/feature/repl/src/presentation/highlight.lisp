(in-package #:nshell.presentation)

;; Highlight span value object; literal data tables live under data/.
(define-value-struct %highlight-span
    ((start 0 :type integer)
     (end 0 :type integer)
     (role :normal :type keyword)
     (base nil :type symbol :optional t))
    :documentation
    "A styled range. BASE is the broader role that ROLE refines, or NIL.")

;; -- Highlight roles (fish-inspired) ----------------------

(defvar *highlight-command-resolver* nil
  "Function (NAME) -> :builtin :function :alias :abbreviation :keyword
:external, or NIL when NAME resolves to nothing. NIL keeps every command
word's role at :command; installed by repl-highlight.lisp in a running
session.")

(defvar *highlight-path-probe-cache* (make-hash-table :test #'equal))

(defvar *highlight-path-probe-cache-stamp* nil
  "The (working directory . universal time) the cache was filled for.")

(defparameter *highlight-path-probe-cache-ttl-seconds* 2)

(defun %highlight-path-probe-cache-valid-p (directory now)
  (let ((stamp *highlight-path-probe-cache-stamp*))
    (and stamp
         (equal (car stamp) directory)
         (< (- now (cdr stamp)) *highlight-path-probe-cache-ttl-seconds*))))

(defun %path-exists-on-disk-p (path)
  (not (null (ignore-errors (probe-file path)))))

(defun %highlight-probe-path (path)
  ;; Every redraw reclassifies the whole line, so an uncached probe means one
  ;; stat per argument per keystroke. The cache is scoped to the working
  ;; directory and expires quickly, since a path that appears while the line is
  ;; being typed should still colour as one.
  (and (plusp (length path))
       (let ((directory (ignore-errors (namestring (nshell.infrastructure.acl:current-working-directory))))
             (now (get-universal-time)))
         (unless (%highlight-path-probe-cache-valid-p directory now)
           (clrhash *highlight-path-probe-cache*)
           (setf *highlight-path-probe-cache-stamp* (cons directory now)))
         (multiple-value-bind (cached present-p)
             (gethash path *highlight-path-probe-cache*)
           (if present-p
               cached
               (setf (gethash path *highlight-path-probe-cache*)
                     (%path-exists-on-disk-p path)))))))

(defvar *highlight-path-exists-p* #'%highlight-probe-path
  "Predicate (PATH) reporting whether PATH exists on disk; stubbed in tests.")

(defun %expand-home-prefix (value)
  (if (and (plusp (length value)) (char= (char value 0) #\~))
      (let ((home (host-kit:getenv "HOME")))
        (if home (concatenate 'string home (subseq value 1)) value))
      value))

(defun %glob-word-p (value)
  (not (null (find-if (lambda (ch) (member ch '(#\* #\? #\[))) value))))

(defun %existing-path-word-p (value)
  (and (plusp (length value))
       (funcall *highlight-path-exists-p* (%expand-home-prefix value))))

(defun %variable-word-p (value)
  (and (plusp (length value)) (char= (char value 0) #\$)))

(defun %option-word-p (value)
  (and (plusp (length value)) (char= (char value 0) #\-)))

(defun %path-like-command-word-p (value)
  (and (plusp (length value))
       (or (char= (char value 0) #\/)
           (char= (char value 0) #\~)
           (char= (char value 0) #\$)
           (and (>= (length value) 2)
                (char= (char value 0) #\.)
                (char= (char value 1) #\/)))))

(defun %resolved-command-role (kind)
  (case kind
    (:builtin :builtin)
    ((:function :alias :abbreviation) :function)
    (:keyword :keyword)
    (:external :command)
    (t nil)))

(defun %command-word-role (value)
  (cond
    ((nshell.domain.parsing:shell-assignment-word-p value) :variable)
    ((null *highlight-command-resolver*) :command)
    (t
     (let ((role (%resolved-command-role (funcall *highlight-command-resolver* value))))
       (cond
         (role role)
         ((and (%path-like-command-word-p value) (%existing-path-word-p value))
          :command)
         (t :error))))))

(defun %highlight-word-role (value is-first-word quoted-p)
  (cond
    (quoted-p
     (if (and (not is-first-word)
              (not (%glob-word-p value))
              (%existing-path-word-p value))
         :path
         :quote))
    (is-first-word (%command-word-role value))
    ((%variable-word-p value) :variable)
    ((%option-word-p value) :option)
    ((%glob-word-p value) :argument)
    ((%existing-path-word-p value) :path)
    (t :argument)))

(defun classify-token-role (token-type token-value is-first-word &key quoted-p)
  "Map a token to its highlight role. Follows fish shell conventions:
   - first word: command, builtin, function, keyword, or error when
     the resolver cannot place it
   - subsequent words: path, option, variable, quote, or argument
   - pipes/redirects: operator
   - tokenizer errors: error"
  (case token-type
    (:word (%highlight-word-role token-value is-first-word quoted-p))
    ((:and :or) :logical-operator)
    ((:pipe :semicolon :ampersand :redirect) :operator)
    (:error :error)
    (t :normal)))

(defun %highlight-role-base (role)
  (case role
    (:logical-operator :operator)
    (t nil)))

(defun %quoted-variable-end (input start end)
  "End of the variable reference at the $ at START in a double-quoted word
ending at END, or NIL."
  (let ((next (1+ start)))
    (when (< next end)
      (let ((ch (char input next)))
        (cond
          ((char= ch #\?) (1+ next))
          ((char= ch #\{)
           (let ((close (position #\} input :start next :end end)))
             (and close (1+ close))))
          ((or (char= ch #\_) (alpha-char-p ch))
           (or (position-if-not (lambda (c) (or (char= c #\_) (alphanumericp c)))
                                input :start next :end end)
               end)))))))

(defun %highlight-word-part (input start end index quote-style)
  "Role and end of the special part at INDEX of the word INPUT[START,END)."
  (let ((ch (char input index))
        (next (1+ index)))
    (if (eq quote-style :double)
        (case ch
          (#\\ (when (and (< next end) (find (char input next) "\\\"$`"))
                 (values :escape (1+ next))))
          (#\$ (let ((close (%quoted-variable-end input index end)))
                 (when close (values :variable close)))))
        (case ch
          (#\\ (when (< next end) (values :escape (1+ next))))
          ((#\* #\?) (values :expansion next))
          (#\~ (when (and (= index start)
                          (or (= next end) (char= (char input next) #\/)))
                 (values :expansion next)))))))

(defun %highlight-word-spans (input start end role quote-style)
  "Spans covering the word INPUT[START,END) of ROLE, with its escapes,
wildcards, leading ~ and double-quoted variables split out. Text from an
unquoted substitution on keeps ROLE."
  (if (or (eq quote-style :single)
          (not (member role '(:argument :option :path :quote))))
      (list (%make-highlight-span start end role (%highlight-role-base role)))
      (let ((spans nil)
            (plain start)
            (index start)
            (limit (or (and (null quote-style)
                            (position #\( input :start start :end end))
                       end)))
        (flet ((flush (to)
                 (when (< plain to)
                   (push (%make-highlight-span plain to role) spans))))
          (loop while (< index limit)
                do (multiple-value-bind (part-role part-end)
                       (%highlight-word-part input start limit index quote-style)
                     (cond
                       (part-role
                        (flush index)
                        (push (%make-highlight-span
                               index part-end part-role
                               (unless (eq part-role :variable) role))
                              spans)
                        (setf plain part-end index part-end))
                       (t (incf index)))))
          (flush end))
        (nreverse spans))))

(defun diagnostic-overlaps-token-p (diagnostic token)
  (let ((diag-start (nshell.domain.parsing:parse-diagnostic-start diagnostic))
        (diag-end (nshell.domain.parsing:parse-diagnostic-end diagnostic))
        (token-start (nshell.domain.parsing:token-start token))
        (token-end (nshell.domain.parsing:token-end token)))
    (and (< diag-start token-end)
         (< token-start diag-end))))

(defun %highlight-blank-char-p (ch)
  (member ch '(#\Space #\Tab #\Newline #\Return) :test #'char=))

(defun %highlight-comment-span-in-gap (input start end)
  "Return a :comment %highlight-span when the first non-blank character in
INPUT[START,END) is #, spanning from there to the next newline or END."
  (let ((hash-pos (position-if-not #'%highlight-blank-char-p input
                                    :start start :end end)))
    (when (and hash-pos (char= (char input hash-pos) #\#))
      (let ((newline-pos (position #\Newline input :start hash-pos :end end)))
        (%make-highlight-span hash-pos (or newline-pos end) :comment)))))

(defun %highlight-comment-spans (input tokens)
  "Return :comment spans for the stretches of INPUT the tokenizer discarded
when reading past a comment #."
  (let ((pos 0)
        (len (length input))
        (spans nil))
    (dolist (tok tokens)
      (let ((start (nshell.domain.parsing:token-start tok))
            (end (nshell.domain.parsing:token-end tok)))
        (when (> start pos)
          (let ((span (%highlight-comment-span-in-gap input pos start)))
            (when span (push span spans))))
        (setf pos (max pos end))))
    (when (< pos len)
      (let ((span (%highlight-comment-span-in-gap input pos len)))
        (when span (push span spans))))
    (nreverse spans)))

(defparameter +bracket-depth-roles+ '(:bracket-1 :bracket-2 :bracket-3)
  "Highlight roles that the nesting levels of delimiters cycle through.")

(defun %scanner-delimiter-role (token matching-spans unmatched-spans depth)
  (let ((token-span (nshell.domain.parsing:scan-token-span token)))
    (cond
      ((gethash token-span matching-spans) :matching-delimiter)
      ((and (eq (nshell.domain.parsing:scan-token-kind token) :delimiter-open)
            (gethash token-span unmatched-spans))
       :error)
      (t (nth (mod depth (length +bracket-depth-roles+))
              +bracket-depth-roles+)))))
(defun %scanner-token-highlight-role (token)
  (let ((kind (nshell.domain.parsing:scan-token-kind token))
        (text (nshell.domain.parsing:scan-token-text token))
        (context (nshell.domain.parsing:scan-token-reader-context token)))
    (case kind
      (:command-head (%command-word-role text))
      (:argument
       (if (eq context :host-form)
           :host-form
         (%highlight-word-role text nil nil)))
      (:string :quote)
      ((:host-form :escaped-symbol :reader-prefix :character-literal
                   :comma-unquote :dollar-unquote)
       :host-form)
      ((:pipeline :pipeline-stderr :sequence-separator :and :or :background
                  :redirect :here-doc-delimiter :process-substitution)
       :operator)
      ((:line-comment :block-comment) :comment)
      (:invalid :error)
      (otherwise :normal))))
(defun %literal-scan-tokens (tokens)
  (let ((literal (make-hash-table :test #'eq))
        (levels nil)
        (level 0)
        (head-p nil)
        (prefix nil))
    (dolist (token tokens literal)
      (let ((kind (nshell.domain.parsing:scan-token-kind token))
            (text (nshell.domain.parsing:scan-token-text token)))
        (case kind
          ((:whitespace :line-comment :block-comment))
          (:reader-prefix
           (cond ((member text '("'" "#") :test #'equal) (setf prefix :quoted))
                 ((and (equal text "`") (numberp (or prefix level)))
                  (setf prefix (1+ (or prefix level))))))
          (:comma-unquote
           (when (numberp (or prefix level))
             (setf prefix (max 0 (1- (or prefix level))))))
          (:delimiter-open
           (push level levels)
           (setf level (or prefix level) head-p t prefix nil))
          (:delimiter-close
           (setf level (or (pop levels) 0) head-p nil prefix nil))
          (otherwise
           (when (and (member kind '(:argument :host-form :command-head))
                      (not (eql (or prefix level) 0)))
             (setf (gethash token literal) t))
           (setf prefix (and head-p (eql level 0) (null prefix)
                             (member kind '(:host-form :command-head))
                             (string-equal text "quote") :quoted)
                 head-p nil)))))))

(defun highlight-line-from-scanner (input scan-result cursor-position absolute-start
                                    &key cut-p cut-word-p)
  "Highlight spans for INPUT from SCAN-RESULT. With CUT-P the scanned source is
the start of a longer one, and errors that the missing rest could explain are
not marked. With CUT-WORD-P it also ends inside a word."
  (let ((line-end (+ absolute-start (length input)))
        (literal-tokens (%literal-scan-tokens (nshell.domain.parsing:scan-result-tokens scan-result)))
        (matching-spans (make-hash-table :test #'equal))
        (unmatched-spans (make-hash-table :test #'equal))
        (depth 0)
        (spans nil))
    (when (integerp cursor-position)
      (dolist (pair (nshell.domain.parsing:scan-result-delimiter-pairs scan-result))
        (let ((open-span
               (nshell.domain.parsing:delimiter-pair-open-span pair))
              (close-span
               (nshell.domain.parsing:delimiter-pair-close-span pair)))
          (when (or (= cursor-position (first open-span))
                    (= cursor-position (first close-span))
                    (= cursor-position (second close-span)))
            (setf (gethash open-span matching-spans) t
                  (gethash close-span matching-spans) t)))))
    (unless cut-p
      (dolist (frame (nshell.domain.parsing:scan-result-open-delimiters scan-result))
        (setf (gethash
               (nshell.domain.parsing:delimiter-frame-opener-span frame)
               unmatched-spans)
              t)))
    (dolist (token (nshell.domain.parsing:scan-result-tokens scan-result))
      (let* ((token-span (nshell.domain.parsing:scan-token-span token))
             (start (max absolute-start (first token-span)))
             (end (min line-end (second token-span)))
             (kind (nshell.domain.parsing:scan-token-kind token))
             (token-depth
               (case kind
                 (:delimiter-open (prog1 depth (incf depth)))
                 (:delimiter-close (setf depth (max 0 (1- depth))))
                 (t depth))))
        (when (and (< start end)
                   (not (member kind '(:whitespace :here-doc-body) :test #'eq)))
          (push (%make-highlight-span
                 (- start absolute-start)
                 (- end absolute-start)
                 (cond
                   ((member kind '(:delimiter-open :delimiter-close) :test #'eq)
                    (%scanner-delimiter-role
                     token matching-spans unmatched-spans token-depth))
                   ((and cut-p (eq kind :invalid))
                    (if (char= (char input (- start absolute-start)) #\")
                        :quote
                        :normal))
                   ((gethash token literal-tokens) :argument)
                   ((and cut-word-p (eq kind :command-head) (= end line-end)) :normal)
                   (t (%scanner-token-highlight-role token))))
                spans))))
    (sort spans #'< :key #'highlight-span-start)))
(defun highlight-line
    (input &key scan-result cursor-position (absolute-start 0))
  (if scan-result
      (highlight-line-from-scanner input scan-result cursor-position absolute-start)
    (%highlight-line-legacy input)))
(defun %descriptor-duplication-p (operator)
  "True for an operator such as 2>&1 that names its target itself."
  (let ((ampersand (position #\& operator)))
    (and ampersand
         (< (1+ ampersand) (length operator))
         (let ((last (char operator (1- (length operator)))))
           (or (digit-char-p last) (char= last #\-))))))

(defun %cut-command-word-p (input end cut-word-p)
  "True when the command word that ends at END of the cut INPUT may go on: in the
missing rest, or in a substitution that the cut left open."
  (if (= end (length input))
      cut-word-p
      (char= (char input end) #\()))

(defun %opening-quote-style (ch)
  (case ch
    (#\" :double)
    (#\' :single)))

(defun %highlight-tokens (input tokens diagnostics
                          &key multiline-p cut-p cut-word-p)
  "Highlight spans for the TOKENS of INPUT. With MULTILINE-P a newline starts a
command and an escaped newline only joins two lines. With CUT-P INPUT is the
start of a longer source, so its last token may be incomplete, and with
CUT-WORD-P it also ends inside a word."
  (let* ((first-word t)
         (target-expected nil)
         (here-doc-target-p nil)
         (command nil)
         (word-index 0)
         (token-spans
           (mapcan
            (lambda (tok)
              (let* ((type (nshell.domain.parsing:token-type tok))
                     (start (nshell.domain.parsing:token-start tok))
                     (end (nshell.domain.parsing:token-end tok))
                     (cut-token-p (and cut-p (< start end) (= end (length input))))
                     (quote-style
                       (or (nshell.domain.parsing:token-quote-style tok)
                           (and cut-token-p (eq type :error)
                                (%opening-quote-style (char input start)))))
                     (quoted-p (not (null quote-style)))
                     (raw-value (nshell.domain.parsing:token-value tok))
                     (value (cond
                              ((not (and multiline-p (eq type :word))) raw-value)
                              (here-doc-target-p (subseq input start end))
                              (quoted-p raw-value)
                              (t (remove #\Newline raw-value))))
                     (line-join-p (and multiline-p (eq type :word) (not quoted-p)
                                       (zerop (length value))))
                     (command-word-p (and first-word (not target-expected)))
                     (role (cond
                             ((some (lambda (diagnostic)
                                      (diagnostic-overlaps-token-p diagnostic tok))
                                    diagnostics)
                              :error)
                             (line-join-p :argument)
                             ((and cut-token-p (eq type :error))
                              (if quoted-p :quote :argument))
                             ((and cut-p command-word-p (eq type :word)
                                   (not quoted-p)
                                   (%cut-command-word-p input end cut-word-p))
                              :normal)
                             (t (classify-token-role type value command-word-p
                                                     :quoted-p quoted-p)))))
                (unless line-join-p
                  (when (and (eq type :word) (not target-expected))
                    (if first-word
                        (setf command (and (eq role :keyword) value)
                              word-index 0)
                        (incf word-index))
                    (when (and (eq role :argument)
                               (not quoted-p)
                               (= word-index 2)
                               (equal command "for")
                               (string= value "in"))
                      (setf role :keyword)))
                  (when (and (eq type :word)
                             (not target-expected)
                             (not (and first-word
                                       (not quoted-p)
                                       (nshell.domain.parsing:shell-assignment-word-p value))))
                    (setf first-word nil))
                  (when (or (and (member type +operator-token-types+ :test #'eq)
                                 (not (eq type :redirect)))
                            (and multiline-p (eq type :newline)))
                    (setf first-word t))
                  (setf target-expected
                        (and (eq type :redirect)
                             (not (%descriptor-duplication-p value)))
                        here-doc-target-p
                        (and (eq type :redirect)
                             (not (null (member value '("<<" "<<-")
                                                :test #'string=))))))
                (%highlight-word-spans input start end role quote-style)))
            tokens)))
    (sort (append token-spans (%highlight-comment-spans input tokens))
          #'< :key #'highlight-span-start)))

(defun %highlight-line-legacy (input)
  "Parse INPUT and return highlight spans for fish-style syntax coloring."
  (let* ((tokenization (nshell.domain.parsing:tokenize input))
         (tokens (nshell.domain.parsing:tokenization-result-tokens tokenization))
         (diagnostics
           (if (search "<<" input)
               (nshell.domain.parsing:parse-errors
                (nshell.domain.parsing:parse-command-line input))
               (when tokens
                 (nshell.domain.parsing:parse-errors
                  (nshell.domain.parsing::parse-tokens
                   tokens
                   (nshell.domain.parsing:tokenization-result-incomplete-p tokenization)
                   :input-length (length input)))))))
    (%highlight-tokens input tokens diagnostics)))

(defun highlight-bare-source (source &key cut-p cut-word-p)
  "Highlight spans for the bare-line SOURCE of one or more lines, read once as a
whole in the way Enter reads it. With CUT-P SOURCE is the start of a longer
source, and errors that the missing rest could explain are not marked. With
CUT-WORD-P SOURCE also ends inside a word."
  (let* ((tokenization
           (nshell.domain.parsing::%tokenize-here-doc-aware source nil))
         (tokens (nshell.domain.parsing:tokenization-result-tokens tokenization)))
    (%highlight-tokens
     source tokens
     (when (and tokens (not cut-p))
       (nshell.domain.parsing:parse-errors
        (nshell.domain.parsing::parse-tokens
         tokens
         (nshell.domain.parsing:tokenization-result-incomplete-p tokenization)
         :input-length (length source))))
     :multiline-p t :cut-p cut-p :cut-word-p cut-word-p)))

;; Rendering helpers for highlight spans.
(defun fallback-highlight-control (role)
  (or (cdr (assoc role +fallback-highlight-ansi+ :test #'eq))
      "~C[0m"))

(defun text-style->ansi (style &key underline)
  "Render a parsed TEXT-STYLE as the SGR sequence for the current color depth,
underlined as well when UNDERLINE is true."
  (nshell.infrastructure.terminal:ansi-style-sequence
   :foreground (nshell.domain.configuration:text-style-foreground style)
   :background (nshell.domain.configuration:text-style-background style)
   :bold (nshell.domain.configuration:text-style-bold style)
   :dim (nshell.domain.configuration:text-style-dim style)
   :italic (nshell.domain.configuration:text-style-italic style)
   :underline (or underline
                  (nshell.domain.configuration:text-style-underline style))
   :reverse (nshell.domain.configuration:text-style-reverse style)))

(defun theme-color->ansi (theme role)
  "Convert a highlight ROLE to its SGR prefix using THEME. A role the theme
does not configure falls back to the fixed 16-color table."
  (let ((style (nshell.domain.configuration:theme-style theme role)))
    (if style
        (text-style->ansi style)
        (format nil (fallback-highlight-control role) #\Esc))))

(defun refined-theme-color->ansi (theme role base)
  "SGR prefix for ROLE, a refinement of BASE. An underlined BASE, such as an
existing path, keeps its underline."
  (multiple-value-bind (style source)
      (nshell.domain.configuration:theme-refined-style theme role base)
    (if (and style (eq source role))
        (let ((base-style (nshell.domain.configuration:theme-style theme base)))
          (text-style->ansi
           style
           :underline (and base-style
                           (nshell.domain.configuration:text-style-underline
                            base-style))))
        (theme-color->ansi theme base))))

(defun %highlight-span-ansi (theme span)
  (let ((base (highlight-span-base span)))
    (if base
        (refined-theme-color->ansi theme (highlight-span-role span) base)
        (theme-color->ansi theme (highlight-span-role span)))))

(defun highlight->ansi (spans input theme)
  "Render highlighted INPUT with THEME colors as ANSI escape sequences. Control
characters in INPUT other than newlines and tabs become visible characters."
  (let ((input (nshell.infrastructure.terminal:terminal-visible-text
                input '(#\Newline #\Tab)))
        (result (make-string-output-stream))
        (pos 0))
    (dolist (span spans)
      ;; Output unhighlighted gap
      (when (> (highlight-span-start span) pos)
        (write-string (subseq input pos (highlight-span-start span)) result))
      ;; Output the span, coloring it only when the theme has a sequence for
      ;; its role -- an empty sequence gets no reset either.
      (let ((prefix (%highlight-span-ansi theme span))
            (text (subseq input (highlight-span-start span) (highlight-span-end span))))
        (if (plusp (length prefix))
            (progn
              (write-string prefix result)
              (write-string text result)
              (nshell.infrastructure.terminal:ansi-reset-style result))
            (write-string text result)))
      (setf pos (highlight-span-end span)))
    ;; Output remaining text
    (when (< pos (length input))
      (write-string (subseq input pos) result))
    (get-output-stream-string result)))
