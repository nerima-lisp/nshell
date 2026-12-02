(in-package #:nshell/test)

;; Property: generated command facts round-trip; the exclusive group is checked below.
;; Generated facts replace the fixed accessor example; the group property covers its remaining field.
(describe "completion-knowledge-base-properties"
  (it "pbt-command-facts-round-trip-through-accessors"
    (check-property (:trials 50)
        ((suffix (gen-shell-word :min-length 1 :max-length 8))
         (description (gen-prompt-text :min-length 1 :max-length 20)))
      (let* ((command (concatenate 'string "tool-" suffix))
             (subcommand (concatenate 'string "run-" suffix))
             (flag (concatenate 'string "--flag-" suffix))
             (value (concatenate 'string "value-" suffix))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command
         kb command :subcommands (list subcommand) :flags (list flag)
         :option-values (list (list flag value)) :description description)
        (and (equal (list subcommand)
                    (nshell.domain.completion:kb-command-subcommands kb command))
             (equal (list flag)
                    (nshell.domain.completion:kb-command-flags kb command))
             (equal (list (list flag value))
                    (nshell.domain.completion:kb-command-option-values kb command))
             (string= description
                      (nshell.domain.completion:kb-command-description kb command)))))))

;; Property: an exclusive group survives registration and hides its peer.
(describe "completion-exclusive-option-properties"
  (it "pbt-exclusive-options-round-trip-and-filter-completion"
    (check-property (:trials 50)
        ((number (gen-in-range 1 9999)))
      (let* ((left (format nil "--a~D" number))
             (right (format nil "--b~D" number))
             (other (format nil "--c~D" number))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command
         kb "tool" :flags (list left right other)
         :exclusive-options (list (list left right)))
        (and (equal (list (list left right))
                    (nshell.domain.completion:kb-command-exclusive-options kb "tool"))
             (equal (list other)
                    (completion-texts
                     (nshell.domain.completion:complete
                      kb (format nil "tool ~A --" left)))))))))

;; Property: registered command and flag facts drive completion at both positions.
(describe "completion-explicit-command-properties"
  (it "pbt-explicit-command-and-flag-completion"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((command (concatenate 'string "zz-fact-" suffix))
             (flag (concatenate 'string "--flag-" suffix))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb command :flags (list flag))
        (and (member command
                     (completion-texts
                      (nshell.domain.completion:complete kb command))
                     :test #'string=)
             (equal (list flag)
                    (completion-texts
                     (nshell.domain.completion:complete
                      kb (format nil "~A --flag-" command)))))))))

;; Property: values registered for one option do not complete another option.
(progn
(defun %attached-option-isolation-property (values first-value second-value)
  (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
    (nshell.domain.completion:kb-add-command kb "tool" :flags (list "--color")
      :option-values (list (cons "--color" values)))
    (and (equal (list (concatenate (quote string) "--color=" first-value)
                      (concatenate (quote string) "--color=" second-value))
                (completion-texts (nshell.domain.completion:complete kb "tool --color=a")))
         (equal (list (concatenate (quote string) "--color=" first-value))
                (completion-texts (nshell.domain.completion:complete kb (format nil "tool --color=~A" (subseq first-value 0 2)))))
         (null (nshell.domain.completion:complete kb "tool --missing=a")))))
(describe "completion-option-isolation-properties"
  ;; Regression input for the attached-option isolation property.
  (it "knowledge-base-completes-attached-option-values"
    (expect (%attached-option-isolation-property
             '("auto" "always" "never") "always" "auto") :to-be-truthy))
  (it "pbt-option-values-are-isolated-by-option-name"
    (check-property (:trials 50)
        ((suffix (gen-shell-word :min-length 1 :max-length 8)))
      (%attached-option-isolation-property
        (list (concatenate (quote string) "ab" suffix)
              (concatenate (quote string) "b" suffix)
              (concatenate (quote string) "aa" suffix))
        (concatenate (quote string) "aa" suffix)
        (concatenate (quote string) "ab" suffix))))))

;; Property: separate option values respect their prefix for long and short options.
(describe "completion-separate-option-properties"
  (it "pbt-separate-values-filter-by-option-and-prefix"
    (check-property (:trials 50)
        ((suffix (gen-shell-word :min-length 1 :max-length 8)))
      (let* ((a1 (concatenate 'string "aa" suffix))
             (a2 (concatenate 'string "ab" suffix))
             (other (concatenate 'string "b" suffix))
             (short-value (concatenate 'string "y" suffix))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command
         kb "tool" :flags '("--color" "-o")
         :option-values (list (list "--color" other a2 a1)
                              (list "-o" short-value)))
        (and (equal (list a1 a2)
                    (completion-texts
                     (nshell.domain.completion:complete kb "tool --color a")))
             (equal (list a1 a2 other)
                    (completion-texts
                     (nshell.domain.completion:complete kb "tool --color ")))
             (equal (list short-value)
                    (completion-texts
                     (nshell.domain.completion:complete kb "tool -o y")))
             (equal '("--color")
                    (completion-texts
                     (nshell.domain.completion:complete kb "tool --"))))))))

;; Property: malformed option specs are ignored while valid values remain queryable.
(describe "completion-option-spec-validation-properties"
  (it "pbt-query-ignores-malformed-option-specs"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((first-value (concatenate 'string "a" suffix))
             (second-value (concatenate 'string "b" suffix))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command
         kb "tool" :flags '("--mode")
         :option-values (list (list nil "ignored")
                              (list "--mode" first-value second-value)))
        (equal (list (list "--mode" first-value second-value))
               (nshell.domain.completion:kb-command-option-values kb "tool"))))))

(defun %test-catalog-entry (&rest source-entry)
  (first (nshell.domain.completion::%command-catalog (list source-entry))))

(describe "completion-rules-tests"
  ;; Retained: package export and constructor availability are fixed boundary contracts.
  (it "knowledge-base-constructor-is-internal-boundary"
    (assert-package-function-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :present (nshell.domain.completion::make-knowledge-base)
        :absent (nshell.domain.completion::%make-knowledge-base))
    (expect (nshell.domain.completion::knowledge-base-p
         (nshell.domain.completion:make-empty-knowledge-base)) :to-be-truthy)
    (expect (nshell.domain.completion::rule-knowledge-base-p
         (nshell.domain.completion:make-empty-knowledge-base)) :to-be-truthy))

  ;; Retained: the fixed entries check the registry ordering.
  (it "knowledge-base-command-registry-is-queried-through-public-accessors"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "zeta")
      (nshell.domain.completion:kb-add-command kb "alpha")
      (expect '("alpha" "zeta") :to-equal (nshell.domain.completion::kb-registered-commands kb))))

  ;; Retained: specific package symbols must remain internal.
  (it "command-candidate-helpers-are-internal-boundaries"
    (assert-package-symbol-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :absent (nshell.domain.completion::sorted-candidates-by-text
                 nshell.domain.completion::command-entry-candidate))
    (assert-package-function-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :present (nshell.domain.completion::%sorted-candidates-by-text
                  nshell.domain.completion::%command-entry-candidate)))

  ;; Retained: the fixed command and flag check explicit fact completion.
  (it "knowledge-base-completion-uses-explicit-command-facts"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command kb "custom" :flags '("--custom"))
      (let ((commands (nshell.domain.completion:complete kb "cu")))
        (expect 1 :to-equal (length commands))
        (expect "custom" :to-equal (nshell.domain.completion:candidate-text (first commands)))
        (assert-completion-texts-for '("--custom") kb "custom --c"))))

  ;; Retained: the short option has three values and checks that its prefix selects only yaml; the generated case registers one short-option value.
  (it "knowledge-base-completes-separate-option-values"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :flags '("--color" "-o")
       :option-values '(("--color" "auto" "always" "never")
                        ("-o" "json" "yaml" "wide")))
      (assert-completion-texts '("always" "auto")
        (nshell.domain.completion:complete kb "tool --color a"))
      (assert-completion-texts-for '("always" "auto" "never") kb "tool --color ")
      (assert-completion-texts-for '("yaml") kb "tool -o y")
      (assert-completion-texts-for '("--color") kb "tool --")))

  ;; Retained: fixed candidate metadata and ordering specify this projection boundary.
  (it "option-value-candidates-project-values-through-shared-boundary"
    (let ((candidates (nshell.domain.completion::%option-value-candidates
                       '("zsh" "bash")
                       :text-function (lambda (value)
                                        (concatenate 'string "--shell=" value)))))
      (assert-completion-texts '("--shell=bash" "--shell=zsh") candidates)
      (expect (every (lambda (candidate)
                   (and (eq :option
                            (nshell.domain.completion:candidate-kind candidate))
                        (string= "option value"
                                 (nshell.domain.completion:candidate-description
                                 candidate))))
                 candidates) :to-be-truthy)))

  ;; Retained: fixed catalog entries include a missing description.
  (it "builtin-command-candidates-project-catalog-entry-name-and-description"
    (let ((entry (%test-catalog-entry
                  :command "tool"
                  :description "tool description"))
          (empty-description-entry (%test-catalog-entry
                                    :command "empty-description")))
      (expect "tool" :to-equal (nshell.domain.completion::%catalog-command-entry-command entry))
      (expect "tool description" :to-equal (nshell.domain.completion::%catalog-command-entry-description
                    entry))
      (expect nil :to-equal (nshell.domain.completion::%catalog-command-entry-description
                    empty-description-entry))))

  ;; Retained: fixed valid and malformed specs check helper boundaries.
  (it "kb-option-value-spec-helpers-name-domain-parts"
    (let ((spec '("--mode" "fast" "safe")))
      (expect "--mode" :to-equal (nshell.domain.completion::%kb-option-value-spec-option spec))
      (expect '("fast" "safe") :to-equal (nshell.domain.completion::%kb-option-value-spec-values spec))
      (expect (nshell.domain.completion::%valid-kb-option-value-spec-p spec) :to-be-truthy)
      (expect (nshell.domain.completion::%kb-option-value-spec-for-option-p
           spec "--mode") :to-be-truthy)
      (expect (nshell.domain.completion::%kb-option-value-spec-for-option-p
                spec "--other") :to-be-falsy)
      (expect (nshell.domain.completion::%valid-kb-option-value-spec-p
                '(nil "ignored")) :to-be-falsy)
      (expect '("--mode" "safe") :to-equal (nshell.domain.completion::%make-kb-option-value-spec
                  "--mode" '("safe")))))

  ;; Retained: specific option-spec symbols must remain internal.
  (it "kb-option-value-spec-helpers-are-internal-boundaries"
    (assert-package-symbol-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :absent (nshell.domain.completion::make-kb-option-value-spec
                 nshell.domain.completion::kb-option-value-spec-option
                 nshell.domain.completion::kb-option-value-spec-values))
    (assert-package-function-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :present (nshell.domain.completion::%kb-option-value-spec-option
                  nshell.domain.completion::%kb-option-value-spec-values
                  nshell.domain.completion::%valid-kb-option-value-spec-p
                  nshell.domain.completion::%kb-option-value-spec-for-option-p)))

  ;; Retained: literal attached syntax and missing equals sign specify parser boundaries.
  (it "parse-attached-option-value-prefix-captures-option-and-value-prefix"
    (let ((prefix (nshell.domain.completion::%parse-attached-option-value-prefix
                   "--mode=fa")))
      (expect "--mode" :to-equal (nshell.domain.completion::%attached-option-value-prefix-option
                    prefix))
      (expect "fa" :to-equal (nshell.domain.completion::%attached-option-value-prefix-value-prefix
                    prefix)))
    (expect (nshell.domain.completion::%parse-attached-option-value-prefix
               "--mode") :to-be-null))

  ;; Retained: literal separate syntax includes an empty pending value.
  (it "parse-separate-option-value-prefix-captures-option-and-value-prefix"
    (let ((prefix (nshell.domain.completion::%parse-separate-option-value-prefix
                   '("--mode" "fa")
                   "fa")))
      (expect "--mode" :to-equal (nshell.domain.completion::%separate-option-value-prefix-option
                    prefix))
      (expect "fa" :to-equal (nshell.domain.completion::%separate-option-value-prefix-value-prefix
                    prefix)))
    (let ((prefix (nshell.domain.completion::%parse-separate-option-value-prefix
                   '("--mode")
                   "")))
      (expect "--mode" :to-equal (nshell.domain.completion::%separate-option-value-prefix-option
                    prefix))
      (expect "" :to-equal (nshell.domain.completion::%separate-option-value-prefix-value-prefix
                    prefix))))

  ;; Retained: specific prefix projection symbols must remain internal.
  (it "option-value-prefix-projections-are-internal-boundaries"
    (assert-package-symbol-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :absent (nshell.domain.completion::attached-option-value-prefix-option
                 nshell.domain.completion::attached-option-value-prefix-value-prefix
                 nshell.domain.completion::separate-option-value-prefix-option
                 nshell.domain.completion::separate-option-value-prefix-value-prefix
                 nshell.domain.completion::parse-attached-option-value-prefix
                 nshell.domain.completion::parse-separate-option-value-prefix))
    (assert-package-function-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :present (nshell.domain.completion::%attached-option-value-prefix-option
                  nshell.domain.completion::%attached-option-value-prefix-value-prefix
                  nshell.domain.completion::%separate-option-value-prefix-option
                  nshell.domain.completion::%separate-option-value-prefix-value-prefix
                  nshell.domain.completion::%parse-attached-option-value-prefix
                  nshell.domain.completion::%parse-separate-option-value-prefix)))

  ;; Retained: specific candidate constructors must remain internal.
  (it "knowledge-base-candidate-constructors-are-internal-boundaries"
    (assert-package-function-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :present (nshell.domain.completion::%make-attached-option-value-prefix
                  nshell.domain.completion::%make-separate-option-value-prefix)
        :absent (nshell.domain.completion::make-attached-option-value-prefix
                 nshell.domain.completion::make-separate-option-value-prefix)))

  ;; Retained: fixed word positions specify removal at the current input boundary.
  (it "argument-words-without-value-prefix-removes-in-progress-value-word"
    (expect '("--mode") :to-equal (nshell.domain.completion::%argument-words-without-value-prefix
                '("--mode" "fa")
                "fa"))
    (expect '("--mode") :to-equal (nshell.domain.completion::%argument-words-without-value-prefix
                '("--mode")
                ""))
    (expect (nshell.domain.completion::%previous-option-for-value-prefix
               '("fa")
               "fa") :to-be-null))

  ;; Retained: fixed word sequences specify current and prior word projections.
  (it "argument-word-sequence-projects-latest-and-prior-words"
    (let ((sequence
            (nshell.domain.completion::%argument-word-sequence-from-words
             '("--mode" "fast"))))
      (expect '("--mode" "fast") :to-equal (nshell.domain.completion::%argument-word-sequence-words
                  sequence))
      (expect "fast" :to-equal (nshell.domain.completion::%argument-word-sequence-latest
                    sequence))
      (expect '("--mode") :to-equal (nshell.domain.completion::%argument-word-sequence-words-before-latest
                  sequence))))

  ;; Retained: specific argument helper symbols must remain internal.
  (it "argument-candidate-helpers-are-internal-boundaries"
    (assert-package-symbol-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :absent (nshell.domain.completion::unique-kb-argument-names
                 nshell.domain.completion::latest-argument-word
                 nshell.domain.completion::argument-words-before-latest
                 nshell.domain.completion::argument-word-sequence-from-words
                 nshell.domain.completion::argument-word-sequence-latest
                 nshell.domain.completion::argument-words-without-value-prefix
                 nshell.domain.completion::previous-option-for-value-prefix
                 nshell.domain.completion::option-token-matches-p
                 nshell.domain.completion::kb-exclusive-option-blocked-p
                 nshell.domain.completion::available-kb-argument-names
                 nshell.domain.completion::argument-name-candidate
                 nshell.domain.completion::kb-argument-name-candidates))
    (assert-package-function-boundaries
        :package "NSHELL.DOMAIN.COMPLETION"
        :present (nshell.domain.completion::%unique-kb-argument-names
                  nshell.domain.completion::%argument-word-sequence-from-words
                  nshell.domain.completion::%argument-word-sequence-latest
                  nshell.domain.completion::%argument-word-sequence-words-before-latest
                  nshell.domain.completion::%argument-words-without-value-prefix
                  nshell.domain.completion::%previous-option-for-value-prefix
                  nshell.domain.completion::%option-token-matches-p
                  nshell.domain.completion::%kb-exclusive-option-blocked-p
                  nshell.domain.completion::%available-kb-argument-names
                  nshell.domain.completion::%argument-name-candidate
                  nshell.domain.completion::%kb-argument-name-candidates))))
