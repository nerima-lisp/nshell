(in-package #:nshell.domain.completion)

;;; DYNAMIC-SOURCES.LISP loads after this file (see nshell.asd), so its
;;; functions are forward-declared here rather than called blind -- the same
;;; pattern SEARCH-HISTORY.LISP uses for a later-loaded file's functions.
(declaim (ftype function %variable-completion-word-prefix
                %variable-completion-candidates
                %git-dynamic-candidates
                %ssh-host-candidates
                %make-target-candidates
                %kill-dynamic-candidates
                %username-completion-candidates
                %unwrap-completion-context))



(defun %knowledge-base-command-candidates (kb path command filesystem)
  (%merge-candidates
    (knowledge-base-command-candidates kb command)
    (%command-candidates-from-path path command filesystem)
    (builtin-command-candidates command)))

(defun %filesystem-option-value-candidates (kind prefix filesystem home-directory)
  (let* ((attached (%parse-attached-option-value-prefix prefix))
         (value-prefix (if attached (%attached-option-value-prefix-value-prefix attached) prefix))
         (candidates (filesystem-candidates-for-value-kind kind value-prefix filesystem
                                                          :home-directory home-directory)))
    (if attached
        (mapcar (lambda (candidate)
                  (make-candidate
                   (%attached-option-value-candidate-text
                    (%attached-option-value-prefix-option attached) (candidate-text candidate))
                   :kind (candidate-kind candidate) :description (candidate-description candidate)
                   :score (candidate-score candidate)))
                candidates)
        candidates)))

(defun %knowledge-base-argument-candidates
    (kb command arg-prefix argument-words filesystem &key home-directory)
  (or
   (let ((kind (knowledge-base-option-value-kind kb command argument-words arg-prefix)))
     (when kind
       (%filesystem-option-value-candidates kind arg-prefix filesystem home-directory)))
   (knowledge-base-argument-candidates kb command arg-prefix :argument-words argument-words)))

(defun %completion-query-command-position-p (query)
  (completion-context-command-position-p (completion-query-context query)))

(defun %completion-query-argument-position-p (query)
  (not (%completion-query-command-position-p query)))

(defun %completion-query-redirection-target-p (query)
  (completion-context-redirection-target-p (completion-query-context query)))

(defun %runtime-name-candidates (table prefix description)
  (let ((candidates nil))
    (when (hash-table-p table)
      (maphash
       (lambda (name definition)
         (declare (ignore definition))
         (when (and (stringp name) (%candidate-match-stage prefix name))
           (push (make-candidate name :kind :command :description description) candidates)))
       table))
    (sort candidates (function string<) :key (function candidate-text))))

(defun %runtime-command-candidates (alias-table function-table prefix)
  (%merge-candidates
   (%runtime-name-candidates alias-table prefix "alias")
   (%runtime-name-candidates function-table prefix "function")))

(defun %query-candidates (query command-candidates-fn argument-candidates-fn)
  (if (%completion-query-command-position-p query)
      (%merge-candidates (funcall command-candidates-fn)
                         (completion-query-filesystem-candidates query))
      (let ((filesystem-candidates
              (completion-query-filesystem-candidates query)))
        (if filesystem-candidates
            (%merge-candidates
             filesystem-candidates
             (remove "" (funcall argument-candidates-fn)
                     :key (function candidate-text)
                     :test (function string=)))
            (funcall argument-candidates-fn)))))

(defun %specific-kb-option-value-p (kb command words prefix)
  (let* ((resolved (%resolved-kb-command kb command words prefix))
         (attached (%parse-attached-option-value-prefix prefix))
         (separate (%parse-separate-option-value-prefix words prefix))
         (option (if attached (%attached-option-value-prefix-option attached)
                     (and separate (%separate-option-value-prefix-option separate)))))
    (and option
         (or (%kb-option-value-kind-for-option kb resolved option)
             (%kb-option-values kb resolved option)))))

(defun %knowledge-base-candidates (kb query path &key home-directory)
  (let ((command (completion-query-command query))
        (arg-prefix (completion-query-arg-prefix query))
        (filesystem (completion-query-filesystem query)))
    (if (and (%completion-query-argument-position-p query)
             (%specific-kb-option-value-p kb command (completion-query-argument-words query) arg-prefix))
        (%knowledge-base-argument-candidates kb command arg-prefix
                                             (completion-query-argument-words query)
                                             filesystem :home-directory home-directory)
        (%query-candidates query
      (lambda () (%knowledge-base-command-candidates kb path command filesystem))
      (lambda () (%knowledge-base-argument-candidates kb command arg-prefix
                                                       (completion-query-argument-words query)
                                                       filesystem
                                                       :home-directory home-directory))))))

(defun %rule-knowledge-base-candidates (kb query &key home-directory)
  (let ((command (completion-query-command query))
        (prefix (completion-query-arg-prefix query))
        (words (completion-query-argument-words query)))
    (if (and (%completion-query-argument-position-p query)
             (%specific-kb-option-value-p kb command words prefix))
        (let ((kind (knowledge-base-option-value-kind kb command words prefix))
              (resolved (%resolved-kb-command kb command words prefix)))
          (if kind
              (%filesystem-option-value-candidates kind prefix (completion-query-filesystem query)
                                                   home-directory)
              (or (%attached-kb-option-value-candidates kb resolved prefix)
                  (%separate-kb-option-value-candidates
                   kb resolved (%parse-separate-option-value-prefix words prefix)))))
        (labels ((rule-candidates () (%rule-complete-query kb query)))
          (%query-candidates query #'rule-candidates #'rule-candidates)))))

(defun %fallback-candidates (query path)
  (%query-candidates query
    (lambda () (%command-candidates-from-path path (completion-query-command query)
                                               (completion-query-filesystem query)))
    (lambda () nil)))

(defun %redirection-target-candidates (query)
  (or (completion-query-filesystem-candidates query)
      (list (make-candidate (completion-query-arg-prefix query) :kind :file :description "file"))))

(defun %completion-ranking-prefix (query)
  (if (%completion-query-command-position-p query) (completion-query-command query)
      (completion-query-arg-prefix query)))

(defun %completion-candidates
    (kb query path alias-table function-table &key variable-names directory home-directory process-ids)
  (let ((active-word (%completion-ranking-prefix query)))
    (if (%variable-completion-word-prefix active-word)
        (%variable-completion-candidates active-word variable-names)
        (let* ((redirection-p (%completion-query-redirection-target-p query))
               (command-position-p (%completion-query-command-position-p query))
               (command (completion-query-command query))
               (arg-prefix (completion-query-arg-prefix query))
               (candidates (cond
                             (redirection-p (%redirection-target-candidates query))
                             (t (typecase kb
                                  (knowledge-base (%knowledge-base-candidates
                                                    kb query path :home-directory home-directory))
                                  (rule-knowledge-base (%rule-knowledge-base-candidates kb query :home-directory home-directory))
                                  (t (%fallback-candidates query path)))))))
          (cond
            ((and command-position-p (not redirection-p))
             (%merge-candidates candidates
                                (%runtime-command-candidates alias-table function-table command)))
            ((and (not command-position-p) (not redirection-p)
                  (not (and (typep kb 'rule-knowledge-base)
                            (%specific-kb-option-value-p kb command (completion-query-argument-words query) arg-prefix))))
             (%merge-candidates candidates
                                (%git-dynamic-candidates command
                                                          (completion-query-argument-words query)
                                                          arg-prefix directory)
                                (%ssh-host-candidates command arg-prefix home-directory)
                                (%make-target-candidates command arg-prefix directory)
                                (%kill-dynamic-candidates command arg-prefix process-ids)
                                (%username-completion-candidates active-word variable-names)))
            (t candidates))))))

