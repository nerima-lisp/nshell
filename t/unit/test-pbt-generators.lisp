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
        (list "output-text" (gen-output-text) #'identity)))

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
