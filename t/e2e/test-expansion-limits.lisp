;;; Inputs that exhausted the heap of the delivered executable. Each runs in its
;;; own NSHELL_BIN process, so a regression cannot take the test process down.
(in-package #:nshell/test)

(describe "expansion limits"
  (it-each (("printf '%999999999d' 1"
             "printf: width and precision add more than 10000000 characters")
            ("echo $((1<<999999999))"
             "shift result longer than 16777216 bits"))
      "~a fails within a second with the limit it exceeds" (input message)
    (let ((binary (%json-golden-binary)))
      (host-kit:with-temporary-directory (work)
        (let* ((start (get-internal-real-time))
               (result (host-kit:run-program
                        binary (list "--command" input)
                        :directory work
                        :environment (list (format nil "HOME=~a" (%json-golden-native work))
                                           "NSHELL_AI_COMMAND=/nonexistent")
                        :timeout 30))
               (seconds (/ (- (get-internal-real-time) start)
                           internal-time-units-per-second))
               (output (concatenate 'string
                                    (host-kit:process-result-stdout result)
                                    (host-kit:process-result-stderr result))))
          (expect (/= 0 (host-kit:process-result-exit-code result)) :to-be-truthy)
          (expect (search message output) :to-be-truthy)
          (expect (search "eap exhausted" output) :to-be-falsy)
          (expect (< seconds 1) :to-be-truthy))))))
