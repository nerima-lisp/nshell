(in-package #:nshell/test)
(defun %assert-default-history-command (value &key cwd-home check-state xdg-home)
  (host-kit:with-temporary-directory (home)
    (let ((program (%absolute-sbcl-executable))
          (pty nil))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (unwind-protect
           (progn
             (let ((saved-cwd (sb-posix:getcwd)))
               (unwind-protect
                    (progn
                      (when cwd-home (sb-posix:chdir (namestring home)))
                      (setf pty
                            (%e2e-pty-spawn
                             program
                             (append (list "--noinform" "--disable-debugger")
                                     (%asdf-bootstrap-forms
                                      (namestring (asdf:system-source-directory :nshell)))
                                     (list "--eval" "(asdf:load-system :nshell)"
                                           "--eval" (%nshell-main-form '("--no-config"))))
                             :environment
                             (append (list (format nil "HOME=~A" (namestring home))
                                           (format nil "SCENARIO_VALUE=~A" value))
                                     (when xdg-home
                                       (list (format nil "XDG_DATA_HOME=~A" (namestring (merge-pathnames ".local/share/" home)))
                                             (format nil "XDG_STATE_HOME=~A" (namestring (merge-pathnames ".local/state/" home)))))
                                     (remove-if (lambda (entry) (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                                            '("HOME=" "XDG_DATA_HOME=" "XDG_STATE_HOME=")))
                                                (%e2e-child-environment)))
                             :rows 24 :cols 80)))
                 (sb-posix:chdir saved-cwd)))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (%e2e-pty-await-startup fd (nshell.infrastructure.acl:pty-process-pid pty))
               (%e2e-pty-write-line fd "echo \"$SCENARIO_VALUE\"")
               (expect (search value (%e2e-pty-read-until fd value)) :to-be-truthy)
               (%e2e-pty-write-line fd "exit")
               (%assert-pty-child-exit pty))
             (let ((file (merge-pathnames ".local/share/nshell/history" home)))
               (expect (probe-file file) :to-be-truthy)
               (expect (search "echo \\\"$SCENARIO_VALUE\\\""
                               (uiop:read-file-string file)) :to-be-truthy)
               (when check-state
                 (expect (probe-file (merge-pathnames ".local/state/nshell/history" home))
                         :to-be-falsy))))
        (%terminate-pty-process pty)))))
(defun %history-recall-screen-p (bytes columns command)
  "True when the replayed screen has left history search and COMMAND is still on
the latest insert-mode prompt row, which an executed line would have left behind."
  (let* ((rows (%screen-e2e-rows bytes columns))
         (prompt (find "[I]" rows :from-end t :test #'search)))
    (and prompt
         (search command prompt)
         (notany (lambda (row) (search "search:" row)) rows))))

(defun %e2e-pty-await-recalled-line (fd columns command &key (timeout 15.0))
  "Read until COMMAND is back on the input line and the terminal has gone quiet."
  (let ((output "")
        (deadline (+ (get-internal-real-time)
                     (round (* timeout internal-time-units-per-second))))
        (quiet 0))
    (loop while (< (get-internal-real-time) deadline)
          do (multiple-value-bind (chunk state) (%e2e-pty-read-available fd)
               (cond (chunk (setf output (concatenate 'string output chunk)
                                  quiet 0))
                     ((eq state :timeout) (incf quiet))
                     (t (return nil))))
             (when (and (>= quiet 5)
                        (%history-recall-screen-p output columns command))
               (return t)))))

(defun %assert-history-suggestion-after-controls (tag controls exit-by-eof)
  (host-kit:with-temporary-directory (home)
    (let ((program (%absolute-sbcl-executable))
          (history (merge-pathnames "history" home))
          (pty nil))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (with-open-file (out history :direction :output :if-exists :supersede :if-does-not-exist :create)
        (format out "# nshell-history-v3 115~%(:text ~S :timestamp 1 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)~%"
                (format nil "echo ~A_HISTORY_SUGGESTION" tag) "/scenario/work"))
      (unwind-protect
           (progn
             (setf pty (%e2e-pty-spawn
                        program
                        (append (list "--noinform" "--disable-debugger")
                                (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                (list "--eval" "(asdf:load-system :nshell)"
                                      "--eval" (format nil "(set (find-symbol ~S ~S) ~S)"
                                                      "*HISTORY-FILE-PATH-OVERRIDE*"
                                                      "NSHELL.INFRASTRUCTURE.PERSISTENCE" (namestring history))
                                      "--eval" (%nshell-main-form '("--no-config"))))
                        :environment
                        (append (list (format nil "HOME=~A" (namestring home)) "NSHELL_PROMPT=SYNC_READY> ")
                                (remove-if (lambda (entry) (or (uiop:string-prefix-p "HOME=" entry)
                                                               (uiop:string-prefix-p "NSHELL_PROMPT=" entry)))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                   (pid (nshell.infrastructure.acl:pty-process-pid pty)))
               (%e2e-pty-await-startup fd pid)
               (nshell.infrastructure.acl:pty-write fd (format nil "echo ~A_HISTORY" tag))
               (let ((screen-marker (format nil "~A_HISTORY~c[0m~c[38;5;61m_SUGGESTION" tag #\Escape #\Escape)))
                 (expect (search screen-marker (%e2e-pty-read-until fd screen-marker :process-id pid))
                         :to-be-truthy))
               (nshell.infrastructure.acl:pty-write fd (map 'string #'code-char controls))
               (%e2e-pty-read-until fd "SYNC_READY> " :process-id pid)
               (%e2e-pty-write-line fd (format nil "echo ~A_AFTER_$((1+1))" tag))
               (let ((marker (format nil "~c\\~A_AFTER_2~c~c" #\Escape tag #\Return #\Newline)))
                 (expect (search marker (%e2e-pty-read-until fd marker :process-id pid)) :to-be-truthy))
               (if exit-by-eof
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 4)))
                   (%e2e-pty-write-line fd "exit"))
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))
(defun %assert-enter-typed-suggestion (paste-p)
  (host-kit:with-temporary-directory (home)
    (let ((program (%absolute-sbcl-executable))
          (history (merge-pathnames ".nshell_history" home))
          (script (merge-pathnames "checker.sh" home))
          (finished (if paste-p "I06_PASTE_COMMAND_FINISHED" "I06_COMMAND_FINISHED"))
          (proof (if paste-p "I06_PASTE_TYPED_PROOF" "I06_TYPED_COMMAND_PROOF"))
          (fault (if paste-p "I06_PASTE_SUGGESTION_EXECUTED" "I06_SUGGESTION_EXECUTED"))
          (pty nil))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (with-open-file (out history :direction :output :if-exists :supersede :if-does-not-exist :create)
        (format out "# nshell-history-v2 23~%sh checker.sh suggested~%"))
      (with-open-file (out script :direction :output :if-exists :supersede :if-does-not-exist :create)
        (format out "case \"$1\" in~%  s) printf '%s\\n' '~A' '~A' ;;~%  suggested) printf '%s\\n' '~A' '~A' ;;~%esac~%" finished proof finished fault))
      (unwind-protect
           (progn
             (setf pty (%e2e-pty-spawn
                        program
                        (append (list "--noinform" "--disable-debugger")
                                (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                (list "--eval" "(asdf:load-system :nshell)"
                                      "--eval" (%nshell-main-form '("--no-config"))))
                        :environment
                        (append (list (format nil "HOME=~A" (namestring home))
                                      (format nil "XDG_DATA_HOME=~A" (namestring (merge-pathnames "data/" home))))
                                (remove-if (lambda (entry)
                                             (or (uiop:string-prefix-p "HOME=" entry)
                                                 (uiop:string-prefix-p "XDG_DATA_HOME=" entry)))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                   (pid (nshell.infrastructure.acl:pty-process-pid pty)))
               (%e2e-pty-await-startup fd pid)
               (%e2e-pty-write-line fd (format nil "cd ~S; echo I06_READY_$((1+1))" (namestring home)))
               (%e2e-pty-read-until fd "I06_READY_2" :process-id pid)
               (nshell.infrastructure.acl:pty-write
                fd (if paste-p (format nil "~c[200~Ash checker.sh s~c[201~A" #\Escape "~" #\Escape "~")
                       "sh checker.sh s"))
               (expect (search "uggested" (%e2e-pty-read-until fd "uggested" :process-id pid)) :to-be-truthy)
               (nshell.infrastructure.acl:pty-write fd (string #\Return))
               (let ((screen (%e2e-pty-read-until fd proof :process-id pid)))
                 (expect (search finished screen) :to-be-truthy)
                 (expect (search fault screen) :to-be-falsy))
               (%e2e-pty-write-line fd "exit")
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))
(describe "e2e-history-tests"
  (it "e2e-history-persists-across-sessions"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "persists history between real nshell processes"
      (with-temporary-output-file (history-path :prefix "nshell-e2e-session-history")
        (let* ((program (%absolute-sbcl-executable))
               (older "printf 'history-older:<%s>\\n' first")
               (newer "printf 'history-newest:<%s>\\n' second")
               (arguments
                 (append
                  (list "--noinform" "--disable-debugger")
                  (%asdf-bootstrap-forms
                   (namestring (asdf:system-source-directory :nshell)))
                  (list "--eval" "(asdf:load-system :nshell)"
                        "--eval"
                        (format nil
                                "(set (find-symbol ~S ~S) ~S)"
                                "*HISTORY-FILE-PATH-OVERRIDE*"
                                "NSHELL.INFRASTRUCTURE.PERSISTENCE" history-path)
                        "--eval" (%nshell-main-form '("--no-config")))))
               (first-pid nil))
          (unless program
            (skip "requires an absolute SBCL runtime path"))
          (expect (probe-file history-path) :to-be-falsy)
          (labels ((await-command (fd marker)
                     (expect (search marker (%e2e-pty-read-until fd marker))
                             :to-be-truthy))
                   (run-session (action)
                     (let ((pty nil))
                       (unwind-protect
                            (progn
                              (setf pty (%e2e-pty-spawn
                                         program arguments :rows 24 :cols 100))
                              (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                                (%e2e-pty-await-startup
                                 fd (nshell.infrastructure.acl:pty-process-pid pty))
                                (funcall action pty fd)
                                (nshell.infrastructure.acl:pty-write fd (string (code-char 4)))
                                (%assert-pty-child-exit pty)))
                         (%terminate-pty-process pty)))))
            (run-session
             (lambda (pty fd)
               (setf first-pid (nshell.infrastructure.acl:pty-process-pid pty))
               (%e2e-pty-write-line fd older)
               (await-command fd "history-older:<first>")
               (%e2e-pty-write-line fd newer)
               (await-command fd "history-newest:<second>")))
            (let ((nshell.infrastructure.persistence::*history-file-path-override*
                    history-path))
              (expect (list older newer)
                      :to-equal
                      (mapcar #'nshell.infrastructure.persistence:history-record-text
                              (nshell.infrastructure.persistence:load-history-file))))
            (run-session
             (lambda (pty fd)
               (expect (= first-pid (nshell.infrastructure.acl:pty-process-pid pty))
                       :to-be-falsy)
               (nshell.infrastructure.acl:pty-write fd (format nil "~c[A~c" #\Escape #\Return))
               (await-command fd "history-newest:<second>"))))))))
  (it "fish-interactive-pty accepts normal-mode history before execution"
    (:tags (quote (:fish-interactive-pty)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "searches history before executing the selected command"
      (host-kit:with-temporary-directory (home)
        (let* ((program (%absolute-sbcl-executable))
               (history (merge-pathnames ".local/share/nshell/history" home))
               (record-file (merge-pathnames "executed" home))
               (command (format nil "echo E_PTY_RECORD >> ~S" (namestring record-file)))
               (record (format nil "(:text ~S :timestamp 1 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)~%"
                               command "/scenario/work"))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist history)
          (with-open-file (out history :direction :output :if-exists :supersede)
            (format out "# nshell-history-v3 ~D~%~A" (1- (length record)) record))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (%nshell-main-form '("--no-config"))))
                            :environment
                            (cons (format nil "HOME=~A" (namestring home))
                                  (remove-if (lambda (entry) (uiop:string-prefix-p "HOME=" entry))
                                             (%e2e-child-environment)))
                            :rows 24 :cols 200))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (nshell.infrastructure.acl:pty-write fd (string #\Escape))
                   (expect (search "[N]" (%e2e-pty-read-until fd "[N]" :process-id pid :strip-sgr t)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (concatenate 'string (string (code-char 18)) "E_PTY_RECORD"))
                   (expect (search "echo E_PTY_RECORD" (%e2e-pty-read-search-result fd "E_PTY_RECORD" "echo E_PTY_RECORD" pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (string #\Return))
                   (expect (%e2e-pty-await-recalled-line fd 200 command) :to-be-truthy)
                   (expect (probe-file record-file) :to-be-falsy)
                   (nshell.infrastructure.acl:pty-write fd (format nil "; echo E_PTY_DONE_$((1+1))~c" #\Return))
                   (expect (search (format nil "E_PTY_DONE_2~c~c" #\Return #\Newline)
                                   (%e2e-pty-read-until fd (format nil "E_PTY_DONE_2~c~c" #\Return #\Newline) :process-id pid)) :to-be-truthy)
                   (expect (format nil "E_PTY_RECORD~%") :to-equal (uiop:read-file-string record-file))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))

  (it "e2e-history-searches-seeded-session-history"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "searches seeded history"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable))
              (history (merge-pathnames ".local/share/nshell/history" home))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist history)
          (with-open-file (out history :direction :output :if-exists :supersede)
            (format out "# nshell-history-v3 108~%(:text ~S :timestamp 1 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)~%"
                    "echo H02_SHARED_SEED" "/scenario/work"))
          (unwind-protect
               (progn
                 (setf pty
                       (%e2e-pty-spawn
                        program
                        (append (list "--noinform" "--disable-debugger")
                                (%asdf-bootstrap-forms
                                 (namestring (asdf:system-source-directory :nshell)))
                                (list "--eval" "(asdf:load-system :nshell)"
                                      "--eval" (%nshell-main-form '("--no-config"))))
                        :environment
                        (cons (format nil "HOME=~A" (namestring home))
                              (remove-if (lambda (entry) (uiop:string-prefix-p "HOME=" entry))
                                         (%e2e-child-environment)))
                        :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                   (%e2e-pty-await-startup fd (nshell.infrastructure.acl:pty-process-pid pty))
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 18)))
                   (nshell.infrastructure.acl:pty-write fd "SHARED_SEED")
                   (expect (search "H02_SHARED_SEED"
                                   (%e2e-pty-read-search-result fd "SHARED_SEED" "H02_SHARED_SEED"
                                                                (nshell.infrastructure.acl:pty-process-pid pty)))
                           :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (format nil "~c~c[H~c" (code-char 3) #\Escape (code-char 11)))
                   (dotimes (i 2)
                     (declare (ignore i))
                     (%e2e-pty-write-line fd "echo H02_AFTER_$((1+1))")
                     (expect (search "H02_AFTER_2" (%e2e-pty-read-until fd "H02_AFTER_2"))
                             :to-be-truthy))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-history-shares-live-session-records"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "shares history between live sessions"
      (host-kit:with-temporary-directory (home)
        (let* ((program (%absolute-sbcl-executable))
               (arguments (append (list "--noinform" "--disable-debugger")
                                  (%asdf-bootstrap-forms
                                   (namestring (asdf:system-source-directory :nshell)))
                                  (list "--eval" "(asdf:load-system :nshell)"
                                        "--eval" (%nshell-main-form '("--no-config")))))
               (environment (append
                             (list (format nil "HOME=~A" (namestring home))
                                   "SCENARIO_VALUE=H02_READER"
                                   "SCENARIO_READY=H02_WRITER_READY"
                                   "SCENARIO_DONE=H02_WRITER_DONE"
                                   "SCENARIO_READER_READY=H02_READER_READY"
                                   "SCENARIO_READER_DONE=H02_READER_DONE")
                             (remove-if (lambda (entry) (uiop:string-prefix-p "HOME=" entry))
                                        (%e2e-child-environment))))
               (writer nil)
               (reader nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf writer (%e2e-pty-spawn program arguments :environment environment :rows 24 :cols 80)
                       reader (%e2e-pty-spawn program arguments :environment environment :rows 24 :cols 80))
                 (let ((wfd (nshell.infrastructure.acl:pty-process-master-fd writer))
                       (rfd (nshell.infrastructure.acl:pty-process-master-fd reader)))
                   (%e2e-pty-await-startup wfd (nshell.infrastructure.acl:pty-process-pid writer))
                   (%e2e-pty-await-startup rfd (nshell.infrastructure.acl:pty-process-pid reader))
                   (%e2e-pty-write-line wfd "sh -c ': SCENARIO_READER_ONLY; test -z \"$H02_READER_FLAG\" || printf \"%s%s\" \"$SCENARIO_VALUE\" \"_VALUE\"; echo \"$SCENARIO_READY\"'")
                   (expect (search "H02_WRITER_READY" (%e2e-pty-read-until wfd "H02_WRITER_READY")) :to-be-truthy)
                   (%e2e-pty-write-line wfd "echo \"$SCENARIO_DONE\"")
                   (expect (search "H02_WRITER_DONE" (%e2e-pty-read-until wfd "H02_WRITER_DONE")) :to-be-truthy)
                   (%e2e-pty-write-line wfd "exit")
                   (%assert-pty-child-exit writer)
                   (%e2e-pty-write-line rfd "export H02_READER_FLAG=1 && echo \"$SCENARIO_READER_READY\"")
                   (expect (search "H02_READER_READY" (%e2e-pty-read-until rfd "H02_READER_READY")) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write rfd (string (code-char 18)))
                   (nshell.infrastructure.acl:pty-write rfd "SCENARIO_READER_ONLY")
                   (nshell.infrastructure.acl:pty-write rfd (format nil "~c~c" #\Return #\Return))
                   (expect (search "H02_READER_VALUE" (%e2e-pty-read-until rfd "H02_READER_VALUE")) :to-be-truthy)
                   (%e2e-pty-write-line rfd "echo \"$SCENARIO_READER_DONE\"")
                   (expect (search "H02_READER_DONE" (%e2e-pty-read-until rfd "H02_READER_DONE")) :to-be-truthy)
                   (%e2e-pty-write-line rfd "exit")
                   (%assert-pty-child-exit reader))
                 (expect (search "SCENARIO_READER_ONLY"
                                 (uiop:read-file-string (merge-pathnames ".local/share/nshell/history" home)))
                         :to-be-truthy))
            (%terminate-pty-process writer)
            (%terminate-pty-process reader))))))
  (it "e2e-history-saves-unexpanded-command-in-default-home"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "saves history in the default HOME"
      (%assert-default-history-command "H01_PERSISTED_ENTRY")))
  (it "e2e-history-saves-h14-command-in-default-home"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "saves history in the default HOME"
      (%assert-default-history-command "H14_TIMESTAMP_ENTRY")))
  (it "e2e-history-ignores-default-state-directory"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "saves history in the data directory"
      (%assert-default-history-command "H15_XDG_HISTORY" :cwd-home t :check-state t :xdg-home t)))
  (it "e2e-history-uses-default-data-directory"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "saves history in the data directory"
      (%assert-default-history-command "H15_XDG_HISTORY" :xdg-home t)))
  (it "e2e-history-displays-seeded-utc-timestamp"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "displays loaded history timestamps"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable))
              (history (merge-pathnames ".local/share/nshell/history" home))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist history)
          (with-open-file (out history :direction :output :if-exists :supersede)
            (format out "# nshell-history-v3 120~%(:text ~S :timestamp 1 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)~%"
                    "echo H14_TIMESTAMP_SEEDED_RECORD" "/scenario/work"))
          (unwind-protect
               (progn
                 (setf pty
                       (%e2e-pty-spawn
                        program
                        (append (list "--noinform" "--disable-debugger")
                                (%asdf-bootstrap-forms
                                 (namestring (asdf:system-source-directory :nshell)))
                                (list "--eval" "(asdf:load-system :nshell)"
                                      "--eval" (%nshell-main-form '("--no-config"))))
                        :environment
                        (append (list (format nil "HOME=~A" (namestring home))
                                      "SCENARIO_COMMAND=echo H14_FRESH_TIMESTAMP_OUTPUT_$((1+1))")
                                (remove-if (lambda (entry) (uiop:string-prefix-p "HOME=" entry))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                   (%e2e-pty-await-startup fd (nshell.infrastructure.acl:pty-process-pid pty))
                   (%e2e-pty-write-line fd "eval \"$SCENARIO_COMMAND\"")
                   (expect (search "H14_FRESH_TIMESTAMP_OUTPUT_2"
                                   (%e2e-pty-read-until fd "H14_FRESH_TIMESTAMP_OUTPUT_2"))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "history --timestamps")
                   (%e2e-pty-write-line fd "echo H14_AFTER_TIMESTAMP_LIST_$((1+1))")
                   (let ((output (%e2e-pty-read-until fd "H14_AFTER_TIMESTAMP_LIST_2")))
                     (expect (search "H14_AFTER_TIMESTAMP_LIST_2" output) :to-be-truthy)
                     (expect (search "1900-01-01T00:00:01Z echo H14_TIMESTAMP_SEEDED_RECORD" output) :to-be-truthy))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))

  (it "e2e-history-builtin-filters-failed-records"
    (let* ((history (history-kit:make-history :capacity 10))
           (context (make-test-builtins-context)))
      (add-history-record history "git status" :timestamp 10 :cwd "/tmp/one"
                          :exit-code 0 :duration-ms 3 :origin :typed)
      (add-history-record history "git deploy" :timestamp 11 :cwd "/tmp/two"
                          :exit-code 7 :duration-ms 8 :origin :agent)
      (setf (nshell.application:shell-context-history context) history)
      (multiple-value-bind (output code)
          (call-builtin context "history" '("--failed"))
        (expect 0 :to-equal code)
        (expect (format nil "git deploy~%") :to-equal output)
        (expect (search "git status" output) :to-be-falsy))
      (multiple-value-bind (output code)
          (call-builtin context "history" '("search" "--origin" "agent" "deploy"))
        (expect 0 :to-equal code)
        (expect (format nil "git deploy~%") :to-equal output))))
  (it "e2e-history-filters-loaded-records"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "filters loaded history"
      (host-kit:with-temporary-directory (dir)
        (let* ((path (merge-pathnames "history" dir))
               (nshell.infrastructure.persistence:*history-file-path-override* path)
               (rows '(("CLI_CWD_STATUS_MATCH" "/scenario/work" 1 50 "beta")
                       ("CLI_CWD_STATUS_OTHER_CWD" "/scenario/other" 1 50 "beta")
                       ("CLI_CWD_STATUS_SUCCESS" "/scenario/work" 0 50 "beta")
                       ("CLI_DURATION_MIN_MATCH" "/scenario/cli" 0 150 "beta")
                       ("CLI_DURATION_MIN_MISS" "/scenario/cli" 0 50 "beta")
                       ("CLI_DURATION_MAX_MATCH" "/scenario/cli" 0 5 "beta")
                       ("CLI_DURATION_MAX_MISS" "/scenario/cli" 0 15 "beta")
                       ("CLI_HOST_MATCH" "/scenario/cli" 0 50 "alpha")
                       ("CLI_HOST_MISS" "/scenario/cli" 0 50 "beta")
                       ("TOKEN_DURATION_MIN_MATCH" "/scenario/other" 0 150 "beta")
                       ("TOKEN_DURATION_MIN_MISS" "/scenario/other" 0 50 "beta")
                       ("TOKEN_DURATION_MAX_MATCH" "/scenario/other" 0 5 "beta")
                       ("TOKEN_DURATION_MAX_MISS" "/scenario/other" 0 15 "beta")
                       ("TOKEN_HOST_MATCH" "/scenario/other" 0 50 "alpha")
                       ("TOKEN_HOST_MISS" "/scenario/other" 0 50 "beta")))
               (cli '(("--failed --cwd=/scenario/work" "CWD_STATUS")
                      ("--duration-min=100 --cwd=/scenario/cli" "DURATION_MIN")
                      ("--duration-max=10 --cwd=/scenario/cli" "DURATION_MAX")
                      ("--host=alpha --cwd=/scenario/cli" "HOST")))
               (queries '(("duration-min:100 H07_TOKEN_DURATION_MIN" "DURATION_MIN")
                          ("duration-max:10 H07_TOKEN_DURATION_MAX" "DURATION_MAX")
                          ("host:alpha H07_TOKEN_HOST" "HOST")))
               (program (%absolute-sbcl-executable))
               (pty nil))
          (with-open-file (out path :direction :output :if-exists :supersede :if-does-not-exist :create)
            (dolist (row rows)
              (let ((record (format nil "(:text ~S :timestamp 1 :cwd ~S :exit-code ~D :duration-ms ~D :host ~S :origin :typed)~%"
                                    (format nil "echo H07_~A" (first row)) (second row) (third row) (fourth row) (fifth row))))
                (format out "# nshell-history-v3 ~D~%~A" (1- (length record)) record))))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (format nil "(set (find-symbol ~S ~S) ~S)"
                                                          "*HISTORY-FILE-PATH-OVERRIDE*"
                                                          "NSHELL.INFRASTRUCTURE.PERSISTENCE" (namestring path))
                                          "--eval" (%nshell-main-form '("--no-config"))))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (loop for (options name) in cli for i from 1 do
                     (%e2e-pty-write-line fd (format nil "history ~A > ~A" options (namestring (merge-pathnames name dir))))
                     (%e2e-pty-write-line fd (format nil "echo H07_STEP~D_$((1+1))" i))
                     (let ((marker (format nil "H07_STEP~D_2" i)))
                       (expect (search marker (%e2e-pty-read-until fd marker :process-id pid)) :to-be-truthy))
                     (expect (format nil "echo H07_CLI_~A_MATCH~%" name) :to-equal
                             (uiop:read-file-string (merge-pathnames name dir))))
                   (loop for (query name) in queries for i from 1 do
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 18)))
                     (nshell.infrastructure.acl:pty-write fd query)
                     (let* ((header (map 'string #'code-char
                                         (sb-ext:string-to-octets (format nil "search: ~A" query)
                                                                  :external-format :utf-8)))
                            (screen (%e2e-pty-read-search-result
                                     fd query (format nil "H07_TOKEN_~A_MATCH" name) pid)))
                       (expect (search header screen) :to-be-truthy)
                       (expect (search (format nil "H07_TOKEN_~A_MATCH" name) screen) :to-be-truthy))
                     (nshell.infrastructure.acl:pty-write fd (format nil "~c~c~c" #\Escape (code-char 1) (code-char 11)))
                     (%e2e-pty-write-line fd (format nil "echo H07_TOKEN_STEP~D_$((1+1))" i))
                     (let ((marker (format nil "H07_TOKEN_STEP~D_2" i)))
                       (expect (search marker (%e2e-pty-read-until fd marker :process-id pid)) :to-be-truthy)))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-history-inserts-last-argument"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "inserts the last history argument"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (%nshell-main-form '("--no-config"))))
                            :environment
                            (append (list (format nil "HOME=~A" (namestring home))
                                          "SCENARIO_VALUE=H11_LAST_ARGUMENT" "PATH=/usr/bin:/bin" "TERM=xterm-256color")
                                    (remove-if (lambda (entry)
                                                 (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                       '("HOME=" "SCENARIO_VALUE=" "PATH=" "TERM=")))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (%e2e-pty-write-line fd "echo \"$SCENARIO_VALUE\"")
                   (expect (search "H11_LAST_ARGUMENT" (%e2e-pty-read-until fd "H11_LAST_ARGUMENT" :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (format nil "echo ~c.~c" #\Escape #\Return))
                   (expect (search "H11_LAST_ARGUMENT" (%e2e-pty-read-until fd "H11_LAST_ARGUMENT" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-history-expands-previous-command-and-argument"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "expands history commands and arguments"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (%nshell-main-form '("--no-config"))))
                            :environment
                            (append (list (format nil "HOME=~A" (namestring home))
                                          "SCENARIO_VALUE=H12_EXPANSION_WORD" "PATH=/usr/bin:/bin" "TERM=xterm-256color")
                                    (remove-if (lambda (entry)
                                                 (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                       '("HOME=" "SCENARIO_VALUE=" "PATH=" "TERM=")))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (%e2e-pty-write-line fd "echo \"$SCENARIO_VALUE\"")
                   (expect (search "H12_EXPANSION_WORD" (%e2e-pty-read-until fd "H12_EXPANSION_WORD" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "echo !$")
                   (expect (search "H12_EXPANSION_WORD" (%e2e-pty-read-until fd "H12_EXPANSION_WORD" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "!!")
                   (expect (search "H12_EXPANSION_WORD" (%e2e-pty-read-until fd "H12_EXPANSION_WORD" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-history-up-searches-current-prefix"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "searches history by prefix"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (%nshell-main-form '("--no-config"))))
                            :environment
                            (append (list (format nil "HOME=~A" (namestring home))
                                          "H09_RUN=0" "PATH=/usr/bin:/bin" "TERM=xterm-256color")
                                    (remove-if (lambda (entry)
                                                 (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                       '("HOME=" "H09_RUN=" "PATH=" "TERM=")))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (%e2e-pty-write-line fd (format nil "cd ~S" (namestring home)))
                   (%e2e-pty-write-line fd "echo H09_PREFIX_RESULT >> prefix-results.txt; H09_RUN=$((H09_RUN+1)); echo H09_REPLAY_READY_$H09_RUN")
                   (expect (search "H09_REPLAY_READY_1" (%e2e-pty-read-until fd "H09_REPLAY_READY_1" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "echo \"H09_DECOY_$((1+1)) echo H09_PREFIX_INTERNAL\"")
                   (expect (search "H09_DECOY_2" (%e2e-pty-read-until fd "H09_DECOY_2" :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (format nil "H09_PREFIX_~c[A~c[A~c"
                                                                      #\Escape #\Escape #\Return))
                   (expect (search "H09_REPLAY_READY_2" (%e2e-pty-read-until fd "H09_REPLAY_READY_2" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "sed -n '2p' prefix-results.txt; echo H09_REPLAY_READBACK_$((1+1))")
                   (expect (search "H09_REPLAY_READBACK_2" (%e2e-pty-read-until fd "H09_REPLAY_READBACK_2" :process-id pid)) :to-be-truthy)
                   (expect (format nil "H09_PREFIX_RESULT~%H09_PREFIX_RESULT~%") :to-equal
                           (uiop:read-file-string (merge-pathnames "prefix-results.txt" home)))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-completion-suggestion-accepts-word"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "accepts a completion suggestion"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (let ((config (merge-pathnames ".config/nshell/init.lisp" home)))
            (ensure-directories-exist config)
            (with-open-file (out config :direction :output :if-exists :supersede :if-does-not-exist :create)
              (format out "complete -c echo -a \"--blue --bold\"~%")))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (%nshell-main-form '())))
                            :environment
                            (append (list (format nil "HOME=~A" (namestring home))
                                          (format nil "XDG_CONFIG_HOME=~A" (namestring (merge-pathnames ".config/" home)))
                                          "PATH=/usr/bin:/bin" "TERM=xterm-256color" "NSHELL_PROMPT=SYNC_READY> ")
                                    (remove-if (lambda (entry)
                                                 (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                       '("HOME=" "XDG_CONFIG_HOME=" "PATH=" "TERM=" "NSHELL_PROMPT=")))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (nshell.infrastructure.acl:pty-write fd "echo --bl")
                   (let ((marker (format nil "--bl~c[0m~c[38;5;61mue" #\Escape #\Escape)))
                     (expect (search marker (%e2e-pty-read-until fd marker :process-id pid)) :to-be-truthy))
                   (nshell.infrastructure.acl:pty-write fd (format nil "~c[1;3C~c" #\Escape #\Return))
                   (%e2e-pty-write-line fd "echo I02_AFTER_$((1+1))")
                   (let ((screen (%e2e-pty-read-until fd "I02_AFTER_2" :process-id pid)))
                     (expect (search "--blue" screen) :to-be-truthy))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-suggestion-accepts-only-quoted-argument"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "accepts only a quoted suggestion argument"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (%nshell-main-form '("--no-config"))))
                            :environment
                            (append (list (format nil "HOME=~A" (namestring home))
                                          "SCENARIO_ALPHA=I03_ALPHA" "PATH=/usr/bin:/bin" "TERM=xterm-256color")
                                    (remove-if (lambda (entry)
                                                 (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                       '("HOME=" "SCENARIO_ALPHA=" "PATH=" "TERM=")))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (%e2e-pty-write-line fd (format nil "cd ~S" (namestring home)))
                   (%e2e-pty-write-line fd "touch \"$SCENARIO_ALPHA\"; echo I03_$((1+1))")
                   (expect (search "I03_2" (%e2e-pty-read-until fd "I03_2" :process-id pid)) :to-be-truthy)
                   (delete-file (merge-pathnames "I03_ALPHA" home))
                   (nshell.infrastructure.acl:pty-write fd "touch")
                   (expect (search "$SCENARIO_ALPHA" (%e2e-pty-read-until fd "$SCENARIO_ALPHA" :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (format nil "~c[1;3C~c" #\Escape #\Return))
                   (%e2e-pty-write-line fd "echo I03_$((1+2))")
                   (let ((screen (%e2e-pty-read-until fd "I03_3" :process-id pid)))
                     (expect (search "I03_2" screen) :to-be-falsy))
                   (expect (probe-file (merge-pathnames "I03_ALPHA" home)) :to-be-truthy)
                   (expect (probe-file (merge-pathnames "I03_BETA" home)) :to-be-falsy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-history-suggestion-prefers-current-directory"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "ranks history suggestions by directory"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (%nshell-main-form '("--no-config"))))
                            :environment
                            (append (list (format nil "HOME=~A" (namestring home))
                                          "NSHELL_AI_COMMAND=/nonexistent" "PATH=/usr/bin:/bin" "TERM=xterm-256color")
                                    (remove-if (lambda (entry)
                                                 (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                       '("HOME=" "NSHELL_AI_COMMAND=" "PATH=" "TERM=")))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (%e2e-pty-write-line fd (format nil "cd ~S" (namestring home)))
                   (loop for command in '("mkdir -p a b" "cd a" "touch I05_A_FILE" "rm I05_A_FILE"
                                          "cd ../b" "touch I05_B_FILE" "rm I05_B_FILE" "cd ../a")
                         for i from 1 do
                     (%e2e-pty-write-line fd (format nil "~A; echo I05_SETUP_$((1+~D))" command i))
                     (let ((marker (format nil "I05_SETUP_~D" (1+ i))))
                       (expect (search marker (%e2e-pty-read-until fd marker :process-id pid)) :to-be-truthy)))
                   (nshell.infrastructure.acl:pty-write fd "touch I05_")
                   (expect (search "A_FILE" (%e2e-pty-read-until fd "A_FILE" :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (format nil "~c[1;3C~c" #\Escape #\Return))
                   (%e2e-pty-write-line fd "echo I05_AFTER_$((1+1))")
                   (expect (search "I05_AFTER_2" (%e2e-pty-read-until fd "I05_AFTER_2" :process-id pid)) :to-be-truthy)
                   (expect (probe-file (merge-pathnames "a/I05_A_FILE" home)) :to-be-truthy)
                   (expect (probe-file (merge-pathnames "b/I05_B_FILE" home)) :to-be-falsy)
                   (expect (probe-file (merge-pathnames "a/I05_" home)) :to-be-falsy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-enter-does-not-run-suggestion"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "executes typed text without accepting a suggestion"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable)) (pty nil)
              (probe (merge-pathnames "bin/i06-suggest-probe" home)))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist probe)
          (with-open-file (out probe :direction :output :if-exists :supersede :if-does-not-exist :create)
            (format out "#!/bin/sh~%touch I06_SUGGESTION_WOULD_RUN~%"))
          (sb-posix:chmod (namestring probe) #o755)
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program
                            (append (list "--noinform" "--disable-debugger")
                                    (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                    (list "--eval" "(asdf:load-system :nshell)"
                                          "--eval" (%nshell-main-form '("--no-config"))))
                            :environment
                            (append (list (format nil "HOME=~A" (namestring home))
                                          "SCENARIO_FILE=I06_SUGGESTION_WOULD_RUN"
                                          (format nil "PATH=~A:/usr/bin:/bin" (namestring (merge-pathnames "bin/" home))) "TERM=xterm-256color")
                                    (remove-if (lambda (entry)
                                                 (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                       '("HOME=" "SCENARIO_FILE=" "PATH=" "TERM=")))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (%e2e-pty-write-line fd (format nil "cd ~S" (namestring home)))
                   (%e2e-pty-write-line fd "(progn (touch $SCENARIO_FILE) (format t \"I06_~d~%\" (+ 1 1)))")
                   (expect (search "I06_2" (%e2e-pty-read-until fd "I06_2" :process-id pid)) :to-be-truthy)
                   (expect (probe-file (merge-pathnames "I06_SUGGESTION_WOULD_RUN" home)) :to-be-truthy)
                   (%e2e-pty-write-line fd "(progn (rm $SCENARIO_FILE) (format t \"I06_MARKER_~d~%\" (+ 1 1)))")
                   (expect (search "I06_MARKER_2" (%e2e-pty-read-until fd "I06_MARKER_2" :process-id pid)) :to-be-truthy)
                   (expect (probe-file (merge-pathnames "I06_SUGGESTION_WOULD_RUN" home)) :to-be-falsy)
                   (nshell.infrastructure.acl:pty-write fd "i06-suggest-pro")
                   (let ((marker (format nil "i06-suggest-pro~c[0m~c[38;5;61mbe" #\Escape #\Escape)))
                     (expect (search marker (%e2e-pty-read-until fd marker :process-id pid)) :to-be-truthy))
                   (nshell.infrastructure.acl:pty-write fd (string #\Return))
                   (expect (search "i06-suggest-pro" (%e2e-pty-read-until fd "i06-suggest-pro" :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (%e2e-pty-write-line fd "(format t \"I06_AFTER_~d~%\" (+ 1 1))")
                   (expect (search "I06_AFTER_2" (%e2e-pty-read-until fd "I06_AFTER_2" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "true")
                   (expect (probe-file (merge-pathnames "I06_SUGGESTION_WOULD_RUN" home)) :to-be-falsy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-history-suggestion-clears-after-interrupt"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "renders a history suggestion and interrupts it"
      (%assert-history-suggestion-after-controls "I01" '(3) nil)))
  (it "e2e-history-suggestion-keeps-keys-responsive"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "keeps keys responsive while showing a suggestion"
      (%assert-history-suggestion-after-controls "I07" '(1 5 3 3) t)))
  (it "e2e-vi-multiline-history-search-and-paste"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "searches multiline history and pastes in vi mode"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable))
              (history (merge-pathnames ".local/share/nshell/history" home))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist history)
          (with-open-file (out history :direction :output :if-exists :supersede)
            (format out "# nshell-history-v3 139~%(:text ~S :timestamp 1 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)~%# nshell-history-v3 139~%(:text ~S :timestamp 2 :cwd ~S :exit-code 0 :duration-ms 1 :origin :typed)~%"
                    (format nil "echo H06_OLD_START~%echo H06_NEEDLE_OLD_CONTINUATION") "/scenario/work"
                    (format nil "echo H06_NEW_START~%echo H06_NEEDLE_NEW_CONTINUATION") "/scenario/work"))
          (unwind-protect
               (progn
                 (setf pty
                       (%e2e-pty-spawn
                        program
                        (append (list "--noinform" "--disable-debugger")
                                (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                                (list "--eval" "(asdf:load-system :nshell)"
                                      "--eval" (%nshell-main-form '("--no-config"))))
                        :environment
                        (append (list (format nil "HOME=~A" (namestring home)) "NSHELL_VI_MODE=1")
                                (remove-if (lambda (entry) (uiop:string-prefix-p "HOME=" entry))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
                 (let* ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                        (cursor (format nil "~c[6 q" #\Escape)))
                   (%e2e-pty-await-startup fd (nshell.infrastructure.acl:pty-process-pid pty))
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 18)))
                   (nshell.infrastructure.acl:pty-write fd "H06_NEEDLE")
                   (let ((output (%e2e-pty-read-search-result
                                  fd "H06_NEEDLE" "OLD_CONTINUATION"
                                  (nshell.infrastructure.acl:pty-process-pid pty))))
                     (expect (search "search: H06_NEEDLE" output) :to-be-truthy)
                     (expect (search "echo H06_NEW_START" output) :to-be-truthy)
                     (expect (search "NEW_CONTINUATION" output) :to-be-truthy)
                     (expect (search "OLD_CONTINUATION" output) :to-be-truthy))
                   ;; Ctrl-N: Ctrl-R again would turn the page.
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 14)))
                   (let* ((pid (nshell.infrastructure.acl:pty-process-pid pty))
                          (selected (%shared-e2e-wire "► echo H06_OLD_START"))
                          (first (%e2e-pty-read-until fd selected :process-id pid :strip-sgr t))
                          (output (%e2e-pty-read-until fd "H06_NEEDLE_OLD_CONTINUATION" :process-id pid
                                                       :strip-sgr t :initial-output first)))
                     (expect (search selected output) :to-be-truthy)
                     (expect (search "OLD_CONTINUATION" output) :to-be-truthy))
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (expect (search cursor (%e2e-pty-read-until fd cursor)) :to-be-truthy)
                   (dolist (item '(("echo H06_FIRST_$((1+1))" "H06_FIRST_2")
                                   ("echo H06_SECOND_$((2+2))" "H06_SECOND_4")))
                     (nshell.infrastructure.acl:pty-write fd
                       (format nil "~c[200~~~a~c[201~~" #\Escape (first item) #\Escape))
                     (let* ((marker (subseq (second item) 0 (1- (length (second item)))))
                            (screen (%e2e-pty-read-until fd marker :process-id
                                                         (nshell.infrastructure.acl:pty-process-pid pty))))
                       (expect (search marker screen) :to-be-truthy)
                       (unless (search cursor screen)
                         (expect (search cursor (%e2e-pty-read-until fd cursor)) :to-be-truthy)))
                     (nshell.infrastructure.acl:pty-write fd (string #\Return))
                     (expect (search (second item) (%e2e-pty-read-until fd (second item))) :to-be-truthy))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "repl-search-renders-older-multiline-match"
    (let ((older (format nil "echo H06_OLD_START~%echo H06_NEEDLE_OLD_CONTINUATION"))
          (newer (format nil "echo H06_NEW_START~%echo H06_NEEDLE_NEW_CONTINUATION")))
      (with-repl-history-lines (older newer)
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-input-state ()
              (multiple-value-bind (state output)
                  (nshell.presentation:reduce-input-state nshell.presentation::*input-state*
                                                          (input-key-event :ctrl-r))
                (expect :search-start :to-be output)
                (setf nshell.presentation::*input-state* state)
                (capture-process-output-event output))
              (let ((rendered ""))
                (dolist (ch (coerce "H06_NEEDLE" 'list))
                  (multiple-value-bind (state output)
                      (nshell.presentation:reduce-input-state nshell.presentation::*input-state*
                                                              (input-key-event :char ch))
                    (expect :search-update :to-be output)
                    (setf nshell.presentation::*input-state* state
                          rendered (capture-process-output-event output))))
                (expect newer :to-equal
                        (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
                (expect (search "OLD_CONTINUATION" rendered) :to-be-truthy))))))))
  (it "e2e-enter-executes-typed-text-with-v2-history-suggestion"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "executes typed text with a history suggestion"
      (%assert-enter-typed-suggestion nil)))
  (it "e2e-enter-executes-pasted-text-with-v2-history-suggestion"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "executes pasted text with a history suggestion"
      (%assert-enter-typed-suggestion t)))
  (it "e2e-history-reverse-search-reads-the-draft-literally"
    (with-repl-test-state
      (loop for (draft wanted other)
              in '(("status:failure" "gh pr list --search status:failure" "ls")
                   ("status:failed" "gh pr list --search status:failed" "ls")
                   (":fail" "echo :fail" "ls")
                   ("cwd:/nowhere" "echo cwd:/nowhere" "ls")
                   ("echo  a" "echo  a" "echo a")
                   ("say \"a" "say \"a b\"" "say a"))
            do (let ((history (history-kit:make-history :capacity 10)))
                 (add-history-record history wanted :exit-code 0 :origin :typed)
                 (add-history-record history other :exit-code 0 :origin :typed)
                 (setf nshell.presentation::*history* history)
                 (with-repl-input-state (:buffer draft :cursor-pos (length draft))
                   (multiple-value-bind (searching output)
                       (nshell.presentation:reduce-input-state
                        nshell.presentation::*input-state*
                        (input-key-event :ctrl-r))
                     (setf nshell.presentation::*input-state* searching)
                     (capture-process-output-event output))
                   (expect (nshell.presentation:input-state-buffer
                            nshell.presentation::*input-state*)
                           :to-equal wanted))))))
  (it "e2e-history-reverse-search-filters-failed-records"
    (with-repl-test-state
      (let ((history (history-kit:make-history :capacity 10)))
        (add-history-record history "git status" :exit-code 0 :origin :typed)
        (add-history-record history "git deploy" :exit-code 7 :origin :agent)
        (setf nshell.presentation::*history* history)
        (with-repl-input-state ()
          (multiple-value-bind (searching output)
              (nshell.presentation:reduce-input-state
               nshell.presentation::*input-state*
               (input-key-event :ctrl-r))
            (expect :search-start :to-be output)
            (setf nshell.presentation::*input-state* searching)
            (capture-process-output-event output))
          (dolist (ch (coerce "status:failed git" 'list))
            (multiple-value-bind (updated output)
                (nshell.presentation:reduce-input-state
                 nshell.presentation::*input-state*
                 (input-key-event :char ch))
              (expect :search-update :to-be output)
              (setf nshell.presentation::*input-state* updated)
              (capture-process-output-event output)))
          (expect "git deploy"
                  :to-equal
                  (nshell.presentation:input-state-buffer
                   nshell.presentation::*input-state*))))))

  (it "e2e-history-reverse-search-selects-and-executes-match"
    (let ((history (history-kit:make-history :capacity 10))
          (state (input-state)))
      (history-kit:history-add history "docker ps")
      (history-kit:history-add history "git status --short")
      (multiple-value-bind (search-state start-output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :ctrl-r))
        (expect :search-start :to-be start-output)
        (setf state search-state))
      (dolist (ch (coerce "status" 'list))
        (setf state (reduce-once state :char ch)))
      (let* ((entries (nshell.application:search-history-use-case
                       history
                       (nshell.presentation:input-state-search-query state)
                       :contains))
             (texts (history-kit:history-entry-texts entries)))
        (setf state
              (nshell.presentation:apply-history-search-results-to-input-state
               state texts)))
      (expect "git status --short" :to-equal (nshell.presentation:input-state-buffer state))
      (multiple-value-bind (finished output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :enter))
        (progn (expect :suggest-update :to-be output) (expect :execute :to-be (nth-value 1 (nshell.presentation:reduce-input-state finished (input-key-event :enter)))))
        (expect :insert :to-be (nshell.presentation:input-state-mode finished))
        (expect "git status --short" :to-equal (nshell.presentation:input-state-buffer finished)))))

  (it "e2e-history-reverse-search-starts-with-recent-history-and-restores-draft"
    (with-repl-history-lines ("docker ps" "git status --short")
      (loop for (draft query shown) in '(("" "" "git status --short")
                                         ("docker" "docker" "docker ps"))
            do (with-repl-input-state (:buffer draft :cursor-pos (length draft))
                 (multiple-value-bind (searching start-output)
                     (nshell.presentation:reduce-input-state
                      nshell.presentation::*input-state* (input-key-event :ctrl-r))
                   (expect :search-start :to-be start-output)
                   (setf nshell.presentation::*input-state* searching)
                   (capture-process-output-event start-output))
                 (expect :search :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
                 (expect shown :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
                 (expect query :to-equal (nshell.presentation:input-state-search-query nshell.presentation::*input-state*))
                 (let ((restored (reduce-once nshell.presentation::*input-state* :escape)))
                   (expect draft :to-equal (nshell.presentation:input-state-buffer restored))
                   (expect (length draft) :to-equal (nshell.presentation:input-state-cursor-pos restored)))))))

  (it "e2e-history-reverse-search-keeps-an-unmatched-draft"
    (with-repl-history-lines ("echo old-entry")
      (let ((nshell.presentation::*vi-mode-enabled* t))
        (dolist (mode '(:insert :vi-command))
          (with-repl-input-state (:buffer "echo my-unsent-draft" :cursor-pos 20 :mode mode)
            (multiple-value-bind (searching start-output)
                (nshell.presentation:reduce-input-state
                 nshell.presentation::*input-state* (input-key-event :ctrl-r))
              (setf nshell.presentation::*input-state* searching)
              (capture-process-output-event start-output))
            (expect "echo my-unsent-draft"
                    :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
            (multiple-value-bind (finished output)
                (nshell.presentation:reduce-input-state
                 nshell.presentation::*input-state* (input-key-event :enter))
              (expect :suggest-update :to-be output)
              (expect mode :to-be (nshell.presentation:input-state-mode finished))
              (expect "echo my-unsent-draft"
                      :to-equal (nshell.presentation:input-state-buffer finished))
              (expect :execute :to-be (nth-value 1 (reduce-once finished :enter)))))))))

  (it "e2e-history-reverse-search-right-then-enter-runs-nothing"
    (with-repl-history-lines ("echo first one" "echo second two" "echo third three")
      (with-repl-input-state ()
        (let ((outputs nil))
          (flet ((press (type &optional char)
                   (multiple-value-bind (next output)
                       (nshell.presentation:reduce-input-state
                        nshell.presentation::*input-state* (input-key-event type char))
                     (push output outputs)
                     (setf nshell.presentation::*input-state* next)
                     ;; The line would really run, so :EXECUTE is only recorded.
                     (unless (eq output :execute)
                       (capture-process-output-event output)))))
            (press :ctrl-r)
            (press :char #\e)
            (press :char #\c)
            (press :right)
            (press :enter))
          (expect (member :execute outputs) :to-be nil)
          (expect :insert :to-be (nshell.presentation:input-state-mode
                                  nshell.presentation::*input-state*))
          (is-input-state nshell.presentation::*input-state*
                          :buffer "echo second two" :cursor-pos 15)))))

  (it "e2e-history-reverse-search-accepts-match-for-editing"
    (let ((history (history-kit:make-history :capacity 10))
          (state (input-state :buffer "git " :cursor-pos 4)))
      (history-kit:history-add history "docker ps")
      (history-kit:history-add history "git status --short")
      (multiple-value-bind (search-state start-output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :ctrl-r))
        (expect :search-start :to-be start-output)
        (setf state search-state))
      (dolist (ch (coerce "status" 'list))
        (setf state (reduce-once state :char ch)))
      (let* ((entries (nshell.application:search-history-use-case
                       history
                       (nshell.presentation:input-state-search-query state)
                       :contains))
             (texts (history-kit:history-entry-texts entries)))
        (setf state
              (nshell.presentation:apply-history-search-results-to-input-state
               state texts)))
      (multiple-value-bind (accepted output)
          (nshell.presentation:reduce-input-state
           state
           (input-key-event :enter))
        (expect :suggest-update :to-be output)
        (expect :insert :to-be (nshell.presentation:input-state-mode accepted))
        (expect "git status --short" :to-equal (nshell.presentation:input-state-buffer accepted))
        (multiple-value-bind (edited edit-output)
            (nshell.presentation:reduce-input-state
             accepted
             (input-key-event :char #\!))
          (expect :suggest-update :to-be edit-output)
          (expect "git status --short!" :to-equal (nshell.presentation:input-state-buffer edited))))))

  (it "e2e-history-reverse-search-accepts-bracketed-paste-query"
    (with-repl-history-lines ("docker ps" "git status --short")
      (with-repl-input-state (:buffer "git " :cursor-pos 4)
        (multiple-value-bind (searching start-output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :ctrl-r))
          (expect :search-start :to-be start-output)
          (setf nshell.presentation::*input-state* searching)
          (capture-process-output-event start-output))
        (multiple-value-bind (updated output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :paste nil nil
                              '(:protocol :bracketed :text "status --short")))
          (expect :search-update :to-be output)
          (setf nshell.presentation::*input-state* updated)
          (capture-process-output-event output))
        (expect "git status --short" :to-equal (nshell.presentation:input-state-search-query
                      nshell.presentation::*input-state*))
        (is-input-state nshell.presentation::*input-state*
                        :buffer "git status --short"
                        :cursor-pos 18))))

  (it "e2e-history-reverse-search-prefers-continuation-line-prefix"
    (with-repl-history-lines ("echo setup
git status" "printf 'not a prefix git'")
      (let ((multiline "echo setup
git status"))
        (with-repl-input-state ()
          (multiple-value-bind (searching output)
              (nshell.presentation:reduce-input-state
               nshell.presentation::*input-state*
               (input-key-event :ctrl-r))
            (expect :search-start :to-be output)
            (setf nshell.presentation::*input-state* searching)
            (capture-process-output-event output))
          (dolist (ch (coerce "git" 'list))
            (multiple-value-bind (updated output)
                (nshell.presentation:reduce-input-state
                 nshell.presentation::*input-state*
                 (input-key-event :char ch))
              (expect :search-update :to-be output)
              (setf nshell.presentation::*input-state* updated)
              (capture-process-output-event output)))
          (is-input-state nshell.presentation::*input-state*
                          :buffer multiline
                          :cursor-pos (length multiline))))))

  (it "e2e-history-up-walks-newest-first-through-continuation-line-matches"
    (with-repl-history-lines ("echo setup
git status" "printf 'not a prefix git'")
      (let ((multiline "echo setup
git status"))
        (with-repl-input-state (:buffer "git" :cursor-pos 3)
          (dolist (expected (list "printf 'not a prefix git'" multiline))
            (multiple-value-bind (requested output)
                (nshell.presentation:reduce-input-state
                 nshell.presentation::*input-state*
                 (input-key-event :up))
              (expect :history-prev :to-be output)
              (setf nshell.presentation::*input-state* requested)
              (capture-process-output-event output))
            (is-input-state nshell.presentation::*input-state*
                            :buffer expected
                            :cursor-pos (length expected)))))))

  (it "e2e-history-autosuggests-continuation-line-prefix"
    (with-repl-history-lines ("echo setup
git status --short")
      (with-repl-input-state (:buffer "git st" :cursor-pos 6)
        (let ((suggestion (nshell.presentation:compute-suggestion
                           nshell.presentation::*history*
                           (nshell.presentation:input-state-buffer
                            nshell.presentation::*input-state*))))
          (expect "atus --short" :to-equal suggestion))
        (let ((with-suggestion
                (nshell.presentation::copy-input-state-with
                 nshell.presentation::*input-state*
                 :suggestion "atus --short")))
          (multiple-value-bind (accepted output)
              (nshell.presentation:reduce-input-state
               with-suggestion
               (input-key-event :right))
            (expect :suggest-update :to-be output)
            (is-input-state accepted
                            :buffer "git status --short"
                            :cursor-pos 18))))))

  (it "e2e-history-alt-dot-inserts-last-argument-for-editing"
    (with-repl-history-lines ("git status --short")
      (with-repl-input-state (:buffer "echo " :cursor-pos 5)
        (multiple-value-bind (requested output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :alt-dot))
          (expect :insert-last-argument :to-be output)
          (is-input-state requested :buffer "echo " :cursor-pos 5)
          (setf nshell.presentation::*input-state* requested)
          (capture-process-output-event output)
          (is-input-state nshell.presentation::*input-state*
                          :buffer "echo --short"
                          :cursor-pos 12)))))

  (it "e2e-history-alt-dot-cycles-older-last-arguments"
    (with-repl-history-lines ("docker compose up api" "git status --short")
      (with-repl-input-state (:buffer "echo " :cursor-pos 5)
        (multiple-value-bind (requested output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :alt-dot))
          (expect :insert-last-argument :to-be output)
          (setf nshell.presentation::*input-state* requested)
          (capture-process-output-event output))
        (is-input-state nshell.presentation::*input-state*
                        :buffer "echo --short"
                        :cursor-pos 12)
        (multiple-value-bind (requested output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :alt-dot))
          (expect :insert-last-argument :to-be output)
          (setf nshell.presentation::*input-state* requested)
          (capture-process-output-event output))
        (is-input-state nshell.presentation::*input-state*
                        :buffer "echo api"
                        :cursor-pos 8))))

  (it "e2e-history-edit-after-up-starts-a-new-prefix-navigation"
    (with-repl-history-lines ("git commit" "grep needle" "git status")
      (with-repl-input-state (:buffer "git" :cursor-pos 3)
        (multiple-value-bind (requested output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :up))
          (expect :history-prev :to-be output)
          (setf nshell.presentation::*input-state* requested)
          (capture-process-output-event output))
        (is-input-state nshell.presentation::*input-state*
                        :buffer "git status"
                        :cursor-pos 10)
        (multiple-value-bind (edited edit-output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :char #\!))
          (expect :suggest-update :to-be edit-output)
          (setf nshell.presentation::*input-state* edited)
          (capture-process-output-event edit-output))
        (is-input-state nshell.presentation::*input-state*
                        :buffer "git status!"
                        :cursor-pos 11)
        (multiple-value-bind (requested-again output-again)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :up))
          (expect :history-prev :to-be output-again)
          (setf nshell.presentation::*input-state* requested-again)
          (capture-process-output-event output-again))
        (is-input-state nshell.presentation::*input-state*
                        :buffer "git status!"
                        :cursor-pos 11)))))
