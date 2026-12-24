;;; Reusable seeded generators for property-based tests of the shell.
;;;
;;; Every generator here is built with MAKE-PBT-GENERATOR (support/pbt), so it
;;; draws only from the cl-weave seeded RNG and carries its own shrink
;;; function.  Use them as CHECK-PROPERTY bindings, or call PBT-SAMPLE to look
;;; at what a generator yields for a seed.  The oracles at the end
;;; (PBT-SEXP-SOURCE-BALANCED-P, PBT-INPUT-STATE-VALID-P, ...) state the
;;; invariants each generator promises, for use in tests of the generators and
;;; of code that consumes their values.

(in-package #:nshell/test)

(defun %pbt-choose (rng items)
  (nth (pbt-random-below rng (length items)) items))

(defun %pbt-produce-from (generator rng)
  (funcall (cl-weave::property-generator-produce (pbt-weave-generator generator))
           rng))

(defun %pbt-list-of (element &key (min-length 0) (max-length 8) (name :pbt-list))
  "Return a generator for lists of MIN-LENGTH..MAX-LENGTH values from the
cl-weave generator ELEMENT.  cl-weave's own GEN-LIST draws the length from the
low bits of its LCG and never offers a list with one element removed; this one
draws the length with PBT-RANDOM-BELOW and shrinks to the shortest list, the
first half, each list with a single element dropped, and each list with one
element shrunk.  Length-reducing candidates respect MIN-LENGTH."
  (assert (<= min-length max-length) (min-length max-length)
          "MIN-LENGTH must be <= MAX-LENGTH.")
  (let ((produce (cl-weave::property-generator-produce element))
        (span (1+ (- max-length min-length))))
    (make-pbt-generator
     (lambda (rng)
       (loop repeat (+ min-length (pbt-random-below rng span))
             collect (funcall produce rng)))
     :shrink (lambda (items)
               (when (and (listp items) (<= min-length (length items) max-length))
                 (let ((count (length items)))
                   (flet ((without (index)
                            (append (subseq items 0 index) (nthcdr (1+ index) items)))
                          (with-item (index item)
                            (append (subseq items 0 index) (list item)
                                    (nthcdr (1+ index) items))))
                     (remove-duplicates
                      (append
                       (when (> count min-length)
                         (list* (subseq items 0 min-length)
                                (subseq items 0 (max min-length (floor count 2)))
                                (loop for index below count collect (without index))))
                       (loop for index below count
                             append (loop for shrunk in (cl-weave::property-shrink-candidates
                                                         element (nth index items))
                                          collect (with-item index shrunk))))
                      :test #'equal :from-end t)))))
     :name name)))

;;; ------------------------------------------------------------------
;;; Shell words
;;; ------------------------------------------------------------------

(defparameter *pbt-quoted-word-characters*
  "abcXYZ019 _-./|;&<>()#~*?[]{}\"\\"
  "Characters a generated quoted word may contain.  Operators, spaces and
quotes are included on purpose: inside quoting they are word text, not syntax.
The alphabet leaves out the single quote, '$', the backquote, '!' and the
newline, so generated words never exercise expansion, history expansion,
single quotes inside single quotes or line continuation.")

(defun %pbt-backslash-safe-p (character)
  (or (alphanumericp character) (find character "_-./")))

(defun %pbt-render-quoted-word (style payload)
  "Render PAYLOAD as one shell word in STYLE (:SINGLE, :DOUBLE or :BACKSLASH).
An empty payload is always the empty single-quoted word."
  (if (zerop (length payload))
      "''"
      (with-output-to-string (out)
        (ecase style
          (:single (write-char #\' out)
           (write-string payload out)
           (write-char #\' out))
          (:double (write-char #\" out)
           (loop for character across payload
                 do (when (find character "\"\\") (write-char #\\ out))
                    (write-char character out))
           (write-char #\" out))
          (:backslash
           (loop for character across payload
                 do (unless (%pbt-backslash-safe-p character) (write-char #\\ out))
                    (write-char character out)))))))

(defun %pbt-parse-quoted-word (text)
  "Invert %PBT-RENDER-QUOTED-WORD: return (values STYLE PAYLOAD), or NIL."
  (when (plusp (length text))
    (let ((last (1- (length text))))
      (case (char text 0)
        (#\' (when (and (> last 0) (char= (char text last) #\'))
               (values :single (subseq text 1 last))))
        (#\" (when (and (> last 0) (char= (char text last) #\"))
               (values :double (%pbt-unescape (subseq text 1 last)))))
        (t (values :backslash (%pbt-unescape text)))))))

(defun %pbt-unescape (text)
  (with-output-to-string (out)
    (loop with index = 0
          while (< index (length text))
          do (when (and (char= (char text index) #\\) (< (1+ index) (length text)))
               (incf index))
             (write-char (char text index) out)
             (incf index))))

(defun gen-shell-quoted-word (&key (min-length 1) (max-length 8))
  "Return a generator for ONE shell word written with quoting: 'single',
\"double\" or backslash-escaped, around MIN-LENGTH..MAX-LENGTH characters that
may include spaces, shell operators, '#', globs and brackets (see
*PBT-QUOTED-WORD-CHARACTERS*: no single quote, '$', backquote, '!' or newline).
The yielded string is source text; the word it denotes is the unquoted payload.
An empty payload (MIN-LENGTH 0) yields ''."
  (let ((span (1+ (- max-length min-length)))
        (alphabet *pbt-quoted-word-characters*))
    (make-pbt-generator
     (lambda (rng)
       (let ((payload (make-string (+ min-length (pbt-random-below rng span)))))
         (dotimes (index (length payload))
           (setf (char payload index)
                 (char alphabet (pbt-random-below rng (length alphabet)))))
         (%pbt-render-quoted-word (%pbt-choose rng '(:single :double :backslash))
                                  payload)))
     :shrink (lambda (text)
               (multiple-value-bind (style payload)
                   (and (stringp text) (%pbt-parse-quoted-word text))
                 (when style
                   (remove text
                           (mapcar (lambda (shorter)
                                     (%pbt-render-quoted-word style shorter))
                                   (%pbt-string-shrinks payload min-length))
                           :test #'string=))))
     :name :shell-quoted-word)))

(defun gen-shell-word-list (&key (min-words 0) (max-words 4) (quoted-probability 0.3))
  "Return a generator for a list of shell word strings (each one source word).
A word is an unquoted GEN-SHELL-WORD word, or with QUOTED-PROBABILITY (0..1) a
GEN-SHELL-QUOTED-WORD word.  Shrinks by dropping words and shrinking each; a
shrunk word stays one valid word (see GEN-SHELL-QUOTED-WORD for its alphabet)."
  (let ((plain (pbt-weave-generator (gen-shell-word :max-length 8)))
        (quoted (pbt-weave-generator (gen-shell-quoted-word)))
        (threshold (round (* 100 quoted-probability))))
    (%pbt-list-of
     (cl-weave::make-property-generator
      :name :shell-word-or-quoted
      :produce (lambda (rng)
                 (if (< (pbt-random-below rng 100) threshold)
                     (funcall (cl-weave::property-generator-produce quoted) rng)
                     (funcall (cl-weave::property-generator-produce plain) rng)))
      ;; Always the quoted-word shrinker: it restores the quoting style, so a
      ;; backslash-escaped word is never cut after its backslash.  An unquoted
      ;; word reads back as a backslash word with nothing to escape.
      :shrink (lambda (text)
                (cl-weave::property-shrink-candidates quoted text)))
     :min-length min-words :max-length max-words :name :shell-word-list)))

(defun gen-shell-command-list (&key (min-lines 0) (max-lines 6)
                                    (min-words 1) (max-words 4))
  "Return a generator for a list of shell command lines, each one a list of
MIN-WORDS..MAX-WORDS unquoted words (see GEN-SHELL-WORD-LIST).  Reuses
%PBT-LIST-OF over GEN-SHELL-WORD-LIST, so shrinking drops whole lines and
shrinks each line by dropping or shrinking its words."
  (%pbt-list-of
   (pbt-weave-generator (gen-shell-word-list :min-words min-words :max-words max-words
                                              :quoted-probability 0))
   :min-length min-lines :max-length max-lines :name :shell-command-list))

;;; ------------------------------------------------------------------
;;; S-expressions
;;; ------------------------------------------------------------------
;;;
;;; A form is a tree of: integers, strings, keywords, symbols interned in
;;; NSHELL/TEST, and proper lists (NIL is the empty list).  Source text is that
;;; tree printed the way an nshell user would type it: lower-case symbols,
;;; strings with the \n \t \\ \" escapes of docs/design/language/L1-lexical.org.

(defparameter *pbt-sexp-symbol-names*
  '("foo" "bar" "baz" "echo" "ls" "cd" "x" "y" "+" "-" "string-append" "list")
  "Symbol and keyword names used by generated S-expressions.")

(defparameter *pbt-sexp-string-characters*
  (concatenate 'string "abcxyz 019()';#|$" (list #\" #\\ #\Newline #\Tab))
  "Characters in generated S-expression strings.  Parentheses, quotes and ';'
are included so that a reader which scans without string awareness fails.")

(defun %pbt-produce-sexp-atom (rng)
  (ecase (pbt-random-below rng 4)
    (0 (- (pbt-random-below rng 1100) 100))
    (1 (let ((text (make-string (pbt-random-below rng 7))))
         (dotimes (index (length text) text)
           (setf (char text index)
                 (char *pbt-sexp-string-characters*
                       (pbt-random-below rng (length *pbt-sexp-string-characters*)))))))
    (2 (intern (string-upcase (%pbt-choose rng *pbt-sexp-symbol-names*)) :keyword))
    (3 (intern (string-upcase (%pbt-choose rng *pbt-sexp-symbol-names*)) :nshell/test))))

(defun %pbt-produce-sexp-form (rng depth max-list-length)
  (if (or (zerop depth) (< (pbt-random-below rng 10) 4))
      (%pbt-produce-sexp-atom rng)
      (loop repeat (pbt-random-below rng (1+ max-list-length))
            collect (%pbt-produce-sexp-form rng (1- depth) max-list-length))))

(defun %pbt-produce-sexp-command-form (rng depth max-list-length)
  "A non-empty list whose head is a symbol, like a command form."
  (cons (intern (string-upcase (%pbt-choose rng *pbt-sexp-symbol-names*)) :nshell/test)
        (loop repeat (pbt-random-below rng (1+ max-list-length))
              collect (%pbt-produce-sexp-form rng (max 0 (1- depth)) max-list-length))))

(defun %pbt-sexp-command-form-p (form)
  (and (consp form) (symbolp (car form)) (not (keywordp (car form))) (car form)))

(defun %pbt-shrink-sexp-form (form top-level-p)
  "Simpler forms: sub-forms hoisted, elements dropped or shrunk, atoms reduced.
A top-level form stays a command form (a list with a symbol head)."
  (typecase form
    (integer (remove form (list 0 (truncate form 2)) :test #'eql))
    (string (%pbt-string-shrinks form 0))
    (list
     (let ((first-index (if top-level-p 1 0)))
       (remove-duplicates
        (remove form
                (append
                 ;; Hoist a child in place of the whole list, or empty it.
                 (unless (or top-level-p (null form))
                   (cons nil (copy-list form)))
                 (loop for index from first-index below (length form)
                       collect (append (subseq form 0 index)
                                       (nthcdr (1+ index) form)))
                 (loop for index from first-index below (length form)
                       append (loop for shrunk in (%pbt-shrink-sexp-form (nth index form) nil)
                                    collect (append (subseq form 0 index)
                                                    (list shrunk)
                                                    (nthcdr (1+ index) form)))))
                :test #'equal)
        :test #'equal)))
    (t nil)))

(defun pbt-render-sexp-form (form)
  "Return the nshell source text for FORM (see the section comment above)."
  (typecase form
    (null "()")
    (integer (format nil "~d" form))
    (string (with-output-to-string (out)
              (write-char #\" out)
              (loop for character across form
                    do (case character
                         (#\" (write-string "\\\"" out))
                         (#\\ (write-string "\\\\" out))
                         (#\Newline (write-string "\\n" out))
                         (#\Tab (write-string "\\t" out))
                         (t (write-char character out))))
              (write-char #\" out)))
    (keyword (format nil ":~a" (string-downcase (symbol-name form))))
    (symbol (string-downcase (symbol-name form)))
    (list (format nil "(~{~a~^ ~})" (mapcar #'pbt-render-sexp-form form)))))

(defun pbt-read-sexp-source (source)
  "Invert PBT-RENDER-SEXP-FORM for generated text.  Return the form, or signal
an error when SOURCE is not text this file produces.  This is not nshell's
reader (use NSHELL.DOMAIN.PARSING:READ-SUBMISSION for that)."
  (let ((index 0))
    (labels ((peek () (and (< index (length source)) (char source index)))
             (skip-space ()
               (loop while (member (peek) '(#\Space #\Newline #\Tab))
                     do (incf index)))
             (read-form ()
               (skip-space)
               (case (peek)
                 (#\( (incf index)
                  (let ((elements '()))
                    (loop (skip-space)
                          (when (eql (peek) #\))
                            (incf index)
                            (return))
                          (push (read-form) elements))
                    (nreverse elements)))
                 (#\" (incf index) (read-string))
                 ((nil) (error "Unexpected end of S-expression source."))
                 (t (read-atom))))
             (read-string ()
               (with-output-to-string (out)
                 (loop for character = (peek)
                       do (incf index)
                          (case character
                            ((nil) (error "Unterminated string."))
                            (#\" (return))
                            (#\\ (let ((escaped (peek)))
                                   (incf index)
                                   (write-char (case escaped (#\n #\Newline) (#\t #\Tab) (t escaped))
                                               out)))
                            (t (write-char character out))))))
             (read-atom ()
               (let* ((start index)
                      (end (or (position-if (lambda (c) (find c '(#\Space #\Newline #\Tab #\( #\))))
                                            source :start start)
                               (length source)))
                      (token (subseq source start end)))
                 (setf index end)
                 (cond ((zerop (length token)) (error "Empty token at ~d." start))
                       ((ignore-errors (parse-integer token)))
                       ((char= (char token 0) #\:)
                        (intern (string-upcase (subseq token 1)) :keyword))
                       (t (intern (string-upcase token) :nshell/test))))))
      (prog1 (read-form)
        (skip-space)
        (when (< index (length source))
          (error "Trailing text after the form at ~d." index))))))

(defun gen-sexp-form (&key (max-depth 3) (max-list-length 4))
  "Return a generator for S-expression data: a non-empty list whose head is a
symbol, followed by up to MAX-LIST-LENGTH arguments nested up to MAX-DEPTH
levels.  Atoms are integers, strings (with parentheses, quotes, ';' and
escapes in them), keywords and symbols in NSHELL/TEST.  Shrinks by hoisting
and dropping sub-forms and reducing atoms."
  (make-pbt-generator
   (lambda (rng) (%pbt-produce-sexp-command-form rng max-depth max-list-length))
   :shrink (lambda (form)
             (when (%pbt-sexp-command-form-p form)
               (%pbt-shrink-sexp-form form t)))
   :name :sexp-form))

(defun gen-sexp-source (&key (max-depth 3) (max-list-length 4))
  "Return a generator for nshell S-expression source text: one balanced,
possibly nested list such as (echo \"a (b\" (+ 1 2) :key), with the shape of
GEN-SEXP-FORM printed by PBT-RENDER-SEXP-FORM.  The text always starts with
'(' so nshell reads it as an S-expression rather than a bare line."
  (make-pbt-generator
   (lambda (rng)
     (pbt-render-sexp-form
      (%pbt-produce-sexp-command-form rng max-depth max-list-length)))
   :shrink (lambda (source)
             (let ((form (and (stringp source)
                              (ignore-errors (pbt-read-sexp-source source)))))
               (when (%pbt-sexp-command-form-p form)
                 (remove source
                         (mapcar #'pbt-render-sexp-form
                                 (%pbt-shrink-sexp-form form t))
                         :test #'string=))))
   :name :sexp-source))

(defun pbt-sexp-source-balanced-p (source)
  "True when SOURCE's parentheses balance outside string literals and never go
negative.  Understands the \\\\ and \\\" escapes inside strings."
  (let ((depth 0) (in-string nil) (escaped nil))
    (loop for character across source
          do (cond (escaped (setf escaped nil))
                   (in-string (case character
                                (#\\ (setf escaped t))
                                (#\" (setf in-string nil))))
                   ((char= character #\") (setf in-string t))
                   ((char= character #\() (incf depth))
                   ((char= character #\))
                    (when (zerop depth) (return-from pbt-sexp-source-balanced-p nil))
                    (decf depth))))
    (and (zerop depth) (not in-string))))

;;; ------------------------------------------------------------------
;;; Key events and sequences
;;; ------------------------------------------------------------------

(defparameter *pbt-chord-key-types*
  (mapcar #'car nshell.presentation::+default-input-dispatch-bindings+)
  "Every non-character key-event type the reducer binds by default, read from
+DEFAULT-INPUT-DISPATCH-BINDINGS+ in packages/feature/repl/src/presentation/input-state-dispatch-data.lisp
(that table holds neither :CHAR nor :PASTE).")

(defparameter *pbt-key-characters*
  (concatenate 'string
               (loop for code from 32 to 126 collect (code-char code))
               "あ漢")
  "Characters carried by generated :CHAR key events.")

(defun pbt-key-event-spec (event)
  "Return EVENT as the list (TYPE CHAR NUMBER DATA), comparable with EQUAL."
  (list (nshell.domain.input:key-event-type event)
        (nshell.domain.input:key-event-char event)
        (nshell.domain.input:key-event-number event)
        (nshell.domain.input:key-event-data event)))

(defun gen-key-event (&key (char-probability 0.6) include-paste-p)
  "Return a generator for one NSHELL.DOMAIN.INPUT:KEY-EVENT.  With
CHAR-PROBABILITY (0..1) it is a :CHAR event carrying a printable character;
otherwise a chord or special key from *PBT-CHORD-KEY-TYPES* (Enter, Tab,
Backspace, arrows, Ctrl/Alt chords).  INCLUDE-PASTE-P also yields :PASTE
events whose data is (:TEXT string).  Shrinks toward the character event for #\\a."
  (let ((threshold (round (* 100 char-probability)))
        (simplest (nshell.domain.input:make-key-event :char #\a)))
    (make-pbt-generator
     (lambda (rng)
       (let ((roll (pbt-random-below rng 100)))
         (cond ((< roll threshold)
                (nshell.domain.input:make-key-event
                 :char (char *pbt-key-characters*
                             (pbt-random-below rng (length *pbt-key-characters*)))))
               ((and include-paste-p (< roll (+ threshold (floor (- 100 threshold) 5))))
                (nshell.domain.input:make-key-event
                 :paste nil nil
                 (list :text (%pbt-produce-from (gen-prompt-text :max-length 6) rng))))
               (t (nshell.domain.input:make-key-event
                   (%pbt-choose rng *pbt-chord-key-types*))))))
     :shrink (lambda (event)
               (when (and (plusp threshold)
                          (nshell.domain.input:key-event-p event))
                 (unless (equal (pbt-key-event-spec event)
                                (pbt-key-event-spec simplest))
                   (list simplest))))
     :name :key-event)))

(defun gen-key-sequence (&key (min-length 0) (max-length 12)
                              (char-probability 0.6) include-paste-p)
  "Return a generator for a list of MIN-LENGTH..MAX-LENGTH key events from
GEN-KEY-EVENT, as the line editor's reducer (NSHELL.PRESENTATION:REDUCE-INPUT-STATE)
receives them.  Shrinks by dropping events and simplifying each."
  (%pbt-list-of
   (pbt-weave-generator (gen-key-event :char-probability char-probability
                                       :include-paste-p include-paste-p))
   :min-length min-length :max-length max-length :name :key-sequence))

;;; ------------------------------------------------------------------
;;; Line-editor input state
;;; ------------------------------------------------------------------

(defun pbt-input-state-spec (state)
  "Return STATE's generated fields as (BUFFER CURSOR-POS KILL-RING SUGGESTION)."
  (list (nshell.presentation:input-state-buffer state)
        (nshell.presentation:input-state-cursor-pos state)
        (nshell.presentation:input-state-kill-ring state)
        (nshell.presentation:input-state-suggestion state)))

(defun pbt-input-state-valid-p (state)
  "True when STATE is an INPUT-STATE with a string buffer, a cursor within
[0, length of buffer], a list of strings for the kill ring, and a suggestion
that is NIL or a string."
  (and (nshell.presentation:input-state-p state)
       (destructuring-bind (buffer cursor kill-ring suggestion)
           (pbt-input-state-spec state)
         (and (stringp buffer)
              (integerp cursor)
              (<= 0 cursor (length buffer))
              (listp kill-ring)
              (every #'stringp kill-ring)
              (or (null suggestion) (stringp suggestion))))))

(defun %pbt-make-input-state (buffer cursor kill-ring suggestion)
  (nshell.presentation:make-input-state
   :buffer buffer :cursor-pos cursor :kill-ring kill-ring :suggestion suggestion))

(defun gen-input-state (&key (max-length 24) (cjk-probability 0.15) multiline-p
                             (max-kill-ring 3) (suggestion-probability 0.3))
  "Return a generator for valid line-editor states (NSHELL.PRESENTATION
INPUT-STATE in insert mode, every other field at its default).  The buffer is
0..MAX-LENGTH characters of prompt text, with CJK-PROBABILITY of wide
characters and, when MULTILINE-P, newlines.  The cursor is uniformly within
[0, length].  The kill ring holds 0..MAX-KILL-RING non-empty strings.  With
SUGGESTION-PROBABILITY the cursor sits at the end of the buffer and a
non-empty suggestion follows it.  Never yields an out-of-range cursor, and
shrinks keep that guarantee."
  (let* ((text (pbt-weave-generator
                (gen-prompt-text :max-length max-length
                                 :cjk-probability cjk-probability)))
         (suggestion-text (pbt-weave-generator
                           (gen-prompt-text :min-length 1 :max-length 8)))
         (suggestion-threshold (round (* 100 suggestion-probability)))
         (allow-nil-suggestion (< suggestion-threshold 100)))
    (make-pbt-generator
     (lambda (rng)
       (let* ((buffer (let ((raw (%pbt-produce-from text rng)))
                        (if multiline-p
                            (map 'string
                                 (lambda (character)
                                   (if (zerop (pbt-random-below rng 8))
                                       #\Newline
                                       character))
                                 raw)
                            raw)))
              (suggested-p (< (pbt-random-below rng 100) suggestion-threshold))
              (cursor (if suggested-p
                          (length buffer)
                          (pbt-random-below rng (1+ (length buffer)))))
              (kill-ring (loop repeat (pbt-random-below rng (1+ max-kill-ring))
                               collect (%pbt-produce-from
                                        suggestion-text rng))))
         (%pbt-make-input-state buffer cursor kill-ring
                                (when suggested-p
                                  (%pbt-produce-from suggestion-text rng)))))
     :shrink (lambda (state)
               (when (pbt-input-state-valid-p state)
                 (destructuring-bind (buffer cursor kill-ring suggestion)
                     (pbt-input-state-spec state)
                   (let ((candidates '()))
                     (when (and allow-nil-suggestion suggestion)
                       (push (list buffer cursor kill-ring nil) candidates))
                     (when kill-ring
                       (push (list buffer cursor nil suggestion) candidates)
                       (when (rest kill-ring)
                         (push (list buffer cursor (list (first kill-ring)) suggestion)
                               candidates)))
                     (when (and allow-nil-suggestion (plusp cursor))
                       (push (list buffer 0 kill-ring nil) candidates))
                     (dolist (shorter (%pbt-string-shrinks buffer 0))
                       (push (list shorter (min cursor (length shorter)) kill-ring
                                   (when (and suggestion (>= cursor (length shorter)))
                                     suggestion))
                             candidates))
                     (mapcar (lambda (parts) (apply #'%pbt-make-input-state parts))
                             (remove (list buffer cursor kill-ring suggestion)
                                     (nreverse candidates) :test #'equal))))))
     :name :input-state)))

;;; ------------------------------------------------------------------
;;; Line-editor sessions
;;; ------------------------------------------------------------------

(defparameter *pbt-line-editor-vi-keys*
  "hjklwbeWBE0^$fFtTrRvxXdDcCyYpPsSiaIAoOuJ.;,~%gG#/"
  "Characters that are commands in vi normal or visual mode.")

(defparameter *pbt-line-editor-text-keys*
  "abcelprst -./_$~'\"\\()[]{}|;&#あ"
  "Characters typed as text, with the ones that open quotes, forms and comments.")

(defparameter *pbt-line-editor-named-keys*
  '(:escape :enter :tab :shift-tab :ctrl-r :ctrl-c :ctrl-s :ctrl-g
    :backspace :delete :home :end :ctrl-a :ctrl-b :ctrl-e :ctrl-f :ctrl-k
    :ctrl-u :ctrl-w :ctrl-y :ctrl-underscore :alt-hash :alt-y :alt-t :alt-u
    :alt-l :alt-c :alt-s :alt-r :alt-d :alt-b :alt-f :alt-backspace
    :alt-left :alt-right :ctrl-left :ctrl-right :alt-up :alt-down :ctrl-up
    :ctrl-down :shift-left :shift-right :paste-word :paste-pairs :paste-lines)
  "Named keys other than the arrows.  A :PASTE- name is a bracketed paste.")

(defparameter *pbt-line-editor-huge-counts*
  (list "999999999" (make-string 25 :initial-element #\9))
  "Vi counts that a loop over the count cannot finish.")

(defparameter *pbt-line-editor-words*
  '("echo" "a" "al" "alp" "s" "src/" "src/m" "--a" "foo" "12" "'a b'" "\"a b\""
    "a\\ b" "(echo" "al)" "|" ";" "$HO" "#x" "漢字")
  "Words that generated start lines are made of.")

(defun %pbt-line-editor-cursor-limit (mode buffer)
  (if (eq mode :vi-command)
      (max 0 (1- (length buffer)))
      (length buffer)))

(defun pbt-line-editor-session-valid-p (session)
  "True when SESSION is a list (MODE BUFFER CURSOR KEYS) as GEN-LINE-EDITOR-SESSION
describes it."
  (and (listp session)
       (= 4 (length session))
       (destructuring-bind (mode buffer cursor keys) session
         (and (member mode '(:plain :insert :vi-command))
              (stringp buffer)
              (integerp cursor)
              (<= 0 cursor (%pbt-line-editor-cursor-limit mode buffer))
              (consp keys)
              (every (lambda (key)
                       (or (characterp key) (keywordp key)
                           (and (stringp key) (plusp (length key)))))
                     keys)))))

(defun %pbt-produce-line-editor-key (rng)
  (flet ((character-of (characters)
           (char characters (pbt-random-below rng (length characters)))))
    (let ((roll (pbt-random-below rng 100)))
      (cond ((< roll 38) (character-of *pbt-line-editor-vi-keys*))
            ((< roll 46) (character-of "0123456789"))
            ((< roll 58) (%pbt-choose rng '(:up :down :left :right)))
            ((< roll 66) (%pbt-choose rng '(:tab :escape :ctrl-r :ctrl-c :enter)))
            ((< roll 80) (%pbt-choose rng *pbt-line-editor-named-keys*))
            ((< roll 82) (%pbt-choose rng *pbt-line-editor-huge-counts*))
            (t (character-of *pbt-line-editor-text-keys*))))))

(defun %pbt-produce-line-editor-line (rng)
  (with-output-to-string (out)
    (loop for index below (pbt-random-below rng 6)
          do (when (plusp index)
               (write-char (if (zerop (pbt-random-below rng 10)) #\Newline #\Space)
                           out))
             (write-string (%pbt-choose rng *pbt-line-editor-words*) out))))

(defun gen-line-editor-session (&key (max-keys 40))
  "Return a generator for a line-editing session (MODE BUFFER CURSOR KEYS).
MODE is :PLAIN (vi keys off), :INSERT or :VI-COMMAND (vi keys on).  KEYS holds
1..MAX-KEYS items: a character, a keyword naming a key, or a string of digits
typed one by one as a huge count.  Shrinks by dropping keys and shortening the
line; every candidate has fewer keys or a shorter line."
  (let ((keys-generator
          (pbt-weave-generator
           (%pbt-list-of (cl-weave::make-property-generator
                          :name :line-editor-key
                          :produce #'%pbt-produce-line-editor-key
                          :shrink (constantly nil))
                         :min-length 1 :max-length max-keys
                         :name :line-editor-keys))))
    (make-pbt-generator
     (lambda (rng)
       (let* ((mode (%pbt-choose rng '(:plain :insert :vi-command :vi-command)))
              (buffer (%pbt-produce-line-editor-line rng))
              (cursor (pbt-random-below
                       rng (1+ (%pbt-line-editor-cursor-limit mode buffer)))))
         (list mode buffer cursor
               (funcall (cl-weave::property-generator-produce keys-generator) rng))))
     :shrink (lambda (session)
               (when (pbt-line-editor-session-valid-p session)
                 (destructuring-bind (mode buffer cursor keys) session
                   (append
                    (loop for fewer in (cl-weave::property-shrink-candidates
                                        keys-generator keys)
                          when (< (length fewer) (length keys))
                            collect (list mode buffer cursor fewer))
                    (loop for shorter in (%pbt-string-shrinks buffer 0)
                          collect (list mode shorter
                                        (min cursor
                                             (%pbt-line-editor-cursor-limit mode shorter))
                                        keys))))))
     :name :line-editor-session)))

;;; ------------------------------------------------------------------
;;; Machine output text
;;; ------------------------------------------------------------------

(defparameter *pbt-output-text-characters*
  (concatenate 'string
               "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
               " .,:;()[]{}<>/\"'`~!@#$%^&*-_=+|\\?"
               "あいうえお漢字")
  "Printable single-width and wide characters in generated machine output.
The ellipsis '…' is left out on purpose so the truncation marker \"… N units
omitted …\" is the only occurrence of '…' in generated text.")

(defparameter *pbt-output-text-control-characters*
  (coerce (list #\Newline #\Tab #\Return #\Escape
                (code-char #x00) (code-char #x07) (code-char #x08)
                (code-char #x7f) (code-char #x85) (code-char #x9b))
          'string)
  "Control characters in generated machine output.  The newline and tab are
the ones cleaning keeps; CR, ESC and the C0/C1 controls are the ones it removes
or interprets.")

(defun gen-output-text (&key (min-length 0) (max-length 24)
                             (control-probability 0.3))
  "Return a generator for arbitrary captured output: printable ASCII and wide
characters mixed, with CONTROL-PROBABILITY (0..1) of a control character from
*PBT-OUTPUT-TEXT-CONTROL-CHARACTERS* (newline, tab, CR, ESC and C0/C1
controls).  Shrinks to shorter strings of the same alphabets, never below
MIN-LENGTH."
  (let ((span (1+ (- max-length min-length)))
        (printable-size (length *pbt-output-text-characters*))
        (control-size (length *pbt-output-text-control-characters*))
        (threshold (round (* 100 control-probability))))
    (make-pbt-generator
     (lambda (rng)
       (let ((text (make-string (+ min-length (pbt-random-below rng span)))))
         (dotimes (index (length text) text)
           (setf (char text index)
                 (if (< (pbt-random-below rng 100) threshold)
                     (char *pbt-output-text-control-characters*
                           (pbt-random-below rng control-size))
                     (char *pbt-output-text-characters*
                           (pbt-random-below rng printable-size)))))))
     :shrink (lambda (text)
               (when (stringp text)
                 (%pbt-string-shrinks text min-length)))
     :name :output-text)))
