(in-package #:nshell.feature.machine)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix)
  (require :sb-bsd-sockets))

;;; The user-only socket of the shared session (ux/U7).  The socket lives under
;;; $XDG_RUNTIME_DIR/nshell/, or ${TMPDIR:-/tmp}/nshell-$UID/ without it.  The
;;; directory is created first with mode 0700 and checked without following
;;; symlinks; the socket is bound under umask 077 and then set to 0600; every
;;; accepted peer must have the expected uid.

(defconstant +sun-path-limit+ 104
  "The smallest sun_path size among the supported systems (macOS), NUL included.")

(defun %socket-clean-id (session-id)
  (map 'string (lambda (character)
                 (if (or (alphanumericp character) (find character "_-"))
                     (if (< (char-code character) 128) character #\_)
                     #\_))
       session-id))

(defun %socket-nonempty (value)
  (and (stringp value) (plusp (length value)) value))

(defun session-socket-path (session-id &key (runtime-dir (host-kit:getenv "XDG_RUNTIME_DIR"))
                                         (tmpdir (host-kit:getenv "TMPDIR"))
                                         (uid (sb-unix:unix-getuid)))
  "Return the socket path of SESSION-ID, shorter than the sun_path limit.
A runtime or temporary directory that is too long falls back to /tmp."
  (let ((name (format nil "~A.sock" (%socket-clean-id session-id)))
        (candidates
          (append
           (let ((runtime (%socket-nonempty runtime-dir)))
             (when (and runtime (char= #\/ (char runtime 0)))
               (list (format nil "~A/nshell/" (string-right-trim "/" runtime)))))
           (list (format nil "~A/nshell-~D/"
                         (string-right-trim "/" (or (%socket-nonempty tmpdir) "/tmp")) uid)
                 (format nil "/tmp/nshell-~D/" uid)))))
    (dolist (directory candidates
                       (error "no socket path for ~A fits in ~D bytes" name +sun-path-limit+))
      (let ((path (concatenate 'string directory name)))
        (when (< (length (sb-ext:string-to-octets path :external-format :utf-8))
                 +sun-path-limit+)
          (return path))))))

(defun %socket-directory-of (path)
  (subseq path 0 (1+ (position-if (lambda (character) (char= character #\/)) path :from-end t))))

(defun session-socket-prepare-directory (directory &key (uid (sb-unix:unix-getuid)))
  "Create DIRECTORY with mode 0700 when it is missing, then require that it is a
real directory owned by UID that nobody else can enter.  Return its path
without a trailing slash; signal an error otherwise."
  (let ((native (string-right-trim "/" directory)))
    (handler-case (sb-posix:mkdir native #o700)
      (sb-posix:syscall-error (condition)
        (unless (= (sb-posix:syscall-errno condition) sb-posix:eexist)
          (error condition))))
    (let* ((stat (sb-posix:lstat native))
           (mode (sb-posix:stat-mode stat)))
      (unless (sb-posix:s-isdir mode)
        (error "the socket directory ~A is not a real directory" native))
      (unless (= uid (sb-posix:stat-uid stat))
        (error "the socket directory ~A is owned by another user" native))
      (unless (zerop (logand #o077 mode))
        (error "the socket directory ~A is accessible to others" native))
      native)))

(defstruct (session-listener (:constructor %make-session-listener (socket path)))
  socket path)

(defun session-socket-listen (path &key (uid (sb-unix:unix-getuid)))
  "Bind and listen on PATH inside a checked 0700 directory; return the listener.
The socket file is created under umask 077 and then set to 0600."
  (session-socket-prepare-directory (%socket-directory-of path) :uid uid)
  (let ((socket (make-instance 'sb-bsd-sockets:local-socket :type :stream))
        (old-umask (sb-posix:umask #o077)))
    (handler-case
        (unwind-protect
             (progn (sb-bsd-sockets:socket-bind socket path)
                    (sb-posix:chmod path #o600)
                    (sb-bsd-sockets:socket-listen socket 4))
          (sb-posix:umask old-umask))
      (error (condition)
        (ignore-errors (sb-bsd-sockets:socket-close socket))
        (error condition)))
    (%make-session-listener socket path)))

(defun session-socket-peer-uid (socket)
  "Return the uid of the process at the other end of the connected SOCKET."
  (let ((fd (sb-bsd-sockets:socket-file-descriptor socket)))
    #+darwin
    (sb-alien:with-alien ((uid sb-alien:unsigned-int) (gid sb-alien:unsigned-int))
      (let ((status (sb-alien:alien-funcall
                     (sb-alien:extern-alien
                      "getpeereid"
                      (function sb-alien:int sb-alien:int
                                (* sb-alien:unsigned-int) (* sb-alien:unsigned-int)))
                     fd (sb-alien:addr uid) (sb-alien:addr gid))))
        (and (zerop status) uid)))
    #+linux
    (sb-alien:with-alien ((credentials (array sb-alien:unsigned-int 3))
                          (size sb-alien:unsigned-int 12))
      (let ((status (sb-alien:alien-funcall
                     (sb-alien:extern-alien
                      "getsockopt"
                      (function sb-alien:int sb-alien:int sb-alien:int sb-alien:int
                                (* t) (* sb-alien:unsigned-int)))
                     fd 1 17 (sb-alien:alien-sap credentials) (sb-alien:addr size))))
        (and (zerop status) (sb-alien:deref credentials 1))))
    #-(or darwin linux)
    nil))

(defun %socket-stream (socket)
  (sb-bsd-sockets:socket-make-stream socket :input t :output t :buffering :line
                                            :element-type 'character
                                            :external-format :utf-8))

(defun session-socket-accept (listener &key (uid (sb-unix:unix-getuid)))
  "Wait for a connection on LISTENER and return its stream, or NIL after closing
a peer whose uid is not UID.  A closed listener signals an error."
  (let ((client (sb-bsd-sockets:socket-accept (session-listener-socket listener))))
    (if (eql uid (ignore-errors (session-socket-peer-uid client)))
        (%socket-stream client)
        (progn (ignore-errors (sb-bsd-sockets:socket-close client))
               nil))))

(defun session-socket-connect (path &key (uid (sb-unix:unix-getuid)))
  "Connect to the session socket at PATH and return a character stream.
Signal an error when the process that listens is not owned by UID."
  (let ((socket (make-instance 'sb-bsd-sockets:local-socket :type :stream)))
    (handler-case
        (progn (sb-bsd-sockets:socket-connect socket path)
               (unless (eql uid (session-socket-peer-uid socket))
                 (error "the socket ~A is not served by this user" path))
               (%socket-stream socket))
      (error (condition)
        (ignore-errors (sb-bsd-sockets:socket-close socket))
        (error condition)))))

(defun session-socket-close (listener)
  "Close LISTENER and remove its socket file."
  (ignore-errors (sb-bsd-sockets:socket-shutdown (session-listener-socket listener) :direction :io))
  (ignore-errors (sb-bsd-sockets:socket-close (session-listener-socket listener)))
  (ignore-errors (sb-posix:unlink (session-listener-path listener)))
  nil)

(defun session-socket-discover (&key (runtime-dir (host-kit:getenv "XDG_RUNTIME_DIR"))
                                  (tmpdir (host-kit:getenv "TMPDIR"))
                                  (uid (sb-unix:unix-getuid)))
  "Return the socket paths in the session directory, sorted."
  (let* ((probe (session-socket-path "x" :runtime-dir runtime-dir :tmpdir tmpdir :uid uid))
         (directory (%socket-directory-of probe)))
    (sort (loop for entry in (directory (concatenate 'string directory "*.sock")
                                        :resolve-symlinks nil)
                collect (sb-ext:native-namestring entry))
          #'string<)))
