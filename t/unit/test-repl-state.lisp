(in-package #:nshell/test)

(defmacro expect-repl-table-contract (table test)
  `(progn
     (expect (hash-table-p ,table) :to-be-truthy)
     ,test))

(describe "repl-state-data-contracts"
  (it "creates isolated name and process tables"
    (let ((names (nshell.presentation::%make-repl-name-table))
          (processes (nshell.presentation::%make-repl-process-registry)))
      (expect-repl-table-contract names
        (expect (funcall (hash-table-test names) "x" "x") :to-be-truthy))
      (expect-repl-table-contract processes
        (expect (funcall (hash-table-test processes) 1 1) :to-be-truthy))
      (setf (gethash "alias" names) "value")
      (expect (null (gethash "alias" processes)) :to-be-truthy)))

  (it "recreates every mutable repl table when reset"
    (let ((old-aliases nshell.presentation::*aliases*)
          (old-processes nshell.presentation::*proc-registry*))
      (setf (gethash "stale" nshell.presentation::*aliases*) t
            (gethash 1 nshell.presentation::*proc-registry*) t)
      (nshell.presentation::%reset-repl-state-tables)
      (expect (not (eq old-aliases nshell.presentation::*aliases*)) :to-be-truthy)
      (expect (not (eq old-processes nshell.presentation::*proc-registry*)) :to-be-truthy)
      (expect (null (gethash "stale" nshell.presentation::*aliases*)) :to-be-truthy)
      (expect (null (gethash 1 nshell.presentation::*proc-registry*)) :to-be-truthy)))

  (it "constructs the canonical input state defaults"
    (let ((state (nshell.presentation:make-input-state)))
      (expect "" :to-equal
              (nshell.presentation::input-state-buffer state))
      (expect 0 :to-equal
              (nshell.presentation::input-state-cursor-pos state))
      (expect -1 :to-equal
              (nshell.presentation::input-state-completion-index state))
      (expect :insert :to-equal
              (nshell.presentation::input-state-mode state))
      (expect "" :to-equal
              (nshell.presentation::input-state-search-query state))
      (expect "" :to-equal
              (nshell.presentation::input-state-search-original-buffer state))
      (expect 0 :to-equal
              (nshell.presentation::input-state-search-index state))
      (expect (null (nshell.presentation::input-state-undo-stack state))
              :to-be-truthy)
      (expect (null (nshell.presentation::input-state-redo-stack state))
              :to-be-truthy)))

  (it "preserves every input-state constructor field"
    (let* ((keys '(:buffer :cursor-pos :completion-index
                   :completion-base-buffer :completion-base-cursor
                   :last-candidates :suggestion :mode :vi-count
                   :vi-visual-anchor :abbreviation-expander :kill-ring
                   :last-yank-start :last-yank-end :last-yank-index
                   :last-argument-start :last-argument-end :last-argument-index
                   :search-query :search-original-buffer :search-original-cursor
                   :search-index :undo-stack :redo-stack))
           (values (list "echo あ" 4 2 "echo " 5 '("echo hi") " suggestion"
                         :insert 3 7 #'identity '("old") 0 4 2 5 8 1
                         "needle" "echo あ" 3 1
                         '((:buffer "before")) '((:buffer "after"))))
           (state (apply #'nshell.presentation:make-input-state
                         (mapcan (lambda (key value) (list key value))
                                 keys values))))
      (loop for key in keys
            for value in values
            for accessor = (find-symbol
                            (format nil "INPUT-STATE-~A"
                                    (substitute #\- #\_ (symbol-name key)))
                            '#:nshell.presentation)
            do (expect value :to-equal (funcall accessor state)))))

  (it "creates isolated tables for each shell state"
    (multiple-value-bind (aliases abbreviations registry warnings processes)
        (nshell.presentation::%make-repl-state-tables)
      (expect-repl-table-contract aliases (expect (eq (hash-table-test aliases) 'equal) :to-be-truthy))
      (expect-repl-table-contract abbreviations (expect (eq (hash-table-test abbreviations) 'equal) :to-be-truthy))
      (expect (hash-table-count
               (nshell.application:shell-function-name-table registry))
              :to-equal 0)
      (expect (eq (hash-table-test (cdr warnings)) 'equal) :to-be-truthy)
      (expect-repl-table-contract processes (expect (eq (hash-table-test processes) 'eql) :to-be-truthy))
      (expect (not (eq aliases abbreviations)) :to-be-truthy)))

  (it "rejects incomplete filesystem capabilities"
    "Filesystem capabilities require callable operations at every boundary."
    (dolist (case '((:directory-files)
                    (:subdirectories)
                    (:executable-p)
                    (:directory-map)))
      (let ((initargs (list :directory-files #'list
                            :subdirectories #'list
                            :executable-p #'identity
                            :directory-map #'mapcar)))
        (setf (getf initargs (first case)) nil)
        (expect (lambda () (apply #'nshell.domain.filesystem:make-filesystem initargs))
                :to-throw 'type-error))))

  (it "constructs filesystem capabilities with the default directory mapper"
    (let ((filesystem
            (nshell.domain.filesystem:make-filesystem
             :directory-files #'list
             :subdirectories #'list
             :executable-p #'identity)))
      (expect #'list :to-equal
              (nshell.domain.filesystem:filesystem-directory-files filesystem))
      (expect #'list :to-equal
              (nshell.domain.filesystem:filesystem-subdirectories filesystem))
      (expect #'identity :to-equal
              (nshell.domain.filesystem:filesystem-executable-p filesystem))
      (expect #'mapcar :to-equal
              (nshell.domain.filesystem:filesystem-directory-map filesystem))))

  (it "runs continuation chains to completion"
    (let ((steps 0))
      (expect nshell.presentation::+repl-exit+
              :to-equal
              (nshell.presentation:trampoline
               (lambda ()
                 (incf steps)
                 (lambda ()
                   (incf steps)
                   (lambda ()
                     (incf steps)
                     nshell.presentation::+repl-exit+)))))
      (expect 3 :to-equal steps)))

  (it "returns immediately for an exhausted continuation"
    (expect nshell.presentation::+repl-exit+
            :to-equal
            (nshell.presentation:trampoline (lambda () nshell.presentation::+repl-exit+))))

  (it "resets mutable tables and completion cache"
    (let ((stale-aliases (nshell.presentation::%make-repl-name-table))
          (stale-cache (nshell.presentation::%make-repl-name-table)))
      (setf (gethash "stale" stale-aliases) t
            (gethash "cached" stale-cache) t)
      (let ((nshell.presentation::*aliases* stale-aliases)
            (nshell.presentation::*completion-help-cache* stale-cache))
        (nshell.presentation::%reset-repl-state-tables)
        (expect (not (eq stale-aliases nshell.presentation::*aliases*)) :to-be-truthy)
        (expect 0 :to-equal (hash-table-count nshell.presentation::*aliases*))
        (expect 0 :to-equal (hash-table-count nshell.presentation::*completion-help-cache*)))))

  (it "binds fresh state without changing the caller tables"
    (let ((outer-aliases (make-hash-table :test #'equal))
          (outer-abbreviations (make-hash-table :test #'equal))
          (outer-functions (nshell.application:make-shell-function-registry))
          (outer-processes (make-hash-table :test #'eql))
          (outer-cache (make-hash-table :test #'equal)))
      (setf (gethash "outer" outer-cache) t)
      (let ((nshell.presentation::*aliases* outer-aliases)
            (nshell.presentation::*abbreviations* outer-abbreviations)
            (nshell.presentation::*function-registry* outer-functions)
            (nshell.presentation::*proc-registry* outer-processes)
            (nshell.presentation::*completion-help-cache* outer-cache))
        (with-fresh-repl-state-tables
          (setf (gethash "inner" nshell.presentation::*aliases*) t)
          (expect (eq outer-functions nshell.presentation::*function-registry*)
                  :to-be-falsy)
          (dolist (table (list nshell.presentation::*aliases*
                               nshell.presentation::*abbreviations*))
            (expect (eq (hash-table-test table) 'equal) :to-be-truthy)
            (expect (<= (hash-table-count table) 1)
                    :to-be-truthy))
          (expect (eq (hash-table-test nshell.presentation::*proc-registry*)
                      'eql)
                  :to-be-truthy)
          (expect 0 :to-equal
                  (hash-table-count nshell.presentation::*proc-registry*))
          (expect 0 :to-equal
                  (hash-table-count nshell.presentation::*completion-help-cache*))
          (expect (gethash "inner" nshell.presentation::*aliases*) :to-be-truthy)
          (expect (not (eq outer-aliases nshell.presentation::*aliases*))
                  :to-be-truthy))
        (dolist (table (list outer-aliases
                             outer-abbreviations
                             outer-processes))
          (expect (zerop (hash-table-count table)) :to-be-truthy))
        (expect (gethash "outer" outer-cache) :to-be-truthy)))))

(describe "repl-tests"
  (it "exported-environment-strings-only-include-exported-vars"
    "The REPL passes only exported domain environment variables to process launch."
    (with-repl-test-state
      (repl-test-set-env "LOCAL_ONLY" "hidden")
      (repl-test-set-env "VISIBLE" "yes" t)
      (let ((strings (nshell.presentation:exported-environment-strings)))
        (expect (member "VISIBLE=yes" strings :test #'string=) :to-be-truthy)
        (expect (member "LOCAL_ONLY=hidden" strings :test #'string=) :to-be-falsy))))

  (it "subprocess-environment-prefers-repl-export"
    "Subprocess launch uses the REPL's synchronized export list when present."
    (let ((nshell.infrastructure.acl:*exported-environment*
            '("NSHELL_TEST=from-repl")))
      (expect '("NSHELL_TEST=from-repl")
              :to-equal
              (nshell.infrastructure.acl::%get-environment))))

  (it "subprocess-environment-inherits-process-environment"
    "Subprocess launch inherits the host process environment before REPL synchronization."
    (let ((nshell.infrastructure.acl:*exported-environment* nil))
      (let ((environment (nshell.infrastructure.acl::%get-environment)))
        #+sbcl (expect (consp environment) :to-be-truthy)
        #-sbcl (expect environment :to-be-null))))

  (it "process-environment-entries-are-independent-copies"
    "Environment snapshots can be changed without mutating a later snapshot."
    (let ((first (nshell.infrastructure.acl:current-environment-entries))
          (second (nshell.infrastructure.acl:current-environment-entries)))
      (push "NSHELL_TEST_COPY_ISOLATION=changed" first)
      (expect (member "NSHELL_TEST_COPY_ISOLATION=changed"
                      second
                      :test #'string=)
              :to-be-falsy)))

  (it "process-environment-boundaries-expose-host-values"
    "The environment ACL exposes the host value and working directory contracts."
    (expect (stringp
             (nshell.infrastructure.acl:current-environment-value "PATH"))
            :to-be-truthy)
    (expect (pathnamep
             (nshell.infrastructure.acl:current-working-directory))
            :to-be-truthy))

  (it "process-environment-value-rejects-non-string-names"
    "Environment lookup keeps its string name contract explicit."
    (expect (lambda ()
              (nshell.infrastructure.acl:current-environment-value :path))
            :to-throw 'type-error))

  (it "repl-builtin-dispatches-through-application-registry"
    "REPL builtin execution uses the application builtin registry and syncs context state."
    (with-repl-test-state
      (multiple-value-bind (output builtin-p code)
          (call-repl-builtin "set" '("GREETING" "hello"))
        (expect "" :to-equal output)
        (expect (null builtin-p) :to-be-falsy)
        (expect 0 :to-equal code)
        (expect "hello" :to-equal (repl-test-env "GREETING")))
      (multiple-value-bind (output builtin-p code)
          (call-repl-builtin "type" '("echo"))
        (expect (null builtin-p) :to-be-falsy)
        (expect 0 :to-equal code)
        (expect (search "echo is a shell builtin" output) :to-be-truthy))
      (multiple-value-bind (output builtin-p code)
          (call-repl-builtin "not-a-builtin" nil)
        (expect "" :to-equal output)
        (expect builtin-p :to-be-falsy)
        (expect code :to-be-null))))

  (it "repl-builtin-syncs-mutable-shell-state"
    "Registry builtins update REPL aliases, abbreviations, function table, and running flag."
    (with-repl-test-state
      (call-repl-builtin "alias" '("ll" "ls -l"))
      (expect "ls -l" :to-equal (repl-test-alias "ll"))
      (call-repl-builtin "abbr" '("-a" "gco" "git" "checkout"))
      (expect "git checkout" :to-equal
              (nshell.domain.abbreviation:abbreviation-expansion
               (repl-test-abbreviation "gco")))
      (repl-test-define-function "hi" '("echo hello"))
      (call-repl-builtin "functions" '("-e" "hi"))
      (expect (nth-value 1 (repl-test-function "hi")) :to-be-falsy)
      (call-repl-builtin "exit" nil)
      (expect (repl-test-running-p) :to-be-falsy)
      (expect nshell.presentation::+repl-exit+ :to-be
        (nshell.presentation::render-prompt-cont))))

  (it "repl-constructs-host-filesystem-capability"
    "The REPL execution context carries one host filesystem capability."
    (with-repl-test-state
      (let ((filesystem (nshell.infrastructure.acl:make-host-filesystem)))
        (host-kit:with-temporary-directory (directory)
          (let* ((file (merge-pathnames "entry.txt" directory))
                 (nested-file (merge-pathnames "nested/child.txt" directory)))
            (ensure-directories-exist nested-file)
            (host-kit:write-file-string "entry" file)
            (host-kit:write-file-string "child" nested-file)
            (let ((directory-files
                    (nshell.domain.filesystem:filesystem-directory-files
                     filesystem))
                  (subdirectories
                    (nshell.domain.filesystem:filesystem-subdirectories
                     filesystem)))
              (let ((path-files (funcall directory-files directory))
                    (file-files (funcall directory-files directory))
                    (file-subdirectories (funcall subdirectories directory))
                    (glob-files
                      (nshell.domain.expansion::recursive-directory-files
                       directory filesystem))
                    (glob-subdirectories (funcall subdirectories directory)))
            (expect (consp path-files) :to-be-truthy)
            (expect (consp file-files) :to-be-truthy)
            (expect (consp file-subdirectories) :to-be-truthy)
            (expect (consp glob-files) :to-be-truthy)
            (expect (consp glob-subdirectories) :to-be-truthy)))
            (expect (funcall
                     (nshell.domain.filesystem:filesystem-executable-p filesystem)
                     (pathname (current-sbcl-executable)))
                  :to-be-truthy)
            (expect (funcall
                     (nshell.domain.filesystem:filesystem-executable-p filesystem)
                     #P"/definitely/not/a/nshell-executable")
                  :to-be-falsy)
            (expect (funcall
                     (nshell.domain.filesystem:filesystem-executable-p filesystem)
                     nil)
                    :to-be-falsy))))))
  (it "suggestion-refreshes-reuse-the-session-filesystem"
    "Suggestion refreshes retain one adapter for PATH cache reuse."
    (let ((directory-reads 0)
          (cache-hits 0)
          (adapter-creations 0))
      (nshell.domain.completion::%invalidate-path-command-cache)
      (unwind-protect
           (let ((nshell.domain.completion::*path-command-directory-stamp-fn*
                   (constantly 1))
                 (nshell.domain.completion::*path-command-cache-clock-fn*
                   (constantly 0d0)))
             (with-repl-test-state
               (repl-test-set-env "PATH" "/mock")
               (setf nshell.presentation::*input-state*
                     (nshell.presentation:make-input-state :buffer "cache-"))
               (with-test-path-filesystem
                   ((lambda (directory)
                      (declare (ignore directory))
                      (incf directory-reads)
                      (list #p"/mock/cache-tool"))
                    (constantly t))
                 (let ((filesystem *completion-test-filesystem*))
                   (let ((nshell.presentation::*repl-filesystem* filesystem))
                     (let ((original-cache-get
                             (symbol-function
                              'nshell.domain.completion::%path-command-directory-cache-get))
                           (original-filesystem-constructor
                             (symbol-function
                              'nshell.infrastructure.acl:make-host-filesystem)))
                       (with-temporary-functions
                           (('nshell.domain.completion::%path-command-directory-cache-get
                             (lambda (key stamp now)
                               (multiple-value-bind (entries foundp)
                                   (funcall original-cache-get key stamp now)
                                 (when foundp
                                   (incf cache-hits))
                                 (values entries foundp))))
                            ('nshell.infrastructure.acl:make-host-filesystem
                             (lambda ()
                               (incf adapter-creations)
                               (funcall original-filesystem-constructor))))
                         (expect (eq filesystem
                                     (nshell.application:shell-context-filesystem
                                      (nshell.presentation::%make-repl-shell-context)))
                                 :to-be-truthy)
                         (nshell.presentation::refresh-current-input-state-suggestion)
                         (expect "tool" :to-equal
                                 (nshell.presentation::input-state-suggestion
                                  nshell.presentation::*input-state*))
                         (nshell.presentation::refresh-current-input-state-suggestion)
                         (expect "tool" :to-equal
                                 (nshell.presentation::input-state-suggestion
                                  nshell.presentation::*input-state*))
                         (expect 1 :to-equal directory-reads)
                         (expect 1 :to-equal cache-hits)
                         (expect 0 :to-equal adapter-creations))))))))
        (nshell.domain.completion::%invalidate-path-command-cache))))
  (it "suggestion-refresh-ignores-completion-errors"
    (with-repl-test-state
      (let ((calls 0))
        (setf nshell.presentation::*input-state*
              (nshell.presentation:make-input-state
               :buffer "unmatched" :suggestion " tail"
               :suggestion-replacement "unmatched tail"))
        (with-temporary-function
            ((quote nshell.presentation::autosuggest-token-prefix)
             (lambda (&rest arguments)
               (declare (ignore arguments))
               (incf calls)
               (error "completion failed")))
          (nshell.presentation::refresh-current-input-state-suggestion)
          (expect 1 :to-equal calls)
          (expect (nshell.presentation:input-state-suggestion
                   nshell.presentation::*input-state*)
                  :to-be-null)
          (expect (nshell.presentation::input-state-suggestion-replacement
                   nshell.presentation::*input-state*)
                  :to-be-null)))))
  (it "repl-filesystem-boundary-uses-host-kit"
    "The REPL filesystem boundary distinguishes files from directories."
    (host-kit:with-temporary-directory (directory)
      (let ((file (merge-pathnames "entry.txt" directory)))
        (host-kit:write-file-string "entry" file)
        (expect (and (probe-file file)
                     (not (host-kit:directory-pathname-p file)))
                :to-be-truthy)
        (expect (and (probe-file directory)
                     (host-kit:directory-pathname-p directory))
                :to-be-truthy)
        (expect (probe-file "/definitely/not/a/nshell-file")
                :to-be-falsy)
        (expect (host-kit:directory-exists-p "/definitely/not/a/nshell-directory")
                :to-be-falsy)))))
(describe "repl abbreviation function status"
  (it "uses the callable status to accept an expansion"
    (with-repl-test-state
      (dolist (case (list (list 0 t) (list 7 nil) (list :other t)))
        (let* ((context (make-test-shell-context))
               (registry (nshell.application:context-shell-function-registry context))
               (binding (nshell.application:make-shell-function-binding
                         (lambda (context arguments position)
                           (declare (ignore context arguments position))
                           (values "expanded" (first case)))
                         nil "expand-test" nil nil)))
          (nshell.application:register-shell-function registry "expand-test" binding)
          (with-temporary-function
              ('nshell.presentation::%make-repl-shell-context (lambda () context))
            (multiple-value-bind (output success-p)
                (nshell.presentation::%invoke-repl-abbreviation-function "expand-test" "x")
              (expect "expanded" :to-equal output)
              (expect (second case) :to-be success-p))))))
    (with-repl-test-state
      (host-kit:with-temporary-directory (config-home)
        (let* ((file (merge-pathnames #P"nshell/functions/p2-abbr-failure.nsh"
                                      (uiop:ensure-directory-pathname config-home)))
               (environment (nshell.domain.environment:env-set
                             (nshell.domain.environment:make-default-environment)
                             "XDG_CONFIG_HOME" (namestring config-home) t))
               (context (nshell.application:make-shell-context :environment environment)))
          (ensure-directories-exist file)
          (with-open-file (stream file :direction :output :if-exists :supersede)
            (write-line "(defun p2-abbr-failure (x) (status (false)))" stream))
          (with-temporary-function
              ('nshell.presentation::%make-repl-shell-context (lambda () context))
            (multiple-value-bind (output success-p)
                (nshell.presentation::%invoke-repl-abbreviation-function "p2-abbr-failure" "x")
              (declare (ignore output))
              ;; A defun reports status 0 (L4.5), so its expansion is accepted.
              (expect t :to-be success-p))))))
    (with-repl-test-state
      (let ((context (make-test-shell-context)))
        (nshell.application:source-lines
         context
         (list "(defcmd p2-abbr-defcmd (x) (status (false)))"))
        (with-temporary-function
            ('nshell.presentation::%make-repl-shell-context (lambda () context))
          (multiple-value-bind (output success-p)
              (nshell.presentation::%invoke-repl-abbreviation-function "p2-abbr-defcmd" "x")
            (declare (ignore output))
            (expect nil :to-be success-p)))))))
