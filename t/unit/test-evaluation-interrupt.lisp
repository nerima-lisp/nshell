(in-package #:nshell/test)

(defmacro with-fresh-interrupt-state (&body body)
  `(let ((nshell.infrastructure.acl::*interrupt-requests* (list 0))
         (nshell.infrastructure.acl::*interrupt-requests-seen-by-repl* 0))
     ,@body))

(defun %checked-loop (iterations)
  (nshell.infrastructure.acl:call-with-evaluation-scope
   (lambda ()
     (dotimes (i iterations :completed)
       (nshell.infrastructure.acl:check-evaluation-interrupt)))
   (lambda (signal) (list :interrupted signal))))

(describe "evaluation-interrupt-tests"
  (it "a request after the last check does not stop the next scope"
    (with-fresh-interrupt-state
      (expect :completed :to-equal
              (nshell.infrastructure.acl:call-with-evaluation-scope
               (lambda ()
                 (nshell.infrastructure.acl:request-evaluation-interrupt)
                 :completed)
               (lambda (signal) signal)))
      (expect :completed :to-equal (%checked-loop 3))))

  (it "a request made before the scope stops it once"
    (with-fresh-interrupt-state
      (nshell.infrastructure.acl:request-evaluation-interrupt)
      (expect (list :interrupted sb-unix:sigint) :to-equal (%checked-loop 3))
      (expect :completed :to-equal (%checked-loop 3))))

  (it "a thread without a scope neither leaves nor consumes a request"
    (with-fresh-interrupt-state
      (nshell.infrastructure.acl:request-evaluation-interrupt)
      (let ((requests nshell.infrastructure.acl::*interrupt-requests*))
        (sb-thread:join-thread
         (sb-thread:make-thread
          (lambda ()
            (let ((nshell.infrastructure.acl::*interrupt-requests* requests))
              (nshell.infrastructure.acl:check-evaluation-interrupt))))))
      (expect 0 :to-equal
              nshell.infrastructure.acl::*interrupt-requests-seen-by-repl*)
      (expect (list :interrupted sb-unix:sigint) :to-equal (%checked-loop 3))))

  (it "handlers for condition and t do not stop the unwinding"
    (with-fresh-interrupt-state
      (nshell.infrastructure.acl:request-evaluation-interrupt)
      (expect :interrupted :to-equal
              (nshell.infrastructure.acl:call-with-evaluation-scope
               (lambda ()
                 (handler-case
                     (handler-case (nshell.infrastructure.acl:check-evaluation-interrupt)
                       (condition () :swallowed))
                   (t () :swallowed))
                 :completed)
               (lambda (signal) (declare (ignore signal)) :interrupted)))))

  (it "a second check in a cleanup form does not leave for the same request"
    (with-fresh-interrupt-state
      (let ((cleaned nil))
        (nshell.infrastructure.acl:request-evaluation-interrupt)
        (nshell.infrastructure.acl:call-with-evaluation-scope
         (lambda ()
           (unwind-protect (nshell.infrastructure.acl:check-evaluation-interrupt)
             (nshell.infrastructure.acl:check-evaluation-interrupt)
             (setf cleaned t)))
         (lambda (signal) signal))
        (expect t :to-be cleaned))))

  (it "a Ctrl-C a screen consumed does not stop the command"
    (with-fresh-interrupt-state
      (expect :completed :to-equal
              (nshell.infrastructure.acl:call-with-evaluation-scope
               (lambda ()
                 (nshell.infrastructure.acl:request-evaluation-interrupt)
                 (expect t :to-be
                         (nshell.infrastructure.acl:consume-sigint-received-p))
                 (nshell.infrastructure.acl:check-evaluation-interrupt)
                 :completed)
               (lambda (signal) signal))))))

(describe "evaluation-interrupt-deferral-tests"
  (it "a deferred scope leaves Ctrl-C to the reader that follows it"
    (with-fresh-interrupt-state
      (let ((ended :not-called))
        (expect :completed :to-equal
                (nshell.infrastructure.acl:call-with-evaluation-scope
                 (lambda ()
                   (nshell.infrastructure.acl:defer-evaluation-interrupt)
                   (nshell.infrastructure.acl:request-evaluation-interrupt)
                   (nshell.infrastructure.acl:check-evaluation-interrupt)
                   :completed)
                 (lambda (signal) signal)
                 :keep-pending (constantly t)
                 :on-end (lambda (interrupted-p) (setf ended interrupted-p))))
        (expect ended :to-be-null)
        (expect (nshell.infrastructure.acl:consume-sigint-received-p)
                :to-be-truthy))))

  (it "a deferred scope still leaves for a request to end the session"
    (with-fresh-interrupt-state
      (let ((nshell.infrastructure.acl:*termination-monitor*
              (nshell.infrastructure.acl:make-termination-monitor)))
        (expect sb-unix:sigterm :to-equal
                (nshell.infrastructure.acl:call-with-evaluation-scope
                 (lambda ()
                   (nshell.infrastructure.acl:defer-evaluation-interrupt)
                   (nshell.infrastructure.acl:record-termination sb-unix:sigterm)
                   (nshell.infrastructure.acl:check-evaluation-interrupt)
                   :completed)
                 (lambda (signal) signal)))))))

(defun %leaves-at-check-p (count function)
  "Return true when FUNCTION, given a check, calls it at least COUNT times and is
left at that call."
  (let ((calls 0)
        (tag (list nil)))
    (eq tag
        (catch tag
          (funcall function
                   (lambda ()
                     (when (= (incf calls) count)
                       (throw tag tag))))
          nil))))

(defun %result-with-pending-interrupt (thunk)
  "Return the result of THUNK in a scope that has a Ctrl-C to act on."
  (with-fresh-interrupt-state
    (nshell.infrastructure.acl:request-evaluation-interrupt)
    (nshell.infrastructure.acl:call-with-evaluation-scope
     thunk
     (lambda (signal) (list :interrupted signal)))))

(describe "expansion-interrupt-tests"
  (it-each (("1..1000") ("1000..1"))
      "the brace range ~A checks at every element"
      (range)
    (expect (%leaves-at-check-p
             1000
             (lambda (check)
               (nshell.domain.expansion::%brace-range-expansion range check)))
            :to-be-truthy))

  (it "a product of brace groups checks at every word"
    ;; The two ranges alone account for 60 calls.
    (expect (%leaves-at-check-p
             900
             (lambda (check)
               (nshell.domain.expansion:expand-braces "{1..30}{1..30}" check)))
            :to-be-truthy))

  (it "a power checks at every squaring"
    (expect (%leaves-at-check-p
             15
             (lambda (check)
               (nshell.domain.expansion:evaluate-arithmetic
                "1 ** 30000" (arith-env) check)))
            :to-be-truthy))

  (it "a long multiplication checks between its parts"
    (let ((factor (ash 1 200000)))
      (expect (%leaves-at-check-p
               4
               (lambda (check)
                 (nshell.domain.expansion::%arith-multiply factor factor check)))
              :to-be-truthy)))

  (it "the decimal text of a long number checks between chunks"
    ;; 2^100000 has 30103 digits: 60 chunks to divide off, then 60 to print.
    (expect (%leaves-at-check-p
             120
             (lambda (check)
               (nshell.domain.expansion:expand-arithmetic
                "$((1 << 100000))" (arith-env) check)))
            :to-be-truthy))

  (it "a division of a huge number checks between its parts"
    (let ((dividend (+ (ash 3 10000000) 12345))
          (divisor (expt 10 500)))
      (expect (%leaves-at-check-p
               7
               (lambda (check)
                 (nshell.domain.expansion::%arith-divide dividend divisor check)))
              :to-be-truthy)
      (expect (equal (multiple-value-list (truncate dividend divisor))
                     (multiple-value-list
                      (nshell.domain.expansion::%arith-divide
                       dividend divisor
                       #'nshell.domain.expansion::no-interrupt-check)))
              :to-be-truthy)))

  (it "a check that never leaves does not change the arithmetic"
    (flet ((bits (count) (1+ (random (ash 1 count)))))
      (dolist (size '(1 64 65535 65537 100000 200000))
        (dolist (other '(1 64 65537 200000))
          (dolist (sign '(1 -1))
            (let ((a (* sign (bits size)))
                  (b (bits other)))
              (expect (= (* a b)
                         (nshell.domain.expansion::%arith-multiply
                          a b #'nshell.domain.expansion::no-interrupt-check))
                      :to-be-truthy))))
        (dolist (number (list (bits size) (- (bits size))))
          (expect (string= (princ-to-string number)
                           (nshell.domain.expansion::%arith-decimal-text
                            number #'nshell.domain.expansion::no-interrupt-check))
                  :to-be-truthy))))
    (dolist (base '(0 1 -1 2 -2 -3 9 -12 12345678901234567890))
      (dolist (exponent '(0 1 2 3 17 64 5001))
        (expect (= (expt base exponent)
                   (nshell.domain.expansion::%arith-power
                    base exponent #'nshell.domain.expansion::no-interrupt-check))
                :to-be-truthy))))

  (it "an exponent beyond a fixnum gets its answer or its error at once"
    ;; The check stops a power that is computed instead, which would otherwise
    ;; exhaust the heap of the test process.
    (flet ((outcome (base exponent)
             (let ((calls 0))
               (handler-case
                   (nshell.domain.expansion:evaluate-arithmetic
                    (format nil "(~d) ** ~d" base exponent)
                    (arith-env)
                    (lambda ()
                      (when (> (incf calls) 50)
                        (error "the power was computed"))))
                 (error (condition) (princ-to-string condition))))))
      (dolist (exponent (list (1+ most-positive-fixnum)
                              99999999999999999999))
        (dolist (base '(9 4 -2))
          (expect (outcome base exponent)
                  :to-equal
                  (format nil "Exponent too large to fit into memory: ~d" exponent)))
        ;; SBCL 2.6.7 reports base 2 as "can't represent result of left shift",
        ;; and SBCL 2.6.9 reports it like the other bases. NOTINLINE keeps the
        ;; compiler from turning this call into a shift.
        (expect (outcome 2 exponent)
                :to-equal
                (handler-case (locally (declare (notinline expt))
                                (expt 2 exponent))
                  (error (condition) (princ-to-string condition))))
        (expect (outcome 1 exponent) :to-equal 1)
        (expect (outcome -1 exponent) :to-equal (if (evenp exponent) 1 -1))
        (expect (outcome 0 exponent) :to-equal 0))))

  (it "the decimal text keeps the zeros inside a long number"
    (dolist (number (list (expt 10 20000) (1- (expt 10 20000)) (- (expt 10 20001))))
      (expect (string= (princ-to-string number)
                       (nshell.domain.expansion::%arith-decimal-text
                        number #'nshell.domain.expansion::no-interrupt-check))
              :to-be-truthy))))

(describe "control-node-interrupt-tests"
  (it "Ctrl-C leaves a for and a while node"
    (let ((context (make-test-shell-context)))
      (expect (list :interrupted sb-unix:sigint) :to-equal
              (%result-with-pending-interrupt
               (lambda ()
                 (nshell.application::%execute-for-node-in-context
                  context
                  (nshell.domain.parsing::make-for-node "x" '("1" "2") nil)))))
      (expect (list :interrupted sb-unix:sigint) :to-equal
              (%result-with-pending-interrupt
               (lambda ()
                 (nshell.application::%execute-while-node-in-context
                  context
                  (nshell.domain.parsing::make-while-node
                   (nshell.domain.parsing:make-command-node "true" nil) nil))))))))

(describe "external-stage-interrupt-tests"
  (it "an interrupted wait delivers only the output that no redirection takes"
    (loop for (redirects output error-output)
            in '((nil "out;err;" "")
                 ((:> "file") "" "err;")
                 ((:2> "file") "out;" "")
                 ((:&> "file") "" "")
                 ((:> "one" :2> "two") "" "")
                 ((:2>&1 nil :> "file") "err;" ""))
          do (let* ((plan (nshell.application::%external-process-redirect-plan-from
                           (loop for (kind target) on redirects by #'cddr
                                 collect (cons kind target))))
                    (merge-p (nshell.application::%external-process-redirect-plan-merge-stderr-p
                              plan))
                    (stdout-buffer (make-string-output-stream))
                    (stderr-buffer (unless merge-p (make-string-output-stream)))
                    (delivered-output (make-string-output-stream))
                    (delivered-error (make-string-output-stream)))
               (with-temporary-functions
                   (('nshell.application::%start-external-process-copiers
                     (lambda (&rest arguments)
                       (declare (ignore arguments))
                       (write-string "out;" stdout-buffer)
                       (write-string "err;" (or stderr-buffer stdout-buffer))
                       nil))
                    ('nshell.infrastructure.acl:%foreground-external-command-timeout
                     (constantly nil))
                    ('nshell.infrastructure.acl:%wait-process-with-copiers-or-stop
                     (lambda (&rest arguments)
                       (declare (ignore arguments))
                       (nshell.application:flush-pending-captured-output))))
                 (let ((*standard-output* delivered-output)
                       (*error-output* delivered-error)
                       (nshell.application::*output-captures* nil))
                   (nshell.application::%finish-external-pipeline-process
                    nil stdout-buffer stderr-buffer plan "command" nil)))
               (expect (list redirects output error-output)
                       :to-equal
                       (list redirects
                             (get-output-stream-string delivered-output)
                             (get-output-stream-string delivered-error))))))

  (it "a stage left before its command starts releases its process substitutions"
    (dolist (leave (list (lambda () (throw 'left nil))
                         (lambda () (error "no arguments"))))
      (let ((aborted nil))
        (with-temporary-functions
            (('nshell.application::%line-command-args
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (funcall leave)))
             ('nshell.application::%abort-process-substitution-resources
              (lambda (resources) (push resources aborted))))
          (catch 'left
            (ignore-errors
              (nshell.application::%execute-external-pipeline-stage
               (nshell.domain.parsing:make-command-node "true" nil)
               nil nil '(:resource)))))
        (expect '((:resource)) :to-equal aborted)))))

(describe "builtin-amount-interrupt-tests"
  (it "arithmetic in a double-quoted word and in a here-document leaves"
    (let ((context (make-test-shell-context))
          (text "$((2 ** 5))"))
      (expect (list :interrupted sb-unix:sigint) :to-equal
              (%result-with-pending-interrupt
               (lambda ()
                 (nshell.application::%expand-double-quoted-source-arg-in-context
                  context text (arith-env)))))
      (expect (list :interrupted sb-unix:sigint) :to-equal
              (%result-with-pending-interrupt
               (lambda ()
                 (nshell.application::%expand-here-doc-body-in-context
                  context text))))))

  (it "string repeat leaves while it builds the text"
    (dolist (max-length '(nil 5))
      (expect (list :interrupted sb-unix:sigint) :to-equal
              (%result-with-pending-interrupt
               (lambda ()
                 (nshell.application::%string-repeat-text "ab" 9 max-length))))))

  (it "printf leaves while it builds the padding"
    (with-builtins-context (context)
      (dolist (format '("%9d" "%-9s" "%09d" "%.9d" "%9.2f"))
        (expect (list :interrupted sb-unix:sigint) :to-equal
                (%result-with-pending-interrupt
                 (lambda ()
                   (call-builtin context "printf" (list format "1"))))))))

  (it "the padding has the asked length on both sides of a chunk"
    (dolist (length '(0 1 4095 4096 4097 10000))
      (expect (string= (make-string length :initial-element #\0)
                       (nshell.application::%printf-padding length #\0))
              :to-be-truthy)))

  (it "string repeat -q decides its status without building the text"
    (with-temporary-function
        ('nshell.application::%string-repeat-text
         (lambda (&rest arguments)
           (declare (ignore arguments))
           (error "string repeat -q must not build the text")))
      (with-builtins-context (context)
        (assert-builtin-call (context "string" '("repeat" "-q" "-n" "9" "x"))
          :code 0
          :output "")
        (assert-builtin-call (context "string" '("repeat" "-q" "-n" "0" "x"))
          :code 1
          :output "")))))
