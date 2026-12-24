(in-package #:nshell/test)

(defconstant +fish-accept-rows+ 12)
(defconstant +fish-accept-columns+ 80)

(defun %fish-accept-screen (drive)
  "Run DRIVE against a fresh shell and return every row the terminal showed,
scrollback first. DRIVE receives SEND, RUN and AWAIT functions."
  (host-kit:with-temporary-directory (home)
    (let ((program (%absolute-sbcl-executable))
          (pty nil)
          (output ""))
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
                    :rows +fish-accept-rows+ :cols +fish-accept-columns+))
             (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty)))
               (setf output (%e2e-pty-await-startup
                             fd (nshell.infrastructure.acl:pty-process-pid pty)))
               (labels ((settle ()
                          ;; Read until half a second passes with no output;
                          ;; the read count bounds a shell that never stops.
                          (loop with quiet = 0
                                repeat 600
                                while (< quiet 5)
                                do (multiple-value-bind (chunk state)
                                       (%e2e-pty-read-available fd :timeout-usec 100000)
                                     (if (eq state :data)
                                         (setf quiet 0
                                               output (concatenate 'string output chunk))
                                         (incf quiet)))))
                        (send (text &optional expected)
                          (let ((start (length output)))
                            (nshell.infrastructure.acl:pty-write fd text)
                            (when expected
                              (setf output
                                    (concatenate
                                     'string (subseq output 0 start)
                                     (%e2e-pty-read-until
                                      fd expected
                                      :initial-output (subseq output start)))))
                            (settle)))
                        (run (line)
                          (let ((start (length output)))
                            (nshell.infrastructure.acl:pty-write
                             fd (format nil "~A~C" line #\Return))
                            (setf output
                                  (concatenate
                                   'string (subseq output 0 start)
                                   (%e2e-pty-read-until
                                    fd (%shared-e2e-wire "⏎")
                                    :initial-output (subseq output start))))
                            (settle))))
                 ;; Startup is detected before the first prompt is drawn, and
                 ;; RUN must not take that prompt's marker for its own.
                 (settle)
                 (funcall drive #'send #'run))))
        (%terminate-pty-process pty))
      (%screen-replay
       (sb-ext:octets-to-string
        (map '(vector (unsigned-byte 8)) #'char-code output)
        :external-format '(:utf-8 :replacement #\?))
       +fish-accept-columns+
       +fish-accept-rows+))))

(defmacro %fish-accept-it (name &body body)
  `(it ,name
     #-(or darwin linux)
     (skip "PTY tests are only supported on Darwin and Linux")
     #+(or darwin linux)
     (skip-when-pty-unavailable ,name ,@body)))

(describe "e2e-fish-accept"
  (%fish-accept-it "leaves only the typed text on an accepted line"
    (let ((rows (%fish-accept-screen
                 (lambda (send run)
                   (funcall run "echo hello world")
                   (funcall send "echo he")
                   (funcall send (string #\Return))))))
      (expect (find "SCR> echo he" rows :test #'string=) :to-be-truthy)
      (expect (count "SCR> echo hello world" rows :test #'string=) :to-be 1)))

  (%fish-accept-it "recalls a line that only contains the typed text"
    (let ((rows (%fish-accept-screen
                 (lambda (send run)
                   (funcall run "echo two banana")
                   (funcall send "banana")
                   (funcall send (format nil "~C[A" #\Escape))))))
      (expect (count "SCR> echo two banana" rows :test #'string=) :to-be 2)))

  (%fish-accept-it "leaves no search panel behind at the bottom of the screen"
    (dolist (finish (list (string #\Escape)
                          (string #\Return)
                          (format nil "~C[C~C" #\Escape #\Return)))
      (let ((rows (%fish-accept-screen
                   (lambda (send run)
                     (dotimes (index 6)
                       (funcall run (format nil "echo item~D" index)))
                     (funcall send (string (code-char 18)))
                     (dolist (key '("i" "t" "e" "m"))
                       (funcall send key))
                     (funcall send finish)))))
        (expect (find-if (lambda (row) (search "search:" row)) rows)
                :to-be-null)
        (expect (<= (count-if (lambda (row) (uiop:string-prefix-p "SCR>" row)) rows)
                    8)
                :to-be-truthy))))

  (%fish-accept-it "lists commands for Tab on an empty line and closes back to it"
    (flet ((listed-p (rows)
             (find-if (lambda (row) (search "abbr" row)) rows)))
      (let ((rows (%fish-accept-screen
                   (lambda (send run)
                     (declare (ignore run))
                     (funcall send (string #\Tab) "abbr")))))
        (expect (listed-p rows) :to-be-truthy)
        (expect (find "SCR>" rows :test #'string=) :to-be-truthy))
      (dolist (finish (list (string #\Escape) (string (code-char 18))))
        (let ((rows (%fish-accept-screen
                     (lambda (send run)
                       (funcall send (string #\Tab) "abbr")
                       (funcall send finish)
                       (funcall run "echo closed")))))
          (expect (listed-p rows) :to-be-null)
          (expect (find "SCR> echo closed" rows :test #'string=) :to-be-truthy))))))
