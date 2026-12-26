(in-package #:nshell/test)

(defun %snapshot-export-render ()
  (with-stable-repl-prompt ()
    (with-fixed-terminal-size (24 80)
      (capture-standard-output
        (nshell.presentation::render-prompt-cont)))))

(defun %snapshot-export-inode (path)
  (sb-posix:stat-ino (sb-posix:stat path)))

(defun %call-with-snapshot-export-session (state-directory session-id thunk)
  (let ((nshell.feature.assistant:*assistant-state-directory-path-override*
          state-directory)
        (nshell.application:*job-monitor*
          (nshell.domain.job-control:make-job-monitor)))
    (with-repl-test-state
      (setf nshell.presentation::*interactive-terminal-installed-p* t
            nshell.presentation::*assistant-session-id* session-id
            nshell.presentation::*input-state*
              (nshell.presentation::make-repl-input-state)
            nshell.presentation::*last-command-text* "false"
            nshell.presentation::*last-exit-code* 1
            nshell.presentation::*last-command-duration-ms* 5)
      (with-temporary-function
          ('nshell.infrastructure.acl:get-git-status
           (lambda (directory)
             (declare (ignore directory))
             (values "main" nil t)))
        (funcall thunk)))))

(describe "assistant-state-export-contracts"
  (it "writes redacted transcript and snapshot once at the prompt boundary"
    (host-kit:with-temporary-directory (directory)
      (let* ((state-directory (merge-pathnames "state/" directory))
             (transcript-session "integration-session")
             (transcript-path
               (merge-pathnames
                (format nil "transcript-~a.jsonl" transcript-session)
                state-directory))
             (snapshot-path (merge-pathnames "snapshot.json" state-directory)))
        (let ((nshell.feature.assistant:*assistant-state-directory-path-override*
                state-directory)
              (nshell.application:*job-monitor*
                (nshell.domain.job-control:make-job-monitor)))
          (with-repl-test-state
            (setf nshell.presentation::*interactive-terminal-installed-p* t
                  nshell.presentation::*assistant-session-id* transcript-session
                  nshell.presentation::*input-state*
                    (nshell.presentation::make-repl-input-state)
                  nshell.presentation::*last-command-text*
                    "printf ghp_12345678901234567890"
                  nshell.presentation::*last-exit-code* 7
                  nshell.presentation::*last-command-duration-ms* 42
                  nshell.presentation::*assistant-pending-transcript*
                    (list :session-id transcript-session
                          :timestamp 123
                          :cwd "/tmp/project"
                          :text "printf ghp_12345678901234567890"
                          :exit 7
                          :duration-ms 42
                          :origin :proposal
                          :output-head
                          (format nil
                                  "visible~%secret-value~%ghp_12345678901234567890~%-----BEGIN PRIVATE KEY-----~%private~%-----END PRIVATE KEY-----~%cat /tmp/private.env")
                          :denylist-paths '("*/private.env")
                          :denylist-commands '("cat")
                          :denylist-values '("secret-value")))
            (repl-test-set-env "API_TOKEN" "secret-value")
            (with-temporary-function
                ('nshell.infrastructure.acl:get-git-status
                 (lambda (directory)
                   (declare (ignore directory))
                   (values "main" t t)))
              (with-stable-repl-prompt ()
                (with-fixed-terminal-size (24 80)
                  (capture-standard-output
                    (nshell.presentation::render-prompt-cont)
                    (nshell.presentation::render-prompt-cont))))
            (let ((transcript (host-kit:read-file-string transcript-path))
                  (snapshot (host-kit:read-file-string snapshot-path)))
              (expect 1 :to-be (count #\Newline transcript))
              (expect (json-kit:parse transcript) :to-be-truthy)
              (expect (json-kit:parse snapshot) :to-be-truthy)
              (expect (search "\"cwd\":\"/tmp/project\"" transcript)
                      :to-be-truthy)
              (expect (search "\"exit\":7" snapshot) :to-be-truthy)
              (expect (search "\"origin\":\"proposal\"" transcript)
                      :to-be-truthy)
              (expect (search "\"API_TOKEN\"" snapshot) :to-be-truthy)
              (expect (search "visible" transcript) :to-be-truthy)
              (expect (search "\"branch\":\"main\"" transcript)
                      :to-be-truthy)
              (expect (search "\"branch\":\"main\"" snapshot)
                      :to-be-truthy)
              (expect (search "\"dirty\":true" transcript) :to-be-truthy)
              (expect (search "\"dirty\":true" snapshot) :to-be-truthy)
              (expect (search "\"ready\":true" transcript) :to-be-truthy)
              (expect (search "\"ready\":true" snapshot) :to-be-truthy)
              (expect nil :to-be (search "secret-value" transcript))
              (expect nil :to-be
                      (search "ghp_12345678901234567890" transcript))
              (expect nil :to-be (search "PRIVATE KEY" transcript))
              (expect nil :to-be (search "/tmp/private.env" transcript))
              (expect nil :to-be (search "secret-value" snapshot))
              (expect #o700
                      :to-equal
                      (logand (sb-posix:stat-mode
                               (sb-posix:stat state-directory)) #o777))
              (expect #o600
                      :to-equal
                      (logand (sb-posix:stat-mode
                               (sb-posix:stat transcript-path)) #o777))
              (expect #o600
                      :to-equal
                      (logand (sb-posix:stat-mode
                               (sb-posix:stat snapshot-path)) #o777)))))))))

  (it "marks pending Git status as explicitly unknown"
    (host-kit:with-temporary-directory (directory)
      (let* ((state-directory (merge-pathnames "state/" directory))
             (transcript-session "pending-session")
             (transcript-path
               (merge-pathnames
                (format nil "transcript-~a.jsonl" transcript-session)
                state-directory))
             (snapshot-path (merge-pathnames "snapshot.json" state-directory)))
        (let ((nshell.feature.assistant:*assistant-state-directory-path-override*
                state-directory)
              (nshell.application:*job-monitor*
                (nshell.domain.job-control:make-job-monitor)))
          (with-repl-test-state
            (setf nshell.presentation::*interactive-terminal-installed-p* t
                  nshell.presentation::*assistant-session-id* transcript-session
                  nshell.presentation::*input-state*
                    (nshell.presentation::make-repl-input-state)
                  nshell.presentation::*assistant-pending-transcript*
                    (list :session-id transcript-session
                          :timestamp 456
                          :cwd "/tmp/pending-project"
                          :text "true"
                          :exit 0
                          :duration-ms 1
                          :origin :typed
                          :output-head ""
                          :denylist-paths
                          nshell.feature.assistant:+assistant-default-denylist-paths+
                          :denylist-commands
                          nshell.feature.assistant:+assistant-default-denylist-commands+
                          :denylist-values nil))
            (with-temporary-function
                ('nshell.infrastructure.acl:get-git-status
                 (lambda (directory)
                   (declare (ignore directory))
                   (values nil nil nil)))
              (with-stable-repl-prompt ()
                (with-fixed-terminal-size (24 80)
                  (capture-standard-output
                    (nshell.presentation::render-prompt-cont)))))
            (let ((transcript (host-kit:read-file-string transcript-path))
                  (snapshot (host-kit:read-file-string snapshot-path)))
              (expect (search "\"branch\":null" transcript) :to-be-truthy)
              (expect (search "\"branch\":null" snapshot) :to-be-truthy)
              (expect (search "\"dirty\":null" transcript) :to-be-truthy)
              (expect (search "\"dirty\":null" snapshot) :to-be-truthy)
              (expect (search "\"ready\":false" transcript) :to-be-truthy)
              (expect (search "\"ready\":false" snapshot) :to-be-truthy)))))))

  (it "does not create state files for batch or script execution"
    (host-kit:with-temporary-directory (directory)
      (let ((state-directory (merge-pathnames "state/" directory))
            (script-path (merge-pathnames "script.nsh" directory)))
        (host-kit:write-file-string (format nil "true~%") script-path)
        (let ((nshell.feature.assistant:*assistant-state-directory-path-override*
                state-directory))
          (expect 0 :to-be
                  (nshell.presentation:run-repl-batch :line "true"))
          (expect 0 :to-be
                  (nshell.presentation:run-repl-script script-path))
          (expect nil :to-be (probe-file state-directory))
          (expect nil :to-be
                  (probe-file
                   (merge-pathnames "snapshot.json" state-directory)))))))

  (it "writes snapshot.json with the documented fields and one trailing newline"
    (host-kit:with-temporary-directory (directory)
      (let* ((state-directory (merge-pathnames "state/" directory))
             (snapshot-path (merge-pathnames "snapshot.json" state-directory)))
        (%call-with-snapshot-export-session
         state-directory "shape-session"
         (lambda ()
           (%snapshot-export-render)
           (let* ((content (host-kit:read-file-string snapshot-path))
                  (object (json-kit:parse content
                                          :object-type :alist
                                          :array-type :list
                                          :false-value :false)))
             (expect '("cwd" "git" "jobs" "last" "env-names" "session-id" "ai")
                     :to-equal (mapcar #'car object))
             (expect (cdr (assoc "cwd" object :test #'string=)) :to-be-truthy)
             (expect '(("branch" . "main") ("dirty" . :false) ("ready" . t))
                     :to-equal (cdr (assoc "git" object :test #'string=)))
             (expect nil :to-be (cdr (assoc "jobs" object :test #'string=)))
             (expect '(("text" . "false") ("exit" . 1) ("duration-ms" . 5))
                     :to-equal (cdr (assoc "last" object :test #'string=)))
             (expect "shape-session"
                     :to-equal (cdr (assoc "session-id" object :test #'string=)))
             (expect '("connected" "turns" "tokens")
                     :to-equal
                     (mapcar #'car (cdr (assoc "ai" object :test #'string=))))
             (expect #\Newline :to-be (char content (1- (length content))))
             (expect 1 :to-be (count #\Newline content))))))))

  (it "rewrites snapshot.json only when its content changes"
    (host-kit:with-temporary-directory (directory)
      (let* ((state-directory (merge-pathnames "state/" directory))
             (snapshot-path (merge-pathnames "snapshot.json" state-directory)))
        (%call-with-snapshot-export-session
         state-directory "first-session"
         (lambda ()
           ;; Every write renames a newly created file over the path, so the
           ;; inode at the path changes exactly when a write happened.
           (%snapshot-export-render)
           (let ((first-inode (%snapshot-export-inode snapshot-path)))
             (%snapshot-export-render)
             (%snapshot-export-render)
             (expect first-inode :to-be (%snapshot-export-inode snapshot-path))
             (setf nshell.presentation::*last-command-text* "true"
                   nshell.presentation::*last-exit-code* 0)
             (%snapshot-export-render)
             (let ((second-inode (%snapshot-export-inode snapshot-path)))
               (expect first-inode :not :to-be second-inode)
               (expect (search "\"exit\":0"
                               (host-kit:read-file-string snapshot-path))
                       :to-be-truthy)
               (%snapshot-export-render)
               (expect second-inode
                       :to-be (%snapshot-export-inode snapshot-path))
               (setf nshell.presentation::*assistant-session-id*
                     "second-session")
               (%snapshot-export-render)
               (expect second-inode
                       :not :to-be (%snapshot-export-inode snapshot-path))
               (expect (search "\"session-id\":\"second-session\""
                               (host-kit:read-file-string snapshot-path))
                       :to-be-truthy))))))))

  (it "rewrites unchanged snapshot content after the file is removed or replaced"
    (host-kit:with-temporary-directory (directory)
      (let* ((state-directory (merge-pathnames "state/" directory))
             (snapshot-path (merge-pathnames "snapshot.json" state-directory))
             (other-path (merge-pathnames "other-session.json" state-directory)))
        (%call-with-snapshot-export-session
         state-directory "replaced-session"
         (lambda ()
           (%snapshot-export-render)
           (delete-file snapshot-path)
           (%snapshot-export-render)
           (expect (search "\"session-id\":\"replaced-session\""
                           (host-kit:read-file-string snapshot-path))
                   :to-be-truthy)
           ;; Another nshell session publishes its own snapshot by rename.
           (host-kit:write-file-string "{}" other-path)
           (rename-file other-path snapshot-path)
           (%snapshot-export-render)
           (expect (search "\"session-id\":\"replaced-session\""
                           (host-kit:read-file-string snapshot-path))
                   :to-be-truthy))))))

  (it "retries a snapshot write that failed even when the content is unchanged"
    (host-kit:with-temporary-directory (directory)
      (let* ((state-directory (merge-pathnames "state/" directory))
             (snapshot-path (merge-pathnames "snapshot.json" state-directory)))
        (%call-with-snapshot-export-session
         state-directory "failing-session"
         (lambda ()
           (with-temporary-function
               ('uiop:rename-file-overwriting-target
                (lambda (source target)
                  (declare (ignore source target))
                  (error "simulated rename failure")))
             (%snapshot-export-render))
           (expect nil :to-be (probe-file snapshot-path))
           (%snapshot-export-render)
           (expect (search "\"session-id\":\"failing-session\""
                           (host-kit:read-file-string snapshot-path))
                   :to-be-truthy))))))
)

(describe "assistant snapshot reuse"
  (it "reuses unchanged snapshots and refreshes every changed input"
    (:tags (quote (:p9-snapshot)))
    (let ((calls 0)
          (branch "main")
          (jobs nil)
          (ai (list :connected nil :turns 0 :tokens 0))
          (cwd (copy-seq "/tmp/first"))
          (last (list :text "first" :exit 0 :duration-ms 1))
          (names (list "EXAMPLE"))
          (values (list "example-value"))
          (paths nil)
          (commands nil)
          (session "reuse-session")
          (snapshots nil)
          (constructor (symbol-function (quote nshell.feature.assistant:make-assistant-snapshot))))
      (with-temporary-functions
          (((quote nshell.application::%assistant-export-git-state)
            (lambda (directory) (declare (ignore directory)) (list :branch branch :dirty nil :ready-p t)))
           ((quote nshell.application::%assistant-export-job-listings)
            (lambda () jobs))
           ((quote nshell.application::%assistant-export-ai-state)
            (lambda () ai))
           ((quote nshell.feature.assistant:make-assistant-snapshot)
            (lambda (&rest arguments) (incf calls) (apply constructor arguments)))
           ((quote nshell.feature.assistant:write-assistant-snapshot)
            (lambda (snapshot) (push (nshell.feature.assistant:assistant-snapshot-payload snapshot) snapshots) t)))
        (flet ((export-snapshot-test ()
                 (nshell.application:export-assistant-snapshot
                  :session-id session :cwd cwd :last last :env-names names
                  :denylist-paths paths :denylist-commands commands :denylist-values values)
                 (expect (equalp (first snapshots)
                                 (nshell.feature.assistant:assistant-snapshot-payload
                                  (funcall constructor :session-id session :cwd cwd :last last
                                           :env-names names :git (list :branch branch :dirty nil :ready-p t)
                                           :jobs jobs :ai ai :denylist-paths paths :denylist-commands commands
                                           :denylist-values values)))
                         :to-be-truthy)))
          (export-snapshot-test)
          (export-snapshot-test)
          (expect 1 :to-be calls)
          (expect (first snapshots) :to-equal (second snapshots))
          (setf (char cwd 5) #\X)
          (export-snapshot-test)
          (expect 2 :to-be calls)
          (setf branch "topic")
          (export-snapshot-test)
          (expect 3 :to-be calls)
          (setf jobs (list (list (cons "id" 1) (cons "status" "running") (cons "command" "sleep"))))
          (export-snapshot-test)
          (expect 4 :to-be calls)
          (setf (getf last :exit) 1)
          (export-snapshot-test)
          (expect 5 :to-be calls)
          (setf names (list "CHANGED"))
          (export-snapshot-test)
          (expect 6 :to-be calls)
          (setf values (list "different-value"))
          (export-snapshot-test)
          (expect 7 :to-be calls)
          (setf session "new-session")
          (export-snapshot-test)
          (expect 8 :to-be calls)
          (setf (getf ai :turns) 1)
          (export-snapshot-test)
          (expect 9 :to-be calls)
          (setf (getf last :text) "echo freshmarker"
                values (vector "unmatched"))
          (export-snapshot-test)
          (expect 10 :to-be calls)
          (setf (aref values 0) "freshmarker")
          (export-snapshot-test)
          (expect 11 :to-be calls)
          (setf (getf last :text) "secret-command /tmp/private-file"
                values nil)
          (export-snapshot-test)
          (expect 12 :to-be calls)
          (setf paths (list "/tmp/private-file"))
          (export-snapshot-test)
          (expect 13 :to-be calls)
          (setf commands (list "secret-command"))
          (export-snapshot-test)
          (expect 14 :to-be calls))))))

(describe "assistant exports after input changes"
  (it "uses current environment values for snapshot, audit and transcript"
    (:tags (quote (:p9-snapshot)))
    (with-repl-test-state
      (let ((nshell.application::*assistant-snapshot-cache* nil)
            (nshell.application:*job-monitor* (nshell.domain.job-control:make-job-monitor))
            (audit-values nil)
            (transcript-values nil)
            (snapshot-payload nil)
            (boundary (nshell.feature.assistant:make-assistant-model-boundary
                       :start-fn (lambda () t)
                       :request-fn (lambda (generation payload) (declare (ignore generation payload)) t)
                       :poll-fn (lambda (generation) (declare (ignore generation)) (values nil nil))
                       :stop-fn (lambda () t))))
        (setf nshell.presentation::*interactive-terminal-installed-p* t
              nshell.presentation::*assistant-session-id* "current-session"
              nshell.presentation::*last-command-text* "echo fresh-marker"
              nshell.presentation::*history-persistence-enabled-p* nil
              nshell.feature.assistant:*assistant-boundaries*
              (nshell.feature.assistant:make-assistant-boundary-context boundary))
        (repl-test-set-env "P9_VALUE" "old-marker" t)
        (with-temporary-functions
            (((quote nshell.infrastructure.acl:get-git-status)
              (lambda (directory) (declare (ignore directory)) (values nil nil t)))
             ((quote nshell.feature.assistant:write-assistant-snapshot)
              (lambda (snapshot)
                (setf snapshot-payload (nshell.feature.assistant:assistant-snapshot-payload snapshot))
                t))
             ((quote nshell.application:export-assistant-transcript)
              (lambda (&rest arguments) (setf transcript-values (getf arguments :denylist-values)) t))
             ((quote nshell.feature.assistant:append-assistant-audit-entry)
              (lambda (payload summary &key denylist-values &allow-other-keys)
                (declare (ignore payload summary)) (setf audit-values denylist-values) t))
             ((quote nshell.presentation::render-prompt-cont) (lambda () nil))
             ((quote nshell.presentation::render-assistant-progress-panel)
              (lambda (started-at) (declare (ignore started-at)) nil)))
          (nshell.presentation::%export-prompt-state)
          (expect (search "fresh-marker"
                          (cdr (assoc "text" (cdr (assoc "last" snapshot-payload :test (function string=)))
                                      :test (function string=))))
                  :to-be-truthy)
          (repl-test-set-env "P9_VALUE" "fresh-marker" t)
          (nshell.presentation::%export-prompt-state)
          (expect (search "fresh-marker"
                          (cdr (assoc "text" (cdr (assoc "last" snapshot-payload :test (function string=)))
                                      :test (function string=))))
                  :to-be-falsy)
          (repl-test-set-env "P9_ADDED" "new-marker" t)
          (nshell.presentation::%export-prompt-state)
          (expect (find "P9_ADDED" (cdr (assoc "env-names" snapshot-payload :test (function string=)))
                        :test (function string=))
                  :to-be-truthy)
          (with-repl-input-state (:mode :ask-waiting :buffer "question" :cursor-pos 8)
            (nshell.presentation::%process-ask-submit-output-event))
          (expect (member "fresh-marker" audit-values :test (function string=)) :to-be-truthy)
          (with-repl-input-state (:buffer "true" :cursor-pos 4)
            (capture-process-output-event :execute))
          (nshell.presentation::%export-prompt-state)
          (expect (member "fresh-marker" transcript-values :test (function string=)) :to-be-truthy))))))
