(in-package #:nshell.feature.machine)

;;; The full-output store of ux/U6: each session saves cut output under
;;; <root>/s_XXXXXX/, and only the newest sessions are kept. Every directory
;;; and file is created with owner-only permissions and checked without
;;; following symlinks; a check that fails yields NIL so the caller omits path.

(defun output-store-root ()
  "Return the store root as a native directory namestring ending in /:
$XDG_CACHE_HOME/nshell/out/ when XDG_CACHE_HOME is absolute, otherwise
~/.cache/nshell/out/."
  (let ((xdg (host-kit:getenv "XDG_CACHE_HOME")))
    (flet ((under (base suffix)
             (concatenate 'string (string-right-trim "/" base) "/" suffix)))
      (if (and xdg (plusp (length xdg)) (char= #\/ (char xdg 0)))
          (under xdg "nshell/out/")
          (under (sb-ext:native-namestring (user-homedir-pathname))
                 ".cache/nshell/out/")))))

(defstruct (output-session (:constructor %make-output-session (id directory)))
  "ID is the directory's basename; DIRECTORY is its namestring ending in /."
  id directory)

(defun %without-trailing-slash (path)
  (let ((trimmed (string-right-trim "/" path)))
    (if (zerop (length trimmed)) "/" trimmed)))

(defun %errno-p (condition &rest errnos)
  (member (sb-posix:syscall-errno condition) errnos))

(defun %ensure-directories (path)
  "Create the missing directories of PATH with mode 0700."
  (loop for slash = (position #\/ path :start 1)
          then (position #\/ path :start (1+ slash))
        for prefix = (if slash (subseq path 0 slash) path)
        do (handler-case (sb-posix:mkdir prefix #o700)
             (sb-posix:syscall-error (condition)
               (unless (%errno-p condition sb-posix:eexist)
                 (error condition))))
        while slash))

(defun %private-descriptor-refusal (fd type)
  "Return NIL when open descriptor FD is of file TYPE (an S_IF constant), is
owned by this user, and gives group and other no access; otherwise return a
phrase saying which of these fails."
  (let* ((stat (sb-posix:fstat fd))
         (mode (sb-posix:stat-mode stat)))
    (cond ((/= (logand mode sb-posix:s-ifmt) type)
           (if (= type sb-posix:s-ifdir) "is not a directory" "is not a regular file"))
          ((/= (sb-posix:stat-uid stat) (sb-posix:geteuid))
           "is not owned by this user")
          ((/= 0 (logand mode #o077))
           "is accessible by group or other"))))

(defun %private-directory-p (path)
  "Return true when PATH is a real directory owned by this user that group and
other cannot access. A symlink at PATH is refused, not followed. PATH's mode is
never changed: a directory with group or other bits is refused."
  (handler-case
      (let ((fd (sb-posix:open (%without-trailing-slash path)
                               (logior sb-posix:o-rdonly sb-posix:o-nofollow
                                       sb-posix:o-directory))))
        (unwind-protect
             (null (%private-descriptor-refusal fd sb-posix:s-ifdir))
          (sb-posix:close fd)))
    (sb-posix:syscall-error () nil)))

(defvar *output-version-warnings* (make-hash-table :test (function equal) :synchronized t))
(defvar *output-version-warning-lock* (sb-thread:make-mutex :name "output version warnings"))

(defun %output-version-warning (root reason)
  (sb-thread:with-mutex (*output-version-warning-lock*)
    (unless (gethash root *output-version-warnings*)
      (setf (gethash root *output-version-warnings*) t)
      (format *error-output* "nshell: output store: ~a~%" reason))))

(defun %write-initial-output-version (root)
  (loop repeat 32
        for temporary = (format nil "~a.VERSION.~d.~36r.tmp" root (sb-posix:getpid)
                                (random most-positive-fixnum))
        do (handler-case
               (let ((fd (sb-posix:open temporary
                                        (logior sb-posix:o-wronly sb-posix:o-creat
                                                sb-posix:o-excl sb-posix:o-nofollow)
                                        #o600)))
                 (unwind-protect
                      (let ((stream (sb-sys:make-fd-stream
                                     (sb-posix:dup fd) :output t
                                     :element-type (quote character) :external-format :utf-8
                                     :auto-close t)))
                        (unwind-protect
                             (progn
                               (write-line "1" stream)
                               (finish-output stream)
                               (sb-posix:fsync fd))
                          (close stream))
                        (handler-case
                            (sb-posix:link temporary (concatenate (quote string) root "VERSION"))
                          (sb-posix:syscall-error (condition)
                            (unless (%errno-p condition sb-posix:eexist) (error condition))))
                        (let ((dir-fd (sb-posix:open (%without-trailing-slash root)
                                                     (logior sb-posix:o-rdonly sb-posix:o-directory
                                                             sb-posix:o-nofollow))))
                          (unwind-protect (sb-posix:fsync dir-fd) (sb-posix:close dir-fd))))
                   (sb-posix:close fd)
                   (sb-posix:unlink temporary))
                 (return t))
             (sb-posix:syscall-error (condition)
               (unless (%errno-p condition sb-posix:eexist) (error condition))))
        finally (error "Cannot allocate an output version temporary file.")))

(defun %current-output-version-p (path)
  (let ((fd (sb-posix:open path (logior sb-posix:o-rdonly sb-posix:o-nofollow
                                        sb-posix:o-nonblock))))
    (unwind-protect
         (let ((opened (sb-posix:fstat fd))
               (current (sb-posix:lstat path)))
           (when (or (%private-descriptor-refusal fd sb-posix:s-ifreg)
                     (/= (sb-posix:stat-dev opened) (sb-posix:stat-dev current))
                     (/= (sb-posix:stat-ino opened) (sb-posix:stat-ino current))
                     (> (sb-posix:stat-size opened) 32))
             (error "Unsafe output version file."))
           (with-open-stream (stream (sb-sys:make-fd-stream
                                      (sb-posix:dup fd) :input t
                                      :external-format :utf-8 :auto-close t))
             (let ((line (read-line stream nil nil)))
               (and line (plusp (length line))
                    (every (lambda (character) (char<= #\0 character #\9)) line)
                    (= (parse-integer line) 1)
                    (eq (read-line stream nil :eof) :eof)))))
      (sb-posix:close fd))))

(defun %migrate-output-version-zero (root fd)
  (let* ((path (concatenate 'string root "VERSION"))
         (lock-path (concatenate 'string root ".VERSION.lock"))
         (lock (sb-posix:open lock-path (logior sb-posix:o-rdwr sb-posix:o-creat
                                                sb-posix:o-nofollow sb-posix:o-nonblock)
                              #o600)))
    (unwind-protect
         (progn
           (when (or (%private-descriptor-refusal lock sb-posix:s-ifreg)
                     (/= 1 (sb-posix:stat-nlink (sb-posix:fstat lock))))
             (error "Unsafe output version lock."))
           (sb-posix:lockf lock sb-posix:f-lock 0)
           (let ((original (sb-posix:fstat fd))
                 (current (sb-posix:lstat path)))
             (unless (and (= (sb-posix:stat-dev original) (sb-posix:stat-dev current))
                          (= (sb-posix:stat-ino original) (sb-posix:stat-ino current)))
               (return-from %migrate-output-version-zero
                 (if (%current-output-version-p path)
                     t
                     (error "Output version changed during migration.")))))
           (let ((bytes (make-array (sb-posix:stat-size (sb-posix:fstat fd))
                                    :element-type '(unsigned-byte 8))))
             (sb-posix:lseek fd 0 sb-posix:seek-set)
             (with-open-stream (input (sb-sys:make-fd-stream (sb-posix:dup fd) :input t
                                                             :element-type '(unsigned-byte 8)
                                                             :auto-close t))
               (unless (= (length bytes) (read-sequence bytes input))
                 (error "Output version changed during backup.")))
             (unless (and (plusp (length bytes))
                          (loop for byte across bytes
                                for index from 0
                                always (or (= byte 48)
                                           (and (= byte 10) (= index (1- (length bytes)))))))
               (error "Output version changed during migration."))
             (let ((backup
                     (loop for index from 1 to 1000000
                           for name = (format nil "~a.pre-v0-~d" path index)
                           do (handler-case
                                  (return (sb-posix:open name (logior sb-posix:o-wronly
                                                                     sb-posix:o-creat sb-posix:o-excl
                                                                     sb-posix:o-nofollow) #o600))
                                (sb-posix:syscall-error (condition)
                                  (unless (%errno-p condition sb-posix:eexist) (error condition))))
                           finally (error "No free output version backup name."))))
               (unwind-protect
                    (with-open-stream (output (sb-sys:make-fd-stream (sb-posix:dup backup) :output t
                                                                    :element-type '(unsigned-byte 8)
                                                                    :auto-close t))
                      (write-sequence bytes output)
                      (finish-output output)
                      (sb-posix:fsync backup))
                 (sb-posix:close backup)))
             (let ((directory (sb-posix:open (%without-trailing-slash root)
                                              (logior sb-posix:o-rdonly sb-posix:o-directory
                                                      sb-posix:o-nofollow))))
               (unwind-protect (sb-posix:fsync directory) (sb-posix:close directory)))
             (let ((temporary nil) (temporary-fd nil))
               (unwind-protect
                    (progn
                      (loop repeat 32
                            for name = (format nil "~a.VERSION.~d.~36r.tmp" root (sb-posix:getpid)
                                               (random most-positive-fixnum))
                            do (handler-case
                                   (progn (setf temporary-fd
                                                (sb-posix:open name (logior sb-posix:o-wronly
                                                                            sb-posix:o-creat sb-posix:o-excl
                                                                            sb-posix:o-nofollow) #o600)
                                                temporary name)
                                          (return))
                                 (sb-posix:syscall-error (condition)
                                   (unless (%errno-p condition sb-posix:eexist) (error condition))))
                            finally (error "Cannot allocate an output version temporary file."))
                      (with-open-stream (output (sb-sys:make-fd-stream (sb-posix:dup temporary-fd)
                                                                     :output t :external-format :utf-8
                                                                     :auto-close t))
                        (write-line "1" output)
                        (finish-output output)
                        (sb-posix:fsync temporary-fd))
                      (sb-posix:rename temporary path)
                      (setf temporary nil)
                      (let ((directory (sb-posix:open (%without-trailing-slash root)
                                                       (logior sb-posix:o-rdonly sb-posix:o-directory
                                                               sb-posix:o-nofollow))))
                        (unwind-protect (sb-posix:fsync directory) (sb-posix:close directory))))
                 (when temporary-fd (sb-posix:close temporary-fd))
                 (when temporary (sb-posix:unlink temporary)))))
           t)
      (sb-posix:close lock))))

(defun %output-version-writable-p (root)
  (handler-case
      (let* ((root (concatenate (quote string) (%without-trailing-slash root) "/"))
             (path (concatenate (quote string) root "VERSION")))
        (unless (%private-directory-p root)
          (return-from %output-version-writable-p nil))
        (let ((fd (handler-case (sb-posix:open path (logior sb-posix:o-rdonly sb-posix:o-nofollow
                                                             sb-posix:o-nonblock))
                    (sb-posix:syscall-error (condition)
                      (if (%errno-p condition sb-posix:enoent)
                          (progn (%write-initial-output-version root)
                                 (sb-posix:open path (logior sb-posix:o-rdonly sb-posix:o-nofollow
                                                            sb-posix:o-nonblock)))
                          (error condition))))))
          (unwind-protect
               (progn
                 (when (%private-descriptor-refusal fd sb-posix:s-ifreg)
                   (error "Unsafe output version file."))
                 (when (> (sb-posix:stat-size (sb-posix:fstat fd)) 32)
                   (error "Invalid output version file."))
                 (let ((stream (sb-sys:make-fd-stream
                                (sb-posix:dup fd) :input t :element-type (quote character)
                                :external-format :utf-8 :auto-close t)))
                   (unwind-protect
                        (let* ((line (read-line stream nil nil))
                               (version (and line (plusp (length line))
                                             (every (lambda (character)
                                                      (char<= #\0 character #\9)) line)
                                             (parse-integer line))))
                          (unless (and version (eq (read-line stream nil :eof) :eof))
                            (error "Invalid output version file."))
                          (cond ((= version 1) t)
                                ((zerop version) (%migrate-output-version-zero root fd))
                                (t (%output-version-warning root "unsupported schema version") nil)))
                     (close stream))))
            (sb-posix:close fd))))
    (error (condition)
      (%output-version-warning root condition)
      nil)))

(defun %output-session-version-writable-p (session)
  (%output-version-writable-p
   (namestring (uiop:pathname-parent-directory-pathname
                (pathname (output-session-directory session))))))

(defun open-output-session (&key (root (output-store-root)))
  "Create a private session directory under ROOT and return its OUTPUT-SESSION,
or NIL when ROOT or the new directory is not private to this user."
  (handler-case
      (let ((root (concatenate 'string (%without-trailing-slash root) "/")))
        (%ensure-directories (%without-trailing-slash root))
        (when (and (%private-directory-p root) (%output-version-writable-p root))
          (let ((directory (sb-posix:mkdtemp (concatenate 'string root "s_XXXXXX"))))
            (if (%private-directory-p directory)
                (%make-output-session (subseq directory (length root))
                                      (concatenate 'string directory "/"))
                (progn (ignore-errors (sb-posix:rmdir directory))
                       nil)))))
    (sb-posix:syscall-error () nil)))

(defun reopen-output-session (session &key (root (output-store-root)))
  "Return SESSION when its directory under ROOT is private to this user,
creating it again under the same name when another process pruned it, or NIL
when it cannot be made so.  A long-lived session (--mcp) calls this before
each save, since pruning goes by age and an empty directory never ages less."
  (handler-case
      (let* ((root (concatenate 'string (%without-trailing-slash root) "/"))
             (directory (concatenate 'string root (output-session-id session))))
        (%ensure-directories (%without-trailing-slash root))
        (unless (and (%private-directory-p root) (%output-version-writable-p root))
          (return-from reopen-output-session nil))
        (handler-case (sb-posix:mkdir directory #o700)
          (sb-posix:syscall-error (condition)
            (unless (%errno-p condition sb-posix:eexist)
              (error condition))))
        (and (%private-directory-p root)
             (%private-directory-p directory)
             (string= (output-session-directory session)
                      (concatenate 'string directory "/"))
             session))
    (sb-posix:syscall-error () nil)))

(defun %plain-file-name-p (name)
  (and (stringp name)
       (plusp (length name))
       (not (find #\/ name))
       (not (find (code-char 0) name))
       (not (member name '("." "..") :test #'string=))))

(defun output-session-append (session name text)
  "Append TEXT as UTF-8 to file NAME in SESSION's directory with mode 0600 and
return its path, or NIL when NAME is not a plain file name, the session
directory or file is not private to this user, or the write fails.  The file
is created when it does not exist."
  (unless (%plain-file-name-p name)
    (return-from output-session-append nil))
  (unless (%output-session-version-writable-p session)
    (return-from output-session-append nil))
  (unless (%private-directory-p (output-session-directory session))
    (return-from output-session-append nil))
  (let ((path (concatenate 'string (output-session-directory session) name))
        (fd nil))
    (handler-case
        (progn
          (setf fd (sb-posix:open path
                                  (logior sb-posix:o-wronly sb-posix:o-creat
                                          sb-posix:o-append sb-posix:o-nofollow)
                                  #o600))
          (when (%private-descriptor-refusal fd sb-posix:s-ifreg)
            (sb-posix:close fd)
            (setf fd nil)
            (return-from output-session-append nil))
          (let ((stream (handler-case
                            (progn
                              (sb-posix:fchmod fd #o600)
                              (sb-sys:make-fd-stream fd :output t
                                                        :element-type '(unsigned-byte 8)
                                                        :auto-close t))
                          (error (condition)
                            (sb-posix:close fd)
                            (setf fd nil)
                            (error condition)))))
            (setf fd nil)
            (with-open-stream (stream stream)
              (write-sequence (nshell.util:utf-8-octets text) stream)
              (finish-output stream)))
          path)
      (error ()
        (when fd
          (ignore-errors (sb-posix:close fd)))
        nil))))

(defun output-session-truncate-tail (session name bytes)
  "Remove the last BYTES octets of the existing file NAME in SESSION's
directory, and return true, or NIL when NAME is not a plain file name, the
session directory or file is not private to this user, the file is shorter, or
the truncation fails.  Output that a later append may replace uses this."
  (unless (%plain-file-name-p name)
    (return-from output-session-truncate-tail nil))
  (unless (%output-session-version-writable-p session)
    (return-from output-session-truncate-tail nil))
  (unless (%private-directory-p (output-session-directory session))
    (return-from output-session-truncate-tail nil))
  (let ((fd nil))
    (unwind-protect
         (handler-case
             (progn
               (setf fd (sb-posix:open
                         (concatenate 'string (output-session-directory session) name)
                         (logior sb-posix:o-wronly sb-posix:o-nofollow)))
               (let ((size (sb-posix:stat-size (sb-posix:fstat fd))))
                 (and (not (%private-descriptor-refusal fd sb-posix:s-ifreg))
                      (<= bytes size)
                      (progn (sb-posix:ftruncate fd (- size bytes)) t))))
           (error () nil))
      (when fd
        (ignore-errors (sb-posix:close fd))))))

(defun output-session-write (session name text)
  "Write TEXT as UTF-8 to a new file NAME in SESSION's directory with mode 0600
and return its path, or NIL when NAME is not a plain file name, the file
already exists, or the write fails."
  (unless (%plain-file-name-p name)
    (return-from output-session-write nil))
  (unless (%output-session-version-writable-p session)
    (return-from output-session-write nil))
  (let ((path (concatenate 'string (output-session-directory session) name))
        (created nil))
    (handler-case
        (let ((fd (sb-posix:open path
                                 (logior sb-posix:o-wronly sb-posix:o-creat
                                         sb-posix:o-excl sb-posix:o-nofollow)
                                 #o600)))
          (setf created t)
          (let ((stream (handler-case
                            (progn
                              (sb-posix:fchmod fd #o600)
                              (sb-sys:make-fd-stream fd :output t
                                                        :element-type '(unsigned-byte 8)
                                                        :auto-close t))
                          (error (condition)
                            (sb-posix:close fd)
                            (error condition)))))
            (with-open-stream (stream stream)
              ;; Octets, so a raw-byte character is stored as the octet it stands for.
              (write-sequence (nshell.util:utf-8-octets text) stream)
              (finish-output stream)))
          path)
      (error ()
        (when created
          (ignore-errors (sb-posix:unlink path)))
        nil))))

;;; Pruning

(defun %session-name-p (name)
  (and (= (length name) 8)
       (string= "s_" name :end2 2)
       (every (lambda (char) (and (char< char (code-char 128)) (alphanumericp char)))
              (subseq name 2))))

(defun %directory-entries (path)
  "Return the entry names of directory PATH other than . and .."
  (let ((dir (sb-posix:opendir path)))
    (unwind-protect
         (loop for entry = (sb-posix:readdir dir)
               until (sb-alien:null-alien entry)
               for name = (sb-posix:dirent-name entry)
               unless (member name '("." "..") :test #'string=)
                 collect name)
      (sb-posix:closedir dir))))

(defun %lstat-or-nil (path)
  (handler-case (sb-posix:lstat path)
    (sb-posix:syscall-error (condition)
      (if (%errno-p condition sb-posix:enoent) nil (error condition)))))

(defun %file-type (stat)
  (logand (sb-posix:stat-mode stat) sb-posix:s-ifmt))

(defun %ignoring-enoent (function &rest arguments)
  (handler-case (apply function arguments)
    (sb-posix:syscall-error (condition)
      (unless (%errno-p condition sb-posix:enoent)
        (error condition)))))

(defun %delete-session-directory (directory)
  "Unlink the non-directory entries of DIRECTORY, then remove it. Leave it in
place when it holds a subdirectory, which no session creates."
  (let* ((entries (handler-case (%directory-entries directory)
                    (sb-posix:syscall-error (condition)
                      (if (%errno-p condition sb-posix:enoent)
                          (return-from %delete-session-directory t)
                          (error condition)))))
         (paths (mapcar (lambda (name) (concatenate 'string directory "/" name))
                        entries)))
    (when (some (lambda (path)
                  (let ((stat (%lstat-or-nil path)))
                    (and stat (= (%file-type stat) sb-posix:s-ifdir))))
                paths)
      (return-from %delete-session-directory nil))
    (dolist (path paths)
      (%ignoring-enoent #'sb-posix:unlink path))
    (%ignoring-enoent #'sb-posix:rmdir directory)
    t))

(defun prune-output-sessions (&key (root (output-store-root)) (keep 50) except)
  "Delete this user's session directories under ROOT so that at most KEEP
remain, newest by mtime first. EXCEPT (an OUTPUT-SESSION) is never deleted and
counts as one of the KEEP. Return the deleted directories and,
as a second value, a list of (directory . condition) for those that could not
be deleted."
  (let ((root (%without-trailing-slash root))
        (except-directory (and except
                               (%without-trailing-slash
                                (output-session-directory except))))
        (uid (sb-posix:geteuid))
        (deleted '())
        (failed '()))
    (unless (handler-case
                (let ((stat (sb-posix:lstat root)))
                  (and (= (%file-type stat) sb-posix:s-ifdir)
                       (= (sb-posix:stat-uid stat) uid)))
              (sb-posix:syscall-error () nil))
      (return-from prune-output-sessions (values nil nil)))
    (unless (%output-version-writable-p root)
      (return-from prune-output-sessions (values nil nil)))
    (let ((sessions
            (loop for name in (handler-case (%directory-entries root)
                                (sb-posix:syscall-error (condition)
                                  (if (%errno-p condition sb-posix:enoent)
                                      nil
                                      (error condition))))
                  for path = (concatenate 'string root "/" name)
                  for stat = (and (%session-name-p name) (%lstat-or-nil path))
                  when (and stat
                            (= (%file-type stat) sb-posix:s-ifdir)
                            (= (sb-posix:stat-uid stat) uid))
                    collect (cons path (sb-posix:stat-mtime stat)))))
      (setf sessions (sort sessions
                           (lambda (left right)
                             (or (> (cdr left) (cdr right))
                                 (and (= (cdr left) (cdr right))
                                      (string> (car left) (car right)))))))
      ;; EXCEPT counts toward KEEP, so at most KEEP sessions remain in total.
      (let* ((except-present-p (and except-directory
                                    (assoc except-directory sessions :test #'equal)))
             (others (remove except-directory sessions :key #'car :test #'equal))
             (keep-others (if except-present-p (max 0 (1- keep)) keep)))
        (dolist (session (nthcdr keep-others others))
          (let ((directory (car session)))
            (handler-case
                (if (%delete-session-directory directory)
                    (push directory deleted)
                    (push (cons directory :has-subdirectory) failed))
              (error (condition)
                (push (cons directory condition) failed)))))))
    (values (nreverse deleted) (nreverse failed))))
