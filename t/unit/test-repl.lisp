(in-package #:nshell/test)

(describe "file picker symlinks"
  (it "includes links to regular files without traversing directory links"
    (host-kit:with-temporary-directory (directory)
      (let ((file (merge-pathnames "pixel.png" directory))
            (link (merge-pathnames "alias.png" directory))
            (directory-link (merge-pathnames "directory-link" directory)))
        (with-open-file (stream file :direction :output :if-exists :error)
          (write-string "test" stream))
        (sb-posix:symlink (namestring file) (namestring link))
        (sb-posix:symlink (namestring directory) (namestring directory-link))
        (expect (quote ("alias.png" "pixel.png")) :to-equal
                (nshell.presentation::%file-picker-files (namestring directory) (constantly nil)))))))

(describe "file picker enumeration"
  (it "does not wait for a cancelled worker blocked in the filesystem"
    (let* ((gate (sb-thread:make-semaphore :count 0))
           (worker (nshell.presentation::%make-file-picker-worker))
           (nshell.presentation::*file-picker-worker* worker)
           (thread (sb-thread:make-thread (lambda () (sb-thread:wait-on-semaphore gate)))))
      (declare (special nshell.presentation::*file-picker-worker*))
      (setf (nshell.presentation::%file-picker-worker-thread worker) thread)
      (let ((stopper (sb-thread:make-thread
                      (lambda ()
                        (let ((nshell.presentation::*file-picker-worker* worker))
                          (nshell.presentation::%stop-file-picker-worker))))))
        (unwind-protect
             (progn
               (expect :finished :to-be
                       (sb-thread:join-thread stopper :timeout 1 :default :timed-out))
               (expect t :to-be (sb-thread:thread-alive-p thread))
               (expect t :to-be (nshell.presentation::%file-picker-worker-cancelled worker)))
          (sb-thread:signal-semaphore gate)
          (sb-thread:join-thread stopper :default nil)
          (sb-thread:join-thread thread :default nil)))))

  (it "enumerates files without following directory symlinks and honors cancellation"
    (host-kit:with-temporary-directory (directory)
      (let* ((subdirectory (merge-pathnames "sub/" directory))
             (file (merge-pathnames "sub/example.txt" directory))
             (link (merge-pathnames "loop" subdirectory)))
        (ensure-directories-exist subdirectory)
        (with-open-file (stream file :direction :output :if-exists :error)
          (write-string "example" stream))
        (sb-posix:symlink (namestring directory) (namestring link))
        (expect '("sub/example.txt")
                :to-equal
                (nshell.presentation::%file-picker-files (namestring directory)
                                                        (constantly nil)))
        (expect nil :to-equal
                (nshell.presentation::%file-picker-files (namestring directory)
                                                        (constantly t)))))))

(describe "clipboard command selection"
  (it-each (("pbcopy") ("wl-copy") ("xclip"))
      "uses a fake ~a executable with the expected arguments"
      (program)
    (host-kit:with-temporary-directory (directory)
      (let* ((executable (merge-pathnames program directory))
             (arguments-path (merge-pathnames "arguments" directory))
             (input-path (merge-pathnames "input" directory))
             (old-path (host-kit:getenv "PATH"))
             (shell (string-trim '(#\Newline #\Return)
                                 (uiop:run-program '("sh" "-c" "command -v sh")
                                                   :output :string))))
        (with-open-file (out executable :direction :output :if-exists :error)
          (format out "#!~a~%printf '%s\\n' \"$#\" \"$@\" > ~a~%IFS= read -r value; printf '%s' \"$value\" > ~a~%"
                  shell
                  (nshell.domain.parsing::%shell-quote (namestring arguments-path))
                  (nshell.domain.parsing::%shell-quote (namestring input-path))))
        (sb-posix:chmod (namestring executable) #o700)
        (unwind-protect
             (progn
               (sb-posix:setenv "PATH" (namestring directory) 1)
               (let ((nshell.infrastructure.terminal::*clipboard-host-writer*
                       #'nshell.infrastructure.terminal::%write-host-clipboard))
                 (expect :host :to-be
                         (nshell.infrastructure.terminal:copy-to-clipboard
                          "sample text" (make-string-output-stream))))
               (expect (if (string= program "xclip")
                           (format nil "2~%-selection~%clipboard") "0") :to-equal
                       (string-right-trim '(#\Newline) (uiop:read-file-string arguments-path)))
               (expect "sample text" :to-equal (uiop:read-file-string input-path)))
          (if old-path (sb-posix:setenv "PATH" old-path 1)
              (sb-posix:unsetenv "PATH")))))))

(describe "repl-tests"
  (it "repl-state-tables-are-isolated-and-resettable"
    "REPL table state is dynamically isolated and can be reset as one unit."
    (with-repl-test-state
      (let ((outer-aliases nshell.presentation::*aliases*)
            (outer-cache nshell.presentation::*completion-help-cache*))
        (setf (gethash "alias" nshell.presentation::*aliases*) "true"
              (gethash "help" nshell.presentation::*completion-help-cache*) "cached")
        (nshell.presentation::%reset-repl-state-tables)
        (expect nil :to-be
                (gethash "alias" nshell.presentation::*aliases*))
        (expect nil :to-be
                (gethash "help" nshell.presentation::*completion-help-cache*))
        (expect nil :to-be (eq outer-aliases nshell.presentation::*aliases*))
        (expect t :to-be (eq outer-cache nshell.presentation::*completion-help-cache*)))
      (let ((tables (multiple-value-list
                      (nshell.presentation::%make-repl-state-tables))))
        (expect 5 :to-equal (length tables))
        (expect t :to-be (every #'hash-table-p tables))
        (expect 'equal :to-equal (hash-table-test (first tables)))
        (expect 'eql :to-equal (hash-table-test (fifth tables))))))

  (it "repl-entrypoints-are-public"
    "CLI-facing REPL entrypoints should be exported presentation APIs."
    (expect (fboundp 'nshell.presentation:run-repl) :to-be-truthy)
    (expect (fboundp 'nshell.presentation:run-repl-batch) :to-be-truthy)
    (expect (fboundp 'nshell.presentation:run-repl-script) :to-be-truthy))

  (it "repl-batch-returns-last-exit-code"
    "Batch execution should return the last command status for process exit."
    (with-repl-test-state
      (let ((code (nshell.presentation:run-repl-batch :line "false")))
        (expect 1 :to-equal code)
        (expect 1 :to-equal nshell.presentation::*last-exit-code*)
        (expect (format nil "batch output~%")
        :to-equal
        (capture-standard-output
          (nshell.presentation:run-repl-batch
           :line "echo batch output"))))))

  (it "repl-copy-output-event-copies-first-kill-ring-selection"
    "The copy output event sends the first kill-ring selection before redrawing the prompt."
    (with-repl-test-state
      (let ((nshell.infrastructure.terminal::*clipboard-host-writer* nil))
        (with-stable-repl-prompt (:text "PROMPT> ")
          (with-fixed-terminal-size (24 80)
            (with-repl-input-state (:kill-ring '("first" "second"))
              (let* ((output (capture-process-output-event :copy))
                     (clipboard (format nil "~C]52;c;Zmlyc3Q=~C" #\Esc #\Bell))
                     (clipboard-position (search clipboard output))
                     (prompt-position (search "PROMPT> " output)))
                (expect clipboard-position :to-be-truthy)
                (expect prompt-position :to-be-truthy)
                (expect (< clipboard-position prompt-position) :to-be-truthy))))))))

  (it "repl-copy-output-event-prefers-host-clipboard"
    "A working host clipboard writer should receive text without emitting OSC 52."
    (with-repl-test-state
      (let ((copied nil))
        (let ((nshell.infrastructure.terminal::*clipboard-host-writer*
                (lambda (text)
                  (setf copied text)
                  t)))
          (with-stable-repl-prompt (:text "PROMPT> ")
            (with-fixed-terminal-size (24 80)
              (with-repl-input-state (:kill-ring '("first"))
                (let ((output (capture-process-output-event :copy)))
                  (expect "first" :to-equal copied)
                  (expect (search (format nil "~C]52;" #\Esc) output)
                          :to-be-null)
                  (expect (search "PROMPT> " output) :to-be-truthy)))))))))

  (it "repl-copy-output-event-falls-back-to-osc52-on-host-failure"
    "A failed host clipboard writer should fall back to the terminal clipboard transport."
    (with-repl-test-state
      (let ((attempts 0))
        (let ((nshell.infrastructure.terminal::*clipboard-host-writer*
                (lambda (text)
                  (declare (ignore text))
                  (incf attempts)
                  nil)))
          (with-stable-repl-prompt (:text "PROMPT> ")
            (with-fixed-terminal-size (24 80)
              (with-repl-input-state (:kill-ring '("first"))
                (let ((output (capture-process-output-event :copy)))
                  (expect 1 :to-equal attempts)
                  (expect (search (format nil "~C]52;" #\Esc) output)
                          :to-be-truthy)
                  (expect (search "PROMPT> " output) :to-be-truthy)))))))))

  (it "repl-clipboard-put-event-inserts-the-host-clipboard-text"
    "The clipboard put event reads the host paste command and never queries the terminal."
    (with-repl-test-state
      (let ((nshell.infrastructure.terminal::*clipboard-host-reader*
              (lambda () "XY")))
        (with-stable-repl-prompt (:text "PROMPT> ")
          (with-fixed-terminal-size (24 80)
            (with-repl-input-state (:mode :vi-command :buffer "ab" :cursor-pos 0)
              (let ((nshell.presentation::*vi-mode-enabled* t)
                    (output (capture-process-output-event :clipboard-put-after)))
                (expect "aXYb" :to-equal
                        (nshell.presentation:input-state-buffer
                         nshell.presentation::*input-state*))
                (expect (search (format nil "~C]52;" #\Esc) output) :to-be-null))))))))

  (it "host-clipboard-read-gives-up-on-a-paste-command-that-never-finishes"
    "A hung paste command is killed at the clipboard limit and counts as an empty clipboard."
    (let ((nshell.infrastructure.terminal::+host-paste-commands+ '(("sleep" "30")))
          (nshell.infrastructure.terminal::*host-clipboard-timeout* 0.3)
          (start (get-internal-real-time)))
      (expect nil :to-be (nshell.infrastructure.terminal::%read-host-clipboard))
      (expect (< (/ (- (get-internal-real-time) start) internal-time-units-per-second)
                 10)
              :to-be-truthy)))

  (it "read-key-cont-renders-after-pending-terminal-resize"
    "A pending terminal resize redraws without reading another key."
    (with-repl-test-state
      (let ((rendered nil))
        (with-temporary-functions
            (('nshell.infrastructure.acl:consume-terminal-resize-p
              (lambda () t))
             ('nshell.presentation::render-prompt-cont
              (lambda ()
                (setf rendered t))))
          (let ((continuation (nshell.presentation::read-key-cont)))
            (expect (functionp continuation) :to-be-truthy)
            (funcall continuation)
            (expect rendered :to-be-truthy))))))

  (it "read-key-cont-skips-ignored-terminal-events-during-failure-explanation"
    "Cursor-position responses leave the last-command explanation available."
    (with-repl-test-state
      (let ((events (list (input-key-event :ignore)
                          (input-key-event :char #\x)))
            (reads 0))
        (setf nshell.presentation::*failure-explain-available-p* t)
        (with-temporary-functions
            (('nshell.infrastructure.acl:consume-terminal-resize-p
              (lambda () nil))
             ('nshell.infrastructure.terminal:read-key-event
              (lambda (&key interrupt-predicate)
                (declare (ignore interrupt-predicate))
                (incf reads)
                (pop events))))
          (let ((continuation (nshell.presentation::read-key-cont)))
            (expect (functionp continuation) :to-be-truthy)
            (let ((next (funcall continuation)))
              (expect (functionp next) :to-be-truthy)
              (expect t :to-be nshell.presentation::*failure-explain-available-p*)
              (expect 2 :to-equal reads)))))))
  (it "read-key-cont-passes-the-sigint-predicate"
    "The REPL passes pending SIGINT detection into terminal input."
    (with-repl-test-state
      (with-repl-input-state (:buffer "" :cursor-pos 0)
        (let ((event (input-key-event :char #\x))
              (reduced-state (input-state :buffer "x" :cursor-pos 1))
              (received-predicate nil)
              (received-reduction nil)
              (processed-output nil))
          (with-temporary-functions
              (('nshell.infrastructure.acl:consume-terminal-resize-p
                (lambda () nil))
               ('nshell.infrastructure.terminal:read-key-event
                (lambda (&key interrupt-predicate)
                  (setf received-predicate interrupt-predicate)
                  event))
               ('nshell.presentation:reduce-input-state
                (lambda (state key-event)
                  (setf received-reduction (list state key-event))
                  (values reduced-state :redraw)))
               ('nshell.presentation::process-output-event
                (lambda (output-event)
                  (setf processed-output output-event)
                  nil)))
            (let ((continuation (nshell.presentation::read-key-cont)))
              (expect (functionp received-predicate) :to-be-truthy)
              (expect (functionp continuation) :to-be-truthy)
              (funcall continuation)
              (expect reduced-state :to-be nshell.presentation::*input-state*)
              (expect event :to-be (second received-reduction))
              (expect :redraw :to-be processed-output)))))))

  (it "read-key-cont-clears-input-before-consuming-keys-buffered-after-sigint"
    "A SIGINT arriving during a key read clears the old line before queued keys are submitted."
    (with-repl-test-state
      (with-repl-input-state
          (:buffer "unknown-tool "
           :cursor-pos (length "unknown-tool ")
           :completion-base-buffer "unknown-tool "
           :completion-base-cursor (length "unknown-tool ")
           :last-candidates (list "tool")
           :completion-pager (list :query "" :index 0))
        (let ((interrupt-polls 0)
              (buffer-after-interrupt :not-seen)
              (executed-input nil))
          (with-input-from-string
              (*standard-input* (format nil "echo~c" (code-char 13)))
            (with-temporary-functions
                (('nshell.infrastructure.acl:consume-terminal-resize-p
                  (lambda () nil))
                 ('nshell.infrastructure.acl:consume-sigint-received-p
                  (lambda ()
                    (incf interrupt-polls)
                    (= interrupt-polls 2)))
                 ('nshell.infrastructure.acl:consume-shell-termination-status
                  (lambda () nil))
                 ('nshell.presentation::process-output-event
                  (lambda (output-event)
                    (when (eq output-event :execute)
                      (setf executed-input
                            (nshell.presentation:input-state-buffer
                             nshell.presentation::*input-state*)))
                    (when (and (eq buffer-after-interrupt :not-seen)
                               (>= interrupt-polls 2))
                      (setf buffer-after-interrupt
                            (nshell.presentation:input-state-buffer
                             nshell.presentation::*input-state*)))
                    nil)))
              (loop repeat 6
                    for continuation = (nshell.presentation::read-key-cont)
                    do (expect (functionp continuation) :to-be-truthy)
                       (funcall continuation))
              (expect "" :to-equal buffer-after-interrupt)
              (expect "echo" :to-equal executed-input)))))))

  (it "read-key-cont-commits-an-ask-panel-on-v"
    "The physical v key commits an ask panel through read-key-event."
    (with-repl-test-state
      (let ((committed 0)
            (rendered 0))
        (setf nshell.presentation::*assistant-request-kind* :ask
              nshell.presentation::*transient-panel-rendered-lines* 1
              nshell.presentation::*transient-panel-content* '("ask panel"))
        (with-temporary-functions
            (('nshell.infrastructure.acl:consume-terminal-resize-p
              (lambda () nil))
             ('nshell.infrastructure.terminal:read-key-event
              (lambda (&key interrupt-predicate)
                (declare (ignore interrupt-predicate))
                (input-key-event :char #\v)))
             ('nshell.presentation::commit-transient-panel-to-scrollback
              (lambda () (incf committed)))
             ('nshell.presentation::reset-rendered-prompt-state
              (lambda () nil))
             ('nshell.presentation::render-prompt-cont
              (lambda () (incf rendered))))
          (funcall (nshell.presentation::read-key-cont)))
        (expect 1 :to-equal committed)
        (expect 1 :to-equal rendered)
        (expect :ask :to-be nshell.presentation::*assistant-request-kind*))))

  (it "read-key-cont-commits-an-explain-panel-on-v"
    "The physical v key commits an explain panel through read-key-event."
    (with-repl-test-state
      (let ((committed 0))
        (setf nshell.presentation::*assistant-request-kind* :explain
              nshell.presentation::*transient-panel-rendered-lines* 1
              nshell.presentation::*transient-panel-content* '("explain panel"))
        (with-temporary-functions
            (('nshell.infrastructure.acl:consume-terminal-resize-p
              (lambda () nil))
             ('nshell.infrastructure.terminal:read-key-event
              (lambda (&key interrupt-predicate)
                (declare (ignore interrupt-predicate))
                (input-key-event :char #\v)))
             ('nshell.presentation::commit-transient-panel-to-scrollback
              (lambda () (incf committed)))
             ('nshell.presentation::reset-rendered-prompt-state
              (lambda () nil))
             ('nshell.presentation::render-prompt-cont
              (lambda () nil)))
          (funcall (nshell.presentation::read-key-cont)))
        (expect 1 :to-equal committed)
        (expect :explain :to-be nshell.presentation::*assistant-request-kind*))))
  (it "read-key-cont-expands-panel-in-vi-command-mode" (with-repl-test-state (with-repl-input-state (:mode :vi-command :buffer "abc" :cursor-pos 1) (let ((committed 0)) (setf nshell.presentation::*transient-panel-rendered-lines* 1 nshell.presentation::*transient-panel-content* (quote ("explain panel"))) (with-temporary-functions (((quote nshell.infrastructure.acl:consume-terminal-resize-p) (lambda () nil)) ((quote nshell.infrastructure.terminal:read-key-event) (lambda (&key interrupt-predicate) (declare (ignore interrupt-predicate)) (input-key-event :char #\v))) ((quote nshell.presentation::commit-transient-panel-to-scrollback) (lambda () (incf committed))) ((quote nshell.presentation::reset-rendered-prompt-state) (lambda () nil)) ((quote nshell.presentation::render-prompt-cont) (lambda () nil))) (funcall (nshell.presentation::read-key-cont))) (expect 1 :to-equal committed) (expect :vi-command :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*)) (expect "abc" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))))))

  (it "read-key-cont-keeps-a-modal-panel-on-v"
    (with-repl-test-state
      (with-repl-input-state (:mode :ai-panel :buffer "keep" :cursor-pos 4 :panel-proposal "ls")
        (let ((committed 0))
          (setf nshell.presentation::*transient-panel-rendered-lines* 1
                nshell.presentation::*transient-panel-content* (quote ("candidate panel")))
          (with-temporary-functions
              (((quote nshell.infrastructure.acl:consume-terminal-resize-p) (lambda () nil))
               ((quote nshell.infrastructure.terminal:read-key-event)
                (lambda (&key interrupt-predicate) (declare (ignore interrupt-predicate)) (input-key-event :char (code-char 118))))
               ((quote nshell.presentation::commit-transient-panel-to-scrollback) (lambda () (incf committed)))
               ((quote nshell.presentation::render-prompt-cont) (lambda () nil)))
            (funcall (nshell.presentation::read-key-cont)))
          (expect 0 :to-equal committed)
          (expect "keep" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
          (expect "ls" :to-equal (nshell.presentation::input-state-panel-proposal nshell.presentation::*input-state*))))))

  (it "read-key-cont-keeps-a-modal-agent-panel-on-v"
    (with-repl-test-state
      (with-repl-input-state (:mode :ai-panel :buffer "task" :cursor-pos 4 :panel-proposal "ls")
        (let ((committed 0)
              (session (nshell.application:make-agent-session "list files" :max-steps 1)))
          (nshell.application:agent-session-propose-step session "ls")
          (setf nshell.presentation::*agent-session* session
                nshell.presentation::*transient-panel-rendered-lines* 1
                nshell.presentation::*transient-panel-content* (quote ("agent panel")))
          (with-temporary-functions
              (((quote nshell.infrastructure.acl:consume-terminal-resize-p) (lambda () nil))
               ((quote nshell.infrastructure.terminal:read-key-event)
                (lambda (&key interrupt-predicate) (declare (ignore interrupt-predicate)) (input-key-event :char (code-char 118))))
               ((quote nshell.presentation::commit-transient-panel-to-scrollback) (lambda () (incf committed)))
               ((quote nshell.presentation::render-prompt-cont) (lambda () nil)))
            (funcall (nshell.presentation::read-key-cont)))
          (expect 0 :to-equal committed)
          (expect session :to-be nshell.presentation::*agent-session*)
          (expect :awaiting-approval :to-equal
                  (nshell.application:agent-step-status (nshell.application:agent-session-current-step session)))))))

  (it "read-key-cont-stops-after-end-of-input"
    "End of input stops the REPL when no resize notification is pending."
    (with-repl-test-state
      (with-temporary-functions
          (('nshell.infrastructure.acl:consume-terminal-resize-p
            (lambda () nil))
           ('nshell.infrastructure.terminal:read-key-event
            (lambda (&key interrupt-predicate)
              (declare (ignore interrupt-predicate))
              nil)))
        (expect nshell.presentation::+repl-exit+ :to-be
                (nshell.presentation::read-key-cont))
        (expect nil :to-be nshell.presentation::*running*))))

  (it "read-key-cont-stops-after-sighup-with-explicit-exit"
    "A pending SIGHUP stops input and later reads return the exit sentinel."
    (with-repl-test-state
      (let ((status (+ 128 sb-unix:sighup))
            (termination-consumed-p nil)
            (read-calls 0))
        (with-temporary-functions
            (('nshell.infrastructure.acl:consume-terminal-resize-p
              (lambda () nil))
             ('nshell.infrastructure.acl:consume-shell-termination-status
              (lambda ()
                (unless termination-consumed-p
                  (setf termination-consumed-p t)
                  status)))
             ('nshell.infrastructure.terminal:read-key-event
              (lambda (&key interrupt-predicate)
                (incf read-calls)
                (funcall interrupt-predicate)
                nil)))
          (expect nshell.presentation::+repl-exit+ :to-be
                  (nshell.presentation::read-key-cont))
          (expect status :to-be nshell.presentation::*last-exit-code*)
          (expect nil :to-be nshell.presentation::*running*)
          (expect nshell.presentation::+repl-exit+ :to-be
                  (nshell.presentation::read-key-cont))
          (expect 1 :to-equal read-calls)))))

  (it "ctrl-d-warns-once-before-stopping-with-active-jobs"
    "Ctrl-D warns while jobs are active and exits on the next attempt."
    (with-repl-test-state
      (let* ((monitor (nshell.domain.job-control:make-job-monitor))
             (job (make-test-job 0 "sleep"))
             (job-id (nshell.domain.job-control:monitor-add-job monitor job))
             (first-continuation nil)
             (second-continuation t)
             (first-output nil)
             (second-output nil))
        (let ((nshell.application:*job-monitor* monitor)
              (nshell.application::*exit-warning-state* nil))
          (with-temporary-function
              ('nshell.infrastructure.acl:consume-children-changed-p
               (lambda () nil))
            (setf first-output
                  (with-output-to-string (out)
                    (let ((*standard-output* out))
                      (setf first-continuation
                            (nshell.presentation::%process-quit-output-event)))))
            (expect (search "exit: there are active jobs. Exit again to leave." first-output) :to-be-truthy)
            (expect (functionp first-continuation) :to-be-truthy)
            (expect t :to-be nshell.presentation::*running*)
            (expect job :to-be
                    (nshell.domain.job-control:monitor-find-job monitor job-id))
            (setf second-output
                  (with-output-to-string (out)
                    (let ((*standard-output* out))
                      (setf second-continuation
                            (nshell.presentation::%process-quit-output-event)))))
            (expect "" :to-equal second-output)
            (expect nshell.presentation::+repl-exit+ :to-be second-continuation)
            (expect nil :to-be nshell.presentation::*running*))))))

  (it "repl-eof-stops-the-assistant-before-terminal-cleanup"
    "EOF exits through the trampoline and runs model and terminal cleanup."
    (with-repl-test-state
      (let ((stop-calls 0)
            (restore-calls 0))
        (with-temporary-functions
            (('nshell.presentation::install-interactive-terminal
              (lambda () t))
             ('nshell.presentation::restore-interactive-terminal
              (lambda () (incf restore-calls)))
             ('nshell.infrastructure.acl:consume-terminal-resize-p
              (lambda () nil))
             ('nshell.infrastructure.terminal:read-key-event
              (lambda (&key interrupt-predicate)
                (declare (ignore interrupt-predicate))
                nil))
             ('nshell.feature.assistant:assistant-model-stop
              (lambda ()
                (incf stop-calls)
                (error "forced model stop failure"))))
          (expect 0 :to-equal
                  (nshell.presentation:run-repl
                   :load-config-p nil
                   :history-p nil))
          (expect 1 :to-equal stop-calls)
          (expect 1 :to-equal restore-calls)))))
  (it "run-repl-deletes-history-from-file-and-memory"
    (with-repl-test-state
      (with-temporary-output-file (path :prefix "nshell-h08-history")
        (let* ((nshell.infrastructure.persistence:*history-file-path-override* (pathname path))
               (old-command (sb-ext:posix-getenv "SCENARIO_COMMAND"))
               (old-text (sb-ext:posix-getenv "SCENARIO_HISTORY_TEXT"))
               (line1 "eval \"$SCENARIO_COMMAND\"")
               (line2 "history delete \"$SCENARIO_HISTORY_TEXT\"; echo H08_DELETE_FINISHED_$((1+1))")
               (events (read-key-events-from-string (format nil "~a~%~a~%exit~%" line1 line2)))
               (reads 0)
               (was-present nil)
               (output (make-string-output-stream)))
          (unwind-protect
               (progn
                 (sb-posix:setenv "SCENARIO_COMMAND" "echo H08_CREATED_$((1+1))" 1)
                 (sb-posix:setenv "SCENARIO_HISTORY_TEXT" line1 1)
                 (with-open-file (out path :direction :output :if-exists :supersede)
                   (dolist (text (list "echo H08_KEEP_BEFORE" line1 "echo H08_KEEP_AFTER"))
                     (let ((record (format nil "(:text ~S :timestamp 1 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)" text "/scenario/work")))
                       (format out "# nshell-history-v3 ~D~%~A~%" (length record) record))))
                 (with-stable-repl-prompt ()
                   (with-fixed-terminal-size (24 80)
                     (with-temporary-functions
                         (('nshell.presentation::install-interactive-terminal (lambda () t))
                          ('nshell.presentation::restore-interactive-terminal (lambda () nil))
                          ('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
                          ('nshell.feature.assistant:assistant-model-stop (lambda () nil))
                          ('nshell.infrastructure.terminal:read-key-event
                           (lambda (&rest args)
                             (declare (ignore args))
                             (incf reads)
                             (when (= reads (+ (length line1) 2))
                               (setf was-present
                                     (search "eval \\\"$SCENARIO_COMMAND\\\""
                                             (uiop:read-file-string path))))
                             (or (pop events) (error "REPL read past exit")))))
                       (let ((*standard-output* output) (*error-output* output))
                         (expect 0 :to-equal
                                 (nshell.presentation:run-repl :load-config-p nil :history-p t))))))
                 (let ((rendered (get-output-stream-string output))
                       (file (uiop:read-file-string path)))
                   (expect was-present :to-be-truthy)
                   (expect (search "H08_CREATED_2" rendered) :to-be-truthy)
                   (expect (search "H08_DELETE_FINISHED_2" rendered) :to-be-truthy)
                   (expect (search "eval \\\"$SCENARIO_COMMAND\\\"" file) :to-be-falsy)
                   (expect (member line1 (%history-refresh-texts) :test #'string=) :to-be-falsy)
                   (dolist (text (list "echo H08_KEEP_BEFORE" "echo H08_KEEP_AFTER"))
                     (expect (member text (%history-refresh-texts) :test #'string=) :to-be-truthy)
                     (expect (member text
                                     (mapcar #'nshell.infrastructure.persistence:history-record-text
                                             (nshell.infrastructure.persistence:load-history-file))
                                     :test #'string=)
                             :to-be-truthy))
                   (expect (member line2
                                   (mapcar #'nshell.infrastructure.persistence:history-record-text
                                           (nshell.infrastructure.persistence:load-history-file))
                                   :test #'string=)
                           :to-be-truthy)))
            (if old-command (sb-posix:setenv "SCENARIO_COMMAND" old-command 1)
                (sb-posix:unsetenv "SCENARIO_COMMAND"))
            (if old-text (sb-posix:setenv "SCENARIO_HISTORY_TEXT" old-text 1)
                (sb-posix:unsetenv "SCENARIO_HISTORY_TEXT")))))))
  (it "run-repl-searches-loaded-history-and-exits-search"
    (with-repl-test-state
      (with-temporary-output-file (path :prefix "nshell-h10-history")
        (let* ((nshell.infrastructure.persistence:*history-file-path-override* (pathname path))
               (events (append (list (input-key-event :ctrl-r))
                               (map 'list (lambda (ch) (input-key-event :char ch)) "TOKEN_MATCH")
                               (list (input-key-event :escape) (input-key-event :ctrl-a)
                                     (input-key-event :ctrl-k))
                               (read-key-events-from-string
                                (format nil "echo H10_AFTER_$((1+1))~%exit~%"))))
               (output (make-string-output-stream)))
          (with-open-file (out path :direction :output :if-exists :supersede)
            (format out "# nshell-history-v3 121~%(:text ~S :timestamp 1 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)~%"
                    "echo before H10_TOKEN_MATCH after" "/scenario/work"))
          (expect :escape :to-be
                  (nshell.infrastructure.terminal:key-event-type
                   (first (read-key-events-from-string (string #\Escape)))))
          (with-stable-repl-prompt ()
            (with-fixed-terminal-size (24 80)
              (with-temporary-functions
                  (('nshell.presentation::install-interactive-terminal (lambda () t))
                   ('nshell.presentation::restore-interactive-terminal (lambda () nil))
                   ('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
                   ('nshell.feature.assistant:assistant-model-stop (lambda () nil))
                   ('nshell.infrastructure.terminal:read-key-event
                    (lambda (&rest args) (declare (ignore args)) (or (pop events) (error "REPL read past exit")))))
                (let ((*standard-output* output))
                  (expect 0 :to-equal
                          (nshell.presentation:run-repl :load-config-p nil :history-p t))))))
          (let ((rendered (get-output-stream-string output)))
            (expect (search "履歴: TOKEN_MATCH  (1 件)" rendered) :to-be-truthy)
            (expect (search "before H10_TOKEN_MATCH after" rendered) :to-be-truthy)
            (expect (search "H10_AFTER_2" rendered) :to-be-truthy))))))
  (it "run-repl-recovers-and-replays-malformed-history"
    (with-repl-test-state
      (with-temporary-output-file (path :prefix "nshell-h13-history")
        (let* ((nshell.infrastructure.persistence:*history-file-path-override* (pathname path))
               (variables '(("SCENARIO_VALUE" "H13_RECOVERY_OK")
                            ("SCENARIO_BEFORE_RESULT" "H13_BEFORE_REPLAY_RESULT")
                            ("SCENARIO_AFTER_RESULT" "H13_AFTER_REPLAY_RESULT")))
               (previous (mapcar (lambda (pair) (cons (first pair) (sb-ext:posix-getenv (first pair)))) variables))
               (events (append (list (input-key-event :ctrl-r))
                               (map 'list (lambda (ch) (input-key-event :char ch)) "H13_BEFORE_CORRUPTION")
                               (list (input-key-event :right) (input-key-event :enter) (input-key-event :ctrl-r))
                               (map 'list (lambda (ch) (input-key-event :char ch)) "H13_AFTER_CORRUPTION")
                               (list (input-key-event :right) (input-key-event :enter))
                               (read-key-events-from-string (format nil "echo \"$SCENARIO_VALUE\"~%exit~%"))))
               (output (make-string-output-stream))
               (errors (make-string-output-stream)))
          (unwind-protect
               (progn
                 (dolist (pair variables) (sb-posix:setenv (first pair) (second pair) 1))
                 (with-open-file (out path :direction :output :if-exists :supersede)
                   (format out "# nshell-history-v3 144~%(:text \"echo \\\"$SCENARIO_BEFORE_RESULT\\\" # H13_BEFORE_CORRUPTION\" :timestamp 1 :cwd \"/scenario/work\" :exit-code 0 :duration-ms 1 :origin :typed)~%# nshell-history-v3 15~%(:text \"broken\"~%# nshell-history-v3 142~%(:text \"echo \\\"$SCENARIO_AFTER_RESULT\\\" # H13_AFTER_CORRUPTION\" :timestamp 1 :cwd \"/scenario/work\" :exit-code 0 :duration-ms 1 :origin :typed)~%"))
                 (with-stable-repl-prompt ()
                   (with-fixed-terminal-size (24 80)
                     (with-temporary-functions
                         (('nshell.presentation::install-interactive-terminal (lambda () t))
                          ('nshell.presentation::restore-interactive-terminal (lambda () nil))
                          ('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
                          ('nshell.feature.assistant:assistant-model-stop (lambda () nil))
                          ('nshell.infrastructure.terminal:read-key-event
                           (lambda (&rest args) (declare (ignore args)) (or (pop events) (error "REPL read past exit")))))
                       (let ((*standard-output* output) (*error-output* errors))
                         (expect 0 :to-equal (nshell.presentation:run-repl :load-config-p nil :history-p t))))))
                 (let ((rendered (get-output-stream-string output))
                       (warnings (get-output-stream-string errors))
                       (file (uiop:read-file-string path)))
                   (expect (search "nshell: history: unable to read" warnings) :to-be-truthy)
                   (dolist (text '("H13_BEFORE_REPLAY_RESULT" "H13_AFTER_REPLAY_RESULT" "H13_RECOVERY_OK"))
                     (expect (search text rendered) :to-be-truthy))
                   (dolist (text '("echo \\\"$SCENARIO_BEFORE_RESULT\\\" # H13_BEFORE_CORRUPTION"
                                   "echo \\\"$SCENARIO_AFTER_RESULT\\\" # H13_AFTER_CORRUPTION"
                                   "echo \\\"$SCENARIO_VALUE\\\""))
                     (expect (search text file) :to-be-truthy))))
            (dolist (pair previous)
              (if (cdr pair) (sb-posix:setenv (car pair) (cdr pair) 1)
                  (sb-posix:unsetenv (car pair)))))))))

  (it "repl-terminal-setup-failure-returns-explicit-exit-and-status"
    "Raw mode setup failure stops through the sentinel and keeps status one."
    (with-repl-test-state
      (let ((trampoline-result nil)
            (restore-calls 0)
            (render-calls 0)
            (real-trampoline
              (symbol-function 'nshell.presentation:trampoline))
            (standard-output (make-string-output-stream))
            (error-output (make-string-output-stream))
            (exit-status nil))
        (with-temporary-functions
            (('nshell.presentation::install-interactive-terminal
              (lambda () nil))
             ('nshell.presentation::restore-interactive-terminal
              (lambda () (incf restore-calls)))
             ('nshell.presentation::render-prompt-cont
              (lambda ()
                (incf render-calls)
                nshell.presentation::+repl-exit+))
             ('nshell.presentation:trampoline
              (lambda (thunk)
                (let ((result (funcall thunk)))
                  (setf trampoline-result result)
                  (funcall real-trampoline (lambda () result)))))
             ('nshell.feature.assistant:assistant-model-stop
              (lambda () nil)))
          (let ((*standard-output* standard-output)
                (*error-output* error-output))
            (setf exit-status
                  (nshell.presentation:run-repl
                   :load-config-p nil
                   :history-p nil)))
          (expect 1 :to-equal exit-status)
          (expect nshell.presentation::+repl-exit+ :to-be trampoline-result)
          (expect 0 :to-equal render-calls)
          (expect 1 :to-equal restore-calls)
          (expect (search "Goodbye!" (get-output-stream-string standard-output))
                  :to-be-truthy)
          (expect "" :to-equal (get-output-stream-string error-output))))))


  (it "read-key-cont-renders-after-resize-detected-after-read"
    "A resize noticed after blocking input schedules a redraw."
    (with-repl-test-state
      (let ((resize-checks 0)
            (rendered nil))
        (with-temporary-functions
            (('nshell.infrastructure.acl:consume-terminal-resize-p
              (lambda ()
                (= 2 (incf resize-checks))))
             ('nshell.infrastructure.terminal:read-key-event
              (lambda (&key interrupt-predicate)
                (declare (ignore interrupt-predicate))
                nil))
             ('nshell.presentation::render-prompt-cont
              (lambda ()
                (setf rendered t))))
          (let ((continuation (nshell.presentation::read-key-cont)))
            (expect (functionp continuation) :to-be-truthy)
            (expect 2 :to-equal resize-checks)
            (funcall continuation)
            (expect rendered :to-be-truthy))))))
  (it "read-key-cont-redraws-on-a-resize-polled-during-input"
    "A resize polled during blocking input redraws while preserving the buffer."
    (with-repl-test-state
      (with-repl-input-state (:buffer "keep this" :cursor-pos 9)
        (let ((resize-checks 0)
              (rendered-buffer nil))
          (with-temporary-functions
              (( 'nshell.infrastructure.acl:consume-terminal-resize-p
                 (lambda ()
                   (= 2 (incf resize-checks))))
               ('nshell.infrastructure.terminal:read-key-event
                (lambda (&key interrupt-predicate &allow-other-keys)
                  (funcall interrupt-predicate)))
               ('nshell.presentation::render-prompt-cont
                (lambda ()
                  (setf rendered-buffer
                        (nshell.presentation:input-state-buffer
                         nshell.presentation::*input-state*)))))
            (let ((continuation (nshell.presentation::read-key-cont)))
              (expect (functionp continuation) :to-be-truthy)
              (funcall continuation)
              (expect 2 :to-equal resize-checks)
              (expect "keep this" :to-equal rendered-buffer)
              (expect "keep this" :to-equal
                      (nshell.presentation:input-state-buffer
                       nshell.presentation::*input-state*))))))))

  (it "repl-copy-output-event-does-nothing-for-empty-kill-ring-selection"
    "An empty kill ring or empty first selection still redraws the prompt without OSC 52."
    (dolist (kill-ring '(nil ("")))
      (with-repl-test-state
        (with-stable-repl-prompt (:text "PROMPT> ")
          (with-fixed-terminal-size (24 80)
            (with-repl-input-state (:kill-ring kill-ring)
              (let ((output (capture-process-output-event :copy)))
                (expect (search (format nil "~C]52;" #\Esc) output)
                        :to-be-null)
                (expect (search "PROMPT> " output) :to-be-truthy))))))))
  (it "repl-output-dispatcher-routes-terminal-events"
    "The output dispatcher routes terminal events to their dedicated handlers."
    (with-temporary-functions
        (((quote nshell.presentation::%process-quit-output-event)
          (lambda () :quit))
         ((quote nshell.presentation::%process-history-next-output-event)
          (lambda () :history-next))
         ((quote nshell.presentation::%process-redraw-output-event)
          (lambda () :redraw))
         ((quote nshell.presentation::%process-default-output-event)
          (lambda () :default)))
      (expect :quit :to-be
              (nshell.presentation::process-output-event :quit))
      (expect :history-next :to-be
              (nshell.presentation::process-output-event :history-next))
      (expect :redraw :to-be
              (nshell.presentation::process-output-event :redraw))
      (expect :default :to-be
              (nshell.presentation::process-output-event :unrecognized))))
  (it "repl-output-event-handlers-execute-terminal-effects"
    "Redraw and default events render a prompt; quit stops the loop."
    (with-repl-test-state
      (with-stable-repl-prompt (:text "PROMPT> ")
        (with-fixed-terminal-size (24 80)
          (with-repl-input-state (:kill-ring nil)
            (let ((redraw-output (capture-process-output-event :redraw))
                  (default-output (capture-process-output-event :unknown)))
              (expect (search "PROMPT> " redraw-output)
                      :to-be-truthy)
              (expect (search "PROMPT> " default-output)
                      :to-be-truthy))
            (expect nshell.presentation::+repl-exit+ :to-be
                    (nshell.presentation::process-output-event :quit))
            (expect nil :to-be
                    nshell.presentation::*running*))))))
  (it "repl-batch-reads-standard-input-when-command-line-is-omitted"
    "Without a line argument batch mode evaluates source lines from standard input."
    (with-repl-test-state
      (with-input-from-string (*standard-input* (format nil "true~%"))
        (expect 0 :to-equal
                (nshell.presentation:run-repl-batch)))))
  (it "repl-batch-and-script-report-execution-errors"
    "Batch and script entrypoints convert execution failures to exit status one."
    (with-repl-test-state
      (with-temporary-functions
          (((quote nshell.presentation::%execute-with-repl-shell-context)
            (lambda (thunk)
              (declare (ignore thunk))
              (error "forced execution failure"))))
        (let ((batch-error
                (with-output-to-string (*error-output*)
                  (expect 1 :to-equal
                          (nshell.presentation:run-repl-batch :line "true"))))
              (script-error
                (with-output-to-string (*error-output*)
                  (expect 1 :to-equal
                          (nshell.presentation:run-repl-script "ignored")))))
          (expect (search "nshell error: forced execution failure" batch-error)
                  :to-be-truthy)
          (expect (search "nshell: forced execution failure" script-error)
                  :to-be-truthy)))))
)

(describe "session-greeting-tests"
  (it "an-unset-greeting-keeps-the-version-banner"
    (with-repl-test-state
      (setf nshell.presentation::*environment*
            (nshell.domain.environment:make-environment))
      (expect (search "nshell v" (nshell.presentation::session-greeting-text))
              :to-be-truthy)))

  (it "an-empty-greeting-starts-the-session-silently"
    (with-repl-test-state
      (setf nshell.presentation::*environment*
            (nshell.domain.environment:env-set
             (nshell.domain.environment:make-environment)
             "NSHELL_GREETING" "" t))
      (expect (nshell.presentation::session-greeting-text) :to-be-null)
      (expect "" :to-equal
              (capture-standard-output
                (nshell.presentation::print-session-greeting)))))

  (it "a-configured-greeting-replaces-the-banner"
    (with-repl-test-state
      (setf nshell.presentation::*environment*
            (nshell.domain.environment:env-set
             (nshell.domain.environment:make-environment)
             "NSHELL_GREETING" "welcome back" t))
      (expect (format nil "welcome back~%")
              :to-equal
              (capture-standard-output
                (nshell.presentation::print-session-greeting))))))

(it "A08 exit warns then allows a command and exits"
  (with-repl-test-state
    (let* ((monitor (nshell.domain.job-control:make-job-monitor))
           (job (make-test-job 0 "sleep"))
           (nshell.application:*job-monitor* monitor)
           (nshell.application::*exit-warning-state* nil))
      (nshell.domain.job-control:monitor-add-job monitor job)
      (with-temporary-function ('nshell.infrastructure.acl:consume-children-changed-p (lambda () nil))
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (flet ((run-line (line)
                     (setf nshell.presentation::*input-state* (input-state :buffer line :cursor-pos (length line)))
                     (capture-process-output-event :execute)))
              (expect (search "there are active jobs. Exit again to leave." (run-line "exit")) :to-be-truthy)
              (expect nshell.presentation::*running* :to-be-truthy)
              (expect (search "A08_CONTINUED_8" (run-line "echo A08_CONTINUED_$((3+5))")) :to-be-truthy)
              (run-line "exit")
              (expect nshell.presentation::*running* :to-be nil)
              (expect nshell.presentation::*last-exit-code* :to-equal 0))))))))

(it "R10 whitespace input keeps the repl alive"
  (with-repl-test-state
    (with-stable-repl-prompt ()
      (with-fixed-terminal-size (24 80)
        (let ((events (read-key-events-from-string (format nil "   ~%printf '%s%s\\n' CPS_WS_ ALIVE~%exit~%")))
              (output (make-string-output-stream)))
          (with-temporary-functions
              (('nshell.presentation::install-interactive-terminal (lambda () t))
               ('nshell.presentation::restore-interactive-terminal (lambda () nil))
               ('nshell.infrastructure.acl:consume-terminal-resize-p (lambda () nil))
               ('nshell.feature.assistant:assistant-model-stop (lambda () nil))
               ('nshell.infrastructure.terminal:read-key-event (lambda (&rest args) (declare (ignore args)) (if events (pop events) (error "Unexpected EOF")))))
            (let ((*standard-output* output) (*error-output* output))
              (expect (nshell.presentation:run-repl :load-config-p nil :history-p nil) :to-equal 0)
              (expect nshell.presentation::*running* :to-be nil)))
          (let ((rendered (get-output-stream-string output)))
            (expect (search "CPS_WS_ALIVE" rendered) :to-be-truthy)
            (expect (search "Goodbye!" rendered) :to-be-truthy)
            (expect (search "nshell error" rendered) :to-be-falsy)))))))
