(in-package #:nshell/test)

(defun %approval-test-ledger (&key (start 1000))
  "A ledger over a clock the test advances and ids that count up."
  (let* ((now start)
         (counter 0)
         (ledger (nshell.feature.machine:make-approval-ledger
                  :clock (lambda () now)
                  :generate (lambda () (incf counter)))))
    (values ledger (lambda (seconds) (incf now seconds)))))

(defun %approval-issue (ledger &key (session "s_1") (input "rm -r target/") (cwd "/work"))
  (nshell.feature.machine:approval-issue ledger :session session :input input :cwd cwd))

(defun %approval-redeem (ledger id &key (session "s_1") (input "rm -r target/") (cwd "/work"))
  (nshell.feature.machine:approval-redeem ledger id
                                          :session session :input input :cwd cwd))

(describe "approval-ids"
  (it "are ap_ followed by sixteen lowercase hex digits and live for 120 seconds"
    (let ((ledger (%approval-test-ledger)))
      (multiple-value-bind (id expires-in) (%approval-issue ledger)
        (expect 19 :to-equal (length id))
        (expect "ap_" :to-equal (subseq id 0 3))
        (expect t :to-be (every (lambda (char) (digit-char-p char 16)) (subseq id 3)))
        (expect id :to-equal (string-downcase id))
        (expect 120 :to-equal expires-in)
        (expect 120 :to-equal nshell.feature.machine:+approval-ttl-seconds+))))

  (it "draw a fresh id when the generator repeats one"
    (let* ((values (list 7 7 8))
           (ledger (nshell.feature.machine:make-approval-ledger
                    :clock (lambda () 0)
                    :generate (lambda () (pop values))))
           (first (%approval-issue ledger))
           (second (%approval-issue ledger)))
      (expect nil :to-be (string= first second)))))

(describe "approval-redeem"
  (it "refuses an id nobody has approved yet and keeps it"
    (let ((ledger (%approval-test-ledger)))
      (let ((id (%approval-issue ledger)))
        (expect :pending :to-be (%approval-redeem ledger id))
        (expect :pending :to-be (%approval-redeem ledger id)))))

  (it "accepts an approved id exactly once"
    (let ((ledger (%approval-test-ledger)))
      (let ((id (%approval-issue ledger)))
        (expect t :to-be (nshell.feature.machine:approval-resolve ledger id :approved))
        (expect :ok :to-be (%approval-redeem ledger id))
        (expect :unknown :to-be (%approval-redeem ledger id)))))

  (it "treats an approval 119 seconds old as valid and one 120 seconds old as expired"
    (multiple-value-bind (ledger advance) (%approval-test-ledger)
      (let ((young (%approval-issue ledger)))
        (nshell.feature.machine:approval-resolve ledger young :approved)
        (funcall advance 119)
        (expect :ok :to-be (%approval-redeem ledger young)))
      (let ((old (%approval-issue ledger :input "ls")))
        (nshell.feature.machine:approval-resolve ledger old :approved)
        (funcall advance 120)
        (expect :expired :to-be (%approval-redeem ledger old :input "ls"))
        (expect :unknown :to-be (%approval-redeem ledger old :input "ls")))))

  (it "cannot be approved after it expired"
    (multiple-value-bind (ledger advance) (%approval-test-ledger)
      (let ((id (%approval-issue ledger)))
        (funcall advance 121)
        (expect nil :to-be (nshell.feature.machine:approval-resolve ledger id :approved))
        (expect :expired :to-be (%approval-redeem ledger id)))))

  (it "is bound to the session, the input bytes and the working directory"
    (let ((ledger (%approval-test-ledger)))
      (let ((id (%approval-issue ledger)))
        (nshell.feature.machine:approval-resolve ledger id :approved)
        (expect :mismatch :to-be (%approval-redeem ledger id :session "s_2"))
        (expect :mismatch :to-be (%approval-redeem ledger id :input "rm -r target"))
        (expect :mismatch :to-be (%approval-redeem ledger id :input "rm -r target/ "))
        (expect :mismatch :to-be (%approval-redeem ledger id :cwd "/other"))
        ;; A refused attempt does not use the id up.
        (expect :ok :to-be (%approval-redeem ledger id)))))

  (it "distinguishes inputs that differ in one byte of a multibyte character"
    (let ((ledger (%approval-test-ledger)))
      (let ((id (%approval-issue ledger :input "echo é")))
        (nshell.feature.machine:approval-resolve ledger id :approved)
        (expect :mismatch :to-be (%approval-redeem ledger id :input "echo e"))
        (expect :ok :to-be (%approval-redeem ledger id :input "echo é")))))

  (it "reports a declined id once and then forgets it"
    (let ((ledger (%approval-test-ledger)))
      (let ((id (%approval-issue ledger)))
        (nshell.feature.machine:approval-resolve ledger id :denied)
        (expect :denied :to-be (%approval-redeem ledger id))
        (expect :unknown :to-be (%approval-redeem ledger id)))))

  (it "does not let a second resolution change the first"
    (let ((ledger (%approval-test-ledger)))
      (let ((id (%approval-issue ledger)))
        (expect t :to-be (nshell.feature.machine:approval-resolve ledger id :denied))
        (expect nil :to-be (nshell.feature.machine:approval-resolve ledger id :approved))
        (expect :denied :to-be (%approval-redeem ledger id)))))

  (it "knows nothing about an id it never issued"
    (let ((ledger (%approval-test-ledger)))
      (expect :unknown :to-be (%approval-redeem ledger "ap_0000000000000000"))
      (expect nil :to-be (nshell.feature.machine:approval-resolve
                          ledger "ap_0000000000000000" :approved))))

  (it "lets exactly one of several concurrent redeemers use an approved id"
    (let* ((ledger (%approval-test-ledger))
           (id (%approval-issue ledger))
           (results (make-array 8 :initial-element nil))
           (gate (sb-thread:make-semaphore)))
      (nshell.feature.machine:approval-resolve ledger id :approved)
      (let ((threads
              (loop for index below 8
                    collect (let ((index index))
                              (sb-thread:make-thread
                               (lambda ()
                                 (sb-thread:wait-on-semaphore gate)
                                 (setf (aref results index) (%approval-redeem ledger id))))))))
        (sb-thread:signal-semaphore gate 8)
        (mapc #'sb-thread:join-thread threads))
      (expect 1 :to-equal (count :ok results))
      (expect 7 :to-equal (count :unknown results)))))

(describe "approval-pending"
  (it "lists the ids still waiting for a person, oldest first, without the expired ones"
    (multiple-value-bind (ledger advance) (%approval-test-ledger)
      (let ((first (%approval-issue ledger :input "a"))
            (second (progn (funcall advance 10) (%approval-issue ledger :input "b")))
            (third (progn (funcall advance 10) (%approval-issue ledger :input "c"))))
        (nshell.feature.machine:approval-resolve ledger second :approved)
        (expect (list first third)
                :to-equal
                (mapcar #'nshell.feature.machine:approval-request-id
                        (nshell.feature.machine:approval-pending ledger)))
        (funcall advance 105)
        (expect (list third)
                :to-equal
                (mapcar #'nshell.feature.machine:approval-request-id
                        (nshell.feature.machine:approval-pending ledger)))
        (let ((request (first (nshell.feature.machine:approval-pending ledger))))
          (expect "c" :to-equal (nshell.feature.machine:approval-request-input request))
          (expect "s_1" :to-equal (nshell.feature.machine:approval-request-session request))
          (expect "/work" :to-equal (nshell.feature.machine:approval-request-cwd request)))))))
