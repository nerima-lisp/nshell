(in-package #:nshell/test)

(defun %socket-test-uid () (sb-unix:unix-getuid))

(defun %socket-test-mode (path)
  (logand #o777 (sb-posix:stat-mode (sb-posix:stat path))))

(describe "session socket path"
  (it "uses XDG_RUNTIME_DIR/nshell when it is set"
    (expect "/run/user/1000/nshell/s_abc123.sock"
            :to-equal (nshell.feature.machine:session-socket-path
                       "s_abc123" :runtime-dir "/run/user/1000" :tmpdir "/tmp" :uid 1000)))

  (it "falls back to TMPDIR/nshell-UID without a runtime directory"
    (expect "/var/tmp/nshell-501/s_abc123.sock"
            :to-equal (nshell.feature.machine:session-socket-path
                       "s_abc123" :runtime-dir nil :tmpdir "/var/tmp/" :uid 501))
    (expect "/tmp/nshell-501/s_abc123.sock"
            :to-equal (nshell.feature.machine:session-socket-path
                       "s_abc123" :runtime-dir "" :tmpdir nil :uid 501)))

  (it "keeps the path within the macOS sun_path limit of 104 bytes"
    (let* ((long (format nil "/~A" (make-string 120 :initial-element #\a)))
           (path (nshell.feature.machine:session-socket-path
                  "s_abc123" :runtime-dir long :tmpdir long :uid 501)))
      (expect (< (length path) 104) :to-be-truthy)
      (expect "/tmp/nshell-501/" :to-equal (subseq path 0 16))))

  (it "replaces characters outside [A-Za-z0-9_-] in the session id"
    (expect "/tmp/nshell-1/s_a_b.sock"
            :to-equal (nshell.feature.machine:session-socket-path
                       "s_a/b" :runtime-dir nil :tmpdir "/tmp" :uid 1))))

(describe "session socket"
  (it "creates the directory with mode 0700 even under a permissive umask"
    (host-kit:with-temporary-directory (root)
      (let* ((dir (format nil "~Anshell-x/" (sb-ext:native-namestring root)))
             (old (sb-posix:umask 0)))
        (unwind-protect (nshell.feature.machine:session-socket-prepare-directory dir)
          (sb-posix:umask old))
        (expect #o700 :to-equal (%socket-test-mode dir)))))

  (it "rejects an existing directory that others can enter"
    (host-kit:with-temporary-directory (root)
      (let ((dir (format nil "~Aopen/" (sb-ext:native-namestring root))))
        (sb-posix:mkdir (string-right-trim "/" dir) #o755)
        (sb-posix:chmod (string-right-trim "/" dir) #o755)
        (expect (lambda () (nshell.feature.machine:session-socket-prepare-directory dir))
                :to-throw))))

  (it "rejects a symbolic link in place of the directory"
    (host-kit:with-temporary-directory (root)
      (let* ((base (sb-ext:native-namestring root))
             (target (format nil "~Atarget" base))
             (link (format nil "~Alink" base)))
        (sb-posix:mkdir target #o700)
        (sb-posix:symlink target link)
        (expect (lambda () (nshell.feature.machine:session-socket-prepare-directory
                            (format nil "~A/" link)))
                :to-throw))))

  (it "binds a 0600 socket, accepts a same-uid peer and carries lines both ways"
    (host-kit:with-temporary-directory (root)
      (let* ((path (nshell.feature.machine:session-socket-path
                    "s_t1" :runtime-dir (string-right-trim "/" (sb-ext:native-namestring root))
                    :tmpdir "/tmp" :uid (%socket-test-uid)))
             (listener (nshell.feature.machine:session-socket-listen path)))
        (unwind-protect
             (progn
               (expect #o600 :to-equal (%socket-test-mode path))
               (let* ((client (nshell.feature.machine:session-socket-connect path))
                      (server (nshell.feature.machine:session-socket-accept listener)))
                 (expect (and server t) :to-be-truthy)
                 (write-line "ping" client)
                 (finish-output client)
                 (expect "ping" :to-equal (read-line server))
                 (write-line "pong" server)
                 (finish-output server)
                 (expect "pong" :to-equal (read-line client))
                 (close client)
                 (close server)))
          (nshell.feature.machine:session-socket-close listener))
        (expect (probe-file path) :to-be nil))))

  (it "refuses a peer whose uid is not the expected one"
    (host-kit:with-temporary-directory (root)
      (let* ((path (nshell.feature.machine:session-socket-path
                    "s_t2" :runtime-dir (string-right-trim "/" (sb-ext:native-namestring root))
                    :tmpdir "/tmp" :uid (%socket-test-uid)))
             (listener (nshell.feature.machine:session-socket-listen path)))
        (unwind-protect
             (let ((client (nshell.feature.machine:session-socket-connect path)))
               (expect (nshell.feature.machine:session-socket-accept
                        listener :uid (1+ (%socket-test-uid)))
                       :to-be nil)
               (ignore-errors (close client)))
          (nshell.feature.machine:session-socket-close listener)))))

  (it "refuses to connect to a listener owned by another uid"
    (host-kit:with-temporary-directory (root)
      (let* ((path (nshell.feature.machine:session-socket-path
                    "s_t4" :runtime-dir (string-right-trim "/" (sb-ext:native-namestring root))
                    :tmpdir "/tmp" :uid (%socket-test-uid)))
             (listener (nshell.feature.machine:session-socket-listen path)))
        (unwind-protect
             (expect (lambda ()
                       (nshell.feature.machine:session-socket-connect
                        path :uid (1+ (%socket-test-uid))))
                     :to-throw)
          (nshell.feature.machine:session-socket-close listener)))))

  (it "discovers the sockets in the session directory"
    (host-kit:with-temporary-directory (root)
      (let* ((runtime (string-right-trim "/" (sb-ext:native-namestring root)))
             (path (nshell.feature.machine:session-socket-path
                    "s_t3" :runtime-dir runtime :tmpdir "/tmp" :uid (%socket-test-uid)))
             (listener (nshell.feature.machine:session-socket-listen path)))
        (unwind-protect
             (expect (list path)
                     :to-equal (nshell.feature.machine:session-socket-discover
                                :runtime-dir runtime :tmpdir "/tmp" :uid (%socket-test-uid)))
          (nshell.feature.machine:session-socket-close listener))))))
