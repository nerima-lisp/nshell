(in-package #:nshell/test)

(defun %login-delivery-binary ()
  (let ((binary (uiop:getenv "NSHELL_DELIVERY_BIN")))
    (unless (and binary (plusp (length binary)))
      (skip "NSHELL_DELIVERY_BIN is unset; no-Nix builds have no delivery wrapper"))
    binary))

(defun %login-delivery-profile (directory binary)
  (let ((nix-bin (namestring (uiop:pathname-directory-pathname (truename binary)))))
    (with-open-file (stream (merge-pathnames ".profile" directory)
                            :direction :output :if-exists :supersede)
      (write-line "export NSHELL_LOGIN_TEST_MARKER=loaded" stream)
      (format stream "export PATH=~A:$PATH~%" nix-bin))))

(defun %login-delivery-run (binary directory argv0)
  (let ((env (%resolve-real-external-executable "env"))
        (bash (%resolve-real-external-executable "bash")))
    (host-kit:run-program
     env
     (list "-i" (format nil "HOME=~A" (namestring directory)) "USER=nshell-test"
           bash "-c" "exec -a \"$1\" \"$2\" --command \"$3\""
           "login-test" argv0 binary env)
     :timeout 30)))

(describe "login-delivery"
  (it "loads the login profile only for dash argv0"
    (:tags (quote (:login-delivery)))
    (let ((binary (%login-delivery-binary)))
      (host-kit:with-temporary-directory (directory)
        (%login-delivery-profile directory binary)
        (let ((login (%login-delivery-run binary directory "-nshell"))
              (ordinary (%login-delivery-run binary directory "nshell")))
          (expect 0 :to-equal (host-kit:process-result-exit-code login))
          (expect 0 :to-equal (host-kit:process-result-exit-code ordinary))
          (expect (search "NSHELL_LOGIN_TEST_MARKER=loaded"
                          (host-kit:process-result-stdout login)) :to-be-truthy)
          (expect (search "NSHELL_LOGIN_TEST_MARKER=loaded"
                          (host-kit:process-result-stdout ordinary)) :to-be-falsy)))))

  (it "loads the login PATH in an interactive PTY"
    (:tags (quote (:login-delivery-pty)))
    (let ((binary (%login-delivery-binary)))
      (unless (string= (or (uiop:getenv "NSHELL_TEST_PTY") "") "1")
        (skip "NSHELL_TEST_PTY=1 is required for the delivery PTY test"))
      (skip-when-pty-unavailable "launches the delivery under a PTY"
        (host-kit:with-temporary-directory (directory)
          (%login-delivery-profile directory binary)
          (let ((pty nil)
                (nix-bin (namestring (uiop:pathname-directory-pathname (truename binary)))))
            (unwind-protect
                 (progn
                   (setf pty (%e2e-pty-spawn
                              (%resolve-real-external-executable "env")
                              (list "-i" (format nil "HOME=~A" (namestring directory))
                                    "USER=nshell-test" (%resolve-real-external-executable "bash") "-c"
                                    "exec -a -nshell \"$1\"" "login-test" binary)))
                   (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                         (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                     (%e2e-pty-read-until fd (format nil "~c[6 q" #\Escape)
                                           :timeout +e2e-pty-cold-start-timeout+
                                           :process-id pid)
                     (%e2e-pty-write-line fd "/usr/bin/printenv PATH")
                     (expect (search nix-bin (%e2e-pty-read-until fd nix-bin :process-id pid))
                             :to-be-truthy)
                     (%e2e-pty-write-line fd "exit")
                     (%assert-pty-child-exit pty)))
              (%terminate-pty-process pty))))))))
