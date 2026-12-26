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

  (it "a command or form after the deferral is interrupted again"
    (dolist (source '("(progn 1)" "true" "true | true"))
      (with-fresh-interrupt-state
        (let ((context (make-test-shell-context)))
          (expect (list source :interrupted sb-unix:sigint) :to-equal
                  (cons source
                        (nshell.infrastructure.acl:call-with-evaluation-scope
                         (lambda ()
                           (nshell.infrastructure.acl:defer-evaluation-interrupt)
                           (nshell.infrastructure.acl:request-evaluation-interrupt)
                           (nshell.application:evaluate-reader-result-in-context
                            context
                            (first (nshell.domain.parsing:read-submission source)))
                           (list :completed))
                         (lambda (signal) (list :interrupted signal)))))))))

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

(defmacro %with-cleanup-form (&body body)
  "Run BODY as the evaluator runs a cleanup form of the user."
  (let ((outer (gensym "OUTER")))
    `(progn
       (let ((,outer (nshell.infrastructure.acl:enter-evaluation-cleanup)))
         (unwind-protect (progn ,@body)
           (nshell.infrastructure.acl:leave-evaluation-cleanup ,outer)))
       (nshell.infrastructure.acl:check-evaluation-interrupt))))

(defun %call-in-interruptible-scope (thunk)
  (nshell.infrastructure.acl:call-with-evaluation-scope
   thunk
   (lambda (signal) (list :interrupted signal))))

(defun %forget-global-interrupt-requests ()
  "Start afresh for a test whose other threads read the global count."
  (setf nshell.infrastructure.acl::*interrupt-requests-seen-by-repl*
        (nshell.infrastructure.acl:interrupt-request-count)))

(defun %one-stage-byte-stream-state ()
  (nshell.application::%make-byte-stream-execution-state
   :stage-ios (list (nshell.application::make-pipeline-stage-io
                     nil nil nil
                     (list (cons 0 *standard-input*)
                           (cons 1 *standard-output*)
                           (cons 2 *error-output*))))
   :processes (vector)
   :threads (make-array 1 :initial-element nil)
   :statuses (make-array 1 :initial-element nil)
   :signals (make-array 1 :initial-element nil)
   :failures (make-array 1 :initial-element nil)
   :stream-caches (make-array 1 :initial-element nil)))

(defun %run-one-stage-byte-stream (state stage &optional (started (lambda ())))
  "Launch STAGE in a thread of STATE, call STARTED and wait for the stage, as the
evaluator waits for a pipeline."
  (nshell.application::%byte-stream-launch-thread state 0 stage)
  (funcall started)
  (nshell.application::%call-cleaning-up-interrupted-byte-stream
   state
   (lambda ()
     (nshell.application::%join-byte-stream-stage-thread
      (aref (nshell.application::%byte-stream-execution-state-threads state)
            0)))))

(defun %interrupted-stage-cleanup-trace (requests &key nested)
  "Interrupt a pipeline whose stage has a cleanup form of one second, the first
time in the body and a second time, when REQUESTS is 2, in the form. With
NESTED, that pipeline runs in the stage of another one, the one interrupted.
Return how far the form had come when the wait returned."
  (%forget-global-interrupt-requests)
  (let* ((running-p nil)
         (trace nil)
         (state (%one-stage-byte-stream-state)))
    (flet ((stage ()
             (unwind-protect
                  (loop (setf running-p t)
                        (nshell.infrastructure.acl:check-evaluation-interrupt)
                        (sleep 0.01))
               (%with-cleanup-form
                 (push :started trace)
                 (when (= requests 2)
                   (nshell.infrastructure.acl:request-evaluation-interrupt))
                 ;; Longer than the time a stage gets to leave by itself.
                 (loop repeat 100
                       do (nshell.infrastructure.acl:check-evaluation-interrupt)
                          (sleep 0.01))
                 (push :finished trace)))))
      (%call-in-interruptible-scope
       (lambda ()
         (%run-one-stage-byte-stream
          state
          (if nested
              (lambda ()
                (%run-one-stage-byte-stream (%one-stage-byte-stream-state)
                                            #'stage))
              #'stage)
          (lambda ()
            (loop until running-p do (sleep 0.01))
            (nshell.infrastructure.acl:request-evaluation-interrupt))))))
    (reverse trace)))

(describe "cleanup-interrupt-tests"
  (it-each ((1 (:start :end)) (2 (:start)))
      "~D Ctrl-C in a cleanup form leave ~S"
      (requests expected)
    (with-fresh-interrupt-state
      (let ((trace nil))
        (expect (list :interrupted sb-unix:sigint) :to-equal
                (%call-in-interruptible-scope
                 (lambda ()
                   (%with-cleanup-form
                     (push :start trace)
                     (dotimes (i requests)
                       (nshell.infrastructure.acl:request-evaluation-interrupt)
                       (nshell.infrastructure.acl:check-evaluation-interrupt))
                     (push :end trace))
                   (push :after trace))))
        (expect expected :to-equal (reverse trace)))))

  (it "a Ctrl-C that led to the cleanup form counts as the first one"
    (with-fresh-interrupt-state
      (let ((finished-p nil))
        (nshell.infrastructure.acl:request-evaluation-interrupt)
        (%call-in-interruptible-scope
         (lambda ()
           (unwind-protect (nshell.infrastructure.acl:check-evaluation-interrupt)
             (%with-cleanup-form
               (nshell.infrastructure.acl:check-evaluation-interrupt)
               (nshell.infrastructure.acl:request-evaluation-interrupt)
               (nshell.infrastructure.acl:check-evaluation-interrupt)
               (setf finished-p t)))))
        (expect finished-p :to-be-null))))

  (it "a request to end the session leaves a cleanup form"
    (with-fresh-interrupt-state
      (let ((nshell.infrastructure.acl:*termination-monitor*
              (nshell.infrastructure.acl:make-termination-monitor)))
        (expect (list :interrupted sb-unix:sigterm) :to-equal
                (%call-in-interruptible-scope
                 (lambda ()
                   (%with-cleanup-form
                     (nshell.infrastructure.acl:record-termination sb-unix:sigterm)
                     (nshell.infrastructure.acl:check-evaluation-interrupt)
                     (error "the cleanup form went on"))))))))

  (it "a screen does not take the Ctrl-C a cleanup form holds"
    (with-fresh-interrupt-state
      (let ((taken nil)
            (finished-p nil))
        (expect (list :interrupted sb-unix:sigint) :to-equal
                (%call-in-interruptible-scope
                 (lambda ()
                   (%with-cleanup-form
                     (flet ((take ()
                              (push (nshell.infrastructure.acl:consume-sigint-received-p)
                                    taken)))
                       (nshell.infrastructure.acl:request-evaluation-interrupt)
                       (nshell.infrastructure.acl:check-evaluation-interrupt)
                       (take)
                       ;; This one is for the screen, so it does not cut the form.
                       (nshell.infrastructure.acl:request-evaluation-interrupt)
                       (take)
                       (take)
                       (nshell.infrastructure.acl:check-evaluation-interrupt)
                       (setf finished-p t)))
                   :completed)))
        (expect '(nil t nil) :to-equal (reverse taken))
        (expect finished-p :to-be-truthy))))

  (it "a Ctrl-C a screen took does not count for a later cleanup form"
    (with-fresh-interrupt-state
      (let ((finished-p nil))
        (%call-in-interruptible-scope
         (lambda ()
           (nshell.infrastructure.acl:request-evaluation-interrupt)
           (nshell.infrastructure.acl:consume-sigint-received-p)
           (%with-cleanup-form
             (nshell.infrastructure.acl:request-evaluation-interrupt)
             (nshell.infrastructure.acl:check-evaluation-interrupt)
             (setf finished-p t))))
        (expect finished-p :to-be-truthy))))

  (it "a child that dies of SIGINT in a cleanup form counts once"
    (with-fresh-interrupt-state
      (flet ((hand-over ()
               ;; No group has this number, so nothing gets a signal.
               (nshell.infrastructure.acl:forward-pending-interrupt 99999999))
             (count-requests ()
               (nshell.infrastructure.acl:interrupt-request-count)))
        (%call-in-interruptible-scope
         (lambda ()
           (nshell.infrastructure.acl:enter-evaluation-cleanup)
           (nshell.infrastructure.acl:request-evaluation-interrupt)
           (hand-over)
           (nshell.infrastructure.acl:note-child-interrupt)
           (expect 2 :to-equal (count-requests))
           (hand-over)
           (nshell.infrastructure.acl:request-evaluation-interrupt)
           (nshell.infrastructure.acl:note-child-interrupt)
           (expect 3 :to-equal (count-requests)))))))

  (it-each ((1 :completed) (2 (:interrupted 2)))
      "~D Ctrl-C end a pipeline stage inside a cleanup form with ~S"
      (requests expected)
    (%forget-global-interrupt-requests)
    (expect expected :to-equal
            (%call-in-interruptible-scope
             (lambda ()
               (nshell.infrastructure.acl:enter-evaluation-cleanup)
               (let ((call-in-stage-scope
                       (nshell.infrastructure.acl:make-stage-evaluation-scope-caller)))
                 (dotimes (i requests)
                   (nshell.infrastructure.acl:request-evaluation-interrupt))
                 (sb-thread:join-thread
                  (sb-thread:make-thread
                   (lambda ()
                     (funcall call-in-stage-scope
                              (lambda ()
                                (nshell.infrastructure.acl:check-evaluation-interrupt)
                                :completed)
                              (lambda (signal) (list :interrupted signal)))))))))))

  (it "a long cleanup form of a pipeline stage finishes unless a second Ctrl-C comes"
    (:tags '(:slow))
    (expect '(:started :finished) :to-equal (%interrupted-stage-cleanup-trace 1))
    (expect '(:started) :to-equal (%interrupted-stage-cleanup-trace 2)))

  (it "a long cleanup form of a nested pipeline stage finishes unless a second Ctrl-C comes"
    (:tags '(:slow))
    (expect '(:started :finished) :to-equal
            (%interrupted-stage-cleanup-trace 1 :nested t))
    (expect '(:started) :to-equal
            (%interrupted-stage-cleanup-trace 2 :nested t))))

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
    ;; A literal word and a missing condition run no check of their own.
    (let ((context (make-test-shell-context)))
      (expect (list :interrupted sb-unix:sigint) :to-equal
              (%result-with-pending-interrupt
               (lambda ()
                 (nshell.application::%execute-for-node-in-context
                  context
                  (nshell.domain.parsing::make-for-node
                   "x" (list (nshell.domain.parsing:make-command-arg "1" nil t)) nil)))))
      (expect (list :interrupted sb-unix:sigint) :to-equal
              (%result-with-pending-interrupt
               (lambda ()
                 (nshell.application::%execute-while-node-in-context
                  context
                  (nshell.domain.parsing::make-while-node nil nil))))))))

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
