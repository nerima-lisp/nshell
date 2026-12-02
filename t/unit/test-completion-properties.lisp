(in-package #:nshell/test)

;; Property: nil optional fields normalize to defaults for any candidate text.
(progn
(defun %candidate-default-property (text)
  (let ((candidate (nshell.domain.completion:make-candidate
                    text :description nil :score nil)))
    (and (string= text (nshell.domain.completion:candidate-text candidate))
         (eq :command (nshell.domain.completion:candidate-kind candidate))
         (string= "" (nshell.domain.completion:candidate-description candidate))
         (= 0 (nshell.domain.completion:candidate-score candidate)))))
(describe "completion-candidate-default-properties"
  ;; Regression input for the candidate-default property.
  (it "make-candidate-normalizes-optional-values"
    "make-candidate keeps optional nil values at the domain defaults."
    (expect (%candidate-default-property "tool") :to-be-truthy))
  (it "pbt-candidate-nil-optionals-use-defaults"
    (check-property (:trials 50)
        ((text (gen-shell-word :min-length 1 :max-length 12)))
      (%candidate-default-property text)))))

;; Property: a nonempty description ranks ahead of empty and absent descriptions.
(describe "completion-description-ranking-properties"
  (it "pbt-described-command-ranks-before-undescribed-commands"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8))
         (description (gen-prompt-text :min-length 1 :max-length 20)))
      (let* ((prefix (concatenate 'string "zzrank" suffix "-"))
             (empty (concatenate 'string prefix "a"))
             (absent (concatenate 'string prefix "b"))
             (described (concatenate 'string prefix "c"))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb empty :description "")
        (nshell.domain.completion:kb-add-command kb absent)
        (nshell.domain.completion:kb-add-command kb described :description description)
        (equal (list described empty absent)
               (completion-texts (nshell.domain.completion:complete kb prefix)))))))

(describe "completion-rules-tests"
  ;; Retained: fixed empty, case-mismatch, and longer-prefix boundaries are explicit.
  (it "case-sensitive-prefix-p-matches-exact-case-leading-substring"
    "case-sensitive-prefix-p returns true only when prefix matches the start of text exactly."
    (flet ((pre (prefix text)
             (nshell.util:string-prefix-p prefix text)))
      (expect (pre "" "anything") :to-be-truthy)
      (expect (pre "check" "checkout") :to-be-truthy)
      (expect (pre "git" "git") :to-be-truthy)
      (expect (pre "Git" "git") :to-be-falsy)
      (expect (pre "checkout" "check") :to-be-falsy)))

  ;; Retained: fixed empty and absent descriptions check the metadata boundary.
  (it "candidate-description-present-p-tests-non-empty-description"
    "candidate-description-present-p returns true only when description is non-empty."
    (expect (nshell.domain.completion::%candidate-description-present-p
         (nshell.domain.completion:make-candidate "tool" :description "does stuff")) :to-be-truthy)
    (expect (nshell.domain.completion::%candidate-description-present-p
              (nshell.domain.completion:make-candidate "tool" :description "")) :to-be-falsy)
    (expect (nshell.domain.completion::%candidate-description-present-p
              (nshell.domain.completion:make-candidate "tool")) :to-be-falsy))

  ;; Retained: fixed invalid types and package symbols specify the construction boundary.
  (it "completion-candidate-construction-boundary-is-closed"
    "candidate construction rejects invalid values and keeps raw copy construction unbound."
    (multiple-value-bind (copy-symbol copy-status)
        (find-symbol "COPY-%COMPLETION-CANDIDATE" '#:nshell.domain.completion)
      (expect (fboundp 'nshell.domain.completion::%make-completion-candidate) :to-be-truthy)
      (expect (or (null copy-status)
              (not (fboundp copy-symbol))) :to-be-truthy))
    (expect (lambda () (nshell.domain.completion:make-candidate 42)) :to-throw 'type-error)
    (expect (lambda () (nshell.domain.completion:make-candidate "tool" :kind "command")) :to-throw 'type-error)
    (expect (lambda () (nshell.domain.completion:make-candidate "tool" :description :bad)) :to-throw 'type-error)
    (expect (lambda () (nshell.domain.completion:make-candidate "tool" :score "10")) :to-throw 'type-error))

  ;; Retained: fixed numeric bonuses are part of the score contract.
  (it "completion-rank-score-applies-exact-and-prefix-bonuses"
    "completion-rank-score stacks bonuses: exact (+100000), prefix (+10000), described (+1000)."
    (flet ((score (prefix text &key (description "") (base 0))
             (nshell.domain.completion::%completion-rank-score
              prefix
              (nshell.domain.completion:make-candidate text :description description :score base))))
      ;; exact match: base + 100000 + 10000 (prefix) + 1000 (described)
      (expect 111000 :to-equal (score "git" "git" :description "v-ctrl"))
      ;; prefix-only (not exact): base + 10000
      (expect 10000 :to-equal (score "git" "gitk"))
      (expect 5 :to-equal (score "git" "awk" :base 5))))

  ;; Retained: fixed score and description ties check winner precedence.
  (it "better-duplicate-candidate-p-prefers-higher-score-then-description"
    "better-duplicate-candidate-p returns true when candidate is strictly better than current."
    (flet ((make (text &key (score 0) (description ""))
             (nshell.domain.completion:make-candidate text :score score :description description))
           (better (a b)
             (nshell.domain.completion::%better-duplicate-candidate-p a b)))
      ;; higher score wins unconditionally
      (expect (better (make "t" :score 10) (make "t" :score 5)) :to-be-truthy)
      (expect (better (make "t" :score 5) (make "t" :score 10)) :to-be-falsy)
      ;; equal score: description present beats absent
      (expect (better (make "t" :description "info") (make "t")) :to-be-truthy)
      (expect (better (make "t") (make "t" :description "info")) :to-be-falsy)
      ;; equal score, both described or both bare: not better
      (expect (better (make "t" :description "a") (make "t" :description "b")) :to-be-falsy)))

  ;; Retained: this fixed case specifies the winner position among distinct candidates.
  (it "merge-candidates-replaces-duplicate-in-original-position"
    (let* ((low (nshell.domain.completion:make-candidate "dup" :score 1))
           (other (nshell.domain.completion:make-candidate "other" :score 2))
           (high (nshell.domain.completion:make-candidate "dup" :score 5))
           (results (nshell.domain.completion::%merge-candidates
                     (list low other high))))
      (expect 2 :to-equal (length results))
      (expect "other" :to-equal (nshell.domain.completion:candidate-text (first results)))
      (expect high :to-be (second results))))

  (it "pbt-completion-uses-best-match-stage-and-dedupes"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "git")
      (with-test-path-filesystem
          ((lambda (directory)
             (declare (ignore directory))
             (list #p"/bin/git" #p"/usr/bin/git" #p"/bin/grep" #p"/bin/awk"))
           (constantly t))
        (check-property (:trials 50)
            ((prefix (gen-command-prefix :min-length 0 :max-length 3)))
          (let* ((texts (completion-texts
                         (nshell.domain.completion:complete
                          kb prefix
                          :path "/bin:/usr/bin"
                          :filesystem *completion-test-filesystem*)))
                 (unique-texts (remove-duplicates texts :test (function string=)))
                 (stages (mapcar
                          (lambda (text)
                            (nshell.domain.completion::%candidate-match-stage prefix text))
                          texts)))
            (and (= (length texts) (length unique-texts))
                 (or (null stages)
                     (and (every (function numberp) stages)
                          (let ((best-stage (reduce (function min) stages)))
                            (every (lambda (stage) (= stage best-stage)) stages))))))))))

  (it "pbt-rule-prover-fact-round-trips-generated-values"
    (check-property (:trials 50)
        ((command (gen-shell-word :min-length 1 :max-length 8))
         (completion (gen-shell-word :min-length 1 :max-length 8)))
      (let ((kb (make-empty-rule-kb)))
        (nshell.domain.completion:assert-fact!
         kb
         (nshell.domain.completion:make-fact :predicate 'completes
                                             :args (list command completion)))
        (let ((solutions
                (nshell.domain.completion:prove-all
                 kb
                 `(completes ,command ?completion))))
          (and (= 1 (length solutions))
               (string= completion
                        (solution-binding '?completion (first solutions))))))))

  (it "pbt-knowledge-base-description-preserves-command-completion"
    (check-property (:trials 50)
        ((suffix (gen-shell-word :min-length 1 :max-length 8))
         (description (gen-prompt-text :min-length 0 :max-length 24)))
      (let* ((command (concatenate 'string "zz-nshell-" suffix))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb command :description description)
        (let ((candidates (nshell.domain.completion:complete kb command)))
          (and (= 1 (length candidates))
               (string= command
                        (nshell.domain.completion:candidate-text (first candidates)))
               (string= description
                        (nshell.domain.completion:candidate-description (first candidates))))))))

  (it "pbt-command-completion-ranks-exact-match-first"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((command (concatenate 'string "zz-nshell-" suffix))
             (longer (concatenate 'string command "-extra"))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb longer)
        (nshell.domain.completion:kb-add-command kb command)
        (let ((candidates (nshell.domain.completion:complete kb command)))
          (and (<= 2 (length candidates))
               (string= command
                        (nshell.domain.completion:candidate-text
                         (first candidates))))))))

  (it "pbt-command-completion-keeps-only-case-sensitive-prefix-stage"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((prefix (concatenate (quote string) "zzcase-" suffix))
             (typed-case (concatenate (quote string) prefix "-typed"))
             (folded-case (concatenate (quote string) (string-upcase prefix) "-folded"))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb folded-case)
        (nshell.domain.completion:kb-add-command kb typed-case)
        (let ((texts (completion-texts
                      (nshell.domain.completion:complete kb prefix))))
          (and (= 1 (length texts))
               (string= typed-case (first texts))
               (not (member folded-case texts :test (function string=))))))))

  (it "pbt-completion-ranking-prefers-higher-score"
    (check-property (:trials 50)
        ((prefix (gen-command-prefix :min-length 1 :max-length 4))
         (low-tail (gen-shell-word :min-length 1 :max-length 8))
         (high-tail (gen-shell-word :min-length 1 :max-length 8))
         (base-score (gen-in-range 0 100))
         (score-delta (gen-in-range 1 100)))
      (let* ((low-text (concatenate 'string prefix "-a-" low-tail))
             (high-text (concatenate 'string prefix "-z-" high-tail))
             (low (nshell.domain.completion:make-candidate low-text :score base-score))
             (high (nshell.domain.completion:make-candidate high-text
                                                            :score (+ base-score score-delta)))
             (ranked (nshell.domain.completion::%rank-candidates prefix (list low high))))
        (and (string= high-text (nshell.domain.completion:candidate-text (first ranked)))
             (string= low-text (nshell.domain.completion:candidate-text (second ranked)))))))

  (it "pbt-make-candidate-round-trips-text-and-score"
    "make-candidate preserves the text and score it is given."
    (check-property (:trials 50)
        ((text (gen-shell-word :min-length 1 :max-length 12))
         (score (gen-in-range -1000 1000)))
      (let ((candidate (nshell.domain.completion:make-candidate text :score score)))
        (and (string= text (nshell.domain.completion:candidate-text candidate))
             (= score (nshell.domain.completion:candidate-score candidate))))))

  (it "pbt-completion-rank-score-prefers-exact-over-prefix-extension"
    "An exact match outscores a longer candidate that only carries the query as a prefix."
    (check-property (:trials 50)
        ((prefix (gen-command-prefix :min-length 2 :max-length 6)))
      (> (nshell.domain.completion::%completion-rank-score
          prefix (nshell.domain.completion:make-candidate prefix))
         (nshell.domain.completion::%completion-rank-score
          prefix (nshell.domain.completion:make-candidate
                  (concatenate 'string prefix "x"))))))

  (it "pbt-completion-ranking-breaks-score-ties-lexically"
    (check-property (:trials 50)
        ((prefix (gen-command-prefix :min-length 1 :max-length 4))
         (early-tail (gen-shell-word :min-length 1 :max-length 8))
         (late-tail (gen-shell-word :min-length 1 :max-length 8))
         (score (gen-in-range 0 100)))
      (let* ((early-text (concatenate 'string prefix "-a-" early-tail))
             (late-text (concatenate 'string prefix "-z-" late-tail))
             (early (nshell.domain.completion:make-candidate early-text :score score))
             (late (nshell.domain.completion:make-candidate late-text :score score))
             (ranked (nshell.domain.completion::%rank-candidates prefix (list late early))))
        (and (string= early-text (nshell.domain.completion:candidate-text (first ranked)))
             (string= late-text (nshell.domain.completion:candidate-text (second ranked)))))))

(progn
(defun %merge-higher-scored-duplicate-property (text low-score high-score description)
  (let* ((low (nshell.domain.completion:make-candidate text
                                                       :description ""
                                                       :score low-score))
         (high (nshell.domain.completion:make-candidate text
                                                        :description description
                                                        :score high-score))
         (merged (nshell.domain.completion::%merge-candidates (list low) (list high))))
    (and (= 1 (length merged))
         (= high-score (nshell.domain.completion:candidate-score (first merged)))
         (string= description
                  (nshell.domain.completion:candidate-description (first merged))))))
  ;; Regression input for the duplicate-merge property.
  (it "merge-candidates-keeps-indexed-winner"
    (expect (%merge-higher-scored-duplicate-property "dup" 1 5 "winner") :to-be-truthy))
  (it "pbt-completion-merge-keeps-higher-scored-duplicate"
    (check-property (:trials 50)
        ((text (gen-shell-word :min-length 1 :max-length 10))
         (low-score (gen-in-range 0 50))
         (score-delta (gen-in-range 1 50))
         (description (gen-prompt-text :min-length 1 :max-length 16)))
      (%merge-higher-scored-duplicate-property
       text low-score (+ low-score score-delta) description))))

  (it "pbt-completion-merge-keeps-described-duplicate-on-score-tie"
    (check-property (:trials 50)
        ((text (gen-shell-word :min-length 1 :max-length 10))
         (score (gen-in-range 0 100))
         (description (gen-prompt-text :min-length 1 :max-length 16)))
      (let* ((plain (nshell.domain.completion:make-candidate text
                                                             :description ""
                                                             :score score))
             (described (nshell.domain.completion:make-candidate text
                                                                 :description description
                                                                 :score score))
             (merged (nshell.domain.completion::%merge-candidates (list plain)
                                                                  (list described))))
        (and (= 1 (length merged))
             (= score (nshell.domain.completion:candidate-score (first merged)))
             (string= description
                      (nshell.domain.completion:candidate-description (first merged)))))))

  ;; Retained: 2000 candidates exercise a size outside the property generators.
  (it "completion-merge-handles-large-duplicate-set-with-best-candidate"
    (let* ((low (nshell.domain.completion:make-candidate "zz-large-tool"
                                                         :description ""
                                                         :score 1))
           (unique-candidates
             (loop for i below 2000
                   collect (nshell.domain.completion:make-candidate
                            (format nil "zz-large-tool-~4,'0d" i)
                            :score 1)))
           (high (nshell.domain.completion:make-candidate "zz-large-tool"
                                                          :description "fast path"
                                                          :score 100))
           (merged (nshell.domain.completion::%merge-candidates
                    (cons low unique-candidates)
                    (list high)))
           (winner (completion-candidate-by-text "zz-large-tool" merged)))
      (expect 2001 :to-equal (length merged))
      (expect (null winner) :to-be-falsy)
      (expect 100 :to-equal (nshell.domain.completion:candidate-score winner))
      (expect "fast path" :to-equal (nshell.domain.completion:candidate-description winner))))

  ;; Retained: this slow case checks deduplication across 4000 flag inputs.
  (it "knowledge-base-argument-completion-handles-large-duplicate-flag-set"
    (:tags '(:slow))
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base))
          (flags '()))
      (dotimes (i 2000)
        (push "--shared" flags)
        (push (format nil "--unique-~4,'0d" i) flags))
      (nshell.domain.completion:kb-add-command
       kb
       "zz-large-args"
       :flags (nreverse flags))
      (let ((texts (completion-texts
                    (nshell.domain.completion:complete kb "zz-large-args --"))))
        (expect 2001 :to-equal (length texts))
        (expect 1 :to-equal (count "--shared" texts :test #'string=))
        (expect "--shared" :to-equal (first texts))
        (expect "--unique-1999" :to-equal (car (last texts))))))

  ;; Retained: this slow case checks both syntaxes with 4000 option-value inputs.
  (it "knowledge-base-option-value-completion-handles-large-duplicate-value-set"
    (:tags '(:slow))
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base))
          (values '()))
      (dotimes (i 2000)
        (push "shared" values)
        (push (format nil "unique-~4,'0d" i) values))
      (nshell.domain.completion:kb-add-command
       kb
       "zz-large-option-values"
       :flags '("--mode")
       :option-values (list (cons "--mode" (nreverse values))))
      (let ((attached-texts
              (completion-texts
               (nshell.domain.completion:complete
                kb
                "zz-large-option-values --mode=")))
            (separate-texts
              (completion-texts
               (nshell.domain.completion:complete
                kb
                "zz-large-option-values --mode "))))
        (expect 2001 :to-equal (length attached-texts))
        (expect 1 :to-equal (count "--mode=shared" attached-texts :test #'string=))
        (expect "--mode=shared" :to-equal (first attached-texts))
        (expect "--mode=unique-1999" :to-equal (car (last attached-texts)))
        (expect 2001 :to-equal (length separate-texts))
        (expect 1 :to-equal (count "shared" separate-texts :test #'string=))
        (expect "shared" :to-equal (first separate-texts))
        (expect "unique-1999" :to-equal (car (last separate-texts))))))

  (it "pbt-argument-completion-is-shell-token-aware"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8))
         (left (gen-shell-word :min-length 1 :max-length 8))
         (right (gen-shell-word :min-length 1 :max-length 8))
         (stem (gen-command-prefix :min-length 1 :max-length 4)))
      (let* ((command (concatenate 'string "zz-nshell-" suffix))
             (prefix (concatenate 'string "--" stem))
             (flag (concatenate 'string prefix "-flag"))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb command :flags (list flag))
        (labels ((completion-has-only-prefixed-flag-p (line)
                   (let ((texts (completion-texts
                                 (nshell.domain.completion:complete kb line))))
                     (and (member flag texts :test #'string=)
                          (every (lambda (text)
                                   (completion-prefix-p prefix text))
                                 texts)))))
          (and (completion-has-only-prefixed-flag-p
                (format nil "~a \"~a ~a\" ~a" command left right prefix))
               (completion-has-only-prefixed-flag-p
                (format nil "~a ~a\\ ~a ~a" command left right prefix))))))))
(describe "completion-ranking-stage-count-tests"
  ;; Retained: the instrumented fixture checks the number of matching calls.
  (it "computes each candidate match stage once and preserves ranking"
    (let ((prefix "git")
          (candidates
            (list (nshell.domain.completion:make-candidate "github")
                  (nshell.domain.completion:make-candidate "git")
                  (nshell.domain.completion:make-candidate "GitHub")
                  (nshell.domain.completion:make-candidate "xxgitxx")
                  (nshell.domain.completion:make-candidate "gxxixt")
                  (nshell.domain.completion:make-candidate "none")))
          (stage-calls 0))
      (with-rebound-function
          (nshell.domain.completion::%candidate-match-stage
           (lambda (prefix text)
             (incf stage-calls)
             (funcall original-function prefix text)))
        (let* ((ranked
                 (nshell.domain.completion::%rank-candidates prefix candidates))
               (texts
                 (mapcar (function nshell.domain.completion:candidate-text) ranked)))
          (expect (length candidates) :to-equal stage-calls)
          (expect (list "git" "github") :to-equal texts)))))
)
