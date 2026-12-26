(in-package #:nshell/test)

(describe "e2e-signal-tests"
  (it "e2e-main-interactive-pty-ctrl-c-discards-pending-input"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable))
            (pty nil))
        (unless program
          (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty
                     (%e2e-pty-spawn
                     program (%nshell-main-pty-arguments)
                     :environment
                     (cons "NSHELL_PROMPT=pty-signal-ready>"
                           (%e2e-child-environment))
                     :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (nshell.infrastructure.acl:pty-write fd "exit 91")
                 (expect (search "91" (%e2e-pty-read-until fd "91")) :to-be-truthy)
                 (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                 (expect (search "pty-signal-ready>"
                                 (%e2e-pty-read-until fd "pty-signal-ready>"))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd ":")
                 (expect (search "pty-signal-ready>"
                                 (%e2e-pty-read-until fd "pty-signal-ready>"))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "printf 'prompt-recovered:<%s>\\n' yes")
                 (expect (search "prompt-recovered:<yes>"
                                 (%e2e-pty-read-until
                                  fd
                                  "prompt-recovered:<yes>"
                                  :timeout 15.0))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (expect (search "Goodbye!" (%e2e-pty-read-until fd "Goodbye!")) :to-be-truthy)
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(describe "e2e-screen-terminal-tests"
  (it "executes U03 marker in a screen terminal"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable))
            (pty nil))
        (unless program
          (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty
                     (%e2e-pty-spawn
                      program (%nshell-main-pty-arguments)
                      :environment
                      (append '("TERM=screen-256color" "SCENARIO_MARKER=U03_TMUX_SCREEN_OK")
                              (remove-if (lambda (entry) (uiop:string-prefix-p "TERM=" entry))
                                         (%e2e-child-environment)))
                      :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd "echo $SCENARIO_MARKER")
                 (expect (search "U03_TMUX_SCREEN_OK"
                                 (%e2e-pty-read-until fd "U03_TMUX_SCREEN_OK"
                                                      :process-id (nshell.infrastructure.acl:pty-process-pid pty)))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty)))))
  (it "F11 renders per-environment SGR in a PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable)))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (dolist (case '(("TERM=xterm" nil :16)
                        ("TERM=xterm-256color" nil :256)
                        ("TERM=xterm-256color" ("NO_COLOR=1" "COLORTERM=truecolor") :none)))
          (let ((pty nil))
            (unwind-protect
                 (progn
                   (setf pty (%e2e-pty-spawn
                              program (%nshell-main-pty-arguments)
                              :environment
                              (append (list (first case) "NSHELL_PROMPT=F11> ")
                                      (second case)
                                      (remove-if (lambda (entry)
                                                   (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                         '("TERM=" "NO_COLOR=" "COLORTERM=")))
                                                 (%e2e-child-environment)))
                              :rows 24 :cols 80))
                   (let* ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                          (pid (nshell.infrastructure.acl:pty-process-pid pty))
                          (output (%e2e-pty-await-startup fd pid)))
                     (nshell.infrastructure.acl:pty-write fd "echo F11_COMMAND_OK")
                     (let ((needle (case (third case)
                                     (:16 (esc-sequence "[1;96m"))
                                     (:256 (concatenate 'string (esc-sequence "[1;38;5;117m")
                                                        "echo" (esc-sequence "[0m")))
                                     (:none "F11_COMMAND_OK"))))
                       (setf output (concatenate 'string output
                                                 (%e2e-pty-read-until fd needle :process-id pid))))
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 10)))
                     (setf output (concatenate 'string output
                                               (%e2e-pty-read-until fd
                                                                    (format nil "F11_COMMAND_OK~C~C" #\Return #\Newline)
                                                                    :process-id pid)))
                     (%e2e-pty-write-line fd "exit")
                     (setf output (concatenate 'string output
                                               (%e2e-pty-read-until fd "Goodbye!" :process-id pid)))
                     (let ((status
                             (loop repeat 80
                                   for status = (multiple-value-list
                                                 (nshell.infrastructure.acl:wait-job pid :nohang t))
                                   for chunk = (%e2e-pty-read-available fd :timeout-usec 0)
                                   do (when chunk (setf output (concatenate 'string output chunk)))
                                   when (member (second status) '(:exited :signaled :no-child))
                                     return status
                                   do (sleep 0.05))))
                       (loop for chunk = (%e2e-pty-read-available fd :timeout-usec 0)
                             while chunk do (setf output (concatenate 'string output chunk)))
                       (expect (list pid :exited 0) :to-equal status))
                     (when (eq (third case) :none)
                       (dolist (sgr (list (esc-sequence "[1;96m")
                                          (esc-sequence "[1;38;5;117m")
                                          (esc-sequence "[1;38;2;")))
                         (expect (search sgr output) :to-be-falsy)))))
              (%terminate-pty-process pty))))))))
(describe "e2e-path-highlight-tests"
  (it "K02 highlights a relative path in a PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let ((saved (nshell.infrastructure.acl:current-working-directory))
              (program (%absolute-sbcl-executable))
              (arguments (%nshell-main-pty-arguments))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (with-open-file (stream (merge-pathnames "known-path.txt" dir) :direction :output :if-exists :supersede)
                   (write-string "known" stream))
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn program arguments :environment
                                       (cons "NSHELL_PROMPT=K02_READY> " (%e2e-child-environment))
                                       :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty))
                       (highlight (concatenate 'string (esc-sequence "[4;38;5;141m") "./known-path.txt" (esc-sequence "[0m"))))
                   (%e2e-pty-await-ready fd pid)
                   (nshell.infrastructure.acl:pty-write fd "echo ./known-path.txt")
                   (expect (search highlight (%e2e-pty-read-until fd highlight :process-id pid)) :to-be-truthy)
                   (%e2e-pty-read-available fd :timeout-usec 0)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (%e2e-pty-read-until fd "K02_READY> " :process-id pid)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))
(describe "e2e-narrow-redraw-scenario-tests"
  (it "executes L06 input after Home and End in a narrow PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty
                     (%e2e-pty-spawn
                      program (%nshell-main-pty-arguments)
                      :environment
                      (append '("SCENARIO_VALUE=L06_LONG_LINE_REDRAW"
                                "NSHELL_PROMPT=SCENARIO_L06-approx-narrow-terminal-redraw> "
                                "LANG=C" "LC_ALL=C")
                              (remove-if (lambda (entry)
                                           (or (uiop:string-prefix-p "LANG=" entry)
                                               (uiop:string-prefix-p "LC_ALL=" entry)))
                                         (%e2e-child-environment)))
                      :rows 24 :cols 20))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "stty size")
                 (%e2e-pty-read-until fd (format nil "24 20~C~C" #\Return #\Newline) :process-id pid)
                 (nshell.infrastructure.acl:pty-write fd "echo \"$SCENARIO_VALUE\"")
                 (%e2e-pty-read-until fd "SCENARIO_VALUE" :process-id pid)
                 (nshell.infrastructure.acl:pty-write fd (esc-sequence "[H"))
                 (nshell.infrastructure.acl:pty-write fd (esc-sequence "[F"))
                 (nshell.infrastructure.acl:pty-write fd (string (code-char 10)))
                 (let* ((line (format nil "L06_LONG_LINE_REDRAW~C~C" (code-char 13) (code-char 10)))
                        (output (%e2e-pty-read-until fd line :process-id pid)))
                   (expect (search line output) :to-be-truthy))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(describe "e2e-custom-prompt-scenario-tests"
  (it "applies L05 prompt and retains it after a command"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty
                     (%e2e-pty-spawn
                      program (%nshell-main-pty-arguments)
                      :environment
                      (append '("TEST_PROMPT_FORMAT=CUSTOM_{path}"
                                "SCENARIO_VALUE=L05_CUSTOM_PROMPT"
                                "NSHELL_PROMPT=SCENARIO_L05_ENV> " "LANG=C" "LC_ALL=C")
                              (remove-if (lambda (entry)
                                           (or (uiop:string-prefix-p "LANG=" entry)
                                               (uiop:string-prefix-p "LC_ALL=" entry)))
                                         (%e2e-child-environment)))
                      :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "prompt left \"$TEST_PROMPT_FORMAT\"")
                 (%e2e-pty-read-until fd "CUSTOM_" :process-id pid)
                 (%e2e-pty-write-line fd "echo \"$SCENARIO_VALUE\"")
                 (let* ((line (format nil "L05_CUSTOM_PROMPT~C~C" (code-char 13) (code-char 10)))
                        (output (%e2e-pty-read-until fd line :process-id pid))
                        (after (+ (search line output) (length line))))
                   (unless (search "CUSTOM_" output :start2 after)
                     (setf output (concatenate 'string output
                                               (%e2e-pty-read-until fd "CUSTOM_" :process-id pid))))
                   (expect (search "CUSTOM_" output :start2 after) :to-be-truthy))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(describe "e2e-both-prompt-scenario-tests"
  (it "applies L01 left and right prompts in a PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty
                     (%e2e-pty-spawn
                      program (%nshell-main-pty-arguments)
                      :environment
                      (append '("TEST_LEFT=LEFT_L01" "TEST_RIGHT=RIGHT_L01"
                                "TEST_READY=L01_PROMPT_READY"
                                "NSHELL_PROMPT=SCENARIO_L01_ENV> " "LANG=C" "LC_ALL=C")
                              (remove-if (lambda (entry)
                                           (or (uiop:string-prefix-p "LANG=" entry)
                                               (uiop:string-prefix-p "LC_ALL=" entry)))
                                         (%e2e-child-environment)))
                      :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "prompt left \"$TEST_LEFT\"; echo L01_$((1+1))")
                 (let ((output (%e2e-pty-read-until fd "LEFT_L01" :process-id pid)))
                   (expect (search (format nil "L01_2~C~C" (code-char 13) (code-char 10)) output)
                           :to-be-truthy))
                 (%e2e-pty-write-line fd "prompt right \"$TEST_RIGHT\"; echo L01_$((1+2))")
                 (let ((output (%e2e-pty-read-until fd "RIGHT_L01" :process-id pid)))
                   (expect (search (format nil "L01_3~C~C" (code-char 13) (code-char 10)) output)
                           :to-be-truthy))
                 (%e2e-pty-write-line fd "echo \"$TEST_READY\"")
                 (%e2e-pty-read-until fd
                                      (format nil "L01_PROMPT_READY~C~C" (code-char 13) (code-char 10))
                                      :process-id pid)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(describe "e2e-slow-git-scenario-tests"
  (it "accepts L02 input while git status is running"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let* ((saved (nshell.infrastructure.acl:current-working-directory))
               (program (%absolute-sbcl-executable))
               (arguments (%nshell-main-pty-arguments))
               (git (merge-pathnames "git" dir))
               (log (merge-pathnames "calls.log" dir))
               (pid-path (merge-pathnames "git.pid" dir))
               (pty nil)
               (git-pid nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (with-open-file (stream git :direction :output :if-exists :supersede)
                   (format stream "#!/bin/sh~%printf '%s\\n' \"$*\" >> \"$GIT_LOG\"~%[ \"$1\" = \"-C\" ] || exit 2~%shift 2~%case \"$1\" in~% symbolic-ref) printf 'nshell-l02-slow\\n' ;;~% status) echo $$ > \"$GIT_PID\"; exec /bin/sleep 2 ;;~% *) exit 2 ;;~%esac~%"))
                 (sb-posix:chmod (namestring git) #o755)
                 (uiop:chdir dir)
                 (setf pty
                       (%e2e-pty-spawn
                        program arguments
                        :environment
                        (append (list (format nil "PATH=~A:/usr/bin:/bin" (namestring dir))
                                      (format nil "GIT_LOG=~A" (namestring log))
                                      (format nil "GIT_PID=~A" (namestring pid-path))
                                      "NSHELL_PROMPT=L02_SLOW_PROMPT {git} "
                                      "NSHELL_L02_OUTPUT=L02_SLOW_GIT_OUTPUT")
                                (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (loop repeat 500 until (probe-file pid-path) do (sleep 0.01))
                   (expect (probe-file pid-path) :to-be-truthy)
                   (setf git-pid (parse-integer (uiop:read-file-string pid-path) :junk-allowed t))
                   (expect (sb-posix:kill git-pid 0) :to-equal 0)
                   (let ((calls (uiop:read-file-string log)))
                     (expect (search "symbolic-ref --quiet --short HEAD" calls) :to-be-truthy)
                     (expect (search "status --porcelain" calls) :to-be-truthy))
                   (nshell.infrastructure.acl:pty-write fd "echo $NSHELL_L02_OUTPUT")
                   (%e2e-pty-read-until fd "NSHELL_L02_OUTPUT" :timeout 0.5 :process-id pid)
                   (expect (sb-posix:kill git-pid 0) :to-equal 0)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 10)))
                   (%e2e-pty-read-until fd
                                        (format nil "L02_SLOW_GIT_OUTPUT~C~C" (code-char 13) (code-char 10))
                                        :timeout 0.5 :process-id pid)
                   (expect (sb-posix:kill git-pid 0) :to-equal 0)
                   (nshell.infrastructure.acl:pty-write fd "exit")
                   (%e2e-pty-read-until fd "exit" :timeout 0.5 :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 10)))
                   (expect (list pid :exited 0) :to-equal
                           (%wait-pty-child-exit pty :attempts 100 :delay 0.05))))
            (%terminate-pty-process pty)

            (uiop:chdir saved)))))))
(describe "e2e-delayed-git-scenario-tests"
  (it "accepts Q05 input while git symbolic-ref is running"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let* ((saved (nshell.infrastructure.acl:current-working-directory))
               (program (%absolute-sbcl-executable))
               (arguments (%nshell-main-pty-arguments))
               (git (merge-pathnames "git" dir))
               (log (merge-pathnames "calls.log" dir))
               (pid-path (merge-pathnames "git.pid" dir))
               (pty nil)
               (git-pid nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (with-open-file (stream git :direction :output :if-exists :supersede)
                   (format stream "#!/bin/sh~%printf '%s\\n' \"$*\" >> \"$GIT_LOG\"~%[ \"$1\" = \"-C\" ] || exit 2~%shift 2~%case \"$1\" in~% symbolic-ref) echo $$ > \"$GIT_PID\"; exec /bin/sleep 20 ;;~% *) exit 2 ;;~%esac~%"))
                 (sb-posix:chmod (namestring git) #o755)
                 (uiop:chdir dir)
                 (setf pty
                       (%e2e-pty-spawn
                        program arguments
                        :environment
                        (append (list (format nil "PATH=~A:/usr/bin:/bin" (namestring dir))
                                      (format nil "GIT_LOG=~A" (namestring log))
                                      (format nil "GIT_PID=~A" (namestring pid-path))
                                      "NSHELL_PROMPT=Q05_DELAYED_GIT {git} "
                                      "NSHELL_Q05_OUTPUT=Q05_GIT_PROBE_RESPONSE")
                                (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-startup fd pid)
                   (loop repeat 500 until (probe-file pid-path) do (sleep 0.01))
                   (expect (probe-file pid-path) :to-be-truthy)
                   (setf git-pid (parse-integer (uiop:read-file-string pid-path) :junk-allowed t))
                   (expect (sb-posix:kill git-pid 0) :to-equal 0)
                   (expect (search "symbolic-ref --quiet --short HEAD" (uiop:read-file-string log)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd "echo $NSHELL_Q05_OUTPUT")
                   (%e2e-pty-read-until fd "NSHELL_Q05_OUTPUT" :timeout 2 :process-id pid)
                   (expect (sb-posix:kill git-pid 0) :to-equal 0)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 10)))
                   (%e2e-pty-read-until fd
                                        (format nil "Q05_GIT_PROBE_RESPONSE~C~C" (code-char 13) (code-char 10))
                                        :timeout 2 :process-id pid)
                   (expect (sb-posix:kill git-pid 0) :to-equal 0)
                   (nshell.infrastructure.acl:pty-write fd "exit")
                   (%e2e-pty-read-until fd "exit" :timeout 2 :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 10)))
                   (expect (list pid :exited 0) :to-equal
                           (%wait-pty-child-exit pty :attempts 200 :delay 0.05))))
            (%terminate-pty-process pty)
            (when git-pid
              (loop repeat 2100 while (ignore-errors (sb-posix:kill git-pid 0) t) do (sleep 0.01)))
            (uiop:chdir saved)))))))

(defun %e2e-interrupt-read (fd pid needle &key (timeout 5.0) (initial-output ""))
  (%e2e-pty-read-until fd needle :timeout timeout :process-id pid :strip-sgr t
                                 :initial-output initial-output))

(defun %e2e-interrupt-run (fd pid line)
  "Type LINE and wait until nshell reports that the command has started."
  (%e2e-pty-write-line fd line)
  (%e2e-interrupt-read fd pid (format nil "~c]133;C" #\Escape) :timeout 15.0))

(defun %e2e-interrupt-and-expect (fd pid line status &key held-for)
  "Run LINE, send Ctrl-C while it runs, and expect the prompt and STATUS.
HELD-FOR is the reason the safety check shows when it holds LINE until a second
Enter."
  (when held-for
    (%e2e-pty-write-line fd line)
    (%e2e-interrupt-read fd pid held-for :timeout 15.0))
  (%e2e-interrupt-run fd pid (if held-for "" line))
  (sleep 0.5)
  (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
  (%e2e-interrupt-read fd pid "interrupt-ready>")
  (%e2e-pty-write-line fd "echo status=$status")
  (%e2e-interrupt-read fd pid (format nil "status=~d" status)))

(defvar *e2e-interrupt-pty* nil
  "The PTY of the running interrupt session.")

(defun %e2e-kill-leftover (pid)
  "Kill the nshell PID if it still runs, as one that lost its terminal and
ignores SIGTERM would after a failed test."
  (when (and pid
             (ignore-errors
               (not (member (nth-value 1 (nshell.infrastructure.acl:wait-job
                                          pid :nohang t))
                            '(:exited :signaled)))))
    (ignore-errors (sb-posix:kill pid sb-unix:sigkill))))

(defun %call-with-interrupt-session (function &optional environment)
  "Call FUNCTION with the master fd and PID of a real nshell under a PTY.
ENVIRONMENT entries are added to the child's environment."
  (let ((program (%absolute-sbcl-executable))
        (pty nil))
    (unless program
      (skip "requires an absolute SBCL runtime path"))
    (unwind-protect
         (progn
           (setf pty (%e2e-pty-spawn
                      program (%nshell-main-pty-arguments)
                      :environment
                      (append environment
                              (cons "NSHELL_PROMPT=interrupt-ready>"
                                    (remove-if
                                     (lambda (entry)
                                       (or (eql 0 (search "EDITOR=" entry))
                                           (eql 0 (search "VISUAL=" entry))))
                                     (%e2e-child-environment))))
                      :rows 24 :cols 200))
           (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                 (pid (nshell.infrastructure.acl:pty-process-pid pty)))
             (%e2e-pty-await-ready fd pid)
             (let ((*e2e-interrupt-pty* pty))
               (funcall function fd pid))))
      (when pty
        (%e2e-kill-leftover (nshell.infrastructure.acl:pty-process-pid pty)))
      (%terminate-pty-process pty))))

(defmacro define-interrupt-pty-test (name (fd pid) &body body)
  `(it ,name
     #-(or darwin linux)
     (skip "PTY tests are only supported on Darwin and Linux")
     #+(or darwin linux)
     (skip-when-pty-unavailable "launches real nshell under a PTY"
       (%call-with-interrupt-session
        (lambda (,fd ,pid)
          ,@body
          (expect t :to-be t))))))

(defun %e2e-interrupt-script (directory name &rest lines)
  "Write an executable /bin/sh script of LINES and return its file name."
  (let ((path (merge-pathnames name directory)))
    (with-open-file (out path :direction :output :if-exists :supersede)
      (format out "#!/bin/sh~%~{~a~%~}" lines))
    (sb-posix:chmod (namestring path) #o700)
    (namestring path)))

(defun %e2e-interrupt-send (fd)
  (sleep 0.5)
  (nshell.infrastructure.acl:pty-write fd (string (code-char 3))))

(defun %e2e-interrupt-file (directory name)
  (namestring (merge-pathnames name directory)))

(defun %e2e-interrupt-mark-form (file)
  "Return the text of a form that creates FILE without an external command."
  (format nil "(with-open-file (out ~s :direction :output) (write-line \"done\" out))"
          file))

(defparameter *e2e-interrupt-busy-form*
  "(let ((end (+ (get-universal-time) 3))) (loop until (>= (get-universal-time) end)))"
  "A form that computes for two to three seconds.")

(defun %e2e-interrupt-await-file (fd file)
  (expect (%e2e-interrupt-await fd (lambda () (probe-file file))) :to-be-truthy))

(describe "e2e-interrupt-tests"
  (define-interrupt-pty-test "Ctrl-C leaves a dotimes, with and without a body" (fd pid)
    (%e2e-interrupt-and-expect fd pid "(dotimes (i 1000000000000) nil)" 130)
    (%e2e-interrupt-and-expect fd pid "(dotimes (i 1000000000000))" 130)
    ;; The request does not stop the next command.
    (%e2e-pty-write-line fd "(dotimes (i 1000) nil)")
    (%e2e-pty-write-line fd "echo after=$status")
    (%e2e-interrupt-read fd pid "after=0"))

  (define-interrupt-pty-test "Ctrl-C leaves a command that asks for a huge amount" (fd pid)
    (dolist (line '("echo {1..999999999}"
                    "string repeat -n 999999999 x"
                    "echo $((9**999999999))"
                    "echo $((3**100000000 > 0))"))
      (%e2e-interrupt-and-expect fd pid line 130))
    (%e2e-interrupt-and-expect fd pid "echo $((1<<4)) {1..999999999}" 130
                               :held-for "cannot be classified safely"))

  (define-interrupt-pty-test "Ctrl-C leaves a command loop" (fd pid)
    (%e2e-interrupt-and-expect fd pid "(loop (true))" 130))

  (define-interrupt-pty-test "ignore-errors does not swallow Ctrl-C" (fd pid)
    (%e2e-interrupt-and-expect
     fd pid "(dotimes (i 1000000000000) (ignore-errors (error \"x\")))" 130))

  (define-interrupt-pty-test "a second Ctrl-C leaves a long cleanup form" (fd pid)
    ;; A command typed directly inside UNWIND-PROTECT is compiled as a Lisp
    ;; call, so the loop and the cleanup are user functions.
    (%e2e-pty-write-line fd "(defun spin () (dotimes (i 1000000000000)))")
    (%e2e-pty-write-line
     fd "(defun marks () (dotimes (i 3) (printf \"mark-%s;\" \"x\")))")
    (%e2e-pty-write-line fd "echo defined-$status")
    (%e2e-interrupt-read fd pid "defined-0" :timeout 15.0)
    (%e2e-interrupt-run fd pid "(unwind-protect (spin) (marks))")
    (sleep 0.5)
    (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
    (%e2e-interrupt-read fd pid "mark-x;mark-x;mark-x;")
    (%e2e-pty-write-line fd "echo status=$status")
    (%e2e-interrupt-read fd pid "status=130")
    (%e2e-interrupt-run fd pid "(unwind-protect (spin) (spin))")
    (sleep 0.5)
    (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
    (sleep 0.5)
    (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
    (%e2e-interrupt-read fd pid "interrupt-ready>")
    (%e2e-pty-write-line fd "echo again=$status")
    (%e2e-interrupt-read fd pid "again=130"))

  (define-interrupt-pty-test "variables changed before Ctrl-C stay" (fd pid)
    (%e2e-interrupt-run fd pid "(dotimes (i 1000000000000) (set x changed))")
    (sleep 0.5)
    (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
    (%e2e-interrupt-read fd pid "interrupt-ready>")
    (%e2e-pty-write-line fd "echo x=$x")
    (%e2e-interrupt-read fd pid "x=changed"))

  (define-interrupt-pty-test "Ctrl-C ends a loop of external commands" (fd pid)
    (%e2e-interrupt-and-expect fd pid "(dotimes (i 100) (sleep 1))" 130)
    (%e2e-interrupt-and-expect
     fd pid "(dotimes (i 100) (sleep 1 > /dev/null))" 130)
    (%e2e-interrupt-and-expect fd pid "(dotimes (i 100) (echo (sleep 1)))" 130))

  (define-interrupt-pty-test "Ctrl-C leaves a compiled loop" (fd pid)
    (%e2e-interrupt-and-expect fd pid "(loop)" 130))

  (define-interrupt-pty-test
      "Ctrl-C leaves a compiled loop and runs its cleanup form" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let ((mark (%e2e-interrupt-file directory "mark")))
        (%e2e-interrupt-and-expect
         fd pid (format nil "(unwind-protect (dotimes (i 1000000000000)) ~a)"
                        (%e2e-interrupt-mark-form mark))
         130)
        (expect (probe-file mark) :to-be-truthy))))

  (define-interrupt-pty-test "Ctrl-C leaves an endless recursion" (fd pid)
    (dolist (line '("(labels ((f () (f))) (f))"
                    "(unwind-protect (let ((f nil)) (setf f (lambda () (funcall f))) (funcall f)))"
                    "(unwind-protect (progn (defun again () (again)) (again)))"
                    "(progn (defun slow (&optional (x (loop))) x) (slow))"))
      (%e2e-interrupt-and-expect fd pid line 130)))

  (define-interrupt-pty-test
      "one Ctrl-C lets a cleanup form finish and then leaves" (fd pid)
    (loop for (name . template)
            in '(("normal" . "(unwind-protect 1 ~a ~a ~a)")
                 ("exit" . "(progn (block b (unwind-protect (return-from b 1) ~a ~a ~a)) ~a)"))
          do (host-kit:with-temporary-directory (directory)
               (let ((marks (loop for mark in '("first" "last" "after")
                                  collect (%e2e-interrupt-file
                                           directory (format nil "~a-~a" name mark)))))
                 (destructuring-bind (first last after) marks
                   (%e2e-interrupt-run
                    fd pid (format nil template
                                   (%e2e-interrupt-mark-form first)
                                   *e2e-interrupt-busy-form*
                                   (%e2e-interrupt-mark-form last)
                                   (%e2e-interrupt-mark-form after)))
                   (%e2e-interrupt-await-file fd first)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (%e2e-interrupt-read fd pid "interrupt-ready>" :timeout 15.0)
                   (%e2e-pty-write-line fd (format nil "echo ~a=$status" name))
                   (%e2e-interrupt-read fd pid (format nil "~a=130" name))
                   (expect (probe-file last) :to-be-truthy)
                   (expect (probe-file after) :to-be-null))))))

  (define-interrupt-pty-test
      "a second Ctrl-C leaves a compiled cleanup form that never ends" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (loop for (name body) in '(("interrupted" "(loop)") ("normal" "1"))
            for mark = (%e2e-interrupt-file directory name)
            do (%e2e-interrupt-run
                fd pid (format nil "(unwind-protect ~a ~a (loop))"
                               body (%e2e-interrupt-mark-form mark)))
               (when (string= name "interrupted")
                 (%e2e-interrupt-send fd))
               (%e2e-interrupt-await-file fd mark)
               (when (string= name "normal")
                 (%e2e-interrupt-send fd))
               (%e2e-interrupt-send fd)
               (%e2e-interrupt-read fd pid "interrupt-ready>")
               (%e2e-pty-write-line fd (format nil "echo ~a=$status" name))
               (%e2e-interrupt-read fd pid (format nil "~a=130" name)))))

  ;; A command typed directly inside UNWIND-PROTECT is compiled as a Lisp call,
  ;; so the commands of these cleanup forms are in functions.
  (define-interrupt-pty-test
      "a Ctrl-C a cleanup form holds back spares the commands it starts later" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let ((mark (%e2e-interrupt-file directory "mark"))
            (late (%e2e-interrupt-file directory "late")))
        (%e2e-pty-write-line
         fd (format nil "(defun late () (~a))"
                    (%e2e-interrupt-script
                     directory "late.sh" "sleep 1" (format nil "echo x >> '~a'" late))))
        (%e2e-pty-write-line fd "echo defined-$status")
        (%e2e-interrupt-read fd pid "defined-0" :timeout 15.0)
        (sleep 1)
        (%e2e-interrupt-run
         fd pid (format nil "(unwind-protect 1 ~a ~a (late))"
                        (%e2e-interrupt-mark-form mark) *e2e-interrupt-busy-form*))
        (%e2e-interrupt-await-file fd mark)
        (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
        (%e2e-interrupt-read fd pid "interrupt-ready>" :timeout 15.0)
        (%e2e-pty-write-line fd "echo status=$status")
        (%e2e-interrupt-read fd pid "status=130")
        (expect (probe-file late) :to-be-truthy))))

  (define-interrupt-pty-test
      "a second Ctrl-C leaves a cleanup form that runs commands" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let* ((count (%e2e-interrupt-file directory "count"))
             (nap (%e2e-interrupt-script
                   directory "nap.sh" (format nil "echo x >> '~a'" count) "exec sleep 30")))
        (flet ((await-naps (naps)
                 (expect (%e2e-interrupt-await
                          fd (lambda ()
                               (and (probe-file count)
                                    (<= naps (length (uiop:read-file-lines count))))))
                         :to-be-truthy)))
          (%e2e-pty-write-line
           fd (format nil "(defun naps () (dotimes (i 100) (~a)))" nap))
          (%e2e-pty-write-line fd "echo defined-$status")
          (%e2e-interrupt-read fd pid "defined-0" :timeout 15.0)
          (sleep 1)
          (%e2e-interrupt-run fd pid "(unwind-protect 1 (naps))")
          (await-naps 1)
          (%e2e-interrupt-send fd)
          (await-naps 2)
          (%e2e-interrupt-send fd)
          (let ((output (%e2e-interrupt-read fd pid "interrupt-ready>")))
            (expect (search "Ignore and continue" output) :to-be-null))
          (%e2e-pty-write-line fd "echo status=$status")
          (%e2e-interrupt-read fd pid "status=130")
          (expect 2 :to-equal (length (uiop:read-file-lines count)))))))

  (it "Ctrl-C leaves what follows the start of an agent session"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((script (%e2e-interrupt-file directory "assistant")))
          (with-open-file (out script :direction :output)
            (%assistant-test-write-bootstrap-fixture out)
            (write-line "  printf '%s\\n' '{\"type\":\"result\",\"subtype\":\"success\",\"structured_output\":{\"command\":\"(^echo stubbed)\"}}'" out)
            (write-line "done" out))
          (sb-posix:chmod script #o700)
          ;; The proposal is shown only once the keys are read again.
          (dolist (line '("(progn (agent \"one step\") (loop))"
                          "(progn (agent \"one step\") (dotimes (i 1000000000000) nil))"
                          "agent \"one step\"; sleep 30"))
            (%call-with-interrupt-session
             (lambda (fd pid)
               (%e2e-interrupt-run fd pid line)
               (sleep 2)
               (%e2e-interrupt-send fd)
               (%e2e-interrupt-read fd pid "(^echo stubbed)" :timeout 15.0)
               (%e2e-interrupt-send fd)
               (%e2e-interrupt-read fd pid "interrupt-ready>")
               (expect t :to-be t))
             (list (format nil "NSHELL_AI_COMMAND=~a" script))))))))

  (define-interrupt-pty-test
      "an ending session does not print what a redirection captured" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let ((up (%e2e-interrupt-file directory "up")))
        (%e2e-interrupt-run
         fd pid (format nil "~a <(true) > '~a'"
                        (%e2e-interrupt-script
                         directory "partial.sh" "printf 'PARTIAL_%s\\n' OUTPUT"
                         (format nil "echo up > '~a'" up) "exec sleep 30")
                        (%e2e-interrupt-file directory "out")))
        (%e2e-interrupt-await-file fd up)
        (sleep 0.5)
        (sb-posix:kill pid sb-unix:sigterm)
        (let ((output ""))
          (expect '(:exited 143) :to-equal
                  (multiple-value-list
                   (loop repeat 700
                         do (multiple-value-bind (child state status)
                                (nshell.infrastructure.acl:wait-job pid :nohang t)
                              (declare (ignore child))
                              (let ((chunk (%e2e-pty-read-available
                                            fd :timeout-usec 10000)))
                                (when chunk
                                  (setf output (concatenate 'string output chunk))))
                              (when (member state '(:exited :signaled))
                                (return (values state status)))))))
          (loop for chunk = (%e2e-pty-read-available fd :timeout-usec 0)
                while chunk
                do (setf output (concatenate 'string output chunk)))
          (expect (search "PARTIAL_OUTPUT" output) :to-be-null)))))

  (define-interrupt-pty-test "a child that ignores Ctrl-C keeps running" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let ((script (%e2e-interrupt-script
                     directory "deaf" "trap '' INT" "printf 'DEAF_%s\\n' UP"
                     "sleep 2" "printf 'DEAF_%s\\n' DONE")))
        (%e2e-interrupt-run
         fd pid (format nil "~a; printf 'THEN_%s\\n' RAN" script))
        (%e2e-interrupt-read fd pid "DEAF_UP")
        (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
        (%e2e-interrupt-read fd pid "DEAF_DONE")
        (%e2e-interrupt-read fd pid "THEN_RAN"))))

  (define-interrupt-pty-test "SIGINT in an earlier stage is not a Ctrl-C" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let ((script (%e2e-interrupt-script directory "die" "kill -INT $$")))
        (%e2e-pty-write-line
         fd (format nil "~a | cat; printf 'NEXT_%s\\n' RAN" script))
        (%e2e-interrupt-read fd pid "NEXT_RAN"))))

  (define-interrupt-pty-test "Ctrl-C leaves wait and keeps the job" (fd pid)
    (%e2e-pty-write-line fd "sleep 30 &")
    (%e2e-pty-write-line fd "echo bg-started-$status")
    (%e2e-interrupt-read fd pid "bg-started-0")
    (%e2e-interrupt-and-expect fd pid "wait" 130)
    (%e2e-pty-write-line fd "jobs")
    (%e2e-interrupt-read fd pid "sleep 30")
    (%e2e-pty-write-line fd "kill %1"))

  (define-interrupt-pty-test
      "Ctrl-C in a function does not open the failure choice" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let ((script (%e2e-interrupt-script directory "fail" "exit 3")))
        (%e2e-pty-write-line fd "(defun f () (sleep 30) (echo after))")
        (%e2e-pty-write-line fd "echo f-defined-$status")
        (%e2e-interrupt-read fd pid "f-defined-0" :timeout 15.0)
        (sleep 1)
        (%e2e-interrupt-run fd pid "(f)")
        (%e2e-interrupt-send fd)
        (let ((output (%e2e-interrupt-read fd pid "interrupt-ready>")))
          (expect nil :to-be (search "Ignore and continue" output)))
        (%e2e-pty-write-line fd "echo status=$status")
        (%e2e-interrupt-read fd pid "status=130")
        ;; A failure without a Ctrl-C still asks.
        (%e2e-pty-write-line fd (format nil "(defun g () (~a) (echo after))" script))
        (%e2e-pty-write-line fd "echo g-defined-$status")
        (%e2e-interrupt-read fd pid "g-defined-0" :timeout 15.0)
        (sleep 1)
        (%e2e-interrupt-run fd pid "(g)")
        (%e2e-interrupt-read fd pid "Ignore and continue")
        (%e2e-interrupt-send fd)
        (%e2e-interrupt-read fd pid "interrupt-ready>")
        (%e2e-pty-write-line fd "echo status=$status")
        (%e2e-interrupt-read fd pid "status=3"))))

  (define-interrupt-pty-test "Ctrl-C leaves a pipeline stage that keeps looping" (fd pid)
    (%e2e-pty-write-line fd "(defun spin () (dotimes (i 1000000000000)))")
    ;; The marks are formatted at run time, so the echo of the typed line
    ;; does not match them.
    (flet ((thread-count (label)
             (%e2e-pty-write-line
              fd (format nil "(printf \"n%s=%s;\" \"~a\" (length (sb-thread:list-all-threads)))"
                         label))
             (let* ((mark (format nil "n~a=" label))
                    (output (%e2e-interrupt-read fd pid mark :timeout 15.0)))
               (parse-integer output
                              :start (+ (search mark output :from-end t)
                                        (length mark))
                              :junk-allowed t))))
      (let ((threads (thread-count "before")))
        (sleep 1)
        (%e2e-interrupt-and-expect fd pid "spin | cat" 130)
        (expect threads :to-equal (thread-count "after")))))

  (define-interrupt-pty-test "Ctrl-C ends the children of a mixed pipeline" (fd pid)
    (%e2e-interrupt-and-expect fd pid "sleep 30 | string upper" 130)
    (%e2e-interrupt-and-expect fd pid "echo hi | sleep 30" 130)
    (%e2e-interrupt-and-expect
     fd pid "(dotimes (i 100) (builtin eval \"sleep 30 | string upper\"))" 130))

  (define-interrupt-pty-test
      "Ctrl-C while a later argument expands ends a process substitution" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let ((pid-file (namestring (merge-pathnames "pid" directory))))
        (unwind-protect
             (progn
               (%e2e-pty-write-line
                fd (format nil "(defun substituted () (builtin eval \"cat <(~a) $(sleep 30) $(true)\"))"
                           (%e2e-interrupt-script
                            directory "child.sh"
                            (format nil "echo $$ > '~a'" pid-file)
                            "exec sleep 1000")))
               (%e2e-pty-write-line fd "echo defined-$status")
               (%e2e-interrupt-read fd pid "defined-0" :timeout 15.0)
               (sleep 1)
               (%e2e-interrupt-run fd pid "(substituted)")
               (let ((child (%e2e-interrupt-await-pid fd pid-file)))
                 (expect child :to-be-truthy)
                 (%e2e-interrupt-send fd)
                 (%e2e-interrupt-read fd pid "interrupt-ready>")
                 (%e2e-pty-write-line fd "echo status=$status")
                 (%e2e-interrupt-read fd pid "status=130")
                 (expect (%e2e-interrupt-await
                          fd (lambda () (not (%e2e-process-alive-p child)))
                          :seconds 5)
                         :to-be-truthy)))
          (%e2e-kill-written-pid pid-file)))))

  ;; A child that reads the terminal without owning it is stopped, and acts on
  ;; a caught SIGINT only once it is continued.
  (define-interrupt-pty-test "Ctrl-C ends a mixed pipeline that reads the terminal" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let ((pid-file (namestring (merge-pathnames "pid" directory))))
        (loop for (name . lines) in '(("plain" "exec cat")
                                      ("trapping" "trap 'exit 3' INT" "cat"))
              for script = (apply #'%e2e-interrupt-script directory name
                                  (format nil "echo $$ > '~a'" pid-file)
                                  lines)
              do (%e2e-interrupt-and-expect
                  fd pid (format nil "~a | string upper" script) 130)
                 (let ((child (with-open-file (in pid-file)
                                (parse-integer (read-line in)))))
                   (expect nil :to-be
                           (handler-case (zerop (sb-posix:kill child 0))
                             (sb-posix:syscall-error () nil))))))))

  (it "an editor that dies of SIGINT leaves the typed line"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((editor (%e2e-interrupt-script directory "editor" "kill -INT $$")))
          (%call-with-interrupt-session
           (lambda (fd pid)
             (nshell.infrastructure.acl:pty-write fd "printf 'KEPT_%s\\n' LINE")
             (sleep 0.5)
             (nshell.infrastructure.acl:pty-write fd (format nil "~ce" #\Escape))
             (%e2e-interrupt-read fd pid "editor exited" :timeout 15.0)
             (sleep 0.5)
             (nshell.infrastructure.acl:pty-write fd (string #\Return))
             (%e2e-interrupt-read fd pid "KEPT_LINE"))
           (list (format nil "VISUAL=~a" editor)
                 (format nil "EDITOR=~a" editor))))
        (expect t :to-be t))))

  ;; A lost terminal sends SIGCONT with SIGHUP, and SBCL cannot defer it, so
  ;; a Lisp handler for it would run in the middle of an allocation.
  (define-interrupt-pty-test "SIGCONT during a computation does no harm" (fd pid)
    (%e2e-interrupt-run fd pid "(dotimes (i 1000000000000) (list i i i i))")
    (sleep 0.5)
    (dotimes (i 20000)
      (sb-posix:kill pid sb-unix:sigcont)
      (when (zerop (mod i 100))
        (sleep 0.001)))
    (%e2e-interrupt-send fd)
    (%e2e-interrupt-read fd pid "interrupt-ready>")
    (%e2e-pty-write-line fd "echo status=$status")
    (%e2e-interrupt-read fd pid "status=130"))

  (define-interrupt-pty-test "closing the terminal ends a computation no check reaches" (fd pid)
    (%e2e-interrupt-hangup-and-expect-exit fd pid "(loop)"))

  (define-interrupt-pty-test "closing the terminal ends a cleanup form that never returns" (fd pid)
    (%e2e-interrupt-hangup-and-expect-exit
     fd pid "(unwind-protect (dotimes (i 1000000000000)) (loop))"))

  ;; A form typed directly inside UNWIND-PROTECT is compiled and has no checks.
  (define-interrupt-pty-test "closing the terminal ends a compiled special form" (fd pid)
    (%e2e-interrupt-hangup-and-expect-exit
     fd pid "(unwind-protect (dotimes (i 1000000000000)) (echo cleaned))"))

  (it "SIGTERM ends a computation and gives the terminal back"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (dolist (line '("(loop)" "(dotimes (i 1000000000000) (echo flood))"))
        (%e2e-interrupt-terminate-under-sh line (search "flood" line)))))

  (it "closing the terminal ends nshell with an assistant that will not stop"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((script (namestring (merge-pathnames "assistant" directory)))
              (pid-file (namestring (merge-pathnames "assistant.pid" directory))))
          (with-open-file (out script :direction :output)
            (%assistant-test-write-bootstrap-fixture out)
            (write-line "  printf '%s\\n' '{\"type\":\"result\",\"subtype\":\"success\",\"structured_output\":{\"command\":\"(^echo stubbed)\"}}'" out)
            (write-line "  trap '' TERM HUP INT" out)
            (format out "  echo $$ > '~a'~%" pid-file)
            (write-line "  while :; do sleep 1; done" out)
            (write-line "done" out))
          (sb-posix:chmod script #o700)
          (unwind-protect
               (%call-with-interrupt-session
                (lambda (fd pid)
                  (%e2e-pty-write-line fd "agent \"one step\"")
                  (%e2e-interrupt-read fd pid "(^echo stubbed)" :timeout 30.0)
                  (%e2e-interrupt-send fd)
                  (%e2e-interrupt-read fd pid "interrupt-ready>")
                  (sleep 1)
                  (expect 0 :to-equal
                          (sb-posix:kill (%e2e-interrupt-read-pid pid-file) 0))
                  (%e2e-interrupt-hangup-and-expect-exit
                   fd pid "(dotimes (i 1000000000000))"))
                (list (format nil "NSHELL_AI_COMMAND=~a" script)))
            (when (probe-file pid-file)
              (ignore-errors
                (sb-posix:kill (- (sb-posix:getpgid (%e2e-interrupt-read-pid pid-file)))
                               sb-unix:sigkill))))))))

  (define-interrupt-pty-test "a lost terminal leaves a computation through its cleanup forms" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (flet ((file (name) (namestring (merge-pathnames name directory))))
        (let ((mark (file "mark")))
          (%e2e-pty-write-line
           fd (format nil "(defun leave () (dotimes (i 1000000000000) nil))"))
          (%e2e-pty-write-line
           fd (format nil "(defun mark () (~a))"
                      (%e2e-interrupt-script
                       directory "mark.sh" (format nil "echo done >> '~a'" mark))))
          (%e2e-pty-write-line fd "echo defined-$status")
          (%e2e-interrupt-read fd pid "defined-0" :timeout 15.0)
          (sleep 1)
          (%e2e-interrupt-hangup-and-expect-exit fd pid "(unwind-protect (leave) (mark))")
          (expect (probe-file mark) :to-be-truthy)))))

  (it "a lost terminal leaves a wait on a child that ignores it"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (dolist (form '("(deaf)" "(piped)" "(substituted)" "(prefixed)"))
        (%e2e-interrupt-end-and-expect-cleanup :hangup form))))

  (it "SIGTERM leaves a wait on a child that ignores it"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (dolist (form '("(deaf)" "(piped)" "(substituted)" "(prefixed)"))
        (%e2e-interrupt-end-and-expect-cleanup :sigterm form))))

  (it "a lost terminal runs the cleanup forms of a wait and of a loop"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (dolist (form '("(waiter)" "(spin)" "(forever)"))
        (%e2e-interrupt-end-and-expect-cleanup :hangup form))
      (%e2e-interrupt-end-and-expect-cleanup :hangup "(spin)" :lisp-mark t)))

  (it "SIGTERM runs the cleanup forms of a wait and of a loop"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (dolist (form '("(waiter)" "(spin)" "(forever)"))
        (%e2e-interrupt-end-and-expect-cleanup :sigterm form))
      (%e2e-interrupt-end-and-expect-cleanup :sigterm "(spin)" :lisp-mark t)))

  (define-interrupt-pty-test "closing the terminal while a line is redrawn exits 129" (fd pid)
    (nshell.infrastructure.acl:pty-write
     fd (format nil "echo ~a" (make-string 2000 :initial-element #\x)))
    (sleep 0.3)
    (close (nshell.infrastructure.acl:pty-process-stream *e2e-interrupt-pty*))
    (expect (list pid :exited 129)
            :to-equal
            (loop repeat 700
                  for status = (multiple-value-list
                                (nshell.infrastructure.acl:wait-job pid :nohang t))
                  when (member (second status) '(:exited :signaled))
                    return status
                  do (sleep 0.01))))

  (define-interrupt-pty-test "a lost terminal runs no command after the one it ends" (fd pid)
    (host-kit:with-temporary-directory (directory)
      (let* ((mark (namestring (merge-pathnames "mark" directory)))
             (next (%e2e-interrupt-script
                    directory "next.sh" (format nil "echo ran >> '~a'" mark))))
        (%e2e-pty-write-line
         fd (format nil "(defun f () (dotimes (i 3) (ignore-errors (sleep 30)) (~a)))" next))
        (%e2e-pty-write-line fd "echo defined-$status")
        (%e2e-interrupt-read fd pid "defined-0" :timeout 15.0)
        (sleep 1)
        (%e2e-interrupt-hangup-and-expect-exit fd pid "(f)")
        (sleep 0.5)
        (expect nil :to-be (probe-file mark)))))
  (define-interrupt-pty-test "printf rejects huge real precision before heap exhaustion" (fd pid)
    (let* ((started (%e2e-interrupt-run fd pid "printf '%.999999999f' 1"))
           (marker (format nil "~c]133;C" #\Escape))
           (after-marker (subseq started (+ (search marker started :from-end t)
                                             (length marker))))
           (output (%e2e-interrupt-read
                    fd pid "printf: width and precision add more than 10000000 characters"
                    :timeout 1.0 :initial-output after-marker)))
      (%e2e-interrupt-read fd pid "interrupt-ready>" :initial-output output))
    (%e2e-pty-write-line fd "echo status=$status")
    (%e2e-interrupt-read fd pid "status=1")))

(defun %e2e-interrupt-end-and-expect-cleanup (ending form &key lisp-mark)
  "Run FORM under UNWIND-PROTECT, end nshell by ENDING, and expect it to exit
within 5 seconds with the cleanup form run. FORM may call DEAF, a child that
ignores SIGHUP and SIGTERM, or PIPED, SUBSTITUTED or PREFIXED, which run it at
the head of a mixed pipeline, in a command substitution and behind an
assignment. LISP-MARK writes the mark without an external command."
  (host-kit:with-temporary-directory (directory)
    (let* ((mark (namestring (merge-pathnames "mark" directory)))
           (pid-file (namestring (merge-pathnames "pid" directory)))
           (child (%e2e-interrupt-script
                   directory "child.sh" "trap '' HUP TERM"
                   (format nil "echo $$ > '~a'" pid-file) "exec sleep 30"))
           (marker (%e2e-interrupt-script
                    directory "mark.sh" (format nil "echo done >> '~a'" mark))))
      (unwind-protect
           (%call-with-interrupt-session
            (lambda (fd pid)
              (dolist (definition
                       (list (format nil "(defun deaf () (~a))" child)
                             (format nil "(defun piped () (builtin eval \"~a | string upper\"))" child)
                             (format nil "(defun substituted () (builtin eval \"echo $(~a)\"))" child)
                             (format nil "(defun prefixed () (builtin eval \"FOO=1 ~a\"))" child)
                             "(defun waiter () (wait))"
                             "(defun spin () (dotimes (i 1000000000000) nil))"
                             "(defun forever () (loop (true)))"
                             (format nil "(defun mark () (~a))" marker)))
                (%e2e-pty-write-line fd definition))
              (%e2e-pty-write-line fd "echo defined-$status")
              (%e2e-interrupt-read fd pid "defined-0" :timeout 15.0)
              (sleep 1)
              (when (string= form "(waiter)")
                (%e2e-pty-write-line fd (format nil "~a &" child))
                ;; Its own 133;C must not answer for the next line.
                (%e2e-pty-write-line fd "echo started-$status")
                (%e2e-interrupt-read fd pid "started-0" :timeout 15.0)
                (sleep 1))
              (%e2e-interrupt-run
               fd pid
               (format nil "(unwind-protect ~a ~a)" form
                       (if lisp-mark
                           (format nil "(with-open-file (out ~s :direction :output) (write-line \"done\" out))"
                                   mark)
                           "(mark)")))
              (sleep 1)
              (let ((start (get-internal-real-time))
                    (expected (if (eq ending :hangup) 129 143)))
                (if (eq ending :hangup)
                    (close (nshell.infrastructure.acl:pty-process-stream
                            *e2e-interrupt-pty*))
                    (sb-posix:kill pid sb-unix:sigterm))
                (expect (list pid :exited expected)
                        :to-equal
                        (loop repeat 700
                              for status = (multiple-value-list
                                            (nshell.infrastructure.acl:wait-job
                                             pid :nohang t))
                              when (member (second status) '(:exited :signaled))
                                return status
                              do (unless (eq ending :hangup)
                                   (%e2e-pty-read-available fd :timeout-usec 0))
                                 (sleep 0.01)))
                ;; The cleanup form ran before the watchdog's deadline.
                (expect (< (- (get-internal-real-time) start)
                           (* 3.5 internal-time-units-per-second))
                        :to-be-truthy)
                (expect (probe-file mark) :to-be-truthy)
                ;; The child was running, so the ending reached a child wait.
                (when (member form '("(deaf)" "(piped)" "(substituted)" "(prefixed)" "(waiter)")
                              :test #'string=)
                  (expect (probe-file pid-file) :to-be-truthy)))))
        (when (probe-file pid-file)
          (ignore-errors
            (sb-posix:kill (%e2e-interrupt-read-pid pid-file) sb-unix:sigkill)))))))

(defun %e2e-interrupt-read-pid (file)
  (parse-integer (uiop:read-file-string file) :junk-allowed t))

(defun %e2e-interrupt-hangup-and-expect-exit (fd pid line)
  "Run LINE, close the terminal, and expect nshell to exit 129 within 5 seconds."
  (%e2e-interrupt-run fd pid line)
  (sleep 0.5)
  (let ((start (get-internal-real-time)))
    (close (nshell.infrastructure.acl:pty-process-stream *e2e-interrupt-pty*))
    (let ((status (loop repeat 700
                        for status = (multiple-value-list
                                      (nshell.infrastructure.acl:wait-job pid :nohang t))
                        when (member (second status) '(:exited :signaled))
                          return status
                        do (sleep 0.01))))
      (expect (list pid :exited 129) :to-equal status)
      (expect (< (- (get-internal-real-time) start)
                 (* 5 internal-time-units-per-second))
              :to-be-truthy))))

(defun %e2e-interrupt-terminal-modes (file)
  "Return the fields of the stty -g output in FILE, without the PENDIN bit of
the local modes, which Darwin sets on the return to canonical mode."
  (let ((fields (uiop:split-string
                 (string-trim '(#\Newline #\Space) (uiop:read-file-string file))
                 :separator ":")))
    #+darwin
    (setf (fourth fields)
          (format nil "~x" (logandc2 (parse-integer (fourth fields) :radix 16)
                                     #x20000000)))
    fields))

(defun %e2e-interrupt-terminate-under-sh (line clog-output-p)
  "Run LINE in an nshell started by sh, send nshell SIGTERM, and expect status
143 within 5 seconds with the terminal as sh left it. CLOG-OUTPUT-P stops
reading the terminal first, so that nshell's output fills it."
  (host-kit:with-temporary-directory (directory)
    (flet ((file (name) (namestring (merge-pathnames name directory)))
           ;; The terminal is read while waiting, or its output fills up and
           ;; stops nshell.
           (await (path fd)
             (loop repeat 500
                   when (and (probe-file path)
                             (plusp (length (uiop:read-file-string path))))
                     return t
                   do (%e2e-pty-read-available fd :timeout-usec 10000))))
      (let ((pty (%e2e-pty-spawn
                  "/bin/sh"
                  (list* "-c"
                         (format nil "stty -g > '~a'; ps -o tpgid= -p $$ > '~a'
\"$0\" \"$@\"
echo $? > '~a'
stty -g > '~a'; ps -o tpgid= -p $$ > '~a'
read _"
                                 (file "before") (file "fg-before") (file "code")
                                 (file "after") (file "fg-after"))
                         (%absolute-sbcl-executable)
                         (%nshell-main-pty-arguments))
                  :environment (cons "NSHELL_PROMPT=interrupt-ready>"
                                     (%e2e-child-environment))
                  :rows 24 :cols 200)))
        (unwind-protect
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                   (pid (nshell.infrastructure.acl:pty-process-pid pty)))
               (%e2e-pty-await-ready fd pid)
               (%e2e-pty-write-line
                fd (%e2e-interrupt-script
                    directory "pid.sh" (format nil "echo $PPID > '~a'" (file "pid"))))
               (expect t :to-be (await (file "pid") fd))
               (sleep 1)
               (%e2e-interrupt-run fd pid line)
               (sleep (if clog-output-p 1.5 0.5))
               (let ((nshell (parse-integer (uiop:read-file-string (file "pid"))
                                            :junk-allowed t))
                     (start (get-internal-real-time)))
                 (sb-posix:kill nshell sb-unix:sigterm)
                 ;; Draining lets sh's own stty finish; a clogged run reads
                 ;; nothing until the exit status is in.
                 (loop repeat 700
                       until (probe-file (file "code"))
                       do (unless clog-output-p (%e2e-pty-read-available fd))
                          (sleep 0.01))
                 (expect (< (- (get-internal-real-time) start)
                            (* 5 internal-time-units-per-second))
                         :to-be-truthy))
               (expect t :to-be (await (file "fg-after") fd))
               (expect "143" :to-equal
                       (string-trim '(#\Newline) (uiop:read-file-string (file "code"))))
               (expect (%e2e-interrupt-terminal-modes (file "before")) :to-equal
                       (%e2e-interrupt-terminal-modes (file "after")))
               (expect (uiop:read-file-string (file "fg-before")) :to-equal
                       (uiop:read-file-string (file "fg-after"))))
          (%e2e-kill-written-pid (file "pid"))
          (%terminate-pty-process pty))))))

(defun %e2e-kill-written-pid (file)
  "Kill the process whose PID FILE holds, if it is alive."
  (when (probe-file file)
    (let ((pid (parse-integer (uiop:read-file-string file) :junk-allowed t)))
      (when pid
        (ignore-errors (sb-posix:kill pid sb-unix:sigkill))))))

(defun %e2e-interrupt-await (fd predicate &key (seconds 10))
  "Drain the terminal until PREDICATE returns true or SECONDS pass, and return
what it last returned. FD is NIL once the terminal is closed."
  (loop repeat (* seconds 100)
        for value = (funcall predicate)
        when value return value
        do (if fd
               (%e2e-pty-read-available fd :timeout-usec 10000)
               (sleep 0.01))
        finally (return nil)))

(defun %e2e-interrupt-await-pid (fd file)
  "Return the PID written to FILE."
  (%e2e-interrupt-await
   fd (lambda ()
        (and (probe-file file)
             ;; The newline shows the whole PID is there.
             (let ((text (uiop:read-file-string file)))
               (and (find #\Newline text)
                    (parse-integer text :junk-allowed t)))))))

(defun %e2e-process-alive-p (pid)
  (handler-case (progn (sb-posix:kill pid 0) t)
    (sb-posix:syscall-error () nil)))

(defun %e2e-interrupt-exit-status (pid fd)
  "Return the state and status of the nshell PID once it ends within 5 seconds."
  (%e2e-interrupt-await
   fd (lambda ()
        (multiple-value-bind (child state detail)
            (nshell.infrastructure.acl:wait-job pid :nohang t)
          (declare (ignore child))
          (and (member state '(:exited :signaled))
               (list state detail))))
   :seconds 5))

(defun %call-with-e2e-pid-files (names function)
  "Call FUNCTION with a temporary directory and one file name per NAMES, and
kill every process whose PID was written to one of them."
  (host-kit:with-temporary-directory (directory)
    (let ((files (mapcar (lambda (name)
                           (namestring (merge-pathnames name directory)))
                         names)))
      (unwind-protect (apply function directory files)
        (dolist (file files)
          (when (probe-file file)
            (let ((pid (parse-integer (uiop:read-file-string file)
                                      :junk-allowed t)))
              (when pid
                (ignore-errors (sb-posix:kill pid sb-unix:sigkill))))))))))

(defun %e2e-sleeper-script (directory name pid-file &rest before)
  "A script that runs BEFORE, writes its PID to PID-FILE and sleeps."
  (apply #'%e2e-interrupt-script directory name
         (append before
                 (list (format nil "echo $$ > '~a'" pid-file)
                       "exec sleep 30"))))

(defun %e2e-interrupt-close-terminal ()
  (close (nshell.infrastructure.acl:pty-process-stream *e2e-interrupt-pty*)))

(defun %e2e-interrupt-hangup-with-jobs (form deaf-p)
  "With a background job and a stopped job, run FORM, a format control that
takes a script, close the terminal and expect nshell to exit 129. The
foreground child ignores SIGHUP when DEAF-P, and then outlives nshell."
  (%call-with-e2e-pid-files
   '("background" "stopped" "foreground")
   (lambda (directory background stopped foreground)
     (%call-with-interrupt-session
      (lambda (fd pid)
        (%e2e-pty-write-line
         fd (format nil "~a &"
                    (%e2e-sleeper-script directory "bg.sh" background)))
        (expect (%e2e-interrupt-await-pid fd background) :to-be-truthy)
        (%e2e-pty-write-line
         fd (%e2e-interrupt-script
             directory "stop.sh" (format nil "echo $$ > '~a'" stopped)
             "kill -STOP $$" "exec sleep 30"))
        (expect (%e2e-interrupt-await-pid fd stopped) :to-be-truthy)
        (sleep 2)
        (%e2e-pty-write-line
         fd (format nil form
                    (if deaf-p
                        (%e2e-sleeper-script directory "fg.sh" foreground
                                             "trap '' HUP")
                        (%e2e-sleeper-script directory "fg.sh" foreground))))
        (let ((child (%e2e-interrupt-await-pid fd foreground))
              (others (list (%e2e-interrupt-await-pid fd background)
                            (%e2e-interrupt-await-pid fd stopped))))
          (expect child :to-be-truthy)
          (sleep 0.5)
          (%e2e-interrupt-close-terminal)
          (expect '(:exited 129) :to-equal (%e2e-interrupt-exit-status pid nil))
          (dolist (other (if deaf-p others (cons child others)))
            (expect (%e2e-interrupt-await
                     nil (lambda () (not (%e2e-process-alive-p other)))
                     :seconds 5)
                    :to-be-truthy))
          (when deaf-p
            (sleep 0.5)
            (expect (%e2e-process-alive-p child) :to-be-truthy))))))))

(defun %e2e-interrupt-terminate-with-job ()
  "Send SIGTERM during a computation and expect nshell to exit 143 and leave a
background job running."
  (%call-with-e2e-pid-files
   '("background")
   (lambda (directory background)
     (%call-with-interrupt-session
      (lambda (fd pid)
        (%e2e-pty-write-line
         fd (format nil "~a &"
                    (%e2e-sleeper-script directory "bg.sh" background)))
        (let ((job (%e2e-interrupt-await-pid fd background)))
          (expect job :to-be-truthy)
          (sleep 1)
          (%e2e-interrupt-run fd pid "(dotimes (i 1000000000000) nil)")
          (sleep 0.5)
          (sb-posix:kill pid sb-unix:sigterm)
          (expect '(:exited 143) :to-equal (%e2e-interrupt-exit-status pid fd))
          (expect (%e2e-process-alive-p job) :to-be-truthy)))))))

(defun %e2e-interrupt-hangup-signal-counts ()
  "Close the terminal with a disowned, a background and a foreground child that
record each SIGHUP, and expect nshell to send none, one and one."
  (%call-with-e2e-pid-files
   '("disowned" "background" "foreground")
   (lambda (directory &rest pid-files)
     (let ((scripts
             (loop for pid-file in pid-files
                   for name in '("d.sh" "b.sh" "f.sh")
                   collect (%e2e-interrupt-script
                            directory name
                            (format nil "trap 'echo hup >> \"~a.hup\"' HUP" pid-file)
                            (format nil "echo $$ > '~a'" pid-file)
                            "i=0; while [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done"))))
       (%call-with-interrupt-session
        (lambda (fd pid)
          (loop for line in (list (format nil "~a &" (first scripts))
                                  "disown"
                                  (format nil "~a &" (second scripts))
                                  (third scripts))
                do (%e2e-pty-write-line fd line)
                   (sleep 1.5))
          (dolist (pid-file pid-files)
            (expect (%e2e-interrupt-await-pid fd pid-file) :to-be-truthy))
          (%e2e-interrupt-close-terminal)
          (expect '(:exited 129) :to-equal (%e2e-interrupt-exit-status pid nil))
          (sleep 1)
          (destructuring-bind (disowned background foreground)
              (loop for pid-file in pid-files
                    for record = (probe-file (format nil "~a.hup" pid-file))
                    collect (if record
                                (length (uiop:read-file-lines record))
                                0))
            (expect '(0 1) :to-equal (list disowned background))
            ;; Linux sends its own SIGHUP to the foreground group when the
            ;; session leader exits, so that child may count two.
            (expect (member foreground #+linux '(1 2) #-linux '(1))
                    :to-be-truthy))))))))

(defun %e2e-interrupt-hangup-under-sh (prefix definitions line)
  "Start nshell from an sh that runs PREFIX first and stays its parent, type
DEFINITIONS and LINE, close the terminal and expect nshell to end within 5
seconds. DEFINITIONS is a function of the directory and the file names."
  (%call-with-e2e-pid-files
   '("shell" "child" "mark")
   (lambda (directory shell child mark)
     (let ((pty (%e2e-pty-spawn
                 "/bin/sh"
                 (list* "-c" (format nil "~a\"$0\" \"$@\"; :" prefix)
                        (%absolute-sbcl-executable)
                        (%nshell-main-pty-arguments))
                 :environment (cons "NSHELL_PROMPT=interrupt-ready>"
                                    (%e2e-child-environment))
                 :rows 24 :cols 200)))
       (unwind-protect
            (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                  (sh (nshell.infrastructure.acl:pty-process-pid pty))
                  (nshell-pid nil))
              (%e2e-pty-await-ready fd sh)
              (%e2e-pty-write-line
               fd (%e2e-interrupt-script
                   directory "pid.sh" (format nil "echo $PPID > '~a'" shell)))
              (setf nshell-pid (%e2e-interrupt-await-pid fd shell))
              (expect nshell-pid :to-be-truthy)
              (dolist (definition (funcall definitions directory child mark))
                (%e2e-pty-write-line fd definition))
              (%e2e-pty-write-line fd "echo defined-$status")
              (%e2e-interrupt-read fd sh "defined-0" :timeout 15.0)
              (sleep 1)
              (%e2e-interrupt-run fd sh line)
              (sleep 1)
              (close (nshell.infrastructure.acl:pty-process-stream pty))
              (expect (%e2e-interrupt-await
                       nil (lambda ()
                             ;; Reaps the sh that SIGHUP killed.
                             (nshell.infrastructure.acl:wait-job sh :nohang t)
                             (not (%e2e-process-alive-p nshell-pid)))
                       :seconds 5)
                      :to-be-truthy)
              (sleep 0.5)
              (expect nil :to-be (probe-file mark)))
         (%e2e-kill-written-pid shell)
         (%terminate-pty-process pty))))))

(describe "e2e-interrupt-ending-tests"
  (it "a hangup reaches the foreground, background and stopped children"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (dolist (form '("~a | string upper" "cat <(~a)"))
        (%e2e-interrupt-hangup-with-jobs form nil))))

  (it "a child that ignores SIGHUP outlives nshell"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (dolist (form '("~a | string upper" "cat <(~a)"))
        (%e2e-interrupt-hangup-with-jobs form t))))

  (it "SIGTERM leaves a background job running"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (%e2e-interrupt-terminate-with-job)))

  (it "a child gets SIGHUP once, and a disowned one gets none"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (%e2e-interrupt-hangup-signal-counts)))

  (it "a closed terminal ends an nshell that does not lead its session"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (dolist (prefix '("" "trap '' HUP; "))
        (%e2e-interrupt-hangup-under-sh
         prefix (constantly nil) "(dotimes (i 1000000000000) nil)")
        (%e2e-interrupt-hangup-under-sh
         prefix
         (lambda (directory child mark)
           (declare (ignore mark))
           (list (format nil "(defun deaf () (~a))"
                         (%e2e-sleeper-script directory "deaf.sh" child
                                              "trap '' HUP TERM"))))
         "(deaf)")
        (%e2e-interrupt-hangup-under-sh
         prefix
         (lambda (directory child mark)
           (declare (ignore child))
           (list (format nil "(defun f () (dotimes (i 3) (ignore-errors (sleep 30)) (~a)))"
                         (%e2e-interrupt-script
                          directory "next.sh" (format nil "echo ran >> '~a'" mark)))))
         "(f)")))))

(defparameter *e2e-job-control-parent*
  "import os, select, signal, sys, termios, time
def say(text):
    print(text, flush=True)
def wait_child():
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        child, status = os.waitpid(pid, os.WNOHANG | os.WUNTRACED)
        if child:
            return status
        time.sleep(0.02)
    say('TIMEOUT')
    os.killpg(pid, signal.SIGKILL)
    return os.waitpid(pid, 0)[1]
signal.signal(signal.SIGTTOU, signal.SIG_IGN)
cooked = termios.tcgetattr(0)
pid = os.fork()
if pid == 0:
    os.setpgid(0, 0)
    os.tcsetpgrp(0, os.getpid())
    signal.signal(signal.SIGTTOU, signal.SIG_DFL)
    os.execv(sys.argv[2], sys.argv[2:])
status = wait_child()
stops = 0
while os.WIFSTOPPED(status):
    stops += 1
    say('STOP_%d_CANONICAL=%s' % (stops, bool(termios.tcgetattr(0)[3] & termios.ICANON)))
    os.tcsetpgrp(0, os.getpgrp())
    termios.tcsetattr(0, termios.TCSADRAIN, cooked)
    say('STOPPED')
    if sys.argv[1] == 'bg':
        os.killpg(pid, signal.SIGCONT)
        say('BACKGROUND')
        # A shell that runs another command leaves typed input unread.
        time.sleep(3)
        ready = select.select([0], [], [], 0)[0]
        say('PARENT_READ=' + (os.read(0, 1024).decode().strip() if ready else ''))
    os.tcsetpgrp(0, pid)
    os.killpg(pid, signal.SIGCONT)
    deadline = time.monotonic() + 3
    while termios.tcgetattr(0)[3] & termios.ICANON and time.monotonic() < deadline:
        time.sleep(0.02)
    say('RAW_AFTER_FG=%s' % (not termios.tcgetattr(0)[3] & termios.ICANON))
    status = wait_child()
say('EXIT=%d' % os.WEXITSTATUS(status) if os.WIFEXITED(status) else 'SIGNAL=%d' % os.WTERMSIG(status))
"
  "A parent with job control for one nshell: each time nshell stops it reports
whether nshell left the terminal in canonical mode, takes the terminal back, then resumes it in the foreground, after a time in the background
when its first argument is bg.")

(defun %call-with-job-control-session (mode function)
  "Call FUNCTION with the master fd and PID of *E2E-JOB-CONTROL-PARENT* running
a real nshell in the given MODE."
  (let ((program (%absolute-sbcl-executable))
        (python (%resolve-real-external-executable "python3"))
        (pty nil))
    (unless (and program python)
      (error "The PTY job control tests require SBCL and python3"))
    (unwind-protect
         (progn
           (setf pty (%e2e-pty-spawn
                      (namestring python)
                      (append (list "-c" *e2e-job-control-parent* mode program)
                              (%nshell-main-pty-arguments))
                      :environment (cons "NSHELL_PROMPT=interrupt-ready>"
                                         (%e2e-child-environment))
                      :rows 24 :cols 200))
           (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                 (pid (nshell.infrastructure.acl:pty-process-pid pty)))
             (%e2e-pty-await-ready fd pid)
             (funcall function fd pid)))
      (%terminate-pty-process pty))))

(defun %e2e-suspend (fd pid)
  "Type Ctrl-Z and return the output up to the read that holds STOPPED. That read
can also hold what the parent prints next, so the next wait has to start from it."
  (sleep 0.5)
  (nshell.infrastructure.acl:pty-write fd (string (code-char 26)))
  (%e2e-interrupt-read fd pid "STOPPED" :timeout 15.0))

(describe "e2e-job-control-resume-tests"
  (it "raw mode returns after a stop and fg at the prompt"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (%call-with-job-control-session
       "fg"
       (lambda (fd pid)
         (%e2e-interrupt-read fd pid "RAW_AFTER_FG=True" :timeout 15.0
                              :initial-output (%e2e-suspend fd pid))
         (%e2e-pty-write-line fd "exit 7")
         (%e2e-interrupt-read fd pid "EXIT=7" :timeout 15.0)
         (expect t :to-be t)))))

  (it "every stop gives the terminal back in canonical mode"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (%call-with-job-control-session
       "fg"
       (lambda (fd pid)
         (dolist (stop '(1 2 3))
           (let ((output (%e2e-suspend fd pid)))
             (expect (search (format nil "STOP_~d_CANONICAL=True" stop) output)
                     :to-be-truthy)
             (%e2e-interrupt-read fd pid "RAW_AFTER_FG=True" :timeout 15.0
                                  :initial-output output)))
         (%e2e-pty-write-line fd "exit 7")
         (%e2e-interrupt-read fd pid "EXIT=7" :timeout 15.0)))))

  (it "raw mode returns after a stop and fg on a screen that reads its own keys"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (%call-with-job-control-session
       "fg"
       (lambda (fd pid)
         (%e2e-pty-write-line fd "(view (list (list :name \"row\")))")
         (%e2e-interrupt-read fd pid "Esc close" :timeout 30.0)
         (%e2e-interrupt-read fd pid "RAW_AFTER_FG=True" :timeout 15.0
                              :initial-output (%e2e-suspend fd pid))
         (expect t :to-be t)))))

  (it "a stopped nshell resumed in the background leaves the terminal alone"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (%call-with-job-control-session
       "bg"
       (lambda (fd pid)
         (%e2e-interrupt-read fd pid "BACKGROUND" :timeout 15.0
                              :initial-output (%e2e-suspend fd pid))
         (sleep 0.5)
         (%e2e-pty-write-line fd "typed-in-background")
         (%e2e-interrupt-read
          fd pid "RAW_AFTER_FG=True" :timeout 15.0
          :initial-output (%e2e-interrupt-read
                           fd pid "PARENT_READ=typed-in-background" :timeout 15.0))
         (%e2e-pty-write-line fd "echo status=$status")
         (%e2e-interrupt-read fd pid "status=0" :timeout 15.0)
         (%e2e-pty-write-line fd "exit 7")
         (%e2e-interrupt-read fd pid "EXIT=7" :timeout 15.0)
         (expect t :to-be t))))))

(describe "e2e-orphaned-background-tests"
  (it "an orphaned background nshell exits once its terminal closes"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((program (%absolute-sbcl-executable))
              (go-file (%e2e-interrupt-file directory "go"))
              (pty nil)
              (pid nil))
          (unless program
            (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 ;; The outer bash keeps the session, and so the terminal, alive.
                 ;; The inner one resumes the stopped nshell in the background
                 ;; and leaves, which orphans its process group.
                 (setf pty (%e2e-pty-spawn
                            "/bin/bash"
                            (append
                             (list "-c"
                                   "/bin/bash --norc --noprofile -ic '\"$0\" \"$@\"; bg >/dev/null; echo backgrounded; for _ in {1..600}; do [ -e \"$GO_FILE\" ] && break; sleep 0.1; done' \"$0\" \"$@\"; echo parent-gone; sleep 30"
                                   program)
                             (%nshell-main-pty-arguments))
                            :environment
                            (append (list (format nil "GO_FILE=~a" go-file)
                                          "NSHELL_PROMPT=orphan-ready>")
                                    (%e2e-child-environment))
                            :rows 24 :cols 200))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                   (%e2e-pty-read-until fd "orphan-ready>" :timeout 30.0 :strip-sgr t)
                   ;; nshell takes the terminal at startup, so its process group
                   ;; is the foreground one.
                   (setf pid (nshell.infrastructure.acl::%tcgetpgrp fd))
                   (sb-posix:kill pid sb-posix:sigstop)
                   (%e2e-pty-read-until fd "backgrounded" :timeout 10.0 :strip-sgr t)
                   (expect (= pid (nshell.infrastructure.acl::%tcgetpgrp fd)) :to-be nil)
                   (with-open-file (out go-file :direction :output)
                     (write-line "go" out))
                   (%e2e-pty-read-until fd "parent-gone" :timeout 10.0 :strip-sgr t)
                   (expect (sb-posix:kill pid 0) :to-equal 0)
                   (%terminate-pty-process pty)
                   (setf pty nil)
                   (expect (loop repeat 500
                                 unless (ignore-errors (sb-posix:kill pid 0) t)
                                   return :exited
                                 do (sleep 0.01)
                                 finally (return :still-running))
                           :to-be :exited)))
            (when (and pid (plusp pid))
              (ignore-errors (sb-posix:kill pid sb-unix:sigkill)))
            (%terminate-pty-process pty)))))))
