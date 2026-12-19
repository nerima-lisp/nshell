(in-package #:nshell/test)

(defun octets->string (octets count)
  (coerce (loop for i below count
                collect (code-char (aref octets i)))
          'string))

(defun string->octets (string)
  (nshell.util:utf-8-octets string))

(defun line (text)
  (concatenate 'string text (string #\Newline)))

(defun pty-test-read-available (fd &key (timeout-usec 500000) (limit 4096))
  (let ((buffer (make-array limit :element-type '(unsigned-byte 8))))
    (sb-alien:with-alien ((read-fds (sb-alien:struct sb-unix:fd-set)))
      (sb-unix:fd-zero (sb-alien:addr read-fds))
      (sb-unix:fd-set fd (sb-alien:addr read-fds))
      (multiple-value-bind (ready errno)
          (sb-unix:unix-fast-select (1+ fd) (sb-alien:addr read-fds) nil nil 0 timeout-usec)
        (declare (ignore errno))
        (when (and ready (plusp ready) (sb-unix:fd-isset fd (sb-alien:addr read-fds)))
          (let ((count (ignore-errors
                         (nshell.infrastructure.acl:pty-read fd buffer limit))))
            (when (and count (plusp count))
              (octets->string buffer count))))))))

(defun pty-test-read-until (fd needle &key (attempts 20) (sleep-seconds 0.05))
  (let ((output ""))
    (dotimes (i attempts output)
      (let ((chunk (pty-test-read-available fd)))
        (when chunk
          (setf output (concatenate 'string output chunk))
          (when (search needle output :test #'char-equal)
            (return output)))
        (unless chunk
          (sleep sleep-seconds))))))

(defmacro with-open-pty ((master slave slave-name) &body body)
  "Bind a raw PTY pair and close both descriptors after BODY."
  `(multiple-value-bind (,master ,slave ,slave-name)
       (nshell.infrastructure.acl:open-pty)
     (unwind-protect
          (progn ,@body)
       (nshell.infrastructure.acl:pty-close ,master ,slave))))

(describe "pty-availability-probe"
  (it "caches-success-only-after-closing-the-pair"
    (let ((*pty-availability* :unknown)
          (opens 0)
          (closed nil))
      (with-rebound-function (nshell.infrastructure.acl:open-pty
                             (lambda () (incf opens) (values 10 11 "probe")))
        (with-rebound-function (nshell.infrastructure.acl:pty-close
                               (lambda (master slave)
                                 (push (list master slave) closed)))
          (expect t :to-equal (pty-available-p))
          (expect t :to-equal (pty-available-p))
          (expect 1 :to-equal opens)
          (expect '((10 11)) :to-equal closed)))))
  (it "caches-known-open-capability-failures"
    (dolist (errno (list sb-posix:eacces sb-posix:eperm sb-posix:enoent
                        sb-posix:enodev sb-posix:enxio sb-posix:enosys))
      (let ((*pty-availability* :unknown)
            (opens 0))
        (with-rebound-function (nshell.infrastructure.acl:open-pty
                               (lambda ()
                                 (incf opens)
                                 (error 'sb-posix:syscall-error
                                        :name "open" :errno errno)))
          (expect nil :to-equal (pty-available-p))
          (expect nil :to-equal (pty-available-p))
          (expect 1 :to-equal opens)))))
  (it "propagates-programming-errors-from-open"
    (let ((*pty-availability* :unknown))
      (with-rebound-function (nshell.infrastructure.acl:open-pty
                             (lambda () (error 'type-error :datum nil
                                                          :expected-type 'integer)))
        (expect (lambda () (pty-available-p)) :to-throw 'type-error)
        (expect :unknown :to-equal *pty-availability*))))
  (it "propagates-unexpected-open-syscall-errors"
    (let ((*pty-availability* :unknown))
      (with-rebound-function (nshell.infrastructure.acl:open-pty
                             (lambda ()
                               (error 'sb-posix:syscall-error
                                      :name "open" :errno sb-posix:ebadf)))
        (expect (lambda () (pty-available-p)) :to-throw 'sb-posix:syscall-error)
        (expect :unknown :to-equal *pty-availability*))))
  (it "does-not-treat-cleanup-errors-as-unavailability"
    (let ((*pty-availability* :unknown))
      (with-rebound-function (nshell.infrastructure.acl:open-pty
                             (lambda () (values 10 11 "probe")))
        (with-rebound-function (nshell.infrastructure.acl:pty-close
                               (lambda (master slave)
                                 (declare (ignore master slave))
                                 (error 'sb-posix:syscall-error
                                        :name "close" :errno sb-posix:eacces)))
          (expect (lambda () (pty-available-p)) :to-throw 'sb-posix:syscall-error)
          (expect :unknown :to-equal *pty-availability*))))))

(describe "pty-tests"
  (it "pty-data-boundaries-preserve-octets-and-close-empty-pair"
    "PTY data conversion and nil-safe cleanup preserve their contracts."
    (let ((octets (nshell.util:utf-8-octets "A~")))
      (expect '(65 126) :to-equal (coerce octets 'list)))
    (expect '(227 129 130 227 129 132)
            :to-equal
            (coerce (nshell.util:utf-8-octets "あい") 'list))
    (expect t :to-equal
            (nshell.infrastructure.acl:pty-close nil nil))
    #+(or darwin linux)
    (let ((flags (nshell.infrastructure.acl::%pty-open-flags)))
      (expect sb-posix:o-rdwr :to-equal
              (logand flags sb-posix:o-rdwr))
      (expect sb-posix:o-noctty :to-equal
              (logand flags sb-posix:o-noctty))))

  (it "pty-output-ring-retains-only-the-bounded-tail"
    (let* ((ring (nshell.infrastructure.acl::make-pty-ring-buffer 4))
           (octets (nshell.util:utf-8-octets "abcdef")))
      (nshell.infrastructure.acl::%pty-ring-append ring octets (length octets))
      (expect '(99 100 101 102)
              :to-equal
              (coerce (nshell.infrastructure.acl::%pty-ring-octets ring)
                      'list))))

  (it "pty-syscall-contract-distinguishes-success-and-failure"
    "Low-level syscall results use NIL or negative integers as failures."
    (expect (nshell.infrastructure.acl::%syscall-failed-p 0) :to-be-falsy)
    (expect (nshell.infrastructure.acl::%syscall-failed-p :success) :to-be-falsy)
    (expect (nshell.infrastructure.acl::%syscall-failed-p nil) :to-be-truthy)
    (expect (nshell.infrastructure.acl::%syscall-failed-p -1) :to-be-truthy)
    (expect 0 :to-equal
            (nshell.infrastructure.acl::%check-errno 0 "successful syscall"))
    (expect (lambda ()
            (nshell.infrastructure.acl::%check-errno nil "failed syscall"))
            :to-throw 'error))

  (it "pty-slave-open-reports-missing-device"
    "Opening a missing slave device reports the operating-system error."
    #+(or darwin linux)
    (expect (lambda ()
              (nshell.infrastructure.acl::%open-slave
               "/definitely/missing/nshell-pty-device"))
            :to-throw 'error)
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-spawn-validates-input-contract-before-opening-a-pty"
    "PTY creation rejects malformed programs, arguments, and dimensions early."
    (expect (lambda ()
              (nshell.infrastructure.acl:pty-spawn 42 '()))
            :to-throw 'type-error)
    (expect (lambda ()
              (nshell.infrastructure.acl:pty-spawn "/bin/echo" '(42)))
            :to-throw 'error)
    (expect (lambda ()
              (nshell.infrastructure.acl:pty-spawn "/bin/echo" '() :rows 0))
            :to-throw 'error)
    (expect (lambda ()
              (nshell.infrastructure.acl:pty-spawn "/bin/echo" '() :cols -1))
            :to-throw 'error)
    (expect t :to-equal
            (nshell.infrastructure.acl::%validate-pty-spawn-input
             "/bin/echo" '("hello") 24 80)))

  (it "checked-syscall-macro-returns-result-after-body"
    "The syscall boundary macro keeps the result available after successful work."
    (let ((body-result nil))
      (flet ((nshell.infrastructure.acl::%syscall-failed-p (result)
               (declare (ignore result))
               nil))
        (expect 7 :to-equal
                (nshell.infrastructure.acl::with-checked-syscall
                    ("test-syscall" 7)
                  (setf body-result :ran))))
      (expect :ran :to-equal body-result)))

  (it "checked-syscall-macro-reports-failure-before-body"
    "The syscall boundary macro raises an error and skips BODY for failed work."
    (let ((body-ran nil))
      (expect (lambda ()
                (nshell.infrastructure.acl::with-checked-syscall
                    ("test-syscall" nil)
                  (setf body-ran t)))
              :to-throw 'error)
      (expect nil :to-be body-ran)))

  (it "checked-syscall-macro-does-not-capture-result"
    "The syscall boundary macro keeps its temporary result binding hygienic."
    (let ((result :caller-value))
      (flet ((nshell.infrastructure.acl::%syscall-failed-p (value)
               (declare (ignore value))
               nil))
        (expect 7 :to-equal
                (nshell.infrastructure.acl::with-checked-syscall
                    ("test-syscall" 7)
                  result)))
      (expect :caller-value :to-be result)))

  (it "pty-child-resource-helpers-are-nil-safe"
    "Child-side cleanup helpers tolerate absent or already-invalid resources."
    #+(or darwin linux)
    (progn
      (expect sb-posix:o-rdwr :to-equal
              (nshell.infrastructure.acl::%pty-child-open-flags))
      (expect nil :to-be
              (nshell.infrastructure.acl::%pty-close-fd nil))
      (expect nil :to-be
              (nshell.infrastructure.acl::%pty-close-fd -1))
      (multiple-value-bind (read-fd write-fd) (sb-posix:pipe)
        (declare (ignore write-fd))
        (expect 0 :to-equal
                (nshell.infrastructure.acl::%pty-close-fd read-fd)))
      (expect nil :to-be
              (nshell.infrastructure.acl::%free-c-string-vector nil))
      (expect nil :to-be
              (nshell.infrastructure.acl::%signal-pty-child-ready nil 0)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-child-argv-vectors-are-null-terminated"
    "Child exec vectors preserve argument order and terminate with a null pointer."
    #+(or darwin linux)
    (let ((vector (nshell.infrastructure.acl::%make-c-string-vector
                   '("program" "--flag" "value"))))
      (unwind-protect
           (progn
             (expect "program" :to-equal
                     (sb-alien:deref vector 0))
             (expect "--flag" :to-equal
                     (sb-alien:deref vector 1))
             (expect "value" :to-equal
                     (sb-alien:deref vector 2))
             (expect nil :to-be
                     (sb-alien:deref vector 3)))
        (nshell.infrastructure.acl::%free-c-string-vector vector)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-exec-vector-scope-cleans-up-after-body"
    "The child exec vector scope exposes both vectors and always returns the body result."
    #+(or darwin linux)
    (expect :completed :to-equal
            (nshell.infrastructure.acl::%with-pty-exec-vectors
                (argv envp "program" '("--flag"))
              (expect "program" :to-equal (sb-alien:deref argv 0))
              (expect nil :to-be (sb-alien:deref argv 2))
              (expect (sb-alien:deref envp 0) :to-be-truthy)
              :completed))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-ready-pipe-transfers-status-byte"
    "The readiness protocol transfers exactly one setup status byte."
    #+(or darwin linux)
    (multiple-value-bind (read-fd write-fd) (sb-posix:pipe)
      (unwind-protect
           (progn
              (expect (nshell.infrastructure.acl::%pty-write-ready-byte
                       write-fd
                       nshell.infrastructure.acl::+pty-child-ready-ok+)
                      :to-be-truthy)
             (expect nshell.infrastructure.acl::+pty-child-ready-ok+ :to-equal
                     (nshell.infrastructure.acl::%pty-read-ready-byte read-fd)))
        (nshell.infrastructure.acl::%pty-close-fd read-fd)
        (nshell.infrastructure.acl::%pty-close-fd write-fd)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-ready-pipe-reports-read-boundaries"
      "Readiness failures distinguish an invalid descriptor from orderly EOF."
    #+(or darwin linux)
    (progn
      (expect (lambda ()
                (nshell.infrastructure.acl::%pty-read-ready-byte -1))
              :to-throw 'error)
      (multiple-value-bind (read-fd write-fd) (sb-posix:pipe)
        (unwind-protect
             (progn
               (nshell.infrastructure.acl::%pty-close-fd write-fd)
               (setf write-fd nil)
               (expect :eof :to-equal
                       (nshell.infrastructure.acl::%pty-read-ready-byte read-fd)))
          (nshell.infrastructure.acl::%pty-close-fd read-fd)
          (nshell.infrastructure.acl::%pty-close-fd write-fd))))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-ready-pipe-reports-child-setup-failure"
  "The parent rejects a child setup failure and reaps the child while another thread is live."
  #+(or darwin linux)
  (let* ((release (sb-thread:make-semaphore :count 0))
         (worker (sb-thread:make-thread
                  (lambda () (sb-thread:wait-on-semaphore release)))))
    (unwind-protect
         (multiple-value-bind (read-fd write-fd) (sb-posix:pipe)
           (let ((process nil) (reaped nil))
             (unwind-protect
                  (progn
                    (setf process
                          (nshell.infrastructure.acl::%spawn-posix-process
                           "/bin/sh" (list "-c" "printf \"\\001\"; exit 127")
                           nil :output write-fd :error nil))
                    (nshell.infrastructure.acl::%pty-close-fd write-fd)
                    (setf write-fd nil)
                    (let ((pid (nshell.infrastructure.acl::native-process-pid process)))
                      (expect (lambda () (nshell.infrastructure.acl::%wait-for-pty-child-ready
                                          read-fd pid))
                              :to-throw (quote error))
                      (setf reaped t)
                      (expect (lambda () (sb-posix:waitpid pid sb-posix:wnohang))
                              :to-throw (quote sb-posix:syscall-error))))
               (nshell.infrastructure.acl::%pty-close-fd read-fd)
               (nshell.infrastructure.acl::%pty-close-fd write-fd)
               (when process
                 (unless reaped
                   (ignore-errors (sb-posix:waitpid
                                   (nshell.infrastructure.acl::native-process-pid process) 0)))
                 (nshell.infrastructure.acl::%unregister-native-process process)))))
      (sb-thread:signal-semaphore release)
      (sb-thread:join-thread worker)))
  #-(or darwin linux)
  (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-ready-pipe-accepts-child-setup-success"
    "The parent accepts a readiness byte that reports successful child setup."
    #+(or darwin linux)
    (multiple-value-bind (read-fd write-fd) (sb-posix:pipe)
      (unwind-protect
           (progn
             (expect (nshell.infrastructure.acl::%pty-write-ready-byte
                      write-fd
                      nshell.infrastructure.acl::+pty-child-ready-ok+)
                     :to-be-truthy)
             (expect t :to-equal
                     (nshell.infrastructure.acl::%wait-for-pty-child-ready
                      read-fd
                      -1)))
        (nshell.infrastructure.acl::%pty-close-fd read-fd)
        (nshell.infrastructure.acl::%pty-close-fd write-fd)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-ready-pipe-accepts-exec-that-exits-immediately"
    "EOF after exec is readiness even when the child exits immediately."
    #+(or darwin linux)
    (let ((process (nshell.infrastructure.acl:pty-spawn
                    "/bin/sh" '("-c" "exit 7"))))
      (expect :exited :to-equal
              (nshell.infrastructure.acl:pty-process-wait process))
      (expect 7 :to-equal
              (nshell.infrastructure.acl::pty-process-exit-status process)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-child-ready-signal-closes-invalid-descriptors"
    "The child readiness signal remains cleanup-safe after a write failure."
    #+(or darwin linux)
    (expect nil :to-be
            (nshell.infrastructure.acl::%signal-pty-child-ready -1 0))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-window-size-reports-invalid-descriptors"
    "Window-size setup surfaces ioctl failures to the caller."
    #+(or darwin linux)
    (expect (lambda ()
              (nshell.infrastructure.acl::%set-pty-window-size -1 24 80))
            :to-throw 'error)
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "utf8-octets-preserves-code-point-boundaries"
    "The shared encoder emits the shortest valid UTF-8 form at every boundary."
    (flet ((encoded (code-point)
             (coerce (nshell.util:utf-8-octets
                      (string (code-char code-point)))
                     'list)))
      (expect '(127) :to-equal (encoded #x7f))
      (expect '(194 128) :to-equal (encoded #x80))
      (expect '(223 191) :to-equal (encoded #x7ff))
      (expect '(224 160 128) :to-equal (encoded #x800))
      (expect '() :to-equal
              (coerce (nshell.util:utf-8-octets "") 'list))))

  (it "pty-io-reports-invalid-descriptor-errors"
    "Read and write failures remain visible at the PTY boundary."
    #+(or darwin linux)
    (let ((buffer (make-array 8 :element-type '(unsigned-byte 8))))
      (expect (lambda ()
                (nshell.infrastructure.acl:pty-read -1 buffer 8))
              :to-throw 'error)
      (expect (lambda ()
                (nshell.infrastructure.acl:pty-write
                 -1
                 (make-array 1 :element-type '(unsigned-byte 8)
                               :initial-element 0)))
              :to-throw 'error))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-io-preserves-zero-length-boundaries"
    "Zero-length reads and writes complete without touching the descriptor."
    #+(or darwin linux)
    (multiple-value-bind (read-fd write-fd) (sb-posix:pipe)
      (unwind-protect
           (let ((buffer (make-array 8 :element-type '(unsigned-byte 8))))
             (expect 0 :to-equal
                     (nshell.infrastructure.acl:pty-read read-fd buffer 0))
             (expect 0 :to-equal
                     (nshell.infrastructure.acl:pty-write
                      write-fd
                      (make-array 0 :element-type '(unsigned-byte 8)))))
        (nshell.infrastructure.acl::%pty-close-fd read-fd)
        (nshell.infrastructure.acl::%pty-close-fd write-fd)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux"))

  (it "pty-open-write-read-close"
    "PTY can carry input to a child and its output back to the master."
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-round-trip-unreliable "PTY master/slave round-trip I/O is unreliable"
      (let ((process
            (nshell.infrastructure.acl:pty-spawn
               "/bin/cat"
               '())))
        (unwind-protect
             (let ((master (nshell.infrastructure.acl:pty-process-master-fd process)))
               (expect (integerp master) :to-be-truthy)
               (expect (length (line "master-to-slave")) :to-equal
                       (nshell.infrastructure.acl:pty-write
                        master
                        (line "master-to-slave")))
               (expect (search "master-to-slave"
                               (pty-test-read-until master "master-to-slave")
                               :test #'char-equal)
                       :to-be-truthy)
          (unless (member (nshell.infrastructure.acl:pty-process-status process)
                          '(:exited :signaled))
            (ignore-errors
              (nshell.infrastructure.acl:kill-process
               (- (nshell.infrastructure.acl:pty-process-pgid process))
               :sigterm)))
          (ignore-errors
            (nshell.infrastructure.acl:pty-process-wait process)))))))

  (it "pty-close-is-idempotent-for-shared-descriptor"
    "PTY cleanup does not close a descriptor twice when both slots share it."
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (multiple-value-bind (master slave) (nshell.infrastructure.acl:open-pty)
      (unwind-protect
           (expect t :to-equal
                   (nshell.infrastructure.acl:pty-close master master))
        (nshell.infrastructure.acl:pty-close nil slave))))

  (it "with-pty-binds-streams"
    "WITH-PTY binds usable unbuffered streams."
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "requires a usable PTY"
      (nshell.infrastructure.acl:with-pty (master slave slave-name)
        (expect (streamp master) :to-be-truthy)
        (expect (streamp slave) :to-be-truthy)
        (expect (stringp slave-name) :to-be-truthy)))))

  (it "make-pty-stream-creates-unbuffered-stream"
    "MAKE-PTY-STREAM wraps a descriptor as an unbuffered character stream."
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (multiple-value-bind (master slave) (nshell.infrastructure.acl:open-pty)
      (unwind-protect
           (let ((stream (nshell.infrastructure.acl:make-pty-stream master)))
             (unwind-protect
                  (progn
                    (expect (streamp stream) :to-be-truthy)
                    (expect (open-stream-p stream) :to-be-truthy))
               (close stream)))
        (nshell.infrastructure.acl:pty-close master slave))))

  (it "with-pty-allows-omitting-slave-name"
    "WITH-PTY does not require callers to bind the diagnostic slave name."
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "requires a usable PTY"
      (nshell.infrastructure.acl:with-pty (master slave)
        (expect (streamp master) :to-be-truthy)
        (expect (streamp slave) :to-be-truthy))))

(describe "pty-cleanup-tests"
  (it "with-pty-closes-streams-when-body-signals"
    "WITH-PTY closes both streams before propagating a body error."
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "requires a usable PTY"
      (let ((master-stream nil)
            (slave-stream nil))
        (expect (lambda ()
                  (nshell.infrastructure.acl:with-pty (master slave)
                    (setf master-stream master
                          slave-stream slave)
                    (error "body failure")))
                :to-throw 'error)
        (expect (open-stream-p master-stream) :to-be-falsy)
        (expect (open-stream-p slave-stream) :to-be-falsy)))))
