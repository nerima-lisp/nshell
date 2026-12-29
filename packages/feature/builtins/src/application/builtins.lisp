(in-package #:nshell.application)

(defun %command-path-missing-message (spec name)
  "The 'not found' line a command-path builtin (which / command -v / type) prints
for NAME, built from SPEC's :MISSING-PREFIX and :MISSING-FORMAT."
  (format nil "~a: ~a~%"
          (getf spec :missing-prefix)
          (format nil (getf spec :missing-format) name)))

(defun %emit-command-path (out context spec name)
  "Write NAME's resolution to OUT using SPEC's per-kind formats; return T when
NAME resolved to a builtin or an executable, NIL when it was not found."
  (multiple-value-bind (kind text) (resolve-command-path context name)
    (case kind
      (:builtin (format out (getf spec :builtin-format) name) t)
      (:path    (format out (getf spec :path-format) name text) t)
      (otherwise (write-string (%command-path-missing-message spec name) out) nil))))

(defun %builtin-command-path (context args command)
  (let ((spec (%command-path-spec command)))
    (if (null args)
        (%builtin-usage command (getf spec :usage))
        (let ((exit-code 0))
          (values
           (with-output-to-string (out)
             (dolist (name args)
               (unless (%emit-command-path out context spec name)
                 (setf exit-code 1))))
           exit-code)))))

(defun %builtin-type-mode (options)
  (cond
    ((%type-options-query-p options) :query)
    ((%type-options-force-path-p options) :force-path)
    ((%type-options-path-p options) :path)
    ((%type-options-type-p options) :type)
    (t :default)))

(defun %builtin-type-query (context names options)
  (let ((exit-code 1))
    (dolist (name names exit-code)
      (when (%type-command-candidates context name options)
        (setf exit-code 0)))))

(defun %builtin-type-emit-candidate (out spec name candidate options mode)
  (case mode
    (:type
     (format out "~a~%"
             (ecase (first candidate)
               (:alias "alias")
               (:function "function")
               (:abbreviation "abbreviation")
               (:builtin "builtin")
               (:path "file"))))
    (:path
     (case (first candidate)
       (:builtin
        (format out (getf spec :path-builtin-format) name))
       (:path
        (format out (getf spec :path-only-format)
                (second candidate)))))
    (:force-path
     (when (eq (first candidate) :path)
       (format out (getf spec :path-only-format)
               (second candidate))))
    (otherwise
     (%write-type-candidate out spec name candidate options))))

(defun %builtin-type-emit-candidates (out spec name candidates options mode)
  (dolist (candidate (if (%type-options-all-p options)
                         candidates
                         (list (first candidates))))
    (%builtin-type-emit-candidate out spec name candidate options mode)))

(defun %builtin-type-render (context names spec options mode)
  (let ((exit-code 1))
    (values
     (with-output-to-string (out)
       (dolist (name names)
         (let ((candidates (%type-command-candidates context name options)))
           (cond
             (candidates
              (setf exit-code 0)
              (%builtin-type-emit-candidates out spec name candidates options mode))
             ((eq mode :default)
              (write-string (format nil (getf spec :missing-format) name) out))))))
     exit-code)))

(defun %builtin-type (context args)
  (let ((spec nshell.domain.completion:+type-builtin-spec+))
    (multiple-value-bind (options names error error-code)
        (%parse-type-options args)
      (cond
        (error
         (values error error-code))
        ((%type-options-help-p options)
         (%type-usage 0))
        ((null names)
         (%type-usage))
        (t
         (let ((mode (%builtin-type-mode options)))
           (if (eq mode :query)
               (values nil (%builtin-type-query context names options))
               (%builtin-type-render context names spec options mode))))))))

(defun %builtin-which (context args)
  (%builtin-command-path context args "which"))

(defun expand-command-alias-node (command-node alias-table)
  (if (nshell.domain.parsing:command-node-p command-node)
      (let* ((command (nshell.domain.parsing:command-node-command command-node))
             (alias (gethash command alias-table)))
        (if alias
            (nshell.domain.parsing:with-complete-command-line (result alias-node alias)
              (if (nshell.domain.parsing:command-node-p alias-node)
                  (nshell.domain.parsing:make-command-node
                   (nshell.domain.parsing:command-node-command alias-node)
                   (append (nshell.domain.parsing:command-node-args alias-node)
                           (nshell.domain.parsing:command-node-args command-node))
                   nil
                   (nshell.domain.parsing:command-node-command-quote-style alias-node)
                   (nshell.domain.parsing:command-node-command-fragments alias-node))
                  command-node))
            command-node))
      command-node))

(defun %install-builtin-registry ()
  (clrhash *builtin-registry*)
  (dolist (entry +builtin-registry-specs+)
    (setf (gethash (car entry) *builtin-registry*)
          (symbol-function (cdr entry)))))

(defun %value-functions (context args)
  (if (or (rest args)
          (and args (plusp (length (first args))) (char= (char (first args) 0) #\-)))
      (values nil 2)
      (let ((rows nil) (found nil))
        (maphash (lambda (name binding)
                   (when (or (null args) (string= name (first args)))
                     (setf found t)
                     (push (list :name name
                                 :definition (or (shell-function-binding-definition
                                                  binding)
                                                 ""))
                           rows)))
                 (shell-function-name-table
                  (context-shell-function-registry context)))
        (values (sort rows #'string< :key (lambda (row) (getf row :name)))
                (if (or (null args) found) 0 1)))))

(defun %value-abbr (context args)
  (if (and args (not (member (first args) '("-s" "--show" "-l" "--list")
                             :test #'string=)))
      (values nil 2)
      (let ((rows nil))
        (maphash (lambda (name value)
                   (push (list :name name
                               :definition (if (stringp value) value
                                               (nshell.domain.abbreviation:abbreviation-expansion value)))
                         rows))
                 (shell-context-abbreviation-table context))
        (values (sort rows #'string< :key (lambda (row) (getf row :name))) 0))))

(defun %value-complete (context args)
  (if (and (= (length args) 2)
           (member (first args) '("-C" "--do-complete") :test #'string=))
      (%complete-do-complete context (second args) t)
      (values nil 2)))

(defun %value-type (context args)
  (multiple-value-bind (options names error error-code) (%parse-type-options args)
    (cond (error (values nil error-code))
          ((null names) (values nil 2))
          (t (let ((rows nil) (status 1))
               (dolist (name names)
                 (let ((candidate (first (%type-command-candidates context name options))))
                   (when candidate
                     (setf status 0)
                     (push (list :name name
                                 :kind (string-downcase (symbol-name (first candidate)))
                                 :path (when (eq (first candidate) :path)
                                         (second candidate)))
                           rows))))
               (values (nreverse rows) status))))))

(defun %value-jobs (context args)
  (let ((monitor (shell-context-job-monitor context)))
    (multiple-value-bind (listings missing) (%select-job-listings monitor args)
      (values (mapcar (lambda (listing)
                        (let ((job (nshell.domain.job-control:monitor-find-job
                                    monitor (job-listing-id listing))))
                          (list :id (job-listing-id listing)
                                :state (string-downcase (job-listing-status listing))
                                :pid (first (nshell.domain.execution:job-pids job))
                                :command (job-listing-command listing))))
                      listings)
              (if missing 1 0)))))

(defun %value-history (context args)
  (let ((limit (and (= (length args) 2)
                    (member (first args) '("limit" ":limit") :test #'string-equal)
                    (handler-case (parse-integer (second args) :junk-allowed nil)
                      (parse-error () nil)))))
    (when (and args (not (and limit (not (minusp limit)))))
      (return-from %value-history (values nil 2)))
    (let* ((history (shell-context-history context))
           (records
             (when history
               (mapcar (lambda (entry)
                         (let ((record (nshell.infrastructure.persistence:history-record-for-entry
                                        history entry)))
                           (list :text (nshell.infrastructure.persistence:history-record-text record)
                                 :cwd (nshell.infrastructure.persistence:history-record-cwd record)
                                 :status (nshell.infrastructure.persistence:history-record-exit-code record)
                                 :duration-ms (nshell.infrastructure.persistence:history-record-duration-ms record)
                                 :time (nshell.infrastructure.persistence:history-record-timestamp record)
                                 :origin (nshell.infrastructure.persistence:history-record-origin record))))
                       (history-kit:history-entries history)))))
      (values (if limit (subseq records 0 (min limit (length records))) records) 0))))

(defun %value-pwd (context args)
  (declare (ignore args))
  (values (%logical-current-directory (shell-context-environment context)
                                      (ignore-errors (nshell.infrastructure.acl:current-working-directory)))
          0))

(defun %value-dirs (context args)
  (if args
      (values nil 2)
      (values (cons (%logical-current-directory (shell-context-environment context)
                                              (ignore-errors (nshell.infrastructure.acl:current-working-directory)))
                    (copy-list *directory-stack*))
              0)))

(defun %install-builtin-binding-registry ()
  (clrhash *builtin-binding-registry*)
  (dolist (entry +builtin-registry-specs+)
    (register-builtin
     (car entry)
     (make-builtin-binding
      (symbol-function (cdr entry)) :argv)))
  (dolist (spec +builtin-binding-specs+)
    (register-builtin
     (first spec)
     (make-builtin-binding
      (symbol-function (second spec))
      (or (third spec) :argv))))
  (dolist (entry (list (cons "pwd" #'%value-pwd)
                       (cons "dirs" #'%value-dirs)
                       (cons "jobs" #'%value-jobs)
                       (cons "history" #'%value-history)
                       (cons "complete" #'%value-complete)
                       (cons "type" #'%value-type)
                       (cons "functions" #'%value-functions)
                       (cons "abbr" #'%value-abbr)))
    (let ((binding (lookup-builtin-binding (car entry))))
      (register-builtin
       (car entry)
       (make-builtin-binding (builtin-binding-handler binding)
                             (builtin-binding-argument-mode binding)
                             (cdr entry))))))

(eval-when (:load-toplevel :execute)
  (%install-builtin-registry)
  (%install-builtin-binding-registry))
