;;; Tests for the reusable generators of support/pbt-generators.  None of them
;;; depends on the default seed: each binds CL-WEAVE:*PROPERTY-SEED* or passes
;;; a seed, so CL_WEAVE_PROPERTY_SEED may be set when this file runs.  The seed
;;; contract checks are shared with test-pbt-foundation.lisp, which is loaded
;;; first.

(in-package #:nshell/test)

(defun pbt-generators-cases ()
  "Each entry is (NAME GENERATOR PROJECTION), like PBT-FOUNDATION-GENERATOR-CASES."
  (list (list "shell-quoted-word" (gen-shell-quoted-word) #'identity)
        (list "shell-word-list" (gen-shell-word-list) #'identity)
        (list "shell-command-list" (gen-shell-command-list) #'identity)
        (list "sexp-form" (gen-sexp-form) #'identity)
        (list "sexp-source" (gen-sexp-source) #'identity)
        (list "key-event" (gen-key-event :include-paste-p t) #'pbt-key-event-spec)
        (list "key-sequence" (gen-key-sequence :include-paste-p t)
              (lambda (events) (mapcar #'pbt-key-event-spec events)))
        (list "input-state" (gen-input-state :multiline-p t) #'pbt-input-state-spec)
        (list "output-text" (gen-output-text) #'identity)
        (list "line-editor-session" (gen-line-editor-session) #'identity)))

(defun pbt-generators-tokenize (text)
  (let ((result (nshell.domain.parsing:tokenize text)))
    (values (nshell.domain.parsing:tokenization-result-tokens result)
            (nshell.domain.parsing:tokenization-result-incomplete-p result))))

(defun pbt-generators-word-valid-p (word)
  "True when WORD, written after echo, is one complete word whose value is the
payload %PBT-PARSE-QUOTED-WORD reads from it."
  (multiple-value-bind (tokens incomplete-p)
      (pbt-generators-tokenize (format nil "echo ~a" word))
    (and (= (length tokens) 2)
         (not incomplete-p)
         (let ((token (second tokens)))
           (and (eq (nshell.domain.parsing:token-type token) :word)
                (string= (nshell.domain.parsing:token-value token)
                         (nth-value 1 (%pbt-parse-quoted-word word))))))))

(describe "pbt-generators-seeding"
  (it "pbt-same-seed-yields-the-same-values-for-every-domain-generator"
    (pbt-foundation-expect-reproducible (pbt-generators-cases)))

  (it "pbt-different-seeds-yield-different-values-for-every-domain-generator"
    (pbt-foundation-expect-seeds-differ (pbt-generators-cases)))

  (it "pbt-domain-generators-do-not-read-the-global-random-state"
    (pbt-foundation-expect-global-random-state-ignored (pbt-generators-cases))))

(describe "pbt-generators"
  (it "pbt-shell-quoted-words-are-single-words-with-the-quoted-text"
    "Operators, spaces and globs inside quoting stay part of one word."
    (check-property (:trials 100)
        ((word (gen-shell-quoted-word :min-length 1 :max-length 8)))
      (pbt-generators-word-valid-p word)))

  (it "pbt-shell-quoted-word-shrinks-stay-valid-quoted-words"
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-shell-quoted-word)))))
      (check-property (:trials 50) ((word (gen-shell-quoted-word)))
        (every (lambda (candidate)
                 (multiple-value-bind (tokens incomplete-p)
                     (pbt-generators-tokenize (format nil "echo ~a" candidate))
                   (and (= (length tokens) 2) (not incomplete-p))))
               (funcall shrink word)))))

  (it "pbt-shell-word-list-respects-its-bounds"
    (check-property (:trials 100) ((words (gen-shell-word-list :min-words 1 :max-words 4)))
      (and (<= 1 (length words) 4)
           (every (lambda (word) (and (stringp word) (plusp (length word)))) words))))

  (it "pbt-shell-command-list-respects-its-bounds-and-shrinks-within-them"
    ;; A draw is a list of 1..6 lines; each line is a list of 1..4 unquoted words.
    (let ((samples (pbt-sample (gen-shell-command-list :min-lines 1 :max-lines 6)
                               50 :seed 1)))
      (expect (every (lambda (lines)
                       (and (<= 1 (length lines) 6)
                            (every (lambda (words)
                                     (and (listp words)
                                          (<= 1 (length words) 4)
                                          (every #'stringp words)))
                                   lines)))
                     samples)
              :to-be-truthy))
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator
                    (gen-shell-command-list :min-lines 1 :max-lines 6)))))
      (check-property (:trials 50)
          ((lines (gen-shell-command-list :min-lines 1 :max-lines 6)))
        (every (lambda (candidate)
                 (and (<= 1 (length candidate) 6)
                      (every (lambda (words)
                               (and (listp words)
                                    (<= 1 (length words) 4)
                                    (every #'stringp words)))
                             candidate)))
               (funcall shrink lines)))))

  (it "pbt-shell-command-list-shrinks-by-dropping-a-line-and-shrinking-a-line"
    (let* ((shrink (cl-weave::property-generator-shrink
                    (pbt-weave-generator
                     (gen-shell-command-list :min-lines 1 :max-lines 6))))
           (lines '(("aa" "bb") ("cc" "dd") ("ee" "ff")))
           (candidates (funcall shrink lines)))
      (expect candidates :to-be-truthy)
      (expect (member '(("cc" "dd") ("ee" "ff")) candidates :test #'equal)
              :to-be-truthy)
      (expect (some (lambda (candidate)
                      (some (lambda (words) (< (length words) 2)) candidate))
                    candidates)
              :to-be-truthy)))

  (it "pbt-quoted-word-alphabet-leaves-out-expansion-characters"
    "The docstring of *PBT-QUOTED-WORD-CHARACTERS* states these exclusions."
    (let ((excluded (list #\' #\$ #\` #\! #\Newline)))
      (expect (find-if (lambda (character) (member character excluded))
                       *pbt-quoted-word-characters*)
              :to-be-falsy)
      (check-property (:trials 100) ((word (gen-shell-quoted-word :max-length 8)))
        (notany (lambda (character) (member character excluded))
                (nth-value 1 (%pbt-parse-quoted-word word))))))

  (it "pbt-shell-word-list-shrinks-keep-every-word-valid"
    "A shrunk backslash word is never cut after its backslash (ab\\;cd must not become ab\\)."
    (let* ((shrink (cl-weave::property-generator-shrink
                    (pbt-weave-generator (gen-shell-word-list))))
           (words (list "ab\\;cd" "plain.word" "'a b'" "\"x\\\" y\""))
           (candidates (funcall shrink words)))
      (expect (every #'pbt-generators-word-valid-p words) :to-be-truthy)
      (expect (some (lambda (candidate) (member "ab\\;c" candidate :test #'string=))
                    candidates)
              :to-be-truthy)
      (dolist (candidate candidates)
        (expect (list candidate (every #'pbt-generators-word-valid-p candidate))
                :to-equal (list candidate t))))
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-shell-word-list :quoted-probability 0.7)))))
      (check-property (:trials 100)
          ((words (gen-shell-word-list :min-words 1 :quoted-probability 0.7)))
        (every (lambda (candidate) (every #'pbt-generators-word-valid-p candidate))
               (funcall shrink words)))))

  (it "pbt-list-generators-shrink-by-dropping-a-single-element"
    (flet ((shrinks-of (generator list)
             (funcall (cl-weave::property-generator-shrink
                       (pbt-weave-generator generator))
                      list)))
      (let ((word-candidates (shrinks-of (gen-shell-word-list) '("aa" "bb" "cc"))))
        (dolist (dropped '(("bb" "cc") ("aa" "cc") ("aa" "bb")))
          (expect (list dropped (and (member dropped word-candidates :test #'equal) t))
                  :to-equal (list dropped t))))
      (let* ((events (list (nshell.domain.input:make-key-event :char #\a)
                           (nshell.domain.input:make-key-event :enter)
                           (nshell.domain.input:make-key-event :tab)))
             (candidate-specs (mapcar (lambda (candidate)
                                        (mapcar #'pbt-key-event-spec candidate))
                                      (shrinks-of (gen-key-sequence) events)))
             (specs (mapcar #'pbt-key-event-spec events)))
        (dolist (index '(0 1 2))
          (let ((dropped (append (subseq specs 0 index) (nthcdr (1+ index) specs))))
            (expect (list dropped (and (member dropped candidate-specs :test #'equal) t))
                    :to-equal (list dropped t)))))
      ;; Dropping must not go below the minimum length.
      (expect (some (lambda (candidate) (< (length candidate) 3))
                    (shrinks-of (gen-shell-word-list :min-words 3) '("aa" "bb" "cc")))
              :to-be-falsy)
      (expect (some (lambda (candidate) (< (length candidate) 3))
                    (shrinks-of (gen-key-sequence :min-length 3)
                                (loop repeat 3 collect (nshell.domain.input:make-key-event :tab))))
              :to-be-falsy)))

  (it "pbt-sexp-source-is-balanced-source-that-nshell-reads"
    "Generated text starts with '(', balances outside strings, and the real reader returns one form."
    (check-property (:trials 100) ((source (gen-sexp-source :max-depth 4)))
      (and (char= (char source 0) #\()
           (pbt-sexp-source-balanced-p source)
           (= 1 (length (nshell.domain.parsing:read-submission
                         source :reader-context :sexp))))))

  (it "pbt-sexp-source-round-trips-through-its-form"
    (check-property (:trials 100) ((form (gen-sexp-form :max-depth 4)))
      (and (consp form)
           (equal form (pbt-read-sexp-source (pbt-render-sexp-form form))))))

  (it "pbt-sexp-source-shrinks-stay-balanced-and-readable"
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-sexp-source :max-depth 4)))))
      (check-property (:trials 50) ((source (gen-sexp-source :max-depth 4)))
        (every (lambda (candidate)
                 (and (char= (char candidate 0) #\()
                      (pbt-sexp-source-balanced-p candidate)
                      (string/= candidate source)
                      (= 1 (length (nshell.domain.parsing:read-submission
                                    candidate :reader-context :sexp)))))
               (funcall shrink source)))))

  (it "pbt-sexp-balance-check-ignores-parentheses-inside-strings"
    (expect (pbt-sexp-source-balanced-p "(echo \"a (b\" (c))") :to-equal t)
    (expect (pbt-sexp-source-balanced-p "(echo \"a \\\" )\")") :to-equal t)
    (expect (pbt-sexp-source-balanced-p "(echo (c)") :to-be-falsy)
    (expect (pbt-sexp-source-balanced-p "(echo))(") :to-be-falsy))

  (it "pbt-chord-key-types-are-every-default-binding-and-all-get-generated"
    (let ((bound (mapcar #'car nshell.presentation::+default-input-dispatch-bindings+)))
      (expect *pbt-chord-key-types* :to-equal bound)
      (expect (intersection '(:char :paste) *pbt-chord-key-types*) :to-be-falsy)
      (expect (length (remove-duplicates *pbt-chord-key-types*))
              :to-equal (length *pbt-chord-key-types*))
      (let ((generated (mapcar #'nshell.domain.input:key-event-type
                               (pbt-sample (gen-key-event :char-probability 0)
                                           3000 :seed 1))))
        (expect (set-difference *pbt-chord-key-types* generated) :to-be-falsy))))

  (it "pbt-key-sequences-are-real-key-events-the-reducer-accepts"
    (let ((bound (mapcar #'car nshell.presentation::+default-input-dispatch-bindings+)))
      (check-property (:trials 100)
          ((events (gen-key-sequence :min-length 1 :max-length 10 :include-paste-p t)))
        (and (<= 1 (length events) 10)
             (every (lambda (event)
                      (and (nshell.domain.input:key-event-p event)
                           (let ((type (nshell.domain.input:key-event-type event))
                                 (char (nshell.domain.input:key-event-char event)))
                             (case type
                               (:char (and (characterp char) (graphic-char-p char)))
                               (:paste (listp (nshell.domain.input:key-event-data event)))
                               (t (member type bound))))))
                    events)))))

  (it "pbt-key-sequences-keep-the-reducer-state-valid"
    "A generated state fed any generated key sequence keeps a valid cursor."
    (check-property (:trials 100)
        ((state (gen-input-state :max-length 16))
         (events (gen-key-sequence :max-length 8)))
      (let ((current state))
        (dolist (event events (pbt-input-state-valid-p current))
          (setf current (nshell.presentation:reduce-input-state current event))
          (unless (pbt-input-state-valid-p current)
            (return nil))))))

  (it "pbt-input-states-are-always-valid"
    "The cursor is within the buffer and the kill ring and suggestion have the right types."
    (check-property (:trials 200)
        ((state (gen-input-state :max-length 12 :multiline-p t :max-kill-ring 4)))
      (and (pbt-input-state-valid-p state)
           (destructuring-bind (buffer cursor kill-ring suggestion)
               (pbt-input-state-spec state)
             (and (<= (length buffer) 12)
                  (<= (length kill-ring) 4)
                  (every #'plusp (mapcar #'length kill-ring))
                  (or (null suggestion)
                      (and (plusp (length suggestion))
                           (= cursor (length buffer)))))))))

  (it "pbt-input-state-covers-empty-buffers-mid-cursors-suggestions-and-kill-rings"
    "The generator reaches the interesting corners, not only the middle."
    (let ((states (pbt-sample (gen-input-state :max-length 6) 400 :seed 1)))
      (flet ((some-state (predicate)
               (some (lambda (state) (funcall predicate (pbt-input-state-spec state)))
                     states)))
        (expect (some-state (lambda (spec) (zerop (length (first spec))))) :to-be-truthy)
        (expect (some-state (lambda (spec) (< 0 (second spec) (length (first spec)))))
                :to-be-truthy)
        (expect (some-state #'third) :to-be-truthy)
        (expect (some-state #'fourth) :to-be-truthy))))

  (it "pbt-input-state-shrinks-stay-valid-and-simpler"
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-input-state :multiline-p t)))))
      (check-property (:trials 100) ((state (gen-input-state :multiline-p t)))
        (every (lambda (candidate)
                 (and (pbt-input-state-valid-p candidate)
                      (not (equal (pbt-input-state-spec candidate)
                                  (pbt-input-state-spec state)))))
               (funcall shrink state)))))

  (it "pbt-key-event-shrinks-stay-within-the-generators-settings"
    "With char-probability 0 the shrinker never proposes a :char event."
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-key-event :char-probability 0 :include-paste-p t)))))
      (check-property (:trials 100)
          ((event (gen-key-event :char-probability 0 :include-paste-p t)))
        (every (lambda (candidate)
                 (not (eq (nshell.domain.input:key-event-type candidate) :char)))
               (funcall shrink event)))))

  (it "pbt-key-sequence-shrinks-stay-within-char-probability-zero"
    "With char-probability 0 no shrunk key sequence contains a :char event."
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-key-sequence :char-probability 0 :min-length 1 :include-paste-p t)))))
      (check-property (:trials 50)
          ((events (gen-key-sequence :char-probability 0 :min-length 1 :include-paste-p t)))
        (every (lambda (candidate)
                 (every (lambda (event)
                          (not (eq (nshell.domain.input:key-event-type event) :char)))
                        candidate))
               (funcall shrink events)))))

  (it "pbt-input-state-shrinks-stay-within-suggestion-probability-one"
    "With suggestion-probability 1 the shrinker never proposes a nil-suggestion state."
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-input-state :suggestion-probability 1)))))
      (check-property (:trials 100)
          ((state (gen-input-state :suggestion-probability 1)))
        (every (lambda (candidate)
                 (destructuring-bind (buffer cursor kill-ring suggestion)
                     (pbt-input-state-spec candidate)
                   (declare (ignore kill-ring))
                   (and (stringp suggestion)
                        (plusp (length suggestion))
                        (= cursor (length buffer)))))
               (funcall shrink state)))))

  (it "pbt-output-text-stays-within-its-alphabets-and-reaches-all-kinds"
    "Generated output text is strings over the two alphabets that cover printable, wide and control characters."
    (flet ((in-alphabet-p (char)
             (or (find char *pbt-output-text-characters*)
                 (find char *pbt-output-text-control-characters*))))
      (let ((samples (pbt-sample (gen-output-text :max-length 24 :control-probability 0.4)
                                 1000 :seed 3)))
        (expect (every (lambda (text) (every #'in-alphabet-p text)) samples)
                :to-be-truthy)
        (expect (some (lambda (text)
                        (some (lambda (char)
                                (and (graphic-char-p char) (<= (char-code char) 127)))
                              text))
                      samples)
                :to-be-truthy)
        (expect (some (lambda (text) (find (code-char #x3042) text)) samples)
                :to-be-truthy)
        (expect (some (lambda (text) (find #\Newline text)) samples) :to-be-truthy)
        (expect (some (lambda (text) (find #\Tab text)) samples) :to-be-truthy)
        (expect (some (lambda (text) (find #\Return text)) samples) :to-be-truthy)
        (expect (some (lambda (text) (find #\Escape text)) samples) :to-be-truthy))))

  (it "pbt-output-text-shrinks-stay-within-the-alphabets-and-min-length"
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-output-text :min-length 1)))))
      (let ((input "abcdef"))
        (expect (some (lambda (candidate)
                        (< (length candidate) (length input)))
                      (funcall shrink input))
                :to-be-truthy))
      (check-property (:trials 50)
          ((text (gen-output-text :min-length 1 :max-length 16)))
        (every (lambda (candidate)
                 (and (>= (length candidate) 1)
                      (every (lambda (char)
                               (or (find char *pbt-output-text-characters*)
                                   (find char *pbt-output-text-control-characters*)))
                             candidate)))
               (funcall shrink text))))))

;;; ------------------------------------------------------------------
;;; Line-editor fuzz
;;; ------------------------------------------------------------------
;;;
;;; LINE-EDITOR-FUZZ presses generated keys through the reducer and through the
;;; REPL handlers that change the line: history recall, Ctrl-R results and
;;; completion.  scripts/daily-fuzz.py runs it every day.  Candidates come from
;;; a fixed table instead of PATH and the file system, and a suggestion comes
;;; from the history only, so a seed always gives the same run.

(defparameter *line-editor-key-seconds* 10
  "How long one key may take.")

(defparameter *line-editor-longest-line* 256
  "A session ends once its line is longer, so that a slow key is a defect rather
than a long line.")

(defparameter *line-editor-shrink-replays* '(:slow 20 :other 500)
  "How many shrunk sessions may be replayed.  A slow one takes the whole limit.")

(defparameter *line-editor-fixed-history* '("echo a1" "echo b2" "echo c3"))

(defparameter *line-editor-fuzz-history*
  (list "echo a1" "ls -la src/" (format nil "echo one~%echo two") "alpha beta"
        "echo '漢字 b'" "echo c3"))

(defparameter *line-editor-candidates*
  (loop for (text kind) in '(("alpha" :command) ("alpine" :command) ("alto" :command)
                             ("echo" :command) ("src/" :directory)
                             ("src/main.lisp" :file) ("src/notes one.txt" :file)
                             ("漢字.txt" :file) ("--all" :option)
                             ("--almost-all" :option) ("$HOME" :variable))
        collect (nshell.domain.completion:make-candidate text :kind kind)))

(defparameter *line-editor-fixed-sessions*
  `(;; An arrow while f waits for its character keeps the wait.
    ((:vi-command "echo abc xbz" 0 (#\v #\f :up #\c)) ("echo abc xbz" 1 :vi-visual))
    ;; One u per change after replace mode.
    ((:vi-command "echo abz" 7 (#\R #\q #\w :left :left #\z :escape #\u #\u))
     ("echo abz" 7 :vi-command))
    ;; A count before k and j.
    ((:vi-command "" 0 (#\2 #\k)) ("echo b2" 6 :vi-command))
    ((:vi-command "" 0 (#\k #\2 #\k)) ("echo a1" 6 :vi-command))
    ((:vi-command "" 0 (#\9 #\k)) ("echo a1" 6 :vi-command))
    ((:vi-command "" 0 (#\k #\k #\2 #\j)) ("" 0 :vi-command))
    ;; Completion before other words: accepted, cancelled, cancelled after the
    ;; common prefix was added, and with the cursor inside the word.
    ((:plain "alp tail" 3 (:tab :tab :enter)) ("alpha tail" 6 :insert))
    ((:plain "alp tail" 3 (:tab :tab :escape)) ("alp tail" 3 :insert))
    ((:plain "a tail" 1 (:tab :tab :escape)) ("al tail" 2 :insert))
    ((:plain "ech tail" 2 (:tab)) ("echo tail" 5 :insert))
    ;; Counts that a loop over the count cannot finish.
    ,@(loop for count in *pbt-line-editor-huge-counts*
            append (loop for keys in '((#\k) (#\l) (#\h) (#\w) (#\b) (#\e) (#\g #\e)
                                       (#\x) (#\~) (#\S) (#\d #\w) (#\c #\w))
                         collect `((:vi-command "foo bar baz" 4 (,count ,@keys)) nil))
            collect `((:vi-command "foo bar baz" 4 (#\x ,count #\.)) nil)
            collect `((:vi-command "foo bar baz" 4 (,count #\d ,count #\w)) nil)))
  "Entries (SESSION EXPECTED).  EXPECTED is the final (BUFFER CURSOR MODE), or NIL
when only the properties are checked.")

(defvar *line-editor-asked* nil
  "What the current key's request for candidates returned: (CANDIDATES BUFFER
CURSOR), with the line after the common prefix was added.  NIL without one.")

(defvar *line-editor-open-list* nil
  "While a completion list is open, (HEAD TAIL BASE-BUFFER BASE-CURSOR): the text
around the completed word and the line that cancelling returns to.  BASE-CURSOR
is NIL when it is not known.")

(defun %line-editor-line (state)
  (list (copy-seq (nshell.presentation:input-state-buffer state))
        (nshell.presentation:input-state-cursor-pos state)
        (nshell.presentation:input-state-mode state)))

(defun %line-editor-matching-candidates (word)
  (flet ((matching (test)
           (remove-if-not (lambda (candidate)
                            (funcall test (nshell.domain.completion:candidate-text candidate)))
                          *line-editor-candidates*)))
    (or (matching (lambda (text)
                    (and (<= (length word) (length text))
                         (string= word text :end2 (length word)))))
        (matching (lambda (text)
                    (nshell.presentation::%completion-subsequence-p word text))))))

(defun %line-editor-refresh-completion (state)
  "Stands in for %REFRESH-COMPLETION-SESSION-STATE with a fixed candidate table."
  (let* ((buffer (nshell.presentation:input-state-buffer state))
         (cursor (nshell.presentation:input-state-cursor-pos state))
         (word (nshell.presentation::completion-token-context-raw-token
                (nshell.presentation::%completion-token-context buffer cursor)))
         (candidates (nshell.presentation::%completion-candidates-keeping-word
                      buffer cursor (%line-editor-matching-candidates word)))
         (refreshed (if candidates
                        (nth-value 0 (nshell.presentation::maybe-extend-completion-common-prefix
                                      state candidates))
                        (nshell.presentation::clear-completion-session-state state))))
    (when candidates
      (setf (nshell.presentation::input-state-last-candidates refreshed) candidates))
    (setf *line-editor-asked*
          (list candidates
                (nshell.presentation:input-state-buffer refreshed)
                (nshell.presentation:input-state-cursor-pos refreshed)))
    (values refreshed candidates)))

(defun %line-editor-suggest (&optional text)
  "Stands in for %REQUEST-CURRENT-INPUT-STATE-SUGGESTION: the rest of the newest
history entry that starts with the line."
  (declare (ignore text))
  (let* ((state nshell.presentation::*input-state*)
         (buffer (nshell.presentation:input-state-buffer state))
         (length (length buffer)))
    (setf (nshell.presentation::input-state-suggestion state)
          (when (plusp length)
            (loop for entry in (history-kit:history-entry-texts
                                (history-kit:history-entries
                                 nshell.presentation::*history*))
                  when (and (< length (length entry))
                            (string= buffer entry :end2 length))
                    return (subseq entry length))))))

(defun call-with-line-editor (history-lines thunk)
  (with-repl-test-state
    (let ((nshell.presentation::*history-loading-enabled-p* nil)
          (nshell.presentation::*history* (apply #'history-with-lines history-lines)))
      (with-fixed-terminal-size (24 80)
        (with-temporary-functions
            (('nshell.presentation::%refresh-completion-session-state
              #'%line-editor-refresh-completion)
             ('nshell.presentation::%request-current-input-state-suggestion
              #'%line-editor-suggest))
          (funcall thunk))))))

(defun %line-editor-step (event)
  "Press EVENT as %PROCESS-INPUT-EVENT does, without drawing or running anything.
Return the output and the state the reducer returned.  An executed line is
followed by a new empty one."
  (let ((before nshell.presentation::*input-state*)
        (walk-output (nshell.presentation::%history-walk-arrow-output event)))
    (multiple-value-bind (next output)
        (if walk-output
            (values before walk-output)
            (nshell.presentation:reduce-input-state before event))
      (destructuring-bind (old-buffer old-cursor old-mode) (%line-editor-line before)
        (declare (ignore old-cursor old-mode))
        (destructuring-bind (buffer cursor mode) (%line-editor-line next)
          (declare (ignore cursor))
          (when (nshell.presentation::%history-walk-ends-p before next event output)
            (setf nshell.presentation::*history-walk* nil))
          (when (and (eq output :redraw)
                     (member mode '(:vi-command :vi-replace))
                     (string/= buffer old-buffer))
            (setf output :suggest-update))))
      (setf nshell.presentation::*input-state* next)
      (case output
        (:complete (nshell.presentation::%process-complete-output-event))
        (:complete-search
         (let ((nshell.presentation::*completion-start-search-p* t))
           (nshell.presentation::%process-complete-output-event)))
        (:suggest-update (nshell.presentation::%process-suggest-update-output-event))
        ((:search-start :search-update)
         (nshell.presentation::%process-history-search-output-event))
        (:history-prev (nshell.presentation::%process-history-prev-output-event))
        (:history-next (nshell.presentation::%process-history-next-output-event))
        (:execute
         (setf nshell.presentation::*history-walk* nil
               nshell.presentation::*input-state*
               (nshell.presentation::make-repl-input-state))))
      (values output next))))

(defun %line-editor-execute-key-p (event before)
  "True for the keys that may run the line: Enter, Alt-#, # as a vi command (also
after a g that binds nothing), and the target of a find that Alt-# was typed
into, since fish 4.9.3 runs that Alt-# when the target arrives."
  (let ((pending (nshell.presentation::%vi-pending-kind before)))
    (or (member (nshell.domain.input:key-event-type event) '(:enter :alt-hash))
        (and (eq pending :find)
             (find :alt-hash (nshell.presentation::%vi-pending-value before :arrows)
                   :key #'nshell.domain.input:key-event-type))
        (and (eq :char (nshell.domain.input:key-event-type event))
             (eql #\# (nshell.domain.input:key-event-char event))
             (member (nshell.presentation:input-state-mode before)
                     '(:vi-command :vi-visual))
             (member pending '(nil :g))))))

(defun %line-editor-around-word (state)
  "Return the text before and after the word that completion replaces.  Without
quotes and escapes that word cannot contain a blank, whatever the editor says.

Completion keeps the text after the cursor, except the rest of the word when the
cursor is inside the word or at its start.  fish 4.9.3 replaces the whole word
there and moves to its end, past a space that already follows it: with the candidate echo, Tab turns 'zz ech tail' into
'zz echo tail' with the cursor at 3, 5 or 6, and 'zz eo tail' and 'zz ECH tail'
also become 'zz echo tail'."
  (let* ((buffer (nshell.presentation:input-state-buffer state))
         (cursor (nshell.presentation:input-state-cursor-pos state))
         (bounds (nshell.presentation::%completion-token-bounds buffer cursor))
         (start (nshell.presentation::completion-token-slice-start bounds))
         (end (nshell.presentation::completion-token-slice-end bounds)))
    (flet ((blank-p (character) (find character '(#\Space #\Tab #\Newline))))
      (unless (find-if (lambda (character) (find character "'\"\\")) buffer)
        (let ((blank-before (position-if #'blank-p buffer :end cursor :from-end t))
              (blank-after (position-if #'blank-p buffer :start cursor)))
          (when blank-before (setf start (max start (1+ blank-before))))
          (when blank-after (setf end (min end blank-after))))))
    (values (subseq buffer 0 start) (subseq buffer end))))

(defun %line-editor-keeps-p (head tail state)
  (let ((buffer (nshell.presentation:input-state-buffer state)))
    (and (<= (+ (length head) (length tail)) (length buffer))
         (string= head buffer :end2 (length head))
         (string= tail buffer :start2 (- (length buffer) (length tail))))))

(defun %line-editor-broken-request (next after)
  "The property a request for candidates broke, or NIL.  Remembers an open list."
  (destructuring-bind (candidates base-buffer base-cursor) *line-editor-asked*
    (multiple-value-bind (head tail) (%line-editor-around-word next)
      (let ((pager (nshell.presentation::input-state-completion-pager after)))
        (setf *line-editor-open-list*
              (when pager
                (list head tail base-buffer
                      (cond ((minusp (nshell.presentation::completion-pager-index pager))
                             (nshell.presentation:input-state-cursor-pos after))
                            ((eq :vi-visual (nshell.presentation:input-state-mode next)) nil)
                            (t base-cursor))))))
      (cond ((and (null candidates)
                  (not (equal (%line-editor-line next) (%line-editor-line after))))
             :no-candidate-changed-the-line)
            ((not (%line-editor-keeps-p head tail after))
             :completion-lost-text)))))

(defun %line-editor-removed-empty-pair-p (type before after)
  "True when Backspace removed an empty pair around the cursor and nothing else."
  (let ((buffer (nshell.presentation:input-state-buffer before))
        (cursor (nshell.presentation:input-state-cursor-pos before)))
    (and (eq type :backspace)
         (< 0 cursor (length buffer))
         (eql (nshell.presentation::%auto-pair-closer (char buffer (1- cursor)))
              (char buffer cursor))
         (string= (nshell.presentation:input-state-buffer after)
                  (concatenate 'string (subseq buffer 0 (1- cursor))
                               (subseq buffer (1+ cursor))))
         (= (nshell.presentation:input-state-cursor-pos after) (1- cursor)))))

(defun %line-editor-broken-list (event before after)
  "The property EVENT broke while a completion list was open, or NIL."
  (destructuring-bind (head tail base-buffer base-cursor
                       &optional (listing-cursor base-cursor))
      *line-editor-open-list*
    (let* ((type (nshell.domain.input:key-event-type event))
           (pager (nshell.presentation::input-state-completion-pager before))
           (open-p (nshell.presentation::input-state-completion-pager after))
           (cancelled-p (or (member type '(:escape :ctrl-g))
                            (and (eq type :ctrl-r) pager
                                 (eq :list (nshell.presentation::completion-pager-phase pager)))))
           (accepted-p (and (eq type :enter) pager
                            (<= 0 (nshell.presentation::completion-pager-index pager)))))
      (flet ((return-to (cursor listing)
               (setf *line-editor-open-list*
                     (list head tail base-buffer cursor listing))))
        (cond ((not open-p) (setf *line-editor-open-list* nil))
              ((not (and base-cursor pager)))
              ;; Ctrl-R in the search field forgets what moved the cursor there.
              ((and (eq type :ctrl-s)
                    (eq :list (nshell.presentation::completion-pager-phase pager)))
               (return-to base-cursor base-cursor))
              ((and (eq type :ctrl-r)
                    (eq :search (nshell.presentation::completion-pager-phase pager)))
               (return-to listing-cursor listing-cursor))
              ;; With nothing selected these move the cursor in the line, and
              ;; cancelling keeps it there, as fish 4.9.3 does for the arrows.
              ((and (or (member type '(:left :right))
                        (and (eq type :ctrl-f)
                             (eq :insert (nshell.presentation:input-state-mode before))))
                    (minusp (nshell.presentation::completion-pager-index pager))
                    (nshell.presentation::completion-pager-filtered-candidates before))
               (return-to
                (nshell.presentation:input-state-cursor-pos
                 (nshell.presentation:reduce-input-state
                  (nshell.presentation::copy-input-state-with
                   (nshell.presentation::clear-completion-session-state before)
                   :buffer base-buffer :cursor-pos base-cursor :suggestion :clear)
                  event))
                listing-cursor))))
      (cond (cancelled-p
             (unless (and (string= base-buffer (nshell.presentation:input-state-buffer after))
                          (or (null base-cursor)
                              (= base-cursor
                                 (nshell.presentation:input-state-cursor-pos after))))
               :cancel-did-not-restore-the-line))
            ((and accepted-p
                  (string/= (nshell.presentation:input-state-buffer before)
                            (nshell.presentation:input-state-buffer after)))
             :accept-changed-the-shown-line)
            ((and (or accepted-p open-p) (not (%line-editor-keeps-p head tail after)))
             :completion-lost-text)
            ((and (not open-p)
                  (member type '(:char :backspace :ctrl-w :ctrl-u))
                  (eq :insert (nshell.presentation:input-state-mode before))
                  (not (%line-editor-keeps-p
                        "" (subseq (nshell.presentation:input-state-buffer before)
                                   (nshell.presentation:input-state-cursor-pos before))
                        after))
                  (not (%line-editor-removed-empty-pair-p type before after)))
             :edit-lost-text)))))

(defun %line-editor-broken-property (event before before-line next output)
  (let ((after nshell.presentation::*input-state*))
    (cond ((not (and (pbt-input-state-valid-p next) (pbt-input-state-valid-p after)))
           :invalid-state)
          ((not (equal before-line (%line-editor-line before))) :mutated-state)
          ((and (eq output :execute) (not (%line-editor-execute-key-p event before)))
           :executed-by-another-key)
          (*line-editor-asked* (%line-editor-broken-request next after))
          (*line-editor-open-list* (%line-editor-broken-list event before after)))))

(defun %line-editor-press (event observe)
  "Press EVENT.  Return NIL, or (PROPERTY DETAIL) for the property it broke."
  (let* ((before nshell.presentation::*input-state*)
         (before-line (%line-editor-line before))
         (*line-editor-asked* nil)
         (start (get-internal-real-time)))
    (handler-case
        (multiple-value-bind (output next)
            (sb-ext:with-timeout *line-editor-key-seconds* (%line-editor-step event))
          ;; Code that handles every ERROR also handles the timeout.
          (if (< (* *line-editor-key-seconds* internal-time-units-per-second)
                 (- (get-internal-real-time) start))
              (list :slow before-line)
              (let ((broken (%line-editor-broken-property
                             event before before-line next output)))
                (when observe (funcall observe output))
                (when broken
                  (list broken (list before-line output
                                     (%line-editor-line
                                      nshell.presentation::*input-state*)))))))
      (sb-ext:timeout () (list :slow before-line))
      ((or error storage-condition) (condition)
        (list :error (list before-line (princ-to-string condition)))))))

(defun %line-editor-key-event (key)
  (let ((text (case key
                (:paste-word "alp")
                (:paste-pairs "a \"b\" (c [d} '")
                (:paste-lines (format nil "x~%(y~C" #\Tab)))))
    (if text
        (input-key-event :paste nil nil (list :protocol :bracketed :text text))
        (input-key-event key))))

(defun %line-editor-events (keys)
  (loop for key in keys
        append (etypecase key
                 (character (list (input-key-event :char key)))
                 (string (loop for character across key
                               collect (input-key-event :char character)))
                 (keyword (list (%line-editor-key-event key))))))

(defun line-editor-run-session (session &key limit observe)
  "Press the keys of SESSION, at most LIMIT of them, inside CALL-WITH-LINE-EDITOR.
Return NIL or the failure (PROPERTY DETAIL), how many keys were pressed, and the
final line.  OBSERVE is called with the output of every key."
  (destructuring-bind (mode buffer cursor keys) session
    (let ((nshell.presentation::*vi-mode-enabled* (not (eq mode :plain)))
          (nshell.presentation::*history-walk* nil)
          (nshell.presentation::*input-state*
            (input-state :buffer buffer :cursor-pos cursor
                         :mode (if (eq mode :vi-command) :vi-command :insert)))
          (*line-editor-open-list* nil)
          (pressed 0)
          (failure nil))
      (loop for event in (%line-editor-events keys)
            until (or failure
                      (and limit (<= limit pressed))
                      (< *line-editor-longest-line*
                         (length (nshell.presentation:input-state-buffer
                                  nshell.presentation::*input-state*))))
            do (incf pressed)
               (setf failure (%line-editor-press event observe)))
      (values failure pressed
              (%line-editor-line nshell.presentation::*input-state*)))))

(defun line-editor-shrink-session (session property)
  "Return a smaller session that still breaks PROPERTY.  Every accepted candidate
has fewer keys or a shorter line, and the number of replays is limited."
  (let ((generator (pbt-weave-generator (gen-line-editor-session)))
        (replays (getf *line-editor-shrink-replays*
                       (if (eq property :slow) :slow :other))))
    (loop
      (let ((smaller (loop for candidate in (cl-weave::property-shrink-candidates
                                             generator session)
                           while (plusp replays)
                           do (decf replays)
                           when (eq property (first (line-editor-run-session candidate)))
                             return candidate)))
        (if smaller
            (setf session smaller)
            (return session))))))

(defun line-editor-fixed-failures ()
  "Press *LINE-EDITOR-FIXED-SESSIONS* and return an entry (SESSION FAILURE LINE
EXPECTED) for each one that breaks a property or ends on another line."
  (call-with-line-editor
   *line-editor-fixed-history*
   (lambda ()
     (loop for (session expected) in *line-editor-fixed-sessions*
           for (failure nil line) = (multiple-value-list (line-editor-run-session session))
           when (or failure (and expected (not (equal expected line))))
             collect (list session failure line expected)))))

(defun %line-editor-digest (digest text)
  (loop for character across text
        do (setf digest (logand #xffffffff
                                (* 16777619 (logxor digest (char-code character))))))
  digest)

(defun %line-editor-report-failure (seed session failure)
  (let* ((property (first failure))
         (shrunk (line-editor-shrink-session session property))
         (*package* (find-package '#:nshell/test))
         (*print-pretty* nil))
    (error "~A"
           (format nil "Line-editor fuzz broke ~S with seed ~D.~%shrunk session: ~S~%~
                        shrunk failure: ~S~%original session: ~S~%original failure: ~S"
                   property seed shrunk
                   (nth-value 0 (line-editor-run-session shrunk))
                   session failure))))

(defun line-editor-fuzz (count seed)
  "Press the fixed sessions, then exactly COUNT generated keys drawn from SEED.
Return COUNT and a digest of every output and line, which two runs with the same
seed share.  Signal an error that names the seed and a shrunk session when a
property breaks."
  (check-type count (integer 1))
  (let ((fixed (line-editor-fixed-failures)))
    (when fixed
      (let ((*print-pretty* nil))
        (error "~A"
               (format nil "Line-editor fuzz failed on fixed sessions (seed ~D):~{~%~S~}"
                       seed fixed)))))
  (call-with-line-editor
   *line-editor-fuzz-history*
   (lambda ()
     (let ((rng (cl-weave::make-property-rng-from-seed seed))
           (produce (cl-weave::property-generator-produce
                     (pbt-weave-generator (gen-line-editor-session))))
           (pressed 0)
           (digest 2166136261))
       (loop while (< pressed count)
             do (let ((session (funcall produce rng)))
                  (multiple-value-bind (failure keys)
                      (line-editor-run-session
                       session
                       :limit (- count pressed)
                       :observe (lambda (output)
                                  (setf digest
                                        (%line-editor-digest
                                         digest
                                         (format nil "~A ~{~A ~}" output
                                                 (%line-editor-line
                                                  nshell.presentation::*input-state*))))))
                    (when failure (%line-editor-report-failure seed session failure))
                    (incf pressed keys))))
       (values pressed digest)))))

(defun line-editor-fuzz-failure-text (count seed)
  "Return the message of the failure LINE-EDITOR-FUZZ signals, or NIL."
  (handler-case (progn (line-editor-fuzz count seed) nil)
    (error (condition) (princ-to-string condition))))

(describe "line-editor fuzz"
  (it "generated sessions and their shrinks are valid and shrinks get smaller"
    (let ((shrink (cl-weave::property-generator-shrink
                   (pbt-weave-generator (gen-line-editor-session)))))
      (flet ((size (session) (+ (length (second session)) (length (fourth session)))))
        (check-property (:trials 100) ((session (gen-line-editor-session)))
          (and (pbt-line-editor-session-valid-p session)
               (every (lambda (candidate)
                        (and (pbt-line-editor-session-valid-p candidate)
                             (< (size candidate) (size session))))
                      (funcall shrink session)))))))

  (it "generated sessions reach the modes and keys that past defects needed"
    (let* ((sessions (pbt-sample (gen-line-editor-session) 300 :seed 5))
           (keys (loop for session in sessions append (fourth session))))
      (dolist (mode '(:plain :insert :vi-command))
        (expect (list mode (and (find mode sessions :key #'first) t))
                :to-equal (list mode t)))
      (dolist (key (append '(#\f #\t #\r #\v #\d #\c #\. #\u #\0 #\9 #\#
                             :up :down :left :right :ctrl-r :ctrl-c :tab :shift-tab
                             :enter :escape :alt-hash #\[ #\] #\{ #\}
                             :alt-d :alt-b :alt-f :alt-backspace :alt-left
                             :alt-right :ctrl-left :ctrl-right :paste-word
                             :paste-pairs :paste-lines)
                           *pbt-line-editor-huge-counts*))
        (expect (list key (and (member key keys :test #'equal) t))
                :to-equal (list key t)))))

  (it "past defects stay fixed"
    (expect nil :to-equal (line-editor-fixed-failures)))

  (it "holds its properties and repeats with the same seed"
    (let ((first-run (multiple-value-list (line-editor-fuzz 2000 20261223)))
          (second-run (multiple-value-list (line-editor-fuzz 2000 20261223))))
      (expect 2000 :to-equal (first first-run))
      (expect first-run :to-equal second-run)))

  (it "fails when completion drops the text after the word"
    (let* ((name 'nshell.presentation::%completion-replace-token)
           (original (symbol-function name)))
      (with-temporary-function
          (name (lambda (input context replacement)
                  (multiple-value-bind (buffer cursor)
                      (funcall original input context replacement)
                    (values (subseq buffer 0 cursor) cursor))))
        (expect (search "COMPLETION-LOST-TEXT"
                        (or (line-editor-fuzz-failure-text 1 1) ""))
                :to-be-truthy))))

  (it "fails when a key that closes the list drops the text after the cursor"
    (let* ((name 'nshell.presentation::clear-completion-session-state)
           (original (symbol-function name)))
      (dolist (key '(#\x :backspace :ctrl-w :ctrl-u))
        (let ((*line-editor-fixed-sessions*
                `(((:plain "alp tail" 3 (:tab :tab ,key)) nil))))
          (expect (line-editor-fixed-failures) :to-equal nil)
          (with-temporary-function
              (name (lambda (state)
                      (let ((cleared (funcall original state)))
                        (if (nshell.presentation::input-state-completion-pager state)
                            (nshell.presentation::copy-input-state-with
                             cleared
                             :buffer (subseq (nshell.presentation:input-state-buffer cleared)
                                             0 (nshell.presentation:input-state-cursor-pos
                                                cleared)))
                            cleared))))
            (expect (list key (and (search "EDIT-LOST-TEXT"
                                           (or (line-editor-fuzz-failure-text 1 1) ""))
                                   t))
                    :to-equal (list key t)))))))

  (it "accepts losing the closer only when Backspace removes an empty pair"
    (loop for (type buffer cursor after-buffer after-cursor expected)
            in '((:backspace "a''b" 2 "ab" 1 t)
                 (:backspace "a''b" 2 "a" 1 nil)
                 (:backspace "ab" 1 "" 0 nil)
                 (:ctrl-w "a''b" 2 "ab" 1 nil))
          do (expect (list type buffer after-buffer
                           (%line-editor-removed-empty-pair-p
                            type
                            (input-state :buffer buffer :cursor-pos cursor)
                            (input-state :buffer after-buffer
                                         :cursor-pos after-cursor)))
                     :to-equal (list type buffer after-buffer expected))))

  (it "names the seed and a shrunk session when a random session fails"
    (let ((*line-editor-fixed-sessions* '())
          (original #'nshell.presentation:reduce-input-state))
      (with-temporary-function
          ('nshell.presentation:reduce-input-state
           (lambda (state event)
             (multiple-value-bind (next output) (funcall original state event)
               (values next
                       (if (eq :left (nshell.domain.input:key-event-type event))
                           :execute
                           output)))))
        (let ((text (or (line-editor-fuzz-failure-text 2000 7) "")))
          (expect (search "EXECUTED-BY-ANOTHER-KEY with seed 7" text) :to-be-truthy)
          (expect (search "\"\" 0 (:LEFT))" text) :to-be-truthy)))))

  (it "fails when one key takes longer than its limit"
    (let ((*line-editor-key-seconds* 1/5)
          (*line-editor-fixed-sessions* '(((:plain "al" 2 (:tab)) nil))))
      (with-temporary-function
          ('nshell.presentation::%process-complete-output-event
           (lambda () (ignore-errors (sleep 2))))
        (expect (search ":SLOW" (or (line-editor-fuzz-failure-text 1 1) ""))
                :to-be-truthy)))))

(describe "line editor keys that may run the line"
  (it "counts only the keys after which fish 4.9.3 runs it"
    (loop for (keys key expected) in '((() #\# t) ((#\g) #\# t) ((#\f) #\# nil)
                                       ((#\d #\g) #\# nil) ((#\f :alt-hash) #\2 t)
                                       ((#\t :alt-hash) #\2 t) ((#\f) #\2 nil))
          do (let ((nshell.presentation::*vi-mode-enabled* t)
                   (before (input-state :buffer "abc2def" :mode :vi-command)))
               (dolist (event (%line-editor-events keys))
                 (setf before (nth-value 0 (nshell.presentation:reduce-input-state
                                            before event))))
               (expect (list keys key
                             (and (%line-editor-execute-key-p
                                   (input-key-event :char key) before)
                                  t))
                       :to-equal (list keys key expected))))))

(describe "vi history arrows in a selection"
  (it "recall a line and keep the selection, as fish 4.9.3 does"
    (loop for (buffer cursor keys expected)
            in '(("" 0 (#\v :up) ("echo c3" 6 :vi-visual))
                 ("" 0 (#\v :up :up) ("echo b2" 6 :vi-visual))
                 ("" 0 (#\v :up :down) ("" 0 :vi-visual))
                 ("echo" 1 (#\v :up #\d) ("e" 0 :vi-command)))
          do (call-with-line-editor
              *line-editor-fixed-history*
              (lambda ()
                (let ((*standard-output* (make-broadcast-stream))
                      (nshell.presentation::*vi-mode-enabled* t)
                      (nshell.presentation::*history-walk* nil)
                      (nshell.presentation::*input-state*
                        (input-state :buffer buffer :cursor-pos cursor
                                     :mode :vi-command))
                      (*line-editor-open-list* nil))
                  (dolist (event (%line-editor-events keys))
                    (%line-editor-press event nil))
                  (expect (list keys (%line-editor-line
                                      nshell.presentation::*input-state*))
                          :to-equal (list keys expected))))))))

(describe "vi history search"
  (it "ends a history search on , and on a find, but not on an unbound key"
    (loop for (keys expected) in '(((#\k #\, :down) "echo c3")
                                   ((#\k #\f #\x :down) "echo c3")
                                   ((#\k #\q :down) ""))
          do (call-with-line-editor
              *line-editor-fixed-history*
              (lambda ()
                (let ((*standard-output* (make-broadcast-stream))
                      (nshell.presentation::*vi-mode-enabled* t)
                      (nshell.presentation::*history-walk* nil)
                      (nshell.presentation::*input-state*
                        (input-state :mode :vi-command))
                      (*line-editor-open-list* nil))
                  (dolist (key keys)
                    (%line-editor-press (if (characterp key)
                                            (input-key-event :char key)
                                            (input-key-event key))
                                        nil))
                  (expect (list keys (nshell.presentation:input-state-buffer
                                      nshell.presentation::*input-state*))
                          :to-equal (list keys expected))))))))
