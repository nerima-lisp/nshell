(in-package #:nshell/test)

(defparameter +nshell-runtime-dependencies+
  '(:cl-prolog-kit :cl-parser-kit :cl-cli
    :cl-tty-kit
    :cl-history-kit :cl-host-kit
    :cl-concurrent-kit :cl-codec-kit :cl-date-kit :cl-json-kit :cl-regex-kit
    :cl-deflate-kit :cl-hpack-codec-kit :cl-http-kit :cl-http-kit/client
    :cl-http-kit/http2 :cl-http-kit/network :cl-http-message-kit :cl-ollama-kit
    :cl-resilience-kit :cl-sse-kit)
  "ASDF systems whose source directories a fresh nshell subprocess needs.
The list is the transitive runtime closure of nshell, expressed explicitly
because subprocess bootstrap does not inherit the parent's registry.")

(defun %asdf-output-translation-bootstrap-form ()
  "Return a child form that shares the runner's compiled ASDF artifacts."
  "(let ((root (uiop:getenv \"NSHELL_ASDF_OUTPUT_DIR\")))
     (when root
       (asdf:initialize-output-translations
        (list :output-translations
              (list t (merge-pathnames \"**/*.*\"
                                        (uiop:ensure-directory-pathname root)))
              :ignore-inherited-configuration))))")

(defun %nshell-child-load-arguments ()
  "Return SBCL arguments that load nshell in a fresh child and then exit."
  (append (list "--noinform" "--non-interactive"
                "--eval" "(require :asdf)"
                "--eval" (%asdf-output-translation-bootstrap-form))
          (loop for system in (cons :nshell +nshell-runtime-dependencies+)
                collect "--eval"
                collect (format nil "(pushnew (truename ~S) asdf:*central-registry* :test #'equal)"
                                (namestring (asdf:system-source-directory system))))
          (list "--eval" "(asdf:load-system :nshell)")))

(defun %report-compiled-artifacts (stream)
  "List the size and name of every fasl shared with child processes on STREAM."
  (let ((root (host-kit:getenv "NSHELL_ASDF_OUTPUT_DIR")))
    (when (and root (string/= root ""))
      (let ((directory (host-kit:ensure-directory-pathname root)))
        (dolist (path (directory (merge-pathnames "**/*.fasl" directory)
                                 :resolve-symlinks nil))
          (format stream "~&FASL ~D ~A~%"
                  (sb-posix:stat-size (sb-posix:stat path))
                  (enough-namestring path directory)))))))

(defun ensure-nshell-child-loads ()
  "Signal one error with the child's stderr unless a fresh SBCL can load nshell.
The child is started once and inherits this process's environment."
  (let ((result
          (handler-case
              (host-kit:run-program (current-sbcl-executable)
                                    (%nshell-child-load-arguments)
                                    :directory (asdf:system-source-directory :nshell)
                                    :timeout 120)
            (host-kit:process-timeout (condition)
              (host-kit:process-timeout-result condition)))))
    (unless (and (eql (host-kit:process-result-exit-code result) 0)
                 (not (host-kit:process-result-timed-out-p result)))
      (when (host-kit:getenv "CI")
        (%report-compiled-artifacts *error-output*))
      (error "A child SBCL could not load nshell, so no test was run.~@
              exit code: ~A, signal: ~A, timed out: ~A~@
              stderr:~%~A"
             (host-kit:process-result-exit-code result)
             (host-kit:process-result-signal result)
             (host-kit:process-result-timed-out-p result)
             (host-kit:process-result-stderr result)))))

(defparameter +e2e-child-environment-names+
  '("HOME" "LANG" "LC_ALL" "LC_CTYPE" "LC_MESSAGES" "LC_MONETARY"
    "LC_NUMERIC" "LC_TIME" "LOGNAME" "PATH" "SHELL" "TMPDIR"
    "USER" "NSHELL_ASDF_OUTPUT_DIR")
  "Stable host values needed by real-process E2E tests.

Do not pass the test runner's ASDF/SBCL, nshell, or tool-specific environment
through an E2E child process. Those values describe the runner rather than the
shell under test and can change startup, source lookup, or persistent state.
TERM is pinned for all E2E children, including batch processes, so startup does
not depend on the test runner's TERM.")

(defun %e2e-child-environment ()
  "Return the deliberately small environment used by E2E child processes."
  (let ((allowed (make-hash-table :test #'equal))
        (temporary (namestring (host-kit:temporary-directory))))
    (dolist (name +e2e-child-environment-names+)
      (setf (gethash name allowed) t))
    (append (list (format nil "HOME=~A" temporary)
                  (format nil "XDG_CACHE_HOME=~A" temporary)
                  "TERM=xterm-256color")
            (remove-if
             (lambda (entry)
               (let ((separator (position #\= entry)))
                 (or (and separator
                          (member (subseq entry 0 separator)
                                  '("HOME" "XDG_CACHE_HOME" "TERM")
                                  :test #'string=))
                     (not (and separator
                               (gethash (subseq entry 0 separator) allowed))))))
             (nshell.infrastructure.acl:current-environment-entries)))))

(defun %e2e-pty-spawn (program args &rest keys)
  "Spawn an E2E PTY without inheriting the test runner's environment."
  (let ((environment (or (getf keys :environment)
                         (%e2e-child-environment))))
    (remf keys :environment)
    (apply #'nshell.infrastructure.acl:pty-spawn
           program args :environment environment keys)))
