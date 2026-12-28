(in-package #:nshell/test)

(describe "history-clear-backups"
  (it "clear-removes-backups-but-delete-does-not"
    (:tags '(:history-session-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (backups (mapcar (lambda (suffix) (concatenate 'string path suffix))
                              '(".corrupt-1" ".pre-v0-1" ".pre-v42-12")))
             (unrelated (concatenate 'string path ".corrupt-abc"))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (dolist (file (cons unrelated backups))
          (with-open-file (stream file :direction :output :if-exists :error)
            (write-string "saved" stream)))
        (expect t :to-be (nshell.infrastructure.persistence:delete-history-entry "example"))
        (dolist (file backups) (expect (probe-file file) :to-be-truthy))
        (expect t :to-be (nshell.infrastructure.persistence:clear-history-file))
        (dolist (file backups) (expect (probe-file file) :to-be-null))
        (expect (probe-file unrelated) :to-be-truthy))))
  (it "clear-reports-a-backup-symlink-and-keeps-its-target"
    (:tags '(:history-session-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (target (namestring (merge-pathnames "target" directory)))
             (link (concatenate 'string path ".corrupt-1"))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (with-open-file (stream target :direction :output :if-exists :error)
          (write-string "saved" stream))
        (sb-posix:symlink target link)
        (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
        (expect (search link (get-output-stream-string *error-output*)) :to-be-truthy)
        (expect "saved" :to-equal (uiop:read-file-string target))))))

(describe "history-clear-artifacts"
  (it "clear-ignores-unrelated-bracket-names"
    (:tags '(:history-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (unrelated (mapcar (lambda (suffix) (concatenate 'string path suffix))
                                '("[" "-[" "_[" " [")))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (dolist (file unrelated)
          (sb-posix:close (sb-posix:open file (logior sb-posix:o-creat sb-posix:o-wronly) #o600)))
        (loop for n from 1 to 200 do
          (with-open-file (stream (format nil "~a.~d" path n) :direction :output)
            (write-string "saved" stream)))
        (expect t :to-be (nshell.infrastructure.persistence:clear-history-file))
        (loop for n from 1 to 200 do (expect (probe-file (format nil "~a.~d" path n)) :to-be-null))
        (dolist (file unrelated) (expect (sb-posix:lstat file) :to-be-truthy)))))
  (it "clear-skips-unrelated-brackets-and-continues-after-failure"
    (:tags '(:history-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (target (namestring (merge-pathnames "target" directory)))
             (link (concatenate 'string path ".1"))
             (unrelated (mapcar (lambda (suffix) (concatenate 'string path suffix))
                                '("[" "-[" "_[" " [")))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (with-open-file (stream target :direction :output) (write-string "kept" stream))
        (dolist (file unrelated)
          (sb-posix:close (sb-posix:open file (logior sb-posix:o-creat sb-posix:o-wronly) #o600)))
        (loop for n from 2 to 200 do
          (with-open-file (stream (format nil "~a.~d" path n) :direction :output)
            (write-string "saved" stream)))
        (sb-posix:symlink target link)
        (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
        (expect (search link (get-output-stream-string *error-output*)) :to-be-truthy)
        (expect (sb-posix:s-islnk (sb-posix:stat-mode (sb-posix:lstat link))) :to-be-truthy)
        (expect "kept" :to-equal (uiop:read-file-string target))
        (loop for n from 2 to 200 do (expect (probe-file (format nil "~a.~d" path n)) :to-be-null))
        (dolist (file unrelated) (expect (sb-posix:lstat file) :to-be-truthy)))))
  (it "clear-reports-artifact-member-symlinks"
    (:tags '(:history-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (target (namestring (merge-pathnames "target" directory)))
             (stage (concatenate 'string path ".rotation-stage-Ab12cd"))
             (links (list (concatenate 'string path ".1")
                          (concatenate 'string path ".123.abc.tmp")
                          (format nil "~a/original" stage)))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (with-open-file (stream target :direction :output) (write-string "kept" stream))
        (sb-posix:mkdir stage #o700)
        (dolist (link links) (sb-posix:symlink target link))
        (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
        (let ((message (get-output-stream-string *error-output*)))
          (dolist (link links)
            (expect (search link message) :to-be-truthy)
            (expect (sb-posix:s-islnk (sb-posix:stat-mode (sb-posix:lstat link))) :to-be-truthy)))
        (expect "kept" :to-equal (uiop:read-file-string target)))))
  (it "clear-resumes-rotation-before-clearing"
    (:tags '(:history-rotation-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (journal (concatenate 'string path ".rotation"))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (sb-posix:mkdir journal #o700)
        (with-open-file (stream (format nil "~a/manifest" journal)
                                :direction :output :if-exists :error)
          (finish-output stream))
        (dolist (name '("original" "older" "newer"))
          (uiop:copy-file path (format nil "~a/~a" journal name)))
        (expect t :to-be (nshell.infrastructure.persistence:clear-history-file))
        (expect (probe-file journal) :to-be-null)
        (expect (nshell.infrastructure.persistence:load-history-file) :to-be-null))))
  (it "clear-does-not-remove-a-rotation-that-cannot-resume"
    (:tags '(:history-rotation-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (journal (concatenate 'string path ".rotation"))
             (backup (concatenate 'string path ".corrupt-1"))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (sb-posix:mkdir journal #o700)
        (with-open-file (stream backup :direction :output :if-exists :error)
          (write-string "saved" stream))
        (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
        (expect (probe-file journal) :to-be-truthy)
        (expect "saved" :to-equal (uiop:read-file-string backup)))))
  (it "clear-removes-archives-temporaries-and-rotation-work"
    (:tags '(:history-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (files (mapcar (lambda (suffix) (concatenate 'string path suffix))
                            '(".1" ".2" ".123.abc.tmp" ".2.123.abc.tmp")))
             (unrelated (mapcar (lambda (suffix) (concatenate 'string path suffix))
                                '(".1x" ".bak" ".foo.tmp")))
             (stage (concatenate 'string path ".rotation-stage-Ab12cd"))
             (done (concatenate 'string path ".rotation.done.123.abc"))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (dolist (file (append files unrelated))
          (with-open-file (stream file :direction :output :if-exists :error)
            (write-string "saved" stream)))
        (dolist (dir (list stage done))
          (sb-posix:mkdir dir #o700)
          (dolist (name '("manifest" "original" "older" "newer" "archive-1"
                          "original.123.abc.tmp" "archive-1.123.abc.tmp"))
            (with-open-file (stream (format nil "~a/~a" dir name)
                                    :direction :output :if-exists :error)
              (write-string "saved" stream))))
        (expect t :to-be (nshell.infrastructure.persistence:clear-history-file))
        (dolist (file (append files (list stage done)))
          (expect (probe-file file) :to-be-null))
        (dolist (file unrelated) (expect (probe-file file) :to-be-truthy)))))
  (it "clear-keeps-unknown-rotation-contents-and-reports-them"
    (:tags '(:history-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (stage (concatenate 'string path ".rotation-stage-Ab12cd"))
             (unknown (format nil "~a/unknown" stage))
             (manifest-temp (format nil "~a/manifest.123.abc.tmp" stage))
             (double-temp (format nil "~a/original.1.a.tmp.2.b.tmp" stage))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (sb-posix:mkdir stage #o700)
        (with-open-file (stream unknown :direction :output :if-exists :error)
          (write-string "kept" stream))
        (dolist (file (list manifest-temp double-temp))
          (with-open-file (stream file :direction :output :if-exists :error)
            (write-string "kept" stream)))
        (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
        (expect (search stage (get-output-stream-string *error-output*)) :to-be-truthy)
        (dolist (file (list unknown manifest-temp double-temp))
          (expect "kept" :to-equal (uiop:read-file-string file))))))
  (it "clear-reports-a-rotation-directory-symlink"
    (:tags '(:history-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (target (namestring (merge-pathnames "target/" directory)))
             (target-file (concatenate 'string target "original"))
             (link (concatenate 'string path ".rotation-stage-Ab12cd"))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (sb-posix:mkdir target #o700)
        (with-open-file (stream target-file :direction :output :if-exists :error)
          (write-string "kept" stream))
        (sb-posix:symlink target link)
        (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
        (expect (search link (get-output-stream-string *error-output*)) :to-be-truthy)
        (expect "kept" :to-equal (uiop:read-file-string target-file))))))

(describe "history-clear-legacy"
  (it "clear-handles-missing-and-special-character-home"
    (:tags '(:history-legacy-clear))
    (host-kit:with-temporary-directory (root)
      (let ((old-home (sb-ext:posix-getenv "HOME"))
            (old-xdg (sb-ext:posix-getenv "XDG_DATA_HOME"))
            (data (namestring (merge-pathnames "data/" root)))
            (nshell.infrastructure.persistence:*history-file-path-override* nil)
            (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (unwind-protect
             (progn
               (sb-posix:setenv "XDG_DATA_HOME" data 1)
               (dolist (name '("missing" "home[" "home*"))
                 (let* ((home (concatenate 'string (namestring root) name))
                        (legacy (concatenate 'string home "/.nshell_history"))
                        (backup (concatenate 'string legacy ".corrupt-1")))
                   (unless (string= name "missing")
                     (sb-posix:mkdir home #o700))
                   (sb-posix:setenv "HOME" home 1)
                   (nshell.infrastructure.persistence:append-history-entry "example")
                   (unless (string= name "missing")
                     (dolist (file (list legacy backup))
                       (sb-posix:close (sb-posix:open file (logior sb-posix:o-creat sb-posix:o-wronly) #o600))))
                   (expect t :to-be (nshell.infrastructure.persistence:clear-history-file))
                   (unless (string= name "missing")
                     (expect nil :to-be (nshell.infrastructure.persistence::%history-file-present-p
                                         (sb-ext:parse-native-namestring legacy)))
                     (expect nil :to-be (nshell.infrastructure.persistence::%history-file-present-p
                                         (sb-ext:parse-native-namestring backup)))))))
          (if old-home (sb-posix:setenv "HOME" old-home 1) (sb-posix:unsetenv "HOME"))
          (if old-xdg (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1) (sb-posix:unsetenv "XDG_DATA_HOME"))))))
  (it "clear-delete-and-load-read-the-legacy-source-under-special-character-home"
    (:tags '(:history-legacy-clear))
    (host-kit:with-temporary-directory (root)
      (let ((old-home (sb-ext:posix-getenv "HOME"))
            (old-xdg (sb-ext:posix-getenv "XDG_DATA_HOME"))
            (nshell.infrastructure.persistence:*history-file-path-override* nil)
            (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (flet ((present-p (path)
                 (nshell.infrastructure.persistence::%history-file-present-p
                  (sb-ext:parse-native-namestring path)))
               (texts ()
                 (mapcar #'nshell.infrastructure.persistence:history-record-text
                         (nshell.infrastructure.persistence:load-history-file))))
          (unwind-protect
               (loop for name in '("home[" "home*" "home?" "home\\")
                     for number from 0
                     do (dolist (operation '(:clear :delete :load))
                          (let* ((case-root (format nil "~a~d-~(~a~)/"
                                                    (namestring root) number operation))
                                 (home (concatenate 'string case-root name))
                                 (legacy (concatenate 'string home "/.nshell_history")))
                            (sb-posix:mkdir case-root #o700)
                            (sb-posix:mkdir home #o700)
                            (sb-posix:setenv "HOME" home 1)
                            (sb-posix:setenv "XDG_DATA_HOME"
                                             (concatenate 'string case-root "data/") 1)
                            (let ((fd (sb-posix:open legacy
                                                     (logior sb-posix:o-creat sb-posix:o-wronly)
                                                     #o600)))
                              (with-open-stream (stream (sb-sys:make-fd-stream
                                                         fd :output t :auto-close t))
                                (format stream "# nshell-history-v2 10~%echo saved~%")))
                            (ecase operation
                              (:clear
                               (expect t :to-be (nshell.infrastructure.persistence:clear-history-file))
                               (expect nil :to-be (present-p legacy))
                               (expect (texts) :to-be-null))
                              (:delete
                               (expect t :to-be (nshell.infrastructure.persistence:delete-history-entry
                                                 "echo saved"))
                               (expect (texts) :to-be-null))
                              (:load
                               (expect '("echo saved") :to-equal (texts))
                               (expect t :to-be (present-p (concatenate 'string legacy ".pre-v0-1")))
                               (expect '("echo saved") :to-equal (texts)))))))
            (if old-home (sb-posix:setenv "HOME" old-home 1) (sb-posix:unsetenv "HOME"))
            (if old-xdg (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1) (sb-posix:unsetenv "XDG_DATA_HOME")))))))
  (it "clear-reports-legacy-failures-without-namestring-escapes"
    (:tags '(:history-legacy-clear))
    (host-kit:with-temporary-directory (root)
      (let* ((old-home (sb-ext:posix-getenv "HOME"))
             (old-xdg (sb-ext:posix-getenv "XDG_DATA_HOME"))
             (home (concatenate 'string (namestring root) "home["))
             (legacy (concatenate 'string home "/.nshell_history"))
             (target (concatenate 'string home "/target"))
             (nshell.infrastructure.persistence:*history-file-path-override* nil)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (unwind-protect
             (progn
               (sb-posix:mkdir home #o700)
               (sb-posix:setenv "HOME" home 1)
               (sb-posix:setenv "XDG_DATA_HOME" (concatenate 'string (namestring root) "data/") 1)
               (nshell.infrastructure.persistence:append-history-entry "example")
               (sb-posix:symlink target legacy)
               (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
               (expect (search (format nil "unable to remove ~a:" legacy)
                               (get-output-stream-string *error-output*))
                       :to-be-truthy))
          (if old-home (sb-posix:setenv "HOME" old-home 1) (sb-posix:unsetenv "HOME"))
          (if old-xdg (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1) (sb-posix:unsetenv "XDG_DATA_HOME"))))))
  (it "clear-reports-legacy-symlink"
    (:tags '(:history-legacy-clear))
    (host-kit:with-temporary-directory (root)
      (let* ((old-home (sb-ext:posix-getenv "HOME"))
             (old-xdg (sb-ext:posix-getenv "XDG_DATA_HOME"))
             (home (namestring root))
             (data (namestring (merge-pathnames "data/" root)))
             (legacy (concatenate 'string home ".nshell_history"))
             (target (concatenate 'string home "target"))
             (nshell.infrastructure.persistence:*history-file-path-override* nil)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (unwind-protect
             (progn
               (sb-posix:setenv "HOME" home 1)
               (sb-posix:setenv "XDG_DATA_HOME" data 1)
               (nshell.infrastructure.persistence:append-history-entry "example")
               (with-open-file (stream target :direction :output) (write-string "kept" stream))
               (sb-posix:symlink target legacy)
               (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
               (expect (search legacy (get-output-stream-string *error-output*)) :to-be-truthy)
               (expect (sb-posix:s-islnk (sb-posix:stat-mode (sb-posix:lstat legacy))) :to-be-truthy)
               (expect "kept" :to-equal (uiop:read-file-string target)))
          (if old-home (sb-posix:setenv "HOME" old-home 1) (sb-posix:unsetenv "HOME"))
          (if old-xdg (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1) (sb-posix:unsetenv "XDG_DATA_HOME"))))))
  (it "clear-removes-the-legacy-source-and-its-backups"
    (:tags '(:history-legacy-clear))
    (host-kit:with-temporary-directory (root)
      (let* ((old-home (sb-ext:posix-getenv "HOME"))
             (old-xdg (sb-ext:posix-getenv "XDG_DATA_HOME"))
             (home (namestring root))
             (data (namestring (merge-pathnames "data/" root)))
             (legacy (namestring (merge-pathnames ".nshell_history" root)))
             (backup (concatenate 'string legacy ".corrupt-1"))
             (migration-backup (concatenate 'string legacy ".pre-v0-1"))
             (override (namestring (merge-pathnames "other-history" root)))
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (unwind-protect
             (progn
               (ensure-directories-exist (merge-pathnames "data/file" root))
               (sb-posix:setenv "HOME" home 1)
               (sb-posix:setenv "XDG_DATA_HOME" data 1)
               (let ((nshell.infrastructure.persistence:*history-file-path-override* legacy))
                 (nshell.infrastructure.persistence:append-history-entry "legacy"))
               (dolist (file (list backup migration-backup))
                 (with-open-file (stream file :direction :output :if-exists :error)
                   (write-string "saved" stream)))
               (let ((nshell.infrastructure.persistence:*history-file-path-override* override))
                 (nshell.infrastructure.persistence:append-history-entry "other")
                 (expect t :to-be (nshell.infrastructure.persistence:clear-history-file)))
               (dolist (file (list legacy backup migration-backup))
                 (expect (probe-file file) :to-be-truthy))
               (let ((nshell.infrastructure.persistence:*history-file-path-override* nil))
                 (expect t :to-be (nshell.infrastructure.persistence:clear-history-file)))
               (expect (probe-file legacy) :to-be-null)
               (expect (probe-file backup) :to-be-null)
               (expect (probe-file migration-backup) :to-be-null))
          (if old-home (sb-posix:setenv "HOME" old-home 1) (sb-posix:unsetenv "HOME"))
          (if old-xdg (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1)
              (sb-posix:unsetenv "XDG_DATA_HOME")))))))

(describe "history-clear-session"
  (it "keeps-session-if-rewrite-fails"
    (:tags '(:history-session-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (journal (concatenate 'string path ".rotation"))
             (history (history-kit:make-history))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (history-kit:history-add history "example")
        (nshell.infrastructure.persistence:append-history-entry "example")
        (sb-posix:mkdir journal #o700)
        (multiple-value-bind (output status) (nshell.application::%history-clear history nil)
          (declare (ignore output))
          (expect 1 :to-equal status))
        (expect (history-kit:history-entries history) :to-be-truthy))))
  (it "escapes-control-characters-in-error-paths"
    (:tags '(:history-session-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((name (format nil "hist~cory" #\Newline))
             (path (namestring (merge-pathnames name directory)))
             (target (namestring (merge-pathnames "target" directory)))
             (link (concatenate 'string path ".corrupt-1"))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (with-open-file (stream target :direction :output :if-exists :error)
          (write-string "kept" stream))
        (sb-posix:symlink target link)
        (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
        (let ((message (get-output-stream-string *error-output*)))
          (expect (search "hist\\u000Aory.corrupt-1" message) :to-be-truthy)))))
  (it "reports-every-unremovable-backup-path"
    (:tags '(:history-session-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames (make-string 220 :initial-element #\h) directory)))
             (target (namestring (merge-pathnames "target" directory)))
             (links (list (concatenate 'string path ".corrupt-1")
                          (concatenate 'string path ".pre-v0-1")))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (nshell.infrastructure.persistence:append-history-entry "example")
        (with-open-file (stream target :direction :output :if-exists :error)
          (write-string "kept" stream))
        (dolist (link links) (sb-posix:symlink target link))
        (expect nil :to-be (nshell.infrastructure.persistence:clear-history-file))
        (let ((message (get-output-stream-string *error-output*)))
          (dolist (link links) (expect (search link message) :to-be-truthy)))
        (expect "kept" :to-equal (uiop:read-file-string target)))))
  (it "clears-session-when-backup-removal-fails"
    (:tags '(:history-session-clear))
    (host-kit:with-temporary-directory (directory)
      (let* ((path (namestring (merge-pathnames "history" directory)))
             (target (namestring (merge-pathnames "target" directory)))
             (link (concatenate 'string path ".corrupt-1"))
             (history (history-kit:make-history))
             (nshell.infrastructure.persistence:*history-file-path-override* path)
             (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
             (*error-output* (make-string-output-stream)))
        (history-kit:history-add history "example")
        (nshell.infrastructure.persistence:append-history-entry "example")
        (with-open-file (stream target :direction :output :if-exists :error)
          (write-string "kept" stream))
        (sb-posix:symlink target link)
        (multiple-value-bind (output status)
            (nshell.application::%history-clear history nil)
          (declare (ignore output))
          (expect 1 :to-equal status))
        (expect (history-kit:history-entries history) :to-be-null)
        (expect (nshell.infrastructure.persistence:load-history-file) :to-be-null)
        (expect "kept" :to-equal (uiop:read-file-string target))))))

(describe "file-history-tests"
  (it "file-history-append"
    "Appending to file history works"
    (with-temporary-history-file (test-path)
      (nshell.infrastructure.persistence:append-history-entry "test command")
      (let ((loaded (nshell.infrastructure.persistence:load-history-file)))
        (expect (consp loaded) :to-be-truthy)
        (expect "test command" :to-equal
                (nshell.infrastructure.persistence:history-record-text
                 (first loaded))))))

  (it "file-history-path-designators-round-trip"
    (with-temporary-output-file (test-path :prefix "nshell-history-designators")
      (dolist (designator (list (pathname test-path) test-path))
        (let ((nshell.infrastructure.persistence:*history-file-path-override*
                designator))
          (nshell.infrastructure.persistence:append-history-entry "older")
          (nshell.infrastructure.persistence:append-history-entry "newer")
          (expect '("older" "newer")
                  :to-equal
                  (mapcar #'nshell.infrastructure.persistence:history-record-text
                          (nshell.infrastructure.persistence:load-history-file)))
          (expect #o600 :to-equal
                  (logand #o777 (sb-posix:stat-mode (sb-posix:stat test-path))))
          (progn (delete-file test-path) (let ((lock-path (nshell.infrastructure.persistence::%history-lock-path test-path))) (when (probe-file lock-path) (delete-file lock-path))))))))

  (it "file-history-read-restores-private-mode"
    "Loading a history file whose mode was widened makes it private again."
    (with-temporary-output-file (test-path :prefix "nshell-history-mode")
      (let ((nshell.infrastructure.persistence:*history-file-path-override*
              (pathname test-path)))
        (unwind-protect
             (progn
               (nshell.infrastructure.persistence:append-history-entry "kept")
               (sb-posix:chmod test-path #o644)
               (expect '("kept")
                       :to-equal
                       (mapcar #'nshell.infrastructure.persistence:history-record-text
                               (nshell.infrastructure.persistence:load-history-file)))
               (expect #o600 :to-equal
                       (logand #o777 (sb-posix:stat-mode (sb-posix:stat test-path)))))
          (let ((lock-path (nshell.infrastructure.persistence::%history-lock-path
                            test-path)))
            (when (probe-file lock-path)
              (delete-file lock-path)))))))

  (it "file-history-read-keeps-stamp-of-private-file"
    "Loading a file that is already private leaves its stamp unchanged, so the
REPL refresh does not read it again."
    (with-temporary-output-file (test-path :prefix "nshell-history-stamp")
      (let ((nshell.infrastructure.persistence:*history-file-path-override*
              (pathname test-path)))
        (unwind-protect
             (progn
               (nshell.infrastructure.persistence:append-history-entry "kept")
               (expect #o600 :to-equal
                       (logand #o7777 (sb-posix:stat-mode (sb-posix:stat test-path))))
               (let ((before (nshell.infrastructure.persistence:history-file-stamp)))
                 (expect before :to-be-truthy)
                 ;; Wait past a coarse timestamp tick so a chmod would move ctime.
                 (sleep 0.05)
                 (expect '("kept")
                         :to-equal
                         (mapcar #'nshell.infrastructure.persistence:history-record-text
                                 (nshell.infrastructure.persistence:load-history-file)))
                 (expect before :to-equal
                         (nshell.infrastructure.persistence:history-file-stamp))))
          (let ((lock-path (nshell.infrastructure.persistence::%history-lock-path
                            test-path)))
            (when (probe-file lock-path)
              (delete-file lock-path)))))))

  (it "file-history-read-clears-special-mode-bits"
    "Loading a private file that also has the setuid bit leaves mode 0600."
    (with-temporary-output-file (test-path :prefix "nshell-history-setuid")
      (let ((nshell.infrastructure.persistence:*history-file-path-override*
              (pathname test-path)))
        (unwind-protect
             (progn
               (nshell.infrastructure.persistence:append-history-entry "kept")
               ;; Build sandboxes reject setuid with EPERM (Linux seccomp) or
               ;; accept the chmod and drop the bit (Darwin).
               (handler-case (sb-posix:chmod test-path #o4600)
                 (sb-posix:syscall-error (condition)
                   (unless (= (sb-posix:syscall-errno condition) sb-posix:eperm)
                     (error condition))
                   (skip "chmod cannot set the setuid bit here (EPERM)")))
               (unless (logtest #o4000
                                (sb-posix:stat-mode (sb-posix:stat test-path)))
                 (skip "chmod succeeded but the setuid bit was not kept"))
               (expect #o4600 :to-equal
                       (logand #o7777 (sb-posix:stat-mode (sb-posix:stat test-path))))
               (expect '("kept")
                       :to-equal
                       (mapcar #'nshell.infrastructure.persistence:history-record-text
                               (nshell.infrastructure.persistence:load-history-file)))
               (expect #o600 :to-equal
                       (logand #o7777 (sb-posix:stat-mode (sb-posix:stat test-path)))))
          (let ((lock-path (nshell.infrastructure.persistence::%history-lock-path
                            test-path)))
            (when (probe-file lock-path)
              (delete-file lock-path)))))))

  (it "file-history-multiline-round-trip"
    "Multiline command history survives persistence."
    (let ((command (format nil "for item in one two~%  echo $item~%done")))
      (with-temporary-history-file (test-path)
        (nshell.infrastructure.persistence:append-history-entry command)
        (expect (list command)
                :to-equal
                (mapcar #'nshell.infrastructure.persistence:history-record-text
                        (nshell.infrastructure.persistence:load-history-file))))))

  (it "file-history-v2-load-promotes-missing-fields-to-nil"
    "A legacy v2 frame loads as a record without invented metadata."
    (let ((command "printf 'legacy%s' command"))
      (with-temporary-history-file (test-path)
        (with-open-file (stream test-path :direction :output
                                :if-exists :supersede
                                :if-does-not-exist :create)
          (format stream "~a~d~%~a~%"
                  nshell.infrastructure.persistence::+history-record-v2-prefix+
                  (length command)
                  command))
        (let ((record (first
                       (nshell.infrastructure.persistence:load-history-file))))
          (expect command :to-equal
                  (nshell.infrastructure.persistence:history-record-text record))
          (dolist (value (list
                          (nshell.infrastructure.persistence:history-record-timestamp
                           record)
                          (nshell.infrastructure.persistence:history-record-cwd record)
                          (nshell.infrastructure.persistence:history-record-exit-code
                           record)
                          (nshell.infrastructure.persistence:history-record-duration-ms
                           record)
                          (nshell.infrastructure.persistence:history-record-origin record)))
            (expect value :to-be-null))))))

  (it "file-history-v3-round-trip-preserves-metadata"
    "A v3 frame round-trips optional host metadata and multiline text."
    (let ((command (format nil "for item~%  echo $item~%done")))
      (with-temporary-history-file (test-path)
        (nshell.infrastructure.persistence:append-history-entry
         command
         :timestamp 123
         :cwd "/work/history"
         :exit-code 7
         :duration-ms 42
         :origin :agent
         :host "alpha")
        (with-open-file (stream test-path :direction :input)
          (expect "#nshell-history schema_version=4" :to-equal (read-line stream))
          (expect nshell.infrastructure.persistence::+history-record-v3-prefix+
                  :to-equal (subseq (read-line stream)
                                    0
                                    (length nshell.infrastructure.persistence::+history-record-v3-prefix+))))
        (let ((record (first
                       (nshell.infrastructure.persistence:load-history-file))))
          (expect command :to-equal
                  (nshell.infrastructure.persistence:history-record-text record))
          (expect 123 :to-equal
                  (nshell.infrastructure.persistence:history-record-timestamp record))
          (expect "/work/history" :to-equal
                  (nshell.infrastructure.persistence:history-record-cwd record))
          (expect 7 :to-equal
                  (nshell.infrastructure.persistence:history-record-exit-code record))
          (expect 42 :to-equal
                  (nshell.infrastructure.persistence:history-record-duration-ms record))
          (expect :agent :to-equal
                  (nshell.infrastructure.persistence:history-record-origin record))
          (expect "alpha" :to-equal
                  (nshell.infrastructure.persistence:history-record-host record))))))
  (it "file-history-v3-missing-host-remains-readable"
    "A v3 frame written before host metadata remains readable."
    (let ((payload
            (nshell.infrastructure.persistence::%history-record-payload
             (nshell.infrastructure.persistence::%make-history-record-from-values
              :text "legacy v3 command"))))
      (with-temporary-history-file (test-path)
        (with-open-file (stream test-path :direction :output
                                :if-exists :supersede
                                :if-does-not-exist :create)
          (format stream "~a~d~%~a~%"
                  nshell.infrastructure.persistence::+history-record-v3-prefix+
                  (length payload)
                  payload))
        (let ((record (first
                       (nshell.infrastructure.persistence:load-history-file))))
          (expect "legacy v3 command" :to-equal
                  (nshell.infrastructure.persistence:history-record-text record))
          (expect (nshell.infrastructure.persistence:history-record-host record) :to-be-null)))))
  (it "file-history-delete-and-clear-persist-current-records"
    "The delete and clear operations update the saved history file."
    (with-temporary-history-file (test-path)
      (let ((nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (nshell.infrastructure.persistence:append-history-entry "delete target"
                                                                :timestamp 10)
        (nshell.infrastructure.persistence:append-history-entry "keep existing"
                                                                :timestamp 20)
        (let ((stale-snapshot
                (nshell.infrastructure.persistence:load-history-file)))
          (nshell.infrastructure.persistence:append-history-entry
           "newer session record" :timestamp 30)
          (expect (nshell.infrastructure.persistence:delete-history-entry "delete target") :to-be-truthy)
          (expect (list "keep existing" "newer session record")
                  :to-equal
                  (mapcar (function nshell.infrastructure.persistence:history-record-text)
                          (nshell.infrastructure.persistence:load-history-file)))
          (expect 2 :to-equal (length stale-snapshot)))
        (expect (nshell.infrastructure.persistence:clear-history-file) :to-be-truthy)
        (expect (nshell.infrastructure.persistence:load-history-file) :to-be-null))))
  (it "file-history-delete-and-clear-respect-session-gate"
    "Disabled file mutations leave saved history bytes unchanged."
    (with-temporary-history-file (test-path)
      (let ((nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (nshell.infrastructure.persistence:append-history-entry "gate delete target")
        (nshell.infrastructure.persistence:append-history-entry "gate keep record")
        (let ((before (uiop:read-file-string test-path)))
          (let ((nshell.infrastructure.persistence:*history-file-mutations-enabled-p*
                  nil))
            (expect (nshell.infrastructure.persistence:delete-history-entry "gate delete target") :to-be-truthy)
            (expect (nshell.infrastructure.persistence:clear-history-file) :to-be-truthy))
          (expect before :to-equal (uiop:read-file-string test-path))
          (expect (list "gate delete target" "gate keep record")
                  :to-equal
                  (mapcar (function nshell.infrastructure.persistence:history-record-text)
                          (nshell.infrastructure.persistence:load-history-file)))))))

  (it "file-history-unframed-lines"
    "Unframed history records are not loaded."
    (with-temporary-history-file (test-path)
      (with-open-file (stream test-path :direction :output
                              :if-exists :supersede
                              :if-does-not-exist :create)
        (format stream "unframed one~%unframed two~%"))
      (expect (nshell.infrastructure.persistence:load-history-file) :to-be-null)))

  (it "file-history-malformed-record-does-not-abort-load"
    "A malformed framed record is reported and does not escape the loader."
    (with-temporary-history-file (test-path)
      (with-open-file (stream test-path :direction :output
                              :if-exists :supersede
                              :if-does-not-exist :create)
        (format stream "~a-not-a-length~%"
                nshell.infrastructure.persistence::+history-record-v3-prefix+))
      (expect (nshell.infrastructure.persistence:load-history-file)
              :to-be-null)))

  (it "file-history-truncated-record-does-not-abort-load"
    "A truncated framed record is reported and does not escape the loader."
    (with-temporary-history-file (test-path)
      (with-open-file (stream test-path :direction :output
                              :if-exists :supersede
                              :if-does-not-exist :create)
        (format stream "~a~d~%short~%"
                nshell.infrastructure.persistence::+history-record-v3-prefix+
                100))
      (expect (nshell.infrastructure.persistence:load-history-file)
              :to-be-null)))

  (it "file-history-missing-file"
    "Loading a missing history file returns NIL."
    (with-temporary-history-file (test-path)
      (expect (nshell.infrastructure.persistence:load-history-file) :to-be-null)))

  (it "file-history-load-order-chronological"
    "LOAD-HISTORY-FILE returns entries oldest first, matching append order.

Pre-fix, this passed already -- the loader itself was never inverted, only
the seeding call site was. This pins the loader's contract so a future
change to %READ-HISTORY-RECORDS cannot silently re-introduce the inversion
one seam over."
    (with-temporary-history-file (test-path)
      (nshell.infrastructure.persistence:append-history-entry "older")
      (nshell.infrastructure.persistence:append-history-entry "newer")
      (expect (list "older" "newer")
              :to-equal
              (mapcar #'nshell.infrastructure.persistence:history-record-text
                      (nshell.infrastructure.persistence:load-history-file)))))

  (it "file-history-seed-recalls-newest-first"
    "After loading persisted history, the first Up-arrow recalls the newest
file entry, not the oldest.

Pre-fix, NSHELL.PRESENTATION::%SEED-HISTORY-FROM-FILE did not exist -- the
seeding loop in INITIALIZE-REPL-STATE called (REVERSE (LOAD-HISTORY-FILE))
before feeding entries to HISTORY-ADD. HISTORY-ADD always records its
argument as the newest entry, so reversing an already-oldest-first list fed
the newest file entry to HISTORY-ADD first, letting every older entry bury
it. HISTORY-PREVIOUS then returned \"older\" on the first call instead of
\"newer\", which is the exact inversion this test catches."
    (with-temporary-history-file (test-path)
      (nshell.infrastructure.persistence:append-history-entry "older")
      (nshell.infrastructure.persistence:append-history-entry "newer")
      (let ((history (history-kit:make-history)))
        (nshell.presentation::%seed-history-from-file history)
        (expect "newer" :to-equal
                (history-kit:history-previous history ""))
        (expect "older" :to-equal
                (history-kit:history-previous history "")))))

  (it "file-history-seed-then-new-entry-stays-newest"
    "A command entered in-session after loading history still recalls before
every loaded entry.

Pre-fix this already held by coincidence -- HISTORY-ADD always inserts at the
logical head regardless of how the preceding seed order was wrong -- but it
is pinned here so the fix above cannot be undone by, say, seeding through
HISTORY-ADD's :UPDATE-REVISION NIL path or another shortcut that skips the
head insertion HISTORY-PREVIOUS relies on."
    (with-temporary-history-file (test-path)
      (nshell.infrastructure.persistence:append-history-entry "older")
      (nshell.infrastructure.persistence:append-history-entry "newer")
      (let* ((history (history-kit:make-history))
             (nshell.presentation::*history-seen-command-texts*
              (make-hash-table :test (function equal)))
             (seeded-records
              (nshell.infrastructure.persistence:load-history-file))
             (newer-timestamp
              (1+ (reduce (function max)
                          seeded-records
                          :key (lambda (record)
                                 (or (nshell.infrastructure.persistence:history-record-timestamp record)
                                     0))
                          :initial-value 0))))
        (nshell.presentation::%seed-history-from-file history)
        (nshell.infrastructure.persistence:history-record-add
         history "in-session" :timestamp newer-timestamp)
        (expect "in-session" :to-equal
                (history-kit:history-previous history ""))
        (expect "newer" :to-equal
                (history-kit:history-previous history ""))
        (expect "older" :to-equal
                (history-kit:history-previous history "")))))
  (it "file-history-xdg-path-and-empty-load"
    "History path selection uses absolute XDG_DATA_HOME and avoids empty-store writes."
    (host-kit:with-temporary-directory (root)
      (let* ((old-home
               (nshell.infrastructure.acl:current-environment-value "HOME"))
             (old-xdg
               (nshell.infrastructure.acl:current-environment-value "XDG_DATA_HOME"))
             (home (namestring (merge-pathnames "home/" root)))
             (xdg (namestring (merge-pathnames "data/" root)))
             (nshell.infrastructure.persistence:*history-file-path-override* nil))
        (unwind-protect
             (progn
               (sb-posix:setenv "HOME" home 1)
               (sb-posix:setenv "XDG_DATA_HOME" xdg 1)
               (let ((path (nshell.infrastructure.persistence:history-file-path)))
                 (expect (merge-pathnames #P"nshell/history"
                                          (uiop:ensure-directory-pathname xdg))
                         :to-equal path)
                 (expect (nshell.infrastructure.persistence:load-history-file) :to-be-null)
                 (expect (probe-file path) :to-be-null)
                 (expect (probe-file
                          (nshell.infrastructure.persistence::%history-lock-path
                           path)) :to-be-null))
               (sb-posix:setenv "XDG_DATA_HOME" "" 1)
               (expect (merge-pathnames #P".local/share/nshell/history"
                                        (user-homedir-pathname))
                       :to-equal
                       (nshell.infrastructure.persistence:history-file-path))
               (sb-posix:setenv "XDG_DATA_HOME" "relative/data" 1)
               (expect (merge-pathnames #P".local/share/nshell/history"
                                        (user-homedir-pathname))
                       :to-equal
                       (nshell.infrastructure.persistence:history-file-path))
               (sb-posix:unsetenv "XDG_DATA_HOME")
               (expect (merge-pathnames #P".local/share/nshell/history"
                                        (user-homedir-pathname))
                       :to-equal
                       (nshell.infrastructure.persistence:history-file-path)))
          (if old-home
              (sb-posix:setenv "HOME" old-home 1)
              (sb-posix:unsetenv "HOME"))
          (if old-xdg
              (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1)
              (sb-posix:unsetenv "XDG_DATA_HOME"))))))
  (it "file-history-legacy-import-preserves-source-and-is-idempotent"
    "The first load imports a v2 source without changing its bytes."
    (let* ((old-home
             (nshell.infrastructure.acl:current-environment-value "HOME"))
           (old-xdg
             (nshell.infrastructure.acl:current-environment-value "XDG_DATA_HOME"))
           (home (format nil "~a/" (sb-posix:mkdtemp
                                    (namestring (merge-pathnames "nshell-history-migrate-home-XXXXXX"
                                                                 (uiop:temporary-directory))))))
           (xdg (format nil "~a/" (sb-posix:mkdtemp
                                   (namestring (merge-pathnames "nshell-history-migrate-data-XXXXXX"
                                                                (uiop:temporary-directory))))))
           (legacy (merge-pathnames ".nshell_history" (pathname home)))
           (destination (merge-pathnames #P"nshell/history"
                                         (uiop:ensure-directory-pathname xdg)))
           (command "legacy command")
           (legacy-text
             (format nil "~a~d~%~a~%"
                     nshell.infrastructure.persistence::+history-record-v2-prefix+
                     (length command)
                     command))
           (legacy-bytes (sb-ext:string-to-octets legacy-text
                                                  :external-format :utf-8)))
      (flet ((file-bytes (path)
               (with-open-file (stream path :direction :input
                                       :element-type '(unsigned-byte 8))
                 (let ((bytes (make-array (file-length stream)
                                          :element-type '(unsigned-byte 8))))
                   (read-sequence bytes stream)
                   bytes))))
        (unwind-protect
             (progn
               (sb-posix:setenv "HOME" home 1)
               (sb-posix:setenv "XDG_DATA_HOME" xdg 1)
               (ensure-directories-exist legacy)
               (with-open-file (stream legacy :direction :output
                                       :if-exists :supersede
                                       :if-does-not-exist :create
                                       :element-type '(unsigned-byte 8))
                 (write-sequence legacy-bytes stream))
               (let* ((nshell.infrastructure.persistence:*history-file-path-override*
                        nil)
                      (capture (make-string-output-stream))
                      (records (let ((*error-output* capture)
                                     )
                                 (nshell.infrastructure.persistence:load-history-file)))
                      (reloaded (let ((*error-output* capture))
                                  (nshell.infrastructure.persistence:load-history-file))))
                 (expect '("legacy command")
                         :to-equal
                         (mapcar #'nshell.infrastructure.persistence:history-record-text
                                 records))
                 (expect '("legacy command")
                         :to-equal
                         (mapcar #'nshell.infrastructure.persistence:history-record-text
                                 reloaded))
                 (expect "" :to-equal (get-output-stream-string capture)))
               (expect (equalp legacy-bytes (file-bytes legacy)) :to-be-truthy)
               (expect #o600 :to-equal
                       (logand #o777
                               (sb-posix:stat-mode (sb-posix:stat destination))))
               (with-open-file (stream destination :direction :input)
                 (expect "#nshell-history schema_version=4" :to-equal (read-line stream))
                 (let* ((header (read-line stream))
                        (prefix nshell.infrastructure.persistence::+history-record-v3-prefix+))
                   (expect prefix :to-equal (subseq header 0 (length prefix)))))
               (expect (probe-file
                        (nshell.infrastructure.persistence::%history-lock-path
                         destination)) :to-be-truthy))
          (if old-home
              (sb-posix:setenv "HOME" old-home 1)
              (sb-posix:unsetenv "HOME"))
          (if old-xdg
              (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1)
              (sb-posix:unsetenv "XDG_DATA_HOME"))
          (when (probe-file destination)
            (delete-file destination))
          (when (probe-file
                 (nshell.infrastructure.persistence::%history-lock-path destination))
            (delete-file
             (nshell.infrastructure.persistence::%history-lock-path destination)))
          (when (probe-file legacy)
            (delete-file legacy))))))
  (it "file-history-recovers-after-invalid-bytes-without-losing-records"
    "Invalid bytes between frames do not hide the suffix or block a later append."
    (with-temporary-history-file (test-path)
      (let ((original-bytes nil))
        (flet ((frame (text)
                 (with-output-to-string (stream)
                   (nshell.infrastructure.persistence::%append-history-record
                    stream
                    (nshell.infrastructure.persistence::%make-history-record-from-values
                     :text text))))
               (file-bytes (path)
                 (with-open-file (stream path :direction :input
                                         :element-type '(unsigned-byte 8))
                   (let ((bytes (make-array (file-length stream)
                                            :element-type '(unsigned-byte 8))))
                     (read-sequence bytes stream)
                     bytes))))
          (with-open-file (stream test-path :direction :output
                                  :if-exists :supersede
                                  :if-does-not-exist :create
                                  :element-type '(unsigned-byte 8))
            (let ((before (sb-ext:string-to-octets (frame "repeat")
                                                  :external-format :utf-8))
                  (after (sb-ext:string-to-octets (frame "suffix")
                                                 :external-format :utf-8)))
              (write-sequence before stream)
              (write-sequence before stream)
              (write-byte 255 stream)
              (write-byte 10 stream)
              (write-sequence after stream)))
          (setf original-bytes (file-bytes test-path))
          (let* ((nshell.infrastructure.persistence:*history-file-path-override*
                   (pathname test-path))
                 (capture (make-string-output-stream))
                 (records (let ((*error-output* capture))
                            (nshell.infrastructure.persistence:load-history-file)))
                 (notice (get-output-stream-string capture)))
            (expect '("repeat" "repeat" "suffix")
                    :to-equal
                    (mapcar #'nshell.infrastructure.persistence:history-record-text
                            records))
            (expect 1 :to-equal (count (code-char 10) notice))
            (expect t :to-be
                    (not (null (probe-file (format nil "~a.corrupt-1" test-path))))))
          (let* ((nshell.infrastructure.persistence:*history-file-path-override*
                   (pathname test-path))
                 (capture (make-string-output-stream)))
            (let ((appended (let ((*error-output* capture))
                              (nshell.infrastructure.persistence:append-history-entry
                               "after repair"))))
              (expect "" :to-equal (get-output-stream-string capture))
              (expect t :to-be appended))
            (let ((*error-output* capture))
              (expect '("repeat" "repeat" "suffix" "after repair")
                      :to-equal
                      (mapcar
                       #'nshell.infrastructure.persistence:history-record-text
                       (nshell.infrastructure.persistence:load-history-file))))
            (expect "" :to-equal (get-output-stream-string capture)))
          (expect nil :to-be (find 255 (file-bytes test-path)))
          (let ((backup (format nil "~a.corrupt-1" test-path)))
            (expect t :to-be (not (null (probe-file backup))))
            (when (probe-file backup)
              (expect t :to-be (equalp original-bytes (file-bytes backup)))))))))
  (it "file-history-rejects-trailing-plist-junk"
    "A v3 payload with non-whitespace after its plist is skipped."
    (with-temporary-history-file (test-path)
      (flet ((frame (text)
               (with-output-to-string (stream)
                 (nshell.infrastructure.persistence::%append-history-record
                  stream
                  (nshell.infrastructure.persistence::%make-history-record-from-values
                   :text text)))))
        (let* ((bad-payload
                 (concatenate
                  'string
                  (nshell.infrastructure.persistence::%history-record-payload
                   (nshell.infrastructure.persistence::%make-history-record-from-values
                    :text "invalid"))
                  " junk"))
               (bad-frame
                 (format nil "~a~d~%~a~%"
                         nshell.infrastructure.persistence::+history-record-v3-prefix+
                         (length bad-payload)
                         bad-payload)))
          (with-open-file (stream test-path :direction :output
                                  :if-exists :supersede
                                  :if-does-not-exist :create)
            (write-string bad-frame stream)
            (write-string (frame "suffix") stream)))
        (let* ((nshell.infrastructure.persistence:*history-file-path-override*
                 (pathname test-path))
               (capture (make-string-output-stream))
               (records (let ((*error-output* capture))
                          (nshell.infrastructure.persistence:load-history-file)))
               (notice (get-output-stream-string capture)))
          (expect '("suffix")
                  :to-equal
                  (mapcar #'nshell.infrastructure.persistence:history-record-text
                          records))
          (expect 1 :to-equal (count (code-char 10) notice)))
        (let* ((nshell.infrastructure.persistence:*history-file-path-override*
                 (pathname test-path))
               (capture (make-string-output-stream)))
          (let ((*error-output* capture))
            (nshell.infrastructure.persistence:append-history-entry "after repair"))
          (expect "" :to-equal (get-output-stream-string capture))
          (let ((*error-output* capture))
            (expect '("suffix" "after repair")
                    :to-equal
                    (mapcar
                     #'nshell.infrastructure.persistence:history-record-text
                     (nshell.infrastructure.persistence:load-history-file))))
          (expect "" :to-equal (get-output-stream-string capture))))))
  (it "file-history-lock-failure-keeps-existing-file-unchanged"
    "A destination that cannot obtain its lock remains readable by startup."
    (host-kit:with-temporary-directory (directory)
      (let* ((test-path (merge-pathnames "history" directory))
             (lock-path
               (nshell.infrastructure.persistence::%history-lock-path test-path))
             (contents nil))
        (unwind-protect
             (let ((nshell.infrastructure.persistence:*history-file-path-override*
                     test-path))
               (nshell.infrastructure.persistence:append-history-entry "preserve me")
               (setf contents (uiop:read-file-string test-path))
               (delete-file lock-path)
               (if (zerop (sb-posix:getuid))
                   (sb-posix:symlink (namestring test-path) (namestring lock-path))
                   (sb-posix:chmod directory #o500))
               (let* ((capture (make-string-output-stream))
                      (records (let ((*error-output* capture))
                                 (nshell.infrastructure.persistence:load-history-file)))
                      (notice (get-output-stream-string capture)))
                 (expect records :to-be-null)
                 (expect 1 :to-equal (count (code-char 10) notice))
                 (expect contents :to-equal (uiop:read-file-string test-path))))
          (sb-posix:chmod directory #o700)))))
  (it "file-history-append-failure-is-reported-and-recoverable"
    "A failed append reports its error and later appends still work."
    (with-temporary-output-file (blocker :prefix "nshell-history-blocker")
      (with-temporary-output-file (recovery-path :prefix "nshell-history-recovery")
        (with-open-file (stream blocker :direction :output
                                :if-exists :supersede
                                :if-does-not-exist :create)
          (write-string "blocker" stream))
        (let ((diagnostics (make-string-output-stream)))
          (let ((nshell.infrastructure.persistence:*history-file-path-override*
                  (pathname (format nil "~a/child/history.lisp" blocker)))
                (*error-output* diagnostics))
            (expect nil :to-equal
                    (nshell.infrastructure.persistence:append-history-entry
                     "before failure"))
            (let ((message (get-output-stream-string diagnostics)))
              (expect (search "nshell: history: unable to append to" message) :to-be-truthy)
              (expect nil :to-equal (search "#S(" message)))
            (setf nshell.infrastructure.persistence:*history-file-path-override*
                  (pathname recovery-path))
            (nshell.infrastructure.persistence:append-history-entry "after failure")
            (expect (list "after failure")
                    :to-equal
                    (mapcar
                     (function nshell.infrastructure.persistence:history-record-text)
                     (nshell.infrastructure.persistence:load-history-file))))))))




)
(describe "t05-legacy-history-load-scenario-tests"
  (it "T05 imports legacy history before history search"
    (host-kit:with-temporary-directory (home)
      (let ((old-home (nshell.infrastructure.acl:current-environment-value "HOME"))
            (old-xdg (nshell.infrastructure.acl:current-environment-value "XDG_DATA_HOME"))
            (legacy (merge-pathnames ".nshell_history" home))
            (destination (merge-pathnames ".local/share/nshell/history" home))
            (nshell.infrastructure.persistence:*history-file-path-override* nil))
        (unwind-protect
             (progn
               (with-open-file (stream legacy :direction :output :if-exists :supersede)
                 (write-string (format nil "# nshell-history-v2 28~%echo T05_HISTORY_IMPORTED_OK~%") stream))
               (sb-posix:setenv "HOME" (namestring home) 1)
               (sb-posix:unsetenv "XDG_DATA_HOME")
               (with-repl-test-state
                 (nshell.presentation::initialize-repl-state :load-config-p nil :history-p t)
                 (multiple-value-bind (output builtin code) (call-repl-builtin "history" '("search" "--contains" "imported"))
                   (expect t :to-be builtin)
                   (expect 0 :to-equal code)
                   (expect (format nil "echo T05_HISTORY_IMPORTED_OK~%") :to-equal output))
                 (expect (search "T05_HISTORY_IMPORTED_OK" (host-kit:read-file-string destination)) :to-be-truthy)))
          (if old-home (sb-posix:setenv "HOME" old-home 1) (sb-posix:unsetenv "HOME"))
          (if old-xdg (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1) (sb-posix:unsetenv "XDG_DATA_HOME")))))))
(describe "t05-legacy-history-idempotent-scenario-tests"
  (it "T05 imports once across sessions with a history search"
    (host-kit:with-temporary-directory (home)
      (let ((old-home (nshell.infrastructure.acl:current-environment-value "HOME"))
            (old-xdg (nshell.infrastructure.acl:current-environment-value "XDG_DATA_HOME"))
            (legacy (merge-pathnames ".nshell_history" home))
            (destination (merge-pathnames ".local/share/nshell/history" home))
            (legacy-text (format nil "# nshell-history-v2 28~%echo T05_HISTORY_IMPORTED_OK~%"))
            (nshell.infrastructure.persistence:*history-file-path-override* nil))
        (unwind-protect
             (progn
               (with-open-file (stream legacy :direction :output :if-exists :supersede)
                 (write-string legacy-text stream))
               (sb-posix:setenv "HOME" (namestring home) 1)
               (sb-posix:unsetenv "XDG_DATA_HOME")
               (with-repl-test-state
                 (nshell.presentation::initialize-repl-state :load-config-p nil :history-p t)
                 (let ((state (reduce-once (input-state) :ctrl-r)))
                   (dolist (ch (coerce "T05_" 'list)) (setf state (reduce-once state :char ch)))
                   (let* ((entries (nshell.application:search-history-use-case
                                    nshell.presentation::*history*
                                    (nshell.presentation:input-state-search-query state) :contains))
                          (texts (history-kit:history-entry-texts entries)))
                     (setf state (nshell.presentation:apply-history-search-results-to-input-state state texts)))
                   (expect "echo T05_HISTORY_IMPORTED_OK" :to-equal (nshell.presentation:input-state-buffer state)))
                 (setf nshell.presentation::*input-state*
                       (nshell.presentation::make-repl-input-state :buffer "echo T05_SESSION_DONE"))
                 (capture-process-output-event :execute)
                 (expect 1 :to-equal (with-open-file (stream destination)
                                       (loop for line = (read-line stream nil nil) while line count (search "echo T05_HISTORY_IMPORTED_OK" line))))
                 (expect 1 :to-equal (with-open-file (stream destination)
                                       (loop for line = (read-line stream nil nil) while line count (search "echo T05_SESSION_DONE" line))))
                 (setf nshell.presentation::*history* (history-kit:make-history))
                 (nshell.presentation::initialize-repl-state :load-config-p nil :history-p t)
                 (expect (member "echo T05_HISTORY_IMPORTED_OK"
                                 (history-kit:history-entry-texts
                                  (nshell.application:search-history-use-case nshell.presentation::*history* "T05_HISTORY_IMPORTED_OK" :contains))
                                 :test #'string=) :to-be-truthy)
                 (expect 1 :to-equal (with-open-file (stream destination)
                                       (loop for line = (read-line stream nil nil) while line count (search "echo T05_HISTORY_IMPORTED_OK" line))))
                 (expect legacy-text :to-equal (host-kit:read-file-string legacy))))
          (if old-home (sb-posix:setenv "HOME" old-home 1) (sb-posix:unsetenv "HOME"))
          (if old-xdg (sb-posix:setenv "XDG_DATA_HOME" old-xdg 1) (sb-posix:unsetenv "XDG_DATA_HOME")))))))

(defmacro with-counted-history-reads ((reads) &body body)
  "Run BODY as a new session on an absent temporary history file, counting full
reads of a history file in READS."
  (let ((directory (gensym "DIRECTORY"))
        (original (gensym "ORIGINAL")))
    `(host-kit:with-temporary-directory (,directory)
       (let ((nshell.infrastructure.persistence:*history-file-path-override*
               (merge-pathnames "history" ,directory))
             (nshell.infrastructure.persistence::*history-file-snapshot* nil)
             (,reads 0)
             (,original (symbol-function
                         'nshell.infrastructure.persistence::%read-history-records)))
         (with-temporary-functions
             (('nshell.infrastructure.persistence::%read-history-records
               (lambda (stream)
                 (incf ,reads)
                 (funcall ,original stream))))
           ,@body)))))

(defun %saved-history-texts ()
  (mapcar #'nshell.infrastructure.persistence:history-record-text
          (nshell.infrastructure.persistence::%read-history-path
           nshell.infrastructure.persistence:*history-file-path-override*)))

(defun %save-history-texts (&rest texts)
  (dolist (text texts)
    (nshell.infrastructure.persistence:append-history-entry text)))

(describe "file-history-append-snapshot-tests"
  (it "appends-without-reading-while-the-file-is-unchanged"
    (with-counted-history-reads (reads)
      (%save-history-texts "one" "two")
      (nshell.infrastructure.persistence:load-history-file)
      (setf reads 0)
      (%save-history-texts "three" "four" "one" "three")
      (expect 0 :to-equal reads)
      (expect '("one" "two" "three" "four") :to-equal (%saved-history-texts))))

  (it "keeps-the-records-of-two-sessions-that-append-in-turn"
    (with-counted-history-reads (reads)
      (let ((snapshots (list nil nil)))
        (loop for (session text) in '((0 "a1") (1 "b1") (0 "a2") (1 "shared")
                                      (0 "shared") (1 "b2") (0 "a3"))
              do (let ((nshell.infrastructure.persistence::*history-file-snapshot*
                         (nth session snapshots)))
                   (%save-history-texts text)
                   (setf (nth session snapshots)
                         nshell.infrastructure.persistence::*history-file-snapshot*))))
      (expect '("a1" "b1" "a2" "shared" "b2" "a3")
              :to-equal (%saved-history-texts))))

  (it "saves-a-deleted-command-again"
    (with-counted-history-reads (reads)
      (let ((nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t))
        (%save-history-texts "target" "kept")
        (nshell.infrastructure.persistence:load-history-file)
        (nshell.infrastructure.persistence:delete-history-entry "target")
        (expect '("kept") :to-equal (%saved-history-texts))
        (%save-history-texts "target")
        (expect '("kept" "target") :to-equal (%saved-history-texts)))))

  (it "applies-max-entries-without-reading"
    (with-counted-history-reads (reads)
      (%save-history-texts "one" "two")
      (nshell.infrastructure.persistence:load-history-file)
      (setf reads 0)
      (expect :full :to-be
              (nshell.infrastructure.persistence:append-history-entry
               "three" :max-entries 2))
      (expect t :to-be
              (nshell.infrastructure.persistence:append-history-entry
               "two" :max-entries 2))
      (expect t :to-be
              (nshell.infrastructure.persistence:append-history-entry
               "three" :max-entries 3))
      (expect 0 :to-equal reads)
      (expect '("one" "two" "three") :to-equal (%saved-history-texts))))

  (it "repairs-damage-that-appeared-after-the-last-read"
    (with-counted-history-reads (reads)
      (let ((path nshell.infrastructure.persistence:*history-file-path-override*))
        (%save-history-texts "one" "two")
        (nshell.infrastructure.persistence:load-history-file)
        (with-open-file (stream path :direction :output :if-exists :append)
          (format stream "# nshell-history-v3 100~%short"))
        (%save-history-texts "three")
        (expect '("one" "two" "three") :to-equal (%saved-history-texts))
        (expect (probe-file (format nil "~a.corrupt-1" (namestring path)))
                :to-be-truthy))))

  (it "leaves-a-newer-schema-that-appeared-after-the-last-read-unchanged"
    (with-counted-history-reads (reads)
      (let ((path nshell.infrastructure.persistence:*history-file-path-override*)
            (future (format nil "#nshell-history schema_version=99~%"))
            (*error-output* (make-broadcast-stream)))
        (%save-history-texts "one" "two")
        (nshell.infrastructure.persistence:load-history-file)
        (with-open-file (stream path :direction :output :if-exists :supersede)
          (write-string future stream))
        (expect nil :to-be
                (nshell.infrastructure.persistence:append-history-entry "three"))
        (expect future :to-equal (uiop:read-file-string path))))))
