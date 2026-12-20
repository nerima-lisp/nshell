(in-package #:nshell/test)

(describe "diagnostic file links under a PTY"
  (it "links a sourced error while displaying its line and column"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((saved (uiop:getcwd)) (pty nil) (program (%absolute-sbcl-executable)))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream (merge-pathnames "bad.nsh" directory) :direction :output :if-exists :error)
            (write-string "(" stream))
          (unwind-protect
               (progn
                 (uiop:chdir directory)
                 (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                              :environment (append (list "TERM=xterm-kitty" "KITTY_WINDOW_ID=1")
                                             (remove-if (lambda (entry)
                                                          (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                                (quote ("TERM=" "KITTY_WINDOW_ID=" "TMUX=" "STY="))))
                                                        (%e2e-child-environment)))
                              :rows 24 :cols 100))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "source bad.nsh")
                   (let ((output (%e2e-pty-read-until fd "bad.nsh:1:1" :process-id pid)))
                     (expect (search (format nil "~c]8;;file://" #\Esc) output) :to-be-truthy)
                     (expect (search "bad.nsh:1:1" output) :to-be-truthy))
                   (%e2e-pty-write-line fd "exit 0")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))

(describe "kitty image preview under a PTY"
  (it "shows an Alt-T image and deletes it on Ctrl-C"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((saved (uiop:getcwd)) (pty nil) (program (%absolute-sbcl-executable)))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream (merge-pathnames "pixel.png" directory)
                                  :direction :output :if-exists :error
                                  :element-type (quote (unsigned-byte 8)))
            (write-sequence (make-array 70 :element-type (quote (unsigned-byte 8))
                            :initial-contents (quote (137 80 78 71 13 10 26 10 0 0 0 13 73 72 68 82 0 0 0 1 0 0 0 1 8 6 0 0 0 31 21 196 137 0 0 0 13 73 68 65 84 120 218 99 252 207 192 240 31 0 5 5 2 0 95 200 241 210 0 0 0 0 73 69 78 68 174 66 96 130))) stream))
          (unwind-protect
               (progn
                 (uiop:chdir directory)
                 (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                              :environment (append (list "TERM=xterm-kitty" "KITTY_WINDOW_ID=1")
                                             (remove-if (lambda (entry)
                                                          (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                                (quote ("TERM=" "KITTY_WINDOW_ID=" "TMUX=" "STY="))))
                                                        (%e2e-child-environment)))
                              :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (nshell.infrastructure.acl:pty-write fd (format nil "~ct" #\Esc))
                   (expect (search "_Ga=T,f=100" (%e2e-pty-read-until fd "_Ga=T,f=100" :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (expect (search "_Ga=d,d=I" (%e2e-pty-read-until fd "_Ga=d,d=I" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))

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
