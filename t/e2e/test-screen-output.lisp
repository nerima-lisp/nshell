(in-package #:nshell/test)

(defun %screen-e2e-rows (bytes columns)
  "The screen rows after replaying BYTES, a PTY capture with one character per octet."
  (%screen-replay
   (sb-ext:octets-to-string
    (map '(vector (unsigned-byte 8)) #'char-code bytes)
    :external-format '(:utf-8 :replacement #\?))
   columns))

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
                        (cons (format nil "HOME=~A" (namestring home))
                              (remove-if (lambda (entry)
                                           (uiop:string-prefix-p "HOME=" entry))
                                         (%e2e-child-environment)))
                        :rows 24 :cols 100))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (output ""))
                   (setf output (%e2e-pty-await-startup
                                 fd (nshell.infrastructure.acl:pty-process-pid pty)))
                   (flet ((run (line sentinel)
                            (%e2e-pty-write-line fd line)
                            (setf output (%e2e-pty-read-until fd sentinel
                                                              :initial-output output))))
                     ;; The empty quotes keep each sentinel out of the typed echo,
                     ;; so a match means the command has run.
                     (run "echo -n a\"\"bc" "abc")
                     (run "/bin/sh -c 'printf x\"\"yz'" "xyz")
                     (run "echo FIR\"\"ST" "FIRST")
                     ;; Paste three lines, move to the first one and submit there.
                     (nshell.infrastructure.acl:pty-write
                      fd (format nil "~c[200~~echo o\"\"ne~%echo t\"\"wo~%echo th\"\"ree~c[201~~"
                                 #\Escape #\Escape))
                     (nshell.infrastructure.acl:pty-write
                      fd (format nil "~c[A~c[A~c" #\Escape #\Escape #\Return))
                     (setf output (%e2e-pty-read-until fd "three" :initial-output output))
                     (run "echo LA\"\"ST" "LAST"))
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
