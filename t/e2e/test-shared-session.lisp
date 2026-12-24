(in-package #:nshell/test)

;;; ux/U7 end to end: a real interactive nshell on a PTY, with the test as the AI.

(defun %shared-e2e-read-response (client screen &optional (seconds 20))
  "Return the next response from CLIENT, reading the terminal while waiting.
SCREEN is a cons of the PTY's fd and the output no needle has matched yet. A
shell whose terminal output nobody reads blocks once the PTY is full, and then
answers no request. Signal an error after SECONDS without a response."
  (let ((deadline (+ (get-internal-real-time) (* seconds internal-time-units-per-second))))
    (loop
      (when (listen client) (return (json-kit:parse (read-line client))))
      (when (> (get-internal-real-time) deadline)
        (error "No shared session response within ~D seconds; terminal output tail: ~S"
               seconds
               (subseq (cdr screen) (max 0 (- (length (cdr screen)) 400)))))
      (let ((chunk (%e2e-pty-read-available (car screen) :timeout-usec 0)))
        (when chunk
          (setf (cdr screen) (concatenate 'string (cdr screen) chunk))))
      (sleep 0.05))))

(defun %shared-e2e-wire (text)
  "TEXT as the PTY reader returns it: the UTF-8 bytes read as Latin-1 characters."
  (map 'string #'code-char (sb-ext:string-to-octets text :external-format :utf-8)))

(defun %shared-e2e-send (client screen id input &optional approval)
  (write-line (json-kit:stringify
               (json-kit:make-json-object
                (list (cons "id" id) (cons "method" "run")
                      (cons "params"
                            (json-kit:make-json-object
                             (append (list (cons "input" input))
                                     (when approval (list (cons "approval" approval)))))))))
              client)
  (finish-output client)
  (%shared-e2e-read-response client screen))

(defun %shared-e2e-await-output (screen needle &key process-id)
  "Wait until the terminal has shown NEEDLE, and keep what follows it in SCREEN."
  (let ((output (%e2e-pty-read-until (car screen) needle
                                     :process-id process-id
                                     :initial-output (cdr screen))))
    (setf (cdr screen)
          (subseq output (+ (search needle output :test #'char-equal) (length needle))))
    t))

(describe "shared session on a PTY"
  (it "e2e-shared-session-runs-ai-commands-and-approves-from-the-terminal"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "attaches to the interactive session"
      (host-kit:with-temporary-directory (home)
        (host-kit:with-temporary-directory (runtime)
          (let ((program (%absolute-sbcl-executable))
                (runtime-dir (string-right-trim "/" (sb-ext:native-namestring runtime)))
                (pty nil)
                (client nil))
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
                                        (format nil "XDG_RUNTIME_DIR=~A" runtime-dir))
                                  (remove-if (lambda (entry)
                                               (or (uiop:string-prefix-p "HOME=" entry)
                                                   (uiop:string-prefix-p "XDG_RUNTIME_DIR=" entry)))
                                             (%e2e-child-environment)))
                          :rows 24 :cols 100))
                   (let* ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                          (screen (cons fd ""))
                          (path nil))
                     (%e2e-pty-await-startup fd (nshell.infrastructure.acl:pty-process-pid pty))
                     (loop repeat 100
                           until (setf path (first (nshell.feature.machine:session-socket-discover
                                                    :runtime-dir runtime-dir)))
                           do (sleep 0.1))
                     (expect (and path t) :to-be-truthy)
                     (setf client (nshell.feature.machine:session-socket-connect path))
                     ;; A run shows up on the person's terminal as ai ❯ and comes back as JSON.
                     (let ((result (gethash "result" (%shared-e2e-send client screen 1 "echo E2E_FROM_AI"))))
                       (expect t :to-be (gethash "ok" result))
                       (expect (search "E2E_FROM_AI" (gethash "text" (gethash "stdout" result)))
                               :to-be-truthy))
                     (let ((needle (%shared-e2e-wire "ai ❯ echo E2E_FROM_AI")))
                       (expect (%shared-e2e-await-output screen needle)
                               :to-be-truthy))
                     ;; The shell's environment names the socket.
                     (let ((result (gethash "result" (%shared-e2e-send client screen 2 "echo $NSHELL_SESSION_SOCKET"))))
                       (expect (search path (gethash "text" (gethash "stdout" result)))
                               :to-be-truthy))
                     ;; A confirm-level input waits for Enter on the person's terminal.
                     (let* ((first (gethash "result" (%shared-e2e-send client screen 3 "cd /tmp")))
                            (approval (gethash "id" (gethash "approval" first))))
                       (expect "E_NEEDS_APPROVAL" :to-equal (gethash "code" (gethash "error" first)))
                       (let ((needle (%shared-e2e-wire "AI からの承認依頼")))
                         (expect (%shared-e2e-await-output screen needle)
                                 :to-be-truthy))
                       (nshell.infrastructure.acl:pty-write fd (string #\Return))
                       (let ((needle (%shared-e2e-wire "承認しました")))
                         (expect (%shared-e2e-await-output screen needle)
                                 :to-be-truthy))
                       (let ((second (gethash "result" (%shared-e2e-send client screen 4 "cd /tmp" approval))))
                         (expect t :to-be (gethash "ok" second))))
                     ;; A child process of the person's shell sees the socket path too.
                     (%e2e-pty-write-line fd "sh -c 'echo CH\"\"ILD=$NSHELL_SESSION_SOCKET'")
                     (expect (%shared-e2e-await-output screen (format nil "CHILD=~A" path))
                             :to-be-truthy)
                     (%e2e-pty-write-line fd "exit")
                     (%assert-pty-child-exit pty)))
              (when client (ignore-errors (close client)))
              (%terminate-pty-process pty)))))))
  (it "e2e-shared-session-stops-an-ai-run-with-ctrl-c"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "stops an AI run from the terminal"
      (host-kit:with-temporary-directory (home)
        (host-kit:with-temporary-directory (runtime)
          (let ((program (%absolute-sbcl-executable))
                (runtime-dir (string-right-trim "/" (sb-ext:native-namestring runtime)))
                (pty nil)
                (client nil))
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
                                        (format nil "XDG_RUNTIME_DIR=~A" runtime-dir))
                                  (remove-if (lambda (entry)
                                               (or (uiop:string-prefix-p "HOME=" entry)
                                                   (uiop:string-prefix-p "XDG_RUNTIME_DIR=" entry)))
                                             (%e2e-child-environment)))
                          :rows 24 :cols 100))
                   (let* ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                          (pid (nshell.infrastructure.acl:pty-process-pid pty))
                          (screen (cons fd ""))
                          (path nil)
                          (ready (merge-pathnames "ai-run-ready" home)))
                     (%e2e-pty-await-startup fd pid)
                     (loop repeat 100
                           until (setf path (first (nshell.feature.machine:session-socket-discover
                                                    :runtime-dir runtime-dir)))
                           do (sleep 0.1))
                     (setf client (nshell.feature.machine:session-socket-connect path))
                     ;; sh is not known to be safe, so the person approves it first.
                     (let* ((input (format nil "sh -c 'echo ready > ~A; exec sleep 60'"
                                           (sb-ext:native-namestring ready)))
                            (first (gethash "result" (%shared-e2e-send client screen 1 input)))
                            (approval (gethash "id" (gethash "approval" first)))
                            (needle (%shared-e2e-wire "AI からの承認依頼")))
                       (%shared-e2e-await-output screen needle :process-id pid)
                       (nshell.infrastructure.acl:pty-write fd (string #\Return))
                       (%shared-e2e-await-output screen (%shared-e2e-wire "承認しました")
                                                 :process-id pid)
                       (write-line (json-kit:stringify
                                    (json-kit:make-json-object
                                     (list (cons "id" 2) (cons "method" "run")
                                           (cons "params"
                                                 (json-kit:make-json-object
                                                  (list (cons "input" input)
                                                        (cons "approval" approval)))))))
                                   client)
                       (finish-output client))
                     (expect (wait-for-file-content ready (format nil "ready~%") :attempts 750)
                             :to-be-truthy)
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                     (let* ((started (get-internal-real-time))
                            (response (%shared-e2e-read-response client screen 20)))
                       (expect (and response t) :to-be-truthy)
                       (expect (< (/ (- (get-internal-real-time) started)
                                     internal-time-units-per-second)
                                  15)
                               :to-be-truthy)
                       (expect nil :to-be (eql 0 (gethash "status" (gethash "result" response)))))
                     ;; The person's shell is still usable.
                     (%e2e-pty-write-line fd "echo STILL_ALIVE_$((1+1))")
                     (expect (%shared-e2e-await-output screen "STILL_ALIVE_2")
                             :to-be-truthy)
                     (%e2e-pty-write-line fd "exit")
                     (%assert-pty-child-exit pty)))
              (when client (ignore-errors (close client)))
              (%terminate-pty-process pty)))))))
)
