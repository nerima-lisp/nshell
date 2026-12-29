(in-package #:nshell/test)

;;; ux/U7: the run method's approval ids.  `cd` is the input used throughout:
;;; it classifies :confirm as an unknown command, and it is the case P4-1 left
;;; open (the working directory must carry over to the next run).

(defvar *approval-test-now* 0)

(defun %approval-run-session (&key attached function)
  (nshell.feature.machine::%make-machine-session
   :session-id "s_t1"
   :server-name "serve"
   :approval-function function
   :approval-ledger (nshell.feature.machine:make-approval-ledger
                     :clock (lambda () *approval-test-now*)
                     :generate (let ((counter #xabc0)) (lambda () (incf counter))))
   :human-attached-p (and attached (lambda () t))))

(defun %approval-run (session input &optional approval)
  "Run INPUT through the run method of SESSION and return the parsed envelope."
  (machine-envelope-parse
   (nshell.feature.machine::%machine-method-envelope
    session "run"
    (json-kit:parse
     (json-kit:stringify
      (json-kit:make-json-object
       (append (list (cons "input" input))
               (when approval (list (cons "approval" approval))))))
     :object-type :alist :array-type :vector))))

(defun %approval-error-code (parsed)
  (let ((error (gethash "error" parsed)))
    (and error (gethash "code" error))))

(defun %approval-id (parsed)
  (let ((approval (gethash "approval" parsed)))
    (and approval (gethash "id" approval))))

(defmacro with-approval-run-state ((directory) &body body)
  "Run BODY in a batch session whose working directory is restored afterwards;
DIRECTORY is a fresh directory name the body can `cd` to."
  `(with-repl-test-state
     (host-kit:with-temporary-directory (temporary)
       (let ((,directory (string-right-trim "/" (namestring (truename temporary))))
             (original (sb-posix:getcwd))
             (*approval-test-now* 1000))
         (declare (ignorable ,directory))
         (unwind-protect
              (progn (nshell.presentation::%initialize-batch-state)
                     ,@body)
           (sb-posix:chdir original))))))

(describe "run after the working directory was deleted"
  (it "runs nothing, says where the session is, and then goes on"
    (with-approval-run-state (directory)
      (let ((session (%approval-run-session))
            (gone (format nil "~A/gone" directory)))
        (sb-posix:mkdir gone #o700)
        (sb-posix:chdir gone)
        (setf nshell.presentation::*environment*
              (nshell.domain.environment:env-set
               nshell.presentation::*environment* "PWD" gone t))
        (sb-posix:rmdir gone)
        ;; Asking about the input first does not lose the refusal.
        (nshell.feature.machine::%machine-method-envelope
         session "explain" (json-kit:parse "{\"input\":\"ls\"}" :object-type :alist))
        (let ((refused (%approval-run session "echo x")))
          (expect "E_PROTOCOL" :to-equal (%approval-error-code refused))
          (expect directory :to-equal (gethash "cwd" (gethash "state" refused))))
        (expect nil :to-equal (%approval-error-code (%approval-run session "echo x")))))))

(describe "run with approval ids"
  (it "returns E_NEEDS_APPROVAL without an id when no one can approve"
    (with-approval-run-state (directory)
      (let ((parsed (%approval-run (%approval-run-session)
                                   (format nil "cd ~A" directory))))
        (expect "E_NEEDS_APPROVAL" :to-equal (%approval-error-code parsed))
        (expect nil :to-be (nth-value 1 (gethash "approval" parsed))))))

  (it "issues an id when a person is attached, and runs nothing yet"
    (with-approval-run-state (directory)
      (let* ((session (%approval-run-session :attached t))
             (before (sb-posix:getcwd))
             (parsed (%approval-run session (format nil "cd ~A" directory)))
             (approval (gethash "approval" parsed)))
        (expect "E_NEEDS_APPROVAL" :to-equal (%approval-error-code parsed))
        (expect "ap_000000000000abc1" :to-equal (gethash "id" approval))
        (expect 120 :to-equal (gethash "expires_in_s" approval))
        (expect nil :to-be (machine-envelope-failures parsed))
        (expect before :to-equal (sb-posix:getcwd))
        (let ((request (first (nshell.feature.machine:approval-pending
                               (nshell.feature.machine::machine-session-approval-ledger
                                session)))))
          (expect (format nil "cd ~A" directory) :to-equal
                  (nshell.feature.machine:approval-request-input request))
          (expect "s_t1" :to-equal
                  (nshell.feature.machine:approval-request-session request))))))

  (it "keeps answering with the same id while the person has not decided"
    (with-approval-run-state (directory)
      (let* ((session (%approval-run-session :attached t))
             (input (format nil "cd ~A" directory))
             (first (%approval-run session input))
             (id (%approval-id first)))
        (setf *approval-test-now* 1050)
        (let ((again (%approval-run session input id)))
          (expect "E_NEEDS_APPROVAL" :to-equal (%approval-error-code again))
          (expect id :to-equal (%approval-id again))
          (expect 70 :to-equal (gethash "expires_in_s" (gethash "approval" again)))))))

  (it "runs the input once the person approved the id, and the directory carries over"
    (with-approval-run-state (directory)
      (let* ((session (%approval-run-session :attached t))
             (ledger (nshell.feature.machine::machine-session-approval-ledger session))
             (input (format nil "cd ~A" directory))
             (id (%approval-id (%approval-run session input))))
        (expect t :to-be (nshell.feature.machine:approval-resolve ledger id :approved))
        (let ((done (%approval-run session input id)))
          (expect t :to-be (gethash "ok" done))
          (expect (truename directory) :to-equal
                  (truename (gethash "cwd" (gethash "state" done)))))
        (let ((where (%approval-run session "pwd")))
          (expect t :to-be (gethash "ok" where))
          (expect (truename directory) :to-equal
                  (truename (string-right-trim
                             '(#\Newline)
                             (gethash "text" (gethash "stdout" where)))))))))

  (it "uses an approved id once: the second run asks again under a new id"
    (with-approval-run-state (directory)
      (let* ((session (%approval-run-session :attached t))
             (ledger (nshell.feature.machine::machine-session-approval-ledger session))
             (input (format nil "cd ~A" directory))
             (id (%approval-id (%approval-run session input))))
        (nshell.feature.machine:approval-resolve ledger id :approved)
        (expect t :to-be (gethash "ok" (%approval-run session input id)))
        (let ((again (%approval-run session input id)))
          (expect "E_NEEDS_APPROVAL" :to-equal (%approval-error-code again))
          (expect nil :to-be (string= id (%approval-id again)))
          (expect t :to-be (not (null (%approval-id again))))))))

  (it "issues a new id when the approved one expired"
    (with-approval-run-state (directory)
      (let* ((session (%approval-run-session :attached t))
             (ledger (nshell.feature.machine::machine-session-approval-ledger session))
             (input (format nil "cd ~A" directory))
             (id (%approval-id (%approval-run session input)))
             (before (sb-posix:getcwd)))
        (nshell.feature.machine:approval-resolve ledger id :approved)
        (setf *approval-test-now* 1120)
        (let ((again (%approval-run session input id)))
          (expect "E_NEEDS_APPROVAL" :to-equal (%approval-error-code again))
          (expect nil :to-be (string= id (%approval-id again)))
          (expect t :to-be (not (null (%approval-id again)))))
        (expect before :to-equal (sb-posix:getcwd)))))

  (it "does not accept an approved id for input that differs by one byte"
    (with-approval-run-state (directory)
      (let* ((session (%approval-run-session :attached t))
             (ledger (nshell.feature.machine::machine-session-approval-ledger session))
             (input (format nil "cd ~A" directory))
             (id (%approval-id (%approval-run session input)))
             (before (sb-posix:getcwd)))
        (nshell.feature.machine:approval-resolve ledger id :approved)
        (let ((other (%approval-run session (concatenate 'string input " ") id)))
          (expect "E_NEEDS_APPROVAL" :to-equal (%approval-error-code other))
          (expect nil :to-be (string= id (%approval-id other))))
        (expect before :to-equal (sb-posix:getcwd))
        ;; The id is still good for the input it was issued for.
        (expect t :to-be (gethash "ok" (%approval-run session input id))))))

  (it "reports a declined id without issuing another"
    (with-approval-run-state (directory)
      (let* ((session (%approval-run-session :attached t))
             (ledger (nshell.feature.machine::machine-session-approval-ledger session))
             (input (format nil "cd ~A" directory))
             (id (%approval-id (%approval-run session input))))
        (nshell.feature.machine:approval-resolve ledger id :denied)
        (let ((declined (%approval-run session input id)))
          (expect "E_NEEDS_APPROVAL" :to-equal (%approval-error-code declined))
          (expect nil :to-be (%approval-id declined))
          (expect (search "declined" (gethash "message" (gethash "error" declined)))
                  :to-be-truthy)))))

  (it "asks the client's person when none is attached, with no id"
    (with-approval-run-state (directory)
      (let* ((asked '())
             (session (%approval-run-session
                       :function (lambda (input verdict)
                                   (declare (ignore verdict))
                                   (push input asked)
                                   :approved)))
             (done (%approval-run session (format nil "cd ~A" directory))))
        (expect t :to-be (gethash "ok" done))
        (expect 1 :to-equal (length asked)))))

  (it "prefers the attached person over the client's approval prompt"
    (with-approval-run-state (directory)
      (let* ((asked 0)
             (session (%approval-run-session
                       :attached t
                       :function (lambda (input verdict)
                                   (declare (ignore input verdict))
                                   (incf asked)
                                   :approved)))
             (parsed (%approval-run session (format nil "cd ~A" directory))))
        (expect "E_NEEDS_APPROVAL" :to-equal (%approval-error-code parsed))
        (expect t :to-be (not (null (%approval-id parsed))))
        (expect 0 :to-equal asked))))

  (it "ignores an approval id on input that needs none"
    (with-approval-run-state (directory)
      (let* ((session (%approval-run-session :attached t))
             (done (%approval-run session "echo hi" "ap_0000000000000000")))
        (expect t :to-be (gethash "ok" done))
        (expect nil :to-be (nshell.feature.machine:approval-pending
                            (nshell.feature.machine::machine-session-approval-ledger
                             session)))))))
