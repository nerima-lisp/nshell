(in-package #:nshell.feature.machine)

;;; ux/U7 approval ids.  An id is issued when a run needs a person's approval
;;; and no one can answer at once; the person answers in the shared session and
;;; the AI repeats the run with the id.  An id is bound to the session, the
;;; input bytes and the working directory, expires after 120 seconds, and is
;;; used up by the first run that redeems it.

(defconstant +approval-ttl-seconds+ 120)

(defstruct (approval-request (:constructor %make-approval-request
                                 (id session input cwd)))
  "What a person is asked to approve."
  id session input cwd)

(defstruct (%approval-entry (:constructor %make-approval-entry
                                (request octets expires-at)))
  request
  ;; The input as UTF-8 bytes: the id holds for these bytes and no others.
  octets
  expires-at
  (state :pending))

(defstruct (approval-ledger (:constructor %make-approval-ledger
                                (clock generate)))
  ;; CLOCK returns the current time in seconds; GENERATE returns a fresh
  ;; integer below 2^64 each call.
  clock
  generate
  (entries (make-hash-table :test 'equal))
  (lock (sb-thread:make-mutex :name "nshell approval ledger")))

(defun %approval-random-integer ()
  (with-open-file (stream "/dev/urandom" :element-type '(unsigned-byte 8))
    (let ((value 0))
      (dotimes (index 8 value)
        (setf value (logior (ash value 8) (read-byte stream)))))))

(defun %approval-monotonic-seconds ()
  (/ (get-internal-real-time) internal-time-units-per-second))

(defun make-approval-ledger (&key (clock #'%approval-monotonic-seconds)
                                  (generate #'%approval-random-integer))
  (%make-approval-ledger clock generate))

(defun %approval-octets (input)
  (sb-ext:string-to-octets input :external-format :utf-8))

(defun %approval-expired-p (ledger entry)
  (>= (funcall (approval-ledger-clock ledger)) (%approval-entry-expires-at entry)))

(defun %approval-drop-expired (ledger)
  "Forget every expired entry.  The caller holds the lock."
  (let ((entries (approval-ledger-entries ledger)))
    (loop for id being the hash-keys of entries using (hash-value entry)
          when (%approval-expired-p ledger entry)
            do (remhash id entries))))

(defun approval-issue (ledger &key session input cwd)
  "Issue a pending id for INPUT in SESSION and CWD.  Return the id and the
seconds it stays valid."
  (sb-thread:with-mutex ((approval-ledger-lock ledger))
    (%approval-drop-expired ledger)
    (let ((entries (approval-ledger-entries ledger)))
      (loop
        (let ((id (format nil "ap_~(~16,'0x~)"
                          (ldb (byte 64 0) (funcall (approval-ledger-generate ledger))))))
          (unless (gethash id entries)
            (setf (gethash id entries)
                  (%make-approval-entry
                   (%make-approval-request id session input cwd)
                   (%approval-octets input)
                   (+ (funcall (approval-ledger-clock ledger))
                      +approval-ttl-seconds+)))
            (return (values id +approval-ttl-seconds+))))))))

(defun approval-resolve (ledger id decision)
  "Record a person's DECISION, :approved or :denied, for the pending id ID.
Return true when it was recorded; an unknown, expired or already answered id
keeps what it had."
  (sb-thread:with-mutex ((approval-ledger-lock ledger))
    (let ((entry (gethash id (approval-ledger-entries ledger))))
      (when (and entry
                 (not (%approval-expired-p ledger entry))
                 (eq :pending (%approval-entry-state entry)))
        (setf (%approval-entry-state entry) decision)
        t))))

(defun approval-redeem (ledger id &key session input cwd)
  "Try to run INPUT in SESSION and CWD under ID.  Return :OK and use the id up,
:PENDING when no one has answered (the seconds left come second), :DENIED (once), :EXPIRED (once), :MISMATCH
when the id belongs to another session, input or directory, or :UNKNOWN."
  (sb-thread:with-mutex ((approval-ledger-lock ledger))
    (let* ((entries (approval-ledger-entries ledger))
           (entry (gethash id entries)))
      (cond
        ((null entry) :unknown)
        ((%approval-expired-p ledger entry)
         (remhash id entries)
         :expired)
        (t
         (let ((request (%approval-entry-request entry)))
           (cond
             ((not (and (equal session (approval-request-session request))
                        (equal cwd (approval-request-cwd request))
                        (equalp (%approval-octets input)
                                (%approval-entry-octets entry))))
              :mismatch)
             ((eq :pending (%approval-entry-state entry))
              (values :pending
                      (ceiling (- (%approval-entry-expires-at entry)
                                  (funcall (approval-ledger-clock ledger))))))
             (t
              (remhash id entries)
              (if (eq :approved (%approval-entry-state entry)) :ok :denied)))))))))

(defun approval-pending (ledger)
  "The requests still waiting for a person, oldest first."
  (sb-thread:with-mutex ((approval-ledger-lock ledger))
    (%approval-drop-expired ledger)
    (let ((pending '()))
      (loop for entry being the hash-values of (approval-ledger-entries ledger)
            when (eq :pending (%approval-entry-state entry))
              do (push entry pending))
      (mapcar #'%approval-entry-request
              (sort pending #'<
                    :key (lambda (entry) (%approval-entry-expires-at entry)))))))
