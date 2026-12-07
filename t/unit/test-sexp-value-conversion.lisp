(in-package #:nshell/test)

;;; The conversion layer is tested by invariants over generated values:
;;; scalar rendering, JSON/TSV/line round trips, and literal string/regex
;;; operations.  Examples whose expectation is not a function of generated
;;; input (the exported package surface, the reader dispatch, and exact
;;; wire-format text) are kept and marked per example.

(defun gen-argv-scalar ()
  "Return a generator for the scalar values argv-scalar-string accepts:
string, character, number, NIL, T and keywords of upper or mixed case."
  (make-pbt-generator
   (lambda (rng)
     (ecase (pbt-random-below rng 7)
       (0 (%pbt-produce-from (gen-string :min-length 0 :max-length 8) rng))
       (1 (char "abcXYZ019_-" (pbt-random-below rng 11)))
       (2 (- (pbt-random-below rng 2001) 1000))
       (3 (intern (string-upcase
                   (%pbt-produce-from (gen-shell-word :max-length 6) rng))
                  :keyword))
       (4 nil)
       (5 t)
       (6 (intern (concatenate 'string "Mx"
                               (%pbt-produce-from (gen-shell-word :max-length 4) rng))
                  :keyword))))
   :name :argv-scalar))

(defun %value-conversion-test-argv-scalar-expected (value)
  (typecase value
    (string value)
    (character (string value))
    (number (princ-to-string value))
    (null nil)
    (symbol (cond ((eq value t) "true")
                  ((string= (symbol-name value) (string-upcase (symbol-name value)))
                   (string-downcase (symbol-name value)))
                  (t (symbol-name value))))))

(defun %value-conversion-test-json-value (rng depth)
  "Return one JSON-able value: NIL, an integer, T, a string, a proper list of
values, or a non-empty record plist with distinct uppercase keyword keys."
  (if (or (<= depth 0) (< (pbt-random-below rng 100) 45))
      (ecase (pbt-random-below rng 4)
        (0 nil)
        (1 (- (pbt-random-below rng 2001) 1000))
        (2 t)
        (3 (%pbt-produce-from (gen-string :min-length 0 :max-length 6) rng)))
      (if (< (pbt-random-below rng 100) 50)
          (loop for index below (1+ (pbt-random-below rng 3))
                append (list (intern (format nil "K~d" index) :keyword)
                             (%value-conversion-test-json-value rng (1- depth))))
          (loop repeat (pbt-random-below rng 3)
                collect (%value-conversion-test-json-value rng (1- depth))))))

(defun gen-json-value ()
  "Return a generator for values whose JSON record/array shape round trips."
  (make-pbt-generator
   (lambda (rng) (%value-conversion-test-json-value rng 3))
   :name :json-value))

(defun gen-tsv-rows ()
  "Return a generator for non-empty TSV rows of non-empty field lists whose
fields contain no tab or line break."
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (1+ (pbt-random-below rng 3))
           collect (loop repeat (1+ (pbt-random-below rng 3))
                         collect (%pbt-produce-from
                                  (gen-string :min-length 0 :max-length 6
                                              :characters "abcXYZ019 _-./")
                                  rng))))
   :name :tsv-rows))

(defun gen-line-list ()
  "Return a generator for lists of strings that contain no line break."
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (pbt-random-below rng 5)
           collect (%pbt-produce-from
                    (gen-string :min-length 0 :max-length 8
                                :characters "abcXYZ019 _-./")
                    rng)))
   :name :line-list))

(defun gen-join-strings ()
  "Return a generator for a non-empty list of strings that never contain the
separator characters used with the join/split round trip."
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (1+ (pbt-random-below rng 4))
           collect (%pbt-produce-from
                    (gen-string :min-length 0 :max-length 6
                                :characters "abcXYZ019 ")
                    rng)))
   :name :join-strings))

(defun gen-literal-word ()
  "Return a generator for a non-empty string of regex-literal characters."
  (gen-string :min-length 1 :max-length 5
              :characters "abcXYZ019_- "))

(defun gen-literal-text ()
  "Return a generator for a string of regex-literal characters."
  (gen-string :min-length 0 :max-length 8
              :characters "abcXYZ019_- "))

(describe "sexp-value-conversion-scalars"
  (it "argv-scalar-string-renders-generated-scalars"
    (check-property (:trials 100)
        ((value (gen-argv-scalar)))
      (equal (%value-conversion-test-argv-scalar-expected value)
             (nshell.application:argv-scalar-string value))))
  ;; Retained: NIL, T, mixed-case keywords and conses are the fixed
  ;; boundary of argv-scalar-string; a cons is rejected with its source span.
  (it "argv-scalar-string-maps-nil-and-t-and-rejects-conses-with-a-source-span"
    (expect nil :to-equal (nshell.application:argv-scalar-string nil))
    (expect "true" :to-equal (nshell.application:argv-scalar-string t))
    (expect "MixedCase" :to-equal
            (nshell.application:argv-scalar-string :|MixedCase|))
    (expect (lambda () (nshell.application:argv-scalar-string '(1 2)))
            :to-throw 'nshell.application:command-argument-type-error)
    (let ((caught nil))
      (handler-case
          (nshell.application:argv-scalar-string '(1 2) :source-span '(2 5))
        (nshell.application:command-argument-type-error (condition)
          (setf caught condition)))
      (expect caught :to-be-truthy)
      (expect '(2 5) :to-equal
              (nshell.application:command-argument-type-error-source-span
               caught)))))

(describe "sexp-value-conversion-json"
  (it "to-json-and-from-json-round-trip-generated-values"
    (check-property (:trials 80)
        ((value (gen-json-value)))
      (equal value (nshell.user:from-json (nshell.user:to-json value)))))
  ;; Retained: the exact JSON text, key casing rules and the
  ;; NIL/"[]"/"{}" mapping are the wire-format example, not a generated value.
  (it "converts JSON records and lists"
    (let* ((value '(:NAME "Ada" :ITEMS (1 2) :PROFILE (:ACTIVE t) :|userName| "x"))
           (text (nshell.user:to-json value)))
      (expect "{\"name\":\"Ada\",\"items\":[1,2],\"profile\":{\"active\":true},\"userName\":\"x\"}" :to-equal text)
      (expect value :to-equal (nshell.user:from-json text)))
    (expect "{}" :to-equal (nshell.user:to-json :empty-object))
    (expect :empty-object :to-equal (nshell.user:from-json "{}"))
    (expect "[]" :to-equal (nshell.user:to-json nil))
    (expect nil :to-equal (nshell.user:from-json "[]"))
    (expect '(:FALSE :NULL t) :to-equal (nshell.user:from-json "[false,null,true]"))
    (expect "[false,null,true]" :to-equal (nshell.user:to-json '(:FALSE :NULL t)))
    (expect "{\"name\":1}" :to-equal (nshell.user:to-json (nshell.user:from-json "{\"NAME\":1}")))
    (expect "{\"false\":1}" :to-equal (nshell.user:to-json (nshell.user:from-json "[false,1]")))
    (expect '(:É 1) :to-equal (nshell.user:from-json "{\"é\":1}"))
    (expect "{\"é\":1}" :to-equal (nshell.user:to-json (nshell.user:from-json "{\"é\":1}"))))
  (it "round-trips JSON keys containing punctuation and digits"
    (let ((value '(:duration-ms 7 :user_name "Ada" :v2 9)))
      (expect value :to-equal (nshell.user:from-json (nshell.user:to-json value))))
    (let* ((context (make-test-shell-context))
           (history (nshell.application:shell-context-history context)))
      (nshell.infrastructure.persistence:history-record-add
       history "example" :duration-ms 42 :origin nil)
      (flet ((evaluate (source)
               (nshell.application:evaluate-reader-result-in-context
                context (first (nshell.domain.parsing:read-submission
                                source :reader-context :sexp)))))
        (dolist (record (list (evaluate "(run (true))")
                              (first (first (evaluate "(list (history))")))))
          (let ((round-trip (nshell.user:from-json (nshell.user:to-json record))))
            (expect (integerp (getf record :duration-ms)) :to-be-truthy)
            (expect (getf record :duration-ms) :to-equal
                    (getf round-trip :duration-ms))
            (expect record :to-equal round-trip))))))
  (it "from-json-wraps-generated-malformed-text"
    (check-property (:trials 50)
        ((suffix (gen-shell-word :max-length 8)))
      (let ((text (concatenate 'string "{" suffix)))
        (handler-case
            (progn (nshell.user:from-json text) nil)
          (nshell.application:value-conversion-error (condition)
            (and (eq :from-json
                     (nshell.application:value-conversion-error-operation condition))
                 (string= text
                          (nshell.application:value-conversion-error-input condition))
                 (typep (nshell.application:value-conversion-error-cause condition)
                        'json-kit:json-parse-error))))))))

(describe "sexp-value-conversion-tsv"
  (it "to-tsv-and-from-tsv-round-trip-generated-rows"
    (check-property (:trials 80)
        ((rows (gen-tsv-rows)))
      (equal rows (nshell.user:from-tsv (nshell.user:to-tsv rows)))))
  ;; Retained: the exact TSV text and the empty-input mapping are the
  ;; wire-format example; the rejection boundaries are fixed values too.
  (it "converts TSV rows and rejects malformed or unrepresentable data"
    (let ((text
            (nshell.user:to-tsv '(("name" "Ada") ("age" "37")))))
      (expect (concatenate 'string
                           "name" (string #\Tab) "Ada" (string #\Newline)
                           "age" (string #\Tab) "37" (string #\Newline))
              :to-equal text)
      (expect '(("name" "Ada") ("age" "37")) :to-equal
              (nshell.user:from-tsv text)))
    (expect nil :to-equal (nshell.user:from-tsv ""))
    (expect (lambda () (nshell.user:from-tsv "field"))
            :to-throw 'nshell.application:value-conversion-error)
    (expect (lambda () (nshell.user:to-tsv '(nil)))
            :to-throw 'nshell.application:value-conversion-error)
    (expect (lambda ()
              (nshell.user:to-tsv
               (list (list (concatenate 'string "bad" (string #\Tab) "field")))))
            :to-throw 'nshell.application:value-conversion-error)))

(describe "sexp-value-conversion-lines"
  (it "to-lines-and-from-lines-round-trip-generated-lines"
    (check-property (:trials 80)
        ((lines (gen-line-list)))
      (equal lines (nshell.user:from-lines (nshell.user:to-lines lines)))))
  ;; Retained: CRLF normalization and the bare-CR rejection are fixed text
  ;; boundaries of the line conversion.
  (it "normalizes line endings and emits LF-terminated lines"
    (let ((text
            (concatenate 'string "first" (string #\Return) (string #\Newline)
                         "second" (string #\Newline))))
      (expect '("first" "second") :to-equal (nshell.user:from-lines text)))
    (expect (concatenate 'string "first" (string #\Newline)
                         "second" (string #\Newline))
            :to-equal (nshell.user:to-lines '("first" "second")))
    (expect nil :to-equal (nshell.user:from-lines ""))
    (expect (lambda () (nshell.user:from-lines
                        (concatenate 'string "bad" (string #\Return) "line")))
            :to-throw 'nshell.application:value-conversion-error)
    (expect (lambda () (nshell.user:to-lines '("bad
line")))
            :to-throw 'nshell.application:value-conversion-error)))

(describe "sexp-value-conversion-regex"
  (it "regex-find-agrees-with-literal-search"
    (check-property (:trials 80)
        ((pattern (gen-literal-word))
         (text (gen-literal-text)))
      ;; The generated alphabet is literal, so a regex search is a substring search.
      (let ((position (search pattern text)))
        (equal (list (if position pattern)
                     position
                     (and position (+ position (length pattern)))
                     nil)
               (multiple-value-list
                (nshell.user:regex-find pattern text))))))
  (it "regex-find-honours-generated-start-offsets"
    (check-property (:trials 80)
        ((pattern (gen-literal-word))
         (text (gen-literal-text))
         (start-percent (gen-in-range 0 100)))
      (let* ((start (floor (* (length text) start-percent) 100))
             (position (search pattern text :start2 start)))
        (equal (list (if position pattern)
                     position
                     (and position (+ position (length pattern)))
                     nil)
               (multiple-value-list
                (nshell.user:regex-find pattern text :start start))))))
  (it "regex-match-p-agrees-with-literal-search"
    (check-property (:trials 80)
        ((pattern (gen-literal-word))
         (text (gen-literal-text)))
      (equal (not (null (search pattern text)))
             (nshell.user:regex-match-p pattern text))))
  (it "regex-replace-agrees-with-literal-replacement"
    (check-property (:trials 80)
        ((pattern (gen-literal-word))
         (replacement (gen-literal-text))
         (text (gen-literal-text))
         (all-p (gen-in-range 0 1)))
      (equal (nshell.user:replace-string text pattern replacement
                                          :all-p (plusp all-p))
             (nshell.user:regex-replace pattern replacement text
                                           :all-p (plusp all-p)))))
  (it "regex-replace-keeps-raw-byte-characters-outside-the-match"
    (let* ((raw (nshell.util:raw-byte-char 255))
           (text (coerce (list raw #\b raw #\b) 'string)))
      (expect (coerce (list raw #\X raw #\X) 'string)
              :to-equal (nshell.user:regex-replace "b" "X" text :all-p t))
      (expect (coerce (list raw #\X raw #\b) 'string)
              :to-equal (nshell.user:regex-replace "b" "X" text))
      (expect text :to-equal (nshell.user:regex-replace "z" "X" text :all-p t))))
  ;; Retained: capture groups, start past the match, the empty pattern and a
  ;; multibyte prefix are fixed regex-engine boundaries.
  (it "returns regex captures and treats replacement strings literally"
    (multiple-value-bind (match start end captures)
        (nshell.user:regex-find "(foo)(bar)?" "xfoo!")
      (expect "foo" :to-equal match)
      (expect 1 :to-equal start)
      (expect 4 :to-equal end)
      (expect '("foo" nil) :to-equal captures))
    (multiple-value-bind (match start end captures)
        (nshell.user:regex-find "foo" "xfoofoo" :start 2)
      (expect "foo" :to-equal match)
      (expect 4 :to-equal start)
      (expect 7 :to-equal end)
      (expect nil :to-equal captures))
    (multiple-value-bind (match start end captures)
        (nshell.user:regex-find "foo" "xfoo" :start 5)
      (expect nil :to-equal match)
      (expect nil :to-equal start)
      (expect nil :to-equal end)
      (expect nil :to-equal captures))
    (multiple-value-bind (match start end captures)
        (nshell.user:regex-find "" "abc" :start 3)
      (expect "" :to-equal match)
      (expect 3 :to-equal start)
      (expect 3 :to-equal end)
      (expect nil :to-equal captures))
    (multiple-value-bind (match start end captures)
        (nshell.user:regex-find "foo" "λfoo")
      (expect "foo" :to-equal match)
      (expect 1 :to-equal start)
      (expect 4 :to-equal end)
      (expect nil :to-equal captures))
    (expect t :to-equal (nshell.user:regex-match-p "foo" "xfoo"))
    (expect nil :to-equal (nshell.user:regex-match-p "z" "xfoo"))
    (expect "$1b$1" :to-equal
            (nshell.user:regex-replace "a" "$1" "aba" :all-p t))
    (let ((caught nil))
      (handler-case
          (nshell.user:regex-match-p "(" "")
        (nshell.application:value-conversion-error (condition)
          (setf caught condition)))
      (expect caught :to-be-truthy)
      (expect :regex-match-p :to-equal
              (nshell.application:value-conversion-error-operation caught))
      (expect "(" :to-equal
              (nshell.application:value-conversion-error-input caught))
      (expect (typep (nshell.application:value-conversion-error-cause caught)
                     'cl-regex-kit:regex-syntax-error) :to-be-truthy))))

(describe "sexp-value-conversion-strings"
  (it "split-string-preserves-the-generated-text-when-rejoined"
    (check-property (:trials 80)
        ((text (gen-literal-text))
         (separator (gen-literal-word)))
      (equal text
             (nshell.user:join-strings
              (nshell.user:split-string text separator)
              separator))))
  (it "split-string-part-count-follows-non-overlapping-occurrences"
    (check-property (:trials 80)
        ((text (gen-literal-text))
         (separator (gen-literal-word)))
      (labels ((occurrences (from count)
                 (let ((position (search separator text :start2 from)))
                   (if position
                       (occurrences (+ position (length separator)) (1+ count))
                       count))))
        (= (length (nshell.user:split-string text separator))
           (1+ (occurrences 0 0))))))
  (it "split-string-omit-empty-removes-only-empty-parts"
    (check-property (:trials 80)
        ((text (gen-literal-text))
         (separator (gen-literal-word)))
      (equal (remove "" (nshell.user:split-string text separator)
                     :test #'string=)
             (nshell.user:split-string text separator :omit-empty-p t))))
  (it "join-strings-round-trips-through-split-string"
    (check-property (:trials 80)
        ((strings (gen-join-strings))
         (separator (gen-in-range 0 2)))
      (let ((separator (nth separator '("_" "-" "."))))
        (equal strings
               (nshell.user:split-string
                (nshell.user:join-strings strings separator)
                separator)))))
  (it "replace-string-replaces-generated-occurrences"
    (check-property (:trials 80)
        ((text (gen-literal-text))
         (needle (gen-literal-word))
         (replacement (gen-literal-text)))
      (flet ((first-occurrence-model ()
               (let ((position (search needle text)))
                 (if position
                     (concatenate 'string
                                  (subseq text 0 position)
                                  replacement
                                  (subseq text (+ position (length needle))))
                     text)))
             (all-occurrences-model ()
               (nshell.user:join-strings
                (nshell.user:split-string text needle)
                replacement)))
        (and (string= (first-occurrence-model)
                      (nshell.user:replace-string text needle replacement))
             (string= (all-occurrences-model)
                      (nshell.user:replace-string text needle replacement
                                                    :all-p t))))))
  ;; Retained: literal separators, replacement strings, omit-empty filtering,
  ;; all-p replacement, from-json type-errors, to-json :unsupported,
  ;; join-strings non-string and dotted-list rejection are fixed examples; the
  ;; exact expected strings are not generated input.
  (it "splits, joins, and replaces strings with literal separators"
    (expect '("a" "b" "a") :to-equal
            (nshell.user:split-string "a.b.a" "."))
    (expect '("" "a" "" "") :to-equal
            (nshell.user:split-string ",a,," ","))
    (expect '("a") :to-equal
            (nshell.user:split-string ",a,," "," :omit-empty-p t))
    (expect "a.b" :to-equal
            (nshell.user:join-strings '("a" "b") "."))
    (expect "a$&b$&a" :to-equal
            (nshell.user:replace-string "a.b.a" "." "$&" :all-p t))
    (expect (lambda () (nshell.user:from-json (read-from-string "3")))
            :to-throw 'type-error)
    (expect (lambda () (nshell.user:join-strings '("a" 1) ","))
            :to-throw 'type-error)
    (let ((caught nil))
      (handler-case
          (nshell.user:to-json :unsupported)
        (type-error (condition)
          (setf caught condition)))
      (expect caught :to-be-truthy)
      (expect nil :to-equal
              (typep :unsupported (type-error-expected-type caught)))
      (expect t :to-equal
              (typep '("valid") (type-error-expected-type caught))))
    (let ((caught nil)
          (value (cons "a" "tail")))
      (handler-case
          (nshell.user:join-strings value ",")
        (type-error (condition)
          (setf caught condition)))
      (expect caught :to-be-truthy)
      (expect nil :to-equal
              (typep value (type-error-expected-type caught)))
      (expect t :to-equal
              (typep '("valid") (type-error-expected-type caught))))))

(describe "sexp-value-conversion-surface"
  ;; Retained: pipeline count resolution is a fixed evaluator example.
  (it "resolves pipeline count and qualified Common Lisp count"
    (dolist (case (list (list "(count (list 1 2))" 2)
                        (list "(-> (list 1 2) count)" 2)
                        (list "(cl:count 1 (list 1 2))" 1)))
      (expect (second case) :to-equal
              (nshell.application:evaluate-reader-result-in-context
               (make-test-shell-context)
               (first (nshell.domain.parsing:read-submission
                       (first case) :reader-context :sexp))))))
  ;; Retained: the exported package surface is a fixed API contract, not a
  ;; function of generated input.
  (it "O09-lowercase-conversion-api-exports"
    (cl-weave:expect-assertions 1)
    (let* ((package (find-package "NSHELL.USER"))
           (names
             (list "to-json" "from-json" "to-tsv" "from-tsv"
                   "to-lines" "from-lines" "regex-match-p" "regex-find"
                   "regex-replace" "split-string" "join-strings"
                   "replace-string"))
           (expected
             (mapcar (lambda (name) (list name :external t)) names))
           (actual
             (mapcar
              (lambda (name)
                (multiple-value-bind (symbol status)
                    (find-symbol (string-upcase name) package)
                  (list name status (and symbol (fboundp symbol) t))))
              names)))
      (expect expected :to-equal actual)))
  ;; Retained: reader-to-evaluator dispatch is a fixed integration path
  ;; through the real reader, not a value generator.
  (it "O09-lowercase-conversion-api-dispatches-through-reader"
    (cl-weave:expect-assertions 5)
    (let* ((reader-result
             (first
              (nshell.domain.parsing:read-submission
               "(to-json CL:NIL)" :reader-context :sexp)))
           (form
             (nshell.domain.parsing:reader-result-form reader-result))
           (context (make-test-shell-context))
           (nested-reader-result
             (first
              (nshell.domain.parsing:read-submission
               (concatenate 'string
                "(to-lines (from-lines (concatenate (cl:quote cl:string) \"first\" "
                "(cl:string #\\Newline) \"second\" (cl:string #\\Newline))))")
               :reader-context :sexp))))
      (expect "to-json" :to-equal (symbol-name (first form)))
      (multiple-value-bind (value status)
          (nshell.application:evaluate-reader-result-in-context
           context reader-result)
        (expect "[]" :to-equal value)
        (expect 0 :to-equal status))
      (multiple-value-bind (value status)
          (nshell.application:evaluate-reader-result-in-context
           context nested-reader-result)
        (expect (format nil "first~%second~%") :to-equal value)
        (expect 0 :to-equal status)))))
