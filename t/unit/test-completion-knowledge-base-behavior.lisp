(in-package #:nshell/test)

;; Property: adding duplicate option values leaves both completion syntaxes unchanged.
(progn
(defun %option-value-deduplication-property (option-values prefix attached separate)
  (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
    (nshell.domain.completion:kb-add-command
     kb "tool" :flags '("--mode") :option-values option-values)
    (and (equal separate
                (completion-texts
                 (nshell.domain.completion:complete
                  kb (format nil "tool --mode ~A" prefix))))
         (equal attached
                (completion-texts
                 (nshell.domain.completion:complete
                  kb (format nil "tool --mode=~A" prefix)))))))
(describe "completion-option-value-properties"
  ;; Regression input for the option-value deduplication property.
  (it "knowledge-base-option-value-completion-dedupes-duplicates"
    (expect (%option-value-deduplication-property
             '(("--mode" "auto" "auto" "always" "always" "never"))
             "a"
             '("--mode=always" "--mode=auto")
             '("always" "auto"))
            :to-be-truthy))
  (it "pbt-option-values-deduplicate-for-attached-and-separate-input"
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 1 :max-length 8))
         (right (gen-shell-word :min-length 1 :max-length 8)))
      (let ((a (concatenate 'string "a" left))
            (b (concatenate 'string "b" right)))
        (%option-value-deduplication-property
         (list (list "--mode" b a a b))
         ""
         (list (concatenate 'string "--mode=" a)
               (concatenate 'string "--mode=" b))
         (list a b)))))))

;; Property: repeated option additions preserve all distinct values.
(describe "completion-incremental-option-properties"
  (it "pbt-option-values-merge-across-additions"
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 1 :max-length 8))
         (right (gen-shell-word :min-length 1 :max-length 8)))
      (let* ((a (concatenate 'string "a" left))
             (b (concatenate 'string "b" right))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-option kb "tool" "--mode"
                                                :values (list a a))
        (nshell.domain.completion:kb-add-option kb "tool" "--mode"
                                                :values (list b b))
        (and (equal (list a b)
                    (completion-texts
                     (nshell.domain.completion:complete kb "tool --mode ")))
             (equal (list (concatenate 'string "--mode=" a)
                          (concatenate 'string "--mode=" b))
                    (completion-texts
                     (nshell.domain.completion:complete kb "tool --mode="))))))))

;; Property: splitting values across repeated option specs preserves the result.
(describe "completion-option-spec-properties"
  ;; Regression input for the option-value deduplication property.
  (it "knowledge-base-option-value-completion-merges-duplicate-option-specs"
    (expect (%option-value-deduplication-property
             '(("--mode" "auto")
               ("--mode" "always" "auto")
               ("--other" "ignored"))
             "a"
             '("--mode=always" "--mode=auto")
             '("always" "auto"))
            :to-be-truthy))
  (it "pbt-repeated-option-specs-merge-values"
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 1 :max-length 8))
         (right (gen-shell-word :min-length 1 :max-length 8)))
      (let ((a (concatenate 'string "a" left))
            (b (concatenate 'string "b" right)))
        (%option-value-deduplication-property
         (list (list "--mode" b) (list "--mode" a b))
         ""
         (list (concatenate 'string "--mode=" a)
               (concatenate 'string "--mode=" b))
         (list a b))))))

;; Property: both option-value syntaxes select only values matching the prefix.
(describe "completion-option-prefix-properties"
  (it "pbt-option-value-prefixes-filter-after-registration-and-merge"
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 1 :max-length 8))
         (right (gen-shell-word :min-length 1 :max-length 8)))
      (let* ((a (concatenate 'string "f" left))
             (b (concatenate 'string "s" right))
             (direct (nshell.domain.completion:make-empty-knowledge-base))
             (split (nshell.domain.completion:make-empty-knowledge-base))
             (incremental (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command
         direct "tool" :flags '("--mode")
         :option-values (list (list "--mode" b a a)))
        (nshell.domain.completion:kb-add-command
         split "tool" :flags '("--mode")
         :option-values (list (list "--mode" b) (list "--mode" a b)))
        (nshell.domain.completion:kb-add-option incremental "tool" "--mode"
                                                :values (list a))
        (nshell.domain.completion:kb-add-option incremental "tool" "--mode"
                                                :values (list b))
        (every (lambda (kb)
                 (every (lambda (pair)
                          (let ((prefix (first pair))
                                (value (second pair)))
                            (and (equal (list value)
                                        (completion-texts
                                         (nshell.domain.completion:complete
                                          kb (format nil "tool --mode ~A" prefix))))
                                 (equal (list (concatenate (quote string) "--mode=" value))
                                        (completion-texts
                                         (nshell.domain.completion:complete
                                          kb (format nil "tool --mode=~A" prefix)))))))
                        (list (list "f" a) (list "s" b))))
               (list direct split incremental))))))

;; Property: a prefix returns every matching value once, even across option specs.
(describe "completion-multiple-option-prefix-properties"
  (it "pbt-prefix-selects-all-distinct-option-values"
    (check-property (:trials 50)
        ((left (gen-shell-word :min-length 1 :max-length 8))
         (right (gen-shell-word :min-length 1 :max-length 8)))
      (let* ((a1 (concatenate (quote string) "aa" left))
             (a2 (concatenate (quote string) "ab" right))
             (s1 (concatenate (quote string) "sa" left))
             (s2 (concatenate (quote string) "sb" right))
             (direct (nshell.domain.completion:make-empty-knowledge-base))
             (split (nshell.domain.completion:make-empty-knowledge-base))
             (incremental (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command
         direct "tool" :flags (quote ("--mode"))
         :option-values (list (list "--mode" a1 a1 a2 a2 s1 s2)))
        (nshell.domain.completion:kb-add-command
         split "tool" :flags (quote ("--mode"))
         :option-values (list (list "--mode" s2 a2 a1)
                              (list "--other" "ignored")
                              (list "--mode" s1 a2 s2)))
        (nshell.domain.completion:kb-add-option incremental "tool" "--mode"
                                                :values (list a1 s1))
        (nshell.domain.completion:kb-add-option incremental "tool" "--mode"
                                                :values (list a2 s2))
        (every (lambda (kb)
                 (every (lambda (case)
                          (let ((prefix (first case)) (values (rest case)))
                            (and (equal values
                                        (completion-texts
                                         (nshell.domain.completion:complete
                                          kb (format nil "tool --mode ~A" prefix))))
                                 (equal (mapcar (lambda (value)
                                                  (concatenate (quote string) "--mode=" value))
                                                values)
                                        (completion-texts
                                         (nshell.domain.completion:complete
                                          kb (format nil "tool --mode=~A" prefix)))))))
                        (list (list "a" a1 a2) (list "s" s1 s2))))
               (list direct split incremental))))))

;; Property: repeated command registrations merge distinct facts without losing metadata.
(describe "completion-command-merge-properties"
  (it "pbt-command-registrations-merge-facts"
    (check-property (:trials 50)
        ((number (gen-in-range 1 9999)))
      (let* ((first-subcommand (format nil "a~D" number))
             (second-subcommand (format nil "b~D" number))
             (first-flag (format nil "--a~D" number))
             (second-flag (format nil "--b~D" number))
             (first-value (format nil "a~D" number))
             (second-value (format nil "b~D" number))
             (first-group (list "--one" "--two"))
             (second-group (list "--three" "--four"))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command
         kb "tool" :subcommands (list first-subcommand) :flags (list first-flag)
         :option-values (list (list first-flag first-value))
         :exclusive-options (list first-group) :description "source")
        (nshell.domain.completion:kb-add-command
         kb "tool" :subcommands (list second-subcommand first-subcommand)
         :flags (list second-flag first-flag)
         :option-values (list (list first-flag second-value first-value)
                              (list second-flag "json"))
         :exclusive-options (list first-group second-group))
        (and (equal (list first-subcommand second-subcommand)
                    (nshell.domain.completion:kb-command-subcommands kb "tool"))
             (equal (list first-flag second-flag)
                    (nshell.domain.completion:kb-command-flags kb "tool"))
             (equal (list (list first-flag first-value second-value)
                          (list second-flag "json"))
                    (nshell.domain.completion:kb-command-option-values kb "tool"))
             (equal (list first-group second-group)
                    (nshell.domain.completion:kb-command-exclusive-options kb "tool"))
             (equal "source"
                    (nshell.domain.completion:kb-command-description kb "tool")))))))

;; Property: completing a child command uses the longest registered command.
(progn
(defun %hierarchical-command-property (root child sibling nested root-flags
                                       nested-subcommands nested-flags
                                       nested-flag-query nested-flag-expected)
  (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
    (nshell.domain.completion:kb-add-command
     kb root :subcommands (list child sibling) :flags root-flags)
    (nshell.domain.completion:kb-add-command
     kb nested :subcommands nested-subcommands :flags nested-flags)
    (and (equal (list root)
                (completion-texts (nshell.domain.completion:complete kb root)))
         (equal (list child sibling)
                (completion-texts
                 (nshell.domain.completion:complete
                  kb (format nil "~A ~A" root (subseq child 0 1)))))
         (equal (sort (copy-list (append nested-subcommands nested-flags)) #'string<)
                (completion-texts
                 (nshell.domain.completion:complete kb (format nil "~A " nested))))
         (equal nested-flag-expected
                (completion-texts
                 (nshell.domain.completion:complete
                  kb (format nil "~A ~A" nested nested-flag-query)))))))
(describe "completion-hierarchical-command-properties"
  ;; Regression input for the longest-command property.
  (it "knowledge-base-completion-resolves-longest-hierarchical-command"
    (expect (%hierarchical-command-property
             "git" "status" "switch" "git status"
             '("--global") '("show") '("--branch" "--porcelain")
             "--p" '("--porcelain"))
            :to-be-truthy))
  (it "pbt-hierarchical-completion-uses-child-facts"
    (check-property (:trials 50)
        ((number (gen-in-range 1 9999)))
      (let* ((root (format nil "zzroot~D" number))
             (child (format nil "aa~D" number))
             (sibling (format nil "ab~D" number))
             (nested (format nil "~A ~A" root child)))
        (%hierarchical-command-property
         root child sibling nested
         '("--parent") '("run") '("--child" "--delta")
         "--c" '("--child")))))))

;; Property: updating command and flag descriptions replaces their visible metadata.
;; Generated updates replace the fixed description-update example.
(describe "completion-description-update-properties"
  (it "pbt-command-and-option-descriptions-update"
    (check-property (:trials 50)
        ((suffix (gen-prompt-text :min-length 1 :max-length 12)))
      (let* ((first-description (concatenate 'string "first-" suffix))
             (next-description (concatenate 'string "next-" suffix))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command
         kb "tool" :flags '("--verbose") :description first-description
         :option-descriptions (list (list "--verbose" first-description)))
        (nshell.domain.completion:kb-add-command
         kb "tool" :flags '("--verbose") :description next-description
         :option-descriptions (list (list "--verbose" next-description)))
        (let ((command (completion-candidate-by-text
                        "tool" (nshell.domain.completion:complete kb "tool")))
              (option (completion-candidate-by-text
                       "--verbose" (nshell.domain.completion:complete kb "tool --v"))))
          (and command option
               (string= next-description
                        (nshell.domain.completion:kb-command-description kb "tool"))
               (string= next-description
                        (nshell.domain.completion:candidate-description command))
               (string= next-description
                        (nshell.domain.completion:candidate-description option))))))))

;; Property: repeated members and singleton exclusive groups do not add policies.
;; Generated groups replace the fixed exclusive-group merge example.
(describe "completion-exclusive-group-normalization-properties"
  (it "pbt-exclusive-groups-deduplicate-and-drop-singletons"
    (check-property (:trials 50)
        ((number (gen-in-range 1 9999)))
      (let* ((a (format nil "--a~D" number))
             (b (format nil "--b~D" number))
             (c (format nil "--c~D" number))
             (d (format nil "--d~D" number))
             (singleton (format nil "--single~D" number))
             (empty (nshell.domain.completion:make-empty-knowledge-base))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command empty "tool" :exclusive-options nil)
        (nshell.domain.completion:kb-add-command
         kb "tool" :exclusive-options (list (list a b a) (list singleton)))
        (nshell.domain.completion:kb-add-command
         kb "tool" :exclusive-options (list (list a b) (list c d c)))
        (and (null (nshell.domain.completion:kb-command-exclusive-options empty "tool"))
             (equal (list (list a b) (list c d))
                    (nshell.domain.completion:kb-command-exclusive-options kb "tool")))))))

;; Property: adding an option to an empty knowledge base registers its command and flag.
;; Generated values replace fixed option registration and incremental-add examples.
(describe "completion-option-registration-properties"
  (it "pbt-adding-option-registers-command-and-flag"
    (check-property (:trials 50)
        ((suffix (gen-shell-word :min-length 1 :max-length 8)))
      (let* ((value (concatenate (quote string) "v" suffix))
             (empty (nshell.domain.completion:make-empty-knowledge-base))
             (existing (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command existing "tool")
        (every (lambda (kb)
                 (nshell.domain.completion:kb-add-option kb "tool" "--mode" :values (list value))
                 (and (nshell.domain.completion:kb-command-present-p kb "tool")
                      (equal (quote ("--mode"))
                             (completion-texts
                              (nshell.domain.completion:complete kb "tool --")))
                      (equal (list (concatenate (quote string) "--mode=" value))
                             (completion-texts
                              (nshell.domain.completion:complete kb "tool --mode=v")))))
               (list empty existing))))))

;; Property: prefix completion preserves the registered command description.
;; Generated commands replace the fixed prefix-description example.
(describe "completion-command-description-properties"
  (it "pbt-command-prefix-candidate-preserves-description"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8))
         (description (gen-prompt-text :min-length 1 :max-length 20)))
      (let* ((command (concatenate 'string "zz-desc-" suffix))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb command :description description)
        (let ((candidate (completion-candidate-by-text
                          command (nshell.domain.completion:complete kb "zz-desc-"))))
          (and candidate
               (string= description
                        (nshell.domain.completion:candidate-description candidate))))))))

;; Property: an exact command ranks before its longer prefix match, even when the
;; longer match carries a description.
(describe "completion-exact-command-properties"
  (it "pbt-exact-command-precedes-prefix-extension"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8))
         (description (gen-prompt-text :min-length 1 :max-length 20)))
      (let* ((command (concatenate 'string "zzrank" suffix))
             (extension (concatenate 'string command "k"))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb command)
        (nshell.domain.completion:kb-add-command kb extension
                                                :description description)
        (equal (list command extension)
               (completion-texts
                (nshell.domain.completion:complete kb command)))))))

;; Property: case-sensitive prefix matches exclude weaker matches.
(describe "completion-prefix-stage-properties"
  (it "pbt-prefix-stage-excludes-case-folded-and-subsequence-matches"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 6)))
      (let* ((prefix (concatenate 'string "zzq" suffix))
             (matching (concatenate 'string prefix "-tool"))
             (folded (concatenate 'string (string-upcase prefix) "-tool"))
             (subsequence (format nil "~{~A~^-~}-tool" (coerce prefix 'list)))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb matching)
        (nshell.domain.completion:kb-add-command kb folded)
        (nshell.domain.completion:kb-add-command kb subsequence)
        (equal (list matching)
               (completion-texts (nshell.domain.completion:complete kb prefix)))))))

;; Property: a KB description survives deduplication against an executable PATH entry.
(progn
(defun %path-duplicate-metadata-property (command description prefix)
  (let* ((path (pathname (format nil "/mock/~A" command)))
         (kb (nshell.domain.completion:make-empty-knowledge-base)))
    (nshell.domain.completion:kb-add-command kb command :description description)
    (with-test-path-filesystem
        ((lambda (directory) (declare (ignore directory)) (list path))
         (constantly t))
      (let* ((candidates
               (nshell.domain.completion:complete
                kb prefix :path "/mock"
                :filesystem *completion-test-filesystem*))
             (path-candidates
               (nshell.domain.completion::%command-candidates-from-path
                "/mock" prefix *completion-test-filesystem*))
             (kb-candidates
               (nshell.domain.completion::knowledge-base-command-candidates
                kb prefix))
             ;; The production merge feeds KB candidates first, so a
             ;; keep-incumbent merge still keeps the description.  Merge the
             ;; PATH candidates first as well to exercise the replacing path.
             (path-first (nshell.domain.completion::%merge-candidates
                          path-candidates kb-candidates)))
        (and (= 1 (length path-candidates))
             (= 1 (length kb-candidates))
             (string= command (nshell.domain.completion:candidate-text (first path-candidates)))
             (string= command (nshell.domain.completion:candidate-text (first kb-candidates)))
             (string= "" (nshell.domain.completion:candidate-description (first path-candidates)))
             (string= description (nshell.domain.completion:candidate-description (first kb-candidates)))
             (= 1 (length candidates))
             (string= command
                      (nshell.domain.completion:candidate-text (first candidates)))
             (string= description
                      (nshell.domain.completion:candidate-description
                       (first candidates)))
             (= 1 (length path-first))
             (string= description
                      (nshell.domain.completion:candidate-description
                       (first path-first))))))))
(describe "completion-path-duplicate-properties"
  ;; Regression input for the PATH duplicate metadata property.
  (it "command-completion-keeps-best-duplicate-metadata"
    (expect (%path-duplicate-metadata-property "tool" "managed command" "to")
            :to-be-truthy))
  (it "pbt-path-duplicate-preserves-knowledge-base-description"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8))
         (description (gen-prompt-text :min-length 1 :max-length 20)))
      (%path-duplicate-metadata-property
       (concatenate 'string "zzdup" suffix) description "zzdup")))))

;; Property: repeated subcommand facts retain first-occurrence order.
(describe "completion-fact-order-properties"
  (it "pbt-command-fact-merge-keeps-first-occurrence-order"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((first-subcommand (concatenate 'string "zzm" suffix))
             (second-subcommand (concatenate 'string "zza" suffix))
             (third-subcommand (concatenate 'string "zzz" suffix))
             (fourth-subcommand (concatenate 'string "zzb" suffix))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (and (null (nshell.domain.completion:kb-command-subcommands kb "tool"))
             (progn
               (nshell.domain.completion:kb-add-command
                kb "tool"
                :subcommands (list first-subcommand second-subcommand
                                   third-subcommand))
               (nshell.domain.completion:kb-add-command
                kb "tool"
                :subcommands (list second-subcommand fourth-subcommand))
               (equal (list first-subcommand second-subcommand
                            third-subcommand fourth-subcommand)
                      (nshell.domain.completion:kb-command-subcommands kb "tool"))))))))

;; Property: adding an existing option merges its values in first-occurrence order.
(progn
(defun %option-addition-merge-property (a b)
  (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
    (nshell.domain.completion:kb-add-command kb "tool" :flags (list "--mode") :option-values (list (list "--mode" a)))
    (nshell.domain.completion:kb-add-option kb "tool" "--mode" :values (list b a))
    (and (equal (list "--mode") (nshell.domain.completion:kb-command-flags kb "tool"))
         (equal (list (list "--mode" a b)) (nshell.domain.completion:kb-command-option-values kb "tool")))))
(describe "completion-option-accessor-merge-properties"
  ;; Regression input for the option-addition property.
  (it "add-kb-command-entry-option-merges-through-entry-boundary"
    (expect (%option-addition-merge-property "fast" "safe") :to-be-truthy))
  (it "pbt-option-addition-merges-values-through-accessors"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (%option-addition-merge-property (concatenate (quote string) "a" suffix) (concatenate (quote string) "b" suffix))))))

;; Property: selecting an exclusive option hides its group in both spellings.
(progn
(defun %exclusive-selection-property (first-flag second-flag independent)
  (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
    (nshell.domain.completion:kb-add-command
     kb "tool" :flags (list first-flag second-flag independent)
     :exclusive-options (list (list first-flag second-flag)))
    (and (equal (list first-flag second-flag independent)
                (completion-texts (nshell.domain.completion:complete kb "tool --")))
         (equal (list independent)
                (completion-texts
                 (nshell.domain.completion:complete
                  kb (format nil "tool ~A --" first-flag))))
         (equal (list independent)
                (completion-texts
                 (nshell.domain.completion:complete
                  kb (format nil "tool ~A=always --" first-flag)))))))
(describe "completion-exclusive-selection-properties"
  ;; Regression input for the exclusive-selection property.
  (it "knowledge-base-hides-mutually-exclusive-options-after-selection"
    (expect (%exclusive-selection-property "--color" "--no-color" "--verbose")
            :to-be-truthy))
  (it "pbt-exclusive-selection-hides-group-with-attached-value"
    (check-property (:trials 50)
        ((number (gen-in-range 1 9999)))
      (%exclusive-selection-property
       (format nil "--a~D" number)
       (format nil "--b~D" number)
       (format nil "--c~D" number))))))

(describe "completion-rules-tests"
  ;; Retained: the generated incremental accessor case re-adds a value but checks only the accessor, the generated split case that re-adds a value queries without a value prefix, and no generated prefix-filtered case re-adds a value through a second kb-add-option call; this input pins that repeating 'safe' while appending 'slow' leaves one 'safe' and makes prefix 's' return both.
  (it "knowledge-base-add-option-merges-repeated-values"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "tool")
      (nshell.domain.completion:kb-add-option kb "tool" "--mode"
                                              :values '("fast" "safe"))
      (nshell.domain.completion:kb-add-option kb "tool" "--mode"
                                              :values '("safe" "slow"))
      (expect '("--mode=fast") :to-equal (completion-texts
                  (nshell.domain.completion:complete kb "tool --mode=f")))
      (expect '("safe" "slow") :to-equal (completion-texts
                  (nshell.domain.completion:complete kb "tool --mode s")))))

  ;; Retained: the generated merge case compares only accessors and its second registration carries no description, so it cannot show that completing prefix 'to' still exposes the first registration's description, and it never queries the merged completion texts this input pins.
  (it "knowledge-base-add-command-merges-repeated-command-facts"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :subcommands '("run")
       :flags '("--mode")
       :option-values '(("--mode" "fast"))
       :description "first source")
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :subcommands '("test" "run")
       :flags '("--verbose" "--mode")
       :option-values '(("--mode" "safe" "fast")
                        ("--format" "json")))
      (expect '("--mode" "--verbose" "run" "test") :to-equal (completion-texts
                  (nshell.domain.completion:complete kb "tool ")))
      (expect '("--mode=fast") :to-equal (completion-texts
                  (nshell.domain.completion:complete kb "tool --mode=f")))
      (expect '("safe") :to-equal (completion-texts
                  (nshell.domain.completion:complete kb "tool --mode s")))
      (expect '("--format=json") :to-equal (completion-texts
                  (nshell.domain.completion:complete kb "tool --format=j")))
      (let ((candidate (completion-candidate-by-text
                        "tool"
                        (nshell.domain.completion:complete kb "to"))))
        (expect (null candidate) :to-be-falsy)
        (expect "first source" :to-equal (nshell.domain.completion:candidate-description candidate)))))

  ;; Retained: the generated update case checks only the visible descriptions after replacement, so it cannot pin that three updates leave one flag-describes fact or that kb-remove-command retracts the description and the completion candidate; this input checks both fact counts and removal.
  (it "knowledge-base-add-command-indexes-option-descriptions"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :flags '("--verbose")
       :option-descriptions '(("--verbose" "first source"))
       :description "first source")
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :flags '("--verbose")
       :option-descriptions '(("--verbose" "second source"))
       :description "second source")
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :flags '("--verbose")
       :option-descriptions '(("--verbose" "second source"))
       :description "second source")
      (let* ((command (completion-candidate-by-text
                       "tool"
                       (nshell.domain.completion:complete kb "to")))
             (options (nshell.domain.completion:complete kb "tool --v"))
             (option (completion-candidate-by-text "--verbose" options))
             (description-facts
              (nshell.domain.completion:prove-all
               kb
               '(nshell.domain.completion:flag-describes
                 "tool" "--verbose" "second source"))))
        (expect (null command) :to-be-falsy)
        (expect "second source" :to-equal
                (nshell.domain.completion:candidate-description command))
        (expect 1 :to-equal (length options))
        (expect (null option) :to-be-falsy)
        (expect "second source" :to-equal
                (nshell.domain.completion:candidate-description option))
        (expect 1 :to-equal (length description-facts)))
      (nshell.domain.completion:kb-remove-command kb "tool")
      (expect nil :to-equal
              (nshell.domain.completion:prove-all
               kb
               '(nshell.domain.completion:flag-describes
                 "tool" "--verbose" "second source")))
      (expect nil :to-equal (nshell.domain.completion:complete kb "tool --"))))

  ;; Retained: a filesystem fixture combines PATH and knowledge-base candidates.
  (it "path-command-completion-merges-with-kb-and-path-candidates"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "cargo")
      (with-test-path-filesystem
          ((lambda (directory)
             (declare (ignore directory))
             (list #p"/mock/cat" #p"/mock/cargo" #p"/mock/readme"))
           (lambda (entry)
             (not (string= "readme" (file-namestring entry)))))
        (let ((texts (completion-texts
                      (nshell.domain.completion:complete
                       kb "c"
                       :path "/mock:/other"
                       :filesystem *completion-test-filesystem*))))
          (expect texts :to-equal '("cd" "clip" "complete" "cargo" "cat"))))))

  ;; Retained: the filesystem fixture checks cache reuse and executable status changes.
  (it "path-command-cache-reuses-entries-and-rechecks-executable-status"
    (let ((directory-reads 0)
          (executable-p t))
      (nshell.domain.completion::%invalidate-path-command-cache)
      (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
              (constantly 1))
            (nshell.domain.completion::*path-command-cache-clock-fn*
              (constantly 0d0)))
        (with-test-path-filesystem
            ((lambda (directory)
               (declare (ignore directory))
               (incf directory-reads)
               (list #p"/mock/cache-tool"))
             (lambda (entry)
               (declare (ignore entry))
               executable-p))
          (expect '("cache-tool") :to-equal
                  (completion-texts
                   (nshell.domain.completion::%command-candidates-from-path
                    "/mock" "cache-" *completion-test-filesystem*)))
          (setf executable-p nil)
          (expect (nshell.domain.completion::%command-candidates-from-path
                   "/mock" "cache-" *completion-test-filesystem*)
                  :to-be-null)
          (expect 1 :to-equal directory-reads)))))

  ;; Retained: the empty-directory fixture checks caching an empty scan.
  (it "path-command-cache-retains-empty-directory-results"
    (let ((directory-reads 0))
      (nshell.domain.completion::%invalidate-path-command-cache)
      (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
              (constantly 1))
            (nshell.domain.completion::*path-command-cache-clock-fn*
              (constantly 0d0)))
        (with-test-path-filesystem
            ((lambda (directory)
               (declare (ignore directory))
               (incf directory-reads)
               nil)
             (constantly t))
          (nshell.domain.completion::%command-candidates-from-path
           "/empty" "x" *completion-test-filesystem*)
          (nshell.domain.completion::%command-candidates-from-path
           "/empty" "x" *completion-test-filesystem*)
          (expect 1 :to-equal directory-reads)))))

  #+sb-thread
  ;; Retained: coordinated threads exercise concurrent cold misses for one key.
  (it "path-command-cache-coalesces-concurrent-cold-misses-for-the-same-key"
    (let ((filesystem nil)
          (directory-reads 0)
          (results (make-array 2))
          (reads-lock (sb-thread:make-mutex :name "path-cache-test-reads"))
          (scan-entered (sb-thread:make-semaphore :count 0))
          (release-scan (sb-thread:make-semaphore :count 0))
          (key-lock-entered (sb-thread:make-semaphore :count 0))
          (start-second (sb-thread:make-semaphore :count 0))
          (allow-key-lock (sb-thread:make-semaphore :count 0))
          (original-key-lock
            (symbol-function
             'nshell.domain.completion::%path-command-directory-key-lock))
          (first nil)
          (second nil))
      (labels ((wait-for-semaphore (semaphore)
                 (unless (sb-thread:wait-on-semaphore semaphore :timeout 2)
                   (error "Timed out waiting for test semaphore")))
               (directory-files (directory)
                 (declare (ignore directory))
                 (sb-thread:with-mutex (reads-lock)
                   (incf directory-reads))
                 (sb-thread:signal-semaphore scan-entered)
                 (wait-for-semaphore release-scan)
                 (list #p"/mock/single-flight-tool"))
               (worker (index)
               (when (= index 1) (wait-for-semaphore start-second))
                 (setf (aref results index)
                       (nshell.domain.completion::%list-path-command-directory
                        "/mock" filesystem)))
               (release-waiters ()
                 (sb-thread:signal-semaphore release-scan)
                 (sb-thread:signal-semaphore release-scan)
                 (sb-thread:signal-semaphore allow-key-lock)
                 (sb-thread:signal-semaphore allow-key-lock))
               (reap-thread (thread)
                 (when thread
                   (ignore-errors (sb-thread:join-thread thread :timeout 1 :default nil))
                   (when (sb-thread:thread-alive-p thread)
                     (sb-thread:terminate-thread thread)
                     (ignore-errors
                       (sb-thread:join-thread thread :timeout 1 :default nil))))))
        (nshell.domain.completion::%invalidate-path-command-cache)
        (setf filesystem
              (make-test-filesystem
               :directory-files #'directory-files
               :executable-p (constantly t)))
        (unwind-protect
             (progn
               (setf (symbol-function 'nshell.domain.completion::%path-command-directory-key-lock)
                     (lambda (key)
                       (let ((record (funcall original-key-lock key)))
                         (when (eq sb-thread:*current-thread* second)
                           (sb-thread:signal-semaphore key-lock-entered)
                           (wait-for-semaphore allow-key-lock))
                         record)))
               (setf first (sb-thread:make-thread (lambda () (worker 0))))
               (wait-for-semaphore scan-entered)
               (setf second (sb-thread:make-thread (lambda () (worker 1))))
               (sb-thread:signal-semaphore start-second)
               (wait-for-semaphore key-lock-entered)
               (sb-thread:signal-semaphore release-scan)
               (sb-thread:signal-semaphore allow-key-lock)
               (let ((timeout (gensym "THREAD-TIMEOUT")))
                 (expect (eq timeout (sb-thread:join-thread first :timeout 2 :default timeout))
                         :to-be-null)
                 (expect (eq timeout (sb-thread:join-thread second :timeout 2 :default timeout))
                         :to-be-null))
               (expect (list #p"/mock/single-flight-tool") :to-equal (aref results 0))
               (expect (list #p"/mock/single-flight-tool") :to-equal (aref results 1))
               (expect 1 :to-equal directory-reads))
          (setf (symbol-function 'nshell.domain.completion::%path-command-directory-key-lock)
                original-key-lock)
          (release-waiters)
          (reap-thread first)
          (reap-thread second)))))

  #+sb-thread
  ;; Retained: coordinated threads exercise invalidation during an in-flight scan.
  (it "path-command-cache-does-not-reinsert-a-scan-invalidated-in-flight"
    (let ((filesystem nil)
          (directory-reads 0)
          (first-result nil)
          (scan-entered (sb-thread:make-semaphore :count 0))
          (release-scan (sb-thread:make-semaphore :count 0))
          (scanner nil))
      (labels ((wait-for-semaphore (semaphore)
                 (unless (sb-thread:wait-on-semaphore semaphore :timeout 2)
                   (error "Timed out waiting for test semaphore")))
               (directory-files (directory)
                 (declare (ignore directory))
                 (incf directory-reads)
                 (if (= directory-reads 1)
                     (progn
                       (sb-thread:signal-semaphore scan-entered)
                       (wait-for-semaphore release-scan)
                       (list #p"/mock/stale-tool"))
                     (list #p"/mock/fresh-tool")))
               (reap-scanner ()
                 (when scanner
                   (ignore-errors
                     (sb-thread:join-thread scanner :timeout 1 :default nil))
                   (when (sb-thread:thread-alive-p scanner)
                     (sb-thread:terminate-thread scanner)
                     (ignore-errors
                       (sb-thread:join-thread scanner :timeout 1 :default nil))))))
        (nshell.domain.completion::%invalidate-path-command-cache)
        (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
                (constantly 1))
              (nshell.domain.completion::*path-command-cache-clock-fn*
                (constantly 0d0)))
          (setf filesystem
                (make-test-filesystem
                 :directory-files #'directory-files
                 :executable-p (constantly t)))
          (unwind-protect
               (progn
                 (setf scanner
                       (sb-thread:make-thread
                        (lambda ()
                            (setf first-result
                                  (nshell.domain.completion::%list-path-command-directory
                                   "/mock" filesystem))))))
                 (wait-for-semaphore scan-entered)
                 (nshell.domain.completion::%invalidate-path-command-cache)
                 (sb-thread:signal-semaphore release-scan)
                 (let ((timeout (gensym "THREAD-TIMEOUT")))
                   (expect (eq timeout
                               (sb-thread:join-thread
                                scanner :timeout 2 :default timeout))
                           :to-be-null))
                 (expect (list #p"/mock/stale-tool") :to-equal first-result)
                 (expect (list #p"/mock/fresh-tool")
                         :to-equal
                         (nshell.domain.completion::%list-path-command-directory
                          "/mock" filesystem))
                 (expect (list #p"/mock/fresh-tool")
                         :to-equal
                         (nshell.domain.completion::%list-path-command-directory
                          "/mock" filesystem))
                 (expect 2 :to-equal directory-reads))
            (sb-thread:signal-semaphore release-scan)
            (reap-scanner))))))

  ;; Retained: fixed clock and filesystem fixtures exercise each invalidation trigger.
  (it "path-command-cache-invalidates-on-stamp-ttl-hook-and-explicit-reset"
    "A stamp too close to the scan time is rechecked on every lookup and expires."
    (let ((directory-reads 0)
          (stamp 1)
          (now 0d0))
      (nshell.domain.completion::%invalidate-path-command-cache)
      (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
              (lambda (directory)
                (declare (ignore directory))
                stamp))
            (nshell.domain.completion::*path-command-cache-clock-fn*
              (lambda () now))
            ;; The scan starts in the stamp's own second, so no stamp is settled.
            (nshell.domain.completion::*path-command-cache-wall-clock-fn*
              (constantly 1)))
        (flet ((directory-files (directory)
                 (declare (ignore directory))
                 (incf directory-reads)
                 (list #p"/mock/cache-tool")))
          (with-test-path-filesystem (#'directory-files (constantly t))
            (nshell.domain.completion::%command-candidates-from-path
             "/mock" "cache-" *completion-test-filesystem*)
            (setf stamp 2)
            (nshell.domain.completion::%command-candidates-from-path
             "/mock" "cache-" *completion-test-filesystem*)
            (setf now 0.3d0)
            (nshell.domain.completion::%command-candidates-from-path
             "/mock" "cache-" *completion-test-filesystem*)
            (nshell.domain.completion::%invalidate-path-command-cache)
            (nshell.domain.completion::%command-candidates-from-path
             "/mock" "cache-" *completion-test-filesystem*)
            (expect 4 :to-equal directory-reads)))
        (with-test-path-filesystem
            ((lambda (directory)
               (declare (ignore directory))
               (incf directory-reads)
               (list #p"/mock/cache-other"))
             (constantly t))
          (expect '("cache-other") :to-equal
                  (completion-texts
                   (nshell.domain.completion::%command-candidates-from-path
                    "/mock" "cache-" *completion-test-filesystem*)))
          (expect 5 :to-equal directory-reads)))))

  ;; Retained: a fixed clock and filesystem fixture exercise revalidation timing.
  (it "path-command-cache-trusts-settled-stamps-between-revalidations"
    "A settled stamp skips the stat inside the revalidation window, is not rescanned
by the short TTL, and a changed stamp is seen at the first check after the window."
    (let ((directory-reads 0)
          (stamp-calls 0)
          (stamp 1)
          (now 0d0)
          (listing (list #p"/mock/cache-tool")))
      (nshell.domain.completion::%invalidate-path-command-cache)
      (unwind-protect
           (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
                   (lambda (directory)
                     (declare (ignore directory))
                     (incf stamp-calls)
                     stamp))
                 (nshell.domain.completion::*path-command-cache-clock-fn*
                   (lambda () now))
                 (nshell.domain.completion::*path-command-cache-wall-clock-fn*
                   (constantly 100))
                 (nshell.domain.completion::*path-command-cache-revalidate-seconds*
                   1d0))
             (with-test-path-filesystem
                 ((lambda (directory)
                    (declare (ignore directory))
                    (incf directory-reads)
                    listing)
                  (constantly t))
               (flet ((lookup ()
                        (completion-texts
                         (nshell.domain.completion::%command-candidates-from-path
                          "/mock" "cache-" *completion-test-filesystem*))))
                 (expect '("cache-tool") :to-equal (lookup))
                 (expect 1 :to-equal directory-reads)
                 (expect 2 :to-equal stamp-calls)
                 ;; Inside the window: no stat, so the new stamp is not seen yet.
                 (setf stamp 2
                       listing (list #p"/mock/cache-tool" #p"/mock/cache-new")
                       now 0.5d0)
                 (expect '("cache-tool") :to-equal (lookup))
                 (expect 1 :to-equal directory-reads)
                 (expect 2 :to-equal stamp-calls)
                 ;; After the window: one stat finds the change and rescans.
                 (setf now 1.5d0)
                 (expect '("cache-new" "cache-tool") :to-equal (lookup))
                 (expect 2 :to-equal directory-reads)
                 ;; Unchanged stamp past the window but within the maximum
                 ;; age: one stat, no rescan.
                 (let ((calls-before stamp-calls))
                   (setf now 20d0)
                   (expect '("cache-new" "cache-tool") :to-equal (lookup))
                   (expect 2 :to-equal directory-reads)
                   (expect (1+ calls-before) :to-equal stamp-calls)))))
        (nshell.domain.completion::%invalidate-path-command-cache))))

  ;; Retained: a fixed clock exercises the maximum-age boundary.
  (it "path-command-cache-rescans-a-settled-entry-after-its-maximum-age"
    "A change that keeps the directory mtime (a symlink target turning from a
directory into an executable) shows up once the entry passes its maximum age."
    (let ((directory-reads 0)
          (now 0d0)
          (listing nil))
      (nshell.domain.completion::%invalidate-path-command-cache)
      (unwind-protect
           (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
                   (constantly 1))
                 (nshell.domain.completion::*path-command-cache-clock-fn*
                   (lambda () now))
                 (nshell.domain.completion::*path-command-cache-wall-clock-fn*
                   (constantly 100))
                 (nshell.domain.completion::*path-command-cache-max-age-seconds*
                   30d0))
             (with-test-path-filesystem
                 ((lambda (directory)
                    (declare (ignore directory))
                    (incf directory-reads)
                    listing)
                  (constantly t))
               (flet ((lookup ()
                        (completion-texts
                         (nshell.domain.completion::%command-candidates-from-path
                          "/aged" "aged-" *completion-test-filesystem*))))
                 (expect (lookup) :to-be-null)
                 (setf listing (list #p"/aged/aged-tool")
                       now 29d0)
                 (expect (lookup) :to-be-null)
                 (expect 1 :to-equal directory-reads)
                 (setf now 31d0)
                 (expect '("aged-tool") :to-equal (lookup))
                 (expect 2 :to-equal directory-reads))))
        (nshell.domain.completion::%invalidate-path-command-cache))))

  ;; Retained: the filesystem fixture changes a missing directory into a present one.
  (it "path-command-cache-sees-a-missing-directory-appear"
    "A PATH directory without a stamp stays cached while it lists nothing and is
rescanned once a stamp appears."
    (let ((directory-reads 0)
          (stamp nil)
          (listing nil)
          (now 0d0))
      (nshell.domain.completion::%invalidate-path-command-cache)
      (unwind-protect
           (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
                   (lambda (directory)
                     (declare (ignore directory))
                     stamp))
                 (nshell.domain.completion::*path-command-cache-clock-fn*
                   (lambda () now))
                 (nshell.domain.completion::*path-command-cache-wall-clock-fn*
                   (constantly 100)))
             (with-test-path-filesystem
                 ((lambda (directory)
                    (declare (ignore directory))
                    (incf directory-reads)
                    listing)
                  (constantly t))
               (flet ((lookup ()
                        (completion-texts
                         (nshell.domain.completion::%command-candidates-from-path
                          "/later" "late-" *completion-test-filesystem*))))
                 (expect (lookup) :to-be-null)
                 (setf now 10d0)
                 (expect (lookup) :to-be-null)
                 (expect 1 :to-equal directory-reads)
                 (setf stamp 50
                       listing (list #p"/later/late-tool")
                       now 20d0)
                 (expect '("late-tool") :to-equal (lookup))
                 (expect 2 :to-equal directory-reads))))
        (nshell.domain.completion::%invalidate-path-command-cache))))

  ;; Retained: distinct filesystem fixtures exercise request-local isolation.
  (it "path-command-cache-isolates-request-local-filesystems"
    (let* ((filesystem-one nil)
           (filesystem-two nil)
           (directory-reads 0)
          (files-fn
            (lambda (directory)
              (declare (ignore directory))
              (incf directory-reads)
              (if (= directory-reads 1)
                  (list #p"/mock/cache-first")
                  (list #p"/mock/cache-second"))))
          (stamp-one
            (lambda (directory)
              (declare (ignore directory))
              1))
          (stamp-two
            (lambda (directory)
              (declare (ignore directory))
              1))
          (clock-one (lambda () 0d0))
          (clock-two (lambda () 0d0)))
      (unwind-protect
           (progn
             (nshell.domain.completion::%invalidate-path-command-cache)
             (setf filesystem-one
                   (make-test-filesystem
                    :directory-files files-fn
                    :executable-p (constantly t)))
             (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
                     stamp-one)
                   (nshell.domain.completion::*path-command-cache-clock-fn*
                     clock-one))
               (expect '("cache-first") :to-equal
                       (completion-texts
                        (nshell.domain.completion::%command-candidates-from-path
                         "/mock" "cache-" filesystem-one))))
             (setf filesystem-two
                   (make-test-filesystem
                    :directory-files files-fn
                    :executable-p (constantly t)))
             (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
                     stamp-two)
                   (nshell.domain.completion::*path-command-cache-clock-fn*
                     clock-two))
               (expect '("cache-second") :to-equal
                       (completion-texts
                        (nshell.domain.completion::%command-candidates-from-path
                         "/mock" "cache-" filesystem-two))))
             (expect 2 :to-equal directory-reads))
        (nshell.domain.completion::%invalidate-path-command-cache))))

  ;; Retained: the commands git, gitk and gist make query 'git' return only 'git' and 'gitk', so a subsequence candidate must still be dropped when an exact command matches; the generated exact-command case has no weaker-stage candidate and the generated prefix-stage case has no exact match.
  (it "command-completion-ranks-exact-match-first"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "git")
      (nshell.domain.completion:kb-add-command kb "gitk")
      (nshell.domain.completion:kb-add-command kb "gist")
      (let ((texts (completion-texts
                    (nshell.domain.completion:complete kb "git"))))
        (expect '("git" "gitk") :to-equal texts))))

  ;; Retained: query 'zzcase' must select the second-registered 'zzcase-tool' over the earlier mixed-case 'ZZCase-tool' and the hyphenated subsequence 'z-z-c-a-s-e-tool'; the generated prefix-stage case registers its case-sensitive winner first and derives the folded competitor by upcasing the whole prefix.
  (it "command-completion-filters-subsequence-candidates-when-a-prefix-exists"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "ZZCase-tool")
      (nshell.domain.completion:kb-add-command kb "zzcase-tool")
      (nshell.domain.completion:kb-add-command kb "z-z-c-a-s-e-tool")
      (let ((texts (completion-texts
                    (nshell.domain.completion:complete kb "zzcase"))))
        (expect (list "zzcase-tool") :to-equal texts))))

  ;; Retained: a filesystem fixture checks command names do not appear as arguments.
  (it "path-command-completion-ignores-argument-position"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (with-test-path-filesystem
          ((lambda (directory)
             ;; Only the PATH scan sees /mock; the argument file completion of
             ;; "./" must stay empty so this checks command candidates alone.
             (when (string= "/mock" (namestring directory))
               (list #p"/mock/git")))
           (constantly t))
        (expect (nshell.domain.completion:complete
                 kb "echo g" :path "/mock"
                 :filesystem *completion-test-filesystem*)
                :to-be-null))))

  ;; Retained: a filesystem fixture checks the explicit directory-prefix boundary.
  (it "path-command-completion-skips-directory-prefixed-commands"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base))
          (directories nil))
      (with-test-path-filesystem
          ((lambda (directory)
             (push (namestring (pathname directory)) directories)
             (list #p"/mock/git"))
           (constantly t))
        (expect '("./git") :to-equal
                (completion-texts (nshell.domain.completion:complete
                                   kb "./g" :path "/mock"
                                   :filesystem *completion-test-filesystem*)))
        (expect (some (lambda (directory) (search "/mock" directory)) directories)
                :to-be-falsy))))

  ;; Retained: no generated property calls %unique-string-values directly; the generated dedup cases observe it only through accessors that also sort or merge, so this input pins the empty, all-duplicates, and non-adjacent duplicate results at the helper boundary.
  (it "unique-string-values-deduplicates-preserving-first-occurrence"
    "unique-string-values keeps first occurrence and drops later duplicates."
    (flet ((uniq (&rest vals)
             (nshell.domain.completion::%unique-string-values vals)))
      (expect (uniq) :to-be-null)
      (expect '("a") :to-equal (uniq "a" "a" "a"))
      (expect '("a" "b" "c") :to-equal (uniq "a" "b" "a" "c" "b"))))

  ;; Retained: no production path calls %merge-string-values (the KB accessors build their value lists themselves), and no generated property calls it directly, so this input is the only cover for its nil and overlapping-list contract.
  (it "merge-string-values-combines-and-deduplicates"
    "merge-string-values appends two lists and deduplicates."
    (flet ((merge* (a b)
             (nshell.domain.completion::%merge-string-values a b)))
      (expect (merge* nil nil) :to-be-null)
      (expect '("a" "b") :to-equal (merge* nil '("a" "b")))
      (expect '("a" "b" "c") :to-equal (merge* '("a" "b") '("b" "c")))))

  ;; Retained: adding --format after --mode checks that option-value keys are sorted, whereas the generated case adds its keys in sorted order.
  (it "merge-kb-command-facts-preserves-and-merges-entry-policy"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :subcommands '("run")
       :flags '("--mode")
       :option-values '(("--mode" "fast"))
       :exclusive-options '(("--json" "--yaml"))
       :description "catalog")
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :subcommands '("test" "run")
       :flags '("--mode" "--verbose")
       :option-values '(("--mode" "safe" "fast")
                        ("--format" "json"))
       :exclusive-options '(("--json" "--yaml")
                            ("--compact" "--pretty")))
      (expect '("run" "test") :to-equal (nshell.domain.completion:kb-command-subcommands kb "tool"))
      (expect '("--mode" "--verbose") :to-equal (nshell.domain.completion:kb-command-flags kb "tool"))
      (expect '(("--format" "json")
                   ("--mode" "fast" "safe")) :to-equal (nshell.domain.completion:kb-command-option-values kb "tool"))
      (expect '(("--json" "--yaml")
                   ("--compact" "--pretty")) :to-equal (nshell.domain.completion:kb-command-exclusive-options
                  kb "tool"))
      (expect "catalog" :to-equal (nshell.domain.completion:kb-command-description
                    kb "tool"))))

  ;; Retained: this fixed help format checks private-symbol boundaries and projected facts.
  (it "completion-help-command-facts-are-private-values"
    (let ((facts (nshell.domain.completion::%completion-help-command-facts
                  (format nil "Commands:~%  run   execute the tool~%  test  verify behavior~%~%  --format=(json|yaml)~%  --verbose~%  -h, --help"))))
      (assert-symbol-boundaries
          :present (nshell.domain.completion::%make-completion-help-command-facts)
          :absent (nshell.domain.completion::make-completion-help-command-facts))
      (assert-completion-help-command-facts
          facts
        :subcommands '("run" "test")
        :flags '("--format" "--verbose" "-h" "--help")
        :option-values '(("--format" "json" "yaml")))))

  ;; Retained: literal help text fixes the parser input and expected facts.
  (it "add-command-from-help-projects-help-facts-through-public-kb-api"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command-from-help
       kb "tool"
       (format nil "Commands:~%  run   execute the tool~%  test  verify behavior~%~%  --format=(json|yaml)~%  --input <file>~%  --output <directory>~%  --verbose~%  --mode=(fast|safe)")
       :description "parsed help")
      (expect '("run" "test") :to-equal (nshell.domain.completion:kb-command-subcommands kb "tool"))
      (expect '("--format" "--input" "--output" "--verbose" "--mode") :to-equal (nshell.domain.completion:kb-command-flags kb "tool"))
      (expect '(("--format" "json" "yaml")
                   ("--mode" "fast" "safe")) :to-equal (nshell.domain.completion:kb-command-option-values kb "tool"))
      (expect '(("--input" :file) ("--output" :directory))
              :to-equal
              (nshell.domain.completion:kb-command-option-value-kinds kb "tool"))
      (expect "parsed help" :to-equal (nshell.domain.completion:kb-command-description
                    kb "tool"))))

  ;; Retained: the fixed query checks the public API representation boundary.
  (it "knowledge-base-query-api-does-not-expose-entry-plist"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command
       kb "tool"
       :subcommands '("run")
       :flags '("--mode")
       :option-values '(("--mode" "fast"))
       :exclusive-options '(("--json" "--yaml"))
       :description "tool command")
      (assert-symbol-boundaries
          :absent (nshell.domain.completion::kb-query))
      (expect (nshell.domain.completion:kb-command-present-p kb "tool") :to-be-truthy)
      (expect (nshell.domain.completion:kb-command-present-p kb "missing") :to-be-falsy)
      (expect '("run") :to-equal (nshell.domain.completion:kb-command-subcommands kb "tool"))
      (expect '("--mode") :to-equal (nshell.domain.completion:kb-command-flags kb "tool"))
      (expect '(("--mode" "fast")) :to-equal (nshell.domain.completion:kb-command-option-values kb "tool"))
      (expect '(("--json" "--yaml")) :to-equal (nshell.domain.completion:kb-command-exclusive-options
                  kb "tool"))
      (expect "tool command" :to-equal (nshell.domain.completion:kb-command-description
                    kb "tool"))))

  ;; Retained: the generated normalization case exercises the same rules through kb-add-command; no generated property calls %normalize-kb-exclusive-option-groups directly, so this input pins the normalizer's nil input and within-group duplicate result.
  (it "normalize-kb-exclusive-option-groups-filters-singletons-and-deduplicates"
    "normalize drops singleton groups and deduplicates values within each group."
    (flet ((norm (groups)
             (nshell.domain.completion::%normalize-kb-exclusive-option-groups groups)))
      (expect (norm nil) :to-be-null)
      ;; singleton ("--a") is dropped; ("--a" "--b") is kept
      (expect '(("--a" "--b")) :to-equal (norm '(("--a" "--b") ("--a"))))
      ;; duplicates within group: ("--c" "--d" "--c") → ("--c" "--d")
      (expect '(("--c" "--d")) :to-equal (norm '(("--c" "--d" "--c"))))))
  ;; Retained: literal help syntax includes incomplete and malformed delimiters.
  (it "completion-help-parsers-handle-boundaries"
    "Completion help parsing should keep boundary behavior explicit and testable."
    (let ((tabbed-line (format nil "run~c--details" #\Tab)))
      (expect "run"
              :to-equal
              (nshell.domain.completion::%completion-help-subcommand-name
               "run"))
      (expect "run"
              :to-equal
              (nshell.domain.completion::%completion-help-subcommand-name
               tabbed-line))
      (expect (nshell.domain.completion::%completion-help-option-token-p "-v")
              :to-be-truthy)
      (expect (nshell.domain.completion::%completion-help-option-token-p "--")
              :to-be-falsy)
      (expect (nshell.domain.completion::%completion-help-option-token-p "-")
              :to-be-falsy)
      (expect (nshell.domain.completion::%completion-help-option-token-p "")
              :to-be-falsy)
      (expect (nshell.domain.completion::%completion-help-enum-value-p "json")
              :to-be-truthy)
      (expect (nshell.domain.completion::%completion-help-enum-value-p "")
              :to-be-falsy)
      (expect (nshell.domain.completion::%completion-help-enum-value-p " ")
              :to-be-falsy)
      (expect (nshell.domain.completion::%completion-help-subcommand-line-p "run execute")
              :to-be-truthy)
      (expect (nshell.domain.completion::%completion-help-subcommand-line-p "-x option")
              :to-be-falsy)
      (expect (nshell.domain.completion::%completion-help-subcommand-line-p "run")
              :to-be-falsy)
      (expect (list "json" "yaml")
              :to-equal
              (nshell.domain.completion::%completion-help-enum-values
               "--format=(json|yaml)"))
      (expect (nshell.domain.completion::%completion-help-enum-values
               "--format=(json)")
              :to-be-null)
      (expect (nshell.domain.completion::%completion-help-enum-values
               "--format=(")
               :to-be-null)))
  ;; Retained: literal help spellings establish the recognized option-value kinds.
  (it "completion-help-option-value-kinds-handle-attached-and-pending-values"
    "Option value kinds are inferred from both attached and separated forms."
    (flet ((kinds (line options)
             (nshell.domain.completion::%completion-help-option-value-kinds
              line options)))
      (expect '(("--format" :file))
              :to-equal
              (kinds "--format=<file>" '("--format")))
      (expect '(("--path" :file))
              :to-equal
              (kinds "--path file" '("--path")))
      (expect '(("--format" :directory))
              :to-equal
              (kinds "--format=directory" '("--format")))
      (expect nil
              :to-equal
              (kinds "--format --verbose" '("--format" "--verbose")))))
