;;; Reusable property-based testing helpers for nshell tests.
;;;
;;; Generation, shrinking and the seeded case loop come from cl-weave
;;; (CL-WEAVE::RUN-PROPERTY), so CL_WEAVE_PROPERTY_SEED and
;;; CL_WEAVE_PROPERTY_TESTS behave here exactly as they do for IT-PROPERTY.
;;; The nshell-specific part is the call shape the existing tests use:
;;; CHECK-PROPERTY / PROPERTY bindings of (VAR GENERATOR [SHRINKER]), where a
;;; generator is a zero-argument function and BODY returns a generalized
;;; boolean.
;;;
;;; The GEN-* names below deliberately differ from cl-weave's exports of the
;;; same names (t/package.lisp does not import them).  Reach cl-weave's own
;;; generators with the CL-WEAVE: prefix; CHECK-PROPERTY accepts them as well.

(in-package #:nshell/test)

(defparameter *pbt-default-trials* 100
  "Default number of generated examples checked by PBT helpers.")

(defparameter *pbt-shell-word-characters*
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./-"
  "Characters that form unquoted shell words in generated test commands.")

(defparameter *pbt-shell-variable-name-start-characters*
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_"
  "Characters that may start a shell variable name.")

(defparameter *pbt-shell-variable-name-characters*
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
  "Characters that may appear in a shell variable name body.")

(defparameter *pbt-prompt-characters*
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./- []"
  "Single-width characters used in generated prompt text.")

(defparameter *pbt-prompt-cjk-characters*
  "あいうえお漢字"
  "Double-width characters used in generated prompt text.")

(defparameter *pbt-shell-operator-characters*
  (coerce (list #\Space #\Tab #\Newline #\Return #\| #\; #\& #\< #\>) 'string)
  "Characters that should be treated as shell-operator-only blank input.")

;;; ------------------------------------------------------------------
;;; cl-weave bridge
;;; ------------------------------------------------------------------

(defvar *pbt-rng* nil
  "The cl-weave RNG that zero-argument generator calls draw from.
CHECK-PROPERTY binds it for each body evaluation, derived from the seed and the
bound values, so a generator called inside a body repeats when the same bound
values are re-evaluated (and with the same seed).  NIL means no property is
running.")

(defvar *pbt-standalone-rng* nil
  "Lazily created RNG for generator calls made outside any property.")

(defvar *pbt-generators*
  (make-hash-table :test 'eq :weakness :key :synchronized t)
  "Maps each zero-argument generator closure to its cl-weave generator, which
carries the seeded producer and the shrink function.")

(define-condition pbt-property-false (error)
  ()
  (:report "Property returned false.")
  (:documentation "Signalled by CHECK-PROPERTY when BODY returns NIL, so the
cl-weave runner (which treats only errors as failures) shrinks that case."))

(defun pbt-random-below (rng limit)
  "Return an integer in [0, LIMIT) drawn from RNG, a cl-weave property RNG.
Uses the high bits of the cl-weave LCG: its low bits cycle with a tiny period
(a limit of 2 alternates strictly), which would make every small-range draw
correlated.  The LCG has 2^31 states, so a LIMIT above 2^31 is rejected: the
result would skip values."
  (check-type limit (integer 1 2147483648))
  (values (floor (* (cl-weave::property-random-below rng 2147483648) limit)
                 2147483648)))

(defun %pbt-ambient-rng ()
  (or *pbt-rng*
      *pbt-standalone-rng*
      (setf *pbt-standalone-rng*
            (cl-weave::make-property-rng-from-seed (cl-weave::property-seed)))))

(defun %pbt-body-rng (seed values)
  "Return a fresh cl-weave RNG for one evaluation of a property body, derived
deterministically from SEED and the bound VALUES.  Re-evaluating the same
values therefore repeats the same body draws, so shrinking and the
counterexample report re-run the body with the same internal randomness.  The
hash is content-based (FNV-1a over the readable form), not address-based, so a
rerun with the same CL_WEAVE_PROPERTY_SEED reproduces it."
  (cl-weave::make-property-rng-from-seed
   (let* ((text (let ((*print-pretty* nil) (*print-circle* t))
                  (prin1-to-string values)))
          (hash 2166136261))
     (loop for character across text
           do (setf hash (logand (logxor hash (char-code character)) #x7fffffff)
                    hash (logand (* hash 16777619) #x7fffffff)))
     (+ seed hash))))

(defun make-pbt-generator (produce &key shrink (name :pbt))
  "Return a zero-argument generator backed by a cl-weave property generator.
PRODUCE is called with the cl-weave RNG and returns a value; draw from it with
PBT-RANDOM-BELOW only.  SHRINK, when given, maps a value to a finite list of
simpler candidate values (cl-weave keeps a candidate only if the property
still fails the same way).  Calling the returned function draws one value from
the ambient RNG; CHECK-PROPERTY unwraps it for the seeded runner."
  (let ((weave (cl-weave::make-property-generator
                :name name
                :produce produce
                :shrink (or shrink (constantly nil))))
        (sampler (lambda () (funcall produce (%pbt-ambient-rng)))))
    (setf (gethash sampler *pbt-generators*) weave)
    sampler))

(defun pbt-weave-generator (generator &optional shrinker)
  "Return the cl-weave property generator behind GENERATOR.
GENERATOR may come from MAKE-PBT-GENERATOR (any GEN-* in this package), be a
cl-weave generator itself, or be a plain zero-argument function (which then
has no shrink of its own).  A non-NIL SHRINKER replaces the generator's own
shrink function."
  (let ((base (cond ((gethash generator *pbt-generators*))
                    ((cl-weave::property-generator-p generator) generator)
                    ((functionp generator)
                     (cl-weave::make-property-generator
                      :name :pbt-function
                      :produce (lambda (rng)
                                 (let ((*pbt-rng* rng))
                                   (funcall generator)))
                      :shrink (constantly nil)))
                    (t (error "Not a property generator: ~S" generator)))))
    (if shrinker
        (cl-weave::make-property-generator
         :name (cl-weave::property-generator-name base)
         :produce (cl-weave::property-generator-produce base)
         :shrink (lambda (value) (funcall shrinker value)))
        base)))

(defun pbt-sample (generator count &key (seed (cl-weave::property-seed)))
  "Return a list of COUNT values drawn from GENERATOR with SEED.
The same SEED always yields the same list; use it to inspect a generator."
  (let ((rng (cl-weave::make-property-rng-from-seed seed))
        (produce (cl-weave::property-generator-produce
                  (pbt-weave-generator generator))))
    (loop repeat count collect (funcall produce rng))))

;;; ------------------------------------------------------------------
;;; Primitive generators
;;; ------------------------------------------------------------------

(defun %pbt-integer-shrinks (value min max)
  "Candidates between VALUE and the in-range integer nearest zero: that
target, then VALUE minus half, a quarter, ... of the distance.  The greedy
runner then walks to the failure boundary in a logarithmic number of steps
instead of one step at a time."
  (let* ((target (max min (min max 0)))
         (distance (- value target)))
    (remove value
            (remove-duplicates
             (cons target
                   (loop for step = (truncate distance 2) then (truncate step 2)
                         until (zerop step)
                         collect (- value step))))
            :test #'eql)))

(defun %pbt-string-shrinks (text min-length)
  "Candidates that shorten TEXT but stay at least MIN-LENGTH long."
  (let ((length (length text))
        (candidates '()))
    (when (> length min-length)
      (push (subseq text 0 min-length) candidates)
      (push (subseq text 0 (max min-length (floor length 2))) candidates)
      (push (subseq text 1) candidates)
      (push (subseq text 0 (1- length)) candidates))
    (remove-duplicates (remove text (nreverse candidates) :test #'string=)
                       :test #'string=)))

(defun gen-integer (&key (min -1000000) (max 1000000))
  "Return a generator for integers in the inclusive range [MIN, MAX]."
  (check-type min integer)
  (check-type max integer)
  (assert (<= min max) (min max) "MIN must be <= MAX.")
  (let ((width (1+ (- max min))))
    (make-pbt-generator
     (lambda (rng) (+ min (pbt-random-below rng width)))
     :shrink (lambda (value)
               (when (and (integerp value) (<= min value max))
                 (%pbt-integer-shrinks value min max)))
     :name :integer)))

(defun gen-in-range (min max)
  "Return a generator for integers in the inclusive range [MIN, MAX]."
  (check-type min integer)
  (check-type max integer)
  (assert (<= min max) (min max) "MIN must be <= MAX.")
  (gen-integer :min min :max max))

(defun %pbt-sampled-string (characters &key (min-length 1) (max-length 12))
  "Return a generator for strings of MIN-LENGTH..MAX-LENGTH CHARACTERS."
  (assert (plusp (length characters)) (characters) "CHARACTERS must not be empty.")
  (let ((span (1+ (- max-length min-length)))
        (alphabet-size (length characters)))
    (make-pbt-generator
     (lambda (rng)
       (let ((text (make-string (+ min-length (pbt-random-below rng span)))))
         (dotimes (index (length text) text)
           (setf (char text index)
                 (char characters (pbt-random-below rng alphabet-size))))))
     :shrink (lambda (text)
               (when (stringp text)
                 (%pbt-string-shrinks text min-length)))
     :name :string)))

(defun gen-string (&key (min-length 0) (max-length 24)
                        (characters *pbt-prompt-characters*))
  "Return a generator for strings built from CHARACTERS."
  (%pbt-sampled-string characters
                       :min-length min-length
                       :max-length max-length))

(defun gen-shell-word (&key (min-length 1) (max-length 12))
  "Return a generator for shell words made of valid unquoted word characters."
  (%pbt-sampled-string *pbt-shell-word-characters*
                       :min-length min-length
                       :max-length max-length))

(defun gen-shell-command (&key (min-words 1) (max-words 4) (max-word-length 12))
  "Return a generator for simple valid shell command strings: MIN-WORDS to
MAX-WORDS unquoted shell words joined by single spaces."
  (let ((count-span (1+ (- max-words min-words)))
        (word-producer (cl-weave::property-generator-produce
                        (pbt-weave-generator
                         (gen-shell-word :max-length max-word-length)))))
    (make-pbt-generator
     (lambda (rng)
       (format nil "~{~a~^ ~}"
               (loop repeat (+ min-words (pbt-random-below rng count-span))
                     collect (funcall word-producer rng))))
     :shrink (lambda (text)
               (when (stringp text)
                 (let* ((parts (loop with start = 0
                                     for end = (position #\Space text :start start)
                                     collect (subseq text start end)
                                     while end
                                     do (setf start (1+ end))))
                        (drops (when (> (length parts) min-words)
                                 (loop for index below (length parts)
                                       collect (format nil "~{~a~^ ~}"
                                                       (append (subseq parts 0 index)
                                                               (nthcdr (1+ index) parts))))))
                        (halved (format nil "~{~a~^ ~}"
                                        (mapcar (lambda (part)
                                                  (subseq part 0 (max 1 (floor (length part) 2))))
                                                parts))))
                   (remove-duplicates
                    (remove text (append drops (list halved)) :test #'string=)
                    :test #'string=))))
     :name :shell-command)))

(defun %pbt-string-shrinks-keeping-head (text min-length)
  "Like %PBT-STRING-SHRINKS but never drops the first character, so the
result still starts with a valid identifier-start character."
  (remove-if (lambda (candidate)
               (not (and (plusp (length candidate))
                         (char= (char candidate 0) (char text 0)))))
             (%pbt-string-shrinks text min-length)))

(defun gen-shell-variable-name (&key (min-length 1) (max-length 12))
  "Return a generator for valid shell variable names."
  (let ((span (1+ (- max-length min-length)))
        (start-size (length *pbt-shell-variable-name-start-characters*))
        (body-size (length *pbt-shell-variable-name-characters*)))
    (make-pbt-generator
     (lambda (rng)
       (let ((name (make-string (max 1 (+ min-length (pbt-random-below rng span))))))
         (setf (char name 0)
               (char *pbt-shell-variable-name-start-characters*
                     (pbt-random-below rng start-size)))
         (loop for index from 1 below (length name)
               do (setf (char name index)
                        (char *pbt-shell-variable-name-characters*
                              (pbt-random-below rng body-size))))
         name))
     :shrink (lambda (name)
               (when (stringp name)
                 (%pbt-string-shrinks-keeping-head name (max 1 min-length))))
     :name :shell-variable-name)))

(defun gen-shell-operator-only-input (&key (min-length 1) (max-length 12)
                                           (include-return-p t))
  "Return a generator for strings made only of shell separators/operators.

When INCLUDE-RETURN-P is false, the generator excludes #\\Return so it matches
autosuggest blank-input semantics."
  (%pbt-sampled-string (if include-return-p
                           *pbt-shell-operator-characters*
                           (remove #\Return *pbt-shell-operator-characters*))
                       :min-length min-length
                       :max-length max-length))

(defun gen-prompt-text (&key (min-length 0) (max-length 24) (cjk-probability 0.0))
  "Return a generator for prompt text, optionally mixing in CJK wide chars."
  (let ((span (1+ (- max-length min-length)))
        (threshold (round (* 100 cjk-probability))))
    (make-pbt-generator
     (lambda (rng)
       (let ((text (make-string (+ min-length (pbt-random-below rng span)))))
         (dotimes (index (length text) text)
           (setf (char text index)
                 (if (< (pbt-random-below rng 100) threshold)
                     (char *pbt-prompt-cjk-characters*
                           (pbt-random-below rng (length *pbt-prompt-cjk-characters*)))
                     (char *pbt-prompt-characters*
                           (pbt-random-below rng (length *pbt-prompt-characters*))))))))
     :shrink (lambda (text)
               (when (stringp text)
                 (%pbt-string-shrinks text min-length)))
     :name :prompt-text)))

(defun shrink-prompt-text (text)
  "Return simple prompt-text shrink candidates for direct FiveAM uses."
  (cond
    ((zerop (length text)) nil)
    ((= 1 (length text)) (list ""))
    (t (list (subseq text 0 (floor (length text) 2))
             ""))))

(defun shrink-shell-word (text)
  "Return shrink candidates that keep TEXT within shell-word constraints."
  (cond
    ((<= (length text) 1) nil)
    (t (remove-duplicates
        (list (subseq text 0 (max 1 (floor (length text) 2)))
              (subseq text 0 1))
        :test #'string=))))

(defun shrink-shell-command (text)
  "Return shrink candidates that keep TEXT within shell-command constraints."
  (let* ((half (subseq text 0 (max 1 (floor (length text) 2))))
         (prefix (string-right-trim (string #\Space) half))
         (first-word-end (or (position #\Space text) (length text)))
         (first-word (subseq text 0 first-word-end)))
    (remove-if (lambda (candidate) (string= candidate text))
               (list prefix first-word))))

(defun shrink-integer (n)
  "Return integers strictly closer to zero than N -- zero, the halfway point,
and one step toward zero -- so a failing numeric property shrinks its
counterexample greedily toward the simplest magnitude."
  (let ((candidates (list 0 (truncate n 2))))
    (cond ((plusp n) (push (1- n) candidates))
          ((minusp n) (push (1+ n) candidates)))
    (remove-duplicates (remove n candidates) :test #'eql)))

(defun gen-terminal-width (&key (min 0) (max 80))
  "Return a generator for terminal widths used by prompt truncation tests."
  (gen-in-range min max))

;;; ------------------------------------------------------------------
;;; Seeded runner
;;; ------------------------------------------------------------------

(defstruct (pbt-counterexample
            (:constructor make-pbt-counterexample
                (&key seed case-index trials names original minimal condition
                      shrink-limit)))
  "A failing property case: the run SEED, the zero-based CASE-INDEX it was
found at, the generated ORIGINAL values, the SHRUNK values (MINIMAL), the
binding NAMES and the printed CONDITION the shrunk values signal.  SHRINK-LIMIT
is the candidate cap when shrinking stopped at it (so MINIMAL may not be
minimal), and NIL when shrinking ran to completion."
  seed case-index trials names original minimal condition shrink-limit)

(defun pbt-format-counterexample (counterexample)
  "Return the failure message for COUNTEREXAMPLE.  It names the seed, so the
same inputs come back with CL_WEAVE_PROPERTY_SEED set to that value."
  (flet ((bindings (values)
           (mapcar #'cons (pbt-counterexample-names counterexample) values)))
    ;; Print binding names the same way whatever package the runner is in.
    (let ((*package* (find-package '#:nshell/test))
          (*print-pretty* nil))
      (format nil "Property failed on case ~d (zero-based) of ~d with seed ~d; ~
                   rerun with CL_WEAVE_PROPERTY_SEED=~d to reproduce.~%~
                   original counterexample: ~s~%~
                   shrunk counterexample: ~s~
                   ~@[~%shrinking stopped at the limit of ~d candidates; ~
                   the shrunk input may not be minimal~]~
                   ~@[~%condition: ~a~]"
              (pbt-counterexample-case-index counterexample)
              (pbt-counterexample-trials counterexample)
              (pbt-counterexample-seed counterexample)
              (pbt-counterexample-seed counterexample)
              (bindings (pbt-counterexample-original counterexample))
              (bindings (pbt-counterexample-minimal counterexample))
              (pbt-counterexample-shrink-limit counterexample)
              (pbt-counterexample-condition counterexample)))))

(defun pbt-find-counterexample (trials names generators shrinkers property)
  "Run PROPERTY over TRIALS seeded cases and return NIL when every case holds.
Otherwise return a PBT-COUNTEREXAMPLE.  GENERATORS and SHRINKERS line up with
NAMES; a NIL shrinker keeps the generator's own.  PROPERTY takes the list of
generated values and returns a generalized boolean (an error also fails).
CL_WEAVE_PROPERTY_SEED and CL_WEAVE_PROPERTY_TESTS take precedence over
cl-weave:*PROPERTY-SEED* and TRIALS."
  (let* ((seed (cl-weave::property-seed))
         (cl-weave:*property-test-count* trials)
         (cl-weave::*soft-assertion-sink* nil)
         (shrink-limit nil)
         (check (lambda (&rest values)
                  (let ((*pbt-rng* (%pbt-body-rng seed values)))
                    (unless (funcall property values)
                      (error 'pbt-property-false))))))
    (handler-case
        (handler-bind ((cl-weave:property-shrink-limit
                         ;; Report the smallest case found so far rather than
                         ;; turning a long shrink into an unrelated error.
                         (lambda (condition)
                           (setf shrink-limit
                                 (cl-weave:property-shrink-limit-max-steps condition))
                           (invoke-restart 'cl-weave:accept-current))))
          (cl-weave::run-property
           (mapcar #'pbt-weave-generator generators shrinkers)
           check names '(check-property))
          nil)
      (cl-weave::assertion-failure (failure)
        (let* ((actual (cl-weave::assertion-detail-actual
                        (cl-weave::failure-detail failure)))
               (minimal (getf actual :minimal))
               ;; The condition for the shrunk input, not the original's.
               (condition (cl-weave::property-failure-condition check minimal)))
          (make-pbt-counterexample
           :seed (getf actual :seed)
           :case-index (getf actual :case-index)
           :trials (cl-weave::property-test-count)
           :names names
           :original (getf actual :values)
           :minimal minimal
           :shrink-limit shrink-limit
           :condition (if condition
                          (let ((*print-circle* t))
                            (princ-to-string condition))
                          (getf actual :condition))))))))

(defun %pbt-run-property (trials names generators shrinkers property)
  (let ((counterexample
          (pbt-find-counterexample trials names generators shrinkers property)))
    (cond ((null counterexample) t)
          (t (fail "~a" (pbt-format-counterexample counterexample))
             nil))))

(defun %pbt-binding-names (bindings)
  (mapcar #'first bindings))

(defun %pbt-binding-generators (bindings)
  (mapcar #'second bindings))

(defun %pbt-binding-shrinkers (bindings)
  (mapcar #'third bindings))

(defmacro check-property ((&key (trials '*pbt-default-trials*)) bindings &body body)
  "Run BODY for TRIALS generated examples from BINDINGS.

BINDINGS has the same shape as FIVEAM:FOR-ALL bindings. BODY should return a
generalized boolean. A binding may optionally include a third element: a
shrinker function of one argument returning smaller candidate values (without
one, the generator's own shrinking applies). Cases are generated from
cl-weave's seeded RNG: CL_WEAVE_PROPERTY_SEED fixes the inputs and
CL_WEAVE_PROPERTY_TESTS overrides TRIALS. The first failing case is shrunk,
and the failure message gives the seed, the zero-based case index, and the
original and shrunk counterexamples."
  (let ((values (gensym "VALUES-"))
        (property (gensym "PROPERTY-")))
    `(let ((,property
             (lambda (,values)
               (destructuring-bind ,(%pbt-binding-names bindings) ,values
                 (declare (ignorable ,@(%pbt-binding-names bindings)))
                 ,@body))))
       (%pbt-run-property
        ,trials
        ',(%pbt-binding-names bindings)
        (list ,@(%pbt-binding-generators bindings))
        (list ,@(%pbt-binding-shrinkers bindings))
        ,property))))

(defmacro property (name bindings-or-doc &body body)
  "Register a property-based test NAME asserting BODY holds over 50 generated
example sets. This is the systematic shorthand for the recurring
`(it NAME [DOC] (check-property (:trials 50) BINDINGS BODY))` shape, so an
invariant network reads as a list of laws rather than repeated scaffolding.
Call as (PROPERTY NAME BINDINGS . BODY) or, with a law description,
(PROPERTY NAME DOC BINDINGS . BODY). BINDINGS take the same
(VAR GENERATOR &optional SHRINKER) form CHECK-PROPERTY accepts."
  (if (stringp bindings-or-doc)
      (destructuring-bind (bindings &rest real-body) body
        `(it ,name ,bindings-or-doc
           (check-property (:trials 50) ,bindings ,@real-body)))
      `(it ,name (check-property (:trials 50) ,bindings-or-doc ,@body))))

;;; Shared test fixtures used across integration, e2e, and unit tests.
