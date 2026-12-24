(in-package #:nshell/test)

;;; History navigation and Ctrl-R work on the in-memory history. The history
;;; file is merged in at a new prompt (and before a command runs), never on a
;;; key. File reads are counted by wrapping the persistence reader, not the
;;; handlers under test.

(defun %history-refresh-texts ()
  (mapcar #'history-kit:history-entry-text
          (history-kit:history-entries nshell.presentation::*history*)))

(defun %history-refresh-new-prompt ()
  (setf nshell.presentation::*input-state*
        (nshell.presentation::make-repl-input-state))
  (let ((nshell.presentation::*prompt-hook-pending-p* t)
        (*standard-output* (make-broadcast-stream)))
    (nshell.presentation::render-prompt-cont)))

(defun %history-refresh-prev-key ()
  (let ((*standard-output* (make-broadcast-stream)))
    (nshell.presentation::%process-history-prev-output-event))
  (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))

(defun %history-refresh-search-key (query)
  (setf nshell.presentation::*input-state*
        (nshell.presentation:make-input-state :mode :search :search-query query))
  (let ((*standard-output* (make-broadcast-stream)))
    (nshell.presentation::%process-history-search-output-event)))

(defun %history-refresh-rewrite-file (path texts)
  (when (probe-file path)
    (delete-file path))
  (dolist (text texts)
    (nshell.infrastructure.persistence:append-history-entry text)))

(defun %history-refresh-execute (text &optional (evaluator (lambda () 0)))
  (let ((nshell.presentation::*history-persistence-enabled-p* t)
        (*standard-output* (make-broadcast-stream)))
    (with-temporary-functions
        (('nshell.presentation::render-prompt-cont (lambda () nil)))
      (nshell.presentation::%execute-complete-command nil text evaluator))))

(defmacro with-history-refresh-session ((reads) &body body)
  "Run BODY in a REPL test state whose history file is a fresh temporary file
and whose history-file reads are counted in READS."
  (let ((path (gensym "PATH"))
        (original (gensym "ORIGINAL")))
    `(with-temporary-output-file (,path :prefix "nshell-history-refresh")
       (let ((,reads 0)
             (,original (symbol-function
                         'nshell.infrastructure.persistence:load-history-file)))
         (with-repl-test-state
           (let ((nshell.infrastructure.persistence:*history-file-path-override*
                   (pathname ,path))
                 (nshell.presentation::*history-loading-enabled-p* t)
                 (nshell.presentation::*history-seen-command-texts*
                   (make-hash-table :test #'equal))
                 (nshell.presentation::*history-file-stamp* nil))
             (with-temporary-functions
                 (('nshell.infrastructure.persistence:load-history-file
                   (lambda (&key read-only-p)
                     (incf ,reads)
                     (funcall ,original :read-only-p read-only-p))))
               (unwind-protect
                    (flet ((rewrite (texts)
                             (%history-refresh-rewrite-file ,path texts)))
                      (declare (ignorable #'rewrite))
                      ,@body)
                 (let ((lock-path (nshell.infrastructure.persistence::%history-lock-path
                                   ,path)))
                   (when (probe-file lock-path)
                     (delete-file lock-path)))))))))))

(describe "repl-history-refresh-tests"
  (it "history-prev-and-ctrl-r-keys-do-not-read-the-history-file"
    ;; Property: distinct generated entries exercise navigation order and repeated keys without disk I/O.
    (check-property (:trials 50)
        ((older (gen-shell-word)) (newer (gen-shell-word)) (count (gen-in-range 1 5)))
      (let ((reads 0)
            (first-text (concatenate (quote string) "first " older))
            (second-text (concatenate (quote string) "second " newer)))
        (with-repl-test-state
          (let ((nshell.presentation::*history-loading-enabled-p* t)
                (nshell.presentation::*history-seen-command-texts* (make-hash-table :test (function equal)))
                (nshell.presentation::*history-file-stamp* nil))
            (with-temporary-functions
                (((quote nshell.infrastructure.persistence:history-file-stamp) (lambda () 1))
                 ((quote nshell.infrastructure.persistence:load-history-file)
                  (lambda (&key read-only-p)
                    (declare (ignore read-only-p))
                    (incf reads)
                    (values (list (nshell.infrastructure.persistence::%make-history-record-from-values
                                   :text first-text :origin :typed)
                                  (nshell.infrastructure.persistence::%make-history-record-from-values
                                   :text second-text :origin :proposal))
                            t))))
              (%history-refresh-new-prompt)
              (and (= reads 1)
                   (string= second-text (%history-refresh-prev-key))
                   (nshell.presentation::input-state-proposal-origin nshell.presentation::*input-state*)
                   (string= first-text (%history-refresh-prev-key))
                   (not (nshell.presentation::input-state-proposal-origin nshell.presentation::*input-state*))
                   (progn
                     (let ((*standard-output* (make-broadcast-stream)))
                       (nshell.presentation::%process-history-next-output-event))
                     (and (string= second-text (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
                          (nshell.presentation::input-state-proposal-origin nshell.presentation::*input-state*)))
                   (progn
                     (let ((*standard-output* (make-broadcast-stream)))
                       (nshell.presentation::%process-history-next-output-event))
                     (and (string= "" (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
                          (not (nshell.presentation::input-state-proposal-origin nshell.presentation::*input-state*))))
                   (progn
                     (dotimes (i count)
                       (declare (ignorable i))
                       (%history-refresh-search-key "")
                       (%history-refresh-search-key older)
                       (let ((*standard-output* (make-broadcast-stream)))
                         (nshell.presentation::%process-history-next-output-event)))
                     (= reads 1)))))))))

  ;; Retained: real file stamp caching across repeated prompts.
  (it "an-unchanged-history-file-is-not-read-again-at-a-new-prompt"
    (with-history-refresh-session (reads)
      (rewrite '("echo only"))
      (%history-refresh-new-prompt)
      (%history-refresh-new-prompt)
      (%history-refresh-new-prompt)
      (expect 1 :to-equal reads)))

  ;; Retained: external file append visibility across prompts.
  (it "an-external-append-is-visible-from-the-next-prompt"
    "Another process's append is not seen by keys of the current prompt and is
merged when the next prompt is drawn."
    (with-history-refresh-session (reads)
      (rewrite '("echo before"))
      (%history-refresh-new-prompt)
      ;; Another nshell process appends while this one edits a line.
      (nshell.infrastructure.persistence:append-history-entry "echo external")
      (expect "echo before" :to-equal (%history-refresh-prev-key))
      (expect '("echo before") :to-equal (%history-refresh-texts))
      (%history-refresh-new-prompt)
      (expect '("echo external" "echo before") :to-equal (%history-refresh-texts))
      (expect 2 :to-equal reads)))

  ;; Retained: execution and persistence integration.
  (it "an-own-execution-is-visible-to-the-next-history-prev-key"
    (with-history-refresh-session (reads)
      (rewrite '("echo older"))
      (%history-refresh-new-prompt)
      (%history-refresh-execute "echo own-run")
      (let ((reads-after-execution reads))
        (setf nshell.presentation::*input-state*
              (nshell.presentation::make-repl-input-state))
        (expect "echo own-run" :to-equal (%history-refresh-prev-key))
        (expect reads-after-execution :to-equal reads))))
  (it "an-own-execution-is-not-read-back-at-the-next-prompt"
    (with-history-refresh-session (reads)
      (rewrite '("echo older"))
      (%history-refresh-new-prompt)
      (dolist (text '("echo own-a" "echo own-b" "echo own-a"))
        (%history-refresh-execute text)
        (%history-refresh-new-prompt))
      (expect 1 :to-equal reads)
      (expect '("echo older" "echo own-a" "echo own-b")
              :to-equal
              (mapcar #'nshell.infrastructure.persistence:history-record-text
                      (nshell.infrastructure.persistence:load-history-file)))))
  (it "an-append-by-another-session-during-an-own-execution-is-merged"
    "The own append that follows it must not mark the file as merged."
    (with-history-refresh-session (reads)
      (declare (ignorable reads))
      (rewrite '("echo before"))
      (%history-refresh-new-prompt)
      (%history-refresh-execute
       "echo own-run"
       (lambda ()
         ;; The other session's append does not update this session's snapshot.
         (let ((nshell.infrastructure.persistence::*history-file-snapshot* nil))
           (nshell.infrastructure.persistence:append-history-entry "echo external"))
         0))
      (%history-refresh-new-prompt)
      (expect '("echo external" "echo own-run" "echo before")
              :to-equal (%history-refresh-texts))
      (expect '("echo before" "echo external" "echo own-run")
              :to-equal
              (mapcar #'nshell.infrastructure.persistence:history-record-text
                      (nshell.infrastructure.persistence:load-history-file)))))
  (it "execution-persists-generated-history-metadata"
    (with-history-refresh-session (reads)
      (declare (ignorable reads))
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (repl-test-set-env "SCENARIO_VALUE" "H14_TIMESTAMP_ENTRY")
          (let ((text "echo \"$SCENARIO_VALUE\""))
            (with-repl-input-state (:buffer text :cursor-pos (length text))
              (expect (search "H14_TIMESTAMP_ENTRY"
                              (capture-process-output-event :execute)) :to-be-truthy))
            (let ((file (uiop:read-file-string
                         nshell.infrastructure.persistence:*history-file-path-override*))
                  (record (first (nshell.infrastructure.persistence:load-history-file))))
              (dolist (fragment '("# nshell-history-v3" ":TIMESTAMP" ":CWD"
                                  ":EXIT-CODE" ":DURATION-MS " ":ORIGIN" ":TYPED"
                                  "echo \\\"$SCENARIO_VALUE\\\""))
                (expect (search fragment file) :to-be-truthy))
              (dolist (fragment '(":TIMESTAMP NIL" ":CWD NIL" ":EXIT-CODE NIL"
                                  ":DURATION-MS NIL"))
                (expect (search fragment file) :to-be-falsy))
              (expect text :to-equal (nshell.infrastructure.persistence:history-record-text record))
              (expect (integerp (nshell.infrastructure.persistence:history-record-timestamp record)) :to-be-truthy)
              (expect (stringp (nshell.infrastructure.persistence:history-record-cwd record)) :to-be-truthy)
              (expect 0 :to-equal (nshell.infrastructure.persistence:history-record-exit-code record))
              (expect (and (integerp (nshell.infrastructure.persistence:history-record-duration-ms record))
                           (<= 0 (nshell.infrastructure.persistence:history-record-duration-ms record))) :to-be-truthy)
              (expect :typed :to-be (nshell.infrastructure.persistence:history-record-origin record))))))))
  (it "repl-suppresses-consecutive-duplicate-history"
    (with-history-refresh-session (reads)
      (declare (ignorable reads))
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (repl-test-set-env "SCENARIO_VALUE" "H03_DUPLICATE")
          (let ((text "echo \"$SCENARIO_VALUE\""))
            (dotimes (i 2)
              (declare (ignorable i))
              (with-repl-input-state (:buffer text :cursor-pos (length text))
                (expect (search "H03_DUPLICATE" (capture-process-output-event :execute))
                        :to-be-truthy)))
            (expect 1 :to-equal (count text (%history-refresh-texts) :test #'string=))
            (expect 1 :to-equal (history-kit:history-count nshell.presentation::*history*))
            (expect 1 :to-equal
                    (length (nshell.infrastructure.persistence:load-history-file)))
            (let ((command "history delete 'echo \"$SCENARIO_VALUE\"'"))
              (with-repl-input-state (:buffer command :cursor-pos (length command))
                (expect (search (format nil "~%1~%") (capture-process-output-event :execute))
                        :to-be-truthy)))
            (expect 0 :to-equal (count text (%history-refresh-texts) :test #'string=)))))))
  (it "repl-omits-leading-space-from-history"
    (with-history-refresh-session (reads)
      (declare (ignorable reads))
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (repl-test-set-env "SCENARIO_VALUE" "H04_PRIVATE_PREFIX")
          (repl-test-set-env "SCENARIO_SAVED_VALUE" "H04_SAVED_ENTRY")
          (let ((private " echo \"$SCENARIO_VALUE\"")
                (saved "echo \"$SCENARIO_SAVED_VALUE\""))
            (with-repl-input-state (:buffer private :cursor-pos (length private))
              (expect (search "H04_PRIVATE_PREFIX" (capture-process-output-event :execute)) :to-be-truthy))
            (with-repl-input-state (:buffer saved :cursor-pos (length saved))
              (expect (search "H04_SAVED_ENTRY" (capture-process-output-event :execute)) :to-be-truthy))
            (expect (list saved) :to-equal
                    (mapcar #'nshell.infrastructure.persistence:history-record-text
                            (nshell.infrastructure.persistence:load-history-file)))
            (expect (list saved) :to-equal (%history-refresh-texts))
            (let ((file (uiop:read-file-string nshell.infrastructure.persistence:*history-file-path-override*)))
              (expect (search "echo \\\"$SCENARIO_SAVED_VALUE\\\"" file) :to-be-truthy)
              (expect (search " echo \\\"$SCENARIO_VALUE\\\"" file) :to-be-falsy)))))))

  (it "repl-records-unknown-command-lines-but-does-not-suggest-them"
    (with-history-refresh-session (reads)
      (declare (ignorable reads))
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (let ((text "nshell-no-such-command-h15 arg")
                (private " nshell-no-such-command-h16"))
            (dolist (line (list private text))
              (with-repl-input-state (:buffer line :cursor-pos (length line))
                (capture-process-output-event :execute)))
            (expect 127 :to-equal nshell.presentation::*last-exit-code*)
            (expect (list text) :to-equal (%history-refresh-texts))
            (expect (list text) :to-equal
                    (mapcar #'nshell.infrastructure.persistence:history-record-text
                            (nshell.infrastructure.persistence:load-history-file)))
            (setf nshell.presentation::*command-not-found-fallback-text* nil
                  nshell.presentation::*input-state*
                  (nshell.presentation::make-repl-input-state))
            (expect text :to-equal (%history-refresh-prev-key))
            (expect nil :to-be
                    (nshell.presentation::compute-history-suggestion
                     nshell.presentation::*history* "nshell-no"))
            (expect nil :to-be
                    (nshell.presentation:compute-suggestion
                     nshell.presentation::*history* "nshell-no"
                     :path "/nonexistent")))))))
  (it "a-127-line-whose-command-resolves-is-still-suggested"
    (with-repl-test-state
      (history-kit:history-add nshell.presentation::*history*
                               "echo --h17" :exit-code 127)
      (expect "h17" :to-equal
              (nshell.presentation::compute-history-suggestion
               nshell.presentation::*history* "echo --"))
      (expect "h17" :to-equal
              (nshell.presentation:compute-suggestion
               nshell.presentation::*history* "echo --"
               :path "/nonexistent"))))

  ;; Retained: real file replacement and stamp detection.
  (it "a-rewritten-history-file-adds-new-records-and-keeps-loaded-ones"
    "Truncation, rewrite, or rotation never removes entries already loaded in
this session; records that are new in the replaced file are merged."
    (with-history-refresh-session (reads)
      (rewrite '("echo kept-a" "echo kept-b"))
      (%history-refresh-new-prompt)
      (rewrite '("echo rewritten"))
      (%history-refresh-new-prompt)
      (expect '("echo rewritten" "echo kept-b" "echo kept-a")
              :to-equal (%history-refresh-texts))
      (expect 2 :to-equal reads)))

  ;; Retained: the lock-open failure and retry regression.
  (it "a-failed-history-read-is-retried-at-the-next-prompt"
    "A read that fails because the lock cannot be opened does not mark the
unchanged file as merged: once the lock opens, the next prompt brings the
records in."
    (with-history-refresh-session (reads)
      (rewrite '("echo recover"))
      (let* ((path nshell.infrastructure.persistence:*history-file-path-override*)
             (lock (namestring
                    (nshell.infrastructure.persistence::%history-lock-path path)))
             (contents (uiop:read-file-string path)))
        ;; A directory in place of the lock fails the lock open for root too.
        (delete-file lock)
        (sb-posix:mkdir lock #o700)
        (unwind-protect
             (let ((*error-output* (make-broadcast-stream)))
               (%history-refresh-new-prompt)
               (expect "" :to-equal (%history-refresh-prev-key)))
          (sb-posix:rmdir lock))
        (%history-refresh-new-prompt)
        (expect "echo recover" :to-equal (%history-refresh-prev-key))
        (expect contents :to-equal (uiop:read-file-string path)))))

  ;; Retained: the same-size subsecond file timestamp regression.
  (it "a-same-size-rewrite-within-one-second-is-merged-at-the-next-prompt"
    "An in-place rewrite that keeps the inode and the size, with a modification
time in the same second as the merged version, is still merged."
    (with-history-refresh-session (reads)
      (rewrite '("echo A"))
      (let ((path (namestring
                   nshell.infrastructure.persistence:*history-file-path-override*)))
        (sb-posix:utimes path 1700000000.25d0 1700000000.25d0)
        (%history-refresh-new-prompt)
        (let ((payload (uiop:read-file-string path)))
          (setf (char payload (+ (search "echo A" payload) 5)) #\B)
          (with-open-file (out path :direction :output :if-exists :overwrite)
            (write-string payload out)))
        (sb-posix:utimes path 1700000000.75d0 1700000000.75d0)
        (%history-refresh-new-prompt)
        (expect '("echo B" "echo A") :to-equal (%history-refresh-texts))))))

(describe "history-merge-capacity-tests"
  (it "keeps-the-newest-records-and-marks-every-text-seen"
    (with-repl-test-state
      (setf nshell.presentation::*history* (history-kit:make-history :capacity 3))
      (let ((nshell.presentation::*history-seen-command-texts*
              (make-hash-table :test #'equal)))
      (add-history-record nshell.presentation::*history* "held")
      (nshell.presentation::%merge-history-records
       nshell.presentation::*history*
       (mapcar (lambda (text)
                 (nshell.infrastructure.persistence::%make-history-record-from-values
                  :text text :cwd text))
               '("a" "b" "held" "c" "a" "d")))
      (expect '("d" "c" "b") :to-equal (%history-refresh-texts))
      (expect '("d" "c" "b") :to-equal
              (mapcar (lambda (entry)
                        (nshell.infrastructure.persistence::history-record-cwd
                         (nshell.infrastructure.persistence:history-record-for-entry
                          nshell.presentation::*history* entry)))
                      (history-kit:history-entries
                       nshell.presentation::*history*)))
      (dolist (text '("held" "a" "b" "c" "d"))
        (expect t :to-be
                (gethash text nshell.presentation::*history-seen-command-texts*)))))))
