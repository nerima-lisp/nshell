(in-package #:nshell.infrastructure.acl)
(declaim (ftype function cached-completion-entries))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix))

(defun missing-path-p (path)
  (handler-case (progn (sb-posix:stat path) nil)
    (sb-posix:syscall-error (condition)
      (not (null (member (sb-posix:syscall-errno condition) (list sb-posix:enoent sb-posix:enotdir)))))))

;;; Completion lists a directory on every keystroke, so a directory with
;;; thousands of entries (a busy /tmp) costs a full listing per character. The
;;; cache below keys on the directory's identity and subsecond mtime and ctime.
;;; Completion entries also recheck symlink target kinds because changing a
;;; target elsewhere does not update the containing directory's timestamps.
;;; An unavailable precise stamp bypasses the cache.

(defparameter *directory-listing-cache-ttl-seconds* 5)

(defparameter *directory-listing-cache-limit* 128
  "Entries kept before the cache is dropped whole; walking a deep tree must not
grow it without bound.")

;; Synchronized: Tab completion on the main thread and the autosuggestion
;; worker both read and write it.
(defvar *directory-listing-cache* (make-hash-table :test #'equal :synchronized t))

(defun existing-directory-p (path)
  (ignore-errors (sb-posix:s-isdir (sb-posix:stat-mode (sb-posix:stat path)))))

(defun directory-file-records (directory)
  (let ((root (probe-file directory)))
    (when root
      (let ((path (host-kit:ensure-directory-pathname root)))
        (mapcar
         (lambda (entry)
           (let* ((stat (sb-posix:stat (namestring entry)))
                  (directory-p (sb-posix:s-isdir (sb-posix:stat-mode stat)))
                  (name
                   (if directory-p
                       (car (last (pathname-directory entry)))
                       (file-namestring entry))))
             (list :name name
                   :type (if directory-p "directory" "file")
                   :size (sb-posix:stat-size stat))))
         (append (host-kit:directory-files path) (host-kit:subdirectories path)))))))

(defun clear-directory-listing-cache ()
  (clrhash *directory-listing-cache*))

(defun %directory-listing-path-string (directory)
  (if (stringp directory)
      (cond
        ((string= directory "") "./")
        ((char= (char directory (1- (length directory))) (code-char 47)) directory)
        (t (concatenate (quote string) directory "/")))
      (namestring (host-kit:ensure-directory-pathname directory))))

(defun path-stat-stamp (path)
  "Return (DEV INO SIZE MTIME MTIME-NSEC CTIME CTIME-NSEC) of PATH, following
symlinks, or NIL when PATH cannot be stat'ed or its subsecond times are
unavailable."
  (ignore-errors
    (let ((path (sb-posix::filename path)))
      ;; On 64-bit Linux and Darwin, the long after each st_mtime/st_ctime
      ;; seconds field is the corresponding tv_nsec value.
      #+(and 64-bit (or darwin linux))
      (sb-alien:with-alien
          ((stat-function
            (function sb-alien:int
                      (sb-alien:c-string :not-null t)
                      (* sb-posix::alien-stat))
            :extern #+inode64 "stat$INODE64" #-inode64 "stat")
           (stat sb-posix::alien-stat))
        (when (zerop (sb-alien:alien-funcall
                      stat-function path (sb-alien:addr stat)))
          (flet ((nanoseconds (field)
                   (let ((value
                           (sb-alien:deref
                            (sb-alien:cast
                             (sb-alien:addr (sb-alien:slot stat field))
                             (* sb-posix::time-t))
                            1)))
                     (when (and (<= 0 value) (< value 1000000000))
                       value))))
            (let ((mtime-nanoseconds (nanoseconds 'sb-posix::mtime))
                  (ctime-nanoseconds (nanoseconds 'sb-posix::ctime)))
              (when (and mtime-nanoseconds ctime-nanoseconds)
                (list (sb-alien:slot stat 'sb-posix::dev)
                      (sb-alien:slot stat 'sb-posix::ino)
                      (sb-alien:slot stat 'sb-posix::size)
                      (sb-alien:slot stat 'sb-posix::mtime)
                      mtime-nanoseconds
                      (sb-alien:slot stat 'sb-posix::ctime)
                      ctime-nanoseconds))))))
      #-(and 64-bit (or darwin linux))
      nil)))

(defun %directory-listing-stamp (directory)
  (ignore-errors
    (path-stat-stamp (%directory-listing-path-string directory))))
(defun %directory-listing-cache-key (kind directory)
  (cons kind (ignore-errors
              (%directory-listing-path-string directory))))

(defun %cached-directory-listing (kind directory reader &optional entry-valid-p)
  (let ((key (%directory-listing-cache-key kind directory)))
    (if (null (cdr key))
        (funcall reader directory)
        (let ((stamp (%directory-listing-stamp directory))
              (now (get-universal-time))
              (entry (gethash key *directory-listing-cache*)))
          (if (and stamp
                   entry
                   (equal stamp (first entry))
                   (< (- now (second entry)) *directory-listing-cache-ttl-seconds*)
                   (or (null entry-valid-p)
                       (funcall entry-valid-p (third entry))))
              (third entry)
              (let ((value (funcall reader directory)))
                (if stamp
                    (progn
                      (when (> (hash-table-count *directory-listing-cache*)
                               *directory-listing-cache-limit*)
                        (clear-directory-listing-cache))
                      (setf (gethash key *directory-listing-cache*)
                            (list stamp now value)))
                    (remhash key *directory-listing-cache*))
                value))))))

(defun cached-directory-files (directory)
  (%cached-directory-listing :files directory #'host-kit:directory-files))

(defun cached-subdirectories (directory)
  (%cached-directory-listing :subdirectories directory #'host-kit:subdirectories))
(defun %filesystem-dirent-name (dirent)
  #+linux
  (let ((bytes (make-array 0 :element-type '(unsigned-byte 8) :adjustable t :fill-pointer 0))
        (sap (sb-alien:alien-sap dirent)))
    (loop for index below 256
          for byte = (sb-sys:sap-ref-8 sap (+ sb-posix::offset-of-dirent-name index))
          when (zerop byte) return (nshell.util:octets-to-string bytes)
          do (vector-push-extend byte bytes)
          finally (error "Directory entry name is not terminated.")))
  #-linux
  (sb-posix:dirent-name dirent))

(defun %filesystem-completion-dirent-type-hint (dirent)
  ;; Both supported 64-bit ABIs place d_type before d_name.
  #+(and 64-bit (or darwin linux))
  (sb-sys:sap-ref-8
   (sb-alien:alien-sap dirent)
   (1- sb-posix::offset-of-dirent-name))
  #-(and 64-bit (or darwin linux))
  (let ((ignored dirent))
    (declare (ignore ignored))
    nil))
(defun read-regular-file-bytes (pathname byte-limit)
  (when (and (integerp byte-limit) (plusp byte-limit))
    (let ((fd nil)
          (stream nil))
      (unwind-protect
           (handler-case
               (let ((path (namestring (pathname pathname))))
                 (when (sb-posix:s-isreg
                        (sb-posix:stat-mode (sb-posix:lstat path)))
                   (setf fd
                         (sb-posix:open
                          path
                          (logior sb-posix:o-rdonly
                                  sb-posix:o-nofollow
                                  sb-posix:o-nonblock)))
                   (let ((stat (sb-posix:fstat fd)))
                     (when (sb-posix:s-isreg (sb-posix:stat-mode stat))
                       (setf stream
                             (sb-sys:make-fd-stream
                              fd :input t
                              :element-type (quote (unsigned-byte 8))
                              :auto-close t))
                       (setf fd nil)
                       (let* ((limit (min byte-limit 4096))
                              (bytes
                                (make-array limit
                                            :element-type
                                            (quote (unsigned-byte 8)))))
                         (let ((count (read-sequence bytes stream))) (subseq bytes 0 count)))))))
             (sb-posix:syscall-error () nil)
             (stream-error () nil))
        (when stream
          (ignore-errors (close stream)))
        (when fd
          (ignore-errors (sb-posix:close fd)))))))

(defconstant +preview-image-limit+ (* 2 1024 1024))

(defun %preview-octets-prefix-p (bytes prefix)
  (and (>= (length bytes) (length prefix))
       (loop for byte across prefix for index from 0
             always (= byte (aref bytes index)))))

(defun %preview-image-format (bytes)
  (cond ((%preview-octets-prefix-p bytes #(#x89 #x50 #x4e #x47 #x0d #x0a #x1a #x0a)) :png)
        ((%preview-octets-prefix-p bytes #(#xff #xd8 #xff)) :jpeg)
        ((or (%preview-octets-prefix-p bytes #(#x47 #x49 #x46 #x38 #x37 #x61))
             (%preview-octets-prefix-p bytes #(#x47 #x49 #x46 #x38 #x39 #x61))) :gif)))

(defun %preview-u32 (bytes offset)
  (loop for index from offset below (+ offset 4)
        for value = (aref bytes index) then (+ (ash value 8) (aref bytes index))
        finally (return value)))

(defun %preview-png-crc32 (bytes start end)
  (let ((crc #xffffffff))
    (loop for index from start below end
          do (setf crc (logxor crc (aref bytes index)))
             (dotimes (bit 8)
               (declare (ignorable bit))
               (setf crc (if (oddp crc)
                             (logxor (ash crc -1) #xedb88320)
                             (ash crc -1)))))
    (logxor crc #xffffffff)))

(defun %preview-png-metadata (bytes)
  (unless (eq (%preview-image-format bytes) :png) (return-from %preview-png-metadata nil))
  (let ((length (length bytes)) (offset 8) (width nil) (height nil)
        (image-data-p nil) (idat-closed-p nil) (end-p nil) (first-p t))
    (loop while (<= (+ offset 12) length)
          for size = (%preview-u32 bytes offset)
          for type-start = (+ offset 4)
          for data-start = (+ offset 8)
          for crc-position = (+ data-start size)
          for next = (+ crc-position 4)
          do (when (> next length) (return))
             (unless (= (%preview-u32 bytes crc-position)
                        (%preview-png-crc32 bytes type-start crc-position))
               (return))
             (let ((type (subseq bytes type-start data-start)))
               (cond
                 (first-p
                  (unless (and (= size 13) (equalp type #(#x49 #x48 #x44 #x52)))
                    (return))
                  (setf width (%preview-u32 bytes data-start)
                        height (%preview-u32 bytes (+ data-start 4)))
                  (unless (and (<= 1 width 16384) (<= 1 height 16384)
                               (member (aref bytes (+ data-start 8))
                                       (case (aref bytes (+ data-start 9))
                                         (0 (quote (1 2 4 8 16)))
                                         (2 (quote (8 16)))
                                         (3 (quote (1 2 4 8)))
                                         ((4 6) (quote (8 16)))))
                               (= (aref bytes (+ data-start 10)) 0)
                               (= (aref bytes (+ data-start 11)) 0)
                               (<= (aref bytes (+ data-start 12)) 1))
                    (return)))
                 ((equalp type #(#x49 #x48 #x44 #x52)) (return))
                 ((equalp type #(#x49 #x44 #x41 #x54))
                  (when idat-closed-p (return))
                  (setf image-data-p t))
                 ((equalp type #(#x49 #x45 #x4e #x44))
                  (setf end-p (and (zerop size) (= next length)))
                  (return))
                 (image-data-p (setf idat-closed-p t))))
             (setf first-p nil offset next))
    (when (and width height image-data-p end-p)
      (values t width height))))

(defun %preview-image-valid-p (bytes format)
  (case format
    (:png (%preview-png-metadata bytes))
    ((:jpeg :gif) (eq (%preview-image-format bytes) format))))

(defun read-preview-image (pathname)
  (let ((fd nil) (stream nil))
    (unwind-protect
         (handler-case
             (let* ((path (namestring (truename pathname)))
                    (before (sb-posix:lstat path)))
               (when (sb-posix:s-isreg (sb-posix:stat-mode before))
                 (setf fd (sb-posix:open path (logior sb-posix:o-rdonly
                                                      sb-posix:o-nofollow
                                                      sb-posix:o-nonblock)))
                 (let* ((stat (sb-posix:fstat fd))
                        (size (sb-posix:stat-size stat)))
                   (when (and (sb-posix:s-isreg (sb-posix:stat-mode stat)) (>= size 0))
                     (setf stream (sb-sys:make-fd-stream fd :input t
                                                        :element-type (quote (unsigned-byte 8))
                                                        :auto-close t)
                           fd nil)
                     (let* ((prefix (make-array 16 :element-type (quote (unsigned-byte 8))))
                            (count (read-sequence prefix stream))
                            (format (%preview-image-format (subseq prefix 0 count))))
                       (when format
                         (let ((metadata (list :format format :size size :valid-p nil)))
                           (when (and (<= size +preview-image-limit+) (<= count size))
                             (let* ((bytes (make-array (1+ size) :element-type (quote (unsigned-byte 8))))
                                    (end (progn (replace bytes prefix :end2 count)
                                                (read-sequence bytes stream :start count))))
                               (when (= end size)
                                 (setf bytes (subseq bytes 0 size))
                                 (multiple-value-bind (valid width height)
                                     (%preview-image-valid-p bytes format)
                                   (when valid
                                     (setf (getf metadata :valid-p) t
                                           (getf metadata :bytes) bytes
                                           (getf metadata :width) width
                                           (getf metadata :height) height))))))
                           metadata)))))))
           (file-error () nil)
           (sb-posix:syscall-error () nil)
           (stream-error () nil))
      (when stream (ignore-errors (close stream)))
      (when fd (ignore-errors (sb-posix:close fd))))))

(progn
  (defun %filesystem-completion-symlink-target-kind (entry)
    (handler-case
        (let ((mode (sb-posix:stat-mode (sb-posix:stat (namestring entry)))))
          (cond
            ((sb-posix:s-isdir mode) :directory)
            ((sb-posix:s-isreg mode) :regular-file)
            (t :other)))
      (sb-posix:syscall-error (condition)
        ;; An unreachable target (EACCES, ELOOP) is listed like a dangling
        ;; link; signalling here would drop every entry of the directory.
        (if (member (sb-posix:syscall-errno condition)
                    (list sb-posix:enoent sb-posix:enotdir
                          sb-posix:eacces sb-posix:eloop))
            :missing
            (error condition)))))

  (defun %filesystem-completion-entry-lists-valid-p (entry-lists)
    (every (lambda (target)
             (eq (cdr target)
                 (%filesystem-completion-symlink-target-kind (car target))))
           (getf entry-lists :symlink-target-kinds)))

  (defun %filesystem-completion-entry-lists (directory)
    (let* ((directory-path
             (if (stringp directory)
                 (if (and (plusp (length directory))
                          (char= (char directory (1- (length directory))) #\/))
                     directory
                     (concatenate (quote string) directory "/"))
                 (namestring (host-kit:ensure-directory-pathname directory))))
           (files nil)
           (subdirectories nil)
           (symlink-target-kinds nil))
      ;; On 64-bit Darwin d_type is the byte before the generated d_name offset.
      ;; Keep unknown types and symlinks on the lstat path below.
      (labels ((entry-path (name)
                 (concatenate (quote string) directory-path name))
               (entry-value (path directory-p)
                 (let ((pathname (ignore-errors (pathname path))))
                   (if (and pathname
                            (not (wild-pathname-p pathname))
                            (string= path (namestring pathname)))
                       (if directory-p
                           (host-kit:ensure-directory-pathname pathname)
                           pathname)
                       (if directory-p
                           (concatenate (quote string) path "/")
                           path))))
               (entry-kind (path type-hint)
                 ;; Darwin DT_DIR and DT_REG are 4 and 8; other values fall back.
                 (case type-hint
                   (4 :directory)
                   (8 :regular-file)
                   (otherwise
                    (let ((mode (sb-posix:stat-mode (sb-posix:lstat path))))
                      (cond
                        ((sb-posix:s-isreg mode) :regular-file)
                        ((sb-posix:s-isdir mode) :directory)
                        ((sb-posix:s-islnk mode) :symbolic-link)
                        (t :other))))))
               (visit-entries ()
                 (let ((stream (sb-posix:opendir directory-path)))
                   (unwind-protect
                        (let ((entries
                                (sort
                                 (loop for dirent = (sb-posix:readdir stream)
                                       while (and dirent
                                                  (not (sb-alien:null-alien dirent)))
                                       for name = (%filesystem-dirent-name dirent)
                                       for type-hint = #+linux
                                       (and (find-if #'nshell.util:raw-byte-char-p name)
                                            (%filesystem-completion-dirent-type-hint dirent))
                                       #-linux (%filesystem-completion-dirent-type-hint dirent)
                                       unless (member name (list "." "..")
                                                      :test (function string=))
                                         collect (cons name type-hint))
                                 (function string<)
                                 :key (function car))))
                          (dolist (record entries)
                            (let* ((name (car record))
                                   (path (entry-path name))
                                   (kind (entry-kind path (cdr record))))
                              (case kind
                                (:regular-file
                                 (push (entry-value path nil) files))
                                (:directory
                                 (push (entry-value path t) subdirectories))
                                (:symbolic-link
                                 (let ((target-kind
                                         (%filesystem-completion-symlink-target-kind
                                          path)))
                                   (push (cons path target-kind) symlink-target-kinds)
                                   (case target-kind
                                     (:directory
                                      (push (entry-value path t) subdirectories))
                                     ((:regular-file :missing)
                                      (push (entry-value path nil) files))))))))
                     (sb-posix:closedir stream))))))
        (visit-entries)
        (list :files (nreverse files)
              :subdirectories (nreverse subdirectories)
              :symlink-target-kinds (nreverse symlink-target-kinds)))))

  (defun %cached-filesystem-completion-entry-lists (directory)
    (%cached-directory-listing :filesystem-completion-entries
                               directory
                               #'%filesystem-completion-entry-lists
                               #'%filesystem-completion-entry-lists-valid-p))

  (defun cached-completion-directory-files (directory)
    (getf (%cached-filesystem-completion-entry-lists directory) :files))

  (defun cached-completion-subdirectories (directory)
    (getf (%cached-filesystem-completion-entry-lists directory) :subdirectories))

  (defun make-host-filesystem ()
  (nshell.domain.filesystem:make-filesystem
   :directory-files #'cached-completion-directory-files
   :subdirectories #'cached-completion-subdirectories
   :completion-entries #'cached-completion-entries
   :executable-p #'executable-file-p
   :directory-map #'map-path-command-directories
   :directory-p #'existing-directory-p)))
(progn
  (defun %filesystem-completion-entry-batch-valid-p (entry-batch)
    (every (lambda (target)
             (eq (cdr target)
                 (%filesystem-completion-symlink-target-kind (car target))))
           (getf entry-batch :symlink-target-kinds)))

  (defun %filesystem-completion-entry-batch (directory)
    (let* ((directory-path (%directory-listing-path-string directory))
           (directories nil)
           (files nil)
           (unknown nil)
           (symlink-target-kinds nil))
      (labels ((entry-path (name)
                 (concatenate 'string directory-path name))
               (entry-kind (name type-hint)
                 (case type-hint
                   (4 (values :directory nil))
                   (8 (values :regular-file nil))
                   (otherwise
                    (let* ((path (entry-path name))
                           (mode (sb-posix:stat-mode (sb-posix:lstat path))))
                      (values
                       (cond
                         ((sb-posix:s-isreg mode) :regular-file)
                         ((sb-posix:s-isdir mode) :directory)
                         ((sb-posix:s-islnk mode) :symbolic-link)
                         (t :unknown))
                       path)))))
               (record-entry (name kind path)
                 (case kind
                   (:directory
                    (push
                     (nshell.domain.filesystem:make-filesystem-completion-entry
                      :name name :kind :directory)
                     directories))
                   (:regular-file
                    (push
                     (nshell.domain.filesystem:make-filesystem-completion-entry
                      :name name :kind :regular-file)
                     files))
                   (:symbolic-link
                    (let* ((target-kind
                             (%filesystem-completion-symlink-target-kind path))
                           (entry
                             (nshell.domain.filesystem:make-filesystem-completion-entry
                              :name name :kind :symbolic-link
                              :target-kind (if (eq target-kind :other)
                                               :unknown
                                               target-kind))))
                      (push (cons path target-kind) symlink-target-kinds)
                      (cond
                        ((eq target-kind :directory)
                         (push entry directories))
                        ((member target-kind '(:regular-file :missing))
                         (push entry files))
                        (t
                         (push entry unknown)))))
                   (otherwise
                    (push
                     (nshell.domain.filesystem:make-filesystem-completion-entry
                      :name name :kind :unknown)
                     unknown))))
               (visit-entries ()
                 (let ((stream (sb-posix:opendir directory-path)))
                   (unwind-protect
                        (let ((entries
                                (sort
                                 (loop for dirent = (sb-posix:readdir stream)
                                       while (and dirent
                                                  (not (sb-alien:null-alien dirent)))
                                       for type-hint = (%filesystem-completion-dirent-type-hint dirent)
                                       for name = (%filesystem-dirent-name dirent)
                                       unless (member name '("." "..")
                                                      :test #'string=)
                                         collect (cons name type-hint))
                                 #'string<
                                 :key #'car)))
                          (dolist (record entries)
                            (let ((name (car record)))
                              (multiple-value-bind (kind path)
                                  (entry-kind name (cdr record))
                                (record-entry name kind path)))))
                     (sb-posix:closedir stream)))))
        (visit-entries)
        (list :entries (append (nreverse directories)
                               (nreverse files)
                               (nreverse unknown))
              :symlink-target-kinds (nreverse symlink-target-kinds)))))

  (defun %cached-filesystem-completion-entry-batch (directory)
    (%cached-directory-listing :filesystem-completion-entry-batch
                               directory
                               #'%filesystem-completion-entry-batch
                               #'%filesystem-completion-entry-batch-valid-p))

  (defun cached-completion-entries (directory)
    (getf (%cached-filesystem-completion-entry-batch directory) :entries)))
