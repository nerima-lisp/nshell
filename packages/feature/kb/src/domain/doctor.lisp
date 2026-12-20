(in-package #:nshell.feature.kb)

(defparameter *doctor-rulebase*
  (cl-prolog-kit:prolog
    ((problem (:abbr-shadows ?name)) (abbr ?name) (command-on-path ?name) (:when (stringp ?name)))
    ((problem (:alias-cycle ?name)) (alias-cycle ?name) (:when (stringp ?name)))
    ((problem (:key-conflict ?key ?old ?new)) (key-overwritten ?key ?old ?new) (:when (stringp ?key)))
    ((problem (:key-erased ?key ?old)) (key-erased ?key ?old) (:when (stringp ?key)))
    ((problem (:key-invalid ?key ?action)) (key-invalid ?key ?action) (:when (stringp ?key)))
    ((problem (:command-missing ?key ?command)) (command-missing ?key ?command) (:when (stringp ?key)))))

(defun %doctor-alias-cycles (facts)
  (let ((edges (remove :alias-target facts :key #'first :test-not #'eq)))
    (loop for edge in edges
          for start = (second edge)
          for current = start
          for seen = (make-hash-table :test #'equal)
          when (loop while (and current (not (gethash current seen)))
                     do (setf (gethash current seen) t
                              current (third (find current edges :key #'second :test #'equal)))
                     finally (return (equal current start)))
            collect (list :alias-cycle start))))

(defun doctor-problems (facts)
  (let* ((facts (append facts (%doctor-alias-cycles facts)))
         (names '((abbr . 1) (command-on-path . 1) (alias-cycle . 1)
                  (key-overwritten . 3) (key-erased . 2)
                  (key-invalid . 2) (command-missing . 2)))
         (clauses (loop for (name . arity) in names
                        append (let ((matching
                                       (remove (intern (symbol-name name) :keyword)
                                               facts :key #'first :test-not #'eq)))
                                 (if matching
                                     (mapcar (lambda (fact) (cons name (rest fact))) matching)
                                     (list (cons name (make-list arity :initial-element name))))))))
    (remove-duplicates
     (%query-findall *doctor-rulebase* clauses '?problem '(problem ?problem))
     :test #'equal)))
