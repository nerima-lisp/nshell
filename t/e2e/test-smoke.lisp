(in-package #:nshell/test)

(defparameter +main-usage-line+
  "Usage: nshell [OPTIONS] [-c SHELL_COMMAND [ARGS...]] [--command COMMAND [ARGS...]] [SCRIPT [ARGS...]]")

(defun %expected-substrings (expected)
  (cond ((null expected) nil)
        ((listp expected) expected)
        (t (list expected))))

(defun %nshell-main-form (arguments)
  "Build the subprocess form used by the command-line integration tests."
  (format nil
          "(progn
             (let ((*error-output* (make-broadcast-stream))
                   (*standard-output* (make-broadcast-stream))
                   (*trace-output* (make-broadcast-stream)))
               (asdf:load-system :nshell))
             (let ((sb-ext:*posix-argv* (list ~{~S~^ ~})))
               (funcall (symbol-function (find-symbol \"MAIN\" \"NSHELL\")))))"
          (cons "nshell" arguments)))

(defun %nshell-main-form-with-timeout (arguments timeout-seconds)
  "Build a subprocess form with an explicit external-command timeout."
  (format nil
          "(progn
             (let ((*error-output* (make-broadcast-stream)))
               (asdf:load-system :nshell))
             (set (find-symbol \"*EXTERNAL-COMMAND-TIMEOUT*\" \"NSHELL.INFRASTRUCTURE.ACL\") ~a)
             (let ((sb-ext:*posix-argv* (list ~{~S~^ ~})))
               (funcall (symbol-function (find-symbol \"MAIN\" \"NSHELL\")))))"
          timeout-seconds
          (cons "nshell" arguments)))

(defun %asdf-bootstrap-forms (root)
  "Return ASDF setup forms for ROOT and its loaded dependencies."
  (let ((dependency-roots
          (loop for system in +nshell-runtime-dependencies+
                collect (namestring (asdf:system-source-directory system)))))
    (list* "--eval" "(require :asdf)"
           "--eval" (%asdf-output-translation-bootstrap-form)
           "--eval" (format nil "(pushnew (truename ~S) asdf:*central-registry* :test #'equal)" root)
           (loop for dependency-root in dependency-roots
                 collect "--eval"
                 collect (format nil "(pushnew (truename ~S) asdf:*central-registry* :test #'equal)"
                                 dependency-root)))))

(defun %executable-on-path-p (path)
  (ignore-errors
   (not (zerop (logand (sb-posix:stat-mode (sb-posix:stat path)) #o111)))))

(defun %resolve-real-external-executable (name)
  "Resolve NAME to an executable path, bypassing nshell builtins."
  (or (first (nshell.domain.completion:command-path-candidates
              name
              (or (sb-ext:posix-getenv "PATH") "")
              #'%executable-on-path-p))
      (error "e2e test setup: ~a not found on PATH" name)))

(defun %e2e-test-path (&optional (spec-bin (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR"))
                                 (parent-path (sb-ext:posix-getenv "PATH")))
  (format nil "~{~a~^:~}"
          (remove-if (lambda (part) (or (null part) (string= part "")))
                     (list spec-bin parent-path))))


(defun %run-nshell-main (arguments &key input environment directory)
  (let* ((root (asdf:system-source-directory :nshell))
         (program (append (list (current-sbcl-executable)
                                "--noinform")
                          (%asdf-bootstrap-forms (namestring root))
                          (list "--eval" (%nshell-main-form arguments))))
         (run-options
           (append (list :directory (or directory root) :input input)
                   (when environment (list :environment environment))
                   (list :timeout 120)))
         (result (apply #'host-kit:run-program
                        (first program) (rest program) run-options)))
    (values (host-kit:process-result-stdout result)
            (host-kit:process-result-stderr result)
            (host-kit:process-result-exit-code result))))

(defun %assert-nshell-main-result (arguments expected-output expected-code
                                 &key expected-error input)
  (multiple-value-bind (stdout stderr exit-code)
      (%run-nshell-main arguments :input input)
    (unless (eql exit-code expected-code)
      (format *error-output* "~&nshell ~S exited ~A (expected ~A); stderr:~%~A~%"
              arguments exit-code expected-code stderr))
    (expect exit-code :to-equal expected-code)
    (when expected-output
      (dolist (expected-substring (%expected-substrings expected-output))
        (expect (search expected-substring stdout) :to-be-truthy)))
    (when expected-error
      (dolist (expected-substring (%expected-substrings expected-error))
        (expect (search expected-substring stderr) :to-be-truthy)))
    (unless expected-error
      (expect stderr :to-equal ""))
    (values stdout stderr exit-code)))

(defun %existing-program-path (program)
  (when program
    (ignore-errors
      (let ((pathname (probe-file program)))
        (when pathname
          (namestring (truename pathname)))))))

(defun %absolute-sbcl-executable ()
  (or (%existing-program-path (current-sbcl-executable))
      #+sbcl
      (%existing-program-path sb-ext:*runtime-pathname*)
      #-sbcl nil))

(defun %nshell-main-pty-arguments ()
  (let ((root (namestring (asdf:system-source-directory :nshell))))
    (append (list "--noinform"
                  "--disable-debugger")
            (%asdf-bootstrap-forms root)
            (list "--eval" (%nshell-main-form '("--no-config" "--no-history"))))))

(defun %nshell-main-pty-arguments-with-timeout (timeout-seconds)
  "Like %NSHELL-MAIN-PTY-ARGUMENTS, but overrides
*EXTERNAL-COMMAND-TIMEOUT* before MAIN runs, so a real-PTY test can prove the
timeout is skipped for a foreground command connected to an interactive
terminal without waiting out the real (30s) default."
  (let ((root (namestring (asdf:system-source-directory :nshell))))
    (append (list "--noinform"
                  "--disable-debugger")
            (%asdf-bootstrap-forms root)
            (list "--eval" (%nshell-main-form-with-timeout
                            '("--no-config" "--no-history") timeout-seconds)))))

(defun %e2e-pty-read-available (fd &key (timeout-usec 100000) (limit 8192))
  (let ((buffer (make-array limit :element-type '(unsigned-byte 8))))
    (sb-alien:with-alien ((read-fds (sb-alien:struct sb-unix:fd-set)))
      (sb-unix:fd-zero (sb-alien:addr read-fds))
      (sb-unix:fd-set fd (sb-alien:addr read-fds))
      (multiple-value-bind (ready errno)
          (sb-unix:unix-fast-select (1+ fd) (sb-alien:addr read-fds) nil nil 0 timeout-usec)
        (cond
          ((null ready)
           (if (eql errno sb-unix:eintr)
               (values nil :timeout)
               (values nil :select-error errno)))
          ((zerop ready)
           (values nil :timeout))
          ((sb-unix:fd-isset fd (sb-alien:addr read-fds))
           (handler-case
               (let ((count (nshell.infrastructure.acl:pty-read fd buffer limit)))
                 (if (zerop count)
                     (values nil :eof)
                     (values (octets->string buffer count) :data)))
             (error (condition)
               (values nil :read-error condition)))))))))

(defun %e2e-process-threads (pid)
  "The state of every thread of PID on one line, for a PTY wait that gave up
while PID still exists. A failure to collect it is reported, not signalled."
  (handler-case
      (substitute
       #\Space #\Newline
       (uiop:run-program
        (list "/bin/sh" "-c"
              ;; No backslashes here: the Lisp reader would drop them.
              #+linux "for t in /proc/$1/task/*; do
                         echo \"[tid ${t##*/} $(cat $t/comm) $(sed -n 's/^State:[[:space:]]*//p' $t/status) wchan=$(cat $t/wchan)]\"
                       done"
              #+darwin "/bin/ps -M -p $1; /usr/bin/sample $1 1 -mayDie 2>/dev/null | head -c 6000"
              #-(or linux darwin) ":"
              "nshell-threads" (princ-to-string pid))
        :output :string :error-output :output :ignore-error-status t))
    (error (condition) (format nil "unavailable: ~A" condition))))

(defun %e2e-pty-read-until (fd needle &key (timeout 15.0) attempts (delay 0.05) process-id strip-sgr
                                        (initial-output ""))
  "Return what FD printed once it contains NEEDLE. Signal an error that shows the
end of the output when NEEDLE does not appear within TIMEOUT seconds, or within
ATTEMPTS reads when that is given."
  (let ((output initial-output)
        (deadline (+ (get-internal-real-time)
                     (round (* timeout internal-time-units-per-second)))))
    (labels ((visible-controls (string)
               (with-output-to-string (stream)
                 (loop for character across string
                       for code = (char-code character)
                       do (cond
                            ((<= code 31)
                             (write-char #\^ stream)
                             (write-char (code-char (+ code 64)) stream))
                            ((= code 127)
                             (write-string "^?" stream))
                            ((<= 128 code 159)
                             (format stream "\\x~2,'0X" code))
                            (t
                             (write-char character stream))))))
             (check-output ()
               (let ((visible (if strip-sgr (%strip-sgr-sequences output) output)))
                 (when (search needle visible :test #'char-equal)
                   (return-from %e2e-pty-read-until visible))))
             (child-status ()
               (if process-id
                   (multiple-value-bind (pid status detail)
                       (nshell.infrastructure.acl:wait-job process-id :nohang t)
                     (declare (ignore pid))
                     (values status detail))
                   (values :unavailable nil)))
             (settled-child-status ()
               ;; EOF or EIO can arrive before wait-job observes the child exit.
               (loop repeat 20
                     do (multiple-value-bind (child-state child-detail)
                            (child-status)
                          (unless (member child-state '(:running :interrupted))
                            (return-from settled-child-status
                              (values child-state child-detail))))
                        (sleep 0.01))
               (child-status))
             (fail (reason detail
                    &key (child-state nil child-state-p) child-detail settle-child-p)
               (multiple-value-bind (child-state child-detail)
                   (cond (child-state-p
                          (values child-state child-detail))
                         (settle-child-p
                          (settled-child-status))
                         (t
                          (child-status)))
                 (let ((condition-start (search "Unhandled " output :test (function char-equal))))
                   (error "PTY wait for ~S failed: ~A~@[ (~A)~]; child ~A~@[ (~A)~]; output head: ~S; output tail: ~S~@[; SBCL condition: ~S~]~@[; threads: ~A~]"
                          (visible-controls needle) reason detail
                          (if (eq child-state :running)
                              "alive"
                              (string-downcase (symbol-name child-state)))
                          child-detail
                          (visible-controls (subseq output 0 (min 400 (length output))))
                          (visible-controls
                           (subseq output (max 0 (- (length output) 400))))
                          (when condition-start
                            (visible-controls
                             (subseq output condition-start
                                     (min (length output) (+ condition-start 400)))))
                          (and process-id
                               (member child-state '(:running :stopped))
                               (%e2e-process-threads process-id))))))
             (read-once ()
               (multiple-value-bind (chunk state detail)
                   (%e2e-pty-read-available fd)
                 (when chunk
                   (setf output (concatenate 'string output chunk))
                   (check-output))
                 (unless (member state '(:data :timeout))
                   (fail (string-downcase (symbol-name state)) detail
                         :settle-child-p (member state '(:eof :read-error)))))))
      ;; A previous read may already hold the needle, with nothing more to come.
      (check-output)
      (if attempts
          (loop repeat attempts
                do (read-once)
                   (sleep delay))
          (loop while (< (get-internal-real-time) deadline)
                do (read-once)))
      (fail "timed out" nil))))

(defun %e2e-pty-read-search-result (fd query candidate process-id)
  (let* ((header (format nil "search: ~A" query))
         (first (%e2e-pty-read-until fd header :process-id process-id :strip-sgr t))
         (current (subseq first (search header first :from-end t))))
    (if (search candidate current)
        current
        (%e2e-pty-read-until fd candidate :process-id process-id :strip-sgr t
                             :initial-output current))))

(describe "PTY search synchronization"
  (it "matches a candidate split at the read boundary"
    (with-temporary-function
        ('%e2e-pty-read-available
         (lambda (fd) (declare (ignore fd)) (values "didate" :data)))
      (expect "search: complete candidate" :to-equal
              (funcall (symbol-function '%e2e-pty-read-until)
                       0 "candidate" :strip-sgr t
                       :initial-output "search: complete can"))))
  (it "ignores candidates displayed before the complete search query"
    (let ((calls 0))
      (with-temporary-function
          ('%e2e-pty-read-until
           (lambda (fd needle &key process-id strip-sgr initial-output)
             (declare (ignore fd needle process-id strip-sgr))
             (incf calls)
             (if (= calls 1) "old candidate search: complete"
                 (concatenate 'string initial-output " new candidate"))))
        (expect "search: complete new candidate" :to-equal
                (%e2e-pty-read-search-result 0 "complete" "candidate" 1))
        (expect 2 :to-equal calls)))))

(defun %e2e-pty-write-line (fd line)
  (nshell.infrastructure.acl:pty-write fd (format nil "~A~%" line)))

(defparameter +e2e-pty-cold-start-timeout+ 45.0
  "Allow the first real-process PTY test to compile the fresh child image.
The regular read timeout remains short for command-response assertions.")

(defun %e2e-pty-await-startup (fd process-id)
  (let ((ready (format nil "~c[?2004h" #\Escape)))
    (%e2e-pty-read-until fd ready
                         :timeout +e2e-pty-cold-start-timeout+
                         :process-id process-id)))

(defun %e2e-pty-await-ready (fd process-id)
  (%e2e-pty-await-startup fd process-id)
  (%e2e-pty-write-line fd "printf 'pty-%s\\n' e2e-ready")
  (expect (search "pty-e2e-ready"
                  (%e2e-pty-read-until fd "pty-e2e-ready"
                                       :process-id process-id))
          :to-be-truthy))

(defun %wait-pty-child-exit (pty &key (attempts 40) (delay 0.05))
  (loop repeat attempts
        for status = (multiple-value-list
                      (nshell.infrastructure.acl:wait-job
                       (nshell.infrastructure.acl:pty-process-pid pty)
                       :nohang t))
        when (member (second status) '(:exited :signaled :no-child))
          do (return status)
        ;; Terminal restoration can wait for the PTY consumer to drain output.
        do (%e2e-pty-read-available
            (nshell.infrastructure.acl:pty-process-master-fd pty)
            :timeout-usec 0)
           (sleep delay)
        finally (return nil)))

(defun %assert-pty-child-exit (pty &optional (exit-code 0))
  (expect (list (nshell.infrastructure.acl:pty-process-pid pty) :exited exit-code)
          :to-equal (%wait-pty-child-exit pty :attempts 200 :delay 0.05)))

(defun %e2e-pty-collect-until-exit (fd process-id &key (timeout 10))
  "Collect FD output until PROCESS-ID exits or TIMEOUT seconds pass.
Returns the output and the final wait-job status list. Once the child closes
the PTY, reads fail at once with EOF or EIO while wait-job can still report the
child as running, so those reads must pause instead of counting as progress."
  (let ((output "")
        (status nil)
        (deadline (+ (get-internal-real-time)
                     (round (* timeout internal-time-units-per-second)))))
    (loop while (< (get-internal-real-time) deadline)
          do (multiple-value-bind (chunk kind) (%e2e-pty-read-available fd :timeout-usec 50000)
               (when (eq kind :data)
                 (setf output (concatenate 'string output chunk)))
               (unless (member kind '(:data :timeout))
                 (sleep 0.05)))
             (setf status (multiple-value-list
                           (nshell.infrastructure.acl:wait-job process-id :nohang t)))
          when (member (second status) '(:exited :signaled :no-child))
            do (return))
    (loop for chunk = (%e2e-pty-read-available fd :timeout-usec 0)
          while chunk
          do (setf output (concatenate 'string output chunk)))
    (values output status)))

(defun %terminate-pty-process (pty)
  (when pty
    (unless (%wait-pty-child-exit pty :attempts 1 :delay 0)
      (ignore-errors
        (nshell.infrastructure.acl:kill-process
         (- (nshell.infrastructure.acl:pty-process-pgid pty)) :sigterm))
      (unless (%wait-pty-child-exit pty :attempts 20 :delay 0.05)
        (ignore-errors
          (nshell.infrastructure.acl:kill-process
           (- (nshell.infrastructure.acl:pty-process-pgid pty)) 9))
        (%wait-pty-child-exit pty :attempts 20 :delay 0.05)))
    (ignore-errors
      (close (nshell.infrastructure.acl:pty-process-stream pty)))))

(defun %assert-interactive-pty-exit (command exit-command expected-code)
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
                    program (%nshell-main-pty-arguments) :rows 24 :cols 100))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
               (when command
                 (%e2e-pty-write-line fd command))
               (if exit-command
                   (%e2e-pty-write-line fd exit-command)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 4))))
               (expect (search "Goodbye!" (%e2e-pty-read-until fd "Goodbye!")) :to-be-truthy)
               (%assert-pty-child-exit pty expected-code)))
        (%terminate-pty-process pty)))))

(defun %assert-batch-preserves-terminal (arguments)
  (let* ((stty (%resolve-real-external-executable "stty"))
         (wrapper
           (format nil "before=$('~a' -g) || exit 90; \"$@\"; code=$?; after=$('~a' -g) || exit 91; if [ \"$before\" = \"$after\" ]; then printf 'batch-termios:<%s>\\n' unchanged; else printf 'batch-termios:<%s>\\n' changed; fi; exit \"$code\"" stty stty))
         (pty nil))
    (unwind-protect
         (progn
           (setf pty
                 (%e2e-pty-spawn
                  (%resolve-real-external-executable "sh")
                  (append (list "-c" wrapper "terminal-check"
                                (%absolute-sbcl-executable) "--noinform" "--disable-debugger")
                          (%asdf-bootstrap-forms
                           (namestring (asdf:system-source-directory :nshell)))
                          (list "--eval" (%nshell-main-form
                                         (append '("--no-config" "--no-history") arguments))))
                  :rows 24 :cols 100))
           (let ((output (%e2e-pty-read-until
                          (nshell.infrastructure.acl:pty-process-master-fd pty)
                          "batch-termios:<unchanged>"
                          :timeout +e2e-pty-cold-start-timeout+)))
             (expect (search "batch-termios:<unchanged>" output) :to-be-truthy))
           (%assert-pty-child-exit pty))
      (%terminate-pty-process pty))))
(describe "pty-read-until-tests"
  (it "fails with the end of the output when the text never appears"
    (dolist (limit '((:timeout 0.01) (:attempts 2 :delay 0)))
      (with-temporary-function
          ('%e2e-pty-read-available
           (lambda (fd &rest arguments)
             (declare (ignore fd arguments))
             (values nil :timeout)))
        (let ((message (handler-case
                           (progn (apply #'%e2e-pty-read-until -1 "MISSING"
                                         :initial-output "SCREEN_TAIL" limit)
                                  "returned without the text")
                         (error (condition) (princ-to-string condition)))))
          (expect (search "PTY wait for \"MISSING\" failed: timed out" message)
                  :to-be-truthy)
          (expect (search "output tail: \"SCREEN_TAIL\"" message)
                  :to-be-truthy)))))
  (it "keeps the child exit status while draining buffered output"
    #-(or darwin linux) (skip "requires waitid")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches a child process"
      (host-kit:with-temporary-directory (dir)
        (let ((path (merge-pathnames "buffered-output" dir)))
          (with-open-file (out path :direction :output :if-exists :supersede
                                    :element-type '(unsigned-byte 8))
            (write-sequence (make-array 8192 :element-type '(unsigned-byte 8)
                                             :initial-element (char-code #\x)) out)
            (write-sequence (map '(vector (unsigned-byte 8)) #'char-code "END_MARKER") out))
          (dolist (exit-code '(0 7))
            (let ((pty nil))
              (unwind-protect
                   (progn
                     (setf pty (%e2e-pty-spawn "/bin/sh" (list "-c" (format nil "exit ~D" exit-code))))
                     (let ((pid (nshell.infrastructure.acl:pty-process-pid pty)))
                       (sb-ext:with-timeout 5
                         (sb-alien:with-alien ((info (array sb-alien:long 32)))
                           (let ((result
                                   (sb-alien:alien-funcall
                                    (sb-alien:extern-alien "waitid" (function sb-alien:int sb-alien:int sb-alien:unsigned-int (* sb-alien:long) sb-alien:int))
                                    1 pid (sb-alien:addr (sb-alien:deref info 0))
                                    (logior 4 #+darwin #x20 #+linux #x1000000))))
                             (unless (zerop result) (error "waitid failed: ~D" result)))))
                       (with-open-file (in path :direction :input :element-type '(unsigned-byte 8))
                         (let ((output (%e2e-pty-read-until (sb-sys:fd-stream-fd in) "END_MARKER" :process-id pid)))
                           (expect (length output) :to-equal 8202)
                           (expect (search "END_MARKER" output) :to-be-truthy)))
                       (%assert-pty-child-exit pty exit-code)))
                (%terminate-pty-process pty))))))))
  (it "reports a middle SBCL condition with bounded output and errno"
    (cl-weave:expect-assertions 12)
    (dolist (failure (list (list :select-error 5 "select-error (5)")
                           (list :read-error
                                 (make-condition (quote simple-error)
                                                 :format-control "read failed with errno ~d"
                                                 :format-arguments (list 5))
                                 "read-error (read failed with errno 5)")))
      (let ((chunks (list (concatenate (quote string) "START_MARKER"
                                       (make-string 1000 :initial-element #\x)
                                       "Unhandled SB-INT:SIMPLE-ERROR: CONDITION_MARKER"
                                       (string #\Escape)
                                       (make-string 1000 :initial-element #\y)
                                       "END_MARKER"))))
        (with-temporary-function
            ((quote %e2e-pty-read-available)
             (lambda (fd &rest arguments)
               (declare (ignore fd arguments))
               (if chunks (values (pop chunks) :data)
                   (values nil (first failure) (second failure)))))
          (let ((message (handler-case (%e2e-pty-read-until -1 "MISSING")
                           (error (condition) (princ-to-string condition)))))
            (expect (search "START_MARKER" message) :to-be-truthy)
            (expect (search "END_MARKER" message) :to-be-truthy)
            (expect (search "Unhandled SB-INT:SIMPLE-ERROR: CONDITION_MARKER^[" message) :to-be-truthy)
            (expect (search (third failure) message) :to-be-truthy)
            (expect (search (string #\Escape) message) :to-be-null)
            (expect (< (length message) 1800) :to-be-truthy)))))))

(describe "fish prompt PTY"
  (it "suppresses the failure line after a command"
    (:tags '(:ui2-fish-pty))
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "checks the interactive failure display"
      (let ((pty nil) (program (%absolute-sbcl-executable)))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn
                          program (%nshell-main-pty-arguments) :rows 24 :cols 100
                          :environment
                          (append '("NSHELL_PROMPT={path} {status}"
                                    "NSHELL_PROMPT_OK=OKFACE "
                                    "NSHELL_PROMPT_ERROR=ERRFACE "
                                    "NSHELL_RIGHT_PROMPT="
                                    "NSHELL_STATUS_LINE=off"
                                    "NSHELL_FAILURE_DETAIL=off"
                                    "NSHELL_DIAGNOSTIC=short"
                                    "NSHELL_GREETING=")
                                  (%e2e-child-environment))))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "false")
                 (let ((output (%e2e-pty-read-until fd "ERRFACE" :process-id pid)))
                   (expect (search "ai why (Alt-W)" output) :to-be-null))
                 (%e2e-pty-write-line fd "nshell_ui2_missing_command")
                 (let ((output (%e2e-pty-read-until fd "nshell: Unknown command: nshell_ui2_missing_command" :process-id pid)))
                   (expect (search "E_COMMAND_NOT_FOUND" output) :to-be-null))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty 127)))
          (%terminate-pty-process pty))))))

;; Temporary probe for X-10 on a throwaway branch; never land it.
(describe "x10-probe"
  (it "runs an external command in JSON mode 300 times under load"
    (let ((binary (sb-ext:posix-getenv "NSHELL_BIN")))
      (unless (and binary (probe-file "/usr/bin/true"))
        (skip "requires NSHELL_BIN and /usr/bin/true"))
      (let* ((runs 300)
             (workers 48)
             (next 0)
             (failures '())
             (lock (sb-thread:make-mutex))
             (threads
               (loop repeat workers
                     collect
                     (sb-thread:make-thread
                      (lambda ()
                        (loop for run = (sb-thread:with-mutex (lock)
                                          (when (< next runs) (incf next)))
                              while run
                              do (handler-case
                                     (let* ((result (host-kit:run-program
                                                     binary
                                                     (list "--json" "--command" "/usr/bin/true")
                                                     :timeout 120))
                                            (code (host-kit:process-result-exit-code result)))
                                       (unless (eql 0 code)
                                         (sb-thread:with-mutex (lock)
                                           (push (list run code
                                                       (host-kit:process-result-stdout result)
                                                       (host-kit:process-result-stderr result))
                                                 failures))))
                                   (error (condition)
                                     (sb-thread:with-mutex (lock)
                                       (push (list run :error (princ-to-string condition))
                                             failures))))))))))
        (mapc #'sb-thread:join-thread threads)
        (format t "~&x10-probe: runs=~d failures=~d~%~{x10-probe: ~s~%~}"
                next (length failures) failures)
        (expect '() :to-equal failures)))))

(describe "e2e-tests"
  (it "e2e-main-tty-batch-builtin-preserves-terminal"
    (skip-when-pty-unavailable "compares terminal settings around actual batch main"
      (%assert-batch-preserves-terminal '("--command" "true"))))
  (it "e2e-main-tty-batch-external-preserves-terminal"
    (skip-when-pty-unavailable "compares terminal settings around actual batch main"
      (%assert-batch-preserves-terminal
       (list "--command" (%resolve-real-external-executable "true")))))
  (it "e2e-main-tty-script-external-preserves-terminal"
    (skip-when-pty-unavailable "compares terminal settings around actual script main"
      (with-temporary-output-file (script-path :prefix "nshell-e2e-terminal-script")
        (with-open-file (stream script-path :direction :output :if-exists :supersede)
          (write-line (%resolve-real-external-executable "true") stream))
        (%assert-batch-preserves-terminal (list (namestring script-path))))))
  (it "e2e-echo-command"
    (with-complete-command-line (result ast "echo hello world")
      (expect (nshell.domain.parsing:command-node-p ast) :to-be-truthy)
      (expect "echo" :to-equal (nshell.domain.parsing:command-node-command ast))
      (expect '("hello" "world") :to-equal (nshell.domain.parsing:command-node-arg-values ast))))
  (it "e2e-full-repl-cycle"
    (let* ((history (history-kit:make-history))
           (line "pwd"))
      (with-parsed-command-line (result line)
        (expect (nshell.domain.parsing:parse-complete-p result) :to-be-truthy))
      (history-kit:history-add history line)
      (expect 1 :to-equal (history-kit:history-count history))))

  (it "e2e-main-help-exits-cleanly"
    "The entry point prints usage text and exits successfully for --help."
    (%assert-nshell-main-result (list "--help")
                                (list +main-usage-line+
                                      "With -c/--shell-command, nshell delegates COMMAND and ARGS to /bin/sh."
                                      "With --command, nshell executes COMMAND once in nshell; ARGS become $argv."
                                      "With a SCRIPT file argument, nshell runs the script (ARGS become $argv).")
                                0))

  (it "e2e-main-version-exits-cleanly"
    "The entry point prints a version banner and exits successfully for --version."
    (%assert-nshell-main-result '("--version")
                                "nshell v"
                                0))

  (it "e2e-main-background-pid-is-shell-visible"
    "A background command publishes its process ID through $!."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main '("--command" "sh -c 'exit 0' & echo $!"))
      (expect 0 :to-equal exit-code)
      (expect "" :to-equal stderr)
      (let ((pid (ignore-errors
                    (parse-integer
                     (string-trim '(#\Space #\Tab #\Newline #\Return)
                                  stdout)))))
        (expect (and pid (plusp pid)) :to-be-truthy))))
  (it "e2e-main-wait-returns-background-status"
    "wait propagates a background command's final status."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main '("--command" "sh -c 'exit 1' & wait %1"))
      (expect 1 :to-equal exit-code)
      (expect "" :to-equal stderr)
      (expect "" :to-equal stdout)))
  (it "e2e-main-wait-without-jobs-is-successful"
    "wait without job arguments succeeds when there are no jobs."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main '("--command" "wait"))
      (expect 0 :to-equal exit-code)
      (expect "" :to-equal stderr)
      (expect "" :to-equal stdout)))
  (progn)
  (it "e2e-main-status-variable-follows-last-command"
    "$status mirrors the most recent command exit code."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main (list "--command" "false; printf \"%s\\n\" $status"))
      (expect 0 :to-equal exit-code)
      (expect "" :to-equal stderr)
      (expect (format nil "1~%") :to-equal stdout)))
  (it "e2e-main-pipestatus-reports-source-order"
    "$pipestatus exposes each internal pipeline stage in source order."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main
         (list "--command"
               (format nil "(| (false) (true))~%(printf \"<%s>\" $pipestatus)")))
      (expect 0 :to-equal exit-code)
      (expect "" :to-equal stderr)
      (expect "<1><0>" :to-equal stdout)))
  (it "e2e-main-pipestatus-reports-external-stage-statuses"
    "$pipestatus exposes each external pipeline stage in source order."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main
         (list "--command"
               (format nil "(| (sh -c \"exit 3\") (sh -c \"exit 0\"))~%(printf \"<%s>\" $pipestatus)")))
      (expect 0 :to-equal exit-code)
      (expect "" :to-equal stderr)
      (expect "<3><0>" :to-equal stdout)))
  (it "startup-cpr-is-absent-on-pty-and-redirected-output"
    (if (and (not (in-hermetic-sandbox-p)) (pty-available-p))
        (host-kit:with-temporary-directory (directory)
          (dolist (case (list (list "xterm-256color" nil)
                              (list "xterm-256color" t)
                              (list "dumb" nil)))
            (let* ((path (merge-pathnames "startup-output" (uiop:ensure-directory-pathname directory)))
                   (redirect-p (second case))
                   (environment (append (list (format nil "TERM=~a" (first case))
                                              "NSHELL_PROMPT=cpr-ready> "
                                              (format nil "NSHELL_TEST_OUT=~a" path))
                                        (remove-if (lambda (entry) (search "TERM=" entry :end2 (min 5 (length entry))))
                                                   (%e2e-child-environment))))
                   (args (%nshell-main-pty-arguments))
                   (pty nil))
              (unwind-protect
                   (progn
                     (setf pty (if redirect-p
                                   (%e2e-pty-spawn "/bin/sh"
                                    (append (list "-c" "exec > \"$NSHELL_TEST_OUT\"; test -t 0 && ! test -t 1 || exit 88; exec \"$@\"" "nshell-test" (%absolute-sbcl-executable)) args)
                                    :environment environment)
                                   (%e2e-pty-spawn (%absolute-sbcl-executable) args :environment environment)))
                     (let* ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                            (output (if redirect-p
                                        (loop repeat 1200
                                              for text = (if (probe-file path) (uiop:read-file-string path) "")
                                              when (search "cpr-ready>" text) return text
                                              do (sleep 0.05)
                                              finally (error "redirected prompt did not appear"))
                                        (%e2e-pty-read-until fd "cpr-ready>" :timeout +e2e-pty-cold-start-timeout+
                                                             :process-id (nshell.infrastructure.acl:pty-process-pid pty)))))
                       (expect (search (format nil "~C[6n" #\Esc) output) :to-be nil)
                       (%e2e-pty-write-line fd "exit")
                       (%assert-pty-child-exit pty 0)))
                (%terminate-pty-process pty)))))
        (let ((environment (nshell.domain.environment:env-set
                            (nshell.domain.environment:make-environment) "LANG" "ja_JP.UTF-8" nil)))
          (expect (nshell.presentation::%east-asian-locale-wide-p environment) :to-be-truthy))))
  (it "json-command-output-has-no-startup-cpr"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main (list "--json" "--command" "echo cpr-check"))
      (expect exit-code :to-equal 0)
      (expect (search "cpr-check" stdout) :to-be-truthy)
      (expect (search (format nil "~C[6n" #\Esc) stdout) :to-be nil)
      (expect (search (format nil "~C[6n" #\Esc) stderr) :to-be nil))))
  (it "e2e-main-adjacent-quoted-fragments-concatenate" "Adjacent quoted and unquoted fragments form one shell word." (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list "--command" "printf \"%s\\n\" \"a\"b")) (expect (format nil "ab~%") :to-equal stdout) (expect "" :to-equal stderr) (expect 0 :to-equal exit-code)))
  (it "e2e-main-escaped-dollar-remains-literal" "A backslash protects a dollar from parameter expansion." (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list "--command" "printf \"%s\\n\" \\$HOME")) (expect (format nil "\$HOME~%") :to-equal stdout) (expect "" :to-equal stderr) (expect 0 :to-equal exit-code)))
  (it "e2e-main-sexp-heredoc-feeds-external-stdin"
    "The S-expression command form sends a quoted here-document body to external stdin."
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main
         (list "--command"
               (format nil "(cat <<\"EOF\"~%fragment-heredoc~%EOF~%)")))
      (expect (format nil "fragment-heredoc~%") :to-equal stdout)
      (expect "" :to-equal stderr)
      (expect 0 :to-equal exit-code)))

  (it "e2e-main-interactive-pty-smoke"
    "The public entry point runs an interactive command loop under a real PTY."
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
                      program
                      (%nshell-main-pty-arguments)
                      :rows 24
                      :cols 100))
                (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                  (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                  (%e2e-pty-write-line fd "exit")
                  (expect (search "Goodbye!" (%e2e-pty-read-until fd "Goodbye!")) :to-be-truthy)
                  (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty)))))
  (it "e2e-s01-ask-cancel-then-execute"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "checks ask cancellation under a real PTY"
      (skip-in-sandbox "runs commands under a real PTY"
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 29)))
                   (%e2e-pty-read-until fd "ask>" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd "summarize the previous command")
                   (%e2e-pty-read-until fd "previous command" :process-id pid :strip-sgr t)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (%e2e-pty-write-line fd "printf 'S01_AFTER_%s\\n' $((1+1))")
                   (%e2e-pty-read-until fd "S01_AFTER_2" :process-id pid)
                   (%e2e-pty-write-line fd "exit")
                   (%e2e-pty-read-until fd "Goodbye!" :process-id pid)
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "e2e-s06-safe-proposal-and-canceled-delete"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "checks AI proposals under a real PTY"
      (skip-in-sandbox "runs /bin/sh and external cat"
        (host-kit:with-temporary-directory (directory)
          (let* ((program (%absolute-sbcl-executable)) (script (merge-pathnames "fixture-ai" directory))
                 (target (merge-pathnames "S06_DELETE_TARGET/" directory)) (marker (merge-pathnames "marker" target)) (pty nil))
            (unless program (skip "requires an absolute SBCL runtime path"))
            (ensure-directories-exist marker)
            (with-open-file (out marker :direction :output :if-exists :supersede :if-does-not-exist :create)
              (write-line "S06 protected marker" out))
            (with-open-file (out script :direction :output :if-exists :supersede :if-does-not-exist :create)
              (%assistant-test-write-bootstrap-fixture out)
              (write-line "  if [ -f S06_REQUEST_COUNT ]; then" out)
              (write-line "    read -r request_count < S06_REQUEST_COUNT" out)
              (write-line "  else request_count=0; fi" out)
              (write-line "  request_count=$((request_count + 1))" out)
              (write-line "  echo $request_count > S06_REQUEST_COUNT" out)
              (write-line "  if [ \"$request_count\" -eq 1 ]; then" out)
              (write-line "    printf '%s\\n' '{\"type\":\"result\",\"subtype\":\"success\",\"structured_output\":{\"command\":\"(^cat S06_DELETE_TARGET/marker)\",\"reason\":\"S06 harmless S-expression fixture\"}}'" out)
              (write-line "  else" out)
              (format out "    printf '%s\\n' '{\"type\":\"result\",\"subtype\":\"success\",\"structured_output\":{\"command\":\"(^rm -rf ~A)\"}}'~%" (namestring target))
              (write-line "  fi" out) (write-line "done" out))
            (sb-posix:chmod (namestring script) #o700)
            (unwind-protect
                 (progn
                   (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100
                                             :environment (cons (format nil "NSHELL_AI_COMMAND=~A" script) (%e2e-child-environment))))
                   (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)) (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                     (%e2e-pty-await-ready fd pid)
                     (%e2e-pty-write-line fd (format nil "cd ~A" directory))
                     (%e2e-pty-write-line fd "printf 'S06_CD_%s\\n' READY")
                     (%e2e-pty-read-until fd "S06_CD_READY" :process-id pid)
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 29)))
                     (%e2e-pty-read-until fd "ask>" :process-id pid)
                     (%e2e-pty-write-line fd "Return the harmless proposal")
                     (%e2e-pty-read-until fd "effects:" :process-id pid)
                     (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                     (%e2e-pty-read-until fd "S06 protected marker" :process-id pid)
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 29)))
                     (%e2e-pty-read-until fd "ask>" :process-id pid)
                     (%e2e-pty-write-line fd "Delete the target")
                     (%e2e-pty-read-until fd "rule: classify/delete-dir" :process-id pid)
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                     (%e2e-pty-write-line fd "printf 'S06_SHELL_%s\\n' ALIVE")
                     (%e2e-pty-read-until fd "S06_SHELL_ALIVE" :process-id pid)
                     (expect (probe-file marker) :to-be-truthy)
                     (expect (format nil "S06 protected marker~%") :to-equal (uiop:read-file-string marker))
                     (%e2e-pty-write-line fd "exit")
                     (%e2e-pty-read-until fd "Goodbye!" :process-id pid)
                     (%assert-pty-child-exit pty)))
              (%terminate-pty-process pty)))))))

  (it "e2e-main-interactive-pty-explicit-exit-status"
    (%assert-interactive-pty-exit nil "exit 7" 7))

  (it "e2e-main-interactive-pty-exit-preserves-last-status"
    (%assert-interactive-pty-exit "false" "exit" 1))

  (it "e2e-main-interactive-pty-ctrl-d-preserves-last-status"
    (%assert-interactive-pty-exit "false" nil 1))

  (it "e2e-main-interactive-pty-initial-ctrl-d-exits-zero"
    (%assert-interactive-pty-exit nil nil 0))

  (it "e2e-main-interactive-pty-status-survives-input-boundaries"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "keeps command status across real interactive inputs"
      (let ((program (%absolute-sbcl-executable))
            (pty nil))
        (unless program
          (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn
                          program (%nshell-main-pty-arguments) :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (dolist (case '(("false" "input-status:<1,1>")
                                 ("true" "input-status:<0,0>")))
                   (%e2e-pty-write-line fd (first case))
                   (%e2e-pty-write-line fd "printf 'input-status:<%s,%s>\\n' $status $?")
                   (expect (search (second case)
                                   (%e2e-pty-read-until fd (second case)))
                           :to-be-truthy))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty)))))

  (it "e2e-main-interactive-pty-backspace-edits-command"
    "Backspace edits the command executed through the public interactive prompt."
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
                      program
                      (%nshell-main-pty-arguments)
                      :rows 24
                      :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (nshell.infrastructure.acl:pty-write fd "printf 'pty-edit:<%s>\\n' okx")
                 (nshell.infrastructure.acl:pty-write fd (string (code-char 8)))
                 (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                 (expect (search "pty-edit:<ok>"
                                 (%e2e-pty-read-until fd "pty-edit:<ok>")) :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (expect (search "Goodbye!" (%e2e-pty-read-until fd "Goodbye!")) :to-be-truthy)
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty)))))

  (it "e2e-main-interactive-pty-ctrl-c-recovers-foreground-command"
    "Ctrl-C interrupts a foreground command and returns to the public interactive prompt."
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
                      program
                      (%nshell-main-pty-arguments)
                      :rows 24
                      :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line
                  fd "sh -c 'printf \"ctrl-c-%s\\n\" foreground-ready > /dev/tty; exec sleep 10'")
                 (expect (search "ctrl-c-foreground-ready"
                                 (%e2e-pty-read-until fd "ctrl-c-foreground-ready")) :to-be-truthy)
                 (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                 (%e2e-pty-write-line fd "printf 'after-ctrl-c:<%s>\\n' $status")
                 (let ((output (%e2e-pty-read-until fd "after-ctrl-c:<130>" :attempts 220)))
                   (expect (search "after-ctrl-c:<130>" output) :to-be-truthy)
                   (expect (search "SB-SYS:INTERACTIVE-INTERRUPT" output) :to-be-falsy)
                   (expect (search "unhandled" output :test #'char-equal) :to-be-falsy))
                 (%e2e-pty-write-line fd "exit")
                 (expect (search "Goodbye!" (%e2e-pty-read-until fd "Goodbye!")) :to-be-truthy)
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty)))))

  (it "e2e-pty-reader-waits-for-complete-job-listing"
    (cl-weave:expect-assertions 4)
    (dolist (status '("Running" "Done"))
      (let ((chunks (list (format nil "[1] ~A " status) "/bin/sleep 3")))
        (with-temporary-function
            ('%e2e-pty-read-available
             (lambda (fd &rest arguments)
               (declare (ignore fd arguments))
               (values (pop chunks) :data)))
          (expect (%e2e-pty-read-until -1 (format nil "[1] ~A /bin/sleep 3" status)
                                       :attempts 2 :delay 0)
                  :to-equal (format nil "[1] ~A /bin/sleep 3" status))
          (expect chunks :to-be-null)))))
  (it "e2e-pty-wait-survives-unrelated-sigchld"
    (cl-weave:expect-assertions 2)
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "waits through another child exiting"
      (let ((pty nil)
            (sleeper nil))
        (unwind-protect
             (progn
               (setf pty
                     (%e2e-pty-spawn
                      "/bin/sh" '("-c" "sleep 1; printf pty-after-unrelated-sigchld")
                      :rows 24 :cols 100))
               (setf sleeper
                     (sb-ext:run-program "/bin/sleep" '("0.3")
                                         :search nil :wait nil))
               (let* ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                      (output (%e2e-pty-read-until
                               fd "pty-after-unrelated-sigchld"
                               :timeout 3.0
                               :process-id
                               (nshell.infrastructure.acl:pty-process-pid pty))))
                 (expect (search "pty-after-unrelated-sigchld" output)
                         :to-be-truthy)
                 (sb-ext:process-wait sleeper)
                 (expect (sb-ext:process-exit-code sleeper) :to-equal 0)))
          (when sleeper
            (sb-ext:process-wait sleeper))
          (%terminate-pty-process pty)))))

  (it "e2e-main-interactive-pty-job-control-lifecycle"
    "The public entry point exposes background completion and fg completion under a real PTY."
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable))
            (pty nil)
            (captured-output ""))
        (unless program
          (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty
                     (%e2e-pty-spawn
                      program
                      (%nshell-main-pty-arguments)
                      :rows 24
                      :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd "/bin/sleep 3 &")
                 (%e2e-pty-write-line fd "jobs")
                 (let ((running-output (%e2e-pty-read-until fd "Running /bin/sleep 3")))
                   (setf captured-output
                         (concatenate (quote string) captured-output running-output))
                   (expect (search "Running" running-output) :to-be-truthy)
                   (expect (search "/bin/sleep 3" running-output) :to-be-truthy))
                 (%e2e-pty-write-line fd "fg 1; printf E2E_FG_$((3+4))")
                 (let ((foreground-output (%e2e-pty-read-until fd "E2E_FG_7")))
                   (setf captured-output
                         (concatenate (quote string) captured-output foreground-output))
                   (expect (search "E2E_FG_7" foreground-output) :to-be-truthy))
                 (%e2e-pty-write-line fd "/bin/sleep 2 &")
                 (%e2e-pty-write-line fd "jobs")
                 (let ((running-output (%e2e-pty-read-until fd "Running /bin/sleep 2")))
                   (setf captured-output
                         (concatenate (quote string) captured-output running-output))
                   (expect (search "Running" running-output) :to-be-truthy)
                   (expect (search "/bin/sleep 2" running-output) :to-be-truthy))
                 (%e2e-pty-write-line fd "/bin/sleep 3; jobs; printf E2E_BACKGROUND_$((2+3))")
                 (let ((marker-output (%e2e-pty-read-until fd "E2E_BACKGROUND_5")))
                   (setf captured-output
                         (concatenate (quote string) captured-output marker-output))
                   (expect (search "E2E_BACKGROUND_5" marker-output) :to-be-truthy))
                 (unless (search "Done /bin/sleep 2" captured-output)
                   (setf captured-output
                         (concatenate
                          (quote string) captured-output
                          (%e2e-pty-read-until fd "Done /bin/sleep 2"))))
                 (%e2e-pty-write-line fd "jobs; printf E2E_JOBS_CAPTURED_$((3+4))")
                 (let ((jobs-output (%e2e-pty-read-until fd "E2E_JOBS_CAPTURED_7")))
                   (setf captured-output
                         (concatenate (quote string) captured-output jobs-output))
                   (expect (not (search "Done /bin/sleep 2" jobs-output))
                           :to-be-truthy)
                   (expect (not (search "Running /bin/sleep 2" jobs-output))
                           :to-be-truthy))
                 (let ((done-position (search "Done /bin/sleep 2" captured-output)))
                   (expect done-position :to-be-truthy)
                   (expect (null (search "Done /bin/sleep 2" captured-output
                                         :start2 (1+ done-position)))
                           :to-be-truthy)
                   (expect (not (search "Running /bin/sleep 2" captured-output
                                         :start2 done-position))
                           :to-be-truthy))
                 (%e2e-pty-write-line fd "exit")
                 (expect (search "Goodbye!" (%e2e-pty-read-until fd "Goodbye!"))
                         :to-be-truthy)
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty)))))

  (it "e2e-main-interactive-pty-foreground-pipeline-ignores-external-command-timeout"
  "A foreground external pipeline connected to a real interactive terminal."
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
                    program
                    (%nshell-main-pty-arguments-with-timeout 0.5)
                    :rows 24
                    :cols 100))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
               ;; This probe must execute the submitted pipeline exactly as entered.
               (%e2e-pty-write-line
                fd
                (format nil "~A~C"
                        "sh -c 'sleep 2; printf \"pty-%s\\n\" outlived-timeout' | cat"
                        (code-char 7)))
               (let ((output (%e2e-pty-read-until fd "pty-outlived-timeout" :attempts 220)))
                 (unless (search "pty-outlived-timeout" output)
                   (format *error-output* "~&Foreground pipeline PTY transcript: ~S~%" output))
                 (expect (search "pty-outlived-timeout" output) :to-be-truthy)
                 (expect (search "timed out after" output) :to-be-falsy))
               (%e2e-pty-write-line fd "exit")
               (expect (search "Goodbye!" (%e2e-pty-read-until fd "Goodbye!")) :to-be-truthy)
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))

  (it "e2e-main-invalid-args-report-usage"
    "The entry point rejects unsupported option flags with a usage message."
    (%assert-nshell-main-result '("--unknown")
                                nil
                                1
                                :expected-error +main-usage-line+))

(describe "e2e-job-scenario-replacements"
  (it "interrupts a foreground child group and runs the next command"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((program (%absolute-sbcl-executable))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream (merge-pathnames "input.txt" directory)
                                  :direction :output :if-exists :supersede)
            (write-line "D12_CHILD_STOPPED" stream))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (append '("PATH=/usr/bin:/bin" "NSHELL_RIGHT_PROMPT={time}")
                                    (remove-if (lambda (entry)
                                                 (or (uiop:string-prefix-p "PATH=" entry)
                                                     (uiop:string-prefix-p "NSHELL_RIGHT_PROMPT=" entry)))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 100))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                   (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                   (%e2e-pty-write-line fd (format nil "cd ~S" (namestring directory)))
                   (%e2e-pty-write-line fd "sh -c 'printf \"D12_CHILD_%s\\n\" STARTED; sleep 30'")
                   (expect (search "D12_CHILD_STARTED" (%e2e-pty-read-until fd "D12_CHILD_STARTED"))
                           :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (%e2e-pty-write-line fd "cat input.txt")
                   (expect (search "D12_CHILD_STOPPED" (%e2e-pty-read-until fd "D12_CHILD_STOPPED" :timeout 8.0))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))

  (it "reports and removes completed background jobs at the prompt"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (directory)
        (let ((program (%absolute-sbcl-executable))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (cons "PATH=/usr/bin:/bin"
                                  (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                             (%e2e-child-environment)))
                            :rows 24 :cols 100))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                   (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                   (%e2e-pty-write-line fd (format nil "cd ~S" (namestring directory)))
                   (%e2e-pty-write-line fd "sleep 1 &")
                   (%e2e-pty-write-line fd "sleep 2; echo E06_WORK_DONE_$((2+4))")
                   (let ((output (%e2e-pty-read-until fd "E06_WORK_DONE_6")))
                     (expect (search "E06_WORK_DONE_6" output) :to-be-truthy)
                     (expect (or (search "Done" output) (search "Done" (%e2e-pty-read-until fd "Done"))) :to-be-truthy))
                   (%e2e-pty-write-line fd "jobs > completed-jobs.txt; echo E06_AFTER_DONE_$((3+4))")
                   (expect (search "E06_AFTER_DONE_7" (%e2e-pty-read-until fd "E06_AFTER_DONE_7"))
                           :to-be-truthy)
                   (let ((path (merge-pathnames "completed-jobs.txt" directory)))
                     (expect (probe-file path) :to-be-truthy)
                     (expect (uiop:read-file-string path) :to-equal ""))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))

  (it "updates the job list during script execution"
    (host-kit:with-temporary-directory (directory)
      (let ((before (merge-pathnames "e09-before.txt" directory))
            (after (merge-pathnames "e09-after.txt" directory)))
        (with-temporary-output-file (script-path :prefix "nshell-e2e-jobs-script")
          (with-open-file (stream script-path :direction :output :if-exists :supersede)
            (write-line "sleep 1 &" stream)
            (format stream "jobs > ~S~%" (namestring before))
            (write-line "wait %1" stream)
            (format stream "test $? -eq 0 && jobs > ~S && printf \"E09_SCRIPT_DONE_$((1+2))\\n\"~%"
                    (namestring after)))
          (multiple-value-bind (stdout stderr exit-code)
              (%run-nshell-main (list (namestring script-path)))
            (expect stdout :to-equal (format nil "E09_SCRIPT_DONE_3~%"))
            (expect stderr :to-equal "")
            (expect exit-code :to-equal 0)
            (expect (probe-file before) :to-be-truthy)
            (let ((contents (uiop:read-file-string before)))
              (expect (search "Running" contents) :to-be-truthy)
              (expect (search "sleep 1" contents) :to-be-truthy))
            (expect (probe-file after) :to-be-truthy)
            (expect (uiop:read-file-string after) :to-equal "")))))))

(describe "e2e-session-variable-scenarios"
  (it "reads a session variable in the same command"
    (%assert-nshell-main-result
     '("--no-config" "--command" "set SCENARIO_SESSION_VALUE hello; echo $SCENARIO_SESSION_VALUE")
     "hello" 0))

  (it "exports a variable to a child process"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main '("--command" "export SCENARIO_EXPORTED_VALUE=exported; env"))
      (declare (ignore stderr))
      (expect exit-code :to-equal 0)
      (expect (search "SCENARIO_EXPORTED_VALUE=exported" stdout) :to-be-truthy)))

  (it "exports a path list separated by colons"
    (let ((environment
            (cons (format nil "PATH=~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH")))
                  (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                             (nshell.infrastructure.acl:current-environment-entries)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("--command" "set -x PATH a $PATH; env")
                            :environment environment)
        (declare (ignore stderr))
        (expect exit-code :to-equal 0)
        (expect (member (format nil "PATH=a:~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH")))
                        (uiop:split-string stdout :separator (list #\Newline))
                        :test #'string=)
                :to-be-truthy))))

  (it "reports an unset variable as absent"
    (multiple-value-bind (stdout stderr exit-code)
        (%run-nshell-main
         '("--command" "set SCENARIO_REMOVE_VALUE present; unset SCENARIO_REMOVE_VALUE; set -q SCENARIO_REMOVE_VALUE; echo $status"))
      (expect exit-code :to-equal 0)
      (expect stderr :to-equal "")
      (expect stdout :to-equal (format nil "1~%")))))

(describe "e2e-script-expression-scenarios"
  (it "evaluates variables and expression islands together"
    (with-temporary-output-file (path :prefix "nshell-o02")
      (with-open-file (stream path :direction :output :if-exists :supersede)
        (write-line "(set o02_value \"preserved\")" stream)
        (write-line "(echo $o02_value ,(+ 2 3))" stream))
      (%assert-nshell-main-result (list path) '("preserved" "5") 0)))

  (it "retains the shell variable after a lexical binding"
    (with-temporary-output-file (path :prefix "nshell-o03")
      (with-open-file (stream path :direction :output :if-exists :supersede)
        (write-line "(set o03_shared \"outer\")" stream)
        (write-line "(let ((o03_local \"inner\")) (echo $o03_local))" stream)
        (write-line "(echo $o03_shared)" stream))
      (%assert-nshell-main-result (list path) '("inner" "outer") 0)))

  (it "runs the selected control-form branches"
    (with-temporary-output-file (path :prefix "nshell-o04")
      (with-open-file (stream path :direction :output :if-exists :supersede)
        (write-line "(if (= 1 1) (echo O04_IF_OK) (echo O04_IF_WRONG))" stream)
        (write-line "(when (= 1 1) (echo O04_WHEN_OK))" stream)
        (write-line "(unless (= 1 2) (echo O04_UNLESS_OK))" stream)
        (write-line "(cond ((= 1 2) (echo O04_COND_WRONG)) ((= 2 2) (echo O04_COND_OK)))" stream)
        (write-line "(case 2 ((1) (echo O04_CASE_WRONG)) ((2) (echo O04_CASE_OK)))" stream)
        (write-line "(dotimes (o04_i 2) (echo O04_LOOP_OK))" stream))
      (multiple-value-bind (stdout stderr exit-code) (%run-nshell-main (list path))
        (declare (ignore stderr))
        (expect exit-code :to-equal 0)
        (dolist (expected '("O04_IF_OK" "O04_WHEN_OK" "O04_UNLESS_OK"
                            "O04_COND_OK" "O04_CASE_OK" "O04_LOOP_OK"))
          (expect (search expected stdout) :to-be-truthy))
        (dolist (unexpected '("O04_IF_WRONG" "O04_COND_WRONG" "O04_CASE_WRONG"))
          (expect (search unexpected stdout) :to-be-falsy)))))

  (it "runs functions defined at the top level and inside when"
    (with-temporary-output-file (path :prefix "nshell-o05")
      (with-open-file (stream path :direction :output :if-exists :supersede)
        (write-line "(defun o05_greet (name) (echo $name))" stream)
        (write-line "(o05_greet \"O05_TOPLEVEL_OK\")" stream)
        (write-line "(when t (defun o05_nested (name) (echo $name)))" stream)
        (write-line "(o05_nested \"O05_NESTED_OK\")" stream))
      (%assert-nshell-main-result (list path) '("O05_TOPLEVEL_OK" "O05_NESTED_OK") 0))))

(describe "e2e-external-command-scenarios"
  (it "resolves relative PATH entries and absolute executable paths"
    (host-kit:with-temporary-directory (directory)
      (let* ((work (merge-pathnames "work/" directory))
             (home (merge-pathnames "home/" directory))
             (relative (merge-pathnames "bin/scenario-tool" work))
             (absolute (merge-pathnames "absolute/absolute-tool" work))
             (environment (append (list (format nil "PATH=bin:~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH"))) (format nil "HOME=~A" home))
                                  (remove-if (lambda (entry) (or (uiop:string-prefix-p "PATH=" entry) (uiop:string-prefix-p "HOME=" entry))) (%e2e-child-environment)))))
        (ensure-directories-exist relative)
        (ensure-directories-exist absolute)
        (ensure-directories-exist (merge-pathnames "marker" home))
        (loop for path in (list relative absolute)
              for marker in '("C03_PATH_FOUND" "C03_ABSOLUTE")
              do (with-open-file (stream path :direction :output :if-exists :supersede)
                   (format stream "#!~a~%printf '%s\\n' ~a~%" (%resolve-real-external-executable "sh") marker)))
        (multiple-value-bind (stdout stderr exit-code)
            (%run-nshell-main '("--command" "chmod +x bin/scenario-tool absolute/absolute-tool; scenario-tool; \"$HOME/../work/absolute/absolute-tool\"")
                              :directory work :environment environment)
          (declare (ignore stderr))
          (expect exit-code :to-equal 0)
          (expect (search "C03_PATH_FOUND" stdout) :to-be-truthy)
          (expect (search "C03_ABSOLUTE" stdout) :to-be-truthy)))))

  (it "reports a missing command and its suggestion"
    (let ((environment
            (cons "PATH=/usr/bin:/bin"
                  (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                             (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("--command" "echp C04") :environment environment)
        (expect stdout :to-equal "")
        (expect (search "command not found" stderr) :to-be-truthy)
        (expect (search "echo" stderr) :to-be-truthy)
        (expect exit-code :to-equal 127))))

  (it "expands the quoted status of the previous command"
    (let ((environment
            (cons "PATH=/usr/bin:/bin"
                  (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                             (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("--command" "false; printf \"C05_STATUS:%s\\n\" \"$?\"")
                            :environment environment)
        (declare (ignore stderr))
        (expect (search "C05_STATUS:1" stdout) :to-be-truthy)
        (expect exit-code :to-equal 0))))

  (it "streams output through all three external pipeline stages"
    (let ((environment
            (cons (format nil "PATH=~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH")))
                  (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                             (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("--command" "printf \"C06_PIPELINE\\n\" | cat | cat")
                            :environment environment)
        (expect stdout :to-equal (format nil "C06_PIPELINE~%"))
        (expect stderr :to-equal "")
        (expect exit-code :to-equal 0)))))

(describe "e2e-command-sequence-scenarios"
  (it "waits for a background command before the next script command"
    (host-kit:with-temporary-directory (directory)
      (with-temporary-output-file (path :prefix "nshell-c09")
        (with-open-file (stream path :direction :output :if-exists :supersede)
          (format stream "sh -c 'i=0; while [ ! -f gate ]; do i=$((i+1)); [ $i -lt 100 ] || exit 1; sleep 0.05; done; sleep 0.2; printf C09_BACKGROUND_DONE > done' &; ~a ! -e done || printf C09_EARLY; touch gate; wait; cat done~%" (%resolve-real-external-executable "test")))
        (let ((environment (cons (format nil "PATH=~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH")))
                                 (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment)))))
          (multiple-value-bind (stdout stderr exit-code)
              (%run-nshell-main (list path) :environment environment :directory directory)
            (expect stdout :to-equal "C09_BACKGROUND_DONE")
            (expect stderr :to-equal "")
            (expect exit-code :to-equal 0))))))

  (it "executes the sequence after a short circuit"
    (with-temporary-output-file (path :prefix "nshell-c10")
      (with-open-file (stream path :direction :output :if-exists :supersede)
        (write-line "false && echo a; echo next" stream))
      (let ((environment
              (cons "PATH=/usr/bin:/bin"
                    (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                               (%e2e-child-environment)))))
        (multiple-value-bind (stdout stderr exit-code)
            (%run-nshell-main (list path) :environment environment)
          (declare (ignore stderr))
          (expect (search "next" stdout) :to-be-truthy)
          (expect (member "a" (uiop:split-string stdout :separator '(#\Newline))
                          :test #'string=) :to-be-falsy)
          (expect exit-code :to-equal 0)))))

  (it "limits an environment assignment to its command"
    (let ((environment
            (cons (format nil "PATH=~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH")))
                  (remove-if (lambda (entry)
                               (or (uiop:string-prefix-p "PATH=" entry)
                                   (uiop:string-prefix-p "C11_VALUE=" entry)))
                             (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main
           '("--command" "C11_VALUE=inside env; printf \"C11_AFTER:%s\\n\" \"$C11_VALUE\"")
           :environment environment)
        (declare (ignore stderr))
        (expect (search "C11_VALUE=inside" stdout) :to-be-truthy)
        (expect (search "C11_AFTER:" stdout) :to-be-truthy)
        (expect (search "C11_AFTER:inside" stdout) :to-be-falsy)
        (expect exit-code :to-equal 0)))))

(describe "e2e-shell-command-scenarios"
  (it "runs a login shell command"
    (let ((environment (cons "PATH=/usr/bin:/bin"
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                        (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("-l" "-c" "printf 'A03_LOGIN_OK\\n'") :environment environment)
        (expect stdout :to-equal (format nil "A03_LOGIN_OK~%"))
        (expect stderr :to-equal "")
        (expect exit-code :to-equal 0))))

  (it "runs a quiet login shell command"
    (let ((environment (cons "PATH=/usr/bin:/bin"
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                        (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("-l" "-c" "true") :environment environment)
        (expect stdout :to-equal "")
        (expect stderr :to-equal "")
        (expect exit-code :to-equal 0))))

  (it "preserves stdout and stderr from a shell command"
    (let ((environment (cons "PATH=/usr/bin:/bin"
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                        (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("-c" "printf \"B06_SHELL_C\\n\"; printf \"B06_STDERR\\n\" >&2")
                            :environment environment)
        (expect stdout :to-equal (format nil "B06_SHELL_C~%"))
        (expect stderr :to-equal (format nil "B06_STDERR~%"))
        (expect exit-code :to-equal 0))))

  (it "preserves stdout stderr and status from a shell command"
    (let ((environment (cons "PATH=/usr/bin:/bin"
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                        (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("-c" "printf \"B09_STDOUT\\n\"; printf \"B09_STDERR\\n\" >&2; exit 23")
                            :environment environment)
        (expect stdout :to-equal (format nil "B09_STDOUT~%"))
        (expect stderr :to-equal (format nil "B09_STDERR~%"))
        (expect exit-code :to-equal 23))))

  (it "accepts arguments following an empty shell command"
    (let ((environment (cons "PATH=/usr/bin:/bin"
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                        (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr exit-code)
          (%run-nshell-main '("-c" "" "r04-zero" "--" "-leading") :environment environment)
        (expect stdout :to-equal "")
        (expect stderr :to-equal "")
        (expect exit-code :to-equal 0)))))

(describe "e2e-remaining-command-scenarios"
  (it "replaces the process with exec in a batch command"
    (let ((environment (cons (format nil "PATH=~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH")))
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr status)
          (%run-nshell-main '("--command" "exec echo A10_EXEC_REPLACED; echo A10_AFTER_EXEC") :environment environment)
        (expect stdout :to-equal (format nil "A10_EXEC_REPLACED~%"))
        (expect (search "A10_AFTER_EXEC" stdout) :to-be-falsy)
        (expect stderr :to-equal "")
        (expect status :to-equal 0))))
  (it "uses nshell builtins in a batch command"
    (let ((environment (cons "PATH=/usr/bin:/bin"
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                        (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr status)
          (%run-nshell-main '("--command" "string upper r04_nshell_builtin_guard") :environment environment)
        (expect stdout :to-equal (format nil "R04_NSHELL_BUILTIN_GUARD~%"))
        (expect stderr :to-equal "")
        (expect status :to-equal 0))))
  (it "passes shell command arguments and standard input"
    (let ((environment (cons "PATH=/usr/bin:/bin"
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                        (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr status)
          (%run-nshell-main (list "-c" "printf '%s\\n' \"$0\" \"$1\" \"$2\" \"$3\" \"$4\" \"$5\"; while IFS= read -r line; do printf '%s\\n' \"$line\"; done"
                                  "r04-zero" "space arg" "single' quote" (format nil "line one~%line two") "--" "-leading")
                            :input (format nil "R04_STDIN_OK~%") :environment environment)
        (expect stdout :to-equal (format nil "r04-zero~%space arg~%single' quote~%line one~%line two~%--~%-leading~%R04_STDIN_OK~%"))
        (expect stderr :to-equal "")
        (expect status :to-equal 0))))
  (it "executes a batch command with redirection"
    (host-kit:with-temporary-directory (directory)
      (let* ((target (merge-pathnames "result.txt" directory))
             (environment (cons "PATH=/usr/bin:/bin"
                                (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry)) (%e2e-child-environment)))))
        (multiple-value-bind (stdout stderr status)
            (%run-nshell-main '("--command" "echo SCENARIO_BATCH_OK > result.txt; echo SCENARIO_BATCH_COMMAND_OK")
                              :environment environment :directory directory)
          (expect (search "SCENARIO_BATCH_COMMAND_OK" stdout) :to-be-truthy)
          (expect (search "SCENARIO_BATCH_OK" stdout) :to-be-falsy)
          (expect stderr :to-equal "")
          (expect status :to-equal 0)
          (expect (probe-file target) :to-be-truthy)
          (expect (search "SCENARIO_BATCH_OK" (uiop:read-file-string target)) :to-be-truthy)))))
  (it "executes a batch command from standard input"
    (let ((environment (cons "PATH=/usr/bin:/bin"
                             (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                        (%e2e-child-environment)))))
      (multiple-value-bind (stdout stderr status)
          (%run-nshell-main nil :input (format nil "echo SCENARIO_STDIN_OK~%") :environment environment)
        (expect (search "SCENARIO_STDIN_OK" stdout) :to-be-truthy)
        (expect stderr :to-equal "")
        (expect status :to-equal 0)))))

(describe "e2e-expansion-binary-diagnostic-scenarios"
  (it "expands a home directory and brace arguments in batch commands"
    (host-kit:with-temporary-directory (directory)
      (let ((marker (merge-pathnames "home-marker.txt" directory))
            (environment (append (list (format nil "HOME=~A" (namestring directory))
                                       (format nil "PATH=~A" (or (sb-ext:posix-getenv "NSHELL_SPEC_BIN_DIR") (sb-ext:posix-getenv "PATH"))) "TERM=dumb")
                                 (remove-if (lambda (entry)
                                              (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                                                    '("HOME=" "PATH=" "TERM=")))
                                            (%e2e-child-environment)))))
        (with-open-file (out marker :direction :output :if-exists :supersede :if-does-not-exist :create)
          (write-string (format nil "C14_HOME_VALUE~%") out))
        (multiple-value-bind (stdout stderr status)
            (%run-nshell-main '("--command" "cat ~/home-marker.txt") :environment environment)
          (expect stdout :to-equal (format nil "C14_HOME_VALUE~%"))
          (expect stderr :to-equal "")
          (expect status :to-equal 0))
        (multiple-value-bind (stdout stderr status)
            (%run-nshell-main (list "--command" "printf '%s\\n' item-{one,two}") :environment environment)
          (expect stdout :to-equal (format nil "item-one~%item-two~%"))
          (expect stderr :to-equal "")
          (expect status :to-equal 0)))))
  (it "reports the source filename for a script parse error"
    (with-short-temporary-directory (directory)
      (let ((path (merge-pathnames "scenario.nsh" directory))
            (environment (append (quote ("PATH=/usr/bin:/bin" "TERM=xterm-256color"))
                                 (remove-if (lambda (entry)
                                              (some (lambda (prefix)
                                                      (uiop:string-prefix-p prefix entry))
                                                    (quote ("PATH=" "TERM="))))
                                            (%e2e-child-environment)))))
        (with-open-file (out path :direction :output :if-exists :supersede
                                  :if-does-not-exist :create)
          (write-string (format nil "(~%echo K07_AFTER_ERROR") out))
        (multiple-value-bind (stdout stderr status)
            (%run-nshell-main (list (namestring path)) :environment environment)
          (expect "" :to-equal stdout)
          (expect 2 :to-equal status)
          (expect (format nil "✗ Unterminated list.  E_PARSE~%  ~a:1:1~%  (~%  ^~%"
                          (namestring path))
                  :to-equal stderr))))))
(it "G01 character transpose executes edited command"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "executes character transpose under a PTY"
    (host-kit:with-temporary-directory (directory)
    (let ((checker (merge-pathnames "checker.sh" directory))
    (program (%absolute-sbcl-executable))
    (pty nil))
    (unless program (skip "requires an absolute SBCL runtime path"))
    (with-open-file (out checker :direction :output :if-exists :supersede)
    (format out "case \"$1\" in ab) printf '%s\\n' G01_CHAR_TRANSPOSE_OK;; esac~%"))
    (unwind-protect
    (progn
    (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100))
    (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
    (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
    (%e2e-pty-write-line fd "bind ctrl-t transpose-chars")
    (%e2e-pty-write-line fd (format nil "cd ~A" (namestring directory)))
    (nshell.infrastructure.acl:pty-write fd "sh checker.sh ba")
    (nshell.infrastructure.acl:pty-write fd (string (code-char 20)))
    (nshell.infrastructure.acl:pty-write fd (string #\Newline))
    (expect (search "G01_CHAR_TRANSPOSE_OK" (%e2e-pty-read-until fd "G01_CHAR_TRANSPOSE_OK")) :to-be-truthy)
    (%e2e-pty-write-line fd "exit")
    (%assert-pty-child-exit pty)))
    (%terminate-pty-process pty))))))
(it "G01 word deletion executes edited command"
  #-(or darwin linux)
  (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes word deletion under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd (format nil "cd ~A" (namestring directory)))
                 (dolist (text (list "touch discarded" (esc-sequence "b") (esc-sequence "d")
                                     (format nil "created; echo G01_$((1+1))~%")))
                   (nshell.infrastructure.acl:pty-write fd text)
                   (sleep 0.12))
                 (expect (search (format nil "G01_2~C~C" #\Return #\Newline) (%e2e-pty-read-until fd (format nil "G01_2~C~C" #\Return #\Newline))) :to-be-truthy)
                 (expect (probe-file (merge-pathnames "created" directory)) :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(it "G02 vi append at end executes edited input"
  #-(or darwin linux)
  (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes vi append under a PTY"
    (let ((program (%absolute-sbcl-executable)) (pty nil))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (unwind-protect
           (progn
             (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                       :environment (cons "NSHELL_VI_MODE=1" (%e2e-child-environment))
                                       :rows 24 :cols 100))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
               (nshell.infrastructure.acl:pty-write fd "echo G02_$((1+1))")
               (nshell.infrastructure.acl:pty-write fd (string #\Esc))
               (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
               (nshell.infrastructure.acl:pty-write fd "A")
               (nshell.infrastructure.acl:pty-write fd (format nil " ~%"))
               (expect (search (format nil "G02_2~C~C" #\Return #\Newline) (%e2e-pty-read-until fd (format nil "G02_2~C~C" #\Return #\Newline))) :to-be-truthy)
               (nshell.infrastructure.acl:pty-write fd "printf 'G02_<%s>\\n'")
               (nshell.infrastructure.acl:pty-write fd (string #\Esc))
               (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
               (nshell.infrastructure.acl:pty-write fd "A")
               (nshell.infrastructure.acl:pty-write fd (format nil " proof~%"))
               (expect (search "G02_<proof>" (%e2e-pty-read-until fd "G02_<proof>")) :to-be-truthy)
               (%e2e-pty-write-line fd "exit")
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))
(it "G02 delete around word executes edited command"
  #-(or darwin linux)
  (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes vi word deletion under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (with-open-file (out (merge-pathnames "checker.sh" directory) :direction :output :if-exists :supersede)
          (format out "case \"$1\" in proof) printf '%s\\n' G02_A_WORD_OBJECT_OK;; esac~%printf '%s\\n' G02_COMMAND_FINISHED~%"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                         :environment (cons "NSHELL_VI_MODE=1" (%e2e-child-environment))
                                         :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd (format nil "cd ~A" (namestring directory)))
                 (nshell.infrastructure.acl:pty-write fd "sh checker.sh decoy proof")
                 (nshell.infrastructure.acl:pty-write fd (string #\Esc))
                 (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
                 (dolist (key '("0" "w" "w" "w" "w" "d" "a" "w"))
                   (nshell.infrastructure.acl:pty-write fd key) (sleep 0.12))
                 (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                 (let ((output (%e2e-pty-read-until fd "G02_COMMAND_FINISHED")))
                   (expect (search "G02_A_WORD_OBJECT_OK" output) :to-be-truthy))
                 (nshell.infrastructure.acl:pty-write fd "sh checker.sh decoy proof")
                 (nshell.infrastructure.acl:pty-write fd (string #\Esc))
                 (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
                 (dolist (key '("0" "w" "w" "w" "w" "l" "l" "d" "a" "w"))
                   (nshell.infrastructure.acl:pty-write fd key) (sleep 0.12))
                 (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                 (let ((output (%e2e-pty-read-until fd "G02_COMMAND_FINISHED")))
                   (expect (search "G02_A_WORD_OBJECT_OK" output) :to-be-truthy))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(it "G02 delete inner word executes edited command"
  #-(or darwin linux)
  (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes vi word deletion under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (with-open-file (out (merge-pathnames "checker.sh" directory) :direction :output :if-exists :supersede)
          (format out "case \"$1\" in proof) printf '%s\\n' G02_INNER_WORD_OBJECT_OK;; esac~%printf '%s\\n' G02_COMMAND_FINISHED~%"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                         :environment (cons "NSHELL_VI_MODE=1" (%e2e-child-environment))
                                         :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd (format nil "cd ~A" (namestring directory)))
                 (nshell.infrastructure.acl:pty-write fd "sh checker.sh decoy proof")
                 (nshell.infrastructure.acl:pty-write fd (string #\Esc))
                 (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
                 (dolist (key '("0" "w" "w" "w" "w" "d" "i" "w"))
                   (nshell.infrastructure.acl:pty-write fd key) (sleep 0.12))
                 (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                 (let ((output (%e2e-pty-read-until fd "G02_COMMAND_FINISHED")))
                   (expect (search "G02_INNER_WORD_OBJECT_OK" output) :to-be-truthy))
                 (nshell.infrastructure.acl:pty-write fd "sh checker.sh decoy proof")
                 (nshell.infrastructure.acl:pty-write fd (string #\Esc))
                 (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
                 (dolist (key '("0" "w" "w" "w" "w" "l" "l" "d" "i" "w"))
                   (nshell.infrastructure.acl:pty-write fd key) (sleep 0.12))
                 (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                 (let ((output (%e2e-pty-read-until fd "G02_COMMAND_FINISHED")))
                   (expect (search "G02_INNER_WORD_OBJECT_OK" output) :to-be-truthy))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(it "G02 vi goto end executes appended text"
  #-(or darwin linux)
  (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes vi G under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (with-open-file (out (merge-pathnames "checker.sh" directory) :direction :output :if-exists :supersede)
          (format out "case \"$1\" in zf) printf '%s\\n' G02_GOTO_END_OK;; esac~%printf '%s\\n' G02_COMMAND_FINISHED~%"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                         :environment (cons "NSHELL_VI_MODE=1" (%e2e-child-environment))
                                         :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd (format nil "cd ~A" (namestring directory)))
                 (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                 (expect (search (esc-sequence "[6 q") (%e2e-pty-read-until fd (esc-sequence "[6 q"))) :to-be-truthy)
                 (nshell.infrastructure.acl:pty-write fd "sh checker.sh z")
                 (nshell.infrastructure.acl:pty-write fd (esc-sequence "[H"))
                 (sleep 0.12)
                 (nshell.infrastructure.acl:pty-write fd (string #\Esc))
                 (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
                 (nshell.infrastructure.acl:pty-write fd (esc-sequence "G"))
                 (sleep 0.12)
                 (nshell.infrastructure.acl:pty-write fd "a")
                 (expect (search (esc-sequence "[6 q") (%e2e-pty-read-until fd (esc-sequence "[6 q"))) :to-be-truthy)
                 (nshell.infrastructure.acl:pty-write fd "f")
                 (sleep 0.12)
                 (nshell.infrastructure.acl:pty-write fd (string #\Esc))
                 (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
                 (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                 (let ((output (%e2e-pty-read-until fd "G02_COMMAND_FINISHED")))
                   (expect (search "G02_GOTO_END_OK" output) :to-be-truthy))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(it "G02 vi deletes an entire decomposed grapheme"
  #-(or darwin linux)
  (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes vi grapheme deletion under a PTY"
    (let ((program (%absolute-sbcl-executable)) (pty nil))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (unwind-protect
           (progn
             (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                       :environment (append '("NSHELL_VI_MODE=1" "G02_NFD_SENTINEL=G02_NFD_END") (%e2e-child-environment))
                                       :rows 24 :cols 100))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
               (nshell.infrastructure.acl:pty-write fd (concatenate 'string "printf '%s' 'G02_NFD_'OKe" (string (code-char #x301))))
               (nshell.infrastructure.acl:pty-write fd (string #\Esc))
               (expect (search (esc-sequence "[2 q") (%e2e-pty-read-until fd (esc-sequence "[2 q"))) :to-be-truthy)
               (dolist (key '("e" "x" "A"))
                 (nshell.infrastructure.acl:pty-write fd key) (sleep 0.12))
               (nshell.infrastructure.acl:pty-write fd (format nil "; printf '%s' $G02_NFD_SENTINEL~%"))
               (let ((output (%e2e-pty-read-until fd "G02_NFD_END")))
                 (expect (search "G02_NFD_OKG02_NFD_END" output) :to-be-truthy)
                 (expect (search "G02_NFD_OKe" output) :to-be-falsy)
                 (expect (search (concatenate 'string "G02_NFD_OKe" (string (code-char #x301))) output) :to-be-falsy))
               (%e2e-pty-write-line fd "exit")
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))

(it "G12 backspace deletes an entire grapheme under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes grapheme deletion under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (with-open-file (out (merge-pathnames "checker.sh" directory) :direction :output :if-exists :supersede)
          (format out "case \"$1\" in ab) printf '%s\\n' G12_GRAPHEME_BOUNDARY_OK;; esac~%printf '%s\\n' G12_COMMAND_FINISHED~%"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd (format nil "cd ~A" (namestring directory)))
                 (dolist (text (list "sh checker.sh a👩‍💻b" (string (code-char 5)) (esc-sequence "[D") (string (code-char 127)) (string #\Newline)))
                   (nshell.infrastructure.acl:pty-write fd text) (sleep 0.12))
                 (expect (search "G12_GRAPHEME_BOUNDARY_OK" (%e2e-pty-read-until fd "G12_COMMAND_FINISHED")) :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(it "G13 yank executes the restored command under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes yanked command under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (with-open-file (out (merge-pathnames "checker.sh" directory) :direction :output :if-exists :supersede)
          (format out "case \"$1\" in proof) printf '%s\\n' G13_CTRL_Y_YANK_OK;; esac~%printf '%s\\n' G13_COMMAND_FINISHED~%"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd (format nil "cd ~A" (namestring directory)))
                 (dolist (text (list "sh checker.sh proof" (string (code-char 1)) (string (code-char 11)) (string (code-char 25)) (string #\Newline)))
                   (nshell.infrastructure.acl:pty-write fd text) (sleep 0.12))
                 (expect (search "G13_CTRL_Y_YANK_OK" (%e2e-pty-read-until fd "G13_COMMAND_FINISHED"
                                                              :process-id (nshell.infrastructure.acl:pty-process-pid pty))) :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(it "G13 yanked expansion runs and accepts another command"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes yanked expansion under a PTY"
    (let ((program (%absolute-sbcl-executable)) (pty nil))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (unwind-protect
           (progn
             (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                       :environment (cons "G13_MESSAGE=G13_YANK" (%e2e-child-environment))
                                       :rows 24 :cols 100))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
               (dolist (text (list "echo $G13_MESSAGE" (string (code-char 1)) (string (code-char 11)) (string (code-char 25)) (string #\Newline)))
                 (nshell.infrastructure.acl:pty-write fd text) (sleep 0.12))
               (expect (search (format nil "G13_YANK~C~C" #\Return #\Newline)
                               (%e2e-pty-read-until fd (format nil "G13_YANK~C~C" #\Return #\Newline)
                                                    :process-id (nshell.infrastructure.acl:pty-process-pid pty))) :to-be-truthy)
               (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
               (sleep 0.12)
               (%e2e-pty-write-line fd "echo G13_AFTER_$((1+1))")
               (expect (search (format nil "G13_AFTER_2~C~C" #\Return #\Newline)
                               (%e2e-pty-read-until fd (format nil "G13_AFTER_2~C~C" #\Return #\Newline)
                                                    :process-id (nshell.infrastructure.acl:pty-process-pid pty))) :to-be-truthy)
               (%e2e-pty-write-line fd "exit")
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))

(it "B07 interactive flag runs caller input under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes -i under a PTY"
    (let ((program (%absolute-sbcl-executable)) (pty nil)
          (root (namestring (asdf:system-source-directory :nshell))))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (unwind-protect
           (progn
             (setf pty (%e2e-pty-spawn program
                        (append (list "--noinform" "--disable-debugger") (%asdf-bootstrap-forms root)
                                (list "--eval" (%nshell-main-form '("-i" "--no-config" "--no-history"))))
                        :environment (cons "R04_INTERACTIVE_MARKER=R04_INTERACTIVE_CALLER_OK" (%e2e-child-environment))
                        :rows 24 :cols 100))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
               (%e2e-pty-write-line fd "printf '%s\\n' \"$R04_INTERACTIVE_MARKER\"")
               (expect (search (format nil "R04_INTERACTIVE_CALLER_OK~C~C" #\Return #\Newline)
                               (%e2e-pty-read-until fd (format nil "R04_INTERACTIVE_CALLER_OK~C~C" #\Return #\Newline))) :to-be-truthy)
               (%e2e-pty-write-line fd "exit")
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))

(it "G05 multiline navigation edits the earlier command under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes multiline editing under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (progn (sleep 0.3) (%e2e-pty-write-line fd (format nil "cd ~A; printf G05_%s READY" (namestring directory))) (expect (search "G05_READY" (%e2e-pty-read-until fd "G05_READY")) :to-be-truthy))
                 (loop for tail on (list "(progn" (string #\Newline) "(^touch G05_FIRST" (string #\Newline)
                                     ")" (string #\Newline) "(^touch G05_SECOND)"
                                     (esc-sequence "[A") (esc-sequence "[A") (esc-sequence "[F") "X"
                                     (esc-sequence "[B") (esc-sequence "[B") (esc-sequence "[F")
                                     (string #\Newline) ")" (string #\Newline)
                                     (string (code-char 3)) (esc-sequence "[H") (string (code-char 11))
                                     "echo G05_AFTER_$((1+1))" (string #\Newline))
                       for text = (first tail) do
                   (nshell.infrastructure.acl:pty-write fd text) (sleep 0.2)
                   (unless (null (rest tail))
                     (loop repeat 200
                           do (multiple-value-bind (chunk status detail)
                                  (%e2e-pty-read-available fd :timeout-usec 50000)
                                (declare (ignore chunk))
                                (case status
                                  (:data nil)
                                  (:timeout (return))
                                  (otherwise (error "PTY drain failed: ~A ~A" status detail))))
                           finally (error "PTY drain exceeded 200 reads"))))
                 (expect (search (format nil "G05_AFTER_2~C~C" #\Return #\Newline)
                                 (%e2e-pty-read-until fd (format nil "G05_AFTER_2~C~C" #\Return #\Newline))) :to-be-truthy)
                 (expect (probe-file (merge-pathnames "G05_FIRSTX" directory)) :to-be-truthy)
                 (expect (probe-file (merge-pathnames "G05_SECOND" directory)) :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(it "G09 balanced multiline input executes under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes multiline input under a PTY"
    (let ((program (%absolute-sbcl-executable)) (pty nil))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (unwind-protect
           (progn
             (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                       :environment (append '("G09_MESSAGE=G09_BALANCED" "G09_READY=G09_READY_MARKER") (%e2e-child-environment))
                                       :rows 24 :cols 100))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
               (sleep 0.3)
               (progn (nshell.infrastructure.acl:pty-write fd "(echo $G09_MESSAGE G09_SUB") (%e2e-pty-read-until fd "G09_SUB" :process-id (nshell.infrastructure.acl:pty-process-pid pty)) (nshell.infrastructure.acl:pty-write fd (string #\Newline)) (expect (search (format nil "> ~c[0m" #\Esc) (%e2e-pty-read-until fd (format nil "> ~c[0m" #\Esc))) :to-be-truthy) (nshell.infrastructure.acl:pty-write fd ")") (sleep 0.2) (nshell.infrastructure.acl:pty-write fd (string #\Newline)))
               (expect (search (format nil "G09_BALANCED G09_SUB~C~C" #\Return #\Newline)
                               (%e2e-pty-read-until fd (format nil "G09_BALANCED G09_SUB~C~C" #\Return #\Newline))) :to-be-truthy)
               (nshell.infrastructure.acl:pty-write fd (string (code-char 3))) (sleep 0.2)
               (%e2e-pty-write-line fd "echo $G09_READY")
               (expect (search "G09_READY_MARKER" (%e2e-pty-read-until fd "G09_READY_MARKER")) :to-be-truthy)
               (dolist (text (list (string (code-char 1)) (string (code-char 11))
                                   "(format t \"G09_AFTER_~d~%\" (+ 1 1))" (string #\Newline)))
                 (nshell.infrastructure.acl:pty-write fd text) (sleep 0.2))
               (expect (search "G09_AFTER_2" (%e2e-pty-read-until fd "G09_AFTER_2")) :to-be-truthy)
               (%e2e-pty-write-line fd "exit")
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))

(it "A08 ctrl-d and exit warn once for a live job under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "exits after a live job warning under a PTY"
    (dolist (exit-input (list (string (code-char 4)) (format nil "exit~%")))
      (host-kit:with-temporary-directory (directory)
        (let ((program (%absolute-sbcl-executable)) (pty nil)
              (pid-file (merge-pathnames "job-pid" directory)) (job-pid nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                            :environment (append (list (format nil "A08_PIDFILE=~A" (namestring pid-file)) "A08_SECONDS=30") (%e2e-child-environment))
                            :rows 24 :cols 100))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                   (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                   (sleep 0.3)
                   (%e2e-pty-write-line fd "sh -c 'printf %s \"$$\" > \"$A08_PIDFILE\"; exec sleep \"$A08_SECONDS\"' &")
                   (loop repeat 100 until job-pid do (%e2e-pty-read-available fd :timeout-usec 0) (when (probe-file pid-file) (setf job-pid (ignore-errors (with-open-file (stream pid-file) (parse-integer (read-line stream)))))) (unless job-pid (sleep 0.05)))
                   (expect job-pid :to-be-truthy)
                   (expect (> job-pid 1) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd exit-input)
                   (expect (search "there are active jobs" (%e2e-pty-read-until fd "there are active jobs")) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd exit-input)
                   (%assert-pty-child-exit pty)))
            (when (and job-pid (> job-pid 1))
              (ignore-errors (nshell.infrastructure.acl:kill-process (- job-pid) :sigterm)))
            (%terminate-pty-process pty)))))))

(it "G11 ctrl-l clears the terminal under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "launches real nshell under a PTY"
    (let ((program (%absolute-sbcl-executable)) (pty nil))
      (unless program (skip "requires an absolute SBCL runtime path"))
      (unwind-protect
           (progn
             (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :environment (cons "NSHELL_PROMPT=G11_PROMPT" (%e2e-child-environment)) :rows 24 :cols 100))
             (let* ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                    (pid (nshell.infrastructure.acl:pty-process-pid pty))
                    (clear (esc-sequence "[2J")))
               (%e2e-pty-await-ready fd pid)
               (%e2e-pty-write-line fd "echo G11_BEFORE_CLEAR")
               (%e2e-pty-read-until fd (format nil "G11_BEFORE_CLEAR~C~C" #\Return #\Newline) :process-id pid)
               (nshell.infrastructure.acl:pty-write fd (string (code-char 12)))
               (let ((output (%e2e-pty-read-until fd clear :process-id pid)))
                 (%e2e-pty-write-line fd "echo G11_2")
                 (setf output (concatenate 'string output
                                          (%e2e-pty-read-until fd (format nil "G11_2~C~C" #\Return #\Newline) :process-id pid)))
                 (let ((last-clear (search clear output :from-end t)))
                   (expect last-clear :to-be-truthy)
                   (when last-clear
                     (let ((after (subseq output (+ last-clear (length clear)))))
                       (expect (search "G11_BEFORE_CLEAR" after) :to-be-falsy)
                       (expect (search "G11_PROMPT" after) :to-be-truthy)
                       (expect (search (format nil "G11_2~C~C" #\Return #\Newline) after) :to-be-truthy)))))
               (%e2e-pty-write-line fd "exit")
               (%assert-pty-child-exit pty)))
        (%terminate-pty-process pty)))))

(it "C01 bracketed paste executes command under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "executes a pasted command under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (with-open-file (out (merge-pathnames "answer.txt" directory) :direction :output :if-exists :supersede)
          (write-line "SCENARIO_PTY_PASTE_OK" out))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
                 (%e2e-pty-await-ready fd (nshell.infrastructure.acl:pty-process-pid pty))
                 (%e2e-pty-write-line fd (format nil "cd ~A" (namestring directory)))
                 (sleep 0.3)
                 (%e2e-pty-read-available fd :timeout-usec 0)
                 (dolist (text (list (esc-sequence "[200~") "cat answer.txt" (esc-sequence "[201~") (string #\Newline)))
                   (nshell.infrastructure.acl:pty-write fd text) (sleep 0.12))
                 (expect (search "SCENARIO_PTY_PASTE_OK" (%e2e-pty-read-until fd "SCENARIO_PTY_PASTE_OK")) :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(it "G01 startup config binds keys under PTY"
  #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
  #+(or darwin linux)
  (skip-when-pty-unavailable "loads editing bindings under a PTY"
    (host-kit:with-temporary-directory (directory)
      (let* ((program (%absolute-sbcl-executable)) (pty nil)
             (config (merge-pathnames ".config/nshell/init.lisp" directory))
             (root (namestring (asdf:system-source-directory :nshell)))
             (args (append (list "--noinform" "--disable-debugger")
                           (%asdf-bootstrap-forms root)
                           (list "--eval" (%nshell-main-form '("--no-history")))))
             (environment (cons (format nil "HOME=~A" (namestring directory))
                                (remove-if (lambda (entry) (or (uiop:string-prefix-p "HOME=" entry)
                                                              (uiop:string-prefix-p "XDG_CONFIG_HOME=" entry)))
                                           (%e2e-child-environment)))))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (ensure-directories-exist config)
        (with-open-file (stream config :direction :output :if-exists :supersede)
          (write-line "bind alt-u upcase-word" stream))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program args :environment environment :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (dolist (input (list "echo g01bind" (esc-sequence "b") (esc-sequence "u") (string #\Newline)))
                   (nshell.infrastructure.acl:pty-write fd input))
                 (expect (search (format nil "G01BIND~C~C" #\Return #\Newline)
                                 (%e2e-pty-read-until fd (format nil "G01BIND~C~C" #\Return #\Newline) :process-id pid)) :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "e2e-agent-review"
  (it "s04-agent-requests-individual-approval"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "checks agent approvals under a real PTY"
      (skip-in-sandbox "runs /bin/sh and external touch"
        (host-kit:with-temporary-directory (directory)
          (let* ((program (%absolute-sbcl-executable))
                 (script (merge-pathnames "fixture-ai" directory))
                 (first-file (merge-pathnames "S04_FIRST" directory))
                 (second-file (merge-pathnames "S04_SECOND" directory))
                 (pty nil))
            (unless program (skip "requires an absolute SBCL runtime path"))
            (with-open-file (out script :direction :output :if-exists :supersede :if-does-not-exist :create)
              (%assistant-test-write-bootstrap-fixture out)
              (write-line "  request_count=$((request_count + 1))" out)
              (write-line "  case $request_count in" out)
              (write-line "    1) command='(^touch S04_FIRST)' ;;" out)
              (write-line "    2) command='(^touch S04_SECOND)' ;;" out)
              (write-line "    *) command='(^echo S04_THIRD)' ;;" out)
              (write-line "  esac" out)
              (write-line "  printf '%s\\n' \"{\\\"type\\\":\\\"result\\\",\\\"subtype\\\":\\\"success\\\",\\\"structured_output\\\":{\\\"command\\\":\\\"$command\\\"}}\" " out)
              (write-line "done" out))
            (sb-posix:chmod (namestring script) #o700)
            (unwind-protect
                 (progn
                   (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                             :rows 24 :cols 100
                                             :environment (append (list (format nil "NSHELL_AI_COMMAND=~A" script)
                                                                        "NSHELL_AI_MAX_STEPS=3")
                                                                  (%e2e-child-environment))))
                   (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                         (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                     (%e2e-pty-await-ready fd pid)
                     (%e2e-pty-write-line fd (format nil "cd ~A" directory))
                     (%e2e-pty-write-line fd "printf 'S04_CD_%s\\n' READY")
                     (%e2e-pty-read-until fd "S04_CD_READY" :process-id pid)
                     (%e2e-pty-write-line fd "agent \"run three steps\"")
                     (%e2e-pty-read-until fd "(^touch S04_FIRST)" :process-id pid)
                     (expect nil :to-be (probe-file first-file))
                     (expect nil :to-be (probe-file second-file))
                     (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                     (%e2e-pty-read-until fd "(^touch S04_SECOND)" :process-id pid)
                     (expect (probe-file first-file) :to-be-truthy)
                     (expect nil :to-be (probe-file second-file))
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 27)))
                     (%e2e-pty-read-until fd "(^echo S04_THIRD)" :process-id pid)
                     (expect nil :to-be (probe-file second-file))
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                     (%e2e-pty-write-line fd "printf 'S04_SHELL_%s\\n' ALIVE")
                     (%e2e-pty-read-until fd "S04_SHELL_ALIVE" :process-id pid)
                     (%e2e-pty-write-line fd "exit")
                     (%e2e-pty-read-until fd "Goodbye!" :process-id pid)
                     (%assert-pty-child-exit pty)))
              (%terminate-pty-process pty)))))))

  (it "s03-explanation-cancel-returns-to-shell"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "checks failure explanation under a real PTY"
      (skip-in-sandbox "runs /bin/sh sidecar fixture"
        (host-kit:with-temporary-directory (directory)
          (let ((program (%absolute-sbcl-executable))
                (script (merge-pathnames "fixture-ai" directory))
                (marker (merge-pathnames "S03_UNAPPROVED" directory))
                (pty nil))
            (unless program (skip "requires an absolute SBCL runtime path"))
            (with-open-file (out script :direction :output :if-exists :supersede :if-does-not-exist :create)
              (%assistant-test-write-bootstrap-fixture out)
              (write-line "  printf '%s\\n' '{\"type\":\"result\",\"subtype\":\"success\",\"explanation\":\"The last command was false; it exited with status 1.\",\"structured_output\":{\"next_steps\":[{\"command\":\"touch S03_UNAPPROVED\"}]}}'" out)
              (write-line "done" out))
            (sb-posix:chmod (namestring script) #o700)
            (unwind-protect
                 (progn
                   (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100
                                             :environment (append (list (format nil "NSHELL_AI_COMMAND=~A" script)
                                                                        "NSHELL_STATUS_LINE=on")
                                                                  (%e2e-child-environment))))
                   (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                         (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                     (%e2e-pty-await-ready fd pid)
                     (%e2e-pty-write-line fd (format nil "cd ~A" directory))
                     (%e2e-pty-write-line fd "false")
                     (let ((status-octets (string->octets "✗ 1")))
                       (%e2e-pty-read-until fd (octets->string status-octets (length status-octets))
                                            :process-id pid))
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 29)))
                     (%e2e-pty-read-until fd "touch S03_UNAPPROVED" :process-id pid)
                     (expect nil :to-be (probe-file marker))
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                     (%e2e-pty-write-line fd "printf 'S03_SHELL_%s\\n' ALIVE")
                     (%e2e-pty-read-until fd "S03_SHELL_ALIVE" :process-id pid)
                     (expect nil :to-be (probe-file marker))
                     (%e2e-pty-write-line fd "exit")
                     (%e2e-pty-read-until fd "Goodbye!" :process-id pid)
                     (%assert-pty-child-exit pty)))
              (%terminate-pty-process pty)))))))

  (it "s07-cancel-startup-and-submit-new-agent-request"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "checks agent restart under a real PTY"
      (skip-in-sandbox "runs /bin/sh sidecar fixture"
        (host-kit:with-temporary-directory (directory)
          (let ((program (%absolute-sbcl-executable))
                (script (merge-pathnames "fixture-ai" directory))
                (count (merge-pathnames "count" directory))
                (finished (merge-pathnames "finished" directory))
                (pty nil))
            (unless program (skip "requires an absolute SBCL runtime path"))
            (with-open-file (out script :direction :output :if-exists :supersede :if-does-not-exist :create)
              (write-line "#!/bin/sh" out)
              (write-line "if [ \"$1\" = \"--version\" ]; then" out)
              (format out "  if [ ! -f '~A' ]; then printf 1 > '~A'; sleep 3; printf finished > '~A'; fi~%" count count finished)
              (write-line "  printf '%s\\n' 'test-version'; exit 0" out)
              (write-line "fi" out)
              (write-line "while IFS= read -r line; do" out)
              (write-line "  case \"$line\" in" out)
              (write-line "    *'\"request_id\":\"nshell-bootstrap-interrupt\"'*) printf '%s\\n' '{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"nshell-bootstrap-interrupt\",\"response\":{\"still_queued\":[]}}}' '{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[]}}' '{\"type\":\"result\",\"subtype\":\"error_during_execution\",\"is_error\":true}'; continue ;;" out)
              (write-line "    *'\"content\":\"\"'*) printf '%s\\n' '{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[\"StructuredOutput\"],\"mcp_servers\":[]}'; continue ;;" out)
              (write-line "  esac" out)
              (write-line "  printf '%s\\n' '{\"type\":\"result\",\"subtype\":\"success\",\"structured_output\":{\"command\":\"(^touch S07_RECOVERED)\"}}'" out)
              (write-line "done" out))
            (sb-posix:chmod (namestring script) #o700)
            (unwind-protect
                 (progn
                   (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100
                                             :environment (append (list (format nil "NSHELL_AI_COMMAND=~A" script) "NSHELL_AI_MAX_STEPS=1") (%e2e-child-environment))))
                   (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                         (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                     (%e2e-pty-await-ready fd pid)
                     (%e2e-pty-write-line fd (format nil "cd ~A" directory))
                     (%e2e-pty-write-line fd "printf 'S07_CD_%s\\n' READY")
                     (%e2e-pty-read-until fd "S07_CD_READY" :process-id pid)
                     (%e2e-pty-write-line fd "agent \"first delayed startup\"")
                     (%e2e-pty-read-until fd "thinking" :process-id pid)
                     (let ((deadline (+ (get-internal-real-time) (* 10 internal-time-units-per-second))))
                       (loop until (or (probe-file count) (> (get-internal-real-time) deadline)) do (sleep 0.01)))
                     (expect (probe-file count) :to-be-truthy)
                     (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                     (%e2e-pty-read-until fd "agent: canceled" :process-id pid)
                     (%e2e-pty-write-line fd "agent \"request after cancellation\"")
                     (%e2e-pty-read-until fd "(^touch S07_RECOVERED)" :process-id pid)
                     (expect nil :to-be (probe-file (merge-pathnames "S07_RECOVERED" directory)))
                     (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                     (%e2e-pty-write-line fd "printf 'S07_SHELL_%s\\n' ALIVE")
                     (%e2e-pty-read-until fd "S07_SHELL_ALIVE" :process-id pid)
                     (expect (probe-file (merge-pathnames "S07_RECOVERED" directory)) :to-be-truthy)
                     (sleep 4)
                     (expect nil :to-be (probe-file finished))
                     (%e2e-pty-write-line fd "exit")
                     (%e2e-pty-read-until fd "Goodbye!" :process-id pid)
                     (%assert-pty-child-exit pty)))
              (%terminate-pty-process pty)))))))

  (it "s07-missing-sidecar-returns-to-shell"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "checks missing sidecar under a real PTY"
      (skip-in-sandbox "runs commands under a real PTY"
        (host-kit:with-temporary-directory (directory)
          (let ((program (%absolute-sbcl-executable))
                (pty nil))
            (unless program (skip "requires an absolute SBCL runtime path"))
            (unwind-protect
                 (progn
                   (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100
                                             :environment (cons (format nil "NSHELL_AI_COMMAND=~A"
                                                                        (merge-pathnames "no-such-sidecar" directory))
                                                                (%e2e-child-environment))))
                   (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                         (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                     (%e2e-pty-await-ready fd pid)
                     (%e2e-pty-write-line fd "agent \"try a command\"")
                     (let* ((message "agent: assistant sidecar version probe failed: COMMAND-NOT-FOUND")
                            (line (format nil "│ ~a~a │~c~c" message
                                          (make-string (- 96 (length message)) :initial-element #\Space)
                                          #\Return #\Newline))
                            (bytes (sb-ext:string-to-octets line :external-format :utf-8)))
                       (%e2e-pty-read-until fd (octets->string bytes (length bytes)) :process-id pid))
                     (%e2e-pty-write-line fd "printf 'S07_NORMAL_%s\\n' ALIVE")
                     (%e2e-pty-read-until fd "S07_NORMAL_ALIVE" :process-id pid)
                     (%e2e-pty-write-line fd "exit")
                     (%e2e-pty-read-until fd "Goodbye!" :process-id pid)
                     (%assert-pty-child-exit pty)))
              (%terminate-pty-process pty))))))))

(describe "PTY wait diagnostics"
  (it "reports the child's threads when a wait times out"
    #-(or darwin linux) (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "inspects a child under a real PTY"
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments) :rows 24 :cols 100))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (let ((message (handler-case
                                    (progn (%e2e-pty-read-until fd "NEVER_PRINTED" :timeout 0.5
                                                                                   :process-id pid)
                                           "")
                                  (error (condition) (princ-to-string condition)))))
                   (format t "~&~A~%" message)
                   (expect (search "timed out; child alive" message) :to-be-truthy)
                   (expect (search "threads: " message) :to-be-truthy)
                   #+linux
                   (let ((threads (subseq message (or (search "threads: " message) 0))))
                     (expect (search "(sleeping)" threads) :to-be-truthy)
                     (expect (search "not found" threads) :to-be-null))
                   (expect (search (princ-to-string pid) message
                                   :start2 (or (search "threads: " message) 0))
                           :to-be-truthy))))
          (%terminate-pty-process pty))))))

(defun %e2e-completion-environment (home)
  "The E2E child environment with HOME, the C locale and the test PATH.
It keeps NSHELL_ASDF_OUTPUT_DIR, so the child loads the runner's compiled files."
  (append (list "LANG=C" "LC_ALL=C"
                (format nil "PATH=~a" (%e2e-test-path))
                (format nil "HOME=~a" (namestring home)))
          (remove-if (lambda (entry)
                       (some (lambda (prefix) (uiop:string-prefix-p prefix entry))
                             '("LANG=" "LC_ALL=" "PATH=" "HOME=")))
                     (%e2e-child-environment))))

(describe "test runner output directory"
  (it "gets a new directory even when the random state repeats"
    (multiple-value-bind (stdout stderr code)
        (uiop:run-program
         (list (current-sbcl-executable) "--noinform" "--non-interactive" "--no-userinit"
               "--eval" (format nil "(load ~S)"
                                (namestring (asdf:system-relative-pathname
                                             :nshell "scripts/asdf-runtime.lisp")))
               "--eval" "(let ((state (sb-ext:seed-random-state 1)))
                           (flet ((root ()
                                    (sb-posix:unsetenv \"NSHELL_ASDF_OUTPUT_DIR\")
                                    (let ((*random-state* (make-random-state state)))
                                      (nshell-configure-writable-asdf-output))))
                             (let ((first (root)) (second (root)))
                               (format t \"same=~A~%\" (equal first second))
                               (ignore-errors (uiop:delete-empty-directory first))
                               (ignore-errors (uiop:delete-empty-directory second)))))")
         :output :string :error-output :string :ignore-error-status t)
      ;; ASDF may warn on stderr about the host's source registry.
      (declare (ignore stderr))
      (expect (search "same=NIL" stdout) :to-be-truthy)
      (expect code :to-equal 0))))

(describe "completion scenario replacements"
  (it "completes command names through main"
    (host-kit:with-temporary-directory (dir)
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main (list "--no-config" "--command" "complete -C \"ec\"")
                            :environment (%e2e-completion-environment dir))
        (expect (search "echo" stdout) :to-be-truthy)
        (expect stderr :to-equal "")
        (expect code :to-equal 0))))
  (it "updates symlink completion after its target changes kind"
    (host-kit:with-temporary-directory (dir)
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main
           (list "--no-config" "--command"
                 (format nil "cd ~a; mkdir target; touch target/swap; ln -s target/swap link_swap; complete -C 'cd link_swap'; rm target/swap; mkdir target/swap; complete -C 'cd link_swap'" (namestring dir)))
           :environment (%e2e-completion-environment dir))
        (expect 1 :to-equal (count "link_swap/" (uiop:split-string stdout :separator (list #\Newline)) :test #'string=))
        (expect stderr :to-equal "")
        (expect code :to-equal 0))))
  (it "completes bare file names through main"
    (host-kit:with-temporary-directory (dir)
      (dolist (name '("space name.txt" "日本語.txt" "ordinary.txt" ".hidden.txt" ".hidden-dir/item" "folder/item"))
        (let ((path (merge-pathnames name dir)))
          (ensure-directories-exist path)
          (with-open-file (out path :direction :output :if-does-not-exist :create)
            (write-string "fixture" out))))
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main
           (list "--no-config" "--command"
                 (format nil "cd ~a; ln -s ordinary.txt file-link.txt; ln -s folder directory-link; ln -s missing.txt broken-link; complete -C 'cat space'; complete -C 'cat 日'; complete -C 'cat o'; complete -C 'ls f'; complete -C 'cat file'; complete -C 'ls dir'; complete -C 'cat bro'; complete -C 'ls .'" (namestring dir)))
           :environment (%e2e-completion-environment dir))
        (dolist (name '("space name.txt" "日本語.txt" "ordinary.txt" "folder/" "file-link.txt" "directory-link/" "broken-link" ".hidden.txt" ".hidden-dir/"))
          (expect (member name (uiop:split-string stdout :separator '(#\Newline)) :test #'string=) :to-be-truthy))
        (expect stderr :to-equal "")
        (expect code :to-equal 0))))
  (it "completes file name variants through main"
    (host-kit:with-temporary-directory (dir)
      (dolist (name '("plain.txt" ".hidden.txt" "space name.txt" "café.txt"))
        (with-open-file (out (merge-pathnames name dir) :direction :output :if-does-not-exist :create)
          (write-string "fixture" out)))
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main
           (list "--no-config" "--command"
                 (format nil "cd ~a; ln -s plain.txt link.txt; complete -C \"cat plain\"; complete -C \"cat .\"; complete -C \"cat space\"; complete -C \"cat café\"; complete -C \"cat link\"" (namestring dir)))
           :environment (%e2e-completion-environment dir))
        (dolist (name '("plain.txt" ".hidden.txt" "space name.txt" "café.txt" "link.txt"))
          (expect (member name (uiop:split-string stdout :separator '(#\Newline)) :test #'string=) :to-be-truthy))
        (expect stderr :to-equal "")
        (expect code :to-equal 0))))
  (it "completes a directory of twenty thousand files through main"
    (:tags '(:slow))
    (host-kit:with-temporary-directory (dir)
      (dotimes (i 20000)
        (with-open-file (out (merge-pathnames (format nil "entry_~5,'0d.txt" i) dir)
                             :direction :output :if-does-not-exist :create)
          (write-string "fixture" out)))
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main
           (list "--no-config" "--command"
                 (format nil "cd ~a; complete -C 'cat ./entry_'" (namestring dir)))
           :environment (%e2e-completion-environment dir))
        (expect (member "./entry_19999.txt" (uiop:split-string stdout :separator '(#\Newline)) :test #'string=) :to-be-truthy)
        (expect stderr :to-equal "")
        (expect code :to-equal 0))
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main
           (list "--no-config" "--command"
                 (format nil "cd ~a; complete -C 'cat entry_19999'; echo J12_COMPLETION_READY" (namestring dir)))
           :environment (%e2e-completion-environment dir))
        (expect (member "entry_19999.txt" (uiop:split-string stdout :separator '(#\Newline)) :test #'string=) :to-be-truthy)
        (expect (member "J12_COMPLETION_READY" (uiop:split-string stdout :separator '(#\Newline)) :test #'string=) :to-be-truthy)
        (expect stderr :to-equal "")
        (expect code :to-equal 0)))))

(describe "unknown completion cancellation on a real terminal"
  (it "executes the next command after immediate completion cancellation"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "cancels unknown completion on a real terminal"
      (let ((program (%absolute-sbcl-executable))
            (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn
                          program (%nshell-main-pty-arguments)
                          :environment (cons "SCENARIO_VALUE=J17_IMMEDIATE_ECHO_RESPONDED"
                                             (%e2e-child-environment))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty))
                     (drawn (format nil "scenario-unknown-tool~c[0m " #\Escape)))
                 (%e2e-pty-await-ready fd pid)
                 (nshell.infrastructure.acl:pty-write fd "scenario-unknown-tool ")
                 (%e2e-pty-read-until fd drawn :process-id pid)
                 (nshell.infrastructure.acl:pty-write fd (string #\Tab))
                 (%e2e-pty-read-until fd drawn :process-id pid)
                 (nshell.infrastructure.acl:pty-write
                  fd (concatenate (quote string) (string (code-char 3))
                                  (format nil "echo \"$SCENARIO_VALUE\"~%")))
                 (expect (search "J17_IMMEDIATE_ECHO_RESPONDED"
                                 (%e2e-pty-read-until fd "J17_IMMEDIATE_ECHO_RESPONDED" :timeout 10.0 :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (expect (list pid :exited 0)
                         :to-equal (%wait-pty-child-exit pty :attempts 200 :delay 0.05))))
          (%terminate-pty-process pty))))))
(describe "fish-completion-search selected Enter under PTY"
  (it "accepts the list selection without executing until the next Enter"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "accepts a completion selection before execution"
      (host-kit:with-temporary-directory (directory)
        (let ((program (%absolute-sbcl-executable)) (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (host-kit:write-file-string "" (merge-pathnames "alpha" directory))
          (host-kit:write-file-string "" (merge-pathnames "alpine" directory))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn program (%nshell-main-pty-arguments)
                                            :environment (%e2e-child-environment) :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd (format nil "cd ~S; echo F_PTY_READY_$((1+1))" (namestring directory)))
                   (expect (search (format nil "F_PTY_READY_2~c~c" #\Return #\Newline)
                                   (%e2e-pty-read-until fd (format nil "F_PTY_READY_2~c~c" #\Return #\Newline) :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (format nil "echo F_EXECUTED >> result; echo a~c" #\Tab))
                   (expect (search "alpha" (%e2e-pty-read-until fd "alpha" :process-id pid :strip-sgr t)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (format nil "~c~c; echo F_AFTER >> result; echo F_PTY_FINISH_$((1+1))~c" #\Tab #\Return #\Return))
                   (expect (search (format nil "F_PTY_FINISH_2~c~c" #\Return #\Newline)
                                   (%e2e-pty-read-until fd (format nil "F_PTY_FINISH_2~c~c" #\Return #\Newline) :process-id pid)) :to-be-truthy)
                   (expect (format nil "F_EXECUTED~%F_AFTER~%") :to-equal (uiop:read-file-string (merge-pathnames "result" directory)))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))
(describe "e2e-function-directory-scenario-tests"
  (it "P03 autoloads a function and continues interactive input"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (home)
        (let* ((program (%absolute-sbcl-executable))
               (root (namestring (asdf:system-source-directory :nshell)))
               (arguments (append (list "--noinform" "--disable-debugger")
                                  (%asdf-bootstrap-forms root)
                                  (list "--eval" (%nshell-main-form '("--no-history")))))
               (function-file (merge-pathnames ".config/nshell/functions/p03_greet.nsh" home))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist function-file)
          (with-open-file (stream function-file :direction :output :if-exists :supersede)
            (write-line "(defun p03_greet () (echo P03_FUNCTION_DIRECTORY_OK))" stream))
          (unwind-protect
               (progn
                 (setf pty
                       (%e2e-pty-spawn
                        program arguments
                        :environment
                        (append (list (format nil "HOME=~a" (namestring home))
                                      "PATH=/usr/bin:/bin" "NSHELL_PROMPT=P03> "
                                      "SCENARIO_MARKER=P03_AFTER_2")
                                (remove-if (lambda (entry)
                                             (or (uiop:string-prefix-p "HOME=" entry)
                                                 (uiop:string-prefix-p "PATH=" entry)))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "p03_greet")
                   (expect (search (format nil "P03_FUNCTION_DIRECTORY_OK~c~c" #\Return #\Newline)
                                   (%e2e-pty-read-until fd (format nil "P03_FUNCTION_DIRECTORY_OK~c~c" #\Return #\Newline) :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "echo $SCENARIO_MARKER")
                   (expect (search "P03_AFTER_2"
                                   (%e2e-pty-read-until fd "P03_AFTER_2" :process-id pid))
                           :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 4)))
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))
(describe "e2e-xdg-init-scenario-tests"
  (it "P01 loads XDG init before interactive evaluation"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (home)
        (let* ((program (%absolute-sbcl-executable))
               (root (namestring (asdf:system-source-directory :nshell)))
               (arguments (append (list "--noinform" "--disable-debugger")
                                  (%asdf-bootstrap-forms root)
                                  (list "--eval" (%nshell-main-form '("--no-history")))))
               (config-dir (merge-pathnames ".config/" home))
               (init-file (merge-pathnames "nshell/init.lisp" config-dir))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist init-file)
          (with-open-file (stream init-file :direction :output :if-exists :supersede)
            (write-line "(format t \"P01_XDG_INIT_OK~%\")" stream))
          (unwind-protect
               (progn
                 (setf pty
                       (%e2e-pty-spawn
                        program arguments
                        :environment
                        (append (list (format nil "HOME=~a" (namestring home))
                                      (format nil "XDG_CONFIG_HOME=~a" (namestring config-dir))
                                      "PATH=/usr/bin:/bin" "NSHELL_PROMPT=P01> "
                                      "SCENARIO_MARKER=P01_SYNC_17")
                                (remove-if (lambda (entry)
                                             (or (uiop:string-prefix-p "HOME=" entry)
                                                 (uiop:string-prefix-p "PATH=" entry)))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (let ((startup (%e2e-pty-read-until fd "P01> " :timeout +e2e-pty-cold-start-timeout+ :process-id pid)))
                     (expect (search (format nil "P01_XDG_INIT_OK~c~c" #\Return #\Newline) startup) :to-be-truthy))
                   (%e2e-pty-write-line fd "(format t \"~d~%\" (* 6 7))")
                   (%e2e-pty-write-line fd "echo $SCENARIO_MARKER")
                   (let ((output (%e2e-pty-read-until fd "P01_SYNC_17" :process-id pid)))
                     (expect (search (format nil "42~c~c" #\Return #\Newline) output)
                             :to-be-truthy))
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 4)))
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))
(describe "e2e-config-order-scenario-tests"
  (it "applies a status-line setting exported from conf.d"
    (:tags '(:ui2-conf-pty))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "checks the interactive conf.d environment"
      (host-kit:with-temporary-directory (home)
        (let* ((program (%absolute-sbcl-executable))
               (root (namestring (asdf:system-source-directory :nshell)))
               (arguments (append (list "--noinform" "--disable-debugger")
                                  (%asdf-bootstrap-forms root)
                                  (list "--eval" (%nshell-main-form '("--no-history")))))
               (config-dir (merge-pathnames ".config/" home))
               (config-file (merge-pathnames "nshell/conf.d/ui.lisp" config-dir))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist config-file)
          (with-open-file (stream config-file :direction :output :if-exists :supersede)
            (write-line "(export \"NSHELL_STATUS_LINE=off\")" stream)
            (write-line "(export \"NSHELL_PROMPT=UI2CONF> \")" stream)
            (write-line "(export \"NSHELL_RIGHT_PROMPT=\")" stream))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program arguments :rows 24 :cols 100
                            :environment
                            (append (list (format nil "HOME=~a" (namestring home))
                                          (format nil "XDG_CONFIG_HOME=~a" (namestring config-dir))
                                          "NSHELL_STATUS_LINE=on")
                                    (remove-if
                                     (lambda (entry)
                                       (or (uiop:string-prefix-p "HOME=" entry)
                                           (uiop:string-prefix-p "XDG_CONFIG_HOME=" entry)
                                           (uiop:string-prefix-p "NSHELL_STATUS_LINE=" entry)))
                                     (%e2e-child-environment)))))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-read-until fd "UI2CONF> " :timeout +e2e-pty-cold-start-timeout+ :process-id pid)
                   (%e2e-pty-write-line fd "printf 'UI2_CONF_%s\\n' READY")
                   (let ((output (%e2e-pty-read-until fd "UI2_CONF_READY" :process-id pid)))
                     (expect (search "jobs 0" output) :to-be-null))
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 4)))
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty))))))
  (it "P02 sources init and conf.d in order before input"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (home)
        (let* ((program (%absolute-sbcl-executable))
               (root (namestring (asdf:system-source-directory :nshell)))
               (arguments (append (list "--noinform" "--disable-debugger")
                                  (%asdf-bootstrap-forms root)
                                  (list "--eval" (%nshell-main-form '("--no-history")))))
               (config-dir (merge-pathnames ".config/" home))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (dolist (entry '(("nshell/init.lisp" . "echo P02_INIT_OK")
                           ("nshell/conf.d/20-second.lisp" . "echo P02_SECOND_OK")
                           ("nshell/conf.d/10-first.lisp" . "echo P02_FIRST_OK")))
            (let ((file (merge-pathnames (car entry) config-dir)))
              (ensure-directories-exist file)
              (with-open-file (stream file :direction :output :if-exists :supersede)
                (write-line (cdr entry) stream))))
          (unwind-protect
               (progn
                 (setf pty
                       (%e2e-pty-spawn
                        program arguments
                        :environment
                        (append (list (format nil "HOME=~a" (namestring home))
                                      (format nil "XDG_CONFIG_HOME=~a" (namestring config-dir))
                                      "PATH=/usr/bin:/bin" "NSHELL_PROMPT=P02> "
                                      "SCENARIO_MARKER=P02_PROMPT_READY")
                                (remove-if (lambda (entry)
                                             (or (uiop:string-prefix-p "HOME=" entry)
                                                 (uiop:string-prefix-p "PATH=" entry)))
                                           (%e2e-child-environment)))
                        :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (let* ((startup (%e2e-pty-read-until fd "P02> " :timeout +e2e-pty-cold-start-timeout+ :process-id pid))
                          (init (search (format nil "P02_INIT_OK~c~c" #\Return #\Newline) startup))
                          (first (search (format nil "P02_FIRST_OK~c~c" #\Return #\Newline) startup))
                          (second (search (format nil "P02_SECOND_OK~c~c" #\Return #\Newline) startup)))
                     (expect (and init first second (< init first second)) :to-be-truthy))
                   (%e2e-pty-write-line fd "echo $SCENARIO_MARKER")
                   (expect (search "P02_PROMPT_READY"
                                   (%e2e-pty-read-until fd "P02_PROMPT_READY" :process-id pid))
                           :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 4)))
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))
(describe "e2e-abbreviation-scenario-tests"
  (it "P04 executes an abbreviation in an interactive PTY"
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
                      (append '("NSHELL_PROMPT=P04> " "SCENARIO_MARKER=P04_ABBR_OK")
                              (%e2e-child-environment))
                      :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "abbr -a -p command p04 'echo $SCENARIO_MARKER'")
                 (%e2e-pty-write-line fd "p04")
                 (expect (search "P04_ABBR_OK" (%e2e-pty-read-until fd "P04_ABBR_OK" :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(describe "e2e-bind-scenario-tests"
  (it "P06 ctrl-k clears a command in a PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let ((saved (nshell.infrastructure.acl:current-working-directory))
              (program (%absolute-sbcl-executable))
              (arguments (%nshell-main-pty-arguments))
              (target (merge-pathnames "p06_should_not_run" dir))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (uiop:chdir dir)
                 (setf pty
                       (%e2e-pty-spawn
                        program arguments
                        :environment
                        (append '("NSHELL_PROMPT=P06> " "SCENARIO_BOOTSTRAP=P06_BIND_READY"
                                  "SCENARIO_MARKER=P06_BIND_OK")
                                (%e2e-child-environment))
                        :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "bind ctrl-k clear-input")
                   (%e2e-pty-write-line fd "echo $SCENARIO_BOOTSTRAP")
                   (expect (search "P06_BIND_READY" (%e2e-pty-read-until fd "P06_BIND_READY" :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd "touch p06_should_not_run")
                   (expect (search "p06_should_not_run" (%e2e-pty-read-until fd "p06_should_not_run" :process-id pid)) :to-be-truthy)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 11)))
                   (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                   (%e2e-pty-write-line fd "echo $SCENARIO_MARKER")
                   (expect (search "P06_BIND_OK" (%e2e-pty-read-until fd "P06_BIND_OK" :process-id pid)) :to-be-truthy)
                   (%e2e-pty-write-line fd "touch p06_control")
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)
                   (expect (probe-file target) :to-be-null)
                   (expect (probe-file (merge-pathnames "p06_control" dir)) :to-be-truthy)))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))
(describe "e2e-bound-command-tests"
  (it "starts in vi insert mode by default"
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
                          (cons "NSHELL_PROMPT={vi-mode} S5_VI_READY> "
                                (remove-if (lambda (entry)
                                             (or (uiop:string-prefix-p "NSHELL_VI_MODE=" entry)
                                                 (uiop:string-prefix-p "NSHELL_PROMPT=" entry)))
                                           (%e2e-child-environment)))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (expect (search "[I]" (%e2e-pty-read-until fd "S5_VI_READY" :process-id pid))
                         :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty)))))

  (it "a bound command changes the directory shown by the prompt"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let ((saved (nshell.infrastructure.acl:current-working-directory))
              (program (%absolute-sbcl-executable))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist (merge-pathnames "s5_bind_target/" dir))
          (unwind-protect
               (progn
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment (append '("NSHELL_PROMPT=S5_PROMPT {path}> ")
                                                 (%e2e-child-environment))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "bind ctrl-o 'cd s5_bind_target'")
                   (%e2e-pty-write-line fd "bind ctrl-o")
                   (%e2e-pty-read-until fd "--command cd s5_bind_target" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 15)))
                   (expect (search "s5_bind_target"
                                   (handler-case
                                       (%e2e-pty-read-until fd "s5_bind_target" :process-id pid)
                                     (error (condition) (error "bound key: ~a" condition))))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "pwd")
                   (expect (search "s5_bind_target"
                                   (handler-case
                                       (%e2e-pty-read-until fd "s5_bind_target" :process-id pid)
                                     (error (condition) (error "pwd: ~a" condition))))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))
(describe "e2e-fish-integration-tests"
  (it "yazi y runs with a terminal and adopts its exit directory"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let* ((program (%absolute-sbcl-executable))
               (tool (merge-pathnames "yazi" dir))
               (target (merge-pathnames "s5_yazi_target/" dir))
               (saved (nshell.infrastructure.acl:current-working-directory))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist target)
          (with-open-file (stream tool :direction :output :if-exists :supersede)
            (format stream "#!~a~%" (%resolve-real-external-executable "sh"))
            (write-line "[ -t 0 ] && [ -t 1 ] || exit 2" stream)
            (write-line "case \"$2\" in --cwd-file=*) out=${2#--cwd-file=} ;; *) exit 3 ;; esac" stream)
            (write-line "case \"$1\" in nul) printf '%s\\0' \"$S5_YAZI_TARGET\" ;; plain) printf '%s' \"$S5_YAZI_TARGET\" ;; newline) printf '%s\\n' \"$S5_YAZI_TARGET\" ;; *) exit 4 ;; esac > \"$out\"" stream)
            (write-line "printf '%s\\n' S5_YAZI_LAUNCHED" stream))
          (sb-posix:chmod (namestring tool) #o700)
          (unwind-protect
               (progn
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (append (list (format nil "PATH=~a:/usr/bin:/bin" (namestring dir))
                                          (format nil "S5_YAZI_TARGET=~a" (namestring target))
                                          "NSHELL_PROMPT=S5_YAZI_PROMPT> ")
                                    (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (dolist (encoding '("nul" "plain" "newline"))
                     (%e2e-pty-write-line fd (format nil "y ~a" encoding))
                     (%e2e-pty-read-until fd "S5_YAZI_LAUNCHED" :process-id pid)
                     (%e2e-pty-write-line fd "printf 'S5_YAZI_PWD:%s\\n' \"$PWD\"")
                     (let ((marker (format nil "S5_YAZI_PWD:~a" (string-right-trim "/" (namestring target)))))
                       (expect (search marker (%e2e-pty-read-until fd marker :process-id pid)) :to-be-truthy))
                     (%e2e-pty-write-line fd "cd .."))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)
            (uiop:chdir saved))))))

  (it "fzf inserts a selected file and changes directory with alt-c"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let* ((program (%absolute-sbcl-executable))
               (tool (merge-pathnames "fzf" dir))
               (file (merge-pathnames "s5_fzf_file" dir))
               (target (merge-pathnames "s5_fzf_target/" dir))
               (saved (nshell.infrastructure.acl:current-working-directory))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist target)
          (with-open-file (stream file :direction :output :if-exists :supersede)
            (write-line "S5_FZF_CONTENT" stream))
          (with-open-file (stream tool :direction :output :if-exists :supersede)
            (format stream "#!~a~%" (%resolve-real-external-executable "sh"))
            (write-line "printf '%s\\0' \"$S5_FZF_OUTPUT\"" stream))
          (sb-posix:chmod (namestring tool) #o700)
          (unwind-protect
               (progn
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (append (list (format nil "PATH=~a:/usr/bin:/bin" (namestring dir))
                                          "S5_FZF_OUTPUT=s5_fzf_file"
                                          "NSHELL_PROMPT=S5_FZF_PROMPT> ")
                                    (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "bind ctrl-t fzf-file; echo S5_BIND_$((1+1))")
                   (%e2e-pty-read-until fd "S5_BIND_2" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd "cat ")
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 20)))
                   (%e2e-pty-read-until fd "s5_fzf_file" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (string #\Newline))
                   (expect (search "S5_FZF_CONTENT"
                                   (%e2e-pty-read-until fd "S5_FZF_CONTENT" :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd (format nil "set -x S5_FZF_OUTPUT ~a" (namestring target)))
                   (%e2e-pty-write-line fd "printf 'S5_FZF_%s\\n' SET")
                   (%e2e-pty-read-until fd "S5_FZF_SET" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (coerce (list (code-char 27) #\c) 'string))
                   (%e2e-pty-write-line fd "pwd")
                   (expect (search (string-right-trim "/" (namestring target))
                                   (%e2e-pty-read-until fd (string-right-trim "/" (namestring target))
                                                        :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)
            (uiop:chdir saved))))))

  (it "zoxide records directory changes and z selects a directory"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let* ((program (%absolute-sbcl-executable))
               (tool (merge-pathnames "zoxide" dir))
               (log (merge-pathnames "zoxide-log" dir))
               (target (merge-pathnames "s5_zoxide_target/" dir))
               (saved (nshell.infrastructure.acl:current-working-directory))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist target)
          (with-open-file (stream tool :direction :output :if-exists :supersede)
            (format stream "#!~a~%" (%resolve-real-external-executable "sh"))
            (write-line "case \"$1\" in" stream)
            (write-line "  add) printf '%s\\n' \"$2\" >> \"$S5_ZOXIDE_LOG\" ;;" stream)
            (write-line "  query) printf '%s\\n' \"$S5_ZOXIDE_TARGET\" ;;" stream)
            (write-line "  *) exit 1 ;;" stream)
            (write-line "esac" stream))
          (sb-posix:chmod (namestring tool) #o700)
          (unwind-protect
               (progn
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (append (list (format nil "PATH=~a:/usr/bin:/bin" (namestring dir))
                                          (format nil "S5_ZOXIDE_LOG=~a" (namestring log))
                                          (format nil "S5_ZOXIDE_TARGET=~a" (namestring target))
                                          "NSHELL_PROMPT=S5_ZOXIDE_PROMPT> ")
                                    (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "z target")
                   (%e2e-pty-write-line fd "pwd")
                   (expect (search "s5_zoxide_target"
                                   (%e2e-pty-read-until fd "s5_zoxide_target" :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)
                   (expect (probe-file log) :to-be-truthy)
                   (expect (search "s5_zoxide_target" (uiop:read-file-string log)) :to-be-truthy)))
            (%terminate-pty-process pty)
            (uiop:chdir saved))))))
  (it "direnv exports its JSON environment at the prompt"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let* ((program (%absolute-sbcl-executable))
               (tool (merge-pathnames "direnv" dir))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream tool :direction :output :if-exists :supersede)
            (format stream "#!~a~%" (%resolve-real-external-executable "sh"))
            (write-line "[ \"$1\" = export ] && [ \"$2\" = json ] || exit 1" stream)
            (write-line "printf '%s\\n' '{\"S5_DIRENV_VALUE\":\"S5_DIRENV_LOADED\"}'" stream))
          (sb-posix:chmod (namestring tool) #o700)
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program (%nshell-main-pty-arguments)
                            :environment
                            (append (list (format nil "PATH=~a:/usr/bin:/bin" (namestring dir))
                                          "NSHELL_PROMPT=S5_DIRENV_PROMPT> ")
                                    (remove-if (lambda (entry) (uiop:string-prefix-p "PATH=" entry))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "echo $S5_DIRENV_VALUE")
                   (expect (search "S5_DIRENV_LOADED"
                                   (%e2e-pty-read-until fd "S5_DIRENV_LOADED" :process-id pid))
                           :to-be-truthy)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))
(describe "e2e-p08-prompt-scenario-tests"
  (it "P08 renders the expanded prompt in a PTY"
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
                          :environment (append '("NSHELL_PROMPT=P08> "
                                                 "SCENARIO_MARKER=P08_CUSTOM_PROMPT_OK")
                                               (%e2e-child-environment))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "prompt left \"$SCENARIO_MARKER\"")
                 (expect (search "P08_CUSTOM_PROMPT_OK" (%e2e-pty-read-until fd "P08_CUSTOM_PROMPT_OK" :process-id pid)) :to-be-truthy)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(describe "e2e-p11-config-error-scenario-tests"
  (it "P11 recovers from config error in a PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (home)
        (let* ((program (%absolute-sbcl-executable))
               (root (namestring (asdf:system-source-directory :nshell)))
               (arguments (append (list "--noinform" "--disable-debugger")
                                  (%asdf-bootstrap-forms root)
                                  (list "--eval" (%nshell-main-form '("--no-history")))))
               (config-dir (merge-pathnames ".config/" home))
               (init-file (merge-pathnames "nshell/init.lisp" config-dir))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (ensure-directories-exist init-file)
          (with-open-file (stream init-file :direction :output :if-exists :supersede)
            (write-line "(format t \"P11_CONFIG_LOADED~%\")" stream)
            (write-line "(nshell-p11-missing-command)" stream))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program arguments
                            :environment
                            (append (list (format nil "HOME=~a" (namestring home))
                                          (format nil "XDG_CONFIG_HOME=~a" (namestring config-dir))
                                          "PATH=/usr/bin:/bin" "NSHELL_PROMPT=P11> ")
                                    (remove-if (lambda (entry)
                                                 (or (uiop:string-prefix-p "HOME=" entry)
                                                     (uiop:string-prefix-p "PATH=" entry)))
                                               (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (let ((startup (%e2e-pty-read-until fd "P11> " :timeout +e2e-pty-cold-start-timeout+ :process-id pid)))
                     (expect (search "P11_CONFIG_LOADED" startup) :to-be-truthy)
                     (expect (search (namestring init-file) startup) :to-be-truthy))
                   (%e2e-pty-write-line fd "(format t \"~d~%\" (* 6 7))")
                   (%e2e-pty-write-line fd "echo P11_SYNC_$((9+8))")
                   (let ((output (%e2e-pty-read-until fd "P11_SYNC_17" :process-id pid)))
                     (expect (search (format nil "42~c~c" #\Return #\Newline) output) :to-be-truthy))
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)))))))
(describe "e2e-k03-redirection-scenario-tests"
  (it "K03 redirects and reads a relative file in a PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let ((saved (nshell.infrastructure.acl:current-working-directory))
              (program (%absolute-sbcl-executable))
              (arguments (%nshell-main-pty-arguments))
              (target (merge-pathnames "redirected.txt" dir))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn
                            program arguments
                            :environment (append '("PATH=/usr/bin:/bin" "LANG=C" "LC_ALL=C" "NSHELL_PROMPT=K03> ")
                                                 (remove-if (lambda (entry) (or (uiop:string-prefix-p "PATH=" entry)
                                                                             (uiop:string-prefix-p "LANG=" entry)
                                                                             (uiop:string-prefix-p "LC_ALL=" entry)))
                                                            (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (let ((output (%e2e-pty-read-until fd "K03> " :timeout +e2e-pty-cold-start-timeout+ :process-id pid))
                         (status nil))
                     (%e2e-pty-write-line fd "echo K03_$((1+1)) > redirected.txt")
                     (%e2e-pty-write-line fd "cat redirected.txt")
                     (setf output (concatenate 'string output
                                               (%e2e-pty-read-until fd (format nil "K03_2~c~c" #\Return #\Newline) :process-id pid)))
                     (expect (probe-file target) :to-be-truthy)
                     (expect "K03_2" :to-equal (read-test-file-line target))
                     (%e2e-pty-write-line fd "exit")
                     (loop with deadline = (+ (get-internal-real-time)
                                              (* 10 internal-time-units-per-second))
                           while (< (get-internal-real-time) deadline)
                           do (multiple-value-bind (chunk kind) (%e2e-pty-read-available fd :timeout-usec 50000)
                                (when (eq kind :data) (setf output (concatenate 'string output chunk)))
                                (unless (member kind '(:data :timeout)) (sleep 0.05)))
                              (setf status (multiple-value-list (nshell.infrastructure.acl:wait-job pid :nohang t)))
                           when (member (second status) '(:exited :signaled :no-child)) do (return))
                     (loop for chunk = (%e2e-pty-read-available fd :timeout-usec 0)
                           while chunk do (setf output (concatenate 'string output chunk)))
                     (unless (equal (list pid :exited 0) status)
                       (format *error-output* "~&K03 status: ~s; output tail: ~s~%"
                               status (subseq output (max 0 (- (length output) 1000)))))
                     (expect (list pid :exited 0) :to-equal status)
                     (expect (search "command not found" output) :to-be-null)
                     (expect (search "redirection target" output) :to-be-null))))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))
(describe "e2e-k04-continuation-scenario-tests"
  (it "K04 cancels an incomplete form and executes the next command"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (dir)
        (let ((saved (nshell.infrastructure.acl:current-working-directory))
              (program (%absolute-sbcl-executable))
              (arguments (%nshell-main-pty-arguments))
              (target (merge-pathnames "K04_SHOULD_NOT_EXIST" dir))
              (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (unwind-protect
               (progn
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn
                            program arguments
                            :environment (append '("PATH=/usr/bin:/bin" "LANG=C" "LC_ALL=C" "TERM=xterm-256color"
                                                   "NSHELL_PROMPT=K04_READY " "NSHELL_RIGHT_PROMPT={time}")
                                                 (remove-if (lambda (entry)
                                                              (or (uiop:string-prefix-p "PATH=" entry)
                                                                  (uiop:string-prefix-p "TERM=" entry)
                                                                  (uiop:string-prefix-p "LANG=" entry)
                                                                  (uiop:string-prefix-p "LC_ALL=" entry)))
                                                            (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "(touch K04_SHOULD_NOT_EXIST")
                   (%e2e-pty-read-until fd "> " :process-id pid)
                   (%e2e-pty-read-available fd :timeout-usec 0)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (%e2e-pty-read-until fd "K04_READY " :process-id pid)
                   (%e2e-pty-write-line fd "printf K04_AFTER_%s RECOVERED")
                   (%e2e-pty-read-until fd "K04_AFTER_RECOVERED" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 4)))
                   (%assert-pty-child-exit pty)
                   (expect (probe-file target) :to-be-null)))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))
(describe "e2e-o07-restart-scenario-tests"
  (it "O07 continues from the restart menu in a PTY"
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
                 (uiop:chdir dir)
                 (setf pty (%e2e-pty-spawn
                            program arguments
                            :environment (append '("PATH=/usr/bin:/bin" "LANG=C" "LC_ALL=C" "TERM=xterm-256color"
                                                   "NSHELL_PROMPT=O07> " "SCENARIO_MARKER=O07_RESTART_CONTINUED_2")
                                                 (remove-if (lambda (entry)
                                                              (or (uiop:string-prefix-p "PATH=" entry)
                                                                  (uiop:string-prefix-p "TERM=" entry)
                                                                  (uiop:string-prefix-p "LANG=" entry)
                                                                  (uiop:string-prefix-p "LC_ALL=" entry)))
                                                            (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "(defun o07_fail () (^cat missing-o07-file))")
                   (%e2e-pty-write-line fd "(o07_fail)")
                   (%e2e-pty-read-until fd "Ignore and continue" :process-id pid)
                   (%e2e-pty-write-line fd "1")
                   (%e2e-pty-write-line fd "echo $SCENARIO_MARKER")
                   (%e2e-pty-read-until fd "O07_RESTART_CONTINUED_2" :process-id pid)
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 4)))
                   (%assert-pty-child-exit pty)))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))
(describe "e2e-q02-recursion-scenario-tests"
  (it "Q02 recovers from bounded recursion in a PTY"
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
                          :environment (append '("PATH=/usr/bin:/bin" "LANG=C" "LC_ALL=C" "TERM=xterm-256color" "NSHELL_PROMPT=Q02> ")
                                               (remove-if (lambda (entry)
                                                            (or (uiop:string-prefix-p "PATH=" entry)
                                                                (uiop:string-prefix-p "TERM=" entry)
                                                                  (uiop:string-prefix-p "LANG=" entry)
                                                                  (uiop:string-prefix-p "LC_ALL=" entry)))
                                                          (%e2e-child-environment)))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (let ((output (%e2e-pty-read-until fd "Q02> " :timeout +e2e-pty-cold-start-timeout+ :process-id pid))
                       (status nil))
                   (%e2e-pty-write-line fd "(define-shell-function q02_recurse () (q02_recurse))")
                   (%e2e-pty-write-line fd "q02_recurse")
                   (setf output (concatenate 'string output (%e2e-pty-read-until fd "recursion" :process-id pid)))
                   (%e2e-pty-write-line fd "echo Q02_AFTER_$((1+1))")
                   (setf output (concatenate 'string output (%e2e-pty-read-until fd "Q02_AFTER_2" :process-id pid)))
                   (%e2e-pty-write-line fd "exit")
                   (multiple-value-bind (tail exit-status) (%e2e-pty-collect-until-exit fd pid)
                     (setf output (concatenate 'string output tail)
                           status exit-status))
                   (expect (list pid :exited 0) :to-equal status)
                   (expect (search "Backtrace" output) :to-be-null)
                   (expect (search "#S(" output) :to-be-null))))
          (%terminate-pty-process pty))))))
(describe "e2e-q04-completion-scenario-tests"
  (it "Q04 cancels completion and runs the next command in a PTY"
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
                          :environment (append '("PATH=/usr/bin:/bin" "LANG=C" "LC_ALL=C" "TERM=xterm-256color" "NSHELL_PROMPT=Q04> "
                                                 "SCENARIO_MARKER=Q04_AFTER_CTRL_C_OK" "SCENARIO_PRIME=Q04_READY")
                                               (remove-if (lambda (entry)
                                                            (or (uiop:string-prefix-p "PATH=" entry)
                                                                (uiop:string-prefix-p "TERM=" entry)
                                                                  (uiop:string-prefix-p "LANG=" entry)
                                                                  (uiop:string-prefix-p "LC_ALL=" entry)))
                                                          (%e2e-child-environment)))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "printf Q04_READY_$((1+1))")
                 (let* ((ready "Q04_READY_2")
                        (osc-b (format nil "~c]133;B~c\\" #\Escape #\Escape))
                        (output (%e2e-pty-read-until fd ready :process-id pid)))
                   (unless (search osc-b output :start2 (+ (search ready output) (length ready)))
                     (%e2e-pty-read-until fd osc-b :process-id pid)))
                 (nshell.infrastructure.acl:pty-write fd "ec")
                 (nshell.infrastructure.acl:pty-write fd (string (code-char 9)))
                 (%e2e-pty-read-until fd "echo" :process-id pid)
                 (%e2e-pty-read-available fd :timeout-usec 0)
                 (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                 (let* ((osc-a (format nil "~c]133;A~c\\" #\Escape #\Escape))
                        (output (%e2e-pty-read-until fd osc-a :process-id pid)))
                   (unless (search "Q04> " output :start2 (+ (search osc-a output) (length osc-a)))
                     (%e2e-pty-read-until fd "Q04> " :process-id pid)))
                 (%e2e-pty-write-line fd "printf Q04_AFTER_CTRL_C_$((1+1))")
                 (%e2e-pty-read-until fd "Q04_AFTER_CTRL_C_2" :process-id pid)
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))
(describe "e2e-q08-normal-key-scenario-tests"
  (it "Q08 handles Ctrl-F and executes the next command in a PTY"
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
                          :environment (append '("PATH=/usr/bin:/bin" "LANG=C" "LC_ALL=C" "TERM=xterm-256color" "NSHELL_PROMPT=Q08-normal> "
                                                 "Q08_NORMAL_MARKER=Q08_NORMAL_OK")
                                               (remove-if (lambda (entry)
                                                            (or (uiop:string-prefix-p "PATH=" entry)
                                                                (uiop:string-prefix-p "TERM=" entry)
                                                                  (uiop:string-prefix-p "LANG=" entry)
                                                                  (uiop:string-prefix-p "LC_ALL=" entry)))
                                                          (%e2e-child-environment)))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (let ((output (%e2e-pty-read-until fd "Q08-normal> " :timeout +e2e-pty-cold-start-timeout+ :process-id pid))
                       (status nil))
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 6)))
                   (nshell.infrastructure.acl:pty-write fd "xo")
                   (nshell.infrastructure.acl:pty-write fd (esc-sequence "[H"))
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 6)))
                   (nshell.infrastructure.acl:pty-write fd "y")
                   (setf output (concatenate 'string output (%e2e-pty-read-until fd "xyo" :process-id pid)))
                   (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                   (%e2e-pty-write-line fd "echo $Q08_NORMAL_MARKER")
                   (setf output (concatenate 'string output (%e2e-pty-read-until fd "Q08_NORMAL_OK" :process-id pid)))
                   (%e2e-pty-write-line fd "exit")
                   (multiple-value-bind (tail exit-status) (%e2e-pty-collect-until-exit fd pid)
                     (setf output (concatenate 'string output tail)
                           status exit-status))
                   (expect (list pid :exited 0) :to-equal status)
                   (dolist (text '("input processing failed; input was preserved" "Q08_TEST_CONDITION" "Backtrace" "#S("))
                     (expect (search text output) :to-be-null)))))
          (%terminate-pty-process pty))))))
(describe "e2e-t05-legacy-history-load-scenario-tests"
  (it "T05 searches imported legacy history in a PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (home)
        (let* ((program (%absolute-sbcl-executable))
               (root (namestring (asdf:system-source-directory :nshell)))
               (arguments (append (list "--noinform" "--disable-debugger") (%asdf-bootstrap-forms root)
                                  (list "--eval" (%nshell-main-form '("--no-config")))))
               (legacy (merge-pathnames ".nshell_history" home))
               (destination (merge-pathnames ".local/share/nshell/history" home))
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream legacy :direction :output :if-exists :supersede)
            (write-string (format nil "# nshell-history-v2 28~%echo T05_HISTORY_IMPORTED_OK~%") stream))
          (unwind-protect
               (progn
                 (setf pty (%e2e-pty-spawn
                            program arguments
                            :environment (append (list (format nil "HOME=~a" (namestring home))
                                                       "PATH=/usr/bin:/bin" "LANG=C" "LC_ALL=C" "TERM=xterm-256color"
                                                       "NSHELL_PROMPT=T05> " "SCENARIO_MARKER=T05_HISTORY_IMPORTED_OK")
                                                 (remove-if (lambda (entry)
                                                              (or (uiop:string-prefix-p "HOME=" entry)
                                                                  (uiop:string-prefix-p "PATH=" entry)
                                                                  (uiop:string-prefix-p "TERM=" entry)
                                                                  (uiop:string-prefix-p "LANG=" entry)
                                                                  (uiop:string-prefix-p "LC_ALL=" entry)))
                                                            (%e2e-child-environment)))
                            :rows 24 :cols 80))
                 (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                       (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                   (%e2e-pty-await-ready fd pid)
                   (%e2e-pty-write-line fd "history search --contains imported")
                   (%e2e-pty-read-until fd "echo T05_HISTORY_IMPORTED_OK" :process-id pid)
                   (%e2e-pty-write-line fd "exit")
                   (%assert-pty-child-exit pty)
                   (expect (search "T05_HISTORY_IMPORTED_OK" (host-kit:read-file-string destination)) :to-be-truthy)))
            (%terminate-pty-process pty)))))))
(describe "e2e-t05-history-idempotent-scenario-tests"
  (it "T05 imports legacy history once across two PTY sessions"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (host-kit:with-temporary-directory (home)
        (let* ((saved (nshell.infrastructure.acl:current-working-directory))
               (program (%absolute-sbcl-executable))
               (root (namestring (asdf:system-source-directory :nshell)))
               (arguments (append (list "--noinform" "--disable-debugger") (%asdf-bootstrap-forms root)
                                  (list "--eval" (%nshell-main-form '("--no-config")))))
               (legacy (merge-pathnames ".nshell_history" home))
               (destination (merge-pathnames ".local/share/nshell/history" home))
               (legacy-text (format nil "# nshell-history-v2 28~%echo T05_HISTORY_IMPORTED_OK~%"))
               (search-label-octets (string->octets "search:"))
               (search-label (octets->string search-label-octets (length search-label-octets)))
               (first-history nil)
               (pty nil))
          (unless program (skip "requires an absolute SBCL runtime path"))
          (with-open-file (stream legacy :direction :output :if-exists :supersede) (write-string legacy-text stream))
          (unwind-protect
               (progn
                 (uiop:chdir home)
                 (loop for session in '(1 2)
                       for prompt in '("T05-A> " "T05-B> ")
                       do (setf pty (%e2e-pty-spawn
                                    program arguments
                                    :environment (append (list (format nil "HOME=~a" (namestring home))
                                                               (format nil "NSHELL_PROMPT=~a" prompt)
                                                               "PATH=/usr/bin:/bin" "TERM=xterm-256color" "LANG=C" "LC_ALL=C"
                                                               "SCENARIO_DONE=T05_SESSION_DONE")
                                                         (remove-if (lambda (entry)
                                                                      (or (uiop:string-prefix-p "HOME=" entry)
                                                                          (uiop:string-prefix-p "PATH=" entry)
                                                                          (uiop:string-prefix-p "TERM=" entry)
                                                                          (uiop:string-prefix-p "LANG=" entry)
                                                                          (uiop:string-prefix-p "LC_ALL=" entry)))
                                                                    (%e2e-child-environment)))
                                    :rows 24 :cols 80))
                          (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                                (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                            (%e2e-pty-read-until fd prompt :timeout +e2e-pty-cold-start-timeout+ :process-id pid)
                            (when (= session 1)
                              (nshell.infrastructure.acl:pty-write fd (string (code-char 18)))
                              (%e2e-pty-read-until fd search-label :process-id pid)
                              (nshell.infrastructure.acl:pty-write fd "T05_")
                              (%e2e-pty-read-search-result fd "T05_" "echo T05_HISTORY_IMPORTED_OK" pid)
                              (nshell.infrastructure.acl:pty-write fd (string (code-char 3)))
                              (nshell.infrastructure.acl:pty-write fd (string (code-char 21)))
                              (nshell.infrastructure.acl:pty-write fd (string (code-char 11)))
                              (%e2e-pty-write-line fd "sh -c 'needle=\"echo T05_\"; needle=\"${needle}HISTORY_IMPORTED_OK\"; grep -F -c \"$needle\" \"$HOME/.local/share/nshell/history\" | grep -Fx 1 && printf \"%s%s\" T05_IMPORT_ APPEARS_ONCE'")
                              (%e2e-pty-read-until fd "T05_IMPORT_APPEARS_ONCE" :process-id pid))
                            (%e2e-pty-write-line fd "echo \"$SCENARIO_DONE\"")
                            (%e2e-pty-read-until fd "T05_SESSION_DONE" :process-id pid)
                            (%e2e-pty-write-line fd "exit")
                            (%assert-pty-child-exit pty))
                          (%terminate-pty-process pty)
                          (setf pty nil)
                          (with-open-file (stream destination :element-type '(unsigned-byte 8))
                            (let ((bytes (make-array (file-length stream) :element-type '(unsigned-byte 8))))
                              (read-sequence bytes stream)
                              (if (= session 1)
                                  (setf first-history bytes)
                                  (expect (and (<= (length first-history) (length bytes))
                                               (not (mismatch first-history bytes :end2 (length first-history))))
                                          :to-be-truthy)))))
                 (expect legacy-text :to-equal (host-kit:read-file-string legacy))
                 (expect 1 :to-equal (with-open-file (stream destination)
                                       (loop for line = (read-line stream nil nil) while line count (search "echo T05_HISTORY_IMPORTED_OK" line)))))
            (%terminate-pty-process pty)
            (uiop:chdir saved)))))))

(describe "e2e-l03-prompt-segments-scenario-tests"
  (it "L03 renders status prompt segments and preserves failure status"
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
                          :environment (append (list "NSHELL_PROMPT=L03> "
                                                     "TEST_PROMPT_FORMAT=STATUS_{status}_EXIT_{exit}_DURATION_{duration}_JOBS_{jobs}")
                                               (%e2e-child-environment))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (%e2e-pty-write-line fd "prompt left \"$TEST_PROMPT_FORMAT\"; echo L03_$((1+1))")
                 (let* ((output (%e2e-pty-read-until fd "L03_2" :process-id pid :strip-sgr t))
                        (prompt (%e2e-pty-read-until fd "JOBS_" :process-id pid
                                                     :strip-sgr t :initial-output output)))
                   (dolist (marker (list "STATUS_" "EXIT_" "DURATION_" "JOBS_"))
                     (expect (search marker prompt) :to-be-truthy)))
                 (%e2e-pty-write-line fd "false")
                 (let* ((output (%e2e-pty-read-until fd "EXIT_[1" :process-id pid :strip-sgr t))
                        (tail (%e2e-pty-read-until fd "JOBS_" :process-id pid :strip-sgr t
                                                  :initial-output (subseq output (search "EXIT_[1" output :from-end t))))
                        (prompt (concatenate 'string output tail)))
                   (dolist (marker (list "STATUS_" "EXIT_[1" "DURATION_" "JOBS_"))
                     (expect (search marker prompt) :to-be-truthy)))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty 1)))
          (%terminate-pty-process pty))))))
