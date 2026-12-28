(in-package #:nshell.infrastructure.persistence)

(defvar *history-file-path-override* nil
  "When non-nil, overrides the default history file path. Used for testing.")

(defparameter +history-record-v2-prefix+ "# nshell-history-v2 "
  "Prefix for legacy length-framed history records.")
(defparameter +history-record-v3-prefix+ "# nshell-history-v3 "
  "Prefix for metadata-bearing length-framed history records.")
(defparameter +history-record-prefix+ +history-record-v3-prefix+
  "Prefix used when appending new history records.")
(defparameter +history-schema-version+ 4)
(defparameter +history-schema-prefix+ "#nshell-history schema_version=")
(defparameter +invalid-history-character+ (code-char #xd800))
(defvar *history-schema-warnings* (make-hash-table :test (function equal)))
(defparameter +max-history-entry-length+ (* 1024 1024)
  "Maximum number of characters stored in one history entry.")
(defparameter +max-history-records+ 100000
  "Maximum number of records kept in the history file.")
(defparameter +history-records-after-rotation+ 90000
  "Number of newest records a rotation leaves in the history file. The gap to
the maximum is how many appends pass before the next rotation.")

(defstruct (history-record
            (:constructor %make-history-record
                (&key text timestamp cwd exit-code duration-ms origin host))
            (:copier nil))
  (text "" :type string :read-only t)
  (timestamp nil :type (or null integer) :read-only t)
  (cwd nil :type (or null string) :read-only t)
  (exit-code nil :type (or null integer) :read-only t)
  (duration-ms nil :type (or null integer) :read-only t)
  (origin nil :type (member nil :typed :proposal :agent :ai) :read-only t)
  (host nil :type (or null string) :read-only t))

;; Weak: the autosuggestion worker gets a fresh history copy after each
;; command, and a dropped copy must not keep its record table alive.
;; Synchronized: that worker looks up its copy while the main thread adds.
(defvar *history-record-tables*
  (make-hash-table :test #'eq :weakness :key :synchronized t))
(defvar *history-record-to-append* nil)
(defvar *history-file-mutations-enabled-p* nil
  "Whether this session may change the persisted history file.")
(defvar *history-file-lock* (sb-thread:make-mutex :name "nshell history file"))

(defstruct (history-file-snapshot
            (:constructor %make-history-file-snapshot (path stamp texts count))
            (:copier nil))
  "What an append needs to know about a history file in the current format with
no damaged record: its stamp, the set of its command texts, and its record
count, which includes repeated texts."
  (path "" :type string :read-only t)
  (stamp nil :type list)
  (texts nil :type hash-table :read-only t)
  (count 0 :type (integer 0)))
(defvar *history-file-snapshot* nil
  "Snapshot of the history file as this process last read or appended to it, or
NIL. Read and written only while the history file lock is held.")

(defun %make-history-record-from-values (&key text timestamp cwd exit-code
                                                    duration-ms origin host)
  (check-type text string)
  (check-type timestamp (or null integer))
  (check-type cwd (or null string))
  (check-type exit-code (or null integer))
  (check-type duration-ms (or null integer))
  (check-type origin (member nil :typed :proposal :agent :ai))
  (check-type host (or null string))
  (%make-history-record :text (copy-seq text)
                        :timestamp timestamp
                        :cwd (and cwd (copy-seq cwd))
                        :exit-code exit-code
                        :duration-ms duration-ms
                        :origin origin
                        :host (and host (copy-seq host))))

  (defun %legacy-history-file-path ()
    (merge-pathnames ".nshell_history" (user-homedir-pathname)))

  (defun %xdg-data-home ()
    (let ((value
            (nshell.infrastructure.acl:current-environment-value
             "XDG_DATA_HOME")))
      (when (and value (plusp (length value)))
        (let ((path (pathname value)))
          (when (eq :absolute (first (pathname-directory path)))
            path)))))

  (defun %default-history-file-path ()
    (let ((xdg (%xdg-data-home)))
      (if xdg
          (merge-pathnames #P"nshell/history"
                           (uiop:ensure-directory-pathname xdg))
          (merge-pathnames #P".local/share/nshell/history"
                           (user-homedir-pathname)))))


  (defun %history-lock-path (path)
    (pathname (concatenate 'string (namestring path) ".lock")))

  (defun %history-file-present-p (path)
    (handler-case
        (progn
          (sb-posix:lstat (sb-ext:native-namestring path))
          t)
      (sb-posix:syscall-error (condition)
        (if (= (sb-posix:syscall-errno condition) sb-posix:enoent)
            nil
            (error condition)))))


(defun history-file-path ()
  "Return the path used to persist command history."
  (or *history-file-path-override* (%default-history-file-path)))

(defun %history-path-stamp (path)
  (ignore-errors
    (nshell.infrastructure.acl:path-stat-stamp (sb-ext:native-namestring path))))

(defun history-file-stamp ()
  "Return the history file's device, inode, size, and subsecond mtime and ctime,
or NIL when they cannot be read. An append changes the size; a replacement or
an in-place rewrite changes the inode or the times."
  ;; Two writes within one tick of the file system's timestamp clock (coarse on
  ;; Linux) get equal times, so a same-size rewrite inside that tick is missed.
  (%history-path-stamp (history-file-path)))

(defun %remember-history-file-snapshot (path stamp records problem schema)
  "Keep what RECORDS says about PATH, or forget the last snapshot when an append
to PATH has to repair, migrate, or rotate it. STAMP was taken before the read."
  (setf *history-file-snapshot*
        (when (and stamp
                   (null problem)
                   (eql schema +history-schema-version+)
                   (<= (length records) +max-history-records+))
          (let ((texts (make-hash-table :test #'equal
                                        :size (max 16 (length records)))))
            (dolist (record records)
              (setf (gethash (history-record-text record) texts) t))
            (%make-history-file-snapshot (namestring path) stamp texts
                                         (length records))))))

(defun %current-history-file-snapshot (path)
  "Return the snapshot when PATH is unchanged since it was taken."
  (let ((snapshot *history-file-snapshot*))
    (when (and snapshot
               (history-file-snapshot-stamp snapshot)
               (string= (namestring path) (history-file-snapshot-path snapshot))
               (equal (%history-path-stamp path)
                      (history-file-snapshot-stamp snapshot)))
      snapshot)))

(defun %history-record-length-for-prefix (header prefix)
  (let ((prefix-length (length prefix)))
    (when (and (>= (length header) prefix-length)
               (string= prefix header :end1 prefix-length :end2 prefix-length))
      (let ((length-text (subseq header prefix-length)))
        (when (and (plusp (length length-text))
                   (every (lambda (character)
                            (char<= #\0 character #\9))
                          length-text))
          (handler-case
              (let ((length (parse-integer length-text :junk-allowed nil)))
                (when (<= length +max-history-entry-length+)
                  length))
            (error () nil)))))))


(defun %history-record-header (header)
  (let ((v3-length (%history-record-length-for-prefix
                    header +history-record-v3-prefix+)))
    (if v3-length
        (values :v3 v3-length)
        (let ((v2-length (%history-record-length-for-prefix
                          header +history-record-v2-prefix+)))
          (when v2-length
            (values :v2 v2-length))))))

(defun %history-record-payload (record)
  (with-output-to-string (stream)
    (let ((*print-readably* t))
      (write (append
              (list :text (history-record-text record)
                    :timestamp (history-record-timestamp record)
                    :cwd (history-record-cwd record)
                    :exit-code (history-record-exit-code record)
                    :duration-ms (history-record-duration-ms record)
                    :origin (history-record-origin record))
              (when (history-record-host record)
                (list :host (history-record-host record))))
             :stream stream))))

;;; A history file is normally all records %HISTORY-RECORD-PAYLOAD printed, and
;;; the Lisp reader dominates the time it takes to load one. The functions below
;;; read exactly that syntax and return NIL for anything else, which the reader
;;; then judges. A NIL end position means "not this syntax".

(defun %history-payload-space-p (character)
  (case character
    ((#\Space #\Tab #\Newline #\Return #\Page) t)))

(defun %skip-history-payload-space (payload start)
  (declare (type (simple-array character (*)) payload) (type fixnum start))
  (loop while (and (< start (length payload))
                   (%history-payload-space-p (schar payload start)))
        do (incf start))
  start)

(defun %history-payload-token-end (payload start token)
  "Return the position after TOKEN when PAYLOAD holds it at START."
  (declare (type (simple-array character (*)) payload) (type fixnum start))
  (let ((end (+ start (length token))))
    (and (<= end (length payload))
         (string= token payload :start2 start :end2 end)
         end)))

(defun %scan-history-string (payload start)
  "Return the string literal at START and the position after it."
  (declare (type (simple-array character (*)) payload) (type fixnum start))
  (let ((length (length payload))
        (index (1+ start))
        (escapes 0))
    (declare (type fixnum index escapes))
    (unless (and (< start length) (char= (schar payload start) #\"))
      (return-from %scan-history-string (values nil nil)))
    (loop
      (when (>= index length)
        (return (values nil nil)))
      (case (schar payload index)
        (#\"
         (return
           (values
            (if (zerop escapes)
                (subseq payload (1+ start) index)
                (let ((value (make-string (- index start 1 escapes))))
                  (loop with from of-type fixnum = (1+ start)
                        for to from 0 below (length value)
                        do (when (char= (schar payload from) #\\)
                             (incf from))
                           (setf (schar value to) (schar payload from))
                           (incf from))
                  value))
            (1+ index))))
        (#\\ (incf escapes) (incf index 2))
        (t (incf index))))))

(defun %scan-history-base-string (payload start)
  "Read the #A((N) BASE-CHAR . \"...\") form SBCL prints for a base string, so
that the loaded string keeps the element type it was written with."
  (declare (type (simple-array character (*)) payload) (type fixnum start))
  (flet ((fail () (return-from %scan-history-base-string (values nil nil))))
    (let ((index (or (%history-payload-token-end payload start "#A((") (fail))))
      (declare (type fixnum index))
      (let ((digits-end (position-if-not (lambda (character)
                                           (char<= #\0 character #\9))
                                         payload :start index)))
        (unless (and digits-end (< index digits-end)) (fail))
        (let ((size (parse-integer payload :start index :end digits-end)))
          (setf index (or (%history-payload-token-end payload digits-end ")")
                          (fail)))
          (dolist (token '("BASE-CHAR" "."))
            (let ((token-start (%skip-history-payload-space payload index)))
              (unless (< index token-start) (fail))
              (setf index (or (%history-payload-token-end payload token-start token)
                              (fail)))))
          (let ((string-start (%skip-history-payload-space payload index)))
            (unless (< index string-start) (fail))
            (multiple-value-bind (value end)
                (%scan-history-string payload string-start)
              (unless (and end
                           (= size (length value))
                           (every (lambda (character)
                                    (typep character 'base-char))
                                  value))
                (fail))
              (setf end (or (%history-payload-token-end payload end ")")
                            (fail)))
              (values (coerce value 'simple-base-string) end))))))))

(defun %scan-history-field (payload start key)
  "Return the value of KEY written at START and the position after it."
  (declare (type (simple-array character (*)) payload) (type fixnum start))
  (let ((nil-end (%history-payload-token-end payload start "NIL")))
    (cond
      ((and nil-end (not (eq key :text)))
       (values nil nil-end))
      ((member key '(:text :cwd :host))
       (if (and (< start (length payload)) (char= (schar payload start) #\#))
           (%scan-history-base-string payload start)
           (%scan-history-string payload start)))
      ((eq key :origin)
       (loop for (name . origin) in '((":TYPED" . :typed)
                                      (":PROPOSAL" . :proposal)
                                      (":AGENT" . :agent)
                                      (":AI" . :ai))
             for end = (%history-payload-token-end payload start name)
             when end
               return (values origin end)
             finally (return (values nil nil))))
      (t
       (let* ((digits (if (and (< start (length payload))
                               (char= (schar payload start) #\-))
                          (1+ start)
                          start))
              (end (or (position-if-not (lambda (character)
                                          (char<= #\0 character #\9))
                                        payload :start (min digits (length payload)))
                       (length payload))))
         (if (< digits end)
             (values (parse-integer payload :start start :end end) end)
             (values nil nil)))))))

(defun %parse-written-history-payload (payload)
  "Return the record for PAYLOAD when it has the syntax this shell writes, and
NIL otherwise. A record returned here equals the one the Lisp reader builds."
  (let ((payload (coerce payload '(simple-array character (*))))
        (position 1)
        (seen nil)
        text timestamp cwd exit-code duration-ms origin host)
    (declare (type fixnum position))
    (unless (and (plusp (length payload)) (char= (schar payload 0) #\())
      (return-from %parse-written-history-payload nil))
    ;; Each turn either returns or advances POSITION past one key and value.
    (loop
      (multiple-value-bind (key key-end)
          (loop for (name . key) in '((":TEXT" . :text)
                                      (":TIMESTAMP" . :timestamp)
                                      (":CWD" . :cwd)
                                      (":EXIT-CODE" . :exit-code)
                                      (":DURATION-MS" . :duration-ms)
                                      (":ORIGIN" . :origin)
                                      (":HOST" . :host))
                for end = (%history-payload-token-end payload position name)
                when end
                  return (values key end))
        (unless (and key-end (not (member key seen)))
          (return nil))
        (push key seen)
        (let ((value-start (%skip-history-payload-space payload key-end)))
          (unless (< key-end value-start)
            (return nil))
          (multiple-value-bind (value value-end)
              (%scan-history-field payload value-start key)
            (unless value-end
              (return nil))
            (case key
              (:text (setf text value))
              (:timestamp (setf timestamp value))
              (:cwd (setf cwd value))
              (:exit-code (setf exit-code value))
              (:duration-ms (setf duration-ms value))
              (:origin (setf origin value))
              (:host (setf host value)))
            (setf position (%skip-history-payload-space payload value-end))
            (cond
              ((>= position (length payload))
               (return nil))
              ((char= (schar payload position) #\))
               (return
                 (and text
                      (= (%skip-history-payload-space payload (1+ position))
                         (length payload))
                      ;; The scanners made these strings, so no copy is needed.
                      (%make-history-record :text text
                                            :timestamp timestamp
                                            :cwd cwd
                                            :exit-code exit-code
                                            :duration-ms duration-ms
                                            :origin origin
                                            :host host))))
              ((= position value-end)
               (return nil)))))))))

(defun %history-record-payload-value (payload)
  "Return the record PAYLOAD describes, or NIL when it describes none."
  (or (and (eql *read-base* 10)
           (%parse-written-history-payload payload))
      (%read-history-record-payload payload)))

(defun %read-history-record-payload (payload)
  (handler-case
      (let ((*read-eval* nil))
        (multiple-value-bind (payload-value position)
            (read-from-string payload nil nil)
          (let ((keys
                  (and (listp payload-value)
                       (ignore-errors
                         (and (evenp (list-length payload-value))
                              (loop for tail on payload-value by #'cddr
                                    collect (first tail)))))))
            (when (and keys
                       (= (length keys) (length (remove-duplicates keys :test #'eq)))
                       (every (lambda (key)
                                (member key '(:text :timestamp :cwd :exit-code
                                              :duration-ms :origin :host)
                                        :test #'eq))
                              keys)
                       (member :text keys :test #'eq)
                       (every (lambda (character)
                                (find character '(#\Space #\Tab #\Newline
                                                  #\Return #\Page)))
                              (subseq payload position))
                       (stringp (getf payload-value :text))
                       (typep (getf payload-value :timestamp) '(or null integer))
                       (typep (getf payload-value :cwd) '(or null string))
                       (typep (getf payload-value :exit-code) '(or null integer))
                       (typep (getf payload-value :duration-ms) '(or null integer))
                       (typep (getf payload-value :host) '(or null string)))
              (%make-history-record-from-values
               :text (getf payload-value :text)
               :timestamp (getf payload-value :timestamp)
               :cwd (getf payload-value :cwd)
               :exit-code (getf payload-value :exit-code)
               :duration-ms (getf payload-value :duration-ms)
               :origin (let ((origin (getf payload-value :origin)))
                         (and (member origin '(:typed :proposal :agent :ai)
                                      :test #'eq)
                              origin))
               :host (getf payload-value :host))))))
    (error () nil)))

(defun %history-schema-value (line)
  (let ((size (length +history-schema-prefix+)))
    (when (and (> (length line) size)
               (string= +history-schema-prefix+ line :end2 size)
               (every (lambda (character) (char<= #\0 character #\9))
                      (subseq line size)))
      (parse-integer line :start size))))

(defun %read-history-record (stream)
  (let ((header (read-line stream nil :eof)))
    (cond
      ((eq header :eof) (values nil :eof))
      ((%history-schema-value header) (values (%history-schema-value header) :schema))
      (t
       (multiple-value-bind (version length) (%history-record-header header)
         (if length
             (let ((payload (make-string length)))
               (if (= length (read-sequence payload stream))
                   (let ((separator (read-char stream nil nil)))
                     (if (eql separator #\Newline)
                         (if (find +invalid-history-character+ payload)
                             (values nil :invalid)
                             (case version
                               (:v2 (values (%make-history-record-from-values :text payload) :entry))
                               (:v3 (let ((record (%history-record-payload-value payload)))
                                      (if record (values record :entry) (values nil :invalid))))))
                         (values nil :truncated)))
                   (values nil :truncated)))
             (values nil :invalid)))))))

  (defun %next-history-record-position (stream damaged-position)
    (when (integerp damaged-position)
      (file-position stream damaged-position)
      (read-line stream nil nil)
      (loop for candidate-position = (file-position stream)
            for header = (read-line stream nil :eof)
            until (eq header :eof)
            when (or (%history-schema-value header)
                     (nth-value 1 (%history-record-header header)))
              return candidate-position)))

  (defun %read-history-records (stream)
    (loop with entries = nil
          with problem = nil
          with schema = nil
          with newest-schema = nil
          do (let ((start (file-position stream)))
               (multiple-value-bind (entry status) (%read-history-record stream)
                 (case status
                   (:eof (return (values (nreverse entries) problem schema newest-schema)))
                   (:entry (push entry entries))
                   (:schema (when (eql start 0)
                              (setf schema entry newest-schema entry)))
                   ((:invalid :truncated)
                    (setf problem (or problem status))
                    (let ((next (%next-history-record-position stream start)))
                      (if next
                          (file-position stream next)
                          (return (values (nreverse entries) problem schema newest-schema))))))))))

  (defun %single-line-history-message (value)
    (let* ((text (princ-to-string value))
           (limit (min 240 (length text))))
      (with-output-to-string (stream)
        (loop for index below limit
              for character = (char text index)
              do (write-char
                  (if (or (< (char-code character) 32)
                          (= (char-code character) 127))
                      #\Space
                      character)
                  stream))
        (when (> (length text) limit)
          (write-string "..." stream)))))

  (defun %escaped-history-path (path)
    (with-output-to-string (stream)
      (loop for character across (sb-ext:native-namestring path)
            for code = (char-code character)
            do (cond
                 ((char= character #\\) (write-string "\\\\" stream))
                 ((or (< code 32) (<= 127 code 159))
                  (format stream "\\u~4,'0X" code))
                 (t (write-char character stream))))))

  (defun %report-history-error (operation path condition &key full-path-p)
    (format *error-output*
            "nshell: history: unable to ~a ~a: ~a~%"
            operation
            (if full-path-p (%escaped-history-path path)
                (%single-line-history-message (namestring path)))
            (%single-line-history-message condition)))


(defun %report-history-schema-once (operation path condition)
  (let ((key (list operation (namestring path))))
    (unless (gethash key *history-schema-warnings*)
      (setf (gethash key *history-schema-warnings*) t)
      (%report-history-error operation path condition))))

(defun %append-history-record (stream record)
  (let ((payload (%history-record-payload record)))
    (when (> (length payload) +max-history-entry-length+)
      (error "History entry exceeds ~d characters."
             +max-history-entry-length+))
    (format stream "~a~d~%~a~%"
            +history-record-prefix+
            (length payload)
            payload)))

  (defun %validate-history-descriptor (fd path &key (secure-mode-p t))
    (let ((stat (sb-posix:fstat fd)))
      (unless (and (sb-posix:s-isreg (sb-posix:stat-mode stat))
                   (= (sb-posix:stat-uid stat) (sb-posix:getuid))
                   (= (sb-posix:stat-nlink stat) 1))
        (error "History path ~s must be a regular, singly-linked file owned by this user."
               (namestring path)))
      ;; A chmod updates ctime even when the mode is unchanged, and a changed
      ;; ctime makes the next refresh read the file again.
      (when (and secure-mode-p
                 (/= (logand (sb-posix:stat-mode stat) #o7777) #o600))
        (sb-posix:fchmod fd #o600))))

  (defun %open-history-descriptor (path flags &key create-p)
    (let* ((safe-flags (logior flags sb-posix:o-nofollow sb-posix:o-nonblock))
           (create-flags (logior safe-flags sb-posix:o-creat)))
      (if create-p
          (handler-case
              (sb-posix:open (namestring path)
                             (logior create-flags sb-posix:o-excl)
                             #o600)
            (sb-posix:syscall-error (condition)
              (if (= (sb-posix:syscall-errno condition) sb-posix:eexist)
                  (sb-posix:open (namestring path) create-flags #o600)
                  (error condition))))
          (sb-posix:open (sb-ext:native-namestring path) safe-flags))))

  (defun %open-history-stream (path &key append (fix-mode-p t))
  (let* ((fd
           (handler-case
               (%open-history-descriptor
                path
                (if append sb-posix:o-rdwr sb-posix:o-rdonly)
                :create-p append)
             (sb-posix:syscall-error (condition)
               (if (and (not append)
                        (= (sb-posix:syscall-errno condition)
                           sb-posix:enoent))
                   nil
                   (error condition)))))
         (stream nil))
    (when fd
      (handler-case
          (progn
            (%validate-history-descriptor fd path :secure-mode-p fix-mode-p)
            (setf stream
                  (sb-sys:make-fd-stream
                   fd :input t :output append
                   :element-type 'character
                   :external-format (list :utf-8 :replacement +invalid-history-character+)
                   :auto-close t
                   :pathname (pathname path))))
        (error (condition)
          (sb-posix:close fd)
          (error condition))))
    stream))


  (defun %open-history-lock (path)
    (let* ((lock-path (%history-lock-path path))
           (fd (%open-history-descriptor lock-path sb-posix:o-rdwr
                                         :create-p t)))
      (handler-case
          (progn
            (%validate-history-descriptor fd lock-path)
            (sb-posix:lockf fd sb-posix:f-lock 0)
            fd)
        (condition (condition)
          (sb-posix:close fd)
          (error condition)))))

  (defun %call-with-history-file-lock (path function)
    (sb-thread:with-mutex (*history-file-lock*)
      (let ((fd (%open-history-lock path)))
        (unwind-protect
             (progn
               (%resume-history-rotation path)
               (funcall function))
          (sb-posix:close fd)))))

  (defun %create-history-temporary-file (path)
    (loop repeat 32
          for candidate =
            (pathname
             (format nil "~a.~d.~36r.tmp"
                     (namestring path) (sb-posix:getpid)
                     (random most-positive-fixnum)))
          do (handler-case
                 (return
                   (values candidate
                           (sb-posix:open
                            (namestring candidate)
                            (logior sb-posix:o-wronly sb-posix:o-creat
                                    sb-posix:o-excl sb-posix:o-nofollow
                                    sb-posix:o-nonblock)
                            #o600)))
               (sb-posix:syscall-error (condition)
                 (unless (= (sb-posix:syscall-errno condition)
                            sb-posix:eexist)
                   (error condition))))
          finally (error "Unable to allocate a temporary history file.")))

  (defun %fsync-history-directory (path)
    (let ((fd (sb-posix:open (sb-ext:native-namestring (uiop:pathname-directory-pathname path))
                             sb-posix:o-rdonly)))
      (unwind-protect (sb-posix:fsync fd)
        (sb-posix:close fd))))

  (defun %backup-corrupt-history (path &key (fix-mode-p t) (suffix ".corrupt-"))
    (let ((input-fd (%open-history-descriptor path sb-posix:o-rdonly)))
      (unwind-protect
           (progn
             (%validate-history-descriptor input-fd path :secure-mode-p fix-mode-p)
             (let* ((remaining (sb-posix:stat-size (sb-posix:fstat input-fd)))
                    (output-fd
                      (loop for index from 1 to 1000000
                            for backup = (format nil "~a~a~d" (sb-ext:native-namestring path) suffix index)
                            do (handler-case
                                   (return (sb-posix:open
                                            backup
                                            (logior sb-posix:o-wronly sb-posix:o-creat
                                                    sb-posix:o-excl sb-posix:o-nofollow)
                                            #o600))
                                 (sb-posix:syscall-error (condition)
                                   (unless (= (sb-posix:syscall-errno condition)
                                              sb-posix:eexist)
                                     (error condition))))
                            finally (error "No free corrupt history backup name."))))
               (unwind-protect
                    (progn
                      (%validate-history-descriptor output-fd path)
                      (let ((input (sb-sys:make-fd-stream
                                    (sb-posix:dup input-fd) :input t
                                    :element-type '(unsigned-byte 8) :auto-close t))
                            (output (sb-sys:make-fd-stream
                                     (sb-posix:dup output-fd) :output t
                                     :element-type '(unsigned-byte 8) :auto-close t)))
                        (unwind-protect
                             (let ((buffer (make-array 65536 :element-type '(unsigned-byte 8))))
                               (loop while (plusp remaining)
                                     do (let ((count (read-sequence
                                                      buffer input :end (min remaining 65536))))
                                          (when (zerop count)
                                            (error "History changed while being backed up."))
                                          (write-sequence buffer output :end count)
                                          (decf remaining count)))
                               (finish-output output)
                               (sb-posix:fsync output-fd))
                          (close input)
                          (close output)))
                      (%fsync-history-directory path))
                 (sb-posix:close output-fd))))
        (sb-posix:close input-fd))))

  (defun %history-archive-indices (path)
    (let* ((prefix (concatenate (quote string) (file-namestring (pathname path)) "."))
           (directory (sb-posix:opendir
                       (namestring (uiop:pathname-directory-pathname path)))))
      (unwind-protect
           (loop for entry = (sb-posix:readdir directory)
                 until (sb-alien:null-alien entry)
                 for name = (sb-posix:dirent-name entry)
                 for suffix = (and (> (length name) (length prefix))
                                   (string= prefix name :end2 (length prefix))
                                   (subseq name (length prefix)))
                 when (and suffix (every (lambda (character)
                                           (char<= #\0 character #\9))
                                         suffix))
                   collect (progn
                             (when (> (length suffix) 7)
                               (error "History archive number is too large."))
                             (let ((index (parse-integer suffix)))
                               (unless (and (plusp index) (<= index 1000000)
                                            (string= suffix (write-to-string index)))
                                 (error "Invalid history archive number: ~a." suffix))
                               index)))
        (sb-posix:closedir directory))))

  (defun %history-archive-path (path index)
    (format nil "~a.~d" (namestring path) index))

  (defun %cap-history-records (path records)
    (if (> (length records) +max-history-records+)
        (let* ((older-count (- (length records) +history-records-after-rotation+))
               (older (subseq records 0 older-count))
               (newer (nthcdr older-count records)))
          (%rotate-history-records path older newer)
          newer)
        records))

  (defun %write-history-records-atomically (path records)
    (multiple-value-bind (temporary-path fd)
        (%create-history-temporary-file path)
      (let ((published-p nil)
            (fd-open-p t))
        (unwind-protect
             (progn
               (%validate-history-descriptor fd temporary-path)
               (let ((stream
                       (sb-sys:make-fd-stream
                        fd :output t :element-type 'character
                        :external-format :utf-8 :auto-close t
                        :pathname temporary-path)))
                 (setf fd-open-p nil)
                 (unwind-protect
                      (progn
                        (format stream "~a~d~%" +history-schema-prefix+ +history-schema-version+)
                        (dolist (record records)
                          (%append-history-record stream record))
                        (finish-output stream)
                        (sb-posix:fsync fd))
                   (close stream)))
               (sb-posix:rename (namestring temporary-path)
                                (namestring path))
               (setf published-p t))
          (when fd-open-p
            (sb-posix:close fd))
          (unless published-p
            (handler-case
                (sb-posix:unlink (namestring temporary-path))
              (sb-posix:syscall-error (condition)
                (unless (= (sb-posix:syscall-errno condition)
                           sb-posix:enoent)
                  (error condition))))))
        published-p)))

  (defun %rotation-path (directory name)
    (pathname (format nil "~a/~a" directory name)))

  (defun %rotation-copy-file (source destination)
    (let ((input-fd (%open-history-descriptor source sb-posix:o-rdonly)))
      (unwind-protect
           (progn
             (%validate-history-descriptor input-fd source :secure-mode-p nil)
             (multiple-value-bind (temporary output-fd) (%create-history-temporary-file destination)
               (let ((published nil))
                 (unwind-protect
                      (progn
                        (let ((input (sb-sys:make-fd-stream (sb-posix:dup input-fd) :input t
                                                            :element-type '(unsigned-byte 8) :auto-close t))
                              (output (sb-sys:make-fd-stream (sb-posix:dup output-fd) :output t
                                                             :element-type '(unsigned-byte 8) :auto-close t)))
                          (unwind-protect
                               (let ((buffer (make-array 65536 :element-type '(unsigned-byte 8)))
                                     (remaining (sb-posix:stat-size (sb-posix:fstat input-fd))))
                                 (loop while (plusp remaining)
                                       do (let ((count (read-sequence buffer input :end (min remaining 65536))))
                                            (when (zerop count)
                                              (error "History changed during rotation."))
                                            (write-sequence buffer output :end count)
                                            (decf remaining count)))
                                 (finish-output output)
                                 (sb-posix:fsync output-fd))
                            (close input)
                            (close output)))
                        (when (%history-file-present-p destination)
                          (let ((existing (%open-history-descriptor destination sb-posix:o-rdonly)))
                            (unwind-protect (%validate-history-descriptor existing destination :secure-mode-p nil)
                              (sb-posix:close existing))))
                        (sb-posix:rename (namestring temporary) (namestring destination))
                        (setf published t)
                        (%fsync-history-directory destination))
                   (sb-posix:close output-fd)
                   (unless published (sb-posix:unlink (namestring temporary)))))))
        (sb-posix:close input-fd))))

  (defun %rotation-indices (directory)
    (let ((manifest (%rotation-path directory "manifest"))
          (indices nil)
          (seen (make-hash-table :test #'eql)))
      (with-open-stream (stream (%open-history-stream manifest :fix-mode-p nil))
        (unless stream (error "Missing history rotation manifest."))
        (when (> (sb-posix:stat-size (sb-posix:fstat (sb-sys:fd-stream-fd stream))) (* 7 999999))
          (error "History rotation manifest is too large."))
        (loop for line = (read-line stream nil nil)
              while line
              do (unless (and (plusp (length line)) (<= (length line) 6)
                              (every #'digit-char-p line))
                   (error "Invalid history rotation manifest."))
                 (let ((index (parse-integer line)))
                   (unless (and (<= 1 index 999999)
                                (string= line (write-to-string index))
                                (not (gethash index seen)))
                     (error "Invalid history rotation index."))
                   (setf (gethash index seen) t)
                   (push index indices))))
      (sort indices #'>)))

  (defun %rotation-same-file-content-p (left right)
    (let ((left-fd (%open-history-descriptor left sb-posix:o-rdonly)))
      (unwind-protect
           (let ((right-fd (%open-history-descriptor right sb-posix:o-rdonly)))
             (unwind-protect
                  (progn
                    (%validate-history-descriptor left-fd left :secure-mode-p nil)
                    (%validate-history-descriptor right-fd right :secure-mode-p nil)
                    (let ((size (sb-posix:stat-size (sb-posix:fstat left-fd))))
                      (when (= size (sb-posix:stat-size (sb-posix:fstat right-fd)))
                        (with-open-stream (left-stream (sb-sys:make-fd-stream
                                                        (sb-posix:dup left-fd) :input t
                                                        :element-type '(unsigned-byte 8) :auto-close t))
                          (with-open-stream (right-stream (sb-sys:make-fd-stream
                                                           (sb-posix:dup right-fd) :input t
                                                           :element-type '(unsigned-byte 8) :auto-close t))
                            (let ((left-buffer (make-array 65536 :element-type '(unsigned-byte 8)))
                                  (right-buffer (make-array 65536 :element-type '(unsigned-byte 8))))
                              (loop with remaining = size
                                    while (plusp remaining)
                                    for count = (min remaining 65536)
                                    always (and (= count (read-sequence left-buffer left-stream :end count))
                                                (= count (read-sequence right-buffer right-stream :end count))
                                                (not (mismatch left-buffer right-buffer :end1 count :end2 count)))
                                    do (decf remaining count))))))))
               (sb-posix:close right-fd)))
        (sb-posix:close left-fd))))

  (defun %rotation-directory-p (directory)
    (handler-case
        (let ((stat (sb-posix:lstat directory)))
          (unless (and (sb-posix:s-isdir (sb-posix:stat-mode stat))
                       (= (sb-posix:stat-uid stat) (sb-posix:getuid))
                       (= (logand (sb-posix:stat-mode stat) #o7777) #o700))
            (error "Unsafe history rotation directory."))
          t)
      (sb-posix:syscall-error (condition)
        (if (= (sb-posix:syscall-errno condition) sb-posix:enoent)
            nil
            (error condition)))))

  (defun %resume-history-rotation (path)
    (let ((directory (format nil "~a.rotation" (namestring path))))
      (when (%rotation-directory-p directory)
        (let ((indices (%rotation-indices directory))
              (present (make-hash-table :test #'eql)))
          (dolist (index indices) (setf (gethash index present) t))
          (unless (or (%rotation-same-file-content-p path (%rotation-path directory "original"))
                      (%rotation-same-file-content-p path (%rotation-path directory "newer")))
            (error "History changed during interrupted rotation."))
          (dolist (index indices)
            (%rotation-copy-file (%rotation-path directory (format nil "archive-~d" index))
                                 (pathname (%history-archive-path path (1+ index)))))
          (dolist (index indices)
            (when (and (/= index 1) (not (gethash (1- index) present)))
              (let ((obsolete (pathname (%history-archive-path path index))))
                (when (%history-file-present-p obsolete)
                  (let ((fd (%open-history-descriptor obsolete sb-posix:o-rdonly)))
                    (unwind-protect (%validate-history-descriptor fd obsolete :secure-mode-p nil)
                      (sb-posix:close fd)))
                  (sb-posix:unlink (namestring obsolete))
                  (%fsync-history-directory path)))))
          (%rotation-copy-file (%rotation-path directory "older")
                               (pathname (%history-archive-path path 1)))
          (%rotation-copy-file (%rotation-path directory "newer") path)
          (let ((finished
                  (loop repeat 32
                        for candidate = (format nil "~a.done.~d.~36r" directory
                                                (sb-posix:getpid) (random most-positive-fixnum))
                        unless (%history-file-present-p (pathname candidate)) return candidate
                        finally (error "Unable to allocate completed rotation name."))))
            (sb-posix:rename directory finished)
            (%fsync-history-directory path)
            (handler-case
                (progn
                  (dolist (name (append (mapcar (lambda (index) (format nil "archive-~d" index)) indices)
                                        '("original" "older" "newer" "manifest")))
                    (sb-posix:unlink (namestring (%rotation-path finished name))))
                  (sb-posix:rmdir finished)
                  (%fsync-history-directory path))
              (error (condition) (%report-history-error "clean rotation" path condition))))))))

  (defun %rotate-history-records (path older newer)
    (let* ((indices (sort (%history-archive-indices path) #'>))
           (directory (sb-posix:mkdtemp (format nil "~a.rotation-stage-XXXXXX" (namestring path))))
           (manifest (%rotation-path directory "manifest"))
           (journal (format nil "~a.rotation" (namestring path))))
      (when (and indices (= (first indices) 1000000))
        (error "History archive limit reached."))
      (with-open-file (stream manifest :direction :output :if-exists :error)
        (sb-posix:fchmod (sb-sys:fd-stream-fd stream) #o600)
        (dolist (index indices) (format stream "~d~%" index))
        (finish-output stream)
        (sb-posix:fsync (sb-sys:fd-stream-fd stream)))
      (%rotation-copy-file path (%rotation-path directory "original"))
      (dolist (index indices)
        (%rotation-copy-file (pathname (%history-archive-path path index))
                             (%rotation-path directory (format nil "archive-~d" index))))
      (%write-history-records-atomically (%rotation-path directory "older") older)
      (%fsync-history-directory (%rotation-path directory "older"))
      (%write-history-records-atomically (%rotation-path directory "newer") newer)
      (%fsync-history-directory (%rotation-path directory "newer"))
      (when (%rotation-directory-p journal) (error "History rotation is already in progress."))
      (sb-posix:rename directory journal)
      (%fsync-history-directory path)
      (%resume-history-rotation path)))


(defun %history-record-table (history)
  (or (gethash history *history-record-tables*)
      (setf (gethash history *history-record-tables*)
            (make-hash-table :test #'eq))))

(defun %history-record-entry-active-p (entry active-entries)
  (gethash entry active-entries))
(defun %prune-history-record-table (history)
  (let* ((table (%history-record-table history))
         (entries (history-kit:history-entries history))
         (active-entries
           (make-hash-table :test #'eq :size (max 1 (length entries))))
         (stale-entries nil))
    (dolist (entry entries)
      (setf (gethash entry active-entries) t))
    (maphash (lambda (entry record)
               (declare (ignore record))
               (unless (%history-record-entry-active-p entry active-entries)
                 (push entry stale-entries)))
             table)
    (dolist (entry stale-entries)
      (remhash entry table))
    nil))

(defun %history-record-add-unpruned (history record)
  (multiple-value-bind (history entry)
      (history-kit:history-add
       history
       (history-record-text record)
       :timestamp (or (history-record-timestamp record) 0)
       :exit-code (history-record-exit-code record))
    (setf (gethash entry (%history-record-table history)) record)
    (values history record)))
(defun history-record-add (history text &key timestamp cwd exit-code duration-ms
                                           (origin :typed) host)
  "Add TEXT to HISTORY and associate its v3 metadata with the new entry."
  (let ((record (%make-history-record-from-values
                 :text text
                 :timestamp timestamp
                 :cwd cwd
                 :exit-code exit-code
                 :duration-ms duration-ms
                 :origin origin
                 :host host)))
    (multiple-value-bind (history record)
        (%history-record-add-unpruned history record)
      (%prune-history-record-table history)
      (values history record))))
(defun history-record-add-batch (history records)
  "Add RECORDS oldest first, pruning metadata once after the batch."
  (dolist (record records)
    (setf history
          (nth-value 0 (%history-record-add-unpruned history record))))
  (%prune-history-record-table history)
  (values history records))

(defun history-record-for-entry (history entry)
  "Return nshell metadata for ENTRY, including a safe history-kit fallback."
  (or (gethash entry (%history-record-table history))
      (%make-history-record-from-values
       :text (history-kit:history-entry-text entry)
       :timestamp (history-kit:history-entry-timestamp entry)
       :exit-code (history-kit:history-entry-exit-code entry))))

(defun history-record-matches-p (record &key (exit-code :any) cwd origin host
                                             duration-min-ms duration-max-ms)
  "Return true when RECORD satisfies the supplied metadata filters.
ORIGIN is one origin keyword or a list of acceptable origins."
  (let ((duration-ms (history-record-duration-ms record)))
    (and (or (eq exit-code :any)
             (case exit-code
               (:failed (and (integerp (history-record-exit-code record))
                             (not (zerop (history-record-exit-code record)))))
               (:success (eql 0 (history-record-exit-code record)))
               (t (eql exit-code (history-record-exit-code record)))))
         (or (null cwd)
             (and (stringp (history-record-cwd record))
                  (string= cwd (history-record-cwd record))))
         (or (null origin)
             (if (listp origin)
                 (member (history-record-origin record) origin)
                 (eq origin (history-record-origin record))))
         (or (null host)
             (and (stringp (history-record-host record))
                  (string= host (history-record-host record))))
         (or (null duration-min-ms)
             (and (integerp duration-ms)
                  (>= duration-ms duration-min-ms)))
         (or (null duration-max-ms)
             (and (integerp duration-ms)
                  (<= duration-ms duration-max-ms))))))

(defun history-record-filter-token (token)
  "Parse a Ctrl-R metadata token, returning a filter plist or NIL."
  (cond
    ((string= token "status:failed") '(:exit-code :failed))
    ((string= token "status:success") '(:exit-code :success))
    ((string= token "status:ok") '(:exit-code :success))
    ((and (> (length token) 5) (string= "exit:" token :end2 5))
     (let ((value (ignore-errors
                    (parse-integer token :start 5 :junk-allowed nil))))
       (when value (list :exit-code value))))
    ((and (> (length token) 4) (string= "cwd:" token :end2 4))
     (list :cwd (subseq token 4)))
    ((and (> (length token) 7) (string= "origin:" token :end2 7))
     (let ((value (subseq token 7)))
       (cond
         ((string= value "ai") (list :origin '(:ai :proposal :agent)))
         ((member value '("typed" "proposal" "agent") :test #'string=)
          (list :origin (intern (string-upcase value) :keyword))))))
    ((and (> (length token) 5) (string= "host:" token :end2 5))
     (list :host (subseq token 5)))
    ((and (> (length token) 13)
          (string= "duration-min:" token :end2 13))
     (let ((value (ignore-errors
                    (parse-integer token :start 13 :junk-allowed nil))))
       (when (and value (not (minusp value)))
         (list :duration-min-ms value))))
    ((and (> (length token) 13)
          (string= "duration-max:" token :end2 13))
     (let ((value (ignore-errors
                    (parse-integer token :start 13 :junk-allowed nil))))
       (when (and value (not (minusp value)))
         (list :duration-max-ms value))))
    (t nil)))

  (defun %read-history-path (path &key (fix-mode-p t))
    (let ((stream (%open-history-stream path :fix-mode-p fix-mode-p)))
      (if stream
          (with-open-stream (file stream)
            (%read-history-records file))
          (values nil nil))))

  (defun %prepare-history-file (source target &key legacy-p
                                &aux (stamp (%history-path-stamp source)))
    (multiple-value-bind (records problem schema newest-schema)
        (%read-history-path source :fix-mode-p nil)
      (%remember-history-file-snapshot source stamp records problem schema)
      (let ((old-version (or schema 0)))
        (when (> (or newest-schema 0) +history-schema-version+)
          (%report-history-schema-once "read future schema" source newest-schema)
          (return-from %prepare-history-file (values records :future)))
        (handler-case
            (progn
              (when problem
                (%backup-corrupt-history source :fix-mode-p nil))
              (when (< old-version +history-schema-version+)
                (%backup-corrupt-history source :fix-mode-p nil
                                         :suffix (format nil ".pre-v~d-" old-version)))
              (when (or problem (< old-version +history-schema-version+) legacy-p)
                (%write-history-records-atomically target records))
              (setf records (%cap-history-records target records))
              (unless legacy-p
                (with-open-stream (stream (%open-history-stream target))
                  (declare (ignorable stream))))
              (values records problem))
          (error (condition)
            (%report-history-schema-once "migrate" source condition)
            (values records :migration-failed))))))

  (defun %load-history-under-lock (path legacy-path)
    (cond
      ((%history-file-present-p path) (%prepare-history-file path path))
      ((and legacy-path (%history-file-present-p legacy-path))
       (%prepare-history-file legacy-path path :legacy-p t))
      (t (values nil nil))))

  (defun load-history-file (&key read-only-p)
    "Return v3 records oldest first, promoting v2 records with NIL metadata.
READ-ONLY-P prevents migration, repair, and permission changes.
The second value is true when the file was read or is absent, and NIL when the
read failed and was reported."
    (let ((path (history-file-path)))
      (handler-case
          (let* ((legacy-path
                   (unless *history-file-path-override*
                     (%legacy-history-file-path)))
                 (destination-present (%history-file-present-p path))
                 (legacy-present
                   (and legacy-path
                        (%history-file-present-p legacy-path))))
            (when (and read-only-p (or destination-present legacy-present))
              (let ((source (if destination-present path legacy-path)))
                (multiple-value-bind (records problem schema newest-schema)
                    (%read-history-path source :fix-mode-p nil)
                  (declare (ignore schema))
                  (when (> (or newest-schema 0) +history-schema-version+)
                    (%report-history-schema-once "read future schema" source newest-schema))
                  (when problem
                    (%report-history-error "read" source
                                           (format nil "~a history record" problem)))
                  (return-from load-history-file (values records t)))))
            (if (not (or destination-present legacy-present))
                (values nil t)
                (progn
                  (when (and legacy-present (not destination-present))
                    (ensure-directories-exist path))
                  (multiple-value-bind (records status)
                      (%call-with-history-file-lock
                       path
                       (lambda ()
                         (%load-history-under-lock path legacy-path)))
                    (when (and status (not (member status (quote (:future :migration-failed)))))
                      (%report-history-error
                       "read" path
                       (format nil "~a history record" status)))
                    (values records t)))))
        (error (condition)
          (%report-history-error "read" path condition)
          (values nil nil)))))

  (defun %append-to-current-history-file (path record)
    "Append RECORD to PATH, which is in the current format and has room for it.
Return T and, when the snapshot described PATH, its stamps before and after."
    (let ((snapshot (%current-history-file-snapshot path)))
      (with-open-stream (output (%open-history-stream path :append t))
        (file-position output :end)
        (%append-history-record output record)
        (finish-output output))
      (if snapshot
          (let ((before (history-file-snapshot-stamp snapshot))
                (after (%history-path-stamp path)))
            (setf (gethash (history-record-text record)
                           (history-file-snapshot-texts snapshot))
                  t
                  (history-file-snapshot-stamp snapshot) after)
            (incf (history-file-snapshot-count snapshot))
            (values t before after))
          t)))

  (defun %append-history-record-after-reading (path record max-entries)
    (let* ((present (%history-file-present-p path))
           (stamp (%history-path-stamp path))
           (stream (%open-history-stream path :append (not present) :fix-mode-p nil))
           (closed-p nil))
      (unwind-protect
           (multiple-value-bind (records problem schema newest-schema) (%read-history-records stream)
             (%remember-history-file-snapshot path stamp records problem schema)
             (let* ((old-version (or schema 0))
                    (already-present
                      (find (history-record-text record) records
                            :key (function history-record-text) :test (function string=)))
                    (over-limit (> (+ (length records) (if already-present 0 1))
                                   +max-history-records+)))
               (cond
                 ((> (or newest-schema 0) +history-schema-version+)
                  (%report-history-schema-once "read future schema" path newest-schema)
                  nil)
                 ((and max-entries (not already-present) (>= (length records) max-entries))
                  (%validate-history-descriptor (sb-sys:fd-stream-fd stream) path)
                  :full)
                 ((not present)
                  (file-position stream :end)
                  (format stream "~a~d~%" +history-schema-prefix+ +history-schema-version+)
                  (%append-history-record stream record)
                  (finish-output stream)
                  t)
                 ((or problem over-limit (< old-version +history-schema-version+))
                  (close stream)
                  (setf closed-p t)
                  (handler-case
                      (progn
                        (when problem (%backup-corrupt-history path :fix-mode-p nil))
                        (when (< old-version +history-schema-version+)
                          (%backup-corrupt-history path
                            :fix-mode-p nil
                            :suffix (format nil ".pre-v~d-" old-version)))
                        (let ((updated (if already-present records (append records (list record)))))
                          (if over-limit
                              (%cap-history-records path updated)
                              (%write-history-records-atomically path updated)))
                        t)
                    (error (condition)
                      (%report-history-schema-once "migrate" path condition)
                      nil)))
                 (already-present
                  (%validate-history-descriptor (sb-sys:fd-stream-fd stream) path)
                  t)
                 (t
                  (close stream)
                  (setf closed-p t)
                  (%append-to-current-history-file path record)))))
        (unless closed-p (close stream)))))

  (defun %append-history-record-under-lock (path record &key max-entries)
    "Append RECORD unless its text is present, reading PATH only when it changed
since the last snapshot or has to be rotated."
    (let* ((snapshot (%current-history-file-snapshot path))
           (count (if snapshot (history-file-snapshot-count snapshot) 0))
           (already-present
             (and snapshot
                  (gethash (history-record-text record)
                           (history-file-snapshot-texts snapshot))))
           (full (and max-entries (not already-present) (>= count max-entries))))
      (cond
        ((or (null snapshot)
             (not (or already-present full (< count +max-history-records+))))
         (%append-history-record-after-reading path record max-entries))
        ((or already-present full)
         (with-open-stream (stream (%open-history-stream path))
           (declare (ignorable stream)))
         (if full :full t))
        (t (%append-to-current-history-file path record)))))

  (defun append-history-entry (text &key timestamp cwd exit-code duration-ms origin host max-entries)
    "Append TEXT unless already present. With MAX-ENTRIES, return :FULL instead of exceeding the limit.
When the only change to the file was this append, the second and third values
are the file's stamps before and after it."
    (check-type max-entries (or null (integer 0 *)))
    (let ((path (history-file-path)))
      (handler-case
          (progn
            (ensure-directories-exist path)
            (let ((record (or *history-record-to-append*
                              (%make-history-record-from-values
                               :text text
                               :timestamp timestamp
                               :cwd cwd
                               :exit-code exit-code
                               :duration-ms duration-ms
                               :origin origin
                               :host host))))
              (unless (string= text (history-record-text record))
                (error "History record text does not match the appended command."))
              (%call-with-history-file-lock
               path
               (lambda ()
                 (%append-history-record-under-lock path record :max-entries max-entries)))))
        (error (condition)
          (%report-history-error "append to" path condition)
          nil))))
  (defun %history-decimal-p (text &key positive bounded)
    (and (plusp (length text))
         (every (lambda (character) (char<= #\0 character #\9)) text)
         (or (= (length text) 1) (char/= (char text 0) #\0))
         (or (not positive) (not (string= text "0")))
         (or (not bounded)
             (and (<= (length text) 7) (<= (parse-integer text) 1000000)))))

  (defun %history-backup-suffix-p (suffix)
    (cond
      ((uiop:string-prefix-p ".corrupt-" suffix)
       (%history-decimal-p (subseq suffix (length ".corrupt-")) :positive t :bounded t))
      ((uiop:string-prefix-p ".pre-v" suffix)
       (let* ((start (length ".pre-v"))
              (separator (position #\- suffix :start start)))
         (and separator
              (%history-decimal-p (subseq suffix start separator))
              (%history-decimal-p (subseq suffix (1+ separator)) :positive t :bounded t))))
      (t nil)))

  (defun %clear-history-backups (path &key missing-ok-p)
    (let* ((prefix (file-namestring (pathname path)))
           (parent (uiop:pathname-directory-pathname path))
           (failures nil))
      (handler-case
          (let ((directory (handler-case
                               (sb-posix:opendir (sb-ext:native-namestring parent))
                             (sb-posix:syscall-error (condition)
                               (unless (and missing-ok-p
                                            (= (sb-posix:syscall-errno condition) sb-posix:enoent))
                                 (error condition))))))
            (when directory
              (unwind-protect
                 (loop for entry = (sb-posix:readdir directory)
                       until (sb-alien:null-alien entry)
                       for name = (sb-posix:dirent-name entry)
                       when (and (uiop:string-prefix-p prefix name)
                                 (%history-backup-suffix-p (subseq name (length prefix))))
                         do (let ((candidate (concatenate 'string (sb-ext:native-namestring parent) name)))
                              (handler-case
                                  (if (sb-posix:s-isreg
                                       (sb-posix:stat-mode (sb-posix:lstat candidate)))
                                      (sb-posix:unlink candidate)
                                      (push candidate failures))
                                (error () (push candidate failures)))))
                (sb-posix:closedir directory))))
        (error () (push (sb-ext:native-namestring parent) failures)))
      failures))

  (defun %history-base36-p (text)
    (and (plusp (length text))
         (every (lambda (character)
                  (or (char<= #\0 character #\9)
                      (char<= #\a character #\z)
                      (char<= #\A character #\Z)))
                text)))

  (defun %history-temporary-suffix-p (suffix)
    (when (and (plusp (length suffix)) (char= (char suffix 0) #\.))
      (let ((middle (position #\. suffix :start 1)))
        (when middle
          (let ((end (position #\. suffix :start (1+ middle))))
            (and end
                 (string= suffix ".tmp" :start1 end)
                 (%history-decimal-p (subseq suffix 1 middle) :positive t)
                 (%history-base36-p (subseq suffix (1+ middle) end))))))))

  (defun %history-rotation-member-p (name)
    (or (member name '("manifest" "original" "older" "newer") :test #'string=)
        (and (uiop:string-prefix-p "archive-" name)
             (%history-decimal-p (subseq name (length "archive-")) :positive t :bounded t))
        (let ((dot (position #\. name)))
          (and dot
               (%history-temporary-suffix-p (subseq name dot))
               (let ((base (subseq name 0 dot)))
                 (or (member base '("original" "older" "newer") :test #'string=)
                     (and (uiop:string-prefix-p "archive-" base)
                          (%history-decimal-p (subseq base (length "archive-"))
                                              :positive t :bounded t))))))))

  (defun %history-rotation-directory-suffix-p (suffix)
    (cond
      ((uiop:string-prefix-p ".rotation-stage-" suffix)
       (let ((token (subseq suffix (length ".rotation-stage-"))))
         (and (= (length token) 6) (%history-base36-p token))))
      ((uiop:string-prefix-p ".rotation.done." suffix)
       (let* ((start (length ".rotation.done."))
              (dot (position #\. suffix :start start)))
         (and dot
              (%history-decimal-p (subseq suffix start dot) :positive t)
              (%history-base36-p (subseq suffix (1+ dot))))))
      (t nil)))

  (defun %history-artifact-file-suffix-p (suffix)
    (or (and (plusp (length suffix)) (char= (char suffix 0) #\.)
             (%history-decimal-p (subseq suffix 1) :positive t :bounded t))
        (%history-temporary-suffix-p suffix)
        (and (plusp (length suffix)) (char= (char suffix 0) #\.)
             (let ((dot (position #\. suffix :start 1)))
               (and dot
                    (%history-decimal-p (subseq suffix 1 dot) :positive t :bounded t)
                    (%history-temporary-suffix-p (subseq suffix dot)))))))

  (defun %remove-history-regular-file (path)
    (handler-case
        (if (sb-posix:s-isreg (sb-posix:stat-mode (sb-posix:lstat path)))
            (progn (sb-posix:unlink path) nil)
            (list path))
      (error () (list path))))

  (defun %clear-history-rotation-directory (path)
    (handler-case
        (if (not (sb-posix:s-isdir (sb-posix:stat-mode (sb-posix:lstat path))))
            (list path)
            (let ((directory (sb-posix:opendir path))
                  (failures nil))
              (unwind-protect
                   (loop for entry = (sb-posix:readdir directory)
                         until (sb-alien:null-alien entry)
                         for name = (sb-posix:dirent-name entry)
                         when (%history-rotation-member-p name)
                           do (setf failures
                                    (nconc failures
                                           (%remove-history-regular-file
                                            (format nil "~a/~a" path name)))))
                (sb-posix:closedir directory))
              (handler-case (sb-posix:rmdir path)
                (error () (push path failures)))
              failures))
      (error () (list path))))

  (defun %clear-history-artifacts (path)
    (let* ((prefix (file-namestring (pathname path)))
           (parent (uiop:pathname-directory-pathname path))
           (failures nil))
      (handler-case
          (let ((directory (sb-posix:opendir (namestring parent))))
            (unwind-protect
                 (loop for entry = (sb-posix:readdir directory)
                       until (sb-alien:null-alien entry)
                       for name = (sb-posix:dirent-name entry)
                       when (uiop:string-prefix-p prefix name)
                         do (let ((suffix (subseq name (length prefix))))
                              (cond
                                ((%history-artifact-file-suffix-p suffix)
                                 (setf failures (nconc failures (%remove-history-regular-file
                                                                (concatenate 'string (sb-ext:native-namestring parent) name)))))
                                ((%history-rotation-directory-suffix-p suffix)
                                 (setf failures (nconc failures (%clear-history-rotation-directory
                                                                (concatenate 'string (sb-ext:native-namestring parent) name))))))))
              (sb-posix:closedir directory)))
        (error () (push (sb-ext:native-namestring parent) failures)))
      failures))

  (defun %mutate-history-file (operation rewrite &key after-write)
  (if (not *history-file-mutations-enabled-p*)
      t
      (let ((path (history-file-path))
            (rewritten-p nil))
        (handler-case
            (progn
              (ensure-directories-exist path)
              (%call-with-history-file-lock
               path
               (lambda ()
                 (multiple-value-bind (records status)
                     (%load-history-under-lock
                      path
                      (unless *history-file-path-override*
                        (%legacy-history-file-path)))
                   (when (member status '(:future :migration-failed))
                     (return-from %mutate-history-file nil))
                   (when status
                     (error "Unable to read history records: ~a." status))
                   (multiple-value-bind (updated-records changed-p)
                       (funcall rewrite records)
                     (when changed-p
                       (%write-history-records-atomically
                        path updated-records)
                       (setf rewritten-p t)
                       (when after-write (funcall after-write path)))))))
              t)
          (error (condition)
            (%report-history-error operation path condition)
            (values nil rewritten-p))))))
  (defun clear-history-file ()
  (%mutate-history-file
   "clear"
   (lambda (records)
     (declare (ignore records))
     (values nil t))
   :after-write
   (lambda (path)
     (let ((failures (nconc (%clear-history-backups path)
                            (%clear-history-artifacts path))))
       (unless *history-file-path-override*
         (let ((legacy (%legacy-history-file-path)))
           (setf failures (nconc failures (%clear-history-backups legacy :missing-ok-p t)))
           (handler-case
               (when (%history-file-present-p legacy)
                 (setf failures (nconc failures (%remove-history-regular-file (sb-ext:native-namestring legacy)))))
             (error () (push (sb-ext:native-namestring legacy) failures)))))
       (when failures
         (dolist (failure failures)
           (%report-history-error "remove" (sb-ext:parse-native-namestring failure) "unable to remove history artifact"
                                  :full-path-p t))
         (error "Unable to remove history backups: ~{~a~^, ~}" failures))))))
  (defun delete-history-entry (text)
  (check-type text string)
  (%mutate-history-file
   "delete from"
   (lambda (records)
     (let ((remaining (remove text records
                             :key #'history-record-text
                             :test #'string=)))
       (values remaining (/= (length remaining) (length records)))))))



