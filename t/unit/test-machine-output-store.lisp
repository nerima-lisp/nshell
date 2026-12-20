;;; Example tests kept: the store creates directories, opens descriptors and prunes real files with ownership checks, so the expectations depend on the filesystem rather than on generated input.
(in-package #:nshell/test)

;;; The full-output store of ux/U6: private session directories under a root,
;;; exclusive owner-only files, and pruning to the newest sessions. Every test
;;; works in a temporary directory, never the real cache.

(defmacro with-machine-store-root ((root) &body body)
  "Bind ROOT to the namestring of <fresh temporary directory>/out/, which does
not exist yet."
  (let ((directory (gensym "DIRECTORY")))
    `(host-kit:with-temporary-directory (,directory)
       (let ((,root (concatenate 'string
                                 (string-right-trim
                                  "/" (sb-ext:native-namestring ,directory))
                                 "/out/")))
         ,@body))))

(defun machine-store-mode (path)
  (logand (sb-posix:stat-mode (sb-posix:lstat (string-right-trim "/" path))) #o7777))

(defun machine-store-exists-p (path)
  (handler-case (progn (sb-posix:lstat (string-right-trim "/" path)) t)
    (sb-posix:syscall-error () nil)))

(defun machine-store-make-session (root name mtime)
  (let ((path (concatenate 'string root name)))
    (sb-posix:mkdir path #o700)
    (with-open-file (out (concatenate 'string path "/1.txt") :direction :output)
      (write-string "x" out))
    (sb-posix:utimes path mtime mtime)
    path))

(defun machine-store-session-name (index)
  (format nil "s_t~5,'0D" index))

(describe "relay redaction and diagnostic tail regressions"
  (it "redacts denylist values split by non-CSI terminal escapes"
    (dolist (escape (list (format nil "~c(B" #\Esc)
                          (format nil "~c)0" #\Esc)
                          (format nil "~c#8" #\Esc)))
      (with-machine-store-root (root)
        (let ((collector (nshell.feature.machine:make-interactive-output-collector :root root)))
          (nshell.feature.machine:interactive-output-begin collector)
          (nshell.feature.machine::interactive-output-mark-merged collector)
          (nshell.feature.machine:interactive-output-append collector
            (format nil "sec~aret~avalue~%" escape escape))
          (nshell.feature.machine:interactive-output-finish collector :denylist-values '("secretvalue"))
          (let ((visible (nshell.feature.machine:clean-output-text
                          (nshell.feature.machine:interactive-output-read collector 1))))
            (expect (search "secretvalue" visible) :to-be-null))))))
  (it "keeps the final line of long merged output for ai why"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let* ((collector (nshell.feature.machine:make-interactive-output-collector :root root))
               (nshell.application::*interactive-error-reader*
                 (lambda (index) (nshell.feature.machine:interactive-output-read collector index :stream :diagnostic)))
               (hooks (nshell.presentation::%make-repl-pty-relay-hooks collector)))
          (nshell.feature.machine:interactive-output-begin collector)
          (funcall (getf hooks :output)
                   (sb-ext:string-to-octets (format nil "~a~%END-SENTINEL~%" (make-string 48000 :initial-element #\x))))
          (nshell.feature.machine:interactive-output-finish collector)
          (expect (search "END-SENTINEL" (or (nshell.application:last-command-output-tail) "")) :to-be-truthy))))))

(describe "relay stopped job publication regressions"
  (it "redacts values added to the environment before a background job finishes"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let* ((collector (nshell.feature.machine:make-interactive-output-collector :root root))
               (hooks (nshell.presentation::%make-repl-pty-relay-hooks collector)))
          (funcall (getf hooks :output) (sb-ext:string-to-octets (format nil "before~%late-value-42~%")))
          (funcall (getf hooks :background))
          (repl-test-set-env "S5_SECRET" "late-value-42" t)
          (funcall (getf hooks :finish))
          (let ((saved (nshell.feature.machine:interactive-output-read collector 1)))
            (expect (search "late-value-42" saved) :to-be-null)
            (expect (search "[REDACTED]" saved) :to-be-truthy))))))
  (it "publishes one complete output after stop and foreground resume"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let* ((collector (nshell.feature.machine:make-interactive-output-collector :root root))
               (nshell.presentation::*interactive-output-collector* collector)
               (hooks nil))
          (nshell.presentation::%call-with-interactive-output-collection
           (lambda ()
             (setf hooks (nshell.presentation::%make-repl-pty-relay-hooks collector))
             (funcall (getf hooks :output) (sb-ext:string-to-octets (format nil "before~%")))
             (funcall (getf hooks :background))))
          (nshell.presentation::%call-with-interactive-output-collection
           (lambda ()
             (funcall (getf hooks :foreground))
             (funcall (getf hooks :output) (sb-ext:string-to-octets (format nil "after~%")))
             (funcall (getf hooks :finish))))
          (expect (nshell.feature.machine:interactive-output-read collector 1)
                  :to-equal (format nil "before~%after~%"))
          (expect (nshell.feature.machine:interactive-output-read collector 2) :to-be-null))))))

(describe "interactive output collector"
  (it "joins UTF-8 sequences split between relay reads"
    (with-machine-store-root (root)
      (let* ((collector (nshell.feature.machine:make-interactive-output-collector :root root))
             (octets (nshell.util:utf-8-octets "猫")))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine:interactive-output-append
         collector (nshell.util:octets-to-string (subseq octets 0 1)))
        (nshell.feature.machine:interactive-output-append
         collector (nshell.util:octets-to-string (subseq octets 1)))
        (nshell.feature.machine:interactive-output-finish collector :denylist-values '("猫"))
        (expect "[REDACTED]" :to-equal
                (nshell.feature.machine:interactive-output-read collector 1)))))

  (it "publishes detached job output without mixing an active command"
    (with-machine-store-root (root)
      (let* ((collector (nshell.feature.machine:make-interactive-output-collector :root root))
             (job (nshell.feature.machine::interactive-output-detach collector)))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine:interactive-output-append collector "first")
        (nshell.feature.machine:interactive-output-finish collector)
        (nshell.feature.machine:interactive-output-append job "job secret!")
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine:interactive-output-append collector "second")
        (nshell.feature.machine::interactive-output-publish
         collector job :denylist-values '("secret!"))
        (nshell.feature.machine:interactive-output-finish collector)
        (expect "second" :to-equal
                (nshell.feature.machine:interactive-output-read collector 1))
        (expect "job [REDACTED]" :to-equal
                (nshell.feature.machine:interactive-output-read collector 2))
        (expect "first" :to-equal
                (nshell.feature.machine:interactive-output-read collector 3)))))

  (it "keeps bounded command output in newest-first order"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine::make-interactive-output-collector
                        :root root :max-bytes 4)))
        (nshell.feature.machine::interactive-output-begin collector)
        (nshell.feature.machine::interactive-output-append collector "abc ")
        (nshell.feature.machine::interactive-output-append collector "def")
        (nshell.feature.machine::interactive-output-finish collector)
        (nshell.feature.machine::interactive-output-begin collector)
        (nshell.feature.machine::interactive-output-append collector "xy")
        (nshell.feature.machine::interactive-output-finish collector)
        (expect "xy" :to-equal
                (nshell.feature.machine::interactive-output-read collector 1))
        (expect "abc " :to-equal
                (nshell.feature.machine::interactive-output-read collector 2)))))

  (it "does not create a store in private mode"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine::make-interactive-output-collector
                        :root root :private-p t)))
        (nshell.feature.machine::interactive-output-begin collector)
        (nshell.feature.machine::interactive-output-append collector "private")
        (nshell.feature.machine::interactive-output-finish collector)
        (expect (machine-store-exists-p root) :to-be-null))))

  (it "redacts credential-shaped output before writing it"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector :root root)))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine:interactive-output-append collector "abcdefghijklmnopqrstuvwxyz")
        (nshell.feature.machine:interactive-output-finish collector)
        (expect "[REDACTED]" :to-equal
                (nshell.feature.machine:interactive-output-read collector 1)))))

  (it "keeps the bounded prefix when output has no whitespace"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector
                        :root root :max-bytes 4)))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine:interactive-output-append collector "abcdef")
        (nshell.feature.machine:interactive-output-finish collector)
        (expect "abcd" :to-equal
                (nshell.feature.machine:interactive-output-read collector 1)))))

  (it "makes long Lisp output available through out"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let* ((nshell.presentation::*interactive-output-collector*
                 (nshell.feature.machine:make-interactive-output-collector :root root))
               (nshell.application::*interactive-output-reader*
                 (lambda (index)
                   (nshell.feature.machine:interactive-output-read
                    nshell.presentation::*interactive-output-collector* index))))
          (capture-standard-output
            (nshell.presentation::%evaluate-repl-reader-submission
             "(format t \"~a\" (make-string 40000 :initial-element #\\x))" :sexp))
          (expect (nshell.application:evaluate-reader-result-in-context
                   (nshell.presentation::%make-repl-shell-context)
                   (first (nshell.domain.parsing:read-submission "(out)" :reader-context :sexp)))
                  :to-be-truthy)))))

  (it "redacts environment values in evaluated command output"
    (with-machine-store-root (root)
      (with-repl-test-state
        (repl-test-set-env "S5_SECRET" "small-secret!" t)
        (let ((nshell.presentation::*interactive-output-collector*
                (nshell.feature.machine:make-interactive-output-collector :root root)))
          (let ((visible
                  (capture-standard-output
                    (nshell.presentation::%evaluate-repl-reader-submission
                     "(echo $S5_SECRET)" :sexp))))
            (expect (search "small-secret!" visible) :to-be-truthy))
          (expect (search "small-secret!"
                          (nshell.feature.machine:interactive-output-read
                           nshell.presentation::*interactive-output-collector* 1))
                  :to-be-null)))))

  (it "s5 review redacts an environment secret changed during a command"
    (with-machine-store-root (root)
      (with-repl-test-state
        (repl-test-set-env "S5_SECRET" "previous-secret!" t)
        (let ((nshell.presentation::*interactive-output-collector*
                (nshell.feature.machine:make-interactive-output-collector :root root)))
          (capture-standard-output
            (nshell.presentation::%call-with-repl-command-output-collection
             (lambda ()
               (nshell.presentation::%evaluate-repl-reader-submission
                "(echo $S5_SECRET)" :sexp)
               (repl-test-set-env "S5_SECRET" "changed-secret!" t))))
          (expect (search "previous-secret!"
                          (nshell.feature.machine:interactive-output-read
                           nshell.presentation::*interactive-output-collector* 1))
                  :to-be-null)))))

  (it "does not save an environment secret cut by the output limit"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector
                        :root root :max-bytes 4)))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine:interactive-output-append collector "secret!")
        (nshell.feature.machine:interactive-output-finish collector
                                                          :denylist-values '("secret!"))
        (expect (search "secr" (or (nshell.feature.machine:interactive-output-read collector 1) ""))
                :to-be-null))))

  (it "saves a Lisp failure diagnostic for ai why"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let* ((nshell.presentation::*history-persistence-enabled-p* nil)
               (nshell.presentation::*interactive-output-collector*
                 (nshell.feature.machine:make-interactive-output-collector :root root))
               (nshell.application::*interactive-error-reader*
                 (lambda (index)
                   (nshell.feature.machine:interactive-output-read
                    nshell.presentation::*interactive-output-collector* index :stream :stderr))))
          (capture-standard-output
            (nshell.presentation::%execute-command-line "(error \"boom\")"))
          (expect (search "boom" (or (nshell.application:last-command-output-tail) ""))
                  :to-be-truthy)))))

  (it "uses merged relay output for ai why and keeps non-relay stderr separate"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let* ((collector (nshell.feature.machine:make-interactive-output-collector :root root))
               (nshell.application::*interactive-error-reader*
                 (lambda (index)
                   (nshell.feature.machine:interactive-output-read collector index :stream :diagnostic))))
          (nshell.feature.machine:interactive-output-begin collector)
          (let ((hooks (nshell.presentation::%make-repl-pty-relay-hooks collector)))
            (funcall (getf hooks :output)
                     (sb-ext:string-to-octets (format nil "normal~%diagnostic~%") :external-format :utf-8)))
          (nshell.feature.machine:interactive-output-finish collector)
          (expect (format nil "normal~%diagnostic~%") :to-equal
                  (nshell.application:last-command-output-tail))
          (nshell.feature.machine:interactive-output-begin collector)
          (nshell.feature.machine:interactive-output-append collector (format nil "ordinary stdout~%"))
          (nshell.feature.machine:interactive-output-append collector (format nil "ordinary stderr~%") :stream :stderr)
          (nshell.feature.machine:interactive-output-finish collector)
          (expect (format nil "ordinary stderr~%") :to-equal
                  (nshell.application:last-command-output-tail))))))

  (it "preserves relay terminal bytes and normalizes CRLF"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector :root root)))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine::interactive-output-mark-merged collector)
        (nshell.feature.machine:interactive-output-append
         collector (format nil "~c[31mred~c[0m~c~c" #\Esc #\Esc #\Return #\Newline))
        (nshell.feature.machine:interactive-output-finish collector)
        (expect (format nil "~c[31mred~c[0m~%" #\Esc #\Esc) :to-equal
                (nshell.feature.machine:interactive-output-read collector 1)))))

  (it "redacts secrets split by relay terminal escapes"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector :root root)))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine::interactive-output-mark-merged collector)
        (nshell.feature.machine:interactive-output-append
         collector (format nil "secret~c[31mvalue~c[0m~%" #\Esc #\Esc))
        (nshell.feature.machine:interactive-output-finish collector :denylist-values '("secretvalue"))
        (let* ((text (nshell.feature.machine:interactive-output-read collector 1))
               (visible (nshell.feature.machine:clean-output-text text)))
          (expect (search "secretvalue" visible) :to-be-null)))))

  (it "handles a pruned session and bounds retained command names"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector :root root)))
        (dotimes (index 101)
          (nshell.feature.machine:interactive-output-begin collector)
          (nshell.feature.machine:interactive-output-append collector (format nil "~d" index))
          (nshell.feature.machine:interactive-output-finish collector))
        (expect 100 :to-equal
                (length (nshell.feature.machine::interactive-output-collector-names collector)))
        (expect nil :to-be
                (nshell.feature.machine:interactive-output-read collector 101))
        (nshell.feature.machine::%delete-session-directory
         (nshell.feature.machine:output-session-directory
          (nshell.feature.machine::interactive-output-collector-session collector)))
        (expect nil :to-be
                (nshell.feature.machine:interactive-output-read collector 2)))))

  (it "removes terminal control sequences from stored output"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector :root root)))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine:interactive-output-append
         collector (format nil "~c[31mred~c[0m~%" #\Esc #\Esc))
        (nshell.feature.machine:interactive-output-finish collector)
        (expect (format nil "red~%") :to-equal
                (nshell.feature.machine:interactive-output-read collector 1)))))

  (it "keeps stderr separate for failure explanations"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let ((nshell.presentation::*interactive-output-collector*
                (nshell.feature.machine:make-interactive-output-collector :root root)))
          (declare (special nshell.presentation::*interactive-output-collector*))
          (expect "failure" :to-equal
                  (with-output-to-string (*error-output*)
                    (nshell.presentation::%execute-with-repl-shell-context
                     (lambda (context)
                       (declare (ignore context))
                       (write-string "failure" *error-output*)
                       (values nil 1)))))
          (expect "failure" :to-equal
                  (nshell.feature.machine:interactive-output-read
                   nshell.presentation::*interactive-output-collector* 1 :stream :stderr))))))

  (it "retains the end of stderr when it exceeds the limit"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector
                        :root root :max-bytes 8)))
        (nshell.feature.machine:interactive-output-begin collector)
        (nshell.feature.machine:interactive-output-append
         collector (format nil "first~%last~%") :stream :stderr)
        (nshell.feature.machine:interactive-output-finish collector)
        (expect (format nil "last~%") :to-equal
                (nshell.feature.machine:interactive-output-read collector 1 :stream :stderr)))))

  (it "does not expose a truncated multiline credential block"
    (with-machine-store-root (root)
      (let ((collector (nshell.feature.machine:make-interactive-output-collector
                        :root root :max-bytes 16)))
        (nshell.feature.machine:interactive-output-begin collector)
        (dolist (part (list "-----BE" "GIN TEST-----" (format nil "~%short~%short~%")))
          (nshell.feature.machine:interactive-output-append collector part :stream :stderr))
        (nshell.feature.machine:interactive-output-finish collector)
        (expect "" :to-equal
                (nshell.feature.machine:interactive-output-read collector 1 :stream :stderr)))))

  (it "copies lisp and returned output while keeping it visible"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let ((nshell.presentation::*interactive-output-collector*
                (nshell.feature.machine::make-interactive-output-collector :root root)))
          (declare (special nshell.presentation::*interactive-output-collector*))
          (expect "direct returned" :to-equal
                  (capture-standard-output
                    (nshell.presentation::%execute-with-repl-shell-context
                     (lambda (context)
                       (declare (ignore context))
                       (write-string "direct ")
                       (values "returned" 0)))))
          (expect "direct returned" :to-equal
                  (nshell.feature.machine::interactive-output-read
                   nshell.presentation::*interactive-output-collector* 1))))))

  (it "finishes a command before reading the stored output"
    (with-machine-store-root (root)
      (with-repl-test-state
        (let ((nshell.presentation::*interactive-output-collector*
                (nshell.feature.machine:make-interactive-output-collector :root root)))
          (declare (special nshell.presentation::*interactive-output-collector*))
          (capture-standard-output
            (nshell.presentation::%call-with-interactive-output-collection
             (lambda ()
               (nshell.presentation::%execute-with-repl-shell-context
                (lambda (context)
                  (declare (ignore context))
                  (values "command output" 0))))))
          (expect "command output" :to-equal
                  (nshell.feature.machine:interactive-output-read
                   nshell.presentation::*interactive-output-collector* 1)))))))

(describe "machine output store"
  ;; Retained: Checks the process environment and home-directory fallback.
  (it "puts the root under an absolute XDG_CACHE_HOME, else under HOME"
    (let ((saved (host-kit:getenv "XDG_CACHE_HOME")))
      (unwind-protect
           (progn
             (sb-posix:setenv "XDG_CACHE_HOME" "/xdg/cache/" 1)
             (expect (nshell.feature.machine:output-store-root)
                     :to-equal "/xdg/cache/nshell/out/")
             (sb-posix:setenv "XDG_CACHE_HOME" "relative/cache" 1)
             (expect (nshell.feature.machine:output-store-root)
                     :to-equal (concatenate
                                'string
                                (string-right-trim
                                 "/" (sb-ext:native-namestring (user-homedir-pathname)))
                                "/.cache/nshell/out/")))
        (if saved
            (sb-posix:setenv "XDG_CACHE_HOME" saved 1)
            (sb-posix:unsetenv "XDG_CACHE_HOME")))))

  ;; Retained: Checks actual file modes, UTF-8 contents, and exclusive creation.
  (it "creates a private session directory and exclusive private files"
    (with-machine-store-root (root)
      (let ((session (nshell.feature.machine:open-output-session :root root)))
        (expect session :to-be-truthy)
        (let ((id (nshell.feature.machine:output-session-id session))
              (directory (nshell.feature.machine:output-session-directory session)))
          (expect (length id) :to-be 8)
          (expect (subseq id 0 2) :to-equal "s_")
          (expect directory :to-equal (concatenate 'string root id "/"))
          (expect (machine-store-mode root) :to-be #o700)
          (expect (machine-store-mode directory) :to-be #o700)
          (let ((path (nshell.feature.machine:output-session-write
                       session "1.txt" (format nil "caf~C~%" (code-char #xe9)))))
            (expect path :to-equal (concatenate 'string directory "1.txt"))
            (expect (machine-store-mode path) :to-be #o600)
            (expect (uiop:read-file-string path :external-format :utf-8)
                    :to-equal (format nil "caf~C~%" (code-char #xe9))))
          (expect (nshell.feature.machine:output-session-write session "1.txt" "again")
                  :to-be-null)
          (expect (nshell.feature.machine:output-session-write session "../x" "x")
                  :to-be-null)
          (expect (machine-store-exists-p (concatenate 'string root "x"))
                  :to-be-null)))))

  (it "stores a raw-byte character as the octet it stands for"
    (with-machine-store-root (root)
      (let* ((session (nshell.feature.machine:open-output-session :root root))
             (text (coerce (list #\a (nshell.util:raw-byte-char 255) (code-char #xe9)
                                 (nshell.util:raw-byte-char 128))
                           'string))
             (path (nshell.feature.machine:output-session-write session "1.bin" text)))
        (expect path :to-be-truthy)
        (with-open-file (in path :element-type '(unsigned-byte 8))
          (let ((octets (make-array (file-length in) :element-type '(unsigned-byte 8))))
            (read-sequence octets in)
            (expect (coerce octets 'list) :to-equal '(97 255 195 169 128)))))))

  ;; Retained: Checks the real directory mode and unchanged directory contents.
  (it "refuses an existing root that group or other can access, leaving its mode"
    (with-machine-store-root (root)
      (let ((directory (string-right-trim "/" root)))
        (sb-posix:mkdir directory #o700)
        (sb-posix:chmod directory #o755)
        (expect (nshell.feature.machine:open-output-session :root root) :to-be-null)
        (expect (machine-store-mode root) :to-be #o755)
        (expect (nshell.feature.machine::%directory-entries directory) :to-be-null))))

  ;; Retained: Checks a real symlink and its target directory.
  (it "returns NIL for a symlinked root"
    (with-machine-store-root (root)
      (let ((target (concatenate 'string (string-right-trim "/" root) "-target")))
        (sb-posix:mkdir target #o700)
        (sb-posix:symlink target (string-right-trim "/" root))
        (expect (nshell.feature.machine:open-output-session :root root) :to-be-null)
        (expect (nshell.feature.machine::%directory-entries target) :to-be-null))))

  ;; Retained: Checks that a planted symlink does not create its target.
  (it "does not write through a symlink planted at the file name"
    (with-machine-store-root (root)
      (let* ((session (nshell.feature.machine:open-output-session :root root))
             (directory (nshell.feature.machine:output-session-directory session))
             (victim (concatenate 'string root "victim")))
        (sb-posix:symlink victim (concatenate 'string directory "2.txt"))
        (expect (nshell.feature.machine:output-session-write session "2.txt" "x")
                :to-be-null)
        (expect (machine-store-exists-p victim) :to-be-null))))

  ;; Retained: Checks pruning order and the retained exception on disk.
  (it "keeps at most 50 sessions in total, counting the excepted one"
    (with-machine-store-root (root)
      (let* ((current (nshell.feature.machine:open-output-session :root root))
             (current-directory
               (string-right-trim
                "/" (nshell.feature.machine:output-session-directory current)))
             (paths (loop for index from 0 below 60
                          collect (machine-store-make-session
                                   root (machine-store-session-name index)
                                   (+ 1000000 index)))))
        (sb-posix:utimes current-directory 1 1)
        (let ((deleted (nshell.feature.machine:prune-output-sessions
                        :root root :except current)))
          (expect (length deleted) :to-be 11)
          (expect (sort (copy-list deleted) #'string<)
                  :to-equal (subseq paths 0 11))
          (expect (every #'machine-store-exists-p (subseq paths 11)) :to-be-truthy)
          (expect (machine-store-exists-p current-directory) :to-be-truthy)
          (expect (machine-store-exists-p (concatenate 'string root "VERSION")) :to-be-truthy)
          (expect (length (nshell.feature.machine::%directory-entries
                           (string-right-trim "/" root)))
                  :to-be 51)))))

  ;; Retained: Checks pruning of real directories with identical timestamps.
  (it "keeps 50 sessions in total when every mtime ties"
    (with-machine-store-root (root)
      (let ((current (nshell.feature.machine:open-output-session :root root)))
        (loop for index from 0 below 60
              do (machine-store-make-session
                  root (machine-store-session-name index) 1000000))
        (sb-posix:utimes (string-right-trim
                          "/" (nshell.feature.machine:output-session-directory current))
                         1000000 1000000)
        (nshell.feature.machine:prune-output-sessions :root root :except current)
        (expect (machine-store-exists-p (concatenate 'string root "VERSION")) :to-be-truthy)
        (expect (length (nshell.feature.machine::%directory-entries
                         (string-right-trim "/" root)))
                :to-be 51)
        (expect (machine-store-exists-p
                 (nshell.feature.machine:output-session-directory current))
                :to-be-truthy))))

  ;; Retained: Checks actual symlinks, nested directories, and deletion failures.
  (it "leaves other names, symlinks and directories with subdirectories alone"
    (with-machine-store-root (root)
      (sb-posix:mkdir (string-right-trim "/" root) #o700)
      (let* ((outside (concatenate 'string (string-right-trim "/" root) "-outside"))
             (other (machine-store-make-session root "keep-me" 1))
             (long-name (machine-store-make-session root "s_abcdefg" 1))
             (nested (machine-store-make-session root "s_nest00" 2))
             (link (concatenate 'string root "s_link00")))
        (sb-posix:mkdir outside #o700)
        (with-open-file (out (concatenate 'string outside "/keep.txt") :direction :output)
          (write-string "x" out))
        (sb-posix:symlink outside link)
        (sb-posix:mkdir (concatenate 'string nested "/sub") #o700)
        (multiple-value-bind (deleted failed)
            (nshell.feature.machine:prune-output-sessions :root root :keep 0)
          (expect deleted :to-be-null)
          (expect (mapcar #'car failed) :to-equal (list nested)))
        (expect (every #'machine-store-exists-p
                       (list other long-name nested link
                             (concatenate 'string outside "/keep.txt")))
                :to-be-truthy))))

  ;; Retained: Checks repeated deletion against the real filesystem.
  (it "tolerates a session directory that vanishes during pruning"
    (with-machine-store-root (root)
      (sb-posix:mkdir (string-right-trim "/" root) #o700)
      (let ((path (machine-store-make-session root "s_gone00" 1)))
        (expect (nshell.feature.machine::%delete-session-directory path) :to-be-truthy)
        (expect (machine-store-exists-p path) :to-be-null)
        (expect (nshell.feature.machine::%delete-session-directory path)
                :to-be-truthy)))))

(defun machine-output-store-session-name-property (suffix)
  (let* ((name (concatenate (quote string) "s_" suffix))
         (expected (and (= (length suffix) 6)
                        (every (lambda (char) (find char "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")) suffix))))
    (eq (not (null expected))
        (not (null (nshell.feature.machine::%session-name-p name))))))

(defun machine-output-store-trim-property (base slash-count)
  (let ((path (concatenate 'string base (make-string slash-count :initial-element #\/))))
    (string= (nshell.feature.machine::%without-trailing-slash path)
             (if (zerop (length base)) "/" base))))

(describe "machine output store naming properties"
  ;; Property: session identifiers have exactly six ASCII alphanumeric suffix characters.
  (it "checks session name length and alphabet"
    (dolist (suffix '("abcdef" "abcde" "abcdefg" "012345" "ab-cde"))
      (expect (machine-output-store-session-name-property suffix) :to-be t))
    (expect (nshell.feature.machine::%session-name-p "s_ab-cd") :to-be-null)
    (check-property (:trials 25)
        ((suffix (gen-string :characters "abcXYZ012-" :min-length 0 :max-length 10)))
      (machine-output-store-session-name-property suffix)))

  ;; Property: removing trailing slashes preserves the root and the path components.
  (it "normalizes trailing slashes"
    (dolist (case '(("" 1) ("" 3) ("/out" 0) ("/out" 2)))
      (expect (machine-output-store-trim-property (first case) (second case)) :to-be t))
    (check-property (:trials 25)
        ((base (gen-string :characters "abc012" :min-length 0 :max-length 12))
         (count (gen-in-range 0 5)))
      (machine-output-store-trim-property base count))))
