(in-package #:nshell.application)

;;; (?- GOAL ...) and the machine interface's query method (proposal/06 F).
;;; The query engine and its allow list live in nshell.feature.kb; this file
;;; only supplies the facts of the running shell, each when a goal asks.

(define-condition query-limit-exceeded
    (error nshell.domain.error-codes:nshell-error-code-mixin)
  ((reason :initarg :reason :reader query-limit-exceeded-reason))
  (:default-initargs :error-code "E_QUERY_LIMIT")
  (:report (lambda (condition stream)
             (format stream "The query exceeded its ~(~a~) limit; nothing was returned."
                     (query-limit-exceeded-reason condition)))))

(defun %query-history-rows (context)
  (mapcar (lambda (record)
            (list (getf record :text) (getf record :cwd)
                  (getf record :status) (getf record :duration-ms)))
          (values (%value-history context nil))))

(defun %query-job-rows (context)
  (mapcar (lambda (record)
            (list (getf record :id) (getf record :state)
                  (getf record :pid) (getf record :command)))
          (values (%value-jobs context nil))))

(defun shell-query-sources (context)
  "The fact sources a query on CONTEXT may read: the history, the jobs and the
completion knowledge base.  Each is read only when a goal calls its predicate."
  (flet ((source (name rows)
           (nshell.feature.kb:make-query-source :name name :rows rows)))
    (append
     (list (source "history" (lambda () (%query-history-rows context)))
           (source "job" (lambda () (%query-job-rows context))))
     (mapcar (lambda (name)
               (source name
                       (lambda ()
                         (nshell.domain.completion:kb-query-rows
                          (shell-context-knowledge-base context) name))))
             '("command-registered" "subcommand-of" "has-flag" "option-value" "describes")))))

(defun run-shell-query (context goals &key limit)
  "Answer the query GOALS on CONTEXT with a list of plists (see
NSHELL.FEATURE.KB:RUN-LOGIC-QUERY).  A malformed query signals
NSHELL.FEATURE.KB:LOGIC-QUERY-ERROR; a query that exceeds the inference or
wall-clock budget signals QUERY-LIMIT-EXCEEDED and returns no records."
  (handler-case
      (nshell.feature.kb:run-logic-query
       goals :sources (shell-query-sources context) :limit limit)
    (nshell.feature.kb:logic-query-limit-error (condition)
      (error 'query-limit-exceeded
             :reason (nshell.feature.kb:logic-query-limit-error-reason condition)))))
