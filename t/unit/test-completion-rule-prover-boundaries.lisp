(in-package #:nshell/test)

(cl-prolog-kit:define-foreign-predicate (test-builtin-true)
    (rulebase environment depth emit)
  (declare (ignore rulebase depth))
  (funcall emit environment))

(cl-prolog-kit:define-foreign-predicate (test-builtin-string= a b)
    (rulebase environment depth emit)
  (declare (ignore rulebase depth))
  (when (and (stringp a) (stringp b) (string= a b))
    (funcall emit environment)))

(describe "completion-rules-tests"
  ;; Retained: pins the literal a/a and a/b inputs, where test-builtin-true yields one solution and test-builtin-string= yields one solution for equal arguments and zero for unequal ones; the generated property checks generated equality pairs through the same foreign predicate.
  (it "foreign-predicate-resolves-as-top-level-goal"
    (let ((kb (make-empty-rule-kb)))
      (expect 1 :to-equal (length (nshell.domain.completion:prove-all kb '(test-builtin-true))))
      (expect 1 :to-equal (length (nshell.domain.completion:prove-all kb '(test-builtin-string= "a" "a"))))
      (expect 0 :to-equal (length (nshell.domain.completion:prove-all kb '(test-builtin-string= "a" "b"))))))
  ;; Retained: this example exercises rule-data.lisp, which coverage.lisp excludes from its per-file expression coverage, so the required comparison is unavailable.
  (it "fact-only-resolution"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
        kb
        (nshell.domain.completion:make-fact
          :predicate
          'completes
          :args
          '("ls" "--help")))
      (expect
        1
        :to-equal
        (length (nshell.domain.completion:prove-all kb '(completes "ls" "--help"))))))
  ;; Retained: this example exercises rule-data.lisp, which coverage.lisp excludes from its per-file expression coverage, so the required comparison is unavailable.
  (it
    "rule-completion-projects-solution-values-through-candidates"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact
        :predicate 'nshell.domain.completion::completes
        :args '("git" "status")))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact
        :predicate 'nshell.domain.completion::describes
        :args '("git" "version control")))
      (let ((candidates (nshell.domain.completion:rule-complete kb "gi")))
        (expect 1 :to-equal (length candidates))
        (expect "git"
                :to-equal
                (nshell.domain.completion:candidate-text (first candidates)))
        (expect "version control"
                :to-equal
                (nshell.domain.completion:candidate-description
                 (first candidates))))))
  ;; Retained: this example exercises rule-data.lisp, which coverage.lisp excludes from its per-file expression coverage, so the required comparison is unavailable.
  (it
    "variable-binding-extraction"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
        kb
        (nshell.domain.completion:make-fact
          :predicate
          'completes
          :args
          '("ls" "--help")))
      (let ((solutions
            (nshell.domain.completion:prove-all kb '(completes ?command "--help"))))
        (expect 1 :to-equal (length solutions))
        (expect "ls" :to-equal (solution-binding '?command (first solutions))))))
  ;; Retained: this example exercises rule-data.lisp, which coverage.lisp excludes from its per-file expression coverage, so the required comparison is unavailable.
  (it
    "rule-with-conjunction-resolves"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
        kb
        (nshell.domain.completion:make-fact :predicate 'command-is :args '("git" "git")))
      (nshell.domain.completion:assert-fact!
        kb
        (nshell.domain.completion:make-fact
          :predicate
          'has-flag
          :args
          '("git" "--help")))
      (nshell.domain.completion:assert-rule!
        kb
        (nshell.domain.completion:make-rule
          :head
          '(documented-command ?cmd)
          :body
          '((command-is ?cmd "git") (has-flag ?cmd "--help"))))
      (expect
        1
        :to-equal
        (length (nshell.domain.completion:prove-all kb '(documented-command "git"))))))
  ;; Retained: this example exercises rule-data.lisp, which coverage.lisp excludes from its per-file expression coverage, so the required comparison is unavailable.
  (it
    "rule-with-one-body-goal-resolves"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
        kb
        (nshell.domain.completion:make-fact :predicate 'command-is :args '("cd" "cd")))
      (nshell.domain.completion:assert-rule!
        kb
        (nshell.domain.completion:make-rule
          :head
          '(suggests-dir ?input)
          :body
          '((command-is ?input "cd"))))
      (expect
        1
        :to-equal
        (length (nshell.domain.completion:prove-all kb '(suggests-dir "cd"))))))
  ;; Retained: this example exercises rule-data.lisp, which coverage.lisp excludes from its per-file expression coverage, so the required comparison is unavailable.
  (it "foreign-predicate-resolves-as-rule-body-subgoal"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact :predicate 'command-is :args '("cd" "cd")))
      (nshell.domain.completion:assert-rule!
       kb
       (nshell.domain.completion:make-rule :head '(suggests-dir ?input)
                                            :body '((command-is ?input "cd") (test-builtin-true))))
      (expect 1 :to-equal (length (nshell.domain.completion:prove-all kb '(suggests-dir "cd"))))))

  ;; Retained: this checks constructor and package visibility boundaries.
  (it
    "rule-knowledge-base-constructor-is-internal-boundary"
    (assert-package-function-boundaries
      :package
      "NSHELL.DOMAIN.COMPLETION"
      :present
      (nshell.domain.completion::%make-rule-knowledge-base)
      :absent
      (nshell.domain.completion::make-rule-knowledge-base
        nshell.domain.completion::knowledge-base-commands))
    (expect
      (nshell.domain.completion::rule-knowledge-base-p
        (nshell.domain.completion::%make-rule-knowledge-base))
      :to-be-truthy))
  ;; Retained: the fixed invalid-type and package-boundary checks remain separate from the property.
  (it
    "fact-and-rule-constructors-validate-domain-values"
    (assert-package-function-boundaries
      :package
      "NSHELL.DOMAIN.COMPLETION"
      :present
      (nshell.domain.completion:make-fact
        nshell.domain.completion:make-rule
        nshell.domain.completion::%allocate-fact
        nshell.domain.completion::%allocate-rule)
      :absent
      (nshell.domain.completion::copy-fact nshell.domain.completion::copy-rule))
    (expect
      (lambda ()
        (nshell.domain.completion:make-fact
          :predicate
          "completes"
          :args
          '("ls" "--help")))
      :to-throw
      'type-error)
    (expect
      (lambda ()
        (nshell.domain.completion:make-fact :predicate 'completes :args "ls"))
      :to-throw
      'type-error)
    (expect
      (lambda ()
        (nshell.domain.completion:make-rule :head "bad" :body '()))
      :to-throw
      'type-error)
    (expect
      (lambda ()
        (nshell.domain.completion:make-rule :head '(suggests-dir ?input) :body "bad"))
      :to-throw
      'type-error)
    (let* ((args (list "ls" "--help"))
           (head (list 'suggests-dir '?input))
           (body (list '(command-is ?input "cd")))
           (fact (nshell.domain.completion:make-fact :predicate 'completes :args args))
           (rule (nshell.domain.completion:make-rule :head head :body body)))
      (setf (first args) "git")
      (setf (first head) 'changed)
      (setf (first body) '(changed ?input))
      (expect '("ls" "--help") :to-equal (nshell.domain.completion::fact-args fact))
      (expect
        '(suggests-dir ?input)
        :to-equal
        (nshell.domain.completion::rule-head rule))
      (expect
        '((command-is ?input "cd"))
        :to-equal
        (nshell.domain.completion::rule-body rule))))
  ;; Retained: this spy checks the actual arguments of description queries.
  (it "rule-completion-does-not-query-descriptions-for-prefix-mismatches"
    "Description queries receive only values that survive prefix filtering."
    (let ((kb (make-empty-rule-kb))
          (description-queries nil)
          (original-prove-rulebase
            (symbol-function 'nshell.domain.completion::%prove-rulebase)))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact
        :predicate 'nshell.domain.completion::completes
        :args '("tool" "--match")))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact
        :predicate 'nshell.domain.completion::completes
        :args '("tool" "--other")))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact
        :predicate 'nshell.domain.completion::describes
        :args '("--match" "matching option")))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact
        :predicate 'nshell.domain.completion::describes
        :args '("--other" "other option")))
      (with-temporary-function
          ('nshell.domain.completion::%prove-rulebase
           (lambda (rulebase goal &optional bindings max-depth)
             (let ((subgoals
                     (if (and (consp goal) (consp (first goal)))
                         goal
                         (list goal))))
               (when (some (lambda (subgoal)
                             (and (consp subgoal)
                                  (eq (first subgoal)
                                      'nshell.domain.completion::describes)))
                           subgoals)
                 (push (copy-tree subgoals) description-queries)))
             (funcall original-prove-rulebase rulebase goal bindings max-depth)))
        (let ((candidates
                (nshell.domain.completion:complete kb "tool --mat")))
          (expect '("--match") :to-equal (completion-texts candidates))
          (expect "matching option"
                  :to-equal
                  (nshell.domain.completion:candidate-description
                   (first candidates)))
          (expect 1 :to-equal (length description-queries))
          (expect '("--match")
                  :to-equal
                  (third
                   (find-if (lambda (goal)
                              (and (consp goal)
                                   (eq (first goal)
                                       'nshell.domain.completion::member)))
                            (first description-queries))))))))
  ;; Retained: this checks the package boundary for projection helpers.
  (it
    "rule-solution-projections-are-internal-boundaries"
    (assert-package-function-boundaries
      :package
      "NSHELL.DOMAIN.COMPLETION"
      :present
      (nshell.domain.completion::%rule-solution-value
        nshell.domain.completion::%completion-descriptions
        nshell.domain.completion::%candidates-from-rule-solutions)
      :absent
      (nshell.domain.completion::solution-value
        nshell.domain.completion::first-solution-value
        nshell.domain.completion::completion-description
        nshell.domain.completion::%first-rule-solution-value
        nshell.domain.completion::%completion-description
        nshell.domain.completion::candidates-from-rule-solutions
        nshell.domain.completion::make-rule-solution-binding-projection
        nshell.domain.completion::make-rule-solution-set-projection
        nshell.domain.completion::project-rule-solution-binding
        nshell.domain.completion::project-rule-solution-set
        nshell.domain.completion::rule-solution-binding-projection-value
        nshell.domain.completion::rule-solution-binding-projection-present-p
        nshell.domain.completion::rule-solution-set-projection-first-solution
        nshell.domain.completion::%make-rule-solution-binding-projection
        nshell.domain.completion::%make-rule-solution-set-projection
        nshell.domain.completion::%project-rule-solution-binding
        nshell.domain.completion::%project-rule-solution-set
        nshell.domain.completion::%rule-solution-binding-projection-value
        nshell.domain.completion::%rule-solution-binding-projection-present-p
        nshell.domain.completion::%rule-solution-set-projection-first-solution)))
  ;; Retained: this checks rulebase cache identity and invalidation.
  (it
    "compiled rulebase is reused until the knowledge base changes"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
        kb
        (nshell.domain.completion:make-fact
          :predicate
          'completes
          :args
          '("git" "status")))
      (let ((initial (nshell.domain.completion:completion-rulebase kb)))
        (expect
          (eq initial (nshell.domain.completion:completion-rulebase kb))
          :to-be-truthy)
        (expect
          1
          :to-equal
          (length
            (nshell.domain.completion::%prove-rulebase
              initial
              '(completes ?command "status"))))
        (nshell.domain.completion:assert-fact!
          kb
          (nshell.domain.completion:make-fact
            :predicate
            'completes
            :args
            '("git" "branch")))
        (let ((after-fact (nshell.domain.completion:completion-rulebase kb)))
          (expect (not (eq initial after-fact)) :to-be-truthy)
          (expect
            (eq after-fact (nshell.domain.completion:completion-rulebase kb))
            :to-be-truthy)
          (expect
            2
            :to-equal
            (length
              (nshell.domain.completion::%prove-rulebase
                after-fact
                '(completes "git" ?completion))))
          (nshell.domain.completion:assert-rule!
            kb
            (nshell.domain.completion:make-rule
              :head
              '(documented ?command ?completion)
              :body
              '((completes ?command ?completion))))
          (let ((after-rule (nshell.domain.completion:completion-rulebase kb)))
            (expect (not (eq after-fact after-rule)) :to-be-truthy)
            (expect
              (eq after-rule (nshell.domain.completion:completion-rulebase kb))
              :to-be-truthy)
            (expect
              2
              :to-equal
              (length
                (nshell.domain.completion::%prove-rulebase
                  after-rule
                  '(documented "git" ?completion)))))))))
  ;; Retained: this checks the package boundary for spec builders.
  (it
    "rule-data-spec-builders-are-internal-boundaries"
    (assert-package-function-boundaries
      :package
      "NSHELL.DOMAIN.COMPLETION"
      :present
      (nshell.domain.completion::%make-fact-from-spec
        nshell.domain.completion::%make-rule-from-spec)
      :absent
      (nshell.domain.completion::project-fact-spec
        nshell.domain.completion::project-rule-spec
        nshell.domain.completion::proof-goal-sequence-from-goals
        nshell.domain.completion::project-proof-goal
        nshell.domain.completion::fact-spec-predicate
        nshell.domain.completion::fact-spec-args
        nshell.domain.completion::rule-spec-head
        nshell.domain.completion::rule-spec-body
        nshell.domain.completion::next-proof-goal
        nshell.domain.completion::remaining-proof-goals
        nshell.domain.completion::goal-predicate
        nshell.domain.completion::goal-arguments
        nshell.domain.completion::make-fact-from-spec
        nshell.domain.completion::make-rule-from-spec
        nshell.domain.completion::make-proof-search))))

;; Property: foreign string equality succeeds exactly when its arguments agree.
(describe "completion-foreign-predicate-properties"
  (it "resolves generated string equality goals"
    (check-property (:trials 50)
        ((word (gen-shell-word)) (candidate (gen-shell-word)))
      (let ((kb (make-empty-rule-kb))
            (other (if (string= word candidate)
                       (concatenate 'string word "x")
                       candidate)))
        (and (= 1 (length (nshell.domain.completion:prove-all
                           kb (list 'test-builtin-string= word word))))
             (null (nshell.domain.completion:prove-all
                    kb (list 'test-builtin-string= word other))))))))

;; Property: a rule projects every matching fact into a solution binding.
(progn
(defun %rule-projection-property (word other)
  (let ((kb (make-empty-rule-kb)))
    (dolist (value (list word other))
      (nshell.domain.completion:assert-fact!
       kb (nshell.domain.completion:make-fact :predicate 'git-subcommand
                                              :args (list value))))
    (nshell.domain.completion:assert-rule!
     kb (nshell.domain.completion:make-rule
         :head '(completes "git" ?sub) :body '((git-subcommand ?sub))))
    (let* ((solutions (nshell.domain.completion:prove-all
                       kb '(completes "git" ?sub)))
           (values (mapcar (lambda (solution) (solution-binding '?sub solution))
                           solutions)))
      (and (= 2 (length values))
           (member word values :test #'string=)
           (member other values :test #'string=)))))
(describe "completion-rule-projection-properties"
  ;; Regression input for the rule-projection property.
  (it
    "rule-disjunction-via-multiple-rules"
    (expect (%rule-projection-property "add" "commit") :to-be-truthy))
  (it "projects distinct generated facts through a rule"
    (check-property (:trials 50)
        ((word (gen-shell-word)) (candidate (gen-shell-word)))
      (%rule-projection-property
       word
       (if (string= word candidate) (concatenate (quote string) word "x") candidate))))))

;; Property: a true foreign subgoal preserves the bindings from a fact.
;; Complements the retained cd/cd foreign-subgoal example with generated inputs.
(describe "completion-foreign-rule-properties"
  (it "preserves generated values through a foreign subgoal"
    (check-property (:trials 50)
        ((word (gen-shell-word)))
      (let ((kb (make-empty-rule-kb)))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact :predicate 'command-is
                                                :args (list word word)))
        (nshell.domain.completion:assert-rule!
         kb (nshell.domain.completion:make-rule
             :head '(suggests-dir ?input)
             :body (list (list 'command-is '?input word)
                         '(test-builtin-true))))
        (let ((solutions (nshell.domain.completion:prove-all
                          kb '(suggests-dir ?input))))
          (and (= 1 (length solutions))
               (string= word (solution-binding '?input (first solutions)))
               (= 1 (length (nshell.domain.completion:prove-all
                             kb (list 'suggests-dir word))))))))))

;; Property: a conjunctive rule requires matching facts for both subgoals.
;; Complements the retained git/--help conjunction example with generated inputs.
(describe "completion-conjunctive-rule-properties"
  (it "joins generated facts on the shared command"
    (check-property (:trials 50)
        ((word (gen-shell-word)))
      (let ((kb (make-empty-rule-kb))
            (other (concatenate 'string word "x")))
        (dolist (value (list word other))
          (nshell.domain.completion:assert-fact!
           kb (nshell.domain.completion:make-fact :predicate 'command-is
                                                  :args (list value word))))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact :predicate 'has-flag
                                                :args (list word "--help")))
        (nshell.domain.completion:assert-rule!
         kb (nshell.domain.completion:make-rule
             :head '(documented-command ?cmd)
             :body (list (list 'command-is '?cmd word)
                         '(has-flag ?cmd "--help"))))
        (let ((solutions (nshell.domain.completion:prove-all
                          kb '(documented-command ?cmd))))
          (and (= 1 (length solutions))
               (string= word (solution-binding '?cmd (first solutions)))
               (= 1 (length (nshell.domain.completion:prove-all
                             kb (list 'documented-command word))))))))))

;; Property: a one-goal rule resolves an asserted pair with the same value.
;; Complements the retained cd/cd one-goal example with generated shell words.
(describe "completion-single-rule-properties"
  (it "proves generated facts through one rule goal"
    (check-property (:trials 50)
        ((word (gen-shell-word)))
      (let ((kb (make-empty-rule-kb)))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact :predicate 'command-is
                                                :args (list word word)))
        (nshell.domain.completion:assert-rule!
         kb (nshell.domain.completion:make-rule
             :head '(suggests-dir ?input)
             :body (list (list 'command-is '?input word))))
        (= 1 (length (nshell.domain.completion:prove-all
                      kb (list 'suggests-dir word))))))))

;; Property: rule completion projects matching command text and its description.
;; Complements the retained git projection example with generated command and description pairs.
(describe "completion-rule-candidate-properties"
  (it "projects generated command facts and descriptions"
    (check-property (:trials 50)
        ((command (gen-shell-variable-name))
         (description (gen-prompt-text :min-length 1 :max-length 24)))
      (let ((kb (make-empty-rule-kb)))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact
             :predicate 'nshell.domain.completion::completes
             :args (list command "status")))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact
             :predicate 'nshell.domain.completion::describes
             :args (list command description)))
        (let ((candidates (nshell.domain.completion:rule-complete
                           kb (subseq command 0 (min 2 (length command))))))
          (and (= 1 (length candidates))
               (string= command (nshell.domain.completion:candidate-text
                                 (first candidates)))
               (equal description (nshell.domain.completion:candidate-description
                                   (first candidates)))))))))

;; Property: a first-position variable retrieves its asserted fact value.
;; Complements the retained ls/--help binding example with generated first-position bindings.
(describe "completion-first-binding-properties"
  (it "extracts generated first-position fact bindings"
    (check-property (:trials 50)
        ((command (gen-shell-word)))
      (let ((kb (make-empty-rule-kb)))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact
             :predicate 'completes :args (list command "--help")))
        (let ((solutions (nshell.domain.completion:prove-all
                          kb '(completes ?command "--help"))))
          (and (= 1 (length solutions))
               (string= command
                        (solution-binding '?command (first solutions)))))))))

;; Property: constructor input list mutation does not change subsequent proofs.
(describe "completion-rule-constructor-copy-properties"
  (it "preserves generated facts and rules after their inputs change"
    (check-property (:trials 50)
        ((word (gen-shell-word)))
      (let* ((kb (make-empty-rule-kb))
             (args (list word word))
             (head (list 'suggests-dir '?input))
             (body (list (list 'command-is '?input word)))
             (fact (nshell.domain.completion:make-fact
                    :predicate 'command-is :args args))
             (rule (nshell.domain.completion:make-rule :head head :body body)))
        (setf (first args) "changed")
        (setf (first head) 'changed)
        (setf (first body) '(changed ?input))
        (nshell.domain.completion:assert-fact! kb fact)
        (nshell.domain.completion:assert-rule! kb rule)
        (= 1 (length (nshell.domain.completion:prove-all
                      kb (list 'suggests-dir word))))))))

(describe "subcommand description queries"
  (it "queries matching subcommand descriptions once"
    (let ((kb (make-empty-rule-kb))
          (queries nil)
          (original (symbol-function 'nshell.domain.completion::%prove-rulebase)))
      (dolist (fact '((nshell.domain.completion::completes "tool" "match")
                      (nshell.domain.completion::completes "tool" "other")
                      (nshell.domain.completion::describes-subcommand "tool" "match" "matching command")))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact :predicate (first fact) :args (rest fact))))
      (with-temporary-function
          ('nshell.domain.completion::%prove-rulebase
           (lambda (rulebase goal &optional bindings max-depth)
             (when (and (listp goal)
                        (some (lambda (item)
                                (and (consp item)
                                     (eq (first item) 'nshell.domain.completion::describes-subcommand)))
                              goal))
               (push (copy-tree goal) queries))
             (funcall original rulebase goal bindings max-depth)))
        (let ((candidates (nshell.domain.completion:complete kb "tool mat")))
          (expect '("match") :to-equal (completion-texts candidates))
          (expect "matching command" :to-equal
                  (nshell.domain.completion:candidate-description (first candidates)))
          (expect 1 :to-equal (length queries))
          (expect '("match") :to-equal (third (first (first queries)))))))))
