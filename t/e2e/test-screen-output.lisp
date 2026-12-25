(in-package #:nshell/test)

(describe "e2e-screen-output"
  (it "keeps unterminated output and runs multi-line input below itself"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "draws command results"
      (host-kit:with-temporary-directory (home)
        (let ((program (%absolute-sbcl-executable))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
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
                                      "NSHELL_PROMPT=SCR> ")
                                (remove-if (lambda (entry)
                                             (uiop:string-prefix-p "HOME=" entry))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 100))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (output ""))
                   ;; Every command ends with the fresh-line marker and a new
                   ;; prompt.  Waiting for both keeps the next line from being
                   ;; typed, and echoed by the tty, while a command still runs.
                   ;; The first prompt has them too, and its bytes may arrive
                   ;; after the read that ends the startup wait.
                   (labels ((await-prompt (&optional (seen ""))
                              (let* ((marker (%shared-e2e-wire "⏎"))
                                     (marked (%e2e-pty-read-until
                                              fd marker :initial-output seen))
                                     (tail (subseq marked (or (search marker marked) 0)))
                                     (prompted (%e2e-pty-read-until
                                                fd "SCR> " :initial-output tail)))
                                (setf output (concatenate 'string output marked
                                                          (subseq prompted (length tail))))))
                            (run (line)
                              (%e2e-pty-write-line fd line)
                              (await-prompt)))
                     (await-prompt
                      (%e2e-pty-await-startup
                       fd (nshell.infrastructure.acl:pty-process-pid pty)))
                     (run "printf abc")
                     (run "/bin/sh -c 'printf xyz'")
                     ;; Paste three lines, move to the first one and submit there.
                     (nshell.infrastructure.acl:pty-write
                      fd (format nil "~c[200~~echo o\"\"ne~%echo t\"\"wo~%echo th\"\"ree~c[201~~"
                                 #\Escape #\Escape))
                     (nshell.infrastructure.acl:pty-write
                      fd (format nil "~c[A~c[A~c" #\Escape #\Escape #\Return))
                     (await-prompt)
                     (run "echo LA\"\"ST"))
                   (let* ((rows (%screen-e2e-rows output 100))
                          (first-result (position "one" rows :test #'string=)))
                     (unless (and (find "abc⏎" rows :test #'string=)
                                  (find "xyz⏎" rows :test #'string=)
                                  first-result)
                       (format *error-output* "~&screen rows:~{~%  ~s~}~%" rows))
                     (expect (find "abc⏎" rows :test #'string=) :to-be-truthy)
                     (expect (find "xyz⏎" rows :test #'string=) :to-be-truthy)
                     (expect first-result :to-be-truthy)
                     (expect '("one" "two" "three")
                             :to-equal
                             (subseq rows first-result (+ first-result 3)))
                     (expect (search "echo th\"\"ree" (nth (1- first-result) rows))
                             :to-be-truthy))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))
