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
