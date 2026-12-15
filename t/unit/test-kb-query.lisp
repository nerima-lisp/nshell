(in-package #:nshell/test)

;;; The logic query engine (proposal/06 F): goals over read-only fact sources,
;;; run under the P1-5 inference and deadline budgets.

(defvar *query-reads* nil "Names of the fact sources a test query forced.")

(defun %query-source (name rows)
  (nshell.feature.kb:make-query-source
   :name name
   :rows (lambda () (push name *query-reads*) rows)))

(defun %history-source (&optional (rows '(("make test" "/a" 1 10)
                                          ("make build" "/b" 0 20)
                                          ("ls" "/a" 0 1)
                                          ("make lint" "/a" 2 5))))
  (%query-source "history" rows))

(defun %job-source ()
  (%query-source "job"
                 '((1 "running" 100 "sleep 9") (2 "stopped" 101 "vim"))))

(defun %flag-sources ()
  (list (%query-source "has-flag" '(("tar" "-x") ("tar" "-c") ("ls" "-l")))
        (%query-source "describes"
                       '(("tar" "-x" "extract") ("tar" "-c" "create")))))

(defun %run-query (goals sources &rest options)
  (let ((*query-reads* nil))
    (apply #'nshell.feature.kb:run-logic-query goals :sources sources options)))

(defun %query-error-p (goals sources)
  (handler-case (progn (%run-query goals sources) nil)
    (nshell.feature.kb:logic-query-error () t)))

(describe "kb-logic-query"
  (it "answers positional goals as records keyed by the variable names"
    (expect '((:cmd "ls" :dir "/a"))
            :to-equal (%run-query '((history ?cmd ?dir 0 ?_) (= ?cmd "ls"))
                                  (list (%history-source)))))

  (it "joins the facts of several sources in the order they prove"
    (expect '((:f "-x" :d "extract") (:f "-c" :d "create"))
            :to-equal (%run-query '((has-flag tar ?f) (describes tar ?f ?d))
                                  (%flag-sources))))

  (it "filters with the comparison and string conditions"
    (let ((sources (list (%history-source))))
      (expect '((:cmd "make test" :s 1) (:cmd "make lint" :s 2))
              :to-equal (%run-query '((history ?cmd ?_ ?s ?_) (/= ?s 0) (prefix ?cmd "make"))
                                    sources))
      (expect '((:cmd "make build"))
              :to-equal (%run-query '((history ?cmd ?_ ?_ ?_) (suffix ?cmd "build")) sources))
      (expect '((:cmd "ls" :d 1))
              :to-equal (%run-query '((history ?cmd ?_ ?_ ?d) (contains ?cmd "s") (< ?d 2))
                                    sources))
      (expect '((:cmd "make test" :s 1 :d 10))
              :to-equal (%run-query '((history ?cmd ?_ ?s ?d) (>= ?d 10) (<= ?s 1) (> ?s 0))
                                    sources))))

  (it "reads the keyword spelling as positional arguments"
    (let ((sources (list (%history-source))))
      (expect '((:cmd "make test" :dir "/a" :s 1) (:cmd "make lint" :dir "/a" :s 2))
              :to-equal (%run-query '((history ?cmd :cwd ?dir :status ?s) (/= ?s 0)
                                      (= ?dir "/a"))
                                    sources))
      (expect (%run-query '((history ?cmd ?dir ?s ?d)) sources)
              :to-equal (%run-query '((history ?cmd :cwd ?dir :status ?s :duration-ms ?d))
                                    sources))))

  (it "rejects a keyword that names no column, repeats a column or has no value"
    (let ((sources (list (%history-source))))
      (expect t :to-be (%query-error-p '((history ?c :nope ?x)) sources))
      (expect t :to-be (%query-error-p '((history ?c :cwd ?a :cwd ?b)) sources))
      (expect t :to-be (%query-error-p '((history ?c :input ?x)) sources))
      (expect t :to-be (%query-error-p '((history ?c :cwd)) sources))
      (expect t :to-be (%query-error-p '((history ?a ?b ?c ?d ?e)) sources))
      (expect t :to-be (%query-error-p '((history ?a ?b)) sources))))

  (it "drops a record that repeats an earlier one exactly"
    (expect '((:d "/a") (:d "/b"))
            :to-equal (%run-query '((history ?_ :cwd ?d) (/= ?d "none"))
                                  (list (%history-source '(("make a" "/a" 0 1) ("make a" "/a" 0 2)
                                                           ("make b" "/b" 0 3)))))))

  (it "returns nil for a variable no goal binds"
    (expect '((:x nil :y nil)) :to-equal (%run-query '((= ?x ?y)) '())))

  (it "treats a bare symbol as a lower-case string and keeps ?_ anonymous"
    (expect '((:d "extract"))
            :to-equal (%run-query '((describes tar ?_ ?d) (= ?d "extract")) (%flag-sources)))
    (expect '((:n 2)) :to-equal (%run-query '((job ?_ ?_ ?_ ?_) (= ?n 2)) (list (%job-source)))))

  (it "stops after LIMIT records"
    (expect '((:cmd "make test"))
            :to-equal (%run-query '((history ?cmd ?_ ?_ ?_) (prefix ?cmd "make"))
                                  (list (%history-source)) :limit 1)))

  (it "reads only the sources a goal names"
    (%run-query '((job ?i ?s ?p ?c)) (list (%history-source) (%job-source)))
    (let ((*query-reads* nil))
      (nshell.feature.kb:run-logic-query '((job ?i ?s ?p ?c))
                                         :sources (list (%history-source) (%job-source)))
      (expect '("job") :to-equal *query-reads*)))

  (it "rejects a predicate outside the allow list before it reads any source"
    (dolist (goal '((shell "rm -rf /") (findall ?x (history ?x ?c ?s ?d) ?l) (assert (history 1 2 3 4))
                    (retract (history ?a ?b ?c ?d)) (call (history ?a ?b ?c ?d))
                    (consult "x.pl") (open "x" write ?s) (halt) (is ?x 1) (not (= 1 2))
                    (nope ?x) (history-nope ?x)))
      (let ((*query-reads* nil))
        (expect (list goal t)
                :to-equal (list goal (%query-error-p (list goal) (list (%history-source)))))
        (expect (list goal nil) :to-equal (list goal (and *query-reads* t))))))

  (it "rejects a goal that is not a flat predicate call over plain terms"
    (let ((sources (list (%history-source))))
      (dolist (goals '(() (history) (?x) ("x") ((= ?x (1 2))) ((= ?x :a)) ((= ?x nil))
                       ((= ?x t)) ((= ?x #\a)) ((= ?x)) ((= ?x ?y ?z)) ((< ?x "a" ))
                       ((history ?c ?d ?s ?m) . ?tail)))
        (expect (list goals t)
                :to-equal (list goals (handler-case
                                          (progn (%run-query goals sources) nil)
                                        (nshell.feature.kb:logic-query-error () t)
                                        (error () :other)))))))

  (it "reports a condition that cannot be evaluated as a query error"
    (expect t :to-be (%query-error-p '((< ?x 3)) '()))
    (expect t :to-be (%query-error-p '((history ?c ?d ?s ?m) (< ?c 3)) (list (%history-source)))))

  (it "signals the limit error, and returns no partial records, when the inference budget runs out"
    (let ((rows (loop for index below 500 collect (list (format nil "make ~d" index) "/a" 0 1))))
      (expect (handler-case
                  (let ((nshell.feature.kb:*classify-max-inferences* 50))
                    (%run-query '((history ?c ?d ?s ?m) (history ?c2 ?d2 ?s2 ?m2))
                                (list (%history-source rows))))
                (nshell.feature.kb:logic-query-limit-error (condition)
                  (nshell.feature.kb:logic-query-limit-error-reason condition)))
              :to-be :inferences)
      (expect 500 :to-equal
              (length (%run-query '((history ?c ?d ?s ?m)) (list (%history-source rows)))))))

  (it "signals the limit error when the wall-clock deadline passes"
    (let ((rows (loop for index below 2000 collect (list (format nil "make ~d" index) "/a" 0 1))))
      (expect (handler-case
                  (let ((nshell.feature.kb:*classify-deadline-seconds* 0))
                    (%run-query '((history ?c ?d ?s ?m) (history ?c2 ?d2 ?s2 ?m2))
                                (list (%history-source rows))))
                (nshell.feature.kb:logic-query-limit-error (condition)
                  (nshell.feature.kb:logic-query-limit-error-reason condition)))
              :to-be :deadline)))

  (it "counts the time a source takes to answer against the wall-clock deadline"
    (let ((slow (nshell.feature.kb:make-query-source
                 :name "history"
                 :rows (lambda () (sleep 1.2) '(("make test" "/a" 1 10))))))
      (expect (handler-case
                  (let ((nshell.feature.kb:*classify-deadline-seconds* 1))
                    (nshell.feature.kb:run-logic-query '((history ?c ?d ?s ?m))
                                                       :sources (list slow))
                    :answered)
                (nshell.feature.kb:logic-query-limit-error (condition)
                  (nshell.feature.kb:logic-query-limit-error-reason condition)))
              :to-be :deadline)))

  (it "reserves names starting with ?_ for the anonymous variable"
    (dolist (name '("?_1" "?_a" "?__"))
      (expect (list name t)
              :to-equal (list name
                              (%query-error-p
                               (list (list 'history (intern name) '?cwd '?s '?m))
                               (list (%history-source))))))
    (expect nil :to-equal (nshell.feature.kb:logic-query-valid-p
                           (list (intern "?-") (list 'history '?_1 '?_ '?_ '?_))))
    (expect '((:c "make test") (:c "make build") (:c "ls") (:c "make lint"))
            :to-equal (%run-query '((history ?c ?_ ?_ ?_)) (list (%history-source)))))

  (it "recognises the query form by its head"
    (expect t :to-be (nshell.feature.kb:logic-query-form-p '(?- (history ?c ?d ?s ?m))))
    (expect nil :to-be (nshell.feature.kb:logic-query-form-p '(history ?c)))
    (expect nil :to-be (nshell.feature.kb:logic-query-form-p "?-"))
    (expect nil :to-be (nshell.feature.kb:logic-query-form-p '(?-))))

  (it "validates a query form without reading any source"
    (expect t :to-be (nshell.feature.kb:logic-query-valid-p
                      '(?- (history ?c :cwd ?d) (/= ?c "x"))))
    (expect nil :to-be (nshell.feature.kb:logic-query-valid-p '(?- (shell "x"))))
    (expect nil :to-be (nshell.feature.kb:logic-query-valid-p '(?- (job ?a ?b))))
    (expect nil :to-be (nshell.feature.kb:logic-query-valid-p '(?-)))
    (expect nil :to-be (nshell.feature.kb:logic-query-valid-p '(history ?c)))))
