(in-package #:nshell.feature.kb)

;;; Logic queries (proposal/06 F): (?- GOAL ...) asks for the facts the shell
;;; knows and answers with one plist per distinct solution.
;;;
;;; A goal is a call of a fact predicate from +QUERY-SOURCE-SHAPES+ or of a
;;; condition from +QUERY-CONDITION-NAMES+.  Nothing else reaches the prover:
;;; a goal is checked and translated before any fact is read, and a term is a
;;; variable, a string, a number or a bare symbol (read as a lower-case
;;; string).  The prover therefore only joins facts and compares values, so a
;;; query cannot change the shell or the host.

(defparameter +query-source-shapes+
  '(("history" :input :cwd :status :duration-ms)
    ("job" :id :state :pid :command)
    ("command-registered" :command)
    ("subcommand-of" :command :subcommand)
    ("has-flag" :command :flag)
    ("option-value" :command :option :value)
    ("describes" :command :flag :description))
  "The fact predicates a query may call, each with the names of its columns.
A column name stands for a position in the keyword spelling of a goal.")

(defparameter +query-condition-names+
  '("=" "/=" "<" ">" "<=" ">=" "prefix" "suffix" "contains")
  "The condition predicates a query may call; all take two terms.")

(define-condition logic-query-error (error)
  ((message :initarg :message :reader logic-query-error-message))
  (:documentation "The query is malformed, or a condition cannot be evaluated.")
  (:report (lambda (condition stream)
             (write-string (logic-query-error-message condition) stream))))

(define-condition logic-query-limit-error (error)
  ((reason :initarg :reason :reader logic-query-limit-error-reason))
  (:documentation "The query ran out of inferences, time or another prover
budget.  REASON is :INFERENCES, :DEADLINE or :RESOURCES.")
  (:report (lambda (condition stream)
             (format stream "The query exceeded its ~(~a~) limit."
                     (logic-query-limit-error-reason condition)))))

(defstruct (query-source (:constructor make-query-source (&key name rows)))
  "The rows of the fact predicate NAME.  ROWS is a function of no arguments
that returns a list of argument lists; the query calls it only when a goal
names the predicate."
  (name "" :type string)
  (rows nil :type function))

(defun %query-fail (control &rest arguments)
  (error 'logic-query-error :message (apply #'format nil control arguments)))

(defun logic-query-form-p (form)
  "True when FORM is (?- GOAL ...): a list headed by the symbol ?- with a goal."
  (and (consp form)
       (symbolp (first form))
       (string= (symbol-name (first form)) "?-")
       (listp (rest form))
       (consp (rest form))))

(defun %query-symbol-name (symbol)
  (symbol-name symbol))

(defun %variable-symbol-p (symbol)
  (let ((name (%query-symbol-name symbol)))
    (and (not (keywordp symbol))
         (> (length name) 1)
         (char= (char name 0) #\?))))

(defvar *query-anonymous-count* 0)

(defun %query-fresh-variable ()
  (intern (format nil "?_~d" (incf *query-anonymous-count*)) '#:nshell.feature.kb))

(defun %query-term (term variables)
  "Translate TERM to a prover term.  VARIABLES is a cons whose car collects
the named variables in order of first appearance."
  (typecase term
    (string term)
    (real term)
    (keyword (%query-fail "A keyword is only allowed as a column name: ~s" term))
    (null (%query-fail "Write a string instead of nil"))
    (symbol
     (cond ((eq term t) (%query-fail "Write a string instead of t"))
           ((string= (%query-symbol-name term) "?_") (%query-fresh-variable))
           ((%variable-symbol-p term)
            (let ((name (string-upcase (subseq (%query-symbol-name term) 1))))
              (when (char= (char name 0) #\_)
                (%query-fail "A name starting with ?_ is reserved for the anonymous variable: ~a"
                             (%query-symbol-name term)))
              (pushnew name (car variables) :test #'string=)
              (intern (concatenate 'string "?" name) '#:nshell.feature.kb)))
           (t (string-downcase (%query-symbol-name term)))))
    (t (%query-fail "A term must be a variable, a string, a number or a symbol: ~s" term))))

(defun %query-shape (name)
  (assoc name +query-source-shapes+ :test #'string=))

(defun %query-fact-arguments (goal columns variables)
  "The translated arguments of the fact goal GOAL for a predicate with COLUMNS.
The keyword spelling (history ?cmd :cwd ?dir) fills the leading positions
first and the named columns after; a column no goal names is anonymous."
  (let* ((arguments (rest goal))
         (arity (length columns))
         (keyword-start (position-if #'keywordp arguments)))
    (if (null keyword-start)
        (progn
          (unless (= (length arguments) arity)
            (%query-fail "~(~a~) takes ~d arguments, not ~d"
                         (%query-symbol-name (first goal)) arity (length arguments)))
          (mapcar (lambda (term) (%query-term term variables)) arguments))
        (let ((slots (make-array arity :initial-element nil))
              (positional (subseq arguments 0 keyword-start))
              (named (nthcdr keyword-start arguments)))
          (when (> (length positional) arity)
            (%query-fail "~(~a~) takes ~d arguments" (%query-symbol-name (first goal)) arity))
          (loop for term in positional
                for index from 0
                do (setf (aref slots index) (%query-term term variables)))
          (loop while named
                do (let ((key (pop named)))
                     (unless (keywordp key)
                       (%query-fail "Expected a column name, not ~s" key))
                     (when (null named)
                       (%query-fail "The column ~(~a~) has no value" (%query-symbol-name key)))
                     (let ((index (position (%query-symbol-name key) columns
                                            :key #'%query-symbol-name :test #'string-equal)))
                       (unless index
                         (%query-fail "~(~a~) has no column ~(~a~)"
                                      (%query-symbol-name (first goal))
                                      (%query-symbol-name key)))
                       (when (or (< index (length positional)) (aref slots index))
                         (%query-fail "The column ~(~a~) is given twice" (%query-symbol-name key)))
                       (setf (aref slots index) (%query-term (pop named) variables)))))
          (loop for slot across slots
                collect (or slot (%query-fresh-variable)))))))

(defun %condition-predicate (name)
  (flet ((prolog (symbol-name)
           (or (find-symbol symbol-name '#:cl-prolog-kit)
               (error "cl-prolog-kit has no ~a" symbol-name))))
    (cond ((string= name "=") (prolog "="))
          ((string= name "/=") (prolog "\\="))
          ((string= name "<=") (prolog "=<"))
          ((member name '("<" ">" ">=") :test #'string=) (prolog name))
          (t (intern (string-upcase name) '#:nshell.feature.kb)))))

(defun %plan-query (goals)
  "Check GOALS and translate them.  Return the prover goals, the named
variables in order of first appearance, and the names of the fact predicates
the goals call.  Signal LOGIC-QUERY-ERROR for anything else."
  (unless (and (consp goals) (null (cdr (last goals))))
    (%query-fail "A query needs at least one goal"))
  (let ((variables (list nil))
        (used '())
        (*query-anonymous-count* 0))
    (let ((translated
            (mapcar
             (lambda (goal)
               (unless (and (consp goal)
                            (null (cdr (last goal)))
                            (symbolp (first goal))
                            (not (keywordp (first goal)))
                            (first goal))
                 (%query-fail "A goal is a predicate call: ~s" goal))
               (let* ((name (string-downcase (%query-symbol-name (first goal))))
                      (shape (%query-shape name)))
                 (cond
                   (shape
                    (pushnew name used :test #'string=)
                    (cons (intern (string-upcase name) '#:nshell.feature.kb)
                          (%query-fact-arguments goal (rest shape) variables)))
                   ((member name +query-condition-names+ :test #'string=)
                    (unless (= (length (rest goal)) 2)
                      (%query-fail "~a takes two terms" name))
                    (list* (%condition-predicate name)
                           (mapcar (lambda (term) (%query-term term variables)) (rest goal))))
                   (t (%query-fail "~a is not a predicate a query may call" name)))))
             goals)))
      (values translated (reverse (car variables)) (nreverse used)))))

(defun logic-query-valid-p (form)
  "True when FORM is a (?- GOAL ...) the evaluator would accept as written,
before it reads any fact."
  (and (logic-query-form-p form)
       (handler-case (progn (%plan-query (rest form)) t)
         (logic-query-error () nil))))

(defun %condition-rules ()
  "The clauses that give prefix, suffix and contains their meaning."
  (flet ((prolog (name) (find-symbol name '#:cl-prolog-kit))
         (here (name) (intern name '#:nshell.feature.kb)))
    (let ((length (prolog "STRING_LENGTH"))
          (sub (prolog "SUB_STRING"))
          (s (here "?S")) (p (here "?P")) (n (here "?N"))
          (a (here "?A")) (b (here "?B")))
      (list
       (cl-prolog-kit:make-clause (list (here "PREFIX") s p)
                                  (list (list length p n) (list sub s 0 n a p)))
       (cl-prolog-kit:make-clause (list (here "SUFFIX") s p)
                                  (list (list length p n) (list sub s b n 0 p)))
       (cl-prolog-kit:make-clause (list (here "CONTAINS") s p)
                                  (list (list sub s a b n p)))))))

(defun %query-fact-clauses (name rows)
  "The clauses of the predicate NAME for ROWS.  A predicate without a row gets
a clause that always fails, so that calling it fails instead of raising an
existence error."
  (let* ((predicate (intern (string-upcase name) '#:nshell.feature.kb))
         (arity (length (rest (%query-shape name))))
         (clauses (loop for row in rows
                        when (= (length row) arity)
                          collect (cl-prolog-kit:make-clause (cons predicate row)))))
    (or clauses
        (list (cl-prolog-kit:make-clause
               (cons predicate
                     (loop for index below arity
                           collect (intern (format nil "?_~d" index)
                                           '#:nshell.feature.kb)))
               (list (list (find-symbol "FAIL" '#:cl-prolog-kit))))))))

(defun %query-record (variables solution)
  (loop for name in variables
        for symbol = (intern (concatenate 'string "?" name) '#:nshell.feature.kb)
        for value = (cl-prolog-kit:solution-binding symbol solution)
        append (list (intern name :keyword)
                     (if (and (symbolp value) value (not (keywordp value))
                              (%variable-symbol-p value))
                         nil
                         value))))

(defun %prove-query (rulebase goals deadline)
  (handler-case
      (cl-prolog-kit:query-prolog
       rulebase goals
       :max-inferences *classify-max-inferences*
       :deadline deadline)
    (cl-prolog-kit:prolog-resource-error (condition)
      (error 'logic-query-limit-error
             :reason (typecase condition
                       (cl-prolog-kit:prolog-inference-limit-exceeded :inferences)
                       (cl-prolog-kit:prolog-deadline-exceeded :deadline)
                       (t :resources))))
    (cl-prolog-kit:prolog-exception (condition)
      (%query-fail "The query cannot be evaluated: ~a" condition))))

(defun run-logic-query (goals &key sources limit)
  "Answer the query GOALS (a list of goal forms) with a list of plists, one
per distinct solution in the order they are proven.  Each plist maps a keyword
named like each variable of the query to its value, or to NIL when the query
leaves it unbound.  SOURCES is a list of QUERY-SOURCE; a source is read only
when a goal calls its predicate.  LIMIT stops the list after that many
records.  The inference and wall-clock budgets are *CLASSIFY-MAX-INFERENCES*
and *CLASSIFY-DEADLINE-SECONDS*; the clock starts before the first source is
read, so a slow source counts.  A query that exceeds one signals
LOGIC-QUERY-LIMIT-ERROR and returns no partial answer."
  (multiple-value-bind (translated variables used) (%plan-query goals)
    (let* ((deadline (cl-prolog-kit:prolog-deadline-after *classify-deadline-seconds*))
           (clauses
             (append (%condition-rules)
                     (loop for name in used
                           for source = (find name sources :key #'query-source-name
                                                           :test #'string=)
                           when source
                             append (%query-fact-clauses
                                     name (funcall (query-source-rows source))))))
           (rulebase (progn
                       (when (>= (get-internal-real-time) deadline)
                         (error 'logic-query-limit-error :reason :deadline))
                       (cl-prolog-kit:make-rulebase :clauses clauses)))
           (seen (make-hash-table :test #'equal))
           (records '()))
      (dolist (solution (%prove-query rulebase translated deadline))
        (let ((record (%query-record variables solution)))
          (unless (gethash record seen)
            (setf (gethash record seen) t)
            (push record records))))
      (let ((ordered (nreverse records)))
        (if limit
            (subseq ordered 0 (min limit (length ordered)))
            ordered)))))
