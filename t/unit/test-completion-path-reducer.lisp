(in-package #:nshell/test)

(defun %terminate-in-path-lock-grab-window (grab-index thunk &optional while-paused)
  "Run THUNK in a thread and terminate it right after its GRAB-INDEXth grab of
a PATH cache mutex, before the grabbing form can protect the release; call
WHILE-PAUSED first. Return true when the thread reached that point."
  (let* ((target nil)
         (grabs 0)
         (paused (sb-thread:make-semaphore :count 0))
         (resume nil)
         (hook
           (lambda (function &rest arguments)
             (multiple-value-prog1 (apply function arguments)
               (when (and (eq sb-thread:*current-thread* target)
                          (equal "PATH command directory cache"
                                 (sb-thread:mutex-name (first arguments)))
                          (= (incf grabs) grab-index))
                 (sb-thread:signal-semaphore paused)
                 ;; Spin without an interrupt point: termination lands here
                 ;; only where the grabbing form leaves interrupts enabled.
                 (loop until resume
                       repeat 500000000
                       do (sb-ext:spin-loop-hint)))))))
    (sb-ext:without-package-locks
      (sb-int:encapsulate 'sb-thread:grab-mutex 'path-lock-window hook)
      (sb-int:encapsulate 'sb-thread::grab-mutex-no-check-deadlock
                          'path-lock-window hook))
    (unwind-protect
         (let ((thread (sb-thread:make-thread
                        (lambda ()
                          (loop until target do (sb-thread:thread-yield))
                          (funcall thunk))
                        :name "PATH lock termination test")))
           (setf target thread)
           (prog1 (sb-thread:wait-on-semaphore paused :timeout 5)
             (when while-paused
               (funcall while-paused))
             (sb-thread:terminate-thread thread)
             (sleep 0.05)
             (setf resume t)
             (sb-thread:join-thread thread :default nil :timeout 5)))
      (sb-ext:without-package-locks
        (sb-int:unencapsulate 'sb-thread:grab-mutex 'path-lock-window)
        (sb-int:unencapsulate 'sb-thread::grab-mutex-no-check-deadlock
                              'path-lock-window)))))

(defun %finishes-within-deadline-p (thunk)
  (eq :finished
      (sb-thread:join-thread
       (sb-thread:make-thread (lambda () (funcall thunk) :finished)
                              :name "PATH lock reacquire test")
       :default :timeout :timeout 2)))

(describe "completion-path-reducer-tests"
  ;; Retained: the fixed cargo/cat/cmake fixture checks a readme entry that the prefix rejects before the executable predicate runs, with names outside the generated zztool family; the generated dedup property covers order and deduplication.
  (it "filters deduplicates and sorts executable path entries"
    (let ((entries-by-directory
            (list
              (list #p"/first/cat" #p"/first/readme" #p"/first/cargo")
              (list #p"/second/cat" #p"/second/cargo" #p"/second/cmake")))
          (checked nil))
      (expect '("cargo" "cat" "cmake")
               :to-equal
               (completion-texts
                (nshell.domain.completion::%path-command-candidates-from-entries
                 entries-by-directory
                 "c"
                 (lambda (entry)
                   (push (pathname-name entry) checked)
                   t))))
      (expect (member "readme" checked :test #'string=) :to-be-null)))

  ;; Retained: the fixed :broken-directory fixture signals from the executable predicate, so it checks the reducer's per-directory handler-case directly; the generated executable-error property runs through complete, whose %executable-candidate-p uses ignore-errors and keeps the error away from the reducer.
  (it "isolates a failing path directory and continues with later directories"
    (expect '("later-tool")
             :to-equal
             (completion-texts
              (nshell.domain.completion::%path-command-candidates-from-entries
               (list (list :broken-directory)
                     (list #p"/later/later-tool"))
               ""
               (lambda (entry)
                 (if (eq entry :broken-directory)
                     (error "broken directory entry")
                     t)))))))

  ;; Retained: '/bin/' must keep its single trailing slash while 'bin' gains one, and the raw string entry '/usr/bin/git' must project to 'git'; the generated PATH cases supply command names or pathname entries, so they never exercise the string branch of %entry-command-name.
  (it "handles path joining and string command entry projection"
    (expect "bin/git"
            :to-equal
            (nshell.domain.completion::%join-directory-command "bin" "git"))
    (expect "/bin/git"
            :to-equal
            (nshell.domain.completion::%join-directory-command "/bin/" "git"))
    (expect "git"
            :to-equal
            (nshell.domain.completion::%entry-command-name "/usr/bin/git")))

  ;; Retained: these cases check internal lock configuration error boundaries.
  (it "reports unconfigured path cache lock boundaries"
    (expect (handler-case
                (progn
                  (let ((nshell.domain.completion::*path-command-cache-lock-factory*
                          nil))
                    (nshell.domain.completion::%make-path-command-cache-lock))
                  nil)
              (error () t))
            :to-be-truthy)
    (expect (handler-case
                (progn
                  (let ((nshell.domain.completion::*path-command-directory-cache-lock*
                          nil))
                    (nshell.domain.completion::%require-path-command-directory-cache-lock))
                  nil)
              (error () t))
            :to-be-truthy)
    (expect (handler-case
                (progn
                  (nshell.domain.completion::%configure-path-command-cache-locks nil)
                  nil)
              (error () t))
            :to-be-truthy))

  ;; Retained: the zero limit checks the internal cache boundary.
  (it "clears the path cache when its configured limit is reached"
    (unwind-protect
         (let ((generation
                 (nshell.domain.completion::%path-command-directory-cache-generation)))
           (let ((nshell.domain.completion::*path-command-cache-limit* 0))
             (nshell.domain.completion::%path-command-directory-cache-put
              :coverage-boundary
              generation
              (nshell.domain.completion::%make-path-command-directory-cache-entry
               1 0d0 0d0 t '(:entry)))
             (expect 1
                     :to-equal
                     (hash-table-count
                      nshell.domain.completion::*path-command-directory-cache*))))
      (nshell.domain.completion::%invalidate-path-command-cache)))

  ;; Retained: a signaling directory-files callback must make %make-path-command-directory-reader return nil; the generated reader-error property observes completion through complete, so this fixed reader error checks the empty result directly.
  (it "turns path directory reader failures into empty results"
    (let ((filesystem
            (make-test-filesystem
             :directory-files (lambda (directory)
                                (declare (ignore directory))
                                (error "directory capability failed"))
             :executable-p (constantly t)))
          (nshell.domain.completion::*path-command-directory-stamp-fn*
            (constantly 1))
          (nshell.domain.completion::*path-command-cache-clock-fn*
            (constantly 0d0)))
      (expect nil
              :to-equal
              (funcall
               (nshell.domain.completion::%make-path-command-directory-reader
                filesystem)
               "/coverage-boundary-reader"))))

  #+sb-thread
  ;; Retained: this regression requires termination at a specific lock acquisition.
  (it "a thread terminated right after taking the PATH cache lock releases it"
    (let ((factory nshell.domain.completion::*path-command-cache-lock-factory*))
      (unwind-protect
           (progn
             (expect (%terminate-in-path-lock-grab-window
                      1
                      (lambda ()
                        (nshell.domain.completion::%path-command-directory-cache-generation)))
                     :to-be-truthy)
             (expect (%finishes-within-deadline-p
                      (lambda ()
                        (nshell.domain.completion::%invalidate-path-command-cache)))
                     :to-be-truthy))
        ;; A leaked lock would hang every later PATH lookup in this image.
        (nshell.domain.completion::%configure-path-command-cache-locks factory))))

  #+sb-thread
  ;; Retained: this regression requires a contender sharing the interrupted lock.
  (it "a thread terminated right after taking a PATH key lock releases it"
    ;; A dropped reference alone would let a later caller make a fresh key
    ;; lock, so a contender shares the record while the victim holds it.
    (let ((factory nshell.domain.completion::*path-command-cache-lock-factory*)
          (key "/path-lock-termination-test")
          (contender nil))
      (flet ((references ()
               (nshell.domain.completion::%with-path-command-directory-cache-lock
                 (let ((record (gethash key nshell.domain.completion::*path-command-directory-key-locks*)))
                   (and record (cdr record))))))
        (unwind-protect
             (progn
               ;; The first grab takes the reference under the cache lock,
               ;; the second takes the key lock itself.
               (expect (%terminate-in-path-lock-grab-window
                        2
                        (lambda ()
                          (nshell.domain.completion::%with-path-command-directory-key-lock
                              (key)
                            :held))
                        (lambda ()
                          (setf contender
                                (sb-thread:make-thread
                                 (lambda ()
                                   (nshell.domain.completion::%with-path-command-directory-key-lock
                                       (key)
                                     :again)
                                   :finished)
                                 :name "PATH key lock contender"))
                          (loop repeat 2000
                                until (eql 2 (references))
                                do (sleep 0.001))
                          ;; The contender shares the record the victim holds.
                          (expect (references) :to-equal 2)))
                       :to-be-truthy)
               (expect (sb-thread:join-thread contender :default :timeout :timeout 2)
                       :to-equal :finished)
               (expect (references) :to-be-falsy))
          (nshell.domain.completion::%configure-path-command-cache-locks factory)))))

;; Property: the PATH reducer deduplicates executable names and keeps them sorted.
(describe "path-command-dedup-properties"
  (it "deduplicates generated executable names across directories"
    (check-property (:trials 50)
        ((suffix (gen-in-range 0 9999)))
      (let* ((stem (format nil "zztool~d" suffix))
             (first-name (concatenate 'string stem "-first"))
             (second-name (concatenate 'string stem "-second"))
             (skipped (concatenate 'string stem "-skip"))
             (entries-by-directory
               (list
                (list (pathname (format nil "/dedup~d-a/~a" suffix first-name))
                      (pathname (format nil "/dedup~d-a/~a" suffix second-name))
                      (pathname (format nil "/dedup~d-a/~a" suffix skipped)))
                (list (pathname (format nil "/dedup~d-b/~a" suffix first-name))
                      (pathname (format nil "/dedup~d-b/~a" suffix second-name))
                      (pathname (format nil "/dedup~d-b/~a" suffix skipped))))))
        (equal (list first-name second-name)
               (completion-texts
                (nshell.domain.completion::%path-command-candidates-from-entries
                 entries-by-directory
                 "zztool"
                 (lambda (entry)
                   (not (search "skip" (namestring (pathname entry))))))))))))

;; Property: PATH projection preserves directory separators around command names.
(describe "path-command-projection-properties"
  (it "projects generated commands through PATH directories"
    (check-property (:trials 50)
        ((name (gen-shell-variable-name)))
      (equal (list (format nil "bin/~a" name) (format nil "/usr/bin/~a" name))
             (nshell.domain.completion:command-path-candidates
              name "bin:/usr/bin/" (constantly t))))))

;; Property: equally ranked PATH names are sorted and duplicates are removed.
(describe "path-command-order-properties"
  (it "sorts generated executable names from multiple directories"
    (check-property (:trials 50)
        ((suffix (gen-in-range 0 9999)))
      (let* ((first-name (format nil "zztool~d-a" suffix))
             (second-name (format nil "zztool~d-b" suffix))
             (path (format nil "/order~d-a:/order~d-b" suffix suffix)))
        (with-test-path-filesystem
            ((lambda (directory)
               (list (merge-pathnames second-name directory)
                     (merge-pathnames first-name directory)))
             (constantly t))
          (equal (list first-name second-name)
                 (completion-texts
                  (nshell.domain.completion:complete
                   (nshell.domain.completion:make-empty-knowledge-base)
                   "zztool" :path path
                   :filesystem *completion-test-filesystem*))))))))

;; Property: a failed PATH directory does not suppress later directories.
(describe "path-command-reader-error-properties"
  (it "completes generated executables after a failed directory"
    (check-property (:trials 50)
        ((suffix (gen-in-range 0 9999)))
      (let* ((tail (if (zerop suffix) "" (write-to-string suffix)))
             (name (concatenate 'string "later-tool" tail))
             (path (format nil "/bad~d:/good~d" suffix suffix)))
        (with-test-path-filesystem
            ((lambda (directory)
               (if (search "bad" (namestring (pathname directory)))
                   (error "directory listing failed")
                   (list (merge-pathnames name directory))))
             (constantly t))
          (member name
                  (completion-texts
                   (nshell.domain.completion:complete
                    (nshell.domain.completion:make-empty-knowledge-base)
                    "later" :path path
                    :filesystem *completion-test-filesystem*))
                  :test #'string=))))))

;; Property: an executable-check error does not suppress later PATH entries.
(describe "path-command-executable-error-properties"
  (it "continues completion after an executable predicate fails"
    (check-property (:trials 50)
        ((suffix (gen-in-range 0 9999)))
      (let* ((tail (if (zerop suffix) "" (write-to-string suffix)))
             (name (concatenate 'string "later-tool" tail))
             (path (format nil "/execbad~d:/execgood~d" suffix suffix))
             (bad-calls 0))
        (with-test-path-filesystem
            ((lambda (directory)
               (if (search "execbad" (namestring (pathname directory)))
                   (list (pathname (format nil "/execbad~d/later-bad" suffix)))
                   (list (pathname (format nil "/execgood~d/~a" suffix name)))))
             (lambda (entry)
               (if (search "execbad" (namestring (pathname entry)))
                   (progn (incf bad-calls) (error "executable check failed"))
                   t)))
          (let ((texts (completion-texts
                        (nshell.domain.completion:complete
                         (nshell.domain.completion:make-empty-knowledge-base)
                         "later" :path path
                         :filesystem *completion-test-filesystem*))))
            (and (plusp bad-calls)
                 (member name texts :test #'string=))))))))

;; Property: PATH candidates are sorted unique executable names matching a prefix.
(describe "path-command-reference-model-properties"
  (it "matches a simple model for generated PATH command names"
    (check-property (:trials 50)
        ((one (gen-shell-variable-name))
         (two (gen-shell-variable-name))
         (three (gen-shell-variable-name)))
      (let* ((names (mapcar (lambda (word) (concatenate 'string "c" word))
                            (list one two three)))
             (expected (sort (remove-duplicates (copy-list names) :test #'string=)
                             #'string<))
             (path (format nil "/model-~a-~a-~a-1:/model-~a-~a-~a-2"
                           one two three one two three)))
        (with-test-path-filesystem
            ((lambda (directory)
               (declare (ignore directory))
               (mapcar (lambda (name) (pathname (format nil "/~a" name)))
                       (cons "c!readme" names)))
             (lambda (entry)
               (not (string= "c!readme" (file-namestring (pathname entry))))))
          (equal expected
                 (completion-texts
                  (nshell.domain.completion:complete
                   nil
                   "c" :path path
                   :filesystem *completion-test-filesystem*))))))))
