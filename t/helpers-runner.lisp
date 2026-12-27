;;; Test-harness helpers: environment probes, skip macros, and the entry point.
;;;
;;; This file holds no tests.  It is loaded before every suite so the skip
;;; macros below are available while the suites are being read.
;;; Tests for src/main.lisp live in t/main-test.lisp.

(in-package #:nshell/test)

(defun %report-host-operation-reason (condition stream)
  "Print the failure that HOST-KIT wrapped in CONDITION, with assertion values."
  (let ((reason (host-kit:host-operation-failed-reason condition)))
    (format stream "~&HOST-OPERATION-FAILED reason: ~A" reason)
    (when (typep reason 'cl-weave:assertion-failure)
      (cl-weave::report-assertion-detail (cl-weave::failure-detail reason) stream))
    (terpri stream)
    (finish-output stream)))

(cl-weave:around-each (next)
  "Isolate subprocess exports and the fzf probe result, and report failures wrapped by HOST-KIT.
The handler declines, so the runner still receives the original condition."
  (let ((nshell.infrastructure.acl:*exported-environment* nil)
        (nshell.presentation::*fzf-available-p* nil)
        (output *standard-output*)
        (diagnostics *error-output*))
    (handler-bind ((sb-sys:interactive-interrupt
                    (lambda (condition)
                      (declare (ignore condition))
                      (format diagnostics "~&Test interrupted; backtrace:~%")
                      (sb-debug:print-backtrace :stream diagnostics :count 100)
                      (finish-output diagnostics)
                      (sb-ext:exit :code 1 :abort t)))
                   (host-kit:host-operation-failed
                    (lambda (condition)
                       (%report-host-operation-reason condition output))))
      (funcall next))))

(defun in-hermetic-sandbox-p ()
  "True in hermetic Nix builds, not in impure nix develop shells.
Real OS process and PTY integration tests are skipped only when the surrounding
environment is expected to hide facilities such as /bin/sh, /bin/cat, or PTYs."
  (and (not (string= (or (host-kit:getenv "NSHELL_TEST_PTY") "") "1"))
       (host-kit:getenv "NIX_BUILD_TOP")
       (not (string= (or (host-kit:getenv "IN_NIX_SHELL") "")
                     "impure"))))

(defmacro skip-in-sandbox (reason &body body)
  "Run BODY only when not in a hermetic sandbox; otherwise skip with REASON."
  `(if (in-hermetic-sandbox-p)
       (skip (format nil "~a (skipped in hermetic sandbox)" ,reason))
       (progn ,@body)))

(defparameter *pty-availability* :unknown
  "Cached result of the process-local PTY availability probe.")

(defun pty-available-p ()
  "Return true when this process can open and close a PTY pair."
  (case *pty-availability*
    (:available t)
    (:unavailable nil)
    (otherwise
     (multiple-value-bind (master slave slave-name)
         (handler-case (nshell.infrastructure.acl:open-pty)
           (sb-posix:syscall-error (condition)
             (if (member (sb-posix:syscall-errno condition)
                         (list sb-posix:eacces sb-posix:eperm sb-posix:enoent
                               sb-posix:enodev sb-posix:enxio sb-posix:enosys))
                 (progn
                   (setf *pty-availability* :unavailable)
                   (return-from pty-available-p nil))
                 (error condition))))
       (declare (ignore slave-name))
       (nshell.infrastructure.acl:pty-close master slave)
       (setf *pty-availability* :available)
       t))))

(defmacro skip-when-pty-unavailable (reason &body body)
  "Run BODY only when a usable PTY is available outside a hermetic sandbox."
  `(cond
     ((in-hermetic-sandbox-p)
      (skip (format nil "~a (skipped in hermetic sandbox)" ,reason)))
     ((not (pty-available-p))
      (if (and (host-kit:getenv "CI")
               (string= (or (host-kit:getenv "NSHELL_TEST_PTY") "") "1"))
          (error "~a (PTY unavailable in CI)" ,reason)
          (skip (format nil "~a (skipped in sandbox/unavailable PTY)" ,reason))))
     (t (progn ,@body))))

(defmacro skip-when-pty-round-trip-unreliable (reason &body body)
  "Run BODY only where raw PTY master/slave round-trip I/O is reliable.

Reading bytes straight back through a PTY depends on the terminal line
discipline. The hermetic Nix sandbox cannot provide this integration
facility, but the non-sandboxed CI job is required to exercise it."
  `(cond
     ((in-hermetic-sandbox-p)
      (skip (format nil "~a (skipped in hermetic sandbox)" ,reason)))
     ((not (pty-available-p))
      (if (host-kit:getenv "CI")
          (error "~a (PTY unavailable in CI)" ,reason)
          (skip (format nil "~a (unavailable PTY)" ,reason))))
     (t
      (progn ,@body))))

(defun %make-test-progress-reporter (stream)
  "Return a cl-weave attempt observer that writes one flushed DONE line to STREAM.
The time is measured since the previous attempt completed, so it is the
duration of the attempt only while tests run one at a time."
  (let ((previous (get-internal-real-time)))
    (lambda (path assertion-count)
      (declare (ignore assertion-count))
      (let ((now (get-internal-real-time)))
        (fresh-line *error-output*)
        (finish-output *error-output*)
        (format stream "~&DONE ~,3Fs ~{~A~^ > ~}~%"
                (/ (- now previous) internal-time-units-per-second)
                path)
        (finish-output stream)
        (setf previous now)))))

(progn
  (defun %call-with-test-progress (run)
    (let* ((name (quote cl-weave::run-test-case/internal))
           (original (symbol-function name))
           (output *standard-output*))
      (unwind-protect
           (progn
             (setf (symbol-function name)
                   (lambda (suite test)
                     (let ((path (cl-weave::test-path suite test)))
                       (format output "~&START ~{~A~^ > ~}~%" path)
                       (finish-output output)
                       (unwind-protect
                            (funcall original suite test)
                          (sb-sys:enable-interrupt
                           sb-unix:sigint (function sb-unix::sigint-handler))))))
             (funcall run))
        (setf (symbol-function name) original))))
  (defun run-tests (&key exclude-tags) "Run selected nshell tests through cl-weave.

Runs single-threaded: many suites share process-global state (mock command
tables, abbreviation/alias/history registries, shared mutable registries), so
concurrent execution would race.  This mirrors how the FiveAM suite ran.
Each test has a bounded execution time so a hung subprocess is reported as a
test failure instead of blocking the entire verification indefinitely.
Only the nshell/test system starts children that load nshell, so the run stops
before its first test when such a child cannot start."
    (%call-with-test-progress
     (lambda ()
       (let ((discovery-stream (make-string-output-stream)))
         (let* ((plan (cl-weave:list-tests :reporter :sexp
                                           :stream discovery-stream
                                           :exclude-tags exclude-tags))
                (selected-count (length plan)))
           (unless (plusp selected-count)
             (error "nshell test discovery selected no tests"))
           (when (asdf:component-loaded-p "nshell/test")
             (ensure-nshell-child-loads))
           (let ((passed-p (run-all :reporter :spec
                                    :exclude-tags exclude-tags
                                    :max-workers 1
                                    :timeout-ms 120000
                                    :on-test-attempt-complete
                                    (%make-test-progress-reporter *standard-output*))))
             (format t "~&NSHELL_TESTS selected=~D passed=~A~%"
                     selected-count
                     passed-p)
             (finish-output)
             (values passed-p selected-count))))))))
