(in-package #:nshell/test)

(defun test-expansion-env ()
  (let ((env (nshell.domain.environment:make-environment)))
    (setf env (nshell.domain.environment:env-set env "FOO" "bar" nil))
    (setf env (nshell.domain.environment:env-set env "HOME" "/tmp/nshell-home" nil))
    (setf env (nshell.domain.environment:env-set env "USER" "nshell-user" nil))
    env))

(defmacro %assert-expansion-cases ((predicate builder) &body cases)
  "Assert CASES against BUILDER using PREDICATE.

Each case is (EXPECTED INPUT &rest ARGS)."
  (let ((expander (gensym "EXPANDER-")))
    `(let ((,expander ,builder))
       ,@(mapcar (lambda (case)
                   (destructuring-bind (expected &rest args) case
                     `(expect (,predicate ',expected (funcall ,expander ,@args)) :to-be-truthy)))
                 cases))))

(defmacro %assert-expansion-cases-with-env ((predicate expander env-form) &body cases)
  "Assert CASES against an EXPANDER that takes INPUT and ENV."
  (let ((input (gensym "INPUT-"))
        (env (gensym "ENV-"))
        (expander-fn (gensym "EXPANDER-")))
    `(let ((,env ,env-form)
           (,expander-fn ,expander))
       (%assert-expansion-cases (,predicate
                                 (lambda (,input)
                                   (funcall ,expander-fn ,input ,env)))
         ,@cases))))

(defmacro %assert-multiple-value-cases ((predicate builder) &body cases)
  "Assert CASES against a BUILDER that returns multiple values."
  (let ((expander (gensym "EXPANDER-")))
    `(let ((,expander ,builder))
       ,@(mapcar (lambda (case)
                   (destructuring-bind (expected &rest args) case
                     `(expect (,predicate ',expected
                                      (multiple-value-list
                                       (funcall ,expander ,@args))) :to-be-truthy)))
                 cases))))

(defmacro %assert-quote-style-dispatch-case (style expected branch)
  `(let ((observed-branch nil))
     (expect ,expected :to-equal (nshell.domain.expansion:expand-by-quote-style
                  ,style
                 (progn (setf observed-branch :unquoted) '("unquoted"))
                 (progn (setf observed-branch :single) '("single"))
                  (progn (setf observed-branch :double) '("double"))))
     (expect ,branch :to-be observed-branch)))

(defmacro %assert-command-name-case (input style expected-command expected-error-count env)
  `(multiple-value-bind (command error)
       (nshell.domain.expansion:expand-command-name-by-quote-style
        ,input ,style ,env)
     (expect ,expected-command :to-equal command)
     (if ,expected-error-count
         (expect (format nil "nshell: ~a: command name expansion produced ~d fields~%"
                              ,input ,expected-error-count) :to-equal error)
         (expect error :to-be-null))))

(describe "expansion-tests"


  ;; Retained: no mutation comparison was run before the lane cap; the exact ~/HOME prefix and HOME-missing boundaries stay an example.
  (it "tilde-expansion"
    "A leading tilde expands to HOME."
    (expect "/tmp/nshell-home/src"
            :to-equal
            (nshell.domain.expansion:expand-tilde "~/src" (test-expansion-env))))
  ;; Retained: no mutation comparison was run before the lane cap; the current-user ~USER match and unknown-user literal boundaries stay an example.
  (it "tilde-expands-current-user-from-environment"
    "A named tilde expands only for the current USER using HOME."
    (let ((env (test-expansion-env)))
      (expect "/tmp/nshell-home/src"
              :to-equal
              (nshell.domain.expansion:expand-tilde "~nshell-user/src" env))
      (expect "~other-user/src"
              :to-equal
              (nshell.domain.expansion:expand-tilde "~other-user/src" env))))

  ;; Retained: no mutation comparison was run before the lane cap; the bare-~, named-~ and empty-environment boundaries stay an example.
  (it "tilde-expansion-covers-home-and-user-boundaries"
    "Bare and named current-user tildes use HOME, with a literal fallback when HOME is absent."
    (let ((env (test-expansion-env))
          (empty-env (nshell.domain.environment:make-environment)))
      (expect "/tmp/nshell-home"
              :to-equal
              (nshell.domain.expansion:expand-tilde "~" env))
      (expect "/tmp/nshell-home"
              :to-equal
              (nshell.domain.expansion:expand-tilde "~nshell-user" env))
      (expect "~"
              :to-equal
              (nshell.domain.expansion:expand-tilde "~" empty-env))))

  ;; Retained: no mutation comparison was run before the lane cap; the exact absolute, relative and file-only directory strings stay an example.
  (it "pathname-directory-string-handles-path-kinds"
    "Directory extraction preserves absolute, relative, and file-only paths."
    (expect "/tmp/"
            :to-equal
            (nshell.domain.expansion::pathname-directory-string "/tmp/a.txt"))
    (expect "tmp/"
            :to-equal
            (nshell.domain.expansion::pathname-directory-string "tmp/a.txt"))
    (expect ""
            :to-equal
            (nshell.domain.expansion::pathname-directory-string "a.txt"))
    (expect "/tmp/"
            :to-equal
            (nshell.domain.expansion::glob-root "/tmp/a.txt")))

  ;; Retained: no mutation comparison was run before the lane cap; the exact value=$FOO double-quoted expansion stays an example.
  (it "double-quoted-expands-variables"
    "Double-quoted contents expand $VAR but stay a single field."
    (%assert-expansion-cases-with-env (string=
                                       #'nshell.domain.expansion:expand-double-quoted
                                       (test-expansion-env))
      ("value=bar" "value=$FOO")))

  ;; Retained: expand-by-quote-style is a macro, so run-mutations (which rewrites defuns) has no candidate; the exact one-branch dispatch contract stays an example.
  (it "quote-style-dispatch-selects-forms"
    "Quote-style dispatch should evaluate exactly one branch."
    (dolist (case '((nil ("unquoted") :unquoted)
                    (:single ("single") :single)
                    (:double ("double") :double)))
      (destructuring-bind (style expected branch) case
        (%assert-quote-style-dispatch-case style expected branch))))

  ;; Retained: the invalid-style error branch lives in the same macro, which run-mutations cannot rewrite; the error contract stays an example.
  (it "quote-style-dispatch-rejects-invalid-style"
    "Quote-style dispatch should reject invalid styles."
    (expect (lambda () (nshell.domain.expansion:expand-by-quote-style
       :bogus
       '("unquoted")
       '("single")
       '("double"))) :to-throw 'error))


  ;; Retained: the private helper was not individually mutation-compared; its literal-vs-variable split rows stay an example.
  (it "command-name-unquoted-fields-split-only-variable-originated-fields"
    "Unquoted command names split only when raw text contains variable expansion."
    (let ((env (test-expansion-env)))
      (expect '("literal word") :to-equal (nshell.domain.expansion::%command-name-unquoted-fields
                  "literal word" env nil))
      (expect '("echo" "bar") :to-equal (nshell.domain.expansion::%command-name-unquoted-fields
                  "echo $FOO" env nil))))

  ;; Retained: %command-name-field-splitting-required-p contains only FIND, which run-mutations does not rewrite; the dollar-origin contract stays an example.
  (it "command-name-field-splitting-required-p-documents-origin-rule"
    "Command-position splitting is tied to raw variable-reference syntax."
    (expect (nshell.domain.expansion::%command-name-field-splitting-required-p
               "literal word") :to-be-null)
    (expect (nshell.domain.expansion::%command-name-field-splitting-required-p
         "echo $FOO") :to-be-truthy))

  ;; Retained: the exact 0-field and 2-field command-name ambiguity message text is the contract.
  (it "command-name-by-quote-style"
    "Command-name expansion collapses to one field or returns the ambiguity error."
    (let ((env (test-expansion-env)))
      (setf env (nshell.domain.environment:env-set env "CMD" "echo" nil))
      (setf env (nshell.domain.environment:env-set env "EMPTY" "" nil))
      (%assert-command-name-case "$CMD" nil "echo" nil env)
      (%assert-command-name-case "$EMPTY" nil nil 0 env)
      (%assert-command-name-case "echo $FOO" nil nil 2 env)))

  ;; Retained: the exact 0-field and 2-field ambiguity messages were not mutation-compared; they stay an example.
  (it "single-command-name-or-error-validates-non-empty-cardinality"
    "Command-position resolution drops empty fields before validating cardinality."
    (multiple-value-bind (command error)
        (nshell.domain.expansion::%single-command-name-or-error "$EMPTY" '(""))
      (expect command :to-be-null)
      (expect (format nil "nshell: $EMPTY: command name expansion produced 0 fields~%") :to-equal error))
    (multiple-value-bind (command error)
        (nshell.domain.expansion::%single-command-name-or-error "$CMD" '("" "echo" ""))
      (expect "echo" :to-equal command)
      (expect error :to-be-null))
    (multiple-value-bind (command error)
        (nshell.domain.expansion::%single-command-name-or-error "$CMD" '("echo" "printf"))
        (expect command :to-be-null)
        (expect (format nil "nshell: $CMD: command name expansion produced 2 fields~%") :to-equal error)))

  ;; Retained: the candidate-level empty-field rows were not mutation-compared; they stay an example.
  (it "command-name-candidate-resolves-non-empty-cardinality"
    "command-name-candidate owns empty-field removal before command resolution."
    (let ((candidate (nshell.domain.expansion::%make-command-name-candidate
                      "$CMD"
                      '("" "echo" ""))))
      (expect '("echo") :to-equal (nshell.domain.expansion::command-name-candidate-non-empty-fields
                  candidate))
      (multiple-value-bind (command error)
          (nshell.domain.expansion::%resolve-command-name-candidate candidate)
        (expect "echo" :to-equal command)
        (expect error :to-be-null))))


  ;; Retained: the compound pre-/suffix cross-product rows were not mutation-compared; they stay an example.
  (it "argv-list-compound-expansion"
    "Unquoted $argv list references expand as compound field fragments."
    (let ((env (test-expansion-env))
          (nshell.domain.expansion:*positional-args* '("alpha" "beta" "gamma")))
      (%assert-expansion-cases-with-env (equal
                                         #'nshell.domain.expansion:expand-all
                                         env)
        (("alpha" "beta" "gamma") "$argv")
        (("pre-alpha.txt" "pre-beta.txt" "pre-gamma.txt") "pre-$argv.txt")
        (("pre-alpha.txt" "pre-beta.txt") "pre-$argv[1..2].txt")
        (("alpha-beta" "alpha-gamma" "beta-beta" "beta-gamma")
         "$argv[1..2]-$argv[2..3]"))
      (let ((nshell.domain.expansion:*positional-args* '("literal-$FOO")))
        (%assert-expansion-cases-with-env (equal
                                           #'nshell.domain.expansion:expand-all
                                           env)
          (("pre-literal-$FOO") "pre-$argv[1]")))
      (%assert-expansion-cases-with-env (equal
                                         #'nshell.domain.expansion:expand-all
                                         env)
        (("missing-") "missing-$argv[9]"))))


  ;; Retained: the space-inside-element rows were not mutation-compared; they stay an example.
  (it "variable-list-expansion-preserves-spaces-inside-elements"
    "Indexed variables use structured list elements instead of splitting scalar text."
    (let ((env (nshell.domain.environment:env-set-values
                (test-expansion-env)
                "FILES"
                '("hello world" "tail")
                nil)))
      (%assert-expansion-cases-with-env (string=
                                         #'nshell.domain.expansion:expand-variables
                                         env)
        ("hello world" "$FILES[1]"))
      (%assert-expansion-cases-with-env (equal
                                         #'nshell.domain.expansion:expand-all
                                         env)
        (("pre-hello world.txt" "pre-tail.txt") "pre-$FILES.txt")
        (("pre-hello world.txt" "pre-tail.txt") "pre-$FILES[1..2].txt"))))

  ;; Retained: the exact sum=$((3 + 4)) arithmetic rows were not mutation-compared; they stay an example.
  (it "double-quoted-expands-arithmetic"
    "Arithmetic $((...)) is evaluated inside double quotes (POSIX)."
    (let ((env (test-expansion-env)))            ; FOO = bar
      (%assert-expansion-cases-with-env (string=
                                         #'nshell.domain.expansion:expand-double-quoted
                                         env)
        ("sum=7" "sum=$((3 + 4))")
        ("bar-3" "$FOO-$((1+2))"))))

  ;; Retained: expand-double-quoted only calls other functions, so run-mutations has no comparison to rewrite; the literal glob text stays an example.
  (it "double-quoted-suppresses-globbing"
    "Double-quoted contents must not be glob-expanded."
    (%assert-expansion-cases-with-env (string=
                                       #'nshell.domain.expansion:expand-double-quoted
                                       (test-expansion-env))
      ("*" "*")
      ("a*b?c" "a*b?c"))))


(defun arith-env ()
  (let ((env (nshell.domain.environment:make-environment)))
    (setf env (nshell.domain.environment:env-set env "X" "10" nil))
    (setf env (nshell.domain.environment:env-set env "Y" "3" nil))
    env))


(describe "expansion-tests"
  ;; Retained: the empty, blank-only, newline and tab rows were not mutation-compared; they stay an example.
  (it "split-whitespace-fields-handles-edge-cases"
    "whitespace splitting produces fields from space/tab/newline separators."
    (flet ((split (s) (nshell.domain.expansion::%split-whitespace-fields s)))
      (expect (split "") :to-be-null)
      (expect (split "   ") :to-be-null)
      (expect '("abc") :to-equal (split "abc"))
      (expect '("a" "b" "c") :to-equal (split "a b c"))
      (expect '("a" "b") :to-equal (split "  a  b  "))
      (expect '("a" "b") :to-equal (split (format nil "a~%b")))
      (expect '("a" "b") :to-equal (split (format nil "a~Cb" #\Tab)))))

  ;; Retained: the exact scanner boundary list and constructor-name contract were not mutation-compared; they stay an example.
  (it "whitespace-field-scanner-accumulates-field-boundaries"
    "Scanner state exposes field-boundary accumulation for whitespace splitting."
    (expect (fboundp 'nshell.domain.expansion::make-whitespace-field-scanner) :to-be-falsy)
    (expect (fboundp 'nshell.domain.expansion::%make-whitespace-field-scanner) :to-be-truthy)
    (let* ((text (format nil " alpha~Cbeta~Cgamma " #\Tab #\Newline))
           (scanner (nshell.domain.expansion::%make-whitespace-field-scanner text)))
      (loop for index from 0 below (length text)
            do (setf scanner
                     (nshell.domain.expansion::whitespace-field-scanner-accept
                      scanner index (char text index))))
      (let ((boundaries
              (nshell.domain.expansion::whitespace-field-scanner-field-boundaries scanner)))
        (expect (every #'nshell.domain.expansion::whitespace-field-boundary-p boundaries) :to-be-truthy)
        (expect '((1 . 6) (7 . 11) (12 . 17)) :to-equal (mapcar
                    (lambda (boundary)
                      (cons
                       (nshell.domain.expansion::whitespace-field-boundary-start boundary)
                       (nshell.domain.expansion::whitespace-field-boundary-end boundary)))
                    boundaries))
        (expect '("alpha" "beta" "gamma") :to-equal (mapcar
                    (lambda (boundary)
                      (nshell.domain.expansion::whitespace-field-boundary-text boundary text))
                    boundaries))
        (expect '("alpha" "beta" "gamma") :to-equal (nshell.domain.expansion::whitespace-field-scanner-result scanner)))))

  ;; Retained: the plain-vs-scalar fall-through rows were not mutation-compared; they stay an example.
  (it "expand-list-references-falls-through-scalar-path"
    "When there is no list reference, result equals expand-variables output."
    (let ((env (test-expansion-env)))
      ;; No $-reference at all: literal pass-through.
      (expect '("plain") :to-equal (nshell.domain.expansion::%expand-list-references "plain" env))
      ;; Scalar $VAR: falls through to expand-variables, returns one element.
      (expect '("bar") :to-equal (nshell.domain.expansion::%expand-list-references "$FOO" env))))

  ;; Retained: the multiple-field and cross-product rows were not mutation-compared; they stay an example.
  (it "expand-list-references-produces-multiple-fields"
    "List variable references expand into multiple fields."
    (let* ((env (nshell.domain.environment:env-set-values
                 (test-expansion-env) "WORDS" '("one" "two" "three") nil)))
      ;; Bare $VAR is a structured list in unquoted expansion.
      (expect '("one" "two" "three") :to-equal (nshell.domain.expansion::%expand-list-references "$WORDS" env))
      ;; Indexed reference $VAR[1..-1] produces separate fields.
      (expect '("one" "two" "three") :to-equal (nshell.domain.expansion::%expand-list-references "$WORDS[1..-1]" env))
      ;; Prefix literal + indexed reference produces cross-product.
      (expect '("pre-one" "pre-two" "pre-three") :to-equal (nshell.domain.expansion::%expand-list-references "pre-$WORDS[1..-1]" env))))

  ;; Retained: %list-reference-fragment-at has only CHAR=/WHEN, which run-mutations does not rewrite; its exact fragment projection stays an example.
  (it "list-reference-fragment-at-projects-field-producing-fragments"
    "list-reference-fragment-at projects field-producing references into fragments."
    (let ((env (nshell.domain.environment:env-set-values
                (test-expansion-env) "WORDS" '("one" "two" "three") nil)))
      (multiple-value-bind (fragment next)
          (nshell.domain.expansion::%list-reference-fragment-at
           "$WORDS[1..2]" 0 (length "$WORDS[1..2]") env)
        (expect (nshell.domain.expansion::unquoted-field-fragment-p fragment) :to-be-truthy)
        (expect :list-reference :to-be (nshell.domain.expansion::unquoted-field-fragment-kind fragment))
        (expect '("one" "two") :to-equal (nshell.domain.expansion::unquoted-field-fragment-value fragment))
        (expect 12 :to-equal next)
        (expect '("pre-one" "pre-two") :to-equal (nshell.domain.expansion::%apply-unquoted-field-fragment
                    '("pre-") fragment env)))
      (expect (nshell.domain.expansion::%list-reference-fragment-at
                 "literal" 0 (length "literal") env) :to-be-null)))

  ;; Retained: %find-matching-brace has only ZEROP/CHAR=, which run-mutations does not rewrite; the balanced-closing-brace index contract stays an example.
  (it "find-matching-brace-locates-balanced-closing-brace"
    "find-matching-brace returns the index OF the closing }, not past it."
    (flet ((mbrace (s start) (nshell.domain.expansion::%find-matching-brace s start)))
      (expect 1 :to-equal (mbrace "{}" 0))
      (expect 4 :to-equal (mbrace "{a,b}" 0))
      (expect 6 :to-equal (mbrace "{a{b}c}" 0))
      (expect (mbrace "{unclosed" 0) :to-be-null)))

  ;; Retained: %split-top-level-commas has only ZEROP/CHAR=, which run-mutations does not rewrite; its exact comma-splitting contract stays an example.
  (it "split-top-level-commas-respects-brace-nesting"
    "split-top-level-commas splits on top-level commas only."
    (flet ((split (s) (nshell.domain.expansion::%split-top-level-commas s)))
      (expect '("a" "b" "c") :to-equal (split "a,b,c"))
      (expect '("a{b,c}" "d") :to-equal (split "a{b,c},d"))
      (expect '("a") :to-equal (split "a"))
      (expect '("" "") :to-equal (split ","))))


  ;; Retained: the exact range/comma/nested/literal option rows were not mutation-compared; they stay an example.
  (it "brace-expansion-options-classifies-one-brace-group"
    "brace-expansion-options classifies a single brace group's range, comma group, or literal."
    (flet ((options (s) (nshell.domain.expansion::%brace-expansion-options s)))
      (expect '("1" "2" "3") :to-equal (options "1..3"))
      (expect '("a" "b") :to-equal (options "a,b"))
      (expect '("a{b,c}" "d") :to-equal (options "a{b,c},d"))
      (expect (options "literal") :to-be-null)))

  ;; Retained: the 25 exact expand-braces rows, the external symbol contract, and the monkeypatched no-integer-parse guard are exact-output contracts.
  (it "detects brace changes without changing expansion results"
    (dolist (name '("BRACE-EXPANSION-P" "GLOB-PATTERN-P"))
      (multiple-value-bind (symbol status)
          (find-symbol name :nshell.domain.expansion)
        (expect status :to-be :external)
        (expect (and symbol (fboundp symbol)) :to-be-truthy)))
    (dolist (case '(("plain" ("plain")) ("{a}" ("{a}"))
                    ("{a,b}" ("a" "b")) ("{1..3}" ("1" "2" "3"))
                    ("{3..1}" ("3" "2" "1")) ("{0..0}" ("0"))
                    ("{01..03}" ("1" "2" "3")) ("{a..c}" ("a" "b" "c"))
                    ("{c..a}" ("c" "b" "a")) ("{a..a}" ("a"))
                    ("{a..}" ("{a..}")) ("a{b" ("a{b"))
                    ("{1..3..0}" ("{1..3..0}")) ("{1..3..2}" ("{1..3..2}"))
                    ("{3..1..-1}" ("{3..1..-1}"))
                    ("{-1..2}" ("{-1..2}")) ("{+1..3}" ("{+1..3}"))
                    ("{a,{b,c}}" ("a" "b" "c"))
                    ("{{a,b}}" ("{{a,b}}")) ("{{a,b}" ("{{a,b}"))
                    ("{literal}{a,b}" ("{literal}a" "{literal}b"))
                    ("{a,b}{c,d}" ("ac" "ad" "bc" "bd"))
                    ("{}" ("{}")) ("{,}" ("" ""))
                    ("{a,,b}" ("a" "" "b"))
                    ("\\{a,b}" ("\\a" "\\b"))))
      (destructuring-bind (input expected) case
        (let ((expanded (nshell.domain.expansion:expand-braces input)))
          (expect (list input expanded) :to-equal (list input expected))
          (expect (list input (nshell.domain.expansion:brace-expansion-count input))
                  :to-equal (list input (length expected)))
          (expect (list input (uiop:symbol-call :nshell.domain.expansion
                                               '#:brace-expansion-p input))
                  :to-equal (list input (not (equal expanded (list input))))))))
    (let* ((endpoint (make-string 64 :initial-element #\9))
           (input (format nil "{~a..~a}" endpoint endpoint))
           (expanded (nshell.domain.expansion:expand-braces input)))
      (expect expanded :to-equal (list endpoint))
      (expect (nshell.domain.expansion:brace-expansion-p input)
              :to-equal (not (equal expanded (list input)))))
    (let* ((endpoint (make-string 4096 :initial-element #\9))
           (input (format nil "{~a..~a}" endpoint endpoint))
           (calls 0)
           (detected nil))
      (with-temporary-function
          ('nshell.domain.expansion::%brace-range-bounds
           (lambda (&rest arguments)
             (declare (ignore arguments))
             (incf calls)
             (error "brace detection must not parse integer endpoints")))
        (setf detected (nshell.domain.expansion:brace-expansion-p input)))
      (expect detected :to-be-truthy)
      (expect calls :to-equal 0)))

  ;; Retained: glob-pattern-p has only SOME/MEMBER, which run-mutations does not rewrite; its wildcard-character contract stays an example.
  (it "glob-pattern-p-detects-wildcard-characters"
    "glob-pattern-p returns true for patterns containing * ? or [."
    (flet ((pat (s) (nshell.domain.expansion::glob-pattern-p s)))
      (expect (pat "*.txt") :to-be-truthy)
      (expect (pat "file?.c") :to-be-truthy)
      (expect (pat "[abc]") :to-be-truthy)
      (expect (pat "plain") :to-be-falsy)
      (expect (pat "a.b.c") :to-be-falsy)))

  ;; Retained: the outside-root normalization row was not mutation-compared; it stays an example.
  (it "glob-match-subject-normalizes-files-outside-root"
    "A candidate outside the computed root remains usable for matching."
    (let* ((subject (nshell.domain.expansion::%glob-file-match-subject
                     "*.txt" "/tmp/" #p"other.txt"))
           (candidate (nshell.domain.expansion::%glob-match-subject-candidate
                       subject)))
      (expect "/tmp/other.txt" :to-equal candidate))))

;;; ------------------------------------------------------------------
;;; Generated-input properties (T-0).  Fixed regression rows are routed
;;; through the same HOLD function the generated property uses.
;;; ------------------------------------------------------------------

(defun %exp-pbt-safe-name (name)
  "Return NAME, except the reserved positional-args name, which becomes ARGV_."
  (if (string= name "argv") "argv_" name))

(defun %exp-pbt-join (fields)
  (format nil "~{~a~^ ~}" fields))

(defun %exp-pbt-join-comma (fields)
  (format nil "~{~a~^,~}" fields))

(defun gen-exp-pbt-no-dollar-text (&key (min-length 0) (max-length 8))
  "Text without $, so variable and arithmetic expansion cannot fire."
  (gen-string :min-length min-length :max-length max-length
              :characters "abcXYZ019 _-./,:{}[]*?\"'"))

(defun gen-exp-pbt-path-segment ()
  "A path component without / or . so PATHNAME parsing cannot normalize it."
  (gen-string :min-length 1 :max-length 8 :characters "abcXYZ019_-"))

(defun gen-exp-pbt-field-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (pbt-random-below rng 5)
           collect (case (pbt-random-below rng 3) (0 "") (1 "x") (t "yy"))))
   :shrink (lambda (fields)
             (when (plusp (length fields))
               (list (subseq fields 0 (1- (length fields))))))
   :name :exp-pbt-field-list))

(defun gen-exp-pbt-quote-style ()
  (make-pbt-generator
   (lambda (rng) (nth (pbt-random-below rng 3) '(nil :single :double)))
   :name :exp-pbt-quote-style))

(defun gen-exp-pbt-invalid-quote-style ()
  (make-pbt-generator
   (lambda (rng)
     (nth (pbt-random-below rng 5)
          '(:bogus :quoted 1 "single" :double-quote)))
   :name :exp-pbt-invalid-quote-style))


(defun gen-exp-pbt-word-list (&key (min-words 2) (max-words 4))
  "2-4 words without dots, commas or braces, so they cannot form a brace range
or a nested comma group by accident."
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (+ min-words (pbt-random-below rng (1+ (- max-words min-words))))
           collect (let* ((length (+ 1 (pbt-random-below rng 8)))
                          (text (make-string length)))
                     (dotimes (index length text)
                       (setf (char text index)
                             (char "abcXYZ019_-"
                                   (pbt-random-below rng 11)))))))
   :shrink (lambda (words)
             (when (> (length words) min-words)
               (list (subseq words 0 (1- (length words))))))
   :name :exp-pbt-word-list))

(defun gen-exp-pbt-list-values ()
  "1-4 list values; an element may contain spaces, which must stay one field."
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (+ 1 (pbt-random-below rng 4))
           collect (let* ((length (+ 1 (pbt-random-below rng 6)))
                          (text (make-string length)))
                     (dotimes (index length text)
                       (setf (char text index)
                             (char "abcXYZ019 _-."
                                   (pbt-random-below rng 13)))))))
   :shrink (lambda (values)
             (when (> (length values) 1)
               (list (subseq values 0 (1- (length values))))))
   :name :exp-pbt-list-values))

(describe "expansion-properties"
  ;; Property: generated $NAME and ${NAME} references expand to the value with
  ;; the literal prefix and suffix preserved.
  (it "pbt-variable-and-braced-expansion"
    (flet ((holds (name value left right)
             (let* ((name (%exp-pbt-safe-name name))
                    (env (nshell.domain.environment:env-set
                          (nshell.domain.environment:make-environment)
                          name value nil)))
               (and (string= (concatenate 'string left value)
                             (nshell.domain.expansion:expand-variables
                              (concatenate 'string left "$" name) env))
                    (string= (concatenate 'string left value right)
                             (nshell.domain.expansion:expand-variables
                              (concatenate 'string left "${" name "}" right) env))))))
      (expect (holds "FOO" "bar" "value=" "") :to-be-truthy)
      (expect (holds "FOO" "" "$" "") :to-be-truthy)
      (check-property (:trials 100)
          ((name (gen-shell-variable-name))
           (value (gen-string :max-length 12))
           (left (gen-exp-pbt-no-dollar-text))
           (right (gen-exp-pbt-no-dollar-text)))
        (holds name value left right))))

  ;; Property: a leading ~ or ~CURRENT-USER prefix uses HOME, while unknown
  ;; users and an environment without HOME/USER stay literal.
  (it "pbt-tilde-expansion"
    (flet ((holds (home user suffix)
             (let* ((env (nshell.domain.environment:env-set
                          (nshell.domain.environment:env-set
                           (nshell.domain.environment:make-environment)
                           "HOME" home nil)
                          "USER" user nil))
                    (empty (nshell.domain.environment:make-environment))
                    (other (concatenate 'string "other-" user)))
               (and (string= (concatenate 'string home "/" suffix)
                             (nshell.domain.expansion:expand-tilde
                              (concatenate 'string "~/" suffix) env))
                    (string= (concatenate 'string home "/" suffix)
                             (nshell.domain.expansion:expand-tilde
                              (concatenate 'string "~" user "/" suffix) env))
                    (string= home
                             (nshell.domain.expansion:expand-tilde
                              (concatenate 'string "~" user) env))
                    (string= (concatenate 'string "~" other "/" suffix)
                             (nshell.domain.expansion:expand-tilde
                              (concatenate 'string "~" other "/" suffix) env))
                    (string= "~"
                             (nshell.domain.expansion:expand-tilde "~" empty))
                    (string= (concatenate 'string "~" user)
                             (nshell.domain.expansion:expand-tilde
                              (concatenate 'string "~" user) empty))))))
      (expect (holds "/tmp/nshell-home" "nshell-user" "src") :to-be-truthy)
      (expect (holds "/tmp/nshell-home" "nshell-user" "") :to-be-truthy)
      (check-property (:trials 100)
          ((home (gen-string :min-length 1 :max-length 8
                             :characters "abcXYZ019_-/"))
           (user (gen-shell-variable-name))
           (suffix (gen-string :min-length 0 :max-length 8
                               :characters "abcXYZ019_-.")))
        (holds home user suffix))))

  ;; Property: directory extraction and glob-root agree on generated absolute,
  ;; relative and file-only paths, with or without a wildcard in the leaf.
  (it "pbt-pathname-directory-and-glob-root"
    (flet ((holds (segment)
             (let ((absolute (concatenate 'string "/" segment "/"))
                   (relative (concatenate 'string segment "/")))
               (and (string= absolute
                             (nshell.domain.expansion::pathname-directory-string
                              (concatenate 'string "/" segment "/a.txt")))
                    (string= relative
                             (nshell.domain.expansion::pathname-directory-string
                              (concatenate 'string segment "/a.txt")))
                    (string= ""
                             (nshell.domain.expansion::pathname-directory-string "a.txt"))
                    (string= absolute
                             (nshell.domain.expansion::glob-root
                              (concatenate 'string "/" segment "/a.txt")))
                    (string= absolute
                             (nshell.domain.expansion::glob-root
                              (concatenate 'string "/" segment "/a*.txt")))
                    (string= relative
                             (nshell.domain.expansion::glob-root
                              (concatenate 'string segment "/a*.txt")))))))
      (expect (holds "tmp") :to-be-truthy)
      (check-property (:trials 100)
          ((segment (gen-exp-pbt-path-segment)))
        (holds segment))))

  ;; Property: double-quoted contents expand ${NAME}/$NAME and keep the literal
  ;; text around them.
  (it "pbt-double-quoted-variable-expansion"
    (flet ((holds (name value left right)
             (let* ((name (%exp-pbt-safe-name name))
                    (env (nshell.domain.environment:env-set
                          (nshell.domain.environment:make-environment)
                          name value nil)))
               (and (string= (concatenate 'string left value right)
                             (nshell.domain.expansion:expand-double-quoted
                              (concatenate 'string left "${" name "}" right) env))
                    (string= (concatenate 'string left value "-x")
                             (nshell.domain.expansion:expand-double-quoted
                              (concatenate 'string left "$" name "-x") env))))))
      (expect (holds "FOO" "bar" "value=" "") :to-be-truthy)
      (check-property (:trials 100)
          ((name (gen-shell-variable-name))
           (value (gen-string :max-length 12))
           (left (gen-exp-pbt-no-dollar-text))
           (right (gen-exp-pbt-no-dollar-text)))
        (holds name value left right))))

  ;; Property: $((A + B)) inside double quotes evaluates to the integer sum.
  (it "pbt-double-quoted-arithmetic-expansion"
    (flet ((holds (a b)
             (string= (format nil "sum=~d" (+ a b))
                      (nshell.domain.expansion:expand-double-quoted
                       (format nil "sum=$((~d + ~d))" a b)
                       (test-expansion-env)))))
      (expect (holds 3 4) :to-be-truthy)
      (expect (string= "bar-3"
                       (nshell.domain.expansion:expand-double-quoted
                        "$FOO-$((1+2))" (test-expansion-env)))
              :to-be-truthy)
      (expect (string= "1"
                       (nshell.domain.expansion:expand-double-quoted
                        "$((-3 + 4))" (test-expansion-env)))
              :to-be-truthy)
      (check-property (:trials 100)
          ((a (gen-in-range 0 50))
           (b (gen-in-range 0 50)))
        (holds a b))))

  ;; Property: double quotes pass text without $ through unchanged, so glob
  ;; characters stay literal.
  (it "pbt-double-quoted-suppresses-globbing"
    (flet ((holds (text)
             (string= text
                      (nshell.domain.expansion:expand-double-quoted
                       text (test-expansion-env)))))
      (expect (holds "*") :to-be-truthy)
      (expect (holds "a*b?c") :to-be-truthy)
      (check-property (:trials 100)
          ((text (gen-exp-pbt-no-dollar-text)))
        (holds text))))

  ;; Property: quote-style dispatch evaluates exactly the branch for the style
  ;; and returns its value.
  (it "pbt-quote-style-dispatch-evaluates-one-branch"
    (labels ((holds (style)
               (let ((calls nil)
                     (expected-branch (case style
                                        ((nil) :unquoted)
                                        (:single :single)
                                        (:double :double)))
                     (expected-value
                       (list (string-downcase (symbol-name (or style :unquoted))))))
                 (let ((value
                         (nshell.domain.expansion:expand-by-quote-style
                          style
                          (progn (push :unquoted calls) '("unquoted"))
                          (progn (push :single calls) '("single"))
                          (progn (push :double calls) '("double")))))
                   (and (equal expected-value value)
                        (equal (list expected-branch) calls))))))
      (dolist (style '(nil :single :double))
        (expect (holds style) :to-be-truthy))
      (check-property (:trials 100)
          ((style (gen-exp-pbt-quote-style)))
        (holds style))))

  ;; Property: every style outside nil/:single/:double signals an error.
  (it "pbt-invalid-quote-style-errors"
    (labels ((holds (style)
               (handler-case
                   (progn
                     (nshell.domain.expansion:expand-by-quote-style
                      style '("unquoted") '("single") '("double"))
                     nil)
                 (error () t))))
      (expect (holds :bogus) :to-be-truthy)
      (check-property (:trials 100)
          ((style (gen-exp-pbt-invalid-quote-style)))
        (holds style))))

  ;; Property: command-name fields split only when the raw text carries a
  ;; variable reference; :single stays raw and :double stays one field.
  (it "pbt-command-name-fields-by-quote-style"
    (flet ((holds (words name)
             (let* ((name (%exp-pbt-safe-name name))
                    (value (%exp-pbt-join words))
                    (env (nshell.domain.environment:env-set
                          (test-expansion-env) name value nil))
                    (plain (%exp-pbt-join words))
                    (text (concatenate 'string "echo $" name)))
               (and (equal (list plain)
                           (nshell.domain.expansion:expand-command-name-fields-by-quote-style
                            plain nil env))
                    (equal (list plain)
                           (nshell.domain.expansion:expand-command-name-fields-by-quote-style
                            plain :single env))
                    (equal (list plain)
                           (nshell.domain.expansion:expand-command-name-fields-by-quote-style
                            plain :double env))
                    (equal (list plain)
                           (nshell.domain.expansion::%command-name-unquoted-fields
                            plain env nil))
                    (equal (cons "echo" words)
                           (nshell.domain.expansion:expand-command-name-fields-by-quote-style
                            text nil env))
                    (equal (cons "echo" words)
                           (nshell.domain.expansion::%command-name-unquoted-fields
                            text env nil))
                    (equal (list text)
                           (nshell.domain.expansion:expand-command-name-fields-by-quote-style
                            text :single env))
                    (equal (list (concatenate 'string "echo " value))
                           (nshell.domain.expansion:expand-command-name-fields-by-quote-style
                            text :double env))))))
      (expect (holds '("bar") "FOO") :to-be-truthy)
      (expect (holds '("literal") "FOO") :to-be-truthy)
      (check-property (:trials 100)
          ((words (gen-shell-word-list :min-words 1 :max-words 3
                                       :quoted-probability 0))
           (name (gen-shell-variable-name)))
        (holds words name))))

  ;; Property: splitting is required exactly when the generated text contains a
  ;; dollar sign, where presence is constructed rather than tested.
  (it "pbt-command-name-splitting-required"
    (labels ((holds (text expected)
               (eql (and (nshell.domain.expansion::%command-name-field-splitting-required-p
                          text)
                         t)
                    expected)))
      (expect (holds "literal word" nil) :to-be-truthy)
      (expect (holds "echo $FOO" t) :to-be-truthy)
      (check-property (:trials 100)
          ((text (gen-exp-pbt-no-dollar-text))
           (has-dollar (gen-in-range 0 1)))
        (holds (if (= has-dollar 1)
                   (concatenate 'string text "$" "x")
                   text)
               (and (= has-dollar 1) t)))))

  ;; Property: empty fields are removed before the one-field cardinality rule,
  ;; and the ambiguity error reports the non-empty count.
  (it "pbt-command-name-cardinality"
    (labels ((non-empty-count (fields)
               (count-if (lambda (field) (plusp (length field))) fields))
             (first-non-empty (fields)
               (find-if (lambda (field) (plusp (length field))) fields))
             (holds (text fields)
               (let* ((count (non-empty-count fields))
                      (expected-command (and (= count 1) (first-non-empty fields)))
                      (expected-count-text (format nil "produced ~d fields" count)))
                 (multiple-value-bind (command error)
                     (nshell.domain.expansion::%single-command-name-or-error
                      text fields)
                   (multiple-value-bind (candidate-command candidate-error)
                       (nshell.domain.expansion::%resolve-command-name-candidate
                        (nshell.domain.expansion::%make-command-name-candidate
                         text fields))
                     (and (equal expected-command command)
                          (equal expected-command candidate-command)
                          (if expected-command
                              (and (null error) (null candidate-error))
                              (and (stringp error)
                                   (stringp candidate-error)
                                   (search expected-count-text error)
                                   (search expected-count-text candidate-error)
                                   (search text error)))))))))
      (multiple-value-bind (command error)
          (nshell.domain.expansion::%single-command-name-or-error "$EMPTY" '(""))
        (declare (ignore command))
        (expect (format nil "nshell: $EMPTY: command name expansion produced 0 fields~%")
                :to-equal error))
      (multiple-value-bind (command error)
          (nshell.domain.expansion::%single-command-name-or-error
           "$CMD" '("echo" "printf"))
        (declare (ignore command))
        (expect (format nil "nshell: $CMD: command name expansion produced 2 fields~%")
                :to-equal error))
      (expect (holds "$CMD" '("" "echo" "")) :to-be-truthy)
      (expect (holds "$EMPTY" '("")) :to-be-truthy)
      (check-property (:trials 100)
          ((text (gen-string :max-length 5))
           (fields (gen-exp-pbt-field-list)))
        (holds text fields))))

  ;; Property: scalar $argv, indexed $argv[N] and range $argv[A..B] select the
  ;; same arguments the model index arithmetic picks, and compound references
  ;; cross-product the selected fields.
  (it "pbt-argv-reference-expansion"
    (labels ((norm (index count)
               (if (minusp index) (+ count index) (1- index)))
             (slice (items start end)
               (let* ((count (length items))
                      (from (norm start count))
                      (to (norm end count)))
                 (if (<= from to)
                     (loop for index from from to to collect (nth index items))
                     (loop for index from from downto to collect (nth index items)))))
             (holds (args index a b)
               (let* ((count (length args))
                      (i (norm index count))
                      (selected (slice args a b))
                      (m (min 2 count))
                      (expected-cartesian
                        (loop for left in args
                              append (loop for right in (slice args m count)
                                           collect (concatenate 'string left "-" right)))))
                 (let ((nshell.domain.expansion:*positional-args* args)
                       (env (test-expansion-env)))
                   (and (string= (%exp-pbt-join args)
                                 (nshell.domain.expansion:expand-variables "$argv" env))
                        (string= (nth i args)
                                 (nshell.domain.expansion:expand-variables
                                  (format nil "$argv[~d]" index) env))
                        (string= (%exp-pbt-join selected)
                                 (nshell.domain.expansion:expand-variables
                                  (format nil "$argv[~d..~d]" a b) env))
                        (equal args
                               (nshell.domain.expansion:expand-all "$argv" env))
                        (equal (mapcar (lambda (item)
                                         (concatenate 'string "pre-" item ".txt"))
                                       args)
                               (nshell.domain.expansion:expand-all "pre-$argv.txt" env))
                        (equal (mapcar (lambda (item)
                                         (concatenate 'string "pre-" item ".txt"))
                                       (slice args 1 m))
                               (nshell.domain.expansion:expand-all
                                (format nil "pre-$argv[1..~d].txt" m) env))
                        (equal expected-cartesian
                               (nshell.domain.expansion:expand-all
                                (format nil "$argv-$argv[~d..~d]" m count) env)))))))
      (let ((nshell.domain.expansion:*positional-args* '("alpha" "beta" "gamma"))
            (env (test-expansion-env)))
        (flet ((scalar (input expected)
                 (expect (string= expected
                                  (nshell.domain.expansion:expand-variables input env))
                         :to-be-truthy))
               (compound (input expected)
                 (expect (equal expected
                                (nshell.domain.expansion:expand-all input env))
                         :to-be-truthy)))
          (scalar "$argv" "alpha beta gamma")
          (scalar "$argv[1]" "alpha")
          (scalar "$argv[3]" "gamma")
          (scalar "$argv[5]" "")
          (scalar "$argv[-1]" "gamma")
          (scalar "$argv[1..2]" "alpha beta")
          (scalar "$argv[2..-1]" "beta gamma")
          (scalar "$argv[-1..1]" "gamma beta alpha")
          (scalar "x-$argv[2]-y" "x-beta-y")
          (compound "$argv" '("alpha" "beta" "gamma"))
          (compound "pre-$argv.txt" '("pre-alpha.txt" "pre-beta.txt" "pre-gamma.txt"))
          (compound "pre-$argv[1..2].txt" '("pre-alpha.txt" "pre-beta.txt"))
          (compound "$argv[1..2]-$argv[2..3]"
                    '("alpha-beta" "alpha-gamma" "beta-beta" "beta-gamma"))
          (compound "missing-$argv[9]" '("missing-"))))
      (let ((nshell.domain.expansion:*positional-args* nil)
            (env (test-expansion-env)))
        (expect (string= "" (nshell.domain.expansion:expand-variables "$argv" env))
                :to-be-truthy)
        (expect (string= "$1" (nshell.domain.expansion:expand-variables "$1" env))
                :to-be-truthy))
      (let ((nshell.domain.expansion:*positional-args* '("literal-$FOO"))
            (env (test-expansion-env)))
        (expect (equal '("pre-literal-$FOO")
                       (nshell.domain.expansion:expand-all "pre-$argv[1]" env))
                :to-be-truthy))
      (check-property (:trials 50)
          ((args (gen-shell-word-list :min-words 1 :max-words 4
                                      :quoted-probability 0))
           (raw-index (gen-in-range 1 4))
           (index-sign (gen-in-range 0 1))
           (raw-a (gen-in-range 1 4))
           (a-sign (gen-in-range 0 1))
           (raw-b (gen-in-range 1 4))
           (b-sign (gen-in-range 0 1)))
        (let* ((count (length args))
               (index (let ((n (min raw-index count)))
                        (if (= index-sign 1) (- n) n)))
               (a (let ((n (min raw-a count)))
                    (if (= a-sign 1) (- n) n)))
               (b (let ((n (min raw-b count)))
                    (if (= b-sign 1) (- n) n))))
          (holds args index a b)))))

  ;; Property: list-variable references keep structured elements (spaces stay
  ;; one field), while the scalar $LIST view joins them with spaces.
  (it "pbt-list-variable-expansion"
    (labels ((slice (items start end)
               (if (<= start end)
                   (loop for index from (1- start) to (1- end) collect (nth index items))
                   (loop for index from (1- start) downto (1- end) collect (nth index items))))
             (holds (values)
               (let* ((count (length values))
                      (m (min 2 count))
                      (env (nshell.domain.environment:env-set-values
                            (test-expansion-env) "LIST" values nil)))
                 (and (string= (%exp-pbt-join values)
                               (nshell.domain.expansion:expand-variables "$LIST" env))
                      (string= (first values)
                               (nshell.domain.expansion:expand-variables "$LIST[1]" env))
                      (string= (%exp-pbt-join (slice values 1 m))
                               (nshell.domain.expansion:expand-variables
                                (format nil "$LIST[1..~d]" m) env))
                      (equal values
                             (nshell.domain.expansion:expand-all "$LIST" env))
                      (equal (mapcar (lambda (item)
                                       (concatenate 'string "pre-" item ".txt"))
                                     values)
                             (nshell.domain.expansion:expand-all "pre-$LIST.txt" env))
                      (equal (mapcar (lambda (item)
                                       (concatenate 'string "pre-" item ".txt"))
                                     (slice values 1 m))
                             (nshell.domain.expansion:expand-all
                              (format nil "pre-$LIST[1..~d].txt" m) env))
                      (equal (loop for left in values
                                   append (loop for right in (slice values m count)
                                                collect (concatenate 'string left "-" right)))
                             (nshell.domain.expansion:expand-all
                              (format nil "$LIST-$LIST[~d..~d]" m count) env))))))
      (expect (holds '("one" "two" "three")) :to-be-truthy)
      (expect (holds '("hello world" "tail")) :to-be-truthy)
      (let ((env (nshell.domain.environment:env-set-values
                  (test-expansion-env) "LIST" '("alpha" "beta" "gamma") nil)))
        (expect (equal '("alpha-beta" "alpha-gamma" "beta-beta" "beta-gamma")
                       (nshell.domain.expansion:expand-all
                        "$LIST[1..2]-$LIST[2..3]" env))
                :to-be-truthy))
      (let ((env (nshell.domain.environment:env-set-values
                  (test-expansion-env) "LIST" '("literal-$FOO" "beta") nil)))
        (expect (equal '("pre-literal-$FOO")
                       (nshell.domain.expansion:expand-all "pre-$LIST[1]" env))
                :to-be-truthy))
      (let ((env (nshell.domain.environment:env-set-values
                  (test-expansion-env) "LIST" '("alpha" "beta" "gamma") nil)))
        (expect (equal '("missing-")
                       (nshell.domain.expansion:expand-all "missing-$LIST[9]" env))
                :to-be-truthy))
      (check-property (:trials 50)
          ((values (gen-exp-pbt-list-values)))
        (holds values))))

  ;; Property: whitespace splitting returns the maximal non-separator runs.
  (it "pbt-whitespace-field-splitting"
    (labels ((model (text)
               (remove "" (uiop:split-string
                           text :separator '(#\Space #\Tab #\Newline))
                       :test #'string=))
             (holds (text)
               (equal (model text)
                      (nshell.domain.expansion::%split-whitespace-fields text))))
      (dolist (text (list "" "   " "abc" "a b c" "  a  b  "
                          (format nil "a~%b") (format nil "a~Cb" #\Tab)))
        (expect (holds text) :to-be-truthy))
      (check-property (:trials 100)
          ((text (gen-string :min-length 0 :max-length 12
                             :characters (format nil "abc ~C~C" #\Tab #\Newline))))
        (holds text))))

  ;; Property: the whitespace scanner's boundaries, boundary texts and result
  ;; equal the runs a plain index scan finds.
  (it "pbt-whitespace-field-scanner-boundaries"
    (labels ((model (text)
               (let ((runs nil) (start nil))
                 (loop for index from 0 below (length text)
                       for separator-p = (member (char text index)
                                                 '(#\Space #\Tab #\Newline)
                                                 :test #'char=)
                       do (cond (separator-p
                                 (when start
                                   (push (cons start index) runs)
                                   (setf start nil)))
                                ((null start) (setf start index)))
                       finally (when start
                                 (push (cons start (length text)) runs)))
                 (nreverse runs)))
             (scan (text)
               (let ((scanner (nshell.domain.expansion::%make-whitespace-field-scanner
                               text)))
                 (loop for index from 0 below (length text)
                       do (setf scanner
                                (nshell.domain.expansion::whitespace-field-scanner-accept
                                 scanner index (char text index))))
                 scanner))
             (holds (text)
               (let* ((scanner (scan text))
                      (boundaries
                        (nshell.domain.expansion::whitespace-field-scanner-field-boundaries
                         scanner))
                      (runs (model text))
                      (run-texts (mapcar (lambda (run)
                                           (subseq text (car run) (cdr run)))
                                         runs)))
                 (and (every #'nshell.domain.expansion::whitespace-field-boundary-p
                             boundaries)
                      (equal runs
                             (mapcar
                              (lambda (boundary)
                                (cons
                                 (nshell.domain.expansion::whitespace-field-boundary-start
                                  boundary)
                                 (nshell.domain.expansion::whitespace-field-boundary-end
                                  boundary)))
                              boundaries))
                      (equal run-texts
                             (mapcar
                              (lambda (boundary)
                                (nshell.domain.expansion::whitespace-field-boundary-text
                                 boundary text))
                              boundaries))
                      (equal run-texts
                             (nshell.domain.expansion::whitespace-field-scanner-result
                              scanner))))))
      (expect (fboundp 'nshell.domain.expansion::make-whitespace-field-scanner)
              :to-be-falsy)
      (expect (fboundp 'nshell.domain.expansion::%make-whitespace-field-scanner)
              :to-be-truthy)
      (let ((text (format nil " alpha~Cbeta~Cgamma " #\Tab #\Newline)))
        (expect (holds text) :to-be-truthy)
        (let ((scanner (scan text)))
          (expect (equal '((1 . 6) (7 . 11) (12 . 17))
                         (mapcar
                          (lambda (boundary)
                            (cons
                             (nshell.domain.expansion::whitespace-field-boundary-start
                              boundary)
                             (nshell.domain.expansion::whitespace-field-boundary-end
                              boundary)))
                          (nshell.domain.expansion::whitespace-field-scanner-field-boundaries
                           scanner)))
                  :to-be-truthy)
          (expect (equal '("alpha" "beta" "gamma")
                         (nshell.domain.expansion::whitespace-field-scanner-result
                          scanner))
                  :to-be-truthy)))
      (check-property (:trials 100)
          ((text (gen-string :min-length 0 :max-length 12
                             :characters (format nil "abc ~C~C" #\Tab #\Newline))))
        (holds text))))

  ;; Property: a scalar $NAME reference yields its one string as one field,
  ;; while text without $ returns the expanded scalar as one field.
  (it "pbt-scalar-list-reference-single-field"
    (flet ((holds (name value plain)
             (let* ((name (%exp-pbt-safe-name name))
                    (env (nshell.domain.environment:env-set
                          (test-expansion-env) name value nil)))
               (and (equal (list value)
                           (nshell.domain.expansion::%expand-list-references
                            (concatenate 'string "$" name) env))
                    (equal (list (concatenate 'string "pre-" value "-post"))
                           (nshell.domain.expansion::%expand-list-references
                            (concatenate 'string "pre-$" name "-post") env))
                    (equal (list plain)
                           (nshell.domain.expansion::%expand-list-references
                            plain env))))))
      (expect (holds "FOO" "bar" "plain") :to-be-truthy)
      (check-property (:trials 100)
          ((name (gen-shell-variable-name))
           (value (gen-string :max-length 12))
           (plain (gen-exp-pbt-no-dollar-text)))
        (holds name value plain))))

  ;; Property: a list variable reference produces one field per element and a
  ;; prefix literal cross-products with the selected fields.
  (it "pbt-list-reference-multiple-fields"
    (flet ((holds (values)
             (let ((env (nshell.domain.environment:env-set-values
                         (test-expansion-env) "WORDS" values nil)))
               (and (equal values
                           (nshell.domain.expansion::%expand-list-references
                            "$WORDS" env))
                    (equal values
                           (nshell.domain.expansion::%expand-list-references
                            "$WORDS[1..-1]" env))
                    (equal (mapcar (lambda (item)
                                     (concatenate 'string "pre-" item))
                                   values)
                           (nshell.domain.expansion::%expand-list-references
                            "pre-$WORDS[1..-1]" env))))))
      (expect (holds '("one" "two" "three")) :to-be-truthy)
      (check-property (:trials 100)
          ((values (gen-shell-word-list :min-words 1 :max-words 4
                                        :quoted-probability 0)))
        (holds values))))

  ;; Property: a balanced list-reference fragment selects the projected range
  ;; and its next index is the end of the input.
  (it "pbt-list-reference-fragment-projection"
    (labels ((slice (items start end)
               (if (<= start end)
                   (loop for index from (1- start) to (1- end)
                         collect (nth index items))
                   (loop for index from (1- start) downto (1- end)
                         collect (nth index items))))
             (holds (values start end)
               (let* ((count (length values))
                      (a (min start count))
                      (b (min end count))
                      (input (format nil "$WORDS[~d..~d]" a b))
                      (env (nshell.domain.environment:env-set-values
                            (test-expansion-env) "WORDS" values nil)))
                 (multiple-value-bind (fragment next)
                     (nshell.domain.expansion::%list-reference-fragment-at
                      input 0 (length input) env)
                   (and fragment
                        (nshell.domain.expansion::unquoted-field-fragment-p fragment)
                        (eq :list-reference
                            (nshell.domain.expansion::unquoted-field-fragment-kind
                             fragment))
                        (equal (slice values a b)
                               (nshell.domain.expansion::unquoted-field-fragment-value
                                fragment))
                        (eql (length input) next)
                        (equal (mapcar (lambda (item)
                                         (concatenate 'string "pre-" item))
                                       (slice values a b))
                               (nshell.domain.expansion::%apply-unquoted-field-fragment
                                '("pre-") fragment env))))))
             (plain-holds (plain)
               (null (nshell.domain.expansion::%list-reference-fragment-at
                      plain 0 (length plain) (test-expansion-env)))))
      (expect (holds '("one" "two" "three") 1 2) :to-be-truthy)
      (expect (plain-holds "literal") :to-be-truthy)
      (check-property (:trials 100)
          ((values (gen-shell-word-list :min-words 2 :max-words 4
                                        :quoted-probability 0))
           (start (gen-in-range 1 3))
           (end (gen-in-range 1 3)))
        (holds values start end))))

  ;; Property: the matching close of the outermost balanced brace is the last
  ;; character, and an unbalanced string has none.
  (it "pbt-matching-brace-index"
    (flet ((holds (depth filler)
             (let* ((opens (make-string depth :initial-element #\{))
                    (closes (make-string depth :initial-element #\}))
                    (input (concatenate 'string opens filler closes)))
               (and (= (1- (length input))
                       (nshell.domain.expansion::%find-matching-brace input 0))
                    (null (nshell.domain.expansion::%find-matching-brace
                           (subseq input 0 (1- (length input))) 0))))))
      (expect (holds 1 "") :to-be-truthy)
      (expect (= 4 (nshell.domain.expansion::%find-matching-brace "{a,b}" 0))
              :to-be-truthy)
      (expect (= 6 (nshell.domain.expansion::%find-matching-brace "{a{b}c}" 0))
              :to-be-truthy)
      (expect (null (nshell.domain.expansion::%find-matching-brace
                     "{unclosed" 0))
              :to-be-truthy)
      (check-property (:trials 100)
          ((depth (gen-in-range 1 5))
           (filler (gen-string :min-length 0 :max-length 8
                               :characters "ab,.-_")))
        (holds depth filler))))

  ;; Property: top-level comma splitting returns the comma-joined words and
  ;; ignores commas nested in braces.
  (it "pbt-top-level-comma-splitting"
    (flet ((holds (words)
             (equal words
                    (nshell.domain.expansion::%split-top-level-commas
                     (%exp-pbt-join-comma words)))))
      (expect (holds '("a" "b" "c")) :to-be-truthy)
      (expect (equal '("a{b,c}" "d")
                     (nshell.domain.expansion::%split-top-level-commas
                      "a{b,c},d"))
              :to-be-truthy)
      (expect (holds '("a")) :to-be-truthy)
      (expect (equal '("" "")
                     (nshell.domain.expansion::%split-top-level-commas ","))
              :to-be-truthy)
      (check-property (:trials 100)
          ((words (gen-shell-word-list :min-words 2 :max-words 4
                                       :quoted-probability 0)))
        (holds words))))

  ;; Property: supported numeric and character ranges enumerate inclusively in
  ;; the endpoint order; non-range contents stay literal (NIL).
  (it "pbt-brace-range-enumeration"
    (flet ((integers (low high)
             (if (<= low high)
                 (loop for n from low to high collect (princ-to-string n))
                 (loop for n from low downto high collect (princ-to-string n))))
           (letters (left right)
             (let ((low (char-code left)) (high (char-code right)))
               (if (<= low high)
                   (loop for code from low to high
                         collect (string (code-char code)))
                   (loop for code from low downto high
                         collect (string (code-char code)))))))
      (expect (equal '("1" "2" "3")
                     (nshell.domain.expansion::%brace-range-expansion "1..3"))
              :to-be-truthy)
      (expect (equal '("3" "2" "1")
                     (nshell.domain.expansion::%brace-range-expansion "3..1"))
              :to-be-truthy)
      (expect (equal '("a" "b" "c")
                     (nshell.domain.expansion::%brace-range-expansion "a..c"))
              :to-be-truthy)
      (expect (equal '("c" "b" "a")
                     (nshell.domain.expansion::%brace-range-expansion "c..a"))
              :to-be-truthy)
      (expect (null (nshell.domain.expansion::%brace-range-expansion "no-dots"))
              :to-be-truthy)
      (expect (null (nshell.domain.expansion::%brace-range-expansion "ab..cd"))
              :to-be-truthy)
      (check-property (:trials 100)
          ((low (gen-in-range 0 30))
           (high (gen-in-range 0 30)))
        (equal (integers low high)
               (nshell.domain.expansion::%brace-range-expansion
                (format nil "~d..~d" low high))))
      (check-property (:trials 100)
          ((left (gen-in-range 0 25))
           (right (gen-in-range 0 25)))
        (let ((alphabet "abcdefghijklmnopqrstuvwxyz"))
          (equal (letters (char alphabet left) (char alphabet right))
                 (nshell.domain.expansion::%brace-range-expansion
                  (format nil "~c..~c"
                          (char alphabet left) (char alphabet right))))))
      (check-property (:trials 100)
          ((left (gen-shell-word))
           (right (gen-shell-word)))
        (null (nshell.domain.expansion::%brace-range-expansion
               (format nil "xx~a..yy~a" left right))))))

  ;; Property: one brace group is a supported range, a top-level comma group
  ;; of 2+ parts, or literal (NIL).
  (it "pbt-brace-expansion-options"
    (flet ((integers (low high)
             (if (<= low high)
                 (loop for n from low to high collect (princ-to-string n))
                 (loop for n from low downto high collect (princ-to-string n)))))
      (expect (equal '("1" "2" "3")
                     (nshell.domain.expansion::%brace-expansion-options "1..3"))
              :to-be-truthy)
      (expect (equal '("a" "b")
                     (nshell.domain.expansion::%brace-expansion-options "a,b"))
              :to-be-truthy)
      (expect (equal '("a{b,c}" "d")
                     (nshell.domain.expansion::%brace-expansion-options
                      "a{b,c},d"))
              :to-be-truthy)
      (expect (null (nshell.domain.expansion::%brace-expansion-options
                     "literal"))
              :to-be-truthy)
      (check-property (:trials 100)
          ((low (gen-in-range 0 9))
           (high (gen-in-range 0 9)))
        (equal (integers low high)
               (nshell.domain.expansion::%brace-expansion-options
                (format nil "~d..~d" low high))))
      (check-property (:trials 100)
          ((words (gen-exp-pbt-word-list :min-words 2 :max-words 4)))
        (equal words
               (nshell.domain.expansion::%brace-expansion-options
                (%exp-pbt-join-comma words))))))

  ;; Property: a word without glob characters is not a pattern, and inserting
  ;; one of * ? [ makes it one.
  (it "pbt-glob-pattern-detection"
    (flet ((holds (base glob-index position)
             (let* ((glob-character (char "*?[" glob-index))
                    (index (mod position (1+ (length base))))
                    (with-glob (concatenate 'string
                                            (subseq base 0 index)
                                            (string glob-character)
                                            (subseq base index))))
               (and (null (nshell.domain.expansion::glob-pattern-p base))
                    (and (nshell.domain.expansion::glob-pattern-p with-glob)
                         t)))))
      (expect (holds "file" 0 0) :to-be-truthy)
      (expect (holds "a.b.c" 1 2) :to-be-truthy)
      (check-property (:trials 100)
          ((base (gen-shell-word))
           (glob-index (gen-in-range 0 2))
           (position (gen-in-range 0 12)))
        (holds base glob-index position))))

  ;; Property: a candidate outside the root is joined to it, while the ./
  ;; root strips its prefix, for generated absolute and relative roots.
  (it "pbt-glob-match-subject-candidate"
    (labels ((candidate (pattern root file)
             (nshell.domain.expansion::%glob-match-subject-candidate
              (nshell.domain.expansion::%glob-file-match-subject
               pattern root file)))
           (holds (segment file absolute-p)
             (let ((root (if (= absolute-p 1)
                             (concatenate 'string "/" segment "/")
                             "./"))
                   (file-argument (if (= absolute-p 1) (pathname file) file)))
               (string= (if (= absolute-p 1)
                            (concatenate 'string root file)
                            file)
                        (candidate "*.txt" root file-argument)))))
      (expect (string= "/tmp/other.txt"
                       (candidate "*.txt" "/tmp/" #p"other.txt"))
              :to-be-truthy)
      (expect (string= "a.txt" (candidate "*.txt" "./" #p"./a.txt"))
              :to-be-truthy)
      (expect (string= "a.txt" (candidate "*.txt" "./" "a.txt"))
              :to-be-truthy)
      (check-property (:trials 100)
          ((segment (gen-exp-pbt-path-segment))
           (file (gen-exp-pbt-path-segment))
           (absolute-p (gen-in-range 0 1)))
        (holds segment file absolute-p)))))
