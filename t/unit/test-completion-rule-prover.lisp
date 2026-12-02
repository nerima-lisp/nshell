(in-package #:nshell/test)

(describe "completion-rules-tests"
  ;; Retained: this checks the package boundary for internal helper symbols.
  (it "rule-prover-helpers-are-internal-boundaries"
    (expect (fboundp 'nshell.domain.completion::%make-rule-from-spec) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::make-proof-search) :to-be-falsy))

  ;; Retained: the empty binding shape is a fixed foreign-predicate boundary.
  (it "builtin-predicate-succeeds-without-bindings"
    (let ((solutions
            (nshell.domain.completion:prove-all
             (make-empty-rule-kb)
             '(test-builtin-true))))
      (expect 1 :to-equal (length solutions))
      (expect (first solutions) :to-be-null)))

  ;; Retained: this covers a collision between a fact and a foreign predicate.
  (it "builtin-predicate-is-authoritative-over-a-colliding-fact"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact :predicate 'test-builtin-true :args '()))
      (expect 1 :to-equal (length (nshell.domain.completion:prove-all kb '(test-builtin-true))))))

  ;; Retained: this cyclic unification is a termination regression.
  (it "occurs-check-prevents-infinite-loops"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact :predicate 'recursive :args '(?x (wrap ?x))))
      (expect (nshell.domain.completion:prove-all kb '(recursive ?x ?x)) :to-be-null)))

  ;; Retained: this recursive loop checks the specific search-depth boundary.
  (it "recursive-rule-search-is-depth-bounded"
    "Recursive completion rules must not hang the interactive proof engine."
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-rule!
       kb
       (nshell.domain.completion:make-rule :head '(loops ?x)
                                            :body '((loops ?x))))
      (expect (nshell.domain.completion:prove-all kb '(loops "git") :max-depth 4) :to-be-null)))

  ;; Retained: this spy checks description calls and a malformed solution.
  (it "rule-completion-defers-filtered-descriptions"
    "Prefix filtering must precede description evaluation."
    (let* ((variable (find-symbol "?COMPLETION"
                                  "NSHELL.DOMAIN.COMPLETION"))
           (description-calls 0)
           (candidates
             (nshell.domain.completion::%candidates-from-rule-solutions
              (list (list (cons variable "git-status"))
                    (list (cons variable "ls"))
                    (list (cons variable 42)))
              variable
              :option
              :prefix "git-"
              :description-fn
              (lambda (value)
                (incf description-calls)
                (format nil "~a description" value)))))
      (expect 1 :to-equal description-calls)
      (expect (list "git-status") :to-equal (completion-texts candidates))
      (expect "git-status description"
              :to-equal
              (nshell.domain.completion:candidate-description (first candidates))))))

;; Property: a ground fact query has one solution and a distinct ground query has none.
;; Only the solution counts are checked; the returned binding is not inspected.
(progn
(defun %fact-query-property (word other)
  (let ((kb (make-empty-rule-kb)))
    (nshell.domain.completion:assert-fact!
     kb (nshell.domain.completion:make-fact :predicate 'completes
                                            :args (list word "--help")))
    (and (= 1 (length (nshell.domain.completion:prove-all
                       kb (list 'completes word "--help"))))
         (null (nshell.domain.completion:prove-all
                kb (list 'completes other "--help"))))))
(describe "completion-rule-fact-properties"
  ;; Regression input for the fact-query property.
  (it "no-solution-for-unsatisfiable-goal"
    (expect (%fact-query-property "ls" "cat") :to-be-truthy))
  (it "proves a fact and rejects a distinct query"
    (check-property (:trials 50)
        ((word (gen-shell-word)))
      (%fact-query-property word (concatenate 'string word "x"))))))

;; Property: repeated query variables unify only equal fact arguments.
(progn
(defun %shared-binding-property (word candidate)
  (let ((kb (make-empty-rule-kb))
        (other (if (string= word candidate)
                   (concatenate 'string word "x")
                   candidate)))
    (nshell.domain.completion:assert-fact!
     kb (nshell.domain.completion:make-fact :predicate 'same
                                            :args (list word word)))
    (nshell.domain.completion:assert-fact!
     kb (nshell.domain.completion:make-fact :predicate 'same
                                            :args (list word other)))
    (let ((solutions (nshell.domain.completion:prove-all
                      kb '(same ?value ?value))))
      (and (= 1 (length solutions))
           (string= word (solution-binding '?value (first solutions)))))))
(describe "completion-rule-variable-properties"
  ;; Regression input for the shared-binding property.
  (it "logic-variable-conversion-preserves-shared-bindings-through-prover"
    (expect (%shared-binding-property "git" "status") :to-be-truthy))
  (it "preserves shared bindings for generated fact arguments"
    (check-property (:trials 50)
        ((word (gen-shell-word)) (candidate (gen-shell-word)))
      (%shared-binding-property word candidate)))))

;; Property: repeated rule applications use independent intermediate bindings.
(progn
(defun %fresh-rule-variable-property (word middle-input end-input)
  (let* ((kb (make-empty-rule-kb))
         (middle (if (string= word middle-input)
                     (concatenate 'string word "-middle")
                     middle-input))
         (end (if (member end-input (list word middle) :test #'string=)
                  (if (string= middle (concatenate 'string word "-end"))
                      (concatenate 'string word "-end-end")
                      (concatenate 'string word "-end"))
                  end-input)))
    (dolist (edge (list (list word middle) (list middle end)))
      (nshell.domain.completion:assert-fact!
       kb (nshell.domain.completion:make-fact :predicate 'edge :args edge)))
    (nshell.domain.completion:assert-rule!
     kb (nshell.domain.completion:make-rule :head '(step ?from ?to)
                                             :body '((edge ?from ?to))))
    (nshell.domain.completion:assert-rule!
     kb (nshell.domain.completion:make-rule
         :head '(two-step ?from ?to)
         :body '((step ?from ?mid) (step ?mid ?to))))
    (let ((solutions (nshell.domain.completion:prove-all
                      kb (list 'two-step word '?target) :max-depth 4)))
      (and (= 1 (length solutions))
           (string= end (solution-binding '?target (first solutions)))))))
(describe "completion-fresh-rule-variable-properties"
  ;; Regression input for the fresh-variable property.
  (it "repeated-rule-expansion-uses-fresh-rule-variables"
    (expect (%fresh-rule-variable-property "git" "commit" "--amend")
            :to-be-truthy))
  (it "finds generated two-step endpoints"
    (check-property (:trials 50)
        ((word (gen-shell-word))
         (middle-input (gen-shell-word))
         (end-input (gen-shell-word)))
      (%fresh-rule-variable-property word middle-input end-input)))))

;; Property: a ground query with a different first argument has no solution.
(describe "completion-unsatisfiable-fact-properties"
  (it "rejects generated mismatched binary facts"
    (check-property (:trials 50)
        ((word (gen-shell-word)) (query (gen-shell-word)))
      (let ((kb (make-empty-rule-kb))
            (different (if (string= word query)
                           (concatenate 'string query "x")
                           query)))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact :predicate 'completes
                                                :args (list word "--help")))
        (null (nshell.domain.completion:prove-all
               kb (list 'completes different "--help")))))))

;; Property: a matching foreign equality subgoal preserves the fact binding.
(progn
(defun %foreign-equality-property (word)
  (let ((kb (make-empty-rule-kb)))
    (nshell.domain.completion:assert-fact!
     kb (nshell.domain.completion:make-fact :predicate 'command-is
                                            :args (list word word)))
    (nshell.domain.completion:assert-fact!
     kb (nshell.domain.completion:make-fact :predicate 'command-is
                                            :args (list (concatenate 'string word "x") word)))
    (nshell.domain.completion:assert-rule!
     kb (nshell.domain.completion:make-rule
         :head '(verified-command ?cmd)
         :body (list (list 'command-is '?cmd word)
                     (list 'test-builtin-string= '?cmd word))))
    (let ((solutions (nshell.domain.completion:prove-all
                      kb '(verified-command ?cmd))))
      (and (= 1 (length solutions))
           (string= word (solution-binding '?cmd (first solutions)))))))
(describe "completion-foreign-equality-rule-properties"
  ;; Regression input for the foreign-equality property.
  (it "builtin-predicate-participates-in-rule-body"
    (expect (%foreign-equality-property "git") :to-be-truthy))
  (it "joins generated facts with foreign equality"
    (check-property (:trials 50)
        ((word (gen-shell-word)))
      (%foreign-equality-property word)))))

;; Property: increasing the proof depth admits later nodes in a finite chain.
(progn
(defun %recursive-depth-property (suffix)
  (let* ((tail (if (zerop suffix) "" (write-to-string suffix)))
         (nodes (mapcar (lambda (name) (concatenate 'string name tail))
                        '("git" "status" "--short" "format")))
         (kb (make-empty-rule-kb)))
    (loop for rest on nodes while (rest rest)
          do (nshell.domain.completion:assert-fact!
              kb (nshell.domain.completion:make-fact
                  :predicate 'edge :args (list (first rest) (second rest)))))
    (nshell.domain.completion:assert-rule!
     kb (nshell.domain.completion:make-rule :head '(reachable ?from ?to)
                                             :body '((edge ?from ?to))))
    (nshell.domain.completion:assert-rule!
     kb (nshell.domain.completion:make-rule
         :head '(reachable ?from ?to)
         :body '((edge ?from ?mid) (reachable ?mid ?to))))
    (flet ((targets (depth)
             (mapcar (lambda (solution) (solution-binding '?target solution))
                     (nshell.domain.completion:prove-all
                      kb (list 'reachable (first nodes) '?target)
                      :max-depth depth))))
      (let ((shallow (targets 1))
            (deep (targets 4)))
        (and (member (second nodes) shallow :test #'string=)
             (not (member (fourth nodes) shallow :test #'string=))
             (member (fourth nodes) deep :test #'string=))))))
(describe "completion-recursive-depth-properties"
  ;; Regression input for the recursive-depth property.
  (it "bounded-recursive-rule-keeps-finite-solutions"
    "Depth limiting still allows useful transitive completion facts within the bound."
    (expect (%recursive-depth-property 0) :to-be-truthy))
  (it "reaches generated chain endpoints only with sufficient depth"
    (check-property (:trials 50)
        ((suffix (gen-in-range 0 9999)))
      (%recursive-depth-property suffix)))))
