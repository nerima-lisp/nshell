(in-package #:nshell.feature.machine)

;;; A machine server sends a background job's standard output and standard
;;; error into this Gray stream instead of the protocol.  Output before the run
;;; that started the job finishes is held in memory; finalize writes it to the
;;; run's seq files after the foreground output is saved, and later output is
;;; appended there.  read_output then reads it like any other saved output.
;;;
;;; Cleaning (control characters, ANSI escapes, CR overwrite) works on whole
;;; lines, as for a foreground output, so later output is cleaned and appended
;;; only up to its last newline; the unfinished line waits in TAIL for the rest.

(defclass background-output-sink (sb-gray:fundamental-character-output-stream)
  ((session :initarg :session :reader background-sink-session)
   (name :initarg :name :reader background-sink-name)
   (root :initarg :root :reader background-sink-root)
   (lock :initform (sb-thread:make-mutex :name "background output sink")
         :reader background-sink-lock)
   (pending :initform nil :accessor background-sink-pending)
   (tail :initform "" :accessor background-sink-tail)
   (finalized-p :initform nil :accessor background-sink-finalized-p)))

(defun make-background-output-sink (session name &key (root (output-store-root)))
  "Return a stream that appends what a background job writes to NAME in
SESSION's output store.  SESSION may be NIL, when the output is discarded."
  (make-instance 'background-output-sink :session session :name name :root root))

(defun %background-sink-append (sink text)
  (let ((session (background-sink-session sink)))
    (when (and session (plusp (length text)))
      (let ((reopened (reopen-output-session session
                                             :root (background-sink-root sink))))
        (when reopened
          (output-session-append reopened (background-sink-name sink) text))))))

(defun %background-sink-append-lines (sink text)
  "Append the cleaned complete lines of the held tail followed by TEXT, and
hold the unfinished last line."
  (let* ((text (concatenate 'string (background-sink-tail sink) text))
         (cut (position #\Newline text :from-end t)))
    (setf (background-sink-tail sink) (if cut (subseq text (1+ cut)) text))
    (when cut
      (%background-sink-append sink (clean-output-text (subseq text 0 (1+ cut)))))))

(defun %background-sink-write (sink text)
  (when (plusp (length text))
    (sb-thread:with-mutex ((background-sink-lock sink))
      (if (background-sink-finalized-p sink)
          (%background-sink-append-lines sink text)
          (push text (background-sink-pending sink))))))

(defmethod sb-gray:stream-write-char ((stream background-output-sink) character)
  (%background-sink-write stream (string character))
  character)

(defmethod sb-gray:stream-write-string
    ((stream background-output-sink) string &optional (start 0) end)
  (%background-sink-write stream (subseq string start (or end (length string))))
  string)

(defmethod sb-gray:stream-force-output ((stream background-output-sink))
  (declare (ignore stream))
  nil)

(defmethod sb-gray:stream-finish-output ((stream background-output-sink))
  (declare (ignore stream))
  nil)

(defun finalize-background-output-sink (sink)
  "Write the output held while the run was active to the session's output
store; output that arrives later is appended directly."
  (sb-thread:with-mutex ((background-sink-lock sink))
    (unless (background-sink-finalized-p sink)
      (let ((text (clean-output-text
                   (apply #'concatenate 'string
                          (nreverse (background-sink-pending sink))))))
        (setf (background-sink-pending sink) nil
              (background-sink-finalized-p sink) t)
        (%background-sink-append sink text)))))
