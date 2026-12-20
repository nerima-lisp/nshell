(in-package #:nshell/test)

(defun %require-test-relay-binary ()
  (let ((binary (host-kit:getenv "NSHELL_BIN")))
    (unless (and binary (probe-file binary))
      (if (host-kit:getenv "CI")
          (error "PTY relay tests require NSHELL_BIN")
          (skip "PTY relay tests require a built NSHELL_BIN")))
    binary))

(describe "interactive clipboard builtin"
  (it "reports usage instead of reading the terminal"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "clip")
                 (%e2e-pty-read-until fd "clip: usage:" :process-id pid)
                 (%e2e-pty-write-line fd "echo S5_CLIP_$?")
                 (%e2e-pty-read-until fd "S5_CLIP_2" :process-id pid)
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "exec terminal inheritance"
  (it-each (("1") ("2")) "keeps descriptor ~a attached to the terminal" (descriptor)
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd (format nil "exec /bin/test -t ~a" descriptor))
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "foreground relay helper"
  (it-each (("0" 0) ("7" 7)) "propagates child exit status ~a" (requested expected)
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches the built nshell helper under a PTY"
      (let ((program (host-kit:getenv "NSHELL_BIN")) (pty nil))
        (unless (and program (probe-file program))
          (if (host-kit:getenv "CI")
              (error "NSHELL_BIN must name the built nshell executable")
              (skip "requires the built nshell executable")))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn
                          program (list "--pty-helper" "--" "sh" "-c"
                                        (format nil "exit ~a" requested))
                          :environment (%e2e-child-environment)))
               (%assert-pty-child-exit pty expected))
          (%terminate-pty-process pty))))))

(describe "foreground relay helper lifecycle"
  (it "stops, resumes and preserves the child status"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches the built nshell helper under a PTY"
      (let ((program (host-kit:getenv "NSHELL_BIN")) (pty nil))
        (unless (and program (probe-file program))
          (if (host-kit:getenv "CI")
              (error "NSHELL_BIN must name the built nshell executable")
              (skip "requires the built nshell executable")))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn
                          program (list "--pty-helper" "--" "sh" "-c"
                                        "printf 'helper-%s\\n' ready; IFS= read -r value; exit 7")
                          :environment (%e2e-child-environment)))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-read-until fd "helper-ready" :process-id pid)
                 (nshell.infrastructure.acl:pty-write fd (string (code-char 26)))
                 (expect (loop repeat 200
                               thereis (multiple-value-bind (observed state)
                                           (nshell.infrastructure.acl:wait-job pid :nohang t :untraced t)
                                         (declare (ignore observed))
                                         (if (eq state :stopped) t (progn (sleep 0.05) nil))))
                         :to-be-truthy)
                 (nshell.infrastructure.acl:kill-process pid :sigcont)
                 (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                 (%assert-pty-child-exit pty 7)))
          (%terminate-pty-process pty)))))

  (it "propagates a child signal"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches the built nshell helper under a PTY"
      (let ((program (host-kit:getenv "NSHELL_BIN")) (pty nil))
        (unless (and program (probe-file program))
          (if (host-kit:getenv "CI")
              (error "NSHELL_BIN must name the built nshell executable")
              (skip "requires the built nshell executable")))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn
                          program (list "--pty-helper" "--" "sh" "-c" "kill -TERM $$")
                          :environment (%e2e-child-environment)))
               (expect (list (nshell.infrastructure.acl:pty-process-pid pty)
                             :signaled sb-unix:sigterm)
                       :to-equal (%wait-pty-child-exit pty :attempts 200 :delay 0.05)))
          (%terminate-pty-process pty))))))

(describe "foreground external output collection"
  (it "retains terminal output from an external foreground command"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let* ((binary (%require-test-relay-binary))
             (program (or binary (%absolute-sbcl-executable)))
             (arguments (unless binary (%nshell-main-pty-arguments)))
             (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program arguments
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-startup fd pid)
                 (%e2e-pty-write-line fd "/usr/bin/printf 'S5_PTY_%s\\n' captured")
                 (expect (search "S5_PTY_captured"
                                 (%e2e-pty-read-until fd (format nil "~c]133;D;" (code-char 27))
                                                      :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "(out)")
                 (expect (search "S5_PTY_captured"
                                 (%e2e-pty-read-until fd "S5_PTY_captured" :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "foreground external pipeline output collection"
  (it "retains terminal output from an external foreground pipeline"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let* ((binary (%require-test-relay-binary))
             (program (or binary (%absolute-sbcl-executable)))
             (arguments (unless binary (%nshell-main-pty-arguments)))
             (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program arguments
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-startup fd pid)
                 (%e2e-pty-write-line fd "sh -c 'printf \"S5_PIPE_%s\\n\" captured' | sh -c 'cat'")
                 (expect (search "S5_PIPE_captured"
                                 (%e2e-pty-read-until fd (format nil "~c]133;D;" (code-char 27))
                                                      :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "(out)")
                 (expect (search "S5_PIPE_captured"
                                 (%e2e-pty-read-until fd "S5_PIPE_captured" :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "private foreground commands"
  (it "does not save terminal command output"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let* ((binary (%require-test-relay-binary))
               (program (or binary (%absolute-sbcl-executable)))
               (arguments (append (unless binary (%nshell-main-pty-arguments)) (list "--private")))
               (cache (namestring directory))
               (environment (cons (format nil "XDG_CACHE_HOME=~a" cache)
                                  (remove-if (lambda (entry) (uiop:string-prefix-p "XDG_CACHE_HOME=" entry))
                                             (%e2e-child-environment))))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn program arguments :environment environment :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (%e2e-pty-write-line fd "sh -c 'echo S5_PRIVATE_output'")
                   (expect (search "S5_PRIVATE_output"
                                   (%e2e-pty-read-until fd (format nil "~c]133;D;" (code-char 27))
                                                        :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "exit 0")
                   (%assert-pty-child-exit pty))
                 (expect (directory (merge-pathnames "nshell/out/s_*/*.txt" directory)) :to-be-null))
            (%terminate-pty-process pty)))))))

(describe "foreground relay diagnostics"
  (it "provides merged terminal output to ai why"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let* ((binary (%require-test-relay-binary))
             (program (or binary (%absolute-sbcl-executable)))
             (arguments (unless binary (%nshell-main-pty-arguments)))
             (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program arguments
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-startup fd pid)
                 (%e2e-pty-write-line fd "ls /S5_DIAG_missing_for_relay_test")
                 (%e2e-pty-read-until fd (format nil "~c]133;D;" (code-char 27)) :process-id pid)
                 (%e2e-pty-write-line
                  fd "(format t \"S5_WHY:<~a>\" (nshell.application:last-command-output-tail))")
                 (expect (search "S5_WHY:<ls:"
                                 (%e2e-pty-read-until fd (format nil "~c]133;D;" (code-char 27))
                                                      :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "foreground relay redaction"
  (it "does not save a secret environment value printed by a terminal command"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let* ((binary (%require-test-relay-binary))
             (program (or binary (%absolute-sbcl-executable)))
             (arguments (unless binary (%nshell-main-pty-arguments)))
             (environment (cons "S5_SECRET=relay-secret-value!" (%e2e-child-environment)))
             (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program arguments :environment environment :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-startup fd pid)
                 (%e2e-pty-write-line fd "printenv S5_SECRET")
                 (%e2e-pty-read-until fd (format nil "~c]133;D;0" (code-char 27)) :process-id pid)
                 (%e2e-pty-write-line fd "(out)")
                 (let ((output (%e2e-pty-read-until fd (format nil "~c]133;D;" (code-char 27))
                                                    :process-id pid)))
                   (expect (search "relay-secret-value!" output) :to-be-null)
                   (expect (search "[REDACTED]" output) :to-be-truthy))
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "foreground external pipeline statuses"
  (it "keeps each stage status and pipefail behavior"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let* ((binary (%require-test-relay-binary))
             (program (or binary (%absolute-sbcl-executable)))
             (arguments (unless binary (%nshell-main-pty-arguments)))
             (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program arguments
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-startup fd pid)
                 (%e2e-pty-write-line fd "sh -c 'exit 7' | sh -c 'exit 3'")
                 (%e2e-pty-read-until fd (format nil "~c]133;D;3" (code-char 27)) :process-id pid)
                 (%e2e-pty-write-line fd "printf 'S5_STATUS:<%s>' $pipestatus")
                 (expect (search "S5_STATUS:<7>S5_STATUS:<3>"
                                 (%e2e-pty-read-until fd (format nil "~c]133;D;0" (code-char 27))
                                                      :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "set -o pipefail")
                 (%e2e-pty-read-until fd (format nil "~c]133;D;0" (code-char 27)) :process-id pid)
                 (%e2e-pty-write-line fd "sh -c 'exit 7' | sh -c 'exit 3'")
                 (%e2e-pty-read-until fd (format nil "~c]133;D;7" (code-char 27)) :process-id pid)
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "foreground external pipeline environments"
  (it "keeps each stage's exported environment"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let* ((binary (%require-test-relay-binary))
             (program (or binary (%absolute-sbcl-executable)))
             (arguments (unless binary (%nshell-main-pty-arguments)))
             (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program arguments
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-startup fd pid)
                 (%e2e-pty-write-line
                  fd "S5_STAGE=left sh -c 'printenv S5_STAGE' | S5_STAGE=right sh -c 'cat; printenv S5_STAGE'")
                 (let ((output (%e2e-pty-read-until fd (format nil "~c]133;D;0" (code-char 27))
                                                    :process-id pid)))
                   (expect (search (format nil "left~c~cright" #\Return #\Newline) output)
                           :to-be-truthy))
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "foreground external input redirection"
  (it "does not save terminal output when standard input is redirected"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let* ((binary (%require-test-relay-binary))
             (program (or binary (%absolute-sbcl-executable)))
             (arguments (unless binary (%nshell-main-pty-arguments)))
             (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program arguments
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-startup fd pid)
                 (%e2e-pty-write-line fd "sh -c 'printf \"S5_INPUT_%s\\n\" redirected' < /dev/null")
                 (%e2e-pty-read-until fd (format nil "~c]133;D;0" (code-char 27)) :process-id pid)
                 (%e2e-pty-write-line fd "(out)")
                 (expect (search "S5_INPUT_redirected"
                                 (%e2e-pty-read-until fd (format nil "~c]133;D;" (code-char 27)) :process-id pid))
                         :to-be-falsy)
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "foreground external input redirection typeahead"
  (it "retains terminal input typed while standard input is redirected"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let* ((binary (%require-test-relay-binary))
             (program (or binary (%absolute-sbcl-executable)))
             (arguments (unless binary (%nshell-main-pty-arguments)))
             (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program arguments
                                          :environment (%e2e-child-environment)
                                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-startup fd pid)
                 (%e2e-pty-write-line fd "sh -c 'printf \"S5_READY_%s\\n\" now; sleep 2' < /dev/null")
                 (%e2e-pty-read-until fd "S5_READY_now" :process-id pid)
                 (%e2e-pty-write-line fd "printf 'S5_TYPE_%s\\n' AHEAD")
                 (expect (search "S5_TYPE_AHEAD"
                                 (%e2e-pty-read-until fd "S5_TYPE_AHEAD" :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "interactive output reuse"
  (it "stores builtin output and opens the record pager"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn
                          program (%nshell-main-pty-arguments)
                          :environment
                          (append (list "TERM=xterm-256color" "NSHELL_PROMPT=S5_OUT_PROMPT> ")
                                  (remove-if (lambda (entry)
                                               (or (uiop:string-prefix-p "TERM=" entry)
                                                   (uiop:string-prefix-p "NSHELL_PROMPT=" entry)))
                                             (%e2e-child-environment)))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "echo S5_OUTPUT_$((1+1))")
                 (%e2e-pty-read-until fd "S5_OUTPUT_2" :process-id pid)
                 (%e2e-pty-write-line fd "(out)")
                 (expect (search "S5_OUTPUT_2"
                                 (%e2e-pty-read-until fd "S5_OUTPUT_2" :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "(view)")
                 (%e2e-pty-read-until fd "Filter:" :process-id pid)
                 (nshell.infrastructure.acl:pty-write fd (string (code-char 27)))
                 (%e2e-pty-read-until fd "S5_OUT_PROMPT" :process-id pid)
                 (%e2e-pty-write-line fd "/bin/test -t 1")
                 (%e2e-pty-write-line fd "echo TTY_$?")
                 (%e2e-pty-read-until fd "TTY_0" :process-id pid)
                 (%e2e-pty-write-line fd "exit 0")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "interactive file picker"
  (it "inserts a selected file into the command line"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream (merge-pathnames "s5_unique_candidate.txt" directory)
                                  :direction :output :if-exists :error)
            (write-line "S5_PICKED_CONTENT" stream))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment (%e2e-child-environment) :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd
                                        (format nil "cd ~a" (nshell.domain.parsing::%shell-quote
                                                              (namestring directory))))
                   (nshell.infrastructure.acl:pty-write fd (format nil "cat ~ct" (code-char 27)))
                   (%e2e-pty-read-until fd "s5_unique_candidate.txt" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (format nil "s5_uniq~c~c" #\Return #\Return))
                   (%e2e-pty-read-until fd "S5_PICKED_CONTENT" :process-id pid)
                   (%e2e-pty-write-line fd "exit 0")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))

(describe "fish migration terminal integrations"
  (it "command-not-found invokes nix-index for the missing command"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let ((program (%absolute-sbcl-executable))
              (tool (merge-pathnames "command-not-found" dir))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream tool :direction :output :if-exists :supersede)
            (format stream "#!~a~%" (%resolve-real-external-executable "sh"))
            (write-line "printf 'S5_NIX_INDEX_FOUND:%s\\n' \"$1\"" stream))
          (sb-posix:chmod (namestring tool) #o700)
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (append (list (format nil "PATH=~a:/usr/bin:/bin" (namestring dir))
                                          "NSHELL_PROMPT=S5_NIX_INDEX_PROMPT> ")
                                    (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "s5_missing_tool")
                   (expect (search "S5_NIX_INDEX_FOUND:s5_missing_tool"
                                   (%e2e-pty-read-until fd "S5_NIX_INDEX_FOUND:s5_missing_tool"
                                                        :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-read-until fd "S5_NIX_INDEX_PROMPT" :process-id pid)
                   (%e2e-pty-write-line fd "exit 0")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))

  (it "kitty receives OSC 7 for the changed working directory"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let* ((program (%absolute-sbcl-executable))
               (tool (merge-pathnames "kitty" dir))
               (target (merge-pathnames "s5_kitty_target/" dir))
               (saved (nshell.infrastructure.acl:current-working-directory))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist target)
          (with-open-file (stream tool :direction :output :if-exists :supersede)
            (format stream "#!~a~%exit 0~%" (%resolve-real-external-executable "sh")))
          (sb-posix:chmod (namestring tool) #o700)
          (unwind-protect
               (progn
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (append (list (format nil "PATH=~a:/usr/bin:/bin" (namestring dir))
                                          "TERM=xterm-256color"
                                          "NSHELL_PROMPT=S5_KITTY_PROMPT> ")
                                    (remove-if (lambda (entry)
                                                 (or (uiop:string-prefix-p "PATH=" entry)
                                                     (uiop:string-prefix-p "TERM=" entry)))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "cd s5_kitty_target")
                   (let* ((output (%e2e-pty-read-until fd (format nil "s5_kitty_target/~c~c" (code-char 27) #\\) :process-id pid))
                          (osc (search (format nil "~c]7;file://" (code-char 27)) output)))
                     (expect osc :to-be-truthy)
                     (expect (and osc (search "s5_kitty_target" output :start2 osc)) :to-be-truthy))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))

(describe "bound user commands"
  (it "runs external commands and defcmd bindings"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let ((program (%absolute-sbcl-executable))
              (tool (merge-pathnames "s5_external" dir))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream tool :direction :output :if-exists :supersede)
            (format stream "#!~a~%" (%resolve-real-external-executable "sh"))
            (write-line "printf 'S5_RUN:%s\\n' \"$1\"" stream))
          (sb-posix:chmod (namestring tool) #o700)
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (append (list (format nil "PATH=~a:/usr/bin:/bin" (namestring dir)))
                                    (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "(defcmd s5cmd () (s5_external function))")
                   (%e2e-pty-write-line fd "bind ctrl-o 's5_external direct'")
                   (%e2e-pty-write-line fd "bind ctrl-o")
                   (%e2e-pty-read-until fd "--command s5_external direct" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 15)))
                   (expect (search "S5_RUN:direct" (%e2e-pty-read-until fd "S5_RUN:direct" :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "bind ctrl-o s5cmd")
                   (%e2e-pty-write-line fd "bind ctrl-o")
                   (%e2e-pty-read-until fd "--command s5cmd" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 15)))
                   (expect (search "S5_RUN:function" (%e2e-pty-read-until fd "S5_RUN:function" :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "exit 0")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))
