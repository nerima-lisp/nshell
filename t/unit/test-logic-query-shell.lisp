(in-package #:nshell/test)

;;; (?- ...) in the S-expression evaluator: the facts of a running shell.

(defun %query-evaluate (context source)
  (nshell.application:evaluate-reader-result-in-context
   context (first (nshell.domain.parsing:read-submission source :reader-context :sexp))))

(defun %query-test-context ()
  (let* ((kb (nshell.domain.completion:make-empty-knowledge-base))
         (context (make-test-shell-context :knowledge-base kb))
         (history (nshell.application:shell-context-history context)))
    (nshell.domain.completion:kb-add-command
     kb "tar" :flags '("-x" "-c" "-f")
              :option-descriptions '(("-x" "extract") ("-c" "create"))
              :subcommands '("sub"))
    (history-kit:history-add history "make test")
    (history-kit:history-add history "ls")
    (history-kit:history-add history "make lint")
    context))

(describe "logic-query-in-the-shell"
  (it "answers a query on the history as records"
    (let ((context (%query-test-context)))
      (expect '("make lint" "make test")
              :to-equal (sort (mapcar (lambda (record) (getf record :cmd))
                                      (%query-evaluate
                                       context
                                       "(?- (history ?cmd :cwd ?dir) (prefix ?cmd \"make\"))"))
                              #'string<))))

  (it "answers a query on the completion facts and pipes it into the value stages"
    (let ((context (%query-test-context)))
      (expect '((:f "-c" :d "create") (:f "-x" :d "extract"))
              :to-equal (sort (copy-list
                               (%query-evaluate
                                context "(?- (has-flag tar ?f) (describes tar ?f ?d))"))
                              #'string< :key (lambda (record) (getf record :f))))
      (expect '((:f "-c" :d "create"))
              :to-equal (%query-evaluate
                         context
                         "(-> (?- (has-flag tar ?f) (describes tar ?f ?d)) (where (= :d \"create\")) (select :f :d))"))
      (expect (list "tar") :to-equal
              (mapcar (lambda (record) (getf record :c))
                      (%query-evaluate context "(?- (command-registered ?c))")))))

  (it "reads the jobs of the shell"
    (expect '() :to-equal (%query-evaluate (%query-test-context) "(?- (job ?id ?state ?pid ?cmd))")))

  (it "changes nothing when it runs, and refuses a goal that would"
    (let* ((context (%query-test-context))
           (history (nshell.application:shell-context-history context))
           (before (length (history-kit:history-entries history))))
      (host-kit:with-temporary-directory (directory)
        (let ((marker (namestring (merge-pathnames "marker" directory))))
          (dolist (source (list (format nil "(?- (shell \"touch ~a\"))" marker)
                                (format nil "(?- (run ~s))" marker)
                                "(?- (assert (has-flag evil \"-z\")))"
                                "(?- (retract (has-flag tar \"-x\")))"
                                "(?- (history ?c :cwd ?_) (halt))"
                                "(?- (call (history ?c :cwd ?_)))"
                                "(?- (findall ?x (history ?x :cwd ?_) ?l))"))
            (expect (list source t)
                    :to-equal (list source
                                    (handler-case (progn (%query-evaluate context source) nil)
                                      (nshell.feature.kb:logic-query-error () t)))))
          (expect nil :to-be (probe-file marker))))
      (%query-evaluate context "(?- (history ?c :cwd ?_))")
      (expect before :to-equal (length (history-kit:history-entries history)))
      (expect nil :to-be (nshell.domain.completion:kb-command-present-p
                          (nshell.application:shell-context-knowledge-base context) "evil"))
      (expect 3 :to-equal (length (nshell.domain.completion:kb-query-rows
                                   (nshell.application:shell-context-knowledge-base context)
                                   "has-flag")))))

  (it "signals a malformed query as an error and an empty one too"
    (let ((context (%query-test-context)))
      (dolist (source '("(?-)" "(?- history)" "(?- (history ?a ?b))" "(?- (history ?c :nope ?x))"))
        (expect (list source t)
                :to-equal (list source
                                (handler-case (progn (%query-evaluate context source) nil)
                                  (nshell.feature.kb:logic-query-error () t)))))))

  (it "stops with E_QUERY_LIMIT, and returns no records, when a budget runs out"
    (let ((context (%query-test-context)))
      (dolist (budget '((nshell.feature.kb:*classify-max-inferences* 2)
                        (nshell.feature.kb:*classify-deadline-seconds* 0)))
        (progv (list (first budget)) (list (second budget))
          (let ((condition
                  (handler-case (progn (%query-evaluate
                                        context
                                        "(?- (history ?a :cwd ?_) (history ?b :cwd ?_) (history ?c :cwd ?_))")
                                       nil)
                    (nshell.application:query-limit-exceeded (condition) condition))))
            (expect (list (first budget) t)
                    :to-equal (list (first budget) (and condition t)))
            (expect "E_QUERY_LIMIT"
                    :to-equal (nshell.domain.error-codes:condition-error-code condition)))))))
)
