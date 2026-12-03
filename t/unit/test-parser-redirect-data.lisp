(in-package #:nshell/test)

;;; Generators and shared checks for the generated redirect-data properties
;;; below.  Every name is prefixed %REDIRECT-PBT-DATA- /
;;; GEN-REDIRECT-PBT-DATA- so concurrent edits in the shared NSHELL/TEST
;;; package cannot collide.

(defparameter +redirect-pbt-data-required-ops+
  '(">" ">>" "<" "1>" "1>>" "2>" "2>>" "&>" "&>>" "0<")
  "Target-consuming operators the tokenizer must read as one redirect token.")

(defun gen-redirect-pbt-data-form-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop for index below (pbt-random-below rng 4) collect index))
   :shrink (lambda (forms)
             (when (and (listp forms) (plusp (length forms)))
               (list (subseq forms 0 (1- (length forms))))))
   :name :redirect-form-list))

(defun %redirect-pbt-data-check-macro-expansion (specs fd-dup-kinds kind-facts)
  (let ((expansion
          (macroexpand-1
           (list 'nshell.domain.parsing::define-redirect-data
                 specs fd-dup-kinds kind-facts))))
    (and (eq 'progn (first expansion))
         (eql 3 (length (rest expansion)))
         (loop for form in (rest expansion)
               for target in '(nshell.domain.parsing::+redirect-specs+
                               nshell.domain.parsing::+redirect-fd-dup-specs+
                               nshell.domain.parsing::+redirect-kind-fact-specs+)
               always (and (eq 'setf (first form))
                           (eq target (second form)))))))

(defun gen-redirect-pbt-data-fd-dup-target-value ()
  (make-pbt-generator
   (lambda (rng)
     (if (zerop (pbt-random-below rng 10))
         :close
         (pbt-random-below rng 99)))
   :shrink (lambda (value)
             (cond ((eq value :close) (list 0))
                   ((and (integerp value) (plusp value)) (list 0))
                   (t nil)))
   :name :redirect-data-fd-dup-target-value))

(defun gen-redirect-pbt-data-fd-dup-operator ()
  (make-pbt-generator
   (lambda (rng) (if (zerop (pbt-random-below rng 2)) :input :output))
   :shrink (lambda (operator) (unless (eq operator :output) (list :output)))
   :name :redirect-data-fd-dup-operator))

(defun %redirect-pbt-data-check-fd-dup-target (source target operator)
  (let ((explicit (nshell.domain.parsing:make-redirect-fd-dup-target
                   source target operator))
        (default (nshell.domain.parsing:make-redirect-fd-dup-target
                  source target)))
    (and (nshell.domain.parsing:redirect-fd-dup-target-p explicit)
         (eql source (nshell.domain.parsing:redirect-fd-dup-target-source
                      explicit))
         (eql target (nshell.domain.parsing:redirect-fd-dup-target-target
                      explicit))
         (eq operator (nshell.domain.parsing:redirect-fd-dup-target-operator
                       explicit))
         (nshell.domain.parsing:redirect-fd-dup-target-p default)
         (eql source (nshell.domain.parsing:redirect-fd-dup-target-source
                      default))
         (eql target (nshell.domain.parsing:redirect-fd-dup-target-target
                      default))
         (eq :output (nshell.domain.parsing:redirect-fd-dup-target-operator
                      default)))))

(defun gen-redirect-pbt-data-redirect-clause ()
  (let ((word-producer
          (cl-weave::property-generator-produce
           (pbt-weave-generator (gen-shell-word)))))
    (make-pbt-generator
     (lambda (rng)
       (case (pbt-random-below rng 3)
         (0 (list (nth (pbt-random-below rng
                                         (length +redirect-pbt-data-required-ops+))
                       +redirect-pbt-data-required-ops+)
                  (funcall word-producer rng)))
         (1 (list "2>&1"))
         (2 (let ((source (pbt-random-below rng 10))
                  (target (pbt-random-below rng 10)))
              (if (and (= source 2) (= target 1))
                  (list "2>&1")
                  (list (format nil "~d>&~d" source target)))))))
     :name :redirect-clause)))

(defun %redirect-pbt-data-check-tokenization (command tokens)
  (with-complete-command-line
      (result ast (format nil "~a x ~{~a~^ ~}" command tokens))
    (and (null (nshell.domain.parsing:parse-errors result))
         (string= command (nshell.domain.parsing:command-node-command ast))
         (equal (cons "x" tokens)
                (nshell.domain.parsing:command-node-arg-values ast)))))

(defun gen-redirect-pbt-data-spec-entry ()
  (let ((specs nshell.domain.parsing::+redirect-specs+))
    (make-pbt-generator
     (lambda (rng)
       (nth (pbt-random-below rng (length specs)) specs))
     :shrink (lambda (entry)
               (let ((first (first specs)))
                 (unless (eq entry first) (list first))))
     :name :redirect-spec-entry)))

(defun %redirect-pbt-data-check-static-facts (text kind fd-dup-p)
  (let ((facts (nshell.domain.parsing::%redirect-facts text)))
    (and (nshell.domain.parsing::%redirect-facts-p facts)
         (eq kind (nshell.domain.parsing::%redirect-facts-kind facts))
         (string= text (nshell.domain.parsing::%redirect-facts-text facts))
         (eql fd-dup-p
              (not (null (nshell.domain.parsing::%redirect-facts-fd-dup-p
                          facts))))
         (null (nshell.domain.parsing::%redirect-facts-fd-dup-target
                facts)))))

(defun %redirect-pbt-data-check-dynamic-facts (text source target operator)
  (let ((facts (nshell.domain.parsing::%redirect-facts text)))
    (and (nshell.domain.parsing::%redirect-facts-p facts)
         (eq :fd-dup (nshell.domain.parsing::%redirect-facts-kind facts))
         (string= text (nshell.domain.parsing::%redirect-facts-text facts))
         (not (null (nshell.domain.parsing::%redirect-facts-fd-dup-p facts)))
         (let ((target-object
                 (nshell.domain.parsing::%redirect-facts-fd-dup-target facts)))
           (and (nshell.domain.parsing:redirect-fd-dup-target-p target-object)
                (eql source
                     (nshell.domain.parsing:redirect-fd-dup-target-source
                      target-object))
                (eql target
                     (nshell.domain.parsing:redirect-fd-dup-target-target
                      target-object))
                (eq operator
                    (nshell.domain.parsing:redirect-fd-dup-target-operator
                     target-object)))))))

(defun gen-redirect-pbt-data-fd-dup-part ()
  (gen-string :min-length 0 :max-length 3
              :characters "0123456789ab-"))

(defun gen-redirect-pbt-data-fd-dup-separator ()
  (make-pbt-generator
   (lambda (rng) (if (zerop (pbt-random-below rng 2)) ">&" "<&"))
   :name :redirect-fd-dup-separator))

(defun %redirect-pbt-data-check-dynamic-parse
    (text expected-p expected-source expected-target-value expected-operator)
  (let ((target-object
          (nshell.domain.parsing::%redirect-dynamic-fd-dup-target text)))
    (if expected-p
        (and (nshell.domain.parsing:redirect-fd-dup-target-p target-object)
             (eql expected-source
                  (nshell.domain.parsing:redirect-fd-dup-target-source
                   target-object))
             (eql expected-target-value
                  (nshell.domain.parsing:redirect-fd-dup-target-target
                   target-object))
             (eq expected-operator
                 (nshell.domain.parsing:redirect-fd-dup-target-operator
                  target-object)))
        (null target-object))))

(defun %redirect-pbt-data-check-spec-entry (entry)
  (let ((text (nshell.domain.parsing::%redirect-spec-entry-text entry)))
    (and (nshell.domain.parsing::%redirect-spec-entry-p entry)
         (not (listp entry))
         (eq entry (nshell.domain.parsing::%redirect-spec-entry text))
         (eql 1 (count text nshell.domain.parsing::+redirect-specs+
                       :key #'nshell.domain.parsing::%redirect-spec-entry-text
                       :test #'string=)))))

(defun gen-redirect-pbt-data-raw-cons-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop for index below (pbt-random-below rng 6)
           collect (when (plusp (pbt-random-below rng 4))
                     (cons (nth (pbt-random-below rng 11)
                                '(:< :<< :<<- :<<< :> :>> :2> :2>>
                                  :2>&1 :&> :&>>))
                           (when (plusp (pbt-random-below rng 4))
                             (format nil "t~d" index))))))
   :shrink (lambda (redirects)
             (when (and (listp redirects) (plusp (length redirects)))
               (list (subseq redirects 0 (1- (length redirects))))))
   :name :redirect-data-raw-cons-list))

(defun %redirect-pbt-data-check-entry-projection (redirects)
  (let ((entries (nshell.domain.parsing::%redirect-entries-from-raw redirects))
        (raw (remove nil redirects)))
    (and (every #'nshell.domain.parsing::%redirect-entry-p entries)
         (eql (length raw) (length entries))
         (equal (mapcar #'car raw)
                (mapcar #'nshell.domain.parsing::%redirect-entry-kind entries))
         (equal (mapcar #'cdr raw)
                (mapcar #'nshell.domain.parsing::%redirect-entry-target entries))
         (null (nshell.domain.parsing::%redirect-entry-from-raw nil)))))

(defun gen-redirect-pbt-data-policy-text ()
  (let ((specs nshell.domain.parsing::+redirect-specs+))
    (make-pbt-generator
     (lambda (rng)
       (if (zerop (pbt-random-below rng 2))
           (let ((entry (nth (pbt-random-below rng (length specs)) specs)))
             (list :text (nshell.domain.parsing::%redirect-spec-entry-text entry)
                   :kind (nshell.domain.parsing::%redirect-spec-entry-kind entry)))
           (let ((text (format nil "~d>&~d"
                               (pbt-random-below rng 10)
                               (pbt-random-below rng 10))))
             (list :text text
                   :kind (if (string= text "2>&1") :2>&1 :fd-dup)))))
     :name :redirect-policy-text)))

(defun %redirect-pbt-data-check-policy (text expected-kind required-p)
  (let ((policy (nshell.domain.parsing::%redirect-target-policy text)))
    (if (null expected-kind)
        (and (null policy)
             (null (nshell.domain.parsing::%redirect-target-required-p text))
             (null (nshell.domain.parsing::%redirect-targetless-p text)))
        (and (nshell.domain.parsing::%redirect-target-policy-p policy)
             (eq expected-kind
                 (nshell.domain.parsing::%redirect-target-policy-kind policy))
             (eql required-p
                  (not (null
                        (nshell.domain.parsing::%redirect-target-policy-target-required-p
                         policy))))
             (eql required-p
                  (not (null
                        (nshell.domain.parsing::%redirect-target-required-p
                         text))))
             (eql (not required-p)
                  (not (null
                        (nshell.domain.parsing::%redirect-targetless-p
                         text))))))))


(describe "parser-redirect-data-tests"
  ;; Retained: the macro expansion is three SETFs; run-mutations reads defun forms only.
  (it "define-redirect-data-expands-to-data-only-assignments"
    "The redirect catalog macro keeps declarative data separate from lookup logic."
    (let ((expansion
            (macroexpand-1
             '(nshell.domain.parsing::define-redirect-data
                ((:entry "2>&1"))
                (:2>&1)
                ((:kind :2>&1 :input-p nil :output-p t
                        :stderr-p t :append-p nil))))))
      (expect 'progn :to-be (first expansion))
      (expect 3 :to-equal (length (rest expansion)))
      (expect 'setf :to-be (first (second expansion)))
      (expect 'setf :to-be (first (third expansion)))
      (expect 'setf :to-be (first (fourth expansion)))))

  ;; Retained: the constructor and accessors are generated by
  ;; DEFINE-VALUE-STRUCT, so there is no source defun to mutate.
  (it "redirect-fd-dup-target-round-trips-domain-fields"
    "The public redirect value object preserves its explicit fields and default operator."
    (let ((explicit
            (nshell.domain.parsing:make-redirect-fd-dup-target 2 1 :input))
          (default
            (nshell.domain.parsing:make-redirect-fd-dup-target 2 :close)))
      (expect (nshell.domain.parsing:redirect-fd-dup-target-p explicit)
              :to-be-truthy)
      (expect 2 :to-be
              (nshell.domain.parsing:redirect-fd-dup-target-source explicit))
      (expect 1 :to-be
              (nshell.domain.parsing:redirect-fd-dup-target-target explicit))
      (expect :input :to-be
              (nshell.domain.parsing:redirect-fd-dup-target-operator explicit))
      (expect (nshell.domain.parsing:redirect-fd-dup-target-p default)
              :to-be-truthy)
      (expect :close :to-be
              (nshell.domain.parsing:redirect-fd-dup-target-target default))
      (expect :output :to-be
              (nshell.domain.parsing:redirect-fd-dup-target-operator default))))

    ;; Retained: exact fd-prefix and 2>&1 tokenization rows; the parser data
  ;; functions have no isolated defun-level mutation comparison.
(it "parse-fd-redirects-tokenize-and-need-no-spurious-target"
    "fd-prefixed and combined redirects parse cleanly; 2>&1 needs no file target."
    (expect (%redirect-pbt-data-check-tokenization "cat" '("2>" "err.txt"))
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-tokenization "cat" '("2>&1"))
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-tokenization "cat" '("0<&1"))
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-tokenization "cat" '("0<&-"))
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-tokenization "make" '("&>" "build.log"))
            :to-be-truthy)
    ;; Property: pbt-parser-keeps-redirect-tokens-in-args generates clauses and
    ;; uses this same tokenization check.
    )

  ;; Retained: the invalid-shape rejections are exact parse contracts and
  ;; every mutant of the dynamic parser is :errored, so deletion has no evidence.
  (it "dynamic-fd-dup-parser-rejects-incomplete-or-nonnumeric-targets"
    "Dynamic descriptor duplication accepts digits and close markers only."
    (expect (nshell.domain.parsing::%redirect-dynamic-fd-dup-target nil)
            :to-be-null)
    (expect (nshell.domain.parsing::%redirect-dynamic-fd-dup-target "2>&")
            :to-be-null)
    (expect (nshell.domain.parsing::%redirect-dynamic-fd-dup-target "x>&1")
            :to-be-null)
    (expect (nshell.domain.parsing::%redirect-dynamic-fd-dup-target "2>&x")
            :to-be-null)
    (let ((target (nshell.domain.parsing::%redirect-dynamic-fd-dup-target "2>&-")))
      (expect :close :to-be
              (nshell.domain.parsing:redirect-fd-dup-target-target target))))

  ;; Retained: table row identity and the not-a-redirect boundary; 0-mutant
  ;; projection functions.
  (it "redirect-spec-entry-projects-table-shape"
    "Redirect spec entries isolate raw table shape from parser data queries."
    (let ((entry (nshell.domain.parsing::%redirect-spec-entry "2>&1")))
      (expect (every #'nshell.domain.parsing::%redirect-spec-entry-p
                 nshell.domain.parsing::+redirect-specs+) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-spec-entry-p entry) :to-be-truthy)
      (expect "2>&1" :to-equal (nshell.domain.parsing::%redirect-spec-entry-text entry))
      (expect :2>&1 :to-be (nshell.domain.parsing::%redirect-spec-entry-kind entry))
      (expect (nshell.domain.parsing::%redirect-spec-entry nil) :to-be-null)
      (expect (nshell.domain.parsing::%redirect-spec-entry
                 "not-a-redirect") :to-be-null)))

  ;; Retained: raw cons cell to value object round trip; 0-mutant functions.
  (it "redirect-entry-projects-runtime-redirect-shape"
    "Runtime redirect entries isolate cons shape from redirect classification."
    (let ((entry (nshell.domain.parsing::%redirect-entry-from-raw
                  '(:>> . "out.txt"))))
      (expect (nshell.domain.parsing::%redirect-entry-p entry) :to-be-truthy)
      (expect :>> :to-be (nshell.domain.parsing::%redirect-entry-kind entry))
      (expect "out.txt" :to-equal (nshell.domain.parsing::%redirect-entry-target entry))
      (expect (nshell.domain.parsing::%redirect-entry-from-raw nil) :to-be-null)))

  ;; Retained: the collection boundary keeps order and skips NIL holes;
  ;; 0-mutant functions.
  (it "redirect-entries-project-runtime-redirect-list"
    "Runtime redirect entry normalization is a collection boundary."
    (let ((entries (nshell.domain.parsing::%redirect-entries-from-raw
                    '((:> . "out.txt")
                      nil
                      (:2>&1)))))
      (expect (every #'nshell.domain.parsing::%redirect-entry-p entries) :to-be-truthy)
      (expect '(:> :2>&1) :to-equal (mapcar #'nshell.domain.parsing::%redirect-entry-kind
                         entries))
      (expect '("out.txt" nil) :to-equal (mapcar #'nshell.domain.parsing::%redirect-entry-target
                         entries))))

    ;; Retained: the literal target-policy rows; %REDIRECT-TARGET-POLICY is a
  ;; table projection with no mutable operator (0 mutants).
(it "redirect-target-policy-projects-target-requirement"
    "Redirect target policy owns which redirect specs consume a target."
    (expect (%redirect-pbt-data-check-policy "2>&1" :2>&1 nil) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy ">" :> t) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy "2>" :2> t) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy "&>" :&> t) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy "&>>" :&>> t) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy nil nil nil) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy "not-a-redirect" nil nil)
            :to-be-truthy)
    (expect (fboundp
              'nshell.domain.parsing::%redirect-target-policy-from-kind)
            :to-be-falsy)
    ;; Property: pbt-target-policy-matches-redirect-facts generates catalog and
    ;; dynamic texts through the same policy check.
    )

  (it "pbt-define-redirect-data-emits-three-setfs"
    "Generated data arguments still expand to three SETF assignments."
    (check-property (:trials 100)
        ((specs (gen-redirect-pbt-data-form-list))
         (fd-dup-kinds (gen-redirect-pbt-data-form-list))
         (kind-facts (gen-redirect-pbt-data-form-list)))
      (%redirect-pbt-data-check-macro-expansion specs fd-dup-kinds kind-facts))
    (expect (%redirect-pbt-data-check-macro-expansion
             '((:entry "2>&1")) '(:2>&1)
             '((:kind :2>&1 :input-p nil :output-p t :stderr-p t :append-p nil)))
            :to-be-truthy)
    ;; Property: generated form lists never change the three-SETF shape.
    )

  (it "pbt-fd-dup-target-round-trips-generated-fields"
    "Generated source, target and operator values round-trip through the constructor."
    (check-property (:trials 100)
        ((source (gen-in-range 0 99))
         (target (gen-redirect-pbt-data-fd-dup-target-value))
         (operator (gen-redirect-pbt-data-fd-dup-operator)))
      (%redirect-pbt-data-check-fd-dup-target source target operator))
    (expect (%redirect-pbt-data-check-fd-dup-target 2 1 :input) :to-be-truthy)
    (expect (%redirect-pbt-data-check-fd-dup-target 2 :close :output)
            :to-be-truthy)
    ;; Property: generated fields include :CLOSE and both operator directions.
    )

  (it "pbt-parser-keeps-redirect-tokens-in-args"
    "A redirect token and its target stay separate command arguments, in order."
    (check-property (:trials 50)
        ((tokens (gen-redirect-pbt-data-redirect-clause)))
      (%redirect-pbt-data-check-tokenization "echo" tokens))
    (expect (%redirect-pbt-data-check-tokenization "cat" '("2>" "err.txt"))
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-tokenization "cat" '("2>&1"))
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-tokenization "cat" '("0<&1"))
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-tokenization "cat" '("0<&-"))
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-tokenization "make" '("&>" "build.log"))
            :to-be-truthy)
    ;; Property: generated clauses cover file, targetless and dynamic fd-dup forms.
    )

  (it "pbt-redirect-facts-prefers-static-specs"
    "Every catalog text reports its static kind, and dynamic fd forms report :FD-DUP."
    (check-property (:trials 100)
        ((entry (gen-redirect-pbt-data-spec-entry)))
      (let ((text (nshell.domain.parsing::%redirect-spec-entry-text entry))
            (kind (nshell.domain.parsing::%redirect-spec-entry-kind entry)))
        (%redirect-pbt-data-check-static-facts
         text kind (eq kind :2>&1))))
    (expect (%redirect-pbt-data-check-static-facts "2>&1" :2>&1 t)
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-dynamic-facts "1>&2" 1 2 :output)
            :to-be-truthy)
    (expect (nshell.domain.parsing::%redirect-facts nil) :to-be-null)
    (expect (nshell.domain.parsing::%redirect-facts "not-a-redirect")
            :to-be-null)
    ;; Property: generated catalog rows cover the static branch and "2>&1"
    ;; proves the static table wins over the dynamic parser.
    )

  (it "pbt-dynamic-fd-dup-parse-requires-digits"
    "Dynamic descriptor duplication accepts non-empty digit source and target only."
    (check-property (:trials 100)
        ((source (gen-redirect-pbt-data-fd-dup-part))
         (target (gen-redirect-pbt-data-fd-dup-part))
         (separator (gen-redirect-pbt-data-fd-dup-separator)))
      (let* ((text (concatenate 'string source separator target))
             (valid (and (plusp (length source))
                         (every #'digit-char-p source)
                         (plusp (length target))
                         (or (string= target "-")
                             (every #'digit-char-p target)))))
        (%redirect-pbt-data-check-dynamic-parse
         text valid
         (and valid (parse-integer source))
         (and valid (if (string= target "-")
                        :close
                        (parse-integer target)))
         (and valid (if (string= separator ">&") :output :input)))))
    (expect (%redirect-pbt-data-check-dynamic-parse nil nil nil nil nil)
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-dynamic-parse "2>&" nil nil nil nil)
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-dynamic-parse "x>&1" nil nil nil nil)
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-dynamic-parse "2>&x" nil nil nil nil)
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-dynamic-parse "2>&-" t 2 :close :output)
            :to-be-truthy)
    ;; Property: generated mixed character strings cover the rejection boundary.
    )

  (it "pbt-redirect-spec-table-round-trips"
    "Every catalog entry is a value object whose text looks itself up."
    (check-property (:trials 100)
        ((entry (gen-redirect-pbt-data-spec-entry)))
      (%redirect-pbt-data-check-spec-entry entry))
    (expect (%redirect-pbt-data-check-spec-entry
             (nshell.domain.parsing::%redirect-spec-entry "2>&1"))
            :to-be-truthy)
    (expect (nshell.domain.parsing::%redirect-spec-entry nil) :to-be-null)
    (expect (nshell.domain.parsing::%redirect-spec-entry "not-a-redirect")
            :to-be-null)
    ;; Property: generated rows cover the whole +REDIRECT-SPECS+ table.
    )

  (it "pbt-redirect-entry-projection-round-trips-raw-cons"
    "Raw redirect cells project to entries in order, skipping NIL holes."
    (check-property (:trials 100)
        ((redirects (gen-redirect-pbt-data-raw-cons-list)))
      (%redirect-pbt-data-check-entry-projection redirects))
    (expect (%redirect-pbt-data-check-entry-projection
             '((:> . "out.txt") nil (:2>&1) (:>> . "append.txt")))
            :to-be-truthy)
    (expect (nshell.domain.parsing::%redirect-entry-from-raw nil) :to-be-null)
    ;; Property: generated lists mix NIL holes, one-element lists and cons cells.
    )

  (it "pbt-target-policy-matches-redirect-facts"
    "Target policy kind and target requirement follow the redirect facts kind."
    (check-property (:trials 100)
        ((entry (gen-redirect-pbt-data-policy-text)))
      (let ((kind (getf entry :kind)))
        (%redirect-pbt-data-check-policy
         (getf entry :text)
         kind
         (not (member kind '(:2>&1 :fd-dup) :test #'eq)))))
    (expect (%redirect-pbt-data-check-policy "2>&1" :2>&1 nil) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy ">" :> t) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy "1>&2" :fd-dup nil)
            :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy nil nil nil) :to-be-truthy)
    (expect (%redirect-pbt-data-check-policy "not-a-redirect" nil nil)
            :to-be-truthy)
    ;; Property: generated catalog and dynamic texts cover both target policies.
    )

  ;; Retained: the 0-mutant query functions' fixed boundary table is the
  ;; contract; the earlier deletion had old-only-killed=0, so the comparison
  ;; was not evidence.
  (it "parser-data-query-functions-handle-boundary-values"
    "Parser data lookups should reject absent domain values without type errors."
    (let ((redirect-facts (nshell.domain.parsing::%redirect-facts "2>&1"))
          (pipe-facts (nshell.domain.parsing::%separator-facts :pipe)))
      (expect (nshell.domain.parsing::%redirect-facts nil) :to-be-null)
      (expect (nshell.domain.parsing::%redirect-target-policy nil) :to-be-null)
      (expect (nshell.domain.parsing::%redirect-facts-p redirect-facts) :to-be-truthy)
      (expect "2>&1" :to-equal (nshell.domain.parsing::%redirect-facts-text
                    redirect-facts))
      (expect :2>&1 :to-be (nshell.domain.parsing::%redirect-facts-kind
               redirect-facts))
      (expect (nshell.domain.parsing::%redirect-facts-fd-dup-p redirect-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-facts "not-a-redirect") :to-be-null)
      (expect (nshell.domain.parsing::%separator-from-token-type :unknown) :to-be-null)
      (expect (nshell.domain.parsing::%separator-facts-p pipe-facts) :to-be-truthy)
      (expect :pipe :to-be (nshell.domain.parsing::%separator-facts-token-type pipe-facts))
      (expect "|" :to-equal (nshell.domain.parsing::%separator-facts-text pipe-facts))
      (expect (nshell.domain.parsing::%separator-facts-continues-p pipe-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%continuation-separator-p nil) :to-be-falsy)
      (expect (nshell.domain.parsing::%separator-facts nil) :to-be-null)
      (expect (nshell.domain.parsing::%separator-text nil) :to-be-null)))
)
