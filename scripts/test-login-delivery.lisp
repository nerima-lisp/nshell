(require :asdf)
(load "scripts/asdf-runtime.lisp")
(nshell-configure-writable-asdf-output)
(progn (asdf:load-asd (truename "nshell.asd")) (asdf:load-system "nshell/test"))

(let* ((pty-p (string= (or (uiop:getenv "NSHELL_TEST_PTY") "") "1"))
       (stream (make-string-output-stream))
       (events (cl-weave:run (cl-weave:root-suite)
                             :reporter :spec
                             :stream stream
                             :include-tags (if pty-p
                                               (quote (:login-delivery :login-delivery-pty))
                                               (quote (:login-delivery)))
                             :max-workers 1
                             :timeout-ms 120000))
       (report (get-output-stream-string stream))
       (count (if pty-p 2 1)))
  (write-string report)
  (unless (and (cl-weave:results-status events)
               (search (format nil "~D passed, 0 skipped, 0 todo, 0 failed, 0 errored, ~D total"
                               count count)
                       report))
    (error "Delivery tests did not all run and pass.")))
